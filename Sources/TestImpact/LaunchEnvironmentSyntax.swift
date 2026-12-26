// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import SwiftSyntax

/// A compiler-bound SDK dictionary removal is distinct from an unobserved
/// default or an unknown expression. The latter two never establish absence.
enum LaunchEnvironmentValue: Hashable, Sendable, Comparable, ExpressibleByStringLiteral {
    case text(String), absent

    init(stringLiteral value: String) { self = .text(value) }
    var key: String {
        switch self { case .text(let value): return "text:" + value; case .absent: return "absent" }
    }
    var compilerValue: SILBranchReferences.Value {
        switch self { case .text(let value): return .some(.text(value)); case .absent: return .none }
    }
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.key < rhs.key }
}

/// Native source evidence, paired with the exact SDK operations by the review
/// layer. An unmodified key is unknown; an explicit SDK removal proves absence.
enum LaunchEnvironmentSyntax {
    static func inputSites(in tree: SourceFileSyntax, locations: SourceLocationConverter) -> [UInt64: String] {
        var result: [UInt64: String] = [:]
        for token in tree.tokens(viewMode: .sourceAccurate) where token.identifier?.name == "ProcessInfo" {
            guard let reference = token.parent?.as(DeclReferenceExprSyntax.self),
                  let process = reference.parent?.as(MemberAccessExprSyntax.self), process.base?.id == reference.id,
                  process.declName.baseName.identifier?.name == "processInfo",
                  let environment = process.parent?.as(MemberAccessExprSyntax.self), environment.base?.id == process.id,
                  environment.declName.baseName.identifier?.name == "environment",
                  environment.parent?.is(SubscriptCallExprSyntax.self) == true else { continue }
            for (item, role) in [(token, "type"), (process.declName.baseName, "process"), (environment.declName.baseName, "environment")] {
                let point = locations.location(for: item.positionAfterSkippingLeadingTrivia)
                guard point.line > 0, point.column > 0, let line = UInt32(exactly: point.line), let column = UInt32(exactly: point.column) else { continue }
                result[UInt64(line) << 32 | UInt64(column)] = role
            }
        }
        return result
    }

    static let inputUSRs: [String: Set<String>] = ["type": ["c:objc(cs)NSProcessInfo"],
        "process": ["c:objc(cs)NSProcessInfo(cpy)processInfo", "c:objc(cs)NSProcessInfo(cm)processInfo"],
        "environment": ["c:objc(cs)NSProcessInfo(py)environment", "c:objc(cs)NSProcessInfo(im)environment"]]

    static let launchUSRs: [String: Set<String>] = ["launch": ["c:objc(cs)XCUIApplication(im)launch"],
        "launchEnvironment": ["c:objc(cs)XCUIApplication(py)launchEnvironment", "c:objc(cs)XCUIApplication(im)launchEnvironment", "c:objc(cs)XCUIApplication(im)setLaunchEnvironment:"]]

    static func binds(_ observed: Set<String>?, to allowed: Set<String>?) -> Bool {
        guard let observed, !observed.isEmpty, let allowed else { return false }
        return observed.isSubset(of: allowed)
    }

    static func launchSites(in tree: SourceFileSyntax, locations: SourceLocationConverter) -> [UInt64: String] {
        var result: [UInt64: String] = [:]
        for token in tree.tokens(viewMode: .sourceAccurate) {
            guard let name = token.identifier?.name, launchUSRs[name] != nil,
                  token.parent?.as(DeclReferenceExprSyntax.self)?.parent?.is(MemberAccessExprSyntax.self) == true else { continue }
            let point = locations.location(for: token.positionAfterSkippingLeadingTrivia)
            guard point.line > 0, point.column > 0, let line = UInt32(exactly: point.line), let column = UInt32(exactly: point.column) else { continue }
            result[UInt64(line) << 32 | UInt64(column)] = name
        }
        return result
    }

    static func sdkInputIsBound(_ snapshot: SwiftSourceSnapshot, in tree: SourceFileSyntax,
                               path: String) -> Bool {
        let points = inputSites(in: tree, locations: .init(fileName: path, tree: tree))
        guard !points.isEmpty, let bindings = snapshot.indexedEnvironmentInputs else { return false }
        return points.allSatisfy { binds(bindings[$0.key], to: inputUSRs[$0.value]) }
    }

