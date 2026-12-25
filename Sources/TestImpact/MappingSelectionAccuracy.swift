// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

/// Independently reviewed dependency sets for one immutable comparison.
/// Expectations verify a mapping; they never supply selection or waive fallback.
public struct MappingSelectionExpectations: Codable, Sendable {
    public struct Scope: Codable, Sendable {
        public var scope: SelectionScope
        public var tests: [String]
    }
    public var version: Int
    public var baseRevision: String
    public var headRevision: String
    public var buildArtifactID: String
    public var graphDigest: String
    public var mappingsDigest: String
    public var changedFiles: [String]
    public var tests: [String]
    public var scopes: [Scope]
    public var rationale: String

    func validate(inventory: Set<String>) throws {
        func hex(_ value: String, lengths: Set<Int>) -> Bool {
            lengths.contains(value.utf8.count) && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }
        func exact(_ tests: [String]) -> Bool {
            Set(tests).count == tests.count && Set(tests).isSubset(of: inventory)
        }
        guard version == 1, hex(baseRevision, lengths: [40, 64]), hex(headRevision, lengths: [40, 64]),
              !buildArtifactID.isEmpty, hex(graphDigest, lengths: [64]), hex(mappingsDigest, lengths: [64]),
              !rationale.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              exact(tests), scopes.allSatisfy({ exact($0.tests) }) else {
            throw ImpactError("Selection expectations require version 1, resolved revisions, SHA-256 input digests, a build ID, rationale and unique exact inventory IDs")
        }
        // The same path and uniqueness checks apply to the complete comparison.
        try SelectionScopes(scopes: [.init(name: "comparison", paths: changedFiles)]).validate()
        try SelectionScopes(scopes: scopes.map(\.scope)).validate()
        guard scopes.allSatisfy({ Set($0.scope.excludedTestEntries).isSubset(of: inventory) }) else {
            throw ImpactError("Selection expectations contain unknown excluded test entries")
        }
    }
}

public struct MappingSelectionAccuracy: Codable, Sendable {
    public struct Comparison: Codable, Sendable {
        public var expected: [String]
        public var selected: [String]
        public var falsePositives: [String]
        public var falseNegatives: [String]
        public var unresolvedReasons: [String]
        public var passed: Bool

        init(report: ImpactReport, expected: [String], inventory: Set<String>) {
            let actual = Set(report.selectedTests), wanted = Set(expected)
            self.expected = wanted.sorted()
            selected = actual.sorted()
            falsePositives = actual.subtracting(wanted).sorted()
            falseNegatives = wanted.subtracting(actual).sorted()
            var reasons = Set(report.fullRunReasons)
            reasons.formUnion(report.diagnostics.map { $0.code + ": " + $0.message })
            reasons.formUnion(report.explanations.filter { $0.kind == "fallback" }.map(\.reason))
            if actual.count != report.selectedTests.count { reasons.insert("Duplicate selected test IDs") }
            if !actual.isSubset(of: inventory) { reasons.insert("Selected test IDs outside the captured inventory") }
            if report.totalTests != inventory.count { reasons.insert("Selection inventory count does not match the captured inventory") }
            unresolvedReasons = reasons.sorted()
            passed = falsePositives.isEmpty && falseNegatives.isEmpty && reasons.isEmpty
        }
    }
    public var passed: Bool
    public var contextErrors: [String]
    public var primary: Comparison
    public var scopes: [String: Comparison]
}

extension MappingMaintenance {
    /// Compare raw analyzer results, before any consumer execution-tier policy.
    public mutating func checkSelection(_ expected: MappingSelectionExpectations, graphDigest: String,
                                       mappingsDigest: String, inventory: [String]) throws {
        selectionAccuracy = nil
        guard Set(inventory).count == inventory.count else { throw ImpactError("Duplicate captured inventory IDs") }
        let inventory = Set(inventory)
        try expected.validate(inventory: inventory)
        guard let report = preview?.after else { throw ImpactError("Selection expectations require a representative mapping comparison") }
        var errors: [String] = []
        if expected.graphDigest != graphDigest { errors.append("Captured graph digest changed") }
        if expected.mappingsDigest != mappingsDigest { errors.append("Proposed mapping digest changed") }
        let audit = proposed ?? current
        // Raw runtime warnings remain visible in the audit. The primary and
        // every independent scope must reject all applicable uncertainty in
        // their own reports; an unrelated warning cannot invalidate a no-op.
        if !(audit.configurationValid ?? audit.valid) { errors.append("Proposed mapping audit is invalid") }
        if Set(report.changedFiles) != Set(expected.changedFiles) { errors.append("Complete changed-file inventory changed") }
        func context(_ report: ImpactReport, name: String) {
            if report.baseRevision != expected.baseRevision { errors.append(name + ": base revision changed") }
            if report.headRevision != expected.headRevision { errors.append(name + ": head revision changed or missing") }
            if report.buildArtifactID != expected.buildArtifactID { errors.append(name + ": build identity changed or missing") }
        }
        context(report, name: "primary")
        let actualScopes = report.selectionScopes ?? []
        do { try SelectionScopes(scopes: actualScopes.map(\.scope)).validate() }
        catch { errors.append("Invalid reported selection scope inputs") }
        let actualNames = actualScopes.map { $0.scope.name }
        if Set(actualNames).count != actualNames.count { errors.append("Duplicate reported selection scopes") }
        if Set(actualNames) != Set(expected.scopes.map { $0.scope.name }) { errors.append("Selection scope inventory changed") }
        var checked: [String: MappingSelectionAccuracy.Comparison] = [:]
        for wanted in expected.scopes {
            let matches = actualScopes.filter { $0.scope.name == wanted.scope.name }
            guard matches.count == 1, let actual = matches.first else { continue }
            let name = wanted.scope.name
            if Set(actual.scope.paths) != Set(wanted.scope.paths) ||
                Set(actual.scope.excludedTestEntries) != Set(wanted.scope.excludedTestEntries) {
                errors.append(name + ": selection scope inputs changed")
            }
            context(actual.report, name: name)
            checked[name] = .init(report: actual.report, expected: wanted.tests, inventory: inventory)
        }
        let primary = MappingSelectionAccuracy.Comparison(report: report, expected: expected.tests, inventory: inventory)
        selectionAccuracy = MappingSelectionAccuracy(passed: errors.isEmpty && primary.passed && checked.values.allSatisfy(\.passed),
            contextErrors: errors.sorted(), primary: primary, scopes: checked)
    }
}
