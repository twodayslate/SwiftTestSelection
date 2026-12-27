// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

/// This proof is optional. A final symbol name alone never authorizes a lookup.
/// The capture helper seals the selected link objects, runtime archive, map and
/// invocation before analysis; the final image supplies the actual caller sites.
struct LinkedAvailabilityInputs: Codable, Sendable {
    var map: String
    var arguments: [String]
    var files: [String: String]
    var resolutions: [String: String]? = nil
    var failure: String? = nil

    private func driverContext() throws -> (toolchain: String, sdkFlag: String) {
        guard let compiler = arguments.first,
              let driver = ["clang", "swiftc"].first(where: {
                  compiler.hasSuffix("/Toolchains/XcodeDefault.xctoolchain/usr/bin/" + $0)
              }), let end = compiler.range(of: "/usr/bin/" + driver, options: .backwards) else {
            throw ImpactError("Availability runtime proof: unsupported selected link driver")
        }
        let file = URL(fileURLWithPath: compiler).resolvingSymlinksInPath()
        let directory = URL(fileURLWithPath: compiler).deletingLastPathComponent().resolvingSymlinksInPath()
        guard file.deletingLastPathComponent() == directory, PackageClangInputs.regular(file.path),
              let digest = files[file.path], try ArtifactFiles.digest(file) == digest else {
            throw ImpactError("Availability runtime proof: missing or substituted selected link driver")
        }
        return (String(compiler[..<end.lowerBound]), driver == "swiftc" ? "-sdk" : "-isysroot")
    }

    func failure(image: URL) -> String? {
        do { _ = try protectedSymbols(image: image); return nil }
        catch { return String(describing: error) }
    }

