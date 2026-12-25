// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

@Test func capturedMainActorScopeLifetime() throws {
    let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Fixtures/MainActorScope")
    let sil = try String(contentsOf: fixture.appendingPathComponent("Swift-6.4.4.sil"), encoding: .utf8)
    let root = "$s2UI7forwardyyyyYaYbKXEYaKF"
    func graph(_ text: String) -> DependencyGraph {
        DependencyGraph(functions: SILParser.parse(text, module: "UI", sourceRoot: fixture).functions)
    }
    func restored(_ graph: DependencyGraph) throws -> [DependencyGraph] {
        var snapshot = XcodeTestGraph(targets: [], tests: [])
        snapshot.dependencies = graph
        return try [GraphArchive.encode(snapshot), JSONEncoder().encode(snapshot)].map {
            try #require(GraphArchive.decode($0).dependencies)
        }
    }
    func supported(_ graph: DependencyGraph) -> Bool {
        SwiftTestingRuntimeProof.bounded([root], in: graph, scope: true)
    }
    let captured = graph(sil)
    let owner = try #require(captured.functions[root])
    #expect(owner.swiftTestingRuntimeBody?.mainActorLifetimeVersion == 1)
    #expect(owner.mayDestroyValue == true) // Keep the raw extraction truthful.
    for copy in try restored(captured) {
        #expect(supported(copy))
        #expect(SwiftTestingRuntimeProof.continuationBounded(root, in: copy))
        #expect(copy.dependencyPath(from: [root], to: ["$s2UI4hookyyF"]) != nil)
    }
    // Each mutation breaks the native ownership/control-flow contract. These
    // controls run even on SDKs that produce a different actor lowering.
    let changes: [(String, String, String)] = [
        ("error release missing", "strong_release %5, loc \"Scope.swift\":6:1", "debug_value %5, loc \"Scope.swift\":6:1"),
        ("double release", "strong_release %5", "strong_release %5\n  strong_release %5"),
        ("retained singleton", "hop_to_executor %5", "strong_retain %5\n  hop_to_executor %5"),
        ("escaped singleton", "hop_to_executor %5", "store %5 to %99 : $*MainActor\n  hop_to_executor %5"),
        ("wrong release", "strong_release %5", "strong_release %3"),
        ("wrong actor", "MainActor.Type", "ProjectActor.Type"),
        ("wrong getter", SwiftTestingMainActorLifetime.getter, "$s2UI9fakeActorScMvg"),
        ("loop", "throw %14", "br bb2(%14 : $any Error)"),
        ("hop after release", "hop_to_executor %5", "strong_release %5\n  hop_to_executor %5"),
        ("aliased actor", "hop_to_executor %5", "%99 = copy_value %5\n  hop_to_executor %99"),
    ]
    for (name, before, after) in changes {
        #expect(sil.contains(before), "Missing mutation operand: \(name)")
        for copy in try restored(graph(sil.replacingOccurrences(of: before, with: after))) {
            #expect(!supported(copy), "\(name)")
        }
    }
    for mutation in ["missing", "old", "future", "state", "lifetime", "extraReference", "shadowSDK"] {
        var stale = captured
        switch mutation {
        case "missing": stale.functions[root]?.swiftTestingRuntimeBody?.mainActorLifetimeVersion = nil
        case "old": stale.functions[root]?.swiftTestingRuntimeBody?.mainActorLifetimeVersion = 0
        case "future": stale.functions[root]?.swiftTestingRuntimeBody?.mainActorLifetimeVersion = 2
        case "state": stale.functions[root]?.stateAccesses = nil
        case "lifetime": stale.functions[root]?.mayDestroyValue = nil
        case "extraReference": stale.functions[root]?.dependencies.insert("unknown")
        default:
            let sdk = SwiftTestingMainActorLifetime.getter
            stale.functions[sdk] = .init(id: sdk, module: "UI", name: "shadow", regions: [.init(path: "Other.swift", startLine: 1, endLine: 1)])
        }
        for copy in try restored(stale) { #expect(!supported(copy), "\(mutation)") }
    }
}
