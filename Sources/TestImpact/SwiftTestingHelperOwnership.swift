// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import SwiftSyntax

extension SwiftTestingReview {
    /// A body-only review may use the captured caller graph only when every
    /// reference, declaration, import and lifecycle input survives unchanged.
    /// The initial helper contract covers synchronous numeric comparisons.
    func helper(_ rule: HelperOwnershipRule) -> HelperOwnershipDecision {
        let code = "head_only_runtime_uncertainty"
        do {
            guard let head = current.mappings, let base = source.mappings,
                  let old = base.helperOwnershipRules?.first(where: rule.sameDeclaration),
                  let new = head.helperOwnershipRules?.first(where: rule.sameDeclaration),
                  old.swiftTestingRuntime == true, new.swiftTestingRuntime == true,
                  try base.expanded(old) == head.expanded(new) else {
                throw ImpactError("Missing or changed Swift Testing helper ownership at base or head")
            }
            let policy = try head.expanded(new)
            let files = try verifiedFiles()
            let (owner, module) = try target(rule.target)
            let unit = changed[0]
            guard owner.isUITest, rule.hasUniqueUISource(in: current.targets),
                  unit.ownershipDeclaration == policy.rule.declaration, unit.swiftTestingRole == nil,
                  unit.headOnlyBodySupported == true, unit.region.path == rule.source,
                  current.modulesWithPhysicalSourceLocations.contains(module),
                  let name = unit.helperCallableName, !SDKTestHelperSyntax.lifecycle.contains(name),
                  !["callAsFunction", "dynamicallyCall", "provideScope"].contains(name) else {
                throw ImpactError("Expected a surviving synchronous UI support method with physical compiler locations")
            }
            for snapshots in [source.base, current.sources] {
                let types = OwnershipTypeIndex(snapshots.filter { $0.key.hasPrefix(module + ":") }.map(\.value), module: module)
                let result = types.declarations(named: policy.rule.declaration)
                let baseTypes = types.sources.flatMap(\.units).filter { $0.kind == "type" && $0.scope == unit.scope }
                guard baseTypes.count == 1, let support = baseTypes.first, support.helperInheritedTypes == [],
                      let conformances = types.conformingTypes(), !conformances.contains(module + "." + unit.scope) else {
                    throw ImpactError("Unverified hierarchy or protocol dispatch for " + unit.scope)
                }
                guard result.failure == nil, result.matches.count == 1, result.matches.first?.key == unit.key else {
                    throw ImpactError(result.failure ?? "Missing or ambiguous reviewed member " + policy.rule.declaration)
                }
            }
            try files.verifyComparisonEdit(unit)
            let inventory = Set(current.tests)
            let direct = try policy.rule.validatedCallers(in: inventory, graph: graph)
            guard policy.rule.callers.allSatisfy(inventory.contains),
                  direct.allSatisfy({ graph.swiftTestingEntryRoots?[$0]?.isEmpty == false }) else {
                throw ImpactError("Expected exact Swift Testing callers")
            }
            let paths = index.paths(to: affected)
            let consumers = inventory.filter { paths.path(from: graph.tests[$0] ?? []) != nil }
            if let missing = consumers.subtracting(direct).min() { throw ImpactError("Unlisted compiled caller " + missing) }
            if let missing = direct.subtracting(consumers).min() { throw ImpactError("Missing compiled caller " + missing) }
            guard affected.contains(where: { graph.functions[$0]?.name.hasPrefix(policy.rule.declaration + "(") == true }) else {
                throw ImpactError("Missing compiled helper " + policy.rule.declaration)
            }
            // A test factory also references its deferred entry. Only its
            // eager operands, providers and witnesses run outside that entry.
            var lifecycle = Set(graph.swiftTestingSuiteWitnesses?.values.flatMap { $0 } ?? [])
            for node in graph.functions.values {
                if SwiftTestingDiscoveryRoots.isDiscoveryRoot(node.id) { lifecycle.insert(node.id) }
                guard node.module == module, node.compilerReferences?.contains(where: SwiftTestingFactoryProof.isFactory) == true else { continue }
                guard let eager = node.swiftTestingDiscoveryReferences else { throw ImpactError("Incomplete discovery inputs for " + node.id) }
                lifecycle.formUnion(eager)
                lifecycle.formUnion(node.swiftTestingRuntimeArguments?.providers ?? [])
                lifecycle.formUnion(node.swiftTestingRuntimeWitnesses?.keys.map { $0 } ?? [])
            }
            if let use = paths.path(from: lifecycle)?.first { throw ImpactError("Discovery or lifecycle use through " + use) }
            try auditUses(of: name, in: owner, module: module, files: files, paths: paths, callers: direct)

            var retained: [String: [String]] = [:]
            for (key, state) in policy.states.sorted(by: { $0.key < $1.key }) {
                try state.validateInventory(inventory)
                for (path, blob) in state.resetSources.sorted(by: { $0.key < $1.key }) {
                    _ = try files.pinned(path, blob: blob)
                }
                for test in policy.rule.excluding where !state.neverReads.contains(test) && !state.resetBeforeRead.contains(test) {
                    retained[test, default: []].append(key)
                }
            }
            // A threshold can also guard a write in a caller. Include the
            // entry bodies, without treating shared discovery as a caller.
            let roots = direct.reduce(into: affected) { $0.formUnion(graph.swiftTestingEntryRoots?[$1] ?? []) }
            let candidates = Set(policy.rule.excluding).subtracting(retained.keys)
            var conflicts = try Self.sharedStateConflicts(from: roots, excluding: candidates, graph: graph, index: index)
            let runtimeConflicts = try sourceInputConflicts(excluding: candidates, module: module, files: files)
            conflicts.merge(runtimeConflicts) { state, _ in state }
            let verified = candidates.subtracting(conflicts.keys)
            let failure = verified.isEmpty ? conflicts.min(by: { $0.key < $1.key })?.value : nil
            return .init(rule: rule, fallbackCode: code, status: failure == nil ? "applied" : "unproven",
                         reason: failure ?? rule.rationale,
                         reviewedExclusions: policy.rule.excluding, retainedByFixtureState: retained.isEmpty ? nil : retained,
                         retainedByRuntime: conflicts.isEmpty ? nil : conflicts, excludedFromFallback: verified.sorted())
        } catch {
            return .init(rule: rule, fallbackCode: code, status: "unproven", reason: String(describing: error), excludedFromFallback: [])
        }
    }

