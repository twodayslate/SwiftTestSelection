// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

/// Fresh SIL evidence, independent of names or source trait spellings. Unknown
/// instructions, state, ownership, callback uses and legacy captures stay open.
enum SwiftTestingRuntimeProof {
    struct Body: Codable, Equatable, Sendable {
        var version = 1
        var trivialResult: Bool
        /// nil: no callback input; "invoke": invoke the input once; otherwise
        /// the exact direct function receiving that same borrowed input.
        var scopeForwarding: String?
        /// Only native executor-only SDK singleton lifetimes. Missing and
        /// unknown versions cannot authorize a release or an SDK call.
        var mainActorLifetimeVersion: Int? = nil
    }

    struct Traits: Codable, Equatable, Sendable {
        var version = 1
        var suite: Bool
        var kind = ""
        var witnessCount: Int?
        /// One producer for every slot, including repetitions. Empty/mixed SDK
        /// arrays use their existing metadata proof instead of this contract.
        var producers: [String]
        var metadataCleanupCandidate: Bool
    }

    struct Arguments: Codable, Equatable, Sendable {
        var version = 1
        var kind: String
        var providers: [String]
        var typesAuthenticated: Bool? = nil
        var conformanceInventoryComplete: Bool? = nil
        var elementTypes: [String: String]? = nil
        var metadataCleanup: Bool
        /// Complete compiler declaration/conformance inventory for a payload-free
        /// enum. Scalar/String providers need no enum record.
        var enumElements: [String: SwiftTestingArgumentEnums.Element]? = nil
        var scalarElements: [String: SwiftTestingArgumentProtocols.Element]? = nil
        /// Diagnostic only; failed authentication never grants a runtime boundary.
        var authenticationFailures: [String: String]? = nil
    }

    /// Native arrays of compiler-authenticated Swift scalars and literal strings
    /// have no project Collection witnesses or element destruction. Provider effects are checked
    /// independently; a native result type alone does not establish locality.
    static func arguments(_ node: FunctionNode, in graph: DependencyGraph) -> Bool {
        if node.swiftTestingDeferredProviderCount == 0 { return true }
        guard let proof = node.swiftTestingRuntimeArguments, proof.version == 3,
              proof.conformanceInventoryComplete == true,
              proof.authenticationFailures?.isEmpty != false,
              let types = proof.elementTypes, Set(types.keys) == Set(proof.providers),
              proof.typesAuthenticated == true, !proof.providers.isEmpty,
              node.swiftTestingDeferredProviderCount == proof.providers.count else { return false }
        if let elements = proof.enumElements, !Set(elements.keys).isSubset(of: Set(proof.providers)) { return false }
        let scalarIDs = Set(proof.scalarElements?.keys.map { $0 } ?? [])
        let enumIDs = Set(proof.enumElements?.keys.map { $0 } ?? [])
        guard scalarIDs.isDisjoint(with: enumIDs), scalarIDs.union(enumIDs) == Set(proof.providers) else { return false }
        return proof.providers.allSatisfy { id in
            if let element = proof.enumElements?[id] {
                return types[id] == element.type && SwiftTestingArgumentEnums.provider(id, element: element, in: graph)
            }
            guard let type = types[id], let element = proof.scalarElements?[id], element.type == type,
                  SwiftTestingArgumentProtocols.verified(element, in: graph) else { return false }
            guard let provider = graph.functions[id], let refs = provider.compilerReferences else { return false }
            return provider.hasModeledDiscoveryInstructions == true && provider.mayDestroyValue == false &&
                provider.stateAccesses == [] && provider.dynamicDeclarations.isEmpty &&
                provider.uncertainties.isEmpty && provider.dependencies == refs &&
                refs.isSubset(of: SwiftTestingDiscoveryEffects.metadataCallees) &&
                refs.allSatisfy { graph.functions[$0]?.hasProjectRuntimeContext != true }
        }
    }

    static let nativeArgumentScalars: Set<String> = Set(
        ["Bool", "Int", "UInt", "Int8", "UInt8", "Int16", "UInt16", "Int32", "UInt32", "Int64", "UInt64", "Float", "Double", "String"]
            .map { "Swift." + $0 })

