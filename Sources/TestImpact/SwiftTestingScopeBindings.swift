// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

/// Check the compiled operations behind the source shapes in SwiftTestingScopeSyntax.
/// A file pin cannot prevent an extension in a different file from changing
/// overload resolution. Include the code that Testing moves into closures.
struct SwiftTestingScopeBindings {
    let graph: DependencyGraph
    struct Provider: Equatable {
        fileprivate let module: String
        fileprivate let trait: String
        fileprivate let caseOnly: Bool
    }

    /// A bounded provider can simply return nil. Require either the SDK default
    /// or a compiler-proven identity provider which installs this exact instance
    /// for cases and returns nil for suite discovery. Check the actual witness;
    /// a same-named declaration or a pure provider alone is insufficient.
    @discardableResult
    func provider(for trait: String, in module: String, witnesses: [String: Bool]) throws -> Provider {
        let name = "protocol witness for Trait.scopeProvider(for:testCase:) in conformance " + trait
        let providers = witnesses.compactMap { id, scope -> FunctionNode? in
            guard !scope, let node = graph.functions[id], node.module == module, node.name == name else { return nil }
            return node
        }
        let sdk = SwiftTestingRuntimeProof.suiteScopeProvider
        guard providers.count == 1, let provider = providers.first,
              SwiftTestingRuntimeProof.bounded([provider.id], in: graph) else {
            throw ImpactError("Unverified per-case scopeProvider for " + module + "." + trait)
        }
        if provider.compilerReferences == [sdk], provider.dependencies == [sdk] {
            return Provider(module: module, trait: trait, caseOnly: false)
        }
        guard let forwarding = provider.swiftTestingCaseProvider, forwarding.version == 1,
              forwarding.kind == "identityWitness", let callee = forwarding.callee,
              provider.compilerReferences == [callee], provider.dependencies == [callee],
              let concrete = graph.functions[callee], concrete.module == module,
              concrete.name == trait + ".scopeProvider(for:testCase:)",
              concrete.nominalTypeContext == module + "." + trait,
              concrete.swiftTestingCaseProvider == .init(kind: "caseIdentity") else {
            throw ImpactError("Unverified per-case scopeProvider for " + module + "." + trait)
        }
        return Provider(module: module, trait: trait, caseOnly: true)
    }

    private func discoveryContinuation(_ implementation: FunctionNode, provider: Provider?) throws -> Int? {
        if let provider {
            guard implementation.module == provider.module,
                  implementation.nominalTypeContext == provider.module + "." + provider.trait else {
                throw ImpactError("Scope provider belongs to a different callback: " + implementation.name)
            }
            if provider.caseOnly, implementation.receiverIndirectErrorEffects == [] { return nil }
        }
        return 2
    }

    private static let assertions = SwiftTestingConsumerProof.assertions.union([
        "$ss27_finalizeUninitializedArrayySayxGABnlF",
        "$ss6ResultO7TestingE10__requiredxyKF",
        "$s7Testing12__ExpressionV14__fromNegationyA2C_SbtFZ",
        "$s7Testing12__ExpressionV18__fromFunctionCallyA2CSg_S2SSg5label_AC5valuetdtFZ",
        "$s7Testing12__ExpressionV20__fromPropertyAccessyA2C_ACtFZ",
        "$s7Testing19__checkFunctionCall_7calling_10expression8comments10isRequired14sourceLocations6ResultOyyts5Error_pGx_Sbx_q_tKXEq_AA12__ExpressionVSayAA7CommentVGyXKSbAA06SourceK0VtKr0_lF",
        "$s7Testing19__checkFunctionCall_7calling__10expression8comments10isRequired14sourceLocations6ResultOyyts5Error_pGx_Sbx_q_q0_tKXEq_q0_AA12__ExpressionVSayAA7CommentVGyXKSbAA06SourceK0VtKr1_lF",
        "$s7Testing21__checkPropertyAccess_7getting10expression8comments10isRequired14sourceLocations6ResultOyyts5Error_pGx_SbxXEAA12__ExpressionVSayAA7CommentVGyXKSbAA06SourceK0VtlF",
    ])
    private static let orientationWitness = "$sSo19UIDeviceOrientationVSQSCSQ2eeoiySbx_xtFZTW"
    private static let orientationEquality = "witness_method Equatable.\"==\" : <Self where Self : Equatable, Self : ~Copyable, Self : ~Escapable> (Self.Type) -> (borrowing Self, borrowing Self) -> Bool"
    private static let orientationReads: Set<String> = [
        "objc_method XCUIDevice.shared!getter.foreign : (XCUIDevice.Type) -> () -> XCUIDevice",
        "objc_method XCUIDevice.orientation!getter.foreign : (XCUIDevice) -> () -> UIDeviceOrientation",
        orientationEquality,
    ]
    private static let orientationCalls = orientationReads.union([
        "objc_method XCUIDevice.orientation!setter.foreign : (XCUIDevice) -> (UIDeviceOrientation) -> ()"
    ])
    private static let exists = "objc_method XCUIElement.exists!getter.foreign : (XCUIElement) -> () -> Bool"
    static let uiAssertions = assertions.union(["$s7Testing7CommentV13stringLiteralACSS_tcfC"])

