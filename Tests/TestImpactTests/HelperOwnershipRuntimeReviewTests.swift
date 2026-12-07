// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

@Test func reviewedWitnessImportsPreserveClosedTypesAndLocalBindings() throws {
    let equal = "$s6XCTest14XCTAssertEqual___4file4lineyxyKXK_xyKXKSSyXKs12StaticStringVSutSQRzlF"
    let key = "UI:Tests.swift"
    func blocked(reviewed: Bool, arguments: String = "XCTWaiter.Result", base: String = "", head: String = "",
                 calls: Bool = true, inventory: Bool = true, implicit: Set<String>? = ["ImportedSupport"]) throws -> Bool {
        func snapshot(_ extra: String) -> SwiftSourceSnapshot {
            var result = SwiftSourceSnapshot.parse("import XCTest\nimport ImportedSupport\nfunc test() {}\n" + extra,
                path: "Tests.swift", module: "UI")
            if !inventory {
                for index in result.units.indices { result.units[index].receiverUnsupportedImports = nil }
            }
            return result
        }
        let before = snapshot(base), after = snapshot(head)
        let revisions = [[key: before], [key: after]]
        let formatting = XCTestSourceFileAccess.RunnerInputs.formattingExtensionTypes(in: revisions, runnerKeys: [key],
            reviewedWitnessImports: reviewed)
        var inputs = XCTestSourceFileAccess.RunnerInputs(changedPaths: [], repositoryModules: ["UI"],
            formattingExtensions: formatting, sourceRevisions: revisions, reviewedWitnessImports: reviewed)
        try #require(inputs.record(base: before, head: after, path: "Tests.swift", module: "UI") == nil)
        var node = FunctionNode(id: "test", module: "UI", name: "test()",
            regions: [.init(path: "Tests.swift", startLine: 3, endLine: 3)])
        node.compilerReferences = [equal]
        node.receiverGenericCalls = calls ? [equal + "\t" + arguments] : nil
        var graph = DependencyGraph(functions: [node.id: node])
        graph.compilerImplicitImports = implicit.map { ["UI": $0] }
        return inputs.hasUnverifiedRuntimeWitness(node, in: graph)
    }
    #expect(try blocked(reviewed: false))
    #expect(try !blocked(reviewed: true))
    for arguments in ["Any", "CustomValue", "Foreign.XCTWaiter.Result", "Array<CustomValue>"] {
        #expect(try blocked(reviewed: true, arguments: arguments), "\(arguments)")
    }
    for declaration in ["typealias XCTWaiter = ForeignWaiter", "struct XCTWaiter {}",
                        "extension XCTWaiter.Result: @retroactive TextOutputStreamable {}",
                        "@_exported import OtherSupport"] {
        #expect(try blocked(reviewed: true, base: declaration), "base: \(declaration)")
        #expect(try blocked(reviewed: true, head: declaration), "head: \(declaration)")
    }
    #expect(try blocked(reviewed: true, calls: false))
    #expect(try blocked(reviewed: true, inventory: false))
    #expect(try blocked(reviewed: true, implicit: nil))
}

@Test func reviewedActorImportsDoNotWaiveOtherDeclarationOrLifetimeChecks() {
    func blocker(_ body: String, reviewed: Bool, cleanup: Bool = false, queries: Bool = false) -> String? {
        let source = SwiftSourceSnapshot.parse("import UnknownPackage\n@MainActor final class Example {\n" + body + "\n}",
            path: "UI.swift", module: "UI")
        return XCTestSourceFileAccess.RunnerInputs.valueLifetimeBlocker(in: source, path: "UI.swift",
            reviewedActorImports: reviewed, reviewedSDKCleanup: cleanup, reviewedRuntimeQueries: queries)
    }
    #expect(blocker("", reviewed: false) != nil)
    #expect(blocker("", reviewed: true) == nil)
    #expect(blocker("deinit {}", reviewed: true)?.contains("deinitializer") == true)
    #expect(blocker("@UnknownMacro func value() {}", reviewed: true)?.contains("Missing runner") == true)
    #expect(blocker("let handle: UnsafeRawPointer? = nil", reviewed: true) != nil)
    #expect(blocker("let handle: UnsafeRawPointer? = nil", reviewed: true, cleanup: true) == nil)
    #expect(blocker("deinit {}", reviewed: true, cleanup: true)?.contains("deinitializer") == true)
    #expect(blocker("@UnknownMacro func value() {}", reviewed: true, cleanup: true)?.contains("Missing runner") == true)
    #expect(blocker("let observer: XCTestObservation? = nil", reviewed: true, cleanup: true) != nil)
    #expect(blocker("func value() { objc_getClass(\"Example\") }", reviewed: true, cleanup: true) != nil)
    #expect(blocker("func value() { class_getInstanceMethod(type, selector) }", reviewed: true, cleanup: true) != nil)
    #expect(blocker("func value() { class_getInstanceMethod(type, selector) }", reviewed: true, queries: true) == nil)
    #expect(blocker("func value() { class_replaceMethod(type, selector, implementation, signature) }", reviewed: true, queries: true) != nil)
}

