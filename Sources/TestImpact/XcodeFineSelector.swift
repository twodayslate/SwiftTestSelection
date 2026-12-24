// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

public enum XcodeFineSelector {
    public static func select(current: XcodeTestGraph, previous: XcodeTestGraph?, changes: [FileChange], baseRevision: String, additionalFallbacks: [String] = []) -> ImpactReport {
        SelectionStack.run {
            selectOnCurrentStack(current: current, previous: previous, changes: changes,
                baseRevision: baseRevision, additionalFallbacks: additionalFallbacks)
        }
    }

    private static func selectOnCurrentStack(current: XcodeTestGraph, previous: XcodeTestGraph?, changes: [FileChange], baseRevision: String, additionalFallbacks: [String]) -> ImpactReport {
        let mappingFilePresent = current.mappings != nil
        let headInline = InlineUIMappings.resolve(current)
        let baseInline = previous.map(InlineUIMappings.resolve)
        var current = headInline.applying(to: current)
        var previous = previous.map { baseInline!.applying(to: $0) }
        if previous != nil {
            IndexedActorLocations.compare(base: &previous!.sources, head: &current.sources, paths: Set(changes.flatMap(\.paths)))
        }
        let inventory = Set(current.tests)
        let uiTargets = Set(current.targets.filter(\.isUITest).map(\.name))
        let uiTests = inventory.filter { uiTargets.contains(target(of: $0)) }
        var selected = Set<String>()
        var explanations: [TestExplanation] = []
        var diagnostics: [SelectionDiagnostic] = []
        var fullReasons: [String] = []
        var ignored = Set<String>()
        var headMappingIndex: MappingIndex?
        var boundaryDecisions: [RuntimeBoundaryDecision] = []
        func include(_ tests: Set<String>, kind: String, reason: String, revision: String, path: [String] = []) {
            for test in tests.intersection(inventory).sorted() {
                selected.insert(test)
                explanations.append(TestExplanation(test: test, reason: reason, revision: revision, path: path, kind: kind))
            }
        }
        func fallback(_ code: String, _ message: String, tests: Set<String> = inventory) {
            let affected = tests.intersection(inventory)
            diagnostics.append(SelectionDiagnostic(code: code, message: message, tests: affected.sorted()))
            include(affected, kind: "fallback", reason: message, revision: "base/head")
            if affected == inventory { fullReasons.append(message) }
        }
        for resolution in [headInline, baseInline].compactMap({ $0 }) {
            for diagnostic in resolution.diagnostics {
                fallback(diagnostic.code, diagnostic.message, tests: Set(diagnostic.tests))
            }
        }
        let oldHelperContracts = HelperFormattingContracts.declarations(previous?.sources ?? [:], previous?.mappings)
        let newHelperContracts = HelperFormattingContracts.declarations(current.sources, current.mappings)
        if oldHelperContracts != newHelperContracts {
            fallback("helper_contract_policy_changed", "Helper formatting declaration changed; this declaration is supported only by head-only helper analysis.")
        }
        for error in (Array(current.sources.values) + Array(previous?.sources.values ?? [:].values)).flatMap({ $0.helperContracts?.diagnostics ?? [] }) {
            fallback("helper_contract_invalid", error)
        }
        var policyPaths = HelperFormattingContracts.changedPolicyPaths(base: previous?.sources ?? [:], head: current.sources)
        if let baseInline {
            for test in Set(headInline.policies.keys).union(baseInline.policies.keys) where headInline.policies[test] != baseInline.policies[test] {
                include([test], kind: "inlineMappingChanged", reason: "Inline UI dependency policy changed", revision: "base/head",
                        path: (headInline.features + baseInline.features).filter { $0.tests?.contains(test) == true }.map(\.name).sorted())
            }
            let before = InlineUIMappings.policyPaths(previous!.sources), after = InlineUIMappings.policyPaths(current.sources)
            policyPaths.formUnion(Set(before.keys).union(after.keys).filter { before[$0] != after[$0] })
        }
        for (snapshot, resolution) in [(Optional(current), Optional(headInline)), (previous, baseInline)] {
            guard let snapshot, let resolution, !resolution.features.isEmpty, let graph = snapshot.dependencies else { continue }
            let mappingIndex = MappingIndex(UIFeatureMappings(features: resolution.features), snapshot: snapshot, graph: graph, index: DependencyIndex(graph))
            // Conditions resolve across both revisions below, including removed
            // and moved operands. Per-side boundary validation would override a
            // valid false condition with a spurious conservative selection.
            for feature in resolution.features where feature.when == nil {
                for entry in mappingIndex.unresolvedEntries[feature.name] ?? [] {
                    fallback("unresolved_mapping_boundary", "\(feature.name): no compiled boundary matches \(entry)", tests: Set(feature.tests ?? []))
                }
            }
        }
        // Both revisions must opt into treating source locations as diagnostics.
        // Explicit macro/directive syntax remains executable under either policy.
        let locationPolicy = UIFeatureMappings.SourceLocationPolicy.agreed(head: current.mappings, base: previous?.mappings)
        let touchedPaths = Set(changes.flatMap(\.paths))
        let macroPaths = AttachedMacroInputs.changedPaths(base: previous?.sources ?? [:], head: current.sources, touching: touchedPaths)
        if !macroPaths.isEmpty { fallback("attached_macro_inputs", AttachedMacroInputs.reason(macroPaths)) }
        let builders = ResultBuilderLocations(policy: locationPolicy, sources: [current.sources, previous?.sources ?? [:]],
            modules: Set(current.modules.values).intersection(previous.map { Set($0.modules.values) } ?? []),
            incompleteInputs: current.hasUninspectedBuilderInputs || previous?.hasUninspectedBuilderInputs == true, touching: touchedPaths)
        // The module, path and source bytes completely determine source positions.
        // On identical inputs a parser upgrade can change the encoding of those
        // positions, but cannot change the values observed by the running code.
        let identicalSourceFiles = previous.map { SwiftSourceSnapshot.identicalPositionInputs($0.sources, current.sources) } ?? []
        let oldUnits = Dictionary(grouping: previous?.sources.values.flatMap(\.comparisonUnits) ?? [], by: \.key)
        let newUnits = Dictionary(grouping: current.sources.values.flatMap(\.comparisonUnits), by: \.key)
        let sourceUnits: [SourceUnit] = oldUnits.values.flatMap { $0 } + newUnits.values.flatMap { $0 }
        let missingCallerMetadata = sourceUnits.contains { unit in
            unit.locationDefaultKinds == nil || unit.callerLocations == nil ||
                unit.locationDefaultNames == nil || unit.invocationNames == nil
        }
        if locationPolicy != .diagnostic, missingCallerMetadata,
           changes.contains(where: { $0.path.hasSuffix(".swift") || $0.previousPath?.hasSuffix(".swift") == true }) {
            fallback("incomplete_caller_locations", "Saved source snapshots lack caller-location metadata. Regenerate both graphs before using semantic or diagnosticLineColumn location selection.")
        }
        let oldUnitsByFile = Dictionary(grouping: oldUnits.values.flatMap { $0 }, by: { $0.region.path })
        let newUnitsByFile = Dictionary(grouping: newUnits.values.flatMap { $0 }, by: { $0.region.path })
        var oldChanged: [SourceUnit] = []
        var newChanged: [SourceUnit] = []
        // A bare #line/#file default is evaluated in its caller. Source syntax
        // and dependency edges can both stay identical while that value changes.
        // Match source invocations as well as compiler edges: transparent helpers
        // and enum constructors can lose their call edges even under -Onone.
        let legacyCallerLocationPaths = locationPolicy == .diagnostic ? [] :
            SwiftSourceSnapshot.legacyCallerLocationPaths(in: current.sources, touching: touchedPaths)
                .union(SwiftSourceSnapshot.legacyCallerLocationPaths(in: previous?.sources ?? [:], touching: touchedPaths))
        if !builders.incompletePaths.isEmpty {
            fallback("incomplete_caller_locations", "Saved snapshots lack result-builder locations for " + builders.incompletePaths.sorted().joined(separator: ", ") + ". Regenerate both graphs.")
        }
        if !legacyCallerLocationPaths.isEmpty {
            fallback("incomplete_caller_locations", "Saved snapshots lack invocation locations for " + legacyCallerLocationPaths.sorted().joined(separator: ", ") + ". Regenerate both graphs.")
        }
        let headEffects = SwiftTestingSourceEffects(current, touching: touchedPaths)
        let baseEffects = previous.map { SwiftTestingSourceEffects($0, touching: touchedPaths) }
        let callerKinds = locationPolicy == .diagnostic ? [:] : callerLocationKinds(current, units: newUnits.values.flatMap { $0 }, effects: headEffects)
            .merging(previous.map { callerLocationKinds($0, units: oldUnits.values.flatMap { $0 }, effects: baseEffects!) } ?? [:], uniquingKeysWith: { $0.union($1) })
        func comparisonFingerprint(_ unit: SourceUnit) -> String {
            let syntax = unit.comparisonFingerprint(locationPolicy)
            if identicalSourceFiles.contains(unit.qualifiedSourcePath) { return syntax }
            let fingerprint = syntax + unit.builderFingerprint(builders.kinds[unit])
            var kinds = callerKinds[.init(unit)] ?? []
            if locationPolicy == .diagnosticLineColumn { kinds.subtract(["line", "column"]) }
            guard !kinds.isEmpty else { return fingerprint }
            return fingerprint + "@caller[" + kinds.sorted().map { kind in
                let value = unit.callerLocations.map { $0[kind] ?? "" }
                return kind + ":" + (value ?? "unknown:" + unit.region.path + ":" + String(unit.region.startLine))
            }.joined(separator: "|") + "]"
        }
        let legacyConditionalPaths = SwiftSourceSnapshot.legacyConditionalPaths(in: current.sources, touching: touchedPaths)
            .union(SwiftSourceSnapshot.legacyConditionalPaths(in: previous?.sources ?? [:], touching: touchedPaths))
        if !legacyConditionalPaths.isEmpty {
            fallback("incomplete_conditional_metadata", "Saved snapshots lack conditional branch membership for " + legacyConditionalPaths.sorted().joined(separator: ", ") + ". Regenerate both graphs.")
        }
        struct Alternative: Hashable {
            let path: String
            let branch: String?
        }
        var movedPaths: [String: String] = [:]
        var renameOrigins: [String: String] = [:]
        for change in changes {
            guard let before = change.previousPath else { continue }
            if change.isPureMove {
                movedPaths[before] = change.path
            } else if newUnitsByFile[before] == nil && oldUnitsByFile[change.path] == nil {
                renameOrigins[before] = before
                renameOrigins[change.path] = before
            }
        }
        // An archive comparison may have no Git rename record, or the move may
        // include trivia edits. Pair only whole files with the same declarations,
        // module ownership, and source order. Caller locations still compare below.
        var displacedPaths = touchedPaths.filter { path in
            (oldUnitsByFile[path] == nil) != (newUnitsByFile[path] == nil)
        }
        for (key, old) in oldUnits where old.count == 1 {
            guard let new = newUnits[key], new.count == 1 else { continue }
            let before = old[0].region.path, after = new[0].region.path
            if before != after && movedPaths[before] != after {
                displacedPaths.insert(before)
                displacedPaths.insert(after)
            }
        }
        if let previous, !displacedPaths.isEmpty {
            let removed = filesBySyntax(previous.sources, paths: displacedPaths.subtracting(movedPaths.keys), renameOrigins: renameOrigins)
            let added = filesBySyntax(current.sources, paths: displacedPaths.subtracting(movedPaths.values), renameOrigins: renameOrigins)
            for (syntax, before) in removed where before.count == 1 {
                if let after = added[syntax], after.count == 1 { movedPaths[before[0]] = after[0] }
            }
        }
        let registrations = SwiftTestingRegistrationComparison(before: oldUnits, after: newUnits,
            baseSources: previous?.sources ?? [:], base: previous, head: current, moves: movedPaths,
            touching: touchedPaths, policy: locationPolicy)
        include(registrations.suiteTests, kind: "dependency", reason: "Swift Testing suite metadata changed", revision: "base/head")
        if !registrations.uncertainSuiteTests.isEmpty {
            fallback("unresolved_suite_membership", "Swift Testing suite metadata changed and the test’s nominal suite owner is unverified", tests: registrations.uncertainSuiteTests)
        }
        for (headKey, baseKey) in registrations.entryEdits where headKey == baseKey {
            oldChanged += oldUnits[baseKey] ?? []
            newChanged += newUnits[headKey] ?? []
        }
        let scopedOldSuites = Set(registrations.suiteArgumentEdits.values)
        for key in Set(oldUnits.keys).union(newUnits.keys) {
            let old = scopedOldSuites.contains(key) ? [] : (oldUnits[key] ?? [])
            let new = registrations.suiteArgumentEdits[key] == nil ? (newUnits[key] ?? []) : []
            if old.count > 1 || new.count > 1 {
                let before = Dictionary(grouping: old) { Alternative(path: movedPaths[$0.region.path] ?? $0.region.path, branch: $0.conditionalBranch) }
                let after = Dictionary(grouping: new) { Alternative(path: $0.region.path, branch: $0.conditionalBranch) }
                for alternative in Set(before.keys).union(after.keys) {
                    let lhs = before[alternative] ?? [], rhs = after[alternative] ?? []
                    if lhs.map(comparisonFingerprint).sorted() != rhs.map(comparisonFingerprint).sorted() {
                        oldChanged += lhs
                        newChanged += rhs
                    }
                }
            } else if old.first.map({ movedPaths[$0.region.path] ?? $0.region.path }) != new.first?.region.path ||
                        old.first.map(comparisonFingerprint) != new.first.map(comparisonFingerprint) {
                oldChanged += old; newChanged += new
            }
        }
        // Only compare definitions owned by the source module. Imported SIL can
        // be emitted by several compiler invocations, with different attribution
        // and serialized implementation details in each copy.
        if let previous, let before = previous.dependencies, let after = current.dependencies {
            func edgeGroups(_ snapshot: XcodeTestGraph, _ graph: DependencyGraph) -> [String: [FunctionNode]] {
                var ownership: [String: Set<String>] = [:]
                for target in snapshot.targets {
                    if let module = snapshot.modules[target.name] {
                        ownership[module, default: []].formUnion(target.sourceFiles)
                    }
                }
                return Dictionary(grouping: graph.functions.values.filter { node in
                    node.regions.contains { ownership[node.module]?.contains($0.path) == true }
                }, by: { $0.module + "." + $0.name })
            }
            let oldEdges = edgeGroups(previous, before), newEdges = edgeGroups(current, after)
            // Mangled IDs preserve overload identity and are independent of the
            // importing module. Only pair renamed IDs by semantic name when both
            // sides have one owned definition (e.g. a private function file move).
            let sharedIDs = Set(before.functions.keys).intersection(after.functions.keys)
            var movedIDs: [String: String] = [:]
            for key in Set(oldEdges.keys).intersection(newEdges.keys) {
                if let old = oldEdges[key], let new = newEdges[key], old.count == 1, new.count == 1,
                   !sharedIDs.contains(old[0].id), !sharedIDs.contains(new[0].id) {
                    movedIDs[old[0].id] = key; movedIDs[new[0].id] = key
                }
            }
            func signatures(_ nodes: [FunctionNode]) -> [String] {
                nodes.map { node in node.dependencies.map { id in
                    movedIDs[id].map { "definition:" + $0 } ?? "symbol:" + id
                }.sorted().joined(separator: "\n") }.sorted()
            }
            for key in Set(oldEdges.keys).intersection(newEdges.keys) {
                if signatures(oldEdges[key]!) != signatures(newEdges[key]!) {
                    for (nodes, units, isOld) in [(oldEdges[key]!, oldUnitsByFile, true), (newEdges[key]!, newUnitsByFile, false)] {
                        let candidates = Set(nodes.flatMap(\.regions).map(\.path)).flatMap { units[$0] ?? [] }
                        let physicalModules = isOld ? registrations.basePhysicalModules : registrations.headPhysicalModules
                        guard nodes.allSatisfy({ physicalModules.contains($0.module) }) else {
                            fallback("unverified_source_location", "Cannot bind changed compiler dependencies for " + key + " to physical source locations in " + (isOld ? "base" : "head"))
                            continue
                        }
                        let enclosing = candidates.filter { unit in
                            unit.kind == "function" && nodes.contains { unit.containsCompilerLocation(of: $0, physicalModules: physicalModules) }
                        }
                        if isOld { oldChanged += enclosing } else { newChanged += enclosing }
                    }
                }
            }
        }
        // Edge and source comparisons can reach the same declaration. Keep distinct
        // conditional alternatives in the same file so active SIL regions survive.
        func distinctDeclarations(_ units: [SourceUnit]) -> [SourceUnit] {
            var regions: [String: Set<SourceRegion>] = [:]
            return units.filter { regions[$0.key, default: []].insert($0.region).inserted }
        }
        oldChanged = distinctDeclarations(oldChanged)
        newChanged = distinctDeclarations(newChanged)
        let hasConditions = [current.mappings, previous?.mappings].contains {
            $0?.features.contains { $0.when != nil } == true
        }
        var comparisonContext = UIConditionContext(sides: [], unavailableReason: nil)
        if hasConditions {
            // Registration metadata can change even when ordinary source fingerprints match.
            if let previous {
                comparisonContext.sides.append(.init(revision: "base", snapshot: previous, changed: oldChanged,
                    additionalChangedPaths: registrations.baseChangedPaths, incompleteRegistrations: registrations.baseDiscovery.incomplete))
            }
            comparisonContext.sides.append(.init(revision: "head", snapshot: current, changed: newChanged,
                additionalChangedPaths: registrations.headChangedPaths, incompleteRegistrations: registrations.headDiscovery.incomplete))
        }
        if previous == nil { comparisonContext.unavailableReason = "Base compiler evidence unavailable" }
        if missingCallerMetadata && locationPolicy != .diagnostic {
            comparisonContext.unavailableReason = "Saved snapshots lack caller-location metadata"
        }
        var conditionDecisions: [UIConditionDecision] = []
        var conditionSourceCoverage: [String: Set<String>] = [:]
        for (revision, snapshot) in [("base", previous), ("head", Optional(current))] {
            guard let snapshot, let mappings = snapshot.mappings else { continue }
            do { try mappings.validate() }
            catch { fallback("invalid_ui_mappings", "\(revision): \(error)", tests: uiTests) }
            for feature in mappings.features {
                guard let condition = feature.when else { continue }
                let sourcePatterns = condition.sourcePatterns
                conditionSourceCoverage[revision + ":" + feature.name] = Set((oldChanged + newChanged).filter { unit in
                    sourcePatterns.contains { UIFeatureMappings.matches(unit.region.path, pattern: $0) }
                }.map(\.key))
                let result = comparisonContext.evaluate(condition)
                conditionDecisions.append(.init(feature: feature.name, revision: revision, result: result))
                // Resolve against the policy's own revision before excluding
                // deleted tests. A removed suite is not an unresolved selector.
                let revisionTests = Set(snapshot.tests.filter { test in mappings.selectors(for: feature).contains { UIFeatureMappings.selects(test, selector: $0) } })
                let tests = revisionTests.intersection(inventory)
                for selector in mappings.selectors(for: feature) where !snapshot.tests.contains(where: { UIFeatureMappings.selects($0, selector: selector) }) {
                    fallback("unresolved_mapping_selector", "\(revision): feature \(feature.name) has no discovered tests for \(selector)", tests: uiTests)
                }
                if result.status == .unresolved {
                    fallback("unresolved_mapping_condition", "\(revision): \(feature.name): \(result.explanation)", tests: revisionTests.isEmpty ? uiTests : tests)
                } else if result.status == .matched {
                    include(tests, kind: "explicitCondition", reason: "\(feature.name): \(result.explanation)", revision: revision)
                    if revisionTests.isEmpty { fallback("unresolved_feature_tests", "\(revision): affected feature \(feature.name) has no test mappings.", tests: uiTests) }
                }
            }
        }
        let knownPaths = Set((current.targets + (previous?.targets ?? [])).flatMap(\.sourceFiles))
        let confirmed = FileChange.confirmedImplementations(base: previous.map { $0.manifestNamedImplementations(in: $0.sources) } ?? [],
            head: current.manifestNamedImplementations(in: current.sources), changes: changes)
        let generatedBoundaries = Array(current.generatedSourceBoundaries?.values ?? [:].values).flatMap { $0 } +
            Array(previous?.generatedSourceBoundaries?.values ?? [:].values).flatMap { $0 }
        func ignoredDocumentation(_ path: String) -> Bool {
            path.hasSuffix(".md") && !knownPaths.contains(path) &&
                [current.mappings, previous?.mappings].allSatisfy { mappings in
                    mappings?.ignoredDocumentation?.contains { UIFeatureMappings.matches(path, pattern: $0) } == true
                } && generatedBoundaries.allSatisfy { boundary in
                    guard boundary.documentationEvidenceVersion == 3,
                          let files = boundary.repositoryInputFiles, let documentation = boundary.documentationInputs else { return false }
                    return files[path] == nil || documentation.contains(path)
                }
        }
        // Git comparison proves these edits only substitute PBXFileReference
        // paths for byte-identical moves. Apply the same exemption to the
        // repository fingerprint; generator settings/content still compare.
        let projectReferenceMoves = Set(changes.filter {
            $0.isPureMove && $0.previousPath == nil && $0.path.hasSuffix(".pbxproj")
        }.map(\.path))
        func comparable(_ boundaries: [GeneratedSourceBoundary]?, ignoring paths: Set<String>) -> [GeneratedSourceBoundary]? {
            boundaries?.map { boundary in
                var result = boundary
                // Explanations are not semantic generator inputs.
                result.documentationBlockers = nil
                // Location provenance can be absent in an older capture of the same bytes.
                result.hasPhysicalLocations = nil
                if let files = boundary.repositoryInputFiles, let documentation = boundary.documentationInputs,
                   (try? XcodeGraphCache.key(files)) == boundary.repositoryInputs {
                    let filtered = files.filter { !paths.contains($0.key) }
                    result.repositoryInputFiles = filtered
                    result.repositoryInputs = (try? XcodeGraphCache.key(filtered)) ?? boundary.repositoryInputs
                    result.documentationInputs = documentation.filter { !paths.contains($0) }
                }
                return result
            }.sorted { $0.logicalPath < $1.logicalPath }
        }
        // Unchanged validated generated inputs are an equivalence boundary.
        // Changed/one-sided evidence never disappears merely because Git has no
        // path for DerivedSources. Unsupported inputs retain their existing gate.
        let generatedModules = Set(current.generatedSourceBoundaries?.keys ?? [:].keys)
            .union(previous?.generatedSourceBoundaries?.keys ?? [:].keys)
        for module in generatedModules.sorted() {
            let old = previous?.generatedSourceBoundaries?[module], new = current.generatedSourceBoundaries?[module]
            if old == new { continue }
            // Every existing file must be proven outside build inputs on both
            // sides. Added/deleted docs need evidence only on the side they exist.
            let boundaries = (old ?? []) + (new ?? [])
            let candidates = Set(boundaries.flatMap { $0.documentationInputs ?? [] }).filter(ignoredDocumentation)
            var excluded = Set(candidates.filter { path in
                boundaries.allSatisfy { boundary in
                    guard let files = boundary.repositoryInputFiles, let documentation = boundary.documentationInputs else { return false }
                    return files[path] == nil || documentation.contains(path)
                }
            })
            excluded.formUnion(confirmed)
            excluded.formUnion(projectReferenceMoves.filter { path in
                boundaries.allSatisfy { $0.repositoryInputFiles?[path] != nil }
            })
            if comparable(old, ignoring: excluded) != comparable(new, ignoring: excluded) {
                fallback("generated_input_changed", "Generated source content, generator settings or resource/build inputs changed or lack matching evidence for \(module).")
            }
        }
        let semanticPaths = macroPaths.union(legacyConditionalPaths).union(legacyCallerLocationPaths).union(builders.incompletePaths).union(registrations.semanticPaths)
            .union((oldChanged + newChanged).map { $0.region.path })
        let analyzedPaths = Set((Array(current.sources.keys) + Array(previous?.sources.keys ?? [:].keys)).compactMap { key in
            key.firstIndex(of: ":").map { String(key[key.index(after: $0)...]) }
        }).union(oldUnits.values.flatMap { $0 }.map { $0.region.path })
            .union(newUnits.values.flatMap { $0 }.map { $0.region.path })
        for change in changes {
            let paths = change.paths
            let analyzedImplementation = paths.allSatisfy {
                FileChange.isSwiftImplementation($0, confirmed: confirmed) && knownPaths.contains($0) && analyzedPaths.contains($0)
            }
            if paths.allSatisfy(ignoredDocumentation) {
                ignored.insert(change.path)
            } else if analyzedImplementation,
                      semanticPaths.isDisjoint(with: paths), !policyPaths.contains(change.path) {
                ignored.insert(change.path)
            } else if projectReferenceMoves.contains(change.path) {
                ignored.insert(change.path)
            } else if !analyzedImplementation {
                let blockers = Set(paths.flatMap { path in
                    generatedBoundaries.flatMap { $0.documentationBlockers?[path] ?? [] }
                }).sorted()
                if !blockers.isEmpty {
                    diagnostics.append(SelectionDiagnostic(code: "documentation_exclusion_blocked",
                        message: "Cannot exclude \(change.path) from build inputs: " + blockers.joined(separator: "; "), tests: inventory.sorted()))
                }
                fallback("unclassified_change", "Change lacks a supported semantic source boundary: \(change.path)")
            }
        }
        let hasSemanticChanges = registrations.hasSemanticChanges || !oldChanged.isEmpty || !newChanged.isEmpty
        // A proven test-entry change is invoked by the test runner, not by
        // unrelated tests' opaque SDK calls. Keep explicit callers in the graph,
        // but do not let uncertainty elsewhere expand this into a suite run.
        // Both revisions must prove every change is an entry, so mixed edits,
        // helpers, lifecycle hooks and unresolved/ambiguous boundaries retain
        // the conservative policy.
        let testEntriesOnly = hasSemanticChanges && previous?.dependencies != nil &&
            oldChanged.allSatisfy { isTestEntry($0, in: previous!) } &&
            newChanged.allSatisfy { isTestEntry($0, in: current) }
        // UI automation runs in another process. With an explicit, complete
        // runtime dependency contract, app impact comes from mapped boundaries
        // and dependsOn, not opaque calls in every UI runner's launch path.
        // Test helpers/lifecycle changes still require the conservative policy.
        let changedModuleNames = Set((oldChanged + newChanged).map { String($0.key.prefix { $0 != ":" }) })
        let compatibleRoles = changedModuleNames.allSatisfy { module in
            let before = previous?.targets.filter { previous?.modules[$0.name] == module } ?? []
            let after = current.targets.filter { current.modules[$0.name] == module }
            guard (before + after).contains(where: { $0.productType == XcodeSourceOwnership.productType }) else { return true }
            return before.count == 1 && after.count == 1 && before[0].recoveredRole != nil &&
                before[0].recoveredRole == after[0].recoveredRole &&
                previous?.runtimeInventory?.imports[module] != nil && current.runtimeInventory?.imports[module] != nil
        }
        let declaredUIRuntime = compatibleRoles && current.mappings?.runtimeDependencyPolicy == .declared &&
            previous?.mappings?.runtimeDependencyPolicy == .declared && previous?.dependencies != nil &&
            oldChanged.allSatisfy { isProductionOrTestEntry($0, in: previous!) } &&
            newChanged.allSatisfy { isProductionOrTestEntry($0, in: current) }
        if hasSemanticChanges || !changes.isEmpty {
            for message in additionalFallbacks { fallback("base_unavailable", message) }
            if previous?.dependencies == nil { fallback("base_unavailable", "Base compiler graph is unavailable.") }
            // Conditions can enter this selector without a head compiler graph.
            // Their UI-only fallback cannot account for missing unit-test edges.
            if current.dependencies == nil { fallback("head_unavailable", "Head compiler graph is unavailable.") }
            for graph in [current, previous].compactMap({ $0 }) {
                for message in graph.diagnostics + (graph.dependencies?.diagnostics ?? []) + graph.sources.values.flatMap(\.diagnostics) {
                    fallback("incomplete_graph", message)
                }
            }
        }
        for (revision, optionalGraph, units) in [("base", previous, oldChanged), ("head", Optional(current), newChanged)] {
            guard let snapshot = optionalGraph, let graph = snapshot.dependencies else { continue }
            let changedModules = Set(units.map { String($0.key.prefix { $0 != ":" }) })
            for module in changedModules.sorted() {
                if let message = snapshot.unresolvedProductRoles?[module] {
                    diagnostics.append(SelectionDiagnostic(code: "unresolved_product_role", message: "\(revision) \(module): \(message); runtime isolation cannot narrow this module", tests: []))
                }
                if let inputs = snapshot.unsupportedSourceInputs?[module], !inputs.isEmpty {
                    fallback("unsupported_source_ownership", "Changed module \(module) also compiles inputs without a repository semantic boundary: " + inputs.joined(separator: ", "))
                }
            }
            let discoveryChange = revision == "base" ? registrations.baseDiscovery : registrations.headDiscovery
            if let uncertainty = discoveryChange.uncertainty(in: snapshot) {
                fallback("incomplete_testing_registration", uncertainty.message, tests: uncertainty.tests)
            }
            let index = DependencyIndex(graph)
            var affected = Set<String>()
            let discovery = SwiftTestingDiscoveryRoots.sharedDiscoveryID
            affected.formUnion(discoveryChange.roots(in: graph))
            let unusedInline = revision == "head" ? headEffects.unusedInline : baseEffects?.unusedInline ?? []
            let hasInlineChange = units.contains { $0.hasInlineBody == true && !unusedInline.contains(.init($0)) }
            var inlineDiscoveryConsumers = Set<String>()
            if hasInlineChange, graph.functions[discovery] != nil {
                inlineDiscoveryConsumers = Set(snapshot.tests.filter { test in
                    let roots = graph.tests[test] ?? []
                    return roots.isEmpty || roots.contains(discovery) ||
                        graph.testDiagnostics[test]?.contains(SwiftTestingDiscoveryRoots.missingEvidence) == true
                })
                fallback("swift_testing_inline_origin", "Compiler inlining can erase the origin of a changed body used during Swift Testing discovery", tests: inlineDiscoveryConsumers)
            }
            var productionUnits: [SourceUnit] = []
            var productionAffected = Set<String>()
            var enumModules = Set<String>()
            var unverifiedLocations = Set<String>()
            var unverifiedCopies = Set<String>()
            var unverifiedProductionCopies = Set<String>()
            let physicalModules = revision == "base" ? registrations.basePhysicalModules : registrations.headPhysicalModules
            for unit in units {
                if (unit.isExecutableBody || unit.scope.isEmpty), unit.hasUnverifiedCompilerLocation(in: physicalModules) {
                    unverifiedLocations.insert("\(unit.region.path):\(unit.region.startLine)")
                    continue
                }
                let owners = snapshot.targets.filter { $0.sourceFiles.contains(unit.region.path) }
                let production = owners.isEmpty || owners.contains { !$0.isTest }
                if unit.kind == "storedInitializer", graph.functions.values.contains(where: { node in
                    node.module == String(unit.key.prefix { $0 != ":" }) && node.instructionSourceLines == nil &&
                        node.regions.contains { region in owners.contains { $0.sourceFiles.contains(region.path) } }
                }) {
                    fallback("initializer_locations", "Incomplete captured instruction locations for stored initializer ownership; recapture the graph", tests: inventory)
                    continue
                }
                let candidates = !unit.isExecutableBody && !unit.scope.isEmpty
                    ? owners.reduce(into: Set<String>()) { $0.formUnion(index.byModule[snapshot.modules[$1.name] ?? ""] ?? []) }
                    : index.byFile[unit.region.path] ?? []
                let nodes = candidates.compactMap { graph.functions[$0] }.filter { node in
                    guard !node.regions.isEmpty else { return false }
                    if unit.kind == "storedInitializer" {
                        return unit.containsCompilerLocation(of: node, physicalModules: physicalModules)
                    }
                    if !unit.isExecutableBody, !unit.scope.isEmpty {
                        return node.name.contains(unit.scope + ".") && owners.contains { snapshot.modules[$0.name] == node.module }
                    }
                    // Imported and inlined bodies can carry this source location
                    // in another module. Verify the emitting module as well.
                    guard node.regions.contains(where: { region in
                        guard region.path == unit.region.path else { return false }
                        return !unit.isExecutableBody || (region.startLine >= unit.region.startLine && region.startLine <= unit.region.endLine)
                    }) else { return false }
                    guard physicalModules.contains(node.module) else {
                        unverifiedCopies.insert(node.id)
                        if production { unverifiedProductionCopies.insert(node.id) }
                        return false
                    }
                    return true
                }
                let ids = Set(nodes.map(\.id))
                affected.formUnion(ids)
                if production { productionUnits.append(unit); productionAffected.formUnion(ids) }
                if production && unit.scope.isEmpty && !unit.isExecutableBody {
                    fallback("file_level_change", "Changed production initialization, configuration or file-level declaration: \(unit.region.path)")
                }
                if !unit.isExecutableBody, !production {
                    // Type layout, stored state, imports and lifecycle declarations
                    // can affect implicit execution outside the explicit call graph.
                    var tests = Set<String>()
                    for test in snapshot.tests where owners.contains(where: { $0.name == target(of: test) }) {
                        let roots = graph.tests[test] ?? []
                        if unit.scope.isEmpty || roots.contains(where: { graph.functions[$0]?.name.contains(unit.scope + ".") == true }) {
                            tests.insert(test)
                        }
                    }
                    include(tests, kind: "dependency", reason: "Changed class state, inheritance, or file-level declaration", revision: revision, path: [unit.region.path, unit.scope])
                }
                if unit.kind == "type" && unit.fingerprint.hasPrefix("enumDecl[") {
                    // Synthesized witnesses and inlined case construction can consume
                    // layout without a member reference, even when other members bind.
                    enumModules.insert(String(unit.key.prefix { $0 != ":" }))
                } else if ids.isEmpty {
                    let tests = Set(snapshot.tests.filter { test in owners.contains { $0.name == target(of: test) } })
                    fallback("unresolved_declaration", "Cannot associate changed declaration with compiled functions: \(unit.region.path):\(unit.region.startLine)", tests: production ? inventory : tests)
                }
            }
            let affectedPaths = index.paths(to: affected)
            let uncertainCopies = unverifiedCopies.isEmpty ? nil : index.paths(to: unverifiedCopies)
            var uncertainDiscoveryTests = Set<String>()
            for test in snapshot.tests where inventory.contains(test) {
                if hasSemanticChanges {
                    for diagnostic in graph.testDiagnostics[test] ?? [] {
                        if diagnostic == SwiftTestingDiscoveryRoots.unresolvedEffects { uncertainDiscoveryTests.insert(test) }
                        else { fallback("unresolved_inheritance", diagnostic + " for " + test, tests: [test]) }
                    }
                }
                if let symbol = uncertainCopies?.path(from: graph.tests[test] ?? [])?.last, let node = graph.functions[symbol] {
                    fallback("unverified_source_location", "Compiled code reachable from \(test) carries an unverified source location in \(revision): \(node.module).\(node.name)", tests: [test])
                }
                if let path = affectedPaths.path(from: graph.tests[test] ?? []) {
                    let reason = path.last.map(SwiftTestingDiscoveryRoots.isDiscoveryRoot) == true ? "Swift Testing discovery inputs changed before test filtering" :
                        SILGenericDispatch.hasUnresolvedDispatch(on: path, in: graph) ? "Possible compiled dependency through unresolved generic dispatch" : "Compiled dependency reaches a changed declaration"
                    include([test], kind: "dependency", reason: reason, revision: revision,
                            path: path.map { graph.functions[$0].map { $0.module + "." + $0.name } ?? $0 })
                }
                if hasSemanticChanges && (graph.tests[test]?.isEmpty ?? true) {
                    fallback("unresolved_test", "Cannot resolve compiled entry point: \(test)", tests: [test])
                }
            }
            if !uncertainDiscoveryTests.isEmpty {
                fallback("swift_testing_discovery_effects", SwiftTestingDiscoveryRoots.unresolvedEffects, tests: uncertainDiscoveryTests)
            }
            if hasSemanticChanges && (!testEntriesOnly || !unverifiedLocations.isEmpty || hasInlineChange) {
                // Runtime dispatch to known project declarations is represented by
                // candidate SIL edges. Opaque function values and raw pointers are
                // not proof of absence; conservatively include their callers.
                let uncertain = Set(graph.functions.values.filter(\.hasOpaqueRuntimeDependency).map(\.id))
                let uncertainPaths = index.paths(to: uncertain)
                var boundedTargets: [String: TestRuntimeBoundary] = [:]
                let peer = revision == "base" ? current : previous
                for group in Dictionary(grouping: snapshot.mappings?.testRuntimeBoundaries ?? [], by: \.target).values {
                    let boundary = group[0]
                    let targetTests = Set(snapshot.tests.filter { $0.hasPrefix(boundary.target + "/") })
                    let peerBoundaries = peer?.mappings?.testRuntimeBoundaries?.filter { $0.target == boundary.target } ?? []
                    let failure: String?
                    if group.count != 1 || peerBoundaries.count != 1 || peerBoundaries.first != boundary {
                        failure = "Runtime boundary for \(boundary.target) is missing, ambiguous, or changed between revisions"
                    } else if (try? snapshot.mappings?.validate()) == nil {
                        failure = "Invalid runtime boundary policy for \(boundary.target)"
                    } else {
                        failure = boundary.validationFailure(in: snapshot)
                    }
                    if let failure {
                        fallback("invalid_runtime_boundary", "\(revision): \(failure)", tests: targetTests.isEmpty ? inventory.subtracting(uiTests) : targetTests)
                    } else {
                        boundedTargets[boundary.target] = boundary
                    }
                }
                // Both semantic inventories participate, including added/deleted
                // declarations and dependency changes in a stacked comparison.
                // Proven test entry bodies cannot invalidate an unrelated runtime
                // closure. Keep their modules in the boundary comparison and all
                // dependency selections; helpers/lifecycle/state remain conservative.
                let changesHaveIsolatedOwnership = compatibleRoles && previous != nil &&
                    oldChanged.allSatisfy { isProduction($0, in: previous!) || isTestEntry($0, in: previous!) } &&
                    newChanged.allSatisfy { isProduction($0, in: current) || isTestEntry($0, in: current) }
                let changedModules = Set((oldChanged + newChanged).map { String($0.key.prefix { $0 != ":" }) })
                var bounded: [String: [String]] = [:]
                var layoutConsumers = Set<String>()
                var locationConsumers = Set<String>()
                var inlineBodyConsumers = Set<String>()
                for test in inventory {
                    let path = declaredUIRuntime && uiTests.contains(test) ? nil : uncertainPaths.path(from: graph.tests[test] ?? [])
                    let needsInlineFallback = hasInlineChange && !inlineDiscoveryConsumers.contains(test)
                    guard needsInlineFallback || !enumModules.isEmpty || !unverifiedLocations.isEmpty || path != nil else { continue }
                    if changesHaveIsolatedOwnership, let boundary = boundedTargets[target(of: test)],
                       changedModules.isDisjoint(with: boundary.modules) {
                        bounded[boundary.target, default: []].append(test)
                        continue
                    }
                    if !enumModules.isEmpty { layoutConsumers.insert(test) }
                    if !unverifiedLocations.isEmpty { locationConsumers.insert(test) }
                    if needsInlineFallback { inlineBodyConsumers.insert(test) }
                    if let path {
                        let uncertainty = graph.functions[path.last!]!.uncertainties
                        let missingImplementation = uncertainty.contains { $0.hasPrefix("Imported conformance:") }
                            ? " Imported conformance ownership is known; its implementation body/runtime effects are unavailable." : ""
                        fallback("unresolved_dependency", "Opaque runtime dependency reachable from \(test); no validated boundary excludes changed modules [\(changedModules.sorted().joined(separator: ", "))]: \(uncertainty.sorted().joined(separator: "; "))" + missingImplementation, tests: [test])
                    }
                }
                if !inlineBodyConsumers.isEmpty {
                    fallback("unverified_inline_callers", "Inlining can erase calls to a changed body in \(revision). The compiler graph cannot identify every caller.", tests: inlineBodyConsumers)
                }
                if !locationConsumers.isEmpty {
                    fallback("unverified_source_location", "Cannot bind changed declarations to physical compiler locations in \(revision): " + unverifiedLocations.sorted().joined(separator: ", "), tests: locationConsumers)
                }
                if !layoutConsumers.isEmpty {
                    fallback("enum_layout_change", "\(revision): Enum declaration or case layout changed in \(enumModules.sorted().joined(separator: ", ")). Compiled member references do not cover every representation or protocol witness consumer.", tests: layoutConsumers)
                }
                for (target, tests) in bounded {
                    let boundary = boundedTargets[target]!
                    boundaryDecisions.append(RuntimeBoundaryDecision(target: target, revision: revision,
                        modules: boundary.modules.sorted(), changedModules: changedModules.sorted(),
                        boundedUncertaintyTests: tests.sorted(), rationale: boundary.rationale))
                }
            }
            guard !uiTests.isEmpty else { continue }
            let registrationPaths = revision == "base" ? registrations.baseMappingPaths : registrations.headMappingPaths
            var featureMatches = UIFeatureMatches(paths: snapshot.mappings?.registrationSourceMatches(registrationPaths, targets: snapshot.targets) ?? [:])
            guard !productionUnits.isEmpty || !featureMatches.paths.isEmpty else { continue }
            guard let mappings = snapshot.mappings else {
                fallback("missing_ui_mappings", "\(revision): production changes have no explicit UI feature mappings.", tests: uiTests)
                continue
            }
            var uncertainFeatureMatches = UIFeatureMatches()
            lazy var uncertainProductionPaths = unverifiedProductionCopies == unverifiedCopies
                ? uncertainCopies : index.paths(to: unverifiedProductionCopies)
            var coveredChanges = Set<String>()
            var mappedTests = Set<String>()
            let opaqueProduction = declaredUIRuntime || productionUnits.isEmpty ? Set<String>() : Set(graph.functions.values.filter(\.hasOpaqueRuntimeDependency).map(\.id))
            let opaquePaths = index.paths(to: opaqueProduction)
            let mappingIndex = MappingIndex(mappings, snapshot: snapshot, graph: graph, index: index)
            if revision == "head" { headMappingIndex = mappingIndex }
            let featureRoots = mappingIndex.roots
            // Keep only explanations between each feature and boundary, rather
            // than a V-sized distance array for every changed declaration.
            let unitChains: [[String: [String]]] = productionUnits.map { unit in
                let paths = index.paths(to: Set((index.byFile[unit.region.path] ?? []).filter { id in
                    graph.functions[id]!.regions.contains { $0.intersects(unit.region) }
                }).intersection(productionAffected))
                return featureRoots.compactMapValues { paths.path(from: $0) }
            }
            for feature in mappings.features {
                let tests = mappingIndex.tests[feature.name] ?? []
                mappedTests.formUnion(tests)
                for selector in mappingIndex.unmatched[feature.name] ?? [] {
                    fallback("unresolved_mapping_selector", "\(revision): feature \(feature.name) has no discovered tests for \(selector)", tests: uiTests)
                }
                let roots = featureRoots[feature.name]!
                if feature.when == nil, !unverifiedProductionCopies.isEmpty,
                   let path = uncertainProductionPaths?.path(from: roots) {
                    uncertainFeatureMatches.record(feature.name, path: path.map { graph.functions[$0].map { $0.module + "." + $0.name } ?? $0 })
                }
                if !productionUnits.isEmpty && !declaredUIRuntime && opaquePaths.path(from: roots) != nil {
                    fallback("unresolved_feature_dependency", "\(revision): feature \(feature.name) reaches opaque runtime dependencies.", tests: tests)
                }
                if roots.isEmpty && (!(feature.sources ?? []).isEmpty || !(feature.symbols ?? []).isEmpty) {
                    fallback("unresolved_mapping_boundary", "\(revision): no compiled source/symbol boundary for feature \(feature.name)", tests: uiTests)
                }
                for (unitIndex, unit) in productionUnits.enumerated() {
                    let directlyMapped = ((feature.sources ?? []) + (feature.when?.sourcePatterns ?? [])).contains { UIFeatureMappings.matches(unit.region.path, pattern: $0) }
                    let chain = unitChains[unitIndex][feature.name]
                    // A semantically edited declaration may move between paths.
                    // Source predicates cover its identity from either comparison side.
                    let conditionalSource = conditionSourceCoverage[revision + ":" + feature.name]?.contains(unit.key) == true
                    if directlyMapped || chain != nil || conditionalSource {
                        if feature.when == nil {
                            let unresolved = !directlyMapped && chain.map { SILGenericDispatch.hasUnresolvedDispatch(on: $0, in: graph) } == true
                            featureMatches.record(feature.name,
                                path: (chain ?? []).map { graph.functions[$0].map { $0.module + "." + $0.name } ?? $0 } + [unit.region.path], unresolved: unresolved)
                        }
                        coveredChanges.insert(unit.key)
                    }
                }
            }
            // Either kind of evidence can travel through the same declared
            // feature dependencies. Preserve its kind when explaining the selection.
            featureMatches.propagateDependencies(mappings.features)
            uncertainFeatureMatches.propagateDependencies(mappings.features)
            for feature in mappings.features where featureMatches.paths[feature.name] != nil || uncertainFeatureMatches.paths[feature.name] != nil {
                let tests = mappingIndex.tests[feature.name] ?? []
                if let path = featureMatches.paths[feature.name] {
                    let selectors = mappings.selectors(for: feature)
                    let reason = featureMatches.unresolved.contains(feature.name) ? "Possibly affected UI feature through unresolved generic dispatch: \(feature.name)" : "Affected UI feature: \(feature.name)"
                    include(tests, kind: "explicitMapping", reason: reason, revision: revision, path: [feature.name] + path + selectors)
                }
                if let path = uncertainFeatureMatches.paths[feature.name] {
                    fallback("unverified_source_location", "\(revision): UI feature \(feature.name) reaches an unverified compiler location via " + path.joined(separator: ", "), tests: tests)
                }
                if tests.isEmpty {
                    fallback("unresolved_feature_tests", "\(revision): affected feature \(feature.name) has no test mappings.", tests: uiTests)
                }
            }
            let missing = uiTests.subtracting(mappedTests)
            if !productionUnits.isEmpty && !missing.isEmpty { fallback("unmapped_ui_tests", "\(revision): UI tests without feature mappings remain conservatively selected.", tests: missing) }
            for unit in productionUnits where !coveredChanges.contains(unit.key) {
                fallback("unmapped_production_boundary", "\(revision): no UI feature reaches changed production source \(unit.region.path):\(unit.region.startLine)", tests: uiTests)
            }
        }
        if let previous {
            include(inventory.subtracting(previous.tests), kind: "newTest", reason: "Newly discovered test", revision: "head")
        }
        var report = ImpactReport(baseRevision: baseRevision, totalTests: inventory.count, selectedTests: selected.sorted(), explanations: explanations,
                                  fullRunReasons: Array(Set(fullReasons)).sorted(), changedFiles: changes.map(\.path).sorted(), unreferencedChanges: [],
                                  limitations: ["UI feature mappings are explicit dependency declarations, not measured coverage; keep them complete and validate with full runs.",
                                                "Test-entry-only selection assumes independent tests: hidden cross-test calls or order-dependent shared state are not inferred. Explicit compiled callers remain selected.",
                                                "Compiler graphs model the selected build configuration. External runtime behavior and generated code may require conservative fallbacks."])
        report.uiConditionDecisions = conditionDecisions.isEmpty ? nil : conditionDecisions
        if !conditionDecisions.isEmpty {
            report.limitations.append("AND/OR conditions are explicit user selection policies, not proof that omitted tests cannot fail. A false condition is not a veto on other selections.")
        }
        report.schemaVersion = 2
        if locationPolicy == .diagnostic {
            report.limitations.append("Source-location policy is diagnostic in both revisions: implicit location-value changes do not select tests. Location literals must not control application behavior; explicit macro/directive syntax and compiled dependency changes still participate.")
        } else if locationPolicy == .diagnosticLineColumn {
            report.limitations.append("Source-location policy is diagnosticLineColumn in both revisions: implicit line/column changes do not select tests when supported by saved evidence. Line and column values must not control application behavior; file/fileID/filePath values, explicit macro/directive syntax and compiled dependency changes remain semantic.")
        }
        if !boundaryDecisions.isEmpty {
            report.runtimeBoundaryDecisions = boundaryDecisions.sorted { ($0.target, $0.revision) < ($1.target, $1.revision) }
            report.limitations.append("Non-UI runtime boundaries are explicit closed-module contracts validated against compiler imports, test hosts, and visible dependencies in each revision. They require independent full-run validation and exclude undeclared dynamic loading, IPC, and cross-boundary shared-state effects; they are not measured coverage.")
        }
        if declaredUIRuntime {
            report.limitations.append("UI runtime dependency policy is declared in both revisions: opaque runtime relationships must be represented by complete feature boundaries and dependsOn. Unit and test-infrastructure uncertainty remains conservative.")
        }
        report.onlyTestingArguments = report.selectedTests.map { "-only-testing:" + $0 }
        report.explanations.sort { ($0.test, $0.kind, $0.revision, $0.reason, $0.path.joined()) < ($1.test, $1.kind, $1.revision, $1.reason, $1.path.joined()) }
        report.diagnostics = Dictionary(grouping: diagnostics, by: { $0.code + $0.message + $0.tests.joined() }).values.compactMap(\.first).sorted { ($0.code, $0.message) < ($1.code, $1.message) }
        report.ignoredChanges = ignored.sorted()
        if headMappingIndex == nil, let mappings = current.mappings, let graph = current.dependencies {
            headMappingIndex = MappingIndex(mappings, snapshot: current, graph: graph, index: DependencyIndex(graph))
        }
        let declaredTests = headMappingIndex.map { Set($0.tests.values.flatMap { $0 }) } ?? Set(current.tests.filter { test in
            current.mappings?.features.contains { feature in
                current.mappings!.selectors(for: feature).contains { UIFeatureMappings.selects(test, selector: $0) }
            } == true
        })
        report.uiMappingCoverage = UIMappingCoverage(mappingFilePresent: mappingFilePresent,
            mappedTests: uiTests.intersection(declaredTests).sorted(), unmappedTests: uiTests.subtracting(declaredTests).sorted())
        if let mappings = current.mappings, current.dependencies != nil {
            for feature in mappings.features {
                if !(feature.sources ?? []).isEmpty || !(feature.symbols ?? []).isEmpty {
                    let resolved = !(headMappingIndex?.roots[feature.name]?.isEmpty ?? true)
                    if !resolved { report.uiMappingCoverage!.unresolvedBoundaries.append(feature.name) }
                }
                for selector in headMappingIndex?.unmatched[feature.name] ?? [] {
                    report.uiMappingCoverage!.unmatchedSelectors.append(feature.name + ": " + selector)
                }
            }
            report.uiMappingCoverage!.unresolvedBoundaries.sort()
            report.uiMappingCoverage!.unmatchedSelectors.sort()
        }
        report.finishFallbackEvidence()
        return report
    }