    /// The scope policy bounds application state. Source readers, implicit
    /// destruction and runtime dispatch also need independent evidence.
    private func sourceInputConflicts(excluding candidates: Set<String>, module: String,
                                      files: TestingReviewFiles) throws -> [String: String] {
        guard !candidates.isEmpty else { return [:] }
        let closure = current.runtimeInventory?.importedModules(from: [module])
        func owner(_ key: String) -> String { String(key.prefix { $0 != ":" }) }
        let keys = Set(current.sources.keys).union(source.base.keys).filter { closure?.contains(owner($0)) ?? true }
        let modules = closure ?? Set(current.modules.values).union(keys.map(owner))
        guard modules.allSatisfy({ !current.hasUninspectedSwiftInputs(in: $0) && current.unresolvedProductRoles?[$0] == nil }) else {
            throw ImpactError("Uninspected runner inputs require complete runtime effect evidence")
        }
        for target in current.targets where current.modules[target.name].map(modules.contains) == true {
            guard let module = current.modules[target.name], target.sourceFiles.allSatisfy({ path in
                path.hasSuffix(".swift") && current.sources[module + ":" + path] != nil
            }) else { throw ImpactError("Incomplete runner source inventory for " + target.name) }
        }
        let revisions = [source.base, current.sources].map { $0.filter { keys.contains($0.key) } }
        var inputs = XCTestSourceFileAccess.RunnerInputs(changedPaths: files.evidence.changedPaths,
            repositoryModules: Set(keys.map(owner)),
            formattingExtensions: XCTestSourceFileAccess.RunnerInputs.formattingExtensionTypes(in: revisions, runnerKeys: keys,
                                                                                          reviewedWitnessImports: true),
            sourceRevisions: revisions, reviewedWitnessImports: true, runtimeModules: closure)
        var lifetimeFailure: String?
        for key in keys.sorted() {
            let path = String(key.dropFirst(owner(key).count + 1))
            guard let head = current.sources[key], files.evidence.regularSourcePaths.contains(path),
                  !files.evidence.unverifiedArchiveSources.contains(path), let blob = files.evidence.sourceBlobIDs[path],
                  head.sourceBlobIDs?.contains(blob) == true,
                  source.base[key] != nil || files.evidence.addedOnlySourcePaths.contains(path) else {
                throw ImpactError("Missing runner source input evidence for " + key)
            }
            for (position, revision) in revisions.enumerated() {
                guard let snapshot = revision[key] else { continue }
                let reason = XCTestSourceFileAccess.RunnerInputs.supportsTestingImports(in: snapshot)
                    ? XCTestSourceFileAccess.RunnerInputs.valueLifetimeBlocker(in: snapshot, path: key, reviewedTestingImports: true)
                    : "Unverified runner imports for value and witness effects in " + key
                if lifetimeFailure == nil {
                    lifetimeFailure = try reason ?? Self.inlineEffectsBlocker(in: files.tree(path, historical: position == 0), path: key)
                }
            }
            if let reason = inputs.record(base: source.base[key], head: head, path: path, graph: graph, module: owner(key)) {
                throw ImpactError(reason)
            }
        }
        lifetimeFailure = lifetimeFailure ?? XCTestCallbackIsolation.blocker(revisions: revisions.map { Array($0.values) })
        let effects = XCTestRuntimeEffects(graph: graph, inputs: inputs, revisions: revisions, keys: Set(keys),
            predicateSites: [:], codingSites: [:], expectationOwners: [:], noncopyingArrayModules: [])
        var conflicts: [String: String] = [:]
        for test in candidates.sorted() {
            // Runner imports do not cover the app's source or runtime inputs.
            // A reviewed UI state boundary cannot close an app launch here.
            if let reason = XCTestSelectorDispatch.compilerBlocker(for: test, graph: graph, fileInputs: inputs,
                                                                   perEntry: true) ?? lifetimeFailure {
                conflicts[test] = reason
                continue
            }
            // A list of known callback hazards cannot establish SDK purity.
            // Reuse the closed literal-entry proof for Testing's assertion
            // machinery; every other entry needs positive runtime contracts.
            if graph.swiftTestingEntryRoots?[test] != nil,
               let (body, _, entry) = try? consumerBody(test, module: module, files: files),
               SwiftTestingScopeSyntax.independent(body),
               (try? SwiftTestingConsumerProof.verify(entry, test: test, graph: graph)) != nil {
                continue
            }
            conflicts[test] = effects.blocker(for: test, perEntry: true)
        }
        return conflicts
    }

