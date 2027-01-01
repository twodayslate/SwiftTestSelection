// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

private func accuracyFixture() -> (MappingMaintenance, MappingSelectionExpectations, [String]) {
    let inventory = ["UI/Other/two()", "UI/Scoped/one(_:)"]
    let base = String(repeating: "a", count: 40), head = String(repeating: "b", count: 40)
    var report = ImpactReport(baseRevision: base, totalTests: inventory.count, selectedTests: [inventory[0]],
        explanations: [], fullRunReasons: [], changedFiles: ["UI.swift", "AGENTS.md"], unreferencedChanges: [], limitations: [])
    report.headRevision = head
    report.buildArtifactID = "captured-head"
    let scope = SelectionScope(name: "support", paths: [])
    var scoped = report
    scoped.selectedTests = []
    scoped.changedFiles = []
    report.selectionScopes = [.init(scope: scope, report: scoped)]
    let audit = MappingMaintenance.Audit(valid: true, errors: [], suggestions: [], rules: [], inventory: inventory,
        unmappedUITests: [], graphDiagnostics: [])
    let review = MappingMaintenance(current: audit, proposed: audit, preview: .init(before: report, after: report), previewLimitation: "Control")
    let expected = MappingSelectionExpectations(version: 1, baseRevision: base, headRevision: head, buildArtifactID: "captured-head",
        graphDigest: String(repeating: "c", count: 64), mappingsDigest: String(repeating: "d", count: 64),
        changedFiles: ["UI.swift", "AGENTS.md"], tests: [inventory[0]], scopes: [.init(scope: scope, tests: [])],
        rationale: "Only Other changes; support is independently empty.")
    return (review, expected, inventory)
}

@Test(arguments: ["exact", "extra", "missing", "both", "diagnostic", "fullReason", "fallbackExplanation", "empty",
                  "base", "head", "build", "graph", "mapping", "paths", "scopePaths", "scopeExclusions", "missingScope",
                  "extraScope", "scopeFallback", "scopeBase", "duplicateScope", "scopeExtra", "scopeMissing",
                  "invalidAudit", "duplicateActual", "unknownActual", "inventoryCount", "unrelatedRuntimeWarning",
                  "applicableRuntimeWarning", "scopeRuntimeWarning", "brokenConfiguration"])
