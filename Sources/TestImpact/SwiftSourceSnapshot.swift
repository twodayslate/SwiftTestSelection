// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SwiftParser
import SwiftSyntax
#if canImport(CryptoKit)
import CryptoKit
#endif

// Preserve syntax structure, token kinds and literal contents, but not
// trivia. Location values belong to their expression, not the whole file.
private func fingerprint(_ node: Syntax) -> String {
    enum Part { case node(Syntax), separator, end }
    var pending = [Part.node(node)]
    var result = ""
    while let part = pending.popLast() {
        switch part {
        case .separator: result += "|"
        case .end: result += "]"
        case .node(let node):
            if let token = node.as(TokenSyntax.self) {
                result += "\(token.tokenKind):\(token.text.utf8.count):\(token.text)"
            } else {
                result += "\(node.kind)["
                pending.append(.end)
                for (index, child) in node.children(viewMode: .sourceAccurate).reversed().enumerated() {
                    if index > 0 { pending.append(.separator) }
                    pending.append(.node(child))
                }
            }
        }
    }
    return result
}

extension AttributeSyntax {
    static let inlineAttributeNames: Set<String> = ["inline", "_transparent", "inlinable", "_alwaysEmitIntoClient"]

    var inlineAttributeName: String? {
        guard let type = attributeName.as(IdentifierTypeSyntax.self), type.genericArgumentClause == nil else { return nil }
        let name = type.name.identifier?.name ?? type.name.text
        return Self.inlineAttributeNames.contains(name) ? name : nil
    }

    var canInlineBody: Bool {
        guard let name = inlineAttributeName else { return false }
        if name == "inline", let arguments,
           let token = arguments.firstToken(viewMode: .sourceAccurate),
           token.id == arguments.lastToken(viewMode: .sourceAccurate)?.id,
           token.identifier?.name == "never" { return false }
        return true
    }

    // The escaped attribute name uses a different SwiftSyntax argument node.
    // Derive the four complete subtrees with the same encoder as the archive.
    static let noInlineFingerprints: [String] = ["inline", "`inline`"].flatMap { name in
        ["never", "`never`"].map { argument in
            var parser = Parser("@\(name)(\(argument))")
            return fingerprint(Syntax(AttributeSyntax.parse(from: &parser)))
        }
    }

    private static func archivedHead(_ spelling: String) -> String {
        let attribute = AttributeSyntax(attributeName: IdentifierTypeSyntax(name: .identifier(spelling)))
        return fingerprint(Syntax(attribute.atSign)) + "|" + fingerprint(Syntax(attribute.attributeName))
    }

    static let escapedInlineAttributeHeads = inlineAttributeNames.map { archivedHead("`" + $0 + "`") }
    static let inlineAttributeHeads = inlineAttributeNames.map(archivedHead) + escapedInlineAttributeHeads
}

public struct SourceUnit: Codable, Sendable {
    public var key: String
    public var fingerprint: String
    public var kind: String
    public var scope: String
    /// Outermost proven lexical boundary for all caller defaults in this unit.
    var privateLocationDefaultScope: String? = nil
    public var region: SourceRegion
    /// Enclosing conditional clauses, from the outermost directive to this declaration.
    public var conditionalBranch: String? = nil
    /// Present only when evaluated location literals add meaning beyond syntax.
    /// Older graphs lack this evidence and keep their conservative fingerprint.
    public var syntaxFingerprint: String? = nil
    /// A surviving body can be compared without assuming old compiler edges.
    public var headOnlyBodySupported: Bool? = nil
    /// Explicitly typed initializers and get-only computed properties separate
    /// executable code from the unchanged name, type, modifiers and signature.
    var isExecutableBody: Bool { kind == "function" || kind == "storedInitializer" || kind == "computedGetter" }
    /// Physical member-token positions when every possible file access can be checked against a compiler binding.
    var fileObservationAppendSites: Set<UInt64>? = nil
    /// Spelled Array type names whose primary-file references must also bind to Swift.Array.
    var fileObservationArrayTypeSites: Set<UInt64>? = nil
    /// Contextual .init(url:) and .init(filename:) calls need their own resolved initializer.
    var fileObservationInitializerSites: Set<UInt64>? = nil
    var hasFileBindingCandidates: Bool {
        fileObservationAppendSites?.isEmpty == false || fileObservationInitializerSites?.isEmpty == false
    }
    /// Evaluated file/fileID/filePath literals, excluding caller defaults. An
    /// empty array proves there are none; nil keeps legacy snapshots conservative.
    public var fileLocationValues: [String]? = nil
    /// Bare source-location defaults declared in this unit. Callers, rather than
    /// the declaration, supply these values.
    public var locationDefaultKinds: Set<String>? = nil
    /// Syntactic callable names supplement compiler edges lost during lowering.
    /// "*" represents constructors or an otherwise ambiguous callable name.
    public var locationDefaultNames: [String: Set<String>]? = nil
    public var invocationNames: Set<String>? = nil
    /// Invocation token locations, compared only for compiler callers of a
    /// source-location default. Separate dimensions avoid line-only changes
    /// affecting callers of a file-only default.
    public var callerLocations: [String: String]? = nil
    /// Positions in bodies that Swift can lower through a result builder. The
    /// transform can attach a caller default to any expression or control-flow
    /// token without leaving a written call or a surviving SIL reference.
    var builderLocations: [String: String]? = nil

    var qualifiedSourcePath: String { key.prefix(while: { $0 != ":" }) + ":" + region.path }

    /// A written or compiler-synthesized invocation can select an initializer
    /// through a type alias or a callable value through callAsFunction.
    static let indirectLocationDefaultNames: Set<String> = ["*", "callAsFunction"]

    func builderFingerprint(_ kinds: Set<String>) -> String {
        guard let builderLocations, !builderLocations.isEmpty, !kinds.isEmpty else { return "" }
        return kinds.sorted().compactMap { kind in
            builderLocations[kind].map { "@builder[\(kind)=\($0)]" }
        }.joined()
    }

    /// Syntax proof for a private helper referenced only by direct test/helper calls.
    public var privateTestHelper: PrivateTestHelperSyntax? = nil
    /// Concrete source limitation for an otherwise private test-helper candidate.
    public var privateTestHelperBlocker: String? = nil
    /// Closed name evidence for a separately executed added XCTest entry.
    public var independentAddedTestEntry: String? = nil
    /// Written Testing attributes identify candidates, not authenticated macro
    /// identities. Compiler-generated discovery roots must agree separately.
    public var swiftTestingRole: String? = nil
    /// Qualified suite name, including actors whose source unit covers the whole declaration.
    public var swiftTestingSuiteName: String? = nil
    /// The written discovery attribute has arguments. Nil denotes older evidence.
    public var swiftTestingHasArguments: Bool? = nil
    var swiftTestingArguments: [SwiftTestingSourceDeclarations.Arguments]? = nil
    var swiftTestingMetadata: SwiftTestingSourceDeclarations.Arguments? = nil
    var swiftTestingSuiteMetadata: SwiftTestingSourceDeclarations.Arguments? = nil
    var swiftTestingBodyCandidate: Bool? = nil
    /// Helpers share the SDK expression-macro candidate flag with test bodies;
    /// their separate authentication still requires a captured macro inventory.
    var isSwiftTestingHelperBodyCandidate: Bool { swiftTestingRole == nil && swiftTestingBodyCandidate == true }
    var hasInlineBody: Bool? = nil
    var fileUnreferencedInlineName: String? = nil
    /// File visibility and a closed expansion inventory allow a file-local unused-body proof.
    var fileProvesUnusedInline: Bool? = nil
    var filePrivateInlineWithTests: Bool? = nil
    var hasOnlyDirectSourceCalls: Bool? = nil
    var swiftTestingRegistrationDeclaration: String? = nil
    var swiftTestingSuiteInputs: SwiftTestingSourceDeclarations.RegistrationInputs? = nil
    var swiftTestingEntryInputs: SwiftTestingSourceDeclarations.RegistrationInputs? = nil
    public var sdkTestHelper: SDKTestHelperSyntax? = nil
    /// Authenticated direct, bodyless protocol requirement; never an extension implementation.
    public var bodylessProtocolRequirement: String? = nil
    /// Empty, unconditional extension header with no attributes, modifiers or conformance.
    public var plainExtension: Bool? = nil
    public var helperCallableName: String? = nil
    var hasParameterizedTestName: Bool? = nil
    var immediateOwnershipUses: HelperOwnershipRule.ImmediateUses? = nil
    public var helperReferenceSignature: String? = nil
    public var helperCallerSupported: Bool? = nil
    /// Expression bindings for historical caller/lifecycle audits. Nil means
    /// legacy or incomplete evidence and cannot authenticate a rebound call.
    public var helperBindingUses: HelperBindingUses? = nil
    /// Member declarations represented by this unit, including storage and initializers.
    public var helperDeclaredMembers: Set<String>? = nil
    /// A declaration location cannot prove separate defaults, lazy initializers,
    /// setters, observers or configuration-dependent bodies. Nil is legacy or
    /// incomplete effect evidence.
    public var helperRegionEffectsComplete: Bool? = nil
    /// Whole top-level statements, usable for append-only caller changes. Local
    /// functions/types can rebind earlier expressions, so they provide no proof.
    public var helperCallerStatementSignatures: [String]? = nil
    /// Nominal/extension inheritance, including protocol conformances. Nil is legacy evidence.
    public var helperInheritedTypes: [String]? = nil
    /// Generic requirements can introduce ancestry outside the inheritance
    /// clause, including `where Self: Protocol`. Nil is incomplete evidence.
    public var helperGenericRequirements: [String]? = nil
    /// A stored-property initializer may execute through a synthesized constructor.
    /// Nil is legacy evidence and cannot authenticate historical initialization.
    public var helperStoredInitializer: Bool? = nil
    /// Enum cases without associated-value defaults have no declaration-side
    /// evaluation. Nil cannot establish this exemption for older inventories.
    public var helperEnumCaseWithoutDefaults: Bool? = nil
    /// Only closed SDK value types can authenticate contextual literal arguments
    /// without an enum constructor body in the compiler graph.
    public var helperEnumCaseValueArguments: Bool? = nil
    /// Source overload shapes paired with SIL signatures during receiver audits.
    public var receiverCallShapes: [String: Set<[String]>]? = nil
    public var receiverCallSites: [String: [String]]? = nil
    public var receiverImportsSupported: Bool? = nil
    public var receiverUnsupportedImports: Set<String>? = nil
    /// Captured struct/enum identity; classes cannot use value-type metatype rules.
    public var receiverValueType: Bool? = nil
    /// Whether this subscript can compete with the SDK identifier getter.
    public var subscriptAcceptsSingleUnlabeledArgument: Bool? = nil

