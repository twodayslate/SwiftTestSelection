// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SwiftParser
import SwiftSyntax

/// The consumer attests that these callers and shared-state observers are exhaustive.
public struct HelperOwnershipRule: Codable, Equatable, Sendable {
    public struct SharedState: Codable, Equatable, Sendable {
        public var name: String
        public var observers: [String]

        public var observerGroups: [String]?

        public init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            name = try fields.decode(String.self, forKey: .name)
            observerGroups = fields.contains(.observerGroups) ? try fields.decode([String].self, forKey: .observerGroups) : nil
            observers = observerGroups != nil && !fields.contains(.observers) ? [] : try fields.decode([String].self, forKey: .observers)
        }

        public init(name: String, observers: [String], observerGroups: [String]? = nil) {
            self.name = name
            self.observers = observers
            self.observerGroups = observerGroups
        }
    }

    public var target: String
    public var source: String
    public var declaration: String
    public var callers: [String]
    public var sharedState: [SharedState]
    public var excluding: [String]
    public var excludingGroups: [String]?
    public var writesFixtureState: [String]?
    public var rationale: String
    public var swiftTestingRuntime: Bool? = nil
    public var runtimeReview: HelperOwnershipRuntimeReview?

    public init(target: String, source: String, declaration: String, callers: [String],
                sharedState: [SharedState], excluding: [String], rationale: String,
                excludingGroups: [String]? = nil, writesFixtureState: [String]? = nil,
                runtimeReview: HelperOwnershipRuntimeReview? = nil) {
        self.target = target
        self.source = source
        self.declaration = declaration
        self.callers = callers
        self.sharedState = sharedState
        self.excluding = excluding
        self.excludingGroups = excludingGroups
        self.writesFixtureState = writesFixtureState
        self.rationale = rationale
        self.runtimeReview = runtimeReview
    }

    fileprivate enum CodingKeys: String, CodingKey {
        case target, source, declaration, declarations, callers, sharedState, excluding, excludingGroups, writesFixtureState, rationale, runtimeReview, swiftTestingRuntime
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        guard !fields.contains(.declarations) else { throw ImpactError("Expected one ownership declaration") }
        try self.init(fields: fields, declaration: fields.decode(String.self, forKey: .declaration))
    }

    fileprivate init(fields: KeyedDecodingContainer<CodingKeys>, declaration: String) throws {
        try Self.validateDeclaration(declaration)
        self.declaration = declaration
        target = try fields.decode(String.self, forKey: .target)
        source = try fields.decode(String.self, forKey: .source)
        callers = try fields.decode([String].self, forKey: .callers)
        excludingGroups = fields.contains(.excludingGroups) ? try fields.decode([String].self, forKey: .excludingGroups) : nil
        writesFixtureState = fields.contains(.writesFixtureState) ? try fields.decode([String].self, forKey: .writesFixtureState) : nil
        excluding = excludingGroups != nil && !fields.contains(.excluding) ? [] : try fields.decode([String].self, forKey: .excluding)
        sharedState = writesFixtureState != nil && !fields.contains(.sharedState) ? [] : try fields.decode([SharedState].self, forKey: .sharedState)
        rationale = try fields.decode(String.self, forKey: .rationale)
        swiftTestingRuntime = try fields.decodeIfPresent(Bool.self, forKey: .swiftTestingRuntime)
        runtimeReview = try fields.decodeIfPresent(HelperOwnershipRuntimeReview.self, forKey: .runtimeReview)
    }

    public func encode(to encoder: Encoder) throws {
        try encode(to: encoder, declarations: nil)
    }

    fileprivate func encode(to encoder: Encoder, declarations: [String]?) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        if let declarations { try fields.encode(declarations, forKey: .declarations) }
        else { try fields.encode(declaration, forKey: .declaration) }
        try fields.encode(target, forKey: .target)
        try fields.encode(source, forKey: .source)
        try fields.encode(callers, forKey: .callers)
        try fields.encode(sharedState, forKey: .sharedState)
        try fields.encode(excluding, forKey: .excluding)
        try fields.encodeIfPresent(excludingGroups, forKey: .excludingGroups)
        try fields.encodeIfPresent(writesFixtureState, forKey: .writesFixtureState)
        try fields.encode(rationale, forKey: .rationale)
        try fields.encodeIfPresent(swiftTestingRuntime, forKey: .swiftTestingRuntime)
        try fields.encodeIfPresent(runtimeReview, forKey: .runtimeReview)
    }

    var canonicalDeclaration: String { SDKTestHelperSyntax.canonicalName(declaration) }

    var selectors: [String] { callers + sharedState.flatMap(\.observers) }

    fileprivate static func validateDeclaration(_ name: String) throws {
        let parts = name.components(separatedBy: ".")
        // Source snapshots can contain a keyword without its declaration backticks.
        guard parts.count >= 2, parts.allSatisfy({ part in
            part.isValidSwiftIdentifier(for: .memberAccess) || ("`" + part + "`").isValidSwiftIdentifier(for: .memberAccess)
        }) else { throw ImpactError("Expected an exact qualified member name: " + name) }
    }

    func validate() throws {
        try Self.validateDeclaration(declaration)
        let parts = source.components(separatedBy: "/")
        guard !target.isEmpty, !target.contains("/"), source.hasSuffix(".swift"),
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              !callers.isEmpty, !excluding.isEmpty,
              !rationale.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              excluding.allSatisfy({ $0.hasPrefix(target + "/") && $0.components(separatedBy: "/").count == 3 }),
              Set(sharedState.map(\.name)).count == sharedState.count,
              sharedState.allSatisfy({ !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !$0.observers.isEmpty }),
              (selectors + excluding).allSatisfy({ selector in
                  let fields = selector.components(separatedBy: "/")
                  return (2...3).contains(fields.count) && fields.allSatisfy { !$0.isEmpty && !$0.contains("*") && !$0.contains("?") }
              }) else { throw ImpactError("Invalid helper ownership rule for " + declaration) }
    }
}

