// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import SwiftSyntax

extension XCTestPredicateDispatch {
    static func applicationFactories(in identifiers: [String: [TokenSyntax]]) -> Set<String> {
        var factories = Set<String>()
        for token in identifiers["XCUIApplication"] ?? [] {
            guard let clause = token.parent?.parent?.as(ReturnClauseSyntax.self),
                  let function = clause.parent?.parent?.as(FunctionDeclSyntax.self),
                  let name = function.name.identifier?.name else { continue }
            let bindings = (identifiers[name] ?? []).filter(PrivateTestHelperSyntax.shadowsReservedName)
            if bindings.allSatisfy({ $0.parent?.as(FunctionDeclSyntax.self)?.signature.returnClause?.type.trimmedDescription == "XCUIApplication" }) {
                factories.insert(name)
            }
        }
        return factories
    }

    // Foundation treats an NSExpression supplied for %@ as an expression to
    // evaluate. A literal format alone therefore cannot establish the selector.
    static func scalarArguments(_ call: FunctionCallExprSyntax, evidence: inout Evidence) -> Bool {
        let arguments = call.arguments.dropFirst()
        if arguments.count == 1, let array = arguments.first, array.label?.identifier?.name == "argumentArray" {
            guard let values = array.expression.as(ArrayExprSyntax.self) else { return false }
            return values.elements.allSatisfy { scalar($0.expression, evidence: &evidence) }
        }
        return arguments.allSatisfy { $0.label == nil && scalar($0.expression, evidence: &evidence) }
    }

    private static func scalar(_ expression: ExprSyntax, evidence: inout Evidence) -> Bool {
        let literalTypes: [(SyntaxKind, String)] = [
            (.stringLiteralExpr, "StringLiteralType"), (.integerLiteralExpr, "IntegerLiteralType"),
            (.floatLiteralExpr, "FloatLiteralType"), (.booleanLiteralExpr, "BooleanLiteralType")
        ]
        if let literal = literalTypes.first(where: { $0.0 == expression.kind }) {
            evidence.requiredBindings.insert(literal.1)
            return true
        }
        if let member = expression.as(MemberAccessExprSyntax.self), member.declName.baseName.identifier?.name == "label",
           let receiver = member.base {
            return isElement(receiver, evidence: &evidence)
        }
        if let call = expression.as(FunctionCallExprSyntax.self),
           let member = call.calledExpression.as(MemberAccessExprSyntax.self), member.declName.baseName.identifier?.name == "string",
           call.arguments.count == 1, call.arguments.first?.label?.identifier?.name == "from", let receiver = member.base,
           receiverType(receiver, at: Syntax(call)) == "DateFormatter" {
            evidence.requiredBindings.insert("DateFormatter")
            evidence.requiredSDKMembers.insert("string")
            return true
        }
        guard let token = binding(of: expression, at: Syntax(expression)) else {
            guard let type = unwrappedParameter(expression), let name = scalarBinding(type) else { return false }
            evidence.requiredBindings.insert(name)
            return true
        }
        if let loop = token.parent?.parent?.as(ForStmtSyntax.self),
           let array = loop.sequence.as(ArrayExprSyntax.self) {
            evidence.requiredBindings.insert("StringLiteralType")
            return array.elements.allSatisfy { $0.expression.is(StringLiteralExprSyntax.self) }
        }
        let local = token.parent?.parent?.as(PatternBindingSyntax.self)
        if let type = token.parent?.as(FunctionParameterSyntax.self)?.type ?? local?.typeAnnotation?.type {
            guard let binding = scalarBinding(type) else { return false }
            evidence.requiredBindings.insert(binding)
            return true
        }
        guard let value = local?.initializer?.value else { return false }
        return scalar(value, evidence: &evidence)
    }

    static let scalarTypes: Set<String> = ["String", "Bool", "Int", "UInt", "Double", "Float",
        "Int8", "Int16", "Int32", "Int64", "UInt8", "UInt16", "UInt32", "UInt64"]

