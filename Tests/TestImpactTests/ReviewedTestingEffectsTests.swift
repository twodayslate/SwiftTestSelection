// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import SwiftParser
import SwiftSyntax
import Testing
@testable import TestImpact

private let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures/ReviewedEffects")

private func policy() throws -> UIFeatureMappings {
    try JSONDecoder().decode(UIFeatureMappings.self, from: Data(contentsOf: fixture.appendingPathComponent("mappings.json")))
}

@Test func reviewedEffectsRequireExplicitVersionedContracts() throws {
    var mapping = try policy()
    try mapping.validate()
    let copy = try JSONDecoder().decode(UIFeatureMappings.self, from: JSONEncoder().encode(mapping))
    #expect(copy.swiftTestingDiscoveryRules == mapping.swiftTestingDiscoveryRules)
    #expect(copy.swiftTestingScopeRules == mapping.swiftTestingScopeRules)
    #expect(copy.helperOwnershipRules?.first?.swiftTestingRuntime == true)
    mapping.version = 2
    #expect(throws: ImpactError.self) { try mapping.validate() }
    mapping = copy
    mapping.swiftTestingScopeRules?[0].sourceBlob = ""
    #expect(throws: ImpactError.self) { try mapping.validate() }
    mapping = copy
    mapping.swiftTestingDiscoveryRules?.append(copy.swiftTestingDiscoveryRules![0])
    #expect(throws: ImpactError.self) { try mapping.validate() }
    mapping = copy
    mapping.swiftTestingScopeRules?[1].runnerBlob = nil
    #expect(throws: ImpactError.self) { try mapping.validate() }
    mapping = copy
    mapping.swiftTestingScopeRules?[0].consumers = ["UnitTests/Recovery/*"]
    #expect(throws: ImpactError.self) { try mapping.validate() }
}

@Test func reviewedScopeChecksTheEntireCallback() throws {
    for rule in try #require(try policy().swiftTestingScopeRules) {
        let file = fixture.appendingPathComponent(URL(fileURLWithPath: rule.source).lastPathComponent)
        let text = try String(contentsOf: file, encoding: .utf8)
        try SwiftTestingScopeSyntax.validate(rule, in: Parser.parse(source: text))
        var edits = [("try await run()", "Task.detached { try await run() }"),
                     ("defer {", "if Bool.random() {")]
        switch rule.effect {
        case .caseStorage:
            edits += [("suiteName: id", "suiteName: \"shared\""), ("directory: directory", "directory: shared"),
                      ("withValue(store)", "withValue(nil)"), ("try await run()", "try await callback(run)"),
                      ("try? FileManager.default.removeItem(at: directory)", "try? FileManager.default.removeItem(at: other)"),
                      ("makePreferences: {", "makePreferences: escaping {")]
        case .applicationSession:
            edits += [("app.terminate()", "app.activate()"), (".notRunning", ".runningForeground"),
                      ("app.launch()", "app.launch(); savePreferences()"), ("try #require", "#expect")]
        case .portrait:
            edits += [("= .portrait", "= .unknown"), ("#expect(", "registerEscapingPredicate(")]
        }
        for (old, new) in edits {
            let changed = text.replacingOccurrences(of: old, with: new)
            #expect(text != changed)
            #expect(throws: ImpactError.self) {
                try SwiftTestingScopeSyntax.validate(rule, in: Parser.parse(source: changed))
            }
        }
    }
}

@Test func caseStorageCannotCrossUnknownCallbacks() throws {
    func accepted(_ code: String) throws -> Bool {
        let function = try #require(Parser.parse(source: "func test() async throws {\n" + code + "\n}").statements.first?.item.as(FunctionDeclSyntax.self))
        return SwiftTestingScopeSyntax.storageOperations(try #require(function.body), store: "CaseStore") != nil
    }
    let binding = "let store = try #require(CaseStore.current)\n"
    let open = "store.makePreferences().set(42, forKey: \"value\")"
    #expect(try accepted(binding + open + "\n#expect(store.makePreferences().integer(forKey: \"value\") == 42)"))
    for code in ["Task.detached { \(open) }", "context.perform { \(open) }", "schedule(store.makePreferences)",
                 "UserDefaults.standard.set(42, forKey: \"value\")", "sink = store", "let other = store.directory"] {
        #expect(try !accepted(binding + code))
    }
    #expect(try !accepted("let store = CaseStore.current ?? shared\n" + open))
}

@Test func reviewedScopeProviderDoesNotRelaxOtherMembers() throws {
    for rule in try #require(try policy().swiftTestingScopeRules) {
        let source = try String(contentsOf: fixture.appendingPathComponent(
            URL(fileURLWithPath: rule.source).lastPathComponent), encoding: .utf8)
        let provider = """
            func scopeProvider(for test: Test, testCase: Test.Case?) -> Self? {
                testCase == nil ? nil : self
            }
        """
        let anchor = "struct " + rule.trait + ": TestTrait, SuiteTrait, TestScoping {"
        let withProvider = source.replacingOccurrences(of: anchor, with: anchor + "\n" + provider)
        try SwiftTestingScopeSyntax.validate(rule, in: Parser.parse(source: withProvider))
        let callbackGuard = "guard testCase != nil else { return try await run() }"
        try SwiftTestingScopeSyntax.validate(rule, in: Parser.parse(
            source: withProvider.replacingOccurrences(of: callbackGuard, with: "")))
        #expect(throws: ImpactError.self) {
            try SwiftTestingScopeSyntax.validate(rule, in: Parser.parse(
                source: source.replacingOccurrences(of: callbackGuard, with: "")))
        }
        for altered in [
            withProvider.replacingOccurrences(of: "testCase == nil ? nil : self", with: "testCase == nil ? self : nil"),
            withProvider.replacingOccurrences(of: provider, with: provider + "\n" + provider),
            withProvider.replacingOccurrences(of: provider, with: "@MainActor " + provider),
            withProvider.replacingOccurrences(of: provider, with: provider + "\nvar extra = UserDefaults.standard"),
            withProvider.replacingOccurrences(of: "try await run()", with: "Task.detached { try await run() }"),
            withProvider.replacingOccurrences(of: "var isRecursive: Bool { true }", with: "var isRecursive: Bool { false }"),
        ] {
            #expect(throws: ImpactError.self) {
                try SwiftTestingScopeSyntax.validate(rule, in: Parser.parse(source: altered))
            }
        }
    }
}

