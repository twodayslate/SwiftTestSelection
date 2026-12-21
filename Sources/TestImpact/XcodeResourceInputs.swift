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
        private var modules: [String: ClangModuleInputs] = [:]
        private var resolvedHeaders: [String: String] = [:]
        private(set) var onlySystemInputs = true

        init(derived: URL) { self.derived = derived }

        func record(_ compiler: String, _ arguments: [String], _ imports: [[String: Any]]) {
            guard onlySystemInputs else { return }
            guard let roots = systemClangRoots(compiler: compiler, arguments: arguments, imports: imports, derived: derived) else {
                onlySystemInputs = false
                return
            }
            // The explicit map and the bytes of each PCM are part of the
            // compiler-input seal. An SDK module map alone cannot bound the
            // headers picked up by the preprocessor inside that module.
            let paths = Set(imports.compactMap { $0["clangModulePath"] as? String })
            let missing = paths.subtracting(modules.keys).sorted()
            for start in stride(from: 0, to: missing.count, by: 32) {
                let batch = Array(missing[start..<min(start + 32, missing.count)])
                let inspector = URL(fileURLWithPath: compiler).deletingLastPathComponent().appendingPathComponent("clang").path
                guard let output = try? CommandRunner.run(inspector, ["-module-file-info", "-x", "pcm"] + batch, at: derived),
                      let text = String(data: output.stdout, encoding: .utf8),
                      let info = ClangModuleInputs.parse(text, expected: Set(batch)) else {
                    onlySystemInputs = false
                    return
                }
                modules.merge(info) { saved, _ in saved }
            }
            let headers = Set(paths.flatMap { modules[$0]?.headers ?? [] })
            onlySystemInputs = paths.allSatisfy { modules[$0]?.imports.isSubset(of: paths) == true } &&
                headers.allSatisfy { isSystemHeader($0, roots: roots) }
        }

        private func isSystemHeader(_ path: String, roots: ClangSystemRoots) -> Bool {
            let resolved: String
            if let cached = resolvedHeaders[path] { resolved = cached }
            else {
                resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
                resolvedHeaders[path] = resolved
            }
            if let root = wrapperRoots.first(where: path.hasPrefix) {
                guard !path.split(separator: "/").contains("..") else { return false }
                // The capture helper links its lib directory to this exact
                // toolchain. Resolve the suffix on both sides of that mapping.
                let lib = roots.toolchain + "usr/lib"
                guard wrapperLibrary?.path == URL(fileURLWithPath: lib).resolvingSymlinksInPath().path else { return false }
                let header = URL(fileURLWithPath: lib).appendingPathComponent(String(path.dropFirst(root.count)))
                return resolved.hasPrefix(roots.toolchain) && header.resolvingSymlinksInPath().path == resolved
            }
            // A project path that points into Xcode today may have held
            // different bytes when this archived module was compiled.
            let original = path.hasPrefix(roots.compilerDeveloper + "/")
                ? roots.developer + path.dropFirst(roots.compilerDeveloper.count) : path
            return roots.containsTraversal(original) && roots.contains(resolved)
        }

        private var wrapper: URL { derived.deletingLastPathComponent().appendingPathComponent("SILCapture/wrapper") }

        private lazy var wrapperLibrary: URL? = {
            let lib = wrapper.appendingPathComponent("lib")
            guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: lib.path), target.hasPrefix("/") else { return nil }
            return URL(fileURLWithPath: target).resolvingSymlinksInPath()
        }()

        private lazy var wrapperRoots: [String] = {
            // Clang records the POSIX spelling, while Foundation can preserve /tmp.
            guard let physical = realpath(wrapper.path, nil) else { return [] }
            defer { free(physical) }
            return [wrapper.path + "/lib/", String(cString: physical) + "/lib/"]
        }()
    }

    struct ClangSystemRoots {
        let compilerDeveloper: String
        let developer: String
        let platform: String
        var toolchain: String { developer + "/Toolchains/XcodeDefault.xctoolchain/" }
        func contains(_ path: String) -> Bool { path.hasPrefix(platform) || path.hasPrefix(toolchain) }

        /// SDK headers can name sibling subframeworks through Headers/../.
        /// Check every traversed prefix with POSIX symlink semantics so a path
        /// cannot leave Xcode and return through a project-controlled symlink.
        func containsTraversal(_ path: String) -> Bool {
            guard let root = [platform, toolchain].first(where: path.hasPrefix) else { return false }
            guard path.split(separator: "/").contains("..") else { return true }
            var prefix = ""
            for component in path.split(separator: "/") {
                prefix += "/" + component
                guard prefix.count >= root.count - 1 else { continue }
                guard let actual = realpath(prefix, nil) else { return false }
                let inside = contains(String(cString: actual) + "/")
                free(actual)
                guard inside else { return false }
            }
            return true
        }
    }

    private struct ClangModuleInputs {
        var headers = Set<String>()
        var imports = Set<String>()
        var reportedOverlays = false

        static func parse(_ text: String, expected: Set<String>) -> [String: Self]? {
            var result: [String: Self] = [:], module: String?
            var inOverlayList = false
            let heading = "Information for module file '", input = "  Input file: ", imported = "  Imports module '"
            for line in text.split(separator: "\n") {
                // A PCM compiled with an overlay may serialize only the virtual
                // SDK filename for a header whose bytes came from the project.
                if inOverlayList && line.hasPrefix("      ") { return nil }
                inOverlayList = line == "    VFS overlay files:"
                if line.hasPrefix(heading) {
                    guard line.hasSuffix("':") else { return nil }
                    let path = String(line.dropFirst(heading.count).dropLast(2))
                    guard expected.contains(path), result[path] == nil else { return nil }
                    result[path] = Self()
                    module = path
                } else if line.hasPrefix(input) {
                    // Clang also labels project headers reached from system
                    // headers as [System]. Classify their recorded paths.
                    var path = line.dropFirst(input.count)
                    if path.hasSuffix(" [System]") { path = path.dropLast(" [System]".count) }
                    guard let module, path.first == "/" else { return nil }
                    result[module]?.headers.insert(String(path))
                } else if line.hasPrefix(imported) {
                    guard let module, let separator = line.range(of: "': ") else { return nil }
                    let path = line[separator.upperBound...]
                    guard path.first == "/" else { return nil }
                    result[module]?.imports.insert(String(path))
                } else if inOverlayList {
                    guard let module else { return nil }
                    result[module]?.reportedOverlays = true
                }
            }
            guard Set(result.keys) == expected, result.values.allSatisfy({ !$0.headers.isEmpty && $0.reportedOverlays }) else { return nil }
            return result
        }
    }

    /// A Swift driver job can also compile C headers. XCBuild does not declare
    /// their transitive data operands (Clang's #embed is one example).
    static func systemClangRoots(compiler: String, arguments: [String], imports: [[String: Any]], derived: URL) -> ClangSystemRoots? {
        let suffix = "/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc"
        guard !imports.isEmpty, compiler.hasSuffix(suffix), let sdkIndex = arguments.lastIndex(of: "-sdk"),
              sdkIndex + 1 < arguments.count else { return nil }
        let compilerDeveloper = String(compiler.dropLast(suffix.count))
        let developer = URL(fileURLWithPath: compilerDeveloper).resolvingSymlinksInPath().path
        let sdk = URL(fileURLWithPath: arguments[sdkIndex + 1]).resolvingSymlinksInPath().path
        guard sdk.hasPrefix(developer + "/Platforms/"), let end = sdk.range(of: ".platform/Developer/SDKs/"),
              sdk.hasSuffix(".sdk") else { return nil }
        let platform = String(sdk[..<end.lowerBound]) + ".platform/Developer/"
        let roots = ClangSystemRoots(compilerDeveloper: compilerDeveloper, developer: developer, platform: platform)
        // An explicit include, precompiled header or filesystem overlay can
        // inject a project input even when every module map belongs to the SDK.
        // Clang accepts joined operands such as -includeHeader.h. Applying that
        // grammar to Swift options would misread Swift's -include-spi-symbols.
        var swift: [String] = [], clang: [String] = []
        var options = arguments.filter { $0 != "-Xfrontend" }.makeIterator()
        while let option = options.next() {
            if option == "-Xcc" {
                guard let forwarded = options.next() else { return nil }
                if forwarded.hasPrefix("-Wp,") {
                    clang += forwarded.dropFirst(4).components(separatedBy: ",")
                } else { clang.append(forwarded) }
            } else { swift.append(option) }
        }
        guard swiftHeaderInputs.isDisjoint(with: swift), !swift.contains(where: { $0.hasPrefix("-vfsoverlay") }) else { return nil }
        // Clang's long directory options use a separate or '=' operand. Other
        // joined --include spellings are forced headers (e.g. --includeFoo).
        let directories: [Substring: String] = ["--include-directory": "-I", "--include-directory-after": "-idirafter"]
        clang = clang.map { option in
            let parts = option.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let name = parts.first, let flag = directories[name] else { return option }
            return parts.count == 1 ? flag : flag + parts[1]
        }
        // Xcode emits an all-product-headers overlay even for projects with no
        // exported headers. A sealed empty overlay cannot redirect an input.
        // Other overlays, including one that changes fallthrough, stay opaque.
        var filtered: [String] = [], cursor = 0
        while cursor < clang.count {
            if clang[cursor] == "-ivfsoverlay" {
                guard cursor + 1 < clang.count, emptyClangOverlay(clang[cursor + 1], derived: derived) else { return nil }
                cursor += 2
            } else {
                filtered.append(clang[cursor]); cursor += 1
            }
        }
        clang = filtered
        // With -remap-file the PCM can name an SDK header even though Clang
        // read project bytes. An unexpanded response file can supply the same option.
        let clangInputs: Set<Substring> = ["-fmodule-map-file", "-fmodule-file", "-fmodule-map-file-home-is-cwd",
            "-fmodule-file-home-is-cwd", "--config", "--config-system-dir", "--config-user-dir", "-Xclang", "-chain-include", "-remap-file"]
        let joinedClangInputs = ["-include", "--include", "-imacros", "--imacros", "-ivfsoverlay", "-vfsoverlay", "--vfsoverlay"]
        guard !clang.contains(where: { option in
            option.hasPrefix("@") || clangInputs.contains(option.prefix { $0 != "=" }) || joinedClangInputs.contains(where: option.hasPrefix)
        }) else { return nil }
        // Even an SDK module map can pick up a project header through a
        // nonstandard Clang search path. Ordinary Xcode searches its products,
        // generated header maps and the platform SDK.
        let build = derived.resolvingSymlinksInPath().path + "/Build/"
        let searchRoots = [roots.platform, roots.toolchain, build + "Products/", build + "Intermediates.noindex/"]
        let searchFlags = ["-iframework", "-isystem", "-idirafter", "-iquote", "-Fsystem", "-Isystem", "-I", "-F"]
        for operands in [swift, clang] {
            for (index, argument) in operands.enumerated() {
                guard let flag = searchFlags.first(where: argument.hasPrefix) else { continue }
                let value = argument == flag ? operands.dropFirst(index + 1).first : String(argument.dropFirst(flag.count))
                guard let value, value.hasPrefix("/") else { return nil }
                let path = URL(fileURLWithPath: value).resolvingSymlinksInPath().path + "/"
                guard searchRoots.contains(where: path.hasPrefix) else { return nil }
            }
        }
        let systemMaps = imports.allSatisfy { entry in
            if entry["isBridgingHeaderDependency"] as? Bool == true { return false }
            guard entry["clangModulePath"] != nil || entry["clangModuleMapPath"] != nil else { return entry["modulePath"] is String }
            guard entry["clangModulePath"] is String, entry["modulePath"] == nil,
                  let map = entry["clangModuleMapPath"] as? String, map.hasPrefix("/") else { return false }
            let path = URL(fileURLWithPath: map).resolvingSymlinksInPath().path
            return roots.contains(path)
        }
        return systemMaps ? roots : nil
    }

    private static func emptyClangOverlay(_ path: String, derived: URL) -> Bool {
        let file = URL(fileURLWithPath: path).standardizedFileURL
        let generated = derived.appendingPathComponent("Build/Intermediates.noindex").standardizedFileURL
        let logical = generated.path + "/", physical = generated.resolvingSymlinksInPath().path + "/"
        // A repository overlay could have redirected historical inputs even
        // when its current contents are empty. Only generated build overlays
        // qualify; ordinary source/build-input comparison still applies.
        guard path.hasPrefix("/"), file.path.hasPrefix(logical) || file.path.hasPrefix(physical),
              file.resolvingSymlinksInPath().path.hasPrefix(physical),
              let data = try? Data(contentsOf: file),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(object.keys).isSubset(of: ["version", "roots", "case-sensitive"]),
              let value = try? JSONDecoder().decode(EmptyClangOverlay.self, from: data),
              value.version == 0, value.roots.isEmpty else { return false }
        if let sensitivity = object["case-sensitive"] {
            return sensitivity is Bool || ["true", "false"].contains(sensitivity as? String ?? "")
        }
        return true
    }

    private struct EmptyClangOverlay: Decodable {
        var version: Int
        var roots: [String]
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
                        fingerprints: [String: String], exportedFiles: [String: String], historical: Bool = false,
                        diagnostic: (String) -> Void = { _ in }) throws -> Inventory? {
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
        var hostSDKs: [String: String] = [:]
        func hostSDK(_ command: XcodeBuildEvidence.Command) -> String? {
            guard command.isLinkJob, command.tool == "shell", let args = command.args,
                  let compiler = args.first,
                  let driver = ["swiftc", "clang", "clang++"].first(where: { compiler.hasSuffix("/Toolchains/XcodeDefault.xctoolchain/usr/bin/" + $0) }),
                  let developer = developers.first(where: { compiler == $0 + "/Toolchains/XcodeDefault.xctoolchain/usr/bin/" + driver }),
                  args.filter({ $0 == "-sdk" || $0 == "-isysroot" }).count == 1,
                  let index = args.firstIndex(of: driver == "swiftc" ? "-sdk" : "-isysroot"), index + 1 < args.count,
                  args.filter({ $0 == "-target" }).count == 1, let target = args.firstIndex(of: "-target"), target + 1 < args.count,
                  args[target + 1].range(of: #"^(arm64|x86_64)-apple-macosx?[0-9]+(\.[0-9]+){0,2}$"#, options: .regularExpression) != nil,
                  let sdk = path(args[index + 1], relativeTo: ""),
                  sdk.hasPrefix(developer + "/Platforms/MacOSX.platform/Developer/SDKs/"), sdk.hasSuffix(".sdk") else { return nil }
            let installed: String
            if let cached = hostSDKs[developer] { installed = cached }
            else {
                guard let output = try? CommandRunner.run("/usr/bin/env", ["DEVELOPER_DIR=" + developer, "/usr/bin/xcrun",
                    "--sdk", "macosx", "--show-sdk-path"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
                installed = URL(fileURLWithPath: output).resolvingSymlinksInPath().path
                hostSDKs[developer] = installed
            }
            let platform = developer + "/Platforms/MacOSX.platform/"
            guard installed == URL(fileURLWithPath: sdk).resolvingSymlinksInPath().path,
                  installed.hasPrefix(URL(fileURLWithPath: platform).resolvingSymlinksInPath().path + "/"),
                  FileManager.default.isExecutableFile(atPath: compiler),
                  URL(fileURLWithPath: compiler).resolvingSymlinksInPath().path.hasPrefix(
                    URL(fileURLWithPath: developer + "/Toolchains/XcodeDefault.xctoolchain").resolvingSymlinksInPath().path + "/") else { return nil }
            return sdk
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
        var nativeCompilation = false, unverifiedLinkCommand = false
        var packagePins: [String: Set<String>]?
        let checkoutRoot = build + "/SourcePackages/checkouts/"
        let sourceComponents = (source as NSString).pathComponents
        for key in commands.keys.sorted() {
            let command = commands[key]!
            if command.tool == "phony" { continue }
            var accepted = false
            var problem = "Unsupported task inputs or command"
            defer { if !accepted { diagnostic("Xcode task " + key + ": " + problem) } }
            guard let working = workingDirectory(command) else { return nil }
            var commandRoots = sdkRoots, commandSDKs = sdks
            if let sdk = hostSDK(command) {
                let canonicalSDK = URL(fileURLWithPath: sdk).resolvingSymlinksInPath().path
                commandSDKs.formUnion([sdk, canonicalSDK])
                let platform = String(sdk.prefix(upTo: sdk.range(of: "/Developer/SDKs/")!.lowerBound))
                commandRoots.formUnion([sdk + "/", canonicalSDK + "/", platform + "/Developer/Library/", platform + "/Developer/usr/"])
            }
            let systemRoots = commandRoots.union(["/System/Library/", "/usr/lib/"])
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
                    problem = "Missing, changed or malformed linker dependency records: " + (command.deps ?? []).joined(separator: ", ")
                    guard command.depsStyle == "dependency-info", let data = verifiedDependencies(command), let output = XcodeLinkInputs.output(command.args ?? []),
                          let linked = XcodeLinkInputs.dependencies(data, primaryOutput: output,
                              declaredOutputs: Set((command.outputs ?? []).filter { $0.hasPrefix("/") })) else { return nil }
                    for input in linked {
                        problem = "Unverified linker dependency input: " + input
                        if let prefix = systemRoots.first(where: input.hasPrefix) {
                            // XCTest framework paths can traverse .. inside the same SDK.
                            let opened = URL(fileURLWithPath: input).resolvingSymlinksInPath().standardizedFileURL.path
                            let trusted = URL(fileURLWithPath: prefix).resolvingSymlinksInPath().standardizedFileURL.path + "/"
                            guard opened.hasPrefix(trusted) else { return nil }
                            if let stub = sdkStub(for: input, resolved: opened, sdks: commandSDKs) { sdkStubs.insert(stub) }
                        } else { operands.append(input) }
                    }
                }
                if let explicit = XcodeLinkInputs.manifestOperands(command, fileLists: linkFileLists, build: build,
                    sdkRoots: commandRoots, sdkStubs: sdkStubs, hasDependencyRecords: recorded, diagnostic: { problem = $0 }) {
                    operands += explicit
                } else {
                    // ld can omit response files. Preserve its positive records even
                    // when the command cannot prove a negative.
                    guard recorded else { return nil }
                    diagnostic("Xcode task " + key + ": " + problem)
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
                problem = "Unverified input: " + operand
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
                if let trusted = commandRoots.first(where: input.hasPrefix) {
                    let actual = URL(fileURLWithPath: input).resolvingSymlinksInPath().path
                    guard actual.hasPrefix(URL(fileURLWithPath: trusted).resolvingSymlinksInPath().path + "/") else { return nil }
                    continue
                }
                if metalHeaders.map(input.hasPrefix) == true { continue }
                if input.hasPrefix(build + "/"), outputs.contains(input) { continue }
                guard input.hasPrefix(checkoutRoot) else { return nil }
                if checkedPackages.insert(input).inserted {
                    if packagePins == nil { packagePins = try pins(root: root, files: exportedFiles) }
                    guard let packagePins, try trackedPackageInput(String(input.dropFirst(checkoutRoot.count)),
                        checkouts: derived.appendingPathComponent("SourcePackages/checkouts"), pins: packagePins) else { return nil }
                }
            }
            accepted = true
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
