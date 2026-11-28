// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

@Test func reviewedHelperOwnershipIsLocalToOneFallback() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let caller = "UI/Notes/testCaller()", observer = "UI/Notes/testObserver()"
    let calendar = "UI/Calendar/testDay()", future = "UI/Calendar/testNewCase()"
    let tests = [caller, observer, calendar, future]
    let before = """
    import XCTest
    final class Notes: XCTestCase {
        func testCaller() { oldHelper() }
        func testObserver() {}
        private func oldHelper() { XCTAssertTrue(true) }
    }
    final class Calendar: XCTestCase {
        func testDay() {}
        func testNewCase() {}
    }
    """
    let after = before.replacingOccurrences(of: "oldHelper()", with: "XCTAssertTrue(true)", options: [], range: before.range(of: "oldHelper()"))
        .replacingOccurrences(of: "    private func oldHelper() { XCTAssertTrue(true) }\n", with: "")
    var current = try boundaryGraph(["UI.swift": after], tests: tests, root: root)
    let rule = HelperOwnershipRule(target: "UI", source: "UI.swift", declaration: "Notes.oldHelper",
        callers: [caller], sharedState: [.init(name: "note state", observers: [observer])],
        excluding: [calendar], rationale: "The calendar case initializes its own fixture.")
    current.mappings?.helperOwnershipRules = [rule]
    func write(_ string: String) throws { try Data(string.utf8).write(to: root.appendingPathComponent("UI.swift")) }
    func git(_ args: [String]) throws -> String {
        try CommandRunner.run("git", ["-c", "user.name=Test", "-c", "user.email=test@example.invalid"] + args, at: root)
            .text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    try write(before)
    try JSONEncoder().encode(current.mappings).write(to: root.appendingPathComponent(".swift-test-selection.json"))
    _ = try git(["init", "-q"])
    _ = try git(["add", "UI.swift", ".swift-test-selection.json"])
    _ = try git(["commit", "-qm", "base"])
    let base = try git(["rev-parse", "HEAD"])
    try write(after)
    let added = "public struct Added {}"
    try Data(added.utf8).write(to: root.appendingPathComponent("Added.swift"))
    _ = try git(["add", "Added.swift"])
    _ = try git(["commit", "-qam", "head"])
    current.targets.append(.init(name: "App", productType: "com.apple.product-type.application", sourceFiles: ["Added.swift"]))
    current.modules["App"] = "App"
    current.sources["App:Added.swift"] = SwiftSourceSnapshot.parse(added, path: "Added.swift", module: "App")
    let head = try git(["rev-parse", "HEAD"])
    current.buildArtifact = .init(revision: head, context: [:], toolchain: "fixture", buildLogDigest: "log",
        buildSettingsDigest: "settings", productsDirectory: "", xctestrun: "", products: [:])
    current.buildArtifact?.headOnlyBuildEvidence = .init(buildLogDigest: "log", buildSettingsDigest: "settings", documentation: [])
    let changes = [FileChange(path: "UI.swift")]
    let evidence = try XcodeHeadOnlySources.read(current: current, changes: changes, base: base, root: root, mappingPath: ".swift-test-selection.json")
    func select(_ graph: XcodeTestGraph, _ source: XcodeHeadOnlySources, changes: [FileChange]) -> ImpactReport {
        XcodeHeadOnlySelector.select(current: graph, source: source, changes: changes, baseRevision: base)
    }
    #expect(evidence.runtimeBoundaryEvidence?.addedOnlySourcePaths == ["Added.swift"])
    // Other runtime contracts still see the complete structural uncertainty.
    #expect(evidence.runtimeBoundaryEvidence?.failure != nil)
    let report = select(current, evidence, changes: changes)
    let decision = try #require(report.helperOwnershipDecisions?.first)
    #expect(decision.status == "applied", "\(decision.reason)")
    #expect(decision.excludedFromFallback == [calendar])
    #expect(Set(report.selectedTests) == Set([caller, observer, future]))
    let independent = select(current, evidence, changes: changes + [.init(path: "Fixture.png")])
    #expect(independent.selectedTests.contains(calendar))
    #expect(independent.diagnostics.contains { $0.code == "head_only_build_input" && $0.tests.contains(calendar) })

    for scenario in ["missing policy", "stale head", "unbound exclusion", "shared observer", "historical caller", "no audit", "added to UI", "mismatched added blob"] {
        var graph = current, inputs = evidence, policy = rule
        switch scenario {
        case "added to UI": graph.targets[0].sourceFiles.insert("Added.swift")
        case "mismatched added blob": graph.sources["App:Added.swift"]?.sourceBlobIDs = []
        case "missing policy": inputs.mappings?.helperOwnershipRules = nil
        case "stale head": graph.buildArtifact?.revision = base
        case "unbound exclusion": graph.dependencies?.tests[calendar] = []
        case "no audit": inputs.hasAuditedCallerInputs = false
        case "shared observer": policy.sharedState[0].observers = [calendar]
        default: policy.callers = [observer]
        }
        if policy != rule {
            graph.mappings?.helperOwnershipRules = [policy]
            inputs.mappings?.helperOwnershipRules = [policy]
        }
        let denied = select(graph, inputs, changes: changes)
        #expect(denied.helperOwnershipDecisions?.first?.status == "unproven", "\(scenario)")
        #expect(denied.selectedTests == tests.sorted(), "\(scenario)")
    }
}