private func consumerNode(_ id: String, refs: Set<String> = [], state: Set<String> = []) -> FunctionNode {
    var node = FunctionNode(id: id, module: "Tests", name: id, dependencies: refs)
    node.compilerReferences = refs
    node.stateAccesses = state
    node.dynamicCallSignatures = []
    node.receiverIndirectErrorEffects = []
    return node
}

@Test func helperThresholdCannotHideHistoricalEffectsInConditionalCode() throws {
    func accepts(_ body: String) throws -> Bool {
        let tree = Parser.parse(source: "func settled() -> Bool {\n" + body + "\n}")
        #expect(!tree.hasError)
        let function = try #require(tree.statements.first?.item.as(FunctionDeclSyntax.self))
        return SwiftTestingHelperSyntax.unconditionalEffects(try #require(function.body))
    }
    let write = "UserDefaults.standard.set(true, forKey: \"settled\")"
    for threshold in ["0.5", "0.6"] {
        let comparison = "0.55 > " + threshold
        for body in [
            "if \(comparison) { \(write) }; return true",
            "guard \(comparison) else { \(write); return false }; return true",
            "while \(comparison) { \(write); break }; return true",
            "repeat { \(write) } while \(comparison); return true",
            "for _ in 0..<1 where \(comparison) { \(write) }; return true",
            "return \(comparison) ? readAndWrite() : false",
            "return \(comparison) ? false : readAndWrite()",
            "return \(comparison) ? object.changed : false",
            "return \(comparison) && readAndWrite()",
            "return \(comparison) || readAndWrite()",
            "let result = \(comparison); return result ?? readAndWrite()",
            "let result = \(comparison); defer { \(write) }; return result",
            "let result = \(comparison); callback { \(write) }; return result",
            "let result = \(comparison); #expect(result); return result",
            "let result = \(comparison); return object?.changed == result",
            "let result = \(comparison); let value: Int? = result ? 0 : nil; value.map(save); return result",
            "let result = \(comparison); let value = result ? 0 : 0.0; return result",
            "let result = \(comparison); callWithConditionalCallback(result, save); return result",
            "switch \(comparison) { case true: \(write); default: break }; return true",
        ] { #expect(try !accepts(body), "\(body)") }
    }
    for body in [
        "element.frame.width > 0.5", "return element.frame.width > 0.5",
        "let result = element.frame.width > 0.5; fixtureValue = result ? 1 : 0; return result",
        "let result = element.frame.width > 0.5; UserDefaults.standard.set(result, forKey: \"settled\"); return result",
        "let result = element.frame.width > 0.5; UIPasteboard.general.string = result ? \"yes\" : \"no\"; return result",
    ] { #expect(try accepts(body), "\(body)") }
}

@Test func helperCannotBorrowInlinedRunnerEffectsFromTheHead() {
    for attribute in ["@inlinable", "@_transparent", "@inline(__always)", "@_alwaysEmitIntoClient"] {
        let tree = Parser.parse(source: "\(attribute) func write(_ enabled: Bool) { if enabled { save() } }")
        #expect(SwiftTestingReview.inlineEffectsBlocker(in: tree, path: "Runner.swift") != nil)
    }
    let ordinary = Parser.parse(source: "@inline(never) func write(_ enabled: Bool) { if enabled { save() } }")
    #expect(SwiftTestingReview.inlineEffectsBlocker(in: ordinary, path: "Runner.swift") == nil)
}

@Test func helperStateConflictsFollowCallersAccessorsAndAssertionClosures() throws {
    let nodes = [
        consumerNode("caller", refs: ["helper", "setter"]),
        consumerNode("helper", state: ["field:Support.counter"]),
        consumerNode("setter", state: ["global:value"]),
        consumerNode("assertion", refs: ["closure"]),
        consumerNode("closure", refs: ["getter"]),
        consumerNode("getter", state: ["global:value"]),
        consumerNode("reader", state: ["field:Support.counter"]),
        consumerNode("other", state: ["global:other"])
    ]
    var graph = DependencyGraph(functions: Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) }),
                                tests: ["global": ["assertion"], "field": ["reader"], "separate": ["other"]])
    func conflicts() throws -> [String: String] {
        try SwiftTestingReview.sharedStateConflicts(from: ["caller"], excluding: Set(graph.tests.keys),
                                                   graph: graph, index: DependencyIndex(graph))
    }
    let retained = try conflicts()
    #expect(Set(retained.keys) == ["global", "field"])
    #expect(retained["global"]?.contains("global:value") == true)
    graph.functions["other"]?.uncertainties = ["Raw pointer operation"]
    #expect(try conflicts()["separate"] != nil)
    graph.functions["other"]?.uncertainties = []
    graph.functions["other"]?.stateAccesses = nil
    #expect(try conflicts()["separate"] != nil)
    graph.functions["helper"]?.stateAccesses = nil
    #expect(throws: ImpactError.self) { try conflicts() }
}

