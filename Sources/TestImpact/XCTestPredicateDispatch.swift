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
    // XCTest publishes both the Boolean property name and its is-prefixed getter to KVC.
    private static let elementAttributes: Set<String> = [
        "identifier", "label", "title", "value", "placeholderValue", "elementType", "exists", "hasFocus",
        "enabled", "isEnabled", "selected", "isSelected", "hittable", "isHittable",
        "horizontalSizeClass", "verticalSizeClass", "normalizedSliderPosition"
    ]

    struct Evidence: Codable, Equatable, Sendable {
        var keys: Set<String> = []
        var evaluatesRecords: Set<String>?
        var hasOpaqueRecordInput: Bool?
        var recordConstructorNames: Set<String>? = []
        var namedRecordInputs: [NamedCall]? = []
        var requiredSDKMembers: Set<String> = []
        var requiredApplicationFactories: Set<String> = []
        var applicationFactories: Set<String> = []
        var requiredBindings: Set<String> = []
        // Named format calls and other labels shared by Swift functions and SDK constructors.
        var namedFormats: [NamedCall] = []
        var foundationEvaluationSites: Set<String> = []
        // KVC happens inside Foundation or XCTest. The compiler does not
        // connect the predicate caller to getters on its runtime subject.
        var unverifiedPredicateSubjectOffsets: Set<Int>? = []
        var elementAttributeKeys: Set<String>? = []
        var declaredMethods: Set<ValueMethod> = []
        var requiredMethods: Set<ValueMethod> = []
        var markerBindings: [String: String] = [:]
        var defaultedFormatFunctions: [String: [Parameters]] = [:]
        /// Functions whose every possible predicate-format call is an immediate
        /// SDK constructor with literal varargs. Nil predates the alias-complete audit.
        var literalConstructorRegions: Set<SourceRegion>? = nil
        var stringParameterConstructorRegions: Set<SourceRegion>? = nil
    }

    struct ValueMethod: Codable, Hashable, Sendable {
        let receiver: String
        let signature: String
    }

    struct Parameters: Codable, Equatable, Sendable {
        var labels: [String]
        var defaulted: Set<Int>

        init(_ function: FunctionDeclSyntax) {
            let parameters = function.signature.parameterClause.parameters
            labels = parameters.map { SDKTestHelperSyntax.canonicalName($0.firstName.text) }
            defaulted = Set(parameters.enumerated().compactMap { $0.element.defaultValue == nil ? nil : $0.offset })
        }

        func accepts(_ arguments: [String]) -> Bool {
            // Swift binds arguments from left to right and can skip defaulted parameters.
            var next = 0
            for (index, label) in labels.enumerated() {
                if next < arguments.count, label == arguments[next] { next += 1 }
                else if !defaulted.contains(index) { return false }
            }
            return next == arguments.count
        }
    }

    struct NamedCall: Codable, Equatable, Sendable {
        var name: String
        var signature: String
        var keys: Set<String>?
        var argumentLabels: [String]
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
                   (file.helperReferences?[signature]?.declarations.isEmpty == false ||
                    file.ownershipPredicateAudit?.defaultedFormatFunctions[name]?.contains { $0.accepts(argumentLabels) } == true) { hasFunction = true }
            }
            return hasFunction
        }
    }

    static let bindingNames = scalarTypes.union([
        "Foundation", "NSObject", "AnyObject", "Any", "map", "XCUIElement", "NSPredicate", "Swift", "Sendable", "DateFormatter", "XCUIApplication",
        "StringLiteralType", "IntegerLiteralType", "FloatLiteralType", "BooleanLiteralType"
    ])
    // These APIs can interpret a string key or a supplied descriptor inside Foundation.
    private static let collectionCalls = ["filter": "using:", "filtered": "using:", "sort": "using:",
                                          "sortedArray": "using:", "compare": "_:to:"]
    static let identifiers: Set<String> = Set(collectionCalls.keys).union(
        ["format", "evaluate", "forKeyPath", "forFunction", "expressionValue", "ascending", "keyPath",
         "predicate", "evaluatedWith", "XCTNSPredicateExpectation", "expectation", "XCUIApplication"])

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

    // Callers tracking a constructor need an immutable value. Type-only lookups
    // can also use a mutable local in an enclosing statement list.
    static func binding(of receiver: ExprSyntax, at use: Syntax, allowMutableLocal: Bool = false) -> TokenSyntax? {
        guard let name = receiver.as(DeclReferenceExprSyntax.self)?.baseName.identifier?.name else { return nil }
        var node = use.parent
        var visibleStatements = Set<SyntaxIdentifier>()
        while let ancestor = node {
            if ancestor.is(CodeBlockItemListSyntax.self) { visibleStatements.insert(ancestor.id) }
            if let function = ancestor.as(FunctionDeclSyntax.self) {
                let bindings = function.tokens(viewMode: .sourceAccurate).filter {
                    $0.identifier?.name == name && PrivateTestHelperSyntax.shadowsReservedName($0)
                }
                guard bindings.count == 1, let token = bindings.first else { return nil }
                if function.signature.parameterClause.parameters.contains(where: { ($0.secondName ?? $0.firstName).id == token.id }) {
                    return token
                }
                if let loop = token.parent?.parent?.as(ForStmtSyntax.self), visibleStatements.contains(loop.body.statements.id) {
                    return token
                }
                guard let pattern = token.parent?.as(IdentifierPatternSyntax.self),
                      let binding = pattern.parent?.as(PatternBindingSyntax.self), binding.accessorBlock == nil,
                      let variable = binding.parent?.parent?.as(VariableDeclSyntax.self),
                      variable.bindingSpecifier.text == "let" || (allowMutableLocal && variable.bindingSpecifier.text == "var"),
                      variable.attributes.isEmpty, variable.endPosition <= use.position,
                      let list = variable.parent?.parent, visibleStatements.contains(list.id)
                else { return nil }
                return token
            }
            node = ancestor.parent
        }
        return nil
    }

    static func localConstructor(_ receiver: ExprSyntax, at use: Syntax) -> FunctionCallExprSyntax? {
        if let direct = receiver.as(FunctionCallExprSyntax.self) { return direct }
        guard let local = binding(of: receiver, at: use)?.parent?.parent?.as(PatternBindingSyntax.self),
              let call = local.initializer?.value.as(FunctionCallExprSyntax.self),
              local.typeAnnotation == nil || local.typeAnnotation?.type.trimmedDescription == call.calledExpression.trimmedDescription
        else { return nil }
        return call
    }

    private static func predicateBinding(_ syntax: some SyntaxProtocol) -> String? {
        switch syntax.tokens(viewMode: .sourceAccurate).map({ SDKTestHelperSyntax.canonicalName($0.text) }).joined() {
        case "NSPredicate", "NSPredicate.init": return "NSPredicate"
        case "Foundation.NSPredicate", "Foundation.NSPredicate.init": return "Foundation"
        default: return nil
        }
    }

    private static func predicateConstructor(_ expression: ExprSyntax, at use: Syntax) -> (FunctionCallExprSyntax, Set<String>)? {
        if let call = expression.as(FunctionCallExprSyntax.self), let name = predicateBinding(call.calledExpression) {
            return (call, [name])
        }
        guard let local = binding(of: expression, at: use)?.parent?.parent?.as(PatternBindingSyntax.self),
              let call = local.initializer?.value.as(FunctionCallExprSyntax.self) else { return nil }
        let explicit = predicateBinding(call.calledExpression)
        guard let annotation = local.typeAnnotation else { return explicit.map { (call, [$0]) } }
        let member = call.calledExpression.as(MemberAccessExprSyntax.self)
        let contextual = member?.base == nil && member?.declName.baseName.text == "init"
        guard let written = predicateBinding(annotation.type), contextual || explicit != nil else { return nil }
        return (call, Set([written, explicit].compactMap { $0 }))
    }

    /// Immutable locals can preserve an element parameter's identity across names.
    private static func elementParameterBindings(_ subject: ExprSyntax, at use: Syntax, evidence: inout Evidence) -> Set<String>? {
        var bindings: Set<String> = ["XCUIElement"]
        var expression = subject, site = use
        var queryRoot = false
        while true {
            if !queryRoot, let subscriptCall = expression.as(SubscriptCallExprSyntax.self),
               subscriptCall.arguments.count == 1, let key = subscriptCall.arguments.first,
               key.label == nil, let literal = key.expression.as(StringLiteralExprSyntax.self),
               literal.segments.allSatisfy({ $0.is(StringSegmentSyntax.self) }),
               let query = subscriptCall.calledExpression.as(MemberAccessExprSyntax.self),
               query.declName.baseName.text == "collectionViews", let receiver = query.base {
                queryRoot = true
                bindings.formUnion(["XCUIApplication", "XCUIElementQuery", "String", "StringLiteralType"])
                evidence.requiredSDKMembers.formUnion(["collectionViews", "subscript"])
                expression = receiver; site = Syntax(receiver)
                continue
            }
            guard let token = binding(of: expression, at: site) else { return nil }
            if let parameter = token.parent?.as(FunctionParameterSyntax.self) {
                return parameter.type.trimmedDescription == (queryRoot ? "XCUIApplication" : "XCUIElement") ? bindings : nil
            }
            guard let local = token.parent?.parent?.as(PatternBindingSyntax.self),
                  let value = local.initializer?.value else { return nil }
            if let type = local.typeAnnotation?.type.trimmedDescription {
                switch type {
                case "XCUIElement", "NSObject", "AnyObject", "Any": bindings.insert(type)
                case "XCUIApplication" where queryRoot: bindings.insert(type)
                case "Foundation.NSObject": bindings.insert("Foundation")
                case "Swift.AnyObject", "Swift.Any": bindings.insert("Swift")
                default: return nil
                }
            }
            // binding(of:at:) requires the local declaration to precede this site.
            expression = value
            site = Syntax(value)
        }
    }

    private static func isAuditedPredicate(_ predicate: ExprSyntax, at use: Syntax, evidence: inout Evidence,
                                           formatSubject: ExprSyntax? = nil, storedElement: Bool = false) -> Bool {
        guard let (call, constructorBindings) = predicateConstructor(predicate, at: use),
              call.additionalTrailingClosures.isEmpty else { return false }
        let supported: Bool
        if call.trailingClosure != nil {
            supported = call.arguments.isEmpty
        } else if let first = call.arguments.first {
            switch first.label?.identifier?.name {
            case "block": supported = call.arguments.count == 1 && first.expression.is(ClosureExprSyntax.self)
            case "value": supported = call.arguments.count == 1
            case "format":
                // A direct key lookup on an arbitrary object can execute a project getter.
                if let subject = formatSubject {
                    guard let bindings = elementParameterBindings(subject, at: use, evidence: &evidence) else { return false }
                    evidence.requiredBindings.formUnion(bindings)
                }
                if formatSubject != nil || storedElement {
                    guard let keys = literalKeys(first.expression, singleComponent: true), keys.isSubset(of: elementAttributes) else { return false }
                    evidence.elementAttributeKeys?.formUnion(keys)
                }
                supported = literalKeys(first.expression) != nil && scalarArguments(call, evidence: &evidence)
            default: supported = false
            }
        } else { supported = false }
        if supported {
            evidence.requiredBindings.formUnion(constructorBindings)
            evidence.requiredSDKMembers.insert("init")
        }
        return supported
    }

    // A closure over an explicitly typed Swift array can evaluate a predicate
    // on a stored XCUIElement field. Verify each lexical binding, including the
    // field declaration. The runner audit also checks SDK imports and overloads.
    private static func predicateRecord(_ receiver: ExprSyntax, subject: ExprSyntax, in identifiers: [String: [TokenSyntax]]) -> String? {
        guard let field = subject.as(MemberAccessExprSyntax.self),
              let record = field.base?.as(DeclReferenceExprSyntax.self)?.baseName.identifier?.name, field.declName.baseName.identifier?.name == "element",
              let predicate = receiver.as(MemberAccessExprSyntax.self), predicate.declName.baseName.identifier?.name == "predicate",
              predicate.base?.as(DeclReferenceExprSyntax.self)?.baseName.identifier?.name == record else { return nil }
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
                  closure.signature?.capture == nil else { return nil }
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
            else { return nil }
            var fields: [String: String] = [:]
            for item in structure.memberBlock.members {
                if item.decl.is(FunctionDeclSyntax.self) { continue }
                guard let variable = item.decl.as(VariableDeclSyntax.self), variable.attributes.isEmpty, variable.modifiers.isEmpty,
                      variable.bindingSpecifier.text == "let", variable.bindings.count == 1, let binding = variable.bindings.first,
                      let name = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier.identifier?.name,
                      let type = binding.typeAnnotation?.type.trimmedDescription, binding.initializer == nil, binding.accessorBlock == nil
                else { return nil }
                fields[name] = type
            }
            return fields["element"] == "XCUIElement" && fields["predicate"] == "NSPredicate" ? type : nil
        }
        return nil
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

    // A project value type cannot inherit Foundation's predicate implementation.
    // Its constructor must resolve to this declaration independently in each revision.
    private static func recordValueMethods(in identifiers: [String: [TokenSyntax]], tree: SourceFileSyntax,
                                           evidence: inout Evidence) {
        for item in tree.statements {
            guard let type = item.item.as(StructDeclSyntax.self), type.attributes.isEmpty,
                  let name = type.name.identifier?.name,
                  identifiers[name]?.filter(PrivateTestHelperSyntax.shadowsReservedName).map(\.id) == [type.name.id]
            else { continue }
            if let inherited = type.inheritanceClause {
                guard inherited.inheritedTypes.count == 1, let protocolType = inherited.inheritedTypes.first?.type,
                      SDKTestHelperSyntax.callerImportsSupported(tree) else { continue }
                let spelling = protocolType.trimmedDescription
                switch spelling {
                case "Sendable", "@unchecked Sendable": evidence.markerBindings[name] = "Sendable"
                case "Swift.Sendable", "@unchecked Swift.Sendable": evidence.markerBindings[name] = "Swift"
                default: continue
                }
            }
            for member in type.memberBlock.members {
                guard let method = member.decl.as(FunctionDeclSyntax.self), let base = method.name.identifier?.name else { continue }
                let signature = SDKTestHelperSyntax.signature(method)
                let labels = base == "evaluate" ? "with:" : collectionCalls[base]
                if signature.hasSuffix("(predicate:object:)") || labels.map({ signature == base + "(" + $0 + ")" }) == true {
                    evidence.declaredMethods.insert(.init(receiver: name, signature: signature))
                }
            }
        }
    }

    static func verifies(_ method: ValueMethod, module: String, in sources: [String: SwiftSourceSnapshot],
                         runnerKeys: Set<String>) -> Bool {
        var found = false
        for key in runnerKeys {
            guard let file = sources[key], file.identifierNames?.contains(method.receiver) != false,
                  file.ownershipDeclaredNames?.contains(method.receiver) != false else { continue }
            guard !found, key.hasPrefix(module + ":"), let proof = file.ownershipPredicateAudit,
                  proof.declaredMethods.contains(method) else { return false }
            if let marker = proof.markerBindings[method.receiver],
               runnerKeys.contains(where: { key in
                   guard let source = sources[key], source.identifierNames?.contains(marker) != false else { return false }
                   return source.ownershipDeclaredNames?.contains(marker) != false
               }) { return false }
            found = true
        }
        return found
    }

    static func receiverType(_ receiver: ExprSyntax?, at use: Syntax) -> String? {
        guard let receiver else { return nil }
        if let constructor = localConstructor(receiver, at: use) {
            return constructor.calledExpression.as(DeclReferenceExprSyntax.self)?.baseName.identifier?.name
        }
        return binding(of: receiver, at: use)?.parent?.as(FunctionParameterSyntax.self)?
            .type.as(IdentifierTypeSyntax.self)?.name.identifier?.name
    }

    private static func hasOpaqueEvaluation(in identifiers: [String: [TokenSyntax]], locations: SourceLocationConverter,
                                            path: String, evidence: inout Evidence) -> Bool {
        for token in identifiers["evaluate"] ?? [] {
            guard let reference = token.parent?.as(DeclReferenceExprSyntax.self) else { continue }
            let member = reference.parent?.as(MemberAccessExprSyntax.self).flatMap { $0.declName.id == reference.id ? $0 : nil }
            let expression = member.map { Syntax($0) } ?? Syntax(reference)
            // A stored evaluator can receive the test object at a later call.
            guard let call = expression.parent?.as(FunctionCallExprSyntax.self), call.calledExpression.id == expression.id else {
                if let labels = reference.argumentNames {
                    guard labels.arguments.first?.name.identifier?.name == "with" else { continue }
                } else if member == nil { continue }
                guard let type = receiverType(member?.base, at: expression), type != "NSPredicate" else { return true }
                evidence.requiredMethods.insert(.init(receiver: type, signature: "evaluate(with:)"))
                continue
            }
            guard call.arguments.first?.label?.identifier?.name == "with" else { continue }
            guard let subject = call.arguments.first?.expression, call.arguments.count == 1 else { return true }
            guard let receiver = member?.base else { return true }
            if let record = predicateRecord(receiver, subject: subject, in: identifiers) {
                evidence.evaluatesRecords = (evidence.evaluatesRecords ?? []).union([record])
                evidence.requiredBindings.formUnion(["NSPredicate", "XCUIElement", "map"])
            } else if !isAuditedPredicate(receiver, at: Syntax(call), evidence: &evidence, formatSubject: subject) {
                if isAuditedPredicate(receiver, at: Syntax(call), evidence: &evidence) {
                    evidence.unverifiedPredicateSubjectOffsets?.insert(token.positionAfterSkippingLeadingTrivia.utf8Offset)
                } else {
                    guard let type = receiverType(member?.base, at: Syntax(call)), type != "NSPredicate" else { return true }
                    evidence.requiredMethods.insert(.init(receiver: type, signature: "evaluate(with:)"))
                    continue
                }
            }
            evidence.foundationEvaluationSites.insert(SDKReceiverCallSyntax.point(for: token, locations: locations, path: path))
        }
        return false
    }

    private static func namedCall(_ call: FunctionCallExprSyntax, keys: Set<String>?,
                                  identifiers: [String: [TokenSyntax]]) -> NamedCall? {
        let bare = call.calledExpression.as(DeclReferenceExprSyntax.self)
        guard let name = (bare?.baseName ?? call.calledExpression.as(MemberAccessExprSyntax.self)?.declName.baseName)?.identifier?.name,
              !["NSPredicate", "NSExpression", "NSComparisonPredicate", "NSCompoundPredicate", "XCTNSPredicateExpectation", "init"].contains(name)
        else { return nil }
        let labels = call.arguments.map { SDKTestHelperSyntax.canonicalName($0.label?.text ?? "_") }
        let signature = name + "(" + labels.map { $0 + ":" }.joined() + ")"
        let bindings = (identifiers[name] ?? []).filter(PrivateTestHelperSyntax.shadowsReservedName)
        guard bindings.allSatisfy({ $0.parent?.is(FunctionDeclSyntax.self) == true }) else { return nil }
        let localFunction = bindings.contains { token in
            token.parent?.as(FunctionDeclSyntax.self).map { Parameters($0).accepts(labels) } == true
        }
        return .init(name: name, signature: signature, keys: keys, argumentLabels: labels,
                     hasLocalFunction: localFunction, isUnqualified: bare != nil)
    }

    private static func auditExpectations(in identifiers: [String: [TokenSyntax]], supportedImports: Bool, evidence: inout Evidence) -> Bool {
        // A stored constructor, metatype or XCTestCase method can receive an
        // opaque predicate later, after the argument labels have disappeared.
        for token in identifiers["XCTNSPredicateExpectation"] ?? [] {
            if let type = token.parent?.as(IdentifierTypeSyntax.self),
               type.parent?.is(ReturnClauseSyntax.self) == true || type.parent?.is(TypeAnnotationSyntax.self) == true { continue }
            guard let reference = token.parent?.as(DeclReferenceExprSyntax.self) else { return false }
            let qualified = reference.parent?.as(MemberAccessExprSyntax.self).flatMap { $0.declName.id == reference.id ? Syntax($0) : nil }
            var factory = qualified ?? Syntax(reference)
            if let member = factory.parent?.as(MemberAccessExprSyntax.self), member.declName.baseName.text == "init" {
                factory = Syntax(member)
            }
            guard let call = factory.parent?.as(FunctionCallExprSyntax.self), call.calledExpression.id == factory.id else { return false }
        }
        for token in identifiers["expectation"] ?? [] {
            guard let ref = token.parent?.as(DeclReferenceExprSyntax.self), ref.argumentNames == nil else { continue }
            let qualified = ref.parent?.as(MemberAccessExprSyntax.self).flatMap { $0.declName.id == ref.id ? Syntax($0) : nil }
            let use = qualified ?? Syntax(ref)
            if let call = use.parent?.as(FunctionCallExprSyntax.self), call.calledExpression.id == use.id { continue }
            if qualified != nil || binding(of: ExprSyntax(ref), at: use) == nil { return false }
        }
        // XCTest evaluates the supplied predicate internally. An archived or
        // caller-supplied predicate can hide every selector from the source inventory.
        for label in ["predicate", "evaluatedWith"] {
            for token in identifiers[label] ?? [] {
                if let argument = token.parent?.as(DeclNameArgumentSyntax.self),
                   let labels = argument.parent?.parent?.as(DeclNameArgumentsSyntax.self),
                   let reference = labels.parent?.as(DeclReferenceExprSyntax.self) {
                    let names = labels.arguments.map { $0.name.identifier?.name ?? $0.name.text }
                    if names.starts(with: ["for", "evaluatedWith"]), reference.baseName.identifier?.name == "expectation" { return false }
                    if names == ["predicate", "object"] {
                        guard supportedImports, let member = reference.parent?.as(MemberAccessExprSyntax.self),
                              let type = receiverType(member.base, at: Syntax(member)), let name = reference.baseName.identifier?.name else { return false }
                        evidence.requiredMethods.insert(.init(receiver: type, signature: name + "(predicate:object:)"))
                    }
                    continue
                }
                guard let argument = token.parent?.as(LabeledExprSyntax.self), argument.label?.id == token.id,
                      let call = argument.parent?.parent?.as(FunctionCallExprSyntax.self), let first = call.arguments.first else { continue }
                let labels = call.arguments.map { $0.label?.identifier?.name }
                let member = call.calledExpression.as(MemberAccessExprSyntax.self)
                let name = (member?.declName.baseName ?? call.calledExpression.as(DeclReferenceExprSyntax.self)?.baseName)?.identifier?.name
                if label == "predicate", labels.contains("element"),
                   !isAuditedPredicate(argument.expression, at: Syntax(call), evidence: &evidence, storedElement: true) {
                    if supportedImports, let named = namedCall(call, keys: nil, identifiers: identifiers), named.isUnqualified {
                        evidence.namedRecordInputs?.append(named)
                    } else if supportedImports, let name = constructorName(call) {
                        evidence.recordConstructorNames?.insert(name)
                    } else {
                        evidence.hasOpaqueRecordInput = true
                    }
                }
                guard labels == ["predicate", "object"] || (name == "expectation" && labels.starts(with: ["for", "evaluatedWith"])) else { continue }
                let object = call.arguments.dropFirst().first?.expression
                let subject = object?.is(NilLiteralExprSyntax.self) == true ? nil : object
                if isAuditedPredicate(first.expression, at: Syntax(call), evidence: &evidence, formatSubject: subject) { continue }
                if supportedImports, labels == ["predicate", "object"], let name, name != "init",
                   let type = receiverType(member?.base, at: Syntax(call)) {
                    evidence.requiredMethods.insert(.init(receiver: type, signature: name + "(predicate:object:)"))
                } else if supportedImports, labels == ["predicate", "object"], let named = namedCall(call, keys: nil, identifiers: identifiers),
                          named.isUnqualified {
                    evidence.namedFormats.append(named)
                } else if isAuditedPredicate(first.expression, at: Syntax(call), evidence: &evidence) {
                    evidence.unverifiedPredicateSubjectOffsets?.insert(token.positionAfterSkippingLeadingTrivia.utf8Offset)
                } else { return false }
            }
        }
        return true
    }

    private static func literalConstructorRegions(in identifiers: [String: [TokenSyntax]], locations: SourceLocationConverter,
                                                  path: String, allowStringParameters: Bool = false) -> Set<SourceRegion> {
        var functions: [SyntaxIdentifier: FunctionDeclSyntax] = [:], invalid = Set<SyntaxIdentifier>()
        // A type alias or contextual .init has no NSPredicate token at the call.
        // Every format label/reference must therefore participate in the proof
        // before a function-wide exemption can cover its compiled initializer.
        let formatUses = (identifiers["format"] ?? []).filter {
            $0.parent?.as(LabeledExprSyntax.self)?.label?.id == $0.id || $0.parent?.is(DeclNameArgumentSyntax.self) == true
        }
        for token in (identifiers["NSPredicate"] ?? []) + formatUses {
            var owners: [FunctionDeclSyntax] = [], ancestor = token.parent
            while let node = ancestor {
                if let function = node.as(FunctionDeclSyntax.self) { owners.append(function); functions[function.id] = function }
                ancestor = node.parent
            }
            guard !owners.isEmpty else { continue }
            var call: FunctionCallExprSyntax?
            if let argument = token.parent?.as(LabeledExprSyntax.self), argument.label?.id == token.id {
                call = argument.parent?.parent?.as(FunctionCallExprSyntax.self)
            } else if let reference = token.parent?.as(DeclReferenceExprSyntax.self) {
                let member = reference.parent?.as(MemberAccessExprSyntax.self)
                let expression = member.map(Syntax.init) ?? Syntax(reference)
                if let candidate = expression.parent?.as(FunctionCallExprSyntax.self), candidate.calledExpression.id == expression.id {
                    call = candidate
                }
            }
            let valid = call.map { call in
                ["NSPredicate", "Foundation.NSPredicate"].contains(call.calledExpression.trimmedDescription) &&
                call.trailingClosure == nil && call.additionalTrailingClosures.isEmpty &&
                call.arguments.first?.label?.text == "format" &&
                call.arguments.enumerated().allSatisfy { index, argument in
                    guard index == 0 || argument.label == nil else { return false }
                    if let literal = argument.expression.as(StringLiteralExprSyntax.self) {
                        return literal.segments.allSatisfy { $0.is(StringSegmentSyntax.self) }
                    }
                    // A direct, uniquely resolved String parameter preserves
                    // the SDK CVarArg conformance. Aliases, inferred locals,
                    // interpolation, accessors and variadic parameters do not.
                    guard allowStringParameters, index > 0,
                          let parameter = binding(of: argument.expression, at: Syntax(call))?.parent?.as(FunctionParameterSyntax.self),
                          parameter.ellipsis == nil,
                          ["String", "Swift.String"].contains(parameter.type.trimmedDescription) else { return false }
                    return true
                }
            } ?? false
            if !valid { invalid.formUnion(owners.map(\.id)) }
        }
        return Set(functions.filter { !invalid.contains($0.key) }.values.map {
            .init(path: path, startLine: locations.location(for: $0.positionAfterSkippingLeadingTrivia).line,
                  endLine: locations.location(for: $0.endPositionBeforeTrailingTrivia).line)
        })
    }

    static func evidence(in identifiers: [String: [TokenSyntax]], tree: SourceFileSyntax,
                         locations: SourceLocationConverter, path: String) -> Evidence? {
        var evidence = Evidence()
        evidence.literalConstructorRegions = literalConstructorRegions(in: identifiers, locations: locations, path: path)
        evidence.stringParameterConstructorRegions = literalConstructorRegions(in: identifiers, locations: locations, path: path, allowStringParameters: true)
        evidence.applicationFactories = applicationFactories(in: identifiers)
        recordValueMethods(in: identifiers, tree: tree, evidence: &evidence)
        // A declaration alone performs no dispatch. Bind ordinary Swift calls and
        // stored methods to their value type; unresolved SDK consumers retain fallback.
        for (name, labels) in collectionCalls {
            for token in identifiers[name] ?? [] {
                guard let reference = token.parent?.as(DeclReferenceExprSyntax.self) else { continue }
                let member = reference.parent?.as(MemberAccessExprSyntax.self).flatMap { $0.declName.id == reference.id ? $0 : nil }
                let use = member.map(Syntax.init) ?? Syntax(reference)
                if let call = use.parent?.as(FunctionCallExprSyntax.self), call.calledExpression.id == use.id {
                    let supplied = call.arguments.map { ($0.label?.identifier?.name ?? "_") + ":" }.joined()
                    guard supplied == labels else { continue }
                } else if let arguments = reference.argumentNames {
                    guard SDKTestHelperSyntax.canonicalName(arguments.arguments.map { ($0.name.identifier?.name ?? $0.name.text) + ":" }.joined()) == labels else { continue }
                } else if member == nil {
                    continue
                } else if name == "filter", let binding = use.parent?.as(InitializerClauseSyntax.self)?.parent?.as(PatternBindingSyntax.self),
                        let function = binding.typeAnnotation?.type.as(FunctionTypeSyntax.self),
                        function.returnClause.type.is(ArrayTypeSyntax.self) {
                    // Foundation filter(using:) returns Void and cannot satisfy this function type.
                    continue
                }
                guard let type = receiverType(member?.base, at: use) else { return nil }
                evidence.requiredMethods.insert(.init(receiver: type, signature: name + "(" + labels + ")"))
            }
        }
        // NSSortDescriptor can be constructed through an alias or contextual .init.
        // Its string key is also used when a descriptor escapes into a collection.
        for token in identifiers["ascending"] ?? [] {
            if let label = token.parent?.as(DeclNameArgumentSyntax.self),
               let labels = label.parent?.parent?.as(DeclNameArgumentsSyntax.self),
               labels.arguments.first?.name.identifier?.name == "key" { return nil }
            guard let argument = token.parent?.as(LabeledExprSyntax.self), argument.label?.id == token.id,
                  let call = argument.parent?.parent?.as(FunctionCallExprSyntax.self),
                  let key = call.arguments.first, key.label?.identifier?.name == "key" else { continue }
            guard let keys = literalKeyPath(key.expression) else { return nil }
            evidence.keys.formUnion(keys)
        }
        // Key-path expressions can be evaluated by Foundation inside a collection.
        // Inspect the origin, including contextual initializers and initializer references.
        for token in (identifiers["forKeyPath"] ?? []) + (identifiers["keyPath"] ?? []) {
            if let label = token.parent?.as(DeclNameArgumentSyntax.self) {
                if token.identifier?.name == "keyPath", let labels = label.parent?.parent?.as(DeclNameArgumentsSyntax.self),
                   !labels.arguments.contains(where: { ["for", "object"].contains($0.name.identifier?.name) }) { continue }
                return nil
            }
            guard let argument = token.parent?.as(LabeledExprSyntax.self), argument.label?.id == token.id else { continue }
            if token.identifier?.name == "keyPath", let call = argument.parent?.parent?.as(FunctionCallExprSyntax.self),
               !call.arguments.contains(where: { ["for", "object"].contains($0.label?.identifier?.name) }) { continue }
            if argument.expression.is(KeyPathExprSyntax.self) { continue }
            guard let keys = literalKeyPath(argument.expression) else { return nil }
            evidence.keys.formUnion(keys)
        }
        // An expression supplied by another caller or a function expression may invoke an arbitrary selector.
        if identifiers["expressionValue"]?.contains(where: { $0.parent?.is(DeclReferenceExprSyntax.self) == true }) == true ||
            identifiers["forFunction"]?.contains(where: { $0.parent?.is(LabeledExprSyntax.self) == true || $0.parent?.is(DeclNameArgumentSyntax.self) == true }) == true { return nil }
        for item in tree.statements {
            guard let function = item.item.as(FunctionDeclSyntax.self),
                  function.signature.parameterClause.parameters.contains(where: { ["format", "predicate"].contains($0.firstName.identifier?.name) }) else { continue }
            let parameters = Parameters(function)
            if !parameters.defaulted.isEmpty {
                evidence.defaultedFormatFunctions[SDKTestHelperSyntax.canonicalName(function.name.text), default: []].append(parameters)
            }
        }
        guard !hasOpaqueEvaluation(in: identifiers, locations: locations, path: path, evidence: &evidence) else { return nil }
        lazy var supportedImports = SDKTestHelperSyntax.callerImportsSupported(tree)
        guard (evidence.requiredBindings.isEmpty && evidence.requiredMethods.isEmpty) || supportedImports else { return nil }
        guard auditExpectations(in: identifiers, supportedImports: supportedImports, evidence: &evidence) else { return nil }
        for token in identifiers["format"] ?? [] {
            // A stored initializer has no format expression at the reference site.
            if let label = token.parent?.as(DeclNameArgumentSyntax.self),
               let labels = label.parent?.parent?.as(DeclNameArgumentsSyntax.self),
               labels.arguments.first?.id == label.id,
               let reference = labels.parent?.as(DeclReferenceExprSyntax.self), reference.baseName.text == "init" {
                let type = reference.parent?.as(MemberAccessExprSyntax.self)?.base?.trimmedDescription
                guard let type, let binding = stringBinding(type), supportedImports else { return nil }
                evidence.requiredBindings.insert(binding)
            }
            guard let argument = token.parent?.as(LabeledExprSyntax.self), argument.label?.id == token.id,
                  let call = argument.parent?.parent?.as(FunctionCallExprSyntax.self),
                  call.arguments.first?.id == argument.id else { continue }
            // An implicit initializer or a type alias may construct an NSPredicate.
            if let binding = stringBinding(call.calledExpression.trimmedDescription) {
                // With other imports in scope the spelling alone cannot prove a
                // String initializer. A plain numeric printf template still
                // exposes every possible identifier, even through a type alias.
                if !supportedImports {
                    guard let words = printfTemplateWords(argument.expression) else { return nil }
                    evidence.keys.formUnion(words)
                }
                evidence.requiredBindings.insert(binding)
                continue
            }
            let keys = literalKeys(argument.expression)
            if supportedImports, let named = namedCall(call, keys: keys, identifiers: identifiers) {
                evidence.namedFormats.append(named)
                continue
            }
            guard let keys else { return nil }
            evidence.keys.formUnion(keys)
        }
        return evidence
    }

    static func stringBinding(_ spelling: String) -> String? {
        switch SDKTestHelperSyntax.canonicalName(spelling) {
        case "String", "String.init": return "String"
        case "Swift.String", "Swift.String.init": return "Swift"
        default: return nil
        }
    }

    private static func printfTemplateWords(_ expression: ExprSyntax) -> Set<String>? {
        guard let literal = expression.as(StringLiteralExprSyntax.self), literal.segments.count == 1,
              let segment = literal.segments.first?.as(StringSegmentSyntax.self) else { return nil }
        let template = segment.content.text
        // Only literal words, punctuation and numeric conversions. This excludes
        // predicate operators, calls, substitutions, object arguments and escapes.
        guard template.range(of: #"^(?:[a-zA-Z_0-9.-]|%[0-9]*(?:\.[0-9]+)?[diuf])+$"#,
                             options: .regularExpression) != nil else { return nil }
        return Set(template.split { !$0.isLetter && !$0.isNumber && $0 != "_" }.map(String.init))
    }

    private static func literalKeyPath(_ expression: ExprSyntax) -> Set<String>? {
        guard let literal = expression.as(StringLiteralExprSyntax.self), literal.segments.count == 1,
              let segment = literal.segments.first?.as(StringSegmentSyntax.self) else { return nil }
        let parts = segment.content.text.components(separatedBy: ".")
        guard parts.allSatisfy({ $0.range(of: #"^[a-zA-Z_][a-zA-Z_0-9]*$"#, options: .regularExpression) != nil }) else { return nil }
        return Set(parts)
    }

    private static func literalKeys(_ expression: ExprSyntax, singleComponent: Bool = false) -> Set<String>? {
        guard let literal = expression.as(StringLiteralExprSyntax.self), literal.segments.count == 1,
              let segment = literal.segments.first?.as(StringSegmentSyntax.self) else { return nil }
        let format = segment.content.text
        let length = format.utf16.count
        var rest = NSRange(location: 0, length: length)
        var keys = Set<String>()
        while let match = comparison.firstMatch(in: format, options: .anchored, range: rest) {
            let components = (format as NSString).substring(with: match.range(at: 1)).components(separatedBy: ".")
            if singleComponent && components.count != 1 { return nil }
            keys.formUnion(components)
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
