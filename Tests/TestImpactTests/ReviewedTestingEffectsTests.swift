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
        return SwiftTestingScopeSyntax.storageUser(try #require(function.body), store: "CaseStore")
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
        return SwiftTestingScopeSyntax.reset(try #require(function.body), for: portrait)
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
