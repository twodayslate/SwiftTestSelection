// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

/// Files and directories whose bytes may reach a build product independently of Swift calls.
/// Use the same manifest interpretation at capture and replay. An arbitrary external operand
/// can have pointed into the source export, even when its historical spelling no longer exists.
enum XcodeResourceInputs {
    // Swift's driver and frontend accept both current and legacy names.
    static let swiftHeaderInputs: Set<String> = ["-import-bridging-header", "-import-objc-header",
        "-internal-import-bridging-header", "-import-pch", "-internal-import-pch"]

    final class ClangImporter {
        let derived: URL
        private(set) var onlySystemInputs = true

        init(derived: URL) { self.derived = derived }

        func record(_ compiler: String, _ arguments: [String], _ imports: [[String: Any]]) {
            guard onlySystemInputs else { return }
            onlySystemInputs = hasOnlySystemClangInputs(compiler: compiler, arguments: arguments, imports: imports, derived: derived)
        }
    }

    /// A Swift driver job can also compile C headers. XCBuild does not declare
    /// their transitive data operands (Clang's #embed is one example).
    static func hasOnlySystemClangInputs(compiler: String, arguments: [String], imports: [[String: Any]], derived: URL) -> Bool {
        let suffix = "/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc"
        guard !imports.isEmpty, compiler.hasSuffix(suffix), let sdkIndex = arguments.lastIndex(of: "-sdk"),
              sdkIndex + 1 < arguments.count else { return false }
        let developer = URL(fileURLWithPath: String(compiler.dropLast(suffix.count))).resolvingSymlinksInPath().path
        let sdk = URL(fileURLWithPath: arguments[sdkIndex + 1]).resolvingSymlinksInPath().path
        guard sdk.hasPrefix(developer + "/Platforms/"), let end = sdk.range(of: ".platform/Developer/SDKs/"),
              sdk.hasSuffix(".sdk") else { return false }
        let platform = String(sdk[..<end.lowerBound]) + ".platform/Developer/"
        let systemRoots = [platform, developer + "/Toolchains/XcodeDefault.xctoolchain/"]
        // An explicit include, precompiled header or filesystem overlay can
        // inject a project input even when every module map belongs to the SDK.
        // Clang accepts joined operands such as -includeHeader.h. Applying that
        // grammar to Swift options would misread Swift's -include-spi-symbols.
        var swift: [String] = [], clang: [String] = []
        var options = arguments.filter { $0 != "-Xfrontend" }.makeIterator()
        while let option = options.next() {
            if option == "-Xcc" {
                guard let forwarded = options.next() else { return false }
                if forwarded.hasPrefix("-Wp,") {
                    clang += forwarded.dropFirst(4).components(separatedBy: ",")
                } else { clang.append(forwarded) }
            } else { swift.append(option) }
        }
        guard swiftHeaderInputs.isDisjoint(with: swift), !swift.contains(where: { $0.hasPrefix("-vfsoverlay") }) else { return false }
        // Clang's long directory options use a separate or '=' operand. Other
        // joined --include spellings are forced headers (e.g. --includeFoo).
        let directories: [Substring: String] = ["--include-directory": "-I", "--include-directory-after": "-idirafter"]
        clang = clang.map { option in
            let parts = option.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let name = parts.first, let flag = directories[name] else { return option }
            return parts.count == 1 ? flag : flag + parts[1]
        }
        let clangInputs: Set<Substring> = ["-fmodule-map-file", "-fmodule-file", "-fmodule-map-file-home-is-cwd",
            "-fmodule-file-home-is-cwd", "--config", "--config-system-dir", "--config-user-dir", "-Xclang", "-chain-include"]
        let joinedClangInputs = ["-include", "--include", "-imacros", "--imacros", "-ivfsoverlay", "-vfsoverlay", "--vfsoverlay"]
        guard !clang.contains(where: { option in
            clangInputs.contains(option.prefix { $0 != "=" }) || joinedClangInputs.contains(where: option.hasPrefix)
        }) else { return false }
        // Even an SDK module map can pick up a project header through a
        // nonstandard Clang search path. Ordinary Xcode searches its products,
        // generated header maps and the platform SDK.
        let build = derived.resolvingSymlinksInPath().path + "/Build/"
        let searchRoots = systemRoots + [build + "Products/", build + "Intermediates.noindex/"]
        let searchFlags = ["-iframework", "-isystem", "-idirafter", "-iquote", "-Fsystem", "-Isystem", "-I", "-F"]
        for operands in [swift, clang] {
            for (index, argument) in operands.enumerated() {
                guard let flag = searchFlags.first(where: argument.hasPrefix) else { continue }
                let value = argument == flag ? operands.dropFirst(index + 1).first : String(argument.dropFirst(flag.count))
                guard let value, value.hasPrefix("/") else { return false }
                let path = URL(fileURLWithPath: value).resolvingSymlinksInPath().path + "/"
                guard searchRoots.contains(where: path.hasPrefix) else { return false }
            }
        }
        return imports.allSatisfy { entry in
            if entry["isBridgingHeaderDependency"] as? Bool == true { return false }
            guard entry["clangModulePath"] != nil || entry["clangModuleMapPath"] != nil else { return entry["modulePath"] is String }
            guard entry["clangModulePath"] is String, entry["modulePath"] == nil,
                  let map = entry["clangModuleMapPath"] as? String, map.hasPrefix("/") else { return false }
            let path = URL(fileURLWithPath: map).resolvingSymlinksInPath().path
            return systemRoots.contains(where: path.hasPrefix)
        }
    }

