// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import SwiftSyntax

extension SwiftTestingReview {
    /// Re-run the normal binder with only verified witness invocations closed.
    /// Its argument, metadata, enclosing-suite and unknown-owner checks still
    /// have to pass. Never publish this projection as a compiler graph.
    func scopes() -> (decisions: [SwiftTestingReviewDecision], cleared: Set<String>, observers: Set<String>) {
        let old = source.mappings?.swiftTestingScopeRules ?? []
        let new = current.mappings?.swiftTestingScopeRules ?? []
        var decisions: [SwiftTestingReviewDecision] = []
        var callbacks = Set<String>(), candidates = Set<String>(), retained = Set<String>()
        let rules = new + old.filter { prior in !new.contains { $0.target == prior.target && $0.trait == prior.trait } }
        for rule in rules.sorted(by: { ($0.target, $0.trait) < ($1.target, $1.trait) }) {
            var decision = SwiftTestingReviewDecision(target: rule.target, effect: rule.effect.rawValue, trait: rule.trait,
                status: "unproven", reason: "", tests: rule.consumers.sorted(), excludedFromFallback: [], retainedObservers: [])
            do {
                guard new.contains(rule), old.contains(rule),
                      let head = current.mappings, let base = source.mappings,
                      let definition = head.fixtureStates?[rule.state], let prior = base.fixtureStates?[rule.state],
                      try head.expanded(definition) == base.expanded(prior) else {
                    throw ImpactError("Missing or changed scope, runner or observer evidence at base or head")
                }
                let state = try head.expanded(definition)
                let inventory = Set(current.tests)
                try state.validateInventory(inventory)
                let readers = try HelperOwnershipRule.matching(state.readers, in: inventory)
                let files = try verifiedFiles()
                let (owner, module) = try target(rule.target)
                guard owner.sourceFiles.contains(rule.source), owner.isUITest == (rule.effect != .caseStorage),
                      current.modulesWithPhysicalSourceLocations.contains(module) else {
                    throw ImpactError("Unverified trait source or target role for " + rule.target)
                }
                _ = try files.pinned(rule.source, blob: rule.sourceBlob)
                let tree = try files.tree(rule.source)
                try SwiftTestingScopeSyntax.validate(rule, in: tree)
                let bound = try bind(rule, module: module)
                let consumers = Set(rule.consumers)
                guard consumers == bound.consumers else {
                    throw ImpactError("Scope consumer inventory differs at " + (consumers.symmetricDifference(bound.consumers).min() ?? rule.target))
                }
                let edit = changed[0]
                let paths = index.paths(to: affected)
                if let hit = paths.path(from: [bound.callback])?.last { throw ImpactError("Changed scoping dependency " + hit) }
                let editingConsumer = consumers.contains { paths.path(from: graph.swiftTestingEntryRoots?[$0] ?? []) != nil }
                let eligible: Set<String>
                if rule.effect == .caseStorage {
                    guard let inventory = current.runtimeInventory, inventory.hosts[rule.target] == [module],
                          inventory.diagnostics.isEmpty, inventory.unavailableTargets?[rule.target] == nil,
                          let modules = inventory.requiredModules(for: rule.target),
                          modules.allSatisfy({ !current.hasUninspectedSwiftInputs(in: $0) && current.unresolvedProductRoles?[$0] == nil }),
                          !modules.contains(String(edit.key.prefix { $0 != ":" })),
                          !editingConsumer, consumers == readers, state.resetBeforeRead.isEmpty else {
                        throw ImpactError("Case storage requires a hostless target, an unrelated edit and exact case readers")
                    }
                    try verifyStorage(rule, in: module, implementation: bound.implementation, files: files)
                    eligible = consumers
                } else {
                    try verifyRunner(rule, implementation: bound.implementation, files: files)
                    if readers.contains(where: { paths.path(from: graph.swiftTestingEntryRoots?[$0] ?? []) != nil }) {
                        guard edit.swiftTestingRole == "test",
                              SwiftTestingScopeSyntax.messageOnly(before: try files.tree(edit.region.path, historical: true),
                                                                  after: try files.tree(edit.region.path)) else {
                            throw ImpactError("Changed UI state observer or launch dependency in " + edit.region.path)
                        }
                    }
                    guard consumers.isSubset(of: readers.union(state.neverReads)) else {
                        throw ImpactError("Incomplete state observer inventory for " + rule.state)
                    }
                    for (path, blob) in state.resetSources.sorted(by: { $0.key < $1.key }) {
                        _ = try files.pinned(path, blob: blob)
                    }
                    eligible = consumers.intersection(state.neverReads.union(state.resetBeforeRead))
                    for test in eligible.sorted() {
                        let (body, path, entry) = try consumerBody(test, module: module, files: files)
                        if state.resetBeforeRead.contains(test) {
                            guard state.resetSources[path] != nil, SwiftTestingScopeSyntax.reset(body, for: rule) else {
                                throw ImpactError("Missing verified reset before read for " + test)
                            }
                        } else {
                            guard SwiftTestingScopeSyntax.independent(body) else { throw ImpactError("Unverified UI state access in " + test) }
                            try SwiftTestingConsumerProof.verify(entry, test: test, graph: graph)
                        }
                    }
                    let observers = readers.subtracting(eligible)
                    retained.formUnion(observers)
                    decision.retainedObservers = observers.sorted()
                }
                callbacks.insert(bound.callback)
                candidates.formUnion(eligible)
                decision.status = "applied"
                decision.reason = rule.rationale
                decision.excludedFromFallback = eligible.sorted()
            } catch { decision.reason = String(describing: error) }
            decisions.append(decision)
        }
        guard !callbacks.isEmpty else { return (decisions, [], []) }
        var projection = graph
        SwiftTestingDiscoveryRoots.restore(modules: current.modules, sources: current.sources, graph: &projection,
                                           reviewedScopes: callbacks)
        let cleared = candidates.subtracting(retained).filter { test in
            let previous = Set(graph.testDiagnostics[test] ?? [])
            let remaining = Set(projection.testDiagnostics[test] ?? [])
            return graph.hasCompleteTestRoots(for: test) && projection.hasCompleteTestRoots(for: test) &&
                graph.swiftTestingEntryRoots?[test] == projection.swiftTestingEntryRoots?[test] &&
                !previous.isDisjoint(with: SwiftTestingDiscoveryRoots.runtimeDiagnostics) &&
                remaining.isDisjoint(with: SwiftTestingDiscoveryRoots.runtimeDiagnostics) &&
                !remaining.contains(SwiftTestingDiscoveryRoots.missingEvidence)
        }
        for i in decisions.indices {
            decisions[i].excludedFromFallback.removeAll { !cleared.contains($0) }
        }
        return (decisions, cleared, retained)
    }