    /// The imported Equatable witness calls Swift's RawRepresentable equality.
    /// A project operator or a different conformance must retain fallback.
    private func orientationComparison(_ node: FunctionNode) -> Bool {
        let declaration = "Equatable.\"==\"@witness:UIDeviceOrientation"
        let equality = "$ss2eeoiySbx_xtSYRzSQ8RawValueRpzlF"
        guard node.dynamicDeclarations == [declaration], node.resolvedDynamicDeclarations == [declaration],
              node.dynamicCallSignatures == [Self.orientationEquality], node.compilerReferences == [],
              node.dependencies == [Self.orientationWitness], let witness = graph.functions[Self.orientationWitness],
              !witness.hasProjectRuntimeContext, witness.compilerReferences == [equality], witness.dependencies == [equality],
              witness.receiverGenericCalls == [equality + "\tUIDeviceOrientation"], witness.stateAccesses == [],
              witness.uncertainties.isEmpty, witness.dynamicDeclarations.isEmpty, witness.dynamicCallSignatures == [],
              graph.functions[equality]?.hasProjectRuntimeContext != true else { return false }
        return true
    }

    private enum AssertionMode { case none, required, observer }

    /// Cleanup and reset must perform all required operations. A retained
    /// observer may use any subset of its read-only operations. Macro operands
    /// can execute in compiler-generated closures in either case.
    private func check(_ root: FunctionNode, sdk: Set<String> = [], local: Set<String> = [],
                       calls: Set<String> = [], continuation: Int? = nil, comparison: String? = nil,
                       assertions: AssertionMode = .none) throws {
        let failure = ImpactError("Unverified compiler effects in " + root.name)
        let allowed: Set<String>
        switch assertions {
        case .none: allowed = sdk
        case .required: allowed = sdk.union(Self.assertions)
        case .observer: allowed = sdk.union(Self.uiAssertions)
        }
        var pending = [root], observed = Set<String>()
        var compared = false
        while let node = pending.popLast() {
            let entry = node.id == root.id
            guard let refs = node.compilerReferences, node.stateAccesses == [],
                  let signatures = node.dynamicCallSignatures, let indirect = node.receiverIndirectErrorEffects else { throw failure }
            if entry, !local.isSubset(of: refs) || (assertions != .observer && !sdk.isSubset(of: refs)) { throw failure }
            for id in refs.sorted() {
                if entry && local.contains(id) { continue }
                let target = graph.functions[id]
                if allowed.contains(id), target?.hasProjectRuntimeContext != true { continue }
                guard assertions != .none, entry, let closure = target, closure.module == root.module, closure.id.hasPrefix(root.id),
                      closure.name.hasSuffix(" in " + root.name),
                      closure.name.hasPrefix("closure #") || closure.name.hasPrefix("implicit closure #") else {
                    throw ImpactError("Unverified compiler reference " + (target?.name ?? id) + " in " + root.name)
                }
                pending.append(closure)
            }
            guard signatures.isSubset(of: calls) else { throw failure }
            observed.formUnion(signatures)
            let methods = signatures.map { $0.components(separatedBy: " : ")[0] }
            var uncertainties = Set(methods.map { "Dynamic dispatch: " + $0 })
            if signatures.contains(Self.orientationEquality) {
                guard !entry, orientationComparison(node), !indirect.isEmpty else { throw failure }
            } else {
                let names = methods.map { String($0.dropFirst("objc_method ".count).prefix { $0 != "!" }) }
                guard node.dependencies == refs, node.resolvedDynamicDeclarations.isEmpty,
                      node.dynamicDeclarations == Set(names) else { throw failure }
            }
            if entry, let continuation {
                guard indirect.count == 1, indirect.first?.contains("try_apply %\(continuation)() : $@noescape @Sendable @async @callee_guaranteed () -> @error any Error,") == true else {
                    throw failure
                }
            } else if !indirect.isEmpty {
                guard !entry, let comparison, indirect.count == 1,
                      assertions != .observer || signatures.contains(Self.orientationEquality),
                      indirect.first?.hasSuffix(" : $@noescape @callee_guaranteed () -> @out " + comparison) == true else {
                    throw failure
                }
                compared = true
            }
            if !indirect.isEmpty { uncertainties.insert("Indirect function invocation") }
            guard node.uncertainties == uncertainties else { throw failure }
        }
        if assertions != .observer {
            guard observed == calls, compared == (comparison != nil) else { throw failure }
        }
    }

