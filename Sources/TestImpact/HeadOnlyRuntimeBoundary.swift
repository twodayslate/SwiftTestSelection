// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

/// Git evidence for the complete comparison, independent of selection scopes.
/// No historical compiler graph or historical import inventory is fabricated.
struct HeadOnlyRuntimeSourceEvidence {
    let baseRevision: String
    let headRevision: String
    let changedPaths: Set<String>
    let sourcePaths: Set<String>
    let regularSourcePaths: Set<String>
    let sourceBlobIDs: [String: String]
    var structuralFailure: String?
    var buildInputPaths: Set<String>
    /// Populated only when every structural change is a regular Swift file addition.
    var addedOnlySourcePaths: Set<String> = []
    var unverifiedArchiveSources = Set<String>()
    static let missingExportComparison = "Missing Git export evidence for the original base/head comparison. Recapture the head with the requested base."
    var archiveFailure: String?
    /// Present only for a verified comparison from the original capture.
    var archiveBuildInputs: Set<String>?
    var membershipChanges: MembershipChanges?
    var omittedTreeChanges = Set<String>()
    var failure: String? { validationFailure(ignoringDocumentation: []) }

    /// The build audit, unchanged policy and source ownership must agree. A
    /// Markdown suffix alone cannot exempt a compiled or external build input.
    static func reviewedDocumentation(captured: [String], current: UIFeatureMappings?,
                                      historical: UIFeatureMappings?, owned: Set<String>) -> Set<String> {
        guard let current, let historical,
              current.ignoredDocumentation == historical.ignoredDocumentation else { return [] }
        return Set(captured.filter { path in
            path.hasSuffix(".md") && !owned.contains(path) &&
                current.ignoredDocumentation?.contains { UIFeatureMappings.matches(path, pattern: $0) } == true
        })
    }

    struct MembershipChanges {
        let added: Set<String>
        let deleted: Set<String>
        let changedLinks: Set<String>
        let directoryReplacements: Set<String>
        let legacyGitlinkInputs: Set<String>
        let gitlinksWithStableVisibility: Set<String>
        let regularSwiftAdditions: Set<String>
        let ambiguousChanges: [Set<String>]

        func classify(omitting absent: Set<String>) -> (failure: String?, additions: Set<String>) {
            if let path = changedLinks.subtracting(absent).min() {
                return ("Changed non-regular Git input requires historical target membership: " + path, [])
            }
            let ambiguous = ambiguousChanges.contains { !$0.isSubset(of: absent) }
            let newSources = added.subtracting(absent).filter { $0.hasSuffix(".swift") }
            let removedSource = deleted.contains { !absent.contains($0) && $0.hasSuffix(".swift") }
            if removedSource || !newSources.isEmpty {
                let allowed = !ambiguous && !removedSource && newSources.isSubset(of: regularSwiftAdditions)
                return ("Added/deleted/moved Swift sources lack historical module ownership", allowed ? newSources : [])
            }
            return (ambiguous ? "Moved or unclassified source lacks historical ownership" : nil, [])
        }
    }

    /// A path absent from both exports cannot supply a declaration at either revision.
    /// Selection and runtime-boundary proofs continue to use the complete Git diff.
    var mappingReviewEvidence: Self {
        guard !omittedTreeChanges.isEmpty, let membershipChanges else { return self }
        var audit = self
        (audit.structuralFailure, audit.addedOnlySourcePaths) = membershipChanges.classify(omitting: omittedTreeChanges)
        audit.buildInputPaths.subtract(omittedTreeChanges)
        return audit
    }

    func ownershipValidationFailure(ignoringDocumentation documentation: Set<String>, confirmedSources: Set<String> = [],
                           allowingAdditions: Set<String> = [], mappingPath: String? = nil) -> String? {
        if let archiveFailure { return archiveFailure }
        guard let archiveBuildInputs else { return Self.missingExportComparison }
        if let path = archiveBuildInputs.subtracting(documentation).min() {
            return "Git export may change the historical source or build input " + path
        }
        return validationFailure(ignoringDocumentation: documentation, confirmedSources: confirmedSources,
                                 allowingAdditions: allowingAdditions, mappingPath: mappingPath)
    }

