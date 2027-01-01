// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

/// Persist the original head-only build audit so saved selection cannot discard
/// script/generated-input uncertainty or invent documentation exemptions.
public struct HeadOnlyBuildEvidence: Codable, Sendable {
    static let currentVersion = 11
    public var version = Self.currentVersion
    public var buildLogDigest: String
    public var buildSettingsDigest: String
    public var documentation: [String]
    public var uncertainty: String?

    var gitExport: CapturedGitExport?
    /// Repository-relative file or directory operands of Xcode copy tasks.
    /// Missing in captures made before helper ownership checked bundled sources.
    var copiedRepositoryInputs: [String]?

    /// Version 2 covers file and directory inputs of resource processors as well as copies.
    var resourceInputs: [String]?
    var resourceFailure: String? = nil
    /// A missing field on replay cannot establish complete input coverage.
    var resourceCoverage: XcodeResourceInputs.Coverage? = .complete
    /// Version 11 also bounds command-line macros before trusting header reads.
    var hasOnlySystemClangInputs: Bool?
    var clangInputFailure: String? = nil
    var clangPackageInputs: PackageClangInputs.Evidence? = nil

    func matches(_ artifact: XcodeBuildArtifact) -> Bool {
        (1...Self.currentVersion).contains(version) && !buildLogDigest.isEmpty && !buildSettingsDigest.isEmpty &&
            buildLogDigest == artifact.buildLogDigest && buildSettingsDigest == artifact.buildSettingsDigest
    }

    func resourceValidationFailure(for changedPaths: Set<String>) -> String? {
        guard (4...Self.currentVersion).contains(version), let resourceInputs, let resourceCoverage else { return resourceFailure.map { "Xcode resource inputs could not be verified for this build. " + $0 } ?? "Xcode resource inputs could not be verified for this build." }

        // Xcode may address the same file with different case on macOS.
        let consumed = Set(resourceInputs.map(XcodeResourceInputs.folded))
        for path in changedPaths.sorted() {
            var component: String? = path
            while let candidate = component {
                if consumed.contains(".") || consumed.contains(XcodeResourceInputs.folded(candidate)) {
                    return "An Xcode build task consumes the changed file as a resource: " + path
                }
                component = GitSourceTree.parent(of: candidate)
            }
        }
        if let uncertainty = resourceCoverage.uncertainty { return resourceFailure.map { uncertainty + " " + $0 } ?? uncertainty }
        // Earlier audits did not verify both transitive PCM inputs and the
        // driver options that can redirect those inputs to different files.
        if version == Self.currentVersion && hasOnlySystemClangInputs == true { return clangPackageInputs?.validationFailure() }
        return "The Swift Clang importer may consume project files outside the recorded build inputs." + (clangInputFailure.map { " " + $0 } ?? "")
    }

    /// Recheck an older graph against its original compiled modules, import maps
    /// and driver commands. All must still match the captured compiler-input seal.
    static func recoverClangInputs(_ artifact: XcodeBuildArtifact) throws -> Bool? {
        guard let workspace = artifact.retainedWorkspace, let binding = artifact.helperBindingBuild,
              binding.matches(artifact), binding.fingerprint == artifact.helperBindingInputs else { return nil }
        let data = try Data(contentsOf: workspace.appendingPathComponent("build.log"))
        guard XcodeGraphCache.digest(data) == artifact.buildLogDigest, let log = String(data: data, encoding: .utf8) else { return nil }
        let clang = XcodeResourceInputs.ClangImporter(derived: workspace.appendingPathComponent("DerivedData"),
            source: workspace.appendingPathComponent("source"), log: log)
        let (files, imports, cas) = try HelperBindingBuildEvidence.compilerInputs(log: log, source: workspace.appendingPathComponent("source"),
            inspectClangImports: clang.record)
        try clang.verifyInspectors()
        return cas == binding.casEvidence && files == binding.inputFiles && imports == binding.importedModules ? clang.onlySystemInputs : nil
    }

