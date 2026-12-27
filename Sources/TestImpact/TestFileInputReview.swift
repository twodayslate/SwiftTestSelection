// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

/// A reviewed, complete dependency declaration for a case-only reference file.
/// Unlike additive fileChanged conditions, this asserts that no compiler task,
/// macro, process initializer, discovery callback, shared state or other test
/// reads the input. Build membership and unchanged code are checked separately.
public struct TestFileInput: Codable, Equatable, Sendable {
    public enum Access: String, Codable, Sendable { case testCaseReference }
    public var path: String
    public var access: Access
    /// Exact executable test ID -> source containing that entry.
    public var consumers: [String: String]
    public var rationale: String

    public init(path: String, access: Access, consumers: [String: String], rationale: String) {
        self.path = path; self.access = access; self.consumers = consumers; self.rationale = rationale
    }

    func inventoryFailure(in current: XcodeTestGraph) -> String? {
        guard let graph = current.dependencies else { return "Missing compiler graph" }
        for (test, path) in consumers.sorted(by: { $0.key < $1.key }) {
            let parts = test.split(separator: "/").map(String.init)
            guard parts.count == 3 else { return "Expected exact test identity " + test }
            let owners = current.targets.filter { $0.name == parts[0] && $0.isTest }
            let name = parts[1] + "." + (parts[2].contains("(") ? parts[2] : parts[2] + "()")
            guard current.tests.contains(test), graph.hasCompleteTestRoots(for: test), owners.count == 1,
                  owners.first?.sourceFiles.contains(path) == true, let module = current.modules[parts[0]],
                  current.sources[module + ":" + path] != nil,
                  (graph.tests[test] ?? []).contains(where: { id in
                      guard let node = graph.functions[id], node.module == module,
                            node.name == name || node.name == "static " + name else { return false }
                      return node.regions.contains { $0.path == path }
                  }) else { return "Missing or incorrectly bound reference consumer " + test + " in " + path }
        }
        return nil
    }
}

public struct TestFileInputDecision: Codable, Equatable, Sendable {
    public var path: String
    public var status: String
    public var consumers: [String]
    public var reason: String
}

extension UIFeatureMappings {
    func validateTestFileInputs() throws {
        func regularPath(_ path: String) -> Bool {
            !path.isEmpty && !path.hasPrefix("/") && !path.contains("*") && !path.contains("\\") &&
                !path.contains("\0") && path.split(separator: "/", omittingEmptySubsequences: false)
                    .allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
        }
        var paths = Set<String>()
        for input in testFileInputs ?? [] {
            guard version == 3, runtimeDependencyPolicy == .declared,
                  regularPath(input.path), !input.path.hasSuffix(".swift"), !input.path.hasSuffix(".md"),
                  paths.insert(XcodeResourceInputs.folded(input.path)).inserted,
                  !input.consumers.isEmpty, !input.rationale.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  input.consumers.allSatisfy({ test, source in
                      let parts = test.split(separator: "/", omittingEmptySubsequences: false)
                      return parts.count == 3 && parts.allSatisfy { !$0.isEmpty } && !test.contains("*") &&
                          regularPath(source) && source.hasSuffix(".swift")
                  }) else {
                throw ImpactError("Test file inputs require version 3, declared dependencies, unique exact non-source paths, exact consumers and a complete case-only ownership rationale: " + input.path)
            }
        }
    }
}

/// The contract supplies complete runtime ownership, not historical compiler
/// edges. Never reuse it across a code, membership, configuration or policy edit.
struct TestFileInputReview {
    let current: XcodeTestGraph
    let source: XcodeHeadOnlySources
    let baseRevision: String
    let buildFailure: String?

    struct Result {
        var accepted: [String: Set<String>] = [:]
        var decisions: [TestFileInputDecision] = []
    }

