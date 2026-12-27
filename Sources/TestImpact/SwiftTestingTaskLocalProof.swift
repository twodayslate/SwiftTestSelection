// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

/// A deliberately small, whole-body contract for the Swift 6.4 TaskLocal ABI.
/// Templates retain SSA uses, types, capture ownership and both cleanup paths.
/// Unknown shapes fail closed. Scalar scope calls and optional store
/// initialization have separate contracts for their compiled bodies.
enum SwiftTestingTaskLocalProof {
    struct Evidence: Codable, Equatable, Sendable {
        var version = 1
        var role: String
        var links: [String: String]
        var parameter: Int? = nil
        var typesAuthenticated: Bool? = nil
        var valueType: String? = nil
        var authenticatedValueType: String? = nil
    }

    static let withValue = "$ss9TaskLocalC30withValueNonisolatedNonsending_9operation4file4lineqd__x_qd__yYaKYCXESSSutYaKlF"
    static let implementation = "$ss9TaskLocalC13withValueImpl_9operation4file4lineqd__xn_qd__yYaKYCXESSSutYaKlF"
    static let constructor = "$ss9TaskLocalC12wrappedValueAByxGx_tcfC"
    static let key = "$ss9TaskLocalC3keyBpvg"
    static let string = "$sSS21_builtinStringLiteral17utf8CodeUnitCount7isASCIISSBp_BwBi1_tcfC"
    static let uuid = "$s10Foundation4UUIDVACycfC"