    private static func callerLocationKinds(_ snapshot: XcodeTestGraph, units: [SourceUnit], effects: SwiftTestingSourceEffects) -> [SwiftTestingSourceEffects.Declaration: Set<String>] {
        let defaults = snapshot.sources.values.flatMap { file in
            file.units.compactMap { unit -> (unit: SourceUnit, owner: LocationDefaultOwner?)? in
                guard unit.locationDefaultKinds?.isEmpty == false else { return nil }
                return (unit, unit.privateDefaultOwner)
            }
        }
        let discovery = SwiftTestingDiscoveryRoots.sharedDiscoveryID
        let inlineBodies = units.filter { $0.hasInlineBody == true }
        guard !defaults.isEmpty || !inlineBodies.isEmpty || snapshot.dependencies?.functions[discovery] != nil else { return [:] }
        var allKinds = ScopedLocationKinds()
        var kindsByName: [String: ScopedLocationKinds] = [:]
        for (unit, owner) in defaults {
            allKinds.include(unit.locationDefaultKinds ?? [], owner: owner)
            for (name, kinds) in unit.locationDefaultNames ?? [:] {
                kindsByName[name, default: .init()].include(kinds, owner: owner)
            }
        }
        // Name matching is deliberately an over-approximation across modules,
        // overloads, receivers and argument slots. A surviving SIL definition is
        // not evidence that all its calls survived mandatory inlining/lowering.
        // Private functions in different files may have identical declaration keys.
        typealias Declaration = SwiftTestingSourceEffects.Declaration
        var result: [Declaration: Set<String>] = [:]
        let indirectKinds = SourceUnit.indirectLocationDefaultNames.reduce(into: ScopedLocationKinds()) {
            if let kinds = kindsByName[$1] { $0.formUnion(kinds) }
        }
        for unit in units {
            let names = unit.invocationNames ?? []
            guard !names.isEmpty else { continue }
            // `reader()` and `holder.reader()` spell the receiver, not
            // callAsFunction. Its edge can disappear through mandatory inlining,
            // so source names cannot rule out an implicit callable-object call.
            // Interpret the stored declaration name here to cover saved graphs too.
            var kinds = indirectKinds[unit]
            for name in names {
                if let matching = name == "*" ? allKinds : kindsByName[name] { kinds.formUnion(matching[unit]) }
            }
            if !kinds.isEmpty { result[Declaration(unit), default: []].formUnion(kinds) }
        }
        guard let graph = snapshot.dependencies else {
            return Dictionary(units.map { (Declaration($0), allKinds[$0]) }, uniquingKeysWith: { $0.union($1) })
        }
        let byFile = Dictionary(grouping: units, by: { $0.region.path })
        var symbolsByUnit: [Declaration: Set<String>] = [:]
        var unitsBySymbol: [String: Set<Declaration>] = [:]
        // A binary callee can declare a caller-location default absent from
        // captured source. Include transitive calls made during discovery.
        var pending = Array(Set(graph.tests.values.filter { $0.contains(discovery) }.flatMap { $0 }).union([discovery]))
        var discoverySymbols = Set<String>()
        while let id = pending.popLast() {
            guard discoverySymbols.insert(id).inserted, let node = graph.functions[id] else { continue }
            pending.append(contentsOf: node.dependencies)
        }
        let physicalModules = snapshot.modulesWithPhysicalSourceLocations
        for unit in units where unit.hasUnverifiedCompilerLocation(in: physicalModules) {
            result[Declaration(unit), default: []].formUnion(allKinds[unit])
            if graph.functions[discovery] != nil, let locations = unit.callerLocations {
                result[Declaration(unit), default: []].formUnion(locations.keys)
            }
        }
        func index(_ node: FunctionNode) {
            guard physicalModules.contains(node.module) else { return }
            for region in node.regions {
                for unit in byFile[region.path] ?? [] where unit.key.hasPrefix(node.module + ":") &&
                    region.startLine >= unit.region.startLine && region.startLine <= unit.region.endLine {
                    if discoverySymbols.contains(node.id), !effects.positionIndependent.contains(.init(unit)), let locations = unit.callerLocations, !locations.isEmpty {
                        result[Declaration(unit), default: []].formUnion(locations.keys)
                    }
                    if !defaults.isEmpty {
                        symbolsByUnit[Declaration(unit), default: []].insert(node.id)
                        unitsBySymbol[node.id, default: []].insert(Declaration(unit))
                    }
                }
            }
        }
        // Mandatory inlining can erase both the call and its debug origin.
        // A location-sensitive inline body must still participate in comparison.
        for unit in inlineBodies {
            result[Declaration(unit), default: []].formUnion(unit.callerLocations?.keys.map { $0 } ?? [])
        }
        if defaults.isEmpty {
            for id in discoverySymbols { if let node = graph.functions[id] { index(node) } }
            return result
        }
        for node in graph.functions.values { index(node) }
        var defaultSymbols: [String: Set<String>] = [:]
        var unresolved = ScopedLocationKinds()
        for (unit, owner) in defaults {
            let kinds = unit.locationDefaultKinds ?? []
            let symbols = symbolsByUnit[Declaration(unit)] ?? []
            if symbols.isEmpty { unresolved.include(kinds, owner: owner) }
            for symbol in symbols { defaultSymbols[symbol, default: []].formUnion(kinds) }
        }
        // A missing declaration binding cannot prove absence of callers.
        let sourceModules = Set(snapshot.modules.values)
        for node in graph.functions.values {
            let kinds = node.dependencies.reduce(into: Set<String>()) { $0.formUnion(defaultSymbols[$1] ?? []) }
            guard !kinds.isEmpty else { continue }
            let callers = unitsBySymbol[node.id] ?? []
            if callers.isEmpty && sourceModules.contains(node.module) { unresolved.shared.formUnion(kinds) }
            for key in callers { result[key, default: []].formUnion(kinds) }
        }
        for unit in units {
            let kinds = unresolved[unit]
            if !kinds.isEmpty { result[Declaration(unit), default: []].formUnion(kinds) }
        }
        return result
    }

