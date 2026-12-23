// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

@Test(arguments: ["App/A.swift", "App/Info.plist", "UI/Test.swift", "Core/Model.swift"])
func fileInputConditionsKeepDirectRawReaders(path: String) throws {
    let context = FileInputConditionContext(known: ["App/A.swift", "App/Info.plist", "UI/Test.swift", "Core/Model.swift"],
                                            unverified: [], changed: [path])
    let inputs = HeadOnlySourceConditions(knownPaths: context.known, semanticPaths: [], fileInputs: context)
    let condition = UIFeatureMappings.Condition.any([.fileChanged("App/**.swift"), .fileChanged("App/**.plist")])
    #expect(inputs.evaluate(condition).status == (path.hasPrefix("App/") ? .matched : .notMatched))
    // Raw comments remain dependencies of file readers while their executable
    // Swift syntax is unchanged. Callee changes outside the read set are not.
    #expect(inputs.evaluate(.sourceChanged("App/A.swift")).status == .notMatched)
    let decoded = try JSONDecoder().decode(UIFeatureMappings.Condition.self, from: JSONEncoder().encode(condition))
    #expect(decoded.filePatterns == ["App/**.swift", "App/**.plist"])
    #expect(decoded.sourcePatterns.isEmpty)
    #expect(decoded.symbolPatterns.isEmpty)
}

@Test func fileInputConditionsKeepMissingAndTransformedInputsUnresolved() {
    let context = FileInputConditionContext(known: ["App/A.swift", "App/Link.swift"],
                                            unverified: ["App/Link.swift"], changed: ["App/A.swift"])
    #expect(context.evaluate("App/A.swift").status == .unresolved)
    #expect(context.evaluate("App/**.swift").status == .unresolved)
    #expect(context.evaluate("Missing/**").status == .unresolved)
    let complete = FileInputConditionContext(known: ["App/A.swift"], unverified: [], changed: [])
    #expect(complete.evaluate("Future/**.plist").status == .notMatched)
    let missing = HeadOnlySourceConditions(knownPaths: context.known, semanticPaths: [])
    #expect(missing.evaluate(.fileChanged("App/A.swift")).status == .unresolved)
    #expect(missing.evaluate(.fileChanged("../escape")).status == .unresolved)
    #expect(UIConditionContext(sides: []).evaluate(.fileChanged("App/A.swift")).status == .unresolved)
}

@Test func fileInputConditionsRequireActualCapturedGitEvidence() {
    let graph = XcodeTestGraph(targets: [], tests: [])
    #expect(throws: (any Error).self) {
        try FileInputConditionContext.verified(current: graph, source: .init(base: [:]), baseRevision: "base",
                                               changes: [], buildFailure: nil)
    }
}

@Test func fileInputConditionsDoNotBorrowCompilerCallerProofFromOmittedResources() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("file-input-scope-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    func git(_ arguments: [String]) throws -> String {
        try CommandRunner.run("git", arguments, at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func commit() throws -> String {
        _ = try git(["add", "."])
        _ = try git(["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid", "commit", "-qm", "inputs"])
        return try git(["rev-parse", "HEAD"])
    }
    _ = try git(["init", "-q"])
    let resource = "Reference.png", reader = "Core/Reader/scan()", snapshot = "UI/Snapshots/picture()"
    var policy = UIFeatureMappings(features: [
        .init(name: "source-reader", tests: [reader], when: .fileChanged("App.swift")),
        .init(name: "snapshot-reader", tests: [snapshot], when: .fileChanged(resource)),
    ])
    policy.version = 2
    let code = "func value() -> Int { 1 }"
    try Data(code.utf8).write(to: root.appendingPathComponent("App.swift"))
    try Data([0x89, 0x50, 0x4e, 0x47, 0xff]).write(to: root.appendingPathComponent(resource))
    try JSONEncoder().encode(policy).write(to: root.appendingPathComponent(".swift-test-selection.json"))
    let base = try commit()
    try Data([0x89, 0x50, 0x4e, 0x47, 0xff, 0]).write(to: root.appendingPathComponent(resource))
    let head = try commit()
    let exported = root.appendingPathComponent("export")
    try GitChanges.export(base: head, from: root, into: exported)
    let receipt = try CapturedGitExport.capture(root: root, revision: head, baseRevision: base, source: exported)
    // Only the build seals are doubles. Both Git trees, raw bytes, archive
    // receipt and independently scoped historical reads are real.
    var current = XcodeTestGraph(targets: [], tests: [reader, snapshot])
    current.mappings = policy
    current.dependencies = .init(functions: [:], tests: [:])
    current.sources = ["App:App.swift": .parse(code, path: "App.swift", module: "App")]
    current.buildArtifact = .init(revision: head, context: [:], toolchain: "fixture", buildLogDigest: "log",
        buildSettingsDigest: "settings", productsDirectory: root.path, xctestrun: "Tests.xctestrun", products: [:])
    current.buildArtifact?.headOnlyBuildEvidence = .init(buildLogDigest: "log", buildSettingsDigest: "settings", documentation: [], gitExport: receipt)
    let changes = try GitChanges.readComparison(base: base, head: head, at: root)
    let old = try XcodeHeadOnlySources.read(current: current, changes: [], base: base, root: root,
        mappingPath: ".swift-test-selection.json", allowHistoricalCallerProofs: false)
    #expect(!old.hasAuditedCallerInputs)
    let empty = try FileInputConditionContext.verified(current: current, source: old, baseRevision: base, changes: [], buildFailure: nil)
    #expect(empty.evaluate(resource).status == .notMatched)
    #expect(empty.evaluate("App.swift").status == .notMatched)
    let full = try FileInputConditionContext.verified(current: current, source: old, baseRevision: base, changes: changes, buildFailure: nil)
    #expect(full.evaluate(resource).status == .matched)
    #expect(full.evaluate("App.swift").status == .notMatched)
    let reports = try XcodeHeadOnlySelector.scopedReports(current: current,
        requests: .init(scopes: [.init(name: "empty", paths: [])]), changes: changes,
        baseRevision: base, headRevision: head, root: root, mappingPath: ".swift-test-selection.json",
        documentation: [], buildEvidenceFailure: nil)
    #expect(reports.first?.report.selectedTests == [])
    #expect(reports.first?.report.uiConditionDecisions?.allSatisfy { $0.result.status == .notMatched } == true)
    // No compiler/runtime exemption follows. The resource change still has its
    // separate conservative fallback without a supported resource contract.
    let primary = XcodeHeadOnlySelector.select(current: current, source: old, changes: changes, baseRevision: base)
    #expect(primary.diagnostics.contains { $0.code == "head_only_build_input" })
    #expect(primary.selectedTests == current.tests)
    var stale = current
    stale.buildArtifact?.headOnlyBuildEvidence?.gitExport = nil
    #expect(throws: (any Error).self) {
        try FileInputConditionContext.verified(current: stale, source: old, baseRevision: base, changes: [], buildFailure: nil)
    }
    #expect(throws: (any Error).self) {
        try FileInputConditionContext.verified(current: current, source: old, baseRevision: "stale", changes: [], buildFailure: nil)
    }
}
