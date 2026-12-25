// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

extension SwiftTestingRuntimeProof {
    /// Intraprocedural continuation ownership, separate from callback effects.
    /// Every reachable normal exit consumes the borrowed input once. Setup
    /// may fail before invocation, but an error exit never invokes it twice.
    /// Only a compiler noescape Sendable conversion may alias the input.
    /// Storage, capture, loops, repeated calls and skipped exits stay unsupported.
    struct ScopeFlow: Codable, Equatable, Sendable {
        var version = 3
        var parameter: Int
        var forwards: [String: Int]
        var modeledOperations: Bool
        var errorMaySkipContinuation: Bool? = false
        var escapingForwardedErrors: [String]? = []
    }

    static func scopeFlow(_ rawLines: [String]) -> ScopeFlow? {
        let callbackType = #"@noescape (?:@Sendable )?@async @callee_guaranteed \(\) -> @error any Error"#
        guard rawLines.first?.range(of: callbackType, options: .regularExpression) != nil else { return nil }
        let lines = rawLines.map {
            $0.components(separatedBy: ", loc ")[0].components(separatedBy: ", scope ")[0]
                .components(separatedBy: " // ")[0].trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty && !$0.hasPrefix("//") }
        guard let header = lines.first, !header.contains("@inout "),
              let entry = lines.first(where: { $0.hasPrefix("bb0(") }) else { return nil }
        let parameters = try! NSRegularExpression(pattern: #"(%\d+) : (?:@closureCapture )?\$"#)
        let callback = try! NSRegularExpression(pattern: #"(%\d+) : (?:@closureCapture )?\$("# + callbackType + #")(?=, %\d+ :|\):)"#)
        func groups(_ expression: NSRegularExpression, _ text: String) -> [[String]] {
            expression.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { match in
                (1..<match.numberOfRanges).map { (text as NSString).substring(with: match.range(at: $0)) }
            }
        }
        let inputs = groups(callback, entry)
        guard inputs.count == 1 else { return nil }
        let input = inputs[0][0]
        var borrowed = [input: inputs[0][1]]
        let ids = groups(parameters, entry).map { $0[0] }
        guard let position = ids.firstIndex(of: input) else { return nil }
        let values = try! NSRegularExpression(pattern: #"%\d+"#)
        let reference = try! NSRegularExpression(pattern: #"^(%\d+) = function_ref @([^ ]+) : "#)
        let call = try! NSRegularExpression(pattern: #"^(?:try_apply|apply) (%\d+)(?:<.*>)?\(([^)]*)\) : "#)
        let blockNames = try! NSRegularExpression(pattern: #"\bbb\d+\b"#)
        var references: [String: String] = [:], blocks: [String: (calls: Int, next: [String], exit: String?)] = [:]
        var current: String?, forwards: [String: Int] = [:], modeled = true, nilActors = Set<String>()
        var forwardedErrors: [String: Set<String>] = [:]
        for line in lines.dropFirst() {
            if line.hasPrefix("bb") {
                let name = String(line.prefix { $0 != "(" && $0 != ":" })
                guard blocks[name] == nil, current == nil || blocks[current!]?.exit != nil || blocks[current!]?.next.isEmpty == false else { return nil }
                blocks[name] = (0, [], nil); current = name; continue
            }
            guard let current, let block = blocks[current], block.exit == nil, block.next.isEmpty else { return nil }
            if line.hasPrefix("debug_value ") || line.hasPrefix("debug_value_addr ") { continue }
            if let fields = Pattern.groups(reference, in: line) { references[fields[0]] = fields[1]; continue }
            let rhs = line.range(of: " = ").map { String(line[$0.upperBound...]) } ?? line
            let op = String(rhs.prefix { $0 != " " })
            let usesInput = values.matches(in: rhs, range: NSRange(rhs.startIndex..., in: rhs)).contains {
                borrowed[(rhs as NSString).substring(with: $0.range)] != nil
            }
            if usesInput, op == "convert_function" {
                // Swift's TestScoping witness can drop Sendable to call a
                // non-Sendable implementation. Both sides must retain the
                // exact borrowed async/throwing signature; no actor, escape,
                // result, parameter or error conversion is authorized here.
                guard let converted = Pattern.groups(#"^(%\d+) = convert_function (%\d+)(?: : \$(.*))? to \$(.*)$"#, in: line),
                      let original = borrowed[converted[1]],
                      converted[2].isEmpty || converted[2] == original,
                      converted[3].range(of: "^" + callbackType + "$", options: .regularExpression) != nil,
                      original.replacingOccurrences(of: "@Sendable ", with: "") ==
                        converted[3].replacingOccurrences(of: "@Sendable ", with: ""),
                      borrowed[converted[0]] == nil else { return nil }
                borrowed[converted[0]] = converted[3]
                continue
            }
            if let fields = Pattern.groups(call, in: rhs) {
                let args = fields[1].isEmpty ? [] : fields[1].components(separatedBy: ", ")
                if usesInput {
                    if borrowed[fields[0]] != nil { guard args.isEmpty else { return nil } }
                    else {
                        guard let target = references[fields[0]], args.filter({ borrowed[$0] != nil }).count == 1,
                              let index = args.firstIndex(where: { borrowed[$0] != nil }), forwards[target].map({ $0 == index }) ?? true else { return nil }
                        forwards[target] = index
                        if op == "try_apply" {
                            let destinations = blockNames.matches(in: rhs, range: NSRange(rhs.startIndex..., in: rhs))
                                .map { (rhs as NSString).substring(with: $0.range) }
                            guard destinations.count == 2, let failure = destinations.last else { return nil }
                            forwardedErrors[target, default: []].insert(failure)
                        }
                    }
                    blocks[current]!.calls += 1
                } else if references[fields[0]] == nil { modeled = false }
            } else if usesInput { return nil }
            switch op {
            case "try_apply", "br", "cond_br", "switch_enum", "switch_enum_addr":
                let successors = blockNames.matches(in: rhs, range: NSRange(rhs.startIndex..., in: rhs)).map { (rhs as NSString).substring(with: $0.range) }
                guard !successors.isEmpty else { return nil }
                blocks[current]!.next = successors
            case "return", "throw": blocks[current]!.exit = op
            case "unreachable":
                // Swift Testing's throwing generic assertion helper can have
                // a compiler-impossible error successor. It cannot return
                // normally or skip into another block. This is termination
                // evidence only: the ordinary effect proof remains open.
                blocks[current]!.exit = op
                modeled = false
            case "enum":
                if rhs == "enum $Optional<any Actor>, #Optional.none!enumelt", let end = line.range(of: " = ") {
                    nilActors.insert(String(line[..<end.lowerBound]))
                }
            case "hop_to_executor":
                if !nilActors.contains(String(rhs.dropFirst("hop_to_executor ".count))) { modeled = false }
            case "apply", "alloc_stack", "dealloc_stack", "load", "integer_literal", "float_literal", "struct", "tuple",
                 "tuple_extract", "struct_extract", "metatype", "increment_profiler_counter": break
            default: modeled = false
            }
        }
        guard blocks.count <= 64 else { return nil }
        var active = Set<String>(), completed = Set<String>(), normalExit = false, invokedErrorExit = false, earlyFailure = false
        func visit(_ id: String, calls: Int) -> Bool {
            let key = id + ":" + String(calls)
            if completed.contains(key) { return true }
            guard !active.contains(id), let block = blocks[id], calls + block.calls <= 1 else { return false }
            active.insert(id)
            let count = calls + block.calls
            let result: Bool
            if block.exit == "return" {
                result = count == 1
                normalExit = normalExit || result
            } else if block.exit == "throw" {
                result = true // The bound above permits zero or one invocation.
                earlyFailure = earlyFailure || count == 0
                invokedErrorExit = invokedErrorExit || count == 1
            } else if block.exit == "unreachable" {
                result = true
            } else {
                result = !block.next.isEmpty && block.next.allSatisfy { visit($0, calls: count) }
            }
            active.remove(id)
            if result { completed.insert(key) }
            return result
        }
        guard visit("bb0", calls: 0), normalExit || invokedErrorExit else { return nil }
        // A forwarded scope may itself fail before invoking the input. Its
        // caller must propagate that failure, rather than catch it and return
        // normally as though the continuation had run.
        func escapes(_ id: String, active: Set<String>) -> Bool {
            guard !active.contains(id), let block = blocks[id], block.calls == 0 else { return false }
            if let exit = block.exit { return exit == "throw" || exit == "unreachable" }
            return !block.next.isEmpty && block.next.allSatisfy { escapes($0, active: active.union([id])) }
        }
        let escaping = forwardedErrors.keys.filter { target in
            forwardedErrors[target]?.allSatisfy { escapes($0, active: []) } == true
        }.sorted()
        return ScopeFlow(parameter: position, forwards: forwards, modeledOperations: modeled,
                         errorMaySkipContinuation: earlyFailure, escapingForwardedErrors: escaping)
    }

    static func continuationBounded(_ root: String, in graph: DependencyGraph) -> Bool {
        var active = Set<String>(), complete: [String: Bool] = [:]
        // A successful proof also records whether an error can precede the
        // actual invocation, including through nested forwarding scopes.
        func visit(_ id: String) -> Bool? {
            if let previous = complete[id] { return previous }
            guard active.insert(id).inserted else { return nil }
            if let node = graph.functions[id], let callback = SwiftTestingTaskLocalProof.continuation(node, in: graph) {
                guard let earlyFailure = visit(callback) else { return nil }
                active.remove(id); complete[id] = earlyFailure; return earlyFailure
            }
            guard let flow = graph.functions[id]?.swiftTestingScopeFlow, [1, 2, 3].contains(flow.version) else { return nil }
            let escaping = Set(flow.escapingForwardedErrors ?? [])
            guard escaping.count == (flow.escapingForwardedErrors?.count ?? 0),
                  escaping.isSubset(of: Set(flow.forwards.keys)),
                  (flow.version == 1 ? flow.errorMaySkipContinuation != true && escaping.isEmpty :
                    flow.errorMaySkipContinuation != nil && flow.escapingForwardedErrors != nil) else { return nil }
            var earlyFailure = flow.errorMaySkipContinuation == true
            for (callee, position) in flow.forwards {
                guard (graph.functions[callee]?.swiftTestingScopeFlow?.parameter ?? graph.functions[callee]?.swiftTestingTaskLocal?.parameter) == position,
                      let calleeFailure = visit(callee) else { return nil }
                if calleeFailure {
                    guard escaping.contains(callee) else { return nil }
                    earlyFailure = true
                }
            }
            active.remove(id); complete[id] = earlyFailure; return earlyFailure
        }
        return visit(root) != nil
    }
}
