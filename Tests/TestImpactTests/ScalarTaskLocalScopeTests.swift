// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

@Test(arguments: ["scalar", "declarationOnly", "sharedDefer", "callbackGlobal", "reference", "filesystem", "escaping", "alias", "mutableKey", "foreignCallback", "uuid", "uuidCallbackGlobal", "uuidForeignCallback", "uuidAlias", "uuidDefault", "uuidShadow"])
func compiledScalarTaskLocalScopes(scenario: String) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("scalar-tasklocal-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let compiler = try CommandRunner.run("xcrun", ["--find", "swiftc"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let plugins = URL(fileURLWithPath: compiler).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lib/swift/host/plugins/testing")
    let body: String
    switch scenario {
    case "uuidCallbackGlobal": body = "try await Scope.$value.withValue(UUID()) { shared += 1; try await run() }"
    case "uuidForeignCallback": body = "try await Scope.$value.withValue(UUID()) { NotificationCenter.default.post(name: Notification.Name(\"foreign\"), object: nil); try await run() }"
    case "uuidAlias": body = "let key = Scope.$value; try await key.withValue(UUID()) { try await run() }"
    case "uuid", "uuidDefault", "uuidShadow": body = "try await Scope.$value.withValue(UUID()) { try await run() }"
    case "declarationOnly": body = "defer { hook() }; try await run()"
    case "sharedDefer": body = "defer { shared += 1 }; try await run()"
    case "callbackGlobal": body = "try await Scope.$value.withValue(1) { shared += 1; try await run() }"
    case "reference": body = "try await Scope.$value.withValue(Token()) { try await run() }"
    case "filesystem": body = "let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString); try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: url) }; try await Scope.$value.withValue(1) { try await run() }"
    case "escaping": body = "try await Scope.$value.withValue(1) { try await withoutActuallyEscaping(run) { escaped in try await Task { try await escaped() }.value } }"
    case "mutableKey": body = "try await mutableKey.withValue(1) { try await run() }"
    case "alias": body = "let key = Scope.$value; try await key.withValue(1) { try await run() }"
    case "foreignCallback": body = "try await Scope.$value.withValue(1) { NotificationCenter.default.post(name: Notification.Name(\"foreign\"), object: nil); try await run() }"
    default: body = "try await Scope.$value.withValue(1) { try await run() }"
    }
    let declaration = scenario.hasPrefix("uuid") ? "@TaskLocal static var value: UUID?" + (scenario == "uuidDefault" ? " = UUID()" : "") :
        (scenario == "reference" ? "@TaskLocal static var value: Token? = nil" : "@TaskLocal static var value = 0")
    let files = ["RuntimeScope.swift": """
    import Foundation
    import Testing
    nonisolated(unsafe) var shared = 0
    final class Token: @unchecked Sendable { deinit { shared += 1 } }
    \(scenario == "uuidShadow" ? "struct UUID: Sendable { let token = Token() }" : "")
    enum Scope { \(declaration) }
    \(scenario == "mutableKey" ? "nonisolated(unsafe) var mutableKey = Scope.$value" : "")
    func hook() {}
    struct Marker: TestTrait, SuiteTrait, TestScoping {
        var isRecursive: Bool { true }
        func provideScope(for test: Test, testCase: Test.Case?, performing run: @Sendable () async throws -> Void) async throws {
            guard testCase != nil else { try await run(); return }
            try await forward(run)
        }
        private func forward(_ run: @Sendable () async throws -> Void) async throws { \(body) }
    }
    @Suite(Marker()) struct Scoped { @Test func one() {} }
    """, "ProductionTests.swift": """
    import Testing
    struct Other { @Test func two() { #expect(true, "after") } }
    """]
    let tests = ["UI/Other/two()", "UI/Scoped/one()"]
    let head = try boundaryGraph(files, tests: tests, root: root, compilerArguments: ["-plugin-path", plugins.path], allowTestDiagnostics: true, compiler: compiler)
    let graph = try #require(head.dependencies)
    // The whole-body SDK contract starts with Swift 6.4's caller-isolated ABI.
    // Older compilers must retain fallback rather than satisfy that contract.
    #if compiler(>=6.4)
    let scalarToolchainSupported = true
    #else
    let scalarToolchainSupported = false
    #endif
    let supported = scenario == "declarationOnly" || ["scalar", "uuid"].contains(scenario) && scalarToolchainSupported
    let audit = try SwiftTestingRuntimeAudit.inspect(head)
    let scopes = audit.callbacks.values.filter(\.scope)
    #expect(!scopes.isEmpty)
    #expect(scopes.allSatisfy { $0.supported } == supported)
    if ["callbackGlobal", "uuidCallbackGlobal"].contains(scenario), scalarToolchainSupported {
        let effects = scopes.flatMap(\.evidence)
        #expect(effects.contains { $0.state?.isEmpty == false })
        // Diagnose the callback's shared write after the TaskLocal wrapper's
        // storage and lifetime have passed their independent contract.
        #expect(effects.allSatisfy { !["scope", "uuidScope"].contains(graph.functions[$0.symbol]?.swiftTestingTaskLocal?.role ?? "") })
    }
    if scenario == "sharedDefer" {
        #expect(scopes.allSatisfy { $0.continuationPathsBounded })
    } else if ["scalar", "callbackGlobal", "foreignCallback", "uuid", "uuidCallbackGlobal", "uuidForeignCallback"].contains(scenario) {
        #expect(scopes.allSatisfy { $0.continuationPathsBounded } == scalarToolchainSupported)
    }
    var base = head.sources
    base["UI:ProductionTests.swift"] = .parse(files["ProductionTests.swift"]!.replacingOccurrences(of: "after", with: "before"), path: "ProductionTests.swift", module: "UI")
    func selected(_ snapshot: XcodeTestGraph) -> [String] {
        XcodeHeadOnlySelector.select(current: snapshot, source: .init(base: base, mappings: snapshot.mappings), changes: [.init(path: "ProductionTests.swift")], baseRevision: "base").selectedTests
    }
    for data in [try GraphArchive.encode(head), try JSONEncoder().encode(head)] {
        #expect(selected(try GraphArchive.decode(data)) == (supported ? [tests[0]] : tests))
    }
    if let path = ProcessInfo.processInfo.environment["IMPACT_RUNTIME_PROOF_DEBUG"] {
        try JSONEncoder().encode(head).write(to: URL(fileURLWithPath: path).appendingPathComponent("scalar-" + scenario + ".json"))
        try JSONEncoder().encode(audit).write(to: URL(fileURLWithPath: path).appendingPathComponent("scalar-" + scenario + "-audit.json"))
    }
    if ["scalar", "uuid"].contains(scenario), scalarToolchainSupported {
        #expect(graph.functions.values.filter { $0.swiftTestingTaskLocal != nil }.count == 6)
        let sil = try String(contentsOf: root.appendingPathComponent("UI.sil"), encoding: .utf8)
        for mutation in ["removeTaskLocalValue", "addTaskLocalValue", "[on_stack]", "copy_addr [take]", "[let]"] {
            let broken = SILParser.parse(sil.replacingOccurrences(of: mutation, with: "unproven_contract"), module: "UI", sourceRoot: root)
            var stale = head
            for (id, node) in broken.functions where graph.functions[id]?.swiftTestingTaskLocal != nil {
                stale.dependencies!.functions[id]?.swiftTestingTaskLocal = node.swiftTestingTaskLocal
                if graph.functions[id]?.swiftTestingTaskLocal?.typesAuthenticated == true && node.swiftTestingTaskLocal != nil {
                    stale.dependencies!.functions[id]?.swiftTestingTaskLocal?.typesAuthenticated = true
                }
            }
            #expect(selected(try GraphArchive.decode(GraphArchive.encode(stale))) == tests, "\(mutation)")
        }
        // Each fragment and its provenance is necessary after either archive round trip.
        for id in graph.functions.keys where graph.functions[id]?.swiftTestingTaskLocal != nil {
            for mutation in ["missing", "version", "references", "state", "dispatch", "uncertainty", "legacyState", "legacyLifetime", "type"] {
                if mutation == "type" && !["storage", "optionalStorage"].contains(graph.functions[id]?.swiftTestingTaskLocal?.role ?? "") { continue }
                var stale = head
                switch mutation {
                case "missing": stale.dependencies!.functions[id]?.swiftTestingTaskLocal = nil
                case "version": stale.dependencies!.functions[id]?.swiftTestingTaskLocal?.version = 0
                case "references": stale.dependencies!.functions[id]?.compilerReferences = nil
                case "state": stale.dependencies!.functions[id]?.stateAccesses?.insert("global:unknown")
                case "dispatch": stale.dependencies!.functions[id]?.dynamicDeclarations.insert("unknown")
                case "uncertainty": stale.dependencies!.functions[id]?.uncertainties.insert("Unknown SDK evidence")
                case "type": stale.dependencies!.functions[id]?.swiftTestingTaskLocal?.typesAuthenticated = false
                case "legacyState": stale.dependencies!.functions[id]?.stateAccesses = nil
                default: stale.dependencies!.functions[id]?.mayDestroyValue = nil
                }
                #expect(selected(try GraphArchive.decode(GraphArchive.encode(stale))) == tests, "\(id): \(mutation)")
            }
        }
        if scenario == "uuid" {
            let address = try #require(graph.functions.values.first { $0.swiftTestingTaskLocal?.role == "optionalStorage" })
            #expect(address.swiftTestingTaskLocal?.authenticatedValueType == "Foundation.UUID")
            for wrongType in [nil, "UI.UUID", "Foundation.URL"] as [String?] {
                var stale = head
                stale.dependencies!.functions[address.id]?.swiftTestingTaskLocal?.authenticatedValueType = wrongType
                #expect(selected(try GraphArchive.decode(GraphArchive.encode(stale))) == tests)
            }
            var shadowed = head
            shadowed.dependencies!.functions[SwiftTestingTaskLocalProof.uuid] = FunctionNode(
                id: SwiftTestingTaskLocalProof.uuid, module: "UI", name: "UUID.init()",
                regions: [.init(path: "RuntimeScope.swift", startLine: 1, endLine: 1)])
            let scope = try #require(graph.functions.values.first { $0.swiftTestingTaskLocal?.role == "uuidScope" })
            #expect(!SwiftTestingRuntimeProof.bounded([scope.id], in: try #require(shadowed.dependencies), scope: true))
            #expect(selected(try GraphArchive.decode(GraphArchive.encode(shadowed))) == tests)
        }
    }
}