@Test func helperPreferencesReachXCTestReadersThroughDifferentSDKMethods() throws {
    var setter = consumerNode("write")
    setter.dynamicDeclarations = ["UserDefaults.set", "UserDefaults.standard"]
    setter.dynamicCallSignatures = ["objc_method UserDefaults.set!foreign : (UserDefaults) -> (Bool, String) -> ()",
                                   "objc_method UserDefaults.standard!getter.foreign : (UserDefaults.Type) -> () -> UserDefaults"]
    var reader = consumerNode("read")
    reader.dynamicDeclarations = ["UserDefaults.bool"]
    reader.dynamicCallSignatures = ["objc_method UserDefaults.bool!foreign : (UserDefaults) -> (String) -> Bool"]
    let nodes = [setter, reader, consumerNode("caller", refs: ["write"]), consumerNode("assert", refs: ["read"]),
                 consumerNode("other", state: ["global:other"])]
    var graph = DependencyGraph(functions: Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) }),
                                tests: ["reader": ["assert"], "independent": ["other"]])
    func conflicts() throws -> [String: String] {
        try SwiftTestingReview.sharedStateConflicts(from: ["caller"], excluding: Set(graph.tests.keys),
                                                   graph: graph, index: DependencyIndex(graph))
    }
    let retained = try conflicts()
    #expect(Set(retained.keys) == ["reader"])
    #expect(retained["reader"]?.contains("UserDefaults") == true)
    graph.functions["read"]?.dynamicCallSignatures = nil
    #expect(try conflicts()["reader"] != nil)
    graph.functions["write"]?.compilerReferences = nil
    #expect(throws: ImpactError.self) { try conflicts() }
}

@Test(arguments: ["CFPreferencesCopyAppValue", "CFPreferencesCopyValue", "CFPreferencesCopyMultiple",
                  "$sSo25CFPreferencesCopyAppValueyyXlSgSo11CFStringRefa_ADtFTo"])
func helperPreferencesReachCoreFoundationReaders(symbol: String) throws {
    var setter = consumerNode("write")
    setter.dynamicDeclarations = ["UserDefaults.set"]
    setter.dynamicCallSignatures = ["objc_method UserDefaults.set!foreign : (UserDefaults) -> (Bool, String) -> ()"]
    let nodes = [setter, consumerNode("assert", refs: ["read"]), consumerNode("read", refs: [symbol]), consumerNode("other")]
    let graph = DependencyGraph(functions: Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) }),
                                tests: ["reader": ["assert"], "independent": ["other"]])
    let conflicts = try SwiftTestingReview.sharedStateConflicts(from: ["write"], excluding: Set(graph.tests.keys),
                                                               graph: graph, index: DependencyIndex(graph))
    #expect(Set(conflicts.keys) == ["reader"])
    #expect(conflicts["reader"]?.contains("UserDefaults") == true)
}

