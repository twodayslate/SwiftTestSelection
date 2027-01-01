// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

private struct HeadOnlySourceComparison {
    let locationPolicy: UIFeatureMappings.SourceLocationPolicy

    var builderKinds = ScopedLocationKinds()
    var positionIndependent = Set<SwiftTestingSourceEffects.Declaration>()

    init(head: UIFeatureMappings?, base: UIFeatureMappings?) {
        locationPolicy = .agreed(head: head, base: base)
    }

    func equivalent(_ old: [SourceUnit], _ new: [SourceUnit]) -> Bool {
        guard old.count == new.count else { return false }
        if old.count == 1 {
            return old[0].region.path == new[0].region.path && fingerprint(old[0]) == fingerprint(new[0])
        }
        func alternatives(_ units: [SourceUnit]) -> [String: [String]] {
            Dictionary(grouping: units, by: \.region.path).mapValues { $0.map(fingerprint).sorted() }
        }
        return alternatives(old) == alternatives(new)
    }

    private func fingerprint(_ unit: SourceUnit) -> String {
        let syntax = unit.comparisonFingerprint(locationPolicy) + unit.builderFingerprint(builderKinds[unit])
        if positionIndependent.contains(.init(unit)) || locationPolicy == .diagnostic || (locationPolicy == .diagnosticLineColumn && unit.fileLocationValues == nil) { return syntax }
        // Over-approximate caller defaults without inventing base compiler
        // edges. This also preserves fixture file identity for moved callers.
        return syntax + (unit.callerLocations ?? [:]).filter { key, _ in
            locationPolicy != .diagnosticLineColumn || !["line", "column"].contains(key)
        }.sorted { $0.key < $1.key }.map { "@\($0.key)=\($0.value)" }.joined()
    }
}

/// Source evidence only. No compiler graph, ownership, imports or test inventory
/// is manufactured for the base. Unchanged files may share the head's syntax
/// snapshot because Git proves identical bytes, not because imports prove edges.
struct XcodeHeadOnlySources {
    var base: [String: SwiftSourceSnapshot]
    var mappings: UIFeatureMappings?
    var diagnostics: [String] = []
    /// Git sources absent from the captured head inventory have unknown base ownership.
    var unownedBaseSources: [String: SwiftSourceSnapshot] = [:]
    var historicalMacroNames = Set<String>()
    var uncertainMacroImports = Set<String>()
    var verifiedMacroImports: [String: Set<String>] = [:]
    // Explicitly supplied base snapshots represent the historical inputs. A scoped
    // Git read may also contain head placeholders until it performs a caller audit.
    var hasAuditedCallerInputs = true
    var hasUnverifiedBuilderInputs = false
    var mappingPath: String = ".swift-test-selection.json"
    /// Processes whose historical linkage cannot be inferred across edits outside this scope.
    var unverifiedScopedProcesses = Set<String>()
    /// Full Git comparison, never the filtered scope. Produced only by read().
    var reviewFiles: TestingReviewFiles?
    var reviewFailure: String?
    var runtimeBoundaryEvidence: HeadOnlyRuntimeSourceEvidence? = nil

    static func read(current: XcodeTestGraph, changes: [FileChange], base: String, root: URL, mappingPath: String, cache: XcodeBaseSourceCache? = nil,
                     allowHistoricalCallerProofs: Bool = true, reviewPolicy: UIFeatureMappings? = nil) throws -> Self {
        let cache = try cache ?? XcodeBaseSourceCache(root: root, base: base)
        try cache.validate(root: root, base: base)
        var result = Self(base: current.sources)
        result.mappingPath = mappingPath
        var mappingDiagnostics: [String] = []
        if let reviewPolicy {
            try reviewPolicy.validate()
            result.mappings = reviewPolicy
        } else if let mapping = try cache.content(path: mappingPath) {
            do {
                result.mappings = try JSONDecoder().decode(UIFeatureMappings.self, from: mapping)
                try result.mappings?.validate()
            } catch { mappingDiagnostics.append("Invalid base mapping policy: \(error)") }
        }
        let paths = Set(changes.flatMap(\.paths))
        // Internal SDK extensions are visible throughout their test module. A
        // scoped diff cannot substitute head syntax for changed base callers in
        // other files or targets: removed calls/escapes and overloads must remain
        // visible even when a file's target membership changed at head.
        let callerModules = Set(current.sources.compactMap { key, snapshot -> String? in
            guard let colon = key.firstIndex(of: ":"), paths.contains(String(key[key.index(after: colon)...])),
                  snapshot.units.contains(where: { $0.sdkTestHelper != nil || $0.privateTestHelper != nil }) else { return nil }
            return String(key[..<colon])
        })
        let hasBindingContracts = !(current.mappings?.helperBindingContracts?.isEmpty ?? true) || !(result.mappings?.helperBindingContracts?.isEmpty ?? true)
        let hasContracts = hasBindingContracts || !HelperFormattingContracts.declarations(current.sources, current.mappings).isEmpty || !(result.mappings?.helperFormattingContracts?.isEmpty ?? true)
        let hasOwnershipRules = [current.mappings, result.mappings].contains { $0?.helperOwnershipRules?.isEmpty == false }
        let reviewsFileInputs = [current.mappings, result.mappings].contains { $0?.testBundleIsolation?.isEmpty == false || $0?.literalInputs != nil || $0?.testFileInputs?.isEmpty == false || $0?.features.contains { !($0.when?.filePatterns.isEmpty ?? true) } == true }
        let reviewsTesting = [current.mappings, result.mappings].contains { $0?.reviewsTestingEffects == true || $0?.launchEnvironmentRules?.isEmpty == false }
        var auditCallers = reviewsTesting || reviewsFileInputs || hasOwnershipRules || !callerModules.isEmpty || hasContracts || !(current.mappings?.testRuntimeBoundaries?.isEmpty ?? true)
        if !auditCallers {
            // The selector groups declarations across all paths in the scope.
            // A removed, duplicated or moved callable needs actual base callers,
            // even when another declaration with the same key survives.
            var before: [String: [SourceUnit]] = [:], after: [String: [SourceUnit]] = [:]
            var scopedBase: [String: SwiftSourceSnapshot] = [:]
            let locationPolicy = UIFeatureMappings.SourceLocationPolicy.agreed(head: current.mappings, base: result.mappings)
            let dimensions = ResultBuilderLocations.dimensions(locationPolicy)
            var builderMoved = false
            for (key, head) in current.sources {
                guard let colon = key.firstIndex(of: ":") else { continue }
                let path = String(key[key.index(after: colon)...])
                guard paths.contains(path) else { continue }
                for unit in head.units where unit.helperCallableName != nil {
                    after[unit.key, default: []].append(unit)
                }
                if let old = try cache.snapshot(path: path, module: String(key[..<colon])) {
                    scopedBase[key] = old
                    if !dimensions.isEmpty, !builderMoved {
                        let prior = Dictionary(grouping: old.units, by: \.key)
                        builderMoved = head.units.contains { unit in
                            prior[unit.key]?.contains { before in
                                before.fingerprint == unit.fingerprint &&
                                    before.builderFingerprint(dimensions) != unit.builderFingerprint(dimensions)
                            } == true
                        }
                    }
                    for unit in old.units where unit.helperCallableName != nil {
                        before[unit.key, default: []].append(unit)
                    }
                }
            }
            let comparison = HeadOnlySourceComparison(head: current.mappings, base: result.mappings)
            // Use the same file-local binding requirements as the final proof.
            // Only candidates found here can justify reading the remaining base files.
            lazy var eligibleCallers = SwiftTestingSourceEffects.boundCallers(current, touching: paths, historical: scopedBase)
            // A builder or conformance outside a filtered diff can have disappeared
            // at head. Inspect historical sources only for a position-only edit
            // that can actually depend on that historical lookup.
            auditCallers = (builderMoved && allowHistoricalCallerProofs) || before.contains { key, old in
                guard let new = after[key], new.count == old.count else { return true }
                if old.count == 1 {
                    let a = old[0], b = new[0]
                    if a.region.path != b.region.path || a.conditionalBranch != b.conditionalBranch { return true }
                    guard current.dependencies?.functions[SwiftTestingDiscoveryRoots.sharedDiscoveryID] != nil,
                          !comparison.equivalent(old, new) else { return false }
                    if allowHistoricalCallerProofs && b.fileUnreferencedInlineName != nil && b.fileProvesUnusedInline != true { return true }
                    return allowHistoricalCallerProofs && b.hasOnlyDirectSourceCalls == true && a.fingerprint == b.fingerprint && eligibleCallers.contains(.init(b))
                }
                return !comparison.equivalent(old, new)
            }
        }
        var basePaths: Set<String>?
        if auditCallers {
            // Only caller audits can reuse unchanged head syntax or validate a
            // runtime boundary. A scoped source read needs no full Git diff.
            if let artifact = current.buildArtifact {
                if reviewsTesting || reviewsFileInputs {
                    do { result.reviewFiles = try TestingReviewFiles(root: root, base: cache, artifact: artifact) }
                    catch { result.reviewFailure = String(describing: error) }
                }
                result.runtimeBoundaryEvidence = try? hasOwnershipRules
                    ? cache.ownershipEvidence(headRevision: artifact.revision, capturedExport: artifact.headOnlyBuildEvidence?.gitExport)
                    : cache.runtimeEvidence(headRevision: artifact.revision)
            }
            basePaths = try cache.paths()
            if basePaths == nil { result.diagnostics.append("Cannot enumerate base sources at \(base)") }
        }
        let uiModules = Set(current.targets.filter(\.isUITest).compactMap { current.modules[$0.name] })
        var stableMacroInputs: Bool?
        for key in current.sources.keys.sorted() {
            guard let colon = key.firstIndex(of: ":"), current.sources[key]?.units.first?.region.path != key else {
                result.diagnostics.append("Invalid source snapshot key: \(key)")
                continue
            }
            let module = String(key[..<colon]), path = String(key[key.index(after: colon)...])
            guard paths.contains(path) || auditCallers else { continue }
            // New files outside the scope have no old callers to audit. Do not
            // turn a proven absence into an unrelated scope diagnostic.
            if !paths.contains(path), let basePaths, !basePaths.contains(path) {
                result.base.removeValue(forKey: key)
                continue
            }
            if current.sources[key]?.parserVersion == SwiftSourceSnapshot.currentParserVersion,
               let evidence = result.runtimeBoundaryEvidence, evidence.regularSourcePaths.contains(path),
               let blob = evidence.sourceBlobIDs[path], current.sources[key]?.sourceBlobIDs?.contains(blob) == true,
               basePaths?.contains(path) == true, !evidence.changedPaths.contains(path) {
                // The complete Git diff authenticates identical bytes, including
                // imports and source-location literals. Reuse only this native
                // syntax snapshot; no historical compiler graph is invented.
                cache.recordHeadSyntaxReuse()
                continue
            }
            if var snapshot = try cache.snapshot(path: path, module: module) {
                if paths.contains(path), let head = current.sources[key],
                   snapshot.attachedAttributeInputs != head.attachedAttributeInputs {
                    // A head compiler's dependency file cannot describe the Git
                    // baseline. Look for historical declarations and re-exports
                    // even when a separate exporting file is outside this scope.
                    if let names = try cache.historicalMacroNames() {
                        result.historicalMacroNames.formUnion(names)
                    } else {
                        result.uncertainMacroImports.insert(path)
                    }
                    if !result.uncertainMacroImports.contains(path), allowHistoricalCallerProofs,
                       let artifact = current.buildArtifact,
                       let inventory = artifact.macroDeclarations,
                       let names = inventory.namesByModule[module],
                       let oldImports = snapshot.ordinaryMacroImports, let headImports = head.ordinaryMacroImports,
                       oldImports.isSubset(of: headImports),
                       Set(artifact.helperBindingBuild?.importedModules[module] ?? []).isSuperset(of: headImports),
                       !current.hasUnsupportedMacroSources(module: module) {
                        if stableMacroInputs == nil {
                            stableMacroInputs = (try? cache.macroBuildInputsUnchanged(current: current, baseMappings: result.mappings)) == true
                        }
                        if stableMacroInputs == true {
                            result.verifiedMacroImports[key] = names
                            if let actor = head.indexedActor, !names.contains("MainActor"), !result.historicalMacroNames.contains("MainActor"),
                               try cache.runtimeEvidence(headRevision: artifact.revision).changedPaths == [path],
                               current.targets.filter({ $0.sourceFiles.contains(path) }).count == 1,
                               let bytes = try cache.content(path: path), let text = String(data: bytes, encoding: .utf8) {
                                snapshot.indexedActor = actor.historical(text, path: path, module: module, before: snapshot, after: head)
                            }
                        }
                    }
                    let oldImports = snapshot.units.filter { $0.kind == "import" }
                    let newImports = head.units.filter { $0.kind == "import" }
                    let oldBindings = oldImports.map { $0.comparisonFingerprint(.diagnostic) }
                    // A retained UI build must prove the Testing macro origins.
                    // A missing inventory (including scoped imports) is not proof
                    // that the SDK plugin was the only possible implementation.
                    let needsInventory = current.buildArtifact != nil && uiModules.contains(module) &&
                        (snapshot.hasTestingMacroSites || head.hasTestingMacroSites)
                    if result.verifiedMacroImports[key] == nil,
                       needsInventory || oldBindings != newImports.map({ $0.comparisonFingerprint(.diagnostic) }) {
                        result.uncertainMacroImports.insert(path)
                    }
                }
                result.base[key] = snapshot
            } else {
                result.base.removeValue(forKey: key)
                result.diagnostics.append("No base source boundary for \(path) at \(base)")
            }
        }
        if auditCallers {
            // Deleted/out-of-target files cannot be found by iterating the head
            // inventory. Inspect their base syntax without inventing module ownership.
            let captured = Set(current.sources.keys.compactMap { key in key.firstIndex(of: ":").map { String(key[key.index(after: $0)...]) } })
            if let basePaths {
                for path in basePaths.sorted() where path.hasSuffix(".swift") && !captured.contains(path) {
                    if let snapshot = try cache.snapshot(path: path, module: "") {
                        result.unownedBaseSources[path] = snapshot
                    } else { result.diagnostics.append("Cannot read unowned base source \(path) at \(base)") }
                }
            }
        }
        result.hasAuditedCallerInputs = allowHistoricalCallerProofs && auditCallers && basePaths != nil
        result.hasUnverifiedBuilderInputs = !allowHistoricalCallerProofs || (auditCallers && basePaths == nil)
        result.diagnostics += mappingDiagnostics
        return result
    }
}