    /// Older archives retain the trivia-free syntax tree even when the caller
    /// digest omits an invocation. A call without parentheses has its argument
    /// list immediately followed by the first trailing closure.
    func needsCallerLocationRefresh(version: Int, verifiedInterpolation: Bool) -> Bool {
        let syntax = syntaxFingerprint ?? fingerprint
        return version < 29 && !verifiedInterpolation && syntax.contains("expressionSegment[") ||
            version < 32 && (syntax.contains("keyPathSubscriptComponent[") || syntax.contains("|labeledExprList[]|closureExpr["))
    }

    func hasUnverifiedCompilerLocation(in physicalModules: Set<String>) -> Bool {
        !physicalModules.contains(String(key.prefix { $0 != ":" }))
    }

    /// Compiler regions report presumed positions. Only a complete module-wide
    /// check can prove that another input did not redirect a symbol into this body.
    func containsCompilerLocation(of node: FunctionNode, physicalModules: Set<String>) -> Bool {
        if kind == "storedInitializer" {
            return physicalModules.contains(node.module) && key.hasPrefix(node.module + ":") &&
                node.instructionSourceLines?[region.path]?.contains(where: { (region.startLine...region.endLine).contains($0) }) == true
        }
        return physicalModules.contains(node.module) && key.hasPrefix(node.module + ":") && node.regions.contains {
            $0.path == region.path && $0.startLine >= region.startLine && $0.startLine <= region.endLine
        }
    }

    func comparisonFingerprint(_ policy: UIFeatureMappings.SourceLocationPolicy) -> String {
        let body: String
        switch policy {
        case .semantic: body = fingerprint
        case .diagnostic: body = syntaxFingerprint ?? fingerprint
        case .diagnosticLineColumn:
            body = fileLocationValues.map { Self.withLocations($0, syntax: syntaxFingerprint ?? fingerprint) } ?? fingerprint
        }
        let registration = swiftTestingMetadata.map { Self.withLocations($0.comparison(policy), syntax: body) } ?? body
        guard let conditionalBranch else { return registration }
        return "@if[\(conditionalBranch.utf8.count):\(conditionalBranch)]" + registration
    }

    static func withLocations(_ values: [String], syntax: String) -> String {
        values.isEmpty ? syntax : syntax + "@locations[" +
            values.map { "\($0.utf8.count):" + $0 }.joined(separator: "|") + "]"
    }
}

public struct SwiftSourceSnapshot: Codable, Sendable {
    /// Empty source files can carry the parser's module in their import inventory.
    /// For older files without that field, each available declaration must agree.
    func matchesSourceMembership(path: String, module: String) -> Bool {
        if let captured = inlineMappings?.module, captured != module { return false }
        return units.allSatisfy { $0.region.path == path && $0.key.hasPrefix(module + ":") }
    }

    /// Older graphs stored a bare path. The units must agree on its module
    /// before that path can identify a physical parser input.
    func sourceIdentity(storedAs key: String) -> (module: String, path: String)? {
        if let unit = units.first, key == unit.region.path {
            guard let colon = unit.key.firstIndex(of: ":"), colon != unit.key.startIndex else { return nil }
            let module = String(unit.key[..<colon])
            guard units.allSatisfy({ $0.region.path == key && $0.key.hasPrefix(module + ":") }) else { return nil }
            return (module, key)
        }
        guard let separator = key.firstIndex(of: ":") else { return nil }
        return (String(key[..<separator]), String(key[key.index(after: separator)...]))
    }

    static func identicalPositionInputs(_ before: [String: Self], _ after: [String: Self]) -> Set<String> {
        func identities(_ sources: [String: Self]) -> [String: Set<String>] {
            var files: [String: Set<String>] = [:]
            for (key, file) in sources {
                guard let id = file.sourceIdentity(storedAs: key) else { continue }
                let name = id.module + ":" + id.path
                // Ambiguous duplicate records cannot authenticate a comparison.
                files[name] = files[name] == nil ? file.sourceBlobIDs ?? [] : []
            }
            return files
        }
        let base = identities(before)
        return Set(identities(after).compactMap { key, blobs in
            base[key]?.isDisjoint(with: blobs) == false ? key : nil
        })
    }

    /// Source-only parser contract for byte-identical historical syntax reuse.
    /// Bump when parsing or supplemental syntax evidence changes; nil archives
    /// must be reparsed from Git rather than substituted for historical syntax.
    var indexedActor: IndexedActorLocations?
    static let currentParserVersion = 87
    /// Older snapshots can recover this inventory from Git while retaining their original parser version.
    var macroInputVersion: Int? = nil
    /// Ordinary module imports can only look up publicly visible Swift macros.
    /// Scoped, SPI and testable imports require a wider declaration inventory.
    var ordinaryMacroImports: Set<String>? = nil
    /// Attached attributes and freestanding macro sites, grouped by spelling.
    var attachedAttributeInputs: [String: [String]]? = nil
    /// SDK SourceLocationMacro coordinates, usable only with sealed origin proof.
    var testingSourceLocationInputs: [String]? = nil
    /// Set by the compiler capture. Git-only historical parses have no plugin inventory.
    var usesUnmodeledMacroPlugin: Bool? = nil
    var hasTestingMacroSites: Bool {
        guard let sites = attachedAttributeInputs else { return false }
        return sites["Test"] != nil || sites["Suite"] != nil || sites["#expect"] != nil || sites["#require"] != nil
    }

    /// Version 12 completed the registration inventory. Later inline-helper
    /// metadata does not invalidate those registrations in retained graphs.
    var hasSwiftTestingRegistrationMetadata: Bool {
        (12...Self.currentParserVersion).contains(parserVersion ?? 0) && swiftTestingDeclarations != nil
    }
    var swiftTestingDeclarations: SwiftTestingSourceDeclarations? = nil
    /// Source evidence for case implementations that can run before Swift Testing discovery.
    var xctestDiscoveryCases: [XCTestDiscoveryCase]? = nil
    var ordinaryManifestNamedSource: Bool? = nil
    var hasVerifiedInterpolationLocations: Bool? = nil
    var hasVerifiedInvocationLocations: Bool? = nil
    public var parserVersion: Int? = nil
    /// A legacy capture can recover branch membership from the exact Git blob.
    var hasVerifiedConditionalMembership: Bool? = nil
    /// Older parsers retained the directive but omitted its relationship to declarations.
    var lacksConditionalMembership: Bool {
        (parserVersion ?? 0) < 5 && hasVerifiedConditionalMembership != true &&
            units.contains { $0.kind == "configuration" }
    }

    static func legacyConditionalPaths(in sources: [String: Self], touching paths: Set<String>) -> Set<String> {
        Set(sources.values.compactMap { snapshot in
            guard let path = snapshot.units.first?.region.path, paths.contains(path),
                  snapshot.lacksConditionalMembership else { return nil }
            return path
        })
    }

    static func legacyCallerLocationPaths(in sources: [String: Self], touching paths: Set<String>) -> Set<String> {
        Set(sources.values.compactMap { file in
            let version = file.parserVersion ?? 0
            guard version < 32, file.hasVerifiedInvocationLocations != true,
                  let path = file.units.first?.region.path, paths.contains(path) else { return nil }
            let missing = file.units.contains {
                $0.needsCallerLocationRefresh(version: version, verifiedInterpolation: file.hasVerifiedInterpolationLocations == true)
            }
            return missing ? path : nil
        })
    }

    /// v11 introduced per-unit flags, v26 recognized escaped attribute names,
    /// and v27 recognized escaped `never` arguments.
    var unitsWithInlineEvidence: [SourceUnit] {
        let version = parserVersion ?? 0
        let names = AttributeSyntax.inlineAttributeNames
        guard version < 27, identifierNames?.isDisjoint(with: names) != true else { return units }
        var result = units
        for i in result.indices {
            if version < 11 {
                result[i].hasInlineBody = true
                continue
            }
            let syntax = result[i].syntaxFingerprint ?? result[i].fingerprint
            guard result[i].hasInlineBody == true ||
                (version < 26 && AttributeSyntax.escapedInlineAttributeHeads.contains(where: syntax.contains)) else { continue }
            // A nested declaration may carry a different inline attribute. Clear
            // the flag only when complete noinline subtrees account for every
            // inline attribute in this unit. Unknown archive layouts stay conservative.
            var remaining = syntax
            if syntax.contains("never") {
                for attribute in AttributeSyntax.noInlineFingerprints {
                    remaining = remaining.replacingOccurrences(of: attribute, with: "")
                }
            }
            result[i].hasInlineBody = remaining != syntax && !AttributeSyntax.inlineAttributeHeads.contains(where: remaining.contains) ? nil : true
        }
        return result
    }