    private func bind(_ rule: SwiftTestingScopeRule, module: String) throws
        -> (callback: String, implementation: FunctionNode, consumers: Set<String>) {
        let prefix = rule.trait + ".provideScope(for:testCase:performing:)"
        let implementations = (index.byFile[rule.source] ?? []).compactMap { graph.functions[$0] }.filter {
            $0.module == module && $0.name == prefix && $0.nominalTypeContext == module + "." + rule.trait
        }
        guard implementations.count == 1, let implementation = implementations.first else {
            throw ImpactError("Cannot resolve concrete callback " + module + "." + prefix)
        }
        var consumers = Set<String>(), callbacks = Set<String>()
        for factory in graph.functions.values where factory.module == module {
            guard let traits = factory.swiftTestingRuntimeTraits,
                  traits.producers.contains(where: { graph.functions[$0]?.name == rule.trait + ".init()" }) else { continue }
            guard SwiftTestingRuntimeProof.construction(factory, in: graph),
                  let witnesses = factory.swiftTestingRuntimeWitnesses, traits.witnessCount == witnesses.count else {
                throw ImpactError("Incomplete trait witness inventory at " + factory.id)
            }
            let matches = witnesses.filter { id, scope in
                guard scope, let node = graph.functions[id], node.module == module,
                      node.swiftTestingScopeFlow?.forwards == [implementation.id: 2],
                      node.compilerReferences == [implementation.id], node.dependencies == [implementation.id] else { return false }
                return true
            }
            guard matches.count == 1, let callback = matches.keys.first else {
                throw ImpactError("Unverified TestScoping provider at " + factory.id)
            }
            callbacks.insert(callback)
            for (test, roots) in graph.tests where test.hasPrefix(rule.target + "/") {
                if traits.suite ? roots.contains(callback) : roots.contains(factory.id) { consumers.insert(test) }
            }
        }
        guard callbacks.count == 1, let callback = callbacks.first, !consumers.isEmpty,
              consumers.isSubset(of: Set(current.tests)), consumers.allSatisfy({ graph.swiftTestingEntryRoots?[$0]?.isEmpty == false }) else {
            throw ImpactError("Missing or ambiguous compiler-bound consumers of " + prefix)
        }
        return (callback, implementation, consumers)
    }