    func validationFailure(ignoringDocumentation documentation: Set<String>, confirmedSources: Set<String> = [],
                           allowingAdditions: Set<String> = [], mappingPath: String? = nil) -> String? {
        if let structuralFailure, addedOnlySourcePaths.isEmpty || !addedOnlySourcePaths.isSubset(of: allowingAdditions) {
            return structuralFailure
        }
        let inputs = buildInputPaths.subtracting(documentation).subtracting(confirmedSources)
        return inputs.filter { $0 != mappingPath }.sorted().first.map {
            "Changed build, resource or policy input requires historical evidence: " + $0
        }
    }

    static func read(head: String, root: URL, cache: XcodeBaseSourceCache) throws -> Self {
        guard let baseRevision = cache.resolvedRevision else { throw ImpactError("Cannot resolve historical runtime boundary source revision") }
        let headRevision = try GitChanges.revision(head, at: root)
        guard head == headRevision else { throw ImpactError("Runtime boundary requires a resolved captured head revision") }
        let changes = try GitChanges.readComparison(base: baseRevision, head: headRevision, at: root)
        let paths = Set(changes.flatMap(\.paths))
        guard let headTree = try GitSourceTree.read(revision: headRevision, root: root), let baseTree = try cache.sourceTree() else {
            throw ImpactError("Missing Git source inventory for the comparison")
        }
        let headPaths = headTree.paths.filter { $0.hasSuffix(".swift") }
        let blobIDs = headTree.regularSwiftBlobs
        let regularPaths = Set(blobIDs.keys)
        // A v3 capture could miss a visibility change on a submodule if an
        // ancestor's attributes changed. Other directories cannot affect it.
        let attributes = paths.filter(GitSourceTree.isAttributeFile)
        let baseLinks = baseTree.gitlinks
        let legacyGitlinks = baseLinks.filter { GitSourceTree.hasChangedAttributes(above: $0, in: attributes) }
        let membership = MembershipChanges(added: headTree.paths.subtracting(baseTree.paths), deleted: baseTree.paths.subtracting(headTree.paths),
            changedLinks: paths.intersection(baseTree.nonRegularPaths.union(headTree.nonRegularPaths)),
            directoryReplacements: baseTree.paths.intersection(headTree.directories).union(headTree.paths.intersection(baseTree.directories)),
            legacyGitlinkInputs: legacyGitlinks,
            gitlinksWithStableVisibility: baseLinks.intersection(headTree.gitlinks).subtracting(legacyGitlinks),
            regularSwiftAdditions: Set(changes.filter { $0.absentRevision == .base }.map(\.path)).intersection(regularPaths),
            ambiguousChanges: changes.filter { $0.previousPath != nil || $0.requiresFallback }.map { Set($0.paths) })
        let raw = membership.classify(omitting: [])
        return .init(baseRevision: baseRevision, headRevision: headRevision, changedPaths: paths, sourcePaths: headPaths, regularSourcePaths: regularPaths, sourceBlobIDs: blobIDs, structuralFailure: raw.failure,
            buildInputPaths: paths.filter { !FileChange.isSwiftImplementation($0) }, addedOnlySourcePaths: raw.additions, membershipChanges: membership)
    }
}