/// The mapping file can share fields across declarations. Selection and its
/// reports always consume individual rules, each subject to its own proof.
struct HelperOwnershipRuleEntry: Codable, Sendable {
    private let template: HelperOwnershipRule
    let declarations: [String]?

    init(_ rule: HelperOwnershipRule) {
        template = rule
        declarations = nil
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: HelperOwnershipRule.CodingKeys.self)
        guard fields.contains(.declarations) else {
            declarations = nil
            template = try HelperOwnershipRule(from: decoder)
            return
        }
        guard !fields.contains(.declaration) else { throw ImpactError("Supply either declaration or declarations") }
        let names = try fields.decode([String].self, forKey: .declarations)
        guard let first = names.first else { throw ImpactError("declarations requires a nonempty list of exact qualified member names") }
        for name in names.dropFirst() { try HelperOwnershipRule.validateDeclaration(name) }
        template = try HelperOwnershipRule(fields: fields, declaration: first)
        declarations = names
    }

    func encode(to encoder: Encoder) throws {
        try template.encode(to: encoder, declarations: declarations)
    }

    var rules: [HelperOwnershipRule] {
        guard let declarations else { return [template] }
        return declarations.map { name in
            var rule = template
            rule.declaration = name
            return rule
        }
    }
}

public struct HelperOwnershipDecision: Codable, Sendable {
    public var rule: HelperOwnershipRule
    public var fallbackCode: String
    public var status: String
    public var reason: String
    public var reviewedExclusions: [String]? = nil
    public var retainedByFixtureState: [String: [String]]? = nil
    public var retainedByRuntime: [String: String]? = nil
    public var runtimeReviewContext: HelperOwnershipRuntimeContext? = nil
    public var excludedFromFallback: [String]
}

extension SourceUnit {
    var mayBeXCTestEntry: Bool {
        helperCallableName?.hasPrefix("test") == true && hasParameterizedTestName != true
    }

    var ownershipDeclaration: String? {
        guard kind == "function", let helperCallableName else { return nil }
        return SDKTestHelperSyntax.canonicalName(scope + "." + helperCallableName)
    }
}

/// Resolve ownership in one module revision, respecting the file visibility of each alias.
struct OwnershipTypeIndex {
    let sources: [SwiftSourceSnapshot]
    let module: String
    private let hasAliasInventory: Bool
    private let hasBindingInventory: Bool
    private let aliases: Set<String>
    private let types: Set<String>