    struct Proof: Equatable, Sendable {
        var launches: [String: LaunchEnvironmentValue]
        var environmentSites: Set<String>
    }

    static func literal(_ expression: ExprSyntax) -> String? {
        guard let string = expression.as(StringLiteralExprSyntax.self),
              string.segments.count == 1, let segment = string.segments.first?.as(StringSegmentSyntax.self),
              string.openingPounds == nil, string.openingQuote.tokenKind == .stringQuote,
              !segment.content.text.contains("\\") else { return nil }
        return segment.content.text
    }

    private static func name(_ expression: ExprSyntax?) -> String? {
        expression?.as(DeclReferenceExprSyntax.self)?.baseName.identifier?.name
    }

    /// Return every access to launchEnvironment. Restricting a lookup to a
    /// different literal key is safe; a copied dictionary, interpolation,
    /// alias, method value or whole-dictionary write is unbounded here.
    static func environmentAccesses(_ node: Syntax, key: String, locations: SourceLocationConverter,
                                    path: String) -> (sites: Set<String>, writes: [String: LaunchEnvironmentValue?], compilerSites: [String: Set<String>])? {
        var sites = Set<String>(), writes: [String: LaunchEnvironmentValue?] = [:]
        var compilerSites: [String: Set<String>] = [:]
        for token in node.tokens(viewMode: .sourceAccurate) where token.identifier?.name == "launchEnvironment" {
            guard let reference = token.parent?.as(DeclReferenceExprSyntax.self),
                  let member = reference.parent?.as(MemberAccessExprSyntax.self),
                  let subscriptCall = member.parent?.as(SubscriptCallExprSyntax.self),
                  subscriptCall.calledExpression.id == member.id, subscriptCall.arguments.count == 1,
                  let argument = subscriptCall.arguments.first, argument.label == nil,
                  let accessedKey = literal(argument.expression) else { return nil }
            let point = SDKReceiverCallSyntax.point(for: token, locations: locations, path: path)
            sites.insert(point)
            let sequence = subscriptCall.parent?.as(ExprListSyntax.self)?.parent?.as(SequenceExprSyntax.self)
            let expression = sequence?.elements.first?.id == subscriptCall.id ? sequence.map(Syntax.init) : nil
            compilerSites[point] = Set((expression ?? Syntax(subscriptCall)).tokens(viewMode: .sourceAccurate).map {
                SDKReceiverCallSyntax.point(for: $0, locations: locations, path: path)
            })
            guard accessedKey == key else { continue }
            guard let sequence, sequence.elements.count == 3,
                  sequence.elements.first?.id == subscriptCall.id,
                  sequence.elements.dropFirst().first?.is(AssignmentExprSyntax.self) == true,
                  let value = sequence.elements.last else { return nil }
            // XCUIApplication exposes the environment Xcode passes to the app,
            // rather than Process's inherited-environment override API. Its
            // documented removal operation clears a configured key. The review
            // must authenticate the SDK access before using this source fact.
            writes[point] = .some(value.is(NilLiteralExprSyntax.self) ? .absent : literal(value).map(LaunchEnvironmentValue.text))
        }
        return (sites, writes, compilerSites)
    }

