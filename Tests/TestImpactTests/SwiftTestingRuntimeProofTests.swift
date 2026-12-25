// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

@Test(arguments: ["recursive", "sharedScopes", "profile", "nested", "scope", "nonSendableScope", "otherProvider", "guardedRun", "deferRun", "caseProvider", "guardedOpaque", "global", "opaque", "doubleRun", "conditionalRun", "escapedRun", "taskLocal", "arguments", "unknownArguments", "shadowArguments", "effectfulArguments", "stringArguments", "unicodeArguments", "emptyStringArguments", "shadowStringArguments", "effectfulStringArguments", "sharedStringArguments", "interpolatedStringArguments", "eager", "referencePayload", "mainActorRun", "mainActorGlobal", "mainActorOpaque", "mainActorReference"])
func compiledTestingRuntimeCallbacks(scenario: String) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("testing-runtime-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let compiler = try CommandRunner.run("xcrun", ["--find", "swiftc"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let plugins = URL(fileURLWithPath: compiler).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lib/swift/host/plugins/testing")
    let identity = "try await run()"
    let scoping = ["scope", "nonSendableScope", "otherProvider", "guardedRun", "deferRun", "caseProvider", "guardedOpaque", "doubleRun", "conditionalRun", "escapedRun", "taskLocal", "mainActorRun", "mainActorGlobal", "mainActorOpaque", "mainActorReference"].contains(scenario)
    let callback: String
    switch scenario {
    case "guardedRun", "guardedOpaque", "mainActorRun", "mainActorGlobal", "mainActorOpaque", "mainActorReference": callback = "guard testCase != nil else { try await run(); return }; try await forward(run)"
    case "deferRun": callback = "defer { hook() }; try await run()"
    case "doubleRun": callback = identity + "; " + identity
    case "conditionalRun": callback = "if testCase != nil { " + identity + " }"
    case "escapedRun": callback = "try await withoutActuallyEscaping(run) { escaped in try await Task { try await escaped() }.value }"
    case "taskLocal": callback = "try await Context.$value.withValue(true) { try await run() }"
    default: callback = identity
    }
    let provider = """
    struct Provider: TestScoping {
        func provideScope(for test: Test, testCase: Test.Case?, performing run: @Sendable () async throws -> Void) async throws { \(callback) }
    }
    """
    let scopeMethod = "func provideScope(for test: Test, testCase: Test.Case?, performing run: \(scenario == "nonSendableScope" ? "" : "@Sendable ")() async throws -> Void) async throws { \(callback) }"
    let prepare: String
    switch scenario {
    case "global": prepare = "shared = true"
    case "opaque": prepare = "opaque()"
    default: prepare = "hook()"
    }
    let forwardingBody: String
    switch scenario {
    case "mainActorGlobal": forwardingBody = "shared = true; try await run()"
    case "mainActorOpaque": forwardingBody = "opaque(); try await run()"
    case "mainActorReference": forwardingBody = "let token = Token(); defer { withExtendedLifetime(token) {} }; try await run()"
    case "mainActorRun": forwardingBody = "defer { hook() }; try await run()"
    default: forwardingBody = (scenario == "guardedOpaque" ? "opaque(); " : "") + "try await run()"
    }
    let trait = """
    import Testing
    \(scenario == "taskLocal" ? "enum Context { @TaskLocal static var value = false }" : "")
    nonisolated(unsafe) var shared = false
    @_silgen_name("opaque_runtime") func opaque()
    func hook() {}
    \(scenario.hasPrefix("mainActor") ? "@MainActor " : "")func forward(_ run: @Sendable () async throws -> Void) async throws { \(forwardingBody) }
    final class Token { deinit { shared = true } }
    \(scenario == "otherProvider" ? provider : "")
    struct Marker: TestTrait, SuiteTrait\(scoping && scenario != "otherProvider" ? ", TestScoping" : "") {
        \(scenario == "referencePayload" ? "let token = Token()" : "")
        var isRecursive: Swift.Bool { true }
        \(scenario == "caseProvider" ? "func scopeProvider(for test: Test, testCase: Test.Case?) -> Self? { testCase == nil ? nil : self }" : "")
        func prepare(for test: Test) async throws { \(prepare) }
        \(scoping && scenario != "otherProvider" ? scopeMethod : "")
        \(scenario == "otherProvider" ? "func scopeProvider(for test: Test, testCase: Test.Case?) -> Provider? { Provider() }" : "")
    }
    func makeMarker() -> Marker { \(scenario == "eager" ? "shared = true; " : "")return Marker() }
    """
    let stringScenario = scenario.contains("StringArguments") || ["stringArguments", "unicodeArguments"].contains(scenario)
    let boundedArguments = ["arguments", "stringArguments", "unicodeArguments", "emptyStringArguments"].contains(scenario)
    let argumentScenario = stringScenario || ["arguments", "unknownArguments", "shadowArguments", "effectfulArguments"].contains(scenario)
    let entry: String
    switch scenario {
    case "arguments": entry = "@Test(arguments: [true]) func one(_ value: Bool) {}"
    case "unknownArguments": entry = "@Test(arguments: Set([true])) func one(_ value: Bool) {}"
    case "shadowArguments": entry = "@Test(arguments: [Bool()]) func one(_ value: Bool) {}"
    case "effectfulArguments": entry = "@Test(arguments: makeArguments()) func one(_ value: Bool) {}"
    case "stringArguments": entry = "@Test(arguments: [\"Favicon\", \"Thumbnail\", \"Symbol\"]) func one(_ value: String) {}"
    case "unicodeArguments": entry = "@Test(arguments: [\"café\", \"🧪\"]) func one(_ value: String) {}"
    case "emptyStringArguments": entry = "@Test(arguments: [\"\"]) func one(_ value: String) {}"
    case "shadowStringArguments": entry = "@Test(arguments: [\"shadow\"]) func one(_ value: String) {}"
    case "effectfulStringArguments": entry = "@Test(arguments: makeArguments()) func one(_ value: String) {}"
    case "sharedStringArguments": entry = "@Test(arguments: sharedArguments) func one(_ value: String) {}"
    case "interpolatedStringArguments": entry = "@Test(arguments: [\"value \\(shared)\"]) func one(_ value: String) {}"
    default: entry = "@Test func one() {}"
    }
    let files = ["Traits.swift": trait, "Tests.swift": """
    import Testing
    \(scenario == "shadowArguments" ? "struct Bool: Sendable {}" : "")
    \(scenario == "effectfulArguments" ? "func makeArguments() -> [Bool] { shared = true; return [true] }" : "")
    \(scenario == "shadowStringArguments" ? "struct String: ExpressibleByStringLiteral, Sendable { init(stringLiteral: Swift.String) {} }" : "")
    \(scenario == "effectfulStringArguments" ? "func makeArguments() -> [String] { shared = true; return [\"value\"] }" : "")
    \(scenario == "sharedStringArguments" ? "nonisolated(unsafe) var sharedArguments: [String] = [\"value\"]" : "")
    @Suite(\(scenario == "eager" ? "makeMarker()" : "Marker()")) struct Scoped { \(scenario == "nested" ? "struct Inner { " + entry + " }" : entry) }
    \(scenario == "sharedScopes" ? "@Suite(Marker())" : "") struct Other { @Test func two() { let _ = 2 } }
    """]
    let tests = ["UI/Other/two()", argumentScenario ? "UI/Scoped/one(_:)" : (scenario == "nested" ? "UI/Scoped/Inner/one()" : "UI/Scoped/one()")]
    // Link the opaque symbol for inventory capture without teaching the
    // analyzer a body for it. The independently captured SIL remains opaque.
    let link: [String]
    if ["opaque", "guardedOpaque", "mainActorOpaque"].contains(scenario) {
        let c = root.appendingPathComponent("opaque.c"), object = root.appendingPathComponent("opaque.o")
        try Data("void opaque_runtime(void) {}".utf8).write(to: c)
        _ = try CommandRunner.run("xcrun", ["clang", "-c", c.path, "-o", object.path], at: root)
        link = [object.path]
    } else { link = [] }
    let flags = ["-plugin-path", plugins.path] + (scenario == "profile" ? ["-profile-generate", "-profile-coverage-mapping"] : [])
    var head = try boundaryGraph(files, tests: tests, root: root, compilerArguments: flags,
        allowTestDiagnostics: true, compiler: compiler, linkArguments: link)
    head.mappings?.ignoredDocumentation = ["**.md"]
    let graph = try #require(head.dependencies)
    if let directory = ProcessInfo.processInfo.environment["IMPACT_RUNTIME_PROOF_DEBUG"] {
        try JSONEncoder().encode(head).write(to: URL(fileURLWithPath: directory).appendingPathComponent(scenario + ".json"))
        let evaluations = graph.functions.values.filter { $0.swiftTestingRuntimeTraits != nil }.map { node in
            ["name": node.name, "construction": SwiftTestingRuntimeProof.construction(node, in: graph),
             "traits": SwiftTestingRuntimeProof.traits(node, in: graph),
             "callbacks": (node.swiftTestingRuntimeWitnesses ?? [:]).map { id, scope in
                 ["id": id, "scope": scope, "bounded": SwiftTestingRuntimeProof.bounded([id], in: graph, scope: scope)] as [String: Any]
             }] as [String: Any]
        }
        try JSONSerialization.data(withJSONObject: evaluations, options: [.prettyPrinted]).write(to: URL(fileURLWithPath: directory).appendingPathComponent(scenario + "-evaluation.json"))
    }
    // Profiling adds a linked initializer. Callback purity cannot close that
    // separate process-inventory gap even when every callback is modeled.
    let supported = boundedArguments || ["recursive", "sharedScopes", "nested", "scope", "nonSendableScope", "otherProvider", "guardedRun", "deferRun", "caseProvider", "mainActorRun"].contains(scenario)
    if scenario == "profile" {
        #expect(graph.functions.values.contains { SwiftTestingRuntimeProof.traits($0, in: graph) })
    }
    let scoped = tests[1]
    let audit = try SwiftTestingRuntimeAudit.inspect(head)
    #expect(audit.factories.values.contains { $0.traits } == supported || scenario == "profile" || scenario == "eager" || argumentScenario)
    if supported { #expect(audit.callbacks.values.allSatisfy { $0.supported }) }
    if ["global", "opaque", "guardedOpaque", "taskLocal", "referencePayload", "mainActorGlobal", "mainActorOpaque", "mainActorReference"].contains(scenario) {
        #expect(audit.callbacks.values.contains { !$0.supported && !$0.evidence.isEmpty })
    }
    if supported {
        #expect(graph.testDiagnostics[scoped]?.isEmpty ?? true, "\(graph.testDiagnostics[scoped] ?? [])")
        #expect(graph.functions[SwiftTestingDiscoveryRoots.processRoot("UI")]?.hasOpaqueRuntimeDependency == false)
    } else {
        #expect(graph.testDiagnostics[scoped]?.isEmpty == false)
    }
    var old = head.sources
    old["UI:Tests.swift"] = SwiftSourceSnapshot.parse(files["Tests.swift"]!.replacingOccurrences(of: "let _ = 2", with: "let _ = 1"), path: "Tests.swift", module: "UI")
    func report(_ snapshot: XcodeTestGraph) -> ImpactReport {
        XcodeHeadOnlySelector.select(current: snapshot, source: .init(base: old, mappings: snapshot.mappings),
            changes: [.init(path: "Tests.swift")], baseRevision: "base")
    }
    for payload in [try GraphArchive.encode(head), try JSONEncoder().encode(head)] {
        let saved = try GraphArchive.decode(payload)
        let result = report(saved)
        #expect(result.selectedTests == (supported ? [tests[0]] : tests).sorted(), "\(scenario): \(result.diagnostics.map(\.message))")
        #expect(result.explanations.contains { $0.test == tests[0] && $0.kind == "dependency" })

        if boundedArguments && stringScenario {
            let currentGraph = try #require(saved.dependencies)
            let factory = try #require(currentGraph.functions.values.first { $0.swiftTestingRuntimeArguments != nil })
            #expect(SwiftTestingRuntimeProof.arguments(factory, in: currentGraph))
            let provider = try #require(factory.swiftTestingRuntimeArguments?.providers.first)
            let literal = "$sSS21_builtinStringLiteral17utf8CodeUnitCount7isASCIISSBp_BwBi1_tcfC"
            #expect(currentGraph.functions[provider]?.compilerReferences?.contains(literal) == true)
            for fault in ["sdkIdentity", "state", "lifetime", "instructions", "directReferences", "extraEdge", "dynamicDispatch"] {
                var candidate = currentGraph
                switch fault {
                case "sdkIdentity":
                    candidate.functions[literal] = .init(id: literal, module: "UI", name: "shadow",
                        regions: [.init(path: "Tests.swift", startLine: 1, endLine: 1)])
                case "state": candidate.functions[provider]?.stateAccesses = ["shared"]
                case "lifetime": candidate.functions[provider]?.mayDestroyValue = true
                case "instructions": candidate.functions[provider]?.hasModeledDiscoveryInstructions = nil
                case "directReferences": candidate.functions[provider]?.compilerReferences = nil
                case "extraEdge": candidate.functions[provider]?.dependencies.insert("unmodeled")
                default: candidate.functions[provider]?.dynamicDeclarations = ["unmodeled"]
                }
                #expect(!SwiftTestingRuntimeProof.arguments(factory, in: candidate), "\(scenario): \(fault)")
            }
            var argumentBase = saved.sources
            argumentBase["UI:Tests.swift"] = .parse(try #require(files["Tests.swift"])
                .replacingOccurrences(of: entry, with: entry.replacingOccurrences(of: "arguments: [", with: "arguments: [\"earlier\", ")),
                path: "Tests.swift", module: "UI")
            let argumentEdit = XcodeHeadOnlySelector.select(current: saved,
                source: .init(base: argumentBase, mappings: saved.mappings),
                changes: [.init(path: "Tests.swift")], baseRevision: "base")
            #expect(argumentEdit.selectedTests == [scoped], "\(scenario): \(argumentEdit.diagnostics.map(\.message))")
        }

        var helperBase = saved.sources
        helperBase["UI:Traits.swift"] = SwiftSourceSnapshot.parse(
            try #require(files["Traits.swift"]).replacingOccurrences(of: "func hook() {}", with: "func hook() { let _ = 1 }"),
            path: "Traits.swift", module: "UI")
        let helperReport = XcodeHeadOnlySelector.select(current: saved, source: .init(base: helperBase, mappings: saved.mappings),
            changes: [.init(path: "Traits.swift")], baseRevision: "base")
        let processUnproven = ["profile", "eager", "referencePayload"].contains(scenario)
        let helperExpected = scenario == "sharedScopes" || processUnproven ? tests.sorted() : [scoped]
        #expect(helperReport.selectedTests == helperExpected, "\(scenario): \(helperReport.diagnostics.map(\.message))")
        if ["global", "opaque"].contains(scenario) {
            // This prepare body does not call hook. Retain only the affected
            // suite's unresolved runtime evidence rather than inventing a path.
            #expect(helperReport.diagnostics.contains { $0.tests.contains(scoped) })
        } else {
            #expect(helperReport.explanations.contains { $0.test == scoped && $0.kind == "dependency" })
        }

        for changes in [[], [FileChange(path: "AGENTS.md"), FileChange(path: "Documentation/Guide.md")], [FileChange(path: "Tests.swift")]] {
            var unchanged = saved.sources
            unchanged["UI:Tests.swift"] = SwiftSourceSnapshot.parse(
                try #require(files["Tests.swift"]) + "\n// Documentation with no executable change.\n",
                path: "Tests.swift", module: "UI")
            let unchangedReport = XcodeHeadOnlySelector.select(current: saved, source: .init(base: unchanged, mappings: saved.mappings),
                changes: changes, baseRevision: "base", documentation: ["AGENTS.md", "Documentation/Guide.md"])
            #expect(unchangedReport.selectedTests.isEmpty, "\(scenario): \(unchangedReport.diagnostics.map(\.message))")
        }
    }
    if scenario == "mainActorRun" {
        let actorOwners = graph.functions.values.filter { $0.swiftTestingRuntimeBody?.mainActorLifetimeVersion == 1 }
        #expect(!actorOwners.isEmpty)
        for node in actorOwners {
            for version in [nil, 0, 2] as [Int?] {
                var stale = head
                stale.dependencies!.functions[node.id]?.swiftTestingRuntimeBody?.mainActorLifetimeVersion = version
                #expect(report(try GraphArchive.decode(GraphArchive.encode(stale))).selectedTests == tests.sorted())
            }
        }
        var shadowed = head
        let sdk = SwiftTestingMainActorLifetime.getter
        shadowed.dependencies!.functions[sdk] = .init(id: sdk, module: "UI", name: "shadow", regions: [.init(path: "Traits.swift", startLine: 1, endLine: 1)])
        #expect(report(try GraphArchive.decode(GraphArchive.encode(shadowed))).selectedTests == tests.sorted())
    }
    if supported {
        // Preserve genuine callback consumers, even when the callback is pure.
        let hook = try #require(graph.functions.values.first { $0.name == "hook()" })
        #expect(graph.dependencyPath(from: graph.tests[scoped] ?? [], to: [hook.id]) != nil)
        for missing in ["body", "slots", "witness", "oneWitness", "version", "shadowSDK"] + (boundedArguments ? ["arguments", "argumentType", "argumentVersion", "argumentLegacyVersion", "argumentElementTypes", "argumentConformances"] : []) + (["guardedRun", "deferRun"].contains(scenario) ? ["flow", "flowVersion", "flowPosition"] : []) {
            var legacy = head
            for id in legacy.dependencies!.functions.keys {
                switch missing {
                case "body": legacy.dependencies!.functions[id]?.swiftTestingRuntimeBody = nil
                case "arguments": legacy.dependencies!.functions[id]?.swiftTestingRuntimeArguments = nil
                case "argumentType": legacy.dependencies!.functions[id]?.swiftTestingRuntimeArguments?.typesAuthenticated = nil
                case "argumentVersion": legacy.dependencies!.functions[id]?.swiftTestingRuntimeArguments?.version = 0
                case "argumentLegacyVersion": legacy.dependencies!.functions[id]?.swiftTestingRuntimeArguments?.version = 1
                case "argumentElementTypes": legacy.dependencies!.functions[id]?.swiftTestingRuntimeArguments?.elementTypes = nil
                case "argumentConformances": legacy.dependencies!.functions[id]?.swiftTestingRuntimeArguments?.conformanceInventoryComplete = nil
                case "flow": legacy.dependencies!.functions[id]?.swiftTestingScopeFlow = nil
                case "flowVersion": legacy.dependencies!.functions[id]?.swiftTestingScopeFlow?.version = 0
                case "flowPosition": legacy.dependencies!.functions[id]?.swiftTestingScopeFlow?.parameter = 100
                case "slots": legacy.dependencies!.functions[id]?.swiftTestingRuntimeTraits = nil
                case "witness": legacy.dependencies!.functions[id]?.swiftTestingRuntimeWitnesses = nil
                case "oneWitness":
                    if let witness = legacy.dependencies!.functions[id]?.swiftTestingRuntimeWitnesses?.keys.sorted().first {
                        legacy.dependencies!.functions[id]?.swiftTestingRuntimeWitnesses?.removeValue(forKey: witness)
                    }
                case "shadowSDK": break
                default: legacy.dependencies!.functions[id]?.swiftTestingRuntimeBody?.version = 0
                }
            }
            if missing == "shadowSDK" {
                let id = "$s7Testing5TraitPAAE8commentsSayAA7CommentVGvg"
                legacy.dependencies!.functions[id] = .init(id: id, module: "UI", name: "shadow", regions: [.init(path: "Traits.swift", startLine: 1, endLine: 1)])
            }
            let restored = try GraphArchive.decode(GraphArchive.encode(legacy))
            #expect(report(restored).selectedTests == tests.sorted(), "\(missing)")
        }
    }
    // App-hosted ownership remains app-hosted; trait purity does not grant
    // the hostless closed-runtime contract or erase production uncertainty.
    head.targets[0].productType = "com.apple.product-type.bundle.unit-test"
    head.runtimeInventory = .init(imports: ["UI": ["App"], "App": []], hosts: ["UI": ["UI", "App"]])
    let boundary = TestRuntimeBoundary(target: "UI", modules: ["UI"], rationale: "Test-only fixture")
    #expect(boundary.validationFailure(in: head) != nil)
}