    init(_ sources: [SwiftSourceSnapshot], module: String) {
        self.sources = sources
        self.module = module
        hasAliasInventory = sources.allSatisfy { $0.typeAliases != nil }
        hasBindingInventory = sources.allSatisfy { $0.ownershipTypeBindings != nil }
        aliases = Set(sources.flatMap { $0.typeAliases ?? [] }.compactMap {
            SDKTestHelperSyntax.canonicalName($0).split(separator: ".").last.map(String.init)
        })
        types = Set(sources.flatMap(\.units).filter { $0.kind == "type" }.map {
            module + "." + SDKTestHelperSyntax.canonicalName($0.scope)
        })
    }

    private func resolveAlias(_ name: String, from file: Int) -> String? {
        var name = name, file = file
        var visited = Set<String>()
        while true {
            var local = name
            if local.hasPrefix(module + ".") {
                guard !aliases.contains(module), !types.contains(module + "." + module) else { return nil }
                local = String(local.dropFirst(module.count + 1))
            }
            let components = local.split(separator: ".").map(String.init)
            guard let root = components.first else { return nil }
            // A private alias is meaningful in its declaring file only.
            // Look up each successive spelling from the file defining it.
            let matches = sources.enumerated().compactMap { index, source -> (Int, SwiftSourceSnapshot.OwnershipTypeBinding)? in
                guard let binding = source.ownershipTypeBindings?[root], index == file || !binding.fileOnly else { return nil }
                return (index, binding)
            }
            guard matches.count == 1, let (owner, binding) = matches.first,
                  visited.insert(String(owner) + ":" + root).inserted else { return nil }
            switch binding.kind {
            case .nominal:
                let qualified = module + "." + local
                guard components.count == 1 || (types.contains(qualified) && components.dropFirst().allSatisfy { !aliases.contains($0) }) else { return nil }
                return qualified
            case .alias(let next): name = ([next] + components.dropFirst()).joined(separator: "."); file = owner
            case .unresolved: return nil
            }
        }
    }

    func isProjectNominal(_ scope: String, in source: SwiftSourceSnapshot) -> Bool {
        guard hasAliasInventory, hasBindingInventory, let name = SwiftSourceSnapshot.nominalTypeName(scope),
              let path = source.units.first?.region.path,
              let file = sources.firstIndex(where: { $0.units.first?.region.path == path }),
              let resolved = resolveAlias(SDKTestHelperSyntax.canonicalName(name), from: file) else { return false }
        return types.contains(resolved)
    }

    private func owner(of scope: String, in file: Int) -> String? {
        guard hasAliasInventory, let type = SwiftSourceSnapshot.nominalTypeName(scope) else { return nil }
        let name = SDKTestHelperSyntax.canonicalName(type)
        // A top-level standard-library type cannot belong to this UI module.
        // An imported or locally declared type named Swift can change that lookup.
        if name.hasPrefix("Swift."), module != "Swift", name.split(separator: ".").count == 2,
           hasBindingInventory, sources[file].units.first?.receiverUnsupportedImports?.isEmpty == true,
           sources.enumerated().allSatisfy({ index, source in
               guard source.helperImportsLocal == true else { return false }
               guard let binding = source.ownershipTypeBindings?["Swift"] else { return true }
               return binding.fileOnly && index != file
           }) {
            return name
        }
        let qualified = name.hasPrefix(module + ".") ? name : module + "." + name
        if name.hasPrefix(module + "."), types.contains(module + "." + module) { return nil }
        if name.split(separator: ".").contains(where: { aliases.contains(String($0)) }) {
            let local = String(qualified.dropFirst(module.count + 1))
            guard !aliases.contains(module), !types.contains(module + "." + module),
                  hasBindingInventory else { return nil }
            return resolveAlias(local, from: file)
        }
        guard !name.contains(".") || types.contains(qualified) else { return nil }
        return qualified
    }