    private func deferredBody(of owner: FunctionNode) throws -> FunctionNode {
        let bodies = (owner.compilerReferences ?? []).compactMap { graph.functions[$0] }.filter {
            $0.module == owner.module && $0.id.hasPrefix(owner.id) && $0.name == "$defer #1 () in " + owner.name
        }
        guard bodies.count == 1, let body = bodies.first else { throw ImpactError("Missing bound cleanup in " + owner.name) }
        return body
    }

    private static let application = "$sSo15XCUIApplicationC16bundleIdentifierABSS_tcfC"
    private static let launch = "objc_method XCUIApplication.launch!foreign : (XCUIApplication) -> () -> ()"
    private static let terminate = "objc_method XCUIApplication.terminate!foreign : (XCUIApplication) -> () -> ()"
    private static let wait = "objc_method XCUIApplication.wait!foreign : (XCUIApplication) -> (XCUIApplication.State, Double) -> Bool"

    func portrait(_ body: FunctionNode) throws {
        try check(body, calls: Self.orientationCalls, comparison: "UIDeviceOrientation", assertions: .required)
    }

    /// An owner retained in selection can still enqueue a mutation that runs
    /// after cleanup or a later reader's reset. Permit only synchronous reads
    /// and checked assertion closures. Readers need not use every operation.
    func observer(_ entry: FunctionNode) throws {
        try check(entry, sdk: ["$sSo15XCUIApplicationCABycfC"],
                  calls: Self.orientationReads.union([Self.exists]), comparison: "UIDeviceOrientation",
                  assertions: .observer)
    }

    func runner(_ implementation: FunctionNode, cleanup: FunctionNode, effect: SwiftTestingScopeRule.Effect,
                provider: Provider? = nil) throws {
        try check(implementation, local: [cleanup.id], continuation: discoveryContinuation(implementation, provider: provider))
        let deferred = try deferredBody(of: cleanup)
        let actor = "$sScM6sharedScMvgZ"
        if effect == .applicationSession {
            try check(cleanup, sdk: [actor, Self.application], local: [deferred.id],
                      calls: [Self.launch, Self.wait], continuation: 0, assertions: .required)
            try check(deferred, calls: [Self.terminate, Self.wait], assertions: .required)
        } else {
            try check(cleanup, sdk: [actor], local: [deferred.id], continuation: 0)
            try portrait(deferred)
        }
    }

    func reset(_ entry: FunctionNode, effect: SwiftTestingScopeRule.Effect, observes: Bool) throws {
        if effect == .portrait { return try portrait(entry) }
        var calls: Set<String> = [Self.terminate, Self.launch, Self.wait]
        if observes { calls.insert(Self.exists) }
        try check(entry, sdk: [Self.application], calls: calls, assertions: .required)
    }

