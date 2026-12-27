// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

/// Read-only mapping maintenance over reusable captured graphs. Nothing here
/// infers behavioral completeness, executes tests, or changes runtime policies.
public struct MappingMaintenance: Codable, Sendable {
    public struct Rule: Codable, Sendable {
        public var name: String
        public var sources: [String]
        public var symbols: [String]
        public var fixtures: [String]
        public var dependsOn: [String]
        public var condition: UIFeatureMappings.Condition?
        public var tests: [String]
        public var compiledRoots: [String]
        public var matchedSymbols: [String]
        public var unresolvedEntries: [String]
        public var unmatchedSelectors: [String]
    }
    public struct Audit: Codable, Sendable {
        public var valid: Bool
        public var errors: [String]
        public var suggestions: [String]
        public var rules: [Rule]
        public var inventory: [String]
        public var unmappedUITests: [String]
        public var graphDiagnostics: [String]
        /// Mapping/source/extraction integrity, independently of per-test
        /// runtime effects whose relevance belongs to a specific comparison.
        /// Nil legacy audits retain the stricter `valid` result.
        public var configurationValid: Bool? = nil
    }
    public struct Preview: Codable, Sendable {
        public var before: ImpactReport
        public var after: ImpactReport
        public var addedTests: [String]
        public var removedTests: [String]
        public var addedSuites: [String]
        public var removedSuites: [String]
        public var newFallbacks: [String]

        init(before: ImpactReport, after: ImpactReport) {
            let old = Set(before.selectedTests), new = Set(after.selectedTests)
            func suites(_ tests: Set<String>) -> Set<String> { Set(tests.map { $0.split(separator: "/").prefix(2).joined(separator: "/") }) }
            func fallbacks(_ report: ImpactReport) -> Set<String> {
                Set(report.diagnostics.map { $0.code + ": " + $0.message }).union(report.fullRunReasons)
            }
            self.before = before
            self.after = after
            addedTests = new.subtracting(old).sorted()
            removedTests = old.subtracting(new).sorted()
            addedSuites = suites(new).subtracting(suites(old)).sorted()
            removedSuites = suites(old).subtracting(suites(new)).sorted()
            newFallbacks = fallbacks(after).subtracting(fallbacks(before)).sorted()
        }
    }
    public var runComparison: MappingRunComparison?
    public var selectionAccuracy: MappingSelectionAccuracy? = nil
    public struct GroupChange: Codable, Sendable {
        public var selectors: MappingRunComparison.Delta
        public var methods: MappingRunComparison.Delta
    }
    public var groupChanges: [String: GroupChange]?
    public var current: Audit
    public var proposed: Audit?
    public var preview: Preview?
    public var previewLimitation: String

    private static func resetPinErrors(in mappings: UIFeatureMappings, snapshot: XcodeTestGraph,
                                       gitBlobs: [String: String]?) -> [String] {
        let states = mappings.fixtureStates ?? [:]
        let paths = Set(states.values.flatMap { ($0.resetSources ?? [:]).keys })
        guard !paths.isEmpty else { return [] }
        var blobs: [String: Set<String>] = [:]
        if let gitBlobs {
            for path in paths {
                if let hash = gitBlobs[path] { blobs[path] = [hash] }
            }
        } else {
            // Captures hash the same source bytes with SHA-1 and SHA-256. A Git
            // pin must use the captured commit's object format when it is known.
            let hashLength = snapshot.buildArtifact?.revision.utf8.count
            for (key, file) in snapshot.sources {
                guard let id = file.sourceIdentity(storedAs: key), paths.contains(id.path) else { continue }
                guard file.matchesSourceMembership(path: id.path, module: id.module) else {
                    blobs[id.path] = []
                    continue
                }
                let candidates = (file.sourceBlobIDs ?? []).filter { hashLength != 40 && hashLength != 64 || $0.utf8.count == hashLength }
                blobs[id.path] = blobs[id.path]?.intersection(candidates) ?? candidates
            }
        }
        var errors: [String] = []
        for (name, state) in states {
            for (path, expected) in state.resetSources ?? [:] {
                let actual = blobs[path] ?? []
                if !actual.contains(expected) {
                    let found = actual.isEmpty ? "no verified source blob" : actual.sorted().joined(separator: ", ")
                    errors.append("\(name): resetSources pin for \(path) expects \(expected), found \(found)")
                }
            }
        }
        return errors
    }

