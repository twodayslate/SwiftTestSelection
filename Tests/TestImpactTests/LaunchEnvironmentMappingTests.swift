// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

private func launchMapping() -> UIFeatureMappings {
    var mapping = UIFeatureMappings(version: 3, features: [], runtimeDependencyPolicy: .declared)
    mapping.launchEnvironmentRules = [.init(target: "UITests", applicationTarget: "App", source: "App/Input.swift",
        sourceBlob: String(repeating: "a", count: 40), declaration: "Configuration.mode", key: "MODE",
        rationale: "Bound the immutable input to each compiled launch.")]
    return mapping
}

@Test func launchMappingRejectsIncompleteOrConflictingContracts() throws {
    let valid = launchMapping()
    try valid.validate()
    let decoded = try JSONDecoder().decode(UIFeatureMappings.self, from: JSONEncoder().encode(valid))
    #expect(decoded.launchEnvironmentRules == valid.launchEnvironmentRules)
    for mutation in ["oldVersion", "undeclared", "duplicate", "absolute", "traversal", "wildcard", "sourceType",
                     "blob", "declaration", "nested", "key", "rationale"] {
        var mapping = valid
        switch mutation {
        case "oldVersion": mapping.version = 2
        case "undeclared": mapping.runtimeDependencyPolicy = nil
        case "duplicate": mapping.launchEnvironmentRules?.append(contentsOf: valid.launchEnvironmentRules ?? [])
        case "absolute": mapping.launchEnvironmentRules?[0].source = "/Input.swift"
        case "traversal": mapping.launchEnvironmentRules?[0].source = "App/../Input.swift"
        case "wildcard": mapping.launchEnvironmentRules?[0].target = "UI*"
        case "sourceType": mapping.launchEnvironmentRules?[0].source = "Input.json"
        case "blob": mapping.launchEnvironmentRules?[0].sourceBlob = "HEAD"
        case "declaration": mapping.launchEnvironmentRules?[0].declaration = "mode"
        case "nested": mapping.launchEnvironmentRules?[0].declaration = "App.Configuration.mode"
        case "key": mapping.launchEnvironmentRules?[0].key = "MODE\n"
        case "rationale": mapping.launchEnvironmentRules?[0].rationale = " "
        default: Issue.record("Unknown mutation")
        }
        #expect(throws: ImpactError.self, "\(mutation)") { try mapping.validate() }
    }
    let legacy = try JSONDecoder().decode(UIFeatureMappings.self, from: Data(#"{"version":3,"features":[]}"#.utf8))
    #expect(legacy.launchEnvironmentRules == nil)
}

@Test func launchDecisionSurvivesBothReportFormatsWithoutChangingSelection() throws {
    var report = ImpactReport(baseRevision: "base", totalTests: 2, selectedTests: ["UI/Journey/unknown()"],
        explanations: [], fullRunReasons: [], changedFiles: ["App/Settings.swift"], unreferencedChanges: [], limitations: [])
    let decision = LaunchEnvironmentDecision(target: "UI", key: "MODE", status: "validated", reason: "input binding",
        valuesByTest: ["UI/Journey/notes()": ["notes"]], unprovenTests: ["UI/Journey/unknown()": "inherited value unknown"])
    report.launchEnvironmentDecisions = [decision]
    for data in [try JSONEncoder().encode(report), try ImpactReportArchive.encode(report)] {
        let restored = try ImpactReportArchive.decode(data)
        #expect(restored.launchEnvironmentDecisions == [decision])
        #expect(restored.selectedTests == ["UI/Journey/unknown()"])
    }
}
