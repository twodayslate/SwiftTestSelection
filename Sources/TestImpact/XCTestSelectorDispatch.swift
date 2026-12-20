// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import SwiftSyntax

/// An Objective-C invocation can reach an XCTest entry without a Swift call or
/// a compiler edge to that entry. Check both revisions of the UI runner's code.
enum XCTestSelectorDispatch {
    private static let invocationNames: Set<String> = [
        "performSelector", "performSelectorOnMainThread", "performSelectorInBackground",
        "makeObjectsPerformSelector", "invokeTest", "performTest", "NSInvocation", "invokeWithTarget",
        "instanceMethod", "methodFor", "instanceMethodFor", "methodSignatureForSelector",
        "method_getImplementation", "method_setImplementation", "method_exchangeImplementations",
        "method_invoke", "class_getMethodImplementation", "class_replaceMethod", "class_addMethod",
        "objc_msgSend", "objc_msgSendSuper", "sendAction", "tryToPerform", "methodForSelector",
        "forwardInvocation", "dlsym", "dictionaryWithValues", "dictionaryWithValuesForKeys"
    ]
    private static let mutableKVCProxies: Set<String> = ["mutableArrayValue", "mutableOrderedSetValue", "mutableSetValue"]
    private static let applicationLaunches: Set<String> = [
        "XCUIApplication.launch", "XCUIApplication.activate", "XCUIApplication.open", "XCUISystem.open", "XCUISiriService.activate",
        "Process.launch", "Process.run", "Process.launchedProcess",
        "NSWorkspace.launchApplication", "NSWorkspace.open", "NSWorkspace.openFile", "NSWorkspace.openApplication"
    ]
    // These operations dispatch to an object’s accessors or observer inside
    // Foundation. A .initial observation delivers the callback during registration.
    private static let kvcCallbacks: Set<String> = [
        "NSObject.validateValue", "NSObject.setValue", "NSObject.setValuesForKeys", "NSObject.addObserver", "NSObject.willChangeValue", "NSObject.didChangeValue",
        "XCTKVOExpectation.init", "XCTestCase.keyValueObservingExpectation"
    ]
    private static let compiledKVCProxies = Set(mutableKVCProxies.map { "NSObject." + $0 })
    private static let selectorLabels: Set<String> = ["selector", "forSelector", "aSelector", "onMainThread", "forAction"]
    private static let selectorCalls: Set<String> = ["value(forKey:)", "value(forKeyPath:)", "addTarget(_:action:for:)"]
    static let dispatchReferenceLabels = selectorLabels.union(["forKey", "forKeyPath", "action"])
    private static let selectorConstructors: Set<String> = ["Selector", "NSSelectorFromString", "sel_registerName", "sel_getUid"]

    // A Swift protocol witness can inherit the requirement's explicit Objective-C
    // selector, including when the witness itself has no @objc attribute.
    static func explicitSelectorNames(_ tokens: [TokenSyntax]) -> (methods: [String: Set<String>], members: Set<String>) {
        var names: [String: Set<String>] = [:]
        var members = Set<String>()
        for token in tokens {
            guard let attribute = token.parent?.parent?.as(AttributeSyntax.self),
                  case .objCName(let pieces) = attribute.arguments, let selector = pieces.first?.name?.text else { continue }
            var node = attribute.parent
            while let ancestor = node, !ancestor.isProtocol(DeclSyntaxProtocol.self) || ancestor.is(IfConfigDeclSyntax.self) {
                node = ancestor.parent
            }
            // An explicit property/getter selector can also participate in KVC,
            // even without a Swift method sharing the selector's spelling.
            if let name = node?.as(FunctionDeclSyntax.self)?.name.identifier?.name {
                names[name, default: []].insert(selector)
            } else if node?.is(VariableDeclSyntax.self) != true && node?.is(AccessorDeclSyntax.self) != true && node?.is(SubscriptDeclSyntax.self) != true {
                continue
            }
            var owner: [String] = []
            var ancestor = node?.parent
            while let current = ancestor {
                if let ext = current.as(ExtensionDeclSyntax.self) { owner.append(ext.extendedType.trimmedDescription) }
                else if current.isProtocol(DeclGroupSyntax.self), let type = current.asProtocol(NamedDeclSyntax.self) { owner.append(type.name.text) }
                ancestor = current.parent
            }
            members.insert((owner.reversed() + [selector]).joined(separator: "."))
        }
        return (names, members)
    }

    /// KVC can receive instances of local classes even though those classes
    /// have no file-scope declaration or test-discovery entry.
    final class ElementDispatch: Codable, Sendable {
        let selectors: Set<String>
        let superclassNames: Set<String>
        let scopedAliases: Set<String>

