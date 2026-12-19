// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

/// Preserve substitutions without conflating every invocation of a generic
/// body. The ordinary body remains available for unknown and escaped calls.
enum SILGenericDispatch {
    static let witnessPrefix = "@generic-witness:"
    static let proofVersion = 2

    struct Body: Codable, Equatable, Sendable {
        var version = SILGenericDispatch.proofVersion
        var module: String
        var parameters: [String]
        var parameterOperands: [String: Int]
        var calls: [String: Set<Call>]
        var witnesses: [String: Set<String>]
        /// Bound graph edges supplied only by a generic witness that stayed broad.
        /// Nil predates dispatch binding or edge provenance capture.
        var unresolvedTargets: Set<String>? = nil
    }

    struct Call: Codable, Hashable, Sendable {
        var substitutions: [String]
        var origins: [Int: String]
        var orderKey: String {
            substitutions.joined(separator: "\t") + "\n" + origins.sorted { $0.key < $1.key }
                .map { String($0.key) + ":" + $0.value }.joined(separator: "\t")
        }
    }

    private static let reference = try! NSRegularExpression(pattern: #"^(%\w+) = function_ref @([^\s:]+) : "#)
    private static let values = try! NSRegularExpression(pattern: #"%\w+"#)
    private static let symbols = try! NSRegularExpression(pattern: #"@([^\s:]+)"#)
    private static let apply = try! NSRegularExpression(pattern: #"^(?:apply|try_apply|begin_apply)(?: \[[^\]]*\])* (%\w+)<"#)
    private static let witness = try! NSRegularExpression(pattern: #"witness_method \$([\w.]+), #([^\s:]+)"#)
    private static let method = try! NSRegularExpression(pattern: #"\b\w+_method\b.*#([^\s:]+)"#)
    private static let input = try! NSRegularExpression(pattern: #"(%\w+) : "#)
    private static let resultCall = try! NSRegularExpression(pattern: #"^(%\w+) = apply(?: \[[^\]]*\])* (%\w+)\("#)
    private static let store = try! NSRegularExpression(pattern: #"^store (%\w+) to(?: \[[^\]]*\])* (%\w+)(?:\s*:|\s*$)"#)
    private static let load = try! NSRegularExpression(pattern: #"^(%\w+) = load(?: \[[^\]]*\])* (%\w+)(?:\s*:|\s*$)"#)
    private static let parameters = try! NSRegularExpression(pattern: #"> \(([^()]*)\) -> "#)
    private static let witnessSelf = try! NSRegularExpression(pattern: #"@convention\(witness_method: [\w.]+\) \((?:@in_guaranteed|@guaranteed|@owned) [\w.]+\) -> [\w.]+ \{$"#)

    /// Streaming use audit: conversions, captures, returns, storage and unused
    /// references keep that entire callee edge broad, even beside a direct call.
    struct Builder {
        struct Reference {
            var symbol: String
            var calls = Set<Call>()
            var opaque = false
        }
        var module: String
        var parameters: [String]?
        var parameterOperands: [String: Int] = [:]
        var origins: [String: String] = [:]
        var hasWitnessSelf: Bool
        var references: [String: Reference] = [:]
        var opaqueSymbols = Set<String>()
        var witnesses: [String: Set<String>] = [:]
        var opaqueMethods = Set<String>()
        var complete = true

        init(header: String, module: String) {
            self.module = module
            hasWitnessSelf = SILGenericDispatch.witnessSelf.firstMatch(in: header, range: NSRange(header.startIndex..., in: header)) != nil
            parameters = header.contains("each ") ? nil : SILParser.genericParameterOrder(in: header)
            if !header.contains("@out "), let fields = Pattern.groups(SILGenericDispatch.parameters, in: header),
               let arguments = SILGenericDispatch.parameterArguments(fields[0]) {
                for (index, argument) in arguments.enumerated() {
                    let name = argument.split(whereSeparator: \.isWhitespace).last.map(String.init) ?? ""
                    if parameters?.contains(name) == true { parameterOperands[name] = index }
                }
            }
        }

        mutating func consume(_ raw: String) {
            let line = raw.components(separatedBy: ", loc ")[0].components(separatedBy: ", scope ")[0]
                .components(separatedBy: " // ")[0]
            if hasWitnessSelf, line.hasPrefix("bb0("), let fields = Pattern.groups(input, in: line) {
                origins[fields[0]] = "@witness-self"
            }
            if line.hasPrefix("//") || line.hasPrefix("[") || line.hasPrefix("debug_value") || line.hasPrefix("bb") { return }
            if let fields = Pattern.groups(reference, in: line) {
                references[fields[0]] = Reference(symbol: fields[1]); return
            }
            if let fields = Pattern.groups(resultCall, in: line), let callee = references[fields[1]]?.symbol {
                origins[fields[0]] = callee
            } else if let fields = Pattern.groups(store, in: line) {
                origins[fields[1]] = origins[fields[0]]
            } else if let fields = Pattern.groups(load, in: line) {
                origins[fields[0]] = origins[fields[1]]
            }
            let rhs = line.range(of: " = ").map { String(line[$0.upperBound...]) } ?? line
            var applied: String?
            if let match = apply.firstMatch(in: rhs, range: NSRange(rhs.startIndex..., in: rhs)) {
                let value = (rhs as NSString).substring(with: match.range(at: 1))
                let tail = (rhs as NSString).substring(from: match.range.location + match.range.length)
                // Compound substitutions, existentials and associated types
                // retain broad edges rather than guessing a conformance.
                if references[value] != nil, let end = tail.firstIndex(of: ">"), tail[tail.index(after: end)...].hasPrefix("(") {
                    let arguments = tail[..<end].components(separatedBy: ", ")
                    let operands = tail[tail.index(end, offsetBy: 2)...].prefix { $0 != ")" }.components(separatedBy: ", ")
                    if !arguments.isEmpty, arguments.allSatisfy(SILGenericDispatch.nominal) {
                        let evidence = Dictionary(uniqueKeysWithValues: operands.enumerated().compactMap { index, operand in
                            origins[operand].map { (index, $0) }
                        })
                        references[value]!.calls.insert(Call(substitutions: arguments, origins: evidence)); applied = value
                    }
                }
            }
            var consumedCallee = false
            for match in values.matches(in: rhs, range: NSRange(rhs.startIndex..., in: rhs)) {
                let value = (rhs as NSString).substring(with: match.range)
                if value == applied && !consumedCallee { consumedCallee = true }
                else { references[value]?.opaque = true }
            }
            for match in symbols.matches(in: rhs, range: NSRange(rhs.startIndex..., in: rhs)) {
                opaqueSymbols.insert((rhs as NSString).substring(with: match.range(at: 1)))
            }
            if rhs.hasPrefix("witness_method ") {
                guard let fields = Pattern.groups(witness, in: line) else { complete = false; return }
                witnesses[fields[1].components(separatedBy: "!")[0], default: []].insert(fields[0])
            } else if let fields = Pattern.groups(method, in: line) {
                opaqueMethods.insert(fields[0].components(separatedBy: "!")[0])
            }
        }

        func finish() -> Body? {
            guard complete, let parameters else { return nil }
            var opaque = opaqueSymbols, calls: [String: Set<Call>] = [:]
            for ref in references.values {
                if ref.opaque || ref.calls.isEmpty { opaque.insert(ref.symbol) }
                calls[ref.symbol, default: []].formUnion(ref.calls)
            }
            for symbol in opaque { calls.removeValue(forKey: symbol) }
            guard !calls.isEmpty || !witnesses.isEmpty else { return nil }
            return Body(module: module, parameters: parameters, parameterOperands: parameterOperands, calls: calls,
                        witnesses: witnesses.filter { !opaqueMethods.contains($0.key) })
        }
    }

    private static func nominal(_ name: String) -> Bool {
        !name.isEmpty && name.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { part in
            !part.isEmpty && part.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
        }
    }

    /// Nested type arguments occupy one SIL operand. Malformed or unsupported
    /// lists supply no positional proof rather than shifting another argument's origin.
    private static func parameterArguments(_ input: String) -> [Substring]? {
        guard !input.contains("\"") else { return nil }
        var closers = [Character](), previous: Character?, balanced = true
        let arguments = input.split(omittingEmptySubsequences: false) { character in
            defer { previous = character }
            switch character {
            case "(": closers.append(")")
            case "[": closers.append("]")
            case "<": closers.append(">")
            case ">" where previous == "-": break
            case ")", "]", ">": if closers.popLast() != character { balanced = false }
            default: break
            }
            return character == "," && closers.isEmpty
        }
        guard balanced, closers.isEmpty,
              arguments.allSatisfy({ !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else { return nil }
        return arguments
    }

    private struct ReceiverType: Hashable {
        var name: String
        var module: String
    }

    /// Track dispatch provenance while candidate edges are added. Independent
    /// direct or concrete edges take precedence when they reach the same target.
    struct DispatchEdges {
        private var declarations: Set<String>
        private var possible: Set<String>
        private var known: Set<String>

        init?(_ node: FunctionNode) {
            guard let body = node.genericDispatch, body.version == proofVersion else { return nil }
            declarations = Set(body.witnesses.compactMap { declaration, receivers in
                node.dynamicDeclarations.contains(declaration) && receivers.contains { receiver in
                    body.parameters.contains(String(receiver.prefix { $0 != "." }))
                } ? declaration : nil
            })
            guard !declarations.isEmpty else { return nil }
            possible = body.unresolvedTargets ?? []
            known = node.dependencies.subtracting(possible)
        }

        mutating func record(_ targets: Set<String>, for declaration: String) {
            if declarations.contains(declaration) { possible.formUnion(targets) }
            else { known.formUnion(targets) }
        }

        mutating func recordKnown(_ targets: Set<String>) { known.formUnion(targets) }

        var unresolvedTargets: Set<String> { possible.subtracting(known) }
    }

    static func hasUnresolvedDispatch(on path: [String], in graph: DependencyGraph) -> Bool {
        zip(path, path.dropFirst()).contains { caller, callee in
            guard let body = graph.functions[caller]?.genericDispatch, body.version == proofVersion else { return false }
            return body.unresolvedTargets?.contains(callee) == true
        }
    }

    /// Create contextual vertices before ordinary dispatch expansion. All graph
    /// queries, including dense indexes and mappings, traverse the same edges.
    /// Copies retain their source regions so body edits reach every context.
    static func specialize(_ graph: inout DependencyGraph, tables: [String: Set<String>], compiler: String?) {
        let originals = graph.functions
        let bodies = originals.compactMapValues { node -> Body? in
            guard let body = node.genericDispatch, body.version == proofVersion,
                  node.captureModules == [body.module], node.compilerReferences != nil,
                  node.resolvedDynamicDeclarations.isEmpty else { return nil }
            return body
        }
        var relevant = Set(bodies.filter { id, body in
            originals[id]?.hasProjectRuntimeContext == true &&
                !Set(body.witnesses.values.flatMap { $0 }).isDisjoint(with: body.parameters)
        }.keys)
        var callers: [String: Set<String>] = [:]
        for (id, body) in bodies where !body.parameters.isEmpty && originals[id]?.hasProjectRuntimeContext == true {
            for callee in body.calls.keys { callers[callee, default: []].insert(id) }
        }
        var pending = Array(relevant)
        while let callee = pending.popLast() {
            for caller in callers[callee] ?? [] where relevant.insert(caller).inserted { pending.append(caller) }
        }
        // SIL omits module qualifiers even for two distinct same-named types.
        // Only constructors and witness self operands with compiler-authenticated
        // nominal identities can introduce a concrete binding. Other inputs stay
        // broad; already-bound generic parameters need no new identity guess.
        var identitySymbols = Set<String>()
        for (id, body) in bodies {
            for (callee, calls) in body.calls where relevant.contains(callee) {
                for call in calls {
                    for origin in call.origins.values {
                        identitySymbols.insert(origin == "@witness-self" ? id : origin)
                    }
                }
            }
        }
        let identities = receiverIdentities(identitySymbols, compiler: compiler)
        var work: [(id: String, original: String, bindings: [String: ReceiverType])] = originals.keys.sorted().map { ($0, $0, [:]) }
        var contexts: [String: Int] = [:], created = Set<String>(), cursor = 0
        func instantiate(_ callee: String, arguments: [ReceiverType]) -> String? {
            guard relevant.contains(callee), let body = bodies[callee], !body.parameters.isEmpty,
                  body.parameters.count == arguments.count, arguments.count <= 8 else { return nil }
            let id = callee + "@generic:" + arguments.map { $0.module + ":" + $0.name }.joined(separator: ",")
            if created.contains(id) { return id }
            // Exhausting a budget keeps the original broad body.
            guard originals[id] == nil, created.count < 4096, contexts[callee, default: 0] < 32 else { return nil }
            created.insert(id); contexts[callee, default: 0] += 1
            work.append((id, callee, Dictionary(uniqueKeysWithValues: zip(body.parameters, arguments))))
            return id
        }
        while cursor < work.count {
            let item = work[cursor]; cursor += 1
            guard var node = originals[item.original], let body = bodies[item.original] else { continue }
            node.id = item.id
            func resolve(_ name: String, origin: String? = nil) -> ReceiverType? {
                if let bound = item.bindings[name] { return bound }
                guard !body.parameters.contains(String(name.prefix { $0 != "." })),
                      !name.contains("τ_"), name != "Self", nominal(name), let origin else { return nil }
                let identity = origin == "@witness-self" ? identities[item.original]?.witness : identities[origin]?.constructor
                guard let identity, identity.name == name || identity.module + "." + identity.name == name else { return nil }
                return ReceiverType(name: name, module: identity.module)
            }
            if !item.bindings.isEmpty {
                for (declaration, receivers) in body.witnesses where node.dynamicDeclarations.contains(declaration) {
                    var exact = Set<String>(), complete = true
                    for receiver in receivers {
                        guard let type = resolve(receiver) else { complete = false; break }
                        let key = declaration + "@witness:" + type.name
                        let scoped = witnessPrefix + type.module + ":" + key
                        guard let targets = tables[scoped], targets.count == 1,
                              targets.allSatisfy({ originals[$0] != nil }), tables[key] == targets else { complete = false; break }
                        exact.insert(key)
                    }
                    if complete && !exact.isEmpty {
                        node.dynamicDeclarations.remove(declaration)
                        node.dynamicDeclarations.formUnion(exact)
                        let origins = node.dynamicDeclarationModules?.removeValue(forKey: declaration)
                        for key in exact { node.dynamicDeclarationModules?[key] = origins }
                    }
                }
                // A concrete binding can still lack a unique captured witness.
                // Preserve its evidence so broad edges remain visibly uncertain.
                if node.dynamicDeclarations.isDisjoint(with: body.witnesses.keys) {
                    node.genericDispatch = nil
                }
            }
            for (callee, substitutions) in body.calls.sorted(by: { $0.key < $1.key }) where node.compilerReferences?.contains(callee) == true && node.dependencies.contains(callee) {
                var targets = Set<String>(), complete = true
                for call in substitutions.sorted(by: { $0.orderKey < $1.orderKey }) {
                    let types = call.substitutions.enumerated().compactMap { index, name -> ReceiverType? in
                        let parameter = bodies[callee]?.parameters.indices.contains(index) == true ? bodies[callee]!.parameters[index] : ""
                        let operand = bodies[callee]?.parameterOperands[parameter]
                        return resolve(name, origin: operand.flatMap { call.origins[$0] })
                    }
                    guard types.count == call.substitutions.count, let target = instantiate(callee, arguments: types) else { complete = false; break }
                    targets.insert(target)
                }
                if complete && !targets.isEmpty {
                    node.dependencies.remove(callee); node.dependencies.formUnion(targets)
                }
            }
            graph.functions[item.id] = node
        }
    }

    private struct Identity {
        var constructor: ReceiverType?
        var witness: ReceiverType?
    }

    private static func receiverIdentities(_ symbols: Set<String>, compiler: String?) -> [String: Identity] {
        let constructor = try! NSRegularExpression(pattern: #"^([\w.]+)\.(?:__allocating_init|init)\([^()]*\) -> \1$"#)
        let witness = try! NSRegularExpression(pattern: #"^protocol witness for .+ in conformance ([\w.]+) : [\w.]+ in \w+$"#)
        func type(_ name: String) -> ReceiverType? {
            guard let separator = name.firstIndex(of: ".") else { return nil }
            return ReceiverType(name: String(name[name.index(after: separator)...]), module: String(name[..<separator]))
        }
        return SILOwnership.demangledNames(symbols.sorted(), compiler: compiler).compactMapValues { name in
            if let fields = Pattern.groups(constructor, in: name), let type = type(fields[0]) { return Identity(constructor: type) }
            if let fields = Pattern.groups(witness, in: name), let type = type(fields[0]) { return Identity(witness: type) }
            return nil
        }
    }
}
