// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import SwiftSyntax

enum XCTestPredicateDispatch {
    // Foundation resolves predicate keys when the predicate is evaluated, which
    // may happen inside XCTest or a collection API. Audit the format at its
    // origin so storing the predicate or its evaluate method cannot hide a key.
    private static let comparison = try! NSRegularExpression(pattern:
        #"\s*\(*\s*([A-Za-z_][A-Za-z_0-9]*(?:\.[A-Za-z_][A-Za-z_0-9]*)*)\s*"# +
        #"(?:==|!=|>=|<=|>|<|BEGINSWITH|ENDSWITH|CONTAINS|IN)(?:\[[cd]+\])?\s*"# +
        #"(?:%@|%d|[0-9]+|true|false|nil|'[^'%\\]*')\s*\)*\s*"#,
        options: [.caseInsensitive])
    private static let conjunction = try! NSRegularExpression(pattern: #"(?:AND|OR)\b"#, options: [.caseInsensitive])

    static let identifiers: Set<String> = ["format", "evaluate"]

    // Generated and imported adapters can evaluate a predicate without a
    // matching Swift expression in the audited runner. Pair every compiled
    // overload and location with the authenticated source inventory.
    static func hasAuditedSites(_ node: FunctionNode, sites: Set<String>) -> Bool {
        guard let signatures = node.dynamicCallSignatures, let locations = node.dynamicCallSites else { return false }
        let evaluations = signatures.filter { $0.hasPrefix("objc_method NSPredicate.evaluate!") }
        guard !evaluations.isEmpty else { return false }
        return evaluations.allSatisfy { signature in
            let prefix = signature + "\t"
            let calls = locations.filter { $0.hasPrefix(prefix) }
            return !calls.isEmpty && calls.allSatisfy { sites.contains(String($0.dropFirst(prefix.count))) }
        }
    }

    // A predicate supplied by a caller may have no format in the runner. A
    // block predicate executes its Swift closure, whose edges are already
    // audited. Accept only an immediate constructor or a local immutable binding.
    private static func isBlockPredicate(_ receiver: ExprSyntax, at call: FunctionCallExprSyntax) -> Bool {
        func constructsBlock(_ expression: ExprSyntax?) -> Bool {
            guard let constructor = expression?.as(FunctionCallExprSyntax.self),
                  constructor.calledExpression.trimmedDescription == "NSPredicate" else { return false }
            return constructor.arguments.isEmpty && constructor.trailingClosure != nil
        }
        if constructsBlock(receiver) { return true }
        guard let name = receiver.as(DeclReferenceExprSyntax.self)?.baseName.identifier?.name else { return false }
        var ancestor = call.parent
        while let node = ancestor, !node.is(CodeBlockItemSyntax.self) { ancestor = node.parent }
        guard let statement = ancestor?.as(CodeBlockItemSyntax.self),
              let statements = statement.parent?.as(CodeBlockItemListSyntax.self) else { return false }
        let beforeUse = statement.tokens(viewMode: .sourceAccurate).prefix { $0.position < receiver.position }
        guard !beforeUse.contains(where: { $0.identifier?.name == name }),
              let item = statements.prefix(while: { $0.id != statement.id }).last,
              let variable = item.item.as(VariableDeclSyntax.self), variable.bindingSpecifier.text == "let",
              variable.attributes.isEmpty, variable.bindings.count == 1, let binding = variable.bindings.first,
              binding.pattern.as(IdentifierPatternSyntax.self)?.identifier.identifier?.name == name else { return false }
        return constructsBlock(binding.initializer?.value)
    }

    private static func hasOpaqueEvaluation(_ tokens: [TokenSyntax]) -> Bool {
        for token in tokens {
            guard let reference = token.parent?.as(DeclReferenceExprSyntax.self) else { continue }
            let member = reference.parent?.as(MemberAccessExprSyntax.self).flatMap { $0.declName.id == reference.id ? $0 : nil }
            let expression = member.map { Syntax($0) } ?? Syntax(reference)
            // A stored evaluator can receive the test object at a later call.
            guard let call = expression.parent?.as(FunctionCallExprSyntax.self), call.calledExpression.id == expression.id else {
                if let labels = reference.argumentNames {
                    if labels.arguments.first?.name.text == "with" { return true }
                } else if member != nil { return true }
                continue
            }
            guard call.arguments.first?.label?.text == "with" else { continue }
            let suppliesSelf = call.arguments.contains { argument in
                argument.expression.tokens(viewMode: .sourceAccurate).contains { $0.text == "self" }
            }
            guard suppliesSelf else { continue }
            guard let receiver = member?.base, isBlockPredicate(receiver, at: call) else { return true }
        }
        return false
    }

    static func keys(in identifiers: [String: [TokenSyntax]]) -> Set<String>? {
        guard !hasOpaqueEvaluation(identifiers["evaluate"] ?? []) else { return nil }
        var keys = Set<String>()
        for token in identifiers["format"] ?? [] {
            // A stored initializer has no format expression at the reference site.
            if let label = token.parent?.as(DeclNameArgumentSyntax.self),
               let labels = label.parent?.parent?.as(DeclNameArgumentsSyntax.self),
               labels.arguments.first?.id == label.id,
               let reference = labels.parent?.as(DeclReferenceExprSyntax.self), reference.baseName.text == "init" {
                let type = reference.parent?.as(MemberAccessExprSyntax.self)?.base?.trimmedDescription
                if type != "String" && type != "Swift.String" { return nil }
            }
            guard let argument = token.parent?.as(LabeledExprSyntax.self), argument.label?.id == token.id,
                  let call = argument.parent?.parent?.as(FunctionCallExprSyntax.self),
                  call.arguments.first?.id == argument.id else { continue }
            // An implicit initializer or a type alias may construct an NSPredicate.
            if ["String", "Swift.String", "String.init", "Swift.String.init"].contains(call.calledExpression.trimmedDescription) { continue }
            guard let literal = argument.expression.as(StringLiteralExprSyntax.self), literal.segments.count == 1,
                  let segment = literal.segments.first?.as(StringSegmentSyntax.self) else { return nil }
            let format = segment.content.text
            let length = format.utf16.count
            var rest = NSRange(location: 0, length: length)
            repeat {
                guard let match = comparison.firstMatch(in: format, options: .anchored, range: rest) else { return nil }
                keys.formUnion((format as NSString).substring(with: match.range(at: 1)).components(separatedBy: "."))
                let end = NSMaxRange(match.range)
                if end == length { break }
                rest = NSRange(location: end, length: length - end)
                guard let join = conjunction.firstMatch(in: format, options: .anchored, range: rest) else { return nil }
                let next = NSMaxRange(join.range)
                rest = NSRange(location: next, length: length - next)
            } while true
        }
        return keys
    }
}