        init(selectors: Set<String>, identifiers: [String: [TokenSyntax]]) {
            self.selectors = selectors
            var bases = Set<String>(), aliases = Set<String>()
            for (name, tokens) in identifiers {
                for token in tokens {
                    if let type = token.parent?.as(ClassDeclSyntax.self), token.id == type.name.id,
                       let base = type.inheritanceClause?.inheritedTypes.first {
                        bases.formUnion(base.type.tokens(viewMode: .sourceAccurate).compactMap { $0.identifier?.name })
                    }
                    if let alias = token.parent?.as(TypeAliasDeclSyntax.self), token.id == alias.name.id,
                       alias.parent?.parent?.parent?.is(SourceFileSyntax.self) != true { aliases.insert(name) }
                }
            }
            superclassNames = bases
            scopedAliases = aliases
        }
    }

    // Foundation uses the first capitalized character of each key-path component
    // to form simple and to-many KVC accessors. Preserve the rest of the key.
    private static func kvcAccessors(for key: String) -> Set<String> {
        let capitalized = key.prefix(1).uppercased() + key.dropFirst()
        return [
            key, "get" + capitalized, "is" + capitalized, "_" + key, "_get" + capitalized,
            "countOf" + capitalized, "enumeratorOf" + capitalized, "memberOf" + capitalized,
            "objectIn" + capitalized + "AtIndex", "indexIn" + capitalized + "OfObject", key + "AtIndexes"
        ]
    }

    private static func safePredicateKeys(_ keys: Set<String>?, names: Set<String>) -> Bool {
        keys?.allSatisfy { !$0.hasPrefix("test") && names.isDisjoint(with: kvcAccessors(for: $0)) } == true
    }

    private static func verifiedElementAccessors(for keys: Set<String>, in revisions: [[SwiftSourceSnapshot]]) -> Set<String>? {
        guard !keys.isEmpty else { return [] }
        let accessors = Set(keys.flatMap(kvcAccessors)).union(["value", "valueForKey", "valueForKeyPath", "valueForUndefinedKey"])
        for revision in revisions {
            guard let opaque = possibleElementAliases(in: revision) else { return nil }
            let possible = opaque.union(["XCUIElement", "XCUIApplication"])
            for file in revision {
                guard file.ownershipElementDispatch?.superclassNames.isDisjoint(with: possible) == true else { return nil }
            }
        }
        guard SDKTestHelperIsolation.memberBindingBlocker(revisions: revisions, members: accessors,
            sdkOwners: ["XCUIElement", "XCUIApplication", "NSObject", "XCUIElementAttributes"], explicitSelectorsOnly: true) == nil else { return nil }
        return accessors
    }

    /// Resolve class and alias chains to known non-element roots in each revision.
    /// A namesake in another source can only make the proof more conservative.
    private static func possibleElementAliases(in revision: [SwiftSourceSnapshot]) -> Set<String>? {
        let canonicalName = SDKTestHelperSyntax.canonicalName
        var aliases = Set<String>(), opaque: Set<String> = ["XCUIElement", "XCUIApplication"], declarations = Set<String>()
        var parents: [String: Set<String>] = [:]
        for file in revision {
            guard let names = file.ownershipDeclaredNames, let types = file.typeAliases,
                  let classes = file.superclasses, let bindings = file.ownershipTypeBindings, let dispatch = file.ownershipElementDispatch else { return nil }
            aliases.formUnion(dispatch.scopedAliases)
            opaque.formUnion(dispatch.scopedAliases)
            declarations.formUnion(names)
            let knownImports = file.helperImportsLocal == true && file.units.allSatisfy { $0.receiverUnsupportedImports?.isEmpty == true }
            for type in types {
                let parts = canonicalName(type).split(separator: ".")
                guard let last = parts.last else { return nil }
                let name = String(last)
                aliases.insert(name)
                if knownImports, parts.count == 2, case let .alias(target) = bindings[name]?.kind {
                    parents[name, default: []].insert(target)
                } else { opaque.insert(name) }
            }
            for (type, bases) in classes {
                guard let name = canonicalName(type).split(separator: ".").last.map(String.init) else { return nil }
                if knownImports { parents[name, default: []].formUnion(bases.map(canonicalName)) }
                else { opaque.insert(name) }
            }
        }
        var unrelated = Set<String>()
        if !declarations.contains("NSObject") { unrelated.insert("NSObject") }
        if !declarations.contains("Foundation") { unrelated.insert("Foundation.NSObject") }
        while true {
            let resolved = parents.compactMap { name, bases in
                !opaque.contains(name) && !unrelated.contains(name) && bases.isSubset(of: unrelated) ? name : nil
            }
            if resolved.isEmpty { return aliases.subtracting(unrelated) }
            unrelated.formUnion(resolved)
        }
    }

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

    /// Stored method references carry their labels on the name itself. They have
    /// no function-call syntax at the point where the selector is chosen.
    static func referencesDispatchMethod(_ identifiers: [String: [TokenSyntax]]) -> Bool {
        for label in dispatchReferenceLabels {
            for token in identifiers[label] ?? [] where token.parent?.is(DeclNameArgumentSyntax.self) == true {
                if selectorLabels.contains(label) { return true }
                guard let labels = token.parent?.parent?.parent?.as(DeclNameArgumentsSyntax.self),
                      let reference = labels.parent?.as(DeclReferenceExprSyntax.self) else { return true }
                let signature = reference.baseName.text + "(" + labels.arguments.map { $0.name.text + ":" }.joined() + ")"
                if selectorCalls.contains(SDKTestHelperSyntax.canonicalName(signature)) { return true }
            }
        }
        return false
    }

