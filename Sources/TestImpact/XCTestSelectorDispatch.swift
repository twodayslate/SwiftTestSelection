// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import SwiftSyntax

/// An Objective-C invocation can reach an XCTest entry without a Swift call or
/// a compiler edge to that entry. Check both revisions of the UI runner's code.
enum XCTestSelectorDispatch {
    private static let invocationNames: Set<String> = [
        "perform", "performSelector", "performSelectorOnMainThread", "performSelectorInBackground",
        "makeObjectsPerformSelector", "invokeTest", "performTest", "NSInvocation", "invokeWithTarget",
        "instanceMethod", "method", "methodFor", "instanceMethodFor", "methodSignatureForSelector",
        "method_getImplementation", "method_setImplementation", "method_exchangeImplementations",
        "method_invoke", "class_getMethodImplementation", "class_replaceMethod", "class_addMethod",
        "objc_msgSend", "objc_msgSendSuper", "sendAction", "tryToPerform", "methodForSelector",
        "forwardInvocation", "dlsym"
    ]
    private static let selectorLabels: Set<String> = ["selector", "forSelector", "aSelector", "onMainThread", "forAction"]
    private static let selectorConstructors: Set<String> = ["Selector", "NSSelectorFromString", "sel_registerName", "sel_getUid"]

    static func needsSelectorLiterals(_ names: Set<String>?) -> Bool {
        names?.isDisjoint(with: selectorConstructors) != true
    }

    // A type annotation or runtime method lookup does not itself send a message.
    // Record constant selectors too: a consumer can pass them to another API.
    // Interpolation, escaped literals and function aliases require fallback.
    static func literalSelectors(_ identifiers: [String: [TokenSyntax]]) -> Set<String>? {
        var selectors = Set<String>()
        func record(_ expression: ExprSyntax) -> Bool {
            guard let literal = expression.as(StringLiteralExprSyntax.self), literal.segments.count == 1,
                  let string = literal.segments.first?.as(StringSegmentSyntax.self),
                  !string.content.text.contains("\\") else { return false }
            selectors.insert(string.content.text)
            return true
        }
        // A contextual string literal can become a Selector without spelling a
        // constructor. Follow explicitly typed aggregate initializers to each
        // selector value. A parameter, type alias or arbitrary producer is opaque.
        func inspect(_ type: TypeSyntax, value: ExprSyntax) -> Bool {
            guard type.tokens(viewMode: .sourceAccurate).contains(where: { $0.identifier?.name == "Selector" }) else { return true }
            if let array = type.as(ArrayTypeSyntax.self), let values = value.as(ArrayExprSyntax.self) {
                return values.elements.allSatisfy { inspect(array.element, value: $0.expression) }
            }
            if let tuple = type.as(TupleTypeSyntax.self), let values = value.as(TupleExprSyntax.self),
               tuple.elements.count == values.elements.count {
                return zip(tuple.elements, values.elements).allSatisfy { inspect($0.type, value: $1.expression) }
            }
            guard type.as(IdentifierTypeSyntax.self)?.name.identifier?.name == "Selector" ||
                  type.as(MemberTypeSyntax.self)?.name.identifier?.name == "Selector" else { return false }
            if value.as(MacroExpansionExprSyntax.self)?.macroName.text == "selector" { return true }
            if let call = value.as(FunctionCallExprSyntax.self),
               let token = call.calledExpression.as(DeclReferenceExprSyntax.self)?.baseName ??
                  call.calledExpression.as(MemberAccessExprSyntax.self)?.declName.baseName,
               selectorConstructors.contains(token.identifier?.name ?? ""), call.arguments.count == 1,
               let argument = call.arguments.first { return record(argument.expression) }
            return record(value)
        }
        var checked = Set<SyntaxIdentifier>()
        for name in selectorConstructors {
            for token in identifiers[name] ?? [] {
                if name == "Selector", token.parent?.is(IdentifierTypeSyntax.self) == true ||
                    token.parent?.is(MemberTypeSyntax.self) == true {
                    var ancestor = token.parent
                    while let node = ancestor, !node.is(TypeAnnotationSyntax.self) { ancestor = node.parent }
                    guard let annotation = ancestor?.as(TypeAnnotationSyntax.self),
                          let binding = annotation.parent?.as(PatternBindingSyntax.self),
                          let initializer = binding.initializer else { return nil }
                    if checked.insert(binding.id).inserted && !inspect(annotation.type, value: initializer.value) { return nil }
                    continue
                }
                guard let reference = token.parent?.as(DeclReferenceExprSyntax.self) else { return nil }
                let member = reference.parent?.as(MemberAccessExprSyntax.self)
                let expression = member.flatMap { $0.declName.id == reference.id ? Syntax($0) : nil } ?? Syntax(reference)
                guard let call = expression.parent?.as(FunctionCallExprSyntax.self), call.calledExpression.id == expression.id,
                      call.arguments.count == 1, let argument = call.arguments.first,
                      record(argument.expression) else { return nil }
            }
        }
        return selectors
    }

    /// XCTest.run() dispatches the receiver's test entries inside the framework.
    /// A stored method or an unbound XCTest.run(test) can do the same later.
    static func mayRunTests(_ tokens: [TokenSyntax]) -> Bool {
        tokens.contains { token in
            if let function = token.parent?.as(FunctionDeclSyntax.self), function.name.id == token.id { return false }
            guard let reference = token.parent?.as(DeclReferenceExprSyntax.self) else { return true }
            let member = reference.parent?.as(MemberAccessExprSyntax.self)
            let expression = member.flatMap { $0.declName.id == reference.id ? Syntax($0) : nil } ?? Syntax(reference)
            guard let call = expression.parent?.as(FunctionCallExprSyntax.self), call.calledExpression.id == expression.id else { return true }
            return call.trailingClosure == nil && call.arguments.count <= 1 && call.arguments.first?.label == nil
        }
    }

