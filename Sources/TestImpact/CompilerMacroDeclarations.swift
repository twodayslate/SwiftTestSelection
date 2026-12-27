// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
@_spi(Testing) import SwiftParser
@_spi(RawSyntax) import SwiftSyntax

/// Macro names visible through the compiled modules in an explicit import map.
/// Private/SPI interfaces include declarations from serialized Swift modules.
/// Source inputs separately cover internal macros in the module being built.
struct CompilerMacroDeclarations: Codable, Sendable {
    var version = 4
    var buildInputs: String
    var namesByModule: [String: Set<String>]
    // Keep the origin separate. A source declaration or another imported
    // module can expose the same spelling as a Testing macro.
    private var testingOnly: [String: Set<String>]?
    private var testingSourceLocationOnly: [String: Set<String>]?
    private var declarationsDigest: String

    init(buildInputs: String, namesByModule: [String: Set<String>], testingOnly: [String: Set<String>]? = nil,
         testingSourceLocationOnly: [String: Set<String>]? = nil) {
        self.buildInputs = buildInputs
        self.namesByModule = namesByModule
        self.testingOnly = testingOnly
        self.testingSourceLocationOnly = testingSourceLocationOnly
        declarationsDigest = Self.digest(namesByModule, testingOnly, testingSourceLocationOnly)
    }

    private static func digest(_ names: [String: Set<String>], _ testing: [String: Set<String>]?,
                               _ sourceLocations: [String: Set<String>]?) -> String {
        if let sourceLocations {
            return HelperBindingContracts.digest(["all": names, "testingOnly": testing ?? [:], "testingSourceLocationOnly": sourceLocations])
        }
        guard let testing else { return HelperBindingContracts.digest(names) }
        return HelperBindingContracts.digest(["all": names, "testingOnly": testing])
    }

    func unmodeledNames(module: String, source: SwiftSourceSnapshot) -> Set<String>? {
        guard let names = namesByModule[module] else { return nil }
        guard (3...4).contains(version), source.usesUnmodeledMacroPlugin == false else { return names }
        return names.subtracting(testingOnly?[module] ?? [])
    }

    func authenticatesTestingSourceLocation(module: String, source: SwiftSourceSnapshot) -> Bool {
        version == 4 && source.usesUnmodeledMacroPlugin == false &&
            namesByModule[module]?.contains("_sourceLocation") == true &&
            testingSourceLocationOnly?[module]?.contains("_sourceLocation") == true
    }