    private static func filesBySyntax(_ sources: [String: SwiftSourceSnapshot], paths: Set<String>, renameOrigins: [String: String]) -> [[String]: [String]] {
        var signatures: [String: [String]] = [:]
        // A physical file can belong to multiple modules. Use a stable order
        // across snapshots and preserve the parser's declaration order within each.
        for key in sources.keys.sorted() {
            guard let snapshot = sources[key], let path = snapshot.units.first?.region.path, paths.contains(path) else { continue }
            // A recorded rename may edit a function body while preserving its
            // enclosing file scope. Pair it only with its stated origin. The
            // selector still compares each body and its compiled dependencies.
            let origin = renameOrigins[path]
            signatures[path, default: []].append(origin ?? "")
            for unit in snapshot.units {
                signatures[path, default: []].append(unit.key)
                let signature = origin != nil && unit.kind == "function"
                    ? unit.conditionalBranch ?? "" : unit.comparisonFingerprint(.diagnostic)
                signatures[path, default: []].append(signature)
            }
        }
        return Dictionary(grouping: signatures.keys, by: { signatures[$0]! })
    }

    private static func isProductionOrTestEntry(_ unit: SourceUnit, in snapshot: XcodeTestGraph) -> Bool {
        let owners = snapshot.targets.filter { $0.sourceFiles.contains(unit.region.path) }
        return (!owners.isEmpty && owners.allSatisfy { $0.hasProductionRole }) || isTestEntry(unit, in: snapshot)
    }

