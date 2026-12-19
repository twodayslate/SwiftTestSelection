// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

/// Execution tiers are supplied by the consumer after it applies its own policy.
public struct MappingRunComparison: Codable, Sendable {
    public struct Delta: Codable, Sendable {
        public var beforeCount: Int
        public var afterCount: Int
        public var added: [String]
        public var removed: [String]

        init(_ before: Set<String>, _ after: Set<String>) {
            beforeCount = before.count
            afterCount = after.count
            added = after.subtracting(before).sorted()
            removed = before.subtracting(after).sorted()
        }
    }

    public struct Selection: Codable, Sendable {
        public var delta: Delta
        /// Includes independent positive paths and fallback reasons for proposed exclusions still selected.
        public var retainedCandidates: [String: [TestExplanation]]

        init(before: ImpactReport, after: ImpactReport, candidates: Set<String>) {
            let selected = Set(after.selectedTests)
            delta = Delta(Set(before.selectedTests), selected)
            let retained = candidates.intersection(selected)
            let reasons = Dictionary(grouping: after.explanations.filter { retained.contains($0.test) }, by: \.test)
            retainedCandidates = Dictionary(uniqueKeysWithValues: retained.map { ($0, reasons[$0] ?? []) })
        }
    }

    public var primary: Selection
    public var scopes: [String: Selection]
    public var executionTiers: [String: Delta]?
    public var finalExecution: Delta?
    public var retainedByExecutionTiers: [String: [String]]?

    static func validateTiers(before: [String: [String]]?, after: [String: [String]]?, inventory: Set<String>) throws {
        guard (before == nil) == (after == nil) else { throw ImpactError("Supply both execution tier lists") }
        for tiers in [before, after].compactMap({ $0 }) {
            for (name, tests) in tiers {
                guard !name.isEmpty, Set(tests).isSubset(of: inventory) else {
                    throw ImpactError("Execution tier contains an empty name or an unknown test: " + name)
                }
            }
        }
    }

    init(before: ImpactReport, after: ImpactReport, candidates: Set<String>,
         tiersBefore: [String: [String]]?, tiersAfter: [String: [String]]?, inventory: Set<String>) throws {
        primary = Selection(before: before, after: after, candidates: candidates)
        scopes = [:]
        for (old, new) in zip(before.selectionScopes ?? [], after.selectionScopes ?? []) {
            scopes[new.scope.name] = Selection(before: old.report, after: new.report, candidates: candidates)
        }
        try Self.validateTiers(before: tiersBefore, after: tiersAfter, inventory: inventory)
        guard let tiersBefore, let tiersAfter else { return }
        var tiers: [String: Delta] = [:]
        for name in Set(tiersBefore.keys).union(tiersAfter.keys) {
            tiers[name] = Delta(Set(tiersBefore[name] ?? []), Set(tiersAfter[name] ?? []))
        }
        executionTiers = tiers
        finalExecution = Delta(Set(tiersBefore.values.joined()), Set(tiersAfter.values.joined()))
        var retained: [String: [String]] = [:]
        for name in tiersAfter.keys.sorted() {
            for test in candidates.intersection(tiersAfter[name] ?? []) { retained[test, default: []].append(name) }
        }
        retainedByExecutionTiers = retained
    }
}

