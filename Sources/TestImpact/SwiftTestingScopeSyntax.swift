// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import SwiftParser
import SwiftSyntax

/// Closed source contracts for the operations which the ordinary scalar SIL
/// proof cannot model. Match entire subtrees, including parameter binding,
/// control flow and ownership. A token search for UUID, defer or withValue
/// would also admit a callback using a different key or an escaping factory.
enum SwiftTestingScopeSyntax {
    private static func same(_ lhs: Syntax, _ rhs: Syntax) -> Bool {
        guard lhs.kind == rhs.kind else { return false }
        if let token = lhs.as(TokenSyntax.self) { return token.tokenKind == rhs.as(TokenSyntax.self)?.tokenKind }
        return lhs.children(viewMode: .sourceAccurate).elementsEqual(rhs.children(viewMode: .sourceAccurate), by: same)
    }

    static func validate(_ rule: SwiftTestingScopeRule, in tree: SourceFileSyntax) throws {
        let body: String
        var cleanup = ""
        switch rule.effect {
        case .caseStorage:
            guard let store = rule.store else { throw ImpactError("Missing concrete store") }
            try requireStruct(store, in: tree, matching: """
            struct \(store): Sendable {
                let directory: URL
                let makePreferences: @Sendable () -> UserDefaults
                @TaskLocal static var current: \(store)?
            }
            """)
            body = """
            let id = UUID().uuidString
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(id, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            defer {
                UserDefaults(suiteName: id)?.removePersistentDomain(forName: id)
                #expect(UserDefaults(suiteName: id)?.persistentDomain(forName: id)?.isEmpty != false)
                try? FileManager.default.removeItem(at: directory)
                #expect(!FileManager.default.fileExists(atPath: directory.path))
            }
            let store = \(store)(directory: directory, makePreferences: { UserDefaults(suiteName: id)! })
            try await \(store).$current.withValue(store) { try await run() }
            """
        case .applicationSession, .portrait:
            body = "try await withCleanup(run)"
            let operations: String
            if rule.effect == .applicationSession, let app = rule.application {
                operations = """
                let app = XCUIApplication(bundleIdentifier: "\(app)")
                defer {
                    app.terminate()
                    #expect(app.wait(for: .notRunning, timeout: 5))
                }
                app.launch()
                try #require(app.wait(for: .runningForeground, timeout: 5))
                """
            } else {
                operations = """
                defer {
                    XCUIDevice.shared.orientation = .portrait
                    #expect(XCUIDevice.shared.orientation == .portrait)
                }
                """
            }
            cleanup = """
            @MainActor private func withCleanup(_ run: @Sendable () async throws -> Void) async throws {
                \(operations)
                try await run()
            }
            """
        }
        try requireStruct(rule.trait, in: tree, matching: """
        struct \(rule.trait): TestTrait, SuiteTrait, TestScoping {
            var isRecursive: Bool { true }
            func provideScope(for test: Test, testCase: Test.Case?,
                              performing run: @Sendable () async throws -> Void) async throws {
                guard testCase != nil else { return try await run() }
                \(body)
            }
            \(cleanup)
        }
        """, allowingCaseProvider: true)
    }

    static func requireStruct(_ name: String, in tree: SourceFileSyntax, matching pattern: String,
                              allowingCaseProvider: Bool = false) throws {
        let matches = tree.statements.compactMap { $0.item.as(StructDeclSyntax.self) }.filter { $0.name.text == name }
        guard matches.count == 1, var declaration = matches.first,
              let expected = Parser.parse(source: pattern).statements.first?.item, !expected.hasError else {
            throw ImpactError("Unverified resource creation, continuation or cleanup in " + name)
        }
        var caseOnlyProvider = false
        if allowingCaseProvider {
            let providers = declaration.memberBlock.members.filter {
                $0.decl.as(FunctionDeclSyntax.self)?.name.text == "scopeProvider"
            }
            if !providers.isEmpty {
                guard providers.count == 1, let provider = providers.first?.decl,
                      ["testCase == nil ? nil : self", "guard testCase != nil else { return nil }; return self"]
                        .contains(where: { body in
                            let source = "func scopeProvider(for test: Test, testCase: Test.Case?) -> Self? { " + body + " }"
                            guard let reviewed = Parser.parse(source: source).statements.first?.item else { return false }
                            return same(Syntax(provider), Syntax(reviewed))
                        }) else {
                    throw ImpactError("Unverified per-case scopeProvider in " + name)
                }
                // Only remove the complete reviewed member. Extra overloads,
                // attributes and helpers must still fail the enclosing contract.
                declaration.memberBlock.members = declaration.memberBlock.members.filter {
                    $0.decl.as(FunctionDeclSyntax.self)?.name.text != "scopeProvider"
                }
                caseOnlyProvider = true
            }
        }
        if same(Syntax(declaration), Syntax(expected)) { return }
        // A proven identity provider never installs the callback for discovery,
        // so the callback's otherwise mandatory discovery guard is redundant.
        // Remove only the exact guard from the reviewed template, never from
        // the supplied source. Default providers still require the guard.
        if caseOnlyProvider, var caseOnly = expected.as(StructDeclSyntax.self),
           let guardStatement = Parser.parse(source:
                "guard testCase != nil else { return try await run() }").statements.first {
            caseOnly.memberBlock.members = MemberBlockItemListSyntax(caseOnly.memberBlock.members.map { member in
                var result = member
                if var function = member.decl.as(FunctionDeclSyntax.self),
                   function.name.text == "provideScope", var body = function.body,
                   let first = body.statements.first, same(Syntax(first), Syntax(guardStatement)) {
                    body.statements = CodeBlockItemListSyntax(body.statements.dropFirst())
                    function.body = body
                    result.decl = DeclSyntax(function)
                }
                return result
            })
            if same(Syntax(declaration), Syntax(caseOnly)) { return }
        }
        throw ImpactError("Unverified resource creation, continuation or cleanup in " + name)
    }