    /// Replay must check the original path, including components removed by '..'.
    func verifyPlatformResolutions() throws {
        guard let resolutions, !resolutions.isEmpty else { return }
        guard let compiler = arguments.first, compiler.hasPrefix("/"),
              let driver = ["clang", "swiftc"].first(where: { compiler.hasSuffix("/Toolchains/XcodeDefault.xctoolchain/usr/bin/" + $0) }),
              arguments.filter({ $0 == "-isysroot" || $0 == "-sdk" }).count == 1,
              let index = arguments.firstIndex(of: driver == "swiftc" ? "-sdk" : "-isysroot"), index + 1 < arguments.count,
              let developerEnd = compiler.range(of: "/Toolchains/") else {
            throw ImpactError("Availability runtime proof: missing selected platform for link resolution")
        }
        let developer = String(compiler[..<developerEnd.lowerBound]), sdk = arguments[index + 1]
        let prefix = developer + "/Platforms/"
        guard sdk.hasPrefix(prefix),
              sdk.dropFirst(prefix.count).range(of: #"^[^/]+\.platform/Developer/SDKs/[^/]+\.sdk$"#, options: .regularExpression) != nil,
              let end = sdk.range(of: ".platform/") else {
            throw ImpactError("Availability runtime proof: SDK differs from selected Xcode platform")
        }
        let platform = String(sdk[..<end.upperBound])
        let expectedAlias = platform + "Developer/Library/Frameworks/XCTest.framework/../../PrivateFrameworks//XCTestCore.framework/XCTestCore"
        let expectedTarget = platform + "Developer/Library/PrivateFrameworks/XCTestCore.framework/XCTestCore"
        for (alias, target) in resolutions {
            guard alias == expectedAlias, target == expectedTarget, files[target] != nil,
                  PackageClangInputs.regular(target) else { throw ImpactError("Availability runtime proof: unverified platform link resolution " + alias) }
            guard try ArtifactFiles.digest(URL(fileURLWithPath: target)) == files[target] else { throw ImpactError("Availability runtime proof: substituted platform link target " + target) }
            // Foundation normalizes '..' eagerly. Check the removed framework
            // component explicitly before accepting the sealed canonical target.
            let framework = platform + "Developer/Library/Frameworks/XCTest.framework"
            var component = URL(fileURLWithPath: framework)
            while component.path != "/" {
                guard (try? FileManager.default.destinationOfSymbolicLink(atPath: component.path)) == nil,
                      (try? component.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { throw ImpactError("Availability runtime proof: redirected platform link component " + component.path) }
                component.deleteLastPathComponent()
            }
            guard let resolved = realpath(alias, nil) else { throw ImpactError("Availability runtime proof: missing platform link resolution " + alias) }
            defer { free(resolved) }
            guard String(cString: resolved) == target else { throw ImpactError("Availability runtime proof: changed platform link resolution " + alias) }
        }
    }

    /// Verify the exception and identify the SDK symbols that no product image
    /// may replace, including names resolved indirectly by the runtime itself.
    struct LookupProtection {
        var symbols: Set<String>
        var sdkDefinitions: Set<String>
    }

    func protectedSymbols(image: URL, linkedImages: Set<String> = []) throws -> Set<String> {
        try lookupProtection(image: image, linkedImages: linkedImages).symbols
    }

    func lookupProtection(image: URL, linkedImages: Set<String> = []) throws -> LookupProtection {
        func reject(_ reason: String) -> ImpactError { ImpactError("Availability runtime proof: " + reason) }
        if let failure { throw reject("capture omitted image: " + failure) }
        let driver = try driverContext()
        guard files[map] != nil, files.keys.contains(where: { XcodeResourceInputs.path($0, relativeTo: "") == XcodeResourceInputs.path(image.path, relativeTo: "") }),
              !arguments.contains(where: { ["-alias", "-interposable", "-interposable_list", "-reexport_library", "-reexport-l", "-dylib_file", "-flat_namespace", "-undefined", "-U"].contains($0) || $0.hasPrefix("-Wl,-alias") }) else {
            throw reject("missing or unsupported sealed link invocation for " + image.path)
        }
        let toolchain = driver.toolchain
        var words: [String] = [], cursor = 0
        while cursor < arguments.count {
            let word = arguments[cursor]
            if word == "-Xlinker" || word == "-Xclang-linker" {
                cursor += 1
                guard cursor < arguments.count else { throw reject("incomplete linker forwarding") }
                words.append(arguments[cursor])
            } else if word.hasPrefix("-Wl,") { words += word.dropFirst(4).components(separatedBy: ",") }
            else { words.append(word) }
            cursor += 1
        }
        guard !words.contains(where: { $0.hasPrefix("-alias") || $0.hasPrefix("-interpos") || $0.hasPrefix("-reexport") }),
              words.filter({ $0 == "-isysroot" || $0 == "-sdk" }).count == 1,
              let sdkIndex = words.firstIndex(of: driver.sdkFlag), sdkIndex + 1 < words.count else { throw reject("unsupported linker transformations or SDK") }
        var sections = Set<String>()
        var sectionInputs: [String: String] = [:]
        for index in words.indices where words[index] == "-sectcreate" {
            guard index + 3 < words.count, words[index + 1] == "__TEXT",
                  ["__entitlements", "__ents_der"].contains(words[index + 2]),
                  sections.insert(words[index + 2]).inserted else {
                throw reject("unsupported or duplicate embedded linker section")
            }
            let path = words[index + 3]
            guard path.hasPrefix("/"), sectionInputs[path] == nil else { throw reject("ambiguous embedded linker section input " + path) }
            sectionInputs[path] = words[index + 2]
        }
        let sdk = words[sdkIndex + 1]
        let developer = toolchain.components(separatedBy: "/Toolchains/")[0]
        guard sdk.hasPrefix(developer + "/Platforms/"),
              sdk.dropFirst((developer + "/Platforms/").count).range(of: #"^[^/]+\.platform/Developer/SDKs/[^/]+\.sdk$"#, options: .regularExpression) != nil else {
            throw reject("SDK differs from selected Xcode platform")
        }
        let lists = Set(files.keys.filter { $0.hasSuffix(".LinkFileList") })
        // swiftc's @file is a general response file. Accept only the sealed
        // Xcode object-list form, never options hidden behind its suffix.
        for argument in arguments.dropFirst() where argument.hasPrefix("@/") {
            let path = String(argument.dropFirst())
            guard lists.contains(path), PackageClangInputs.regular(path),
                  let digest = files[path], try ArtifactFiles.digest(URL(fileURLWithPath: path)) == digest else {
                throw reject("missing or substituted Swift link response file " + path)
            }
            let objects = try XcodeSourceFileList.parse(String(contentsOfFile: path, encoding: .utf8))
            guard !objects.isEmpty, objects.allSatisfy({
                $0.hasPrefix("/") && ($0.hasSuffix(".o") || $0.hasSuffix(".a")) && files[$0] != nil
            }) else { throw reject("unsupported Swift link response operands in " + path) }
        }
        let commandData = try JSONSerialization.data(withJSONObject: ["tool": "shell", "args": arguments,
            "inputs": Array(lists), "outputs": [image.path, map]])
        let command = try JSONDecoder().decode(XcodeBuildEvidence.Command.self, from: commandData)
        let logicalImage = XcodeResourceInputs.path(image.path, relativeTo: "")!
        let build = logicalImage.range(of: "/Build/Products/").map { String(logicalImage[..<$0.lowerBound]) } ?? URL(fileURLWithPath: logicalImage).deletingLastPathComponent().path
        let platform = sdk.range(of: ".platform/").map { String(sdk[..<$0.upperBound]) } ?? sdk + "/"
        let platformImages: Set<String> = [platform + "Developer/Library/Frameworks/Testing.framework/Testing",
            platform + "Developer/Library/Frameworks/XCTest.framework/XCTest", platform + "Developer/usr/lib/libXCTestSwiftSupport.dylib",
            platform + "Developer/Library/Frameworks/XCUIAutomation.framework/XCUIAutomation",
            platform + "Developer/Library/PrivateFrameworks/XCTestCore.framework/XCTestCore"]
        try verifyPlatformResolutions()
        func resolvedObject(_ value: String) -> String {
            let path = value.range(of: ".a(").map { String(value[..<$0.lowerBound]) + ".a" } ?? value
            return resolutions?[path] ?? path
        }
        let stubPattern = try NSRegularExpression(pattern: #"(?m)^\[\s*[0-9]+\]\s+(/[^\n]+\.tbd)$"#)
        let mapText = try String(contentsOfFile: map, encoding: .utf8)
        let stubs = Set(stubPattern.matches(in: mapText, range: NSRange(mapText.startIndex..., in: mapText)).map { String(mapText[Range($0.range(at: 1), in: mapText)!]) })
        guard let explicitInputs = XcodeLinkInputs.manifestOperands(command, fileLists: lists, build: build,
            sdkRoots: [platform, toolchain + "/"], sdkStubs: stubs, hasDependencyRecords: false) else {
            throw reject("unsupported linker arguments in " + map)
        }
        for input in explicitInputs where files[input] == nil && !input.hasPrefix(platform) && !input.hasPrefix(toolchain + "/") {
            throw reject("unsealed link object/input " + input)
        }

        for (path, digest) in files.sorted(by: { $0.key < $1.key }) {
            guard PackageClangInputs.regular(path), try ArtifactFiles.digest(URL(fileURLWithPath: path)) == digest else { throw reject("missing, substituted or symlinked object/input " + path) }
        }
        for (path, section) in sectionInputs {
            guard files[path] != nil, PackageClangInputs.regular(path),
                  LinkedEntitlementSections.isMetadata(try Data(contentsOf: URL(fileURLWithPath: path)), section: section) else {
                throw reject("unsealed or non-data embedded linker section " + path)
            }
        }
        let text = try String(contentsOfFile: map, encoding: .utf8)
        guard text.components(separatedBy: "\n").filter({ $0.hasPrefix("# Path: ") }).map({ XcodeResourceInputs.path(String($0.dropFirst("# Path: ".count)), relativeTo: "") }) == [XcodeResourceInputs.path(image.path, relativeTo: "")], text.contains("# Arch: arm64\n") else { throw reject("mismatched map/image architecture: " + map) }
        let pattern = try NSRegularExpression(pattern: #"^\[\s*([0-9]+)\]\s+(.+)$"#, options: .anchorsMatchLines)
        var objects: [String: String] = [:], runtimeID: String?, runtimePath: String?
        guard let start = text.range(of: "# Object files:\n"), let endObjects = text.range(of: "# Sections:\n", range: start.upperBound..<text.endIndex) else { throw reject("missing link object inventory: " + map) }
        let objectText = String(text[start.upperBound..<endObjects.lowerBound])
        for match in pattern.matches(in: objectText, range: NSRange(objectText.startIndex..., in: objectText)) {
            let id = String(objectText[Range(match.range(at: 1), in: objectText)!])
            let value = String(objectText[Range(match.range(at: 2), in: objectText)!])
            guard objects[id] == nil else { throw reject("duplicate link object " + id) }
            objects[id] = value
            if value == "linker synthesized" { continue }
            if value.hasPrefix("/usr/lib/") || value.hasPrefix("/System/Library/") || value.hasSuffix(".tbd") { continue }
            let path = resolvedObject(value)
            guard files[path] != nil else { throw reject("unsealed link object " + value) }
            if value.hasSuffix("(os_version_check.c.o)"), path.hasPrefix(toolchain + "/usr/lib/clang/"),
               path.range(of: #"/clang/[0-9]+(?:\.[0-9]+)*/lib/darwin/libclang_rt\.(iossim|osx|tvossim|watchossim|xrossim)\.a$"#, options: .regularExpression) != nil {
                guard runtimeID == nil else { throw reject("ambiguous availability runtime object " + value) }
                runtimeID = id; runtimePath = path
            }
        }
        guard Set(resolutions?.keys.map { $0 } ?? []).isSubset(of: Set(objects.values)) else { throw reject("unused platform link resolution") }
        let disassembly = try CommandRunner.run("xcrun", ["llvm-objdump", "--macho", "--disassemble", "--no-show-raw-insn", image.path],
            at: image.deletingLastPathComponent(), streamOutput: true).text
        let compatibility = try LinkedSwift56Lookups.inspect(image: image, toolchain: toolchain, sdk: sdk,
            objects: objects, map: text, files: files, disassembly: disassembly)
        var protected = compatibility.protected
        if let runtimePath {
            let runtimeMember = runtimePath + "(os_version_check.c.o):"
            let strings = try CommandRunner.run("xcrun", ["llvm-objdump", "--macho", "--arch=arm64", "--section=__cstring", runtimePath], at: image.deletingLastPathComponent()).text
            let blocks = strings.components(separatedBy: runtimeMember)
            guard blocks.count == 2, let contents = blocks.last?.components(separatedBy: runtimePath + "(").first,
                  contents.contains("Contents of (__TEXT,__cstring) section") else { throw reject("missing runtime lookup-name inventory in " + runtimeMember) }
            for line in contents.components(separatedBy: "\n") {
                let fields = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
                guard fields.count == 2, UInt64(fields[0], radix: 16) != nil else { continue }
                let name = String(fields[1]).trimmingCharacters(in: .whitespaces)
                if name.range(of: #"^[A-Za-z_][A-Za-z_0-9]*$"#, options: .regularExpression) != nil { protected.insert("_" + name) }
            }
        }
        // Inspect every static input, including all members of a named archive.
        // A package object using dlsym remains a blocker even alongside availability.
        var checked = Set<String>(), runtimeLookup = false
        var objectSymbols: [(String, String)] = []
        for value in objects.values.sorted() {
            if value == "linker synthesized" || value.hasPrefix("/usr/lib/") || value.hasPrefix("/System/Library/") || value.hasSuffix(".tbd") { continue }
            let path = resolvedObject(value)
            guard checked.insert(path).inserted else { continue }
            // These sealed Xcode test libraries are dynamic dependencies. Their
            // loader identities are independently checked by the image closure.
            if platformImages.contains(path) { continue }
            // A sealed package framework is also a dynamic dependency, rather
            // than a static object merged into this image. Only the enclosing
            // loader audit can supply its exact resolved identity. That audit
            // recursively inspects the image and rechecks its sealed bytes.
            if let logical = XcodeResourceInputs.path(path, relativeTo: ""), linkedImages.contains(logical) { continue }
            if sectionInputs[path] != nil { continue }
            guard path.hasSuffix(".o") || path.hasSuffix(".a") else { throw reject("unsupported code input " + value) }
            let symbols = try CommandRunner.run("xcrun", ["nm", "-arch", "arm64", "-A", "-m", path],
                at: image.deletingLastPathComponent(), waitForTerminationSignal: true).text
            guard !symbols.isEmpty else { throw reject("missing object symbol inventory " + value) }
            objectSymbols.append((path, symbols))
            if path == runtimePath {
                for line in symbols.components(separatedBy: "\n") where line.contains(":os_version_check.c.o:") && line.contains("(undefined)") {
                    guard let name = line.split(whereSeparator: \.isWhitespace).last, name.hasPrefix("_") else { throw reject("unrecognized runtime import " + line) }
                    protected.insert(String(name))
                }
            }
        }
        let process = try LinkedProcessLookups.inspect(image: image, objects: objects, map: text, files: files,
            disassembly: disassembly, symbolInventories: Dictionary(uniqueKeysWithValues: objectSymbols))
        protected.formUnion(process.protected)
        guard !protected.isEmpty, runtimeID != nil || !compatibility.sites.isEmpty || !process.openSites.isEmpty else {
            throw reject("missing authenticated runtime lookup inventory in " + map)
        }
        for (path, symbols) in objectSymbols {
            for line in symbols.components(separatedBy: "\n") {
                guard let symbol = LinkedImageText.symbol(line) else { continue }
                if symbol == "_dlsym" {
                    guard (path == runtimePath && line.contains(":os_version_check.c.o:") && line.contains("(undefined)")) ||
                          compatibility.acceptsReference(line, from: path) || process.acceptsReference(line, from: path) else {
                        throw reject("unverified _dlsym reference in object " + line)
                    }
                    runtimeLookup = true
                } else if symbol == "_dlopen", !process.acceptsReference(line, from: path) {
                    throw reject("unverified _dlopen reference in object " + line)
                }
            }
        }
        guard runtimeLookup || !process.openSites.isEmpty else { throw reject("missing authenticated runtime relocation import in " + image.path) }
        for (path, symbols) in objectSymbols {
            for line in symbols.components(separatedBy: "\n") where !line.contains("(undefined)") {
                if let name = LinkedImageText.symbol(line), protected.contains(String(name)),
                   !compatibility.acceptsDefinition(String(name), from: path) {
                    throw reject("interposed runtime symbol in object " + line)
                }
            }
        }
        let bindings = try CommandRunner.run("xcrun", ["llvm-objdump", "--macho", "--bind", "--lazy-bind", "--weak-bind", image.path], at: image.deletingLastPathComponent()).text
        let lookupBindings = bindings.components(separatedBy: "\n").filter { $0.split(whereSeparator: \.isWhitespace).last == "_dlsym" }
        if runtimeLookup {
            guard lookupBindings.count == 1, let binding = lookupBindings.first,
                  binding.split(whereSeparator: \.isWhitespace).prefix(2) == ["__DATA_CONST", "__got"],
                  binding.contains(" 0 libSystem ") else { throw reject("unaccounted final _dlsym pointer binding in " + image.path) }
        } else if !lookupBindings.isEmpty { throw reject("unaccounted final _dlsym binding") }
        if !process.openSites.isEmpty {
            let bindings = bindings.components(separatedBy: "\n").filter { $0.split(whereSeparator: \.isWhitespace).last == "_dlopen" }
            guard bindings.count == 1, let binding = bindings.first,
                  binding.split(whereSeparator: \.isWhitespace).prefix(2) == ["__DATA_CONST", "__got"],
                  binding.contains(" 0 libSystem ") else { throw reject("unaccounted final _dlopen pointer binding in " + image.path) }
        }
        // Bind the final call addresses to the runtime's symbol range in the map.
        let symbolPattern = try NSRegularExpression(pattern: #"^(0x[0-9A-Fa-f]+)\s+(0x[0-9A-Fa-f]+)\s+\[\s*([0-9]+)\]\s+(__initializeAvailabilityCheck)\s*$"#, options: .anchorsMatchLines)
        let matches = symbolPattern.matches(in: text, range: NSRange(text.startIndex..., in: text))
        var availabilityRange: Range<UInt64>?
        if let runtimeID {
            guard matches.count == 1, let match = matches.first,
                  String(text[Range(match.range(at: 3), in: text)!]) == runtimeID,
                  let address = UInt64(text[Range(match.range(at: 1), in: text)!].dropFirst(2), radix: 16),
                  let size = UInt64(text[Range(match.range(at: 2), in: text)!].dropFirst(2), radix: 16), size > 0,
                  address <= UInt64.max - size else { throw reject("missing actual availability caller range") }
            availabilityRange = address..<(address + size)
        } else if !matches.isEmpty { throw reject("unowned availability caller range") }
        var calls = 0
        let references = LinkedImageText.loaderReferences(disassembly)
        for line in references.symbols {
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 2, fields[0].hasSuffix(":"), let site = UInt64(fields[0].dropLast(), radix: 16),
                  fields[1] == "bl", line.hasSuffix("symbol stub for: _dlsym"),
                  availabilityRange?.contains(site) == true || compatibility.sites.contains(site) || process.symbolSites.contains(site) else {
                throw reject("unaccounted final _dlsym caller/object: " + line.trimmingCharacters(in: .whitespaces))
            }
            calls += 1
        }
        guard calls > 0 || !process.openSites.isEmpty else { throw reject("missing actual runtime lookup callers in " + image.path) }
        var opens = Set<UInt64>()
        for line in references.opens {
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 2, fields[0].hasSuffix(":"), let site = UInt64(fields[0].dropLast(), radix: 16),
                  fields[1] == "bl", line.hasSuffix("symbol stub for: _dlopen"), process.openSites.contains(site),
                  opens.insert(site).inserted else { throw reject("unaccounted final _dlopen caller/object: " + line.trimmingCharacters(in: .whitespaces)) }
        }
        guard opens == process.openSites else { throw reject("missing final process-handle lookup callers") }
        for (path, digest) in files.sorted(by: { $0.key < $1.key }) where (try? ArtifactFiles.digest(URL(fileURLWithPath: path))) != digest { throw reject("input changed during inspection: " + path) }
        return .init(symbols: protected, sdkDefinitions: compatibility.definitions)
    }
}