    static func inlineEffectsBlocker(in tree: SourceFileSyntax, path: String) -> String? {
        tree.tokens(viewMode: .sourceAccurate).contains(where: {
            $0.tokenKind == .atSign && $0.parent?.as(AttributeSyntax.self)?.canInlineBody == true
        })
            ? "Inlined runner effects require base compiler evidence in " + path : nil
    }

    /// SDK storage is accessed through methods, without any Swift global or
    /// field instruction. Core Foundation preferences share domains with
    /// UserDefaults. Different accessors, keys or boards may alias.
    private static func sharedStorage(_ node: FunctionNode) -> Set<String>? {
        guard var storage = node.stateAccesses, let references = node.compilerReferences,
              let calls = node.dynamicCallSignatures, !node.uncertainties.contains("Raw pointer operation") else {
            return nil
        }
        if node.dynamicDeclarations.contains(where: { $0.hasPrefix("UserDefaults.") || $0.hasPrefix("NSUserDefaults.") }) ||
            calls.contains(where: { $0.contains("(UserDefaults") || $0.contains("(NSUserDefaults") }) ||
            references.contains(where: {
                $0.hasPrefix("$sSo14NSUserDefaultsC") || $0.hasPrefix("CFPreferences") ||
                    ($0.hasPrefix("$sSo") && $0.dropFirst(4).drop(while: { $0.isNumber }).hasPrefix("CFPreferences"))
            }) {
            storage.insert("UserDefaults")
        }
        if node.dynamicDeclarations.contains(where: { $0.hasPrefix("UIPasteboard.") }) ||
            calls.contains(where: { $0.contains("(UIPasteboard") }) ||
            references.contains(where: { $0.hasPrefix("$sSo12UIPasteboardC") }) {
            storage.insert("UIPasteboard")
        }
        return storage
    }

