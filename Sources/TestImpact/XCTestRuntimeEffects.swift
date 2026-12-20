// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import SwiftSyntax

/// Positive effect contracts for ownership exclusions. Receiver identity alone
/// cannot close an SDK implementation, its arguments, or a stored callback.
struct XCTestRuntimeEffects {
    private static let callbackSymbols: [String: String] = [
        "$sSTsE5first5where7ElementQzSgSbADKXE_tKF": "first",
        "$sSTsE3max2by7ElementQzSgSbAD_ADtKXE_tKF": "max",
        "$sSTsE10compactMapySayqd__Gqd__Sg7ElementQzKXEKlF": "compactMap",
        "$sSmsE6filteryxSb7ElementQzqd__YKXEqd__YKs5ErrorRd__lF": "filter",
        "$sSmsE6filteryxSb7ElementQzKXEKF": "filter",
        "$sSTsE10allSatisfyyS2b7ElementQzKXEKF": "allSatisfy",
        "$sSlsE3mapySayqd__Gqd__7ElementQzqd_0_YKXEqd_0_YKs5ErrorRd_0_r0_lF": "map"
    ]
    private static let callbackMethods = Set(callbackSymbols.values)
    private static let assertions = SDKTestHelperSyntax.assertions.union(["XCTUnwrap", "XCTAssertEqualWithAccuracy", "XCTAssertNotEqualWithAccuracy"])
    static let sourceMethods = callbackMethods.union(assertions)

    /// Every reference must be an immediate call. Collection callbacks must be
    /// literal closures; their compiled bodies still undergo the effect walk.
    /// A method value, alias or cached callback invalidates the module contract.
    static func inlineCallbacks(_ identifiers: [String: [TokenSyntax]]) -> Set<String> {
        Set(sourceMethods.filter { name in
            (identifiers[name] ?? []).allSatisfy { token in
                guard let reference = token.parent?.as(DeclReferenceExprSyntax.self) else { return false }
                let expression = reference.parent?.as(MemberAccessExprSyntax.self).map(Syntax.init) ?? Syntax(reference)
                guard let call = expression.parent?.as(FunctionCallExprSyntax.self), call.calledExpression.id == expression.id,
                      call.additionalTrailingClosures.isEmpty else { return false }
                if assertions.contains(name) { return true } // Compiler-created autoclosures.
                return (call.arguments.isEmpty && call.trailingClosure != nil) ||
                    (call.trailingClosure == nil && call.arguments.count == 1 && call.arguments.first?.expression.is(ClosureExprSyntax.self) == true)
            }
        })
    }

    // These exact operations manipulate closed scalar storage or compiler
    // bookkeeping. No module-wide or arbitrary symbol-prefix trust is granted.
    private static let nativeValues: Set<String> = [
        "swift_task_isCurrentExecutor", "swift_task_reportUnexpectedExecutor",
        "$sScM6sharedScMvgZ", "$sSS21_builtinStringLiteral17utf8CodeUnitCount7isASCIISSBp_BwBi1_tcfC",
        "$sSJ38_builtinExtendedGraphemeClusterLiteral17utf8CodeUnitCount7isASCIISJBp_BwBi1_tcfC",
        "$ss27_allocateUninitializedArrayySayxG_BptBwlF", "$sSa22_allocateUninitializedySayxG_SpyxGtSiFZ",
        "$ss27_finalizeUninitializedArrayySayxGABnlF",
        "$ss17_assertionFailure__4file4line5flagss5NeverOs12StaticStringV_A2HSus6UInt32VtF",
        "$ss18_fatalErrorMessage__4file4line5flagss5NeverOs12StaticStringV_A2HSus6UInt32VtF",
        "$ss26DefaultStringInterpolationV15literalCapacity18interpolationCountABSi_SitcfC",
        "$sSo6CGRectV12CoreGraphicsE4minXAC7CGFloatVvg", "$sSo6CGRectV12CoreGraphicsE4minYAC7CGFloatVvg",
        "$sSo6CGRectV12CoreGraphicsE4maxXAC7CGFloatVvg", "$sSo6CGRectV12CoreGraphicsE4maxYAC7CGFloatVvg",
        "$sSo6CGRectV12CoreGraphicsE7isEmptySbvg", "$sSo6CGRectV12CoreGraphicsE12intersectionyA2BF",
        "$sSo6CGRectV12CoreGraphicsE8containsySbABF", "$sSo6CGRectV12CoreGraphicsE8containsySbSo7CGPointVF",
        "$sSo6CGRectV12CoreGraphicsE10intersectsySbABF", "$sSo6CGRectV12CoreGraphicsE10isInfiniteSbvg",
        "$sSo6CGRectV12CoreGraphicsE4midXAC7CGFloatVvg", "$sSo6CGRectV12CoreGraphicsE4midYAC7CGFloatVvg",
        "$sSo6CGRectV12CoreGraphicsE5widthAC7CGFloatVvg", "$sSo6CGRectV12CoreGraphicsE6heightAC7CGFloatVvg",
        "$sSo6CGRectV12CoreGraphicsE6isNullSbvg"
    ]
    // Swift String and collection values can hold lazy Cocoa storage. Their
    // nominal Swift type does not close an NSString/NSArray subclass's getters.
    private static let storedValues: Set<String> = [
        "$sSS12makeIteratorSS0B0VyF", "$sSS8IteratorV4nextSJSgyF", "$sSS6appendyySJF", "$sSSySSSJcfC",
        "$sSS1poiyS2S_SStFZ", "$sSS2eeoiySbSS_SStFZ", "$sSS2peoiyySSz_SStFZ",
        "$sSS9repeating5countS2S_SitcfC", "$sSS5countSivg", "$sSS7isEmptySbvg", "$sSS10lowercasedSSyF",
        "$sSJ8isNumberSbvg", "$sSdySdSgSscfC", "$sSa5countSivg",
        "$sSD4keysSD4KeysVyxq__Gvg", "$sSD6valuesSD6ValuesVyxq__Gvg",
        "$ss17_assertionFailure__4file4line5flagss5NeverOs12StaticStringV_SSAHSus6UInt32VtF",
        "$ss26DefaultStringInterpolationV13appendLiteralyySSF"
    ]