    private static let ref = try! NSRegularExpression(pattern: #"^(%\d+) = function_ref @([^ ]+) : "#)
    private static let input = try! NSRegularExpression(pattern: #"(%\d+) : \$@noescape @Sendable @async @callee_guaranteed \(\) -> @error any Error"#)
    private static let call = try! NSRegularExpression(pattern: #"^try_apply (%\d+)(?:<[^>]+>)?\(([^)]*)\) : .* normal bb1, error bb2$"#)

    static func analyze(_ lines: [String]) -> Body? {
        guard let header = lines.first, let entry = lines.first(where: { $0.hasPrefix("bb0(") || $0 == "bb0:" }) else { return nil }
        guard !header.contains("@inout ") else { return nil }
        let output = header.contains(" -> @out ") ? String(entry.dropFirst(4).prefix { $0 != " " }) : nil
        let callbackInputs = input.matches(in: entry, range: NSRange(entry.startIndex..., in: entry))
        guard callbackInputs.count <= 1 else { return nil }
        let callback = callbackInputs.first.map { (entry as NSString).substring(with: $0.range(at: 1)) }
        // Other function-valued inputs (including escaping/erased callbacks)
        // have no bounded execution contract here.
        if header.contains("@callee_") && callback == nil { return nil }
        var references: [String: String] = [:], nilActors = Set<String>()
        var forwarding: String?, calls = 0, callbackUses = 0
        var blocks: [String] = []
        for raw in lines.dropFirst() {
            let line = raw.components(separatedBy: ", loc ")[0].components(separatedBy: ", scope ")[0].components(separatedBy: " // ")[0]
            if line.isEmpty || line.hasPrefix("//") { continue }
            if line.hasPrefix("bb") {
                blocks.append(String(line.prefix { $0 != "(" && $0 != ":" }))
                continue
            }
            if line.hasPrefix("debug_value ") || line.hasPrefix("debug_value_addr ") { continue }
            if let callback, line.range(of: NSRegularExpression.escapedPattern(for: callback) + #"(?!\d)"#, options: .regularExpression) != nil {
                callbackUses += 1
            }
            if let fields = Pattern.groups(ref, in: line) { references[fields[0]] = fields[1]; continue }
            if let fields = Pattern.groups(call, in: line) {
                calls += 1
                if let callback {
                    guard calls == 1, blocks == ["bb0"] else { return nil }
                    let args = fields[1].isEmpty ? [] : fields[1].components(separatedBy: ", ")
                    if fields[0] == callback && args.isEmpty { forwarding = "invoke" }
                    else {
                        // The TestScoping witness forwards the third input to
                        // the concrete implementation's third input unchanged.
                        guard args.count == 4, args[2] == callback,
                              let symbol = references[fields[0]],
                              line.contains("@guaranteed @noescape @Sendable @async @callee_guaranteed () -> @error any Error") else { return nil }
                        forwarding = symbol
                    }
                } else if references[fields[0]] == nil { return nil }
                continue
            }
            let rhs = line.range(of: " = ").map { String(line[$0.upperBound...]) } ?? line
            let op = rhs.prefix { $0 != " " }
            switch op {
            case "apply":
                // Direct nonthrowing calls only; an address is not permission
                // to invoke an arbitrary function supplied by the test runtime.
                let operand = String(rhs.dropFirst(6).prefix { $0 != "(" && $0 != "<" })
                guard references[operand] != nil, callback == nil else { return nil }
            case "enum":
                if rhs == "enum $Optional<any Actor>, #Optional.none!enumelt",
                   let end = line.range(of: " = ") { nilActors.insert(String(line[..<end.lowerBound])) }
            case "hop_to_executor":
                guard nilActors.contains(String(rhs.dropFirst("hop_to_executor ".count))) else { return nil }
            case "alloc_stack", "dealloc_stack", "load", "integer_literal", "float_literal",
                 "struct", "tuple", "tuple_extract", "struct_extract", "metatype", "return", "throw",
                 "increment_profiler_counter":
                break
            case "br", "cond_br", "switch_enum", "switch_enum_addr":
                guard callback == nil else { return nil }
            case "store":
                guard let output, rhs.hasSuffix(" to " + output) else { return nil }
            default: return nil
            }
        }
        if callback != nil {
            guard forwarding != nil, calls == 1, callbackUses == 1, blocks == ["bb0", "bb1", "bb2"] else { return nil }
        } else {
            guard blocks == ["bb0"] || (calls == 1 && blocks == ["bb0", "bb1", "bb2"]) ||
                (calls == 0 && !blocks.isEmpty && blocks.count <= 64) else { return nil }
        }
        let trivial = header.range(of: #" -> [A-Za-z_][A-Za-z_0-9.]* \{$"#, options: .regularExpression) != nil
        return Body(version: callback == nil && blocks.count > 1 && calls == 0 ? 3 : 1, trivialResult: trivial, scopeForwarding: forwarding)
    }

    /// Exact SDK defaults have no project dispatch. A shadow Testing module is
    /// rejected by the binder before these contracts can be used.
    static let suiteScopeProvider = "$s7Testing10SuiteTraitPA2A11TestScopingRzrlE13scopeProvider3for8testCasexSgAA0D0V_AJ0J0VSgtF"
    static let defaults: Set<String> = [
        "$s7Testing5TraitPAAE7prepare3foryAA4TestV_tYaKF",
        "$s7Testing5TraitPAAE8commentsSayAA7CommentVGvg",
        "$s7Testing10SuiteTraitPAAE11isRecursiveSbvg",
        "$s7Testing5TraitPAAs5NeverO17TestScopeProviderRtzrlE05scopeF03for8testCaseAESgAA0D0V_AM0J0VSgtF",
        "$s7Testing5TraitPA2A11TestScopingRzrlE13scopeProvider3for8testCasexSgAA0D0V_AJ0J0VSgtF",
        suiteScopeProvider,
    ]

    static func hasMainActorLifetime(_ node: FunctionNode, in graph: DependencyGraph) -> Bool {
        node.swiftTestingRuntimeBody?.mainActorLifetimeVersion == 1 &&
            node.compilerReferences?.contains(SwiftTestingMainActorLifetime.getter) == true &&
            graph.functions[SwiftTestingMainActorLifetime.getter]?.hasProjectRuntimeContext != true
    }

    static func bounded(_ roots: Set<String>, in graph: DependencyGraph, scope: Bool = false) -> Bool {
        struct Context: Hashable {
            var symbol: String
            var scope: Bool
        }
        var active = Set<Context>(), complete = Set<Context>()
        func visit(_ id: String, scope: Bool) -> Bool {
            if defaults.contains(id) { return !scope && graph.functions[id]?.hasProjectRuntimeContext != true }
            // Forwarding a borrowed callback and executing ordinary code have
            // different obligations, even when both reference the same symbol.
            let context = Context(symbol: id, scope: scope)
            if complete.contains(context) { return true }
            guard active.insert(context).inserted, let node = graph.functions[id] else { return false }
            if scope, let callback = SwiftTestingTaskLocalProof.continuation(node, in: graph) {
                guard visit(callback, scope: true) else { return false }
                active.remove(context); complete.insert(context); return true
            }
            let actorLifetime = hasMainActorLifetime(node, in: graph)
            guard node.swiftTestingRuntimeBody?.mainActorLifetimeVersion == nil || actorLifetime else { return false }
            guard
                  let body = node.swiftTestingRuntimeBody, [1, 2, 3].contains(body.version),
                  (body.scopeForwarding != nil) == scope,
                  let refs = node.compilerReferences, node.stateAccesses == [],
                  node.dynamicDeclarations.isEmpty, node.mayDestroyValue != nil,
                  node.mayDestroyValue == false || actorLifetime,
                  node.dependencies == refs,
                  node.uncertainties.subtracting(scope ? ["Indirect function invocation"] : []).isEmpty else { return false }
            let ordinary = actorLifetime ? refs.subtracting([SwiftTestingMainActorLifetime.getter]) : refs
            if body.version == 2 {
                guard scope, let flow = node.swiftTestingScopeFlow, [1, 2, 3, 4].contains(flow.version), flow.modeledOperations,
                      continuationBounded(id, in: graph),
                      flow.forwards.keys.allSatisfy({ visit($0, scope: true) }),
                      ordinary.subtracting(flow.forwards.keys).allSatisfy({ visit($0, scope: false) }) else { return false }
            } else if let forwarding = body.scopeForwarding, forwarding != "invoke" {
                guard ordinary == [forwarding],
                      graph.functions[forwarding]?.swiftTestingRuntimeBody?.version != 2 ||
                        graph.functions[forwarding]?.swiftTestingScopeFlow?.parameter == 2,
                      visit(forwarding, scope: true) else { return false }
            } else {
                guard ordinary.allSatisfy({ visit($0, scope: false) }) else { return false }
            }
            active.remove(context); complete.insert(context)
            return true
        }
        return !roots.isEmpty && roots.allSatisfy { visit($0, scope: scope) }
    }

    static func construction(_ node: FunctionNode, in graph: DependencyGraph) -> Bool {
        guard let traits = node.swiftTestingRuntimeTraits, traits.version == 1,
              traits.metadataCleanupCandidate, !traits.producers.isEmpty else { return false }
        return traits.producers.allSatisfy {
            graph.functions[$0]?.swiftTestingRuntimeBody?.trivialResult == true && bounded([$0], in: graph)
        }
    }

    static func traits(_ node: FunctionNode, in graph: DependencyGraph, reviewedScopes: Set<String> = []) -> Bool {
        guard construction(node, in: graph), let callbacks = node.swiftTestingRuntimeWitnesses, !callbacks.isEmpty,
              node.swiftTestingRuntimeTraits?.witnessCount == callbacks.count else { return false }
        return callbacks.allSatisfy { (id, scope) in
            (scope && reviewedScopes.contains(id)) || bounded([id], in: graph, scope: scope)
        }
    }
}