    struct Inventory {
        var paths: [String]
        var coverage: Coverage
    }

    enum Coverage: String, Codable, Sendable {
        case complete, nativeCompilation, unverifiedLinkCommand

        var uncertainty: String? {
            switch self {
            case .complete: return nil
            case .nativeCompilation: return "Native compilation can consume file contents outside the recorded preprocessor dependencies."
            case .unverifiedLinkCommand: return "The linker can consume inputs outside its dependency records through unverified arguments."
            }
        }
    }

    static func folded(_ path: String) -> String {
        path.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
    }

    static func path(_ value: String, relativeTo directory: String) -> String? {
        guard !value.isEmpty else { return nil }
        let absolute = value.hasPrefix("/") ? value : directory + "/" + value
        guard absolute.hasPrefix("/") else { return nil }
        var components = (absolute as NSString).pathComponents.filter { $0 != "/" && $0 != "." }
        // Collapsing .. across a symlink would need its build-time destination.
        guard !components.contains("..") else { return nil }
        if components.starts(with: ["private", "var"]) || components.starts(with: ["private", "tmp"]) {
            components.removeFirst()
        }
        return "/" + components.joined(separator: "/")
    }

    // These native tasks can legitimately have just ordering tokens in a successful build.
    private static let inputlessTools: Set<String> = ["auxiliary-file", "code-sign-task", "create-build-directory",
        "link-assetcatalog", "linker", "mkdir", "stale-file-removal"]

    /// Return the public SDK stub for this positive linker dependency. A macOS
    /// framework's dependency record can name the versioned file behind that stub.
    private static func sdkStub(for input: String, resolved: String, sdks: Set<String>) -> String? {
        guard input.hasSuffix(".tbd"), let sdk = sdks.first(where: { input.hasPrefix($0 + "/") }),
              resolved.hasPrefix(URL(fileURLWithPath: sdk).resolvingSymlinksInPath().standardizedFileURL.path + "/") else { return nil }
        let file = input as NSString
        if file.deletingLastPathComponent == sdk + "/usr/lib" { return input }
        let frameworks = sdk + "/System/Library/Frameworks/"
        guard input.hasPrefix(frameworks) else { return nil }
        let name = (file.lastPathComponent as NSString).deletingPathExtension
        let stub = frameworks + name + ".framework/" + file.lastPathComponent
        return URL(fileURLWithPath: stub).resolvingSymlinksInPath().standardizedFileURL.path == resolved ? stub : nil
    }

