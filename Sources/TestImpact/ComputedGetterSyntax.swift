// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import SwiftSyntax

/// Preserve the written type, ownership, accessor signature and enclosing
/// declaration while comparing an existing getter's executable body. This is
/// not a purity proof and does not authorize layout, wrapper or setter edits.
enum ComputedGetterSyntax {
    static func header(_ node: VariableDeclSyntax, scope: [String]) -> VariableDeclSyntax? {
        guard !scope.isEmpty, node.attributes.isEmpty, node.bindings.count == 1,
              let binding = node.bindings.first, binding.pattern.is(IdentifierPatternSyntax.self),
              let type = binding.typeAnnotation?.type, binding.initializer == nil,
              var block = binding.accessorBlock,
              !type.tokens(viewMode: .sourceAccurate).contains(where: { ["some", "#"].contains($0.text) }),
              !block.tokens(viewMode: .sourceAccurate).contains(where: { $0.tokenKind == .pound }) else { return nil }
        var ancestor = node.parent
        while let current = ancestor {
            if current.is(ProtocolDeclSyntax.self) { return nil }
            if let group = current.asProtocol(DeclGroupSyntax.self), !group.attributes.isEmpty { return nil }
            ancestor = current.parent
        }
        switch block.accessors {
        case .getter:
            block.accessors = .getter(CodeBlockItemListSyntax([]))
        case .accessors(let list):
            guard list.count == 1, var getter = list.first,
                  getter.accessorSpecifier.text == "get", getter.attributes.isEmpty,
                  var body = getter.body else { return nil }
            body.statements = CodeBlockItemListSyntax([])
            getter.body = body
            block.accessors = .accessors(AccessorDeclListSyntax([getter]))
        }
        var result = node
        result.bindings = PatternBindingListSyntax([binding.with(\.accessorBlock, block)])
        return result
    }
}