@Test func caseStorageRequiresTheCompiledTaskLocalInitializer() throws {
    let sil = try String(contentsOf: fixture.appendingPathComponent("TaskLocalInitialization.sil"), encoding: .utf8)
    func parsed(_ text: String) -> DependencyGraph {
        var graph = DependencyGraph(functions: SILParser.parse(text, module: "UnitTests", sourceRoot: fixture).functions)
        SwiftTestingTaskLocalProof.bind(graph: &graph, compiler: nil)
        return graph
    }
    let graph = parsed(sil)
    let address = try #require(graph.functions.values.first { $0.swiftTestingTaskLocal?.role == "optionalStorage" })
    let initializer = try #require(address.swiftTestingTaskLocal?.links["initialize"])
    func verifies(_ graph: DependencyGraph) -> Bool {
        guard let address = graph.functions[address.id] else { return false }
        return SwiftTestingTaskLocalProof.optionalStorage(address, store: "CaseStore", in: graph)
    }
    #expect(verifies(graph))
    var snapshot = XcodeTestGraph(targets: [], tests: [])
    snapshot.dependencies = graph
    for data in try [GraphArchive.encode(snapshot), JSONEncoder().encode(snapshot)] {
        #expect(verifies(try #require(GraphArchive.decode(data).dependencies)))
    }
    for mutation in ["builtin \"once\"", "#Optional.none!enumelt", "[let]", "depends_on %3",
                     SwiftTestingTaskLocalProof.constructor] {
        #expect(sil.contains(mutation))
        #expect(!verifies(parsed(sil.replacingOccurrences(of: mutation, with: "projectOverload"))), "\(mutation)")
    }
    for id in [address.id, initializer] {
        for mutation in ["missing", "version", "type", "state", "refs", "legacy", "dispatch", "uncertainty"] {
            var changed = graph
            switch mutation {
            case "missing": changed.functions[id]?.swiftTestingTaskLocal = nil
            case "version": changed.functions[id]?.swiftTestingTaskLocal?.version = 0
            case "type": changed.functions[id]?.swiftTestingTaskLocal?.valueType = "OtherStore"
            case "state": changed.functions[id]?.stateAccesses?.insert("global:other")
            case "refs": changed.functions[id]?.dependencies.insert("projectOverload")
            case "legacy": changed.functions[id]?.compilerReferences = nil
            case "dispatch": changed.functions[id]?.dynamicCallSignatures = ["projectOverload"]
            default: changed.functions[id]?.uncertainties.insert("Unknown initializer effect")
            }
            #expect(!verifies(changed), "\(id) \(mutation)")
        }
    }
    var changed = graph
    changed.functions[address.id]?.swiftTestingTaskLocal?.typesAuthenticated = false
    #expect(!verifies(changed))
    changed = graph
    changed.functions[SwiftTestingTaskLocalProof.constructor] = consumerNode(SwiftTestingTaskLocalProof.constructor)
    changed.functions[SwiftTestingTaskLocalProof.constructor]?.regions = [.init(path: "Project.swift", startLine: 1, endLine: 3)]
    #expect(!verifies(changed))
}

@Test func helperSourceInputAuditFollowsEntriesWithoutSharedStorage() throws {
    let path = "Runner.swift"
    let source = SwiftSourceSnapshot.parse("""
    import Foundation
    func readSource() { _ = try? String(contentsOfFile: #filePath, encoding: .utf8) }
    func independent() {}
    """, path: path, module: "Tests")
    var inputs = XCTestSourceFileAccess.RunnerInputs(changedPaths: [path], repositoryModules: ["Tests"])
    try #require(inputs.record(base: source, head: source, path: path) == nil)
    var reader = consumerNode("reader")
    reader.regions = [.init(path: path, startLine: 2, endLine: 2)]
    let discovery = SwiftTestingDiscoveryRoots.processRoot("Tests")
    let nodes = [reader, consumerNode("entry", refs: ["assertion"]), consumerNode("assertion", refs: ["reader"]),
                 consumerNode("independent"), consumerNode(discovery, refs: ["reader"])]
    var graph = DependencyGraph(functions: Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) }),
                                tests: ["swift": ["entry", discovery], "xctest": ["entry"],
                                        "separate": ["independent", discovery]])
    graph.swiftTestingEntryRoots = ["swift": ["entry"], "separate": ["independent"]]
    func blocker(_ test: String) -> String? {
        XCTestSelectorDispatch.compilerBlocker(for: test, graph: graph, fileInputs: inputs,
                                               perEntry: true)
    }
    #expect(blocker("swift")?.contains("source files") == true)
    #expect(blocker("xctest")?.contains("source files") == true)
    #expect(blocker("separate") == nil)
    graph.functions["assertion"]?.dependencies = []
    graph.functions["assertion"]?.compilerReferences = []
    #expect(blocker("swift") == nil)
    #expect(blocker("xctest") == nil)
}

@Test func testingRunnerLifetimeReviewRejectsDestructorsAndUnknownExpansions() {
    let declarations = """
    import Testing
    import XCUIAutomation
    @Suite struct Cases {
        @MainActor @Test func test() { #expect(true) }
    }
    """
    func blocker(_ extra: String) -> String? {
        let source = SwiftSourceSnapshot.parse(declarations + extra, path: "Tests.swift", module: "UI")
        return XCTestSourceFileAccess.RunnerInputs.valueLifetimeBlocker(in: source, path: "UI:Tests.swift",
                                                                        reviewedTestingImports: true)
    }
    #expect(blocker("") == nil)
    #expect(blocker("\nfinal class Erased { deinit {} }")?.contains("project deinitializer") == true)
    for extra in ["\n@GenerateMembers struct Other {}", "\nfunc hidden() { #unknown() }", "\nimport CustomSupport",
                  "\n@attached(peer, names: arbitrary) macro Test() = #externalMacro(module: \"Other\", type: \"Test\")",
                  "\nvar cache: NSCache<AnyObject, AnyObject>?", "\nvar owner: UIView?", "\nvar handle: FileHandle?"] {
        #expect(blocker(extra) != nil, "\(extra)")
    }
    var legacy = SwiftSourceSnapshot.parse(declarations, path: "Tests.swift", module: "UI")
    legacy.helperDeclarationIssues = nil
    #expect(XCTestSourceFileAccess.RunnerInputs.valueLifetimeBlocker(in: legacy, path: "UI:Tests.swift",
                                                                   reviewedTestingImports: true) != nil)
    legacy = .parse(declarations, path: "Tests.swift", module: "UI")
    for index in legacy.units.indices { legacy.units[index].receiverUnsupportedImports = nil }
    #expect(!XCTestSourceFileAccess.RunnerInputs.supportsTestingImports(in: legacy))
}