    private static let helperSDK = SwiftTestingScopeBindings.uiAssertions.union(ExternalHelperEffects.geometryEffects).union([
        "$sSo15XCUIApplicationCABycfC", "$sSo14CGRectGetWidthy12CoreGraphics7CGFloatVSo0A0VFTo",
        "$sSS10FoundationE19_bridgeToObjectiveCSo8NSStringCyF",
    ])
    private static let helperCalls: Set<String> = [
        "objc_method XCUIApplication.init!initializer.foreign : (XCUIApplication.Type) -> () -> XCUIApplication",
        "objc_method UserDefaults.standard!getter.foreign : (UserDefaults.Type) -> () -> UserDefaults",
        "objc_method UserDefaults.set!foreign : (UserDefaults) -> (Bool, String) -> ()",
        "objc_method UIPasteboard.general!getter.foreign : (UIPasteboard.Type) -> () -> UIPasteboard",
        "objc_method UIPasteboard.string!setter.foreign : (UIPasteboard) -> (String?) -> ()",
    ]

    /// An empty Swift storage set says nothing about external effects. Check
    /// the full outgoing call graph before trusting a disjoint reader set.
    private static func helperStorage(_ node: FunctionNode) throws -> Set<String> {
        guard let storage = sharedStorage(node), let calls = node.dynamicCallSignatures,
              node.compilerReferences == node.dependencies, node.receiverIndirectErrorEffects == [],
              node.resolvedDynamicDeclarations.isEmpty else {
            throw ImpactError("Missing helper or caller state evidence at " + node.id)
        }
        var declarations = Set<String>(), modeled = Set<String>()
        for call in calls.sorted() {
            guard helperCalls.contains(call) || ExternalHelperEffects.isElementOperation(call) else {
                throw ImpactError("Unverified helper effect " + call + " in " + node.name)
            }
            let method = call.components(separatedBy: " : ")[0]
            declarations.insert(String(method.dropFirst("objc_method ".count).prefix { $0 != "!" }))
            modeled.insert("Dynamic dispatch: " + method)
        }
        if node.stateAccesses?.isEmpty == false {
            modeled.formUnion(["Global state access", "Shared state access"])
        }
        guard node.dynamicDeclarations == declarations, node.uncertainties.isSubset(of: modeled) else {
            throw ImpactError("Unverified helper dispatch or state in " + node.name)
        }
        return storage
    }

    /// Follow wrappers and captured closures on both sides of the comparison.
    static func sharedStateConflicts(from roots: Set<String>, excluding candidates: Set<String>,
                                     graph: DependencyGraph, index: DependencyIndex) throws -> [String: String] {
        guard !candidates.isEmpty else { return [:] }
        guard !roots.isEmpty, roots.allSatisfy({ graph.functions[$0] != nil }) else {
            throw ImpactError("Missing compiled helper or caller root")
        }
        var pending = roots.sorted(), seen = Set<String>(), storage = Set<String>()
        while let id = pending.popLast() {
            guard seen.insert(id).inserted else { continue }
            guard let node = graph.functions[id] else {
                guard helperSDK.contains(id) else { throw ImpactError("Unverified external helper effect " + id) }
                continue
            }
            storage.formUnion(try helperStorage(node))
            pending.append(contentsOf: node.dependencies.sorted())
        }
        guard !storage.isEmpty else { return [:] }
        var blockers: [String: String] = [:]
        for node in graph.functions.values where !SwiftTestingDiscoveryRoots.isDiscoveryRoot(node.id) {
            guard let accesses = sharedStorage(node) else {
                blockers[node.id] = "Missing state evidence at " + node.id
                continue
            }
            if let shared = accesses.intersection(storage).min() {
                blockers[node.id] = "Compiled access to shared helper state " + shared
            }
        }
        let paths = index.paths(to: Set(blockers.keys))
        var conflicts: [String: String] = [:]
        for test in candidates {
            if let hit = paths.path(from: graph.tests[test] ?? [])?.last, let reason = blockers[hit] {
                conflicts[test] = reason + " in " + test
            }
        }
        return conflicts
    }