    private static func isProduction(_ unit: SourceUnit, in snapshot: XcodeTestGraph) -> Bool {
        let module = String(unit.key.prefix { $0 != ":" })
        let owners = snapshot.targets.filter { $0.sourceFiles.contains(unit.region.path) }
        return snapshot.runtimeInventory?.imports[module] != nil && !owners.isEmpty &&
            owners.allSatisfy { $0.hasProductionRole && snapshot.modules[$0.name] == module }
    }

    static func isTestEntry(_ unit: SourceUnit, in snapshot: XcodeTestGraph) -> Bool {
        guard unit.kind == "function", let graph = snapshot.dependencies else { return false }
        let owners = snapshot.targets.filter { $0.sourceFiles.contains(unit.region.path) }
        guard !owners.isEmpty, owners.allSatisfy(\.isTest), !unit.hasUnverifiedCompilerLocation(in: snapshot.modulesWithPhysicalSourceLocations) else { return false }
        // Debug information is line based. Two declarations on the same line
        // cannot establish which function changed; retain fallback in that case.
        let overlapping = Set(snapshot.sources.values.flatMap(\.units).filter {
            $0.kind == "function" && $0.region.intersects(unit.region)
        }.map(\.key))
        guard overlapping == [unit.key] else { return false }
        return snapshot.tests.contains { test in
            let parts = test.split(separator: "/").map(String.init)
            guard parts.count >= 2, let method = parts.last else { return false }
            let name = (unit.scope.isEmpty ? "" : unit.scope + ".") +
                (method.contains("(") ? method : method + "()")
            return (graph.tests[test] ?? []).contains { id in
                guard let node = graph.functions[id], node.name == name || node.name == "static " + name,
                      owners.contains(where: { snapshot.modules[$0.name] == node.module }) else { return false }
                return node.regions.contains { $0.path == unit.region.path &&
                    $0.startLine >= unit.region.startLine && $0.startLine <= unit.region.endLine }
            }
        }
    }

    private static func target(of test: String) -> String { String(test.prefix { $0 != "/" }) }
}