    static func collect(commands: [String: XcodeBuildEvidence.Command], root: URL, derived: URL, settings: Data,
                        fingerprints: [String: String], exportedFiles: [String: String], historical: Bool = false) throws -> Inventory? {
        guard let source = path(root.path, relativeTo: "/"), let build = path(derived.path, relativeTo: "/") else { return nil }
        // A directory operand may contain links that a processor follows. Only the
        // build's exported inventory can establish this during historical replay.
        let links = Set(exportedFiles.compactMap { $0.value.hasPrefix("symlink:") ? folded($0.key) : nil })
        let linkedDirectories = GitSourceTree.ancestorDirectories(of: links)
        let settings = try JSONDecoder().decode([XcodeBuildSettings].self, from: settings)
        let developers = Set(settings.compactMap { $0.buildSettings["DEVELOPER_DIR"] }.filter { $0.hasPrefix("/") }
            .compactMap { path($0, relativeTo: "/") })
        let sdkRoots = Set(settings.flatMap { target -> [String] in
            guard let developer = target.buildSettings["DEVELOPER_DIR"].flatMap({ path($0, relativeTo: "/") }) else { return [] }
            return [("PLATFORM_DIR", "/Platforms/", ".platform"), ("TOOLCHAIN_DIR", "/Toolchains/", ".xctoolchain")]
                .compactMap { key, container, suffix in
                    guard let directory = target.buildSettings[key].flatMap({ path($0, relativeTo: "/") }),
                          directory.hasPrefix(developer + container), directory.hasSuffix(suffix) else { return nil }
                    return directory + "/"
                }
        })
        let metadataTools = Set(developers.map { $0 + "/Toolchains/XcodeDefault.xctoolchain/usr/bin/appintentsmetadataprocessor" })
        let sdks = Set(settings.compactMap { target -> String? in
            guard let platform = target.buildSettings["PLATFORM_DIR"].flatMap({ path($0, relativeTo: "/") }),
                  sdkRoots.contains(platform + "/"),
                  let sdk = target.buildSettings["SDKROOT"].flatMap({ path($0, relativeTo: "/") }),
                  sdk.hasPrefix(platform + "/Developer/SDKs/"), sdk.hasSuffix(".sdk") else { return nil }
            return sdk
        })

        func inputs(_ command: XcodeBuildEvidence.Command) -> [String] {
            (command.inputs ?? []).filter { !($0.hasPrefix("<") && $0.hasSuffix(">")) }
        }
        func verifiedDependencies(_ command: XcodeBuildEvidence.Command) -> Data? {
            guard let deps = command.deps, deps.count == 1, let file = deps.first, let digest = fingerprints[file],
                  let data = try? Data(contentsOf: URL(fileURLWithPath: file)), XcodeGraphCache.digest(data) == digest else { return nil }
            return data
        }
        func workingDirectory(_ command: XcodeBuildEvidence.Command) -> String? {
            path(command.workingDirectory ?? source, relativeTo: source)
        }
        var compiled = Set<String>(), outputs = Set<String>(), linkFileLists = Set<String>()
        for command in commands.values where command.tool != "phony" {
            guard let working = workingDirectory(command) else { return nil }
            if command.tool == "swift-driver-compilation" {
                compiled.formUnion(inputs(command).compactMap { path($0, relativeTo: working) }.filter { $0.hasSuffix(".swift") })
            }
            for output in command.outputs ?? [] where !output.hasPrefix("<") {
                if let absolute = path(output, relativeTo: working) {
                    outputs.insert(absolute)
                    let objectList = command.tool == "auxiliary-file" && output.hasSuffix(".LinkFileList")
                    if absolute.hasPrefix(build + "/Build/Intermediates.noindex/"),
                       objectList || command.tool == "construct-stub-executor-input-file-list" {
                        linkFileLists.insert(output)
                    }
                }
            }
        }

        var result = Set<String>(), checkedPackages = Set<String>()
        let systemRoots = sdkRoots.union(["/System/Library/", "/usr/lib/"])
        var nativeCompilation = false, unverifiedLinkCommand = false
        var packagePins: [String: Set<String>]?
        let checkoutRoot = build + "/SourcePackages/checkouts/"
        let sourceComponents = (source as NSString).pathComponents
        for command in commands.values where command.tool != "phony" {
            guard let working = workingDirectory(command) else { return nil }
            let executable = command.args?.first.flatMap { path($0, relativeTo: working) }
            let swiftPrerequisites = command.tool == "swift-driver-compilation" || command.tool == "swift-driver-compilation-requirement" ||
                command.tool == "code-sign-task" || (command.tool == "shell" && executable.map(metadataTools.contains) == true)
            nativeCompilation = nativeCompilation || command.compilesNativeSource
            var operands = inputs(command)
            if command.tool == "shell" {
                // documentationEvidence already checks the identity of shell tools. A
                // resource invocation with only arguments has no audited data operands.
                if operands.isEmpty, !developers.contains(where: { executable == $0 + "/Toolchains/XcodeDefault.xctoolchain/usr/bin/clang-stat-cache" }) {
                    return nil
                }
            } else if command.tool == "linker" {
                guard developers.contains(where: { executable == $0 + "/Toolchains/XcodeDefault.xctoolchain/usr/bin/clang" }) else { return nil }
            } else {
                guard command.args?.isEmpty != false, !operands.isEmpty || inputlessTools.contains(command.tool) else { return nil }
            }
            var metalHeaders: String?
            if command.isLinkJob {
                let recorded = !historical && command.tool != "linker"
                var sdkStubs = Set<String>()
                if recorded {
                    guard command.depsStyle == "dependency-info", let data = verifiedDependencies(command), let output = XcodeLinkInputs.output(command.args ?? []),
                          let linked = XcodeLinkInputs.dependencies(data, primaryOutput: output,
                              declaredOutputs: Set((command.outputs ?? []).filter { $0.hasPrefix("/") })) else { return nil }
                    for input in linked {
                        if let prefix = systemRoots.first(where: input.hasPrefix) {
                            // XCTest framework paths can traverse .. inside the same SDK.
                            let opened = URL(fileURLWithPath: input).resolvingSymlinksInPath().standardizedFileURL.path
                            guard opened.hasPrefix(prefix) else { return nil }
                            if let stub = sdkStub(for: input, resolved: opened, sdks: sdks) { sdkStubs.insert(stub) }
                        } else { operands.append(input) }
                    }
                }
                if let explicit = XcodeLinkInputs.manifestOperands(command, fileLists: linkFileLists, build: build,
                    sdkRoots: sdkRoots, sdkStubs: sdkStubs) {
                    operands += explicit
                } else {
                    // ld can omit response files. Preserve its positive records even
                    // when the command cannot prove a negative.
                    guard recorded else { return nil }
                    unverifiedLinkCommand = true
                }
            } else if command.depsStyle == "makefile" || (command.isMetal && command.deps?.isEmpty == false) {
                guard command.depsStyle == "makefile", let data = verifiedDependencies(command),
                      let text = String(data: data, encoding: .utf8), let includes = XcodeBuildEvidence.makefileDependencies(text) else { return nil }
                operands += includes
                if let executable, executable.hasSuffix(".xctoolchain/usr/bin/metal") {
                    metalHeaders = String(executable.dropLast("bin/metal".count)) + "metal/"
                }
            }
            for operand in operands {
                guard let input = path(operand, relativeTo: working) else { return nil }
                // Signing and App Intents extraction also list the target's Swift sources
                // as prerequisites. A separate task consuming those bytes still counts.
                if swiftPrerequisites && compiled.contains(input) { continue }
                let components = (input as NSString).pathComponents
                if zip(components, sourceComponents).allSatisfy({ $0.caseInsensitiveCompare($1) == .orderedSame }) {
                    let relative = components.dropFirst(sourceComponents.count)
                    let file = relative.isEmpty ? "." : relative.joined(separator: "/")
                    if !links.isEmpty {
                        guard file != ".", !linkedDirectories.contains(folded(file)) else { return nil }
                        var ancestor: String? = folded(file)
                        while let current = ancestor {
                            if links.contains(current) { return nil }
                            ancestor = GitSourceTree.parent(of: current)
                        }
                    }
                    result.insert(file)
                    continue
                }
                if sdkRoots.contains(where: input.hasPrefix) || metalHeaders.map(input.hasPrefix) == true { continue }
                if input.hasPrefix(build + "/"), outputs.contains(input) { continue }
                guard input.hasPrefix(checkoutRoot) else { return nil }
                if checkedPackages.insert(input).inserted {
                    if packagePins == nil { packagePins = try pins(root: root, files: exportedFiles) }
                    guard let packagePins, try trackedPackageInput(String(input.dropFirst(checkoutRoot.count)),
                        checkouts: derived.appendingPathComponent("SourcePackages/checkouts"), pins: packagePins) else { return nil }
                }
            }
        }
        // Clang's preprocessor depfile proves positive inputs. It cannot
        // certify a negative: integrated assembly (e.g. .incbin) can read a
        // source even with -MD, and -MMD also omits system-classified headers.
        var coverage: Coverage = unverifiedLinkCommand ? .unverifiedLinkCommand : .complete
        if nativeCompilation { coverage = .nativeCompilation }
        return Inventory(paths: result.sorted(), coverage: coverage)
    }

