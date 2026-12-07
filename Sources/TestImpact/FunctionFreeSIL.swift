// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import SwiftParser
import SwiftSyntax

/// Canonical SIL contains Swift declarations as well as SIL definitions. A
/// primary that emits no functions can still declare macros and conformances.
/// Validate that envelope without dropping its tables or invoking a compiler.
enum FunctionFreeSIL {
    private static let witness = try! NSRegularExpression(pattern: #"^sil_witness_table(?: [a-z_]+| \[[^\]]+\])* (?:<[^{}]+> )?[^{}]+: [^{}]+ module [A-Za-z_][A-Za-z_0-9]*(?: \{)?$"#)
    private static let vtable = try! NSRegularExpression(pattern: #"^sil_vtable(?: \[[^\]]+\])* [A-Za-z_][A-Za-z_0-9.]* \{$"#)
    private static let defaultWitness = try! NSRegularExpression(pattern: #"^sil_default_witness_table(?: [a-z_]+| \[[^\]]+\])* [A-Za-z_][A-Za-z_0-9.]* [0-9]+ \{$"#)
    private static let mapping = try! NSRegularExpression(pattern: #"^//   '.+' => '.+'$"#)
    private static let method = try! NSRegularExpression(pattern: #"^(?:method )?#[^\s:]+: \S.* : (?:@[^\s]+|nil)(?: \[[^\]]+\])*$"#)
    private static let associatedType = try! NSRegularExpression(pattern: #"^associated_type [A-Za-z_][A-Za-z_0-9.]*: .+$"#)
    private static let conformance = try! NSRegularExpression(pattern: #"^(?:associated_conformance|conditional_conformance) \([^()]+: [^()]+\): .+$"#)
    private static let baseProtocol = try! NSRegularExpression(pattern: #"^base_protocol [A-Za-z_][A-Za-z_0-9.]*: .+$"#)

    private static func matches(_ expression: NSRegularExpression, _ line: String) -> Bool {
        expression.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
    }

    private static func balanced(_ line: String) -> Bool {
        var stack: [Character] = [], quoted = false, escaped = false
        var previous: Character?
        for character in line {
            defer { previous = character }
            if quoted {
                if escaped { escaped = false }
                else if character == "\\" { escaped = true }
                else if character == "\"" { quoted = false }
            } else if character == "\"" { quoted = true }
            else if ["(", "[", "<"].contains(character) { stack.append(character) }
            else if character == ">", previous == "-" { continue }
            else if let opening: Character = [")": "(", "]": "[", ">": "<"][character] {
                guard stack.popLast() == opening else { return false }
            } else if character == "{" || character == "}" { return false }
        }
        return stack.isEmpty && !quoted
    }

    static func validate(_ file: URL) throws {
        var stage = false, footer = false, mappings = 0, number = 0
        var table: String?, declarations = ""
        func fail(_ reason: String) -> CapturedSIL.UnsupportedLayout {
            .init(description: "Unsupported or malformed function-free captured SIL: \(file.path): line \(number): \(reason)")
        }
        try SILLineReader.read(file: file) { raw in
            number += 1
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { return }
            if !stage {
                guard line == "sil_stage canonical" else { throw fail("expected canonical SIL header") }
                stage = true; return
            }
            if line == "// Mappings from '#fileID' to '#filePath':" {
                guard !footer, table == nil else { throw fail("unexpected file mappings footer") }
                footer = true; return
            }
            if footer {
                guard matches(mapping, line) else { throw fail("malformed file mapping") }
                mappings += 1; return
            }
            if line.hasPrefix("//") { return }
            if let kind = table {
                if line == "}" { table = nil; return }
                let entry = line.components(separatedBy: " // ").first!
                let supported = matches(method, entry) ||
                    kind == "witness" && (matches(associatedType, entry) || matches(conformance, entry) || matches(baseProtocol, entry)) ||
                    kind == "default witness" && entry == "no_default"
                guard supported, balanced(entry) else { throw fail("unsupported or malformed \(kind) entry") }
                return
            }
            if line.hasPrefix("sil_") {
                let kind: String
                if matches(witness, line) { kind = "witness" }
                else if matches(vtable, line) { kind = "vtable" }
                else if matches(defaultWitness, line) { kind = "default witness" }
                else { throw fail("unsupported SIL definition") }
                let body = line.hasSuffix(" {")
                guard balanced(body ? String(line.dropLast(2)) : line) else { throw fail("malformed \(kind) header") }
                if body { table = kind }
                return
            }
            declarations += raw + "\n"
        }
        guard stage, footer, mappings > 0, table == nil else { throw fail("incomplete header, table or file mappings") }
        let tree = Parser.parse(source: declarations)
        guard !tree.hasError, tree.statements.allSatisfy({ $0.item.is(DeclSyntax.self) }) else {
            throw fail("malformed Swift declaration envelope")
        }
        let imports = Set(tree.statements.compactMap { $0.item.as(ImportDeclSyntax.self)?.path.trimmedDescription })
        guard imports.isSuperset(of: ["Builtin", "Swift", "SwiftShims"]) else { throw fail("missing canonical imports") }
        let check = Declarations(viewMode: .sourceAccurate)
        check.walk(tree)
        guard check.valid else { throw fail("executable or incomplete Swift declaration") }
    }

    private final class Declarations: SyntaxVisitor {
        var valid = true
        override func visit(_ node: CodeBlockItemSyntax) -> SyntaxVisitorContinueKind {
            // Conditional-compilation branches contain their own item lists.
            // Check those too, rather than accepting a statement inside #if.
            if !node.item.is(DeclSyntax.self) { valid = false; return .skipChildren }
            return .visitChildren
        }
        override func visit(_ node: CodeBlockSyntax) -> SyntaxVisitorContinueKind {
            valid = false; return .skipChildren
        }
        override func visit(_ node: ClosureExprSyntax) -> SyntaxVisitorContinueKind {
            valid = false; return .skipChildren
        }
        override func visit(_ node: AccessorBlockSyntax) -> SyntaxVisitorContinueKind {
            if case .getter = node.accessors { valid = false; return .skipChildren }
            return .visitChildren
        }
        override func visit(_ node: PatternBindingSyntax) -> SyntaxVisitorContinueKind {
            if node.initializer != nil { valid = false }
            return .visitChildren
        }
        override func visit(_ node: MacroExpansionDeclSyntax) -> SyntaxVisitorContinueKind {
            valid = false; return .skipChildren
        }
        override func visit(_ node: MacroDeclSyntax) -> SyntaxVisitorContinueKind {
            guard let definition = node.definition?.value.as(MacroExpansionExprSyntax.self),
                  definition.macroName.text == "externalMacro",
                  definition.arguments.count == 2,
                  Set(definition.arguments.compactMap { $0.label?.text }) == ["module", "type"],
                  definition.arguments.allSatisfy({ argument in
                      guard let value = argument.expression.as(StringLiteralExprSyntax.self) else { return false }
                      return !value.segments.isEmpty && value.segments.allSatisfy { $0.is(StringSegmentSyntax.self) }
                  }) else { valid = false; return .skipChildren }
            return .visitChildren
        }
    }
}