extension MappingMaintenance {
    /// Replay the captured and proposed policies against the same Git changes and head build.
    public static func reviewHeadOnly(graph: XcodeTestGraph, proposed: UIFeatureMappings, repository: URL, base: String,
                                      scopes: SelectionScopes? = nil, tiersBefore: [String: [String]]? = nil,
                                      tiersAfter: [String: [String]]? = nil, baseGraph: XcodeTestGraph? = nil) throws -> Self {
        guard let artifact = graph.buildArtifact, let kind = artifact.context["container"].flatMap(XcodeConfiguration.Container.init),
              let path = artifact.context["path"], let scheme = artifact.context["scheme"],
              let destination = artifact.context["destination"], let mappings = artifact.context["mappings"] else {
            throw ImpactError("Head-only mapping review requires a captured Xcode build context")
        }
        let root = try GitChanges.repositoryRoot(at: repository)
        // These paths identify entries in the captured revision. The working tree
        // may omit the container entirely or have a different symlink at its path.
        func capturedURL(_ path: String) throws -> URL {
            let url = root.appendingPathComponent(path, isDirectory: false).standardized
            guard !path.hasPrefix("/"), url.path.hasPrefix(root.path + "/") else {
                throw ImpactError("Captured path must be inside the repository: " + path)
            }
            return url
        }
        let containerURL = try capturedURL(path)
        _ = try capturedURL(mappings)
        func optional(_ key: String) -> String? { artifact.context[key].flatMap { $0.isEmpty ? nil : $0 } }
        var config = XcodeConfiguration(container: kind, resolvedPath: containerURL, scheme: scheme,
                                        destination: destination, configuration: optional("configuration"), testPlan: optional("testPlan"))
        config.mappingsPath = mappings
        if let arguments = artifact.context["xcodebuildArguments"] {
            config.additionalXcodebuildArguments = try JSONDecoder().decode([String].self, from: Data(arguments.utf8))
        }
        let analysis = XcodeAnalysis(options: config)
        let requested = try GitChanges.revision(base, at: root)
        if let baseGraph {
            let prior = try analysis.validateArtifactGraph(baseGraph, root: root)
            guard prior.revision == requested, prior.context == artifact.context, prior.toolchain == artifact.toolchain,
                  prior.simulatorRuntimes == artifact.simulatorRuntimes else {
                throw ImpactError("The base graph must match the requested base revision and captured Xcode build context.")
            }
        }
        let baseline = try analysis.replayHeadOnly(root: root, base: requested, head: artifact.revision, headGraph: graph, selectionScopes: scopes)
        let before = baseline.report
        let canReplay = (try? proposed.validate()) != nil
        let replay = canReplay ? try analysis.replayHeadOnly(root: root, base: before.baseRevision, head: artifact.revision, headGraph: graph,
            selectionScopes: scopes, reviewPolicy: proposed) : baseline
        let confirmed = replay.graph.confirmedManifestSources(comparedWith: replay.sources.base)
        let needsPins = [graph.mappings, proposed].contains { $0?.fixtureStates?.values.contains { $0.resetSources?.isEmpty == false } == true }
        let historical = try XcodeBaseSourceCache(root: root, base: before.baseRevision)
        let head = try XcodeBaseSourceCache(root: root, base: artifact.revision)
        var receipt = replay.graph.buildArtifact?.headOnlyBuildEvidence?.gitExport
        if needsPins && receipt == nil { receipt = try? CapturedGitExport.recover(artifact: artifact, root: root) }
        let gitBlobs: [String: String]?
        if needsPins {
            guard let tree = try head.sourceTree() else { throw ImpactError("Missing Git source inventory for fixture reset sources") }
            let unavailable = receipt.flatMap { receipt -> Set<String>? in
                if let pair = receipt.comparison, pair.buildInputs == nil { return nil }
                return Set(receipt.omitted + receipt.modified)
            }
            gitBlobs = tree.regularSwiftBlobs.filter { unavailable?.contains($0.key) == false }
        } else { gitBlobs = nil }
        var auditEvidence: HeadOnlyRuntimeSourceEvidence?
        func historicalMembership() throws -> HeadOnlyRuntimeSourceEvidence {
            if let auditEvidence { return auditEvidence }
            var evidence: HeadOnlyRuntimeSourceEvidence
            if let captured = replay.sources.runtimeBoundaryEvidence, captured.archiveBuildInputs != nil {
                evidence = captured
            } else {
                evidence = try historical.ownershipEvidence(headRevision: artifact.revision, capturedExport: receipt)
            }
            if evidence.archiveBuildInputs != nil, let receipt, let changes = evidence.membershipChanges {
                let candidates = changes.added.intersection(changes.changedLinks).subtracting(changes.directoryReplacements)
                let hidden = try receipt.legacyOmittedSymlinks(among: candidates, artifact: artifact, head: head)
                evidence.omittedTreeChanges.formUnion(hidden)
                evidence.archiveBuildInputs?.subtract(hidden)
            }
            let audit = evidence.mappingReviewEvidence
            auditEvidence = audit
            return audit
        }
        lazy var compiledBase = baseGraph?.comparisonGraph
        lazy var compiledHead = graph.comparisonGraph
        var result = review(current: graph, proposed: proposed, gitBlobs: gitBlobs) { rule in
            if let compiledBase {
                return [try compiledBase.ownershipSource(for: rule), try compiledHead.ownershipSource(for: rule)]
            }
            let current = try graph.ownershipSource(for: rule) { path, module in
                guard let blob = try head.sourceTree()?.regularSwiftBlobs[path],
                      replay.graph.sources[module + ":" + path]?.sourceBlobIDs?.contains(blob) == true else { return nil }
                return try head.snapshot(path: path, module: module)
            }
            // The capture identifies head target members. New Swift files were absent at
            // base, but removed sources and changed build inputs can hide a base overload.
            let evidence = try rule.swiftTestingRuntime == true
                ? (replay.sources.reviewFiles?.evidence ?? historicalMembership()) : historicalMembership()
            let documentation = Set(artifact.headOnlyBuildEvidence?.documentation ?? []).filter { $0.hasSuffix(".md") }
            if let failure = evidence.ownershipValidationFailure(ignoringDocumentation: documentation, confirmedSources: confirmed,
                                                       allowingAdditions: evidence.addedOnlySourcePaths, mappingPath: mappings) {
                return [.init(failure: "Cannot verify historical target membership for " + rule.source + ". " + failure +
                    ". Supply --base-graph to audit both target inventories."), current]
            }
            let prior = try graph.ownershipSource(for: rule, absentPaths: evidence.addedOnlySourcePaths,
                unverifiedArchiveSources: evidence.unverifiedArchiveSources, read: historical.regularSnapshot)
            return [prior, current]
        }
        guard canReplay else {
            try MappingRunComparison.validateTiers(before: tiersBefore, after: tiersAfter, inventory: Set(graph.tests))
            result.previewLimitation = "The proposed mapping policy failed structural validation. See proposed.errors."
            return result
        }
        let after = replay.report
        result.preview = Preview(before: before, after: after)
        var candidates = try Set((proposed.helperOwnershipRules ?? []).flatMap { try proposed.expanded($0).rule.excluding })
        for decision in after.swiftTestingReviewDecisions ?? [] {
            candidates.formUnion(decision.excludedFromFallback)
        }
        result.runComparison = try .init(before: before, after: after, candidates: candidates, tiersBefore: tiersBefore,
                                         tiersAfter: tiersAfter, inventory: Set(graph.tests))
        result.previewLimitation = "Head-only replay overlays the proposed policy at both revisions for review. Execution tier counts use the consumer-supplied lists when present."
        if baseGraph != nil { result.previewLimitation += " The declaration audit uses both compiled target inventories." }
        return result
    }
}