    /// Archives retain units in source order. Fold that order into the enum type
    /// for comparison, including in saved graphs that predate this selector.
    var comparisonUnits: [SourceUnit] {
        var units = unitsWithInlineEvidence
        var owner: [String: Int] = [:]
        var cases: [Int: [String]] = [:]
        for (index, unit) in units.enumerated() {
            if unit.kind == "type" { owner[unit.scope] = index }
            guard unit.kind == "declaration", let enumIndex = owner[unit.scope],
                  unit.helperEnumCaseWithoutDefaults != nil || unit.key.contains(":enumCaseDecl[") else { continue }
            let signature = unit.comparisonFingerprint(.diagnostic)
            cases[enumIndex, default: []].append("\(signature.utf8.count):" + signature)
        }
        for (index, declarations) in cases {
            let order = "@enumCases[" + declarations.joined() + "]"
            let syntax = units[index].syntaxFingerprint ?? units[index].fingerprint
            units[index].syntaxFingerprint = syntax + order
            units[index].fingerprint += order
            units[index].swiftTestingRegistrationDeclaration? += order
        }
        return units
    }

    /// Git blob identities of the actual parsed bytes. Archive substitutions,
    /// filters or generated replacements must not authenticate unchanged Git
    /// paths as unchanged parsed content. Nil retains historical parsing.
    public var sourceBlobIDs: Set<String>? = nil
    public var inlineMappings: InlineMappingSyntax? = nil
    public var helperContracts: HelperContractSyntax? = nil
    public var units: [SourceUnit]
    public var inheritance: [String: [String]]
    public var diagnostics: [String]
    /// Member declarations owned by the project, including extensions of SDK
    /// types. Optional so older saved graphs keep their conservative behavior.
    public var dispatchMembers: Set<String>? = nil
    /// Module-qualified overrides and required initializer implementations.
    public var dispatchOverrides: Set<String>? = nil
    /// Alias declarations shadow nominal names even when their targets cannot
    /// be resolved by the source index.
    public var typeAliases: Set<String>? = nil
    /// File-scope bindings used to resolve the owner of an extension through
    /// type aliases. Scoped imports and conditional declarations are opaque.
    struct OwnershipTypeBinding: Codable, Sendable {
        enum Kind: Codable, Sendable { case nominal, alias(String), unresolved }
        let kind: Kind
        let fileOnly: Bool

        static func alias(_ declaration: TypeAliasDeclSyntax) -> Kind {
            guard declaration.genericParameterClause == nil, declaration.attributes.isEmpty else { return .unresolved }
            let type = declaration.initializer.value
            if let simple = type.as(IdentifierTypeSyntax.self), simple.genericArgumentClause == nil,
               let name = simple.name.identifier?.name { return .alias(name) }
            if let member = type.as(MemberTypeSyntax.self), member.genericArgumentClause == nil,
               let name = member.name.identifier?.name, let base = member.baseType.as(IdentifierTypeSyntax.self),
               base.genericArgumentClause == nil, let qualifier = base.name.identifier?.name { return .alias(qualifier + "." + name) }
            return .unresolved
        }
    }
    var ownershipTypeBindings: [String: OwnershipTypeBinding]? = nil
    /// All written declarations of these type/alias/macro names are private or
    /// fileprivate, possibly through an enclosing declaration. Nil is legacy
    /// evidence and cannot exclude a namesake in another source file.
    public var helperFileRestrictedIdentityNames: Set<String>? = nil
    /// First inherited type for each class, excluding trailing conformances.
    /// Older snapshots fall back to the broader inheritance inventory.
    public var superclasses: [String: [String]]? = nil
    /// Optional proof inventory; older captures conservatively decline isolation.
    var ownershipMayLookupMethod: Bool? = nil
    var ownershipPerformUse: XCTestSelectorDispatch.PerformUse? = nil
    var ownershipExplicitSelectors: [String: Set<String>]? = nil
    var ownershipElementDispatch: XCTestSelectorDispatch.ElementDispatch? = nil
    var ownershipReferencesDispatchMethod: Bool? = nil
    // Older snapshots lack authenticated receiver and predicate expectation evidence.
    var ownershipCodingSites: [XCTestFoundationCallbacks.CodingSite]? = nil
    var ownershipPredicateAudit: XCTestPredicateDispatch.Evidence? = nil
    var ownershipDeclaredNames: Set<String>? = nil
    /// Source-authenticated immediate SDK calls; nil archives have no callback contract.
    var ownershipInlineCallbacks: Set<String>? = nil
    var predicateRecordInputs: XCTestPredicateDispatch.RecordInputs? = nil
    var ownershipPredicateShadows: Set<String>? = nil
    // Protocol members have individual declaration headers. An opaque enclosing
    // declaration (such as an actor) retains its nested declaration syntax too.
    var hasArchivedAssociatedType: Bool {
        units.contains { $0.kind == "declaration" && $0.key.contains("associatedTypeDecl[") }
    }
    /// Declarations that can open files or expose a source location as runtime data.
    var ownershipFileObservations: [SourceRegion]? = nil
    /// Primary-file index references that resolved to Swift.Array.append(contentsOf:).
    var indexedArrayAppendSites: Set<UInt64>? = nil
    var indexedArrayTypeSites: Set<UInt64>? = nil
    var indexedFileInitializers: [UInt64: String]? = nil
    /// Syntactic ProcessInfo environment tokens and exact compiler USRs from
    /// the fresh primary-file index. Nil bindings never establish SDK identity.
    var environmentInputSites: [UInt64: String]? = nil
    var indexedEnvironmentInputs: [UInt64: Set<String>]? = nil
    var launchOperationSites: [UInt64: String]? = nil
    var indexedLaunchOperations: [UInt64: Set<String>]? = nil
    var ownershipMayRunTests: Bool? = nil
    var ownershipSelectorLiterals: Set<String>? = nil
    public var identifierNames: Set<String>? = nil
    public var helperSafeClasses: [String: String]? = nil
    public var helperNamesUnshadowed: Bool? = nil
    /// Source inventories cannot rule out declarations synthesized by macros.
    /// Nil is legacy evidence; false also covers unsupported attributes.
    public var helperDeclarationsComplete: Bool? = nil
    /// Per-construct reasons for an incomplete inventory; nil in legacy archives.
    public var helperDeclarationIssues: [HelperDeclarationIssue]? = nil
    /// False for module-wide re-exports, whose bindings can affect callers in
    /// other files. Nil cannot prove file-local import visibility.
    public var helperImportsLocal: Bool? = nil
    /// Complete operator declaration inventory, including conditional/nested
    /// implementations and precedence declarations. Nil is incomplete evidence.
    public var helperOperatorDeclarations: Set<String>? = nil
    /// Top-level names that can replace a bare SDK use. True means every
    /// declaration is a function; false also includes storage or aliases.
    public var helperGlobalDeclarations: [String: Bool]? = nil
    public var attachmentAddUnshadowed: Bool? = nil
    public var helperWrittenOperators: Set<String>? = nil
    public var helperReferencesWithReviewedImports: [String: SDKTestHelperSyntax.References]? = nil
    public var helperReferences: [String: SDKTestHelperSyntax.References]? = nil
    public var sdkHelperNamesUnshadowed: Bool? = nil
    /// Stored properties proven to be immutable, inferred string literals.
    /// All other declarations explicitly carry false, including duplicates.
    public var literalStoredProperties: [String: Bool]? = nil
    /// Inferred Bool instance storage cannot carry a receiver or callback.
    /// Annotations, wrappers, observers, custom literal defaults and duplicates decline the proof.
    public var booleanStoredProperties: [String: Bool]? = nil
    public var booleanLiteralNamesUnshadowed: Bool? = nil
    public var classFinality: [String: Bool]? = nil
    /// Module-wide pairing must reject presumed locations redirected into another file.
    public var receiverPhysicalLocations: Bool? = nil

    /// Match specialized superclass references to their nominal declarations.
    /// Parse the type so nested arguments, function types and qualification do
    /// not get confused with the enclosing type's name.
    static func nominalTypeName(_ spelling: String) -> String? {
        let tree = Parser.parse(source: "typealias ImpactSuperclass = " + spelling)
        guard !tree.hasError, tree.statements.count == 1,
              let declaration = tree.statements.first?.item.as(TypeAliasDeclSyntax.self) else { return nil }
        func name(_ type: TypeSyntax) -> String? {
            if let identifier = type.as(IdentifierTypeSyntax.self) { return identifier.name.text }
            if let member = type.as(MemberTypeSyntax.self), let base = name(member.baseType) {
                return base + "." + member.name.text
            }
            return nil
        }
        return name(declaration.initializer.value)
    }

    public static func parse(_ text: String, path: String, module: String) -> Self {
        parse(text, path: path, module: module, tree: Parser.parse(source: text), indexedMainActor: false)
    }

