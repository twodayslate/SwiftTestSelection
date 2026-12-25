// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

/// A registration digest alone cannot distinguish an eager initializer from a
/// deferred test thunk. Publish the actual inventory that must be reviewed.
public struct SwiftTestingProcessAudit: Encodable, Sendable {
    public var hosts: [String]?
    public var modules: [String]?
    public var processModules: [String: [String]]?
    public var factories: [String]?
    public var eagerDependencies: [String]?
    public var failure: String?
    /// Preserve native inventory failures even when an earlier role/startup
    /// guard also rejects the process. The summary must not hide the actual
    /// unverified product, injected image or loader reference.
    public var linkedFailure: String?

    init(target: String, current: XcodeTestGraph, graph: DependencyGraph) {
        linkedFailure = graph.swiftTestingProcessFailures?[target]
        hosts = current.runtimeInventory?.hosts[target]?.sorted()
        modules = current.runtimeInventory?.requiredModules(for: target)?.sorted()
        processModules = current.runtimeInventory?.processModules(for: target).map {
            Dictionary(uniqueKeysWithValues: $0.map { ($0.key.rawValue, $0.value.sorted()) })
        }
        guard current.runtimeInventory?.diagnostics.isEmpty == true,
              current.runtimeInventory?.unavailableTargets?[target] == nil,
              let module = current.modules[target], let owner = current.targets.first(where: { $0.name == target }) else {
            failure = "Missing verified hostless startup inventory for " + target
            return
        }
        if owner.isUITest {
            // The application is a separate process. Its startup does not
            // register tests in the SDK agent. Its execution dependencies and
            // all trait/callback effects remain independently modeled.
            guard graph.swiftTestingSDKRunnerTargets?.contains(target) == true,
                  let roles = current.runtimeInventory?.processModules(for: target),
                  Set(roles.keys) == [.uiRunner, .applicationUnderTest],
                  let runner = roles[.uiRunner], runner.contains(module) else {
                failure = "Unverified UI runner/application startup inventory for " + target
                return
            }
            modules = runner.sorted()
        } else if hosts != [module] {
            failure = "Missing verified hostless startup inventory for " + target
            return
        }
        guard let modules else {
            failure = "Missing linked process modules for " + target
            return
        }
        let root = SwiftTestingDiscoveryRoots.processRoot(target)
        guard graph.swiftTestingProcessInventoryVersion == LinkedTestingRecords.inventoryVersion,
              let linked = graph.swiftTestingFactoriesByTarget?[target], !linked.isEmpty,
              let process = graph.functions[root], process.dynamicDeclarations.isEmpty,
              process.uncertainties.isSubset(of: [SwiftTestingDiscoveryRoots.unresolvedEffects]),
              let registrations = graph.swiftTestingRegisteredFactories else {
            failure = "Missing linked registration inventory for " + target + (graph.swiftTestingProcessFailures?[target].map { ": " + $0 } ?? "")
            return
        }
        factories = linked.sorted()
        let local = registrations[module] ?? []
        guard !local.isEmpty, local.isSubset(of: linked) else {
            failure = "Unverified local registrations in " + module
            return
        }
        for name in modules {
            if let missing = registrations[name]?.subtracting(linked).min() {
                failure = "Unverified linked registration " + missing
                return
            }
        }
        var extra = process.dependencies.subtracting(linked)
        for id in linked.sorted() {
            guard let node = graph.functions[id], modules.contains(node.module), registrations[node.module]?.contains(id) == true,
                  let references = node.compilerReferences, references.contains(where: SwiftTestingFactoryProof.isFactory),
                  let eager = node.swiftTestingDiscoveryReferences, eager.isSubset(of: references),
                  eager.contains(where: SwiftTestingFactoryProof.isFactory) else {
                failure = "Missing registered factory or eager operands for " + id
                return
            }
            extra.subtract(eager)
        }
        var pending = linked.union(extra).sorted(), visited = Set<String>(), cursor = 0
        while cursor < pending.count {
            let id = pending[cursor]
            cursor += 1
            guard visited.insert(id).inserted else { continue }
            guard let node = graph.functions[id], modules.contains(node.module), let references = node.compilerReferences,
                  node.dynamicDeclarations.isEmpty, node.stateAccesses == [], node.uncertainties.isEmpty,
                  node.hasModeledDiscoveryInstructions == true || SwiftTestingRuntimeProof.bounded([id], in: graph) else {
                failure = "Unknown eager observer or missing compiler evidence at " + id
                return
            }
            let factory = linked.contains(id)
            var additional = node.dependencies.subtracting(references)
            if factory, let witnesses = node.swiftTestingRuntimeWitnesses,
               node.swiftTestingRuntimeTraits?.witnessCount == witnesses.count {
                additional.subtract(witnesses.keys)
            }
            let inputs = factory ? node.swiftTestingDiscoveryReferences ?? references : references
            var children = additional
            for symbol in inputs.sorted() {
                if SwiftTestingDiscoveryEffects.metadataCallees.contains(symbol) || (factory && SwiftTestingFactoryProof.isFactory(symbol)) {
                    guard graph.functions[symbol]?.hasProjectRuntimeContext != true else {
                        failure = "Shadowed SDK dependency " + symbol
                        return
                    }
                } else { children.insert(symbol) }
            }
            if node.mayDestroyValue != false && !(factory && SwiftTestingRuntimeProof.construction(node, in: graph)) {
                // A reviewed factory can pass a concrete scalar from another
                // initializer into the trait constructor. Check every non-SDK
                // operand, including the transitive producer body and cleanup.
                guard factory, node.mayDestroyValue == true, let traits = node.swiftTestingRuntimeTraits,
                      traits.version == 1, !traits.producers.isEmpty, Set(traits.producers).isSubset(of: children),
                      children.allSatisfy({ graph.functions[$0]?.swiftTestingRuntimeBody?.trivialResult == true &&
                          SwiftTestingRuntimeProof.bounded([$0], in: graph) }) else {
                    failure = "Unverified eager lifetime at " + id
                    return
                }
            }
            pending.append(contentsOf: children.sorted())
        }
        eagerDependencies = visited.subtracting(linked).sorted()
    }
}