    /// Older retained captures sealed the active Xcode manifest as part of
    /// their compiler inputs. Recover resource membership only from that build.
    static func recoverResourceInputs(_ artifact: XcodeBuildArtifact) throws -> XcodeResourceInputs.Inventory? {
        guard let workspace = artifact.retainedWorkspace, let binding = artifact.helperBindingBuild,
              binding.matches(artifact), binding.fingerprint == artifact.helperBindingInputs else { return nil }
        let data = try Data(contentsOf: workspace.appendingPathComponent("build.log"))
        guard XcodeGraphCache.digest(data) == artifact.buildLogDigest, let log = String(data: data, encoding: .utf8) else { return nil }
        let settings = try Data(contentsOf: workspace.appendingPathComponent("build-settings.json"))
        guard XcodeGraphCache.digest(settings) == artifact.buildSettingsDigest else { return nil }
        return try XcodeBuildEvidence.resourceInputs(log: log, root: workspace.appendingPathComponent("source"),
            derived: workspace.appendingPathComponent("DerivedData"), settings: settings, sealedSourceInputs: binding.sourceInputs,
            exportedFiles: { try CapturedGitExport.sealedFiles(artifact: artifact, workspace: workspace) })
    }
}

/// Primary and scoped reviews retain the same selection inputs. Keep their large
/// graph and report values off the caller's stack during a second replay.
final class HeadOnlyReplay {
    let report: ImpactReport
    let graph: XcodeTestGraph
    let sources: XcodeHeadOnlySources

    init(report: ImpactReport, graph: XcodeTestGraph, sources: XcodeHeadOnlySources) {
        self.report = report
        self.graph = graph
        self.sources = sources
    }
}

extension XcodeAnalysis {
    /// Apply separately reviewed policy to the immutable captured head. The
    /// policy may be committed later without changing the analyzed revision.
    /// This path reads Git and saved evidence only; it never builds or compiles.
    public func selectHeadOnly(base: String, head: String, mergeBase: Bool = false, fullSuite: Bool = false,
                              headGraph: XcodeTestGraph, bindingReviews: [HelperBindingContract]? = nil,
                              selectionScopes: SelectionScopes? = nil, retainedGraphPath: String? = nil) throws -> ImpactReport {
        let root = try GitChanges.repositoryRoot(at: options.path.deletingLastPathComponent())
        return try replayHeadOnly(root: root, base: base, head: head, mergeBase: mergeBase, fullSuite: fullSuite, headGraph: headGraph,
                                  bindingReviews: bindingReviews, selectionScopes: selectionScopes, retainedGraphPath: retainedGraphPath).report
    }

