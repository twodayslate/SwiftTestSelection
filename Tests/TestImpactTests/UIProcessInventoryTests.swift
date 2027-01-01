// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

private func uiProcessInputs() -> (String, [XcodeBuildSettings], [String: [String]]) {
    let imports = ["Core": ["Foundation"], "AppModule": ["Core"],
                   "CoreTests": ["Core"], "UIModule": ["Foundation"]]
    let log = imports.keys.sorted().map {
        "builtin-SwiftDriver -- swiftc -module-name \($0) -explicit-module-build -cache-compile-job -output-file-map /capture/\($0)/outputs.json"
    }.joined(separator: "\n")
    let settings: [XcodeBuildSettings] = [
        .init(buildSettings: ["PRODUCT_TYPE": "com.apple.product-type.application", "TARGET_NAME": "ApplicationTarget",
            "PRODUCT_MODULE_NAME": "AppModule", "TARGET_BUILD_DIR": "/capture/products", "EXECUTABLE_PATH": "Application.app/Application"]),
        .init(buildSettings: ["PRODUCT_TYPE": "com.apple.product-type.bundle.unit-test", "TARGET_NAME": "CoreTests",
            "PRODUCT_MODULE_NAME": "CoreTests"]),
        .init(buildSettings: ["PRODUCT_TYPE": "com.apple.product-type.bundle.ui-testing", "TARGET_NAME": "UITests",
            "PRODUCT_MODULE_NAME": "UIModule", "TEST_TARGET_NAME": "ApplicationTarget"])
    ]
    return (log, settings, imports)
}

@Test func runtimeInventoryIncludesNativeUITargetAndApplication() throws {
    let (log, settings, imports) = uiProcessInputs()
    let inventory = XcodeRuntimeInventory.capture(log: log, settings: settings, verifiedCASImports: imports)
    #expect(inventory.requiredModules(for: "UITests") == ["UIModule", "AppModule", "Core"])
    #expect(inventory.requiredModules(for: "CoreTests") == ["CoreTests", "Core"])
    #expect(inventory.hosts["UITests"] == ["UIModule", "AppModule"])
    #expect(inventory.diagnostics.isEmpty)
    #expect(inventory.unavailableTargets?["UITests"] == nil)
    #expect(inventory.processModules(for: "UITests") == [.uiRunner: ["UIModule"],
        .applicationUnderTest: ["AppModule", "Core"]])
    #expect(inventory.processModules(for: "CoreTests") == [.hostless: ["CoreTests", "Core"]])
    // Module ownership must not grant hostless discovery or runtime isolation.
    var snapshot = XcodeTestGraph(targets: [
        .init(name: "UITests", productType: "com.apple.product-type.bundle.ui-testing", sourceFiles: ["UI.swift"])
    ], tests: ["UITests/Native/testJourney()"])
    snapshot.modules = ["UITests": "UIModule"]
    snapshot.runtimeInventory = inventory
    for archived in [try JSONDecoder().decode(XcodeTestGraph.self, from: JSONEncoder().encode(snapshot)),
                     try GraphArchive.decode(GraphArchive.encode(snapshot))] {
        #expect(archived.runtimeInventory?.processes == inventory.processes)
        #expect(archived.runtimeInventory?.processModules(for: "UITests") == inventory.processModules(for: "UITests"))
    }
    let audit = SwiftTestingProcessAudit(target: "UITests", current: snapshot, graph: .init())
    #expect(audit.failure?.contains("UI runner/application startup") == true)
    #expect(audit.factories == nil)
    #expect(audit.processModules == ["uiRunner": ["UIModule"], "applicationUnderTest": ["AppModule", "Core"]])
    #expect(TestRuntimeBoundary(target: "UITests", modules: ["Core", "AppModule", "UIModule"],
        rationale: "An ownership inventory is not a hostless boundary.").validationFailure(in: snapshot) != nil)
}

@Test func runtimeProcessRolesRemainUnknownOnLegacyOrConflictingInventories() throws {
    let (log, settings, imports) = uiProcessInputs()
    let inventory = XcodeRuntimeInventory.capture(log: log, settings: settings, verifiedCASImports: imports)
    var legacy = inventory
    legacy.processes = nil
    #expect(legacy.processModules(for: "UITests") == nil)
    var missingClosure = inventory
    missingClosure.imports.removeValue(forKey: "Core")
    #expect(missingClosure.processModules(for: "UITests") == nil)
    var duplicate = inventory
    duplicate.processes?["UITests"]?.append(.init(role: .uiRunner, modules: ["UIModule"]))
    #expect(duplicate.processModules(for: "UITests") == nil)
    var foreign = inventory
    foreign.processes?["UITests"]?[0].modules.insert("CoreTests")
    #expect(foreign.processModules(for: "UITests") == nil)
    var mixed = inventory
    mixed.processes?["UITests"]?[0].role = .hostless
    #expect(mixed.processModules(for: "UITests") == nil)
    var legacyJSON = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(inventory)) as? [String: Any])
    legacyJSON.removeValue(forKey: "processes")
    #expect(try JSONDecoder().decode(XcodeRuntimeInventory.self,
        from: JSONSerialization.data(withJSONObject: legacyJSON)).processModules(for: "UITests") == nil)
}