@Test func perEntryRuntimeAuditRequiresEveryComparisonWitness() throws {
    let path = "Tests.swift", key = "UI:" + path
    let equal = "$s6XCTest14XCTAssertEqual___4file4lineyxyKXK_xyKXKSSyXKs12StaticStringVSutSQRzlF"
    let source = SwiftSourceSnapshot.parse("import Testing\nimport XCTest\n@Test func test() {}", path: path, module: "UI")
    let revisions = [[key: source], [key: source]]
    var inputs = XCTestSourceFileAccess.RunnerInputs(changedPaths: [path], repositoryModules: ["UI"],
        formattingExtensions: XCTestSourceFileAccess.RunnerInputs.formattingExtensionTypes(in: revisions, runnerKeys: [key],
                                                                                          reviewedWitnessImports: true),
        sourceRevisions: revisions, reviewedWitnessImports: true, runtimeModules: ["UI"])
    try #require(inputs.record(base: source, head: source, path: path, module: "UI") == nil)
    var entry = consumerNode("entry", refs: [equal])
    entry.module = "UI"
    entry.regions = [.init(path: path, startLine: 3, endLine: 3)]
    entry.fileOperandCallees = []
    var graph = DependencyGraph(functions: [entry.id: entry], tests: ["test": [entry.id]])
    graph.swiftTestingEntryRoots = ["test": [entry.id]]
    graph.compilerImplicitImports = ["UI": []]
    func blocker(_ calls: Set<String>?) -> String? {
        graph.functions[entry.id]?.receiverGenericCalls = calls
        return XCTestSelectorDispatch.compilerBlocker(for: "test", graph: graph, fileInputs: inputs, perEntry: true)
    }
    #expect(blocker([equal + "\tInt"]) == nil)
    for type in ["SourceEquality", "Array<SourceEquality>", "Any"] {
        #expect(blocker([equal + "\tInt", equal + "\t" + type])?.contains("unverified protocol witness") == true)
    }
    #expect(blocker(nil)?.contains("unverified protocol witness") == true)
    #expect(blocker([])?.contains("unverified protocol witness") == true)
    graph.functions[entry.id]?.compilerReferences = []
    graph.functions[entry.id]?.dependencies = []
    graph.functions[entry.id]?.dynamicDeclarations = ["NSObject.value"]
    #expect(blocker([])?.contains("key-value coding") == true)
}

@Test func helperPasteboardWritesReachReadersInsideAssertions() throws {
    var setter = consumerNode("setter")
    setter.dynamicDeclarations = ["UIPasteboard.general", "UIPasteboard.string"]
    setter.dynamicCallSignatures = [
        "objc_method UIPasteboard.general!getter.foreign : (UIPasteboard.Type) -> () -> UIPasteboard",
        "objc_method UIPasteboard.string!setter.foreign : (UIPasteboard) -> (String?) -> ()",
    ]
    var reader = consumerNode("reader")
    reader.dynamicDeclarations = ["UIPasteboard.items"]
    reader.dynamicCallSignatures = ["objc_method UIPasteboard.items!getter.foreign : (UIPasteboard) -> () -> [[String : Any]]"]
    let nodes = [setter, reader, consumerNode("caller", refs: ["setter"]), consumerNode("assert", refs: ["reader"]),
                 consumerNode("independent")]
    let graph = DependencyGraph(functions: Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) }),
                                tests: ["observer": ["assert"], "other": ["independent"]])
    let conflicts = try SwiftTestingReview.sharedStateConflicts(from: ["caller"], excluding: Set(graph.tests.keys),
                                                               graph: graph, index: DependencyIndex(graph))
    #expect(Set(conflicts.keys) == ["observer"])
    #expect(conflicts["observer"]?.contains("UIPasteboard") == true)
}

@Test func helperCannotIgnoreUnmodeledEffectsWhenSwiftStorageIsEmpty() throws {
    let caller = consumerNode("caller", refs: ["helper"])
    let helper = consumerNode("helper")
    var graph = DependencyGraph(functions: ["caller": caller, "helper": helper, "other": consumerNode("other")],
                                tests: ["other": ["other"]])
    func verify() throws {
        _ = try SwiftTestingReview.sharedStateConflicts(from: ["caller"], excluding: ["other"],
                                                       graph: graph, index: DependencyIndex(graph))
    }
    try verify()
    graph.functions["helper"] = consumerNode("helper", refs: ["setenv"])
    #expect(throws: ImpactError.self) { try verify() }
    graph.functions["helper"] = helper
    graph.functions["helper"]?.dynamicDeclarations = ["FileManager.createFile"]
    graph.functions["helper"]?.dynamicCallSignatures = [
        "objc_method FileManager.createFile!foreign : (FileManager) -> (String, Data?, [FileAttributeKey : Any]?) -> Bool"
    ]
    #expect(throws: ImpactError.self) { try verify() }
    graph.functions["helper"] = helper
    graph.functions["caller"]?.uncertainties = ["Indirect function invocation"]
    #expect(throws: ImpactError.self) { try verify() }
}

