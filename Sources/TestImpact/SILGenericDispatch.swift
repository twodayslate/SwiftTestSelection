// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

/// Preserve substitutions without conflating every invocation of a generic
/// body. The ordinary body remains available for unknown and escaped calls.
enum SILGenericDispatch {
    static let witnessPrefix = "@generic-witness:"
    static let proofVersion = 9

    static func baseProtocolKey(module: String, receiver: String, derived: String) -> String {
        "@generic-base:\(module):\(receiver):\(derived)"
    }

    static func directProtocolKey(module: String, receiver: String) -> String {
        "@generic-direct:\(module):\(receiver)"
    }

    struct Body: Codable, Equatable, Sendable {
        var version = SILGenericDispatch.proofVersion
        var module: String
        var parameters: [String]
        var parameterOperands: [String: Int]
        var calls: [String: Set<Call>]
        var witnesses: [String: Set<String>]
        /// The definition and the forwarding reference can come from different SIL fragments.
        var defaultMethod: String? = nil
        /// The witnessed protocol on a thunk, or the direct constraints on a method's Self.
        var receiverProtocols: [String]? = nil
        /// Bound graph edges supplied only by a generic witness that stayed broad.
        /// Nil predates dispatch binding or edge provenance capture.
        var unresolvedTargets: Set<String>? = nil

        /// Earlier versions from 2 onward recorded the same broad witness edges. They can still
        /// explain uncertainty, though only current evidence can narrow calls.
        var supportsDispatchEdges: Bool { (2...proofVersion).contains(version) }
    }

    struct Call: Codable, Hashable, Sendable {
        var substitutions: [String]
        var origins: [Int: String]
        var forwardedMethod: String? = nil
        var orderKey: String {
            substitutions.joined(separator: "\t") + "\n" + origins.sorted { $0.key < $1.key }
                .map { String($0.key) + ":" + $0.value }.joined(separator: "\t") + "\n" + (forwardedMethod ?? "")
        }
    }