@Test func runtimeInventoryKeepsAppHostedModulesInOneProcess() {
    var (log, settings, imports) = uiProcessInputs()
    settings[1].buildSettings["TEST_HOST"] = "/capture/products/Application.app//Application"
    let inventory = XcodeRuntimeInventory.capture(log: log, settings: settings, verifiedCASImports: imports)
    #expect(inventory.processModules(for: "CoreTests") == [.appHosted: ["CoreTests", "AppModule", "Core"]])
    #expect(inventory.hosts["CoreTests"] == ["CoreTests", "AppModule"])
    #expect(inventory.processModules(for: "UITests") == [.uiRunner: ["UIModule"],
        .applicationUnderTest: ["AppModule", "Core"]])
}

@Test(arguments: ["hostless", "hosted", "ui"])
func processAuditPreservesNativeFailureBeforeStartupGuards(role: String) throws {
    var (log, settings, imports) = uiProcessInputs()
    if role == "hosted" { settings[1].buildSettings["TEST_HOST"] = "/capture/products/Application.app/Application" }
    let ui = role == "ui", target = ui ? "UITests" : "CoreTests"
    let inventory = XcodeRuntimeInventory.capture(log: log, settings: settings, verifiedCASImports: imports)
    var snapshot = XcodeTestGraph(targets: [
        .init(name: target, productType: ui ? "com.apple.product-type.bundle.ui-testing" : "com.apple.product-type.bundle.unit-test", sourceFiles: [])
    ], tests: [])
    snapshot.modules = [target: ui ? "UIModule" : "CoreTests"]
    snapshot.runtimeInventory = inventory
    let native = "Unknown loader product: /capture/products/Tests.xctest/reference.png"
    var graph = DependencyGraph()
    graph.swiftTestingProcessFailures = [target: native, "UnrelatedTests": "Unrelated failure"]
    snapshot.dependencies = graph
    for restored in [try JSONDecoder().decode(XcodeTestGraph.self, from: JSONEncoder().encode(snapshot)),
                     try GraphArchive.decode(GraphArchive.encode(snapshot))] {
        let dependencies = try #require(restored.dependencies)
        let audit = SwiftTestingProcessAudit(target: target, current: restored, graph: dependencies)
        #expect(audit.failure != nil)
        #expect(audit.linkedFailure == native)
        let encoded = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(audit)) as? [String: Any])
        #expect(encoded["linkedFailure"] as? String == native)
        var unrelated = dependencies
        unrelated.swiftTestingProcessFailures?.removeValue(forKey: target)
        #expect(SwiftTestingProcessAudit(target: target, current: restored, graph: unrelated).linkedFailure == nil)
    }
}

@Test(arguments: ["missingTarget", "missingOwner", "duplicateOwner", "nonApplication", "missingAppModule",
                  "missingUIImports", "missingAppImports", "unexpectedHost", "duplicateUITarget", "missingUITargetName"])
func runtimeInventoryRejectsIncompleteUIOwnership(failure: String) {
    var (log, settings, imports) = uiProcessInputs()
    switch failure {
    case "missingTarget": settings[2].buildSettings.removeValue(forKey: "TEST_TARGET_NAME")
    case "missingOwner": settings[2].buildSettings["TEST_TARGET_NAME"] = "MissingApp"
    case "duplicateOwner": settings.append(settings[0])
    case "nonApplication": settings[0].buildSettings["PRODUCT_TYPE"] = "com.apple.product-type.framework"
    case "missingAppModule": settings[0].buildSettings.removeValue(forKey: "PRODUCT_MODULE_NAME")
    case "missingUIImports": imports.removeValue(forKey: "UIModule")
    case "missingAppImports": imports.removeValue(forKey: "AppModule")
    case "unexpectedHost": settings[2].buildSettings["TEST_HOST"] = "/capture/products/Application.app/Application"
    case "duplicateUITarget": settings.append(settings[2])
    case "missingUITargetName": settings[2].buildSettings.removeValue(forKey: "TARGET_NAME")
    default: Issue.record("Unknown control")
    }
    for ordered in [settings, Array(settings.reversed())] {
        let inventory = XcodeRuntimeInventory.capture(log: log, settings: ordered, verifiedCASImports: imports)
        #expect(inventory.requiredModules(for: "UITests") == nil)
        // A malformed target name cannot be attributed, so it remains global.
        #expect((inventory.requiredModules(for: "CoreTests") == ["CoreTests", "Core"]) == (failure != "missingUITargetName"))
        #expect(failure == "missingUITargetName" || inventory.unavailableTargets?["UITests"] != nil)
    }
}