@Test func reviewedScopeRequiresItsOwnDefaultProvider() throws {
    let sdk = SwiftTestingRuntimeProof.suiteScopeProvider
    func provider(_ trait: String, implementation: String) -> FunctionNode {
        var node = consumerNode(trait, refs: [implementation])
        node.name = "protocol witness for Trait.scopeProvider(for:testCase:) in conformance " + trait
        node.swiftTestingRuntimeBody = .init(trivialResult: false)
        node.mayDestroyValue = false
        return node
    }
    let witnesses = ["Store": false, "Other": false]
    var graph = DependencyGraph(functions: ["Store": provider("Store", implementation: sdk),
                                            "Other": provider("Other", implementation: sdk)])
    func verify() throws {
        try SwiftTestingScopeBindings(graph: graph).provider(for: "Store", in: "Tests", witnesses: witnesses)
    }
    try verify()
    var custom = consumerNode("returnsNil")
    custom.swiftTestingRuntimeBody = .init(trivialResult: false)
    custom.mayDestroyValue = false
    graph.functions[custom.id] = custom
    graph.functions["Store"] = provider("Store", implementation: custom.id)
    #expect(SwiftTestingRuntimeProof.bounded(["Store"], in: graph))
    #expect(throws: ImpactError.self) { try verify() }
    graph.functions["Store"] = nil
    #expect(throws: ImpactError.self) { try verify() }
    graph.functions["Store"] = provider("Store", implementation: sdk)
    graph.functions[sdk] = consumerNode(sdk)
    graph.functions[sdk]?.regions = [.init(path: "Override.swift", startLine: 1, endLine: 1)]
    #expect(throws: ImpactError.self) { try verify() }
}

@Test func retainedUIOwnersMustFinishBeforeCleanupAndReuse() throws {
    let entry = consumerNode("owner", refs: ["ownerClosure"])
    var closure = consumerNode("ownerClosure")
    closure.name = "closure #1 in owner"
    closure.dynamicDeclarations = ["XCUIElement.exists"]
    closure.dynamicCallSignatures = ["objc_method XCUIElement.exists!getter.foreign : (XCUIElement) -> () -> Bool"]
    closure.uncertainties = ["Dynamic dispatch: objc_method XCUIElement.exists!getter.foreign"]
    var graph = DependencyGraph(functions: [closure.id: closure])
    try SwiftTestingScopeBindings(graph: graph).observer(entry)
    let late = consumerNode("owner", refs: ["ownerClosure", "scheduleRotation"])
    #expect(throws: ImpactError.self) { try SwiftTestingScopeBindings(graph: graph).observer(late) }
    graph.functions[closure.id]?.compilerReferences = ["scheduleRotation"]
    graph.functions[closure.id]?.dependencies = ["scheduleRotation"]
    #expect(throws: ImpactError.self) { try SwiftTestingScopeBindings(graph: graph).observer(entry) }
    graph.functions[closure.id] = closure
    graph.functions[closure.id]?.dynamicCallSignatures = [
        "objc_method XCUIDevice.orientation!setter.foreign : (XCUIDevice) -> (UIDeviceOrientation) -> ()"
    ]
    #expect(throws: ImpactError.self) { try SwiftTestingScopeBindings(graph: graph).observer(entry) }
}

@Test func storageIdentityRequiresFoundationConstructionAndAccessors() {
    let uuid = "$s10Foundation4UUIDVACycfC"
    let string = "$s10Foundation4UUIDV10uuidStringSSvg"
    let path = "$s10Foundation3URLV22appendingPathComponent_11isDirectoryACSS_SbtF"
    let refs: Set<String> = [uuid, string, path]
    let proof = SwiftTestingScopeBindings(graph: DependencyGraph())
    #expect(proof.hasCaseIdentity(consumerNode("scope", refs: refs)))
    for id in refs {
        let changed = refs.subtracting([id]).union(["projectOverride"])
        #expect(!proof.hasCaseIdentity(consumerNode("scope", refs: changed)))
    }
    var shadow = consumerNode(string)
    shadow.regions = [.init(path: "TestSupport.swift", startLine: 1, endLine: 3)]
    let project = SwiftTestingScopeBindings(graph: DependencyGraph(functions: [string: shadow]))
    #expect(!project.hasCaseIdentity(consumerNode("scope", refs: refs)))
}

