// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import SwiftSyntax

/// These declarations describe how data may be observed, never which tests to select.
/// One endpoint must match the reviewed source inventory. The opposite endpoint
/// may substitute one plain token at the same syntax site and nothing else.
public struct ReviewedLiteralInputs: Codable, Equatable, Sendable {
    public struct Rule: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, Sendable {
            case testDiagnostic, scopeDiagnostic, privateCounter, launchFixture
        }
        public var kind: Kind
        public var target: String
        public var source: String?
        public var owner: String?
        public var member: String?
        public var mode: String?
        public var argument: String?
        public var rationale: String
    }
    public var sourceDigest: String
    public var rules: [Rule]

    func validate(in mappings: UIFeatureMappings) throws {
        guard mappings.version == 3, mappings.runtimeDependencyPolicy == .declared,
              mappings.sourceLocationPolicy == .diagnosticLineColumn,
              sourceDigest.utf8.count == 64, sourceDigest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              !rules.isEmpty else { throw ImpactError("Invalid reviewed source inventory or policy") }
        var seen = Set<[String]>()
        for rule in rules {
            let names = [rule.owner, rule.member]
            let fixture = rule.kind == .launchFixture
            guard !rule.target.isEmpty, !rule.target.contains("/"), !rule.target.contains("*"),
                  !rule.rationale.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  seen.insert([rule.target, rule.kind.rawValue, rule.source ?? "", rule.owner ?? "", rule.member ?? ""]).inserted,
                  fixture == (rule.mode != nil), fixture == (rule.argument != nil) else {
                throw ImpactError("Invalid or duplicate literal rule for " + rule.target)
            }
            if rule.kind == .testDiagnostic {
                guard names.allSatisfy({ $0 == nil }), rule.source == nil else { throw ImpactError("Entry diagnostics are target-wide") }
                continue
            }
            guard let path = rule.source, path.hasSuffix(".swift"), !path.contains("*"), !path.contains("\\"),
                  path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
                  names.allSatisfy({ $0?.isValidSwiftIdentifier(for: .memberAccess) == true }) else {
                throw ImpactError("Expected a concrete Swift source, owner and member")
            }
            if fixture {
                guard rule.mode?.isValidSwiftIdentifier(for: .memberAccess) == true,
                      rule.argument?.isValidSwiftIdentifier(for: .memberAccess) == true,
                      mappings.launchEnvironmentRules?.filter({ $0.applicationTarget == rule.target }).count == 1 else {
                    throw ImpactError("Fixture literals require a unique launch environment binding, mode and argument")
                }
            }
        }
    }

    static func digest(_ blobs: [String: String]) -> String {
        let extensions: Set<String> = ["swift","m","mm","c","cc","cpp","h","hpp","modulemap","pch",
            "pbxproj","xcproj","plist","entitlements","xcscheme","xcconfig","xctestplan","resolved","xcfilelist"]
        let paths = blobs.keys.filter { extensions.contains(($0 as NSString).pathExtension.lowercased()) }
        var data = Data()
        for path in paths.sorted(by: { $0.utf8.lexicographicallyPrecedes($1.utf8) }) {
            data.append(contentsOf: path.utf8)
            data.append(0)
            data.append(contentsOf: (blobs[path] ?? "").utf8)
            data.append(10)
        }
        return XcodeGraphCache.digest(data)
    }
}

public struct LiteralInputDecision: Codable, Sendable {
    public var path: String
    public var status: String
    public var reason: String
    public var kind: ReviewedLiteralInputs.Rule.Kind?
    public var consumers: [String]
    public var sourceDigest: String
}

private extension SyntaxProtocol {
    func enclosing<T: SyntaxProtocol>(_ type: T.Type) -> T? {
        var node = parent
        while let current = node {
            if let value = current.as(type) { return value }
            node = current.parent
        }
        return nil
    }
    var spellings: [String] { tokens(viewMode: .sourceAccurate).map(\.text) }
}