    private func consumerBody(_ test: String, module: String, files: TestingReviewFiles) throws -> (CodeBlockSyntax, String, FunctionNode) {
        let name = test.split(separator: "/").dropFirst().joined(separator: ".")
        let entries = (graph.swiftTestingEntryRoots?[test] ?? []).compactMap { graph.functions[$0] }.filter {
            $0.module == module && $0.name == name
        }
        guard entries.count == 1, let entry = entries.first, let path = entry.regions.first?.path,
              !files.evidence.changedPaths.contains(path) || changed[0].ownershipDeclaration != String(name.dropLast(2)),
              let snapshot = current.sources[module + ":" + path] else { throw ImpactError("Missing or edited entry " + test) }
        // Suite construction and any additional entry roots execute outside
        // the method body. A closed test body cannot bound arbitrary init work.
        let companions = (graph.swiftTestingEntryRoots?[test] ?? []).subtracting([entry.id])
        guard companions.allSatisfy({ SwiftTestingRuntimeProof.bounded([$0], in: graph) }) else {
            throw ImpactError("Unverified entry or suite initialization for " + test)
        }
        let matches = snapshot.units.filter { unit in
            unit.swiftTestingRole == "test" && unit.ownershipDeclaration == String(name.dropLast(2)) &&
                unit.containsCompilerLocation(of: entry, physicalModules: [module])
        }
        guard matches.count == 1, let unit = matches.first, unit.conditionalBranch == nil else {
            throw ImpactError("Unknown consumer binding " + test)
        }
        let tree = try files.tree(path)
        let locations = SourceLocationConverter(fileName: path, tree: tree)
        for token in tree.tokens(viewMode: .sourceAccurate) where token.identifier?.name == unit.helperCallableName {
            guard let function = token.parent?.as(FunctionDeclSyntax.self),
                  locations.location(for: function.positionAfterSkippingLeadingTrivia).line == unit.region.startLine,
                  let body = function.body else { continue }
            return (body, path, entry)
        }
        throw ImpactError("Missing consumer body " + test)
    }