    private let graph: DependencyGraph
    private let inputs: XCTestSourceFileAccess.RunnerInputs
    private let sourcePaths: Set<String>
    private let inlineMethods: [String: Set<String>]
    private let projectTypes: [String: Set<String>]
    private let declaredNames: Set<String>
    private let declaredMembers: Set<String>
    private let predicateSites: [String: Set<String>]
    private let codingSites: [String: Set<String>]
    private let expectationOwners: [String: Set<SourceRegion>]
    private let bridgeFreeModules: Set<String>
    private let closedValueStorage: Bool

    /// Swift values can retain lazy Cocoa storage, and imported initializer
    /// thunks forward metatypes. Close their effects only when every project
    /// class has a proven native Swift or unrelated XCTest/NSObject root in both revisions.
    /// Unknown parents and alias chains retain coverage.
    static func closedValueStorage(_ revisions: [[SwiftSourceSnapshot]]) -> Bool {
        revisions.allSatisfy { files in
            let names = Set(files.flatMap { $0.ownershipDeclaredNames ?? $0.identifierNames ?? [] })
            guard names.isDisjoint(with: ["XCUIApplication", "NSPredicate", "XCTNSPredicateExpectation", "XCTestCase", "NSObject", "XCTest", "Foundation"]),
                  files.allSatisfy({ file in
                      file.helperImportsLocal == true && file.superclasses != nil && file.ownershipTypeBindings != nil &&
                          file.ownershipElementDispatch?.selectors.allSatisfy({
                              SDKTestHelperSyntax.canonicalName($0).split(separator: ".").last?.hasPrefix("init") == false
                          }) == true
                  }) else { return false }
            var unrelated: Set<String> = ["NSObject", "Foundation.NSObject", "XCTestCase", "XCTest.XCTestCase"]
            var parents: [String: Set<String>] = [:]
            for file in files {
                for (name, bases) in file.superclasses ?? [:] {
                    parents[name, default: []].formUnion(bases)
                    if let local = name.split(separator: ".").last { parents[String(local), default: []].formUnion(bases) }
                }
                for (name, binding) in file.ownershipTypeBindings ?? [:] {
                    if case let .alias(target) = binding.kind { parents[name, default: []].insert(target) }
                }
            }
            while true {
                // A native Swift root has no imported superclass callbacks.
                // Include its descendants; aliases still need a closed target.
                let closed = Set(parents.compactMap { name, bases in
                    !unrelated.contains(name) && bases.isSubset(of: unrelated) ? name : nil
                })
                if closed.isEmpty { break }
                unrelated.formUnion(closed)
            }
            return files.allSatisfy { ($0.superclasses ?? [:]).values.allSatisfy { Set($0).isSubset(of: unrelated) } }
        }
    }

