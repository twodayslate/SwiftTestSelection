// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

/// Explicit consumer review of SDK and application effects, never inferred
/// purity from successful execution or feature membership.
public struct HelperOwnershipRuntimeReview: Codable, Equatable, Sendable {
    public var context: HelperOwnershipRuntimeContext
    public var guarantees: [String]
    public var evidence: String
    public var witnesses: [HelperOwnershipRuntimeWitnessReview]? = nil
    public var files: [HelperOwnershipRuntimeFileReview]? = nil

    public static let requiredGuarantees = [
        "runner-imported-actor-identities-are-authenticated",
        "runner-imported-witness-identities-and-conformances-are-authenticated",
        "runner-compiled-dependency-bindings-are-authenticated",
        "predicate-block-bindings-cannot-invoke-project-code",
        "callbacks-complete-before-return",
        "application-and-sdk-effects-have-only-declared-state-observers",
        "application-cannot-observe-compared-runner-source-files",
        "runtime-cannot-invoke-reviewed-declarations-or-test-selectors"
    ]

    func matches(_ expected: HelperOwnershipRuntimeContext) -> Bool {
        context == expected && Set(guarantees) == Set(Self.requiredGuarantees) &&
            guarantees.count == Self.requiredGuarantees.count &&
            (witnesses?.allSatisfy { review in
                review.isValid && expected.witnessCandidates?[review.caller].map {
                    $0.body == review.body && Set(review.symbols).isSubset(of: Set($0.symbols))
                } == true
            } ?? true) &&
            Set(witnesses?.map(\.caller) ?? []).count == (witnesses?.count ?? 0) &&
            (files?.allSatisfy { $0.isValid && expected.fileCandidates?[$0.caller] == $0.body } ?? true) &&
            Set(files?.map(\.caller) ?? []).count == (files?.count ?? 0) &&
            !evidence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// Independent review of every path producer in an exact dependency body.
/// This closes file-input checks only; callbacks and selector dispatch remain checked.
public struct HelperOwnershipRuntimeFileReview: Codable, Equatable, Sendable {
    public var caller: String
    public var body: String
    public var guarantees: [String]
    public var evidence: String

    public static let requiredGuarantees = [
        "all-file-path-and-request-producers-are-authenticated",
        "file-operations-cannot-observe-compared-runner-sources"
    ]

    var isValid: Bool {
        !caller.isEmpty && !body.isEmpty &&
            Set(guarantees) == Set(Self.requiredGuarantees) && guarantees.count == Self.requiredGuarantees.count &&
            !evidence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func matches(_ node: FunctionNode) -> Bool {
        isValid && caller == node.id && body == HelperBindingContracts.digest(node) &&
            node.compilerReferences != nil && node.fileOperandCallees != nil
    }
}

public struct HelperOwnershipRuntimeWitnessCandidate: Codable, Equatable, Sendable {
    public var body: String
    public var symbols: [String]
}

/// An independent producer review for exact SDK witness calls in a captured
/// dependency body. The enclosing runtime context also authenticates every
/// upstream source and excluded test closure; a body digest alone is insufficient.
public struct HelperOwnershipRuntimeWitnessReview: Codable, Equatable, Sendable {
    public var caller: String
    public var body: String
    public var symbols: [String]
    public var guarantees: [String]
    public var evidence: String

    public static let requiredGuarantees = [
        "all-concrete-and-erased-operand-producers-are-authenticated",
        "reviewed-witnesses-cannot-invoke-unmodeled-project-code"
    ]

    var isValid: Bool {
        !caller.isEmpty && !body.isEmpty && !symbols.isEmpty && Set(symbols).count == symbols.count &&
            symbols.allSatisfy(Self.supports) &&
            Set(guarantees) == Set(Self.requiredGuarantees) && guarantees.count == Self.requiredGuarantees.count &&
            !evidence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func supports(_ symbol: String) -> Bool {
        SDKReceiverContracts.consumesRuntimeWitness(symbol) || XCTestFoundationCallbacks.supportsOperandReview(symbol)
    }

    func matches(_ node: FunctionNode) -> Bool {
        isValid && caller == node.id && body == HelperBindingContracts.digest(node) &&
            node.receiverGenericCalls != nil &&
            node.compilerReferences.map { Set(symbols).isSubset(of: $0) } == true
    }
}

/// Exact file bytes, build/runtime identity and complete compiled closures of
/// the proposed exclusions. Changing a caller, lifecycle root, external symbol
/// or source file invalidates the review.
public struct HelperOwnershipRuntimeContext: Codable, Equatable, Sendable {
    public var version = 4
    public var baseRevision: String
    public var headRevision: String
    public var baseSources: String
    public var headSources: String
    public var changedPaths: [String]
    public var ownership: String
    public var buildContext: String
    public var compilerInputs: String
    public var compiledTests: [String: String]
    public var runnerModules: [String]? = nil
    public var witnessCandidates: [String: HelperOwnershipRuntimeWitnessCandidate]? = nil
    public var fileCandidates: [String: String]? = nil

    static func capture(current: XcodeTestGraph, source: XcodeHeadOnlySources,
                        tests: Set<String>, policy: ExpandedOwnership) -> Self? {
        guard let artifact = current.buildArtifact,
              artifact.helperFormattingBuild?.matches(artifact) == true,
              let binding = artifact.helperBindingBuild, binding.matches(artifact),
              binding.fingerprint == artifact.helperBindingInputs,
              artifact.simulatorRuntimes?.isEmpty == false,
              let evidence = source.runtimeBoundaryEvidence,
              let module = current.modules[policy.rule.target],
              let graph = current.dependencies, !tests.isEmpty else { return nil }
        func sources(_ snapshots: [String: SwiftSourceSnapshot], unowned: [String: SwiftSourceSnapshot] = [:]) -> String? {
            var files: [String: String] = [:]
            for (prefix, values) in [("owned:", snapshots), ("unowned:", unowned)] {
                for (key, value) in values {
                    guard value.diagnostics.isEmpty, let blobs = value.sourceBlobIDs, !blobs.isEmpty else { return nil }
                    files[prefix + key] = blobs.sorted().joined(separator: "\n")
                }
            }
            return files.isEmpty ? nil : try? XcodeGraphCache.key(files)
        }
        // A scoped query may carry head placeholders for unrelated app files.
        // Git's complete base revision authenticates those historical bytes;
        // the independently audited runner inventory is identical in every scope.
        let runner = source.base.filter { $0.key.hasPrefix(module + ":") }
        guard let base = sources(runner, unowned: source.unownedBaseSources), let head = sources(current.sources) else { return nil }
        var compiled: [String: String] = [:]
        var witnesses: [String: HelperOwnershipRuntimeWitnessCandidate] = [:]
        var files: [String: String] = [:]
        for test in tests.sorted() {
            guard let roots = graph.tests[test], !roots.isEmpty, roots.allSatisfy({ graph.functions[$0] != nil }),
                  graph.testDiagnostics[test]?.isEmpty ?? true else { return nil }
            var pending = Array(roots), nodes: [String: String] = [:]
            while let id = pending.popLast() {
                if nodes[id] != nil { continue }
                guard let node = graph.functions[id] else {
                    // SDK bodies are not captured. Their exact referenced
                    // identities remain part of the explicit effect review.
                    nodes[id] = "external"
                    continue
                }
                nodes[id] = HelperBindingContracts.digest(node)
                if node.regions.isEmpty, XCTestSourceFileAccess.isFileInputCandidate(node, in: graph) {
                    files[id] = nodes[id]!
                }
                if node.regions.isEmpty, let references = node.compilerReferences {
                    let symbols = references.filter(HelperOwnershipRuntimeWitnessReview.supports).sorted()
                    if !symbols.isEmpty { witnesses[id] = .init(body: nodes[id]!, symbols: symbols) }
                }
                pending.append(contentsOf: node.dependencies)
                // External references stay in the caller digest. Only captured
                // implementations extend this closure.
                pending.append(contentsOf: (node.compilerReferences ?? []).filter { graph.functions[$0] != nil })
            }
            compiled[test] = try? XcodeGraphCache.key(nodes)
        }
        guard compiled.count == tests.count else { return nil }
        // Expansion moves named-state associations and contracts out of the
        // rule. Bind them too, canonicalizing their sets across processes.
        var scope = policy
        scope.rule.runtimeReview = nil
        return .init(baseRevision: evidence.baseRevision, headRevision: evidence.headRevision,
                     baseSources: base, headSources: head, changedPaths: evidence.changedPaths.sorted(),
                     ownership: HelperBindingContracts.digest(scope),
                     buildContext: HelperFormattingContracts.buildContext(current),
                     compilerInputs: binding.fingerprint, compiledTests: compiled,
                     runnerModules: current.runtimeInventory?.importedModules(from: [module])?.sorted(),
                     witnessCandidates: witnesses, fileCandidates: files)
    }
}