    func declarations(named declaration: String) -> (matches: [SourceUnit], failure: String?) {
        guard let dot = declaration.lastIndex(of: ".") else { return ([], nil) }
        let expectedOwner = module + "." + declaration[..<dot]
        let member = declaration[declaration.index(after: dot)...]
        var matches: [SourceUnit] = []
        var failures: Set<String> = []
        for (file, source) in sources.enumerated() {
            for unit in source.units where unit.kind == "function" && !unit.scope.isEmpty {
                guard let name = unit.helperCallableName else {
                    failures.insert("Missing member names in " + unit.region.path + ". Refresh the capture for this revision.")
                    continue
                }
                guard SDKTestHelperSyntax.canonicalName(name) == member else { continue }
                guard let owner = owner(of: unit.scope, in: file) else {
                    failures.insert("Could not resolve the owner of a same-named member in " + unit.region.path)
                    continue
                }
                if owner == expectedOwner { matches.append(unit) }
            }
        }
        return (matches, failures.min())
    }

    func conformingTypes() -> Set<String>? {
        var owners = Set<String>()
        for (file, source) in sources.enumerated() {
            for unit in source.units where unit.kind == "extension" && unit.helperInheritedTypes?.isEmpty != true {
                guard let owner = owner(of: unit.scope, in: file) else { return nil }
                owners.insert(owner)
            }
        }
        return owners
    }

    /// A nominal declaration owns a new project type. Only an extension can
    /// add a printing witness to an existing SDK value, including through an alias.
    func extendedSDKTypes() -> Set<String>? {
        guard hasAliasInventory, hasBindingInventory else { return nil }
        var result = Set<String>()
        for (file, source) in sources.enumerated() {
            for unit in source.units where unit.kind == "extension" && unit.helperInheritedTypes?.isEmpty != true {
                guard let type = SwiftSourceSnapshot.nominalTypeName(unit.scope) else { return nil }
                let name = SDKTestHelperSyntax.canonicalName(type)
                if !name.contains("."), resolveAlias(name, from: file) != nil { continue }
                let unqualified = String(name.dropFirst("Swift.".count))
                if name.hasPrefix("Swift."), SDKReceiverContracts.valueTypes.contains(unqualified),
                   owner(of: unit.scope, in: file) == name {
                    result.insert(unqualified)
                } else if SDKReceiverContracts.valueTypes.contains(name),
                          name.split(separator: ".").allSatisfy({ !aliases.contains(String($0)) }) {
                    result.insert(name)
                } else {
                    // An imported or unresolved type alias can name a builtin
                    // even when the printed extension target has another name.
                    return nil
                }
            }
        }
        return result
    }
}

extension HelperOwnershipRule {
    func hasUniqueUISource(in targets: [XcodeTarget]) -> Bool {
        let owners = targets.filter { $0.sourceFiles.contains(source) }
        return owners.count == 1 && owners[0].name == target && owners[0].isUITest
    }

    // Limit the historical projection to instance members of a final class.
    // A direct call in a chained expression is still identifiable. A stored
    // function, selector or call inside a deferred closure has no such owner.
    enum ImmediateUses: String, Codable, Sendable {
        case direct, assertion
    }

