// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import Testing
@testable import TestImpact

private func boundaryFixture() -> XcodeTestGraph {
    var model = XcodeTestGraph(targets: [
        .init(name: "App", productType: "com.apple.product-type.application", sourceFiles: ["App.swift"]),
        .init(name: "Core", productType: "com.apple.product-type.framework", sourceFiles: ["Core.swift"]),
        .init(name: "Tests", productType: "com.apple.product-type.bundle.unit-test", sourceFiles: ["Tests.swift"]),
        .init(name: "Hosted", productType: "com.apple.product-type.bundle.unit-test", sourceFiles: ["Hosted.swift"])
    ], tests: ["Tests/Other/testOther()", "Hosted/Labels/testLabel()"])
    model.modules = ["App": "App", "Core": "Core", "Tests": "Tests", "Hosted": "Hosted"]
    let inputs = ["App": "func label() -> String { \"A to Z\" }", "Core": "func shared() {}",
                  "Tests": "class Other { func testOther() {} }", "Hosted": "class Labels { func testLabel() {} }"]
    for (module, source) in inputs {
        model.sources[module + ":" + module + ".swift"] = SwiftSourceSnapshot.parse(source, path: module + ".swift", module: module)
    }
    func node(_ id: String, _ module: String, _ name: String, _ dependencies: Set<String> = [], _ uncertainties: Set<String> = []) -> FunctionNode {
        FunctionNode(id: id, module: module, name: name, regions: [.init(path: module + ".swift", startLine: 1, endLine: 1)], dependencies: dependencies, uncertainties: uncertainties)
    }
    model.dependencies = DependencyGraph(functions: [
        "label": node("label", "App", "label()"),
        "shared": node("shared", "Core", "shared()", [], ["Global state access", "Indirect function invocation", "Raw pointer operation", "Unresolved project dispatch: Callback.run (incomplete override ancestry)"]),
        "other": node("other", "Tests", "Other.testOther()", ["shared"]),
        "hosted": node("hosted", "Hosted", "Labels.testLabel()", ["label", "shared"])
    ], tests: [model.tests[0]: ["other"], model.tests[1]: ["hosted"]])
    model.runtimeInventory = .init(imports: ["App": ["Core"], "Core": [], "Tests": ["Core"], "Hosted": ["App", "Core"]],
        hosts: ["Tests": ["Tests"], "Hosted": ["Hosted", "App"]])
    var mappings = UIFeatureMappings(features: [], ignoredDocumentation: ["AGENTS.md"])
    mappings.testRuntimeBoundaries = [.init(target: "Tests", modules: ["Tests", "Core"], rationale: "Hostless tests only execute Core and test code; no dynamic loading or cross-process effects.")]
    model.mappings = mappings
    return model
}

private func labelEdit(_ old: XcodeTestGraph) -> XcodeTestGraph {
    var current = old
    current.sources["App:App.swift"] = SwiftSourceSnapshot.parse("func label() -> String { \"Alphabetical\" }", path: "App.swift", module: "App")
    return current
}

@Test func validatedBoundaryScopesUnrelatedUncertaintyAndExplainsEveryExclusion() throws {
    let old = boundaryFixture(), current = labelEdit(old)
    let report = XcodeFineSelector.select(current: current, previous: old, changes: [.init(path: "App.swift")], baseRevision: "base")
    #expect(report.selectedTests == ["Hosted/Labels/testLabel()"])
    #expect(report.explanations.contains { $0.kind == "dependency" })
    #expect(report.runtimeBoundaryDecisions?.count == 2)
    #expect(report.runtimeBoundaryDecisions?.allSatisfy { $0.boundedUncertaintyTests == ["Tests/Other/testOther()"] && $0.changedModules == ["App"] } == true)
    let mixed = XcodeFineSelector.select(current: current, previous: old, changes: [.init(path: "App.swift"), .init(path: "AGENTS.md")], baseRevision: "base")
    #expect(mixed.selectedTests == report.selectedTests)
    #expect(mixed.ignoredChanges == ["AGENTS.md"])
    #expect(try GraphArchive.decode(GraphArchive.encode(current)).runtimeInventory?.hosts == current.runtimeInventory?.hosts)
}

