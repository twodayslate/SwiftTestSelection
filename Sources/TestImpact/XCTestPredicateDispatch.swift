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

    // A saved v57 key list did not certify the subject of each evaluation.
    // Keep the new proof in a distinct optional field so a failed Git refresh
    // cannot promote legacy evidence.
    struct Evidence: Codable, Equatable, Sendable {
        var keys: Set<String> = []
        var requiredBindings: Set<String> = []
        var namedFormats: [NamedFormat] = []
    }

    struct NamedFormat: Codable, Equatable, Sendable {
        var name: String
        var signature: String
        var keys: Set<String>?
        var hasLocalFunction: Bool
        var isUnqualified: Bool

        func isOrdinaryFunction(module: String, in sources: [String: SwiftSourceSnapshot], runnerKeys: Set<String>) -> Bool {
            var hasFunction = hasLocalFunction
            for key in runnerKeys {
                guard let file = sources[key], file.identifierNames?.contains(name) != false else { continue }
                // Another file can introduce a nested type alias on the caller.
                let shadowsName = file.ownershipPredicateShadows?.contains(name) ??
                    (XCTestPredicateDispatch.bindingNames.contains(name) || file.hasArchivedAssociatedType)
                guard !shadowsName, let aliases = file.typeAliases, let classes = file.classFinality,
                      !aliases.contains(where: { $0.split(separator: ".").last.map(String.init) == name }),
                      !classes.keys.contains(where: { $0.split(separator: ".").last.map(String.init) == name }) else { return false }
                if isUnqualified, key.hasPrefix(module + ":"), file.helperGlobalDeclarations?[name] == true,
                   file.helperReferences?[signature]?.declarations.isEmpty == false { hasFunction = true }
            }
            return hasFunction
        }
    }

    static let bindingNames: Set<String> = ["map", "XCUIElement", "NSPredicate"]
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
        while let node = ancestor, !node.is(FunctionDeclSyntax.self) {
            defer { ancestor = node.parent }
            guard let statement = node.as(CodeBlockItemSyntax.self),
                  let statements = statement.parent?.as(CodeBlockItemListSyntax.self) else { continue }
            let beforeUse = statement.tokens(viewMode: .sourceAccurate).prefix { $0.position < receiver.position }
            guard !beforeUse.contains(where: { $0.identifier?.name == name }) else { return false }
            guard let item = statements.prefix(while: { $0.id != statement.id }).last,
                  let variable = item.item.as(VariableDeclSyntax.self), variable.bindingSpecifier.text == "let",
                  variable.attributes.isEmpty, variable.bindings.count == 1, let binding = variable.bindings.first,
                  binding.pattern.as(IdentifierPatternSyntax.self)?.identifier.identifier?.name == name else { continue }
            return constructsBlock(binding.initializer?.value)
        }
        return false
    }

    private static func isElementParameter(_ subject: ExprSyntax) -> Bool {
        guard let name = subject.as(DeclReferenceExprSyntax.self)?.baseName.identifier?.name else { return false }
        var owner = subject.parent
        while let node = owner, !node.is(FunctionDeclSyntax.self) { owner = node.parent }
        guard let function = owner?.as(FunctionDeclSyntax.self),
              let input = function.signature.parameterClause.parameters.first(where: { ($0.secondName ?? $0.firstName).identifier?.name == name }),
              input.type.trimmedDescription == "XCUIElement" else { return false }
        return function.tokens(viewMode: .sourceAccurate).allSatisfy {
            $0.identifier?.name != name || $0.id == (input.secondName ?? input.firstName).id || !PrivateTestHelperSyntax.shadowsReservedName($0)
        }
    }

    // A closure over an explicitly typed Swift array can evaluate a predicate
    // on a stored XCUIElement field. Verify each lexical binding, including the
    // field declaration. The runner audit also checks SDK imports and overloads.
    private static func isElementProjection(_ subject: ExprSyntax, in identifiers: [String: [TokenSyntax]]) -> Bool {
        guard let field = subject.as(MemberAccessExprSyntax.self),
              let record = field.base?.as(DeclReferenceExprSyntax.self)?.baseName.identifier?.name else { return false }
        var ancestor = subject.parent
        while let node = ancestor, !node.is(FunctionDeclSyntax.self) {
            defer { ancestor = node.parent }
            guard let closure = node.as(ClosureExprSyntax.self),
                  let parameters = closure.signature?.parameterClause?.as(ClosureShorthandParameterListSyntax.self), parameters.count == 1,
                  let parameter = parameters.first,
                  parameter.name.identifier?.name == record,
                  let map = closure.parent?.as(FunctionCallExprSyntax.self), map.trailingClosure?.id == closure.id,
                  map.arguments.isEmpty, map.additionalTrailingClosures.isEmpty,
                  let member = map.calledExpression.as(MemberAccessExprSyntax.self), member.declName.baseName.text == "map",
                  let collection = member.base?.as(DeclReferenceExprSyntax.self)?.baseName.identifier?.name
            else { continue }
            var owner = map.parent
            while let item = owner, !item.is(FunctionDeclSyntax.self) { owner = item.parent }
            guard let function = owner?.as(FunctionDeclSyntax.self),
                  function.parent?.parent?.parent?.is(SourceFileSyntax.self) == true, function.genericParameterClause == nil,
                  let input = function.signature.parameterClause.parameters.first(where: { ($0.secondName ?? $0.firstName).identifier?.name == collection }),
                  let type = input.type.as(ArrayTypeSyntax.self)?.element.as(IdentifierTypeSyntax.self)?.name.identifier?.name,
                  closure.signature?.capture == nil else { return false }
            // Require unique bindings within the enclosing function even across
            // nested closures, local declarations and conditional branches.
            let bindings = function.tokens(viewMode: .sourceAccurate).filter {
                $0.identifier?.name == record || $0.identifier?.name == collection
            }.filter(PrivateTestHelperSyntax.shadowsReservedName)
            guard Set(bindings.map(\.id)) == [parameter.name.id, (input.secondName ?? input.firstName).id],
                  let declarations = identifiers[type]?.filter(PrivateTestHelperSyntax.shadowsReservedName),
                  declarations.count == 1, let structure = declarations[0].parent?.as(StructDeclSyntax.self),
                  structure.parent?.parent?.parent?.is(SourceFileSyntax.self) == true,
                  structure.genericParameterClause == nil, structure.inheritanceClause == nil, structure.attributes.allSatisfy({ $0.trimmedDescription == "@MainActor" })
            else { return false }
            return structure.memberBlock.members.contains { item in
                guard let variable = item.decl.as(VariableDeclSyntax.self), variable.attributes.isEmpty,
                      variable.bindingSpecifier.text == "let", variable.bindings.count == 1, let binding = variable.bindings.first,
                      binding.pattern.as(IdentifierPatternSyntax.self)?.identifier.identifier?.name == field.declName.baseName.identifier?.name,
                      binding.accessorBlock == nil else { return false }
                return binding.typeAnnotation?.type.trimmedDescription == "XCUIElement"
            }
        }
        return false
    }

    static func shadowedBindings(in identifiers: [String: [TokenSyntax]]) -> Set<String> {
        Set(bindingNames.filter { name in
            identifiers[name]?.contains { token in
                guard PrivateTestHelperSyntax.shadowsReservedName(token) else { return false }
                if name != "map" { return true }
                if token.parent?.is(FunctionDeclSyntax.self) == true { return true }
                guard let pattern = token.parent?.as(IdentifierPatternSyntax.self),
                      let binding = pattern.parent?.as(PatternBindingSyntax.self),
                      let variable = binding.parent?.parent?.as(VariableDeclSyntax.self) else { return false }
                return variable.parent?.is(MemberBlockItemSyntax.self) == true
            } == true
        })
    }

    private static func hasOpaqueEvaluation(in identifiers: [String: [TokenSyntax]], evidence: inout Evidence) -> Bool {
        for token in identifiers["evaluate"] ?? [] {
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
            guard let subject = call.arguments.first?.expression, call.arguments.count == 1 else { return true }
            if let receiver = member?.base, isBlockPredicate(receiver, at: call) {
                evidence.requiredBindings.insert("NSPredicate")
                continue
            }
            if isElementParameter(subject) {
                evidence.requiredBindings.insert("XCUIElement")
                continue
            }
            guard isElementProjection(subject, in: identifiers) else { return true }
            evidence.requiredBindings.formUnion(["XCUIElement", "map"])
        }
        return false
    }

    static func evidence(in identifiers: [String: [TokenSyntax]], tree: SourceFileSyntax) -> Evidence? {
        var evidence = Evidence()
        guard !hasOpaqueEvaluation(in: identifiers, evidence: &evidence) else { return nil }
        lazy var supportedImports = SDKTestHelperSyntax.callerImportsSupported(tree)
        guard evidence.requiredBindings.isEmpty || supportedImports else { return nil }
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
            let keys = literalKeys(argument.expression)
            let bare = call.calledExpression.as(DeclReferenceExprSyntax.self)
            if let name = (bare?.baseName ?? call.calledExpression.as(MemberAccessExprSyntax.self)?.declName.baseName)?.identifier?.name,
               name != "NSPredicate", name != "init", supportedImports {
                let signature = name + "(" + call.arguments.map { ($0.label?.text ?? "_") + ":" }.joined() + ")"
                let bindings = (identifiers[name] ?? []).filter(PrivateTestHelperSyntax.shadowsReservedName)
                if bindings.allSatisfy({ $0.parent?.is(FunctionDeclSyntax.self) == true }) {
                    let localFunction = bindings.contains { token in
                        token.parent?.as(FunctionDeclSyntax.self).map(SDKTestHelperSyntax.signature) == signature
                    }
                    evidence.namedFormats.append(.init(name: name, signature: signature, keys: keys,
                                                       hasLocalFunction: localFunction, isUnqualified: bare != nil))
                    continue
                }
            }
            guard let keys else { return nil }
            evidence.keys.formUnion(keys)
        }
        return evidence
    }

    private static func literalKeys(_ expression: ExprSyntax) -> Set<String>? {
        guard let literal = expression.as(StringLiteralExprSyntax.self), literal.segments.count == 1,
              let segment = literal.segments.first?.as(StringSegmentSyntax.self) else { return nil }
        let format = segment.content.text
        let length = format.utf16.count
        var rest = NSRange(location: 0, length: length)
        var keys = Set<String>()
        while let match = comparison.firstMatch(in: format, options: .anchored, range: rest) {
            keys.formUnion((format as NSString).substring(with: match.range(at: 1)).components(separatedBy: "."))
            let end = NSMaxRange(match.range)
            if end == length { return keys }
            rest = NSRange(location: end, length: length - end)
            guard let join = conjunction.firstMatch(in: format, options: .anchored, range: rest) else { return nil }
            let next = NSMaxRange(join.range)
            rest = NSRange(location: next, length: length - next)
        }
        return nil
    }
}
