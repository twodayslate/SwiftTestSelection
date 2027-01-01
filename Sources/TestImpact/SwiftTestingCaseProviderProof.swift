// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

/// This is a value-flow proof, not an assertion that a side-effect-free provider
/// necessarily installs its scope. In particular, `nil` is pure but skips it.
enum SwiftTestingCaseProviderProof {
    struct Evidence: Codable, Equatable, Sendable {
        var version = 1
        var kind: String
        var callee: String? = nil
    }

    private enum Value: Equatable {
        case test, testCase(Bool), instance, bit(Bool), result(Bool)
    }

    private static func groups(_ pattern: String, _ line: String) -> [String]? {
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return nil }
        return Pattern.groups(expression, in: line)
    }

    static func analyze(_ raw: [String]) -> Evidence? {
        // A SIL header survives the filter below and must declare this type.
        if let first = raw.first, first.hasPrefix("sil "), !first.contains("Optional<Test.Case>") { return nil }
        let lines = raw.map {
            $0.silInstructionPrefix().trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty && !$0.hasPrefix("//") && !$0.hasPrefix("debug_value ") && !$0.hasPrefix("debug_value_addr ") }
        guard lines.count <= 80, let header = lines.first, header.contains("Optional<Test.Case>"), lines.count > 2 else { return nil }
        if let witness = forwarding(lines, header: header) { return witness }
        guard let signature = groups(#"^sil .* : \$@convention\(method\) \(@in_guaranteed Test, @in_guaranteed Optional<Test.Case>, ([A-Za-z_][A-Za-z_0-9.]*)\) -> Optional<\1> \{$"#, header),
              let nominal = signature.first,
              let entry = groups(#"^bb0\((%\d+) : \$\*Test, (%\d+) : \$\*Optional<Test.Case>, (%\d+) : \$"# + NSRegularExpression.escapedPattern(for: nominal) + #"\):$"#, lines[1]) else { return nil }
        struct Block { var parameter: String?; var instructions: [String] }
        var blocks: [String: Block] = [:], current: String?
        for line in lines.dropFirst() {
            if let label = groups(#"^(bb\d+)(?:\((.*)\))?:$"#, line) {
                guard blocks[label[0]] == nil else { return nil }
                let parameter = label[1].isEmpty ? nil : String(label[1].prefix { $0 != " " })
                blocks[label[0]] = Block(parameter: parameter, instructions: [])
                current = label[0]
            } else {
                guard let current else { return nil }
                blocks[current]?.instructions.append(line)
            }
        }
        // Evaluate both SDK phases. No calls, memory mutations, allocation,
        // unknown instructions, loops or alternate return values are admitted.
        var allVisited = Set<String>()
        for hasCase in [false, true] {
            var values: [String: Value] = [entry[0]: .test, entry[1]: .testCase(hasCase), entry[2]: .instance]
            var label = "bb0", visited = Set<String>(), returned = false
            while !returned {
                guard visited.insert(label).inserted, let block = blocks[label] else { return nil }
                var next: String?
                for (position, line) in block.instructions.enumerated() {
                    guard next == nil else { return nil }
                    if let fields = groups(#"^(%\d+) = integer_literal \$Builtin.Int1, (0|-1)$"#, line) {
                        values[fields[0]] = .bit(fields[1] == "-1")
                    } else if let fields = groups(#"^(%\d+) = enum \$Optional<"# + NSRegularExpression.escapedPattern(for: nominal) + #">, #Optional.(none|some)!enumelt(?:, (%\d+))?$"#, line) {
                        guard fields[1] == "none" || values[fields[2]] == .instance else { return nil }
                        values[fields[0]] = .result(fields[1] == "some")
                    } else if let fields = groups(#"^switch_enum_addr (%\d+), case #Optional.some!enumelt: (bb\d+), case #Optional.none!enumelt: (bb\d+)$"#, line) {
                        guard values[fields[0]] == .testCase(hasCase) else { return nil }
                        next = hasCase ? fields[1] : fields[2]
                    } else if let fields = groups(#"^cond_br (%\d+), (bb\d+), (bb\d+)$"#, line) {
                        guard case .bit(let flag) = values[fields[0]] else { return nil }
                        next = flag ? fields[1] : fields[2]
                    } else if let fields = groups(#"^br (bb\d+)(?:\((%\d+)\))?$"#, line) {
                        next = fields[0]
                        if !fields[1].isEmpty {
                            guard let parameter = blocks[fields[0]]?.parameter, let value = values[fields[1]] else { return nil }
                            values[parameter] = value
                        } else if blocks[fields[0]]?.parameter != nil { return nil }
                    } else if let fields = groups(#"^return (%\d+)$"#, line) {
                        guard values[fields[0]] == .result(hasCase) else { return nil }
                        returned = true
                    } else { return nil }
                    if next != nil || returned {
                        guard position == block.instructions.count - 1 else { return nil }
                    }
                }
                guard returned || next != nil else { return nil }
                if let next { label = next }
            }
            // Reject unreachable extra bodies as well as unmodeled reachable code.
            allVisited.formUnion(visited)
        }
        guard allVisited == Set(blocks.keys) else { return nil }
        return Evidence(kind: "caseIdentity")
    }

    private static func forwarding(_ lines: [String], header: String) -> Evidence? {
        guard header.contains("$@convention(witness_method: Trait)"),
              let entry = groups(#"^bb0\((%\d+) : \$\*Optional<([A-Za-z_][A-Za-z_0-9.]*)>, (%\d+) : \$\*Test, (%\d+) : \$\*Optional<Test.Case>, (%\d+) : \$\*\2\):$"#, lines[1]),
              lines.count == 8,
              let load = groups(#"^(%\d+) = load (%\d+)$"#, lines[2]), load[1] == entry[4],
              let reference = groups(#"^(%\d+) = function_ref @([^ ]+) : \$@convention\(method\) \(@in_guaranteed Test, @in_guaranteed Optional<Test.Case>, "# + NSRegularExpression.escapedPattern(for: entry[1]) + #"\) -> Optional<"# + NSRegularExpression.escapedPattern(for: entry[1]) + #">$"#, lines[3]),
              let call = groups(#"^(%\d+) = apply (%\d+)\((%\d+), (%\d+), (%\d+)\) : .+$"#, lines[4]),
              call[1] == reference[0], call[2] == entry[2], call[3] == entry[3], call[4] == load[0],
              lines[5] == "store " + call[0] + " to " + entry[0],
              let tuple = groups(#"^(%\d+) = tuple \(\)$"#, lines[6]), lines[7] == "return " + tuple[0] else { return nil }
        return Evidence(kind: "identityWitness", callee: reference[1])
    }
}