/// Supports surviving function bodies and proven isolated private test helper
/// additions with unchanged ownership/build inputs. Structural edits retain
/// uncertainty across the whole inventory or a verified isolated test bundle.
/// This does not delegate to the two-graph selector with a synthetic previous.
enum XcodeHeadOnlySelector {
    static func select(current: XcodeTestGraph, source: XcodeHeadOnlySources, changes: [FileChange],
                       baseRevision: String, documentation: Set<String> = [], buildEvidenceFailure: String? = nil, excludedTestEntries: Set<String> = [], digestCache: HelperBindingDigestCache? = nil,
                       measurement: (XcodeAnalysisEvent) -> Void = { _ in }) -> ImpactReport {
        let cache = digestCache?.matching(current) ?? HelperBindingDigestCache(current: current)
        let inline = InlineUIMappings.resolve(current)
        func evaluate(applyContracts: Bool, measurement: (XcodeAnalysisEvent) -> Void) -> (report: ImpactReport, hasContracts: Bool) {
            evaluateSelection(current: current, inline: inline, source: source, changes: changes, baseRevision: baseRevision,
                documentation: documentation, buildEvidenceFailure: buildEvidenceFailure, excludedTestEntries: excludedTestEntries,
                applyHelperContracts: applyContracts, digestCache: cache, measurement: measurement)
        }
        var result = evaluate(applyContracts: true, measurement: measurement)
        if result.hasContracts {
            let previewStart = AnalysisMeasurement()
            let baseline = evaluate(applyContracts: false, measurement: { _ in }).report.selectedTests
            measurement(previewStart.event("helperReviewPreview", revision: baseRevision))
            let selected = result.report.selectedTests
            result.report.helperContractPreview = .init(withoutDeclarations: baseline, withDeclarations: selected,
                added: Set(selected).subtracting(baseline).sorted(), removed: Set(baseline).subtracting(selected).sorted())
        }
        return result.report
    }