func mappingSelectionAccuracyRequiresExactSetsAndCompleteEvidence(scenario: String) throws {
    var (review, expected, inventory) = accuracyFixture()
    switch scenario {
    case "extra": review.preview?.after.selectedTests = inventory
    case "missing": review.preview?.after.selectedTests = []
    case "both": review.preview?.after.selectedTests = [inventory[1]]
    case "diagnostic": review.preview?.after.diagnostics = [.init(code: "uncertain", message: "No runtime proof", tests: inventory)]
    case "fullReason": review.preview?.after.fullRunReasons = ["Unknown dispatch"]
    case "fallbackExplanation": review.preview?.after.explanations = [.init(test: inventory[0], reason: "Unknown callback", revision: "head", path: [], kind: "fallback")]
    case "empty":
        expected.tests = []
        review.preview?.after.selectedTests = []
    case "base": review.preview?.after.baseRevision = String(repeating: "e", count: 40)
    case "head": review.preview?.after.headRevision = nil
    case "build": review.preview?.after.buildArtifactID = nil
    case "graph": expected.graphDigest = String(repeating: "e", count: 64)
    case "mapping": expected.mappingsDigest = String(repeating: "e", count: 64)
    case "paths": expected.changedFiles = ["UI.swift"]
    case "scopePaths": review.preview?.after.selectionScopes?[0].scope.paths = ["UI.swift"]
    case "scopeExclusions": review.preview?.after.selectionScopes?[0].scope.excludedTestEntries = [inventory[0]]
    case "missingScope": review.preview?.after.selectionScopes = nil
    case "extraScope":
        var extra = try #require(review.preview?.after.selectionScopes?.first)
        extra.scope.name = "another"
        review.preview?.after.selectionScopes?.append(extra)
    case "scopeFallback": review.preview?.after.selectionScopes?[0].report.diagnostics = [.init(code: "uncertain", message: "No scope proof", tests: [])]
    case "scopeBase": review.preview?.after.selectionScopes?[0].report.baseRevision = String(repeating: "e", count: 40)
    case "duplicateScope":
        let scoped = try #require(review.preview?.after.selectionScopes?.first)
        review.preview?.after.selectionScopes?.append(scoped)
    case "scopeExtra": review.preview?.after.selectionScopes?[0].report.selectedTests = [inventory[0]]
    case "scopeMissing": expected.scopes[0].tests = [inventory[0]]
    case "invalidAudit": review.proposed?.valid = false
    case "unrelatedRuntimeWarning", "applicableRuntimeWarning", "scopeRuntimeWarning", "brokenConfiguration":
        review.proposed?.valid = false
        review.proposed?.configurationValid = scenario != "brokenConfiguration"
        review.proposed?.graphDiagnostics = [SwiftTestingDiscoveryRoots.traitRuntimeEvidence]
        if scenario == "applicableRuntimeWarning" {
            review.preview?.after.diagnostics = [.init(code: "head_only_unresolved_test", message: SwiftTestingDiscoveryRoots.traitRuntimeEvidence, tests: inventory)]
        } else if scenario == "scopeRuntimeWarning" {
            review.preview?.after.selectionScopes?[0].report.diagnostics = [.init(code: "head_only_unresolved_test", message: SwiftTestingDiscoveryRoots.traitRuntimeEvidence, tests: inventory)]
        }
    case "duplicateActual": review.preview?.after.selectedTests = [inventory[0], inventory[0]]
    case "unknownActual": review.preview?.after.selectedTests = [inventory[0], "UI/Unknown/entry()"]
    case "inventoryCount": review.preview?.after.totalTests = 0
    default: break
    }
    // Exercise the public JSON expectation format before checking it.
    expected = try JSONDecoder().decode(MappingSelectionExpectations.self, from: JSONEncoder().encode(expected))
    try review.checkSelection(expected, graphDigest: String(repeating: "c", count: 64), mappingsDigest: String(repeating: "d", count: 64), inventory: inventory)
    let result = try #require(review.selectionAccuracy)
    #expect(result.passed == ["exact", "empty", "unrelatedRuntimeWarning"].contains(scenario))
    if scenario == "unrelatedRuntimeWarning" {
        #expect(review.proposed?.valid == false)
        #expect(review.proposed?.graphDiagnostics == [SwiftTestingDiscoveryRoots.traitRuntimeEvidence])
    }
    if ["extra", "both"].contains(scenario) { #expect(result.primary.falsePositives == [inventory[1]]) }
    if ["missing", "both"].contains(scenario) { #expect(result.primary.falseNegatives == [inventory[0]]) }
    if scenario == "scopeFallback" {
        #expect(result.primary.passed)
        #expect(result.scopes["support"]?.passed == false)
    }
    if scenario == "scopeExtra" { #expect(result.scopes["support"]?.falsePositives == [inventory[0]]) }
    if scenario == "scopeMissing" { #expect(result.scopes["support"]?.falseNegatives == [inventory[0]]) }
    let restored = try JSONDecoder().decode(MappingMaintenance.self, from: JSONEncoder().encode(review))
    #expect(restored.selectionAccuracy?.passed == result.passed)
}

@Test(arguments: ["version", "duplicateTest", "unknownTest", "suiteSelector", "rationale", "revision", "digest", "duplicatePath",
                  "absolutePath", "duplicateScope", "unknownExclusion", "missingPreview", "duplicateInventory"])
func mappingSelectionAccuracyRejectsMalformedOrUnboundExpectations(scenario: String) throws {
    var (review, expected, inventory) = accuracyFixture()
    try review.checkSelection(expected, graphDigest: expected.graphDigest, mappingsDigest: expected.mappingsDigest, inventory: inventory)
    #expect(review.selectionAccuracy?.passed == true)
    switch scenario {
    case "version": expected.version = 2
    case "duplicateTest": expected.tests.append(contentsOf: expected.tests)
    case "unknownTest": expected.tests = ["UI/Unknown/entry()"]
    case "suiteSelector": expected.tests = ["UI/Other"]
    case "rationale": expected.rationale = " \n"
    case "revision": expected.baseRevision = "main"
    case "digest": expected.graphDigest = "HEAD"
    case "duplicatePath": expected.changedFiles.append("UI.swift")
    case "absolutePath": expected.changedFiles = ["/UI.swift"]
    case "duplicateScope": expected.scopes.append(contentsOf: expected.scopes)
    case "unknownExclusion": expected.scopes[0].scope.excludedTestEntries = ["UI/Unknown/entry()"]
    case "missingPreview": review.preview = nil
    case "duplicateInventory": inventory.append(inventory[0])
    default: break
    }
    #expect(throws: ImpactError.self) {
        try review.checkSelection(expected, graphDigest: String(repeating: "c", count: 64), mappingsDigest: String(repeating: "d", count: 64), inventory: inventory)
    }
    #expect(review.selectionAccuracy == nil)
}
