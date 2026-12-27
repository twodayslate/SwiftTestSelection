// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

@Test func testBundleIsolationRequiresExplicitDeclaredContract() throws {
    let contract = TestBundleIsolation(target: "Hosted", rationale: "No observable effects outside this test process")
    var policy = UIFeatureMappings(version: 3, features: [], runtimeDependencyPolicy: .declared)
    policy.testBundleIsolation = [contract]
    try policy.validate()
    for failure in ["version", "conservative", "empty", "pattern", "duplicate", "rationale"] {
        var invalid = policy
        switch failure {
        case "version": invalid.version = 2
        case "conservative": invalid.runtimeDependencyPolicy = .conservative
        case "empty": invalid.testBundleIsolation?[0].target = " "
        case "pattern": invalid.testBundleIsolation?[0].target = "*"
        case "duplicate": invalid.testBundleIsolation?.append(contract)
        default: invalid.testBundleIsolation?[0].rationale = " "
        }
        #expect(throws: (any Error).self) { try invalid.validate() }
    }
}

@Test func testBundleIsolationBoundsOnlyVerifiedTestChanges() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    func git(_ arguments: [String]) throws -> String {
        try CommandRunner.run("git", arguments, at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func commit() throws -> String {
        _ = try git(["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid", "commit", "-qam", "inputs"])
        return try git(["rev-parse", "HEAD"])
    }
    let raw = "Other/Tests/reader()", peer = "Other/Tests/peer()"
    let hosted = ["Hosted/Pictures/first()", "Hosted/Pictures/second()"]
    let old = """
        import Testing
        func value() -> Int { 1 }
        struct Pictures {
            @Test func first() { #expect(value() > 0) }
            @Test func second() { #expect(3 > 2) }
        }
        """
    let code = "import Foundation\n" + old.replacingOccurrences(of: "{ 1 }", with: "{ 2 }")
        .replacingOccurrences(of: "value() > 0", with: "value() > 1") + "\nstruct NewCounter {}"
    var policy = UIFeatureMappings(version: 3, features: [
        .init(name: "reader", tests: [raw], when: .fileChanged("Hosted.swift"))
    ], runtimeDependencyPolicy: .declared, ignoredDocumentation: ["**.md"])
    policy.testBundleIsolation = [.init(target: "Hosted", rationale: "Registration and runtime state belong to the hosted test process only.")]
    policy.sourceLocationPolicy = .diagnosticLineColumn
    _ = try git(["init", "-q"])
    let mapping = ".swift-test-selection.json"
    try JSONEncoder().encode(policy).write(to: root.appendingPathComponent(mapping))
    let other = "struct Tests { func peer() {} ; func reader() {} }"
    for (path, text) in ["Hosted.swift": old, "Other.swift": other, "AGENTS.md": "Old"] {
        try Data(text.utf8).write(to: root.appendingPathComponent(path))
    }
    _ = try git(["add", "."])
    let base = try commit()
    let compiler = URL(fileURLWithPath: try CommandRunner.run("xcrun", ["--find", "swiftc"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines))
    let plugins = compiler.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lib/swift/host/plugins/testing")
    var current = try boundaryGraph(["Hosted.swift": code], tests: hosted, root: root,
        compilerArguments: ["-plugin-path", plugins.path], module: "Hosted", target: "Hosted", allowTestDiagnostics: true)
    try Data("New".utf8).write(to: root.appendingPathComponent("AGENTS.md"))
    let head = try commit()
    let exported = root.appendingPathComponent("export")
    try GitChanges.export(base: head, from: root, into: exported)
    let receipt = try CapturedGitExport.capture(root: root, revision: head, baseRevision: base, source: exported)
    current.mappings = policy
    // The changed bundle uses native SIL and linked Testing registrations.
    // The independent peer and XCBuild process/build inventory are test doubles.
    let unit = "com.apple.product-type.bundle.unit-test"
    current.targets[0].productType = unit
    current.targets.append(.init(name: "Other", productType: unit, sourceFiles: ["Other.swift"]))
    current.modules["Other"] = "Other"
    current.sources["Other:Other.swift"] = .parse(other, path: "Other.swift", module: "Other")
    for test in [raw, peer] {
        current.tests.append(test)
        current.dependencies?.tests[test] = [test]
        current.dependencies?.functions[test] = .init(id: test, module: "Other", name: test,
            regions: [.init(path: "Other.swift", startLine: 1, endLine: 1)], uncertainties: ["Global state access"])
        current.dependencies?.testDiagnostics[test] = [SwiftTestingDiscoveryRoots.unresolvedEffects]
    }
    current.runtimeInventory = .init(imports: ["Hosted": ["App"], "App": [], "Other": []],
        hosts: ["Hosted": ["Hosted", "App"], "Other": ["Other"]])
    current.runtimeInventory?.processes = ["Hosted": [.init(role: .appHosted, modules: ["Hosted", "App"])],
                                          "Other": [.init(role: .hostless, modules: ["Other"])]]
    current.buildArtifact = .init(revision: head, context: [:], toolchain: "fixture", buildLogDigest: "log",
        buildSettingsDigest: "settings", productsDirectory: root.path, xctestrun: "Fixture.xctestrun", products: [:])
    current.buildArtifact?.headOnlyBuildEvidence = .init(buildLogDigest: "log", buildSettingsDigest: "settings",
        documentation: ["AGENTS.md"], gitExport: receipt, resourceInputs: [], hasOnlySystemClangInputs: true)
    let changes = try GitChanges.readComparison(base: base, head: head, at: root)
    let source = try XcodeHeadOnlySources.read(current: current, changes: changes, base: base, root: root, mappingPath: mapping)
    func select(_ candidate: XcodeTestGraph, _ historical: XcodeHeadOnlySources) -> ImpactReport {
        XcodeHeadOnlySelector.select(current: candidate, source: historical, changes: changes, baseRevision: base, documentation: ["AGENTS.md"])
    }
    let report = select(current, source)
    #expect(report.testBundleIsolationDecision?.status == "validated", "\(report.testBundleIsolationDecision?.failure ?? "")")
    #expect(report.selectedTests == (hosted + [raw]).sorted(), "\(report.diagnostics.map(\.code))")
    #expect(report.explanations.contains { $0.test == raw && $0.kind == "explicitCondition" })
    #expect(report.diagnostics.contains { $0.code == "head_only_declaration_change" && $0.tests == hosted })
    #expect(report.diagnostics.contains { $0.code == "attached_macro_inputs" && $0.tests == hosted })
    #expect(report.fullRunReasons.isEmpty)
    let registration = try #require(current.dependencies?.swiftTestingRegisteredFactories?["Hosted"]?.first)
    var hostedInjection = current
    hostedInjection.dependencies?.swiftTestingFactoriesByTarget = [:]
    hostedInjection.dependencies?.swiftTestingProcessFailures = ["Hosted": "Unverified host injection"]
    let injectionReport = select(hostedInjection, source)
    #expect(injectionReport.selectedTests == report.selectedTests)
    #expect(injectionReport.testBundleIsolationDecision?.declaredProcessIsolation == ["Hosted": "Unverified host injection"])
    let body = try #require(current.dependencies?.functions.values.first { $0.name == "value()" })
    var positive = current
    positive.dependencies?.functions[peer]?.dependencies.insert(body.id)
    #expect(select(positive, source).explanations.contains { $0.test == peer && $0.kind == "dependency" })
    for failure in ["absent", "policy", "roles", "imports", "links", "shared-registration", "shared-process", "shared-root", "local", "ownership", "missing", "root", "export", "resource", "feature", "hidden"] {
        var candidate = current, historical = source
        switch failure {
        case "absent": candidate.mappings?.testBundleIsolation = nil
        case "policy": historical.mappings?.testBundleIsolation?[0].rationale += " changed"
        case "roles": candidate.runtimeInventory?.processes = nil
        case "imports": candidate.runtimeInventory?.imports["Other"] = ["Hosted"]
        case "links": candidate.dependencies?.swiftTestingFactoriesByTarget = nil
        case "shared-registration": candidate.dependencies?.swiftTestingFactoriesByTarget?["Other"] = [registration]
        case "shared-root": candidate.dependencies?.tests[peer]?.insert(registration)
        case "shared-process":
            candidate.runtimeInventory?.hosts["Other"] = ["Other", "Hosted"]
            candidate.runtimeInventory?.processes?["Other"] = [.init(role: .appHosted, modules: ["Other", "Hosted"])]
        case "local": candidate.dependencies?.swiftTestingRegisteredFactories = nil
        case "ownership": candidate.targets[1].sourceFiles.insert("Hosted.swift")
        case "missing": candidate.sources["Hosted:Hosted.swift"]?.sourceBlobIDs = []
        case "root": candidate.dependencies?.tests[peer] = []
        case "export": candidate.buildArtifact?.headOnlyBuildEvidence?.gitExport = nil
        case "resource": candidate.buildArtifact?.headOnlyBuildEvidence?.resourceInputs = ["Hosted.swift"]
        case "feature": candidate.mappings?.features.append(.init(name: "shared", sources: ["Hosted.swift"], tests: [peer]))
        default:
            // A selection scope cannot hide an edit to the other bundle.
            try Data((other + "\nstruct Added {}").utf8).write(to: root.appendingPathComponent("Other.swift"))
            candidate.buildArtifact?.revision = try commit()
            historical = try XcodeHeadOnlySources.read(current: candidate, changes: changes, base: base, root: root, mappingPath: mapping)
        }
        let result = select(candidate, historical)
        #expect(result.testBundleIsolationDecision?.status != "validated", "\(failure)")
        #expect(result.selectedTests == current.tests.sorted(), "\(failure)")
    }
}