    private func auditUses(of name: String, in target: XcodeTarget, module: String, files: TestingReviewFiles,
                           paths: DependencyIndex.Paths, callers: Set<String>) throws {
        var pending = [name], visited = Set<String>(), found = Set<String>()
        var parsed: [String: SourceFileSyntax] = [:]
        let sources = current.sources.filter { $0.key.hasPrefix(module + ":") }.sorted { $0.key < $1.key }
        while let member = pending.popLast() {
            guard visited.insert(member).inserted else { continue }
            var references = 0
            for (key, file) in sources {
                guard let names = file.identifierNames else { throw ImpactError("Missing identifier inventory in " + key) }
                guard names.contains(member) else { continue }
                let path = String(key.dropFirst(module.count + 1))
                guard target.sourceFiles.contains(path) else { throw ImpactError("Unowned source " + path) }
                let tree = try parsed[path] ?? files.tree(path)
                parsed[path] = tree
                let locations = SourceLocationConverter(fileName: path, tree: tree)
                for token in tree.tokens(viewMode: .sourceAccurate) where token.identifier?.name == member {
                    if let declaration = token.parent?.as(FunctionDeclSyntax.self), declaration.name.id == token.id {
                        guard Self.directMember(declaration), !declaration.modifiers.contains(where: { ["dynamic", "override", "open", "public", "package"].contains($0.name.text) }),
                              declaration.attributes.allSatisfy({ $0.as(AttributeSyntax.self)?.attributeName.trimmedDescription == "MainActor" }) else {
                            throw ImpactError("Dynamic or attributed helper " + member)
                        }
                        continue
                    }
                    let line = locations.location(for: token.positionAfterSkippingLeadingTrivia).line
                    let location = path + ":" + String(line)
                    guard let caller = Self.immediateCaller(token) else { throw ImpactError("Escaped, dynamic or deferred reference at " + location) }
                    let units = file.units.filter { $0.kind == "function" && $0.region.startLine <= line && $0.region.endLine >= line }
                    guard units.count == 1, let unit = units.first, unit.conditionalBranch == nil,
                          let enclosing = unit.helperCallableName, enclosing == caller.name.identifier?.name,
                          !SDKTestHelperSyntax.lifecycle.contains(enclosing),
                          !["provideScope", "scopeProvider", "prepare", "callAsFunction", "dynamicallyCall"].contains(enclosing),
                          let declaration = unit.ownershipDeclaration else { throw ImpactError("Unverified caller at " + location) }
                    let symbols = (index.byFile[path] ?? []).filter { id in
                        guard let node = graph.functions[id], node.module == module,
                              node.name.hasPrefix(declaration + "(") else { return false }
                        return unit.containsCompilerLocation(of: node, physicalModules: [module])
                    }
                    guard symbols.count == 1, paths.path(from: symbols) != nil else {
                        throw ImpactError("No bound compiler path through " + declaration + " at " + location)
                    }
                    references += 1
                    if unit.swiftTestingRole == "test" {
                        let entries = callers.filter { !(graph.swiftTestingEntryRoots?[$0] ?? []).isDisjoint(with: symbols) }
                        guard !entries.isEmpty else { throw ImpactError("Unlisted test caller " + declaration) }
                        found.formUnion(entries)
                    } else { pending.append(enclosing) }
                }
            }
            guard references > 0 else { throw ImpactError("Missing direct calls to " + member) }
        }
        if let missing = callers.subtracting(found).min() { throw ImpactError("Missing source path for " + missing) }
    }