    private static func scalarBinding(_ type: TypeSyntax) -> String? {
        if let known = type.as(IdentifierTypeSyntax.self)?.name.identifier?.name, scalarTypes.contains(known) { return known }
        if let member = type.as(MemberTypeSyntax.self), member.baseType.trimmedDescription == "Swift",
           let name = member.name.identifier?.name, scalarTypes.contains(name) { return "Swift" }
        return nil
    }

    private static func unwrappedParameter(_ value: ExprSyntax) -> TypeSyntax? {
        guard let name = value.as(DeclReferenceExprSyntax.self)?.baseName.identifier?.name else { return nil }
        var node = value.parent
        var unwrapped: TokenSyntax?
        while let ancestor = node {
            if let body = ancestor.as(CodeBlockSyntax.self), let conditional = body.parent?.as(IfExprSyntax.self),
               body.id == conditional.body.id, conditional.conditions.count == 1,
               let binding = conditional.conditions.first?.condition.as(OptionalBindingConditionSyntax.self),
               binding.bindingSpecifier.text == "let", binding.initializer == nil,
               let token = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier, token.identifier?.name == name {
                unwrapped = token
            }
            if let function = ancestor.as(FunctionDeclSyntax.self) {
                guard let unwrapped, let parameter = function.signature.parameterClause.parameters.first(where: {
                    ($0.secondName ?? $0.firstName).identifier?.name == name
                }), function.tokens(viewMode: .sourceAccurate).allSatisfy({
                    $0.identifier?.name != name || !PrivateTestHelperSyntax.shadowsReservedName($0) ||
                        $0.id == unwrapped.id || $0.id == (parameter.secondName ?? parameter.firstName).id
                }) else { return nil }
                return parameter.type.as(OptionalTypeSyntax.self)?.wrappedType
            }
            node = ancestor.parent
        }
        return nil
    }

    // Follow an immutable XCUIElement query back to its application. Every
    // project factory used here must independently return XCUIApplication on
    // both revisions. Extensions and shadowed names are checked across the runner.
    private static func isElement(_ expression: ExprSyntax, evidence: inout Evidence) -> Bool {
        if let token = binding(of: expression, at: Syntax(expression)) {
            let local = token.parent?.parent?.as(PatternBindingSyntax.self)
            if let type = token.parent?.as(FunctionParameterSyntax.self)?.type ?? local?.typeAnnotation?.type {
                guard type.trimmedDescription == "XCUIElement" else { return false }
                evidence.requiredBindings.insert("XCUIElement")
                evidence.requiredSDKMembers.insert("label")
                return true
            }
            guard let value = local?.initializer?.value else { return false }
            return isElement(value, evidence: &evidence)
        }
        if let member = expression.as(MemberAccessExprSyntax.self), member.declName.baseName.identifier?.name == "firstMatch",
           let base = member.base {
            evidence.requiredSDKMembers.insert("firstMatch")
            return isElement(base, evidence: &evidence)
        }
        guard let index = expression.as(SubscriptCallExprSyntax.self), index.arguments.count == 1,
              index.arguments.first?.expression.is(StringLiteralExprSyntax.self) == true,
              let query = index.calledExpression.as(MemberAccessExprSyntax.self),
              let name = query.declName.baseName.identifier?.name, ["buttons", "staticTexts"].contains(name),
              let app = query.base, let factory = localConstructor(app, at: Syntax(query)) else { return false }
        evidence.requiredBindings.formUnion(["XCUIApplication", "StringLiteralType"])
        evidence.requiredSDKMembers.formUnion([name, "subscript", "label"])
        if let bare = factory.calledExpression.as(DeclReferenceExprSyntax.self)?.baseName.identifier?.name {
            if bare != "XCUIApplication" { evidence.requiredApplicationFactories.insert(bare) }
            return true
        }
        guard let method = factory.calledExpression.as(MemberAccessExprSyntax.self),
              method.base?.trimmedDescription == "XCUIApplication", let name = method.declName.baseName.identifier?.name else { return false }
        evidence.requiredApplicationFactories.insert(name)
        return true
    }
}
