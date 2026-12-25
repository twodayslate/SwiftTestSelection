// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

/// Reviewable compiler evidence for each lifecycle stage. This report grants no
/// isolation contract: process/import ownership and state ownership are separate
/// from binding a factory or recognizing a callback's control flow.
public struct SwiftTestingRuntimeAudit: Encodable, Sendable {
    public struct Callback: Encodable, Sendable {
        var supported: Bool
        var scope: Bool
        var continuationPathsBounded: Bool
        var evidence: [Effect]
        var truncated: Bool
    }
    public struct Effect: Encodable, Sendable {
        var symbol: String
        var scope: Bool
        var name: String
        var path: [String]
        var regions: [SourceRegion]
        var reasons: [String]
        var state: [String]?
        var dynamicDispatch: [String]
        var references: [String]?
    }
    public struct Factory: Encodable, Sendable {
        var module: String
        var consumers: [String]
        var construction: Bool
        var completeWitnessInventory: Bool
        var traits: Bool
        var argumentIteration: Bool
        var producers: [String]
        var witnesses: [String: Bool]?
        var argumentProviders: [String]?
        var argumentElementTypes: [String: String]?
        var argumentConformanceInventoryComplete: Bool?
        var argumentTypesAuthenticated: Bool?
        var argumentAuthenticationFailures: [String: String]?
    }
    public struct ClangInputs: Encodable, Sendable {
        var verified: Bool
        var failure: String?
        var packageCheckouts: [String]
    }
    public var clangInputs: ClangInputs? = nil
    public var schemaVersion = 1
    public var revision: String?
    public var toolchain: String
    public var runtimeInventory: XcodeRuntimeInventory?
    public var generatedSourceBoundaries: [String: [GeneratedSourceBoundary]]? = nil
    public var unsupportedSourceInputs: [String: [String]]? = nil
    public var graphDiagnostics: [String]
    public var testDiagnostics: [String: [String]]
    public var discoveryEffects: [String: [String]]
    public var processes: [String: SwiftTestingProcessAudit]
    public var factories: [String: Factory]
    public var callbacks: [String: Callback]

