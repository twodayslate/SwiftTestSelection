// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

enum PreferenceOperation: String {
    case set, integer

    var declaration: String { "UserDefaults." + rawValue }
    var method: String { "objc_method " + declaration + "!foreign" }
    var signature: String {
        switch self {
        case .set: method + " : (UserDefaults) -> (Int, String) -> ()"
        case .integer: method + " : (UserDefaults) -> (String) -> Int"
        }
    }
}

/// After matching the entire source body, check what the compiler bound.
/// An extension can replace an operator or preference call without changing
/// any tokens in the test. Testing also moves operands into local closures.
enum SwiftTestingConsumerProof {
    private static let assertions: Set<String> = [
        "$sSS21_builtinStringLiteral17utf8CodeUnitCount7isASCIISSBp_BwBi1_tcfC",
        "$ss27_allocateUninitializedArrayySayxG_BptBwlF",
        "$s7Testing14SourceLocationV6__here6fileID0E4Path4line6columnACSS_SSS2itFZ",
        "$s7Testing12__ExpressionV16__fromSyntaxNodeyACSSFZ",
        "$s7Testing12__ExpressionV21__fromBinaryOperationyA2C_SSACtFZ",
        "$s7Testing22__checkBinaryOperation___10expression8comments10isRequired14sourceLocations6ResultOyyts5Error_pGx_Sbx_q_yXEtXEq_yXKAA12__ExpressionVSayAA7CommentVGyXKSbAA06SourceJ0Vtr0_lF",
        "$s7Testing12__checkValue_10expression0D25WithCapturedRuntimeValues26mismatchedErrorDescription10difference0i13ExitConditionK08comments10isRequired14sourceLocations6ResultOyyts0J0_pGSb_AA12__ExpressionVAPSgyXKSSSgyXKARyXKARyXKSayAA7CommentVGyXKSbAA06SourceS0VtF",
        "$ss6ResultO7TestingE10__expectedyyytRszrlF",
    ]
    private static let storage: Set<String> = [
        "$sSS10FoundationE19_bridgeToObjectiveCSo8NSStringCyF",
        "$s7Testing12__ExpressionV20__fromPropertyAccessyA2C_ACtFZ",
        "$s7Testing21__checkPropertyAccess_7getting10expression8comments10isRequired14sourceLocations6ResultOyq_s5Error_pGx_q_SgxXEAA12__ExpressionVSayAA7CommentVGyXKSbAA06SourceK0Vtr0_lF",
        "$ss6ResultO7TestingE10__requiredxyKF",
    ]

    static func verify(_ entry: FunctionNode, test: String, graph: DependencyGraph,
                       getter: String? = nil, operations: [PreferenceOperation] = []) throws {
        let allowed = getter == nil ? assertions : assertions.union(storage)
        var pending = [entry], seen = Set<String>(), observedGetter = false
        while let node = pending.popLast() {
            guard seen.insert(node.id).inserted else { continue }
            let isEntry = node.id == entry.id
            let expected = isEntry ? operations : []
            guard let refs = node.compilerReferences, refs == node.dependencies, node.stateAccesses == [],
                  node.resolvedDynamicDeclarations.isEmpty, let indirect = node.receiverIndirectErrorEffects else {
                throw ImpactError("Incomplete or unexpected compiler effects in " + test)
            }
            guard node.dynamicDeclarations == Set(expected.map(\.declaration)),
                  node.dynamicCallSignatures == Set(expected.map(\.signature)) else {
                let reason = expected.isEmpty ? "Unexpected dynamic dispatch" : "Unverified SDK preference operation"
                throw ImpactError(reason + " in " + test)
            }
            // The fixed source shapes admit one factory invocation per
            // preference operation and a nonescaping RHS in a comparison.
            var uncertainties = Set(expected.map { "Dynamic dispatch: " + $0.method })
            if !indirect.isEmpty { uncertainties.insert("Indirect function invocation") }
            let signature = isEntry ? "$@Sendable @callee_guaranteed () -> @owned UserDefaults"
                                    : "$@noescape @callee_guaranteed () -> @out Int"
            guard node.uncertainties == uncertainties,
                  isEntry ? indirect.count == expected.count : indirect.count <= 1,
                  indirect.allSatisfy({ $0.hasSuffix(" : " + signature) }) else {
                throw ImpactError("Unverified indirect call in " + test)
            }
            for id in refs.sorted() {
                if id == getter { observedGetter = true; continue }
                let callee = graph.functions[id]
                if allowed.contains(id), callee?.hasProjectRuntimeContext != true { continue }
                guard let closure = callee, closure.module == entry.module, id.hasPrefix(entry.id),
                      closure.name.hasSuffix(" in " + entry.name),
                      closure.name.hasPrefix("closure #") || closure.name.hasPrefix("implicit closure #") else {
                    throw ImpactError("Unverified compiler reference " + (callee?.name ?? id) + " in " + test)
                }
                pending.append(closure)
            }
        }
        guard observedGetter == (getter != nil) else { throw ImpactError("Missing TaskLocal access in " + test) }
    }
}