    /// XCTest.run() dispatches the receiver's test entries inside the framework.
    /// A stored method or an unbound XCTest.run(test) can do the same later.
    static func mayRunTests(_ tokens: [TokenSyntax]) -> Bool {
        mayReferenceMethod(tokens) { $0.trailingClosure == nil && $0.arguments.count <= 1 && $0.arguments.first?.label == nil }
    }

    static func mayLookupMethod(_ tokens: [TokenSyntax]) -> Bool {
        mayReferenceMethod(tokens) { _ in true }
    }

    enum PerformUse: String, Codable, Sendable { case local, workItem, unknown }

    static func performUse(_ tokens: [TokenSyntax], supportedImports: Bool) -> PerformUse {
        var usesWorkItem = false
        let unknown = mayReferenceMethod(tokens) { call in
            guard supportedImports, call.arguments.isEmpty, call.trailingClosure == nil,
                  let receiver = call.calledExpression.as(MemberAccessExprSyntax.self)?.base else { return true }
            let binding = XCTestPredicateDispatch.binding(of: receiver, at: Syntax(call))
            let type = binding?.parent?.as(FunctionParameterSyntax.self)?.type
                ?? binding?.parent?.parent?.as(PatternBindingSyntax.self)?.typeAnnotation?.type
            let constructor = XCTestPredicateDispatch.localConstructor(receiver, at: Syntax(call))
            let spelling = type?.trimmedDescription ?? constructor?.calledExpression.trimmedDescription
            guard let spelling, ["DispatchWorkItem", "Dispatch.DispatchWorkItem", "DispatchWorkItem.init",
                                 "Dispatch.DispatchWorkItem.init"].contains(spelling) else { return true }
            usesWorkItem = true
            return false
        }
        if unknown { return .unknown }
        return usesWorkItem ? .workItem : .local
    }

    private static func mayReferenceMethod(_ tokens: [TokenSyntax], matchingCall: (FunctionCallExprSyntax) -> Bool) -> Bool {
        // A bare reference after a local binding resolves to that value. Keep
        // checking its initializer and every explicitly qualified method use.
        var localBindings: [SyntaxIdentifier: AbsolutePosition] = [:]
        for token in tokens {
            if let parameter = token.parent?.as(FunctionParameterSyntax.self),
               (parameter.secondName ?? parameter.firstName).id == token.id,
               let function = parameter.parent?.parent?.parent?.parent?.as(FunctionDeclSyntax.self),
               let body = function.body {
                localBindings[body.statements.id] = body.position
            }
            guard let pattern = token.parent?.as(IdentifierPatternSyntax.self),
                  let binding = pattern.parent?.as(PatternBindingSyntax.self),
                  let variable = binding.parent?.parent?.as(VariableDeclSyntax.self),
                  let item = variable.parent?.as(CodeBlockItemSyntax.self),
                  let list = item.parent?.as(CodeBlockItemListSyntax.self),
                  list.parent?.is(CodeBlockSyntax.self) == true || list.parent?.is(ClosureExprSyntax.self) == true else { continue }
            localBindings[list.id] = min(localBindings[list.id] ?? binding.endPosition, binding.endPosition)
        }
        func isLocalRead(_ reference: DeclReferenceExprSyntax) -> Bool {
            guard reference.argumentNames == nil else { return false }
            var ancestor = reference.parent
            while let node = ancestor {
                if let start = localBindings[node.id], start <= reference.position { return true }
                if node.is(FunctionDeclSyntax.self) || node.isProtocol(DeclGroupSyntax.self) { break }
                ancestor = node.parent
            }
            return false
        }
        return tokens.contains { token in
            if token.parent?.is(IdentifierPatternSyntax.self) == true { return false }
            if let function = token.parent?.as(FunctionDeclSyntax.self), function.name.id == token.id { return false }
            if let parameter = token.parent?.as(FunctionParameterSyntax.self),
               parameter.firstName.id == token.id || parameter.secondName?.id == token.id { return false }
            if let argument = token.parent?.as(LabeledExprSyntax.self), argument.label?.id == token.id { return false }
            guard let reference = token.parent?.as(DeclReferenceExprSyntax.self) else { return true }
            let member = reference.parent?.as(MemberAccessExprSyntax.self)
            let qualified = member.flatMap { $0.declName.id == reference.id ? Syntax($0) : nil }
            if qualified == nil && isLocalRead(reference) { return false }
            let expression = qualified ?? Syntax(reference)
            guard let call = expression.parent?.as(FunctionCallExprSyntax.self), call.calledExpression.id == expression.id else {
                return true
            }
            return matchingCall(call)
        }
    }