    private static let reference = try! NSRegularExpression(pattern: #"function_ref @([^ ]+) : "#)
    private static let global = try! NSRegularExpression(pattern: #"(?:alloc_global|global_addr) @([^ ,]+)"#)
    private static let callback = try! NSRegularExpression(pattern: #"(%\d+) : \$@noescape @Sendable @async @callee_guaranteed \(\) -> @error any Error"#)
    private static let values = try! NSRegularExpression(pattern: #"%\d+"#)
    // Preserve the nominal owner path. The real consumer stores
    // CloudUploadOutbox.StorageScope; accepting only a top-level identifier
    // discarded its otherwise identical nil-initialization evidence. Generic,
    // existential and private-discriminator spellings remain unsupported.
    private static let optionalPayload = try! NSRegularExpression(pattern: #"TaskLocal<Optional<([A-Za-z_][A-Za-z_0-9]*(?:\.[A-Za-z_][A-Za-z_0-9]*)*)>>"#)

    private static func matches(_ regex: NSRegularExpression, _ text: String) -> [String] {
        regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map {
            (text as NSString).substring(with: $0.range(at: 1))
        }
    }

    /// Only debug/effect annotations and literal contents are erased. All
    /// instructions, use counts, substitutions and branch destinations survive.
    private static func canonical(_ raw: [String], links: [String: String], input: String? = nil, sdk: Bool = false) -> String {
        var names: [String: String] = input.map { [$0: "%run"] } ?? [:]
        return raw.enumerated().compactMap { index, raw -> String? in
            var line = raw.components(separatedBy: ", loc ")[0].components(separatedBy: ", scope ")[0]
                .components(separatedBy: " // ")[0].trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("//") || line.hasPrefix("[") || line.hasPrefix("debug_value") { return nil }
            if index == 0 {
                guard sdk else { return nil }
                line = line.components(separatedBy: " : ").dropFirst().joined(separator: " : ")
            }
            if line.hasPrefix("bb0") && !sdk { return nil }
            for (name, symbol) in links.sorted(by: { $0.value.count > $1.value.count }) {
                line = line.replacingOccurrences(of: "@" + symbol + " ", with: "@" + name + " ")
                if line.hasSuffix("@" + symbol) { line = String(line.dropLast(symbol.count)) + name }
            }
            line = line.replacingOccurrences(of: #"integer_literal \$Builtin.Int64, -?\d+"#, with: "integer_literal $Builtin.Int64, LITERAL", options: .regularExpression)
                .replacingOccurrences(of: #"integer_literal \$Builtin.Word, \d+"#, with: "integer_literal $Builtin.Word, LENGTH", options: .regularExpression)
                .replacingOccurrences(of: #"string_literal utf8 \"(?:[^\"\\]|\\.)*\""#, with: "string_literal utf8 FILE", options: .regularExpression)
            if sdk { line = line.replacingOccurrences(of: #"\bValue\b"#, with: "τ_0_0", options: .regularExpression)
                .replacingOccurrences(of: #"\bR\b"#, with: "τ_1_0", options: .regularExpression) }
            for match in values.matches(in: line, range: NSRange(line.startIndex..., in: line)).reversed() {
                let id = (line as NSString).substring(with: match.range)
                // Assign names in instruction order, independent of debug IDs.
                if names[id] == nil { names[id] = "%v" + String(names.count) }
                line = (line as NSString).replacingCharacters(in: match.range, with: names[id]!)
            }
            return line
        }.joined(separator: "\n")
    }

    static func analyze(_ raw: [String], immutable: Set<String>) -> Evidence? {
        guard raw.contains(where: { $0.containsASCII("TaskLocal") && $0.contains("TaskLocal") }),
              let header = raw.first, let entry = raw.first(where: { $0.hasPrefix("bb0") }) else { return nil }
        let text = raw.joined(separator: "\n")
        let refs = matches(reference, text), globals = matches(global, text)
        let optionalTypes = Set(matches(optionalPayload, text))
        let optionalType = optionalTypes.count == 1 ? optionalTypes.first : nil
        var role: String, links: [String: String] = [:], input: String?, parameter: Int?
        if header.contains("@" + key + " ") { role = "sdkKey" }
        else if header.contains("@" + withValue + " ") { role = "sdkWithValue" }
        else if header.contains("@" + implementation + " ") { role = "sdkImpl" }
        else if header.contains("[global_init_once_fn]"), Set(refs) == [constructor],
                let storage = globals.first, Set(globals) == [storage], immutable.contains(storage),
                text.contains("@__swiftmacro_"), text.contains("9TaskLocalfMp_.swift") {
            role = optionalType == nil ? "initialize" : "optionalInitialize"; links = ["storage": storage]
        } else if header.contains("[global_init]"), refs.count == 1, globals.count == 2 {
            role = optionalType == nil ? "storage" : "optionalStorage"
            links = ["initialize": refs[0], "token": globals[0], "storage": globals[1]]
        } else {
            let inputs = matches(callback, entry)
            guard header.contains("@async "), !header.contains("@inout "), inputs.count == 1,
                  refs.contains(withValue), refs.contains(string) else { return nil }
            let isUUID = optionalType == "UUID" && refs.contains(uuid)
            guard refs.count == (isUUID ? 5 : 4) else { return nil }
            let other = refs.filter { $0 != withValue && $0 != string && (!isUUID || $0 != uuid) }
            guard other.count == 2 else { return nil }
            role = isUUID ? "uuidScope" : "scope"; links = ["storage": other[0], "callback": other[1]]; input = inputs[0]
            let parameters = try! NSRegularExpression(pattern: #"(%\d+) : \$"#)
            parameter = matches(parameters, entry).firstIndex(of: inputs[0])
        }
        let body = optionalType.map { type in raw.map { $0.replacingOccurrences(of: "Optional<" + type + ">", with: "Optional<ReviewedStore>") } } ?? raw
        let expected = [role] + (role == "optionalInitialize" ? ["optionalInitializeLoadable"] : [])
        let normalized = canonical(body, links: links, input: input, sdk: role.hasPrefix("sdk"))
        guard expected.contains(where: { canonicalTemplates[$0] == normalized }) else { return nil }
        return Evidence(role: role, links: links, parameter: parameter, valueType: optionalType)
    }

    /// Authenticate the payload from the compiler's declaration identity, not
    /// SIL's unqualified Int/TaskLocal spelling (which can name project types).
    static func bind(graph: inout DependencyGraph, compiler: String?) {
        let ids = graph.functions.values.filter { ["storage", "optionalStorage"].contains($0.swiftTestingTaskLocal?.role ?? "") }.map(\.id)
        let names = SILOwnership.demangledNames(ids, compiler: compiler)
        for id in ids {
            guard let node = graph.functions[id], let e = node.swiftTestingTaskLocal else { continue }
            let foundationUUID = e.role == "optionalStorage" && e.valueType == "UUID" &&
                names[id]?.hasSuffix(".unsafeMutableAddressor : Swift.TaskLocal<Foundation.UUID?>") == true
            let payload = foundationUUID ? "Foundation.UUID" : node.module + "." + (e.valueType ?? "")
            let type = e.role == "storage" ? "Swift.Int" : payload + "?"
            graph.functions[id]?.swiftTestingTaskLocal?.typesAuthenticated =
                names[id]?.hasSuffix(".unsafeMutableAddressor : Swift.TaskLocal<" + type + ">") == true
            graph.functions[id]?.swiftTestingTaskLocal?.authenticatedValueType = foundationUUID ? payload : nil
        }
    }

    /// The pinned store still resolves its macro-generated constructor against
    /// extensions in other files. Verify the complete once-only initialization.
    static func optionalStorage(_ address: FunctionNode, store: String, in graph: DependencyGraph) -> Bool {
        func evidence(_ node: FunctionNode, role: String, state: Set<String>) -> Evidence? {
            guard let e = node.swiftTestingTaskLocal, e.version == 1, e.role == role, e.valueType == store,
                  node.compilerReferences == node.dependencies, node.stateAccesses == state,
                  node.mayDestroyValue != nil, node.dynamicDeclarations.isEmpty, node.dynamicCallSignatures == [],
                  node.resolvedDynamicDeclarations.isEmpty,
                  node.uncertainties.isSubset(of: ["Global state access", "Shared state access", "Raw pointer operation"]) else { return nil }
            return e
        }
        guard let e = address.swiftTestingTaskLocal, e.links.count == 3, e.typesAuthenticated == true,
              let storage = e.links["storage"], let token = e.links["token"], let initializer = e.links["initialize"],
              evidence(address, role: "optionalStorage", state: ["global:" + storage, "global:" + token]) != nil,
              address.compilerReferences == [initializer], let body = graph.functions[initializer], body.module == address.module,
              let initEvidence = evidence(body, role: "optionalInitialize", state: ["global:" + storage]),
              initEvidence.links == ["storage": storage], body.compilerReferences == [constructor],
              graph.functions[constructor]?.hasProjectRuntimeContext != true else { return false }
        return true
    }

    /// Validate all captured dependencies again at use time. Removing, merging
    /// conflicting, or reading old evidence cannot retain the exemption.
    static func continuation(_ node: FunctionNode, in graph: DependencyGraph) -> String? {
        func evidence(_ id: String, _ role: String) -> Evidence? {
            guard let n = graph.functions[id], let e = n.swiftTestingTaskLocal, e.version == 1, e.role == role,
                  let refs = n.compilerReferences, n.dependencies == refs, n.stateAccesses != nil,
                  n.mayDestroyValue != nil, n.dynamicDeclarations.isEmpty,
                  n.uncertainties.isSubset(of: ["Global state access", "Shared state access", "Raw pointer operation", "Indirect function invocation"]) else { return nil }
            let expectedState: Set<String>
            switch role {
            case "initialize":
                guard e.links.count == 1, let storage = e.links["storage"] else { return nil }
                expectedState = ["global:" + storage]
            case "storage":
                guard e.links.count == 3, let storage = e.links["storage"], let token = e.links["token"] else { return nil }
                expectedState = ["global:" + storage, "global:" + token]
            case "scope", "uuidScope": guard e.links.count == 2 else { return nil }; expectedState = []
            default: guard e.links.isEmpty else { return nil }; expectedState = []
            }
            guard n.stateAccesses == expectedState else { return nil }
            return e
        }
        let isUUID = node.swiftTestingTaskLocal?.role == "uuidScope"
        guard let scope = evidence(node.id, isUUID ? "uuidScope" : "scope"), scope.parameter != nil,
              let storageID = scope.links["storage"], let callbackID = scope.links["callback"],
              node.compilerReferences == Set([storageID, callbackID, withValue, string] + (isUUID ? [uuid] : [])), node.stateAccesses == [],
              let address = graph.functions[storageID] else { return nil }
        if isUUID {
            guard scope.valueType == "UUID", address.swiftTestingTaskLocal?.authenticatedValueType == "Foundation.UUID",
                  optionalStorage(address, store: "UUID", in: graph), graph.functions[uuid]?.hasProjectRuntimeContext != true else { return nil }
        } else {
            guard let storage = evidence(storageID, "storage"), storage.typesAuthenticated == true,
              let initializerID = storage.links["initialize"], let initializer = evidence(initializerID, "initialize"),
              initializer.links["storage"] == storage.links["storage"],
              graph.functions[storageID]?.compilerReferences == [initializerID],
              graph.functions[initializerID]?.compilerReferences == [constructor] else { return nil }
        }
        guard
              evidence(withValue, "sdkWithValue") != nil, evidence(implementation, "sdkImpl") != nil, evidence(key, "sdkKey") != nil,
              graph.functions[withValue]?.compilerReferences == [implementation],
              graph.functions[implementation]?.compilerReferences == [key], graph.functions[key]?.compilerReferences == [],
              [withValue, implementation, constructor, key, string].allSatisfy({ graph.functions[$0]?.hasProjectRuntimeContext != true }),
              graph.functions[callbackID]?.swiftTestingScopeFlow?.parameter == 2 else { return nil }
        return callbackID
    }

    /// The SDK operation invokes its borrowed callback once and restores the
    /// binding on both exits. This narrower proof says nothing about the key's
    /// initialization, payload, setup, cleanup, state or lifetime effects.
    static func borrowedOperationIsAuthenticated(in graph: DependencyGraph) -> Bool {
        for (id, role, refs) in [(withValue, "sdkWithValue", Set([implementation])),
                                  (implementation, "sdkImpl", Set([key])), (key, "sdkKey", Set<String>())] {
            guard let node = graph.functions[id], let evidence = node.swiftTestingTaskLocal,
                  evidence.version == 1, evidence.role == role, evidence.links.isEmpty,
                  node.compilerReferences == refs, node.dependencies == refs,
                  node.stateAccesses == [], node.mayDestroyValue != nil,
                  node.dynamicDeclarations.isEmpty, node.resolvedDynamicDeclarations.isEmpty,
                  node.dynamicCallSignatures == [], !node.hasProjectRuntimeContext,
                  node.uncertainties.isSubset(of: ["Global state access", "Shared state access", "Raw pointer operation", "Indirect function invocation"]) else { return false }
        }
        return true
    }

    // Whole-body templates captured with Xcode 27.3 / Swift 6.4.4. Literal Int
    // contents and diagnostic file strings are immaterial; their construction
    // and destruction remain checked. SDK bodies include their full signatures.
    private static let canonicalTemplates: [String: String] = Dictionary(uniqueKeysWithValues: templates.map { role, template in
        (role, canonical(template.components(separatedBy: "\n"), links: [:], input: ["scope", "uuidScope"].contains(role) ? "%0" : nil, sdk: role.hasPrefix("sdk")))
    })

    private static let templates: [String: String] = [
        "uuidScope": #"""
        sil hidden @$s2UI6MarkerV7forwardyyyyYaYbKXEYaKF : $@convention(method) @async (@guaranteed @noescape @Sendable @async @callee_guaranteed () -> @error any Error, Marker) -> @error any Error {
        bb0(%0 : $@noescape @Sendable @async @callee_guaranteed () -> @error any Error, %1 : $Marker):
        %5 = enum $Optional<any Actor>, #Optional.none!enumelt
        hop_to_executor %5
        %7 = alloc_stack $()
        %8 = function_ref @storage : $@convention(thin) () -> Builtin.RawPointer
        %9 = apply %8() : $@convention(thin) () -> Builtin.RawPointer
        %10 = pointer_to_address %9 to [strict] $*TaskLocal<Optional<ReviewedStore>>
        %11 = load %10
        strong_retain %11
        %13 = alloc_stack $Optional<ReviewedStore>
        %14 = init_enum_data_addr %13, #Optional.some!enumelt
        %15 = metatype $@thin UUID.Type
        %16 = function_ref @$s10Foundation4UUIDVACycfC : $@convention(method) (@thin UUID.Type) -> @out UUID
        %17 = apply %16(%14, %15) : $@convention(method) (@thin UUID.Type) -> @out UUID
        inject_enum_addr %13, #Optional.some!enumelt
        %19 = function_ref @callback : $@convention(thin) @async @substituted <τ_0_0> (@sil_implicit_leading_param @guaranteed Builtin.ImplicitActor, @guaranteed @noescape @Sendable @async @callee_guaranteed () -> @error any Error) -> (@out τ_0_0, @error any Error) for <()>
        %20 = partial_apply [callee_guaranteed] [on_stack] %19(%0) : $@convention(thin) @async @substituted <τ_0_0> (@sil_implicit_leading_param @guaranteed Builtin.ImplicitActor, @guaranteed @noescape @Sendable @async @callee_guaranteed () -> @error any Error) -> (@out τ_0_0, @error any Error) for <()>
        %21 = mark_dependence %20 on %0
        %22 = convert_function %21 to $@caller_isolated @noescape @async @callee_guaranteed @substituted <τ_0_0> (@sil_isolated @sil_implicit_leading_param @guaranteed Builtin.ImplicitActor) -> (@out τ_0_0, @error any Error) for <()>
        %23 = string_literal utf8 "UI/Scope.swift"
        %24 = integer_literal $Builtin.Word, 14
        %25 = integer_literal $Builtin.Int1, -1
        %26 = metatype $@thin String.Type
        %27 = function_ref @$sSS21_builtinStringLiteral17utf8CodeUnitCount7isASCIISSBp_BwBi1_tcfC : $@convention(method) (Builtin.RawPointer, Builtin.Word, Builtin.Int1, @thin String.Type) -> @owned String
        %28 = apply %27(%23, %24, %25, %26) : $@convention(method) (Builtin.RawPointer, Builtin.Word, Builtin.Int1, @thin String.Type) -> @owned String
        %29 = integer_literal $Builtin.Int64, 5
        %30 = struct $UInt (%29)
        %31 = unchecked_bitwise_cast %5 to $Builtin.ImplicitActor
        %32 = function_ref @$ss9TaskLocalC30withValueNonisolatedNonsending_9operation4file4lineqd__x_qd__yYaKYCXESSSutYaKlF : $@convention(method) @caller_isolated @async <τ_0_0 where τ_0_0 : Sendable><τ_1_0> (@sil_isolated @sil_implicit_leading_param @guaranteed Builtin.ImplicitActor, @in_guaranteed τ_0_0, @guaranteed @caller_isolated @noescape @async @callee_guaranteed @substituted <τ_0_0> (@sil_isolated @sil_implicit_leading_param @guaranteed Builtin.ImplicitActor) -> (@out τ_0_0, @error any Error) for <τ_1_0>, @guaranteed String, UInt, @guaranteed TaskLocal<τ_0_0>) -> (@out τ_1_0, @error any Error)
        try_apply %32<Optional<ReviewedStore>, ()>(%7, %31, %13, %22, %28, %30, %11) : $@convention(method) @caller_isolated @async <τ_0_0 where τ_0_0 : Sendable><τ_1_0> (@sil_isolated @sil_implicit_leading_param @guaranteed Builtin.ImplicitActor, @in_guaranteed τ_0_0, @guaranteed @caller_isolated @noescape @async @callee_guaranteed @substituted <τ_0_0> (@sil_isolated @sil_implicit_leading_param @guaranteed Builtin.ImplicitActor) -> (@out τ_0_0, @error any Error) for <τ_1_0>, @guaranteed String, UInt, @guaranteed TaskLocal<τ_0_0>) -> (@out τ_1_0, @error any Error), normal bb1, error bb2
        bb1(%34 : $()):
        release_value %28
        dealloc_stack %20
        strong_release %11
        destroy_addr %13
        dealloc_stack %13
        dealloc_stack %7
        %41 = tuple ()
        return %41
        bb2(%43 : $any Error):
        release_value %28
        dealloc_stack %20
        strong_release %11
        destroy_addr %13
        dealloc_stack %13
        dealloc_stack %7
        throw %43
        """#,
        "scope": #"""
        sil @templateScope : $Function {
        bb0(%0 : $@noescape @Sendable @async @callee_guaranteed () -> @error any Error, %1 : $Marker):
        %5 = enum $Optional<any Actor>, #Optional.none!enumelt
        hop_to_executor %5
        %7 = alloc_stack $()
        %8 = function_ref @storage : $@convention(thin) () -> Builtin.RawPointer
        %9 = apply %8() : $@convention(thin) () -> Builtin.RawPointer
        %10 = pointer_to_address %9 to [strict] $*TaskLocal<Int>
        %11 = load %10
        strong_retain %11
        %13 = integer_literal $Builtin.Int64, 1
        %14 = struct $Int (%13)
        %15 = alloc_stack $Int
        store %14 to %15
        %17 = function_ref @callback : $@convention(thin) @async @substituted <τ_0_0> (@sil_implicit_leading_param @guaranteed Builtin.ImplicitActor, @guaranteed @noescape @Sendable @async @callee_guaranteed () -> @error any Error) -> (@out τ_0_0, @error any Error) for <()>
        %18 = partial_apply [callee_guaranteed] [on_stack] %17(%0) : $@convention(thin) @async @substituted <τ_0_0> (@sil_implicit_leading_param @guaranteed Builtin.ImplicitActor, @guaranteed @noescape @Sendable @async @callee_guaranteed () -> @error any Error) -> (@out τ_0_0, @error any Error) for <()>
        %19 = mark_dependence %18 on %0
        %20 = convert_function %19 to $@caller_isolated @noescape @async @callee_guaranteed @substituted <τ_0_0> (@sil_isolated @sil_implicit_leading_param @guaranteed Builtin.ImplicitActor) -> (@out τ_0_0, @error any Error) for <()>
        %21 = string_literal utf8 "UI/Scope.swift"
        %22 = integer_literal $Builtin.Word, 14
        %23 = integer_literal $Builtin.Int1, -1
        %24 = metatype $@thin String.Type
        %25 = function_ref @$sSS21_builtinStringLiteral17utf8CodeUnitCount7isASCIISSBp_BwBi1_tcfC : $@convention(method) (Builtin.RawPointer, Builtin.Word, Builtin.Int1, @thin String.Type) -> @owned String
        %26 = apply %25(%21, %22, %23, %24) : $@convention(method) (Builtin.RawPointer, Builtin.Word, Builtin.Int1, @thin String.Type) -> @owned String
        %27 = integer_literal $Builtin.Int64, 10
        %28 = struct $UInt (%27)
        %29 = unchecked_bitwise_cast %5 to $Builtin.ImplicitActor
        %30 = function_ref @$ss9TaskLocalC30withValueNonisolatedNonsending_9operation4file4lineqd__x_qd__yYaKYCXESSSutYaKlF : $@convention(method) @caller_isolated @async <τ_0_0 where τ_0_0 : Sendable><τ_1_0> (@sil_isolated @sil_implicit_leading_param @guaranteed Builtin.ImplicitActor, @in_guaranteed τ_0_0, @guaranteed @caller_isolated @noescape @async @callee_guaranteed @substituted <τ_0_0> (@sil_isolated @sil_implicit_leading_param @guaranteed Builtin.ImplicitActor) -> (@out τ_0_0, @error any Error) for <τ_1_0>, @guaranteed String, UInt, @guaranteed TaskLocal<τ_0_0>) -> (@out τ_1_0, @error any Error)
        try_apply %30<Int, ()>(%7, %29, %15, %20, %26, %28, %11) : $@convention(method) @caller_isolated @async <τ_0_0 where τ_0_0 : Sendable><τ_1_0> (@sil_isolated @sil_implicit_leading_param @guaranteed Builtin.ImplicitActor, @in_guaranteed τ_0_0, @guaranteed @caller_isolated @noescape @async @callee_guaranteed @substituted <τ_0_0> (@sil_isolated @sil_implicit_leading_param @guaranteed Builtin.ImplicitActor) -> (@out τ_0_0, @error any Error) for <τ_1_0>, @guaranteed String, UInt, @guaranteed TaskLocal<τ_0_0>) -> (@out τ_1_0, @error any Error), normal bb1, error bb2
        bb1(%32 : $()):
        release_value %26
        dealloc_stack %18
        strong_release %11
        dealloc_stack %15
        dealloc_stack %7
        %38 = tuple ()
        return %38
        bb2(%40 : $any Error):
        release_value %26
        dealloc_stack %18
        strong_release %11
        dealloc_stack %15
        dealloc_stack %7
        throw %40
        """#,
        "storage": #"""
        sil @templateStorage : $Function {
        bb0:
        %0 = global_addr @token : $*Builtin.Word
        %1 = address_to_pointer %0 to $Builtin.RawPointer
        %2 = function_ref @initialize : $@convention(c) (Builtin.RawPointer) -> ()
        %3 = builtin "once"(%1, %2) : $Builtin.SILToken
        %4 = global_addr @storage : $*TaskLocal<Int> depends_on %3
        %5 = address_to_pointer %4 to $Builtin.RawPointer
        return %5
        """#,
        "initialize": #"""
        sil @templateInitialize : $Function {
        bb0(%0 : $Builtin.RawPointer):
        alloc_global @storage
        %2 = global_addr @storage : $*TaskLocal<Int>
        %3 = metatype $@thick TaskLocal<Int>.Type
        %4 = integer_literal $Builtin.Int64, 0
        %5 = struct $Int (%4)
        %6 = alloc_stack $Int
        store %5 to %6
        %8 = function_ref @$ss9TaskLocalC12wrappedValueAByxGx_tcfC : $@convention(method) <τ_0_0 where τ_0_0 : Sendable> (@in τ_0_0, @thick TaskLocal<τ_0_0>.Type) -> @owned TaskLocal<τ_0_0>
        %9 = apply %8<Int>(%6, %3) : $@convention(method) <τ_0_0 where τ_0_0 : Sendable> (@in τ_0_0, @thick TaskLocal<τ_0_0>.Type) -> @owned TaskLocal<τ_0_0>
        dealloc_stack %6
        store %9 to %2
        %12 = tuple ()
        return %12
        """#,
        "optionalStorage": #"""
        sil @templateStorage : $Function {
        bb0:
        %0 = global_addr @token : $*Builtin.Word
        %1 = address_to_pointer %0 to $Builtin.RawPointer
        %2 = function_ref @initialize : $@convention(c) (Builtin.RawPointer) -> ()
        %3 = builtin "once"(%1, %2) : $Builtin.SILToken
        %4 = global_addr @storage : $*TaskLocal<Optional<ReviewedStore>> depends_on %3
        %5 = address_to_pointer %4 to $Builtin.RawPointer
        return %5
        """#,
        "optionalInitialize": #"""
        sil @templateInitialize : $Function {
        bb0(%0 : $Builtin.RawPointer):
        alloc_global @storage
        %2 = global_addr @storage : $*TaskLocal<Optional<ReviewedStore>>
        %3 = metatype $@thick TaskLocal<Optional<ReviewedStore>>.Type
        %4 = alloc_stack $Optional<ReviewedStore>
        inject_enum_addr %4, #Optional.none!enumelt
        %6 = function_ref @$ss9TaskLocalC12wrappedValueAByxGx_tcfC : $@convention(method) <τ_0_0 where τ_0_0 : Sendable> (@in τ_0_0, @thick TaskLocal<τ_0_0>.Type) -> @owned TaskLocal<τ_0_0>
        %7 = apply %6<Optional<ReviewedStore>>(%4, %3) : $@convention(method) <τ_0_0 where τ_0_0 : Sendable> (@in τ_0_0, @thick TaskLocal<τ_0_0>.Type) -> @owned TaskLocal<τ_0_0>
        dealloc_stack %4
        store %7 to %2
        %10 = tuple ()
        return %10
        """#,
        // Loadable payloads construct Optional.none as a value; opaque payloads
        // use inject_enum_addr above. Neither path constructs a payload value.
        // Keep their full instruction, SSA-use and lifetime contracts separate.
        "optionalInitializeLoadable": #"""
        sil @templateInitialize : $Function {
        bb0(%0 : $Builtin.RawPointer):
        alloc_global @storage
        %2 = global_addr @storage : $*TaskLocal<Optional<ReviewedStore>>
        %3 = metatype $@thick TaskLocal<Optional<ReviewedStore>>.Type
        %4 = enum $Optional<ReviewedStore>, #Optional.none!enumelt
        %5 = alloc_stack $Optional<ReviewedStore>
        store %4 to %5
        %7 = function_ref @$ss9TaskLocalC12wrappedValueAByxGx_tcfC : $@convention(method) <τ_0_0 where τ_0_0 : Sendable> (@in τ_0_0, @thick TaskLocal<τ_0_0>.Type) -> @owned TaskLocal<τ_0_0>
        %8 = apply %7<Optional<ReviewedStore>>(%5, %3) : $@convention(method) <τ_0_0 where τ_0_0 : Sendable> (@in τ_0_0, @thick TaskLocal<τ_0_0>.Type) -> @owned TaskLocal<τ_0_0>
        dealloc_stack %5
        store %8 to %2
        %11 = tuple ()
        return %11
        """#,
        "sdkWithValue": #"""
        sil shared [export_implementation] [available 12.0.0] @$ss9TaskLocalC30withValueNonisolatedNonsending_9operation4file4lineqd__x_qd__yYaKYCXESSSutYaKlF : $@convention(method) @caller_isolated @async <Value where Value : Sendable><R> (@sil_isolated @sil_implicit_leading_param @guaranteed Builtin.ImplicitActor, @in_guaranteed Value, @guaranteed @caller_isolated @noescape @async @callee_guaranteed @substituted <τ_0_0> (@sil_isolated @sil_implicit_leading_param @guaranteed Builtin.ImplicitActor) -> (@out τ_0_0, @error any Error) for <R>, @guaranteed String, UInt, @guaranteed TaskLocal<Value>) -> (@out R, @error any Error) {
        bb0(%0 : $*R, %1 : $Builtin.ImplicitActor, %2 : $*Value, %3 : $@caller_isolated @noescape @async @callee_guaranteed @substituted <τ_0_0> (@sil_isolated @sil_implicit_leading_param @guaranteed Builtin.ImplicitActor) -> (@out τ_0_0, @error any Error) for <R>, %4 : $String, %5 : $UInt, %6 : $TaskLocal<Value>):
        %7 = alloc_stack $Value
        copy_addr %2 to [init] %7
        %9 = function_ref @$ss9TaskLocalC13withValueImpl_9operation4file4lineqd__xn_qd__yYaKYCXESSSutYaKlF : $@convention(method) @caller_isolated @async <τ_0_0 where τ_0_0 : Sendable><τ_1_0> (@sil_isolated @sil_implicit_leading_param @guaranteed Builtin.ImplicitActor, @in τ_0_0, @guaranteed @caller_isolated @noescape @async @callee_guaranteed @substituted <τ_0_0> (@sil_isolated @sil_implicit_leading_param @guaranteed Builtin.ImplicitActor) -> (@out τ_0_0, @error any Error) for <τ_1_0>, @guaranteed String, UInt, @guaranteed TaskLocal<τ_0_0>) -> (@out τ_1_0, @error any Error)
        try_apply %9<Value, R>(%0, %1, %7, %3, %4, %5, %6) : $@convention(method) @caller_isolated @async <τ_0_0 where τ_0_0 : Sendable><τ_1_0> (@sil_isolated @sil_implicit_leading_param @guaranteed Builtin.ImplicitActor, @in τ_0_0, @guaranteed @caller_isolated @noescape @async @callee_guaranteed @substituted <τ_0_0> (@sil_isolated @sil_implicit_leading_param @guaranteed Builtin.ImplicitActor) -> (@out τ_0_0, @error any Error) for <τ_1_0>, @guaranteed String, UInt, @guaranteed TaskLocal<τ_0_0>) -> (@out τ_1_0, @error any Error), normal bb2, error bb1
        bb1(%11 : $any Error):
        dealloc_stack %7
        throw %11
        bb2(%14 : $()):
        dealloc_stack %7
        %16 = tuple ()
        return %16
        """#,
        "sdkKey": #"""
        sil shared [available 12.0.0] @$ss9TaskLocalC3keyBpvg : $@convention(method) <Value where Value : Sendable> (@guaranteed TaskLocal<Value>) -> Builtin.RawPointer {
        bb0(%0 : $TaskLocal<Value>):
        %1 = unchecked_trivial_bit_cast %0 to $Builtin.RawPointer
        return %1
        """#,
        "sdkImpl": #"""
        sil shared [export_implementation] [available 12.0.0] @$ss9TaskLocalC13withValueImpl_9operation4file4lineqd__xn_qd__yYaKYCXESSSutYaKlF : $@convention(method) @caller_isolated @async <Value where Value : Sendable><R> (@sil_isolated @sil_implicit_leading_param @guaranteed Builtin.ImplicitActor, @in Value, @guaranteed @caller_isolated @noescape @async @callee_guaranteed @substituted <τ_0_0> (@sil_isolated @sil_implicit_leading_param @guaranteed Builtin.ImplicitActor) -> (@out τ_0_0, @error any Error) for <R>, @guaranteed String, UInt, @guaranteed TaskLocal<Value>) -> (@out R, @error any Error) {
        bb0(%0 : $*R, %1 : $Builtin.ImplicitActor, %2 : $*Value, %3 : $@caller_isolated @noescape @async @callee_guaranteed @substituted <τ_0_0> (@sil_isolated @sil_implicit_leading_param @guaranteed Builtin.ImplicitActor) -> (@out τ_0_0, @error any Error) for <R>, %4 : $String, %5 : $UInt, %6 : $TaskLocal<Value>):
        %7 = function_ref @$ss9TaskLocalC3keyBpvg : $@convention(method) <τ_0_0 where τ_0_0 : Sendable> (@guaranteed TaskLocal<τ_0_0>) -> Builtin.RawPointer
        %8 = apply %7<Value>(%6) : $@convention(method) <τ_0_0 where τ_0_0 : Sendable> (@guaranteed TaskLocal<τ_0_0>) -> Builtin.RawPointer
        %9 = alloc_stack $Value
        copy_addr [take] %2 to [init] %9
        %11 = builtin "addTaskLocalValue"<Value>(%8, %9) : $Builtin.RawPointer
        try_apply %3(%0, %1) : $@caller_isolated @noescape @async @callee_guaranteed @substituted <τ_0_0> (@sil_isolated @sil_implicit_leading_param @guaranteed Builtin.ImplicitActor) -> (@out τ_0_0, @error any Error) for <R>, normal bb2, error bb1
        bb1(%13 : $any Error):
        %14 = builtin "removeTaskLocalValue"(%11) : $()
        dealloc_stack %9
        throw %13
        bb2(%17 : $()):
        %18 = builtin "removeTaskLocalValue"(%11) : $()
        dealloc_stack %9
        %20 = tuple ()
        return %20
        """#
    ]
}
