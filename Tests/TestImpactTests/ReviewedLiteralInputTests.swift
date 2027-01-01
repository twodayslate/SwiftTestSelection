// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
import SwiftParser
@testable import TestImpact

@Test(arguments: ["project.pbxproj", "project.xcproj"])
func literalReviewTracksXcodeProjectInventory(file: String) {
    let path = "App.xcodeproj/" + file
    let sources = ["Checks.swift": String(repeating: "a", count: 40)]
    var inventory = sources
    inventory[path] = String(repeating: "b", count: 40)
    let reviewed = ReviewedLiteralInputs.digest(inventory)
    #expect(reviewed != ReviewedLiteralInputs.digest(sources))
    inventory[path] = String(repeating: "c", count: 40)
    #expect(reviewed != ReviewedLiteralInputs.digest(inventory))
}

@Test(arguments: [
    ("#expect(flag, \"new\")", true),
    ("#expect(flag, \"new \\(secret)\")", false),
    ("#expect(anotherFlag, \"new\")", false),
    ("#expect(flag, \"new\" + value)", false),
    ("#expect(flag, \"new\") // other change", false),
    ("#expect(flag, #\"new\"#)", false),
    ("#expect(flag, \"new\")\n    log()", false)
])
func literalReviewIsolatesOnlyTerminalComments(change: String, accepted: Bool) throws {
    func parse(_ statement: String) throws -> String? {
        let before = Parser.parse(source: "struct Rules { @Test func check() { #expect(flag, \"old\") } }")
        let after = Parser.parse(source: "struct Rules { @Test func check() { " + statement + " } }")
        let token = try LiteralSyntax.changedToken(before, after)
        guard let decl = LiteralSyntax.diagnostic(token) else { return nil }
        return try LiteralSyntax.entry(decl, target: "Specs", inventory: ["Specs/Rules/check()"])
    }
    let selected = try? parse(change)
    #expect(selected == (accepted ? "Specs/Rules/check()" : nil))
}

@Test(arguments: ["static ", "lazy ", ""])
func literalReviewRejectsSharedOrLazyStorage(modifier: String) throws {
    let source = """
        struct Checks { @Test func exercise() { let player = Player() } }
        private final class Player { private \(modifier)let reads: Mutex<Int> = Mutex<Int>(0) }
        """
    let tree = Parser.parse(source: source)
    let previous = Parser.parse(source: source.replacingOccurrences(of: "(0)", with: "(1)"))
    let token = try LiteralSyntax.changedToken(previous, tree)
    let rule = ReviewedLiteralInputs.Rule(kind: .privateCounter, target: "Specs", source: "Suite.swift",
        owner: "Player", member: "reads", rationale: "Only constructed by tests")
    let callers = try? LiteralSyntax.constructors(token, tree: tree, rule: rule, inventory: ["Specs/Checks/exercise()"])
    #expect(callers == (modifier.isEmpty ? ["Specs/Checks/exercise()"] : nil))
}