    public static func inspect(_ snapshot: XcodeTestGraph) throws -> Self {
        guard let graph = snapshot.dependencies else { throw ImpactError("Runtime audit requires a compiler dependency graph") }
        var consumers: [String: Set<String>] = [:]
        for (test, roots) in graph.tests {
            for id in roots { consumers[id, default: []].insert(test) }
        }
        var factories: [String: Factory] = [:], roots: [String: Bool] = [:]
        for id in Set(graph.swiftTestingSuiteWitnesses?.values.flatMap { $0 } ?? []) {
            roots[id] = graph.functions[id]?.swiftTestingScopeFlow != nil ||
                graph.functions[id]?.swiftTestingRuntimeBody?.scopeForwarding != nil
        }
        for node in graph.functions.values where node.compilerReferences?.contains(where: SwiftTestingFactoryProof.isFactory) == true {
            let witnesses = node.swiftTestingRuntimeWitnesses
            let producers = node.swiftTestingRuntimeTraits?.producers ?? (node.swiftTestingTraitProducers ?? []).sorted()
            for producer in producers { roots[producer] = false }
            for (id, scope) in witnesses ?? [:] { roots[id] = scope }
            factories[node.id] = Factory(module: node.module, consumers: (consumers[node.id] ?? []).sorted(),
                construction: SwiftTestingRuntimeProof.construction(node, in: graph),
                completeWitnessInventory: witnesses?.isEmpty == false && node.swiftTestingRuntimeTraits?.witnessCount == witnesses?.count,
                traits: SwiftTestingRuntimeProof.traits(node, in: graph),
                argumentIteration: SwiftTestingRuntimeProof.arguments(node, in: graph), producers: producers,
                witnesses: witnesses, argumentProviders: node.swiftTestingRuntimeArguments?.providers,
                argumentElementTypes: node.swiftTestingRuntimeArguments?.elementTypes,
                argumentConformanceInventoryComplete: node.swiftTestingRuntimeArguments?.conformanceInventoryComplete,
                argumentTypesAuthenticated: node.swiftTestingRuntimeArguments?.typesAuthenticated,
                argumentAuthenticationFailures: node.swiftTestingRuntimeArguments?.authenticationFailures)
        }
        var callbacks: [String: Callback] = [:]
        struct Context: Hashable {
            var symbol: String
            var scope: Bool
        }
        for (root, scope) in roots {
            let supported = SwiftTestingRuntimeProof.bounded([root], in: graph, scope: scope)
            var evidence: [Effect] = [], visited = Set<Context>(), pending = [(Context(symbol: root, scope: scope), [root])], cursor = 0
            // The report is bounded independently of the proof. Truncation is
            // explicit and cannot turn an unsupported callback into a proof.
            while !supported && cursor < pending.count && visited.count < 512 {
                let (context, path) = pending[cursor]; cursor += 1
                let id = context.symbol
                guard visited.insert(context).inserted else { continue }
                if !context.scope, SwiftTestingRuntimeProof.defaults.contains(id), graph.functions[id]?.hasProjectRuntimeContext != true { continue }
                guard let node = graph.functions[id] else {
                    evidence.append(Effect(symbol: id, scope: context.scope, name: id, path: path, regions: [], reasons: ["Missing compiler body"],
                        state: nil, dynamicDispatch: [], references: nil)); continue
                }
                // The TaskLocal contract has already checked the wrapper's
                // storage and lifetime. Continue at the borrowed callback so
                // those checked SDK operations are not reported as failures.
                if context.scope, let callback = SwiftTestingTaskLocalProof.continuation(node, in: graph) {
                    pending.append((Context(symbol: callback, scope: true), path + [callback]))
                    continue
                }
                var reasons: [String] = []
                if ![1, 2, 3].contains(node.swiftTestingRuntimeBody?.version ?? 0) { reasons.append("No supported runtime instruction/control-flow proof") }
                if let body = node.swiftTestingRuntimeBody, (body.scopeForwarding != nil) != context.scope {
                    reasons.append(context.scope ? "Evidence for an ordinary call does not prove callback forwarding" :
                        "Evidence for callback forwarding does not prove an ordinary call")
                }
                if node.stateAccesses == nil { reasons.append("Missing state-access evidence") }
                else if node.stateAccesses?.isEmpty == false { reasons.append("Shared storage requires an ownership contract") }
                if node.mayDestroyValue != false && !SwiftTestingRuntimeProof.hasMainActorLifetime(node, in: graph) {
                    reasons.append("Value destruction requires a lifetime/effect contract")
                }
                if !node.dynamicDeclarations.isEmpty { reasons.append("Dynamic dispatch requires receiver/effect evidence") }
                reasons += node.uncertainties.sorted()
                if node.compilerReferences == nil { reasons.append("Missing direct-reference provenance") }
                else if node.dependencies != node.compilerReferences { reasons.append("Additional dispatch/runtime dependencies") }
                if !reasons.isEmpty {
                    evidence.append(Effect(symbol: id, scope: context.scope, name: node.name, path: path, regions: node.regions, reasons: reasons,
                        state: node.stateAccesses?.sorted(), dynamicDispatch: node.dynamicDeclarations.sorted(),
                        references: node.compilerReferences?.sorted()))
                }
                var forwarded = Set<String>()
                if context.scope {
                    if node.swiftTestingRuntimeBody?.version == 2 {
                        forwarded.formUnion(node.swiftTestingScopeFlow?.forwards.keys.map { $0 } ?? [])
                    } else if let target = node.swiftTestingRuntimeBody?.scopeForwarding, target != "invoke" {
                        forwarded.insert(target)
                    }
                }
                for ref in (node.compilerReferences ?? []).sorted() {
                    if ref == SwiftTestingMainActorLifetime.getter, SwiftTestingRuntimeProof.hasMainActorLifetime(node, in: graph) { continue }
                    let next = Context(symbol: ref, scope: forwarded.contains(ref))
                    if !visited.contains(next) { pending.append((next, path + [ref])) }
                }
            }
            callbacks[root] = Callback(supported: supported, scope: scope, continuationPathsBounded: scope && SwiftTestingRuntimeProof.continuationBounded(root, in: graph), evidence: evidence, truncated: !supported && cursor < pending.count)
        }
        let discovery = graph.functions.filter { SwiftTestingDiscoveryRoots.isDiscoveryRoot($0.key) }
            .mapValues { $0.uncertainties.sorted() }
        let clang: ClangInputs? = snapshot.buildArtifact.flatMap { artifact in
            artifact.headOnlyBuildEvidence.map { proof in
                let failure = proof.clangInputFailure ?? proof.clangPackageInputs?.validationFailure() ?? artifact.helperBindingBuildFailure
                return ClangInputs(verified: proof.matches(artifact) && proof.version == HeadOnlyBuildEvidence.currentVersion &&
                    proof.hasOnlySystemClangInputs == true && failure == nil, failure: failure,
                    packageCheckouts: (proof.clangPackageInputs?.inventories.keys.map { $0 } ?? []).sorted())
            }
        }
        return Self(clangInputs: clang, revision: snapshot.buildArtifact?.revision, toolchain: graph.toolchain,
            runtimeInventory: snapshot.runtimeInventory, generatedSourceBoundaries: snapshot.generatedSourceBoundaries,
            unsupportedSourceInputs: snapshot.unsupportedSourceInputs, graphDiagnostics: graph.diagnostics,
            testDiagnostics: graph.testDiagnostics, discoveryEffects: discovery,
            processes: Set(snapshot.targets.filter(\.isTest).map(\.name)).reduce(into: [:]) {
                $0[$1] = SwiftTestingProcessAudit(target: $1, current: snapshot, graph: graph)
            }, factories: factories, callbacks: callbacks)
    }
}