    private static let identity: Set<String> = [
        "$s10Foundation4UUIDVACycfC", "$s10Foundation4UUIDV10uuidStringSSvg",
        "$s10Foundation3URLV22appendingPathComponent_11isDirectoryACSS_SbtF",
    ]
    private static let suite = "$sSo14NSUserDefaultsC9suiteNameABSgSSSg_tcfC"
    private static let fileManager = "objc_method FileManager.`default`!getter.foreign : (FileManager.Type) -> () -> FileManager"

    func hasCaseIdentity(_ implementation: FunctionNode) -> Bool {
        guard let refs = implementation.compilerReferences, Self.identity.isSubset(of: refs) else { return false }
        return Self.identity.allSatisfy { graph.functions[$0]?.hasProjectRuntimeContext != true }
    }

    func storage(_ implementation: FunctionNode, store: String, provider: Provider? = nil) throws -> String {
        guard hasCaseIdentity(implementation), let refs = implementation.compilerReferences else {
            throw ImpactError("Unverified Foundation UUID.uuidString or directory construction in " + implementation.name)
        }
        let bound = refs.compactMap { graph.functions[$0] }
        func binding(_ name: String) throws -> FunctionNode {
            let matches = bound.filter { $0.module == implementation.module && $0.name == name }
            guard matches.count == 1, let match = matches.first else { throw ImpactError("Missing or ambiguous binding for " + name) }
            return match
        }
        let address = try binding(store + ".$current.unsafeMutableAddressor")
        guard SwiftTestingTaskLocalProof.optionalStorage(address, store: store, in: graph) else {
            throw ImpactError("Unverified TaskLocal initializer for " + store)
        }
        let initializer = try binding(store + ".init(directory:makePreferences:)")
        let factory = try binding("closure #1 in " + implementation.name)
        let callback = try binding("closure #2 in " + implementation.name)
        let deferred = try deferredBody(of: implementation)
        try check(implementation, sdk: Self.identity.union([
            SwiftTestingTaskLocalProof.withValue, SwiftTestingTaskLocalProof.string,
            "$s10Foundation22_convertNSErrorToErrorys0E0_pSo0C0CSgF",
            "$s10Foundation3URLV19_bridgeToObjectiveCSo5NSURLCyF",
            "$s10Foundation3URLV36_unconditionallyBridgeFromObjectiveCyACSo5NSURLCSgFZ",
        ]), local: [address.id, initializer.id, factory.id, callback.id, deferred.id], calls: [
            Self.fileManager,
            "objc_method FileManager.temporaryDirectory!getter.foreign : (FileManager) -> () -> URL",
            "objc_method FileManager.createDirectory!foreign : (FileManager) -> (URL, Bool, [FileAttributeKey : Any]?) throws -> ()",
        ], continuation: discoveryContinuation(implementation, provider: provider))
        guard SwiftTestingRuntimeProof.continuationBounded(callback.id, in: graph) else {
            throw ImpactError("Unverified store continuation in " + implementation.name)
        }
        try check(initializer)
        try check(callback, continuation: 2)
        try check(factory, sdk: [Self.suite, "$ss17_assertionFailure__4file4line5flagss5NeverOs12StaticStringV_A2HSus6UInt32VtF"])
        try check(deferred, sdk: [
            Self.suite, "$s10Foundation22_convertNSErrorToErrorys0E0_pSo0C0CSgF", "$s10Foundation3URLV19_bridgeToObjectiveCSo5NSURLCyF",
            "$s10Foundation3URLV4pathSSvg", "$sSD10FoundationE36_unconditionallyBridgeFromObjectiveCySDyxq_GSo12NSDictionaryCSgFZ",
            "$sSD7isEmptySbvg", "$sSS10FoundationE19_bridgeToObjectiveCSo8NSStringCyF",
        ], calls: [
            Self.fileManager,
            "objc_method FileManager.removeItem!foreign : (FileManager) -> (URL) throws -> ()",
            "objc_method FileManager.fileExists!foreign : (FileManager) -> (String) -> Bool",
            "objc_method UserDefaults.persistentDomain!foreign : (UserDefaults) -> (String) -> [String : Any]?",
            "objc_method UserDefaults.removePersistentDomain!foreign : (UserDefaults) -> (String) -> ()",
        ], comparison: "Optional<Bool>", assertions: .required)
        return address.id
    }
}