    /// An input from a dependency may have no producer in XCBuild. Use the exported
    /// Package.resolved and Git's immutable tree to distinguish ordinary package data
    /// from a symlink or submodule, including inside a folder passed to a processor.
    private static func pins(root: URL, files: [String: String]) throws -> [String: Set<String>] {
        struct Resolution: Decodable {
            struct Pin: Decodable {
                struct State: Decodable { var revision: String? }
                var identity: String
                var state: State
            }
            var pins: [Pin]
        }
        var pins: [String: Set<String>] = [:]
        for (file, digest) in files where (file as NSString).lastPathComponent == "Package.resolved" {
            let bytes = try Data(contentsOf: root.appendingPathComponent(file))
            guard XcodeGraphCache.digest(bytes) == digest else { throw ImpactError("Unverified package resolution") }
            for pin in try JSONDecoder().decode(Resolution.self, from: bytes).pins {
                if let hash = pin.state.revision, [40, 64].contains(hash.utf8.count), hash.allSatisfy(\.isHexDigit) {
                    pins[pin.identity.lowercased(), default: []].insert(hash)
                }
            }
        }
        return pins
    }

    private static func trackedPackageInput(_ input: String, checkouts: URL, pins: [String: Set<String>]) throws -> Bool {
        let parts = (input as NSString).pathComponents
        guard let package = parts.first, let hashes = pins[package.lowercased()], hashes.count == 1, let revision = hashes.first else { return false }
        guard parts.count > 1 else { return false }
        let args = ["--no-replace-objects", "--literal-pathspecs", "ls-tree", "-rz", revision, "--", parts.dropFirst().joined(separator: "/")]
        let tree = try CommandRunner.run("git", args, at: checkouts.appendingPathComponent(package), allowFailure: true)
        let records = tree.stdout.split(separator: 0)
        return tree.status == 0 && !records.isEmpty && records.allSatisfy {
            $0.starts(with: "100644 blob ".utf8) || $0.starts(with: "100755 blob ".utf8)
        }
    }
}