enum LiteralSyntax {
    /// Compare bytes around the sole changed token, including trivia and
    /// directives. Reject interpolation, multiline/raw strings, escapes, parser
    /// recovery and implicit conversions between different literal kinds.
    static func changedToken(_ before: SourceFileSyntax, _ after: SourceFileSyntax) throws -> TokenSyntax {
        let left = Array(before.tokens(viewMode: .sourceAccurate))
        let right = Array(after.tokens(viewMode: .sourceAccurate))
        guard !before.hasError, !after.hasError, left.count == right.count else { throw ImpactError("Changed syntax structure") }
        var edit: TokenSyntax?
        for (a,b) in zip(left,right) where !a.description.utf8.elementsEqual(b.description.utf8) {
            guard edit == nil, a.leadingTrivia.description == b.leadingTrivia.description,
                  a.trailingTrivia.description == b.trailingTrivia.description,
                  !a.text.utf8.elementsEqual(b.text.utf8) else { throw ImpactError("Multiple changes or changed trivia") }
            switch (a.tokenKind, b.tokenKind) {
            case (.stringSegment, .stringSegment):
                for token in [a,b] {
                    guard let literal = token.enclosing(StringLiteralExprSyntax.self), literal.openingPounds == nil,
                          literal.segments.count == 1, literal.openingQuote.text == "\"",
                          !token.text.contains("\\"), !token.text.isEmpty else { throw ImpactError("Unreviewed string form") }
                }
            case (.integerLiteral, .integerLiteral):
                guard [a,b].allSatisfy({ UInt16($0.text) != nil && $0.text.utf8.allSatisfy { (48...57).contains($0) } })
                else { throw ImpactError("Expected small nonnegative integer seeds") }
            default: throw ImpactError("Not an isolated plain literal")
            }
            edit = b
        }
        guard let edit else { throw ImpactError("Missing literal change") }
        return edit
    }

    static func diagnostic(_ token: TokenSyntax) -> FunctionDeclSyntax? {
        guard let literal = token.enclosing(StringLiteralExprSyntax.self),
              let argument = literal.parent?.as(LabeledExprSyntax.self), argument.label == nil,
              let macro = argument.parent?.parent?.as(MacroExpansionExprSyntax.self),
              macro.macroName.text == "expect", macro.arguments.count == 2,
              macro.arguments.last?.id == argument.id, macro.trailingClosure == nil,
              macro.additionalTrailingClosures.isEmpty, macro.enclosing(MacroExpansionExprSyntax.self) == nil,
              macro.parent?.is(CodeBlockItemSyntax.self) == true else { return nil }
        return macro.enclosing(FunctionDeclSyntax.self)
    }

    static func entry(_ function: FunctionDeclSyntax, target: String, inventory: Set<String>) throws -> String {
        guard function.attributes.contains(where: { $0.as(AttributeSyntax.self)?.attributeName.trimmedDescription == "Test" }),
              let type = function.parent?.parent?.parent?.parent,
              let suite = type.as(StructDeclSyntax.self)?.name.text ?? type.as(ClassDeclSyntax.self)?.name.text else {
            throw ImpactError("Expected a direct Swift Testing method")
        }
        let prefix = target + "/" + suite + "/" + function.name.text + "("
        let matches = inventory.filter { $0.hasPrefix(prefix) }
        guard matches.count == 1, let test = matches.first else { throw ImpactError("Missing or ambiguous test entry " + prefix) }
        return test
    }

    static func guardedCall(_ entry: SourceFileSyntax, binding: LaunchEnvironmentRule, owner: String,
                            member: String, mode: String) throws -> FunctionDeclSyntax {
        let mentions = entry.tokens(viewMode: .sourceAccurate).filter { $0.text == owner }
        let parts = binding.declaration.components(separatedBy: ".")
        guard parts.count == 2 else { throw ImpactError("Unknown launch declaration") }
        guard mentions.count == 1, let call = mentions.first?.enclosing(FunctionCallExprSyntax.self),
              call.calledExpression.spellings == [owner,".",member],
              let branch = call.enclosing(IfExprSyntax.self),
              branch.conditions.spellings == [parts[0],".",parts[1],"==","\"",mode,"\""],
              branch.elseBody == nil, branch.body.statements.first?.item.as(FunctionCallExprSyntax.self)?.id == call.id,
              let method = branch.enclosing(FunctionDeclSyntax.self) else { throw ImpactError("Missing unique guarded fixture call") }
        return method
    }

    static func constructors(_ token: TokenSyntax, tree: SourceFileSyntax, rule: ReviewedLiteralInputs.Rule,
                             inventory: Set<String>) throws -> Set<String> {
        guard case .integerLiteral = token.tokenKind, let owner = rule.owner, let member = rule.member,
              let property = token.enclosing(VariableDeclSyntax.self),
              property.spellings == ["private","let",member,":","Mutex","<","Int",">","=","Mutex","<","Int",">","(",token.text,")"],
              let type = property.enclosing(ClassDeclSyntax.self), type.name.text == owner,
              type.modifiers.contains(where: { $0.name.text == "private" }),
              type.modifiers.contains(where: { $0.name.text == "final" }) else {
            throw ImpactError("Unverified per-instance private counter")
        }
        var callers = Set<String>()
        for identifier in tree.tokens(viewMode: .sourceAccurate) where identifier.text == owner && identifier.id != type.name.id {
            guard let call = identifier.parent?.parent?.as(FunctionCallExprSyntax.self),
                  call.calledExpression.trimmedDescription == owner,
                  let function = call.enclosing(FunctionDeclSyntax.self) else {
                throw ImpactError("Indirect construction or type escape")
            }
            callers.insert(try entry(function, target: rule.target, inventory: inventory))
        }
        return callers
    }
}