@Test func portraitCleanupRequiresTheImportedOrientationWitness() throws {
    let sdk = "$ss2eeoiySbx_xtSYRzSQ8RawValueRpzlF"
    var witness = consumerNode("$sSo19UIDeviceOrientationVSQSCSQ2eeoiySbx_xtFZTW", refs: [sdk])
    witness.receiverGenericCalls = [sdk + "\tUIDeviceOrientation"]
    var comparison = consumerNode("cleanupComparison")
    comparison.name = "closure #2 in cleanup"
    comparison.dependencies = [witness.id]
    comparison.dynamicDeclarations = ["Equatable.\"==\"@witness:UIDeviceOrientation"]
    comparison.resolvedDynamicDeclarations = comparison.dynamicDeclarations
    comparison.dynamicCallSignatures = [
        "witness_method Equatable.\"==\" : <Self where Self : Equatable, Self : ~Copyable, Self : ~Escapable> (Self.Type) -> (borrowing Self, borrowing Self) -> Bool"
    ]
    comparison.receiverIndirectErrorEffects = ["%9 = apply %4(%8) : $@noescape @callee_guaranteed () -> @out UIDeviceOrientation"]
    comparison.uncertainties = ["Dynamic dispatch: witness_method Equatable.\"==\"", "Indirect function invocation"]
    var body = consumerNode("cleanup", refs: [comparison.id])
    body.dynamicDeclarations = ["XCUIDevice.shared", "XCUIDevice.orientation"]
    body.dynamicCallSignatures = [
        "objc_method XCUIDevice.shared!getter.foreign : (XCUIDevice.Type) -> () -> XCUIDevice",
        "objc_method XCUIDevice.orientation!setter.foreign : (XCUIDevice) -> (UIDeviceOrientation) -> ()",
        "objc_method XCUIDevice.orientation!getter.foreign : (XCUIDevice) -> () -> UIDeviceOrientation",
    ]
    body.uncertainties = ["Dynamic dispatch: objc_method XCUIDevice.shared!getter.foreign",
                          "Dynamic dispatch: objc_method XCUIDevice.orientation!setter.foreign",
                          "Dynamic dispatch: objc_method XCUIDevice.orientation!getter.foreign"]
    let graph = DependencyGraph(functions: [comparison.id: comparison, witness.id: witness])
    try SwiftTestingScopeBindings(graph: graph).portrait(body)
    for mode in ["unknownWitness", "missingDispatch", "extraEffect", "operator"] {
        var changed = graph
        switch mode {
        case "unknownWitness": changed.functions[witness.id]?.receiverGenericCalls = nil
        case "missingDispatch": changed.functions[comparison.id]?.dynamicCallSignatures = nil
        case "extraEffect": changed.functions[witness.id]?.dependencies.insert("lateTask")
        default:
            var overload = consumerNode(comparison.id, refs: ["projectEquality"])
            overload.name = comparison.name
            overload.receiverIndirectErrorEffects = comparison.receiverIndirectErrorEffects
            overload.uncertainties = ["Indirect function invocation"]
            changed.functions[comparison.id] = overload
        }
        #expect(throws: ImpactError.self) { try SwiftTestingScopeBindings(graph: changed).portrait(body) }
    }
}

@Test func independentUIAssertionChecksCompiledOperatorsInsideClosures() throws {
    let entry = consumerNode("independent", refs: ["independentClosure"])
    var closure = consumerNode("independentClosure")
    closure.name = "implicit closure #1 in independent"
    var graph = DependencyGraph(functions: [entry.id: entry, closure.id: closure])
    func verify() throws {
        try SwiftTestingConsumerProof.verify(entry, test: "UI/Journeys/independent()", graph: graph)
    }
    try verify()
    graph.functions[closure.id]?.compilerReferences = nil
    #expect(throws: ImpactError.self) { try verify() }
    closure.dependencies = ["projectPlus"]
    closure.compilerReferences = closure.dependencies
    graph.functions[closure.id] = closure
    graph.functions["projectPlus"] = consumerNode("projectPlus")
    #expect(throws: ImpactError.self) { try verify() }
}

@Test func storageConsumerRequiresTheExactSDKOverloadAndFactory() throws {
    var entry = consumerNode("first", refs: ["current"])
    entry.dynamicDeclarations = ["UserDefaults.set"]
    entry.dynamicCallSignatures = ["objc_method UserDefaults.set!foreign : (UserDefaults) -> (Int, String) -> ()"]
    entry.uncertainties = ["Dynamic dispatch: objc_method UserDefaults.set!foreign", "Indirect function invocation"]
    entry.receiverIndirectErrorEffects = ["%2 = apply %1() : $@Sendable @callee_guaranteed () -> @owned UserDefaults"]
    func verify(_ node: FunctionNode) throws {
        try SwiftTestingConsumerProof.verify(node, test: "Unit/Recovery/first()", graph: DependencyGraph(),
                                             getter: "current", operations: [.set])
    }
    try verify(entry)
    for mode in ["missing", "wrongType", "overload", "factory", "wrongKey"] {
        var changed = entry
        switch mode {
        case "missing": changed.dynamicCallSignatures = nil
        case "wrongType": changed.dynamicCallSignatures = ["objc_method UserDefaults.set!foreign : (UserDefaults) -> (Double, String) -> ()"]
        case "overload": changed.dependencies.insert("projectSet")
        case "factory": changed.receiverIndirectErrorEffects = []
        default: changed.dependencies.remove("current")
        }
        changed.compilerReferences = changed.dependencies
        #expect(throws: ImpactError.self) { try verify(changed) }
    }
}

