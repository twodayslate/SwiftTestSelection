// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

/// Bounded interpretation of compiler control flow. This does not authenticate
/// launch environments or constant getters. The caller must establish those
/// facts independently; an absent fact keeps both branches.
enum SILBranchReferences {
    indirect enum Value: Codable, Equatable, Sendable {
        case unknown, text(String), integer(Int64), none, some(Value)
        case function(String), metatype(String), address(String), tuple([Value])
        case immutablePointer(Value)

        static func join(_ lhs: Self, _ rhs: Self) -> Self { lhs == rhs ? lhs : .unknown }
    }

    struct Body: Codable, Equatable, Sendable {
        var version = 1
        var lines: [String]

        /// A complete reference inventory is necessary even when a branch is
        /// impossible. Unknown terminators, address escape and iteration limits
        /// refuse the query rather than inventing unreachable instructions.
        func reachable(constants: [String: Value], graph: DependencyGraph) -> Set<String>? {
            guard version == 1, !lines.isEmpty, lines.count <= 32_768 else { return nil }
            return Interpreter(lines: lines, constants: constants, graph: graph).run()
        }

        var inventory: Set<String>? {
            var result = Set<String>()
            for line in lines {
                if let reference = Pattern.groups(#"^%[0-9]+ = function_ref @([^ ]+) : "#, in: line)?.first {
                    result.insert(reference)
                } else if line.contains("function_ref ") || line.contains("keypath ") { return nil }
            }
            return result
        }
    }

    struct Builder {
        private var lines: [String]? = []
        private var comparison = false
        mutating func consume(_ line: String, prefix: String? = nil) {
            guard lines != nil else { return }
            let text = clean(line, prefix: prefix ?? line.asciiSILInstructionPrefix())
            guard !text.isEmpty, !text.hasPrefix("//") else { return }
            if !comparison, text.containsASCII("function_ref @"), text.contains("function_ref @" + stringEqual) { comparison = true }
            if lines!.count < 32_768 { lines!.append(text) } else { lines = nil }
        }
        func finish() -> Body? {
            guard comparison, let lines, lines.contains(where: { $0.hasPrefix("cond_br ") }) else { return nil }
            return Body(lines: lines)
        }
        var completeLines: [String]? { lines }
    }

    static let stringEqual = "$sSS2eeoiySbSS_SStFZ"
    static let stringLiteral = "$sSS21_builtinStringLiteral17utf8CodeUnitCount7isASCIISSBp_BwBi1_tcfC"
    // The module's SDK binding is checked again at query time. A source name or
    // a project function which happens to have this symbol cannot prove purity.
    private static let stringLiteralABI = "$sSS21_builtinStringLiteral17utf8CodeUnitCount7isASCIISSBp_BwBi1_tcfC"

    static func clean(_ line: String) -> String {
        clean(line, prefix: line.asciiSILInstructionPrefix())
    }

    private static func clean(_ line: String, prefix: String?) -> String {
        // Metadata often contains a quoted path. Only a quote in the prefix
        // can put the first apparent delimiter inside a literal.
        if let prefix, !prefix.utf8.contains(UInt8(ascii: "\"")) {
            return prefix.trimmingCharacters(in: .whitespaces)
        }
        // Only compiler annotations outside quoted literals are removable.
        var quoted = false, escaped = false
        var cursor = line.startIndex
        while cursor < line.endIndex {
            let character = line[cursor]
            if quoted {
                if escaped { escaped = false }
                else if character == "\\" { escaped = true }
                else if character == "\"" { quoted = false }
            } else if character == "\"" { quoted = true }
            else if line[cursor...].hasPrefix(", loc ") || line[cursor...].hasPrefix(", scope ") ||
                        line[cursor...].hasPrefix(" // ") {
                return String(line[..<cursor]).trimmingCharacters(in: .whitespaces)
            }
            cursor = line.index(after: cursor)
        }
        return line.trimmingCharacters(in: .whitespaces)
    }