extension TestRuntimeBoundary {
    func headOnlyValidationFailure(current: XcodeTestGraph, source: XcodeHeadOnlySources,
                                   baseRevision: String, buildEvidenceFailure: String?) -> String? {
        let prefix = "Cannot validate head-only runtime boundary for \(target): "
        guard source.mappings?.testRuntimeBoundaries?.filter({ $0.target == target }) == [self],
              current.mappings?.testRuntimeBoundaries?.filter({ $0.target == target }) == [self],
              !rationale.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return prefix + "missing, changed or ambiguous closed runtime contract"
        }
        if let reason = validationFailure(in: current) { return prefix + reason }
        guard let ownModule = current.modules[target], current.runtimeInventory?.hosts[target] == [ownModule] else {
            return prefix + "only a compiler-validated hostless target is supported"
        }
        guard let artifact = current.buildArtifact,
              artifact.headOnlyBuildEvidence?.matches(artifact) == true,
              artifact.headOnlyBuildEvidence?.uncertainty == nil,
              artifact.helperFormattingBuild?.matches(artifact) == true,
              artifact.helperBindingBuild?.matches(artifact) == true,
              buildEvidenceFailure == nil else {
            return prefix + "missing or uncertain captured compiler, dependency-input and build audit"
        }
        guard let evidence = source.runtimeBoundaryEvidence, evidence.baseRevision == baseRevision,
              evidence.headRevision == artifact.revision else {
            return prefix + "missing full Git comparison at the exact resolved base/head revisions"
        }
        // Exclusions are authenticated against the complete comparison, not a
        // selection scope. A suffix or the caller's ignored-path list alone is
        // insufficient: the capture must prove the file is not a build input.
        let owned = Set(current.targets.flatMap(\.sourceFiles))
        let documentation = HeadOnlyRuntimeSourceEvidence.reviewedDocumentation(
            captured: artifact.headOnlyBuildEvidence?.documentation ?? [],
            current: current.mappings, historical: source.mappings, owned: owned)
        let confirmed = current.confirmedManifestSources(comparedWith: source.base)
        if let failure = evidence.validationFailure(ignoringDocumentation: documentation, confirmedSources: confirmed) { return prefix + failure }
        guard source.diagnostics.isEmpty else {
            return prefix + "missing historical Swift sources"
        }
        // Tracked manifests and maintenance scripts need not be compiler
        // inputs. Authenticate their unchanged regular Git bytes rather than
        // inventing a module owner or treating their presence as a new reader.
        // The full comparison still rejects edits, deletions and type changes,
        // even when a selection query omits the script from its own scope.
        for (path, snapshot) in source.unownedBaseSources.sorted(by: { $0.key < $1.key }) {
            guard snapshot.parserVersion == SwiftSourceSnapshot.currentParserVersion,
                  snapshot.diagnostics.isEmpty, !evidence.changedPaths.contains(path),
                  evidence.regularSourcePaths.contains(path), let blob = evidence.sourceBlobIDs[path],
                  snapshot.sourceBlobIDs?.contains(blob) == true else {
                return prefix + "changed or unauthenticated uncompiled historical source: " + path
            }
        }
        // Byte-identical closed modules retain their imports, lifecycle, macros,
        // callbacks and storage. A changed source elsewhere may change bodies,
        // but never declaration/binding structure under this initial proof.
        let macroInventory = artifact.macroDeclarations.flatMap { $0.matches(artifact) ? $0 : nil }
        var testingStartup: SwiftTestingProcessAudit?
        var verifiedGeneratedModules = Set<String>()
        for (key, snapshot) in current.sources.sorted(by: { $0.key < $1.key }) {
            let module = String(key.prefix { $0 != ":" })
            let path = String(key.dropFirst(module.count + 1))
            guard evidence.regularSourcePaths.contains(path), let old = source.base[key],
                  snapshot.diagnostics.isEmpty, old.diagnostics.isEmpty else {
                return prefix + "missing historical source/ownership for " + key
            }
            guard let blob = evidence.sourceBlobIDs[path], snapshot.sourceBlobIDs?.contains(blob) == true else {
                return prefix + "captured source bytes are not authenticated by Git (archive substitution or missing byte identity): " + key
            }
            if modules.contains(module), snapshot.helperDeclarationsComplete != true || old.helperDeclarationsComplete != true {
                // SDK Testing synthesis has a captured origin inventory and
                // native registration audit; Swift.MainActor also requires the
                // primary-file native index. Unchanged sites/imports inside a
                // closed module cannot acquire a new historical macro binding
                // from an unrelated body edit. Foreign plugins, namesakes and
                // all other attributes retain the explicit failure below.
                let declarations = macroInventory?.authenticatesClosedDeclarations(module: module, source: snapshot) == true &&
                    old.helperDeclarationIssues == snapshot.helperDeclarationIssues &&
                    old.attachedAttributeInputs == snapshot.attachedAttributeInputs &&
                    old.ordinaryMacroImports == snapshot.ordinaryMacroImports
                if !declarations {
                    let issues = (old.helperDeclarationIssues ?? []) + (snapshot.helperDeclarationIssues ?? [])
                    let detail = issues.first.map { ":\($0.line):\($0.column) \($0.spelling) (\($0.kind)); \($0.requiredEvidence)" }
                        ?? "; refresh the missing declaration inventory"
                    return prefix + "historical macro/attribute expansion is not authenticated: " + key + detail
                }
                if snapshot.hasTestingMacroSites {
                    guard let processes = current.runtimeInventory?.processModules(for: target),
                          Set(processes.keys) == [.hostless],
                          processes[.hostless] == current.runtimeInventory?.requiredModules(for: target),
                          let graph = current.dependencies else {
                        return prefix + "missing hostless native process-role evidence for Testing synthesis"
                    }
                    if testingStartup == nil { testingStartup = SwiftTestingProcessAudit(target: target, current: current, graph: graph) }
                    if let failure = testingStartup?.failure { return prefix + "unverified Testing synthesis startup: " + failure }
                }
            }
            if modules.contains(module) {
                guard current.unsupportedSourceInputs?[module]?.isEmpty != false,
                      current.unresolvedProductRoles?[module] == nil else {
                    return prefix + "uninspected inputs or module ownership require historical build evidence: " + module
                }
                if verifiedGeneratedModules.insert(module).inserted {
                    for boundary in current.generatedSourceBoundaries?[module] ?? [] {
                        do {
                            guard boundary.module == module else { throw ImpactError("Mismatched generated module identity") }
                            // The complete comparison already proves unchanged
                            // generator/build inputs. Known native scaffolding
                            // preserves source identity inside this declared
                            // universe; its SDK effects are not assumed pure.
                            try GeneratedReferenceInputs.validate(boundary, artifact: artifact)
                        } catch { return prefix + "unverified generated closed-runtime source: \(error)" }
                    }
                }
            }
            let before = Dictionary(grouping: old.units, by: \.key)
            let after = Dictionary(grouping: snapshot.units, by: \.key)
            // Native syntax fingerprints retain semantic source-location
            // values. Also retain caller locations, since default arguments can
            // observe them without a literal in the caller's own body.
            if modules.contains(module), evidence.changedPaths.contains(path) {
                guard Set(before.keys) == Set(after.keys), before.allSatisfy({ key, units in
                    let next = after[key]!
                    return units.count == 1 && next.count == 1 &&
                        units[0].fingerprint == next[0].fingerprint && units[0].callerLocations == next[0].callerLocations &&
                        units[0].builderLocations == next[0].builderLocations
                }), InlineUIMappings.policyPaths([key: old]) == InlineUIMappings.policyPaths([key: snapshot]),
                    HelperFormattingContracts.declarations([key: old], nil) == HelperFormattingContracts.declarations([key: snapshot], nil) else {
                    return prefix + "closed runtime source changed: " + key
                }
            }
            guard Set(before.keys) == Set(after.keys), before.allSatisfy({ key, units in
                let next = after[key]!
                if units.map(\.fingerprint).sorted() == next.map(\.fingerprint).sorted() { return true }
                return !modules.contains(module) && units.count == 1 && next.count == 1 &&
                    units[0].isExecutableBody && next[0].isExecutableBody &&
                    units[0].headOnlyBodySupported == true && next[0].headOnlyBodySupported == true
            }) else { return prefix + "historical declarations or unsupported body changed: " + key }
        }
        guard Set(source.base.keys) == Set(current.sources.keys) else {
            return prefix + "incomplete historical module source inventory"
        }
        let repositoryModules = Set(current.sources.keys.map { String($0.prefix { $0 != ":" }) })
        do { try ClosedRuntimePackageInputs.verify(modules: modules.subtracting(repositoryModules), current: current, source: source) }
        catch { return prefix + "incomplete historical package source inventory: \(error)" }
        return nil
    }
}