    static func immediateUses(_ function: FunctionDeclSyntax, uses: [TokenSyntax], trustedImports: Bool) -> ImmediateUses? {
        let name = function.name.identifier?.name ?? function.name.text
        let returnsEmptyTuple = function.signature.returnClause.map { $0.type.as(TupleTypeSyntax.self)?.elements.isEmpty == true } ?? true
        guard let type = function.parent?.parent?.parent?.parent?.as(ClassDeclSyntax.self),
              type.modifiers.contains(where: { $0.name.text == "final" }),
              type.attributes.allSatisfy({ $0.as(AttributeSyntax.self)?.attributeName.trimmedDescription == "MainActor" }),
              function.attributes.allSatisfy({ $0.as(AttributeSyntax.self)?.attributeName.trimmedDescription == "MainActor" }),
              function.modifiers.allSatisfy({ ["private", "fileprivate", "final"].contains($0.name.text) }),
              !SDKTestHelperSyntax.lifecycle.contains(name), function.body != nil,
              function.genericParameterClause == nil, function.genericWhereClause == nil,
              function.modifiers.contains(where: { $0.name.text == "private" || $0.name.text == "fileprivate" }) ||
                (name.hasPrefix("test") && function.signature.parameterClause.parameters.isEmpty && returnsEmptyTuple)
        else { return nil }
        var kind = ImmediateUses.direct
        let immediate = uses.allSatisfy { token in
            if let declaration = token.parent?.as(FunctionDeclSyntax.self), declaration.name.id == token.id { return true }
            guard SDKTestHelperSyntax.referenceKey(token) != nil else { return false }
            var ancestor = token.parent
            while let node = ancestor {
                // Accept only evaluation contexts whose timing is known. A
                // syntactically direct call may be a lazy initializer, getter,
                // wrapped value, or argument that another test evaluates later.
                switch node.kind {
                case .functionDecl:
                    return node.parent?.parent?.parent?.parent?.is(ClassDeclSyntax.self) == true
                case .labeledExpr:
                    guard trustedImports, let wrapper = node.parent?.parent?.as(FunctionCallExprSyntax.self),
                          let name = wrapper.calledExpression.as(DeclReferenceExprSyntax.self)?.baseName.identifier?.name,
                          SDKTestHelperSyntax.assertions.contains(name) else { return false }
                    kind = .assertion
                case .variableDecl:
                    guard let binding = node.as(VariableDeclSyntax.self),
                          binding.attributes.isEmpty, binding.modifiers.isEmpty else { return false }
                case .declReferenceExpr, .memberAccessExpr, .functionCallExpr, .labeledExprList,
                     .forceUnwrapExpr, .optionalChainingExpr, .tryExpr, .awaitExpr,
                     .initializerClause, .patternBinding, .patternBindingList, .returnStmt,
                     .conditionElement, .conditionElementList, .optionalBindingCondition,
                     .ifExpr, .forStmt, .whileStmt, .repeatStmt, .guardStmt, .doStmt,
                     .expressionStmt, .codeBlockItem, .codeBlockItemList, .codeBlock:
                    break
                default:
                    return false
                }
                ancestor = node.parent
            }
            return false
        }
        return immediate ? kind : nil
    }