    static func parse(_ text: String, path: String, module: String, tree: SourceFileSyntax, indexedMainActor: Bool) -> Self {
        let locations = SourceLocationConverter(fileName: path, tree: tree)
        var result = Self(units: [], inheritance: [:], diagnostics: [])
        result.parserVersion = Self.currentParserVersion
        result.environmentInputSites = LaunchEnvironmentSyntax.inputSites(in: tree, locations: locations)
        result.launchOperationSites = LaunchEnvironmentSyntax.launchSites(in: tree, locations: locations)
        result.ownershipFileObservations = []
        result.macroInputVersion = AttachedMacroInputs.version
        result.attachedAttributeInputs = text.contains("@") || text.contains("#") ? AttachedMacroInputs.capture(tree, locations: locations, indexedMainActor: indexedMainActor) : [:]
        result.testingSourceLocationInputs = AttachedMacroInputs.testingSourceLocationInputs(tree, locations: locations, path: path)
        if result.attachedAttributeInputs?.isEmpty == false && !tree.hasError {
            let imports = tree.tokens(viewMode: .sourceAccurate).compactMap { token -> ImportDeclSyntax? in
                guard token.tokenKind == .keyword(.import) else { return nil }
                return token.parent?.as(ImportDeclSyntax.self)
            }
            if imports.allSatisfy({ $0.attributes.isEmpty && $0.modifiers.isEmpty && $0.importKindSpecifier == nil && $0.path.count == 1 }) {
                result.ordinaryMacroImports = Set(imports.map { $0.path.trimmedDescription })
            }
        }
        result.ordinaryManifestNamedSource = SwiftPackageManifest.isCompiledSourceOnly(path, text: text, tree: tree) ? true : nil
        if !tree.hasError {
            result.xctestDiscoveryCases = tree.statements.compactMap {
                $0.item.as(ClassDeclSyntax.self).flatMap { XCTestDiscoveryCase($0, path: path, module: module) }
            }
        }
        #if canImport(CryptoKit)
        let bytes = Data(text.utf8)
        let blob = Data("blob \(bytes.count)\0".utf8) + bytes
        result.sourceBlobIDs = [Insecure.SHA1.hash(data: blob).map { String(format: "%02x", $0) }.joined(),
                                SHA256.hash(data: blob).map { String(format: "%02x", $0) }.joined()]
        #endif
        result.helperContracts = text.contains(HelperContractSyntax.prefix) ? HelperContractSyntax.parse(tree) : HelperContractSyntax()
        result.inlineMappings = InlineMappingSyntax.parse(tree, path: path, module: module, hasDirectives: text.contains(InlineMappingSyntax.prefix))
        result.dispatchMembers = []
        result.helperGlobalDeclarations = [:]
        result.dispatchOverrides = []
        result.typeAliases = []
        result.ownershipTypeBindings = [:]
        result.helperFileRestrictedIdentityNames = HelperIdentityVisibility.fileRestrictedNames(tree)
        result.superclasses = [:]
        let identifiers = Dictionary(grouping: tree.tokens(viewMode: .sourceAccurate).filter { $0.identifier != nil }, by: { $0.identifier!.name })
        result.identifierNames = Set(identifiers.keys)
        let selectors = XCTestSelectorDispatch.explicitSelectorNames(identifiers["objc"] ?? [])
        result.ownershipExplicitSelectors = selectors.methods
        result.ownershipElementDispatch = .init(selectors: selectors.members, identifiers: identifiers)
        if result.identifierNames?.isDisjoint(with: XCTestSelectorDispatch.dispatchReferenceLabels) == false {
            result.ownershipReferencesDispatchMethod = XCTestSelectorDispatch.referencesDispatchMethod(identifiers)
        }
        if result.identifierNames?.isDisjoint(with: XCTestPredicateDispatch.identifiers) == false {
            result.ownershipPredicateAudit = XCTestPredicateDispatch.evidence(in: identifiers, tree: tree, locations: locations, path: path)
        }
        result.ownershipCodingSites = XCTestFoundationCallbacks.codingSites(in: identifiers, locations: locations, path: path)
        result.ownershipInlineCallbacks = XCTestRuntimeEffects.inlineCallbacks(identifiers)
        result.ownershipDeclaredNames = Set(identifiers.compactMap { name, tokens in
            tokens.contains(where: PrivateTestHelperSyntax.shadowsReservedName) ? name : nil
        })
        result.predicateRecordInputs = .init(tree: tree, identifiers: identifiers)
        result.ownershipPredicateShadows = XCTestPredicateDispatch.shadowedBindings(in: identifiers)
        result.ownershipMayLookupMethod = identifiers["method"].map(XCTestSelectorDispatch.mayLookupMethod)
        result.ownershipMayRunTests = identifiers["run"].map(XCTestSelectorDispatch.mayRunTests)
        if XCTestSelectorDispatch.needsSelectorLiterals(result.identifierNames) {
            result.ownershipSelectorLiterals = XCTestSelectorDispatch.literalSelectors(identifiers)
        }
        result.helperNamesUnshadowed = PrivateTestHelperSyntax.reservedNames.allSatisfy { name in
            !(identifiers[name] ?? []).contains(where: PrivateTestHelperSyntax.shadowsReservedName)
        } && SDKReceiverContracts.nestedBindingNames.allSatisfy { name in
            !(identifiers[name] ?? []).contains(where: PrivateTestHelperSyntax.shadowsNestedCallerType)
        }
        // Inspect the entire syntax tree, including inactive branches and
        // attributes on declarations other than the changed helper. Without
        // expansion evidence, unknown attributes may be member/peer/extension
        // macros and unknown #expressions may be declaration expansions.
        let unsupportedCallerImports = SDKTestHelperSyntax.unsupportedCallerImports(tree)
        result.ownershipPerformUse = identifiers["perform"].map {
            XCTestSelectorDispatch.performUse($0, supportedImports: unsupportedCallerImports.isSubset(of: ["import Dispatch"]))
        }
        let callerImportsSupported = unsupportedCallerImports.isEmpty
        result.helperImportsLocal = !tree.tokens(viewMode: .sourceAccurate).contains { token in
            guard token.tokenKind == .keyword(.import), let declaration = token.parent?.as(ImportDeclSyntax.self) else { return false }
            return declaration.attributes.contains { $0.as(AttributeSyntax.self)?.attributeName.trimmedDescription == "_exported" }
        }
        let declarationIssues = HelperDeclarationInventory.issues(tree, locations: locations, unsupportedImports: unsupportedCallerImports)
        let onlyCompilerAttributes = declarationIssues.allSatisfy {
            $0.kind == "unresolved-attribute" && ["@inline", "@_transparent"].contains($0.spelling)
        }
        let hasTestAttribute = declarationIssues.contains {
            $0.kind == "unresolved-attribute" && ["@Test", "@Testing.Test"].contains($0.spelling)
        }
        result.helperDeclarationIssues = declarationIssues
        result.helperDeclarationsComplete = declarationIssues.isEmpty
        result.helperWrittenOperators = Set(tree.tokens(viewMode: .sourceAccurate).compactMap { token in
            if let function = token.parent?.as(FunctionDeclSyntax.self), function.name.id == token.id,
               token.identifier == nil { return token.text }
            if let declaration = token.parent?.as(OperatorDeclSyntax.self), declaration.name.id == token.id { return token.text }
            return nil
        })
        result.helperOperatorDeclarations = result.helperDeclarationsComplete == true ? result.helperWrittenOperators : nil
        result.attachmentAddUnshadowed = !(identifiers["add"] ?? []).contains(where: PrivateTestHelperSyntax.shadowsAttachmentAdd)
        let physicalLocations = !tree.tokens(viewMode: .sourceAccurate).contains { $0.tokenKind == .poundSourceLocation }
        result.receiverPhysicalLocations = physicalLocations
        let referenceAnalysis = SDKHelperReferenceAnalysis(identifiers: identifiers, locations: locations, callerImportsSupported: callerImportsSupported)
        result.helperReferences = identifiers.mapValues { referenceAnalysis.references($0) }
        for tokens in identifiers.values {
            for signature in Set(tokens.compactMap(SDKTestHelperSyntax.referenceKey)) {
                result.helperReferences![signature] = referenceAnalysis.references(tokens, matching: signature)
            }
        }
        if !callerImportsSupported {
            // Conditional syntax evidence only. The raw references above keep
            // their uncertainty until a scoped, authenticated identity review.
            let reviewed = SDKHelperReferenceAnalysis(identifiers: identifiers, locations: locations, callerImportsSupported: true)
            result.helperReferencesWithReviewedImports = identifiers.mapValues { reviewed.references($0) }
            for tokens in identifiers.values {
                for signature in Set(tokens.compactMap(SDKTestHelperSyntax.referenceKey)) {
                    result.helperReferencesWithReviewedImports![signature] = reviewed.references(tokens, matching: signature)
                }
            }
        }
        result.sdkHelperNamesUnshadowed = SDKTestHelperSyntax.names.allSatisfy { name in
            !(identifiers[name] ?? []).contains(where: PrivateTestHelperSyntax.shadowsReservedName)
        }
        result.helperSafeClasses = [:]
        result.literalStoredProperties = [:]
        result.booleanStoredProperties = [:]
        result.booleanLiteralNamesUnshadowed = ["Bool", "BooleanLiteralType"].allSatisfy { name in
            !(identifiers[name] ?? []).contains(where: PrivateTestHelperSyntax.shadowsReservedName)
        }
        result.classFinality = [:]
        if tree.hasError { result.diagnostics.append("Swift syntax could not be parsed completely: \(path)") }
        func compactFingerprint(_ node: Syntax) -> String {
            let value = fingerprint(node)
            #if canImport(CryptoKit)
            return Data(SHA256.hash(data: Data(value.utf8))).base64EncodedString()
            #else
            return value
            #endif
        }
        let locationNames = MacroExpansionExprSyntax.callerLocationNames
        func locationValue(_ name: String, _ location: SourceLocation) -> String {
            switch name {
            case "line": return String(location.presumedLine)
            case "column": return String(location.column)
            case "fileID": return module + "/" + (location.presumedFile.split(separator: "/").last.map(String.init) ?? "")
            default: return location.presumedFile
            }
        }
        func defaultName(_ macro: MacroExpansionExprSyntax) -> String {
            var ancestor = macro.parent
            while let node = ancestor {
                if let function = node.as(FunctionDeclSyntax.self) { return function.name.identifier?.name ?? function.name.text }
                if let element = node.as(EnumCaseElementSyntax.self) { return element.name.identifier?.name ?? element.name.text }
                if node.is(InitializerDeclSyntax.self) { return "*" } // Type aliases can rename constructors.
                if node.is(SubscriptDeclSyntax.self) { return "subscript" }
                ancestor = node.parent
            }
            return "*"
        }
        func locationDigest(_ offsets: Set<Int>) -> [String: String] {
            let positions = offsets.sorted().map { locations.location(for: AbsolutePosition(utf8Offset: $0)) }
            return Dictionary(uniqueKeysWithValues: locationNames.map { name in
                let values = positions.map {
                    var value = locationValue(name, $0)
                    if name == "line" { value += "|" + String($0.line) }
                    if name == "filePath" { value += "|" + path }
                    return "\(value.utf8.count):" + value
                }.joined(separator: "|")
                #if canImport(CryptoKit)
                // Keep archive size bounded even for large generated functions.
                return (name, Data(SHA256.hash(data: Data(values.utf8))).base64EncodedString())
                #else
                return (name, values)
                #endif
            })
        }
        let builderBodies = ResultBuilderBodySyntax(tree, declarationIssues: declarationIssues, indexedMainActor: indexedMainActor)
        let privateDefaults = PrivateLocationDefaultSyntax(tree, identifiers: identifiers, declarationIssues: declarationIssues)
        var privateLocationDefaultScope: String?
        func callerInfo(_ node: Syntax, includeAllTokens: Bool = false) -> (locations: [String: String], names: Set<String>, direct: Bool) {
            var direct = true
            var offsets = Set<Int>()
            var names = Set<String>()
            func calledName(_ expression: ExprSyntax) -> String {
                var expression = expression
                while let generic = expression.as(GenericSpecializationExprSyntax.self) { expression = generic.expression }
                if let reference = expression.as(DeclReferenceExprSyntax.self) { return reference.baseName.identifier?.name ?? reference.baseName.text }
                if let member = expression.as(MemberAccessExprSyntax.self) { return member.declName.baseName.identifier?.name ?? member.declName.baseName.text }
                return "*"
            }
            func record(_ tokens: TokenSequence) {
                offsets.formUnion(tokens.map { $0.positionAfterSkippingLeadingTrivia.utf8Offset })
            }
            if includeAllTokens { record(node.tokens(viewMode: .sourceAccurate)) }
            var pending = includeAllTokens ? [] : [node]
            while let node = pending.popLast() {
                if let call = node.as(FunctionCallExprSyntax.self) {
                    let name = calledName(call.calledExpression)
                    if !names.insert(name).inserted || !call.calledExpression.is(DeclReferenceExprSyntax.self) {
                        direct = false
                    }
                    record(call.calledExpression.tokens(viewMode: .sourceAccurate))
                    // Swift locates a default argument at the start of the argument list.
                    // For calls written without parentheses this is the first trailing closure.
                    if let start = call.leftParen ?? call.trailingClosure?.leftBrace {
                        offsets.insert(start.positionAfterSkippingLeadingTrivia.utf8Offset)
                    }
                } else if let segment = node.as(ExpressionSegmentSyntax.self) {
                    // The compiler synthesizes appendInterpolation at the segment. Its
                    // caller defaults survive even if mandatory inlining erases the edge.
                    direct = false
                    names.insert("appendInterpolation")
                    record(segment.tokens(viewMode: .sourceAccurate))
                } else if let call = node.as(SubscriptCallExprSyntax.self) {
                    direct = false
                    names.insert("subscript")
                    record(call.calledExpression.tokens(viewMode: .sourceAccurate))
                    offsets.insert(call.leftSquare.positionAfterSkippingLeadingTrivia.utf8Offset)
                    offsets.insert(call.rightSquare.positionAfterSkippingLeadingTrivia.utf8Offset)
                } else if let component = node.as(KeyPathSubscriptComponentSyntax.self) {
                    // The key path captures default arguments when constructed.
                    direct = false
                    names.insert("subscript")
                    offsets.insert(component.leftSquare.positionAfterSkippingLeadingTrivia.utf8Offset)
                } else if let attribute = node.as(AttributeSyntax.self), !(indexedMainActor && attribute.isBareMainActor) {
                    direct = false
                    names.insert(attribute.attributeName.trimmedDescription)
                    record(attribute.tokens(viewMode: .sourceAccurate))
                } else if let macro = node.as(MacroExpansionExprSyntax.self),
                          !locationNames.contains(macro.macroName.text) && macro.macroName.text != "function" {
                    // A source macro can synthesize a call that subsequently inlines.
                    direct = false
                    names.insert("*")
                    record(macro.tokens(viewMode: .sourceAccurate))
                }
                pending.append(contentsOf: node.children(viewMode: .sourceAccurate).reversed())
            }
            guard !offsets.isEmpty else { return ([:], names, false) }
            return (locationDigest(offsets), names, direct && !names.isEmpty)
        }
        func locationValues(_ node: Syntax) -> [String] {
            var values: [String] = []
            for token in node.tokens(viewMode: .sourceAccurate) where token.tokenKind == .pound {
                guard let macro = token.parent?.as(MacroExpansionExprSyntax.self) else { continue }
                // Bare parameter defaults use the caller's location. Parenthesized
                // or arithmetic defaults use the declaration's location instead.
                if macro.isDirectParameterDefault { continue }
                let name = macro.macroName.text
                if locationNames.contains(name) {
                    values.append(name + ":" + locationValue(name, locations.location(for: macro.positionAfterSkippingLeadingTrivia)))
                }
            }
            return values
        }
        func containsOpaqueResult(_ node: Syntax) -> Bool {
            var pending = [node]
            while let type = pending.popLast() {
                if type.is(SomeOrAnyTypeSyntax.self) { return true }
                pending.append(contentsOf: type.children(viewMode: .sourceAccurate))
            }
            return false
        }
        func singleGetter(_ block: AccessorBlockSyntax?) -> Bool {
            guard let accessors = block?.accessors.as(AccessorDeclListSyntax.self) else { return true }
            return accessors.count == 1 && accessors.first?.accessorSpecifier.text == "get"
        }
        let assertionConfigurationNames: Set<String> = [
            "assert", "assertionFailure", "precondition", "preconditionFailure", "fatalError",
            "_isDebugAssertConfiguration", "_isReleaseAssertConfiguration", "_isFastAssertConfiguration",
            "_isStdlibDebugChecksEnabled"
        ]
        func regionEffectsComplete(_ node: Syntax) -> Bool {
            // A head compiler visits only its active configuration. Identical
            // source text cannot authenticate effects in a historical branch.
            guard !node.tokens(viewMode: .sourceAccurate).contains(where: {
                if $0.parent?.is(IfConfigDeclSyntax.self) == true { return true }
                // These standard-library bodies/queries can erase effects even
                // under -Onone when -assert-config changes. Inspect references,
                // not just calls: a query may be stored as a function value.
                // Qualified and escaped spellings have the same boundary;
                // source alone cannot prove a shadowing declaration is safe.
                guard let reference = $0.parent?.as(DeclReferenceExprSyntax.self),
                      reference.baseName.id == $0.id else { return false }
                return assertionConfigurationNames.contains(SDKTestHelperSyntax.canonicalName($0.text))
            }) else { return false }
            let parameters = node.as(FunctionDeclSyntax.self)?.signature.parameterClause.parameters
                ?? node.as(InitializerDeclSyntax.self)?.signature.parameterClause.parameters
                ?? node.as(SubscriptDeclSyntax.self)?.parameterClause.parameters
            if let parameters {
                guard parameters.allSatisfy({ parameter in
                    PrivateTestHelperSyntax.supportedDefault(parameter)
                }) else { return false }
            }
            if let subscriptDecl = node.as(SubscriptDeclSyntax.self) { return singleGetter(subscriptDecl.accessorBlock) }
            if let variable = node.as(VariableDeclSyntax.self) {
                guard !variable.modifiers.contains(where: { $0.name.text == "lazy" }) else { return false }
                return variable.bindings.allSatisfy { binding in
                    singleGetter(binding.accessorBlock) && (binding.initializer.map { PrivateTestHelperSyntax.primitiveValue($0.value, type: binding.typeAnnotation?.type.trimmedDescription) } ?? true)
                }
            }
            if let cases = node.as(EnumCaseDeclSyntax.self) {
                return cases.elements.allSatisfy { element in
                    element.parameterClause?.parameters.allSatisfy { parameter in
                        parameter.defaultValue.map { PrivateTestHelperSyntax.primitiveValue($0.value, type: parameter.type.trimmedDescription) } ?? true
                    } ?? true
                }
            }
            return true
        }
        var discovery = SwiftTestingSourceDeclarations()
        var branch = ""
        func fileOnly(_ modifiers: DeclModifierListSyntax) -> Bool {
            modifiers.contains { ["private", "fileprivate"].contains($0.name.text) }
        }
        func recordBinding(_ name: TokenSyntax, _ kind: OwnershipTypeBinding.Kind, fileOnly: Bool) {
            let name = SDKTestHelperSyntax.canonicalName(name.text)
            if branch.isEmpty, result.ownershipTypeBindings?[name] == nil {
                result.ownershipTypeBindings?[name] = .init(kind: kind, fileOnly: fileOnly)
            } else {
                result.ownershipTypeBindings?[name] = .init(kind: .unresolved, fileOnly: false)
            }
        }
        func add(_ node: Syntax, header: Syntax, kind: String, scope: [String], originalAttributes: AttributeListSyntax? = nil, plainExtension: Bool? = nil) {
            var declaredMembers = Set<String>()
            if kind == "type", scope.count == 1, let nominal = node.asProtocol(NamedDeclSyntax.self),
               let group = node.asProtocol(DeclGroupSyntax.self) {
                recordBinding(nominal.name, .nominal, fileOnly: fileOnly(group.modifiers))
            }
            if scope.isEmpty {
                if let function = node.as(FunctionDeclSyntax.self) {
                    let name = SDKTestHelperSyntax.canonicalName(function.name.text)
                    result.helperGlobalDeclarations![name] = result.helperGlobalDeclarations![name] ?? true
                } else if let variable = node.as(VariableDeclSyntax.self) {
                    for binding in variable.bindings {
                        for token in binding.pattern.tokens(viewMode: .sourceAccurate) {
                            if token.parent?.is(IdentifierPatternSyntax.self) == true {
                                result.helperGlobalDeclarations![SDKTestHelperSyntax.canonicalName(token.text)] = false
                            }
                        }
                    }
                } else if let alias = node.as(TypeAliasDeclSyntax.self) {
                    result.helperGlobalDeclarations![SDKTestHelperSyntax.canonicalName(alias.name.text)] = false
                    recordBinding(alias.name, OwnershipTypeBinding.alias(alias), fileOnly: fileOnly(alias.modifiers))
                } else if let actor = node.as(ActorDeclSyntax.self) {
                    // Actor bodies retain their existing opaque source boundary.
                    // Their constructors cannot borrow a head struct's proof.
                    result.helperGlobalDeclarations![SDKTestHelperSyntax.canonicalName(actor.name.text)] = false
                    recordBinding(actor.name, .nominal, fileOnly: fileOnly(actor.modifiers))
                }
            }
            if let function = node.as(FunctionDeclSyntax.self), ["!", "==", "!=", "&&", "||"].contains(function.name.text) {
                result.sdkHelperNamesUnshadowed = false
            }
            if let associated = node.as(AssociatedTypeDeclSyntax.self) {
                result.ownershipPredicateShadows?.insert(associated.name.identifier?.name ?? associated.name.text)
            }
            if let alias = node.as(TypeAliasDeclSyntax.self) {
                result.typeAliases!.insert(([module] + scope + [alias.name.text]).joined(separator: "."))
            }
            if !scope.isEmpty {
                let names: [String]
                if let function = node.as(FunctionDeclSyntax.self) { names = [function.name.text] }
                else if node.is(InitializerDeclSyntax.self) { names = ["init"] }
                else if node.is(DeinitializerDeclSyntax.self) { names = ["deinit"] }
                else if node.is(SubscriptDeclSyntax.self) { names = ["subscript"] }
                else if let alias = node.as(TypeAliasDeclSyntax.self) { names = [alias.name.text] }
                else if let actor = node.as(ActorDeclSyntax.self) { names = [actor.name.text] }
                else if let cases = node.as(EnumCaseDeclSyntax.self) { names = cases.elements.map { $0.name.text } }
                else if let variable = node.as(VariableDeclSyntax.self) {
                    names = variable.bindings.compactMap { $0.pattern.as(IdentifierPatternSyntax.self)?.identifier.text }
                } else { names = [] }
                declaredMembers = Set(names.map(SDKTestHelperSyntax.canonicalName))
                result.dispatchMembers!.formUnion(names.map { scope.joined(separator: ".") + "." + $0 })
                let modifiers = node.as(FunctionDeclSyntax.self)?.modifiers
                    ?? node.as(InitializerDeclSyntax.self)?.modifiers
                    ?? node.as(VariableDeclSyntax.self)?.modifiers
                    ?? node.as(SubscriptDeclSyntax.self)?.modifiers
                if modifiers?.contains(where: {
                    $0.name.tokenKind == .keyword(.override) ||
                        node.is(InitializerDeclSyntax.self) && $0.name.tokenKind == .keyword(.required)
                }) == true {
                    result.dispatchOverrides!.formUnion(names.map { module + "." + scope.joined(separator: ".") + "." + $0 })
                }
            }
            let start = locations.location(for: node.positionAfterSkippingLeadingTrivia).line
            let end = locations.location(for: node.endPositionBeforeTrailingTrivia).line
            var defaultNames: [String: Set<String>] = [:]
            for token in node.tokens(viewMode: .sourceAccurate) where token.tokenKind == .pound {
                guard let macro = token.parent?.as(MacroExpansionExprSyntax.self),
                      macro.isDirectParameterDefault, locationNames.contains(macro.macroName.text) else { continue }
                defaultNames[defaultName(macro), default: []].insert(macro.macroName.text)
            }
            let defaults = Set(defaultNames.values.flatMap { $0 })
            let calls = callerInfo(node)
            let syntax = fingerprint(node)
            let values = locationValues(node)
            let semantic = SourceUnit.withLocations(values, syntax: syntax)
            var bodySupported = false, testingBodyCandidate = false, testingHelperBodyCandidate = false
            if kind == "storedInitializer" || kind == "computedGetter" { bodySupported = true }
            if let function = node.as(FunctionDeclSyntax.self) {
                // Optional, tuple and generic wrappers can hide an opaque result
                // whose inferred type changes callers without a surviving call edge.
                let hasOpaqueResult = function.signature.returnClause.map { containsOpaqueResult(Syntax($0.type)) } ?? false
                let attributes = function.attributes.compactMap { $0.as(AttributeSyntax.self)?.attributeName.trimmedDescription }
                let hasMacro = function.body?.tokens(viewMode: .sourceAccurate).contains { token in
                    guard token.tokenKind == .pound, let macro = token.parent?.as(MacroExpansionExprSyntax.self) else { return false }
                    return !locationNames.contains(macro.macroName.text) && macro.macroName.text != "function"
                } ?? false
                // Enclosing attached macros may synthesize other declarations
                // from this body, outside the body's direct dependency paths.
                var enclosing = node.parent
                var enclosingSupported = true, testingEnclosingSupported = true
                while let ancestor = enclosing {
                    let list = ancestor.as(ClassDeclSyntax.self)?.attributes
                        ?? ancestor.as(StructDeclSyntax.self)?.attributes
                        ?? ancestor.as(EnumDeclSyntax.self)?.attributes
                        ?? ancestor.as(ExtensionDeclSyntax.self)?.attributes
                        ?? ancestor.as(ProtocolDeclSyntax.self)?.attributes
                    if let list {
                        testingEnclosingSupported = testingEnclosingSupported && SwiftTestingSourceDeclarations.supportsEnclosingDeclaration(list)
                        enclosingSupported = enclosingSupported && list.allSatisfy {
                            $0.as(AttributeSyntax.self)?.attributeName.trimmedDescription == "MainActor"
                        }
                    }
                    enclosing = ancestor.parent
                }
                testingBodyCandidate = testingEnclosingSupported && !hasOpaqueResult &&
                    function.attributes.contains { $0.as(AttributeSyntax.self).map { SwiftTestingSourceDeclarations.matches($0, "Test") } == true } &&
                    function.body?.tokens(viewMode: .sourceAccurate).allSatisfy { token in
                        guard token.tokenKind == .pound else { return true }
                        guard let macro = token.parent?.as(MacroExpansionExprSyntax.self) else { return false }
                        return locationNames.contains(macro.macroName.text) || ["function", "expect", "require"].contains(macro.macroName.text)
                    } == true
                testingHelperBodyCandidate = testingEnclosingSupported && !hasOpaqueResult && hasMacro &&
                    attributes.count == function.attributes.count && attributes.allSatisfy { $0 == "MainActor" } &&
                    function.body?.tokens(viewMode: .sourceAccurate).allSatisfy { token in
                        guard token.tokenKind == .pound else { return true }
                        guard let macro = token.parent?.as(MacroExpansionExprSyntax.self) else { return false }
                        if ["expect", "require"].contains(macro.macroName.text) {
                            // Exit/throwing-test overloads can own generated
                            // registration or callback work outside this body.
                            // This helper contract covers ordinary expression
                            // assertions, not every SDK macro with this name.
                            return macro.arguments.first?.label == nil && macro.trailingClosure == nil &&
                                macro.additionalTrailingClosures.isEmpty
                        }
                        return locationNames.contains(macro.macroName.text) || macro.macroName.text == "function"
                    } == true
                bodySupported = enclosingSupported && attributes.count == function.attributes.count && attributes.allSatisfy { $0 == "MainActor" } &&
                    !hasOpaqueResult && !hasMacro
            }
            if let variable = node.as(VariableDeclSyntax.self) {
                var container = node.parent
                var knownContainer = true
                while let ancestor = container {
                    let attributes = ancestor.as(ClassDeclSyntax.self)?.attributes
                        ?? ancestor.as(StructDeclSyntax.self)?.attributes
                        ?? ancestor.as(EnumDeclSyntax.self)?.attributes
                        ?? ancestor.as(ExtensionDeclSyntax.self)?.attributes
                    if let attributes {
                        knownContainer = knownContainer && attributes.allSatisfy {
                            $0.as(AttributeSyntax.self)?.attributeName.trimmedDescription == "MainActor"
                        }
                    }
                    container = ancestor.parent
                }
                for binding in variable.bindings {
                    guard let name = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier.text else { continue }
                    let member = (scope + [SDKTestHelperSyntax.canonicalName(name)]).joined(separator: ".")
                    let literal = binding.initializer?.value.as(StringLiteralExprSyntax.self)
                    let safe = callerImportsSupported && !scope.isEmpty && variable.bindingSpecifier.text == "let" &&
                        variable.attributes.isEmpty && variable.modifiers.allSatisfy { ["private", "fileprivate", "internal"].contains($0.name.text) } &&
                        binding.typeAnnotation == nil && binding.accessorBlock == nil &&
                        literal?.segments.allSatisfy { $0.is(StringSegmentSyntax.self) } == true
                    result.literalStoredProperties![member] = (result.literalStoredProperties![member] ?? true) && safe
                    let boolean = callerImportsSupported && knownContainer && !scope.isEmpty &&
                        variable.attributes.isEmpty && variable.modifiers.allSatisfy { ["private", "fileprivate", "internal"].contains($0.name.text) } &&
                        binding.typeAnnotation == nil && binding.accessorBlock == nil &&
                        binding.initializer?.value.is(BooleanLiteralExprSyntax.self) == true
                    result.booleanStoredProperties![member] = (result.booleanStoredProperties![member] ?? true) && boolean
                }
            }
            let receiverCalls = SDKReceiverCallSyntax.evidence(in: node, locations: physicalLocations ? locations : nil, path: path)
            let testingScope = node.as(ActorDeclSyntax.self).map { scope + [$0.name.text] } ?? scope
            var registrations: [SwiftTestingSourceDeclarations.Arguments] = []
            var entryMetadata: SwiftTestingSourceDeclarations.Arguments?
            var suiteMetadata: SwiftTestingSourceDeclarations.Arguments?
            let testing = discovery.record(node, scope: testingScope, conditional: !branch.isEmpty, path: path,
                                          locations: locations, originalAttributes: originalAttributes) { owner, attributes, hasEagerInputs in
                let syntax = Syntax(attributes)
                // Preserve conditional membership inside opaque declarations
                // such as actors, whose members have no individual source unit.
                var conditions: [String] = []
                var ancestor = syntax.parent
                while let current = ancestor {
                    if let clause = current.as(IfConfigClauseSyntax.self),
                       let siblings = clause.parent?.as(IfConfigClauseListSyntax.self) {
                        for sibling in siblings {
                            conditions.append(fingerprint(Syntax(sibling.with(\.elements, nil))))
                            if sibling.id == clause.id { break }
                        }
                    }
                    ancestor = current.parent
                }
                let context = owner + conditions
                if hasEagerInputs {
                    let identity = SourceUnit.withLocations(context, syntax: compactFingerprint(syntax))
                    registrations.append(.init(identity: identity, locations: locationValues(syntax), calls: callerInfo(syntax).locations))
                }
                // Testing exposes the attached declaration's comments and source
                // bounds through Test.current even when its attribute has no arguments.
                guard let declaration = syntax.parent else { return }
                let trivia = declaration.leadingTrivia
                let firstComment = trivia.firstIndex { piece in
                    switch piece {
                    case .lineComment, .docLineComment, .blockComment, .docBlockComment: true
                    default: false
                    }
                }
                let comments = firstComment.map { Trivia(pieces: trivia[$0...]).description } ?? ""
                var positions = [declaration.positionAfterSkippingLeadingTrivia, declaration.endPositionBeforeTrailingTrivia]
                if let name = declaration.asProtocol(NamedDeclSyntax.self)?.name { positions.append(name.positionAfterSkippingLeadingTrivia) }
                for attribute in attributes.compactMap({ $0.as(AttributeSyntax.self) }) {
                    positions.append(attribute.atSign.positionAfterSkippingLeadingTrivia)
                    positions += attribute.attributeName.tokens(viewMode: .sourceAccurate).map(\.positionAfterSkippingLeadingTrivia)
                }
                // Testing emits physical bounds even under #sourceLocation.
                var bounds: [String] = []
                let dimensions = locationNames.sorted()
                for position in positions {
                    bounds.append("line:" + String(locations.location(for: position).line))
                    bounds.append("filePath:" + path)
                    for dimension in dimensions {
                        bounds.append(dimension + ":" + locationValue(dimension, locations.location(for: position)))
                    }
                }
                let metadata = SwiftTestingSourceDeclarations.Arguments(identity: SourceUnit.withLocations(context, syntax: comments),
                                                                       locations: bounds, calls: [:])
                if node.is(FunctionDeclSyntax.self) {
                    entryMetadata = metadata
                } else if originalAttributes != nil, SwiftTestingSourceDeclarations.hasSuiteOwner(attributes) {
                    suiteMetadata = metadata
                } else {
                    // Suite and opaque nested declarations lack a single entry owner.
                    registrations.append(metadata)
                }
            }
            func registrationInputs(_ attribute: String) -> SwiftTestingSourceDeclarations.RegistrationInputs? {
                SwiftTestingSourceDeclarations.registrationInputs(node, attribute: attribute, fingerprint: compactFingerprint) { expression in
                    .init(identity: compactFingerprint(expression), locations: locationValues(expression),
                          calls: callerInfo(expression, includeAllTokens: true).locations)
                }
            }
            let entryInputs = node.is(FunctionDeclSyntax.self) ? registrationInputs("Test") : nil
            var registrationDeclaration: String?
            if testingBodyCandidate {
                registrationDeclaration = SwiftTestingSourceDeclarations.registrationDeclaration(node, attribute: "Test", fingerprint: compactFingerprint)
            } else if suiteMetadata != nil, originalAttributes != nil, kind == "type" || kind == "extension" {
                // Members of these nominal headers have their own source units.
                // An enclosing macro could also derive declarations from the edit.
                var ancestor = originalAttributes?.parent?.parent
                while let current = ancestor {
                    if let group = current.asProtocol(DeclGroupSyntax.self),
                       !SwiftTestingSourceDeclarations.supportsEnclosingDeclaration(group.attributes) { break }
                    ancestor = current.parent
                }
                if ancestor == nil {
                    registrationDeclaration = SwiftTestingSourceDeclarations.registrationDeclaration(node, attribute: "Suite", fingerprint: compactFingerprint)
                }
            }
            var unit = SourceUnit(
                key: module + ":" + scope.joined(separator: ".") + ":" + fingerprint(header),
                fingerprint: semantic,
                kind: kind, scope: scope.joined(separator: "."),
                privateLocationDefaultScope: defaults.isEmpty ? nil : privateLocationDefaultScope,
                region: SourceRegion(path: path, startLine: start, endLine: end),
                conditionalBranch: branch.isEmpty ? nil : branch,
                syntaxFingerprint: semantic == syntax ? nil : syntax,
                headOnlyBodySupported: bodySupported,
                fileLocationValues: values.filter { !$0.hasPrefix("line:") && !$0.hasPrefix("column:") },
                locationDefaultKinds: defaults,
                locationDefaultNames: defaultNames, invocationNames: calls.names,
                callerLocations: calls.locations,
                privateTestHelper: node.as(FunctionDeclSyntax.self).flatMap {
                    PrivateTestHelperSyntax.prove($0, importsSupported: callerImportsSupported, references: identifiers[$0.name.identifier?.name ?? $0.name.text] ?? [], locations: locations)
                }, privateTestHelperBlocker: node.as(FunctionDeclSyntax.self).flatMap { PrivateTestHelperSyntax.unsupportedEffect($0, locations: locations) },
                independentAddedTestEntry: node.as(FunctionDeclSyntax.self).flatMap {
                    PrivateTestHelperSyntax.independentAddedEntry($0, references: identifiers[$0.name.identifier?.name ?? $0.name.text] ?? [])
                }, swiftTestingRole: testing.role, swiftTestingSuiteName: testing.suiteName,
                swiftTestingHasArguments: testing.hasArguments, swiftTestingArguments: registrations.isEmpty ? nil : registrations,
                swiftTestingMetadata: entryMetadata,
                swiftTestingRegistrationDeclaration: registrationDeclaration,
                swiftTestingEntryInputs: entryInputs, sdkTestHelper: node.as(FunctionDeclSyntax.self).flatMap(SDKTestHelperSyntax.prove),
                bodylessProtocolRequirement: PrivateTestHelperSyntax.bodylessProtocolRequirement(node),
                plainExtension: plainExtension,
                helperCallableName: node.as(FunctionDeclSyntax.self).map { $0.name.identifier?.name ?? $0.name.text },
                hasParameterizedTestName: node.as(FunctionDeclSyntax.self).flatMap {
                    $0.name.identifier?.name.hasPrefix("test") == true && !$0.signature.parameterClause.parameters.isEmpty ? true : nil
                },
                immediateOwnershipUses: node.as(FunctionDeclSyntax.self).flatMap { function in
                    HelperOwnershipRule.immediateUses(function, uses: identifiers[function.name.identifier?.name ?? function.name.text] ?? [],
                                                      trustedImports: callerImportsSupported)
                },
                helperReferenceSignature: node.as(FunctionDeclSyntax.self).flatMap { function in
                    function.signature.parameterClause.parameters.allSatisfy { $0.defaultValue == nil && $0.ellipsis == nil } ? SDKTestHelperSyntax.signature(function) : nil
                },
                helperCallerSupported: node.as(FunctionDeclSyntax.self).map(SDKTestHelperSyntax.callerSupported),
                helperBindingUses: HelperBindingUses(in: node),
                helperDeclaredMembers: declaredMembers,
                helperRegionEffectsComplete: regionEffectsComplete(node),
                helperInheritedTypes: (node.as(ClassDeclSyntax.self)?.inheritanceClause
                    ?? node.as(StructDeclSyntax.self)?.inheritanceClause
                    ?? node.as(EnumDeclSyntax.self)?.inheritanceClause
                    ?? node.as(ProtocolDeclSyntax.self)?.inheritanceClause
                    ?? node.as(ExtensionDeclSyntax.self)?.inheritanceClause)?.inheritedTypes.map { $0.type.trimmedDescription } ?? [],
                helperGenericRequirements: (node.as(ClassDeclSyntax.self)?.genericWhereClause
                    ?? node.as(StructDeclSyntax.self)?.genericWhereClause
                    ?? node.as(EnumDeclSyntax.self)?.genericWhereClause
                    ?? node.as(ProtocolDeclSyntax.self)?.genericWhereClause
                    ?? node.as(ExtensionDeclSyntax.self)?.genericWhereClause)?.requirements.map { $0.requirement.trimmedDescription } ?? [],
                helperStoredInitializer: node.as(VariableDeclSyntax.self)?.bindings.contains { $0.initializer != nil } ?? false,
                helperEnumCaseWithoutDefaults: node.as(EnumCaseDeclSyntax.self).map { declaration in
                    declaration.elements.allSatisfy { element in
                        element.parameterClause?.parameters.allSatisfy { $0.defaultValue == nil } ?? true
                    }
                },
                helperEnumCaseValueArguments: node.as(EnumCaseDeclSyntax.self).map { declaration in
                    declaration.elements.allSatisfy { element in
                        element.parameterClause?.parameters.allSatisfy { parameter in
                            SDKReceiverContracts.typeNames(parameter.type.trimmedDescription)?.allSatisfy { name in
                                SDKReceiverContracts.valueTypes.contains(name) ||
                                    name.hasPrefix("Swift.") && SDKReceiverContracts.valueTypes.contains(String(name.dropFirst(6)))
                            } == true
                        } ?? true
                    }
                },
                receiverCallShapes: receiverCalls.shapes,
                receiverCallSites: physicalLocations ? receiverCalls.sites : nil,
                receiverImportsSupported: callerImportsSupported,
                receiverUnsupportedImports: unsupportedCallerImports,
                receiverValueType: node.is(StructDeclSyntax.self) || node.is(EnumDeclSyntax.self),
                subscriptAcceptsSingleUnlabeledArgument: node.as(SubscriptDeclSyntax.self).map { declaration in
                    let parameters = Array(declaration.parameterClause.parameters)
                    return parameters.indices.contains { i in
                        let parameter = parameters[i]
                        let label = parameter.secondName == nil ? "_" : SDKTestHelperSyntax.canonicalName(parameter.firstName.text)
                        return label == "_" && parameters.indices.allSatisfy { j in
                            i == j || parameters[j].defaultValue != nil || parameters[j].ellipsis != nil
                        }
                    }
                })
            let builderOffsets = builderBodies.locations(in: node)
            unit.builderLocations = builderOffsets.isEmpty ? [:] : locationDigest(builderOffsets)
            if suiteMetadata != nil, registrationDeclaration != nil { unit.swiftTestingSuiteInputs = registrationInputs("Suite") }
            unit.swiftTestingSuiteMetadata = suiteMetadata
            unit.swiftTestingBodyCandidate = (entryInputs?.bare == true && testingBodyCandidate) || testingHelperBodyCandidate ? true : nil
            unit.hasInlineBody = node.tokens(viewMode: .sourceAccurate).contains(where: { token in
                token.tokenKind == .atSign && token.parent?.as(AttributeSyntax.self)?.canInlineBody == true
            }) ? true : nil
            if let function = node.as(FunctionDeclSyntax.self), scope.isEmpty, branch.isEmpty,
               let name = function.name.identifier?.name {
                if unit.hasInlineBody == true, identifiers[name]?.count == 1,
                   function.modifiers.allSatisfy({ ["private", "fileprivate", "internal"].contains($0.name.text) }),
                   function.attributes.allSatisfy({ element in
                       guard let name = element.as(AttributeSyntax.self)?.inlineAttributeName else { return false }
                       return name != "_alwaysEmitIntoClient"
                   }) {
                    unit.fileUnreferencedInlineName = name
                    if function.modifiers.contains(where: { ["private", "fileprivate"].contains($0.name.text) }) {
                        if onlyCompilerAttributes { unit.fileProvesUnusedInline = true }
                        else if hasTestAttribute { unit.filePrivateInlineWithTests = true }
                    }
                }
                // A separate function-value use could account for a surviving
                // SIL reference after a different call with the same name inlined.
                if bodySupported && calls.direct {
                    var seen = Set<String>()
                    let unique = function.tokens(viewMode: .sourceAccurate).allSatisfy { token in
                        guard let name = token.identifier?.name, calls.names.contains(name) else { return true }
                        return seen.insert(name).inserted
                    }
                    unit.hasOnlyDirectSourceCalls = unique ? true : nil
                }
            }
            unit.helperCallerStatementSignatures = node.as(FunctionDeclSyntax.self).flatMap { function in
                guard let body = function.body,
                      !body.tokens(viewMode: .sourceAccurate).contains(where: { token in
                          guard let declaration = token.parent?.as(DeclSyntax.self) else { return false }
                          return !declaration.is(VariableDeclSyntax.self)
                      }) else { return nil }
                return body.statements.map { fingerprint(Syntax($0.item)) }
            }
            if let observation = XCTestSourceFileAccess.fileObservation(node, values: unit.fileLocationValues ?? [], locations: locations,
                    predicateSubjects: result.ownershipPredicateAudit?.unverifiedPredicateSubjectOffsets ?? []) {
                result.ownershipFileObservations?.append(unit.region)
                if physicalLocations {
                    if !observation.appends.isEmpty { unit.fileObservationAppendSites = observation.appends }
                    if !observation.arrayTypes.isEmpty { unit.fileObservationArrayTypeSites = observation.arrayTypes }
                    if !observation.initializers.isEmpty { unit.fileObservationInitializerSites = observation.initializers }
                }
            }
            result.units.append(unit)
        }
        func walk(_ node: Syntax, scope: [String]) {
            let enclosingDefaultScope = privateLocationDefaultScope
            if enclosingDefaultScope == nil {
                privateLocationDefaultScope = privateDefaults?.scope(for: node, in: scope)
            }
            defer { privateLocationDefaultScope = enclosingDefaultScope }
            if let item = node.as(CodeBlockItemSyntax.self), !item.item.is(DeclSyntax.self) {
                add(node, header: node, kind: "topLevel", scope: scope)
            } else if let value = node.as(IfConfigDeclSyntax.self) {
                let header = Syntax(value.with(\.clauses, IfConfigClauseListSyntax(value.clauses.map { $0.with(\.elements, nil) })))
                add(header, header: header, kind: "configuration", scope: scope)
                let enclosing = branch
                var clauses = ""
                for clause in value.clauses {
                    // An #elseif or #else depends on every preceding condition.
                    let condition = fingerprint(Syntax(clause.with(\.elements, nil)))
                    clauses += "\(condition.utf8.count):" + condition
                    branch = enclosing + "[\(clauses)]"
                    if let elements = clause.elements { walk(Syntax(elements), scope: scope) }
                }
                branch = enclosing
            } else if let value = node.as(ClassDeclSyntax.self) {
                let names = scope + [value.name.text]
                let className = (scope + [value.name.identifier?.name ?? value.name.text]).joined(separator: ".")
                result.classFinality![className] = (result.classFinality![className] ?? true) && value.modifiers.contains { $0.name.text == "final" }
                if scope.isEmpty, let parent = PrivateTestHelperSyntax.safeSuperclass(value) {
                    result.helperSafeClasses![module + "." + value.name.text] = parent
                }
                let header = Syntax(value.with(\.memberBlock.members, MemberBlockItemListSyntax([])))
                add(header, header: header, kind: "type", scope: names, originalAttributes: value.attributes)
                result.inheritance[module + "." + names.joined(separator: "."), default: []] += value.inheritanceClause?.inheritedTypes.map { $0.type.trimmedDescription } ?? []
                result.superclasses![module + "." + names.joined(separator: "."), default: []] += value.inheritanceClause?.inheritedTypes.first.map { [$0.type.trimmedDescription] } ?? []
                for member in value.memberBlock.members { walk(Syntax(member.decl), scope: names) }
            } else if let value = node.as(ProtocolDeclSyntax.self) {
                let names = scope + [value.name.text]
                let header = Syntax(value.with(\.memberBlock.members, MemberBlockItemListSyntax([])))
                add(header, header: header, kind: "type", scope: names, originalAttributes: value.attributes)
                for member in value.memberBlock.members { walk(Syntax(member.decl), scope: names) }
            } else if let value = node.as(StructDeclSyntax.self) {
                let names = scope + [value.name.text]
                let header = Syntax(value.with(\.memberBlock.members, MemberBlockItemListSyntax([])))
                add(header, header: header, kind: "type", scope: names, originalAttributes: value.attributes)
                for member in value.memberBlock.members { walk(Syntax(member.decl), scope: names) }
            } else if let value = node.as(EnumDeclSyntax.self) {
                let names = scope + [value.name.text]
                let header = Syntax(value.with(\.memberBlock.members, MemberBlockItemListSyntax([])))
                add(header, header: header, kind: "type", scope: names, originalAttributes: value.attributes)
                for member in value.memberBlock.members { walk(Syntax(member.decl), scope: names) }
            } else if let value = node.as(ExtensionDeclSyntax.self) {
                let names = [value.extendedType.trimmedDescription]
                let header = Syntax(value.with(\.memberBlock.members, MemberBlockItemListSyntax([])))
                add(header, header: header, kind: "extension", scope: names, originalAttributes: value.attributes, plainExtension: PrivateTestHelperSyntax.isPlainExtension(value))
                for member in value.memberBlock.members { walk(Syntax(member.decl), scope: names) }
            } else if let value = node.as(FunctionDeclSyntax.self) {
                add(node, header: Syntax(value.with(\.body, nil)), kind: "function", scope: scope)
            } else if let value = node.as(VariableDeclSyntax.self),
                      let header = StoredInitializerSyntax.header(value, scope: scope) {
                add(node, header: Syntax(header), kind: "storedInitializer", scope: scope)
            } else if let value = node.as(VariableDeclSyntax.self),
                      let header = ComputedGetterSyntax.header(value, scope: scope) {
                add(node, header: Syntax(header), kind: "computedGetter", scope: scope)
            } else if node.is(InitializerDeclSyntax.self) || node.is(DeinitializerDeclSyntax.self) || node.is(VariableDeclSyntax.self) || node.is(SubscriptDeclSyntax.self) {
                add(node, header: node, kind: "state", scope: scope)
            } else if let imported = node.as(ImportDeclSyntax.self) {
                if imported.importKindSpecifier != nil, let name = imported.path.last?.name {
                    recordBinding(name, .unresolved, fileOnly: !imported.attributes.contains {
                        $0.as(AttributeSyntax.self)?.attributeName.trimmedDescription == "_exported"
                    })
                }
                if imported.attributes.contains(where: { $0.as(AttributeSyntax.self)?.attributeName.trimmedDescription == "_exported" }),
                   !SDKTestHelperSyntax.trustedModules.contains(imported.path.trimmedDescription) {
                    result.sdkHelperNamesUnshadowed = false
                    result.helperNamesUnshadowed = false
                }
                add(node, header: node, kind: "import", scope: scope)
            } else if node.is(DeclSyntax.self) && !node.is(IfConfigDeclSyntax.self) {
                add(node, header: node, kind: "declaration", scope: scope)
            } else {
                for child in node.children(viewMode: .sourceAccurate) { walk(child, scope: scope) }
            }
        }
        walk(Syntax(tree), scope: [])
        result.swiftTestingDeclarations = discovery
        return result
    }
}

extension MacroExpansionExprSyntax {
    static let callerLocationNames: Set<String> = ["line", "column", "file", "fileID", "filePath"]

    var isDirectParameterDefault: Bool {
        parent?.is(InitializerClauseSyntax.self) == true &&
            (parent?.parent?.is(FunctionParameterSyntax.self) == true || parent?.parent?.is(EnumCaseParameterSyntax.self) == true)
    }
}
