// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

/// Opt-in evidence extraction; never changes the graph, report or products.
@Test func decemberConsumerValidationSummary() throws {
    let env = ProcessInfo.processInfo.environment
    guard let path = env["IMPACT_VALIDATION_REPORT"], let output = env["IMPACT_VALIDATION_OUTPUT"] else { return }
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    let report = try ImpactReportArchive.decode(data)
    func summary(_ report: ImpactReport) throws -> [String: Any] {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var value: [String: Any] = ["selectedTests": report.selectedTests, "totalTests": report.totalTests,
            "fullRunReasons": report.fullRunReasons, "diagnosticCount": report.diagnostics.count,
            "diagnosticCounts": Dictionary(grouping: report.diagnostics, by: \.code).mapValues(\.count),
            "diagnosticsSHA256": XcodeGraphCache.digest(try encoder.encode(report.diagnostics)),
            "explanationsSHA256": XcodeGraphCache.digest(try encoder.encode(report.explanations)),
            "sdkHelperDiagnostics": report.diagnostics.filter { $0.code.contains("sdk_helper") }.map { $0.message },
            "positiveTests": Array(Set(report.explanations.filter { $0.kind == "dependency" }.map(\.test))).sorted()]
        if let coverage = report.uiMappingCoverage { value["uiMappingCoverage"] = try JSONSerialization.jsonObject(with: encoder.encode(coverage)) }
        if let events = report.analysisEvents { value["analysisEvents"] = try JSONSerialization.jsonObject(with: encoder.encode(events)) }
        if let scopes = report.selectionScopes {
            value["scopes"] = try scopes.map { ["name": $0.scope.name, "report": try summary($0.report)] as [String: Any] }
        }
        return value
    }
    if let prefix = env["IMPACT_VALIDATION_SCOPE_PREFIX"] {
        for (index, scope) in (report.selectionScopes ?? []).enumerated() {
            try ImpactReportArchive.encode(scope.report).write(to: URL(fileURLWithPath: prefix + "-" + String(index) + ".report"))
        }
    }
    var value = try summary(report)
    value["reportSHA256"] = XcodeGraphCache.digest(data)
    value["reportBytes"] = data.count
    if let graphPath = env["IMPACT_VALIDATION_GRAPH"] {
        let graph = try RetainedXcodeBuild.load(from: URL(fileURLWithPath: graphPath))
        let artifact = try #require(graph.buildArtifact)
        value["graphDiagnostics"] = graph.diagnostics
        value["dependencyDiagnostics"] = graph.dependencies?.diagnostics ?? []
        value["importedModules"] = artifact.helperBindingBuild?.importedModules
        value["helperBindingBuildFailure"] = artifact.helperBindingBuildFailure
        value["nilHelperEvidence"] = graph.sources.values.flatMap(\.units).filter { $0.sdkTestHelper?.name == "waitForValue" }.map { unit in
            ["path": unit.region.path, "line": unit.region.startLine,
             "version": unit.sdkTestHelper!.version, "blocker": unit.sdkTestHelper!.blocker ?? ""] as [String: Any]
        }
        if let rootPath = env["IMPACT_VALIDATION_NIL_CONTROL_ROOT"] {
            let root = URL(fileURLWithPath: rootPath)
            let head = try #require(report.headRevision)
            let changes = try GitChanges.readComparison(base: report.baseRevision, head: head, at: root)
            let source = try XcodeHeadOnlySources.read(current: graph, changes: changes, base: report.baseRevision,
                root: root, mappingPath: ".swift-test-selection.json")
            let failure = report.diagnostics.first { $0.code == "head_only_build_evidence" }?.message
            func select(_ current: XcodeTestGraph) throws -> ImpactReport {
                var result = XcodeHeadOnlySelector.select(current: current, source: source, changes: changes,
                    baseRevision: report.baseRevision, documentation: Set(report.ignoredChanges), buildEvidenceFailure: failure)
                if let scopes = report.selectionScopes {
                    result.selectionScopes = try XcodeHeadOnlySelector.scopedReports(current: current,
                        requests: .init(scopes: scopes.map(\.scope)), changes: changes,
                        baseRevision: report.baseRevision, headRevision: head, root: root,
                        mappingPath: ".swift-test-selection.json", documentation: Set(report.ignoredChanges),
                        buildEvidenceFailure: failure)
                }
                return result
            }
            let candidate = try select(graph)
            #expect(candidate.selectedTests == report.selectedTests)
            #expect(candidate.diagnostics.map(\.message) == report.diagnostics.map(\.message))
            #expect(candidate.selectionScopes?.map { $0.report.selectedTests } == report.selectionScopes?.map { $0.report.selectedTests })
            var control = graph, changed = 0
            for key in control.sources.keys.sorted() {
                for index in control.sources[key]!.units.indices where control.sources[key]!.units[index].sdkTestHelper?.name == "waitForValue" {
                    try #require(control.sources[key]!.units[index].sdkTestHelper?.blocker == nil)
                    // A conservative ablation of this one proof, never a fabricated
                    // compiler edge or an assertion about a historical binary.
                    control.sources[key]!.units[index].sdkTestHelper?.blocker = "Nil-object proof disabled for validation control"
                    changed += 1
                }
            }
            try #require(changed == 1)
            let rejected = try select(control)
            #expect(Set(candidate.selectedTests).isSubset(of: Set(rejected.selectedTests)))
            value["nilProofControl"] = try summary(rejected)
            value["nilProofCandidate"] = try summary(candidate)
        }
        value["casMapModules"] = artifact.requiredCASMaps?.keys.sorted() ?? []
        value["casOutputCount"] = artifact.helperBindingBuild?.casEvidence?.outputs.count ?? 0
    }
    try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: output))
}
