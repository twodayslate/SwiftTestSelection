// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

private func maintenanceGraph(value: Int = 1) -> XcodeTestGraph {
    let files = ["App.swift": "func checkout() -> Int { shared() + \(value) }\nfunc shared() -> Int { 1 }",
                 "UI.swift": "import XCTest\nfinal class Checkout: XCTestCase { func testBuy() {} }\nfinal class Login: XCTestCase { func testLogin() {} }\nfinal class NewSuite: XCTestCase { func testNew() {} }"]
    var graph = XcodeTestGraph(targets: [.init(name: "App", productType: "com.apple.product-type.application", sourceFiles: ["App.swift"]),
        .init(name: "UI", productType: "com.apple.product-type.bundle.ui-testing", sourceFiles: ["UI.swift"])],
        tests: ["UI/Checkout/testBuy()", "UI/Login/testLogin()", "UI/NewSuite/testNew()"])
    graph.modules = ["App": "App", "UI": "UI"]
    var dependencies = DependencyGraph()
    dependencies.compilerImplicitImports = ["App": [], "UI": []]
    for (path, text) in files {
        let module = path == "App.swift" ? "App" : "UI"
        let source = SwiftSourceSnapshot.parse(text, path: path, module: module)
        graph.sources[module + ":" + path] = source
        for unit in source.units where unit.kind == "function" {
            let name = module == "App" ? (unit.region.startLine == 1 ? "checkout()" : "shared()") : unit.scope + "." + unit.helperCallableName! + "()"
            let id = module + "." + name
            dependencies.functions[id] = .init(id: id, module: module, name: name, regions: [unit.region], dependencies: name == "checkout()" ? ["App.shared()"] : [])
        }
    }
    for test in graph.tests {
        let parts = test.split(separator: "/")
        dependencies.tests[test] = ["UI." + parts[1] + "." + parts[2]]
    }
    graph.dependencies = dependencies
    graph.mappings = .init(fixtures: ["checkout": ["UI/Checkout"]], features: [
        .init(name: "checkout", symbols: ["App.checkout()"], fixtures: ["checkout"]),
        .init(name: "authentication", symbols: ["App.shared()"], tests: ["UI/Login"], dependsOn: ["checkout"])
    ], runtimeDependencyPolicy: .declared)
    return graph
}

@Test func mappingMaintenanceRepairsStaleEntriesAndPreservesPolicies() throws {
    var graph = maintenanceGraph()
    graph.mappings!.features[0].symbols = ["App.checkout()", "App.oldName()"]
    let audit = MappingMaintenance.inspect(graph)
    #expect(!audit.valid)
    #expect(audit.rules.first { $0.name == "checkout" }?.unresolvedEntries == ["symbols: App.oldName()"])
    #expect(audit.unmappedUITests == ["UI/NewSuite/testNew()"])
    var proposed = graph.mappings!
    proposed.features[0].symbols = ["App.checkout()"]
    proposed.features.append(.init(name: "new-suite", symbols: ["App.shared()"], tests: ["UI/NewSuite"]))
    let review = MappingMaintenance.review(current: graph, proposed: proposed)
    #expect(review.proposed?.valid == true)
    #expect(review.proposed?.unmappedUITests.isEmpty == true)
    #expect(review.preview == nil)
    #expect(graph.mappings!.features.count == 2)
    #expect(proposed.runtimeDependencyPolicy == graph.mappings!.runtimeDependencyPolicy)
    #expect(proposed.fixtures == graph.mappings!.fixtures)
    #expect(proposed.features[1].dependsOn == graph.mappings!.features[1].dependsOn)
    _ = try JSONDecoder().decode(MappingMaintenance.self, from: JSONEncoder().encode(review))
}