@Test func helperOwnershipRejectsEscapesDynamicDispatchAndLifecycle() throws {
    for (definition, use) in [
        ("private func helper() {}", "let escaped = helper; escaped()"),
        ("private func helper() {}", "let delayed = { self.helper() }; delayed()"),
        ("private func helper() {}", "func later() { helper() }; register(later)"),
        ("@objc dynamic func helper() {}", "perform(#selector(helper))"),
        ("override func setUp() {}", "setUp()"),
    ] {
        let snapshot = SwiftSourceSnapshot.parse("""
        import XCTest
        final class Suite: XCTestCase {
            \(definition)
            func testCaller() { \(use) }
        }
        """, path: "UI.swift", module: "UI")
        let helper = try #require(snapshot.units.first { ["helper", "setUp"].contains($0.helperCallableName) })
        #expect(helper.reviewedOwnershipMember != true)
    }
}

@Test func helperOwnershipRejectsContradictoryHeadCompilerEdges() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let text = """
    import XCTest
    final class Notes: XCTestCase {
        private func inspect() { XCTAssertTrue(true) }
        func testRead() { inspect() }
        func testOtherReader() { inspect() }
    }
    final class Calendar: XCTestCase { func testDay() {} }
    """
    let read = "UI/Notes/testRead()", other = "UI/Notes/testOtherReader()", day = "UI/Calendar/testDay()"
    var current = try boundaryGraph(["UI.swift": text], tests: [day, read, other], root: root)
    let snapshot = try #require(current.sources["UI:UI.swift"])
    let blob = try #require(snapshot.sourceBlobIDs?.first)
    current.buildArtifact = .init(revision: "head", context: [:], toolchain: "fixture", buildLogDigest: "log",
        buildSettingsDigest: "settings", productsDirectory: "", xctestrun: "", products: [:])
    current.buildArtifact?.headOnlyBuildEvidence = .init(buildLogDigest: "log", buildSettingsDigest: "settings", documentation: [])
    var rule = HelperOwnershipRule(target: "UI", source: "UI.swift", declaration: "Notes.inspect", callers: [read],
        sharedState: [], excluding: [day], rationale: "Separate fixture.")
    var inputs = XcodeHeadOnlySources(base: ["UI:UI.swift": SwiftSourceSnapshot.parse(text.replacingOccurrences(of: "inspect()", with: "prior()"), path: "UI.swift", module: "UI")])
    inputs.runtimeBoundaryEvidence = .init(baseRevision: "base", headRevision: "head", changedPaths: ["UI.swift"],
        sourcePaths: ["UI.swift"], regularSourcePaths: ["UI.swift"], sourceBlobIDs: ["UI.swift": blob], structuralFailure: nil, buildInputPaths: [])
    func evaluate(_ rule: HelperOwnershipRule) throws -> HelperOwnershipDecision {
        current.mappings?.helperOwnershipRules = [rule]
        inputs.mappings = current.mappings
        return rule.decision(code: "head_only_declaration_change", current: current, sourceEvidence: inputs, baseRevision: "base",
            buildFailure: nil, index: DependencyIndex(try #require(current.dependencies)), callerIndex: .init(current))
    }
    let rejected = try evaluate(rule)
    #expect(rejected.reason == "Compiled caller outside the declared callers: " + other)
    rule.callers = ["UI/Notes"]
    let applied = try evaluate(rule)
    #expect(applied.status == "applied", "\(applied.reason)")
    #expect(applied.excludedFromFallback == [day])
}