    private struct Block {
        var parameters: [String]
        var instructions: [String]
    }
    private struct State: Equatable {
        var values: [String: Value] = [:]
        var memory: [String: Value] = [:]
        mutating func merge(_ other: Self) {
            for key in Set(values.keys).union(other.values.keys) {
                values[key] = .join(values[key] ?? .unknown, other.values[key] ?? .unknown)
            }
            for key in Set(memory.keys).union(other.memory.keys) {
                memory[key] = .join(memory[key] ?? .unknown, other.memory[key] ?? .unknown)
            }
        }
    }

    private final class Interpreter {
        let lines: [String], constants: [String: Value], graph: DependencyGraph
        init(lines: [String], constants: [String: Value], graph: DependencyGraph) {
            self.lines = lines; self.constants = constants; self.graph = graph
        }
        var blocks: [String: Block] = [:]
        var states: [String: State] = [:]
        var pending: [String] = []
        var references = Set<String>()

        func run() -> Set<String>? {
            var current: String?
            for line in lines {
                if let fields = Pattern.groups(#"^(bb[0-9]+)(?:\((.*)\))?:$"#, in: line) {
                    guard blocks[fields[0]] == nil else { return nil }
                    let parameters = fields[1].isEmpty ? [] : fields[1].components(separatedBy: ", ").compactMap {
                        Pattern.groups(#"^(%[0-9]+) : "#, in: $0)?.first
                    }
                    // Unsupported function-valued/compound parameter types are
                    // unknown; their SSA identifiers must still be complete.
                    let ids = matches(#"%[0-9]+(?= : )"#, fields[1])
                    guard ids == parameters else { return nil }
                    current = fields[0]; blocks[fields[0]] = Block(parameters: parameters, instructions: [])
                } else if line.hasPrefix("sil ") || line == "}" { continue }
                else if let current { blocks[current]!.instructions.append(line) }
                else { return nil }
            }
            guard blocks["bb0"] != nil else { return nil }
            states["bb0"] = State(); pending = ["bb0"]
            var cursor = 0
            while cursor < pending.count {
                guard cursor < 16_384 else { return nil }
                let name = pending[cursor]; cursor += 1
                guard let block = blocks[name], var state = states[name] else { return nil }
                var terminated = false
                for line in block.instructions {
                    guard !terminated else { return nil }
                    if line.hasPrefix("debug_value ") || line.hasPrefix("debug_value_addr ") { continue }
                    if line.hasPrefix("br ") {
                        guard let edge = edge(String(line.dropFirst(3)), state: state),
                              enqueue(edge.0, arguments: edge.1, from: state) else { return nil }
                        terminated = true; continue
                    }
                    if let fields = Pattern.groups(#"^cond_br (%[0-9]+), (bb[0-9]+(?:\([^)]*\))?), (bb[0-9]+(?:\([^)]*\))?)$"#, in: line) {
                        let predicate = state.values[fields[0]] ?? .unknown
                        for (offset, take) in [(1, true), (2, false)] {
                            if case .integer(let number) = predicate, (number != 0) != take { continue }
                            guard let edge = edge(fields[offset], state: state),
                                  enqueue(edge.0, arguments: edge.1, from: state) else { return nil }
                        }
                        terminated = true; continue
                    }
                    if line.hasPrefix("switch_enum_addr ") || line.hasPrefix("switch_enum ") {
                        guard switchEnum(line, state: state) else { return nil }
                        terminated = true; continue
                    }
                    if line.hasPrefix("return ") || line.hasPrefix("throw ") || line == "unreachable" {
                        terminated = true; continue
                    }
                    // A throwing call may enter either continuation. Do not
                    // infer that its result is a constant.
                    if line.hasPrefix("try_apply ") {
                        guard let fields = Pattern.groups(#", normal (bb[0-9]+), error (bb[0-9]+)$"#, in: line) else { return nil }
                        invalidateMemory(&state)
                        for name in fields {
                            guard let destination = blocks[name],
                                  enqueue(name, arguments: Array(repeating: .unknown, count: destination.parameters.count), from: state) else { return nil }
                        }
                        terminated = true; continue
                    }
                    // Other terminators cannot be interpreted as ordinary
                    // definitions: a result-bearing cast can branch too.
                    let rhs = Pattern.groups(#"^%[0-9]+ = (.*)$"#, in: line)?.first ?? line
                    if rhs.hasPrefix("switch_") || rhs.hasPrefix("checked_cast") ||
                        rhs.hasPrefix("yield ") || rhs.hasPrefix("unwind") ||
                        rhs.hasPrefix("cond_br ") || rhs.hasPrefix("br ") { return nil }
                    guard instruction(line, state: &state) else { return nil }
                }
                guard terminated else { return nil }
            }
            return references
        }

        func enqueue(_ name: String, arguments: [Value], from old: State) -> Bool {
            guard let block = blocks[name], arguments.count == block.parameters.count else { return false }
            var next = old
            for (parameter, value) in zip(block.parameters, arguments) { next.values[parameter] = value }
            if var previous = states[name] {
                let before = previous
                previous.merge(next)
                if previous != before { states[name] = previous; pending.append(name) }
            } else { states[name] = next; pending.append(name) }
            return true
        }
        func edge(_ text: String, state: State) -> (String, [Value])? {
            guard let fields = Pattern.groups(#"^(bb[0-9]+)(?:\((.*)\))?$"#, in: text) else { return nil }
            let ids = fields[1].isEmpty ? [] : fields[1].components(separatedBy: ", ")
            guard ids.allSatisfy({ $0.range(of: #"^%[0-9]+$"#, options: .regularExpression) != nil }) else { return nil }
            return (fields[0], ids.map { state.values[$0] ?? .unknown })
        }
        func switchEnum(_ line: String, state: State) -> Bool {
            guard let fields = Pattern.groups(#"^switch_enum(_addr)? (%[0-9]+), (.*)$"#, in: line) else { return false }
            let operand = fields[0].isEmpty ? state.values[fields[1]] ?? .unknown : load(fields[1], state: state)
            let cases = fields[2].components(separatedBy: ", ")
            // An unrelated enum switch does not make the whole function
            // uninterpretable. Visit every compiled successor with unknown
            // payloads. Never use an Optional fact to prune another nominal
            // enum, a partial case inventory or a default branch.
            let optionalCases = cases.compactMap {
                Pattern.groups(#"^case #Optional\.(some|none)!enumelt: (bb[0-9]+)$"#, in: $0)
            }
            guard cases.count == 2, optionalCases.count == 2,
                  Set(optionalCases.map { $0[0] }) == ["some", "none"] else {
                guard !cases.isEmpty else { return false }
                var seen = Set<String>()
                for entry in cases {
                    let branch = Pattern.groups(#"^case (#[^ ,]+!enumelt): (bb[0-9]+)$"#, in: entry) ??
                        Pattern.groups(#"^(default) (bb[0-9]+)$"#, in: entry)
                    guard let branch, seen.insert(branch[0]).inserted,
                          let destination = blocks[branch[1]],
                          enqueue(branch[1], arguments: Array(repeating: .unknown, count: destination.parameters.count),
                                  from: state) else { return false }
                }
                return true
            }
            var seen = Set<String>()
            for entry in cases {
                guard let branch = Pattern.groups(#"^case #Optional\.(some|none)!enumelt: (bb[0-9]+)$"#, in: entry),
                      seen.insert(branch[0]).inserted, let destination = blocks[branch[1]] else { return false }
                let value: Value
                switch operand {
                case .none: if branch[0] == "some" { continue }; value = .unknown
                case .some(let payload): if branch[0] == "none" { continue }; value = payload
                default: value = .unknown
                }
                let arguments: [Value]
                if fields[0].isEmpty && branch[0] == "some" { arguments = [value] }
                else { arguments = [] }
                guard arguments.count == destination.parameters.count,
                      enqueue(branch[1], arguments: arguments, from: state) else { return false }
            }
            return seen == ["some", "none"]
        }

        func load(_ id: String, state: State) -> Value {
            guard case .address(let key) = state.values[id] else { return .unknown }
            return read(key, state: state)
        }
        func read(_ key: String, state: State) -> Value {
            if let stored = state.memory[key] { return stored }
            if key.hasSuffix(".some"), case .some(let payload) = read(String(key.dropLast(5)), state: state) {
                return payload
            }
            return .unknown
        }
        func write(_ value: Value, to key: String, state: inout State) {
            // Updating any projection invalidates its aggregate and updating an
            // aggregate invalidates all projections, including Optional payloads.
            for alias in state.memory.keys where alias == key || alias.hasPrefix(key + ".") || key.hasPrefix(alias + ".") {
                state.memory[alias] = nil
            }
            state.memory[key] = value
        }
        func invalidateMemory(_ state: inout State) {
            state.memory = state.memory.mapValues { _ in .unknown }
        }
        func instruction(_ line: String, state: inout State) -> Bool {
            let definition = Pattern.groups(#"^(%[0-9]+) = (.*)$"#, in: line)
            let id = definition?.first, rhs = definition?[1] ?? line
            func assign(_ value: Value) { if let id { state.values[id] = value } }
            if let fields = Pattern.groups(#"^function_ref @([^ ]+) : "#, in: rhs) {
                references.insert(fields[0]); assign(.function(fields[0])); return true
            }
            if rhs.contains("function_ref ") || rhs.hasPrefix("keypath ") { return false }
            if let fields = Pattern.groups(#"^string_literal utf8 (".*")$"#, in: rhs),
               let bytes = fields[0].data(using: .utf8),
               let value = try? JSONDecoder().decode(String.self, from: bytes) {
                assign(.text(value)); return true
            }
            if let fields = Pattern.groups(#"^integer_literal \$Builtin\.[A-Za-z0-9]+, (-?[0-9]+)$"#, in: rhs), let n = Int64(fields[0]) {
                assign(.integer(n)); return true
            }
            if let fields = Pattern.groups(#"^metatype \$(@thin|@thick) (.+)\.Type$"#, in: rhs) {
                assign(.metatype(fields[1])); return true
            }
            if rhs.hasPrefix("alloc_stack ") { if let id { assign(.address(id)); state.memory[id] = .unknown }; return true }
            if let fields = Pattern.groups(#"^tuple_element_addr (%[0-9]+), ([0-9]+)$"#, in: rhs),
               case .address(let base) = state.values[fields[0]] {
                assign(.address(base + "." + fields[1])); return true
            }
            // Optional has a single payload case. SIL guarantees that its
            // legacy take projection is nondestructive, like the newer in-place
            // spelling. Do not generalize that rule to multi-payload enums.
            if let fields = Pattern.groups(#"^(?:unchecked_inplace_enum_data_addr|unchecked_take_enum_data_addr|unchecked_enum_data_addr) (%[0-9]+), #Optional.some!enumelt$"#, in: rhs) {
                if case .address(let key) = state.values[fields[0]] { assign(.address(key + ".some")) }
                else { assign(.unknown) }
                return true
            }
            if let fields = Pattern.groups(#"^store (%[0-9]+) to (?:\[[a-z_]+\] )?(%[0-9]+)$"#, in: rhs) {
                if case .address(let key) = state.values[fields[1]] { write(state.values[fields[0]] ?? .unknown, to: key, state: &state) }
                else { invalidateMemory(&state) }
                return true
            }
            if let fields = Pattern.groups(#"^copy_addr (?:\[take\] )?(%[0-9]+) to (?:\[init\] )?(%[0-9]+)$"#, in: rhs) {
                let value = load(fields[0], state: state)
                if rhs.hasPrefix("copy_addr [take] "), case .address(let key) = state.values[fields[0]] {
                    write(.unknown, to: key, state: &state)
                }
                if case .address(let key) = state.values[fields[1]] { write(value, to: key, state: &state) }
                else { invalidateMemory(&state) }
                return true
            }
            if let fields = Pattern.groups(#"^load (?:\[[a-z_]+\] )?(%[0-9]+)$"#, in: rhs) {
                assign(load(fields[0], state: state)); return true
            }
            if let fields = Pattern.groups(#"^pointer_to_address (%[0-9]+) to \[strict\] \$\*Optional<String>$"#, in: rhs),
               case .immutablePointer(let value) = state.values[fields[0]], let id {
                assign(.address(id)); state.memory[id] = value; return true
            }
            if let fields = Pattern.groups(#"^enum \$Optional<.+>, #Optional\.(some|none)!enumelt(?:, (%[0-9]+))?$"#, in: rhs) {
                assign(fields[0] == "none" ? .none : .some(state.values[fields[1]] ?? .unknown)); return true
            }
            if let fields = Pattern.groups(#"^struct \$Bool \((%[0-9]+)\)$"#, in: rhs) {
                assign(state.values[fields[0]] ?? .unknown); return true
            }
            if let fields = Pattern.groups(#"^struct_extract (%[0-9]+), #Bool._value$"#, in: rhs) {
                assign(state.values[fields[0]] ?? .unknown); return true
            }
            if let fields = Pattern.groups(#"^apply (%[0-9]+)\(([^)]*)\) : (.*)$"#, in: rhs),
               case .function(let callee) = state.values[fields[0]] {
                let ids = fields[1].isEmpty ? [] : fields[1].components(separatedBy: ", ")
                let arguments = ids.map { state.values[$0] ?? .unknown }
                let sdk = graph.functions[callee]?.hasProjectRuntimeContext != true
                if sdk, callee == stringLiteralABI, arguments.count == 4,
                   case .text(let value) = arguments[0], case .integer(let count) = arguments[1],
                   count == value.utf8.count, case .integer(let ascii) = arguments[2],
                   (ascii == 0 || ascii == -1 || ascii == 1),
                   ascii == 0 || value.utf8.allSatisfy({ $0 < 128 }), arguments[3] == .metatype("String") {
                    assign(.text(value)); return true
                }
                if sdk, callee == stringEqual, arguments.count == 3, arguments[2] == .metatype("String"),
                   case .text(let lhs) = arguments[0], case .text(let rhs) = arguments[1] {
                    assign(.integer(lhs == rhs ? 1 : 0)); return true
                }
                // Constant results are authenticated by a separate binding.
                // Arguments must be absent or only a concrete static metatype.
                if let value = constants[callee], arguments.allSatisfy({ if case .metatype = $0 { return true }; return false }) {
                    assign(value); return true
                }
                assign(.unknown); invalidateMemory(&state); return true
            }
            if rhs.hasPrefix("destroy_addr ") || rhs.hasPrefix("dealloc_stack ") {
                if let operand = rhs.split(separator: " ").last, case .address(let key) = state.values[String(operand)] {
                    write(.unknown, to: key, state: &state)
                } else { invalidateMemory(&state) }
                return true
            }
            let opcode = rhs.prefix { $0 != " " }
            if ["strong_retain", "strong_release", "retain_value", "release_value", "destroy_value", "end_lifetime",
                "fix_lifetime", "debug_value", "debug_value_addr", "end_access", "end_borrow"].contains(String(opcode)) {
                // ARC can execute code, but cannot change immutable SSA values.
                // Invalidate address-backed values across opaque destruction.
                if opcode.contains("release") || opcode == "destroy_value" { invalidateMemory(&state) }
                return true
            }
            // Unknown definitions never inherit an SSA value. Unknown writes
            // and calls can invalidate stack aliases, not make a value constant.
            assign(.unknown); invalidateMemory(&state)
            return true
        }
    }

    private static func matches(_ pattern: String, _ value: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let text = value as NSString
        return regex.matches(in: value, range: NSRange(location: 0, length: text.length)).map { text.substring(with: $0.range) }
    }
}

extension DependencyGraph {
    /// The bindings are established by the source/compiler contract layer.
    /// This layer refuses old, conflicting or partial edge inventories and
    /// only removes direct references proven unreachable in captured SIL.
    func applyingBranchConstants(_ constants: [String: SILBranchReferences.Value]) -> Self {
        var result = self
        for (id, edges) in branchExcludedEdges(constants) { result.functions[id]?.dependencies.subtract(edges) }
        return result
    }

    func branchExcludedEdges(_ constants: [String: SILBranchReferences.Value]) -> [String: Set<String>] {
        guard !constants.isEmpty else { return [:] }
        var result: [String: Set<String>] = [:]
        for (id, node) in functions {
            guard let body = node.branchReferences, let refs = node.compilerReferences,
                  !refs.isDisjoint(with: constants.keys),
                  let independent = node.independentDependencies,
                  node.dependencies == refs.union(independent), body.inventory == refs,
                  let reachable = body.reachable(constants: constants, graph: self), reachable.isSubset(of: refs) else { continue }
            let excluded = refs.subtracting(reachable).subtracting(independent)
            if !excluded.isEmpty { result[id] = excluded }
        }
        return result
    }
}