extension SwiftTestingReview {
    func discovery(uncertain: Set<String>, unverified: Set<String>) -> [SwiftTestingReviewDecision] {
        let before = source.mappings?.swiftTestingDiscoveryRules ?? []
        let after = current.mappings?.swiftTestingDiscoveryRules ?? []
        return Set((before + after).map(\.target)).sorted().map { name in
            let tests = uncertain.filter { $0.hasPrefix(name + "/") }.sorted()
            var decision = SwiftTestingReviewDecision(target: name, effect: "discovery", status: "unproven",
                reason: "", tests: tests, excludedFromFallback: [], retainedObservers: [])
            do {
                guard let rule = after.first(where: { $0.target == name }), before.contains(rule) else {
                    throw ImpactError("Missing or changed discovery rule at base or head")
                }
                let audit = SwiftTestingProcessAudit(target: name, current: current, graph: graph)
                if let failure = audit.failure { throw ImpactError(failure) }
                let files = try verifiedFiles()
                _ = try target(name)
                guard !unverified.contains(name), audit.hosts == rule.hosts.sorted(), audit.modules == rule.modules.sorted() else {
                    throw ImpactError("Unverified or changed host or linked module inventory for " + name)
                }
                guard audit.factories == rule.factories.sorted() else { throw ImpactError("Changed registration inventory for " + name) }
                guard audit.eagerDependencies == rule.eagerDependencies.sorted() else {
                    let missing = Set(audit.eagerDependencies ?? []).symmetricDifference(rule.eagerDependencies).min()
                    throw ImpactError("Changed eager dependency " + (missing ?? name))
                }
                for (path, blob) in rule.inputs.sorted(by: { $0.key < $1.key }) { _ = try files.pinned(path, blob: blob) }
                // A nominal SIL return type alone does not prove trivial destruction.
                // Check the pinned Swift layout when metadata cleanup needed review.
                for id in rule.factories.sorted() {
                    guard let factory = graph.functions[id], factory.mayDestroyValue == true,
                          !SwiftTestingRuntimeProof.construction(factory, in: graph) else { continue }
                    for symbol in factory.swiftTestingRuntimeTraits?.producers ?? [] {
                        guard let producer = graph.functions[symbol], producer.module == current.modules[name],
                              let path = producer.regions.first?.path, rule.inputs[path] != nil,
                              producer.name.hasSuffix(".init(value:)") else {
                            throw ImpactError("Missing pinned scalar construction for " + symbol)
                        }
                        let type = String(producer.name.dropLast(".init(value:)".count))
                        try SwiftTestingScopeSyntax.requireStruct(type, in: files.tree(path), matching:
                            "struct \(type): SuiteTrait { let value: Int }")
                    }
                }
                let root = SwiftTestingDiscoveryRoots.processRoot(name)
                for test in current.tests.sorted() where test.hasPrefix(name + "/") {
                    guard graph.hasCompleteTestRoots(for: test),
                          graph.testDiagnostics[test]?.contains(SwiftTestingDiscoveryRoots.missingEvidence) != true,
                          graph.swiftTestingEntryRoots?[test] == nil || graph.tests[test]?.contains(root) == true else {
                        throw ImpactError("Incomplete registration evidence for " + test)
                    }
                }
                let unit = changed[0]
                guard !rule.modules.contains(String(unit.key.prefix { $0 != ":" })),
                      !rule.modules.contains(where: { current.hasUninspectedSwiftInputs(in: $0) }),
                      !affected.contains(where: SwiftTestingDiscoveryRoots.isDiscoveryRoot) else {
                    throw ImpactError("Changed or uninspected registration or linked module input " + unit.region.path)
                }
                let roots = Set(rule.factories + rule.eagerDependencies + [root])
                if let hit = affected.intersection(roots).min() { throw ImpactError("Changed eager dependency " + hit) }
                decision.status = "applied"
                decision.reason = rule.rationale
                decision.excludedFromFallback = tests
            } catch { decision.reason = String(describing: error) }
            return decision
        }
    }
}