    static func directMember(_ declaration: FunctionDeclSyntax) -> Bool {
        guard let owner = declaration.parent?.parent?.parent?.parent else { return false }
        // Reject implicit protocol requirements, Objective-C exposure and
        // member-generating attributes, even when a direct call also exists.
        let attributes: AttributeListSyntax
        if let type = owner.as(ClassDeclSyntax.self) {
            attributes = type.attributes
        } else if let ext = owner.as(ExtensionDeclSyntax.self) {
            attributes = ext.attributes
        } else { return false }
        return attributes.allSatisfy { $0.as(AttributeSyntax.self)?.attributeName.trimmedDescription == "MainActor" }
    }

    static func immediateCaller(_ token: TokenSyntax) -> FunctionDeclSyntax? {
        guard let ref = token.parent?.as(DeclReferenceExprSyntax.self), ref.argumentNames == nil else { return nil }
        let callee = ref.parent?.as(MemberAccessExprSyntax.self).map(Syntax.init) ?? Syntax(ref)
        guard let call = callee.parent?.as(FunctionCallExprSyntax.self), call.calledExpression.id == callee.id else { return nil }
        var parent = call.parent
        while let node = parent {
            if let function = node.as(FunctionDeclSyntax.self) {
                return function.parent?.is(MemberBlockItemSyntax.self) == true ? function : nil
            }
            if node.is(ClosureExprSyntax.self) || node.is(DeferStmtSyntax.self) || node.is(FunctionCallExprSyntax.self) || node.is(AttributeSyntax.self) ||
                node.is(AccessorDeclSyntax.self) || node.is(InitializerDeclSyntax.self) || node.is(FunctionParameterSyntax.self) { return nil }
            if let macro = node.as(MacroExpansionExprSyntax.self), !["expect", "require"].contains(macro.macroName.text) { return nil }
            parent = node.parent
        }
        return nil
    }
}

/// A changed constant can erase a branch even under -Onone. Only unconditional
/// source operations can borrow their effect inventory from the head graph.
/// Compiler binding and transitive state checks still apply to every operation.
enum SwiftTestingHelperSyntax {
    static func unconditionalEffects(_ body: CodeBlockSyntax) -> Bool {
        func literal(_ value: ExprSyntax) -> Bool {
            if let string = value.as(StringLiteralExprSyntax.self) {
                return string.segments.allSatisfy { $0.is(StringSegmentSyntax.self) }
            }
            return value.is(IntegerLiteralExprSyntax.self) || value.is(FloatLiteralExprSyntax.self) ||
                value.is(BooleanLiteralExprSyntax.self) || value.is(NilLiteralExprSyntax.self)
        }
        func literalChoice(_ lhs: ExprSyntax, _ rhs: ExprSyntax) -> Bool {
            // Different literal kinds can select different project literal
            // constructors; nil can omit payload construction altogether.
            lhs.kind == rhs.kind && literal(lhs) && literal(rhs)
        }
        func expression(_ value: ExprSyntax) -> Bool {
            if literal(value) { return true }
            if let reference = value.as(DeclReferenceExprSyntax.self) { return reference.argumentNames == nil }
            if let member = value.as(MemberAccessExprSyntax.self) {
                return member.declName.argumentNames == nil && (member.base.map(expression) ?? true)
            }
            if let call = value.as(FunctionCallExprSyntax.self) {
                // This Objective-C operation cannot disappear by inlining an
                // SDK implementation. Arbitrary Swift calls can specialize or
                // inline conditional callbacks without a project attribute.
                return call.calledExpression.trimmedDescription == "UserDefaults.standard.set" &&
                    call.arguments.map({ $0.label?.text }) == [nil, "forKey"] &&
                    call.trailingClosure == nil && call.additionalTrailingClosures.isEmpty &&
                    call.arguments.allSatisfy { expression($0.expression) }
            }
            if let sequence = value.as(SequenceExprSyntax.self) {
                let parts = Array(sequence.elements)
                if let position = parts.firstIndex(where: { $0.is(UnresolvedTernaryExprSyntax.self) }) {
                    // SwiftParser leaves the condition and else arm beside
                    // the unresolved operator until precedence is folded.
                    guard position > 0, position == parts.count - 2,
                          let choice = parts[position].as(UnresolvedTernaryExprSyntax.self) else { return false }
                    return parts[..<position].allSatisfy(expression) &&
                        literalChoice(choice.thenExpression, parts[position + 1])
                }
                return parts.allSatisfy(expression)
            }
            if let operation = value.as(BinaryOperatorExprSyntax.self) {
                return !["&&", "||", "??"].contains(operation.operator.text)
            }
            if value.is(AssignmentExprSyntax.self) { return true }
            if let prefix = value.as(PrefixOperatorExprSyntax.self) { return expression(prefix.expression) }
            if let tuple = value.as(TupleExprSyntax.self) { return tuple.elements.allSatisfy { expression($0.expression) } }
            if let choice = value.as(TernaryExprSyntax.self) {
                // Choosing literal data cannot hide an outgoing call or write.
                // Calls, property reads and interpolations in either arm need
                // historical compiler evidence, even if head folded them away.
                return expression(choice.condition) && literalChoice(choice.thenExpression, choice.elseExpression)
            }
            return false
        }
        return body.statements.enumerated().allSatisfy { offset, statement in
            if let variable = statement.item.as(VariableDeclSyntax.self) {
                return variable.attributes.isEmpty && variable.modifiers.isEmpty && variable.bindings.allSatisfy {
                    $0.pattern.is(IdentifierPatternSyntax.self) && $0.accessorBlock == nil &&
                        $0.initializer.map { expression($0.value) } == true
                }
            }
            if let result = statement.item.as(ReturnStmtSyntax.self) {
                return offset == body.statements.count - 1 && result.expression.map(expression) == true
            }
            return statement.item.as(ExprSyntax.self).map(expression) == true
        }
    }
}