    private static func mayInvokeSelector(_ identifiers: Set<String>, references: [String: SDKTestHelperSyntax.References]) -> Bool {
        if !identifiers.isDisjoint(with: invocationNames) || !identifiers.isDisjoint(with: mutableKVCProxies) { return true }
        if selectorCalls.contains(where: { references[$0] != nil }) { return true }
        guard !identifiers.isDisjoint(with: selectorLabels) else { return false }
        return references.keys.contains { signature in
            guard let opening = signature.firstIndex(of: "(") else { return false }
            let labels = signature[signature.index(after: opening)...].dropLast().split(separator: ":")
            return labels.contains { selectorLabels.contains(String($0)) }
        }
    }

    // Swift imports the XCTest initializer through an allocating thunk and an
    // Objective-C forwarding thunk. Check the caller supplying the predicate.
    static let expectationThunks: Set<String> = [
        "$sSo25XCTNSPredicateExpectationC9predicate6objectABSo11NSPredicateC_ypSgtcfC",
        "$sSo25XCTNSPredicateExpectationC9predicate6objectABSo11NSPredicateC_ypSgtcfcTO"
    ]

    private static func consumesExpectation(_ node: FunctionNode) -> Bool {
        if expectationThunks.contains(node.id) { return false }
        if !(node.compilerReferences ?? node.dependencies).isDisjoint(with: expectationThunks) ||
            node.dynamicDeclarations.contains("XCTNSPredicateExpectation.init") { return true }
        if node.dynamicDeclarations.contains("XCTestCase.expectation") {
            return node.dynamicCallSignatures?.contains { $0.contains("XCTestCase.expectation!") && $0.contains("NSPredicate") } != false
        }
        return false
    }

    // Foundation and XCTest can register an observer through an imported Swift
    // initializer or an overlay function with no dynamic call in the test.
    private static func registersObservation(_ symbol: String) -> Bool {
        symbol.hasPrefix("$sSo17XCTKVOExpectationC7keyPath6object") ||
            symbol.hasPrefix("$s10Foundation27_KeyValueCodingAndObservingPAAE7observe_7options13changeHandler") ||
            symbol.hasPrefix("$sSo10XCTestCaseC0A0E11expectation4that2on7options") ||
            (symbol.hasPrefix("$s6XCTest21XCTKeyPathExpectationC") && symbol.contains("14observedObject7options"))
    }