@Test func mappingMaintenanceRequiresUniqueUISourceForOwnershipRule() throws {
    var graph = maintenanceGraph()
    var proposed = try #require(graph.mappings)
    let rule = HelperOwnershipRule(target: "UI", source: "UI.swift", declaration: "Checkout.removedHelper",
        callers: ["UI/Checkout"], sharedState: [], excluding: ["UI/Login/testLogin()"], rationale: "Independent fixtures.")
    proposed.helperOwnershipRules = [rule]
    let headOnly = try #require(MappingMaintenance.review(current: graph, proposed: proposed).proposed)
    #expect(headOnly.valid)
    #expect(headOnly.suggestions.contains { $0.contains(rule.declaration) })
    var base = graph
    #expect(MappingMaintenance.review(current: graph, proposed: proposed, previous: base).proposed?.valid == false)
    base.sources["UI:UI.swift"] = .parse("class Checkout { func removedHelper() {} }", path: "UI.swift", module: "UI")
    #expect(MappingMaintenance.review(current: graph, proposed: proposed, previous: base).proposed?.valid == true)
    var external = base
    external.unsupportedSourceInputs = ["UI": ["/external/Extra.swift"]]
    let uninspected = try #require(MappingMaintenance.review(current: graph, proposed: proposed, previous: external).proposed)
    #expect(!uninspected.valid)
    #expect(uninspected.errors.contains { $0.contains(rule.declaration) && $0.contains("/external/Extra.swift") })
    external.unsupportedSourceInputs = ["App": ["/external/Extra.swift"]]
    #expect(MappingMaintenance.review(current: graph, proposed: proposed, previous: external).proposed?.valid == true)
    base.targets[1].sourceFiles.insert("Support.swift")
    base.targets[1].sourceFiles.insert("Aliases.swift")
    base.sources["UI:Aliases.swift"] = .parse("typealias BaseCase = Checkout; class Other {}",
                                             path: "Aliases.swift", module: "UI")
    for (aliases, owner, valid) in [("", "Checkout", false), ("", "UI.Checkout", false),
                                    ("private typealias Case = BaseCase", "Case", false),
                                    ("typealias Case<T> = T", "Case<Checkout>", false),
                                    ("private typealias Case = Other", "Case", true),
                                    ("", "Int", true), ("", "Swift.Int", true),
                                    ("typealias Int = Checkout", "Swift.Int", true),
                                    ("enum Swift { typealias Int = Checkout }", "Swift.Int", false),
                                    ("import struct Support.Swift", "Swift.Int", false)] {
        base.sources["UI:Support.swift"] = .parse(aliases + "\nextension " + owner + " { func removedHelper(_ n: Int) {} }",
                                                 path: "Support.swift", module: "UI")
        let sibling = try #require(MappingMaintenance.review(current: graph, proposed: proposed, previous: base).proposed)
        #expect(sibling.valid == valid, "\(owner) \(sibling.errors)")
        #expect(sibling.errors.contains { $0.contains("Support.swift") && $0.contains(rule.declaration) } == !valid)
    }
    base.sources["UI:Support.swift"] = .parse("extension Checkout { func removedHelper() {} }", path: "Support.swift", module: "UI")
    var legacy = base
    var sibling = try #require(legacy.sources["UI:Support.swift"])
    for index in sibling.units.indices { sibling.units[index].helperCallableName = nil }
    legacy.sources["UI:Support.swift"] = sibling
    let missingNames = try #require(MappingMaintenance.review(current: graph, proposed: proposed, previous: legacy).proposed)
    #expect(!missingNames.valid)
    #expect(missingNames.errors.contains { $0.contains("Missing member names in Support.swift") && $0.contains(rule.declaration) })
    var moved = base
    moved.targets[1].sourceFiles.remove(rule.source)
    moved.sources["UI:UI.swift"] = nil
    let conflict = try #require(MappingMaintenance.review(current: graph, proposed: proposed, previous: moved).proposed)
    #expect(conflict.errors.contains { $0.contains("Support.swift") && $0.contains(rule.declaration) })
    var incomplete = base
    incomplete.sources["UI:Support.swift"] = nil
    #expect(MappingMaintenance.review(current: graph, proposed: proposed, previous: incomplete).proposed?.valid == false)
    base.targets[1].sourceFiles.remove("Aliases.swift")
    base.targets[1].sourceFiles.remove("Support.swift")
    base.sources["UI:UI.swift"] = .parse("class Checkout { func removedHelper() {}; func removedHelper(_ n: Int) {} }", path: "UI.swift", module: "UI")
    let ambiguous = try #require(MappingMaintenance.review(current: graph, proposed: proposed, previous: base).proposed)
    #expect(!ambiguous.valid)
    #expect(ambiguous.errors.contains { $0.contains("Ambiguous") && $0.contains(rule.declaration) })
    for path in ["Missing.swift", "App.swift", "UI.swift"] {
        if path == "UI.swift" { graph.targets[0].sourceFiles.insert(path) }
        proposed.helperOwnershipRules?[0].source = path
        let audit = try #require(MappingMaintenance.review(current: graph, proposed: proposed).proposed)
        #expect(!audit.valid)
        #expect(audit.errors.contains { $0.contains(path) && $0.contains(rule.declaration) })
    }
    graph.targets[0].sourceFiles.remove("UI.swift")
    graph.targets[1].productType = "com.apple.product-type.bundle.unit-test"
    #expect(MappingMaintenance.review(current: graph, proposed: proposed).proposed?.valid == false)
}