    private func verifyStorage(_ rule: SwiftTestingScopeRule, in module: String, implementation: FunctionNode,
                               files: TestingReviewFiles) throws {
        let refs = (implementation.compilerReferences ?? []).compactMap { graph.functions[$0] }
        guard let store = rule.store, let symbols = implementation.compilerReferences,
              symbols.contains("$s10Foundation4UUIDVACycfC"),
              symbols.contains(where: { $0.hasPrefix("$ss9TaskLocalC30withValueNonisolatedNonsending") }),
              let address = refs.first(where: { $0.module == module && $0.name == store + ".$current.unsafeMutableAddressor" }),
              refs.contains(where: { $0.module == module && $0.name == store + ".init(directory:makePreferences:)" }),
              refs.contains(where: { $0.name.hasPrefix("closure #1 in ") && $0.compilerReferences == ["$sSo14NSUserDefaultsC9suiteNameABSgSSSg_tcfC",
                  "$ss17_assertionFailure__4file4line5flagss5NeverOs12StaticStringV_A2HSus6UInt32VtF"] }),
              refs.contains(where: { $0.name.hasPrefix("closure #2 in ") && SwiftTestingRuntimeProof.continuationBounded($0.id, in: graph) }),
              refs.contains(where: { $0.name.hasPrefix("$defer") && $0.dynamicDeclarations.isSuperset(of: ["UserDefaults.removePersistentDomain", "FileManager.removeItem"]) }),
              implementation.dynamicDeclarations.contains("FileManager.createDirectory") else {
            throw ImpactError("Unverified TaskLocal binding, factory or teardown in " + rule.trait)
        }
        let getters = Set(graph.functions.values.filter { $0.module == module && $0.name == "static " + store + ".current.getter" }.map(\.id))
        guard getters.count == 1, let getter = getters.first,
              graph.functions[getter]?.compilerReferences == [address.id, "$ss9TaskLocalC8get_aeicxyF"] else {
            throw ImpactError("Missing or ambiguous TaskLocal getter for " + store)
        }
        let paths = index.paths(to: getters)
        for test in current.tests.sorted() where test.hasPrefix(rule.target + "/") {
            let reads = paths.path(from: graph.swiftTestingEntryRoots?[test] ?? []) != nil
            guard rule.consumers.contains(test) == reads else { throw ImpactError("Unverified storage handle reader " + test) }
            if reads {
                let (body, _, entry) = try consumerBody(test, module: module, files: files)
                guard let operations = SwiftTestingScopeSyntax.storageOperations(body, store: store) else {
                    throw ImpactError("Escaped or unverified case storage in " + test)
                }
                try SwiftTestingConsumerProof.verify(entry, test: test, graph: graph, getter: getter, operations: operations)
            }
        }
    }

    private func verifyRunner(_ rule: SwiftTestingScopeRule, implementation: FunctionNode, files: TestingReviewFiles) throws {
        guard let path = rule.runner, let blob = rule.runnerBlob, let app = rule.application,
              let evidence = try? files.pinned(path, blob: blob),
              let runner = try? JSONDecoder().decode([String: String].self, from: evidence),
              runner == ["application": app, "workers": "exclusiveDevice", "completion": "checkedBeforeReuse", "persistence": "noSharedData"] else {
            throw ImpactError("Missing worker isolation, cleanup completion or persistence evidence for " + rule.trait)
        }
        guard let forwarding = implementation.swiftTestingScopeFlow, forwarding.parameter == 2,
              forwarding.forwards.count == 1, let next = forwarding.forwards.first, next.value == 0,
              let cleanup = graph.functions[next.key], cleanup.nominalTypeContext == implementation.nominalTypeContext,
              cleanup.name == rule.trait + ".withCleanup(_:)", cleanup.regions.contains(where: { $0.path == rule.source }),
              let refs = cleanup.compilerReferences, let deferred = refs.compactMap({ graph.functions[$0] }).first(where: { $0.name.hasPrefix("$defer") }) else {
            throw ImpactError("Missing bound cleanup for " + rule.trait)
        }
        if rule.effect == .applicationSession {
            guard refs.contains("$sSo15XCUIApplicationC16bundleIdentifierABSS_tcfC"),
                  cleanup.dynamicDeclarations.contains("XCUIApplication.launch"),
                  deferred.dynamicDeclarations.contains("XCUIApplication.terminate"),
                  deferred.compilerReferences?.contains(where: { graph.functions[$0]?.dynamicDeclarations.contains("XCUIApplication.wait") == true }) == true else {
                throw ImpactError("Unknown launch, termination or wait in " + rule.trait)
            }
        } else if !deferred.dynamicDeclarations.isSuperset(of: ["XCUIDevice.shared", "XCUIDevice.orientation"]) {
            throw ImpactError("Unknown orientation cleanup in " + rule.trait)
        }
    }
}
