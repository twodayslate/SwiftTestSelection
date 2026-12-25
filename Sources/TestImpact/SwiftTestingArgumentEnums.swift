// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import SwiftParser
import SwiftSyntax

/// A native Array does not by itself close its element's runtime callbacks.
/// Record the compiler's complete payload-free enum declaration and refuse
/// formatting, encoding, reflection, identity and unknown conformances.
enum SwiftTestingArgumentEnums {
    struct Element: Codable, Equatable, Sendable {
        var version = 1
        var type: String
        var cases: [String]
        var conformances: [String]
        var getter: String?
        var getterType: String?
    }

    private static let protocols: Set<String> = ["CaseIterable", "Equatable", "Hashable", "Sendable"]

    static func declarations(_ text: String, module: String, into tables: inout [String: Set<String>]) {
        let tree = Parser.parse(source: text)
        guard !tree.hasError else { return }
        var enums: [String: [String]] = [:], inherited: [String: Set<String>] = [:], rejected = Set<String>()
        func inheritance(_ clause: InheritanceClauseSyntax?) -> Set<String> {
            Set(clause?.inheritedTypes.map { $0.type.trimmedDescription } ?? [])
        }
        func scan(_ declarations: [DeclSyntax], prefix: String = "", generic: Bool = false) {
            for declaration in declarations {
                let group: (String, MemberBlockSyntax, Bool)?
                if let item = declaration.as(EnumDeclSyntax.self) {
                    let name = prefix + item.name.text
                    let cases = item.memberBlock.members.compactMap { $0.decl.as(EnumCaseDeclSyntax.self) }
                    let values = cases.flatMap { $0.elements.map { $0.name.text } }
                    if generic || item.genericParameterClause != nil || item.genericWhereClause != nil ||
                        !item.attributes.isEmpty || item.modifiers.contains(where: { $0.name.text == "indirect" }) ||
                        cases.contains(where: { !$0.attributes.isEmpty || $0.modifiers.contains(where: { $0.name.text == "indirect" }) ||
                            $0.elements.contains(where: { $0.parameterClause != nil || $0.rawValue != nil }) }) ||
                        values.isEmpty || Set(values).count != values.count || enums[name] != nil {
                        rejected.insert(name)
                    } else { enums[name] = values.sorted() }
                    inherited[name, default: []].formUnion(inheritance(item.inheritanceClause))
                    group = (item.name.text, item.memberBlock, generic || item.genericParameterClause != nil)
                } else if let item = declaration.as(StructDeclSyntax.self) {
                    group = (item.name.text, item.memberBlock, generic || item.genericParameterClause != nil)
                } else if let item = declaration.as(ClassDeclSyntax.self) {
                    group = (item.name.text, item.memberBlock, generic || item.genericParameterClause != nil)
                } else if let item = declaration.as(ActorDeclSyntax.self) {
                    group = (item.name.text, item.memberBlock, generic || item.genericParameterClause != nil)
                } else if let item = declaration.as(ExtensionDeclSyntax.self) {
                    var name = item.extendedType.trimmedDescription
                    if name.hasPrefix(module + ".") { name = String(name.dropFirst(module.count + 1)) }
                    inherited[name, default: []].formUnion(inheritance(item.inheritanceClause))
                    scan(item.memberBlock.members.map(\.decl), prefix: name + ".", generic: generic || item.genericWhereClause != nil)
                    group = nil
                } else {
                    if prefix.isEmpty, !generic, let item = declaration.as(ProtocolDeclSyntax.self) {
                        SwiftTestingArgumentProtocols.declaration(item, module: module, into: &tables)
                    }
                    group = nil
                }
                if let (name, body, generic) = group {
                    scan(body.members.map(\.decl), prefix: prefix + name + ".", generic: generic)
                }
            }
        }
        scan(tree.statements.compactMap { $0.item.as(DeclSyntax.self) })
        for (name, cases) in enums where !rejected.contains(name) {
            let requirements = inherited[name] ?? []
            // A qualified Swift marker is harmless; other qualified roots are
            // still required to have their native witness inventory below.
            let labels = Set(requirements.map { $0.hasPrefix("Swift.") ? String($0.dropFirst(6)) : $0 })
            guard labels.isSubset(of: protocols) else { continue }
            tables[SILModule.argumentEnumPrefix + module + ":" + name, default: []].formUnion(
                ["version:1"] + cases.map { "case:" + $0 } + labels.map { "declared:" + $0 })
        }
    }