    struct OwnershipSource {
        var count = 0
        var otherPath: String?
        var failure: String?
    }

    typealias OwnershipSources = (HelperOwnershipRule) throws -> [OwnershipSource]

    public static func inspect(_ snapshot: XcodeTestGraph) -> Audit {
        inspect(snapshot, gitBlobs: nil)
    }

    private static func inspect(_ snapshot: XcodeTestGraph, gitBlobs: [String: String]?, ownershipSources: OwnershipSources? = nil) -> Audit {
        var errors: [String] = []
        do { try snapshot.validateMappingSymbols(mappingFile: "<captured>", revision: "head", buildContext: [:]) }
        catch { errors.append(String(describing: error)) }
        let inline = InlineUIMappings.resolve(snapshot)
        let combined = inline.applying(to: snapshot)
        let graph = snapshot.dependencies ?? DependencyGraph()
        var rules: [Rule] = [], suggestions: [String] = []
        let uiTests = Set(snapshot.tests.filter { test in
            snapshot.targets.contains { $0.isUITest && test.hasPrefix($0.name + "/") }
        })
        lazy var captured = snapshot.comparisonGraph
        var mapped = Set<String>()
        if let mappings = combined.mappings {
            do {
                try mappings.validate()
                let inventory = Set(snapshot.tests)
                errors += resetPinErrors(in: mappings, snapshot: snapshot, gitBlobs: gitBlobs)
                for contract in mappings.testBundleIsolation ?? [] where contract.owner(in: combined) == nil {
                    errors.append("Test bundle isolation requires a unique non-UI unit test target: " + contract.target)
                }
                for input in mappings.testFileInputs ?? [] {
                    if let failure = input.inventoryFailure(in: combined) { errors.append(input.path + ": " + failure) }
                }
                for (name, definition) in mappings.fixtureStates ?? [:] {
                    do { try mappings.expanded(definition).validateInventory(inventory) }
                    catch { errors.append(name + ": " + String(describing: error)) }
                }
                for original in mappings.helperOwnershipRules ?? [] {
                    let rule = try mappings.expanded(original).rule
                    if !rule.hasUniqueUISource(in: snapshot.targets) {
                        errors.append("\(rule.declaration): \(rule.source) must belong exclusively to UI test target \(rule.target)")
                    } else {
                        let revisions = try ownershipSources?(rule) ?? [captured.ownershipSource(for: rule)]
                        let matches = revisions.map(\.count)
                        if let failure = revisions.compactMap(\.failure).first {
                            errors.append("\(rule.declaration): \(failure)")
                        } else if let other = revisions.compactMap(\.otherPath).first {
                            errors.append("Found ownership declaration \(rule.declaration) in \(other) outside the mapped file \(rule.source)")
                        } else if matches.contains(where: { $0 > 1 }) {
                            errors.append("Ambiguous ownership declaration \(rule.declaration) in \(rule.source)")
                        } else if !matches.contains(1), ownershipSources == nil {
                            suggestions.append("Supply a comparison base to verify \(rule.declaration), which is absent from the captured \(rule.source).")
                        } else if !matches.contains(1) {
                            errors.append("No ownership declaration \(rule.declaration) in \(rule.source) at either revision")
                        }
                    }
                    do {
                        _ = try rule.validatedCallers(in: inventory, graph: graph)
                    } catch { errors.append(rule.declaration + ": " + String(describing: error)) }
                }
                let index = MappingIndex(mappings, snapshot: combined, graph: graph, index: DependencyIndex(graph))
                for feature in mappings.features.sorted(by: { $0.name < $1.name }) {
                    let tests = index.tests[feature.name] ?? []
                    mapped.formUnion(tests)
                    let unresolved = (index.unresolvedEntries[feature.name] ?? []).sorted()
                    let unmatched = (index.unmatched[feature.name] ?? []).sorted()
                    errors += unresolved.map { feature.name + ": unresolved " + $0 }
                    errors += unmatched.map { feature.name + ": unmatched test selector " + $0 }
                    rules.append(.init(name: feature.name, sources: feature.sources ?? [], symbols: feature.symbols ?? [],
                        fixtures: feature.fixtures ?? [], dependsOn: feature.dependsOn ?? [], condition: feature.when,
                        tests: tests.sorted(), compiledRoots: (index.roots[feature.name] ?? []).sorted(),
                        matchedSymbols: (index.roots[feature.name] ?? []).compactMap { id in graph.functions[id].map { $0.module + "." + $0.name } }.sorted(),
                        unresolvedEntries: unresolved, unmatchedSelectors: unmatched))
                    if !uiTests.isEmpty && tests.intersection(uiTests).count * 4 >= uiTests.count * 3 {
                        suggestions.append(feature.name + " matches at least 75% of UI methods; review whether shared/startup coverage is intentional.")
                    }
                }
                for (offset, rule) in rules.enumerated() {
                    for other in rules.dropFirst(offset + 1) where !Set(rule.tests).isDisjoint(with: other.tests) {
                        suggestions.append(rule.name + " overlaps " + other.name + "; shared dependencies may be intentional.")
                    }
                }
            } catch { errors.append(String(describing: error)) }
        }
        let unmapped = uiTests.subtracting(mapped).sorted()
        if !unmapped.isEmpty { suggestions.append("Review \(unmapped.count) unmapped UI methods; full identifiers are in unmappedUITests.") }
        if snapshot.dependencies == nil { errors.append("Compiled graph unavailable; recapture this build configuration.") }
        let extraction = snapshot.diagnostics + graph.diagnostics + snapshot.sources.values.flatMap(\.diagnostics)
        let diagnostics = (extraction + graph.testDiagnostics.values.flatMap { $0 }).sorted()
        let runtimeWarnings = SwiftTestingDiscoveryRoots.runtimeDiagnostics.union([SwiftTestingDiscoveryRoots.unresolvedEffects])
        var audit = Audit(valid: errors.isEmpty && diagnostics.isEmpty, errors: Array(Set(errors)).sorted(), suggestions: suggestions,
                          rules: rules, inventory: snapshot.tests.sorted(), unmappedUITests: unmapped, graphDiagnostics: diagnostics)
        let inventory = Set(snapshot.tests)
        audit.configurationValid = errors.isEmpty && extraction.isEmpty &&
            inventory.count == snapshot.tests.count && snapshot.dependencies != nil &&
            Set(graph.testDiagnostics.keys).isSubset(of: inventory) &&
            inventory.allSatisfy { graph.hasCompleteTestRoots(for: $0) } &&
            graph.testDiagnostics.values.allSatisfy { Set($0).isSubset(of: runtimeWarnings) }
        return audit
    }