@Test func swiftTestingScopeControlFlowDistinguishesSetupFailureFromSkippedReturns() {
    let header = "sil @scope : $@convention(thin) @async (@guaranteed @noescape @Sendable @async @callee_guaranteed () -> @error any Error) -> @error any Error {"
    let entry = "bb0(%0 : $@noescape @Sendable @async @callee_guaranteed () -> @error any Error):"
    let body = [header, entry,
        "try_apply %0() : $@noescape @Sendable @async @callee_guaranteed () -> @error any Error, normal bb1, error bb2",
        "bb1(%1 : $()):", "%2 = tuple ()", "return %2", "bb2(%3 : $any Error):", "throw %3"]
    #expect(SwiftTestingRuntimeProof.scopeFlow(body)?.parameter == 0)
    #expect(SwiftTestingRuntimeProof.scopeFlow([header, entry, "br bb0"]) == nil)
    #expect(SwiftTestingRuntimeProof.scopeFlow([header, entry, "%1 = copy_value %0", "return %1"]) == nil)
    // A preceding throwing setup may fail without invoking the continuation.
    // Its successful path must still invoke it exactly once.
    let skippedError = [header, entry, "%9 = function_ref @check : $@convention(thin) () -> @error any Error",
        "try_apply %9() : $@convention(thin) () -> @error any Error, normal bb1, error bb2",
        "bb1(%1 : $()):",
        "try_apply %0() : $@noescape @Sendable @async @callee_guaranteed () -> @error any Error, normal bb3, error bb4",
        "bb2(%2 : $any Error):", "throw %2", "bb3(%3 : $()):", "%5 = tuple ()", "return %5",
        "bb4(%4 : $any Error):", "throw %4"]
    let setup = SwiftTestingRuntimeProof.scopeFlow(skippedError)
    #expect(setup?.version == 3)
    #expect(setup?.parameter == 0)
    #expect(setup?.modeledOperations == true)
    let skippedReturn = skippedError.flatMap { $0 == "throw %2" ? ["%20 = tuple ()", "return %20"] : [$0] }
    #expect(SwiftTestingRuntimeProof.scopeFlow(skippedReturn) == nil)
    #expect(SwiftTestingRuntimeProof.scopeFlow([header, entry, "throw %8"]) == nil)
    #expect(SwiftTestingRuntimeProof.scopeFlow([header, entry, "unreachable"]) == nil)
    let trappedSetup = skippedError.map { $0 == "throw %2" ? "unreachable" : $0 }
    #expect(SwiftTestingRuntimeProof.scopeFlow(trappedSetup)?.parameter == 0)
    #expect(SwiftTestingRuntimeProof.scopeFlow(trappedSetup)?.modeledOperations == false)
    let repeated = [header, entry,
        "try_apply %0() : $@noescape @Sendable @async @callee_guaranteed () -> @error any Error, normal bb1, error bb4",
        "bb1(%1 : $()):",
        "try_apply %0() : $@noescape @Sendable @async @callee_guaranteed () -> @error any Error, normal bb3, error bb4",
        "bb3(%3 : $()):", "%5 = tuple ()", "return %5", "bb4(%4 : $any Error):", "throw %4"]
    #expect(SwiftTestingRuntimeProof.scopeFlow(repeated) == nil)
}