/// Exercise the captured SDK contract even when the test runner uses an older
/// compiler. The compiled controls above independently check its SDK's fallback.
@Test(arguments: ["Swift-6.4.4.sil", "UUID-Swift-6.4.4.sil"])
func capturedScalarTaskLocalContract(fixtureName: String) throws {
    let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Fixtures/ScalarTaskLocal")
    let sil = try String(contentsOf: fixture.appendingPathComponent(fixtureName), encoding: .utf8)
    func graph(_ text: String) -> DependencyGraph {
        var graph = DependencyGraph(functions: SILParser.parse(text, module: "UI", sourceRoot: fixture).functions)
        SwiftTestingTaskLocalProof.bind(graph: &graph, compiler: nil)
        return graph
    }
    let captured = graph(sil)
    let scope = try #require(captured.functions.values.first { ["scope", "uuidScope"].contains($0.swiftTestingTaskLocal?.role ?? "") })
    #expect(captured.functions.values.filter { $0.swiftTestingTaskLocal != nil }.count == 6)
    func supported(_ graph: DependencyGraph) -> Bool {
        SwiftTestingRuntimeProof.bounded([scope.id], in: graph, scope: true)
    }
    func roundTrips(_ graph: DependencyGraph) throws -> [DependencyGraph] {
        var snapshot = XcodeTestGraph(targets: [], tests: [])
        snapshot.dependencies = graph
        return try [GraphArchive.encode(snapshot), JSONEncoder().encode(snapshot)].map {
            try #require(GraphArchive.decode($0).dependencies)
        }
    }
    for restored in try roundTrips(captured) {
        #expect(supported(restored))
        #expect(SwiftTestingRuntimeProof.continuationBounded(scope.id, in: restored))
    }
    for mutation in ["removeTaskLocalValue", "addTaskLocalValue", "[on_stack]", "copy_addr [take]", "[let]"] {
        #expect(sil.contains(mutation))
        for restored in try roundTrips(graph(sil.replacingOccurrences(of: mutation, with: "unproven_contract"))) {
            #expect(!supported(restored), "\(mutation)")
            #expect(!SwiftTestingRuntimeProof.continuationBounded(scope.id, in: restored), "\(mutation)")
        }
    }
    for id in captured.functions.keys where captured.functions[id]?.swiftTestingTaskLocal != nil {
        var missing = captured
        missing.functions[id]?.swiftTestingTaskLocal = nil
        for restored in try roundTrips(missing) {
            #expect(!supported(restored), "\(id)")
        }
    }
}
