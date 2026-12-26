// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import SwiftParser
import Testing
@testable import TestImpact

@Test(arguments: ["identity", "guardIdentity", "inverted", "nil", "always", "other", "effect", "wrongCase"], [false, true])
func compiledReviewedCaseScopeProvider(mode: String, callbackGuard: Bool) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("case-provider-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let body: String
    switch mode {
    case "identity": body = "testCase == nil ? nil : self"
    case "guardIdentity": body = "guard testCase != nil else { return nil }; return self"
    case "inverted": body = "testCase == nil ? self : nil"
    case "nil": body = "nil"
    case "always": body = "self"
    case "other": body = "testCase == nil ? nil : Marker()"
    case "effect": body = "shared = true; return testCase == nil ? nil : self"
    default: body = "test.id.description.isEmpty ? nil : self"
    }
    let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures/ReviewedEffects")
    let mapping = try JSONDecoder().decode(UIFeatureMappings.self,
        from: Data(contentsOf: fixture.appendingPathComponent("mappings.json")))
    var rule = try #require(mapping.swiftTestingScopeRules?.first { $0.effect == .caseStorage })
    rule.trait = "Marker"
    var storage = try String(contentsOf: fixture.appendingPathComponent("Storage.swift"), encoding: .utf8)
        .replacingOccurrences(of: "IsolatedStore", with: "Marker")
        .replacingOccurrences(of: "    func provideScope", with: """
            func scopeProvider(for test: Test, testCase: Test.Case?) -> Self? { \(body) }

            func provideScope
        """)
    if !callbackGuard {
        storage = storage.replacingOccurrences(of: "guard testCase != nil else { return try await run() }", with: "")
    }
    let source = storage + """

    nonisolated(unsafe) var shared = false
    @Suite(Marker()) struct Scoped { @Test func one() {} }
    """
    if ["identity", "guardIdentity"].contains(mode) {
        try SwiftTestingScopeSyntax.validate(rule, in: Parser.parse(source: source))
    } else {
        #expect(throws: ImpactError.self) {
            try SwiftTestingScopeSyntax.validate(rule, in: Parser.parse(source: source))
        }
    }
    let files = ["Tests.swift": source]
    let compiler = try CommandRunner.run("xcrun", ["--find", "swiftc"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let plugins = URL(fileURLWithPath: compiler).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lib/swift/host/plugins/testing")
    let snapshot = try boundaryGraph(files, tests: ["UI/Scoped/one()"], root: root, compilerArguments: ["-plugin-path", plugins.path], allowTestDiagnostics: true, compiler: compiler)
    let original = try #require(snapshot.dependencies)
    for representation in ["current", "compact", "json"] {
        let graph: DependencyGraph
        if representation == "current" { graph = original }
        else {
            let data = try representation == "compact" ? GraphArchive.encode(snapshot) : JSONEncoder().encode(snapshot)
            graph = try #require(GraphArchive.decode(data).dependencies)
        }
        let factory = try #require(graph.functions.values.first { $0.swiftTestingRuntimeTraits?.suite == true })
        let witnesses = try #require(factory.swiftTestingRuntimeWitnesses)
        if ["identity", "guardIdentity"].contains(mode) {
            let bindings = SwiftTestingScopeBindings(graph: graph)
            let provider = try bindings.provider(for: "Marker", in: "UI", witnesses: witnesses)
            let callback = try #require(graph.functions.values.first {
                $0.module == "UI" && $0.name == "Marker.provideScope(for:testCase:performing:)"
            })
            // The provider identity proof is independent of the callback's
            // TaskLocal ABI. Verify it on every compiler, including all corrupt
            // evidence controls below. The complete storage contract currently
            // authenticates Swift 6.4's caller-isolated implementation only.
            // Older SDK callbacks must continue to retain fallback.
            #if compiler(>=6.4)
            _ = try bindings.storage(callback, store: "CaseStore", provider: provider)
            #else
            #expect(throws: ImpactError.self) {
                _ = try bindings.storage(callback, store: "CaseStore", provider: provider)
            }
            #endif
            if !callbackGuard {
                #expect(throws: ImpactError.self) { _ = try bindings.storage(callback, store: "CaseStore") }
            }
            var other = callback
            other.nominalTypeContext = "UI.Other"
            #expect(throws: ImpactError.self) { _ = try bindings.storage(other, store: "CaseStore", provider: provider) }
            let witness = try #require(graph.functions.values.first {
                $0.name == "protocol witness for Trait.scopeProvider(for:testCase:) in conformance Marker"
            })
            let concrete = try #require(witness.swiftTestingCaseProvider?.callee)
            for fault in ["legacy", "version", "wrongOwner", "wrongModule", "wrongDeclaration", "witness", "merge", "observedEffect"] {
                var candidate = graph
                switch fault {
                case "legacy": candidate.functions[concrete]?.swiftTestingCaseProvider = nil
                case "version": candidate.functions[concrete]?.swiftTestingCaseProvider?.version = 99
                case "wrongOwner": candidate.functions[concrete]?.nominalTypeContext = "UI.Other"
                case "wrongModule": candidate.functions[concrete]?.module = "Other"
                case "wrongDeclaration": candidate.functions[concrete]?.name = "other()"
                case "witness": candidate.functions[witness.id]?.swiftTestingCaseProvider = nil
                case "merge":
                    var incoming = try #require(candidate.functions[concrete])
                    incoming.swiftTestingCaseProvider = nil
                    candidate.functions[concrete]?.mergeEvidence(incoming)
                default: candidate.functions[concrete]?.stateAccesses = ["shared"]
                }
                #expect(throws: ImpactError.self, "\(representation): \(fault)") {
                    try SwiftTestingScopeBindings(graph: candidate).provider(for: "Marker", in: "UI", witnesses: witnesses)
                }
            }
        } else {
            #expect(throws: ImpactError.self) {
                try SwiftTestingScopeBindings(graph: graph).provider(for: "Marker", in: "UI", witnesses: witnesses)
            }
        }
    }
}
