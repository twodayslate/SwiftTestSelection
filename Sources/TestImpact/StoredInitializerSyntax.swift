// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import SwiftSyntax

/// Keep initializer edits distinct from layout and inferred-type changes. This
/// authenticates only the source declaration, never constructor ownership,
/// runtime locality, or effects of an old callee missing from the head graph.
enum StoredInitializerSyntax {
    static func header(_ node: VariableDeclSyntax, scope: [String]) -> VariableDeclSyntax? {
        guard !scope.isEmpty, node.attributes.isEmpty, node.bindings.count == 1,
              node.modifiers.allSatisfy({ ["private", "fileprivate", "internal", "public", "package"].contains($0.name.text) }),
              let binding = node.bindings.first, binding.pattern.is(IdentifierPatternSyntax.self),
              let type = binding.typeAnnotation?.type, binding.accessorBlock == nil,
              let initializer = binding.initializer else { return nil }
        // Opaque types and macro-generated declarations can expose a new
        // caller-visible type even when the written annotation survives.
        guard !type.tokens(viewMode: .sourceAccurate).contains(where: { ["some", "#"].contains($0.text) }),
              !initializer.tokens(viewMode: .sourceAccurate).contains(where: { $0.tokenKind == .pound }) else { return nil }
        var ancestor = node.parent
        var nominal = false
        while let current = ancestor {
            if current.is(ProtocolDeclSyntax.self) || current.is(ExtensionDeclSyntax.self) { return nil }
            if let group = current.asProtocol(DeclGroupSyntax.self) {
                guard group.attributes.allSatisfy({ $0.as(AttributeSyntax.self)?.attributeName.trimmedDescription == "MainActor" }) else { return nil }
                nominal = nominal || current.is(ClassDeclSyntax.self) || current.is(StructDeclSyntax.self) || current.is(ActorDeclSyntax.self)
            }
            ancestor = current.parent
        }
        guard nominal else { return nil }
        var header = node
        header.bindings = PatternBindingListSyntax([binding.with(\.initializer, nil)])
        return header
    }
}