    static func inspect(_ body: CodeBlockSyntax, key: String, locations: SourceLocationConverter,
                        path: String) -> Proof? {
        guard let accesses = environmentAccesses(Syntax(body), key: key, locations: locations, path: path) else { return nil }
        var values: [String: LaunchEnvironmentValue] = [:], immutable = Set<String>()
        var applications = Set<String>()
        var handledWrites = Set<String>(), handledLaunches = Set<String>(), launches: [String: LaunchEnvironmentValue] = [:]
        // Every launch must appear as a direct statement whose preceding
        // assignments dominate it. Nested control flow cannot silently become
        // an unconditional launch or an unconditional override.
        for statement in body.statements {
            if let variable = statement.item.as(VariableDeclSyntax.self) {
                for binding in variable.bindings {
                    guard let identifier = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier.identifier?.name else { continue }
                    if variable.bindingSpecifier.tokenKind == .keyword(.let) { immutable.insert(identifier) }
                    if let initial = binding.initializer?.value, let alias = name(initial), immutable.contains(alias) {
                        // A second name may alias the same application. Do not
                        // let assignments through one name leave stale facts.
                        return nil
                    }
                }
                continue
            }
            guard let expression = statement.item.as(ExprSyntax.self) else { continue }
            if let sequence = expression.as(SequenceExprSyntax.self), sequence.elements.count == 3,
               let left = sequence.elements.first?.as(SubscriptCallExprSyntax.self),
               let member = left.calledExpression.as(MemberAccessExprSyntax.self),
               member.declName.baseName.identifier?.name == "launchEnvironment",
               let receiver = name(member.base), immutable.contains(receiver) {
                let point = SDKReceiverCallSyntax.point(for: member.declName.baseName, locations: locations, path: path)
                if let write = accesses.writes[point] {
                    handledWrites.insert(point)
                    // Updating an app's key invalidates facts about any other
                    // app variable whose distinct object identity is unproven.
                    values = [:]
                    if let write { values[receiver] = write }
                }
            }
            if let call = expression.as(FunctionCallExprSyntax.self), call.arguments.isEmpty, call.trailingClosure == nil,
               let member = call.calledExpression.as(MemberAccessExprSyntax.self), member.declName.baseName.identifier?.name == "launch",
               let receiver = name(member.base), immutable.contains(receiver), let value = values[receiver] {
                let point = SDKReceiverCallSyntax.point(for: member.declName.baseName, locations: locations, path: path)
                launches[point] = value; handledLaunches.insert(point)
                applications.insert(receiver)
            }
        }
        let allLaunches = Set(body.tokens(viewMode: .sourceAccurate).compactMap { token -> String? in
            guard token.identifier?.name == "launch", token.parent?.is(DeclReferenceExprSyntax.self) == true else { return nil }
            return SDKReceiverCallSyntax.point(for: token, locations: locations, path: path)
        })
        guard !launches.isEmpty, allLaunches == handledLaunches, Set(accesses.writes.keys) == handledWrites else { return nil }
        for token in body.tokens(viewMode: .sourceAccurate) where token.identifier.map({ applications.contains($0.name) }) == true {
            if token.parent?.is(IdentifierPatternSyntax.self) == true { continue }
            guard let reference = token.parent?.as(DeclReferenceExprSyntax.self),
                  let member = reference.parent?.as(MemberAccessExprSyntax.self), member.base?.id == reference.id else { return nil }
            // Dynamic Objective-C entry points can invoke a launch or mutate
            // launchEnvironment without a corresponding native SDK call site.
            if ["perform", "setValue", "setValuesForKeys", "value", "method", "forwardInvocation"].contains(member.declName.baseName.text) { return nil }
        }
        return Proof(launches: launches, environmentSites: accesses.sites)
    }

    static func immutableInput(_ tree: SourceFileSyntax, declaration: String, key: String) -> Bool {
        let parts = declaration.split(separator: ".").map(String.init)
        guard parts.count == 2 else { return false }
        let types = tree.statements.compactMap { $0.item.as(EnumDeclSyntax.self) }.filter { $0.name.identifier?.name == parts[0] }
        guard types.count == 1, let type = types.first, type.attributes.isEmpty, type.genericParameterClause == nil else { return false }
        let properties = type.memberBlock.members.compactMap { $0.decl.as(VariableDeclSyntax.self) }.filter {
            $0.bindings.contains { $0.pattern.as(IdentifierPatternSyntax.self)?.identifier.identifier?.name == parts[1] }
        }
        guard properties.count == 1, let property = properties.first, property.attributes.isEmpty,
              property.bindingSpecifier.tokenKind == .keyword(.let), property.modifiers.contains(where: { $0.name.tokenKind == .keyword(.static) }),
              property.bindings.count == 1, let binding = property.bindings.first,
              binding.accessorBlock == nil, binding.typeAnnotation == nil,
              let subscriptCall = binding.initializer?.value.as(SubscriptCallExprSyntax.self), subscriptCall.arguments.count == 1,
              let argument = subscriptCall.arguments.first, argument.label == nil, literal(argument.expression) == key,
              let environment = subscriptCall.calledExpression.as(MemberAccessExprSyntax.self), environment.declName.baseName.identifier?.name == "environment",
              let process = environment.base?.as(MemberAccessExprSyntax.self), process.declName.baseName.identifier?.name == "processInfo",
              name(process.base) == "ProcessInfo" else { return false }
        return true
    }
}