    func evaluate(changes: [FileChange]) -> Result {
        let touched = Set(changes.flatMap(\.paths))
        let candidates = (current.mappings?.testFileInputs ?? []).filter { touched.contains($0.path) }
        guard !candidates.isEmpty else { return .init() }
        var result = Result()
        do {
            let files = try verifiedFiles()
            guard let before = try files.base.sourceTree(), let after = try files.head.sourceTree(),
                  current.dependencies != nil else { throw ImpactError("Missing Git trees or compiler graph") }
            for input in candidates {
                do {
                    guard source.mappings?.testFileInputs?.filter({ $0.path == input.path }) == [input],
                          changes.filter({ $0.paths.contains(input.path) }).allSatisfy({
                              $0.previousPath == nil && $0.absentRevision == nil
                          }),
                          before.regularBlobs[input.path] != nil, after.regularBlobs[input.path] != nil else {
                        throw ImpactError("Changed contract or new, deleted, moved, non-regular or unsupported reference input")
                    }
                    if let failure = input.inventoryFailure(in: current) { throw ImpactError(failure) }
                    for (test, path) in input.consumers.sorted(by: { $0.key < $1.key }) {
                        let target = String(test.prefix { $0 != "/" })
                        guard let module = current.modules[target],
                              let file = current.sources[module + ":" + path],
                              let blob = before.regularBlobs[path], after.regularBlobs[path] == blob,
                              file.sourceBlobIDs?.contains(blob) == true else { throw ImpactError("Missing or changed consumer source " + test) }
                    }
                    result.accepted[input.path] = Set(input.consumers.keys)
                    result.decisions.append(.init(path: input.path, status: "validated", consumers: input.consumers.keys.sorted(),
                        reason: "Unchanged complete case-only reference contract, Git sources and verified build-input exclusion; ownership is declared, not inferred from a fileChanged condition"))
                } catch {
                    result.decisions.append(.init(path: input.path, status: "unproven", consumers: input.consumers.keys.sorted(), reason: String(describing: error)))
                }
            }
        } catch {
            result.decisions = candidates.map { .init(path: $0.path, status: "unproven", consumers: $0.consumers.keys.sorted(), reason: String(describing: error)) }
        }
        return result
    }

    enum Scope {
        case references
        case literal(String)
        case testBundle(Set<String>)
    }

