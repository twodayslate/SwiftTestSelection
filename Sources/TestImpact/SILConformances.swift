// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import SwiftParser
import SwiftSyntax

/// SIL abbreviates protocols in table headers and base_protocol records.
/// Resolve these labels within one receiver before exporting any graph edges.
struct SILConformances {
    private struct Table {
        var owners = Set<String>()
        var bases = Set<String>()
        var ambiguous = false
    }

    private var scopes = [String]()
    private var declared: [String: Set<String>] = [:]
    private var protocols: [String: Set<String>] = [:]
    private var tables: [String: [String: Table]] = [:]

    static func label(_ name: String) -> String {
        String(name.split(separator: ".").last ?? "")
    }

    /// Only nominal components of an inheritance clause can be conformances.
    /// In particular, never collect names inside generic superclass arguments.
    private static func inherited(_ type: TypeSyntax) -> [String] {
        if let attributed = type.as(AttributedTypeSyntax.self) { return inherited(attributed.baseType) }
        if let composition = type.as(CompositionTypeSyntax.self) {
            return composition.elements.flatMap { inherited($0.type) }
        }
        let name = type.trimmedDescription
        return SILGenericDispatch.nominal(name) ? [name] : []
    }

    mutating func openDeclaration(_ line: String) {
        // Parse just the printed header. SIL member bodies are not Swift source.
        // SwiftParser 600 predates nonisolated conformances. Represent the
        // modifier as an attribute in this temporary header only.
        let header = line.contains("nonisolated ") ? line.replacingOccurrences(
            of: #"([:,]\s+)nonisolated\s+"#, with: "$1@nonisolated ", options: .regularExpression
        ) : line
        let file = Parser.parse(source: header + "}")
        guard !file.hasError, file.statements.count == 1, let item = file.statements.first?.item,
              let group = item.asProtocol(DeclGroupSyntax.self),
              let name = item.asProtocol(NamedDeclSyntax.self)?.name.text ?? item.as(ExtensionDeclSyntax.self)?.extendedType.trimmedDescription,
              SILGenericDispatch.nominal(name) else {
            // Never promote nested types in an unknown scope to top level.
            scopes.append("")
            return
        }
        scopes.append(name)
        guard !scopes.contains("") else { return }
        let path = scopes.joined(separator: ".")
        if item.is(ProtocolDeclSyntax.self) {
            protocols[name, default: []].insert(path)
        } else if let clause = group.inheritanceClause {
            declared[path, default: []].formUnion(clause.inheritedTypes.flatMap { Self.inherited($0.type) })
        }
    }

    mutating func closeDeclaration() {
        _ = scopes.popLast()
    }

    mutating func beginTable(receiver: String, label: String) {
        if tables[receiver]?[label] != nil {
            tables[receiver]?[label]?.ambiguous = true
        } else {
            tables[receiver, default: [:]][label] = Table()
        }
    }

    mutating func recordBase(_ base: String, receiver: String, label: String) {
        tables[receiver]?[label]?.bases.insert(base)
    }

    mutating func recordMethod(_ method: String, receiver: String, label: String) {
        // In #Namespace.Protocol."..<", only dots before the quoted
        // operator separate components of the declaration path.
        let path = method.prefix { $0 != "\"" }
        guard let dot = path.lastIndex(of: ".") else { return }
        let owner = String(method[..<dot])
        tables[receiver]?[label]?.owners.insert(owner)
    }

    func bind(module: String, into targets: inout [String: Set<String>]) {
        for (receiver, records) in tables {
            let roots = declared[receiver] ?? []
            let declaredNames = Dictionary(grouping: roots, by: Self.label)
            func resolve(_ label: String) -> String? {
                guard let table = records[label] else { return label }
                guard !table.ambiguous else { return nil }
                var names = table.owners
                names.formUnion(declaredNames[label] ?? [])
                // A marker protocol can have no method slots of its own.
                if names.isEmpty { names = protocols[label] ?? [label] }
                guard names.count == 1, let name = names.first,
                      label == name || label == Self.label(name) else { return nil }
                return name
            }
            for (label, table) in records {
                guard let name = resolve(label) else { continue }
                if roots.contains(name) {
                    let key = SILGenericDispatch.directProtocolKey(module: module, receiver: receiver)
                    targets[key, default: []].insert(name)
                }
                for base in table.bases {
                    guard let ancestor = resolve(base) else { continue }
                    let key = SILGenericDispatch.baseProtocolKey(module: module, receiver: receiver, derived: name)
                    targets[key, default: []].insert(ancestor)
                }
            }
        }
    }
}