    static func element(type: String, module: String, provider: FunctionNode,
                        graph: DependencyGraph, tables: [String: Set<String>], names: [String: String]) -> Element? {
        guard type.hasPrefix(module + ".") else { return nil }
        let name = String(type.dropFirst(module.count + 1))
        guard let record = tables[SILModule.argumentEnumPrefix + module + ":" + name],
              record.contains("version:1"),
              record.allSatisfy({ $0 == "version:1" || $0.hasPrefix("case:") || $0.hasPrefix("declared:") }) else { return nil }
        let cases = record.filter { $0.hasPrefix("case:") }.map { String($0.dropFirst(5)) }.sorted()
        var conformances = Set(record.filter { $0.hasPrefix("declared:") }.map { String($0.dropFirst(9)) })
        guard !cases.isEmpty else { return nil }
        for (key, values) in tables where key.hasPrefix(SILModule.argumentConformancePrefix) {
            let suffix = String(key.dropFirst(SILModule.argumentConformancePrefix.count))
            if suffix == module + ":" + name { conformances.formUnion(values) }
            else if suffix.hasSuffix(":" + type) || suffix.hasSuffix(":" + name) {
                // SIL can omit the receiver's module in a retroactive table.
                // An ambiguous foreign leaf cannot establish a closed inventory.
                return nil
            }
        }
        guard conformances.isSubset(of: protocols), let refs = provider.compilerReferences else { return nil }
        let extra = refs.subtracting(SwiftTestingDiscoveryEffects.metadataCallees)
        guard extra.count <= 1 else { return nil }
        let getter = extra.first
        if let getter {
            guard conformances.contains("CaseIterable"), let body = graph.functions[getter],
                  body.module == module, body.nominalTypeContext == nil || body.nominalTypeContext == type,
                  names[getter] == "static " + type + ".allCases.getter : [" + type + "]",
                  body.name == "static " + name + ".allCases.getter" else { return nil }
        }
        let element = Element(type: type, cases: cases, conformances: conformances.sorted(), getter: getter,
            getterType: getter.flatMap { names[$0] })
        return self.provider(provider.id, element: element, in: graph) ? element : nil
    }

    /// The SDK only iterates the native Array. No custom element protocol that
    /// Testing may dynamically invoke is admitted by the declaration inventory.
    /// A user-defined allCases getter still has to be a closed metadata body.
    static func provider(_ id: String, element: Element, in graph: DependencyGraph) -> Bool {
        guard element.version == 1, let body = graph.functions[id],
              element.type.hasPrefix(body.module + "."),
              !element.cases.isEmpty, Set(element.cases).count == element.cases.count,
              Set(element.conformances).count == element.conformances.count,
              Set(element.conformances).isSubset(of: protocols) else { return false }
        func pure(_ node: FunctionNode, extra: Set<String> = []) -> Bool {
            guard let refs = node.compilerReferences else { return false }
            return node.hasModeledDiscoveryInstructions == true && node.mayDestroyValue == false &&
                node.stateAccesses == [] && node.dynamicDeclarations.isEmpty && node.uncertainties.isEmpty &&
                node.dependencies == refs && refs.isSubset(of: SwiftTestingDiscoveryEffects.metadataCallees.union(extra)) &&
                refs.subtracting(extra).allSatisfy { graph.functions[$0]?.hasProjectRuntimeContext != true }
        }
        if let getter = element.getter {
            let name = String(element.type.dropFirst(body.module.count + 1))
            guard element.conformances.contains("CaseIterable"), let function = graph.functions[getter],
                  function.module == body.module, function.nominalTypeContext == nil || function.nominalTypeContext == element.type,
                  element.getterType == "static " + element.type + ".allCases.getter : [" + element.type + "]",
                  function.name == "static " + name + ".allCases.getter", pure(function),
                  body.compilerReferences?.contains(getter) == true else { return false }
            return pure(body, extra: [getter])
        }
        return element.getterType == nil && pure(body)
    }
}
