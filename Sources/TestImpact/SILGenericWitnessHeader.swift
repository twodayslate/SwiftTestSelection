// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import SwiftParser
import SwiftSyntax

/// Generic nominal receivers cannot supply a conformance for one of the native
/// scalar or nongeneric enum argument types. An angle bracket elsewhere in an
/// unknown header is not evidence of such a receiver.
enum SILGenericWitnessHeader {
    private static let prefix = try! NSRegularExpression(pattern:
        #"^sil_witness_table(?: [\w]+| \[[^\]]+\])* (<.*)$"#)
    private static let suffix = try! NSRegularExpression(pattern:
        #"^(.+): ([\w.]+) module (\w+)(?: \{)?$"#)

    static func excludesNativeArgumentReceiver(_ line: String) -> Bool {
        guard let body = Pattern.groups(prefix, in: line)?.first else { return false }
        var remainder = body[...]
        var binders: [String] = []
        while remainder.first == "<" {
            guard binders.count < 32 else { return false }
            var depth = 0
            var end: Substring.Index?
            for index in remainder.indices {
                if remainder[index] == "<" { depth += 1 }
                if remainder[index] == ">" && (index == remainder.startIndex || remainder[remainder.index(before: index)] != "-") {
                    depth -= 1
                    if depth == 0 { end = index; break }
                }
                guard (0...64).contains(depth) else { return false }
            }
            guard let end, depth == 0 else { return false }
            binders.append(String(remainder[remainder.index(after: remainder.startIndex)..<end]))
            remainder = remainder[remainder.index(after: end)...]
        }
        guard remainder.first == " ", let fields = Pattern.groups(suffix, in: String(remainder.dropFirst())) else { return false }

        // SIL puts its where clause inside the binder. Swift declarations put
        // it after the parameter clause. Parse the complete translated binder,
        // rather than treating arbitrary unsupported syntax as generic.
        for binder in binders {
            let parameters: String
            let constraints: String
            if let clause = binder.range(of: " where ") {
                parameters = String(binder[..<clause.lowerBound])
                constraints = " where " + binder[clause.upperBound...]
            } else { parameters = binder; constraints = "" }
            let declaration = Parser.parse(source: "struct __Witness<" + parameters + ">" + constraints + " {}")
            guard !declaration.hasError, declaration.statements.count == 1,
                  let group = declaration.statements.first?.item.as(StructDeclSyntax.self),
                  group.name.text == "__Witness", group.genericParameterClause?.parameters.isEmpty == false,
                  group.memberBlock.members.isEmpty else { return false }
        }
        let receiver = Parser.parse(source: "typealias __Receiver = " + fields[0])
        guard !receiver.hasError, receiver.statements.count == 1,
              let alias = receiver.statements.first?.item.as(TypeAliasDeclSyntax.self),
              alias.name.text == "__Receiver" else { return false }
        func nominal(_ type: TypeSyntax) -> (valid: Bool, generic: Bool) {
            if let nominal = type.as(IdentifierTypeSyntax.self) {
                return (true, nominal.genericArgumentClause?.arguments.isEmpty == false)
            }
            if let member = type.as(MemberTypeSyntax.self) {
                let base = nominal(member.baseType)
                return (base.valid, member.genericArgumentClause?.arguments.isEmpty == false || base.generic)
            }
            return (false, false)
        }
        let type = nominal(alias.initializer.value)
        return type.valid && type.generic
    }
}