    func decision(code: String, current: XcodeTestGraph, sourceEvidence: XcodeHeadOnlySources,
                  baseRevision: String, buildFailure: String?, index: DependencyIndex?,
                  callerIndex: HeadOnlyDeclarationChange.CallerIndex) -> HelperOwnershipDecision {
        func reject(_ reason: String) -> HelperOwnershipDecision {
            .init(rule: self, fallbackCode: code, status: "unproven", reason: reason, excludedFromFallback: [])
        }
        guard let baseMapping = sourceEvidence.mappings, let headMapping = current.mappings,
              (try? baseMapping.validate()) != nil, (try? headMapping.validate()) != nil,
              let base = baseMapping.helperOwnershipRules?.first(where: sameDeclaration),
              let head = headMapping.helperOwnershipRules?.first(where: sameDeclaration),
              let policy = try? headMapping.expanded(head), let historical = try? baseMapping.expanded(base),
              policy == historical
        else { return reject("Both revisions must declare the same reviewed callers and shared-state observers.") }
        guard sourceEvidence.hasAuditedCallerInputs, buildFailure == nil,
              let artifact = current.buildArtifact, let build = artifact.headOnlyBuildEvidence, build.matches(artifact),
              build.uncertainty == nil, let evidence = sourceEvidence.runtimeBoundaryEvidence,
              evidence.baseRevision == baseRevision, evidence.headRevision == artifact.revision,
              evidence.regularSourcePaths.contains(source), let blob = evidence.sourceBlobIDs[source],
              let module = current.modules[target], let index, let graph = current.dependencies
        else { return reject("Incomplete Git, build or caller inventory.") }
        if let failure = build.resourceValidationFailure(for: evidence.changedPaths) { return reject(failure) }
        let declaration = policy.rule.declaration
        let confirmed = current.confirmedManifestSources(comparedWith: sourceEvidence.base)
        let documentation = Set(build.documentation).filter { path in
            path.hasSuffix(".md") && headMapping.ignoredDocumentation == baseMapping.ignoredDocumentation &&
                headMapping.ignoredDocumentation?.contains { UIFeatureMappings.matches(path, pattern: $0) } == true &&
                !current.targets.contains { $0.sourceFiles.contains(path) }
        }
        // A newly added source in a different compiled module had no base
        // callers of this private member. Its own change still selects tests.
        let outsideAdditions = evidence.addedOnlySourcePaths.filter { path in
            let owners = current.targets.filter { $0.sourceFiles.contains(path) }
            guard owners.count == 1, let owner = current.modules[owners[0].name], owner != module,
                  let blob = evidence.sourceBlobIDs[path], let file = current.sources[owner + ":" + path]
            else { return false }
            return file.diagnostics.isEmpty && file.sourceBlobIDs?.contains(blob) == true
        }
        // A full comparison also diagnoses the absent historical body of a
        // newly added app source. Its own edit keeps its fallback, but that
        // proven absence supplies no historical caller of this UI declaration.
        // Ignore only those exact diagnostics after authenticating ownership
        // and bytes above; missing existing/UI sources still block the proof.
        let additionDiagnostics = Set(outsideAdditions.map {
            "No base source boundary for \($0) at \(baseRevision)"
        })
        guard sourceEvidence.diagnostics.allSatisfy(additionDiagnostics.contains) else {
            return reject("Incomplete Git, build or caller inventory.")
        }
        if let failure = evidence.ownershipValidationFailure(ignoringDocumentation: documentation, confirmedSources: confirmed,
                                                    allowingAdditions: outsideAdditions) { return reject(failure) }
        let sourceKey = module + ":" + source
        guard hasUniqueUISource(in: current.targets),
              let old = sourceEvidence.base[sourceKey], let new = current.sources[sourceKey],
              old.receiverPhysicalLocations == true, old.diagnostics.isEmpty, new.diagnostics.isEmpty, old.sourceBlobIDs?.isEmpty == false,
              new.sourceBlobIDs?.contains(blob) == true, callerIndex.physicalModules.contains(module)
        else { return reject("The reviewed source lacks unique UI ownership or matching Git and compiler locations.") }
        let revisions = [sourceEvidence.base, current.sources].map { snapshots in
            OwnershipTypeIndex(snapshots.filter { $0.key.hasPrefix(module + ":") }.map(\.value), module: module)
        }
        let declarations = revisions.map { $0.declarations(named: declaration) }
        if let failure = declarations.compactMap(\.failure).first { return reject(failure) }
        if declarations.contains(where: { $0.matches.contains { $0.region.path != source } }) {
            return reject("The declaration also occurs in another file of the target.")
        }
        // Swift can bind these calls without the member name occurring at the
        // call site. A removed overload leaves no edge in the head compiler graph.
        if let name = declaration.split(separator: ".").last, ["callAsFunction", "dynamicallyCall"].contains(String(name)) {
            return reject("Implicit Swift invocation cannot establish historical callers: " + declaration)
        }
        let before = declarations[0].matches, after = declarations[1].matches
        let conformances = revisions.compactMap { $0.conformingTypes() }
        guard conformances.count == revisions.count else { return reject("Unresolved protocol conformance in the reviewed module.") }
        var hierarchies: [String: Bool] = [:]
        func hasReviewedHierarchy(_ unit: SourceUnit) -> Bool {
            if let cached = hierarchies[unit.scope] { return cached }
            let safe = zip(revisions, conformances).allSatisfy { revision, owners in
                PrivateTestHelperIsolation.safeHierarchy(unit.scope, module: module, sources: revision.sources, excluding: owners)
            }
            hierarchies[unit.scope] = safe
            return safe
        }
        func immediate(_ unit: SourceUnit) -> Bool {
            switch unit.immediateOwnershipUses {
            case .direct: return true
            case .assertion:
                guard graph.compilerImplicitImports?[module]?.isSubset(of: SDKTestHelperSyntax.trustedCallerModules) == true else { return false }
                return [current.sources, sourceEvidence.base].allSatisfy { sources in
                    sources.allSatisfy { key, file in !key.hasPrefix(module + ":") || file.sdkHelperNamesUnshadowed == true }
                }
            case nil: return false
            }
        }
        guard before.count <= 1, after.count <= 1, !(before + after).isEmpty,
              (before + after).allSatisfy({ immediate($0) && $0.conditionalBranch == nil })
        else { return reject("A unique unconditional member of a final class with direct uses is required in each revision where it exists.") }
        guard let member = (before + after).first, hasReviewedHierarchy(member) else {
            return reject("The reviewed XCTest hierarchy can supply a protocol witness or has unresolved ancestry.")
        }
        let inventory = Set(current.tests)
        let direct: Set<String>
        do { direct = try policy.rule.validatedCallers(in: inventory, graph: graph) }
        catch { return reject(String(describing: error)) }
        let excluded = Set(policy.rule.excluding)
        func uncoveredCaller(of symbols: Set<String>) -> String? {
            guard !symbols.isEmpty else { return nil }
            let paths = index.paths(to: symbols)
            return inventory.sorted().first { !direct.contains($0) && paths.path(from: graph.tests[$0] ?? []) != nil }
        }
        func compiledSymbols(for unit: SourceUnit) -> Set<String>? {
            guard let declaration = unit.ownershipDeclaration else { return nil }
            let ids = Set((index.byFile[source] ?? []).filter { id in
                guard let node = graph.functions[id], node.module == module else { return false }
                return unit.containsCompilerLocation(of: node, physicalModules: callerIndex.physicalModules)
            })
            return ids.contains(where: { graph.functions[$0]?.name.hasPrefix(declaration + "(") == true }) ? ids : nil
        }
        if let unit = after.first {
            guard let ids = compiledSymbols(for: unit) else {
                return reject("No compiled head definition matches the reviewed declaration.")
            }
            if let other = uncoveredCaller(of: ids) {
                return reject("Compiled caller outside the declared callers: " + other)
            }
        }
        if let unit = before.first, unit.mayBeXCTestEntry,
           !policy.rule.callers.contains(target + "/" + SDKTestHelperSyntax.canonicalName(unit.scope)) {
            return reject("Historical test entry requires coverage of its surviving suite: " + unit.scope)
        }
        // XCTest methods can call other XCTest methods. Walk callers back to
        // their entries in each source revision, including edges absent at head.
        // Surviving historical callers also need their head compiler consumers
        // checked when the original helper no longer exists in the binary.
        var headNames = Set(after.compactMap(\.helperCallableName))
        var callerSymbols = Set<String>()
        var selectorNames = Set<String>()
        func wrapperSymbols(_ caller: SourceUnit, historical: Bool) -> Set<String>? {
            guard let name = caller.helperCallableName, !caller.mayBeXCTestEntry,
                  name != "callAsFunction", name != "dynamicallyCall", let member = caller.ownershipDeclaration else { return nil }
            let head = revisions[1].declarations(named: member)
            let original = historical ? revisions[0].declarations(named: member) : head
            guard original.failure == nil, original.matches.count == 1,
                  head.failure == nil, head.matches.count == 1, let surviving = head.matches.first,
                  surviving.region.path == source, surviving.key == caller.key,
                  surviving.conditionalBranch == nil, immediate(surviving) else { return nil }
            return compiledSymbols(for: surviving)
        }
        func auditCallers(of names: Set<String>, in revision: XcodeHeadOnlySources, historical: Bool) -> String? {
            var pending = names, visited = Set<String>()
            while !pending.isEmpty {
                let references = HeadOnlyDeclarationChange.references(to: pending, in: revision, current: current, index: callerIndex)
                visited.formUnion(pending)
                pending.removeAll()
                for reference in references {
                    guard reference.sourceKey == sourceKey else { return "Unverified reference outside the reviewed file: " + reference.sourceKey }
                    let owners = reference.possibleCallers ?? []
                    let lines = reference.callerLines + reference.unsupportedLines
                    guard !lines.isEmpty, lines.allSatisfy({ line in owners.filter { $0.baseRegion.startLine <= line && line <= $0.baseRegion.endLine }.count == 1 })
                    else { return "Historical reference lacks an identifiable caller in " + sourceKey }
                    for owner in owners {
                        guard let file = revision.base[sourceKey],
                              let caller = file.units.first(where: { $0.key == owner.declaration && $0.region == owner.baseRegion }),
                              immediate(caller), hasReviewedHierarchy(caller), caller.conditionalBranch == nil, let name = caller.helperCallableName
                        else { return "Unverified enclosing caller: " + owner.declaration }
                        if !visited.contains(name) { pending.insert(name) }
                        let entries = Set(owner.survivingTestEntries)
                        if entries.isEmpty {
                            // A private wrapper has no enumerated entry. Check its surviving
                            // implementation and follow its callers in both source revisions.
                            if let symbols = wrapperSymbols(caller, historical: historical) {
                                callerSymbols.formUnion(symbols)
                                if historical { headNames.insert(name) }
                                continue
                            }
                            guard historical, !new.units.contains(where: { $0.key == caller.key }),
                                  caller.independentAddedTestEntry != nil, policy.rule.callers.contains(target + "/" + SDKTestHelperSyntax.canonicalName(caller.scope))
                            else { return "Historical caller has no covered head entry: " + owner.declaration }
                            continue
                        }
                        guard entries.isSubset(of: direct) else { return "Historical caller outside the declared callers: " + owner.declaration }
                        if historical {
                            guard new.units.contains(where: { $0.key == caller.key && $0.conditionalBranch == nil && immediate($0) })
                            else { return "Unverified surviving caller: " + owner.declaration }
                            headNames.insert(name)
                        }
                        // Entries can share setup and discovery roots. Follow
                        // only the bound implementation of the enclosing method.
                        let qualified = SDKTestHelperSyntax.canonicalName(caller.scope + "." + name) + "()"
                        let roots = entries.flatMap { graph.tests[$0] ?? [] }.filter {
                            graph.functions[$0]?.module == module && graph.functions[$0]?.name == qualified
                        }
                        guard !roots.isEmpty else { return "Missing compiled caller implementation: " + qualified }
                        callerSymbols.formUnion(roots)
                    }
                }
            }
            selectorNames.formUnion(visited)
            return nil
        }
        if let failure = auditCallers(of: Set(before.compactMap(\.helperCallableName)), in: sourceEvidence, historical: true) {
            return reject(failure)
        }
        if let failure = auditCallers(of: headNames, in: XcodeHeadOnlySources(base: current.sources), historical: false) {
            return reject(failure)
        }
        var retained: [String: [String]] = [:]
        for (name, state) in policy.states.sorted(by: { $0.key < $1.key }) {
            do { try state.validateInventory(inventory) }
            catch { return reject(name + ": " + String(describing: error)) }
            let verifiedReset = state.resetSources.allSatisfy { path, expected in
                evidence.regularSourcePaths.contains(path) && !evidence.unverifiedArchiveSources.contains(path) &&
                    !evidence.changedPaths.contains(path) &&
                    evidence.sourceBlobIDs[path] == expected
            }
            for test in excluded where !state.neverReads.contains(test) && !(verifiedReset && state.resetBeforeRead.contains(test)) {
                retained[test, default: []].append(name)
            }
        }
        let candidates = excluded.subtracting(retained.keys)
        let reviewContext = HelperOwnershipRuntimeContext.capture(current: current, source: sourceEvidence, tests: candidates, policy: policy)
        let reviewed = reviewContext.map { policy.rule.runtimeReview?.matches($0) == true } == true
        var runtimeReasons: [String: String] = [:]
        if let reason = XCTestSelectorDispatch.blocker(module: module, current: current, base: sourceEvidence.base,
                evidence: evidence, names: selectorNames, excluded: candidates, reviewedMember: (sourceKey, declaration),
                retainedByRuntime: &runtimeReasons, reviewedRuntimeTests: reviewed ? candidates : [],
                reviewedWitnesses: reviewed ? policy.rule.runtimeReview?.witnesses ?? [] : [],
                reviewedFiles: reviewed ? policy.rule.runtimeReview?.files ?? [] : []) {
            var decision = reject(reason)
            decision.runtimeReviewContext = reviewContext
            return decision
        }
        if let other = uncoveredCaller(of: callerSymbols) {
            return reject("Compiled caller outside the declared callers: " + other)
        }
        let verified = candidates.subtracting(runtimeReasons.keys)
        if verified.isEmpty, let test = runtimeReasons.keys.sorted().first, let reason = runtimeReasons[test] {
            var decision = reject(reason)
            decision.retainedByFixtureState = retained.isEmpty ? nil : retained
            decision.retainedByRuntime = runtimeReasons
            decision.runtimeReviewContext = reviewContext
            return decision
        }
        return .init(rule: self, fallbackCode: code, status: "applied", reason: rationale,
                     reviewedExclusions: policy.rule.excluding, retainedByFixtureState: retained.isEmpty ? nil : retained,
                     retainedByRuntime: runtimeReasons.isEmpty ? nil : runtimeReasons,
                     runtimeReviewContext: reviewContext, excludedFromFallback: verified.sorted())
    }
}
