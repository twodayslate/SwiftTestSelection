// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

@Test(arguments: [(false, false), (false, true), (true, false), (true, true)], [false, true])
func compiledHeadOnlyRuntimeBoundaryRequiresFullHistoricalEvidence(variant: (Bool, Bool), actorIsolated: Bool) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let fixture = try captureBoundaryFixture(root: root, storedInitializer: variant.0,
                                             scopedTesting: variant.1, actorIsolated: actorIsolated)
    try verifyGeneratedBoundaryCounterexamples(fixture)
    try verifyUncompiledBoundaryCounterexamples(fixture)
    try verifyCompiledBoundaryFixture(fixture, scopedTesting: variant.1, actorIsolated: actorIsolated)
}

private struct CompiledBoundaryFixture {
    let root: URL
    let files: [String: String]
    let base: String
    let head: String
    let platform: String
    let current: XcodeTestGraph
    let changes: [FileChange]
    let source: XcodeHeadOnlySources
}

private func captureBoundaryFixture(root: URL, storedInitializer: Bool, scopedTesting: Bool,
                                    actorIsolated: Bool) throws -> CompiledBoundaryFixture {
    var files = [
        "Core": "import Foundation\npublic func evaluate(_ body: () -> String) -> String { body() }\npublic func identifier() -> String { evaluate { UUID().uuidString } }",
        "App": storedInitializer
            ? "private final class Label { let value: String = \"before\" }\npublic func label() -> String { Label().value }"
            : "public func label() -> String { \"before\" }",
        "CoreTests": scopedTesting ? """
            import Testing
            import Core
            enum CaseState { nonisolated(unsafe) static var counter = 0 }
            struct CaseScope: TestTrait, SuiteTrait, TestScoping {
                var isRecursive: Bool { true }
                func provideScope(for test: Test, testCase: Test.Case?,
                                  performing run: @Sendable () async throws -> Void) async throws {
                    guard testCase != nil else { return try await run() }
                    CaseState.counter += 1
                    try await run()
                }
            }
            @Suite(CaseScope()) struct CoreCase {
                @Test func testID() {
                    #expect(!identifier().isEmpty)
                    #expect(CaseState.counter == 1)
                }
            }
            """ : "import XCTest\nimport Core\nfinal class CoreCase: XCTestCase { func testID() { XCTAssertFalse(identifier().isEmpty) } }",
        "Hosted": "import XCTest\nimport App\nfinal class AppCase: XCTestCase { func testLabel() { XCTAssertFalse(label().isEmpty) } }"
    ]
    if actorIsolated {
        files["CoreTests"] = files["CoreTests"]?.replacingOccurrences(of: scopedTesting ? "@Suite" : "final class CoreCase", with: scopedTesting ? "@MainActor\n@Suite" : "@MainActor final class CoreCase")
    }
    for (module, text) in files { try Data(text.utf8).write(to: root.appendingPathComponent(module + ".swift")) }
    // A tracked, uncompiled Swift script is not a test-process dependency. Its
    // bytes must remain independently authenticated across the full review.
    try Data("let maintenanceVersion = 1\n".utf8).write(to: root.appendingPathComponent("Maintenance.swift"))
    var policy = UIFeatureMappings(features: [])
    policy.ignoredDocumentation = ["**.md"]
    policy.testRuntimeBoundaries = [.init(target: "CoreTests", modules: ["CoreTests", "Core"], rationale: "Hostless Core and test-owned fixtures only; no app loading, IPC, callbacks into App, or app-owned shared state.")]
    try JSONEncoder().encode(policy).write(to: root.appendingPathComponent(".swift-test-selection.json"))
    func git(_ args: [String]) throws -> String { try CommandRunner.run("git", args, at: root).text.trimmingCharacters(in: .whitespacesAndNewlines) }
    _ = try git(["init", "-q"])
    _ = try git(["add", "."])
    _ = try git(["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid", "commit", "-qm", "base"])
    let base = try git(["rev-parse", "HEAD"])
    let changedApp = files["App"]!.replacingOccurrences(of: "before", with: "after")
    try Data(changedApp.utf8).write(to: root.appendingPathComponent("App.swift"))
    _ = try git(["add", "App.swift"])
    _ = try git(["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid", "commit", "-qm", "head"])
    let head = try git(["rev-parse", "HEAD"])
    let comparison = try RevisionComparison(base: base, head: head, mergeBase: true, root: root)
    #expect(comparison.base == base)
    let platform = try CommandRunner.run("xcrun", ["--sdk", "macosx", "--show-sdk-platform-path"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let compiler = try CommandRunner.run("xcrun", ["--find", "swiftc"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let plugins = URL(fileURLWithPath: compiler).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("lib/swift/host/plugins/testing").path
    var current = XcodeTestGraph(targets: [], tests: ["CoreTests/CoreCase/testID()", "Hosted/AppCase/testLabel()"])
    var graph = DependencyGraph(), tables: [String: Set<String>] = [:]
    // Build only the head modules. The base exists solely as Git source bytes.
    for module in ["Core", "App", "CoreTests", "Hosted"] {
        let path = module + ".swift"
        current.targets.append(.init(name: module, productType: ["CoreTests", "Hosted"].contains(module) ? "com.apple.product-type.bundle.unit-test" : "com.apple.product-type.framework", sourceFiles: [path]))
        current.modules[module] = module
        current.sources[module + ":" + path] = .parse(module == "App" ? changedApp : files[module]!, path: path, module: module)
        let sil = root.appendingPathComponent(module + ".sil")
        _ = try CommandRunner.run("xcrun", ["swiftc", "-module-name", module, "-I", root.path,
            "-F", platform + "/Developer/Library/Frameworks", "-I", platform + "/Developer/usr/lib", "-g", "-Onone",
            "-plugin-path", plugins, "-emit-module", "-emit-module-path", root.appendingPathComponent(module + ".swiftmodule").path,
            "-emit-sil", "-whole-module-optimization", root.appendingPathComponent(path).path, "-o", sil.path], at: root)
        let parsed = try SILParser.parse(file: sil, module: module, sourceRoot: root)
        for (id, node) in parsed.functions where graph.functions[id] == nil || !node.regions.isEmpty { graph.functions[id] = node }
        for (key, values) in parsed.dispatchTargets { tables[key, default: []].formUnion(values) }
    }
    var linkedRecords: [String: LinkedTestingRecords.Inventory]?
    if scopedTesting {
        // Authenticate actual native registrations as well as the SIL bodies.
        // The Core object is static, so no uninspected project dylib is hidden
        // behind the test fixture's process/import inventory.
        _ = try CommandRunner.run("xcrun", ["swiftc", "-module-name", "Core", "-parse-as-library", "-g", "-Onone",
            "-c", root.appendingPathComponent("Core.swift").path, "-o", root.appendingPathComponent("Core.o").path], at: root)
        let flags = ["swiftc", "-module-name", "CoreTests", "-plugin-path", plugins, "-I", root.path,
            "-F", platform + "/Developer/Library/Frameworks", "-I", platform + "/Developer/usr/lib", "-g", "-Onone"]
        linkedRecords = try linkedFixtureRecords(flags + [root.appendingPathComponent("CoreTests.swift").path],
            linkArguments: [root.appendingPathComponent("Core.o").path], root: root, target: "CoreTests")
        let main = root.appendingPathComponent("Main.swift"), executable = root.appendingPathComponent("ScopeRunner")
        try Data("import Foundation\nimport Testing\n@main struct Main { static func main() async { exit(await Testing.__swiftPMEntryPoint()) } }".utf8).write(to: main)
        _ = try CommandRunner.run("xcrun", flags + ["-parse-as-library", root.appendingPathComponent("CoreTests.swift").path,
            main.path, root.appendingPathComponent("Core.o").path, "-L", platform + "/Developer/usr/lib",
            "-Xlinker", "-rpath", "-Xlinker", platform + "/Developer/Library/Frameworks",
            "-Xlinker", "-rpath", "-Xlinker", platform + "/Developer/usr/lib", "-o", executable.path], at: root)
        let run = try CommandRunner.run(executable.path, ["--filter", "testID"], at: root)
        #expect(String(decoding: run.stdout + run.stderr, as: UTF8.self).contains("Test testID() passed"))
        // This runner-only file is not part of the captured bundle or Git input.
        try FileManager.default.removeItem(at: main)
    }
    XcodeCompilerGraph.resolveDispatch(&graph, tables: tables, linkedTestingRecords: linkedRecords)
    XcodeCompilerGraph.bind(tests: current.tests, modules: current.modules, sources: current.sources, graph: &graph)
    current.dependencies = graph
    current.runtimeInventory = .init(imports: ["Core": [], "App": [], "CoreTests": ["Core"], "Hosted": ["App"]], hosts: ["CoreTests": ["CoreTests"], "Hosted": ["Hosted", "App"]])
    current.mappings = policy
    if scopedTesting {
        current.runtimeInventory?.processes = [
            "CoreTests": [.init(role: .hostless, modules: ["CoreTests"])],
            "Hosted": [.init(role: .appHosted, modules: ["Hosted", "App"])]
        ]
        #expect(graph.testDiagnostics[current.tests[0]]?.contains(SwiftTestingDiscoveryRoots.traitRuntimeEvidence) == true)
        let audit = SwiftTestingProcessAudit(target: "CoreTests", current: current, graph: graph)
        try #require(audit.failure == nil, "\(audit.failure ?? "")")
    }
    // Explicit test doubles for the production capture seals. Separate capture
    // tests exercise creation/validation of these seals from actual build files.
    var artifact = XcodeBuildArtifact(revision: head, context: [:], toolchain: "fixture", buildLogDigest: "log", buildSettingsDigest: "settings", productsDirectory: root.path, xctestrun: "Tests.xctestrun", products: [:])
    artifact.headOnlyBuildEvidence = .init(buildLogDigest: "log", buildSettingsDigest: "settings", documentation: [])
    artifact.helperFormattingBuild = .init(fingerprint: "effective", buildLogDigest: "log", buildSettingsDigest: "settings")
    artifact.helperBindingBuild = .init(sourceInputs: "sources", inputFiles: ["SDK": "bytes"], importedModules: ["Core": ["Foundation"]], buildLogDigest: "log", buildSettingsDigest: "settings", productsDigest: try XcodeGraphCache.key(artifact.products))
    if scopedTesting || actorIsolated {
        // Test doubles for the captured origin seal, not a spelling allowlist.
        // CompilerMacroDeclarationTests exercises its actual native producer.
        current.sources["CoreTests:CoreTests.swift"]?.usesUnmodeledMacroPlugin = false
        artifact.helperBindingInputs = artifact.helperBindingBuild?.fingerprint
        let names: Set<String> = scopedTesting ? ["Suite", "Test", "expect"] : []
        artifact.macroDeclarations = .init(buildInputs: try #require(artifact.helperBindingInputs),
            namesByModule: ["CoreTests": names], testingOnly: scopedTesting ? ["CoreTests": names] : nil)
        if actorIsolated {
            let object = root.appendingPathComponent("ActorCoreTests.o"), store = root.appendingPathComponent("ActorIndex")
            _ = try CommandRunner.run(compiler, ["-module-name", "CoreTests", "-plugin-path", plugins, "-I", root.path,
                "-F", platform + "/Developer/Library/Frameworks", "-I", platform + "/Developer/usr/lib", "-parse-as-library",
                "-index-store-path", store.path, "-c", root.appendingPathComponent("CoreTests.swift").path, "-o", object.path], at: root)
            let snapshot = try #require(current.sources["CoreTests:CoreTests.swift"])
            let proof: IndexedActorLocations = try #require(IndexedActorLocations.capture(file: root.appendingPathComponent("CoreTests.swift"),
                path: "CoreTests.swift", module: "CoreTests", snapshot: snapshot, compiler: URL(fileURLWithPath: compiler), store: store.path, output: object.path))
            current.sources["CoreTests:CoreTests.swift"]?.indexedActor = proof
        }
    }
    current.buildArtifact = artifact
    let changes = try GitChanges.readComparison(base: base, head: head, at: root)
    let sourceCache = try XcodeBaseSourceCache(root: root, base: base)
    let source = try XcodeHeadOnlySources.read(current: current, changes: changes, base: base, root: root, mappingPath: ".swift-test-selection.json", cache: sourceCache)
    #expect(sourceCache.counts.headSyntaxReuse == 3)
    #expect(sourceCache.counts.parses == 2)
    #expect(Set(source.unownedBaseSources.keys) == ["Maintenance.swift"])
    return .init(root: root, files: files, base: base, head: head, platform: platform,
                 current: current, changes: changes, source: source)
}

// Keep each group in its own frame. In particular the indexed-actor checks
// enter the selector without the graphs and reports for later Git mutations
// still on the Swift Testing worker's stack.
private func verifyCompiledBoundaryFixture(_ fixture: CompiledBoundaryFixture, scopedTesting: Bool,
                                           actorIsolated: Bool) throws {
    let expected = fixture.verifyNarrowing()
    if actorIsolated {
        try verifyActorBoundaryCounterexamples(current: fixture.current, source: fixture.source,
            changes: fixture.changes, base: fixture.base, scopedTesting: scopedTesting)
    }
    try fixture.verifyUnchangedComparison()
    if scopedTesting {
        try fixture.verifyScopedFailures()
        try fixture.verifyHostedEntryChange()
    }
    try fixture.verifyOverlay(expected)
    let documented = try fixture.verifyDocumentation(expected)
    try fixture.verifyComments(documented, expected)
    try fixture.verifyEvidenceFailures()
    try fixture.verifyScopedBuildInput()
}

private extension CompiledBoundaryFixture {
    func git(_ args: [String]) throws -> String {
        try CommandRunner.run("git", args, at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func select(_ candidate: XcodeTestGraph, _ old: XcodeHeadOnlySources? = nil, revision: String? = nil) -> ImpactReport {
        XcodeHeadOnlySelector.select(current: candidate, source: old ?? source, changes: changes, baseRevision: revision ?? base)
    }

    func verifyNarrowing() -> [String] {
        let narrowed = select(current)
        #expect(narrowed.selectedTests == [current.tests[1]], "\(narrowed.diagnostics)")
        #expect(narrowed.runtimeBoundaryDecisions?.first?.status == "validated")
        #expect(narrowed.runtimeBoundaryDecisions?.first?.boundedUncertaintyTests == [current.tests[0]])
        return narrowed.selectedTests
    }

    func verifyUnchangedComparison() throws {
        let unchangedSource = try XcodeHeadOnlySources.read(current: current, changes: [], base: head, root: root,
            mappingPath: ".swift-test-selection.json")
        let unchanged = XcodeHeadOnlySelector.select(current: current, source: unchangedSource, changes: [], baseRevision: head)
        #expect(unchanged.selectedTests.isEmpty)
        #expect(unchanged.diagnostics.isEmpty, "\(unchanged.diagnostics)")
        #expect(unchanged.runtimeBoundaryDecisions?.isEmpty != false)
    }

    func verifyScopedFailures() throws {
        let artifact = try #require(current.buildArtifact)
        for failure in ["missing-linked", "old-linked", "extra-eager", "missing-entry", "other-diagnostic", "missing-role", "wrong-role", "hosted", "missing-macro", "stale-macro", "foreign-macro", "missing-plugin", "shadowed-macro"] {
            var candidate = current
            switch failure {
            case "missing-macro": candidate.buildArtifact?.macroDeclarations = nil
            case "stale-macro": candidate.buildArtifact?.helperBindingInputs = "another-build"
            case "foreign-macro": candidate.sources["CoreTests:CoreTests.swift"]?.usesUnmodeledMacroPlugin = true
            case "missing-plugin": candidate.sources["CoreTests:CoreTests.swift"]?.usesUnmodeledMacroPlugin = nil
            case "shadowed-macro":
                candidate.buildArtifact?.macroDeclarations = .init(buildInputs: try #require(artifact.helperBindingInputs),
                    namesByModule: ["CoreTests": ["Suite", "Test", "expect"]], testingOnly: ["CoreTests": ["Test", "expect"]])
            case "missing-role": candidate.runtimeInventory?.processes = nil
            case "wrong-role": candidate.runtimeInventory?.processes?["CoreTests"] = [.init(role: .appHosted, modules: ["CoreTests"])]
            case "missing-linked": candidate.dependencies?.swiftTestingFactoriesByTarget = nil
            case "old-linked": candidate.dependencies?.swiftTestingProcessInventoryVersion = LinkedTestingRecords.inventoryVersion - 1
            case "extra-eager":
                let root = SwiftTestingDiscoveryRoots.processRoot("CoreTests")
                candidate.dependencies?.functions[root]?.dependencies.insert("uninspectedStartup")
            case "missing-entry": candidate.dependencies?.testDiagnostics[current.tests[0], default: []].append(SwiftTestingDiscoveryRoots.missingEvidence)
            case "other-diagnostic": candidate.dependencies?.testDiagnostics[current.tests[0], default: []].append("Unknown inherited setup")
            default: candidate.runtimeInventory?.hosts["CoreTests"]?.insert("App")
            }
            let report = select(candidate)
            #expect(report.selectedTests.contains(current.tests[0]), "\(failure): \(report.diagnostics)")
            #expect(report.runtimeBoundaryDecisions?.first?.status == "unproven", "\(failure)")
        }
    }

    func verifyHostedEntryChange() throws {
        // An entry-only edit in another process needs the same closed boundary;
        // purity of the Core trait is neither assumed nor required.
        var entry = current
        let path = root.appendingPathComponent("Hosted.swift")
        let changedTest = try #require(files["Hosted"]).replacingOccurrences(of: "XCTAssertFalse(label().isEmpty)",
            with: "XCTAssertFalse(label().isEmpty, \"updated\")")
        try Data(changedTest.utf8).write(to: path)
        _ = try git(["add", "Hosted.swift"])
        _ = try git(["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid", "commit", "-qm", "test entry"])
        entry.buildArtifact?.revision = try git(["rev-parse", "HEAD"])
        entry.sources["Hosted:Hosted.swift"] = .parse(changedTest, path: "Hosted.swift", module: "Hosted")
        let sil = root.appendingPathComponent("Hosted-entry.sil")
        _ = try CommandRunner.run("xcrun", ["swiftc", "-module-name", "Hosted", "-I", root.path,
            "-F", platform + "/Developer/Library/Frameworks", "-I", platform + "/Developer/usr/lib", "-g", "-Onone",
            "-emit-sil", "-whole-module-optimization", path.path, "-o", sil.path], at: root)
        let compiled = try SILParser.parse(file: sil, module: "Hosted", sourceRoot: root)
        for (id, node) in compiled.functions { entry.dependencies?.functions[id] = node }
        // Retain the actual App body in this comparison; only the test changes
        // against the previous committed head.
        entry.sources["App:App.swift"] = current.sources["App:App.swift"]
        let changes = try GitChanges.readComparison(base: head, head: entry.buildArtifact!.revision, at: root)
        let old = try XcodeHeadOnlySources.read(current: entry, changes: changes, base: head, root: root, mappingPath: ".swift-test-selection.json")
        let selected = XcodeHeadOnlySelector.select(current: entry, source: old, changes: changes, baseRevision: head)
        #expect(!selected.selectedTests.contains(current.tests[0]), "\(selected.diagnostics)")
        #expect(selected.runtimeBoundaryDecisions?.first?.status == "validated")
        // Restore the Git fixture for the existing historical-input controls.
        _ = try git(["reset", "--hard", head])
    }

    func verifyOverlay(_ expected: [String]) throws {
        let policy = try #require(current.mappings)
        var overlay = policy
        overlay.helperOwnershipRules = [.init(target: "UI", source: "Fixture.swift", declaration: "Fixture.check",
            callers: ["UI/Fixture/testSource()"], sharedState: [], excluding: ["UI/Fixture/testOther()"], rationale: "Independent UI fixture")]
        var candidate = current
        candidate.mappings = overlay
        let reviewed = try XcodeHeadOnlySources.read(current: candidate, changes: changes, base: base, root: root,
            mappingPath: ".swift-test-selection.json", reviewPolicy: overlay)
        #expect(reviewed.runtimeBoundaryEvidence?.archiveFailure != nil)
        #expect(select(candidate, reviewed).selectedTests == expected)
        #expect(select(candidate, reviewed).runtimeBoundaryDecisions?.first?.status == "validated")
    }

    func verifyDocumentation(_ expected: [String]) throws -> XcodeTestGraph {
        // The same captured code plus authenticated documentation must compose with
        // a closed boundary, including a scope that only sees the App change.
        try Data("Documentation only\n".utf8).write(to: root.appendingPathComponent("AGENTS.md"))
        _ = try git(["add", "AGENTS.md"])
        _ = try git(["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid", "commit", "-qm", "docs"])
        var documented = current
        documented.buildArtifact?.revision = try git(["rev-parse", "HEAD"])
        documented.buildArtifact?.headOnlyBuildEvidence?.documentation = ["AGENTS.md"]
        let withDocs = try GitChanges.readComparison(base: base, head: documented.buildArtifact!.revision, at: root)
        let docsSource = try XcodeHeadOnlySources.read(current: documented, changes: withDocs, base: base, root: root, mappingPath: ".swift-test-selection.json")
        let mixed = XcodeHeadOnlySelector.select(current: documented, source: docsSource, changes: withDocs, baseRevision: base, documentation: ["AGENTS.md"])
        #expect(mixed.ignoredChanges == ["AGENTS.md"])
        #expect(mixed.selectedTests == expected)
        #expect(mixed.runtimeBoundaryDecisions?.first?.status == "validated")
        #expect(select(documented, docsSource).selectedTests == expected)
        for condition in ["build-input", "uncertain-build", "changed-policy", "missing-policy", "stale-head"] {
            var candidate = documented
            switch condition {
            case "build-input": candidate.buildArtifact?.headOnlyBuildEvidence?.documentation = []
            case "uncertain-build": candidate.buildArtifact?.headOnlyBuildEvidence?.uncertainty = "Unknown build task"
            case "changed-policy": candidate.mappings?.ignoredDocumentation = ["AGENTS.md"]
            case "missing-policy": candidate.mappings?.ignoredDocumentation = nil
            case "stale-head": candidate.buildArtifact?.revision = head
            default: break
            }
            #expect(select(candidate, docsSource).selectedTests.contains(current.tests[0]), "\(condition)")
        }
        return documented
    }

    func verifyComments(_ documented: XcodeTestGraph, _ expected: [String]) throws {
        // A trailing comment changes bytes without changing native syntax or any
        // semantic source location. String literals and caller location shifts do.
        for suffix in [" // trailing comment", "\n// another comment"] {
            let text = try #require(files["Core"]) + suffix
            try Data(text.utf8).write(to: root.appendingPathComponent("Core.swift"))
            _ = try git(["add", "Core.swift"])
            _ = try git(["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid", "commit", "-qm", "comment"])
            var candidate = documented
            candidate.buildArtifact?.revision = try git(["rev-parse", "HEAD"])
            candidate.sources["Core:Core.swift"] = .parse(text, path: "Core.swift", module: "Core")
            let full = try GitChanges.readComparison(base: base, head: candidate.buildArtifact!.revision, at: root)
            let old = try XcodeHeadOnlySources.read(current: candidate, changes: full, base: base, root: root, mappingPath: ".swift-test-selection.json")
            let report = XcodeHeadOnlySelector.select(current: candidate, source: old, changes: full, baseRevision: base, documentation: ["AGENTS.md"])
            #expect(report.selectedTests == expected, "\(report.diagnostics)")
            #expect(report.runtimeBoundaryDecisions?.first?.status == "validated")
        }
    }

    func verifyEvidenceFailures() throws {
        let graph = try #require(current.dependencies)
        for failure in ["build", "inputs", "base", "source", "byte-identity", "contract", "host", "edge", "imports", "unowned", "unowned-bytes", "unowned-syntax", "unowned-parser", "lifecycle", "macro", "body", "generated"] {
            var candidate = current, old = source
            switch failure {
            case "build": candidate.buildArtifact?.headOnlyBuildEvidence = nil
            case "inputs": candidate.buildArtifact?.helperBindingBuild?.inputFiles = [:]
            case "base": old.runtimeBoundaryEvidence = nil
            case "source": old.base.removeValue(forKey: "Core:Core.swift")
            case "byte-identity": candidate.sources["Core:Core.swift"]?.sourceBlobIDs = nil
            case "contract": old.mappings?.testRuntimeBoundaries?[0].rationale += "changed"
            case "host": candidate.runtimeInventory?.hosts["CoreTests"]?.insert("App")
            case "edge":
                let caller = try #require(graph.tests[current.tests[0]]?.first)
                let app = try #require(graph.functions.values.first { $0.module == "App" && $0.name == "label()" })
                candidate.dependencies?.functions[caller]?.dependencies.insert(app.id)
                candidate.dependencies?.functions[caller]?.compilerReferences = [app.id]
            case "imports": candidate.runtimeInventory?.imports["Core"] = ["App"]
            case "unowned": old.unownedBaseSources["Deleted.swift"] = .parse("func hidden() {}", path: "Deleted.swift", module: "")
            case "unowned-bytes": old.unownedBaseSources["Maintenance.swift"]?.sourceBlobIDs = nil
            case "unowned-syntax": old.unownedBaseSources["Maintenance.swift"] = .parse("func {", path: "Maintenance.swift", module: "")
            case "unowned-parser": old.unownedBaseSources["Maintenance.swift"]?.parserVersion = -1
            case "lifecycle": candidate.dependencies?.testDiagnostics[current.tests[0]] = ["Missing inherited setup"]
            case "macro": candidate.sources["Core:Core.swift"]?.helperDeclarationsComplete = false
            case "body": candidate.sources["Core:Core.swift"]?.units[1].fingerprint += "changed body"
            case "generated": candidate.unsupportedSourceInputs = ["Core": ["Unowned generated source"]]
            default: break
            }
            let report = select(candidate, old)
            #expect(report.selectedTests.contains(current.tests[0]), "\(failure): \(report.diagnostics)")
            #expect(report.runtimeBoundaryDecisions?.first?.status == "unproven", "\(failure)")
        }
        #expect(select(current, revision: "stale-base").runtimeBoundaryDecisions?.first?.status == "unproven")
    }

    func verifyScopedBuildInput() throws {
        var current = self.current
        // Scope filtering must never conceal a changed build input in the full diff.
        try Data("changed host".utf8).write(to: root.appendingPathComponent("Config.xcconfig"))
        _ = try git(["add", "Config.xcconfig"])
        _ = try git(["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid", "commit", "-qm", "config"])
        current.buildArtifact?.revision = try git(["rev-parse", "HEAD"])
        current.buildArtifact?.headOnlyBuildEvidence?.documentation = ["AGENTS.md"]
        let scopedSource = try XcodeHeadOnlySources.read(current: current, changes: changes, base: base, root: root, mappingPath: ".swift-test-selection.json")
        #expect(scopedSource.runtimeBoundaryEvidence?.failure != nil)
        let scoped = select(current, scopedSource)
        #expect(scoped.selectedTests.contains(current.tests[0]))
        #expect(scoped.runtimeBoundaryDecisions?.first?.failures?.first?.contains("Config.xcconfig") == true)
    }
}

private func verifyUncompiledBoundaryCounterexamples(_ fixture: CompiledBoundaryFixture) throws {
    let root = fixture.root, script = root.appendingPathComponent("Maintenance.swift")
    func git(_ args: [String]) throws -> String {
        try CommandRunner.run("git", args, at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    for mutation in ["body", "comment", "delete", "move", "symlink"] {
        defer { _ = try? git(["reset", "--hard", fixture.head]) }
        switch mutation {
        case "body": try Data("let maintenanceVersion = 2\n".utf8).write(to: script)
        case "comment": try Data("let maintenanceVersion = 1 // changed raw input\n".utf8).write(to: script)
        case "delete": try FileManager.default.removeItem(at: script)
        case "move": try FileManager.default.moveItem(at: script, to: root.appendingPathComponent("Moved.swift"))
        default:
            try FileManager.default.removeItem(at: script)
            try FileManager.default.createSymbolicLink(atPath: script.path, withDestinationPath: "Core.swift")
        }
        _ = try git(["add", "-A", "--", "Maintenance.swift"])
        if mutation == "move" { _ = try git(["add", "--", "Moved.swift"]) }
        _ = try git(["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid", "commit", "-qm", mutation])
        var candidate = fixture.current
        candidate.buildArtifact?.revision = try git(["rev-parse", "HEAD"])
        // Deliberately query only the App edit. The independently read complete
        // Git comparison must still expose the uncompiled-input change.
        let source = try XcodeHeadOnlySources.read(current: candidate, changes: fixture.changes,
            base: fixture.base, root: root, mappingPath: ".swift-test-selection.json")
        let report = XcodeHeadOnlySelector.select(current: candidate, source: source,
            changes: fixture.changes, baseRevision: fixture.base)
        #expect(report.selectedTests.contains(candidate.tests[0]), "\(mutation): \(report.diagnostics)")
        #expect(report.runtimeBoundaryDecisions?.first?.status == "unproven", "\(mutation)")
    }
}

private func verifyGeneratedBoundaryCounterexamples(_ fixture: CompiledBoundaryFixture) throws {
    let root = fixture.root
    let relative = "Build/Intermediates.noindex/Core.build/DerivedSources/resource_bundle_accessor.swift"
    let file = root.appendingPathComponent("DerivedData/" + relative)
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    let native = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/GeneratedReferences/resource_bundle_accessor.swift")
    let data = try Data(contentsOf: native)
    try data.write(to: file)
    let inputs = ["generator": "xcode-auxiliary-file-v1", "type": "org.swift.product-type.library.static",
        "settings": #"[{"buildSettings":{"GENERATE_RESOURCE_ACCESSORS":"YES","PACKAGE_RESOURCE_BUNDLE_NAME":"Fixture_Fixture"}}]"#]
    // Explicit generator/build-seal doubles exercise composition with the
    // native Git/SIL/registration fixture. GeneratedReferenceInputsTests also
    // compiles and executes these independent native Xcode output bytes.
    let repository = ["Package.swift": "explicit seal double"]
    let boundary = GeneratedSourceBoundary(module: "Core", logicalPath: "<DerivedData>/" + relative,
        contentDigest: XcodeGraphCache.digest(data), generatorIdentity: try XcodeGraphCache.key(inputs),
        repositoryInputs: try XcodeGraphCache.key(repository), repositoryInputFiles: repository,
        hasPhysicalLocations: true, generatorInputs: inputs)
    var current = fixture.current
    current.buildArtifact?.productsDirectory = root.appendingPathComponent("DerivedData/Build/Products").path
    current.generatedSourceBoundaries = ["Core": [boundary]]
    func select(_ candidate: XcodeTestGraph) -> ImpactReport {
        XcodeHeadOnlySelector.select(current: candidate, source: fixture.source, changes: fixture.changes, baseRevision: fixture.base)
    }
    #expect(select(current).selectedTests == [current.tests[1]])
    #expect(select(current).runtimeBoundaryDecisions?.first?.status == "validated")
    for mutation in ["module", "producer", "bytes", "missing-file", "unknown-input", "role"] {
        var candidate = current
        defer { try? data.write(to: file) }
        switch mutation {
        case "module": candidate.generatedSourceBoundaries?["Core"]?[0].module = "App"
        case "producer":
            var changed = boundary
            changed.generatorInputs?["generator"] = "unreviewed-generator"
            changed.generatorIdentity = try XcodeGraphCache.key(try #require(changed.generatorInputs))
            candidate.generatedSourceBoundaries?["Core"] = [changed]
        case "bytes": try Data("import Foundation\nlet other = Bundle.main\n".utf8).write(to: file)
        case "missing-file": try FileManager.default.removeItem(at: file)
        case "unknown-input": candidate.unsupportedSourceInputs = ["Core": ["Other.swift"]]
        default: candidate.unresolvedProductRoles = ["Core": "Unverified target role"]
        }
        #expect(select(candidate).selectedTests.contains(current.tests[0]), "\(mutation)")
        #expect(select(candidate).runtimeBoundaryDecisions?.first?.status == "unproven", "\(mutation)")
    }
}

@Test func runtimeBoundaryGitEvidenceDoesNotAuthenticateSymlinkContents() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try Data("func value() {}".utf8).write(to: root.appendingPathComponent("Real.swift"))
    try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("Link.swift").path, withDestinationPath: "Real.swift")
    func git(_ args: [String]) throws -> String { try CommandRunner.run("git", args, at: root).text.trimmingCharacters(in: .whitespacesAndNewlines) }
    _ = try git(["init", "-q"])
    _ = try git(["add", "."])
    _ = try git(["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid", "commit", "-qm", "sources"])
    let revision = try git(["rev-parse", "HEAD"])
    let cache = try XcodeBaseSourceCache(root: root, base: revision)
    let evidence = try cache.runtimeEvidence(headRevision: revision)
    #expect(evidence.sourcePaths == ["Real.swift", "Link.swift"])
    #expect(evidence.regularSourcePaths == ["Real.swift"])
    #expect(try cache.regularSnapshot(path: "Link.swift", module: "UI") == nil)

    // A type change preserves the path inventory. An unrelated regular addition
    // must not make the changed link eligible for a head-only ownership proof.
    let link = root.appendingPathComponent("Link.swift")
    try FileManager.default.removeItem(at: link)
    try Data("struct Replacement {}".utf8).write(to: link)
    try Data("struct Added {}".utf8).write(to: root.appendingPathComponent("Added.swift"))
    _ = try git(["add", "."])
    _ = try git(["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid", "commit", "-qm", "replace link and add source"])
    let next = try git(["rev-parse", "HEAD"])
    for (old, new) in [(revision, next), (next, revision)] {
        let comparison = try XcodeBaseSourceCache(root: root, base: old).runtimeEvidence(headRevision: new)
        #expect(comparison.validationFailure(ignoringDocumentation: [], allowingAdditions: ["Added.swift"])?.contains("Link.swift") == true)
    }
}

private func verifyActorBoundaryCounterexamples(current: XcodeTestGraph, source: XcodeHeadOnlySources,
                                                changes: [FileChange], base: String, scopedTesting: Bool) throws {
    func select(_ candidate: XcodeTestGraph) -> ImpactReport {
        XcodeHeadOnlySelector.select(current: candidate, source: source, changes: changes, baseRevision: base)
    }
    let graph = try #require(current.dependencies)
    let artifact = try #require(current.buildArtifact)
    for failure in ["missing-index", "shadowed-actor", "qualified-actor", "unknown-attribute"] {
        var candidate = current
        switch failure {
        case "missing-index": candidate.sources["CoreTests:CoreTests.swift"]?.indexedActor = nil
        case "shadowed-actor":
            candidate.buildArtifact?.macroDeclarations = .init(buildInputs: try #require(artifact.helperBindingInputs),
                namesByModule: ["CoreTests": scopedTesting ? ["Suite", "Test", "expect", "MainActor"] : ["MainActor"]],
                testingOnly: scopedTesting ? ["CoreTests": ["Suite", "Test", "expect"]] : nil)
        default:
            let index = try #require(candidate.sources["CoreTests:CoreTests.swift"]?.helperDeclarationIssues?.firstIndex { $0.spelling == "@MainActor" })
            candidate.sources["CoreTests:CoreTests.swift"]?.helperDeclarationIssues?[index].spelling = failure == "qualified-actor" ? "@Swift.MainActor" : "@UnknownActor"
        }
        let report = select(candidate)
        #expect(report.selectedTests.contains(current.tests[0]), "\(failure): \(report.diagnostics)")
        #expect(report.runtimeBoundaryDecisions?.first?.status == "unproven", "\(failure)")
    }
    if scopedTesting {
        var candidate = current
        var shadow = try #require(graph.functions.values.first { $0.module == "App" && $0.name == "label()" })
        shadow.id = SwiftTestingDiscoveryEffects.mainActorSharedGetter
        candidate.dependencies?.functions[shadow.id] = shadow
        let report = select(candidate)
        #expect(report.selectedTests.contains(current.tests[0]))
        #expect(report.runtimeBoundaryDecisions?.first?.status == "unproven")
        #expect(SwiftTestingProcessAudit(target: "CoreTests", current: candidate, graph: try #require(candidate.dependencies)).failure?.contains("Shadowed SDK dependency") == true)
    }
}