    /// Compiled adapters and dependency modules may send messages without a
    /// corresponding project source call. Inspect the closure of each exclusion.
    static func compilerBlocker(for test: String, graph: DependencyGraph,
                                predicateSites: [String: Set<String>] = [:],
                                codingSites: [String: Set<String>] = [:],
                                noncopyingArrayModules: Set<String> = [],
                                expectationOwners: [String: Set<SourceRegion>] = [:],
                                fileInputs: XCTestSourceFileAccess.RunnerInputs? = nil,
                                reviewedApplicationEffects: Bool = false, sourceFilesOnly: Bool = false) -> String? {
        let bridgeFreeModules = fileInputs.map {
            !$0.repositoryModules.isEmpty && $0.repositoryModules.isSubset(of: noncopyingArrayModules) ? noncopyingArrayModules : []
        } ?? noncopyingArrayModules
        let roots = sourceFilesOnly ? (graph.swiftTestingEntryRoots?[test] ?? graph.tests[test] ?? []) : (graph.tests[test] ?? [])
        var pending = roots.sorted()
        var visited = Set<String>()
        var hasChangedCaller = false, hasFileConsumer = false
        while let id = pending.popLast() {
            // Discovery has its own retained diagnostic. Scope ownership
            // reviews audit the per-entry file inputs independently.
            if sourceFilesOnly && SwiftTestingDiscoveryRoots.isDiscoveryRoot(id) { continue }
            guard visited.insert(id).inserted, let node = graph.functions[id] else { continue }
            // A concrete importer witness with closed SDK RawValue semantics
            // does not invoke every candidate in the uninstantiated generic
            // RawRepresentable body. Authenticate the exact forwarding shape.
            if fileInputs?.hasClosedImportedEnumEquality(node) == true { continue }
            // A launched app or subprocess can inspect the checkout outside
            // the runner's compiled call graph.
            let launches = node.dynamicDeclarations.intersection(applicationLaunches)
            if !launches.isEmpty && !(reviewedApplicationEffects && launches.isSubset(of: ["XCUIApplication.launch", "XCUIApplication.activate"])) {
                return "Application launched through " + node.name + " has unverified runtime file inputs."
            }
            if let fileInputs {
                let reviewedFiles = fileInputs.hasReviewedFileInputs(node)
                if fileInputs.observesSource(node) || (!reviewedFiles && XCTestSourceFileAccess.mayReadExternalFile(node, in: graph)) {
                    return "Compiled exclusion can observe source files through " + node.name
                }
                // Imported initializers bridge erased operands in forwarding
                // thunks. Reuse the complete bridge-free revision proof for
                // these exact noncopying bridges. A constant predicate alone
                // cannot rule out a project Error supplied as its object.
                var verifiedBridges = Set<String>()
                if fileInputs.verifiesBridgeOrigins(node.captureModules, modules: bridgeFreeModules) {
                    if expectationThunks.contains(node.id) { verifiedBridges.insert(SDKReceiverContracts.objectBridge) }
                    if XCTestFoundationCallbacks.noncopyingArrayInitializers.contains(node.id) {
                        verifiedBridges.insert(SDKReceiverContracts.arrayBridge)
                    }
                    // The explicit runtime review also audits the SDK and
                    // source producers of this adapter's substitution bindings.
                    // It is not a contract for arbitrary Dictionary<String, Any>.
                    if reviewedApplicationEffects, node.id == SDKReceiverContracts.predicateBlockThunk,
                       node.receiverGenericCalls == [SDKReceiverContracts.dictionaryFromObjectiveC + "\tString, Any"] {
                        verifiedBridges.insert(SDKReceiverContracts.dictionaryFromObjectiveC)
                    }
                }
                if !sourceFilesOnly && fileInputs.hasUnverifiedRuntimeWitness(node, in: graph, verifiedBridges: verifiedBridges) {
                    return "Compiled exclusion can invoke an unverified protocol witness through " + node.name
                }
                if !reviewedFiles && XCTestSourceFileAccess.hasUnverifiedFileArguments(node, in: graph) {
                    return "The capture cannot verify the file inputs of an external call in " + node.name
                }
                if !reviewedFiles && fileInputs.canReadFiles(node) {
                    if fileInputs.repositoryModules.contains(node.module) {
                        return "Compiled exclusion can read files through " + node.name
                    }
                    hasFileConsumer = true
                }
                if !reviewedFiles && fileInputs.receivesCallerFile(node) { hasFileConsumer = true }
                if node.regions.contains(where: { fileInputs.changedPaths.contains($0.path) }) { hasChangedCaller = true }
            }
            if sourceFilesOnly {
                pending.append(contentsOf: (fileInputs?.runtimeDependencies(of: node, in: graph) ?? node.dependencies).sorted())
                continue
            }
            if !node.dynamicDeclarations.isDisjoint(with: kvcCallbacks) || !node.dynamicDeclarations.isDisjoint(with: compiledKVCProxies) ||
                (node.compilerReferences ?? node.dependencies).contains(where: registersObservation) ||
                !node.dynamicDeclarations.isDisjoint(with: ["NSObject.value", "NSObject.dictionaryWithValues",
                                                          "NSExpression.expressionValue", "NSArray.filtered", "NSSet.filtered",
                                                          "NSMutableArray.filter", "NSMutableSet.filter", "NSOrderedSet.filtered",
                                                          "NSMutableOrderedSet.filter", "NSSortDescriptor.compare", "NSArray.sortedArray",
                                                          "NSMutableArray.sort", "NSSet.sortedArray", "NSOrderedSet.sortedArray",
                                                          "NSMutableOrderedSet.sort"]) {
                return "Compiled exclusion can invoke a selector through key-value coding in " + node.name
            }
            var reviewedPredicateBridge: Set<String> = reviewedApplicationEffects && node.id == SDKReceiverContracts.predicateBlockThunk &&
                fileInputs?.verifiesBridgeOrigins(node.captureModules, modules: bridgeFreeModules) == true &&
                node.receiverGenericCalls == [SDKReceiverContracts.dictionaryFromObjectiveC + "\tString, Any"]
                ? [SDKReceiverContracts.dictionaryFromObjectiveC] : []
            reviewedPredicateBridge.formUnion(fileInputs?.verifiedFoundationOperands(in: node) ?? [])
            if XCTestFoundationCallbacks.mayInvokeCallback(node, verifiedCodingSites: codingSites[node.module] ?? [],
                noncopyingArrays: bridgeFreeModules.contains(node.module), reviewedBridges: reviewedPredicateBridge) {
                return "Compiled exclusion can invoke a Foundation callback through " + node.name
            }
            if consumesExpectation(node), !node.regions.contains(where: { region in
                expectationOwners[node.module]?.contains { owner in
                    owner.path == region.path && owner.startLine <= region.startLine && region.endLine <= owner.endLine
                } == true
            }) {
                return "Compiled predicate expectation lacks an audited source caller in " + node.name
            }
            if node.dynamicDeclarations.contains("NSPredicate.evaluate"),
               !XCTestPredicateDispatch.hasAuditedSites(node, sites: predicateSites[node.module] ?? []) {
                return "Compiled predicate evaluation lacks an audited source site in " + node.name
            }
            if node.dynamicDeclarations.contains("XCTest.run") {
                return "Compiled exclusion can run XCTest entries through " + node.name
            }
            guard let signatures = node.dynamicCallSignatures else {
                if !node.dynamicDeclarations.isEmpty { return "Missing compiled selector signatures for " + node.name }
                pending.append(contentsOf: (fileInputs?.runtimeDependencies(of: node, in: graph) ?? node.dependencies).sorted())
                continue
            }
            for signature in signatures where signature.contains("Selector") {
                // XCTest binds these forwarding initializers into every test's
                // roots. The initializer passes the selector to its superclass.
                if signature.contains(".init!initializer.foreign : ("), signature.contains(" -> (Selector) -> "),
                   node.name.hasSuffix(".init(selector:)") || node.name.hasSuffix(".__allocating_init(selector:)") { continue }
                return "Compiled exclusion can dispatch a selector through " + node.name
            }
            pending.append(contentsOf: (fileInputs?.runtimeDependencies(of: node, in: graph) ?? node.dependencies).sorted())
        }
        if hasChangedCaller, fileInputs?.hasUnlocatedDefault == true {
            return "A changed runner source can supply a file path to an unlocated caller default."
        }
        if hasChangedCaller && hasFileConsumer {
            return "Compiled exclusion can expose a changed source path in " + test
        }
        return nil
    }

