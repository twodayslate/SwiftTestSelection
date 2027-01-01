// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

/// Resolve only retained frameworks. System images remain platform-owned; no
/// retained search directory may replace a framework in the installed SDK.
/// Every reachable product is inspected, even when it has no test records.
final class LinkedTestingImageClosure {
    /// Only platform-owned metadata is cached across captures. Product images
    /// and loader environments are audited again for every configuration.
    private final class PlatformNames: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [[String]: Set<String>] = [:]

        func value(for directories: [URL], make: () -> Set<String>?) -> Set<String>? {
            let key = directories.map { $0.resolvingSymlinksInPath().path }
            lock.lock()
            defer { lock.unlock() }
            if let value = values[key] { return value }
            guard let value = make() else { return nil }
            values[key] = value
            return value
        }
    }
    private static let platformNamesCache = PlatformNames()
    let productsPath: String?
    let searchDirectories: [URL]
    let frameworkDirectories: [URL]
    let plainCases: [XCTestDiscoveryCase]
    let diagnostic: (String) -> Void
    let frameworkCopies: [String: String]
    let availabilityInputs: [String: LinkedAvailabilityInputs]
    private let objectIndex: LinkedObjectIndex
    private var visited = Set<URL>()
    private var checkedDirectories = Set<URL>()
    private var platformNames: Set<String>?
    private var resolvedLoads: [String: URL] = [:]
    private var imagePlatform: String?
    private var potentialFrameworks = Set<String>()
    private var reachedFrameworks = Set<String>()
    private var availabilitySymbols = Set<String>()
    private var sdkRuntimeDefinitions: [URL: Set<String>] = [:]
    private var definedSymbols: [URL: Set<String>] = [:]
    private var sealedDynamicInputs: [String: String] = [:]
    private var platformTestingLibraries: [String: Bool] = [:]

    init(productsPath: String?, searchDirectories: [URL], frameworkDirectories: [URL] = [], plainCases: [XCTestDiscoveryCase], frameworkCopies: [String: String] = [:], availabilityInputs: [String: LinkedAvailabilityInputs] = [:], objectIndex: LinkedObjectIndex = .init(), diagnostic: @escaping (String) -> Void = { _ in }) {
        self.productsPath = productsPath
        self.searchDirectories = searchDirectories
        self.frameworkDirectories = frameworkDirectories
        self.plainCases = plainCases
        self.frameworkCopies = frameworkCopies
        self.availabilityInputs = availabilityInputs
        self.objectIndex = objectIndex
        self.diagnostic = diagnostic
    }

    private func fail(_ reason: String) -> LinkedTestingRecords.Inventory? {
        diagnostic(reason)
        return nil
    }

    private func retained(_ url: URL) -> Bool {
        guard let productsPath, let root = XcodeResourceInputs.path(productsPath, relativeTo: ""),
              let requested = XcodeResourceInputs.path(url.path, relativeTo: ""), requested.hasPrefix(root + "/") else { return false }
        var ancestor = URL(fileURLWithPath: requested)
        while ancestor.path != root {
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: ancestor.path)) != nil { return false }
            ancestor.deleteLastPathComponent()
        }
        return XcodeResourceInputs.path(url.resolvingSymlinksInPath().path, relativeTo: "")?.hasPrefix(root + "/") == true
    }

    /// XCBuild copy commands name the framework directory, including when its
    /// binary lives under Versions/A rather than at the framework root.
    private func frameworkRoot(of image: URL) -> String? {
        var directory = image.deletingLastPathComponent()
        while directory.pathExtension != "framework", directory.path != "/" { directory.deleteLastPathComponent() }
        guard directory.pathExtension == "framework" else { return nil }
        return XcodeResourceInputs.path(directory.path, relativeTo: "")
    }

    private func frameworkNames(at image: URL, layout: String) -> Set<String>? {
        let platforms = ["1": "macosx", "7": "iphonesimulator", "8": "appletvsimulator",
                         "9": "watchsimulator", "12": "xrsimulator"]
        let fields = layout.split(separator: "\n").map { $0.split(whereSeparator: \.isWhitespace) }
        let names = fields.filter { $0.first == "platform" }.compactMap { $0.last.map(String.init) }
        guard names.count == 1, let name = names.first, let sdk = platforms[name],
              let output = try? CommandRunner.run("xcrun", ["--sdk", sdk, "--show-sdk-path"], at: image.deletingLastPathComponent()).text,
              let platform = try? CommandRunner.run("xcrun", ["--sdk", sdk, "--show-sdk-platform-path"], at: image.deletingLastPathComponent()).text else { return nil }
        let root = URL(fileURLWithPath: output.trimmingCharacters(in: .whitespacesAndNewlines))
        let selectedPlatform = URL(fileURLWithPath: platform.trimmingCharacters(in: .whitespacesAndNewlines))
        let directories = [root.appendingPathComponent("System/Library/Frameworks"), root.appendingPathComponent("System/Library/PrivateFrameworks"),
                           selectedPlatform.appendingPathComponent("Developer/Library/Frameworks")]
        return Self.platformNamesCache.value(for: directories) {
            var result = Set(["Testing.framework", "XCTest.framework"])
            for directory in directories {
                do { _ = try FileManager.default.contentsOfDirectory(atPath: directory.path) }
                catch let error as NSError {
                    if directory != directories[0], error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError { continue }
                    return nil
                }
                var unreadable = false
                guard let entries = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil,
                    errorHandler: { _, _ in unreadable = true; return false }) else { return nil }
                // Subframeworks can also be overridden through DYLD_FRAMEWORK_PATH.
                // Fold names because an ordinary macOS volume ignores their case.
                for case let entry as URL in entries {
                    if entry.pathExtension.lowercased() == "framework" { result.insert(entry.lastPathComponent) }
                    else if entry.pathExtension == "tbd" {
                        guard let stub = try? String(contentsOf: entry, encoding: .utf8) else { return nil }
                        result.formUnion(Self.frameworkNames(inStub: stub))
                    }
                }
                guard !unreadable else { return nil }
            }
            return Set(result.map(XcodeResourceInputs.folded))
        }
    }

    /// Reexports can name platform frameworks absent from the SDK directory tree.
    static func frameworkNames(inStub stub: String) -> Set<String> {
        let expression = try! NSRegularExpression(pattern: #"/([^/\s'"]+\.framework)/"#)
        return Set(expression.matches(in: stub, range: NSRange(stub.startIndex..., in: stub)).compactMap {
            Range($0.range(at: 1), in: stub).map { String(stub[$0]) }
        })
    }

    private func checkDirectory(_ directory: URL) -> Bool {
        guard retained(directory) else { diagnostic("Unverified loader search directory: " + directory.path); return false }
        if checkedDirectories.contains(directory) { return true }
        do {
            let entries = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).sorted { $0.path < $1.path }
            for entry in entries {
                let ext = entry.pathExtension
                if ext == "framework" {
                    guard let platformNames, !platformNames.contains(XcodeResourceInputs.folded(entry.lastPathComponent)), retained(entry) else {
                        diagnostic("Shadowing or unverified framework in loader search directory: " + entry.path)
                        return false
                    }
                    // A directory named *.framework need not actually be a framework.
                    var isDirectory: ObjCBool = false
                    guard FileManager.default.fileExists(atPath: entry.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                        diagnostic("Unknown loader product: " + entry.path); return false
                    }
                    guard let path = XcodeResourceInputs.path(entry.path, relativeTo: "") else { return false }
                    potentialFrameworks.insert(path)
                } else if !["app", "xctest", "swiftmodule", "dSYM", "a", "o", "bundle", "appex", "xctestrun", "plist"].contains(ext) &&
                            !["PackageFrameworks", "Frameworks", "_CodeSignature"].contains(entry.lastPathComponent) &&
                            !(ext.isEmpty && platformNames?.contains(XcodeResourceInputs.folded(entry.lastPathComponent + ".framework")) == false) {
                    diagnostic("Unknown loader product: " + entry.path); return false
                }
            }
            checkedDirectories.insert(directory)
            return true
        } catch let error as NSError {
            if error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError { return true }
            diagnostic("Unreadable loader search directory: " + directory.path)
            return false
        }
    }

    func records(_ image: URL, inheritedRPaths: [URL] = [], expectedInstallName: String? = nil) -> LinkedTestingRecords.Inventory? {
        let directory = image.deletingLastPathComponent()
        guard let digest = try? ArtifactFiles.digest(image), let bytes = try? FileHandle(forReadingFrom: image) else { return fail("Missing linked image: " + image.path) }
        let header = try? bytes.read(upToCount: 16)
        try? bytes.close()
        guard let header, header.count == 16, header.prefix(4) == Data([0xcf, 0xfa, 0xed, 0xfe]),
              expectedInstallName == nil || header[12..<16] == Data([6, 0, 0, 0]),
              let layout = try? CommandRunner.run("xcrun", ["otool", "-l", image.path], at: directory).text,
              layout.contains("cmd LC_SEGMENT_64") else { return fail("Unsupported linked image layout: " + image.path) }
        let layoutLines = layout.split(separator: "\n")
        let layoutFields = layoutLines.map { $0.split(whereSeparator: \.isWhitespace) }
        let platforms = layoutFields.filter { $0.first == "platform" }.compactMap { $0.last.map(String.init) }
        guard platforms.count == 1, let platform = platforms.first, imagePlatform == nil || imagePlatform == platform else {
            return fail("Missing or conflicting image platform: " + image.path)
        }
        imagePlatform = platform
        if platformNames == nil { platformNames = frameworkNames(at: image, layout: layout) }
        guard platformNames != nil else { return fail("Missing platform framework inventory: " + image.path) }
        guard searchDirectories.allSatisfy(checkDirectory) else { return nil }
        var paths: [URL] = []
        var loads: [String] = [], installNames: [String] = []
        func operand(_ block: String, key: String) -> String? {
            let lines = block.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            guard let line = lines.first(where: { $0.hasPrefix(key + " ") }),
                  let end = line.range(of: " (offset ", options: .backwards) else { return nil }
            return String(line.dropFirst(key.count + 1).prefix(upTo: end.lowerBound))
        }
        for block in layout.components(separatedBy: "Load command ").dropFirst() {
            let fields = block.split(separator: "\n").map { $0.split(whereSeparator: \.isWhitespace) }
            guard let command = fields.first(where: { $0.first == "cmd" })?.last else { return fail("Malformed load command: " + image.path) }
            if command == "LC_ID_DYLIB" {
                guard let name = operand(block, key: "name") else { return fail("Malformed image identity: " + image.path) }
                installNames.append(name)
            }
            if command == "LC_DYLD_ENVIRONMENT" { return fail("Unverified loader environment: " + image.path) }
            if command == "LC_RPATH" {
                guard let path = operand(block, key: "path") else { return fail("Malformed rpath: " + image.path) }
                if path == "/usr/lib/swift" || path == "@executable_path/Frameworks" { continue }
                let resolved: URL
                if path == "@loader_path" { resolved = directory }
                else if path.hasPrefix("@loader_path/") {
                    resolved = directory.appendingPathComponent(String(path.dropFirst("@loader_path/".count))).standardizedFileURL
                } else if path.hasPrefix("/") { resolved = URL(fileURLWithPath: path).standardizedFileURL }
                else { return fail("Unsupported rpath " + path + " in " + image.path) }
                // Only the ordinary sibling Frameworks traversal is modeled. A
                // symlink before another '..' would change POSIX resolution.
                if path.split(separator: "/").contains("..") && path != "@loader_path/../Frameworks" && path != "@loader_path/.." {
                    return fail("Unsupported rpath traversal " + path + " in " + image.path)
                }
                guard retained(directory), checkDirectory(resolved) else { return nil }
                paths.append(resolved)
            } else if ["LC_LOAD_DYLIB", "LC_LOAD_WEAK_DYLIB", "LC_REEXPORT_DYLIB", "LC_LOAD_UPWARD_DYLIB"].contains(command) {
                guard let path = operand(block, key: "name") else { return fail("Malformed linked load: " + image.path) }
                loads.append(path)
            } else if command == "LC_LAZY_LOAD_DYLIB" { return fail("Unsupported lazy image load: " + image.path) }
        }
        if let expectedInstallName, installNames != [expectedInstallName] {
            return fail("Mismatched framework install name in " + image.path)
        }
        if expectedInstallName != nil {
            guard let path = frameworkRoot(of: image) else {
                return fail("Unsupported framework layout: " + image.path)
            }
            reachedFrameworks.insert(path)
        }
        let rpaths = paths + inheritedRPaths
        var children: [(URL, String)] = []
        for load in loads {
            guard !load.split(separator: "/").contains("..") else { return fail("Unsupported load " + load + " in " + image.path) }
            if load.hasPrefix("/System/Library/") || load.hasPrefix("/usr/lib/") || LinkedTestingRecords.testingLibraries.contains(load) { continue }
            if load.hasPrefix("@rpath/_Testing_") || load.hasPrefix("@rpath/XCUIAutomation.framework/") {
                let verified = platformTestingLibraries[load] ?? LinkedTestingPlatformLibrary.verified(load, platform: platform, at: directory)
                platformTestingLibraries[load] = verified
                guard verified else { return fail("Unverified platform Testing overlay or automation library " + load + " in " + image.path) }
                continue
            }
            guard load.hasPrefix("@rpath/") else { return fail("Unsupported load " + load + " in " + image.path) }
            let suffix = String(load.dropFirst("@rpath/".count))
            let parts = suffix.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 2 || parts.count == 4, parts[0].hasSuffix(".framework"),
                  parts.last == parts[0].dropLast(".framework".count),
                  parts.count == 2 || (parts[1] == "Versions" && parts[2] == "A") else {
                return fail("Unsupported framework load " + load + " in " + image.path)
            }
            let directories = searchDirectories + rpaths
            guard directories.allSatisfy(checkDirectory) else { return nil }
            func candidates(_ directories: [URL]) -> Set<URL>? {
                let raw = directories.map { $0.appendingPathComponent(suffix) }.filter { FileManager.default.fileExists(atPath: $0.path) }
                guard raw.allSatisfy(retained) else { return nil }
                return Set(raw.map { $0.resolvingSymlinksInPath().standardizedFileURL })
            }
            // Library search paths can also supply a framework's bare binary.
            // Such an override lacks the bounded framework layout/provenance.
            guard !searchDirectories.contains(where: { FileManager.default.fileExists(atPath: $0.appendingPathComponent(String(parts.last!)).path) }),
                  let overrides = candidates(frameworkDirectories), let linked = candidates(rpaths), overrides.count <= 1 else {
                return fail("Escaping or ambiguous framework override " + load + " in " + image.path)
            }
            let child: URL
            if let override = overrides.first {
                child = override
                guard let source = frameworkRoot(of: override) else { return fail("Unsupported framework layout: " + override.path) }
                for other in linked where other != child {
                    guard let destination = frameworkRoot(of: other), frameworkCopies[destination] == source else {
                        return fail("Unverified shadowing framework load " + load + " in " + image.path)
                    }
                }
            } else {
                guard linked.count == 1, let only = linked.first else { return fail("Missing or ambiguous framework load " + load + " in " + image.path) }
                child = only
            }
            if let prior = resolvedLoads[load], prior != child { return fail("Conflicting framework resolution: " + load) }
            resolvedLoads[load] = child
            children.append((child, load))
        }
        if !visited.insert(image).inserted { return .init() }
        guard let undefined = try? CommandRunner.run("xcrun", ["nm", "-u", image.path], at: directory).text else {
            return fail("Missing imported-symbol inventory: " + image.path)
        }
        let loaders = Set(["_dlopen", "_dlsym", "_NSCreateObjectFileImageFromFile", "_NSLinkModule", "_CFBundleLoadExecutable", "_CFBundleLoadExecutableAndReturnError"])
        var lookupProtection: LinkedAvailabilityInputs.LookupProtection?
        for loader in undefined.split(separator: "\n").map({ $0.trimmingCharacters(in: .whitespaces) }).filter(loaders.contains).sorted() {
            let proofs = availabilityInputs.filter { XcodeResourceInputs.path($0.key, relativeTo: "") == XcodeResourceInputs.path(image.path, relativeTo: "") }
            if ["_dlsym", "_dlopen"].contains(loader), proofs.count == 1, let inputs = proofs.first?.value {
                do {
                    let linked = Set(children.compactMap { XcodeResourceInputs.path($0.0.path, relativeTo: "") })
                    let protection = try lookupProtection ?? inputs.lookupProtection(image: image, linkedImages: linked, objectIndex: objectIndex)
                    lookupProtection = protection
                    availabilitySymbols.formUnion(protection.symbols)
                    sdkRuntimeDefinitions[image] = protection.sdkDefinitions
                    for (path, digest) in inputs.files.sorted(by: { $0.key < $1.key }) {
                        guard let logical = XcodeResourceInputs.path(path, relativeTo: ""), linked.contains(logical) else { continue }
                        guard sealedDynamicInputs[logical].map({ $0 == digest }) ?? true else {
                            return fail("Conflicting sealed dynamic input: " + path)
                        }
                        sealedDynamicInputs[logical] = digest
                    }
                }
                catch { return fail("Unverified dynamic loading " + loader + " in " + image.path + ": " + String(describing: error)) }
            } else {
                return fail("Unverified dynamic loading " + loader + " in " + image.path + "; missing sealed caller/object proof")
            }
        }
        if !availabilityInputs.isEmpty {
            // Read the loader's exports, which remain relevant even if an
            // ordinary symbol table has been stripped.
            guard let exports = try? CommandRunner.run("xcrun", ["llvm-objdump", "--macho", "--exports-trie", image.path], at: directory).text,
                  exports.components(separatedBy: "\nExports trie:\n").count == 2,
                  let body = exports.components(separatedBy: "\nExports trie:\n").last else {
                return fail("Missing exported-symbol inventory: " + image.path)
            }
            var names = Set<String>()
            for line in body.split(separator: "\n") {
                let fields = line.split(whereSeparator: \.isWhitespace)
                guard fields.count >= 2, fields[0].hasPrefix("0x"), UInt64(fields[0].dropFirst(2), radix: 16) != nil,
                      fields[1].range(of: #"^_[A-Za-z_0-9.$]*$"#, options: .regularExpression) != nil else {
                    return fail("Unsupported exported-symbol record in " + image.path + ": " + line)
                }
                names.insert(String(fields[1]))
            }
            definedSymbols[image] = names
        }
        guard var inventory = LinkedTestingRecords.inspectImage(image, layout: layout, plainCases: plainCases, diagnostic: diagnostic) else { return nil }
        for (child, load) in children.sorted(by: { $0.0.path < $1.0.path }) {
            guard let other = records(child, inheritedRPaths: rpaths, expectedInstallName: load) else { return nil }
            guard inventory.records.isDisjoint(with: other.records) else { return fail("Duplicate linked registration in " + child.path) }
            inventory.formUnion(other)
        }
        guard (try? ArtifactFiles.digest(image)) == digest else { return fail("Linked image changed during inventory: " + image.path) }
        if expectedInstallName == nil {
            for (path, expected) in sealedDynamicInputs.sorted(by: { $0.key < $1.key }) {
                guard PackageClangInputs.regular(path),
                      (try? ArtifactFiles.digest(URL(fileURLWithPath: path))) == expected else {
                    return fail("Sealed dynamic input changed during inventory: " + path)
                }
            }
            for (product, symbols) in definedSymbols.sorted(by: { $0.key.path < $1.key.path }) {
                if let symbol = symbols.subtracting(sdkRuntimeDefinitions[product] ?? []).intersection(availabilitySymbols).sorted().first {
                    return fail("Interposed availability runtime symbol " + symbol + " in " + product.path)
                }
            }
            for framework in potentialFrameworks.sorted() where !reachedFrameworks.contains(framework) {
                let copiedFromReached = frameworkCopies[framework].map(reachedFrameworks.contains) == true
                let copiedToReached = frameworkCopies.contains { $0.value == framework && reachedFrameworks.contains($0.key) }
                guard copiedFromReached || copiedToReached else {
                    return fail("Unaccounted framework may override a platform load: " + framework)
                }
            }
        }
        return inventory
    }
}