    public static func review(current: XcodeTestGraph, proposed: UIFeatureMappings? = nil,
                              previous: XcodeTestGraph? = nil, changes: [FileChange]? = nil) -> Self {
        let ownershipSources: OwnershipSources? = previous.map { previous in
            lazy var graphs = [previous.comparisonGraph, current.comparisonGraph]
            return { rule in try graphs.map { try $0.ownershipSource(for: rule) } }
        }
        return review(current: current, proposed: proposed, previous: previous, changes: changes, gitBlobs: nil, ownershipSources: ownershipSources)
    }

    static func review(current: XcodeTestGraph, proposed: UIFeatureMappings?, previous: XcodeTestGraph? = nil,
                       changes: [FileChange]? = nil, gitBlobs: [String: String]?, ownershipSources: OwnershipSources?) -> Self {
        var result = Self(current: inspect(current, gitBlobs: gitBlobs, ownershipSources: ownershipSources), proposed: nil, preview: nil,
                          previewLimitation: "No representative comparison supplied. Audit results are not a behavioral completeness proof.")
        var candidate = current
        if let proposed {
            var changes: [String: GroupChange] = [:]
            let existing = current.mappings?.fixtures ?? [:], updated = proposed.fixtures ?? [:]
            for name in Set(existing.keys).union(updated.keys) {
                let old = Set(existing[name] ?? []), new = Set(updated[name] ?? [])
                guard old != new else { continue }
                func members(_ selectors: Set<String>) -> Set<String> {
                    Set(current.tests.filter { test in selectors.contains { UIFeatureMappings.selects(test, selector: $0) } })
                }
                changes[name] = GroupChange(selectors: .init(old, new), methods: .init(members(old), members(new)))
            }
            result.groupChanges = changes
            candidate.applyReviewMappings(proposed)
            result.proposed = inspect(candidate, gitBlobs: gitBlobs, ownershipSources: ownershipSources)
        }
        if let previous, let changes {
            // Evaluate each policy at both revisions; otherwise a policy-only
            // change would obscure the widening/narrowing of the supplied diff.
            var oldBase = previous, newBase = previous
            oldBase.mappings = current.mappings
            oldBase.mappingLoadError = current.mappingLoadError
            oldBase.diagnostics.removeAll { $0.hasPrefix("Invalid UI mappings: ") }
            oldBase.diagnostics += current.diagnostics.filter { $0.hasPrefix("Invalid UI mappings: ") }
            newBase = oldBase
            if let proposed {
                newBase.applyReviewMappings(proposed)
            }
            let before = XcodeFineSelector.select(current: current, previous: oldBase, changes: changes, baseRevision: "preview-base")
            let after = XcodeFineSelector.select(current: candidate, previous: newBase, changes: changes, baseRevision: "preview-base")
            result.preview = Preview(before: before, after: after)
            result.previewLimitation = "Evaluated only the supplied comparison using the same compiled graphs. Selection paths, condition decisions, and fallbacks are included; this is not proof of test behavior or mapping completeness."
        }
        return result
    }
}