@Test func crossModuleCompilerLocationsPreserveConsumers() {
    var base = boundaryFixture()
    let test = "Hosted/Labels/testLabel()"
    // An emitted body carries a location from App.swift without a call to label.
    base.dependencies!.functions["hosted"]!.dependencies = []
    base.dependencies!.functions["hosted"]!.regions.append(.init(path: "App.swift", startLine: 1, endLine: 1))
    let head = labelEdit(base)
    func select(_ current: XcodeTestGraph) -> ImpactReport {
        XcodeFineSelector.select(current: current, previous: base, changes: [.init(path: "App.swift")], baseRevision: "base")
    }
    let verified = select(head)
    #expect(verified.selectedTests == [test])
    #expect(verified.explanations.contains { $0.test == test && $0.kind == "dependency" && $0.revision == "head" })
    var legacy = head
    legacy.sources["Hosted:Hosted.swift"]?.receiverPhysicalLocations = nil
    let unverified = select(legacy)
    #expect(unverified.selectedTests == [test])
    #expect(unverified.diagnostics.contains { $0.code == "unverified_source_location" && $0.tests == [test] })
    #expect(!unverified.explanations.contains { $0.test == test && $0.kind == "dependency" && $0.revision == "head" })
}

@Test func enumLayoutFallbackRespectsClosedRuntimeModules() {
    var base = boundaryFixture()
    let path = "App.swift"
    let before = "enum Mode: Int { case first; case second }"
    let after = "enum Mode: Int { case second; case first }"
    base.sources["App:App.swift"] = .parse(before, path: path, module: "App")
    base.dependencies!.functions["shared"]!.uncertainties = []
    var head = base
    head.sources["App:App.swift"] = .parse(after, path: path, module: "App")
    let report = XcodeFineSelector.select(current: head, previous: base, changes: [.init(path: path)], baseRevision: "base")
    #expect(report.selectedTests == ["Hosted/Labels/testLabel()"])
    #expect(report.diagnostics.contains { $0.code == "enum_layout_change" })
    #expect(report.runtimeBoundaryDecisions?.count == 2)
    #expect(report.runtimeBoundaryDecisions?.allSatisfy { $0.boundedUncertaintyTests == ["Tests/Other/testOther()"] } == true)
}

@Test(arguments: ["missingBase", "missingInventory", "missingImports", "underdeclared", "unknownModule", "host", "visibleEdge", "incomplete", "unbound", "policyChanged"])
func invalidBoundaryCannotSuppressFallback(failure: String) {
    var old = boundaryFixture()
    switch failure {
    case "missingInventory": old.runtimeInventory = nil
    case "missingImports": old.runtimeInventory!.imports.removeValue(forKey: "Core")
    case "underdeclared": old.mappings!.testRuntimeBoundaries![0].modules.remove("Core")
    case "unknownModule": old.mappings!.testRuntimeBoundaries![0].modules.insert("Absent")
    case "host": old.runtimeInventory!.hosts["Tests"]!.insert("App")
    case "visibleEdge":
        old.dependencies!.functions["shared"]!.dependencies.insert("label")
        old.dependencies!.functions["shared"]!.compilerReferences = ["label"]
    case "incomplete": old.dependencies!.diagnostics.append("Missing compiler module")
    case "unbound": old.dependencies!.tests[old.tests[0]] = []
    default: break
    }
    var current = labelEdit(old)
    if failure == "policyChanged" { current.mappings!.testRuntimeBoundaries![0].rationale += "changed" }
    let report = XcodeFineSelector.select(current: current, previous: failure == "missingBase" ? nil : old,
        changes: [.init(path: "App.swift")], baseRevision: "base")
    #expect(Set(report.selectedTests) == Set(old.tests))
    #expect(report.diagnostics.contains { $0.code == "invalid_runtime_boundary" || $0.code == "base_unavailable" })
}

@Test func boundaryKeepsTestOnlyAndEmptySelectionBehavior() {
    let old = boundaryFixture()
    let empty = XcodeFineSelector.select(current: old, previous: old, changes: [], baseRevision: "base")
    #expect(empty.selectedTests.isEmpty)
    var current = old
    let key = "Tests:Tests.swift"
    let i = current.sources[key]!.units.firstIndex { $0.kind == "function" }!
    current.sources[key]!.units[i].fingerprint += "edit"
    let report = XcodeFineSelector.select(current: current, previous: old, changes: [.init(path: "Tests.swift")], baseRevision: "base")
    #expect(report.selectedTests == [old.tests[0]])
}

