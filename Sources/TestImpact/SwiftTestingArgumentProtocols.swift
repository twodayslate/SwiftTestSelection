// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import SwiftSyntax

/// A consumer-defined Swift protocol is not a Testing metadata callback merely
/// because a scalar adopts it. Authenticate the protocol and every witness
/// slot, including its qualified origin, rather than allowing a name spelling.
enum SwiftTestingArgumentProtocols {
    struct Conformance: Codable, Equatable, Sendable {
        var version = 1
        var module: String
        var name: String
        var witnesses: [String: String]
        var signatures: [String: String]
    }
    struct Element: Codable, Equatable, Sendable {
        var version = 1
        var type: String
        var projectConformanceCount: Int
        var conformances: [Conformance]
    }

    static func declaration(_ item: ProtocolDeclSyntax, module: String, into tables: inout [String: Set<String>]) {
        guard item.attributes.isEmpty, item.inheritanceClause == nil,
              item.primaryAssociatedTypeClause == nil, item.genericWhereClause == nil,
              !item.memberBlock.members.isEmpty else { return }
        var getters = Set<String>()
        for member in item.memberBlock.members {
            guard let property = member.decl.as(VariableDeclSyntax.self), property.attributes.isEmpty,
                  property.modifiers.isEmpty, property.bindings.count == 1,
                  property.bindingSpecifier.text == "var", let binding = property.bindings.first,
                  let name = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier.text,
                  let type = binding.typeAnnotation?.type.trimmedDescription,
                  ["String", "Swift.String"].contains(type), binding.initializer == nil,
                  let typeSyntax = binding.typeAnnotation?.type,
                  property.tokens(viewMode: .sourceAccurate).map(\.text) == ["var", name, ":"] + typeSyntax.tokens(viewMode: .sourceAccurate).map(\.text) + ["{", "get", "}"],
                  getters.insert(name).inserted else { return }
        }
        tables[SILModule.argumentProtocolPrefix + module + ":" + item.name.text, default: []]
            .formUnion(["version:1"] + getters.map { "getter:" + $0 })
    }

    static func element(type: String, capturedModules: Set<String>, graph: DependencyGraph,
                        tables: [String: Set<String>], names: [String: String]) throws -> Element {
        guard SwiftTestingRuntimeProof.nativeArgumentScalars.contains(type) else {
            throw ImpactError("Unverified native argument scalar " + type)
        }
        let scalar = String(type.dropFirst("Swift.".count))
        var evidence: [Conformance] = []
        for (key, protocols) in tables.sorted(by: { $0.key < $1.key }) where key.hasPrefix(SILModule.argumentConformancePrefix) {
            let parts = key.dropFirst(SILModule.argumentConformancePrefix.count).split(separator: ":", maxSplits: 1)
            guard parts.count == 2, capturedModules.contains(String(parts[0])), parts[0] != "Swift",
                  parts[1] == scalar || parts[1] == type else { continue }
            let module = String(parts[0]), receiver = String(parts[1])
            guard module != "Testing" else { throw ImpactError("Unverified Testing-owned scalar conformance " + type) }
            for name in protocols.sorted() {
                guard let record = tables[SILModule.argumentProtocolPrefix + module + ":" + name],
                      record.contains("version:1"), record.count > 1,
                      record.allSatisfy({ $0 == "version:1" || $0.hasPrefix("getter:") }) else {
                    throw ImpactError("Missing bounded get-only protocol declaration for " + type + " : " + module + "." + name)
                }
                let getters = Set(record.filter { $0.hasPrefix("getter:") }.map { String($0.dropFirst(7)) })
                let prefix = SILGenericDispatch.witnessPrefix + module + ":" + name + "."
                let suffix = "@witness:" + receiver
                let slots = tables.filter { $0.key.hasPrefix(prefix) && $0.key.hasSuffix(suffix) }
                // Do not confuse two protocols with the same abbreviated SIL
                // label, including a local protocol shadowing an SDK name.
                guard Set(slots.keys) == Set(getters.map { prefix + $0 + suffix }) else {
                    throw ImpactError("Incomplete or ambiguous scalar witness slots for " + type + " : " + module + "." + name)
                }
                var witnesses: [String: String] = [:], signatures: [String: String] = [:]
                for getter in getters.sorted() {
                    guard let symbols = slots[prefix + getter + suffix], symbols.count == 1,
                          let symbol = symbols.first, let signature = names[symbol],
                          signature == self.signature(type: type, module: module, name: name, getter: getter) else {
                        throw ImpactError("Unverified compiler witness identity for " + module + "." + name + "." + getter)
                    }
                    witnesses[getter] = symbol; signatures[getter] = signature
                }
                let proof = Conformance(module: module, name: name, witnesses: witnesses, signatures: signatures)
                guard conformance(proof, type: type, in: graph) else {
                    throw ImpactError("Missing captured scalar witness ownership for " + type + " : " + module + "." + name)
                }
                evidence.append(proof)
            }
        }
        return Element(type: type, projectConformanceCount: evidence.count, conformances: evidence)
    }

    static func signature(type: String, module: String, name: String, getter: String) -> String {
        "protocol witness for " + module + "." + name + "." + getter + ".getter : Swift.String in conformance " +
            type + " : " + module + "." + name + " in " + module
    }

    private static func conformance(_ proof: Conformance, type: String, in graph: DependencyGraph) -> Bool {
        guard proof.version == 1, !proof.module.isEmpty, !["Swift", "Testing"].contains(proof.module),
              !proof.name.isEmpty, !proof.witnesses.isEmpty,
              Set(proof.witnesses.keys) == Set(proof.signatures.keys) else { return false }
        let scalar = String(type.dropFirst("Swift.".count))
        return proof.witnesses.allSatisfy { getter, id in
            guard !getter.isEmpty, let node = graph.functions[id], node.module == proof.module,
                  node.captureModules?.contains(proof.module) == true, node.compilerReferences != nil,
                  proof.signatures[getter] == signature(type: type, module: proof.module, name: proof.name, getter: getter),
                  node.name == "protocol witness for " + proof.name + "." + getter + ".getter in conformance " + scalar else { return false }
            return true
        }
    }

    static func verified(_ element: Element, in graph: DependencyGraph) -> Bool {
        element.version == 1 && SwiftTestingRuntimeProof.nativeArgumentScalars.contains(element.type) &&
            element.projectConformanceCount == element.conformances.count &&
            Set(element.conformances.map { $0.module + ":" + $0.name }).count == element.conformances.count &&
            element.conformances.allSatisfy { conformance($0, type: element.type, in: graph) }
    }
}
