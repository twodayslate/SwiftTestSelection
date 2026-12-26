// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

/// Raw repository inputs, including comment bytes and non-Swift resources.
/// This adds declared consumers only; it proves no compiler/runtime isolation.
struct FileInputConditionContext {
    var known: Set<String>
    var unverified: Set<String>
    var changed: Set<String>

    func evaluate(_ pattern: String) -> UIConditionResult {
        // A non-regular tree entry can hide descendants behind a directory
        // link or submodule. Do not infer that a glob excludes its contents.
        let uncertain = unverified
        let reason = !uncertain.isEmpty ? "Unverified or non-regular repository inputs: " + uncertain.sorted().joined(separator: ", ") : nil
        let changes = changed.intersection(known).filter { UIFeatureMappings.matches($0, pattern: pattern) }.sorted()
        return .init(operation: "fileChanged", pattern: pattern,
                     status: reason != nil ? .unresolved : changes.isEmpty ? .notMatched : .matched,
                     changes: changes, children: [], reason: reason)
    }

    static func verified(current: XcodeTestGraph, source: XcodeHeadOnlySources, baseRevision: String,
                         changes: [FileChange], buildFailure: String?) throws -> Self {
        if let failure = source.reviewFailure ?? buildFailure { throw ImpactError(failure) }
        // Raw Git bytes and membership do not depend on historical Swift
        // caller bindings. A scope omitting a resource/build input deliberately
        // disables those bindings, but can still compare its own raw inputs.
        // This context only adds consumers; compiler/runtime fallbacks retain
        // their independent, stricter historical evidence requirements.
        guard let files = source.reviewFiles,
              let artifact = current.buildArtifact, let build = artifact.headOnlyBuildEvidence,
              build.matches(artifact), build.uncertainty == nil,
              files.evidence.headRevision == artifact.revision, files.evidence.baseRevision == baseRevision,
              files.evidence.archiveFailure == nil, files.evidence.archiveBuildInputs != nil,
              let old = try files.base.sourceTree(), let head = try files.head.sourceTree(),
              let receipt = build.gitExport, let dependent = receipt.revisionDependent else {
            throw ImpactError("Missing captured Git file-input comparison")
        }
        let known = old.paths.union(head.paths)
        let unverified = old.nonRegularPaths.union(head.nonRegularPaths)
            .union(files.evidence.unverifiedArchiveSources)
            .union(receipt.modified).union(receipt.omitted).union(dependent)
            .union(files.evidence.archiveBuildInputs ?? [])
        // Derive raw changes independently from Git blob identities. Mode-only
        // changes do not change bytes; additions, deletions and moves do.
        let scope = Set(changes.flatMap(\.paths))
        let changed = known.intersection(scope).filter { old.regularBlobs[$0] != head.regularBlobs[$0] }
        return .init(known: known, unverified: unverified, changed: changed)
    }
}