@Test func borrowedScopeConversionPreservesLifetimeAndRejectsSignatureChanges() {
    let source = "@noescape @Sendable @async @callee_guaranteed () -> @error any Error"
    let target = source.replacingOccurrences(of: "@Sendable ", with: "")
    let header = "sil @scope : $@convention(thin) @async (@guaranteed " + source + ") -> @error any Error {"
    func body(conversion: String, call: String = "%1", extra: [String] = []) -> [String] {
        [header, "bb0(%0 : $" + source + "):", conversion] + extra + [
            "try_apply " + call + "() : $" + target + ", normal bb1, error bb2",
            "bb1(%2 : $()):", "%3 = tuple ()", "return %3", "bb2(%4 : $any Error):", "throw %4"]
    }
    let conversion = "%1 = convert_function %0 : $" + source + " to $" + target
    #expect(SwiftTestingRuntimeProof.scopeFlow(body(conversion: conversion))?.modeledOperations == true)
    let wrongInput = body(conversion: conversion).map { $0.replacingOccurrences(of: "any Error", with: "any ErrorPayload") }
    #expect(SwiftTestingRuntimeProof.scopeFlow(wrongInput) == nil)
    for replacement in [target.replacingOccurrences(of: "@noescape ", with: ""),
                        "@MainActor " + target,
                        target.replacingOccurrences(of: "()", with: "(Int)"),
                        target.replacingOccurrences(of: "@error any Error", with: "Int"),
                        target.replacingOccurrences(of: "any Error", with: "SpecificError")] {
        let changed = "%1 = convert_function %0 : $" + source + " to $" + replacement
        #expect(SwiftTestingRuntimeProof.scopeFlow(body(conversion: changed)) == nil, "\(replacement)")
    }
    for escaped in ["%5 = copy_value %1", "store %1 to %99", "%5 = partial_apply [callee_guaranteed] %99(%1)"] {
        #expect(SwiftTestingRuntimeProof.scopeFlow(body(conversion: conversion, extra: [escaped])) == nil)
    }
    let double = body(conversion: conversion, extra: [
        "try_apply %0() : $" + source + ", normal bb9, error bb2", "bb9(%99 : $()):"])
    #expect(SwiftTestingRuntimeProof.scopeFlow(double) == nil)
}


