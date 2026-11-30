// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import SwiftSyntax

extension XCTestPredicateDispatch {
    /// A projected predicate must come from an immutable memberwise initializer.
    /// Check every runner file, including files that only take an initializer reference.
    struct RecordInputs: Codable, Sendable {
        var memberwiseRecords: Set<String> = []
        var uniqueStructs: Set<String>? = []
        var initializerBindings: Set<String> = []
        var unknownInitializer = false

        init(tree: SourceFileSyntax, identifiers: [String: [TokenSyntax]]) {
            for item in tree.statements {
                guard let structure = item.item.as(StructDeclSyntax.self), let name = structure.name.identifier?.name,
                      identifiers[name]?.filter(PrivateTestHelperSyntax.shadowsReservedName).map(\.id) == [structure.name.id] else { continue }
                uniqueStructs?.insert(name)
            }
            for (name, tokens) in identifiers {
                if tokens.allSatisfy({ Self.isRecordUse($0) || $0.parent?.as(StructDeclSyntax.self)?.name.id == $0.id }) {
                    memberwiseRecords.insert(name)
                }
            }
            for token in tree.tokens(viewMode: .sourceAccurate) where token.text == "init" {
                guard let reference = token.parent?.as(DeclReferenceExprSyntax.self),
                      let access = reference.parent?.as(MemberAccessExprSyntax.self) else { continue }
                if reference.argumentNames == nil, let call = access.parent?.as(FunctionCallExprSyntax.self), call.calledExpression.id == access.id { continue }
                // The synthesized record initializer has two mandatory fields.
                // A differently labelled reference or a nullary function binding
                // cannot carry that initializer, regardless of its result type.
                if let labels = reference.argumentNames?.arguments,
                   !Set(labels.map { $0.name.identifier?.name }).isSuperset(of: ["element", "predicate"]) { continue }
                if let initializer = access.parent?.as(InitializerClauseSyntax.self),
                   let binding = initializer.parent?.as(PatternBindingSyntax.self),
                   binding.typeAnnotation?.type.as(FunctionTypeSyntax.self)?.parameters.isEmpty == true { continue }
                guard let type = access.base?.trimmedDescription, scalarTypes.contains(type),
                      SDKTestHelperSyntax.callerImportsSupported(tree) else {
                    unknownInitializer = true
                    break
                }
                initializerBindings.insert(type)
            }
        }

        // These positions consume a value of the record type. An extension,
        // conformance, alias or metatype could introduce a different constructor.
        private static func isRecordUse(_ token: TokenSyntax) -> Bool {
            if let reference = token.parent?.as(DeclReferenceExprSyntax.self), reference.argumentNames == nil,
               let call = reference.parent?.as(FunctionCallExprSyntax.self), call.calledExpression.id == reference.id {
                let labels = Set(call.arguments.compactMap { $0.label?.identifier?.name })
                return labels.isSuperset(of: ["element", "predicate"])
            }
            guard let type = token.parent?.as(IdentifierTypeSyntax.self),
                  let array = type.parent?.as(ArrayTypeSyntax.self), array.element.id == type.id else { return false }
            if let annotation = array.parent?.as(TypeAnnotationSyntax.self) {
                return annotation.parent?.is(PatternBindingSyntax.self) == true
            }
            return array.parent?.is(FunctionParameterSyntax.self) == true
        }
    }

    // Only a simple nominal constructor can be disambiguated across files.
    // Contextual .init and dynamic metatypes can still construct the record.
    static func constructorName(_ call: FunctionCallExprSyntax) -> String? {
        let member = call.calledExpression.as(MemberAccessExprSyntax.self)
        let type = member?.declName.baseName.text == "init" ? member?.base : call.calledExpression
        return type?.as(DeclReferenceExprSyntax.self)?.baseName.identifier?.name
    }

    static func verifiedRecordInputs(in sources: [String: SwiftSourceSnapshot], keys: Set<String>,
                                     implicitImports: [String: Set<String>]?) -> Bool {
        let records = Set(keys.flatMap { sources[$0]?.ownershipPredicateAudit?.evaluatesRecords ?? [] })
        guard !records.isEmpty else { return true }
        var bindings = Set<String>()
        for key in keys {
            guard let source = sources[key] else { continue }
            guard let uses = source.predicateRecordInputs, !uses.unknownInitializer,
                  source.ownershipPredicateAudit?.hasOpaqueRecordInput != true,
                  let names = source.identifierNames, records.intersection(names).isSubset(of: uses.memberwiseRecords) else { return false }
            let module = String(key.prefix { $0 != ":" })
            var constructors = source.ownershipPredicateAudit?.recordConstructorNames ?? []
            for call in source.ownershipPredicateAudit?.namedRecordInputs ?? [] {
                guard !records.contains(call.name), implicitImports?[module]?.isSubset(of: SDKTestHelperSyntax.trustedCallerModules) == true else { return false }
                if !call.isOrdinaryFunction(module: module, in: sources, runnerKeys: keys) { constructors.insert(call.name) }
            }
            for name in constructors {
                guard !records.contains(name), implicitImports?[module]?.isSubset(of: SDKTestHelperSyntax.trustedCallerModules) == true else { return false }
                let declaringFiles = keys.filter { key in
                    guard let file = sources[key], file.identifierNames?.contains(name) != false else { return false }
                    return file.ownershipDeclaredNames?.contains(name) != false
                }
                guard declaringFiles.count == 1, let key = declaringFiles.first, key.hasPrefix(module + ":"),
                      sources[key]?.predicateRecordInputs?.uniqueStructs?.contains(name) == true else { return false }
            }
            bindings.formUnion(uses.initializerBindings)
        }
        return keys.allSatisfy { key in
            guard let source = sources[key], let names = source.identifierNames else { return sources[key] == nil }
            return bindings.isDisjoint(with: source.ownershipPredicateShadows ?? names)
        }
    }
}