    /// Declaration completeness for the SDK Testing macros only. The caller
    /// must separately authenticate the unchanged source/import/build context
    /// at both revisions. This is an identity proof, never an effect waiver.
    func authenticatesTestingDeclarations(module: String, source: SwiftSourceSnapshot) -> Bool {
        guard (3...4).contains(version), source.usesUnmodeledMacroPlugin == false,
              let issues = source.helperDeclarationIssues, !issues.isEmpty,
              let sdk = testingOnly?[module], let all = namesByModule[module],
              source.ordinaryMacroImports?.contains("Testing") == true else { return false }
        return issues.allSatisfy { issue in
            let name: String
            switch issue.kind {
            case "unresolved-attribute":
                guard ["@Test", "@Testing.Test", "@Suite", "@Testing.Suite"].contains(issue.spelling) else { return false }
                name = String(issue.spelling.split(separator: ".").last ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "@"))
            case "expression-macro":
                guard ["#expect", "#require"].contains(issue.spelling) else { return false }
                name = String(issue.spelling.dropFirst())
            default: return false
            }
            return all.contains(name) && sdk.contains(name)
        }
    }

    /// Compose SDK Testing synthesis with a native-index proof for every bare
    /// Swift.MainActor attribute. Historical lookup still requires the caller's
    /// full unchanged-source/import/declaration proof. A spelling, arbitrary
    /// wrapper, qualified namesake or missing index never supplies this proof.
    func authenticatesClosedDeclarations(module: String, source: SwiftSourceSnapshot) -> Bool {
        guard (3...4).contains(version), source.usesUnmodeledMacroPlugin == false,
              let issues = source.helperDeclarationIssues, !issues.isEmpty,
              let names = namesByModule[module] else { return false }
        let actors = issues.filter { $0.kind == "unresolved-global-actor" && $0.spelling == "@MainActor" }
        if !actors.isEmpty {
            guard source.indexedActor != nil, !names.contains("MainActor") else { return false }
        }
        var remaining = source
        remaining.helperDeclarationIssues = issues.filter { !actors.contains($0) }
        return remaining.helperDeclarationIssues?.isEmpty == true || authenticatesTestingDeclarations(module: module, source: remaining)
    }

    func matches(_ artifact: XcodeBuildArtifact) -> Bool {
        guard (2...4).contains(version), let build = artifact.helperBindingBuild, build.matches(artifact),
              buildInputs == artifact.helperBindingInputs, build.fingerprint == buildInputs else { return false }
        return declarationsDigest == Self.digest(namesByModule, testingOnly, testingSourceLocationOnly)
    }

    private struct ImportedModule: Decodable {
        var moduleName: String
        var modulePath: String?
        var clangModulePath: String?
        var clangModuleMapPath: String?
    }

    // A plugin can implement several unrelated macros. Only recognize the
    // compiler-printed name/implementation pairs reviewed for Swift Testing.
    private static let testingImplementations: [String: Set<String>] = [
        "Test": ["TestDeclarationMacro"],
        "Suite": ["SuiteDeclarationMacro"],
        "expect": ["ExpectMacro", "ExpectThrowsMacro", "ExitTestExpectMacro"],
        "require": ["RequireMacro", "RequireThrowsMacro", "RequireThrowsNeverMacro",
                    "AmbiguousRequireMacro", "NonOptionalRequireMacro", "ExitTestRequireMacro"]
    ]

    /// Decode the token following each possible declaration keyword in isolation.
    /// Newer interface syntax elsewhere in the file cannot hide a declaration
    /// from the pinned Swift parser. Matches inside comments only widen lookup.
    static func names(in text: String, excludingTestingPlugin: Bool = false,
                      excludingTestingSourceLocation: Bool = false) -> Set<String> {
        guard text.contains("macro") else { return [] }
        let bytes = Data(text.utf8), keyword = Data("macro".utf8)
        var names = Set<String>()
        bytes.withUnsafeBytes { raw in
            let buffer = raw.bindMemory(to: UInt8.self)
            var cursor = bytes.startIndex
            while let match = bytes.range(of: keyword, in: cursor..<bytes.endIndex) {
                cursor = match.upperBound
                // Lex directly from the complete source buffer. An artificial EOF
                // inside trivia, a Unicode scalar or a backticked name changes
                // tokenization and could silently omit a real macro.
                var tracker = LookaheadTracker()
                withUnsafeMutablePointer(to: &tracker) { tracker in
                    var tokens = Lexer.tokenize(buffer, from: match.lowerBound, lookaheadTracker: tracker)
                    guard tokens.next()?.tokenText.elementsEqual(keyword) == true,
                          let name = tokens.next(), name.rawTokenKind == .identifier || name.rawTokenKind == .keyword else { return }
                    let spelling = String(decoding: name.tokenText, as: UTF8.self)
                    let identifier = spelling.trimmingCharacters(in: CharacterSet(charactersIn: "`"))
                    let implementations = excludingTestingSourceLocation && identifier == "_sourceLocation" ?
                        Set(["SourceLocationMacro"]) : (excludingTestingPlugin ? testingImplementations[identifier] : nil)
                    if let implementations {
                        // Check each overload in the compiler-printed interface.
                        // A different implementation or unfamiliar formatting
                        // retains the name even if another overload is modeled.
                        let line = String(decoding: bytes[match.lowerBound...].prefix { $0 != 10 }, as: UTF8.self)
                        let parts = line.components(separatedBy: "#externalMacro")
                        if parts.count == 2, parts[0].hasPrefix("macro " + identifier), parts[0].hasSuffix(" = "),
                           implementations.contains(where: { type in
                               let binding = #"(module: "TestingMacros", type: "\#(type)")"#
                               return parts[1] == binding || parts[1].hasPrefix(binding + " where ")
                           }) { return }
                    }
                    names.insert(identifier)
                }
            }
        }
        return names
    }

    private static func completeInterface(_ output: CommandOutput) -> Bool {
        guard output.status == 0 else { return false }
        let diagnostics = String(decoding: output.stderr, as: UTF8.self).components(separatedBy: .newlines)
        return diagnostics.allSatisfy { line in
            if line.contains("error:") { return false }
            guard line.contains("warning:") else { return true }
            // The map already includes scoped imports. These warnings concern
            // import spelling, ABI resilience, and the OSLog section name.
            return line.hasSuffix("[#UnsupportedScopedImport]") || line.hasSuffix("[#OSLog]") ||
                line.hasSuffix("module interfaces are only supported with -enable-library-evolution")
        }
    }

    private struct InterfaceNames: Sendable {
        var all: Set<String>
        var excludingTesting: Set<String>
        var excludingLocations: Set<String>
    }

    static func capture(modules: Set<String>, sil: CapturedSIL, build: HelperBindingBuildEvidence,
                        workers: Int = 1) throws -> Self {
        guard sil.diagnostics.isEmpty, let sources = sil.compiledSourcePaths else { throw ImpactError("Incomplete Swift source inventory for macro lookup") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("module-interfaces-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var sourceNames = Set<String>()
        for path in sources {
            guard let digest = sil.fingerprints[path] else { throw ImpactError("Missing compiled source fingerprint for macro lookup") }
            let bytes = try Data(contentsOf: URL(fileURLWithPath: path))
            guard XcodeGraphCache.digest(bytes) == digest, let text = String(data: bytes, encoding: .utf8) else {
                throw ImpactError("Cannot authenticate Swift input for macro lookup")
            }
            sourceNames.formUnion(names(in: text))
        }

        var results: [String: Set<String>] = [:]
        var testingOnly: [String: Set<String>] = [:]
        var sourceLocationOnly: [String: Set<String>] = [:]
        for module in modules.sorted() {
            guard let command = sil.moduleInterfaceCommands[module], let frontend = command.first,
                  let expected = build.importedModules[module] else { continue }
            let maps = build.inputFiles.keys.filter {
                let name = URL(fileURLWithPath: $0).lastPathComponent
                return name.hasPrefix(module + "-dependencies-") && name.hasSuffix(".json")
            }
            let map: String, data: Data, clangCASArguments: [String]
            if let cached = build.casEvidence?.maps[module] {
                guard maps.isEmpty, sil.casMaps[module] == cached else { continue }
                // The interface printer runs without compilation caching.
                // Supply the exact validated blob in its private workspace.
                data = try CASImportMap.Reader(cached).blob(cached.id)
                let file = directory.appendingPathComponent(UUID().uuidString + ".json")
                try data.write(to: file, options: .atomic)
                map = file.path
                // Cached PCMs still load include trees from the authenticated
                // store even though this invocation does not cache compilation.
                clangCASArguments = ["-Xcc", "-Xclang", "-Xcc", "-fcas-path", "-Xcc", "-Xclang", "-Xcc", cached.store]
            } else {
                guard maps.count == 1, let path = maps.first else { continue }
                map = path
                data = try Data(contentsOf: URL(fileURLWithPath: map))
                guard XcodeGraphCache.digest(data) == build.inputFiles[map] else { continue }
                clangCASArguments = []
            }
            let mapDigest = XcodeGraphCache.digest(data)
            let imports = try JSONDecoder().decode([ImportedModule].self, from: data)
            guard !imports.isEmpty, imports.allSatisfy({ $0.modulePath != nil || $0.clangModulePath != nil }),
                  Set(imports.map(\.moduleName)) == Set(expected) else { continue }
            // The interface printer also reads transitive Swift and Clang modules.
            let files = Set(imports.flatMap { [$0.modulePath, $0.clangModulePath, $0.clangModuleMapPath].compactMap { $0 } } + [frontend])
            func sealedInputsMatch() throws -> Bool {
                guard try ArtifactFiles.digest(URL(fileURLWithPath: map)) == mapDigest else { return false }
                return try files.allSatisfy { path in
                    let file = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
                    guard let expected = build.inputFiles[file.path] else { return false }
                    return try ArtifactFiles.digest(file) == expected
                }
            }
            guard try sealedInputsMatch() else { continue }
            let plugin = URL(fileURLWithPath: frontend).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("lib/swift/host/plugins/testing/libTestingMacros.dylib").resolvingSymlinksInPath()
            // Each frontend reads the same explicit, sealed import map. A
            // worker owns its output and returns only the declaration names.
            // Clang PCMs cannot declare Swift macros.
            let swift = imports.compactMap { item in item.modulePath.map { (item.moduleName, $0) } }
            let interfaces = try BoundedWork.map(swift, workers: workers) { name, path -> InterfaceNames? in
                let file = URL(fileURLWithPath: path).resolvingSymlinksInPath()
                let output = directory.appendingPathComponent(UUID().uuidString + ".private.swiftinterface")
                var args = Array(command.dropFirst()) + clangCASArguments + ["-module-name", name, "-explicit-swift-module-map-file", map,
                    "-disable-implicit-swift-modules", "-Xcc", "-fno-implicit-modules", "-enable-library-evolution",
                    "-emit-private-module-interface-path", output.path, "-merge-modules", "-o", "/dev/null"]
                if name == "Swift" { args.append("-parse-stdlib") }
                let dump = try CommandRunner.run(frontend, args + [file.path], at: directory,
                    allowFailure: true, waitForTerminationSignal: true)
                guard completeInterface(dump), let text = try? String(contentsOf: output, encoding: .utf8),
                      text.hasPrefix("// swift-interface-format-version: 1.0\n") else { return nil }
                try FileManager.default.removeItem(at: output)
                let importedNames = Self.names(in: text)
                if name == "Testing", let digest = build.inputFiles[plugin.path],
                   try ArtifactFiles.digest(plugin) == digest {
                    // CompilerMacroInputs recognizes this toolchain plugin.
                    // Registration, traits and assertion bodies are compared
                    // separately by SwiftTestingRegistrationComparison.
                    return .init(all: importedNames, excludingTesting: Self.names(in: text, excludingTestingPlugin: true),
                        excludingLocations: Self.names(in: text, excludingTestingSourceLocation: true))
                }
                return .init(all: importedNames, excludingTesting: importedNames, excludingLocations: importedNames)
            }
            let complete = interfaces.compactMap { $0 }
            guard complete.count == swift.count, try sealedInputsMatch() else { continue }
            var names = sourceNames, testing = Set<String>()
            var sourceLocations = Set<String>(), otherSourceLocations = sourceNames
            for entry in complete {
                sourceLocations.formUnion(entry.all.subtracting(entry.excludingLocations))
                otherSourceLocations.formUnion(entry.excludingLocations)
                testing.formUnion(entry.all.subtracting(entry.excludingTesting))
                names.formUnion(entry.excludingTesting)
            }
            results[module] = names.union(testing)
            if !testing.isEmpty { testingOnly[module] = testing.subtracting(names) }
            if !sourceLocations.isEmpty { sourceLocationOnly[module] = sourceLocations.subtracting(otherSourceLocations) }
        }
        return Self(buildInputs: build.fingerprint, namesByModule: results, testingOnly: testingOnly.isEmpty ? nil : testingOnly,
                    testingSourceLocationOnly: sourceLocationOnly.isEmpty ? nil : sourceLocationOnly)
    }
}

extension XcodeTestGraph {
    func hasUnsupportedMacroSources(module: String) -> Bool {
        let modules = Set(buildArtifact?.helperBindingBuild?.importedModules[module] ?? []).union([module])
        return modules.contains { name in
            if unsupportedSourceInputs?[name]?.isEmpty == false || unresolvedProductRoles?[name] != nil { return true }
            return (generatedSourceBoundaries?[name] ?? []).contains { boundary in
                guard let inputs = boundary.generatorInputs, let generator = inputs["generator"],
                      generator == "xcode-auxiliary-file-v1" || generator.hasPrefix("xcode-actool-symbols-v1\n"),
                      (try? XcodeGraphCache.key(inputs)) == boundary.generatorIdentity,
                      let files = boundary.repositoryInputFiles,
                      (try? XcodeGraphCache.key(files)) == boundary.repositoryInputs else { return true }
                return false
            }
        }
    }
}

extension XcodeBaseSourceCache {
    /// An independent scope may omit a project, package, import or generator
    /// change. Only the full Git comparison can establish that the external
    /// module inventory is also an upper bound on historical lookup.
    func macroBuildInputsUnchanged(current: XcodeTestGraph, baseMappings: UIFeatureMappings?) throws -> Bool {
        guard let artifact = current.buildArtifact, artifact.macroDeclarations?.matches(artifact) == true,
              let audit = artifact.headOnlyBuildEvidence, audit.matches(artifact), audit.uncertainty == nil,
              current.mappings?.ignoredDocumentation == baseMappings?.ignoredDocumentation else { return false }
        let evidence = try runtimeEvidence(headRevision: artifact.revision)
        let owned = Set(current.targets.flatMap(\.sourceFiles))
        let documentation = Set(audit.documentation).filter { path in
            !owned.contains(path) && path.hasSuffix(".md") && current.mappings?.ignoredDocumentation?.contains { UIFeatureMappings.matches(path, pattern: $0) } == true
        }
        guard evidence.buildInputPaths.isSubset(of: documentation), let baseTree = try sourceTree(),
              !baseTree.nonRegularPaths.contains(where: { $0.hasSuffix(".swift") }),
              Set(baseTree.regularSwiftBlobs.keys).isSubset(of: evidence.regularSourcePaths) else { return false }
        let byPath = Dictionary(grouping: current.sources, by: { $0.value.sourceIdentity(storedAs: $0.key)?.path })
        for path in evidence.changedPaths.subtracting(documentation) {
            guard FileChange.isSwiftImplementation(path), !path.contains(".xcassets/"),
                  evidence.regularSourcePaths.contains(path), let blob = evidence.sourceBlobIDs[path],
                  let files = byPath[path], !files.isEmpty else { return false }
            for (key, head) in files {
                guard head.sourceBlobIDs?.contains(blob) == true, head.diagnostics.isEmpty,
                      let id = head.sourceIdentity(storedAs: key) else { return false }
                guard baseTree.paths.contains(path) else { continue }
                guard let old = try snapshot(path: path, module: id.module), old.diagnostics.isEmpty else { return false }
                func imports(_ file: SwiftSourceSnapshot) -> Set<String> {
                    Set(file.units.filter { $0.kind == "import" }.map { $0.comparisonFingerprint(.diagnostic) })
                }
                if !imports(old).isSubset(of: imports(head)) { return false }
            }
        }
        return true
    }
}
