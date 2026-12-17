// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

public struct SelectionFallback: Codable, Sendable {
    public var changedSymbols: [String]
    public var changedRegions: [SourceRegion]
    public var scope: String
    public var selectionScope: String? = nil
    public var category: String
    public var firstBoundary: String
    public var path: [String]
    public var resolution: String
    public var requiredEvidence: String
    public var applicableRevisions: [String] = ["base", "head"]
    public var supportedDeclaration: String?
    /// Entries whose missing or uncertain roots prevented the helper isolation proof.
    /// Kept on the diagnostic so explanations for selected tests need only its reason.
    public var incompleteTestRoots: [String]? = nil
    public var validationFailures: [String] = []
    public var uncertaintyOnlyTests: [String] = []
    public var overlappingPositiveTests: [String] = []

    static func explain(code: String, message: String, units: [SourceUnit] = [], path: [String] = [], allTests: Bool = true) -> Self {
        let category: String, resolution: String, evidence: String
        var declaration: String?
        if code == "swift_testing_discovery_effects" {
            category = "discoveryEffects"; resolution = "compilerEvidence"
            evidence = "Establish the callees and cleanup effects of eager registration across the shared Swift Testing discovery scope."
        } else if code.contains("helper_contract") || code.contains("helper_binding_contract") {
            category = "declarationValidation"; resolution = "reviewedDeclaration"
            evidence = "Correct the reported binding or revision failure and review the declaration again. Invalid or stale declarations cannot narrow selection."
        } else if message.contains("runtime formatting conformances") {
            category = "assertionFormatting"; resolution = "reviewedDeclaration"
            declaration = "helperFormattingContracts v1"
            evidence = "Review the exact helper, producer, XCTest overload and substitutions in formattingBoundaries. Bind both source digests, actual base revision and toolchain; establish all three formatting guarantees. Feature mappings cannot resolve this boundary."
        } else if message.contains("Incomplete helper declaration inventories") {
            category = "sourceOrBuildEvidence"; resolution = "compilerEvidence"
            evidence = "Inspect the named base/head source inventory and helperBindingReviewContext. Supported SDK identities require a scoped binding review; arbitrary macros require expansion/ownership analysis and missing metadata requires recapture. No formatting declaration overrides this requirement."
        } else if code.contains("mapping") || code.contains("unmapped") || code.contains("ui_runtime") {
            category = "productionOwnership"; resolution = "dependencyMapping"
            evidence = "Resolve the named production/UI source and test selectors in both revisions and review the cross-process runtime policy. This does not establish helper isolation."
        } else if code.contains("declaration") || code.contains("move") || code.contains("unsupported_body") {
            category = "declarationChange"; resolution = "compilerEvidence"
            evidence = "Capture base compiler ownership and callers for the named declaration (two-graph mode), or separate the structural edit. No supported helper formatting declaration resolves missing historical edges."
        } else if code.contains("shared_state") || message.lowercased().contains("shared") || message.lowercased().contains("global") {
            category = "sharedState"; resolution = "unsupported"
            evidence = "Remove or isolate the named shared/global state effect and recapture its callers. No supported declaration overrides shared-state analysis."
        } else if message.lowercased().contains("callback") || message.lowercased().contains("escaping") {
            category = "callbackLifetime"; resolution = "unsupported"
            evidence = "Provide source/compiler evidence that the named callback cannot escape or register cross-test effects. No user callback-lifetime declaration is supported."
        } else if message.lowercased().contains("lifecycle") || code.contains("test_host") {
            category = "lifecycle"; resolution = "compilerEvidence"
            evidence = "Resolve test host, setup/teardown and inherited lifecycle roots in the captured inventory. No supported helper formatting declaration overrides lifecycle effects."
        } else if code.contains("helper") || code.contains("runtime") {
            category = "helperOrRuntimeEffect"; resolution = "unsupported"
            evidence = "Resolve the first named producer/effect with complete compiler and historical source evidence. Formatting and supported source identity boundaries have separate scoped review declarations; neither grants general helper/runtime isolation."
        } else {
            category = "sourceOrBuildEvidence"; resolution = "compilerEvidence"
            evidence = "Restore matching source, ownership, build inputs and complete compiler evidence for the named boundary; recapture the affected build. No helper formatting declaration resolves this fallback."
        }
        return .init(changedSymbols: Array(Set(units.map(\.key))).sorted(), changedRegions: units.map(\.region),
            scope: allTests ? "head-inventory" : "diagnostic-tests", category: category,
            firstBoundary: message, path: path, resolution: resolution, requiredEvidence: evidence, supportedDeclaration: declaration)
    }
}

extension ImpactReport {
    mutating func finishFallbackEvidence() {
        let positive = Set(explanations.filter { $0.kind != "fallback" }.map(\.test))
        // Repeated inventory fallbacks share both partitions. Limit the cache
        // to one partition so unique diagnostics do not retain extra sets.
        var previous: (tests: [String], uncertain: [String], overlapping: [String])?
        for i in diagnostics.indices {
            if diagnostics[i].fallback == nil {
                diagnostics[i].fallback = .explain(code: diagnostics[i].code, message: diagnostics[i].message)
            }
            let ids = diagnostics[i].tests
            let shared = ids.withUnsafeBufferPointer { current in
                previous?.tests.withUnsafeBufferPointer { $0.baseAddress == current.baseAddress && $0.count == current.count }
            }
            if shared != true {
                let tests = Set(ids)
                previous = (ids, tests.subtracting(positive).sorted(), tests.intersection(positive).sorted())
            }
            if let previous {
                diagnostics[i].fallback?.uncertaintyOnlyTests = previous.uncertain
                diagnostics[i].fallback?.overlappingPositiveTests = previous.overlapping
            }
        }
    }
}