    /// Only borrow the concrete handle for synchronous, nonescaping calls.
    /// Reopening the same domain is allowed. Passing it to a callback, storing
    /// it or falling back to standard defaults is not part of this contract.
    static func storageOperations(_ body: CodeBlockSyntax, store: String) -> [PreferenceOperation]? {
        guard let binding = body.statements.first, body.statements.count > 1,
              let expected = Parser.parse(source: "let store = try #require(\(store).current)").statements.first,
              same(Syntax(binding), Syntax(expected)) else { return nil }
        var result: [PreferenceOperation] = []
        for item in body.statements.dropFirst() {
            let tokens = item.tokens(viewMode: .sourceAccurate)
            let numbers = tokens.compactMap { $0.parent?.is(IntegerLiteralExprSyntax.self) == true ? $0.text : nil }
            let strings = tokens.compactMap { $0.parent?.is(StringSegmentSyntax.self) == true ? $0.text : nil }
            guard numbers.count == 1, strings.count == 1, let key = strings.first,
                  !key.isEmpty, key.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) }) else { return nil }
            let operations: [(PreferenceOperation, String)] = [
                (.set, "store.makePreferences().set(\(numbers[0]), forKey: \"\(key)\")"),
                (.integer, "#expect(store.makePreferences().integer(forKey: \"\(key)\") == \(numbers[0]))")
            ]
            guard let (operation, _) = operations.first(where: { _, pattern in
                Parser.parse(source: pattern).statements.first.map { same(Syntax(item), Syntax($0)) } == true
            }) else { return nil }
            result.append(operation)
        }
        return result
    }

    /// An edited reader can change which state survives into the next case.
    /// Allow a diagnostic string only when the complete invocation survives.
    static func messageOnly(before: SourceFileSyntax, after: SourceFileSyntax) -> Bool {
        let old = Array(before.tokens(viewMode: .sourceAccurate))
        let new = Array(after.tokens(viewMode: .sourceAccurate))
        let edits = zip(old, new).filter { $0.tokenKind != $1.tokenKind }
        guard old.count == new.count, edits.count == 1, let (prior, current) = edits.first else { return false }
        return [prior, current].allSatisfy { token in
            guard let literal = token.parent?.parent?.parent?.as(StringLiteralExprSyntax.self),
                  literal.segments.count == 1, let argument = literal.parent?.as(LabeledExprSyntax.self),
                  argument.label == nil, let macro = argument.parent?.parent?.as(MacroExpansionExprSyntax.self),
                  ["expect", "require"].contains(macro.macroName.text), macro.arguments.count >= 2,
                  macro.arguments.dropFirst().first?.id == argument.id else { return false }
            return token.parent?.is(StringSegmentSyntax.self) == true
        }
    }

    static func independent(_ body: CodeBlockSyntax) -> Bool {
        // Even a declared non-reader must not call an unknown helper that
        // could launch the app, access persistent state or queue late work.
        body.statements.allSatisfy { statement in
            guard let expression = statement.item.as(MacroExpansionExprSyntax.self),
                  expression.macroName.text == "expect", expression.arguments.count == 1,
                  expression.trailingClosure == nil, expression.additionalTrailingClosures.isEmpty else { return false }
            return expression.arguments.allSatisfy { argument in
                argument.label == nil && argument.expression.tokens(viewMode: .sourceAccurate).allSatisfy { token in
                    token.parent?.is(IntegerLiteralExprSyntax.self) == true ||
                        ["(", ")", "true", "false", "==", "!=", "+", "-", "<", ">"].contains(token.text)
                }
            }
        }
    }

    /// Return the number of observations following a complete reset, so
    /// compiler binding can require the corresponding getter when present.
    static func resetObservations(_ body: CodeBlockSyntax, for rule: SwiftTestingScopeRule) -> Int? {
        let reset: String
        switch rule.effect {
        case .caseStorage: return nil
        case .applicationSession:
            guard let app = rule.application else { return nil }
            reset = """
            let app = XCUIApplication(bundleIdentifier: "\(app)")
            app.terminate()
            try #require(app.wait(for: .notRunning, timeout: 5))
            app.launch()
            try #require(app.wait(for: .runningForeground, timeout: 5))
            """
        case .portrait:
            reset = """
            XCUIDevice.shared.orientation = .portrait
            try #require(XCUIDevice.shared.orientation == .portrait)
            """
        }
        let statements = Parser.parse(source: reset).statements
        guard body.statements.prefix(statements.count).elementsEqual(statements, by: {
            same(Syntax($0), Syntax($1))
        }) else { return nil }
        // A reset cannot fence off escaped work submitted later in the case.
        let observation = rule.effect == .portrait
            ? "#expect(XCUIDevice.shared.orientation == .portrait)" : "#expect(app.exists)"
        let observations = body.statements.dropFirst(statements.count)
        guard let allowed = Parser.parse(source: observation).statements.first,
              observations.allSatisfy({ same(Syntax($0), Syntax(allowed)) }) else { return nil }
        return observations.count
    }
}