struct LiteralInputReview {
    struct Result {
        var decision: LiteralInputDecision
        // Only an indirect feature path through a specific mode check may be
        // narrowed. Direct readers and all other edges are still traversed.
        var guardedEdges: [String: Set<String>] = [:]
        var validated: Bool { decision.status == "validated" }
    }

    let review: SwiftTestingReview
    let mappings: MappingIndex

    func evaluate() -> Result? {
        let current = review.current
        guard let policy = current.mappings?.literalInputs, review.changed.count == 1,
              let unit = review.changed.first, !review.affected.isEmpty,
              let target = current.targets.first(where: { $0.sourceFiles.contains(unit.region.path) }),
              let rule = policy.rules.first(where: {
                  $0.target == target.name && ($0.kind == .testDiagnostic
                    ? unit.swiftTestingRole == "test" : $0.source == unit.region.path && $0.owner == unit.scope)
              }) else { return nil }
        let path = unit.region.path
        var decision = LiteralInputDecision(path: path, status: "unproven", reason: "", kind: rule.kind,
            consumers: [], sourceDigest: policy.sourceDigest)
        do {
            try verifyOwnership(unit: unit, target: target)
            let (tree, token) = try verifiedLiteral(unit: unit, digest: policy.sourceDigest)
            let inventory = Set(current.tests)
            let paths = review.index.paths(to: review.affected)
            let callers = inventory.filter { paths.path(from: review.graph.tests[$0] ?? []) != nil }
            var readers = Set<String>(), guardedEdges = [String: Set<String>]()
            switch rule.kind {
            case .testDiagnostic, .scopeDiagnostic:
                readers = try diagnosticReaders(rule, target: target, unit: unit, token: token, inventory: inventory)
            case .privateCounter:
                guard target.isTest, unit.kind == "storedInitializer" else { throw ImpactError("Expected a stored test initializer") }
                readers = try LiteralSyntax.constructors(token, tree: tree, rule: rule, inventory: inventory)
            case .launchFixture:
                guard !target.isTest, unit.kind == "function", callers.isEmpty else {
                    throw ImpactError("Direct compiler consumers require review of the launch contract")
                }
                (readers, guardedEdges) = try fixture(rule, token: token, inventory: inventory)
            }
            guard !readers.isEmpty, rule.kind == .launchFixture || readers == callers else {
                throw ImpactError("Source owners and compiler paths disagree")
            }
            decision.status = "validated"
            decision.reason = rule.rationale
            decision.consumers = readers.sorted()
            return Result(decision: decision, guardedEdges: guardedEdges)
        } catch {
            decision.reason = String(describing: error)
            return Result(decision: decision)
        }
    }

    private func verifyOwnership(unit: SourceUnit, target: XcodeTarget) throws {
        let path = unit.region.path
        guard review.source.hasAuditedCallerInputs, review.source.unverifiedScopedProcesses.isEmpty,
              review.current.targets.filter({ $0.sourceFiles.contains(path) }).count == 1,
              review.current.modules[target.name] == String(unit.key.prefix { $0 != ":" }),
              let file = review.current.sources[unit.qualifiedSourcePath], let prior = review.source.base[unit.qualifiedSourcePath],
              prior.diagnostics.isEmpty, prior.units.map(\.key) == file.units.map(\.key),
              prior.units.filter({ $0.key == unit.key }).count == 1 else {
            throw ImpactError("Incomplete source ownership for the changed declaration")
        }
    }

    private func verifiedLiteral(unit: SourceUnit, digest: String) throws -> (SourceFileSyntax, TokenSyntax) {
        let path = unit.region.path
        let files = try TestFileInputReview(current: review.current, source: review.source, baseRevision: review.baseRevision,
            buildFailure: review.buildFailure).verifiedFiles(.literal(path))
        guard let before = try files.base.sourceTree(), let after = try files.head.sourceTree(),
              [before,after].contains(where: { ReviewedLiteralInputs.digest($0.regularBlobs) == digest })
        else { throw ImpactError("The reviewed source, launch and build inventory has changed") }
        let tree = try files.tree(path)
        let token = try LiteralSyntax.changedToken(files.tree(path, historical: true), tree)
        let line = token.startLocation(converter: SourceLocationConverter(fileName: path, tree: tree)).line
        guard (unit.region.startLine...unit.region.endLine).contains(line) else {
            throw ImpactError("Literal is outside the compiled declaration")
        }
        return (tree, token)
    }