    private static func evaluateSelection(current: XcodeTestGraph, inline: InlineUIMappings.Resolution, source: XcodeHeadOnlySources, changes: [FileChange],
                                          baseRevision: String, documentation: Set<String>, buildEvidenceFailure: String?,
                                          excludedTestEntries: Set<String>, applyHelperContracts: Bool, digestCache: HelperBindingDigestCache,
                                          measurement: (XcodeAnalysisEvent) -> Void) -> (report: ImpactReport, hasContracts: Bool) {
        let originalCurrent = current
        let mappingFilePresent = current.mappings != nil
        var current = inline.applying(to: current)
        var source = source
        IndexedActorLocations.compare(base: &source.base, head: &current.sources, paths: Set(changes.flatMap(\.paths)))
        let inventory = Set(current.tests)
        func target(_ test: String) -> String { String(test.prefix { $0 != "/" }) }
        let uiTargets = Set(current.targets.filter(\.isUITest).map(\.name))
        let uiTests = inventory.filter { uiTargets.contains(target($0)) }
        let bundle = TestBundleIsolation.review(.init(current: current, source: source,
            baseRevision: baseRevision, buildFailure: buildEvidenceFailure), changes: changes)
        let isolatedTarget = bundle?.status == "validated" ? bundle?.contract.target : nil
        let bundleTests = isolatedTarget.map { name in inventory.filter { target($0) == name } }
        var selected = Set<String>(), ignored = Set<String>(), fullReasons = Set<String>()
        var explanations: [TestExplanation] = [], diagnostics: [SelectionDiagnostic] = []
        // Many independent failures refer to the same change set. Compute the
        // ordered proof once per set and share its immutable array storage.
        var changeEvidence: (symbols: [String], regions: [SourceRegion])?
        var fallbackUnits: [SourceUnit] = [] { didSet { changeEvidence = nil } }
        let orderedInventory = inventory.sorted()
        let reviewStart = AnalysisMeasurement()
        let review = HelperFormattingContracts.validate(current: current, source: source, baseRevision: baseRevision)
        let bindings = HelperBindingContracts.validate(current: current, source: source, baseRevision: baseRevision, digestCache: digestCache)
        measurement(reviewStart.event("helperReviewValidation", revision: baseRevision))
        let indexStart = AnalysisMeasurement()
        let dependencyIndex = digestCache.dependencyIndex(current)
        measurement(indexStart.event("dependencyIndex", revision: baseRevision))
        var bindingDecisions = bindings.decisions
        var contractDecisions = review.decisions
        var evaluations: [HelperContractEvaluation] = []
        let oldContracts = HelperFormattingContracts.declarations(source.base, source.mappings)
        let newContracts = HelperFormattingContracts.declarations(current.sources, current.mappings)
        let changedPaths = Set(changes.map(\.path))
        let directiveIDs = Set((Array(current.sources) + Array(source.base)).filter { key, _ in
            guard let colon = key.firstIndex(of: ":") else { return false }
            return changedPaths.contains(String(key[key.index(after: colon)...]))
        }.flatMap { $0.value.helperContracts?.contracts.map(\.id) ?? [] })
        let oldBindings = source.mappings?.helperBindingContracts ?? [], newBindings = current.mappings?.helperBindingContracts ?? []
        let policyHelpers = Set((oldBindings + newBindings).filter { contract in
            changedPaths.contains(source.mappingPath) && oldBindings.filter { $0.id == contract.id } != newBindings.filter { $0.id == contract.id }
        }.map(\.helper)).union(Set((oldContracts + newContracts).filter { contract in
            (changedPaths.contains(source.mappingPath) || directiveIDs.contains(contract.id)) &&
            oldContracts.filter { $0.id == contract.id } != newContracts.filter { $0.id == contract.id }
        }.map(\.helper)))
        func include(_ tests: Set<String>, kind: String, reason: String, path: [String] = []) {
            let tests = tests.intersection(inventory)
            selected.formUnion(tests)
            explanations += tests.sorted().map { TestExplanation(test: $0, reason: reason, revision: "head", path: path, kind: kind) }
        }
        func fallback(_ code: String, _ reason: String, tests: Set<String>? = nil, path: [String] = [], incompleteTestRoots: [String]? = nil) {
            let tests = (tests ?? inventory).intersection(inventory)
            guard !tests.isEmpty else { return }
            let boundary = reason.contains("runtime formatting conformances") ? evaluations.last?.encountered.last : nil
            let boundaryPath = boundary.map { [$0.helper, $0.producerSymbol, $0.assertionSymbol, $0.substitutions] } ?? path
            let all = tests == inventory
            var detail = SelectionFallback.explain(code: code, message: reason, path: boundaryPath, allTests: all)
            if changeEvidence == nil {
                changeEvidence = (Set(fallbackUnits.map(\.key)).sorted(), fallbackUnits.map(\.region))
            }
            if let changeEvidence {
                detail.changedSymbols = changeEvidence.symbols
                detail.changedRegions = changeEvidence.regions
            }
            detail.incompleteTestRoots = incompleteTestRoots
            let ordered = all ? orderedInventory : tests.sorted()
            diagnostics.append(.init(fallback: detail, code: code, message: reason + " " + detail.requiredEvidence, tests: ordered))
            selected.formUnion(tests)
            explanations += ordered.map { TestExplanation(test: $0, reason: reason, revision: "head", path: [], kind: "fallback") }
            if all { fullReasons.insert(reason) }
        }
        for (key, snapshot) in Array(current.sources) + Array(source.base) {
            for error in snapshot.helperContracts?.diagnostics ?? [] {
                fallback("helper_contract_invalid", key + ": " + error)
            }
        }
        for decision in bindingDecisions where decision.status == "invalid" {
            diagnostics.append(.init(code: "helper_binding_contract_invalid", message: decision.id + ": " + decision.failures.joined(separator: "; "), tests: []))
        }
        for decision in contractDecisions where decision.status == "invalid" {
            // An invalid declaration cannot expand a no-op into an execution request,
            // but remains auditable and never participates in narrowing.
            let message = decision.contractID + ": " + decision.failures.joined(separator: "; ")
            var detail = SelectionFallback.explain(code: "helper_contract_invalid", message: message,
                units: current.sources.values.flatMap(\.units).filter { $0.key == decision.helper })
            detail.supportedDeclaration = "helperFormattingContracts v1"
            detail.validationFailures = decision.failures
            diagnostics.append(.init(fallback: detail, code: "helper_contract_invalid", message: message, tests: []))
        }
        for diagnostic in inline.diagnostics {
            fallback(diagnostic.code, diagnostic.message, tests: Set(diagnostic.tests))
        }
        let oldPolicies = InlineUIMappings.policyPaths(source.base)
        let newPolicies = InlineUIMappings.policyPaths(current.sources)
        let policyPaths = Set(oldPolicies.keys).union(newPolicies.keys).filter { oldPolicies[$0] != newPolicies[$0] }
        if !policyPaths.isEmpty {
            fallback("head_only_inline_policy_changed", "Inline UI policy changed without base compiler bindings: " + policyPaths.sorted().joined(separator: ", "), tests: uiTests)
        }
        if !inline.features.isEmpty, let graph = current.dependencies {
            let mi = MappingIndex(UIFeatureMappings(features: inline.features), snapshot: current, graph: graph, index: dependencyIndex!)
            for feature in inline.features where feature.when == nil {
                for entry in mi.unresolvedEntries[feature.name] ?? [] {
                    fallback("unresolved_mapping_boundary", "\(feature.name): no compiled boundary matches \(entry)", tests: Set(feature.tests ?? []))
                }
            }
        }
        var conditionDecisions: [UIConditionDecision] = []
        var comparison = HeadOnlySourceComparison(head: current.mappings, base: source.mappings)
        lazy var callerIndex = HeadOnlyDeclarationChange.CallerIndex(current)
        var testingDecisions: [SwiftTestingReviewDecision] = []
        var launchDecisions: [LaunchEnvironmentDecision] = []
        var ownershipDecisions: [HelperOwnershipDecision] = []
        let ownershipRules = (current.mappings?.helperOwnershipRules ?? []) + (source.mappings?.helperOwnershipRules ?? [])
        func reviewedFallback(_ code: String, _ reason: String, tests: Set<String>? = nil) {
            guard !ownershipRules.isEmpty, let unit = fallbackUnits.first, let declaration = unit.ownershipDeclaration,
                  let rule = ownershipRules.first(where: { $0.swiftTestingRuntime != true && current.modules[$0.target] == String(unit.key.prefix { $0 != ":" }) &&
                      $0.source == unit.region.path && $0.canonicalDeclaration == declaration }),
                  fallbackUnits.allSatisfy({ $0.key == unit.key && $0.region.path == unit.region.path })
            else { fallback(code, reason, tests: tests); return }
            let decision = rule.decision(code: code, current: current, sourceEvidence: source, baseRevision: baseRevision,
                buildFailure: buildEvidenceFailure, index: dependencyIndex, callerIndex: callerIndex)
            ownershipDecisions.append(decision)
            fallback(code, reason, tests: inventory.subtracting(decision.excludedFromFallback))
        }
        let paths = Set(changes.map(\.path)).union((source.base.values.flatMap(\.units) + current.sources.values.flatMap(\.units)).filter { policyHelpers.contains($0.key) }.map { $0.region.path })
        let builders = ResultBuilderLocations(policy: comparison.locationPolicy, sources: [current.sources, source.base, source.unownedBaseSources],
            modules: Set(current.modules.values), incompleteInputs: source.hasUnverifiedBuilderInputs ||
                current.hasUninspectedBuilderInputs, touching: paths)
        comparison.builderKinds = builders.kinds
        let effects = SwiftTestingSourceEffects(current, touching: paths, historical: source.base,
            unowned: source.unownedBaseSources, hasAuditedCallerInputs: source.hasAuditedCallerInputs)
        comparison.positionIndependent = effects.positionIndependent
        func scopedUnits(_ sources: [String: SwiftSourceSnapshot]) -> [String: [SourceUnit]] {
            let files = sources.values.filter { snapshot in
                guard let path = snapshot.units.first?.region.path else { return false }
                return paths.contains(path)
            }
            return Dictionary(grouping: files.flatMap(\.comparisonUnits), by: \.key)
        }
        let old = scopedUnits(source.base), new = scopedUnits(current.sources)
        let registrations = SwiftTestingRegistrationComparison(before: old, after: new, baseSources: source.base,
            head: current, touching: paths, policy: comparison.locationPolicy)
        include(registrations.suiteTests, kind: "dependency", reason: "Swift Testing suite metadata changed")
        if !registrations.uncertainSuiteTests.isEmpty {
            fallback("unresolved_suite_membership", "Swift Testing suite metadata changed and the test’s nominal suite owner is unverified", tests: registrations.uncertainSuiteTests)
        }
        let entryEdits = registrations.entryEdits.merging(registrations.registrationEdits) { local, _ in local }
        if let uncertainty = registrations.headDiscovery.uncertainty(in: current) {
            fallback("incomplete_testing_registration", uncertainty.message, tests: uncertainty.tests)
        }
        let replacedEntryKeys = Set(entryEdits.compactMap { $0.key == $0.value ? nil : $0.value })
        let excludedKeys = independentEntryKeys(current: current, excluding: excludedTestEntries, index: dependencyIndex)
        var isolatedHelpers = Set<String>(), isolatedSDKHelpers = Set<String>()
        var declarationAudits: [HelperDeclarationAudit] = []
        var declarationChanges: [HeadOnlyDeclarationChange] = []
        var excludedChanges: [SourceUnit] = []
        var changed: [SourceUnit] = []
        var semanticPaths = policyPaths.union(HelperFormattingContracts.changedPolicyPaths(base: source.base, head: current.sources))
        semanticPaths.formUnion(registrations.semanticPaths)

        // Keep phase-local temporaries off the worker stack during nested
        // ownership queries and scoped graph replay, especially in debug builds.
        func checkMacroAndLocationInputs() -> Set<String> {
            // Delegate only authenticated SDK expression macros inside surviving
            // test/helper bodies. Changed imports, headers, enclosing declarations,
            // foreign/shadowed macros and unverified captures retain the inventory.
            var macroImports = source.verifiedMacroImports
            var supportedMacroHelpers = Set<String>()
            var verifiedTestingSourceLocations = Set<String>()
            if let inventory = current.buildArtifact?.macroDeclarations {
                for key in source.verifiedMacroImports.keys {
                    guard let before = source.base[key], let after = current.sources[key],
                          let id = after.sourceIdentity(storedAs: key),
                          let names = inventory.unmodeledNames(module: id.module, source: after) else { continue }
                    if let priorID = before.sourceIdentity(storedAs: key), priorID == id,
                       before.ordinaryMacroImports == after.ordinaryMacroImports,
                       after.ordinaryMacroImports?.contains("Testing") == true,
                       inventory.authenticatesTestingSourceLocation(module: id.module, source: after) {
                        verifiedTestingSourceLocations.insert(key)
                    }
                    let helpers = Set(after.comparisonUnits.compactMap { unit -> String? in
                        guard unit.isSwiftTestingHelperBodyCandidate,
                              old[unit.key]?.count == 1, new[unit.key]?.count == 1,
                              let prior = old[unit.key]?.first, prior.isSwiftTestingHelperBodyCandidate,
                              prior.region.path == unit.region.path, prior.conditionalBranch == unit.conditionalBranch,
                              prior.fingerprint != unit.fingerprint,
                              names.isDisjoint(with: ["expect", "require"]) else { return nil }
                        return unit.key
                    })
                    guard !helpers.isEmpty || after.comparisonUnits.contains(where: { registrations.supportedBodies.contains($0.key) }) else { continue }
                    // A mixed bundle can edit a plain XCTest entry in the same file.
                    // Its unchanged header and macro-free body are checked separately.
                    func isEntryEdit(_ unit: SourceUnit) -> Bool {
                        if registrations.supportedBodies.contains(unit.key) || helpers.contains(unit.key) { return true }
                        guard unit.headOnlyBodySupported == true, old[unit.key]?.count == 1,
                              new[unit.key]?.count == 1, let a = old[unit.key]?.first, let b = new[unit.key]?.first,
                              a.fingerprint != b.fingerprint, a.region.path == b.region.path,
                              a.conditionalBranch == b.conditionalBranch else { return false }
                        return XcodeFineSelector.isTestEntry(b, in: current)
                    }
                    if comparison.equivalent(before.comparisonUnits.filter { !isEntryEdit($0) },
                                             after.comparisonUnits.filter { !isEntryEdit($0) }) {
                        macroImports[key] = names
                        supportedMacroHelpers.formUnion(helpers)
                    }
                }
            }
            let macroPaths = AttachedMacroInputs.changedPaths(base: source.base, head: current.sources,
                unowned: source.unownedBaseSources, historicalNames: source.historicalMacroNames,
                uncertainImports: source.uncertainMacroImports, verifiedImports: macroImports,
                verifiedTestingSourceLocations: verifiedTestingSourceLocations, touching: paths)
            if !macroPaths.isEmpty {
                semanticPaths.formUnion(macroPaths)
                fallback("attached_macro_inputs", AttachedMacroInputs.reason(macroPaths), tests: bundleTests)
            }
            if comparison.locationPolicy != .diagnostic {
                let incomplete = SwiftSourceSnapshot.legacyCallerLocationPaths(in: current.sources, touching: paths)
                    .union(SwiftSourceSnapshot.legacyCallerLocationPaths(in: source.base, touching: paths))
                if !incomplete.isEmpty {
                    semanticPaths.formUnion(incomplete)
                    fallback("incomplete_caller_locations", "Saved snapshots lack invocation locations for " + incomplete.sorted().joined(separator: ", ") + ". Recapture the graph.")
                }
            }
            if !builders.incompletePaths.isEmpty {
                semanticPaths.formUnion(builders.incompletePaths)
                fallback("incomplete_caller_locations", "Saved snapshots lack result-builder locations for " + builders.incompletePaths.sorted().joined(separator: ", ") + ". Recapture the graph.")
            }
            let legacyConditionalPaths = SwiftSourceSnapshot.legacyConditionalPaths(in: current.sources, touching: paths)
            if !legacyConditionalPaths.isEmpty {
                semanticPaths.formUnion(legacyConditionalPaths)
                fallback("head_only_conditional_metadata", "Saved head snapshot lacks conditional branch membership for " + legacyConditionalPaths.sorted().joined(separator: ", ") + ". Recapture the head graph.")
            }
            return supportedMacroHelpers
        }
        let supportedMacroHelpers = checkMacroAndLocationInputs()

        for key in Set(old.keys).union(new.keys).sorted() {
            if replacedEntryKeys.contains(key) { continue }
            let before = old[entryEdits[key] ?? key] ?? [], after = new[key] ?? []
            // Discovery accounts for the header's compiler effects. An eager production
            // registration also needs the same UI coverage as other production changes.
            if registrations.registrationEdits[key] != nil, let suite = after.first, suite.swiftTestingRole == "suite" {
                if registrations.suiteArgumentEdits[key] == nil,
                   current.targets.contains(where: { !$0.isTest && $0.sourceFiles.contains(suite.region.path) }) {
                    changed.append(suite)
                }
                continue
            }
            guard entryEdits[key] != nil || !comparison.equivalent(before, after) || policyHelpers.contains(key) else { continue }
            // Shared keys (notably imports) can span several source dictionaries.
            // Keep every region, but never let dictionary order label a boundary.
            fallbackUnits = (before + after).sorted {
                ($0.region.path, $0.region.startLine, $0.region.endLine) <
                ($1.region.path, $1.region.startLine, $1.region.endLine)
            }
            let evaluation = HelperContractEvaluation(helper: key, contracts: applyHelperContracts ? review.contracts : [],
                diagnosticCode: after.first?.sdkTestHelper != nil ? "head_only_sdk_helper_boundary" : "head_only_helper_callee_effects")
            evaluation.bindingReview = HelperBindingEvaluation(contracts: applyHelperContracts ? bindings.contracts.filter { $0.helper == key } : [], current: current, source: source, digestCache: digestCache)
            evaluations.append(evaluation)
            semanticPaths.formUnion((before + after).map { $0.region.path })
            let movedBetweenBranches = before.count == 1 && after.count == 1 && before[0].conditionalBranch != after[0].conditionalBranch
            if !movedBetweenBranches, PrivateTestHelperIsolation.provesExtensionHeaders(before + after, current: current, base: source.base) { continue }
            if !movedBetweenBranches, after.count == 1, let unit = after.first, (unit.sdkTestHelper != nil || ["XCUIElement", "XCTest.XCUIElement"].contains(unit.scope)),
               let graph = current.dependencies, let index = dependencyIndex {
                if let blocker = SDKTestHelperIsolation.blocker(unit, previous: before.count == 1 ? before.first : nil,
                                                               current: current, base: source.base, graph: graph, index: index, unownedBase: source.unownedBaseSources, formattingReview: evaluation) {
                    fallback("head_only_sdk_helper_boundary", "SDK test helper isolation is unproven: \(blocker) (\(unit.region.path):\(unit.region.startLine))")
                } else {
                    isolatedHelpers.insert(key)
                    isolatedSDKHelpers.insert(key)
                    changed.append(unit)
                    continue
                }
            }
            if !movedBetweenBranches, before.count <= 1, after.count == 1, let unit = after.first,
               let graph = current.dependencies, let index = dependencyIndex {
                // An added helper needs an isolation proof because no base
                // compiler edges exist. A surviving body can still use ordinary
                // dependency selection, with runtime fallback where needed.
                if before.isEmpty, let blocker = unit.privateTestHelperBlocker,
                   PrivateTestHelperIsolation.isXCTestHelper(unit, current: current) {
                    reviewedFallback("head_only_helper_callee_effects", "Private helper effect is unsupported: \(blocker) (\(unit.region.path):\(unit.region.startLine))")
                    continue
                }
                let proofs = [unit.privateTestHelper, before.first?.privateTestHelper].compactMap { $0 }
                if !proofs.isEmpty {
                    declarationAudits.append(.init(helper: key,
                        sdkMembers: Set(proofs.flatMap { $0.sdkEffectMembers ?? [] }).sorted(),
                        operators: Set(proofs.flatMap { $0.effectOperators ?? [] }).sorted()))
                }
                if proofs.contains(where: { $0.proofVersion != PrivateTestHelperSyntax.currentProofVersion }) {
                    fallback("head_only_helper_proof_version", "Private helper proof is missing or uses an unsupported version; recapture the head graph: \(unit.region.path)")
                    continue
                }
                if proofs.contains(where: { $0.calleeEffectsSupported != true }) {
                    reviewedFallback("head_only_helper_callee_effects", "Private helper reaches an unproven callee effect boundary: \(unit.region.path):\(unit.region.startLine)")
                    continue
                }
                var traversal = PrivateTestHelperIsolation.Traversal(formattingReview: evaluation)
                if !proofs.isEmpty,
                   PrivateTestHelperIsolation.proves(unit, previous: before.first, current: current, base: source.base,
                                                     graph: graph, index: index, traversal: &traversal, unownedBase: source.unownedBaseSources) {
                    isolatedHelpers.insert(key)
                    changed.append(unit)
                    continue
                }
                // Shared-object reads are not globally classified as opaque:
                // ordinary production fields have useful compiler dependencies.
                // A failed helper effect proof needs its own explicit fallback,
                // since SDK operations on a shared object can affect other tests.
                if traversal.hasUnprovenCalleeEffects {
                    let detail = traversal.receiverOriginBlocker.map { "; " + $0 } ?? ""
                    reviewedFallback("head_only_helper_callee_effects", "Private helper caller chain reaches an unproven callee effect boundary: \(unit.region.path):\(unit.region.startLine)" + detail)
                }
                if !traversal.sharedStateSymbols.isEmpty {
                    fallback("head_only_helper_shared_state", "Shared state in private helper callers or callees cannot be isolated: \(unit.region.path):\(unit.region.startLine)")
                }
                if unit.privateTestHelper != nil, !traversal.hasUnprovenCalleeEffects, traversal.sharedStateSymbols.isEmpty {
                    fallback("head_only_helper_isolation", (traversal.isolationBlocker ?? "Unproven source/compiler caller isolation for " + unit.key) + " at \(unit.region.path):\(unit.region.startLine). No formatting declaration supplies missing historical caller evidence.",
                        incompleteTestRoots: traversal.incompleteTestRoots)
                }
            }
            // New independent entries are covered only by an explicit separate
            // execution policy, after proving no existing source name is rebound.
            if before.isEmpty, after.count == 1, let unit = after.first, excludedKeys.contains(key),
               PrivateTestHelperIsolation.provesAddedEntry(unit, current: current, base: source.base) {
                excludedChanges.append(unit)
                continue
            }
            guard before.count == 1, after.count == 1, let a = before.first, let b = after.first,
                  a.isExecutableBody, b.isExecutableBody, a.kind == b.kind, a.region.path == b.region.path, !movedBetweenBranches else {
                declarationChanges.append(.describe(key: key, before: before, after: after, source: source, current: current, index: callerIndex))
                let affectedPaths = Set(fallbackUnits.map(\.region.path)).sorted()
                reviewedFallback("head_only_declaration_change", "Added, deleted, ambiguous or changed declaration/header has no base compiler edges: \(affectedPaths.isEmpty ? key : affectedPaths.joined(separator: ", "))", tests: bundleTests)
                continue
            }
            let unusedInline = effects.unusedInline.contains(.init(b))
            guard unusedInline || entryEdits[key] != nil || registrations.supportedBodies.contains(key) || supportedMacroHelpers.contains(key) || (a.headOnlyBodySupported == true && b.headOnlyBodySupported == true) else {
                fallback("head_only_unsupported_body", "Attributes, macros or opaque result types can change callers outside a surviving body: \(b.region.path):\(b.region.startLine)", tests: bundleTests)
                continue
            }
            // A separate execution of this entry does not cover effects from
            // structural changes or unsupported bodies outside its call graph.
            if excludedKeys.contains(key) {
                excludedChanges.append(b)
                continue
            }
            changed.append(b)
        }
        fallbackUnits = []

        func evaluateFileInputs() -> TestFileInputReview.Result {
            let owned = Set(current.targets.flatMap(\.sourceFiles))
            let confirmed = FileChange.confirmedImplementations(base: current.manifestNamedImplementations(in: source.base),
                head: current.manifestNamedImplementations(in: current.sources), changes: changes)
            func onlyContractMappingChange() -> Bool {
                guard var before = source.mappings, var after = originalCurrent.mappings else { return false }
                before.helperFormattingContracts = nil; after.helperFormattingContracts = nil
                before.helperBindingContracts = nil; after.helperBindingContracts = nil
                let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
                return (try? encoder.encode(before)) == (try? encoder.encode(after))
            }
            let analyzed = Set(current.sources.keys.map { key in
                key.firstIndex(of: ":").map { String(key[key.index(after: $0)...]) } ?? key
            })
            let referenceInputs = TestFileInputReview(current: current, source: source, baseRevision: baseRevision,
                buildFailure: buildEvidenceFailure).evaluate(changes: changes)
            for change in changes {
                if change.path == source.mappingPath, onlyContractMappingChange(), oldContracts != newContracts || oldBindings != newBindings {
                    // The affected helpers above are semantic change roots, even if
                    // only the directive changed. Never ignore a mapping dependency edit.
                    continue
                } else if change.previousPath != nil {
                    fallback("head_only_move", "Moved source/file identity lacks old compiler ownership: \(change.previousPath!) → \(change.path)")
                } else if let consumers = referenceInputs.accepted[change.path] {
                    include(consumers, kind: "explicitMapping", reason: "Complete reviewed test-case reference input: " + change.path)
                } else if FileChange.isSwiftImplementation(change.path, confirmed: confirmed), owned.contains(change.path), analyzed.contains(change.path) {
                    if !semanticPaths.contains(change.path) { ignored.insert(change.path) }
                } else if change.path.hasSuffix(".md"), documentation.contains(change.path), !owned.contains(change.path),
                          [current.mappings, source.mappings].allSatisfy({ $0?.ignoredDocumentation?.contains { UIFeatureMappings.matches(change.path, pattern: $0) } == true }) {
                    ignored.insert(change.path)
                } else {
                    let referenceFailure = referenceInputs.decisions.first { $0.path == change.path && $0.status == "unproven" }
                        .map { "; case-only reference contract remains unproven: " + $0.reason } ?? ""
                    fallback("head_only_build_input", "Resource, build setting, mapping, generated input or unowned source requires full coverage without base build evidence: \(change.path)" + referenceFailure)
                }
            }
            if !changes.isEmpty {
                for error in source.diagnostics { fallback("head_only_source_unavailable", error) }
                for error in current.diagnostics + current.sources.values.flatMap(\.diagnostics) + source.base.values.flatMap(\.diagnostics) + (current.dependencies?.diagnostics ?? []) {
                    fallback("head_only_incomplete_graph", error)
                }
                if let buildEvidenceFailure { fallback("head_only_build_evidence", buildEvidenceFailure) }
            }
            return referenceInputs
        }
        let referenceInputs = evaluateFileInputs()

        func evaluateConditions() {
            let sourcePaths = Set((Array(current.sources) + Array(source.base)).map { key, snapshot in
                snapshot.sourceIdentity(storedAs: key)?.path ?? key
            })
            let conditionFailure = current.dependencies == nil || current.unsupportedSourceInputs?.values.contains(where: { !$0.isEmpty }) == true || !source.diagnostics.isEmpty || !source.unownedBaseSources.isEmpty ||
                !current.diagnostics.isEmpty || !(current.dependencies?.diagnostics.isEmpty ?? false) ||
                (Array(current.sources.values) + Array(source.base.values)).contains(where: { !$0.diagnostics.isEmpty })
            var fileInputs: FileInputConditionContext?, fileInputFailure: String?
            if [current.mappings, source.mappings].contains(where: { $0?.features.contains { !($0.when?.filePatterns.isEmpty ?? true) } == true }) {
                do {
                    fileInputs = try FileInputConditionContext.verified(current: current, source: source, baseRevision: baseRevision,
                        changes: changes, buildFailure: buildEvidenceFailure)
                } catch { fileInputFailure = String(describing: error) }
            }
            let conditionContext = HeadOnlySourceConditions(knownPaths: sourcePaths, semanticPaths: semanticPaths,
                failure: conditionFailure ? "Incomplete head compiler or historical Git source evidence" : nil,
                fileInputs: fileInputs, fileInputFailure: fileInputFailure)
            for (revision, mappings) in [("base", source.mappings), ("head", current.mappings)] {
                guard let mappings else { continue }
                do { try mappings.validate() }
                catch { fallback("invalid_ui_mappings", "\(revision): \(error)"); continue }
                for feature in mappings.features {
                    guard let condition = feature.when else { continue }
                    let tests = inventory.filter { test in mappings.selectors(for: feature).contains {
                        UIFeatureMappings.selects(test, selector: $0)
                    } }
                    let result = conditionContext.evaluate(condition)
                    conditionDecisions.append(.init(feature: feature.name, revision: revision, result: result))
                    switch result.status {
                    case .matched:
                        include(tests, kind: "explicitCondition", reason: "\(revision): \(feature.name): \(result.explanation)")
                    case .notMatched: break
                    case .unresolved:
                        // A condition may own non-UI source readers too. Preserve
                        // those declared candidates as well as the UI fallback.
                        fallback("head_only_unsupported_condition", "\(revision): \(feature.name): \(result.explanation)", tests: uiTests.union(tests))
                    }
                }
            }
        }
        evaluateConditions()

        var literalDecision: LiteralInputDecision?
        var mappingIndex: MappingIndex?
        var runtimeDecisions: [RuntimeBoundaryDecision] = []
        func applyCompilerDependencies(_ graph: DependencyGraph) {
            let index = dependencyIndex!
            if let mappings = current.mappings { mappingIndex = MappingIndex(mappings, snapshot: current, graph: graph, index: index) }
            var affected = Set<String>(), isolatedSymbols = Set<String>(), sdkSymbols = Set<String>()
            var production: [SourceUnit] = []
            affected.formUnion(registrations.headDiscovery.roots(in: graph))
            var entrySymbols = Set<String>()
            for unit in changed {
                fallbackUnits = [unit]
                let module = String(unit.key.prefix { $0 != ":" })
                let owners = current.targets.filter { $0.sourceFiles.contains(unit.region.path) }
                guard !owners.isEmpty, owners.allSatisfy({ current.modules[$0.name] == module && ($0.isTest || $0.hasProductionRole) }) else {
                    fallback("head_only_ownership", "No unambiguous head ownership for \(unit.region.path)")
                    continue
                }
                if !(current.unsupportedSourceInputs?[module]?.isEmpty ?? true) || current.unresolvedProductRoles?[module] != nil {
                    fallback("head_only_ownership", "Changed module \(module) has unsupported source inputs or an unresolved product role")
                }
                if unit.swiftTestingRole == "suite" {
                    // The shared discovery roots already represent evaluation of this header.
                    production.append(unit)
                    continue
                }
                guard !unit.hasUnverifiedCompilerLocation(in: registrations.headPhysicalModules) else {
                    fallback("unverified_source_location", "Cannot bind the changed declaration to physical compiler locations in head: \(unit.region.path):\(unit.region.startLine)")
                    continue
                }
                if unit.kind == "storedInitializer", graph.functions.values.contains(where: { node in
                    node.module == module && node.instructionSourceLines == nil &&
                        node.regions.contains { region in owners.contains { $0.sourceFiles.contains(region.path) } }
                }) {
                    fallback("head_only_initializer_locations", "Incomplete captured instruction locations for stored initializer ownership in \(module); recapture the graph")
                    continue
                }
                let overlapping = Set(current.sources.values.flatMap(\.units).filter { $0.isExecutableBody && $0.region.intersects(unit.region) }.map(\.key))
                guard overlapping == [unit.key] else {
                    fallback("head_only_ambiguous_location", "Overlapping declaration locations cannot identify the changed body in \(unit.region.path)")
                    continue
                }
                let ids = Set((index.byFile[unit.region.path] ?? []).filter { id in
                    unit.containsCompilerLocation(of: graph.functions[id]!, physicalModules: registrations.headPhysicalModules)
                })
                if ids.isEmpty { fallback("head_only_unresolved_body", "No compiled function for surviving body \(unit.region.path):\(unit.region.startLine)") }
                affected.formUnion(ids)
                if entryEdits[unit.key] != nil { entrySymbols.formUnion(ids) }
                if isolatedHelpers.contains(unit.key) { isolatedSymbols.formUnion(ids) }
                if isolatedSDKHelpers.contains(unit.key) { sdkSymbols.formUnion(ids) }
                if owners.contains(where: { !$0.isTest }) { production.append(unit) }
            }
            // Positive compiler paths survive every failed isolation gate. A
            // broad fallback is an additional reason, not a replacement for
            // already observed helper/fixture dependencies.
            let omittedKeys = Set(excludedChanges.map(\.key))
            for (key, units) in new where !omittedKeys.contains(key) &&
                (!comparison.equivalent(old[key] ?? [], units) || policyHelpers.contains(key)) {
                for unit in units where unit.isExecutableBody {
                    affected.formUnion((index.byFile[unit.region.path] ?? []).filter { id in
                        unit.containsCompilerLocation(of: graph.functions[id]!, physicalModules: registrations.headPhysicalModules)
                    })
                }
            }
            fallbackUnits = changed + excludedChanges
            let testingReview = SwiftTestingReview(current: current, source: source, graph: graph, index: index,
                baseRevision: baseRevision, buildFailure: buildEvidenceFailure, changed: changed, affected: affected)
            // Close only the changed value's observation boundary. The
            // contract never certifies whole processes or callback lifetimes.
            let literal: LiteralInputReview.Result?
            if current.mappings?.literalInputs != nil, changed.count == 1, !affected.isEmpty,
               diagnostics.isEmpty, excludedChanges.isEmpty, excludedTestEntries.isEmpty, let mappingIndex {
                literal = LiteralInputReview(review: testingReview, mappings: mappingIndex).evaluate()
            } else {
                literal = nil
            }
            literalDecision = literal?.decision
            let valueBounded = literal?.validated == true
            let affectedPaths = index.paths(to: affected)
            let opaque = index.paths(to: Set(graph.functions.values.filter(\.hasOpaqueRuntimeDependency).map(\.id)))
            // Only runtime uncertainty is bounded. Compiled dependency paths,
            // explicit observers, incomplete roots and other fallbacks still win.
            var boundedTargets = isolatedTarget.map { Set(inventory.map(target)).subtracting([$0]) } ?? []
            let changedModules = Set(changed.map { String($0.key.prefix { $0 != ":" }) })
            let hasRuntimeChange = !changed.isEmpty || !excludedChanges.isEmpty || registrations.hasSemanticChanges
            for boundary in hasRuntimeChange && !valueBounded ? current.mappings?.testRuntimeBoundaries ?? [] : [] {
                let failure = boundary.headOnlyValidationFailure(current: current, source: source,
                    baseRevision: baseRevision, buildEvidenceFailure: buildEvidenceFailure)
                let eligible = failure == nil && boundary.modules.isDisjoint(with: changedModules)
                if eligible { boundedTargets.insert(boundary.target) }
                runtimeDecisions.append(.init(target: boundary.target, revision: "head-only", modules: boundary.modules.sorted(),
                    changedModules: changedModules.sorted(), boundedUncertaintyTests: eligible ? inventory.filter {
                        target($0) == boundary.target && (opaque.path(from: graph.tests[$0] ?? []) != nil ||
                            !(Set(graph.testDiagnostics[$0] ?? []).intersection(
                                SwiftTestingDiscoveryRoots.runtimeDiagnostics.union([SwiftTestingDiscoveryRoots.unresolvedEffects]))).isEmpty)
                    }.sorted() : [],
                    rationale: boundary.rationale, status: failure == nil ? (eligible ? "validated" : "affected") : "unproven",
                    failures: failure.map { [$0] } ?? []))
                if let failure {
                    diagnostics.append(.init(code: "head_only_runtime_boundary_unproven", message: failure, tests: []))
                }
            }
            let scopes = testingReview.scopes()
            testingDecisions += scopes.decisions
            include(scopes.observers, kind: "explicitMapping", reason: "Reviewed observer of Swift Testing UI cleanup")
            var uncertainDiscoveryTests = Set<String>()
            for test in inventory.sorted() {
                if let path = affectedPaths.path(from: graph.tests[test] ?? []) {
                    let reason: String
                    if path.last.map(SwiftTestingDiscoveryRoots.isDiscoveryRoot) == true {
                        reason = "Swift Testing discovery inputs changed before test filtering"
                    } else if path.last.map(entrySymbols.contains) == true {
                        reason = "Compiled dependency reaches a test whose entry inputs changed"
                    } else if path.last.map(sdkSymbols.contains) == true {
                        reason = "Head compiler dependencies reach a changed SDK test helper; source/compiler query and caller checks passed; consult helperContractDecisions for any reviewed formatting assumptions"
                    } else if path.last.map(isolatedSymbols.contains) == true {
                        reason = "Head compiler dependencies reach a changed body; private helper isolation passed source/compiler checks; consult helperContractDecisions for any reviewed formatting assumptions"
                    } else if SILGenericDispatch.hasUnresolvedDispatch(on: path, in: graph) {
                        reason = "Possible head compiler dependency through unresolved generic dispatch"
                    } else {
                        reason = "Head compiler dependencies reach a surviving body with an unchanged declaration header"
                    }
                    include([test], kind: "dependency", reason: reason, path: path.map { graph.functions[$0].map { $0.module + "." + $0.name } ?? $0 })
                }
                if !changed.isEmpty || !excludedChanges.isEmpty || registrations.hasSemanticChanges {
                    if !graph.hasCompleteTestRoots(for: test) {
                        fallback("head_only_unresolved_test", "Missing or incomplete compiled head entry for \(test)", tests: [test])
                    }
                    for message in graph.testDiagnostics[test] ?? [] {
                        if valueBounded || boundedTargets.contains(target(test)),
                           SwiftTestingDiscoveryRoots.runtimeDiagnostics.contains(message) || message == SwiftTestingDiscoveryRoots.unresolvedEffects {
                            // Either the reviewed input cannot be observed outside
                            // its verified consumers, or the closed process does
                            // not load the edited module. Keep compiler paths.
                            continue
                        }
                        if message == SwiftTestingDiscoveryRoots.unresolvedEffects { uncertainDiscoveryTests.insert(test) }
                        else if scopes.cleared.contains(test) && SwiftTestingDiscoveryRoots.runtimeDiagnostics.contains(message) { continue }
                        else { fallback("head_only_unresolved_test", message, tests: [test]) }
                    }
                }
            }
            var processes = XCTestDiscoveryCase.historicallyUnverifiedTargets(in: current, base: source.base, touching: paths)
            if !semanticPaths.isDisjoint(with: paths) { processes.formUnion(source.unverifiedScopedProcesses) }
            if !processes.isEmpty {
                let entries = inventory.filter { test in
                    processes.contains(target(test)) && !boundedTargets.contains(target(test)) && graph.tests[test]?.contains(SwiftTestingDiscoveryRoots.sharedDiscoveryID) == true
                }
                fallback("swift_testing_discovery_effects", "The base test process may have loaded registrations outside the verified head inventory.", tests: entries)
            }
            let discovery = testingReview.discovery(uncertain: uncertainDiscoveryTests, unverified: processes)
            testingDecisions += discovery
            uncertainDiscoveryTests.subtract(discovery.flatMap(\.excludedFromFallback))
            if !uncertainDiscoveryTests.isEmpty {
                fallback("swift_testing_discovery_effects", SwiftTestingDiscoveryRoots.unresolvedEffects, tests: uncertainDiscoveryTests)
            }
            let entriesOnly = !changed.isEmpty && changed.allSatisfy { isolatedHelpers.contains($0.key) || XcodeFineSelector.isTestEntry($0, in: current) }
            if !changed.isEmpty && !entriesOnly && !valueBounded {
                var reviewedExclusions = Set<String>()
                if let unit = changed.first, let declaration = unit.ownershipDeclaration,
                   let rule = ownershipRules.first(where: { $0.swiftTestingRuntime == true &&
                       current.modules[$0.target] == String(unit.key.prefix { $0 != ":" }) &&
                       $0.source == unit.region.path && $0.canonicalDeclaration == declaration }) {
                    let decision = testingReview.helper(rule)
                    ownershipDecisions.append(decision)
                    reviewedExclusions = Set(decision.excludedFromFallback)
                    if let conflicts = decision.retainedByRuntime {
                        for (test, reason) in conflicts.sorted(by: { $0.key < $1.key }) {
                            include([test], kind: "explicitMapping", reason: reason)
                        }
                    }
                    if decision.status == "applied", let policy = try? current.mappings?.expanded(rule) {
                        let observers = Set(policy.rule.sharedState.flatMap(\.observers))
                            .union(policy.states.values.flatMap { $0.readers })
                        if let readers = try? HelperOwnershipRule.matching(observers, in: inventory) {
                            include(readers.subtracting(reviewedExclusions), kind: "explicitMapping",
                                    reason: "Reviewed state observer of " + declaration)
                        }
                    }
                }
                let productionKeys = Set(production.map(\.key))
                // App feature contracts do not isolate test helpers or lifecycle
                // code. A mixed production edit must preserve their uncertainty.
                let declaredUI = current.mappings?.runtimeDependencyPolicy == .declared && source.mappings?.runtimeDependencyPolicy == .declared &&
                    changed.allSatisfy { productionKeys.contains($0.key) || isolatedHelpers.contains($0.key) || XcodeFineSelector.isTestEntry($0, in: current) }
                for test in inventory.sorted() {
                    if reviewedExclusions.contains(test) || boundedTargets.contains(target(test)) { continue }
                    if !production.isEmpty, uiTests.contains(test), declaredUI { continue }
                    if let path = opaque.path(from: graph.tests[test] ?? []) {
                        fallback("head_only_runtime_uncertainty", "Opaque head runtime dependency may reach the change; no base compiler evidence validates isolation for \(test)", tests: [test], path: path)
                    }
                }
            }
            if !production.isEmpty && !valueBounded {
                // Head host metadata is truthful. Never label an app-hosted or
                // unresolved test host as hostless using source imports/contracts.
                for group in Dictionary(grouping: inventory.subtracting(uiTests), by: target).sorted(by: { $0.key < $1.key }) {
                    let module = current.modules[group.key]
                    if module == nil || current.runtimeInventory?.hosts[group.key] != Set([module!]) {
                        fallback("head_only_test_host", "App-hosted or unresolved test runtime can execute changed production code outside explicit test roots: \(group.key)", tests: Set(group.value))
                    }
                }
            }
            // Removing an argument can leave only the historical registration input.
            let registrationMatches = current.mappings?.registrationSourceMatches(registrations.semanticPaths, targets: current.targets) ?? [:]
            var featureMatches = UIFeatureMatches(paths: registrationMatches)
            if !production.isEmpty || !featureMatches.paths.isEmpty {
                if let mappings = current.mappings, let mi = mappingIndex {
                    var mappedTests = Set<String>(), covered = Set<String>()
                    for feature in mappings.features {
                        let tests = mi.tests[feature.name] ?? []
                        mappedTests.formUnion(tests)
                        if !(mi.unmatched[feature.name]?.isEmpty ?? true) ||
                            (!(feature.sources ?? []).isEmpty || !(feature.symbols ?? []).isEmpty) && (mi.roots[feature.name]?.isEmpty ?? true) {
                            fallback("head_only_unresolved_mapping", "Unresolved UI tests or source boundary for \(feature.name)", tests: uiTests)
                        }
                    }
                    let productionChanges = production.map { unit in
                        LaunchFeatureSelection.Change(path: unit.region.path, functions: Set((index.byFile[unit.region.path] ?? []).filter { id in
                            graph.functions[id]!.regions.contains { $0.intersects(unit.region) }
                        }).intersection(affected))
                    }
                    // Every unconditional feature queries the same changed symbols
                    // and guarded edges. Keep one reverse traversal live per unit
                    // and preserve the order of evidence for each feature.
                    let unconditional = mappings.features.filter { $0.when == nil }
                    for (unit, change) in zip(production, productionChanges) where !unconditional.isEmpty {
                        let paths = index.paths(to: change.functions, excludingEdges: literal?.guardedEdges ?? [:])
                        for feature in unconditional {
                            let chain = paths.path(from: mi.roots[feature.name] ?? [])
                            let direct = (feature.sources ?? []).contains(where: { UIFeatureMappings.matches(unit.region.path, pattern: $0) })
                            if direct || chain != nil {
                                covered.insert(unit.key)
                                let unresolved = !direct && chain.map { SILGenericDispatch.hasUnresolvedDispatch(on: $0, in: graph) } == true
                                featureMatches.record(feature.name,
                                    path: (chain ?? []).map { graph.functions[$0].map { $0.module + "." + $0.name } ?? $0 } + [unit.region.path], unresolved: unresolved)
                            }
                        }
                    }
                    featureMatches.propagateDependencies(mappings.features)
                    let launchReview = LaunchEnvironmentReview(current: current, source: source, graph: graph,
                        baseRevision: baseRevision, buildFailure: buildEvidenceFailure).evaluate()
                    launchDecisions += launchReview.decisions
                    var matchesByContext: [String: UIFeatureMatches] = [:]
                    var matchesByTest: [String: UIFeatureMatches] = [:]
                    for (test, contexts) in launchReview.contexts where !contexts.isEmpty {
                        let key = contexts.map(\.key).sorted().joined(separator: "\n")
                        if matchesByContext[key] == nil {
                            matchesByContext[key] = LaunchFeatureSelection.matches(mappings: mappings, roots: mi.roots,
                                graph: graph, index: index, changes: productionChanges, registrations: registrationMatches, contexts: contexts)
                        }
                        matchesByTest[test] = matchesByContext[key]
                    }
                    for feature in mappings.features where featureMatches.paths[feature.name] != nil {
                        for test in (mi.tests[feature.name] ?? []).sorted() {
                            let matches = matchesByTest[test] ?? featureMatches
                            guard let path = matches.paths[feature.name] else { continue }
                            let reason = matches.unresolved.contains(feature.name) ? "Possible dependency through unresolved generic dispatch affects UI feature " : "Changed production source or dependency affects UI feature "
                            include([test], kind: "explicitMapping", reason: reason + feature.name, path: [feature.name] + path)
                        }
                        if (mi.tests[feature.name] ?? []).isEmpty { fallback("head_only_unresolved_mapping", "Affected feature \(feature.name) has no tests", tests: uiTests) }
                    }
                    if !production.isEmpty {
                        fallback("head_only_unmapped_ui", "UI tests outside explicit mappings remain selected", tests: uiTests.subtracting(mappedTests))
                        if !production.allSatisfy({ covered.contains($0.key) }) { fallback("head_only_unmapped_production", "Changed production declaration has no UI feature boundary", tests: uiTests) }
                        if mappings.runtimeDependencyPolicy != .declared || source.mappings?.runtimeDependencyPolicy != .declared {
                            fallback("head_only_ui_runtime", "No unchanged declared cross-process UI dependency contract", tests: uiTests)
                        }
                    }
                } else { fallback("head_only_missing_mappings", "Production changes need explicit UI dependency mappings", tests: uiTests) }
            }
        }
        if let graph = current.dependencies {
            applyCompilerDependencies(graph)
        } else if !changes.isEmpty {
            fallback("head_only_incomplete_graph", "Missing head compiler graph")
        }

        func finishReport() -> (report: ImpactReport, hasContracts: Bool) {
            var report = ImpactReport(baseRevision: baseRevision, totalTests: inventory.count, selectedTests: selected.sorted(), explanations: explanations,
                fullRunReasons: fullReasons.sorted(), changedFiles: changes.map(\.path).sorted(), unreferencedChanges: [], limitations: [
                    "Head-only mode has no base compiler graph. Except for verified test bundle isolation, isolated private test helper additions and verified case-only reference contracts, added/deleted/moved declarations, signature, dispatch, state, resource and configuration changes conservatively select all head tests.",
                    "Focused selection supports surviving function bodies with unchanged headers and private test helpers whose nonescaping source callers and compiler bindings prove isolation. Head dependency paths are evidence; absent old edges are never treated as proof for structural changes.",
                    "Tests are assumed independent. Non-UI runtime isolation is not inferred from base source imports; app-hosted and opaque runtime effects retain explicit fallbacks.",
                    "UI feature mappings are explicit dependency contracts, not measured coverage. Validate selections with full runs."])
            report.literalInputDecision = literalDecision
            if literalDecision?.status == "validated" {
                report.limitations.append("Reviewed literal ownership relies on the declared runtime observers for the sealed source inventory. Compiler paths, direct feature ownership and raw file readers remain additive.")
            }
            report.uiConditionDecisions = conditionDecisions.isEmpty ? nil : conditionDecisions
            report.swiftTestingReviewDecisions = testingDecisions.isEmpty ? nil : testingDecisions
            report.launchEnvironmentDecisions = launchDecisions.isEmpty ? nil : launchDecisions
            report.testFileInputDecisions = referenceInputs.decisions.isEmpty ? nil : referenceInputs.decisions
            if !referenceInputs.accepted.isEmpty {
                report.limitations.append("Case-only reference consumers are complete reviewed dependency declarations, not inferred coverage. The full comparison must preserve all code and build inputs; unknown or changed ownership retains the resource fallback.")
            }
            report.helperOwnershipDecisions = ownershipDecisions.isEmpty ? nil : ownershipDecisions
            report.testBundleIsolationDecision = bundle
            report.runtimeBoundaryDecisions = runtimeDecisions.isEmpty ? nil : runtimeDecisions.sorted { $0.target < $1.target }
            report.headOnlyDeclarationChanges = declarationChanges.isEmpty ? nil : declarationChanges
            report.schemaVersion = 2; report.analysisMode = "head-only-git-syntax"
            report.onlyTestingArguments = report.selectedTests.map { "-only-testing:" + $0 }
            report.ignoredChanges = ignored.sorted()
            report.diagnostics = diagnostics.sorted { ($0.code, $0.message) < ($1.code, $1.message) }
            report.explanations.sort { ($0.test, $0.kind, $0.reason) < ($1.test, $1.kind, $1.reason) }
            let mapped = Set(mappingIndex?.tests.values.flatMap { $0 } ?? [])
            report.uiMappingCoverage = .init(mappingFilePresent: mappingFilePresent,
                mappedTests: uiTests.intersection(mapped).sorted(), unmappedTests: uiTests.subtracting(mapped).sorted())
            if let mi = mappingIndex, let mappings = current.mappings {
                report.uiMappingCoverage?.unresolvedBoundaries = mappings.features.filter {
                    (!($0.sources ?? []).isEmpty || !($0.symbols ?? []).isEmpty) && (mi.roots[$0.name]?.isEmpty ?? true)
                }.map(\.name).sorted()
                report.uiMappingCoverage?.unmatchedSelectors = mi.unmatched.flatMap { name, selectors in selectors.map { name + ": " + $0 } }.sorted()
            }
            for i in contractDecisions.indices {
                let discharged = evaluations.flatMap { $0.discharged[contractDecisions[i].contractID] ?? [] }
                if !discharged.isEmpty {
                    contractDecisions[i].status = "discharged"
                    contractDecisions[i].dischargedBoundaries = discharged
                }
            }
            report.helperContractDecisions = contractDecisions.isEmpty ? nil : contractDecisions
            if contractDecisions.contains(where: { $0.status == "discharged" }) {
                report.limitations.append("Exact XCTest failure-formatting boundaries were discharged by reviewed declarations. This trust is separate from compiler-proven isolation and observed coverage; all remaining diagnostics still apply.")
            }
            let usedBindings = evaluations.reduce(into: Set<String>()) { $0.formUnion($1.bindingReview?.used ?? []) }
            for i in bindingDecisions.indices where usedBindings.contains(bindingDecisions[i].id) { bindingDecisions[i].status = "discharged" }
            report.helperBindingDecisions = bindingDecisions.isEmpty ? nil : bindingDecisions
            if !usedBindings.isEmpty {
                report.limitations.append("Scoped source identity boundaries were discharged by reviewed declarations, not compiler-proven isolation. Raw declaration inventories and all independent effect checks remain applicable.")
            }
            let boundaries = evaluations.flatMap(\.encountered)
            report.formattingBoundaries = boundaries.isEmpty ? nil : boundaries
            if applyHelperContracts && (!declarationAudits.isEmpty || diagnostics.contains(where: { $0.code == "head_only_sdk_helper_boundary" }) || !newBindings.isEmpty) {
                let contextStart = AnalysisMeasurement()
                report.helperBindingReviewContext = HelperBindingContracts.context(current: current, source: source, baseRevision: baseRevision, helpers: Set(evaluations.map(\.helper)), digestCache: digestCache)
                measurement(contextStart.event("helperReviewContext", revision: baseRevision))
            }
            if !declarationAudits.isEmpty || !newBindings.isEmpty {
                let inventories = HelperDeclarationInventory.boundaries(current: current.sources, base: source.base, unownedBase: source.unownedBaseSources)
                if !inventories.isEmpty {
                    report.helperDeclarationInventories = inventories
                    report.helperDeclarationAudits = declarationAudits.isEmpty ? nil : declarationAudits
                }
            }
            report.finishFallbackEvidence()
            if !boundaries.isEmpty || !newContracts.isEmpty {
                var helperSymbols: [String: [String]] = [:]
                for key in Set(boundaries.map(\.helper)).union(newContracts.map(\.helper)) {
                    let units = current.sources.values.flatMap(\.units).filter { $0.key == key }
                    helperSymbols[key] = digestCache.helperSymbols(
                        module: String(key.prefix { $0 != ":" }), regions: units.map(\.region))
                }
                report.helperContractReviewContext = .init(baseRevision: baseRevision,
                    baseSources: HelperFormattingContracts.fingerprint(source.base, unowned: source.unownedBaseSources),
                    headSources: HelperFormattingContracts.fingerprint(current.sources),
                    toolchain: current.buildArtifact?.toolchain ?? current.dependencies?.toolchain ?? "",
                    buildContext: HelperFormattingContracts.buildContext(current), helperSymbols: helperSymbols)
            }
            return (report, !newContracts.isEmpty || !newBindings.isEmpty)
        }
        return finishReport()
    }
}