    /// Only the read-only mapping review overlays a proposed policy on both sides.
    func replayHeadOnly(root: URL, base: String, head: String, mergeBase: Bool = false, fullSuite: Bool = false,
                        headGraph: XcodeTestGraph, bindingReviews: [HelperBindingContract]? = nil,
                        selectionScopes: SelectionScopes? = nil, retainedGraphPath: String? = nil,
                        reviewPolicy: UIFeatureMappings? = nil) throws -> HeadOnlyReplay {
        let comparison = try RevisionComparison(base: base, head: head, mergeBase: mergeBase, root: root)
        let artifact = try validateArtifactGraph(headGraph, root: root)
        guard artifact.revision == comparison.head else { throw ImpactError("Saved head graph revision does not match the resolved comparison head") }
        guard let proof = artifact.headOnlyBuildEvidence, proof.matches(artifact) else {
            throw ImpactError("Saved graph lacks matching head-only build evidence; capture again with --head-only and --retain-build")
        }
        var current = headGraph.comparisonGraph
        if let reviewPolicy { current.applyReviewMappings(reviewPolicy) }
        let needsResourceAudit = current.mappings?.literalInputs != nil || current.mappings?.helperOwnershipRules?.isEmpty == false || current.mappings?.testFileInputs?.isEmpty == false ||
            current.mappings?.reviewsTestingEffects == true
        if needsResourceAudit,
           proof.version < 4 || proof.resourceCoverage == .unverifiedLinkCommand {
            var upgraded = proof
            upgraded.version = max(4, proof.version)
            // Version 4 already recorded positive linker dependencies. Keep them
            // even when its retained recipe is unavailable or still opaque.
            if proof.version < 4 { upgraded.resourceInputs = nil }
            if (proof.version == 1 || proof.resourceInputs != nil), (proof.version < 3 || proof.resourceCoverage != nil),
               let recovered = try? HeadOnlyBuildEvidence.recoverResourceInputs(artifact) {
                upgraded.resourceInputs = Set(recovered.paths).union(proof.resourceInputs ?? []).union(proof.copiedRepositoryInputs ?? []).sorted()
                upgraded.resourceCoverage = proof.resourceCoverage == .nativeCompilation ? .nativeCompilation : recovered.coverage
            }
            current.buildArtifact?.headOnlyBuildEvidence = upgraded
        }
        if needsResourceAudit,
           var build = current.buildArtifact?.headOnlyBuildEvidence, build.uncertainty == nil,
           build.resourceInputs != nil, build.resourceCoverage == .complete,
           build.version < HeadOnlyBuildEvidence.currentVersion || build.hasOnlySystemClangInputs != true {
            build.hasOnlySystemClangInputs = try? HeadOnlyBuildEvidence.recoverClangInputs(artifact)
            build.version = HeadOnlyBuildEvidence.currentVersion
            current.buildArtifact?.headOnlyBuildEvidence = build
        }
        if let bindingReviews {
            guard current.mappings != nil else { throw ImpactError("Binding reviews require the captured mapping policy") }
            current.mappings!.helperBindingContracts = bindingReviews
        }
        try validateMappings(in: current, revision: artifact.revision)
        let changes = try GitChanges.readComparison(base: comparison.base, head: comparison.head, at: root)
        let cache = try XcodeBaseSourceCache(root: root, base: comparison.base)
        var events: [XcodeAnalysisEvent] = []
        let sourceStart = AnalysisMeasurement()
        try current.refreshLegacyComparisonSyntax(paths: Set(changes.map(\.path)), revision: artifact.revision, root: root)
        let source = try XcodeHeadOnlySources.read(current: current, changes: changes, base: comparison.base,
            root: root, mappingPath: options.mappingsPath, cache: cache, reviewPolicy: reviewPolicy)
        events.append(sourceStart.event("baseSourceSyntax", revision: comparison.base))
        let digestCache = HelperBindingDigestCache(current: current)
        let selectionStart = AnalysisMeasurement()
        var report = XcodeHeadOnlySelector.select(current: current, source: source, changes: changes,
            baseRevision: comparison.base, documentation: Set(proof.documentation), buildEvidenceFailure: proof.uncertainty, digestCache: digestCache,
            measurement: { var event = $0; event.parentPhase = "selection"; events.append(event) })
        events.append(selectionStart.event("selection", revision: artifact.revision))
        if let selectionScopes {
            let scopesStart = AnalysisMeasurement()
            report.selectionScopes = try XcodeHeadOnlySelector.scopedReports(current: current, requests: selectionScopes,
                changes: changes, baseRevision: comparison.base, headRevision: artifact.revision, root: root,
                mappingPath: options.mappingsPath, documentation: Set(proof.documentation), buildEvidenceFailure: proof.uncertainty,
                retainedGraphPath: retainedGraphPath, sourceCache: cache, digestCache: digestCache, reviewPolicy: reviewPolicy, measurement: { events.append($0) })
            events.append(scopesStart.event("selectionScopes", revision: artifact.revision))
        }
        events.append(.init(phase: "baseSourceCache", revision: comparison.base, seconds: 0, detail: cache.counts.detail))
        report.analysisEvents = events
        report.headRevision = artifact.revision
        report.comparisonMode = comparison.mode
        report.buildArtifactID = artifact.id
        report.buildArtifactPath = retainedGraphPath
        // Keep the complete applied declaration with the report, including its
        // evidence/guarantees. The captured graph and UI mappings stay immutable.
        report.appliedHelperBindingReviews = bindingReviews
        if report.selectionScopes != nil {
            for i in report.selectionScopes!.indices { report.selectionScopes![i].report.appliedHelperBindingReviews = bindingReviews }
        }
        if fullSuite {
            report.selectedTests = current.tests.sorted()
            report.onlyTestingArguments = report.selectedTests.map { "-only-testing:" + $0 }
            report.explanations += report.selectedTests.map { .init(test: $0, reason: "Full suite explicitly requested", revision: "head", path: [], kind: "fullSuite") }
        }
        selectionGraphObserver?(current)
        return HeadOnlyReplay(report: report, graph: current, sources: source)
    }
}