@Test func capturedLiteralStorageNeedsCompilerAgreementAndAnUnchangedFullReview() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("literal-input-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let path = "Checks.swift"
    let ids = ["Specs/Checks/exercise()", "Specs/Checks/unrelated()"]
    let source = """
        import Synchronization
        import Testing
        struct Checks {
            @Test func exercise() { let player = Player(); #expect(player.value == 0) }
            @Test func unrelated() { #expect(1 + 2 == 3) }
        }
        private final class Player {
            private let reads: Mutex<Int> = Mutex<Int>(0)
            var value: Int { reads.withLock { $0 } }
        }
        """
    let compiler = URL(fileURLWithPath: try CommandRunner.run("xcrun", ["--find", "swiftc"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines))
    let plugins = compiler.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lib/swift/host/plugins/testing").path
    #if arch(arm64)
    let triple = "arm64-apple-macosx15.0"
    #else
    let triple = "x86_64-apple-macosx15.0"
    #endif
    var current = try boundaryGraph([path: source], tests: ids, root: root,
        compilerArguments: ["-target", triple, "-plugin-path", plugins],
        module: "Specs", target: "Specs", allowTestDiagnostics: true)
    current.targets[0].productType = "com.apple.product-type.bundle.unit-test"
    func git(_ args: String...) throws -> String {
        try CommandRunner.run("git", args, at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func commit() throws -> String {
        _ = try git("add", path, ".swift-test-selection.json")
        _ = try git("-c","user.name=Tests","-c","user.email=tests@example.invalid","commit","-qm","literal fixture")
        return try git("rev-parse","HEAD")
    }
    _ = try git("init", "-q")
    let digest = ReviewedLiteralInputs.digest([path: try git("hash-object",path)])
    var mapping = UIFeatureMappings(version: 3, features: [], runtimeDependencyPolicy: .declared)
    mapping.sourceLocationPolicy = .diagnosticLineColumn
    mapping.literalInputs = .init(sourceDigest: digest, rules: [
        .init(kind: .privateCounter, target: "Specs", source: path, owner: "Player", member: "reads",
              rationale: "Each caller owns a fresh instance and never publishes it.")
    ])
    try mapping.validate()
    current.mappings = mapping
    try JSONEncoder().encode(mapping).write(to: root.appendingPathComponent(".swift-test-selection.json"))
    try Data(source.replacingOccurrences(of: "(0)", with: "(1)").utf8).write(to: root.appendingPathComponent(path))
    let base = try commit()
    try Data(source.utf8).write(to: root.appendingPathComponent(path))
    let head = try commit()
    let exported = root.appendingPathComponent("export")
    try GitChanges.export(base: head, from: root, into: exported)
    let receipt = try CapturedGitExport.capture(root: root, revision: head, baseRevision: base, source: exported)
    // Real compiler graph and Git exports. Only the Xcode build receipts are fixture data.
    current.buildArtifact = .init(revision: head, context: [:], toolchain: "native fixture", buildLogDigest: "log",
        buildSettingsDigest: "settings", productsDirectory: root.path, xctestrun: "Fixture.xctestrun", products: [:])
    current.buildArtifact?.headOnlyBuildEvidence = .init(buildLogDigest: "log", buildSettingsDigest: "settings", documentation: [],
        gitExport: receipt, resourceInputs: [], hasOnlySystemClangInputs: true)
    let changes = try GitChanges.readComparison(base: base, head: head, at: root)
    let old = try XcodeHeadOnlySources.read(current: current, changes: changes, base: base, root: root, mappingPath: ".swift-test-selection.json")
    // A known runtime uncertainty unrelated to the changed value.
    current.dependencies?.testDiagnostics[ids[1], default: []].append(SwiftTestingDiscoveryRoots.unresolvedEffects)
    for scenario in ["complete","unknown-effect","missing-policy","drift","resource","incomplete","other-caller","changed-scope","missing-build"] {
        var graph = current, historical = old
        switch scenario {
        case "unknown-effect": graph.dependencies?.testDiagnostics[ids[1], default: []].append("Unknown runtime")
        case "missing-policy": historical.mappings?.literalInputs = nil
        case "drift":
            graph.mappings?.literalInputs?.sourceDigest = String(repeating: "0", count: 64)
            historical.mappings = graph.mappings
        case "resource": graph.buildArtifact?.headOnlyBuildEvidence?.resourceInputs = [path]
        case "incomplete": graph.dependencies?.tests[ids[1]] = []
        case "other-caller":
            let roots = graph.dependencies?.tests[ids[0]] ?? []
            graph.dependencies?.tests[ids[1], default: []].formUnion(roots)
        case "changed-scope": historical.unverifiedScopedProcesses.insert("Specs")
        case "missing-build": graph.buildArtifact = nil
        default: break
        }
        let report = XcodeHeadOnlySelector.select(current: graph, source: historical, changes: changes, baseRevision: base)
        #expect(report.selectedTests == (scenario == "complete" ? [ids[0]] : ids),
                "\(scenario): \(String(describing: report.literalInputDecision)) \(report.diagnostics.map(\.message))")
        #expect((report.literalInputDecision?.status == "validated") == (scenario == "complete"), "\(scenario)")
    }
}

@Test(arguments: [
    ("if Startup.mode == \"search\" { Catalog.install() }", true),
    ("if Startup.mode != \"search\" { Catalog.install() }", false),
    ("if Startup.mode == \"search\" {} else { Catalog.install() }", false),
    ("if Startup.mode == \"search\" { Catalog.install() }; Catalog.install()", false),
    ("if Startup.mode == \"search\" { task { Catalog.install() } }", false),
    ("if Startup.mode == \"other\" { Catalog.install() }", false),
    ("if Startup.mode == \"search\" || override { Catalog.install() }", false)
])
func literalReviewRequiresUniqueDirectFixtureGuard(body: String, accepted: Bool) {
    let binding = LaunchEnvironmentRule(target: "UI", applicationTarget: "App", source: "Startup.swift",
        sourceBlob: String(repeating: "0", count: 40), declaration: "Startup.mode", key: "MODE", rationale: "Only search mode")
    let tree = Parser.parse(source: "func prepare() { " + body + " }")
    let function = try? LiteralSyntax.guardedCall(tree, binding: binding, owner: "Catalog", member: "install", mode: "search")
    #expect((function?.name.text == "prepare") == accepted)
}