    init(graph: DependencyGraph, inputs: XCTestSourceFileAccess.RunnerInputs,
         revisions: [[String: SwiftSourceSnapshot]], keys: Set<String>,
         predicateSites: [String: Set<String>], codingSites: [String: Set<String>],
         expectationOwners: [String: Set<SourceRegion>], noncopyingArrayModules: Set<String>) {
        self.graph = graph; self.inputs = inputs
        sourcePaths = Set(keys.compactMap { key in
            guard let colon = key.firstIndex(of: ":") else { return nil }
            return String(key[key.index(after: colon)...])
        })
        self.predicateSites = predicateSites; self.codingSites = codingSites
        self.expectationOwners = expectationOwners
        bridgeFreeModules = !inputs.repositoryModules.isEmpty && inputs.repositoryModules.isSubset(of: noncopyingArrayModules) ? noncopyingArrayModules : []
        let files = revisions.map { revision in keys.compactMap { revision[$0] } }
        closedValueStorage = Self.closedValueStorage(files)
        declaredNames = Set(files.joined().flatMap { $0.ownershipDeclaredNames ?? $0.identifierNames ?? [] })
        let members: [String] = files.joined().flatMap {
            ($0.dispatchMembers ?? []).union($0.ownershipElementDispatch?.selectors ?? [])
        }
        declaredMembers = Set(members.compactMap {
            SDKTestHelperSyntax.canonicalName($0).split(separator: ".").last.map { String($0) }
        })
        var methods: [String: Set<String>] = [:], types: [String: Set<String>] = [:]
        for module in inputs.repositoryModules {
            let snapshots = revisions.map { revision in keys.filter { $0.hasPrefix(module + ":") }.compactMap { revision[$0] } }
            methods[module] = snapshots.joined().reduce(Self.sourceMethods) { $0.intersection($1.ownershipInlineCallbacks ?? []) }
            let indices = snapshots.map { OwnershipTypeIndex($0, module: module) }
            let conformances = indices.compactMap { $0.conformingTypes() }
            guard conformances.count == snapshots.count else { continue }
            let candidates = Set(snapshots.joined().flatMap { ($0.helperSafeClasses ?? [:]).keys })
            types[module] = Set(candidates.filter { name in
                zip(indices, conformances).allSatisfy { index, excluded in
                    PrivateTestHelperIsolation.safeHierarchy(name, module: module, sources: index.sources, excluding: excluded)
                }
            }.map { $0.hasPrefix(module + ".") ? String($0.dropFirst(module.count + 1)) : $0 })
        }
        inlineMethods = methods; projectTypes = types
    }

    private func hasInlineContract(_ method: String, in node: FunctionNode) -> Bool {
        // Serialized SDK bodies are not authenticated by a project's unrelated
        // literal call. Only the source caller can supply this contract.
        guard node.id.hasPrefix("$s" + String(node.module.utf8.count) + node.module),
              !node.regions.isEmpty, node.regions.allSatisfy({ sourcePaths.contains($0.path) }),
              let origins = node.captureModules, !origins.isEmpty else { return false }
        return origins.allSatisfy { inlineMethods[$0]?.contains(method) == true }
    }

    private func allowsReference(_ symbol: String, in node: FunctionNode) -> Bool {
        if Self.nativeValues.contains(symbol) { return true }
        if Self.storedValues.contains(symbol), closedValueStorage { return true }
        if symbol == SDKReceiverContracts.objectBridge, XCTestSelectorDispatch.expectationThunks.contains(node.id),
           let origins = node.captureModules, !origins.isEmpty, origins.isSubset(of: bridgeFreeModules) { return true }
        if symbol == "$sSo11NSPredicateC10FoundationE6format_ABSSh_s7CVarArg_pdtcfC", closedValueStorage {
            var reference = node
            reference.compilerReferences = [symbol]
            return !inputs.hasUnverifiedRuntimeWitness(reference, in: graph)
        }
        // These catalogs identify exact value/protocol operations, not the
        // receiver-origin catalog. Every runtime operand must pass its separate
        // closed-witness proof; callbacks additionally require literal origins.
        if SDKReceiverContracts.values.contains(symbol) || SDKReceiverContracts.errorFormatting.contains(symbol) ||
            SDKReceiverContracts.collections.contains(symbol) ||
            ["$sSD17dictionaryLiteralSDyxq_Gx_q_td_tcfC", "$sSTsSL7ElementRpzrlE6sortedSayABGyF"].contains(symbol) {
            guard closedValueStorage else { return false }
            if let name = Self.assertions.first(where: { symbol.hasPrefix("$s6XCTest" + String($0.utf8.count) + $0) }),
               !hasInlineContract(name, in: node) { return false }
            if let name = Self.callbackSymbols[symbol],
               !hasInlineContract(name, in: node) { return false }
            var reference = node
            reference.compilerReferences = [symbol]
            return !inputs.hasUnverifiedRuntimeWitness(reference, in: graph)
        }
        // Compiler-emitted default assertion messages are constant strings.
        return SDKReceiverContracts.primitives.contains(symbol) && symbol.hasPrefix("$s6XCTest") && symbol.contains("FfA")
    }