extension XcodeTestGraph {
    /// Comparisons need the same syntax representation on both sides. Older
    /// captures lack conditional membership (before v5) or physical caller
    /// coordinates (before v11), or missed equivalent @Test spellings (before
    /// v28), implicit interpolation calls (before v29), or result-builder sites
    /// (before v30). Before v32 key-path subscripts and calls with only trailing
    /// closures omitted the location supplying their defaults. Recover source facts
    /// only from the authenticated Git blob.
    mutating func refreshLegacyComparisonSyntax(paths: Set<String>, revision: String, root: URL) throws {
        var cache: XcodeBaseSourceCache?
        let comparingSwift = paths.contains { $0.hasSuffix(".swift") }
        let reviewedFiles = Set(mappings?.helperOwnershipRules?.map(\.source) ?? [])
        let reviewedModules = Set((mappings?.helperOwnershipRules ?? []).compactMap { modules[$0.target] })
        let runnerModules = runtimeInventory?.importedModules(from: reviewedModules)
        for (key, var archived) in sources {
            let incompletePredicateAudit = archived.ownershipPredicateAudit.map {
                $0.unverifiedPredicateSubjectOffsets == nil || $0.elementAttributeKeys == nil || $0.literalConstructorRegions == nil || $0.stringParameterConstructorRegions == nil
            } == true || archived.ownershipElementDispatch == nil || archived.ownershipInlineCallbacks == nil
            guard let version = archived.parserVersion, version <= SwiftSourceSnapshot.currentParserVersion,
                  version < SwiftSourceSnapshot.currentParserVersion || incompletePredicateAudit || archived.macroInputVersion != AttachedMacroInputs.version || archived.attachedAttributeInputs == nil || archived.units.contains(where: { $0.builderLocations == nil }),
                  let blobs = archived.sourceBlobIDs, !blobs.isEmpty,
                  let id = archived.sourceIdentity(storedAs: key) else { continue }
            let touched = paths.contains(id.path)
            let refreshOwnership = version < 69 && reviewedFiles.contains(id.path)
            // A file that only takes an initializer reference can supply an opaque
            // predicate to another file. Refresh the complete reviewed runner.
            let refreshDispatch = (version < 84 || incompletePredicateAudit) && comparingSwift && !reviewedFiles.isEmpty && (runnerModules?.contains(id.module) ?? true)
            let refreshFileBindings = refreshDispatch && (archived.indexedArrayAppendSites?.isEmpty == false || archived.indexedFileInitializers?.isEmpty == false)
            // An unchanged declaration can supply a default to a changed builder
            // body elsewhere. Authenticate the defining file before narrowing its scope.
            if !touched && !refreshOwnership && !refreshDispatch {
                guard comparingSwift, version < 38,
                      archived.units.contains(where: { unit in
                          !unit.scope.isEmpty && unit.locationDefaultNames?.isEmpty == false
                      }) else { continue }
            }
            if cache == nil { cache = try XcodeBaseSourceCache(root: root, base: revision) }
            guard let parsed = try cache?.snapshot(path: id.path, module: id.module),
                  parsed.diagnostics.isEmpty, let parsedBlobs = parsed.sourceBlobIDs, !blobs.isDisjoint(with: parsedBlobs) else { continue }
            if refreshDispatch {
                archived.ownershipFileObservations = parsed.ownershipFileObservations
                archived.ownershipTypeBindings = parsed.ownershipTypeBindings
                archived.ownershipPerformUse = parsed.ownershipPerformUse
                archived.ownershipMayLookupMethod = parsed.ownershipMayLookupMethod
                archived.ownershipExplicitSelectors = parsed.ownershipExplicitSelectors
                archived.ownershipElementDispatch = parsed.ownershipElementDispatch
                archived.predicateRecordInputs = parsed.predicateRecordInputs
                archived.ownershipReferencesDispatchMethod = parsed.ownershipReferencesDispatchMethod
                archived.ownershipCodingSites = parsed.ownershipCodingSites
                archived.ownershipPredicateAudit = parsed.ownershipPredicateAudit
                archived.ownershipDeclaredNames = parsed.ownershipDeclaredNames
                archived.ownershipInlineCallbacks = parsed.ownershipInlineCallbacks
                archived.ownershipPredicateShadows = parsed.ownershipPredicateShadows
                archived.ownershipMayRunTests = parsed.ownershipMayRunTests
                archived.ownershipSelectorLiterals = parsed.ownershipSelectorLiterals
                sources[key] = archived
                if !touched && !refreshOwnership && !refreshFileBindings && version >= 38 { continue }
            }
            let regions = Dictionary(grouping: parsed.units.indices, by: { parsed.units[$0].region })
            if touched {
                archived.ordinaryManifestNamedSource = parsed.ordinaryManifestNamedSource
                // Git authenticates declaration text, but cannot reconstruct which
                // imported macro implementations participated in the archived build.
                if archived.usesUnmodeledMacroPlugin == nil && (archived.attachedAttributeInputs == nil ||
                    (archived.macroInputVersion != AttachedMacroInputs.version && parsed.attachedAttributeInputs?.isEmpty == false)) {
                    archived.usesUnmodeledMacroPlugin = true
                }
                archived.macroInputVersion = parsed.macroInputVersion
                archived.ordinaryMacroImports = parsed.ordinaryMacroImports
                archived.attachedAttributeInputs = parsed.attachedAttributeInputs
                archived.testingSourceLocationInputs = parsed.testingSourceLocationInputs
            }
            var matched = Set<Int>()
            var restoredInvocations = true
            var unitMatches = Set<Int>()
            for index in archived.units.indices {
                let unit = archived.units[index]
                let refreshCalls = unit.needsCallerLocationRefresh(version: version, verifiedInterpolation: archived.hasVerifiedInterpolationLocations == true)
                let matches = regions[unit.region]?.filter { parsed.units[$0].key == unit.key && parsed.units[$0].scope == unit.scope }
                guard let matches, matches.count == 1, let match = matches.first else {
                    if refreshFileBindings {
                        archived.units[index].fileObservationAppendSites = nil
                        archived.units[index].fileObservationArrayTypeSites = nil
                        archived.units[index].fileObservationInitializerSites = nil
                    }
                    if refreshCalls { restoredInvocations = false }
                    continue
                }
                let native = parsed.units[match]
                // Reuse only sealed index references. A newly recognized file reader
                // in the same unit invalidates its previous append-only classification.
                if refreshFileBindings {
                    archived.units[index].fileObservationAppendSites = native.fileObservationAppendSites
                    archived.units[index].fileObservationArrayTypeSites = native.fileObservationArrayTypeSites
                    archived.units[index].fileObservationInitializerSites = native.fileObservationInitializerSites
                }
                unitMatches.insert(match)
                if refreshOwnership {
                    archived.units[index].hasParameterizedTestName = native.hasParameterizedTestName
                    archived.units[index].immediateOwnershipUses = native.immediateOwnershipUses
                }
                if native.locationDefaultNames == unit.locationDefaultNames, native.locationDefaultKinds == unit.locationDefaultKinds {
                    archived.units[index].privateLocationDefaultScope = native.privateLocationDefaultScope
                }
                guard touched else { continue }
                archived.units[index].builderLocations = native.builderLocations
                // Through v45, invocation digests included closing parentheses.
                // Compare authenticated calls using the same location rules on both sides.
                if version < 46 {
                    archived.units[index].callerLocations = native.callerLocations
                }
                if version < 11 {
                    archived.units[index].conditionalBranch = native.conditionalBranch
                    matched.insert(match)
                }
                if refreshCalls {
                    archived.units[index].swiftTestingArguments = native.swiftTestingArguments
                    archived.units[index].invocationNames = native.invocationNames
                    archived.units[index].hasOnlyDirectSourceCalls = native.hasOnlyDirectSourceCalls
                }
                if unit.swiftTestingEntryInputs?.bare == true, unit.swiftTestingRegistrationDeclaration == nil {
                    archived.units[index].swiftTestingRegistrationDeclaration = native.swiftTestingRegistrationDeclaration
                    archived.units[index].swiftTestingBodyCandidate = native.swiftTestingBodyCandidate
                }
            }
            // A missing or differently grouped consumer could use a scoped
            // default from outside the archive's recorded lexical boundary.
            if unitMatches.count != parsed.units.count || unitMatches.count != archived.units.count {
                if refreshFileBindings {
                    archived.indexedArrayAppendSites = nil
                    archived.indexedFileInitializers = nil
                }
                for index in archived.units.indices {
                    archived.units[index].privateLocationDefaultScope = nil
                    if touched { archived.units[index].builderLocations = nil }
                }
            }
            if !touched { sources[key] = archived; continue }
            archived.hasVerifiedInvocationLocations = restoredInvocations
            if version < 5, matched.count == parsed.units.count, matched.count == archived.units.count {
                archived.hasVerifiedConditionalMembership = true
            }
            sources[key] = archived
        }
        // A third file may merely use the receiver name, or it may introduce a
        // competing binding. Authenticate that distinction for legacy graphs.
        guard comparingSwift, !reviewedFiles.isEmpty, let cache else { return }
        let receivers = Set(sources.values.compactMap(\.ownershipPredicateAudit).flatMap {
            $0.requiredApplicationFactories.union($0.requiredMethods.map(\.receiver))
        })
        guard !receivers.isEmpty else { return }
        for (key, archived) in sources where archived.ownershipDeclaredNames == nil {
            guard archived.identifierNames?.isDisjoint(with: receivers) == false,
                  let id = archived.sourceIdentity(storedAs: key), let blobs = archived.sourceBlobIDs,
                  let parsed = try cache.snapshot(path: id.path, module: id.module), parsed.diagnostics.isEmpty,
                  let parsedBlobs = parsed.sourceBlobIDs, !blobs.isDisjoint(with: parsedBlobs) else { continue }
            sources[key]?.ownershipDeclaredNames = parsed.ownershipDeclaredNames
        }
    }
}