@Test func discoveryAuditRequiresEveryEagerDependencyAndLinkedRecord() throws {
    var fixture = XcodeTestGraph(targets: [.init(name: "Unit", productType: "com.apple.product-type.bundle.unit-test",
                                                sourceFiles: ["Unit.swift"])], tests: ["Unit/Suite/test()"])
    fixture.modules = ["Unit": "Unit"]
    fixture.runtimeInventory = .init(imports: ["Unit": [], "App": []], hosts: ["Unit": ["Unit"]])
    let root = SwiftTestingDiscoveryRoots.processRoot("Unit")
    let sdk = "$s7Testing4TestV6__type_"
    func node(_ id: String, _ refs: Set<String>) -> FunctionNode {
        var node = FunctionNode(id: id, module: "Unit", name: id, dependencies: refs)
        node.compilerReferences = refs
        node.hasModeledDiscoveryInstructions = true
        node.mayDestroyValue = false
        node.stateAccesses = []
        return node
    }
    var factory = node("factory", ["init", sdk, "deferred"])
    factory.swiftTestingDiscoveryReferences = ["init", sdk]
    var graph = DependencyGraph(functions: [root: node(root, ["init", sdk]), "factory": factory,
                                             "init": node("init", ["seed"]), "seed": node("seed", [])])
    graph.swiftTestingProcessInventoryVersion = LinkedTestingRecords.inventoryVersion
    graph.swiftTestingRegisteredFactories = ["Unit": ["factory"]]
    graph.swiftTestingFactoriesByTarget = ["Unit": ["factory"]]
    func audit(_ graph: DependencyGraph) -> SwiftTestingProcessAudit {
        SwiftTestingProcessAudit(target: "Unit", current: fixture, graph: graph)
    }
    #expect(audit(graph).eagerDependencies == ["init", "seed"])
    for mode in ["absent", "state", "reader", "provider", "opaque", "stale", "unlinked", "unknown", "hosted"] {
        var copy = graph
        switch mode {
        case "absent": copy.functions["seed"] = nil
        case "state": copy.functions["seed"]?.stateAccesses = ["state"]
        case "reader": copy.functions["seed"] = node("seed", ["readSource"])
        case "provider": copy.functions["factory"]?.swiftTestingDiscoveryReferences?.insert("deferred")
        case "opaque": copy.functions["init"]?.uncertainties = ["Indirect function invocation"]
        case "stale": copy.swiftTestingProcessInventoryVersion = 0
        case "unlinked": copy.swiftTestingFactoriesByTarget = [:]
        case "unknown": copy.swiftTestingRegisteredFactories?["Unit"]?.insert("other")
        default: fixture.runtimeInventory?.hosts["Unit"] = ["Unit", "App"]
        }
        #expect(audit(copy).failure != nil, "\(mode)")
    }
}

@Test func runtimeHelperReferencesMustBeImmediate() throws {
    func caller(_ code: String) throws -> String? {
        let syntax = Parser.parse(source: "struct Holder { func body() { \(code) } }")
        let token = try #require(syntax.tokens(viewMode: .sourceAccurate).first { $0.text == "settled" })
        return SwiftTestingReview.immediateCaller(token)?.name.text
    }
    #expect(try caller("if self.settled(button) { return }") == "body")
    #expect(try caller("#expect(settled(button))") == "body")
    for code in ["let ref = settled", "later(settled(button))", "defer { settled(button) }",
                 "let ref = self.settled(_:)", "queue { settled(button) }", "self.settled?(button)",
                 "func nested() { settled(button) }", "#unknown(settled(button))"] {
        #expect(try caller(code) == nil)
    }
}

@Test func reviewedResetMustFinishBeforeReadingAndCannotScheduleLaterWork() throws {
    let portrait = try #require(try policy().swiftTestingScopeRules?.first { $0.effect == .portrait })
    let set = "XCUIDevice.shared.orientation = .portrait\n"
    let check = "try #require(XCUIDevice.shared.orientation == .portrait)\n"
    let read = "#expect(XCUIDevice.shared.orientation == .portrait)\n"
    func verified(_ code: String) throws -> Bool {
        let syntax = Parser.parse(source: "func test() throws { \(code) }")
        let function = try #require(syntax.statements.first?.item.as(FunctionDeclSyntax.self))
        return SwiftTestingScopeSyntax.resetObservations(try #require(function.body), for: portrait) != nil
    }
    #expect(try verified(set + check + read))
    for partial in [set, check, read + set + check, set + check + "Task.detached { changeOrientation() }"] {
        #expect(try !verified(partial))
    }
}

@Test func changedUIReaderMustPreserveObservations() {
    func message(_ old: String, _ new: String) -> Bool {
        SwiftTestingScopeSyntax.messageOnly(before: Parser.parse(source: old), after: Parser.parse(source: new))
    }
    let before = #"#expect(app.exists, "before")"#
    #expect(message(before, #"#expect(app.exists, "after")"#))
    #expect(!message(before, #"#expect(other.exists, "after")"#))
    #expect(!message(before, #"#expect(app.exists, "after"); app.launch()"#))
    #expect(!message(#"launch(app, "before")"#, #"launch(app, "after")"#))
    #expect(!message(#"#expect(app.label == "before")"#, #"#expect(app.label == "after")"#))
}

@Test func runtimeHelperRejectsImplicitAndDynamicMembers() throws {
    func direct(_ context: String) throws -> Bool {
        let source = Parser.parse(source: context + " { func settled() {} }")
        let token = try #require(source.tokens(viewMode: .sourceAccurate).first { $0.text == "settled" })
        return SwiftTestingReview.directMember(try #require(token.parent?.as(FunctionDeclSyntax.self)))
    }
    #expect(try direct("@MainActor class Support"))
    #expect(try direct("extension Support"))
    #expect(try !direct("@objcMembers class Support"))
    #expect(try !direct("protocol Support"))
    #expect(try !direct("@GenerateMembers extension Support"))
}