@Test(arguments: ["current", "archive", "json"])
func runtimeProofDoesNotReuseScopeEvidenceForOrdinaryReferences(representation: String) throws {
    func node(_ id: String, references: Set<String>, scope: Bool) -> FunctionNode {
        var node = FunctionNode(id: id, module: "Tests", name: id, dependencies: references)
        node.compilerReferences = references
        node.stateAccesses = []
        node.mayDestroyValue = false
        node.swiftTestingRuntimeBody = .init(trivialResult: true, scopeForwarding: scope ? "invoke" : nil)
        return node
    }
    var callback = node("callback", references: [], scope: true)
    callback.swiftTestingScopeFlow = .init(parameter: 0, forwards: [:], modeledOperations: true)
    let observer = node("observer", references: [callback.id], scope: false)
    var wrapper = node("wrapper", references: [callback.id, observer.id], scope: true)
    wrapper.swiftTestingRuntimeBody?.version = 2
    wrapper.swiftTestingScopeFlow = .init(parameter: 0, forwards: [callback.id: 0], modeledOperations: true)
    var graph = DependencyGraph(functions: [wrapper.id: wrapper, callback.id: callback, observer.id: observer])
    if representation != "current" {
        var snapshot = XcodeTestGraph(targets: [], tests: [])
        snapshot.dependencies = graph
        let data = try representation == "archive" ? GraphArchive.encode(snapshot) : JSONEncoder().encode(snapshot)
        graph = try #require(GraphArchive.decode(data).dependencies)
    }
    #expect(SwiftTestingRuntimeProof.bounded([callback.id], in: graph, scope: true))
    #expect(!SwiftTestingRuntimeProof.bounded([callback.id], in: graph))
    #expect(!SwiftTestingRuntimeProof.bounded([observer.id], in: graph))
    // The wrapper first verifies callback forwarding. That proof cannot also
    // authenticate the observer's use of the same function as ordinary code.
    #expect(!SwiftTestingRuntimeProof.bounded([wrapper.id], in: graph, scope: true))
    var factory = node("factory", references: ["$s7Testing4TestV10__function"], scope: false)
    factory.swiftTestingRuntimeWitnesses = [wrapper.id: true]
    graph.functions[factory.id] = factory
    var snapshot = XcodeTestGraph(targets: [], tests: [])
    snapshot.dependencies = graph
    let audit = try SwiftTestingRuntimeAudit.inspect(snapshot)
    let callbackAudit = try #require(audit.callbacks[wrapper.id])
    #expect(!callbackAudit.supported)
    let failure = try #require(callbackAudit.evidence.first { $0.symbol == callback.id && !$0.scope })
    #expect(failure.path == [wrapper.id, observer.id, callback.id])
    #expect(failure.reasons.contains("Evidence for callback forwarding does not prove an ordinary call"))
    graph.functions[observer.id]?.compilerReferences = []
    graph.functions[observer.id]?.dependencies = []
    #expect(SwiftTestingRuntimeProof.bounded([wrapper.id], in: graph, scope: true))
}