    private static let reference = try! NSRegularExpression(pattern: #"^(%\w+) = function_ref @([^\s:]+) : "#)
    private static let values = try! NSRegularExpression(pattern: #"%\w+"#)
    private static let symbols = try! NSRegularExpression(pattern: #"@([^\s:]+)"#)
    private static let apply = try! NSRegularExpression(pattern: #"^(?:apply|try_apply|begin_apply)(?: \[[^\]]*\])* (%\w+)<"#)
    private static let witness = try! NSRegularExpression(pattern: #"witness_method \$([\w.]+), #([^\s:]+)"#)
    private static let method = try! NSRegularExpression(pattern: #"\b\w+_method\b.*#([^\s:]+)"#)
    private static let resultCall = try! NSRegularExpression(pattern: #"^(%\w+) = apply(?: \[[^\]]*\])* (%\w+)\("#)
    private static let store = try! NSRegularExpression(pattern: #"^store (%\w+) to(?: \[[^\]]*\])* (%\w+)(?:\s*:|\s*$)"#)
    private static let load = try! NSRegularExpression(pattern: #"^(%\w+) = load(?: \[[^\]]*\])* (%\w+)(?:\s*:|\s*$)"#)
    private static let parameters = try! NSRegularExpression(pattern: #"> \(([^()]*)\) -> "#)

    /// Streaming use audit: conversions, captures, returns, storage and unused
    /// references keep that entire callee edge broad, even beside a direct call.
    struct Builder {
        private struct Reference {
            var symbol: String
            var forwarding: (apply: String, method: String)?
            var calls = Set<Call>()
            var opaque = false
        }
        var module: String
        var parameters: [String]?
        var parameterOperands: [String: Int] = [:]
        var origins: [String: String] = [:]
        private var layout: MethodLayout?
        private var entry: [String]?
        private var pendingReceiver: ReceiverOperand?
        private var references: [String: Reference] = [:]
        var opaqueSymbols = Set<String>()
        var witnesses: [String: Set<String>] = [:]
        var opaqueMethods = Set<String>()
        var complete = true

        init(header: String, module: String) {
            self.module = module
            parameters = header.contains("each ") ? nil : SILParser.genericParameterOrder(in: header)
            if header.contains(" : $@convention(witness_method: ") || header.contains(" : $@convention(method) <") {
                layout = MethodLayout(declaration: String(header.dropLast(2)))
            }
            if layout == nil, !header.contains("@out "), let fields = Pattern.groups(SILGenericDispatch.parameters, in: header),
               let arguments = SILGenericDispatch.parameterArguments(fields[0]) {
                for (index, argument) in arguments.enumerated() {
                    let name = argument.split(whereSeparator: \.isWhitespace).last.map(String.init) ?? ""
                    if parameters?.contains(name) == true { parameterOperands[name] = index }
                }
            }
        }

        mutating func consume(_ raw: String, prefix: String? = nil) {
            let line = prefix ?? raw.silInstructionPrefix()
            if let layout, line.hasPrefix("bb0(") {
                guard entry == nil else { complete = false; return }
                entry = layout.entryOperands(line)
                guard let entry else { self.layout = nil; return }
                if let binder = layout.binder { parameterOperands[binder] = layout.selfIndex }
                else { pendingReceiver = ReceiverOperand(value: entry[layout.selfIndex], convention: layout.receiverConvention) }
                return
            }
            if line.hasPrefix("//") || line.hasPrefix("[") || line.hasPrefix("debug_value") { return }
            if line.containsASCII(" = function_ref "), let fields = Pattern.groups(reference, in: line) {
                var ref = Reference(symbol: fields[1])
                if let layout, layout.binder == nil, let entry, let method = MethodLayout(declaration: line),
                   let operands = method.forwardedOperands(from: layout, entry: entry, receiver: pendingReceiver),
                   let canonical = method.canonicalType {
                    let apply = "apply \(fields[0])<\(layout.receiver)>(\(operands.joined(separator: ", "))) : $\(method.type)"
                    ref.forwarding = (apply, canonical)
                }
                pendingReceiver = nil
                references[fields[0]] = ref
                return
            }
            if let receiver = pendingReceiver, let layout, let entry {
                pendingReceiver = receiver.adapted(by: line, type: layout.receiver, entry: entry)
            }
            if line.hasPrefix("bb") { return }
            if line.containsASCII(" = apply "), let fields = Pattern.groups(resultCall, in: line), let callee = references[fields[1]]?.symbol {
                origins[fields[0]] = callee
            } else if line.hasPrefix("store "), let fields = Pattern.groups(store, in: line) {
                origins[fields[1]] = origins[fields[0]]
            } else if line.containsASCII(" = load"), let fields = Pattern.groups(load, in: line) {
                origins[fields[0]] = origins[fields[1]]
            }
            let rhs = line.range(of: " = ").map { String(line[$0.upperBound...]) } ?? line
            var applied: String?
            if !references.isEmpty, rhs.utf8.contains(UInt8(ascii: "<")), let match = apply.firstMatch(in: rhs, range: NSRange(rhs.startIndex..., in: rhs)) {
                let value = (rhs as NSString).substring(with: match.range(at: 1))
                let tail = (rhs as NSString).substring(from: match.range.location + match.range.length)
                // Compound substitutions, existentials and associated types
                // retain broad edges rather than guessing a conformance.
                if references[value] != nil, let end = tail.firstIndex(of: ">"), tail[tail.index(after: end)...].hasPrefix("(") {
                    let arguments = tail[..<end].components(separatedBy: ", ")
                    let operands = tail[tail.index(end, offsetBy: 2)...].prefix { $0 != ")" }.components(separatedBy: ", ")
                    if !arguments.isEmpty, arguments.allSatisfy(SILGenericDispatch.nominal) {
                        var evidence = Dictionary(uniqueKeysWithValues: operands.enumerated().compactMap { index, operand in
                            origins[operand].map { (index, $0) }
                        })
                        // Witness identity is valid only for this exact forwarding apply.
                        // Never propagate it through the ordinary store/load origin map.
                        var forwarded: String?
                        if let forwarding = references[value]?.forwarding, let layout,
                           rhs.trimmingCharacters(in: .whitespaces) == forwarding.apply {
                            evidence[layout.selfIndex] = "@witness-self"
                            forwarded = forwarding.method
                        }
                        references[value]!.calls.insert(Call(substitutions: arguments, origins: evidence, forwardedMethod: forwarded))
                        applied = value
                    }
                }
            }
            if !references.isEmpty {
                var consumedCallee = false
                for match in values.matches(in: rhs, range: NSRange(rhs.startIndex..., in: rhs)) {
                    let value = (rhs as NSString).substring(with: match.range)
                    if value == applied && !consumedCallee { consumedCallee = true }
                    else { references[value]?.opaque = true }
                }
            }
            if rhs.utf8.contains(UInt8(ascii: "@")) {
                for match in symbols.matches(in: rhs, range: NSRange(rhs.startIndex..., in: rhs)) {
                    opaqueSymbols.insert((rhs as NSString).substring(with: match.range(at: 1)))
                }
            }
            if rhs.hasPrefix("witness_method ") {
                guard let fields = Pattern.groups(witness, in: line) else { complete = false; return }
                witnesses[fields[1].components(separatedBy: "!")[0], default: []].insert(fields[0])
            } else if line.utf8.contains(UInt8(ascii: "#")), let fields = Pattern.groups(method, in: line) {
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
                        witnesses: witnesses.filter { !opaqueMethods.contains($0.key) },
                        defaultMethod: entry == nil ? nil : layout?.canonicalType,
                        receiverProtocols: entry == nil ? nil : layout?.receiverProtocols)
        }
    }

    /// Only a direct load of self and a retain of that same reference can
    /// prepare a class receiver before the method reference. Any other
    /// instruction ends this proof, without affecting ordinary origin tracking.
    private struct ReceiverOperand {
        let value: String
        let convention: String

        func adapted(by line: String, type: String, entry: [String]) -> Self? {
            let instruction = line.trimmingCharacters(in: .whitespaces)
            switch convention {
            case "@in_guaranteed":
                guard let fields = Pattern.groups(load, in: instruction), fields[1] == value,
                      !entry.contains(fields[0]) else { return nil }
                let expected = "\(fields[0]) = load \(value)"
                guard instruction == expected || instruction == expected + " : $*" + type else { return nil }
                return Self(value: fields[0], convention: "@guaranteed")
            case "@guaranteed":
                let expected = "strong_retain \(value)"
                guard instruction == expected || instruction == expected + " : $" + type else { return nil }
                return Self(value: value, convention: "@owned")
            default: return nil
            }
        }
    }

    /// A non-generic witness thunk and the single-Self method it forwards to.
    /// SIL lowers a single indirect result before the formal parameters. Only
    /// the final formal of these two conventions can supply the receiver.
    private struct MethodLayout {
        private static let witness = try! NSRegularExpression(pattern: #"^@convention\(witness_method: ([\w.]+)\) \(([^()]*)\) -> (.+)$"#)
        private static let method = try! NSRegularExpression(pattern: #"^@convention\(method\) <(Self|τ_0_0) where (.+)> \(([^()]*)\) -> (.+)$"#)
        private static let constraint = try! NSRegularExpression(pattern: #"^(\w+)((?:\.\w+)*) (:|==) (\S.*)$"#)
        private static let emptyTypeArgument = try! NSRegularExpression(pattern: #"[<,(]\s*,|[<,]\s*[>)]"#)
        private static let bound = try! NSRegularExpression(pattern: #"^(?:~\w+|\w+(?:\.\w+)*(?:<.+>)?)$"#)
        private static let entryArgument = try! NSRegularExpression(pattern: #"^(%\w+) : (?:@noImplicitCopy (?:@_eagerMove )?)?\$(.+)$"#)
        private static let operand = try! NSRegularExpression(pattern: #"^(?:(@\w+) )?(.+)$"#)

        /// Preserve the entire spelling for entry validation and repeated
        /// associated-type substitutions. Only matching wrappers decompose.
        private struct OperandType {
            let spelling: String
            let name: String
            let arguments: [OperandType]

            init?(_ text: String, depth: Int = 0) {
                spelling = text
                if let open = text.firstIndex(of: "<") {
                    name = String(text[..<open])
                    guard depth < 32, nominal(name), text.last == ">",
                          let parts = parameterArguments(String(text[text.index(after: open)...].dropLast())) else { return nil }
                    arguments = parts.compactMap { OperandType($0.trimmingCharacters(in: .whitespaces), depth: depth + 1) }
                    guard arguments.count == parts.count else { return nil }
                } else {
                    guard nominal(text) else { return nil }
                    name = text
                    arguments = []
                }
            }
        }

        private struct Operand {
            let convention: String
            let type: OperandType

            init?(_ text: String) {
                guard let fields = Pattern.groups(MethodLayout.operand, in: text),
                      let type = OperandType(fields[1]) else { return nil }
                convention = fields[0]
                self.type = type
            }

            var entryType: String {
                ["@out", "@in", "@inout", "@in_guaranteed"].contains(convention) ? "*" + type.spelling : type.spelling
            }
        }

        let type: String
        let binder: String?
        let receiverProtocols: [String]
        private let inputs: [Operand]
        private let result: Operand
        var receiver: String { inputs[inputs.count - 1].type.spelling }
        var receiverConvention: String { inputs[inputs.count - 1].convention }
        var selfIndex: Int { inputs.count - 1 + (result.convention == "@out" ? 1 : 0) }

        // SIL references use canonical generic names even when the definition
        // retains source names. Compare the entire method type across fragments.
        var canonicalType: String? {
            binder.map { _ in type.replacingOccurrences(of: #"\bτ_0_0\b"#, with: "Self", options: .regularExpression) }
        }

        init?(declaration: String) {
            guard let marker = declaration.range(of: " : $") else { return nil }
            type = String(declaration[marker.upperBound...]).trimmingCharacters(in: .whitespaces)
            let fields: [String]
            if let witness = Pattern.groups(Self.witness, in: type) {
                binder = nil
                receiverProtocols = [witness[0]]
                fields = witness
            } else if let method = Pattern.groups(Self.method, in: type) {
                binder = method[0]
                // Only direct Self conformances can connect this method to a
                // witness. Keep projections and equalities in the full type
                // comparison without treating them as receiver identities.
                guard let constraints = parameterArguments(method[1]) else { return nil }
                var protocols = [String]()
                for clause in constraints {
                    guard let parts = Pattern.groups(Self.constraint, in: clause.trimmingCharacters(in: .whitespaces)),
                          parts[0] == method[0], Pattern.groups(Self.emptyTypeArgument, in: parts[3]) == nil else { return nil }
                    if parts[2] == ":" {
                        // Superclass specializations and suppressed constraints
                        // (e.g. ~Copyable) stay in the type but cannot prove a protocol.
                        guard Pattern.groups(Self.bound, in: parts[3]) != nil else { return nil }
                        if parts[1].isEmpty, nominal(parts[3]) { protocols.append(parts[3]) }
                    } else {
                        // The balanced right-hand side is opaque. Compare it verbatim
                        // in the canonical signature, including labels and nested types.
                        guard !parts[1].isEmpty else { return nil }
                    }
                }
                guard !protocols.isEmpty else { return nil }
                receiverProtocols = protocols
                fields = Array(method.dropFirst())
            } else { return nil }
            guard let arguments = parameterArguments(fields[1]),
                  let result = Operand(fields[2]), ["", "@out"].contains(result.convention) else { return nil }
            self.result = result
            inputs = arguments.compactMap { Operand($0.trimmingCharacters(in: .whitespaces)) }
            guard inputs.count == arguments.count, let last = inputs.last,
                  ["@in_guaranteed", "@guaranteed", "@owned"].contains(last.convention),
                  last.type.arguments.isEmpty, binder == nil || last.type.name == binder,
                  inputs.dropLast().allSatisfy({ ["", "@inout", "@in", "@in_guaranteed", "@guaranteed", "@owned"].contains($0.convention) })
            else { return nil }
        }

        func entryOperands(_ line: String) -> [String]? {
            let operands = result.convention == "@out" ? [result] + inputs : inputs
            guard line.hasSuffix("):"), let entries = parameterArguments(String(line.dropFirst(4).dropLast(2))),
                  entries.count == operands.count else { return nil }
            var values = [String]()
            for (entry, operand) in zip(entries, operands) {
                guard let fields = Pattern.groups(Self.entryArgument, in: entry.trimmingCharacters(in: .whitespaces)),
                      fields[1] == operand.entryType else { return nil }
                values.append(fields[0])
            }
            return Set(values).count == values.count ? values : nil
        }

        func forwardedOperands(from thunk: MethodLayout, entry: [String], receiver: ReceiverOperand?) -> [String]? {
            guard let binder, inputs.count == thunk.inputs.count else { return nil }
            var operands = entry
            if receiverConvention != thunk.receiverConvention {
                // An owned reference may be borrowed directly. Passing a
                // borrowed reference as owned requires the matching retain.
                guard let receiver, receiver.convention == receiverConvention ||
                    (receiver.convention == "@owned" && receiverConvention == "@guaranteed") else { return nil }
                operands[thunk.selfIndex] = receiver.value
            }
            // Associated types may lower to a concrete type, but must keep the
            // same passing convention. They never supply a receiver identity.
            var substitutions = [binder: thunk.receiver]
            func matches(_ formal: OperandType, _ actual: OperandType) -> Bool {
                if formal.arguments.isEmpty {
                    if let expected = substitutions[formal.name] { return actual.spelling == expected }
                    guard formal.name.hasPrefix(binder + ".") else { return formal.name == actual.spelling }
                    substitutions[formal.name] = actual.spelling
                    return true
                }
                return formal.name == actual.name && formal.arguments.count == actual.arguments.count &&
                    zip(formal.arguments, actual.arguments).allSatisfy { matches($0, $1) }
            }
            let matchesSignature = zip(inputs.dropLast() + [result], thunk.inputs.dropLast() + [thunk.result]).allSatisfy { formal, actual in
                formal.convention == actual.convention && matches(formal.type, actual.type)
            }
            return matchesSignature ? operands : nil
        }
    }

    static func nominal(_ name: String) -> Bool {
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

        /// The default may be declared on a parent or a refining protocol.
        /// Follow each direction independently so a common ancestor alone
        /// cannot establish the relationship.
        func satisfies(_ requirement: String, via protocols: [String], tables: [String: Set<String>]) -> Bool {
            func refines(_ derived: [String], anyOf ancestors: [String]) -> Bool {
                var pending = derived, visited = Set<String>()
                while let current = pending.popLast() {
                    if ancestors.contains(current) { return true }
                    guard visited.insert(current).inserted else { continue }
                    let key = baseProtocolKey(module: module, receiver: name, derived: current)
                    if let bases = tables[key] { pending.append(contentsOf: bases) }
                }
                return false
            }
            if refines(protocols, anyOf: [requirement]) || refines([requirement], anyOf: protocols) { return true }
            // A separate protocol can supply this witness. Both protocols
            // must be reachable from this receiver's declared conformances,
            // possibly through different branches of a refining protocol.
            guard let direct = tables[directProtocolKey(module: module, receiver: name)] else { return false }
            let roots = Array(direct)
            return refines(roots, anyOf: [requirement]) && refines(roots, anyOf: protocols)
        }
    }

    /// Track dispatch provenance while candidate edges are added. Independent
    /// direct or concrete edges take precedence when they reach the same target.
    struct DispatchEdges {
        private var declarations: Set<String>
        private var possible: Set<String>
        private var known: Set<String>

        init?(_ node: FunctionNode) {
            guard let body = node.genericDispatch, body.supportsDispatchEdges else { return nil }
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
            guard let body = graph.functions[caller]?.genericDispatch, body.supportsDispatchEdges else { return false }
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
                        let origin = operand.flatMap { call.origins[$0] }
                        guard let type = resolve(name, origin: origin) else { return nil }
                        if origin == "@witness-self" {
                            guard let forwarded = call.forwardedMethod, let method = bodies[callee],
                                  forwarded == method.defaultMethod, let protocols = method.receiverProtocols,
                                  let requirement = identities[item.original]?.witnessProtocol,
                                  let printed = body.receiverProtocols, printed.count == 1,
                                  printed[0] == requirement || printed[0] == SILConformances.label(requirement),
                                  type.satisfies(requirement, via: protocols, tables: tables) else { return nil }
                        }
                        return type
                    }
                    guard types.count == call.substitutions.count, let target = instantiate(callee, arguments: types) else { complete = false; break }
                    targets.insert(target)
                }
                if complete && !targets.isEmpty {
                    node.dependencies.remove(callee); node.dependencies.formUnion(targets)
                    node.independentDependencies?.formUnion(targets)
                    node.branchReferences = nil
                }
            }
            graph.functions[item.id] = node
        }
    }

    private struct Identity {
        var constructor: ReceiverType?
        var witness: ReceiverType?
        var witnessProtocol: String?
    }

    private static func receiverIdentities(_ symbols: Set<String>, compiler: String?) -> [String: Identity] {
        let constructor = try! NSRegularExpression(pattern: #"^([\w.]+)\.(?:__allocating_init|init)\([^()]*\) -> \1$"#)
        let witness = try! NSRegularExpression(pattern: #"^protocol witness for .+ in conformance ([\w.]+) : ([\w.]+) in \w+$"#)
        func type(_ name: String) -> ReceiverType? {
            guard let separator = name.firstIndex(of: ".") else { return nil }
            return ReceiverType(name: String(name[name.index(after: separator)...]), module: String(name[..<separator]))
        }
        return SILOwnership.demangledNames(symbols.sorted(), compiler: compiler).compactMapValues { name in
            if let fields = Pattern.groups(constructor, in: name), let type = type(fields[0]) { return Identity(constructor: type) }
            // The convention may say just "Feature". The symbol identifies
            // the actual conformance, including any enclosing types.
            if let fields = Pattern.groups(witness, in: name),
               let receiver = type(fields[0]), let requirement = type(fields[1]) {
                return Identity(witness: receiver, witnessProtocol: requirement.name)
            }
            return nil
        }
    }
}