    static func blocker(module: String, current: XcodeTestGraph, base: [String: SwiftSourceSnapshot],
                        evidence: HeadOnlyRuntimeSourceEvidence, names: Set<String>, excluded: Set<String>,
                        reviewedMember: (file: String, declaration: String)? = nil,
                        retainedByRuntime: inout [String: String], reviewedRuntimeTests: Set<String> = [],
                        reviewedWitnesses: [HelperOwnershipRuntimeWitnessReview] = [],
                        reviewedFiles: [HelperOwnershipRuntimeFileReview] = []) -> String? {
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
        var selectorNames = names
        for key in keys.sorted() {
            for source in [base[key], current.sources[key]].compactMap({ $0 }) {
                guard let identifiers = source.identifierNames, identifiers.contains("objc"), !identifiers.isDisjoint(with: names) else { continue }
                guard let aliases = source.ownershipExplicitSelectors else { return "Missing Objective-C selector bindings in " + key }
                for name in names { selectorNames.formUnion(aliases[name] ?? []) }
            }
        }
        var requiredPredicateBindings = Set<String>()
        var shadowedPredicateBindings = Set<String>()
        var predicateModules = Set<String>()
        var predicateSites: [String: Set<String>] = [:]
        var expectationOwners: [String: Set<SourceRegion>] = [:]
        var requiredSDKMembers = Set<String>()
        var elementAttributeKeys = Set<String>()
        var workItemModules = Set<String>()
        // The shared dependency graph also contains application-process witnesses.
        // Only a source compiled into this runner can supply its caller's path.
        let runnerPaths = Set(keys.map { String($0.dropFirst(owner($0).count + 1)) })
        // This authenticates imported identities and conformances only. The
        // closed witness contracts and both revisions' local shadow/extension
        // inventories remain mandatory, including under a runtime review.
        let reviewedWitnessImports = !excluded.isEmpty && excluded.isSubset(of: reviewedRuntimeTests)
        var fileInputs = XCTestSourceFileAccess.RunnerInputs(changedPaths: evidence.changedPaths.intersection(runnerPaths),
            repositoryModules: Set(keys.map(owner)), formattingExtensions: XCTestSourceFileAccess.RunnerInputs.formattingExtensionTypes(
                in: [base, current.sources], runnerKeys: keys, reviewedWitnessImports: reviewedWitnessImports),
            sourceRevisions: [base.filter { keys.contains($0.key) }, current.sources.filter { keys.contains($0.key) }],
            reviewedWitnessImports: reviewedWitnessImports, runtimeModules: closure,
            reviewedWitnesses: reviewedWitnesses, reviewedFiles: reviewedFiles)
        // The base has no compiler index. Reuse an overload binding only when
        // the audited member is the sole change to the runner's source declarations.
        lazy var reuseFileBindings: Bool = {
            guard let member = reviewedMember, !names.contains("append"),
                  let old = base[member.file], let new = current.sources[member.file],
                  let id = new.sourceIdentity(storedAs: member.file),
                  fileInputs.changedPaths.isSubset(of: [id.path]) else { return false }
            let before = old.units.filter { $0.ownershipDeclaration != member.declaration }
            let after = new.units.filter { $0.ownershipDeclaration != member.declaration }
            return before.elementsEqual(after) { a, b in
                a.key == b.key && a.conditionalBranch == b.conditionalBranch &&
                    (a.syntaxFingerprint ?? a.fingerprint) == (b.syntaxFingerprint ?? b.fingerprint)
            }
        }()
        for key in keys.sorted() {
            let path = String(key.dropFirst(owner(key).count + 1))
            if evidence.unverifiedArchiveSources.contains(path) { return "Historical archive source requires a base graph: " + path }
            guard evidence.regularSourcePaths.contains(path), let blob = evidence.sourceBlobIDs[path],
                  current.sources[key]?.sourceBlobIDs?.contains(blob) == true,
                  base[key] != nil || evidence.addedOnlySourcePaths.contains(path) else {
                return "Missing Git-authenticated runner source for " + key
            }
            for revision in [base, current.sources] {
                guard let snapshot = revision[key] else { continue }
                guard snapshot.diagnostics.isEmpty, let identifiers = snapshot.identifierNames,
                      let references = snapshot.helperReferences else {
                    return "Missing XCTest selector evidence in " + key
                }
                if !excluded.isEmpty, let reason = XCTestSourceFileAccess.RunnerInputs.valueLifetimeBlocker(in: snapshot, path: key,
                        reviewedActorImports: excluded.isSubset(of: reviewedRuntimeTests),
                        reviewedSDKCleanup: excluded.isSubset(of: reviewedRuntimeTests),
                        reviewedRuntimeQueries: excluded.isSubset(of: reviewedRuntimeTests)) {
                    return reason
                }
                if identifiers.contains("defaultTestSuite") || identifiers.contains("XCTestSuite") ||
                    (identifiers.contains("run") && snapshot.ownershipMayRunTests != false) {
                    return "Possible nested XCTest execution in " + key
                }
                if mayInvokeSelector(identifiers, references: references) ||
                    (identifiers.contains("perform") && (snapshot.ownershipPerformUse ?? .unknown) == .unknown) ||
                    (identifiers.contains("method") && snapshot.ownershipMayLookupMethod != false) ||
                    (!identifiers.isDisjoint(with: dispatchReferenceLabels) && snapshot.ownershipReferencesDispatchMethod != false) {
                    return "Possible runtime XCTest selector invocation in " + key
                }
                if snapshot.ownershipPerformUse == .workItem { workItemModules.insert(owner(key)) }
                let possibleShadows = identifiers.intersection(XCTestPredicateDispatch.bindingNames)
                shadowedPredicateBindings.formUnion(snapshot.ownershipPredicateShadows ?? possibleShadows)
                // Earlier snapshots recorded only NSPredicate, XCUIElement and map.
                if (snapshot.parserVersion ?? 0) < 61 {
                    let newNames = possibleShadows.subtracting(["map", "XCUIElement", "NSPredicate"])
                    shadowedPredicateBindings.formUnion(snapshot.ownershipDeclaredNames?.intersection(newNames) ?? newNames)
                }
                if (snapshot.parserVersion ?? 0) < 79 {
                    let upcasts = possibleShadows.intersection(["NSObject", "Any", "AnyObject"])
                    shadowedPredicateBindings.formUnion(snapshot.ownershipDeclaredNames?.intersection(upcasts) ?? upcasts)
                }
                if !identifiers.isDisjoint(with: XCTestPredicateDispatch.identifiers) {
                    guard snapshot.predicateRecordInputs != nil, let proof = snapshot.ownershipPredicateAudit,
                          (proof.unverifiedPredicateSubjectOffsets != nil && proof.elementAttributeKeys != nil) ||
                              identifiers.isDisjoint(with: ["predicate", "evaluatedWith", "evaluate"]),
                          safePredicateKeys(proof.keys, names: selectorNames),
                          proof.requiredMethods.allSatisfy({ XCTestPredicateDispatch.verifies($0, module: owner(key), in: revision, runnerKeys: keys) }),
                          proof.namedFormats.allSatisfy({ call in
                              if safePredicateKeys(call.keys, names: selectorNames) { return true }
                              guard call.isOrdinaryFunction(module: owner(key), in: revision, runnerKeys: keys) else { return false }
                              predicateModules.insert(owner(key))
                              return true
                          }) else {
                        return "Unresolved or matching predicate selector in " + key
                    }
                    for name in proof.requiredApplicationFactories {
                        let declarations = keys.filter {
                            guard let source = revision[$0] else { return false }
                            return source.identifierNames?.contains(name) != false && source.ownershipDeclaredNames?.contains(name) != false
                        }
                        guard declarations.contains(where: { owner($0) == owner(key) }),
                              declarations.allSatisfy({ revision[$0]?.ownershipPredicateAudit?.applicationFactories.contains(name) == true }) else {
                            return "Unverified predicate argument factory " + name
                        }
                    }
                    requiredSDKMembers.formUnion(proof.requiredSDKMembers)
                    elementAttributeKeys.formUnion(proof.elementAttributeKeys ?? [])
                    if !proof.requiredBindings.isEmpty || !proof.requiredMethods.isEmpty {
                        requiredPredicateBindings.formUnion(proof.requiredBindings)
                        predicateModules.insert(owner(key))
                    }
                }
                if needsSelectorLiterals(identifiers) {
                    guard let literals = snapshot.ownershipSelectorLiterals,
                          !literals.contains(where: { selector in
                              let base = String(selector.prefix { $0 != ":" })
                              return base.hasPrefix("test") || selectorNames.contains(base)
                          }) else { return "Unresolved or matching Objective-C selector in " + key }
                }
            }
            if !excluded.isEmpty, let head = current.sources[key] {
                let reuse = (head.indexedArrayAppendSites?.isEmpty == false || head.indexedFileInitializers?.isEmpty == false) && reuseFileBindings
                if let reason = fileInputs.record(base: base[key], head: head, path: path, reuseFileBindings: reuse, graph: current.dependencies, module: owner(key)) { return reason }
            }
            if !excluded.isEmpty, let head = current.sources[key], head.receiverPhysicalLocations == true,
               let sites = head.ownershipPredicateAudit?.foundationEvaluationSites {
                predicateSites[owner(key), default: []].formUnion(sites)
                if head.ownershipPredicateAudit?.requiredSDKMembers.contains("init") == true {
                    let calls = (head.helperReferences ?? [:]).filter { signature, _ in
                        signature.hasSuffix("(predicate:object:)") || signature.hasPrefix("expectation(for:evaluatedWith:")
                    }
                    let callerLines = Set(calls.values.flatMap(\.callers))
                    // The general reference inventory stores an exact use line
                    // when a nested expression lacks a standalone caller entry.
                    let useLines = Set(calls.values.flatMap(\.unsupportedLines))
                    expectationOwners[owner(key), default: []].formUnion(head.units.filter { unit in
                        unit.kind == "function" && (callerLines.contains(unit.region.startLine) ||
                            useLines.contains { unit.region.startLine <= $0 && $0 <= unit.region.endLine })
                    }.map(\.region))
                }
            }
        }
        guard [base, current.sources].allSatisfy({
            XCTestPredicateDispatch.verifiedRecordInputs(in: $0, keys: keys, implicitImports: current.dependencies?.compilerImplicitImports)
        }) else {
            return "Unverified initializer for a stored predicate in the XCTest runner."
        }
        let revisions = [base, current.sources].map { revision in keys.compactMap { revision[$0] } }
        guard let accessors = verifiedElementAccessors(for: elementAttributeKeys, in: revisions) else {
            return "Unverified KVC getter on an XCTest element."
        }
        requiredSDKMembers.formUnion(accessors)
        if !workItemModules.isEmpty {
            let names: Set<String> = ["Dispatch", "DispatchWorkItem"]
            let imports = SDKTestHelperSyntax.trustedCallerModules.union(["Dispatch"])
            guard workItemModules.allSatisfy({ current.dependencies?.compilerImplicitImports?[$0]?.isSubset(of: imports) == true }),
                  revisions.joined().allSatisfy({ file in
                      file.helperImportsLocal == true && (file.ownershipDeclaredNames ?? file.identifierNames)?.isDisjoint(with: names) == true
                  }), SDKTestHelperIsolation.memberBindingsUnshadowed(revisions: revisions, members: ["perform"], sdkOwners: ["DispatchWorkItem"])
            else { return "Unverified DispatchWorkItem binding in the XCTest runner." }
        }
        if !requiredSDKMembers.isEmpty {
            guard SDKTestHelperIsolation.memberBindingsUnshadowed(revisions: revisions, members: requiredSDKMembers,
                sdkOwners: ["XCUIApplication", "XCUIElement", "XCUIElementQuery", "XCUIElementAttributes", "DateFormatter", "NSPredicate", "NSObject"]) else {
                return "Unverified SDK getter for a predicate argument."
            }
        }
        guard requiredPredicateBindings.isDisjoint(with: shadowedPredicateBindings),
              predicateModules.allSatisfy({ current.dependencies?.compilerImplicitImports?[$0]?.isSubset(of: SDKTestHelperSyntax.trustedCallerModules) == true })
        else { return "Unverified predicate bindings in the XCTest runner." }
        guard !excluded.isEmpty else { return nil }
        if let reason = XCTestCallbackIsolation.blocker(revisions: [base, current.sources].map { revision in
            keys.compactMap { revision[$0] }
        }) { return reason }
        guard let graph = current.dependencies else { return "Missing compiled XCTest selector evidence." }
        let codingSites = XCTestFoundationCallbacks.verifiedSites(base: base, head: current.sources, keys: keys,
            imports: graph.compilerImplicitImports)
        let noncopyingArrayModules = XCTestFoundationCallbacks.noncopyingArrayModules(base: base, head: current.sources,
            keys: keys, imports: graph.compilerImplicitImports, reviewedImports: reviewedWitnessImports)
        let effects = XCTestRuntimeEffects(graph: graph, inputs: fileInputs, revisions: [base, current.sources], keys: keys,
            predicateSites: predicateSites, codingSites: codingSites, expectationOwners: expectationOwners,
            noncopyingArrayModules: noncopyingArrayModules)
        for test in excluded.sorted() {
            retainedByRuntime[test] = compilerBlocker(for: test, graph: graph, predicateSites: predicateSites, codingSites: codingSites,
                noncopyingArrayModules: noncopyingArrayModules, expectationOwners: expectationOwners, fileInputs: fileInputs,
                reviewedApplicationEffects: reviewedRuntimeTests.contains(test)) ??
                (reviewedRuntimeTests.contains(test) ? nil : effects.blocker(for: test))
        }
        return nil
    }
}