@Test func missingSourceSnapshotIsNotAnIgnoredSwiftChange() {
    var current = boundaryFixture()
    current.sources.removeValue(forKey: "Core:Core.swift")
    let report = XcodeFineSelector.select(current: current, previous: current, changes: [.init(path: "Core.swift")], baseRevision: "base")
    #expect(Set(report.selectedTests) == Set(current.tests))
    #expect(report.diagnostics.contains { $0.code == "unclassified_change" })
}

@Test func compilerImportInventoryRejectsUnknownAndBridgingMetadata() throws {
    let valid = Data(#"[{"moduleName":"Core","modulePath":"/Core.swiftmodule"},{"moduleName":"Foundation","modulePath":"/Foundation.swiftmodule"}]"#.utf8)
    #expect(try XcodeRuntimeInventory.projectImports(valid, inventory: ["Tests", "Core"]) == ["Core"])
    for text in ["[]", #"[{"moduleName":"Core","modulePath":"/Core.swiftmodule","newField":true}]"#,
                 #"[{"moduleName":"Core","modulePath":"/Core.swiftmodule","isBridgingHeaderDependency":true}]"#] {
        #expect(throws: ImpactError.self) { try XcodeRuntimeInventory.projectImports(Data(text.utf8), inventory: ["Core"]) }
    }
}

@Test func runtimeInventoryCapturesTransitiveImportsAndAppHosts() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("boundary-inventory-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    var lines: [String] = []
    for (module, dependencies) in ["Core": ["Foundation"], "App": ["Core", "Foundation"], "Tests": ["Core"], "Hosted": ["App", "Core"], "UI": ["Foundation"]] {
        let directory = root.appendingPathComponent(module)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let rows = dependencies.map { ["moduleName": $0, "modulePath": "/" + $0 + ".swiftmodule"] }
        try JSONSerialization.data(withJSONObject: rows).write(to: directory.appendingPathComponent(module + "-dependencies-1.json"))
        lines.append("builtin-SwiftDriver -- swiftc -module-name \(module) -explicit-module-build -output-file-map \(directory.path)/outputs.json" + (module == "UI" ? " -import-objc-header UI.h" : ""))
    }
    let settings: [XcodeBuildSettings] = [
        .init(buildSettings: ["PRODUCT_TYPE": "com.apple.product-type.application", "TARGET_NAME": "App", "PRODUCT_MODULE_NAME": "App", "TARGET_BUILD_DIR": root.path, "EXECUTABLE_PATH": "App.app/App"]),
        .init(buildSettings: ["PRODUCT_TYPE": "com.apple.product-type.bundle.unit-test", "TARGET_NAME": "Tests", "PRODUCT_MODULE_NAME": "Tests", "TEST_HOST": ""]),
        .init(buildSettings: ["PRODUCT_TYPE": "com.apple.product-type.bundle.unit-test", "TARGET_NAME": "Hosted", "PRODUCT_MODULE_NAME": "Hosted", "TEST_HOST": root.path + "/App.app/App"])
    ]
    let log = lines.joined(separator: "\n")
    let inventory = XcodeRuntimeInventory.capture(log: log, settings: settings)
    #expect(inventory.diagnostics.isEmpty)
    #expect(inventory.requiredModules(for: "Tests") == ["Tests", "Core"])
    #expect(inventory.requiredModules(for: "Hosted") == ["Hosted", "App", "Core"])
    #expect(inventory.imports["UI"] == nil)
    #expect(inventory.unavailableModules?["UI"]?.contains("Unsupported") == true)
    let cachedLog = log.replacingOccurrences(of: " -explicit-module-build", with: " -explicit-module-build -cache-compile-job")
    let cached = XcodeRuntimeInventory.capture(log: cachedLog,
        settings: settings, verifiedCASImports: ["Core": ["Foundation"], "App": ["Core", "Foundation"], "Tests": ["Core"], "Hosted": ["App", "Core"]])
    #expect(cached.requiredModules(for: "Tests") == ["Tests", "Core"])
    #expect(cached.requiredModules(for: "Hosted") == ["Hosted", "App", "Core"])
    let unknownCAS = XcodeRuntimeInventory.capture(log: cachedLog, settings: settings)
    #expect(unknownCAS.requiredModules(for: "Tests") == nil)
    #expect(unknownCAS.unavailableModules?["Core"]?.contains("authenticated CAS") == true)
    // A reduced CAS seal cannot adopt a neighboring, unsealed disk map.
    let partial = XcodeRuntimeInventory.capture(log: log, settings: settings, verifiedCASImports: ["Core": ["Foundation"]])
    #expect(partial.requiredModules(for: "Tests") == nil)
    try FileManager.default.removeItem(at: root.appendingPathComponent("Core/Core-dependencies-1.json"))
    let missing = XcodeRuntimeInventory.capture(log: log, settings: settings)
    #expect(missing.requiredModules(for: "Tests") == nil)
    #expect(missing.unavailableModules?["Core"]?.contains("Missing") == true)
    var badHost = settings
    badHost[2].buildSettings["TEST_HOST"] = "/unresolved/App"
    let badHostInventory = XcodeRuntimeInventory.capture(log: log, settings: badHost)
    #expect(badHostInventory.diagnostics.isEmpty)
    #expect(badHostInventory.unavailableTargets?["Hosted"]?.contains("Cannot resolve test host") == true)
    #expect(badHostInventory.requiredModules(for: "Hosted") == nil)
    #expect(!XcodeRuntimeInventory.capture(log: "", settings: settings).diagnostics.isEmpty)
}

@Test(arguments: ["candidate", "direct", "legacy"])
func boundaryDistinguishesDispatchCandidatesFromCompilerReferences(kind: String) throws {
    var old = boundaryFixture()
    old.dependencies!.functions["shared"]!.dependencies.insert("label")
    if kind != "legacy" { old.dependencies!.functions["shared"]!.compilerReferences = kind == "direct" ? ["label"] : [] }
    let archived = try GraphArchive.decode(GraphArchive.encode(old))
    #expect(archived.dependencies!.functions["shared"]!.compilerReferences == old.dependencies!.functions["shared"]!.compilerReferences)
    let report = XcodeFineSelector.select(current: labelEdit(archived), previous: archived, changes: [.init(path: "App.swift")], baseRevision: "base")
    // All explicit/candidate dependency selections still win, even when the
    // contract can independently exclude an uncertainty fallback.
    #expect(Set(report.selectedTests) == Set(old.tests))
    if kind == "candidate" {
        #expect(report.runtimeBoundaryDecisions?.count == 2)
        #expect(!report.diagnostics.contains { $0.code == "invalid_runtime_boundary" })
    } else {
        #expect(report.diagnostics.contains { $0.code == "invalid_runtime_boundary" })
    }
}

@Test(arguments: ["bridgingHeader", "missingMap", "unresolvedHost", "duplicateTarget", "missingModule", "transitiveImport", "missingTargetName"])
func runtimeInventoryScopesUnsupportedUnitTargets(failure: String) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("boundary-isolation-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    var lines: [String] = []
    for (module, dependencies) in ["Core": failure == "transitiveImport" ? ["Hosted"] : ["Foundation"],
                                   "App": ["Core"], "Tests": ["Core"], "Hosted": ["Core"]] {
        let directory = root.appendingPathComponent(module)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if !(module == "Hosted" && failure == "missingMap") {
            let rows = dependencies.map { ["moduleName": $0, "modulePath": "/" + $0 + ".swiftmodule"] }
            try JSONSerialization.data(withJSONObject: rows).write(to: directory.appendingPathComponent(module + "-dependencies-1.json"))
        }
        let bridged = module == "Hosted" && ["bridgingHeader", "transitiveImport"].contains(failure)
        lines.append("builtin-SwiftDriver -- swiftc -module-name \(module) -explicit-module-build -output-file-map \(directory.path)/outputs.json" + (bridged ? " -import-objc-header Bridge.h" : ""))
    }
    var settings: [XcodeBuildSettings] = ["Tests", "Hosted"].map {
        .init(buildSettings: ["PRODUCT_TYPE": "com.apple.product-type.bundle.unit-test", "TARGET_NAME": $0, "PRODUCT_MODULE_NAME": $0, "TEST_HOST": ""])
    }
    switch failure {
    case "unresolvedHost": settings[1].buildSettings["TEST_HOST"] = "/unresolved/App"
    case "duplicateTarget": settings.append(settings[1])
    case "missingModule": settings[1].buildSettings.removeValue(forKey: "PRODUCT_MODULE_NAME")
    case "missingTargetName": settings[1].buildSettings.removeValue(forKey: "TARGET_NAME")
    default: break
    }
    // Duplicate or bad records cannot be accepted depending on settings order.
    for ordered in [settings, Array(settings.reversed())] {
        var old = boundaryFixture()
        old.runtimeInventory = XcodeRuntimeInventory.capture(log: lines.joined(separator: "\n"), settings: ordered)
        old.mappings!.testRuntimeBoundaries!.append(.init(target: "Hosted", modules: ["Hosted", "Core"], rationale: "Hostless core-only test module."))
        let archived = try GraphArchive.decode(GraphArchive.encode(old))
        #expect(archived.runtimeInventory?.unavailableTargets == old.runtimeInventory?.unavailableTargets)
        let report = XcodeFineSelector.select(current: labelEdit(archived), previous: archived,
            changes: [.init(path: "App.swift")], baseRevision: "base")
        #expect(archived.runtimeInventory?.requiredModules(for: "Hosted") == nil)
        let independent = !["transitiveImport", "missingTargetName"].contains(failure)
        #expect((archived.runtimeInventory?.requiredModules(for: "Tests") == ["Tests", "Core"]) == independent)
        #expect(Set(report.selectedTests) == (independent ? ["Hosted/Labels/testLabel()"] : Set(old.tests)))
        #expect(report.diagnostics.contains { $0.code == "invalid_runtime_boundary" && $0.tests == ["Hosted/Labels/testLabel()"] })
        if independent {
            #expect(archived.runtimeInventory?.diagnostics.isEmpty == true)
            #expect(archived.runtimeInventory?.unavailableTargets?["Hosted"] != nil)
            #expect(report.runtimeBoundaryDecisions?.allSatisfy { $0.target == "Tests" } == true)
            #expect(report.runtimeBoundaryDecisions?.count == 2)
        } else {
            #expect(report.runtimeBoundaryDecisions == nil)
        }
    }
}

@Test func compilerOnlyOwnershipDoesNotEnableNonUIRuntimeExemptions() {
    var old = boundaryFixture()
    old.targets[0].productType = XcodeSourceOwnership.productType
    let report = XcodeFineSelector.select(current: labelEdit(old), previous: old,
        changes: [.init(path: "App.swift")], baseRevision: "base")
    #expect(Set(report.selectedTests) == Set(old.tests))
    #expect(!report.diagnostics.contains { $0.code == "unclassified_change" })
    #expect(report.runtimeBoundaryDecisions?.isEmpty ?? true)
}

private func mixedBoundaryFixture(_ body: String = "assert(true)", extra: String = "", setup: String = "") -> XcodeTestGraph {
    var model = boundaryFixture()
    let source = """
    class Screen {
        func testEdited() { \(body) }
        func helper() { assert(true) }
        func setUp() { \(setup) }
        \(extra)
    }
    """
    model.targets.append(.init(name: "UI", productType: "com.apple.product-type.bundle.ui-testing", sourceFiles: ["UI.swift"]))
    model.modules["UI"] = "UI"
    let snapshot = SwiftSourceSnapshot.parse(source, path: "UI.swift", module: "UI")
    model.sources["UI:UI.swift"] = snapshot
    for unit in snapshot.units where unit.kind == "function" {
        let name = unit.key.contains("testAdded") ? "testAdded" : unit.key.contains("testEdited") ? "testEdited" : unit.key.contains("helper") ? "helper" : "setUp"
        let id = "UI.Screen." + name
        model.dependencies!.functions[id] = FunctionNode(id: id, module: "UI", name: "Screen." + name + "()", regions: [unit.region])
        if name.hasPrefix("test") {
            let test = "UI/Screen/" + name + "()"
            model.tests.append(test)
            model.dependencies!.tests[test] = [id]
        }
    }
    model.mappings!.runtimeDependencyPolicy = .declared
    model.mappings!.features = [.init(name: "label", sources: ["App.swift"], tests: ["UI/Screen/testEdited()"])]
    return model
}

@Test func mixedEntryEditsPreserveUnrelatedBoundariesAcrossBothRevisionsAndArchives() throws {
    let old = mixedBoundaryFixture()
    for extra in ["", "func testAdded() { assert(true) }"] {
        let head = labelEdit(mixedBoundaryFixture("assert(false)", extra: extra))
        for reverse in [false, true] {
            let (before, after) = reverse ? (head, old) : (old, head)
            var fresh: ImpactReport?
            for archived in [false, true] {
                let base = try archived ? GraphArchive.decode(GraphArchive.encode(before)) : before
                let current = try archived ? GraphArchive.decode(GraphArchive.encode(after)) : after
                let report = XcodeFineSelector.select(current: current, previous: base,
                    changes: [.init(path: "App.swift"), .init(path: "UI.swift"), .init(path: "AGENTS.md")], baseRevision: "merge-base")
                #expect(!report.selectedTests.contains("Tests/Other/testOther()"))
                #expect(report.selectedTests.contains("Hosted/Labels/testLabel()"))
                #expect(report.selectedTests.contains("UI/Screen/testEdited()"))
                #expect(report.selectedTests.contains("UI/Screen/testAdded()") == (!reverse && !extra.isEmpty))
                #expect(report.runtimeBoundaryDecisions?.count == 2)
                #expect(report.runtimeBoundaryDecisions?.allSatisfy { $0.changedModules == ["App", "UI"] } == true)
                #expect(report.ignoredChanges == ["AGENTS.md"])
                if let fresh {
                    #expect(report.selectedTests == fresh.selectedTests)
                    #expect(report.diagnostics.map(\.message).sorted() == fresh.diagnostics.map(\.message).sorted())
                } else { fresh = report }
            }
        }
    }
}

@Test(arguments: ["setup", "helper", "class", "unknownOwner", "unboundEntry", "explicitCaller", "changedContract", "staleBase"])
func mixedEntryEditsKeepUnsupportedRuntimeFallbacks(reason: String) {
    var old = mixedBoundaryFixture()
    var current = labelEdit(mixedBoundaryFixture("assert(false)"))
    switch reason {
    case "setup": current = labelEdit(mixedBoundaryFixture("assert(false)", setup: "assert(false)"))
    case "helper", "class":
        let unit = current.sources["UI:UI.swift"]!.units.firstIndex { reason == "class" ? $0.kind == "type" : $0.key.contains("helper") }!
        current.sources["UI:UI.swift"]!.units[unit].fingerprint += "changed"
    case "unknownOwner": current.targets.removeAll { $0.name == "UI" }
    case "unboundEntry": current.dependencies!.tests["UI/Screen/testEdited()"] = []
    case "explicitCaller":
        for head in [false, true] {
            var snapshot = head ? current : old
            snapshot.dependencies!.functions["shared"]!.dependencies.insert("UI.Screen.testEdited")
            snapshot.dependencies!.functions["shared"]!.compilerReferences = ["UI.Screen.testEdited"]
            if head { current = snapshot } else { old = snapshot }
        }
    case "changedContract": current.mappings!.testRuntimeBoundaries![0].rationale += "changed"
    case "staleBase":
        let i = old.sources["Tests:Tests.swift"]!.units.firstIndex { $0.kind == "type" }!
        old.sources["Tests:Tests.swift"]!.units[i].fingerprint += "old infrastructure"
    default: break
    }
    let report = XcodeFineSelector.select(current: current, previous: old,
        changes: [.init(path: "App.swift"), .init(path: "UI.swift")], baseRevision: "base")
    #expect(report.selectedTests.contains("Tests/Other/testOther()"))
    #expect(report.runtimeBoundaryDecisions == nil)
}

@Test(arguments: ["valid", "oneSided", "changedRole", "missingImports", "unproved"])
func recoveredProductionRoleRequiresMatchingEvidenceInBothRevisions(scenario: String) {
    var old = boundaryFixture()
    old.targets[0].productType = XcodeSourceOwnership.productType
    old.targets[0].recoveredRole = .init(targetName: "Extension", productType: "com.apple.product-type.app-extension", evidence: "active-xcode-manifest+pif-v1")
    var current = labelEdit(old)
    switch scenario {
    case "oneSided": old.targets[0].recoveredRole = nil
    case "changedRole": current.targets[0].recoveredRole?.productType = "com.apple.product-type.framework"
    case "missingImports": old.runtimeInventory?.imports.removeValue(forKey: "App")
    case "unproved": old.targets[0].recoveredRole = nil; current.targets[0].recoveredRole = nil
    default: break
    }
    let report = XcodeFineSelector.select(current: current, previous: old, changes: [.init(path: "App.swift")], baseRevision: "base")
    #expect(report.selectedTests.contains("Hosted/Labels/testLabel()"))
    #expect(report.selectedTests.contains("Tests/Other/testOther()") == (scenario != "valid"))
}

@Test(arguments: ["unchanged", "changed", "missingBase", "missingHead"])
func generatedInputsAreComparedEvenWithoutGitPaths(scenario: String) throws {
    var old = boundaryFixture()
    let boundary = GeneratedSourceBoundary(module: "App", logicalPath: "<DerivedData>/Generated.swift", contentDigest: "source", generatorIdentity: "settings", repositoryInputs: "resources")
    old.generatedSourceBoundaries = ["App": [boundary]]
    var current = labelEdit(old)
    current.generatedSourceBoundaries?["App"]?[0].hasPhysicalLocations = true
    switch scenario {
    case "changed": current.generatedSourceBoundaries?["App"]?[0].contentDigest = "changed"
    case "missingBase": old.generatedSourceBoundaries = nil
    case "missingHead": current.generatedSourceBoundaries = nil
    default: break
    }
    let report = XcodeFineSelector.select(current: current, previous: old, changes: [.init(path: "App.swift")], baseRevision: "base")
    #expect(report.diagnostics.contains { $0.code == "generated_input_changed" } == (scenario != "unchanged"))
    #expect(report.selectedTests.count == (scenario == "unchanged" ? 1 : 2))
    let saved = try GraphArchive.decode(GraphArchive.encode(current))
    #expect(saved.generatedSourceBoundaries == current.generatedSourceBoundaries)
}

@Test(arguments: ["docs", "mixed", "added", "deleted", "oneSided", "resource", "legacy", "legacyDocumentation", "versionTwoDocumentation", "unknownDocumentation", "generator", "unignored"])
func generatedBoundariesHonorOnlyProvenIgnoredDocumentation(scenario: String) throws {
    var old = boundaryFixture()
    var boundary = GeneratedSourceBoundary(module: "App", logicalPath: "<DerivedData>/Generated.swift", contentDigest: "source", generatorIdentity: "settings", repositoryInputs: "")
    boundary.repositoryInputFiles = ["AGENTS.md": "old", "Resources/value.txt": "resource"]
    boundary.documentationInputs = ["AGENTS.md"]
    if scenario == "added" { boundary.repositoryInputFiles?.removeValue(forKey: "AGENTS.md"); boundary.documentationInputs = [] }
    boundary.repositoryInputs = try XcodeGraphCache.key(boundary.repositoryInputFiles!)
    old.generatedSourceBoundaries = ["App": [boundary]]
    var current = scenario == "mixed" ? labelEdit(old) : old
    boundary.repositoryInputFiles?["AGENTS.md"] = "new"
    boundary.documentationInputs = ["AGENTS.md"]
    switch scenario {
    case "deleted": boundary.repositoryInputFiles?.removeValue(forKey: "AGENTS.md"); boundary.documentationInputs = []
    case "oneSided": old.mappings?.ignoredDocumentation = []
    case "resource": boundary.documentationInputs = []
    case "generator": boundary.generatorIdentity = "changed"
    case "unignored": old.mappings?.ignoredDocumentation = []; current.mappings?.ignoredDocumentation = []
    default: break
    }
    boundary.repositoryInputs = try XcodeGraphCache.key(boundary.repositoryInputFiles!)
    if scenario == "legacy" { boundary.repositoryInputFiles = nil; boundary.documentationInputs = nil }
    if scenario == "legacyDocumentation" {
        var encoded = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(boundary)) as? [String: Any])
        encoded.removeValue(forKey: "documentationEvidenceVersion")
        boundary = try JSONDecoder().decode(GeneratedSourceBoundary.self, from: JSONSerialization.data(withJSONObject: encoded))
        #expect(boundary.documentationEvidenceVersion == nil)
    }
    if scenario == "unknownDocumentation" { boundary.documentationEvidenceVersion = 999 }
    if scenario == "versionTwoDocumentation" {
        boundary.documentationEvidenceVersion = 2
        old.generatedSourceBoundaries?["App"]?[0].documentationEvidenceVersion = 2
    }
    current.generatedSourceBoundaries = ["App": [boundary]]
    let changes: [FileChange] = scenario == "mixed" ? [.init(path: "AGENTS.md"), .init(path: "App.swift")] : [.init(path: "AGENTS.md")]
    let report = XcodeFineSelector.select(current: current, previous: old, changes: changes, baseRevision: "base")
    let supported = ["docs", "mixed", "added", "deleted"].contains(scenario)
    #expect(report.diagnostics.contains { $0.code == "generated_input_changed" } == !supported)
    #expect(report.selectedTests.count == (supported ? (scenario == "mixed" ? 1 : 0) : 2))
    if !supported && scenario != "generator" { #expect(!report.ignoredChanges.contains("AGENTS.md")) }
}