@Test func ownershipRuntimeReviewAuthenticatesSourcesRootsAndScope() throws {
    let snapshot = SwiftSourceSnapshot.parse("func value() {}", path: "UI.swift", module: "UI")
    let node = FunctionNode(id: "root", module: "UI", name: "Suite.test()")
    var graph = XcodeTestGraph(targets: [], tests: ["UI/Suite/test()"])
    graph.modules = ["UI": "UI"]
    graph.dependencies = DependencyGraph()
    graph.dependencies?.functions = ["root": node]
    graph.dependencies?.tests = ["UI/Suite/test()": ["root"]]
    graph.sources = ["UI:UI.swift": snapshot]
    let rule = HelperOwnershipRule(target: "UI", source: "UI.swift", declaration: "Suite.helper", callers: ["UI/Suite"],
        sharedState: [], excluding: graph.tests, rationale: "Reviewed source and runtime effects.")
    var source = XcodeHeadOnlySources(base: graph.sources)
    source.runtimeBoundaryEvidence = .init(baseRevision: "base", headRevision: "head", changedPaths: ["UI.swift"],
        sourcePaths: ["UI.swift"], regularSourcePaths: ["UI.swift"], sourceBlobIDs: [:], buildInputPaths: [])
    graph.buildArtifact = XcodeBuildArtifact(revision: "head", context: [:], toolchain: "sdk", buildLogDigest: "log",
        buildSettingsDigest: "settings", productsDirectory: "", xctestrun: "Tests.xctestrun", products: ["Tests.xctestrun": "run"])
    try authenticateOwnershipReviewBuild(&graph)
    let policy = ExpandedOwnership(rule: rule, states: [:])
    func context(_ current: XcodeTestGraph, _ old: XcodeHeadOnlySources = source, _ scope: ExpandedOwnership = policy) throws -> HelperOwnershipRuntimeContext {
        try #require(HelperOwnershipRuntimeContext.capture(current: current, source: old, tests: Set(current.tests), policy: scope))
    }
    let expected = try context(graph)
    let review = HelperOwnershipRuntimeReview(context: expected, guarantees: HelperOwnershipRuntimeReview.requiredGuarantees,
        evidence: "Reviewed the exact SDK, application and callback closure, including all state observers.")
    #expect(review.matches(expected))
    #expect(try JSONDecoder().decode(HelperOwnershipRuntimeReview.self, from: JSONEncoder().encode(review)) == review)
    var external = graph
    external.dependencies?.functions["root"]?.dependencies.insert("sdk-body")
    #expect(try context(external) != expected)
    var scoped = source
    scoped.base["App:App.swift"] = .parse("func unrelatedAppPlaceholder() {}", path: "App.swift", module: "App")
    #expect(try context(graph, scoped) == expected)
    scoped.runtimeBoundaryEvidence = .init(baseRevision: "different-base", headRevision: "head", changedPaths: ["UI.swift"],
        sourcePaths: ["UI.swift"], regularSourcePaths: ["UI.swift"], sourceBlobIDs: [:], buildInputPaths: [])
    #expect(try context(graph, scoped) != expected)
    for scenario in ["head bytes", "base bytes", "runtime", "compiler effects", "lifecycle", "scope", "build flags", "compiler inputs", "missing binding", "missing source"] {
        var current = graph, old = source, scope = policy
        switch scenario {
        case "head bytes": current.sources["UI:UI.swift"] = .parse("func value() { /* changed */ }", path: "UI.swift", module: "UI")
        case "base bytes": old.base["UI:UI.swift"] = .parse("func other() {}", path: "UI.swift", module: "UI")
        case "runtime": current.buildArtifact?.simulatorRuntimes = "other"
        case "compiler effects": current.dependencies?.functions["root"]?.dependencies.insert("new-external")
        case "lifecycle": current.dependencies?.tests[current.tests[0]]?.insert("new-lifecycle")
        case "scope": scope.rule.sharedState = [.init(name: "changed state", observers: ["UI/Suite"])]
        case "build flags": current.buildArtifact?.context["flags"] = "changed"
        case "compiler inputs":
            current.buildArtifact?.helperBindingBuild?.inputFiles["sdk"] = "other bytes"
            let fingerprint = current.buildArtifact?.helperBindingBuild?.fingerprint
            current.buildArtifact?.helperBindingInputs = fingerprint
        case "missing binding": current.buildArtifact?.helperBindingBuild = nil
        default: current.sources["UI:UI.swift"]?.sourceBlobIDs = nil
        }
        let changed = HelperOwnershipRuntimeContext.capture(current: current, source: old, tests: Set(current.tests), policy: scope)
        #expect(changed.map(review.matches) != true, "\(scenario)")
    }
    for guarantees in [[], Array(review.guarantees.dropLast()), review.guarantees + [review.guarantees[0]]] {
        var invalid = review; invalid.guarantees = guarantees
        #expect(!invalid.matches(expected))
    }
    var empty = review; empty.evidence = "  "
    #expect(!empty.matches(expected))

    var named = policy
    named.states = ["note": .init(readers: ["UI/Notes", "UI/OtherNotes"], neverReads: Set(graph.tests),
        resetBeforeRead: [], resetSources: ["Reset.swift": "reviewed-blob"], rationale: "Reviewed note-state independence.")]
    let namedContext = try context(graph, source, named)
    let namedReview = HelperOwnershipRuntimeReview(context: namedContext, guarantees: review.guarantees, evidence: review.evidence)
    #expect(namedContext != expected)
    for scenario in ["removed state", "renamed state", "added state", "readers", "never reads", "reset before read", "reset sources", "rationale"] {
        var changed = named
        switch scenario {
        case "removed state": changed.states = [:]
        case "renamed state": changed.states = ["other": changed.states["note"]!]
        case "added state": changed.states["other"] = changed.states["note"]
        case "readers": changed.states["note"]?.readers.insert("UI/AdditionalReader")
        case "never reads": changed.states["note"]?.neverReads = []
        case "reset before read": changed.states["note"]?.resetBeforeRead = Set(graph.tests)
        case "reset sources": changed.states["note"]?.resetSources["Reset.swift"] = "changed-blob"
        default: changed.states["note"]?.rationale = "Changed isolation rationale."
        }
        #expect(try !namedReview.matches(context(graph, source, changed)), "\(scenario)")
    }
    var reordered = named
    reordered.states["note"]?.readers = Set(["UI/OtherNotes", "UI/Notes"])
    reordered.rule.runtimeReview = namedReview
    #expect(try context(graph, source, reordered) == namedContext)
}

func authenticateOwnershipReviewBuild(_ graph: inout XcodeTestGraph) throws {
    var artifact = try #require(graph.buildArtifact)
    artifact.simulatorRuntimes = "runtime"
    artifact.helperFormattingBuild = .init(fingerprint: "effective-build", buildLogDigest: artifact.buildLogDigest,
        buildSettingsDigest: artifact.buildSettingsDigest)
    let binding = HelperBindingBuildEvidence(sourceInputs: "sources", inputFiles: ["sdk": "bytes"], importedModules: ["UI": ["XCTest"]],
        buildLogDigest: artifact.buildLogDigest, buildSettingsDigest: artifact.buildSettingsDigest,
        productsDigest: try XcodeGraphCache.key(artifact.products))
    artifact.helperBindingBuild = binding
    artifact.helperBindingInputs = binding.fingerprint
    graph.buildArtifact = artifact
}