extension XcodeTestGraph {
    func ownershipSource(for rule: HelperOwnershipRule, absentPaths: Set<String> = [], unverifiedArchiveSources: Set<String> = [],
                         read: ((String, String) throws -> SwiftSourceSnapshot?)? = nil) throws -> MappingMaintenance.OwnershipSource {
        guard let target = targets.first(where: { $0.name == rule.target && $0.isUITest }) else { return .init() }
        guard let module = modules[rule.target] else { return .init(failure: "Missing compiler module for " + rule.target) }
        if hasUninspectedSwiftInputs(in: module) {
            let paths = (unsupportedSourceInputs?[module] ?? []) + (generatedSourceBoundaries?[module]?.map(\.logicalPath) ?? [])
            return .init(failure: "Cannot verify declaration uniqueness in " + module + ". Uninspected Swift inputs: " + paths.sorted().joined(separator: ", "))
        }
        if target.sourceFiles.contains(rule.source), !rule.hasUniqueUISource(in: targets) {
            return .init(failure: "Ambiguous target membership for " + rule.source)
        }
        let paths = Set(targets.filter { modules[$0.name] == module }.flatMap(\.sourceFiles)).subtracting(absentPaths)
        var files: [SwiftSourceSnapshot] = []
        for path in paths.sorted() where path.hasSuffix(".swift") {
            if unverifiedArchiveSources.contains(path) {
                return .init(failure: "Git may transform or omit the historical source " + path + ". Supply a base graph to verify its declarations.")
            }
            let file: SwiftSourceSnapshot?
            if let read { file = try read(path, module) } else { file = sources[module + ":" + path] }
            guard let file, file.matchesSourceMembership(path: path, module: module), file.diagnostics.isEmpty else {
                return .init(failure: "Cannot verify the declarations in " + path)
            }
            files.append(file)
        }
        let declarations = OwnershipTypeIndex(files, module: module).declarations(named: rule.canonicalDeclaration)
        let other = declarations.matches.first { $0.region.path != rule.source }
        return .init(count: declarations.matches.count, otherPath: other?.region.path, failure: declarations.failure)
    }

    mutating func applyReviewMappings(_ proposed: UIFeatureMappings) {
        mappings = proposed
        mappingLoadError = nil
        diagnostics.removeAll { $0.hasPrefix("Invalid UI mappings: ") }
    }
}