@Test(arguments: ["move", "mixed", "unproven", "resource", "resourceMove", "generator", "legacy", "missingProject", "corruptEvidence"])
func generatedBoundariesHonorProvenProjectReferenceMoves(scenario: String) throws {
    let project = "App.xcodeproj/project.pbxproj"
    var old = boundaryFixture()
    var boundary = GeneratedSourceBoundary(module: "App", logicalPath: "<DerivedData>/Generated.swift", contentDigest: "source", generatorIdentity: "settings", repositoryInputs: "")
    boundary.repositoryInputFiles = [project: "before", "Resources/value.txt": "resource"]
    boundary.documentationInputs = []
    if scenario == "missingProject" { boundary.repositoryInputFiles?.removeValue(forKey: project) }
    boundary.repositoryInputs = try XcodeGraphCache.key(boundary.repositoryInputFiles!)
    old.generatedSourceBoundaries = ["App": [boundary]]
    var current = old
    var change = FileChange(path: project)
    change.isPureMove = scenario != "unproven"
    var changes = [change]
    boundary.repositoryInputFiles?[project] = "after reference substitution"
    switch scenario {
    case "mixed":
        let index = current.sources["Tests:Tests.swift"]!.units.firstIndex { $0.kind == "function" }!
        current.sources["Tests:Tests.swift"]!.units[index].fingerprint += "edited"
        changes.append(.init(path: "Tests.swift"))
    case "resource": boundary.repositoryInputFiles?["Resources/value.txt"] = "changed resource"
    case "resourceMove":
        boundary.repositoryInputFiles?.removeValue(forKey: "Resources/value.txt")
        boundary.repositoryInputFiles?["Resources/moved.txt"] = "resource"
        var resource = FileChange(path: "Resources/moved.txt")
        resource.previousPath = "Resources/value.txt"; resource.isPureMove = true
        changes.append(resource)
    case "generator": boundary.generatorIdentity = "new settings"
    default: break
    }
    boundary.repositoryInputs = try XcodeGraphCache.key(boundary.repositoryInputFiles!)
    if scenario == "legacy" { boundary.repositoryInputFiles = nil; boundary.documentationInputs = nil }
    if scenario == "corruptEvidence" { boundary.repositoryInputs = "unverified" }
    current.generatedSourceBoundaries = ["App": [boundary]]
    let report = XcodeFineSelector.select(current: current, previous: old, changes: changes, baseRevision: "base")
    let supported = ["move", "mixed"].contains(scenario)
    #expect(report.diagnostics.contains { $0.code == "generated_input_changed" } == !supported)
    if scenario == "move" { #expect(report.selectedTests.isEmpty) }
    else if scenario == "mixed" { #expect(report.selectedTests == ["Tests/Other/testOther()"]) }
    else { #expect(Set(report.selectedTests) == Set(current.tests)) }
}

@Test func documentationBlockersSurviveArchivesAndExplainFallback() throws {
    var old = mixedBoundaryFixture(), current = mixedBoundaryFixture("assert(false)")
    func boundary(_ digest: String) throws -> GeneratedSourceBoundary {
        let files = ["AGENTS.md": digest]
        return GeneratedSourceBoundary(module: "App", logicalPath: "<DerivedData>/generated.swift", contentDigest: "same",
            generatorIdentity: "same", repositoryInputs: try XcodeGraphCache.key(files), repositoryInputFiles: files,
            documentationInputs: [], documentationBlockers: ["AGENTS.md": ["Unrecognized shell task custom-script: /bin/sh"]])
    }
    old.generatedSourceBoundaries = ["App": [try boundary("old")]]
    current.generatedSourceBoundaries = ["App": [try boundary("new")]]
    let archived = try GraphArchive.decode(GraphArchive.encode(current))
    let report = XcodeFineSelector.select(current: archived, previous: old,
        changes: [.init(path: "UI.swift"), .init(path: "AGENTS.md")], baseRevision: "base")
    #expect(Set(report.selectedTests) == Set(current.tests))
    #expect(report.diagnostics.contains { $0.code == "documentation_exclusion_blocked" && $0.message.contains("custom-script: /bin/sh") })
}