@Test func mappingMaintenanceValidatesResetPinsAgainstCapturedHashes() throws {
    var graph = maintenanceGraph()
    var policy = try #require(graph.mappings)
    policy.version = 3
    policy.fixtures?["readers"] = ["UI/Login/testLogin()"]
    let hashes = try #require(graph.sources["App:App.swift"]?.sourceBlobIDs)
    let expected = try #require(hashes.first { $0.count == 40 })
    graph.buildArtifact = .init(revision: String(repeating: "a", count: 40), context: [:], toolchain: "fixture",
        buildLogDigest: "", buildSettingsDigest: "", productsDirectory: "", xctestrun: "", products: [:])
    for (path, pin) in [("App.swift", expected), ("App.swift", try #require(hashes.first { $0.count == 64 })),
                        ("Missing.swift", expected), ("App.swift", String(repeating: "0", count: 40))] {
        policy.fixtureStates = ["login": .init(readerGroups: ["readers"], neverReadsGroups: [], resetBeforeReadGroups: ["readers"],
            rationale: "The fixture resets before reading.", resetSources: [path: pin])]
        let audit = try #require(MappingMaintenance.review(current: graph, proposed: policy).proposed)
        let matches = path == "App.swift" && pin == expected
        #expect(audit.valid == matches)
        #expect(audit.errors.contains { $0.contains(path) && $0.contains(pin) } == !matches)
    }
}

@Test func mappingMaintenancePreviewsWideningNarrowingAndExplainsSharedPaths() throws {
    var base = maintenanceGraph(), head = maintenanceGraph(value: 2)
    let newSuite = UIFeatureMappings.Feature(name: "new-suite", symbols: ["App.shared()"], tests: ["UI/NewSuite"])
    base.mappings!.features.append(newSuite)
    head.mappings!.features.append(newSuite)
    var broad = head.mappings!
    broad.features[0].tests = ["UI"]
    let changes = [FileChange(path: "App.swift")]
    let widened = try #require(MappingMaintenance.review(current: head, proposed: broad, previous: base, changes: changes).preview)
    #expect(widened.addedTests == ["UI/NewSuite/testNew()"])
    #expect(widened.removedTests.isEmpty)
    #expect(widened.after.explanations.contains { $0.kind == "explicitMapping" })
    var broadHead = head; broadHead.mappings = broad
    let narrowed = try #require(MappingMaintenance.review(current: broadHead, proposed: head.mappings, previous: base, changes: changes).preview)
    #expect(narrowed.removedSuites == ["UI/NewSuite"])
    #expect(MappingMaintenance.inspect(broadHead).suggestions.contains { $0.contains("75%") })
    #expect(MappingMaintenance.inspect(broadHead).suggestions.contains { $0.contains("overlaps") })
    // An unresolved operand is preserved in the real selector's condition output.
    var condition = head.mappings!
    condition.version = 2
    condition.features[0] = .init(name: "checkout", tests: ["UI/Checkout"], when: .all([.symbolChanged("App.checkout()"), .symbolChanged("App.missing()")]))
    let uncertain = MappingMaintenance.review(current: head, proposed: condition, previous: base, changes: changes)
    #expect(uncertain.proposed?.valid == false)
    #expect(uncertain.preview?.after.uiConditionDecisions?.isEmpty == false)
    #expect(uncertain.preview?.newFallbacks.isEmpty == false)
}

@Test func mappingMaintenanceRejectsCapturedSourceParsingFailures() throws {
    let base = maintenanceGraph()
    #expect(MappingMaintenance.inspect(base).valid)
    var head = maintenanceGraph(value: 2)
    head.sources["App:App.swift"] = SwiftSourceSnapshot.parse(
        "func checkout() -> Int { shared() + 2 }\nfunc shared() -> Int { 1",
        path: "App.swift", module: "App")
    let sourceDiagnostics = try #require(head.sources["App:App.swift"]?.diagnostics)
    try #require(!sourceDiagnostics.isEmpty)
    // The review consumes saved captures, including parser failures retained in
    // source metadata independently of otherwise valid mappings/compiler roots.
    head = try GraphArchive.decode(GraphArchive.encode(head))
    let review = MappingMaintenance.review(current: head, proposed: head.mappings,
        previous: base, changes: [.init(path: "App.swift")])
    let proposed = try #require(review.proposed)
    for audit in [review.current, proposed] {
        #expect(!audit.valid)
        #expect(audit.errors.isEmpty)
        #expect(audit.graphDiagnostics == sourceDiagnostics.sorted())
    }
    let preview = try #require(review.preview)
    for report in [preview.before, preview.after] {
        #expect(report.selectedTests == head.tests.sorted())
        for message in sourceDiagnostics {
            #expect(report.diagnostics.contains { $0.code == "incomplete_graph" && $0.message == message })
        }
    }
}

@Test(arguments: ["runtime", "unknown-lifecycle", "missing-entry", "missing-function", "missing-graph",
                  "unknown-test", "duplicate-test", "source", "graph", "snapshot", "mapping"])
func mappingAuditSeparatesRuntimeWarningsFromConfigurationFailures(scenario: String) throws {
    var snapshot = maintenanceGraph()
    let test = try #require(snapshot.tests.first)
    snapshot.dependencies?.testDiagnostics[test] = [SwiftTestingDiscoveryRoots.traitRuntimeEvidence,
        SwiftTestingDiscoveryRoots.unresolvedEffects]
    switch scenario {
    case "unknown-lifecycle": snapshot.dependencies?.testDiagnostics[test]?.append("Unknown inherited setup")
    case "missing-entry": snapshot.dependencies?.testDiagnostics[test]?.append(SwiftTestingDiscoveryRoots.missingEvidence)
    case "missing-function":
        let root = try #require(snapshot.dependencies?.tests[test]?.first)
        snapshot.dependencies?.functions.removeValue(forKey: root)
    case "missing-graph": snapshot.dependencies = nil
    case "unknown-test": snapshot.dependencies?.testDiagnostics["UI/Unknown/missing()"] = [SwiftTestingDiscoveryRoots.runtimeEvidence]
    case "duplicate-test": snapshot.tests.append(test)
    case "source": snapshot.sources["App:App.swift"]?.diagnostics = ["Incomplete source parse"]
    case "graph": snapshot.dependencies?.diagnostics = ["Incomplete compiler extraction"]
    case "snapshot": snapshot.diagnostics = ["Missing source inventory"]
    case "mapping": snapshot.mappings?.features[0].symbols = ["App.missing()"]
    default: break
    }
    let audit = MappingMaintenance.inspect(snapshot)
    #expect(!audit.valid)
    #expect(audit.configurationValid == (scenario == "runtime"), "\(audit)")
    if scenario == "runtime" {
        #expect(audit.graphDiagnostics == [SwiftTestingDiscoveryRoots.traitRuntimeEvidence,
            SwiftTestingDiscoveryRoots.unresolvedEffects].sorted())
        let review = MappingMaintenance.review(current: snapshot, proposed: snapshot.mappings, previous: snapshot, changes: [])
        #expect(review.preview?.after.selectedTests.isEmpty == true)
        #expect(review.preview?.after.diagnostics.isEmpty == true)
    }
    let restored = try JSONDecoder().decode(MappingMaintenance.Audit.self, from: JSONEncoder().encode(audit))
    #expect(restored.configurationValid == audit.configurationValid)
    var legacy = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(audit)) as? [String: Any])
    legacy.removeValue(forKey: "configurationValid")
    #expect(try JSONDecoder().decode(MappingMaintenance.Audit.self, from: JSONSerialization.data(withJSONObject: legacy)).configurationValid == nil)
}