    private func diagnosticReaders(_ rule: ReviewedLiteralInputs.Rule, target: XcodeTarget, unit: SourceUnit,
                                   token: TokenSyntax, inventory: Set<String>) throws -> Set<String> {
        var readers = Set<String>()
        guard target.isTest, unit.kind == "function",
              let file = review.current.sources[unit.qualifiedSourcePath],
              let module = review.current.modules[target.name], let artifact = review.current.buildArtifact,
              let macros = artifact.macroDeclarations, macros.matches(artifact),
              let names = macros.unmodeledNames(module: module, source: file),
              macros.namesByModule[module]?.contains("expect") == true, !names.contains("expect"),
              file.ordinaryMacroImports?.contains("Testing") == true,
              let function = LiteralSyntax.diagnostic(token) else {
            throw ImpactError("Expected a standalone Swift Testing diagnostic")
        }
        if rule.kind == .testDiagnostic {
            readers.insert(try LiteralSyntax.entry(function, target: target.name, inventory: inventory))
        } else {
            guard function.name.text == rule.member,
                  function.enclosing(StructDeclSyntax.self)?.inheritanceClause?.inheritedTypes.contains(where: {
                      $0.type.trimmedDescription == "TestScoping"
                  }) == true else { throw ImpactError("Missing reviewed scope implementation") }
            readers = inventory.filter { $0.hasPrefix(target.name + "/") }
        }
        return readers
    }

    private func fixture(_ rule: ReviewedLiteralInputs.Rule, token: TokenSyntax, inventory: Set<String>) throws
        -> (Set<String>, [String: Set<String>]) {
        let current = review.current, graph = review.graph
        guard let owner = rule.owner, let member = rule.member, let mode = rule.mode, let path = rule.source,
              let value = token.enclosing(StringLiteralExprSyntax.self),
              let argument = value.parent?.as(LabeledExprSyntax.self), argument.label?.text == rule.argument,
              argument.parent?.parent?.is(FunctionCallExprSyntax.self) == true,
              argument.enclosing(FunctionDeclSyntax.self)?.name.text == member,
              let binding = current.mappings?.launchEnvironmentRules?.first(where: { $0.applicationTarget == rule.target }),
              let ui = current.targets.first(where: { $0.name == binding.target && $0.isUITest }),
              let module = current.modules[rule.target], let runner = current.modules[binding.target],
              current.targets.filter(\.isUITest).count == 1 else { throw ImpactError("Missing reviewed launch fixture binding") }
        let (files, addressor) = try LaunchEnvironmentReview(current: current, source: review.source, graph: graph,
            baseRevision: review.baseRevision, buildFailure: review.buildFailure).binding(binding)
        let entry = try files.tree(binding.source)
        let method = try LiteralSyntax.guardedCall(entry, binding: binding, owner: owner, member: member, mode: mode)
        let callee = review.affected.filter { graph.functions[$0]?.name.hasPrefix("static " + owner + "." + member + "(") == true }
        let edges = (review.index.byFile[binding.source] ?? []).filter { id in
            guard let node = graph.functions[id], node.module == module, node.name.contains("." + method.name.text + "("),
                  node.dependencies.contains(addressor), !node.dependencies.isDisjoint(with: callee) else { return false }
            return true
        }
        guard edges.count == 1, let caller = edges.first, callee.count == 1 else {
            throw ImpactError("Missing unique compiler edge from the environment guard to the fixture")
        }
        // The reviewed declaration bounds indirect/default launch values. Bind
        // every direct assignment independently to the corresponding test and
        // reject a new alias, helper, indirect use or broader fixture selector.
        var readers = Set<String>()
        for file in ui.sourceFiles.sorted() where file.hasSuffix(".swift") {
            guard let data = try files.head.content(path: file) else { throw ImpactError("Missing UI source " + file) }
            guard data.range(of: Data(mode.utf8)) != nil else { continue }
            let tree = try files.tree(file)
            for segment in tree.tokens(viewMode: .sourceAccurate) where segment.text == mode {
                guard let literal = segment.enclosing(StringLiteralExprSyntax.self),
                      let expr = literal.enclosing(SequenceExprSyntax.self),
                      Array(expr.spellings.dropFirst()) == [".","launchEnvironment","[","\"",binding.key,"\"","]","=","\"",mode,"\""],
                      let function = expr.enclosing(FunctionDeclSyntax.self) else { throw ImpactError("Indirect fixture input in " + file) }
                let test = try LiteralSyntax.entry(function, target: ui.name, inventory: inventory)
                guard graph.swiftTestingEntryRoots?[test]?.contains(where: { id in
                    graph.functions[id]?.module == runner && graph.functions[id]?.regions.contains(where: { $0.path == file }) == true
                }) == true else { throw ImpactError("Unbound fixture caller " + test) }
                readers.insert(test)
            }
        }
        let owners = current.mappings?.features.filter { $0.sources?.contains(path) == true } ?? []
        guard owners.count == 1, let feature = owners.first, mappings.tests[feature.name] == readers else {
            throw ImpactError("Fixture declaration and native launch consumers disagree")
        }
        return (readers, [caller: callee])
    }
}