    private static func mayInvokeSelector(_ identifiers: Set<String>, references: [String: SDKTestHelperSyntax.References]) -> Bool {
        if !identifiers.isDisjoint(with: invocationNames) { return true }
        let selectorCalls = ["value(forKey:)", "value(forKeyPath:)", "addTarget(_:action:for:)"]
        if selectorCalls.contains(where: { references[$0] != nil }) { return true }
        guard !identifiers.isDisjoint(with: selectorLabels) else { return false }
        return references.keys.contains { signature in
            guard let opening = signature.firstIndex(of: "(") else { return false }
            let labels = signature[signature.index(after: opening)...].dropLast().split(separator: ":")
            return labels.contains { selectorLabels.contains(String($0)) }
        }
    }

    /// Compiled adapters and dependency modules may send messages without a
    /// corresponding project source call. Inspect the closure of each exclusion.
    static func compilerBlocker(excluded: Set<String>, graph: DependencyGraph) -> String? {
        var pending = Set(excluded.flatMap { graph.tests[$0] ?? [] }).sorted()
        var visited = Set<String>()
        while let id = pending.popLast() {
            guard visited.insert(id).inserted, let node = graph.functions[id] else { continue }
            if node.dynamicDeclarations.contains("XCTest.run") {
                return "Compiled exclusion can run XCTest entries through " + node.name
            }
            guard let signatures = node.dynamicCallSignatures else {
                if !node.dynamicDeclarations.isEmpty { return "Missing compiled selector signatures for " + node.name }
                pending.append(contentsOf: node.dependencies.sorted())
                continue
            }
            for signature in signatures where signature.contains("Selector") {
                // XCTest binds these forwarding initializers into every test's
                // roots. The initializer passes the selector to its superclass.
                if signature.contains(".init!initializer.foreign : ("), signature.contains(" -> (Selector) -> "),
                   node.name.hasSuffix(".init(selector:)") || node.name.hasSuffix(".__allocating_init(selector:)") { continue }
                return "Compiled exclusion can dispatch a selector through " + node.name
            }
            pending.append(contentsOf: node.dependencies.sorted())
        }
        return nil
    }

    static func blocker(module: String, current: XcodeTestGraph, base: [String: SwiftSourceSnapshot],
                        evidence: HeadOnlyRuntimeSourceEvidence, names: Set<String>) -> String? {
        // UI tests run in their own runner. If the compiler import inventory is
        // unavailable, inspect all captured project modules. A historical import
        // edit invalidates the narrower head closure.
        let closure = current.runtimeInventory?.importedModules(from: [module])
        let allKeys = Set(current.sources.keys).union(base.keys)
        func owner(_ key: String) -> String { String(key.prefix { $0 != ":" }) }
        func imports(_ snapshot: SwiftSourceSnapshot?) -> [String] {
            snapshot?.units.filter { $0.kind == "import" }.map { $0.key + "\0" + ($0.conditionalBranch ?? "") }.sorted() ?? []
        }
        let keys = allKeys.filter { closure?.contains(owner($0)) ?? true }
        if keys.contains(where: { imports(base[$0]) != imports(current.sources[$0]) }) {
            return "Historical runner imports cannot be verified from the head build."
        }
        let modules = closure ?? Set(current.modules.values).union(keys.map(owner))
        if modules.contains(where: { current.hasUninspectedSwiftInputs(in: $0) || current.unresolvedProductRoles?[$0] != nil }) {
            return "Uninspected runner inputs may dispatch XCTest selectors."
        }
        for target in current.targets where current.modules[target.name].map(modules.contains) == true {
            guard let owner = current.modules[target.name], target.sourceFiles.allSatisfy({ path in
                path.hasSuffix(".swift") && current.sources[owner + ":" + path] != nil
            }) else { return "Incomplete source inventory for XCTest selector dispatch in " + target.name }
        }
        for key in keys.sorted() {
            let path = String(key.dropFirst(owner(key).count + 1))
            guard evidence.regularSourcePaths.contains(path), let blob = evidence.sourceBlobIDs[path],
                  current.sources[key]?.sourceBlobIDs?.contains(blob) == true,
                  base[key] != nil || evidence.addedOnlySourcePaths.contains(path) else {
                return "Missing Git-authenticated runner source for " + key
            }
            for snapshot in [base[key], current.sources[key]].compactMap({ $0 }) {
                guard snapshot.diagnostics.isEmpty, let identifiers = snapshot.identifierNames,
                      let references = snapshot.helperReferences else {
                    return "Missing XCTest selector evidence in " + key
                }
                if identifiers.contains("defaultTestSuite") || identifiers.contains("XCTestSuite") ||
                    (identifiers.contains("run") && snapshot.ownershipMayRunTests != false) {
                    return "Possible nested XCTest execution in " + key
                }
                if mayInvokeSelector(identifiers, references: references) {
                    return "Possible runtime XCTest selector invocation in " + key
                }
                if needsSelectorLiterals(identifiers) {
                    guard let literals = snapshot.ownershipSelectorLiterals,
                          !literals.contains(where: { selector in
                              let base = String(selector.prefix { $0 != ":" })
                              return base.hasPrefix("test") || names.contains(base)
                          }) else { return "Unresolved or matching Objective-C selector in " + key }
                }
            }
        }
        return nil
    }
}