extension TestingReviewFiles {
    func verifyComparisonEdit(_ unit: SourceUnit) throws {
        let path = unit.region.path
        let old = Array(try tree(path, historical: true).tokens(viewMode: .sourceAccurate))
        let head = try tree(path)
        let new = Array(head.tokens(viewMode: .sourceAccurate))
        let edits = zip(old, new).filter { $0.tokenKind != $1.tokenKind }
        guard old.count == new.count, edits.count == 1, let (a, b) = edits.first,
              a.parent?.is(FloatLiteralExprSyntax.self) == true && b.parent?.is(FloatLiteralExprSyntax.self) == true ||
              a.parent?.is(IntegerLiteralExprSyntax.self) == true && b.parent?.is(IntegerLiteralExprSyntax.self) == true,
              let op = b.previousToken(viewMode: .sourceAccurate), ["<", ">", "<=", ">="].contains(op.text),
              let sequence = b.parent?.parent?.as(ExprListSyntax.self), sequence.last?.id == b.parent?.id else {
            throw ImpactError("Expected one numeric comparison threshold change and no other token edits")
        }
        let locations = SourceLocationConverter(fileName: path, tree: head)
        var node = b.parent
        while let ancestor = node {
            if let function = ancestor.as(FunctionDeclSyntax.self), function.name.identifier?.name == unit.helperCallableName,
               function.signature.effectSpecifiers == nil, let body = function.body,
               body.position <= b.position, b.position < body.endPosition, !body.tokens(viewMode: .sourceAccurate).contains(where: { $0.text == "await" }),
               locations.location(for: function.positionAfterSkippingLeadingTrivia).line == unit.region.startLine {
                var prior = a.parent
                while let parent = prior, !parent.is(FunctionDeclSyntax.self) { prior = parent.parent }
                guard SwiftTestingHelperSyntax.unconditionalEffects(body),
                      let oldFunction = prior?.as(FunctionDeclSyntax.self),
                      let oldBody = oldFunction.body, SwiftTestingHelperSyntax.unconditionalEffects(oldBody) else {
                    throw ImpactError("Conditional helper effects require base compiler evidence")
                }
                return
            }
            if ancestor.is(ClosureExprSyntax.self) || ancestor.is(DeferStmtSyntax.self) { break }
            node = ancestor.parent
        }
        throw ImpactError("Comparison is outside the synchronous helper body")
    }
}