    func verifiedFiles(_ scope: Scope = .references) throws -> TestingReviewFiles {
        if let failure = source.reviewFailure ?? buildFailure { throw ImpactError(failure) }
        guard let files = source.reviewFiles, let head = current.mappings, let base = source.mappings else {
            throw ImpactError("Missing captured Git comparison or reference policies")
        }
        guard let artifact = current.buildArtifact, let build = artifact.headOnlyBuildEvidence,
              build.matches(artifact), build.uncertainty == nil else {
            throw ImpactError("Missing or uncertain captured head build")
        }
        guard files.evidence.baseRevision == baseRevision, files.evidence.headRevision == artifact.revision,
              files.evidence.archiveFailure == nil, files.evidence.archiveBuildInputs?.isEmpty == true else {
            throw ImpactError("Mismatched Git revisions or unverified export inputs")
        }
        guard source.diagnostics.isEmpty, current.diagnostics.isEmpty else {
            throw ImpactError("Source or extraction diagnostics prevent complete reference ownership")
        }
        guard current.unsupportedSourceInputs?.values.allSatisfy(\.isEmpty) != false else {
            throw ImpactError("Uninspected Swift compiler inputs prevent complete reference ownership")
        }
        guard current.unresolvedProductRoles?.isEmpty != false else {
            throw ImpactError("Unresolved product roles prevent complete reference ownership")
        }
        guard let graph = current.dependencies, graph.diagnostics.isEmpty,
              Set(current.tests).count == current.tests.count, current.tests.allSatisfy(graph.hasCompleteTestRoots),
              graph.testDiagnostics.keys.allSatisfy({ current.tests.contains($0) }),
              graph.testDiagnostics.values.allSatisfy({ Set($0).isSubset(of: SwiftTestingDiscoveryRoots.runtimeDiagnostics.union([SwiftTestingDiscoveryRoots.unresolvedEffects])) }) else {
            throw ImpactError("Missing complete compiler roots or known runtime-diagnostic inventory")
        }
        try head.validate(); try base.validate()
        let raw = try FileInputConditionContext.verified(current: current, source: source, baseRevision: baseRevision, changes: [], buildFailure: buildFailure)
        guard raw.unverified.isEmpty else { throw ImpactError("Unverified Git export or non-regular inputs") }
        let documentation = HeadOnlyRuntimeSourceEvidence.reviewedDocumentation(captured: build.documentation, current: head, historical: base,
            owned: Set(current.targets.flatMap(\.sourceFiles)))
        let paths = files.evidence.changedPaths.subtracting(documentation)
        let editedSources: Set<String>
        switch scope {
        case .testBundle(let sources):
            guard !sources.isEmpty, paths == sources, sources.allSatisfy({ $0.hasSuffix(".swift") }),
                  files.evidence.ownershipValidationFailure(ignoringDocumentation: documentation) == nil else {
                throw ImpactError("Expected only existing test-bundle Swift inputs across the complete comparison")
            }
            editedSources = sources
        case .literal(let literalSource):
            editedSources = [literalSource]
            guard paths == [literalSource], literalSource.hasSuffix(".swift"),
                  let policy = head.literalInputs, base.literalInputs == policy,
                  files.evidence.ownershipValidationFailure(ignoringDocumentation: documentation) == nil else {
                throw ImpactError("Expected one reviewed Swift input across the complete comparison")
            }
        case .references:
            editedSources = []
            let contracts = head.testFileInputs ?? []
            guard !paths.isEmpty, paths.isSubset(of: Set(contracts.filter { input in
                base.testFileInputs?.filter({ $0.path == input.path }) == [input]
            }.map(\.path))) else { throw ImpactError("The complete comparison contains code, configuration, policy or unregistered reference changes") }
        }
        if let failure = build.resourceValidationFailure(for: paths) { throw ImpactError(failure) }
        guard let before = try files.base.sourceTree(), let after = try files.head.sourceTree() else { throw ImpactError("Missing source trees") }
        guard paths.allSatisfy({ before.regularBlobs[$0] != nil && after.regularBlobs[$0] != nil }) else {
            throw ImpactError("Every reference must remain a regular tracked file at both revisions")
        }
        // Binary diffs have no textual hunks and carry requiresFallback. Only
        // these independently authenticated, existing regular references may be
        // omitted from the general source-membership ambiguity check. Moves,
        // new/deleted files and every other unclassified input remain failures.
        guard let membership = files.evidence.membershipChanges,
              membership.classify(omitting: paths.union(documentation)).failure == nil else {
            throw ImpactError("Unclassified membership changes outside verified case references")
        }
        for (key, file) in current.sources {
            guard file.parserVersion == SwiftSourceSnapshot.currentParserVersion,
                  let id = file.sourceIdentity(storedAs: key), file.diagnostics.isEmpty,
                  let blob = after.regularBlobs[id.path], let prior = before.regularBlobs[id.path],
                  file.sourceBlobIDs?.contains(blob) == true,
                  prior == blob || (editedSources.contains(id.path) && source.base[key]?.sourceBlobIDs?.contains(prior) == true)
            else { throw ImpactError("Changed or unauthenticated compiled source " + key) }
        }
        // Package manifests and maintenance scripts can be tracked Swift without
        // belonging to a compiled target. Their mere presence is not a reader
        // of a case-only reference. Require identical regular Git blobs; a scope
        // cannot hide an edited, removed or newly compiled historical source.
        for (path, file) in source.unownedBaseSources {
            guard file.parserVersion == SwiftSourceSnapshot.currentParserVersion,
                  file.diagnostics.isEmpty, let blob = before.regularBlobs[path],
                  after.regularBlobs[path] == blob, file.sourceBlobIDs?.contains(blob) == true else {
                throw ImpactError("Changed or unauthenticated uncompiled source " + path)
            }
        }
        for (module, boundaries) in current.generatedSourceBoundaries ?? [:] {
            for boundary in boundaries {
                guard boundary.module == module, current.modules.values.contains(module) else {
                    throw ImpactError("Generated reference input has no matching module: " + boundary.logicalPath)
                }
                try GeneratedReferenceInputs.validate(boundary, artifact: artifact)
            }
        }
        return files
    }
}