@Test func mappingReviewDistinguishesLocalScopeAndExecutionTierRemovals() throws {
    let graph = maintenanceGraph()
    let tests = graph.tests.sorted(), retained = tests[0], removed = tests[1], moved = tests[2]
    var before = ImpactReport(baseRevision: "base", totalTests: 3, selectedTests: tests, explanations: [],
        fullRunReasons: [], changedFiles: [], unreferencedChanges: [], limitations: [])
    var after = before
    after.selectedTests = [retained, moved]
    after.explanations = [.init(test: retained, reason: "Independent checkout fixture", revision: "head", path: [], kind: "explicitMapping")]
    let scope = SelectionScope(name: "regression", paths: [])
    before.selectionScopes = [.init(scope: scope, report: before)]
    var scoped = after
    scoped.selectedTests = [moved]
    scoped.explanations = []
    after.selectionScopes = [.init(scope: scope, report: scoped)]
    let comparison = try MappingRunComparison(before: before, after: after, candidates: Set(tests),
        tiersBefore: ["base": [retained, moved], "regression": [moved, removed]],
        tiersAfter: ["base": [retained], "regression": [moved]], inventory: Set(tests))
    #expect(comparison.primary.delta.removed == [removed])
    #expect(comparison.primary.retainedCandidates[retained]?.first?.kind == "explicitMapping")
    #expect(comparison.scopes["regression"]?.delta.removed == [retained, removed])
    #expect(comparison.executionTiers?["base"]?.removed == [moved])
    #expect(comparison.finalExecution?.beforeCount == 3)
    #expect(comparison.finalExecution?.removed == [removed])
    #expect(comparison.retainedByExecutionTiers?[moved] == ["regression"])
    #expect(throws: ImpactError.self) {
        try MappingRunComparison(before: before, after: after, candidates: [], tiersBefore: [:],
                                 tiersAfter: ["base": ["stale"]], inventory: Set(tests))
    }
    var proposed = try #require(graph.mappings)
    proposed.fixtures?["checkout"] = [retained]
    let changed = MappingMaintenance.review(current: graph, proposed: proposed)
    #expect(changed.groupChanges?["checkout"]?.selectors.removed == ["UI/Checkout"])
    #expect(changed.groupChanges?["checkout"]?.selectors.added == [retained])
    #expect(changed.groupChanges?["checkout"]?.methods.removed.isEmpty == true)
}
