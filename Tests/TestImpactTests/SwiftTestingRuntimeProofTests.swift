// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

@Test(arguments: ["recursive", "profile", "nested", "scope", "otherProvider", "global", "opaque", "doubleRun", "conditionalRun", "escapedRun", "taskLocal", "arguments", "eager", "referencePayload"])
func compiledTestingRuntimeCallbacks(scenario: String) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("testing-runtime-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let compiler = try CommandRunner.run("xcrun", ["--find", "swiftc"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let plugins = URL(fileURLWithPath: compiler).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lib/swift/host/plugins/testing")
    let identity = "try await run()"
    let scoping = ["scope", "otherProvider", "doubleRun", "conditionalRun", "escapedRun", "taskLocal"].contains(scenario)
    let callback: String
    switch scenario {
    case "doubleRun": callback = identity + "; " + identity
    case "conditionalRun": callback = "if testCase != nil { " + identity + " }"
    case "escapedRun": callback = "try await withoutActuallyEscaping(run) { escaped in try await Task { try await escaped() }.value }"
    case "taskLocal": callback = "try await Context.$value.withValue(true) { try await run() }"
    default: callback = identity
    }
    let provider = """
    struct Provider: TestScoping {
        func provideScope(for test: Test, testCase: Test.Case?, performing run: @Sendable () async throws -> Void) async throws { \(callback) }
    }
    """
    let scopeMethod = "func provideScope(for test: Test, testCase: Test.Case?, performing run: @Sendable () async throws -> Void) async throws { \(callback) }"
    let prepare: String
    switch scenario {
    case "global": prepare = "shared = true"
    case "opaque": prepare = "opaque()"
    default: prepare = "hook()"
    }
    let trait = """
    import Testing
    \(scenario == "taskLocal" ? "enum Context { @TaskLocal static var value = false }" : "")
    nonisolated(unsafe) var shared = false
    @_silgen_name("opaque_runtime") func opaque()
    func hook() {}
    final class Token { deinit { shared = true } }
    \(scenario == "otherProvider" ? provider : "")
    struct Marker: TestTrait, SuiteTrait\(scoping && scenario != "otherProvider" ? ", TestScoping" : "") {
        \(scenario == "referencePayload" ? "let token = Token()" : "")
        var isRecursive: Bool { true }
        func prepare(for test: Test) async throws { \(prepare) }
        \(scoping && scenario != "otherProvider" ? scopeMethod : "")
        \(scenario == "otherProvider" ? "func scopeProvider(for test: Test, testCase: Test.Case?) -> Provider? { Provider() }" : "")
    }
    func makeMarker() -> Marker { \(scenario == "eager" ? "shared = true; " : "")return Marker() }
    """
    let entry = scenario == "arguments" ? "@Test(arguments: [true]) func one(_ value: Bool) {}" : "@Test func one() {}"
    let files = ["Traits.swift": trait, "Tests.swift": """
    import Testing
    @Suite(\(scenario == "eager" ? "makeMarker()" : "Marker()")) struct Scoped { \(scenario == "nested" ? "struct Inner { " + entry + " }" : entry) }
    struct Other { @Test func two() { let _ = 2 } }
    """]
    let tests = ["UI/Other/two()", scenario == "arguments" ? "UI/Scoped/one(_:)" : (scenario == "nested" ? "UI/Scoped/Inner/one()" : "UI/Scoped/one()")]
    // Link the opaque symbol for inventory capture without teaching the
    // analyzer a body for it. The independently captured SIL remains opaque.
    let link: [String]
    if scenario == "opaque" {
        let c = root.appendingPathComponent("opaque.c"), object = root.appendingPathComponent("opaque.o")
        try Data("void opaque_runtime(void) {}".utf8).write(to: c)
        _ = try CommandRunner.run("xcrun", ["clang", "-c", c.path, "-o", object.path], at: root)
        link = [object.path]
    } else { link = [] }
    let flags = ["-plugin-path", plugins.path] + (scenario == "profile" ? ["-profile-generate", "-profile-coverage-mapping"] : [])
    var head = try boundaryGraph(files, tests: tests, root: root, compilerArguments: flags,
        allowTestDiagnostics: true, compiler: compiler, linkArguments: link)
    let graph = try #require(head.dependencies)
    if let directory = ProcessInfo.processInfo.environment["IMPACT_RUNTIME_PROOF_DEBUG"] {
        try JSONEncoder().encode(head).write(to: URL(fileURLWithPath: directory).appendingPathComponent(scenario + ".json"))
        let evaluations = graph.functions.values.filter { $0.swiftTestingRuntimeTraits != nil }.map { node in
            ["name": node.name, "construction": SwiftTestingRuntimeProof.construction(node, in: graph),
             "traits": SwiftTestingRuntimeProof.traits(node, in: graph),
             "callbacks": (node.swiftTestingRuntimeWitnesses ?? [:]).map { id, scope in
                 ["id": id, "scope": scope, "bounded": SwiftTestingRuntimeProof.bounded([id], in: graph, scope: scope)] as [String: Any]
             }] as [String: Any]
        }
        try JSONSerialization.data(withJSONObject: evaluations, options: [.prettyPrinted]).write(to: URL(fileURLWithPath: directory).appendingPathComponent(scenario + "-evaluation.json"))
    }
    // Profiling adds a linked initializer. Callback purity cannot close that
    // separate process-inventory gap even when every callback is modeled.
    let supported = ["recursive", "nested", "scope", "otherProvider"].contains(scenario)
    if scenario == "profile" {
        #expect(graph.functions.values.contains { SwiftTestingRuntimeProof.traits($0, in: graph) })
    }
    let scoped = tests[1]
    if supported {
        #expect(graph.testDiagnostics[scoped]?.isEmpty ?? true, "\(graph.testDiagnostics[scoped] ?? [])")
        #expect(graph.functions[SwiftTestingDiscoveryRoots.processRoot("UI")]?.hasOpaqueRuntimeDependency == false)
    } else {
        #expect(graph.testDiagnostics[scoped]?.isEmpty == false)
    }
    var old = head.sources
    old["UI:Tests.swift"] = SwiftSourceSnapshot.parse(files["Tests.swift"]!.replacingOccurrences(of: "let _ = 2", with: "let _ = 1"), path: "Tests.swift", module: "UI")
    func report(_ snapshot: XcodeTestGraph) -> ImpactReport {
        XcodeHeadOnlySelector.select(current: snapshot, source: .init(base: old, mappings: snapshot.mappings),
            changes: [.init(path: "Tests.swift")], baseRevision: "base")
    }
    for payload in [try GraphArchive.encode(head), try JSONEncoder().encode(head)] {
        let saved = try GraphArchive.decode(payload)
        let result = report(saved)
        #expect(result.selectedTests == (supported ? [tests[0]] : tests).sorted(), "\(scenario): \(result.diagnostics.map(\.message))")
        #expect(result.explanations.contains { $0.test == tests[0] && $0.kind == "dependency" })
    }
    if supported {
        // Preserve genuine callback consumers, even when the callback is pure.
        let hook = try #require(graph.functions.values.first { $0.name == "hook()" })
        #expect(graph.dependencyPath(from: graph.tests[scoped] ?? [], to: [hook.id]) != nil)
        for missing in ["body", "slots", "witness", "oneWitness", "version", "shadowSDK"] {
            var legacy = head
            for id in legacy.dependencies!.functions.keys {
                switch missing {
                case "body": legacy.dependencies!.functions[id]?.swiftTestingRuntimeBody = nil
                case "slots": legacy.dependencies!.functions[id]?.swiftTestingRuntimeTraits = nil
                case "witness": legacy.dependencies!.functions[id]?.swiftTestingRuntimeWitnesses = nil
                case "oneWitness":
                    if let witness = legacy.dependencies!.functions[id]?.swiftTestingRuntimeWitnesses?.keys.sorted().first {
                        legacy.dependencies!.functions[id]?.swiftTestingRuntimeWitnesses?.removeValue(forKey: witness)
                    }
                case "shadowSDK": break
                default: legacy.dependencies!.functions[id]?.swiftTestingRuntimeBody?.version = 0
                }
            }
            if missing == "shadowSDK" {
                let id = "$s7Testing5TraitPAAE8commentsSayAA7CommentVGvg"
                legacy.dependencies!.functions[id] = .init(id: id, module: "UI", name: "shadow", regions: [.init(path: "Traits.swift", startLine: 1, endLine: 1)])
            }
            let restored = try GraphArchive.decode(GraphArchive.encode(legacy))
            #expect(report(restored).selectedTests == tests.sorted(), "\(missing)")
        }
    }
    // App-hosted ownership remains app-hosted; trait purity does not grant
    // the hostless closed-runtime contract or erase production uncertainty.
    head.targets[0].productType = "com.apple.product-type.bundle.unit-test"
    head.runtimeInventory = .init(imports: ["UI": ["App"], "App": []], hosts: ["UI": ["UI", "App"]])
    let boundary = TestRuntimeBoundary(target: "UI", modules: ["UI"], rationale: "Test-only fixture")
    #expect(boundary.validationFailure(in: head) != nil)
}