    private func allowsDynamic(_ call: String, in node: FunctionNode) -> Bool {
        let parts = call.split(separator: " ", maxSplits: 2)
        guard parts.count == 3, let declaration = parts[1].split(separator: "!").first else { return false }
        let name = String(declaration)
        if !declaredNames.contains("XCTestCase") {
            if ["objc_super_method XCTestCase.init!initializer.foreign : (XCTestCase.Type) -> () -> XCTestCase",
                "objc_super_method XCTestCase.init!initializer.foreign : (XCTestCase.Type) -> (Selector) -> XCTestCase",
                "objc_super_method XCTestCase.init!initializer.foreign : (XCTestCase.Type) -> (NSInvocation?) -> XCTestCase",
                "objc_super_method XCTestCase.deinit!deallocator.foreign : (XCTestCase) -> () -> ()"].contains(call) { return true }
            if call == "objc_method XCTestCase.continueAfterFailure!setter.foreign : (XCTestCase) -> (Bool) -> ()",
               declaredMembers.isDisjoint(with: ["continueAfterFailure", "setContinueAfterFailure"]) { return true }
        }
        for owner in ["XCUIApplication", "NSPredicate"] where !declaredNames.contains(owner) {
            let arguments = owner == "NSPredicate" ? "Bool" : ""
            let signature = "objc_method " + owner + ".init!" + (owner == "NSPredicate" ? "allocator" : "initializer") +
                ".foreign : (" + owner + ".Type) -> (" + arguments + ") -> " + owner
            if call == signature, closedValueStorage { return true }
        }
        if name == "NSPredicate.evaluate", !declaredNames.contains("NSPredicate"),
           XCTestPredicateDispatch.hasAuditedSites(node, sites: predicateSites[node.module] ?? []) { return true }
        // compilerBlocker authenticates every reachable caller's predicate and
        // object before entering this audit. The thunk cannot admit an opaque
        // predicate merely because another caller has an audited expectation.
        if call == "objc_method XCTNSPredicateExpectation.init!initializer.foreign : (XCTNSPredicateExpectation.Type) -> (NSPredicate, Any?) -> XCTNSPredicateExpectation",
           closedValueStorage, XCTestSelectorDispatch.expectationThunks.contains(node.id),
           expectationOwners[node.module]?.isEmpty == false { return true }
        if XCTestFoundationCallbacks.hasVerifiedCodingContract(name, node: node, sites: codingSites[node.module] ?? []) { return true }
        // Captured dispatch can close a project XCTest hierarchy, never an SDK
        // base implementation merely because a project override was captured.
        guard let dot = name.lastIndex(of: "."),
              projectTypes[node.module]?.contains(String(name[..<dot])) == true,
              node.resolvedDynamicDeclarations.contains(where: { $0 == name || $0.hasPrefix(name + "@witness:") }),
              !node.dependencies.isEmpty,
              !node.uncertainties.contains(where: { $0.hasPrefix("Unresolved project dispatch:") || $0.hasPrefix("Imported conformance:") }) else { return false }
        return true
    }

    func blocker(for test: String, perEntry: Bool = false) -> String? {
        let roots = perEntry ? (graph.swiftTestingEntryRoots?[test] ?? graph.tests[test]) : graph.tests[test]
        guard let roots, !roots.isEmpty else { return "Missing compiled callback roots for " + test }
        var pending = Array(roots), visited = Set<String>()
        while let id = pending.popLast() {
            if perEntry && SwiftTestingDiscoveryRoots.isDiscoveryRoot(id) { continue }
            guard visited.insert(id).inserted else { continue }
            guard let node = graph.functions[id] else { return "Missing compiled callback effects for " + id }
            if node.uncertainties.contains("Indirect function invocation") || node.uncertainties.contains(SILParser.unparsedFunctionReference) {
                return "Unverified indirect callback effects through " + node.name
            }
            if node.compilerReferences == nil || node.receiverGenericCalls == nil || node.receiverErrorEffects?.isEmpty != true ||
                node.receiverGenericCalls?.contains(where: { $0.hasPrefix("@") }) == true {
                return "Unverified runtime callback effects through " + node.name
            }
            guard let signatures = node.dynamicCallSignatures else {
                return "Missing compiled callback signatures for " + node.name
            }
            let declarations = Set(signatures.compactMap { $0.split(separator: " ", maxSplits: 2).dropFirst().first?.split(separator: "!").first.map(String.init) })
            guard node.dynamicDeclarations.isSubset(of: declarations) else {
                return "Incomplete compiled callback signatures for " + node.name
            }
            for call in signatures.sorted() where !allowsDynamic(call, in: node) {
                return "Unmodeled SDK or dynamic callback effects through " + node.name + ": " + call
            }
            let references = node.compilerReferences ?? node.dependencies
            for reference in references.sorted() where !allowsReference(reference, in: node) {
                guard graph.functions[reference] != nil else {
                    return "Unmodeled external callback effects through " + node.name + ": " + reference
                }
                pending.append(reference)
            }
            pending.append(contentsOf: node.dependencies.subtracting(references).sorted())
        }
        return nil
    }
}
