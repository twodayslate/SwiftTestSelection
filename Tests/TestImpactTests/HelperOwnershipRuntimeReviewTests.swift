// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

@Test func constantDefaultsDoNotInheritEnclosingFileObservations() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let text = #"""
    import XCTest
    func readSource() -> Double {
        Double((try? String(contentsOfFile: #filePath, encoding: .utf8).count) ?? 0)
    }
    func waitForValue(timeout: Double = 5) {
        _ = try? String(contentsOfFile: #filePath, encoding: .utf8)
    }
    func other(timeout: Double = readSource()) {
        _ = try? String(contentsOfFile: #filePath, encoding: .utf8)
    }
    final class Cases: XCTestCase {
        func testWait() { waitForValue(); other() }
    }
    """#
    let current = try boundaryGraph(["Cases.swift": text], tests: ["UI/Cases/testWait()"], root: root)
    let graph = try #require(current.dependencies)
    let source = try #require(current.sources["UI:Cases.swift"])
    var inputs = XCTestSourceFileAccess.RunnerInputs(changedPaths: ["Cases.swift"], repositoryModules: ["UI"])
    try #require(inputs.record(base: source, head: source, path: "Cases.swift", graph: graph, module: "UI") == nil)
    let constant = try #require(graph.functions.values.first { $0.name == "default argument 0 of waitForValue(timeout:)" })
    let reader = try #require(graph.functions.values.first { $0.name == "default argument 0 of other(timeout:)" })
    #expect(!inputs.observesSource(constant))
    #expect(inputs.observesSource(reader))
    #expect(inputs.observesSource(try #require(graph.functions.values.first { $0.name == "waitForValue(timeout:)" })))
    for scenario in ["legacy", "cleanup", "state", "dynamic", "opaque", "throwing", "indirect error", "reference", "dependency"] {
        var incomplete = constant
        switch scenario {
        case "legacy": incomplete.hasModeledDiscoveryInstructions = nil
        case "cleanup": incomplete.mayDestroyValue = true
        case "state": incomplete.stateAccesses = nil
        case "dynamic": incomplete.dynamicDeclarations = ["Reader.read"]
        case "opaque": incomplete.uncertainties = ["opaque instruction"]
        case "throwing": incomplete.receiverErrorEffects = nil
        case "indirect error": incomplete.receiverIndirectErrorEffects = nil
        case "reference": incomplete.compilerReferences = ["reader"]
        default: incomplete.dependencies = ["reader"]
        }
        #expect(inputs.observesSource(incomplete), "\(scenario)")
    }
}

@Test func reviewedDependencyBindingsRequireClosedOperandsAndRunnerOrigins() throws {
    let interpolation = "$ss26DefaultStringInterpolationV06appendC0yyxlF"
    let array = "$ss15ContiguousArrayVyAByxGqd__c7ElementQyd__RszSTRd__lufC"
    func blocked(_ scenario: String) throws -> Bool {
        let shadow = scenario == "geometry alias" ? "typealias CGSize = ProjectValue" :
            scenario == "storage alias" ? "typealias _ArrayBuffer<T> = ProjectStorage<T>" : ""
        let source = SwiftSourceSnapshot.parse("import XCTest\nfunc run() {}\n" + shadow, path: "UI.swift", module: "UI")
        var inputs = XCTestSourceFileAccess.RunnerInputs(changedPaths: [], repositoryModules: ["UI"],
            formattingExtensions: scenario == "formatting conformance" ? ["CGSize"] : [],
            sourceRevisions: [["UI:UI.swift": source], ["UI:UI.swift": source]],
            reviewedWitnessImports: scenario != "unreviewed", runtimeModules: ["UI", "Pinned"])
        try #require(inputs.record(base: source, head: source, path: "UI.swift", module: "UI") == nil)
        var node = FunctionNode(id: "package-body", module: "Pinned", name: "compare()")
        node.captureModules = ["Pinned"]
        node.compilerReferences = [interpolation, array]
        node.receiverGenericCalls = [interpolation + "\tCGSize", array + "\tUInt8, _ArrayBuffer<UInt8>"]
        switch scenario {
        case "other process": node.captureModules = ["App"]
        case "mixed processes": node.captureModules = ["Pinned", "App"]
        case "missing origins": node.captureModules = nil
        case "unlocated repository": node.module = "UI"; node.captureModules = ["UI"]
        case "missing calls": node.receiverGenericCalls = nil
        case "custom operand": node.receiverGenericCalls?.insert(interpolation + "\tProjectValue")
        case "custom storage": node.receiverGenericCalls?.insert(array + "\tUInt8, ProjectStorage<UInt8>")
        case "custom element": node.receiverGenericCalls?.insert(array + "\tProjectValue, _ArrayBuffer<ProjectValue>")
        case "reference storage": node.receiverGenericCalls?.insert(array + "\tString, _ArrayBuffer<String>")
        case "inconsistent element": node.receiverGenericCalls?.insert(array + "\tString, _ArrayBuffer<UInt8>")
        default: break
        }
        node.compilerReferences?.insert("explicit-callback")
        node.dependencies = (node.compilerReferences ?? []).union(["other-process-witness"])
        var callback = FunctionNode(id: "explicit-callback", module: "App", name: "callback()")
        callback.captureModules = ["App"]
        var other = FunctionNode(id: "other-process-witness", module: "App", name: "witness()")
        other.captureModules = ["App"]
        let graph = DependencyGraph(functions: [callback.id: callback, other.id: other])
        if scenario == "reviewed" {
            let dependencies = inputs.runtimeDependencies(of: node, in: graph)
            #expect(dependencies.contains(callback.id))
            #expect(!dependencies.contains(other.id))
            #expect(!dependencies.contains(array))
        }
        return inputs.hasUnverifiedRuntimeWitness(node, in: graph)
    }
    #expect(try !blocked("reviewed"))
    for scenario in ["unreviewed", "other process", "mixed processes", "missing origins", "unlocated repository", "missing calls",
                     "custom operand", "custom storage", "custom element", "reference storage", "inconsistent element", "formatting conformance", "geometry alias", "storage alias"] {
        #expect(try blocked(scenario), "\(scenario)")
    }
    #expect(SDKReceiverContracts.runtimeWitnessTypeNames("UInt8, _ArrayBuffer<UInt8>", for: array, formattingExtensions: []) == nil)
}

@Test func closedComparisonPruningPreservesInputCallbacksAndUnknownTypes() throws {
    let equal = "$s6XCTest14XCTAssertEqual___4file4lineyxyKXK_xyKXKSSyXKs12StaticStringVSutSQRzlF"
    func dependencies(_ arguments: String = "Int", alias: String = "", reviewed: Bool = true,
                      direct: Bool = true) throws -> Set<String> {
        let file = SwiftSourceSnapshot.parse("import XCTest\nfunc run() {}\n" + alias, path: "UI.swift", module: "UI")
        var inputs = XCTestSourceFileAccess.RunnerInputs(changedPaths: [], repositoryModules: ["UI"], formattingExtensions: [],
            sourceRevisions: [["UI:UI.swift": file], ["UI:UI.swift": file]], reviewedWitnessImports: reviewed, runtimeModules: ["UI"])
        try #require(inputs.record(base: file, head: file, path: "UI.swift", module: "UI") == nil)
        var node = FunctionNode(id: "root", module: "UI", name: "run()", regions: [.init(path: "UI.swift", startLine: 2, endLine: 2)],
            dependencies: [equal, "operand", "message"])
        node.compilerReferences = node.dependencies; node.receiverGenericCalls = [equal + "\t" + arguments]
        if !direct { node.compilerReferences?.remove(equal); node.receiverGenericCalls = [] }
        var graph = DependencyGraph(); graph.compilerImplicitImports = ["UI": []]
        return inputs.runtimeDependencies(of: node, in: graph)
    }
    #expect(try dependencies() == ["operand", "message"])
    let all: Set<String> = [equal, "operand", "message"]
    #expect(try dependencies(reviewed: false) == all)
    #expect(try dependencies("Any") == all)
    #expect(try dependencies("Custom") == all)
    #expect(try dependencies(alias: "typealias Int = Custom") == all)
    // A dispatch-table candidate has no authenticated concrete application at
    // this caller, even when its SDK spelling names a comparison operation.
    #expect(try dependencies(direct: false) == all)
}

@Test func reviewedPredicateBridgeIsExactAndKeepsOtherCallbackAndFileGuards() {
    let bridge = SDKReceiverContracts.dictionaryFromObjectiveC
    var thunk = FunctionNode(id: SDKReceiverContracts.predicateBlockThunk, module: "UI", name: "predicate block")
    thunk.captureModules = ["UI", "Hosted"]; thunk.compilerReferences = [bridge]; thunk.dependencies = [bridge]
    thunk.receiverGenericCalls = [bridge + "\tString, Any"]; thunk.dynamicCallSignatures = []; thunk.fileOperandCallees = []
    let inputs = XCTestSourceFileAccess.RunnerInputs(changedPaths: [], repositoryModules: ["UI"],
        reviewedWitnessImports: true, runtimeModules: ["UI"])
    func blocker(_ node: FunctionNode, reviewed: Bool = true) -> String? {
        let graph = DependencyGraph(functions: [node.id: node], tests: ["UI/Suite/test()": [node.id]])
        return XCTestSelectorDispatch.compilerBlocker(for: "UI/Suite/test()", graph: graph, noncopyingArrayModules: ["UI"],
            fileInputs: inputs, reviewedApplicationEffects: reviewed)
    }
    #expect(blocker(thunk) == nil)
    #expect(blocker(thunk, reviewed: false) != nil)
    for scenario in ["other adapter", "other operand", "missing calls", "missing origins", "other process", "callback", "file read"] {
        var changed = thunk
        switch scenario {
        case "other adapter": changed.id = "other"
        case "other operand": changed.receiverGenericCalls?.insert(bridge + "\tString, Custom")
        case "missing calls": changed.receiverGenericCalls = nil
        case "missing origins": changed.captureModules = nil
        case "other process": changed.captureModules = ["Hosted"]
        case "callback": changed.dynamicDeclarations = ["Timer.invalidate"]
        default: changed.dynamicDeclarations = ["FileManager.contents"]
        }
        #expect(blocker(changed) != nil, "\(scenario)")
    }
}

@Test func literalPredicateVarargsRequireCompleteBodiesAndHistoricalLiterals() throws {
    let format = "$sSo11NSPredicateC10FoundationE6format_ABSSh_s7CVarArg_pdtcfC"
    func blocked(_ body: String, old: String? = nil, extra: String = "", legacy: Bool = false) throws -> Bool {
        func file(_ body: String) -> SwiftSourceSnapshot {
            var value = SwiftSourceSnapshot.parse("import XCTest\nfunc run() { \(body) }\n" + extra, path: "UI.swift", module: "UI")
            if legacy { value.ownershipPredicateAudit?.literalConstructorRegions = nil }
            return value
        }
        let before = file(old ?? body), after = file(body)
        var inputs = XCTestSourceFileAccess.RunnerInputs(changedPaths: [], repositoryModules: ["UI"],
            sourceRevisions: [["UI:UI.swift": before], ["UI:UI.swift": after]])
        try #require(inputs.record(base: before, head: after, path: "UI.swift", module: "UI") == nil)
        var node = FunctionNode(id: "root", module: "UI", name: "run()", regions: [.init(path: "UI.swift", startLine: 2, endLine: 2)])
        node.compilerReferences = [format]; node.receiverGenericCalls = []
        return inputs.hasUnverifiedRuntimeWitness(node, in: .init())
    }
    #expect(try !blocked(#"_ = NSPredicate(format: "exists == true")"#))
    #expect(try !blocked(#"_ = Foundation.NSPredicate(format: "label == %@ OR identifier == %@", "Search", "search")"#))
    let literal = #"_ = NSPredicate(format: "label == %@", "Search")"#
    for body in [#"_ = NSPredicate(format: "label == %@", custom)"#,
                 #"_ = NSPredicate(format: "label == %@", "\(custom)")"#,
                 #"let constructor = NSPredicate.init(format:_:); _ = NSPredicate(format: "label == %@", "Search")"#,
                 literal + #"; func nested() { _ = NSPredicate(format: "label == %@", custom) }"#] {
        #expect(try blocked(body), "\(body)")
        #expect(try blocked(literal, old: body), "historical: \(body)")
    }
    for use in [#"_ = OtherPredicate(format: "label == %@", custom)"#,
                #"let predicate: OtherPredicate = .init(format: "label == %@", custom)"#,
                #"let constructor = OtherPredicate.init(format:_:); _ = constructor("label == %@", custom)"#,
                #"func nested() { _ = OtherPredicate(format: "label == %@", custom) }"#] {
        let body = literal + "; " + use
        let alias = "typealias OtherPredicate = NSPredicate"
        #expect(try blocked(body, extra: alias), "aliased: \(use)")
        #expect(try blocked(literal, old: body, extra: alias), "historical alias: \(use)")
    }
    #expect(try blocked(literal, extra: "typealias NSPredicate = CustomPredicate"))
    #expect(try blocked(literal, extra: "typealias StringLiteralType = CustomLiteral"))
    #expect(try blocked(literal, legacy: true))
}

@Test func predicateStringParametersRequireReviewedStorageAndHistoricalBindings() throws {
    let format = "$sSo11NSPredicateC10FoundationE6format_ABSSh_s7CVarArg_pdtcfC"
    let body = #"_ = NSPredicate(format: "value == %@", expected)"#
    func blocked(_ scenario: String) throws -> Bool {
        func file(_ historical: Bool) -> SwiftSourceSnapshot {
            let parameter = scenario == "variadic" ? "String..." : scenario == "alias" ? "Alias" : "String"
            let old = historical && scenario == "historical custom" ? #"_ = NSPredicate(format: "value == %@", custom)"# : body
            let extra = scenario == "shadowed" ? "typealias String = ProjectValue" :
                scenario == "storage subclass" ? "class CustomString: NSString {}" : ""
            var value = SwiftSourceSnapshot.parse("import XCTest\nfunc run(_ expected: \(parameter)) { \(old) }\n" + extra, path: "UI.swift", module: "UI")
            if scenario == "legacy" { value.ownershipPredicateAudit?.stringParameterConstructorRegions = nil }
            return value
        }
        let before = file(true), after = file(false)
        var inputs = XCTestSourceFileAccess.RunnerInputs(changedPaths: [], repositoryModules: ["UI"],
            sourceRevisions: [["UI:UI.swift": before], ["UI:UI.swift": after]], reviewedWitnessImports: scenario != "unreviewed")
        try #require(inputs.record(base: before, head: after, path: "UI.swift", module: "UI") == nil)
        var node = FunctionNode(id: "root", module: "UI", name: "run(_:)", regions: [.init(path: "UI.swift", startLine: 2, endLine: 2)])
        node.compilerReferences = [format]; node.receiverGenericCalls = []
        return inputs.hasUnverifiedRuntimeWitness(node, in: .init())
    }
    #expect(try !blocked("reviewed"))
    for scenario in ["unreviewed", "historical custom", "variadic", "alias", "shadowed", "storage subclass", "legacy"] {
        #expect(try blocked(scenario), "\(scenario)")
    }
}

@Test func predicateQuerySubjectsRequireAnApplicationParameterAndLiteralKey() throws {
    func snapshot(_ receiver: String = "XCUIApplication", key: String = #""assignment-list""#) -> SwiftSourceSnapshot {
        .parse("""
        import XCTest
        func check(_ expected: String, in app: \(receiver)) {
            let element = app.collectionViews[\(key)]
            let predicate = NSPredicate(format: "value == %@", expected)
            _ = XCTNSPredicateExpectation(predicate: predicate, object: element)
        }
        """, path: "UI.swift", module: "UI")
    }
    let closed = snapshot()
    let proof = try #require(closed.ownershipPredicateAudit)
    #expect(proof.unverifiedPredicateSubjectOffsets == [])
    #expect(proof.requiredBindings.isSuperset(of: ["XCUIApplication", "XCUIElementQuery", "String", "StringLiteralType"]))
    #expect(proof.requiredSDKMembers.isSuperset(of: ["collectionViews", "subscript"]))
    for source in [snapshot("ProjectApp"), snapshot(key: "customKey"), snapshot(key: #""\(customKey)""#)] {
        #expect(source.ownershipPredicateAudit?.unverifiedPredicateSubjectOffsets?.isEmpty != true)
    }
}

@Test func dependencyWitnessReviewsBindBodiesAndKeepExplicitProducers() throws {
    let bridge = "$sSD10FoundationE19_bridgeToObjectiveCSo12NSDictionaryCyF"
    var node = FunctionNode(id: "package-body", module: "Pinned", name: "makeOptions()")
    node.captureModules = ["Pinned"]; node.compilerReferences = [bridge, "producer"]
    node.receiverGenericCalls = [bridge + "\tString, Any"]; node.dependencies = node.compilerReferences!
    let review = HelperOwnershipRuntimeWitnessReview(caller: node.id, body: HelperBindingContracts.digest(node),
        symbols: [bridge], guarantees: HelperOwnershipRuntimeWitnessReview.requiredGuarantees,
        evidence: "Reviewed the sealed options literal and every upstream producer: SDK strings and numeric values only.")
    func inputs(_ scenario: String, _ witness: HelperOwnershipRuntimeWitnessReview = review) -> XCTestSourceFileAccess.RunnerInputs {
        .init(changedPaths: [], repositoryModules: ["UI"], reviewedWitnessImports: scenario != "unreviewed", runtimeModules: ["UI", "Pinned"],
              reviewedWitnesses: [witness])
    }
    let graph = DependencyGraph(functions: [node.id: node])
    #expect(!inputs("reviewed").hasUnverifiedRuntimeWitness(node, in: graph))
    #expect(inputs("reviewed").verifiedFoundationOperands(in: node) == [bridge])
    #expect(inputs("reviewed").runtimeDependencies(of: node, in: graph) == ["producer"])
    #expect(inputs("unreviewed").hasUnverifiedRuntimeWitness(node, in: graph))
    for scenario in ["body", "caller", "guarantees", "evidence", "duplicate", "unknown symbol"] {
        var invalid = review
        switch scenario {
        case "body": invalid.body = "different"
        case "caller": invalid.caller = "another"
        case "guarantees": invalid.guarantees.removeLast()
        case "evidence": invalid.evidence = " "
        case "duplicate": invalid.symbols.append(bridge)
        default: invalid.symbols = ["unreviewed-opaque-function"]
        }
        #expect(inputs("reviewed", invalid).hasUnverifiedRuntimeWitness(node, in: graph), "\(scenario)")
    }
    for scenario in ["new producer", "missing calls", "missing references", "other process", "missing origins", "repository", "source location"] {
        var changed = node
        switch scenario {
        case "new producer": changed.compilerReferences?.insert("new-producer")
        case "missing calls": changed.receiverGenericCalls = nil
        case "missing references": changed.compilerReferences = nil
        case "other process": changed.captureModules = ["App"]
        case "missing origins": changed.captureModules = nil
        case "repository": changed.module = "UI"
        default: changed.regions = [.init(path: "UI.swift", startLine: 1, endLine: 1)]
        }
        #expect(inputs("reviewed").hasUnverifiedRuntimeWitness(changed, in: graph), "\(scenario)")
    }
    var fileProducer = FunctionNode(id: "producer", module: "UI", name: "producer()")
    fileProducer.dynamicDeclarations = ["FileManager.contents"]
    let callerGraph = DependencyGraph(functions: [node.id: node, fileProducer.id: fileProducer], tests: ["UI/Suite/test()": [node.id]])
    #expect(XCTestSelectorDispatch.compilerBlocker(for: "UI/Suite/test()", graph: callerGraph, fileInputs: inputs("reviewed")) != nil)
}

@Test func graphicsOperandReviewsKeepSchedulingAndExplicitCallbackGuards() {
    let data = "$sSo12CGContextRefa4dataSvSgvgTo"
    var node = FunctionNode(id: "image-context", module: "Pinned", name: "pixels()")
    node.captureModules = ["Pinned"]; node.compilerReferences = [data, "producer"]
    node.receiverGenericCalls = []; node.dependencies = node.compilerReferences!
    let review = HelperOwnershipRuntimeWitnessReview(caller: node.id, body: HelperBindingContracts.digest(node),
        symbols: [data], guarantees: HelperOwnershipRuntimeWitnessReview.requiredGuarantees,
        evidence: "The captured caller uses a fresh bitmap context with SDK color space and plain numeric pixel storage; no patterns or project callbacks.")
    let inputs = XCTestSourceFileAccess.RunnerInputs(changedPaths: [], repositoryModules: ["UI"],
        reviewedWitnessImports: true, runtimeModules: ["UI", "Pinned"], reviewedWitnesses: [review])
    #expect(review.isValid)
    #expect(XCTestFoundationCallbacks.mayInvokeCallback(node, verifiedCodingSites: []))
    #expect(!XCTestFoundationCallbacks.mayInvokeCallback(node, verifiedCodingSites: [],
        reviewedBridges: inputs.verifiedFoundationOperands(in: node)))
    #expect(inputs.runtimeDependencies(of: node, in: .init()) == ["producer"])
    var string = node
    string.compilerReferences = [SDKReceiverContracts.stringFromObjectiveC, "producer"]
    string.dependencies = string.compilerReferences!
    var stringReview = review
    stringReview.body = HelperBindingContracts.digest(string)
    stringReview.symbols = [SDKReceiverContracts.stringFromObjectiveC]
    let stringInputs = XCTestSourceFileAccess.RunnerInputs(changedPaths: [], repositoryModules: ["UI"],
        reviewedWitnessImports: true, runtimeModules: ["UI", "Pinned"], reviewedWitnesses: [stringReview])
    #expect(stringReview.isValid)
    #expect(XCTestFoundationCallbacks.mayInvokeCallback(string, verifiedCodingSites: []))
    #expect(!XCTestFoundationCallbacks.mayInvokeCallback(string, verifiedCodingSites: [],
        reviewedBridges: stringInputs.verifiedFoundationOperands(in: string)))
    #expect(XCTestFoundationCallbacks.mayInvokeCallback(string, verifiedCodingSites: [],
        reviewedBridges: inputs.verifiedFoundationOperands(in: string)))
    for scheduling in ["CFRunLoopRun", "CFNotificationCenterPostNotification", "unreviewedCFunction"] {
        var invalid = review; invalid.symbols = [scheduling]
        #expect(!invalid.isValid)
    }
    var callback = node; callback.dynamicDeclarations = ["Timer.invalidate"]
    #expect(XCTestFoundationCallbacks.mayInvokeCallback(callback, verifiedCodingSites: [],
        reviewedBridges: inputs.verifiedFoundationOperands(in: callback)))
    var runLoop = node; runLoop.compilerReferences?.insert("CFRunLoopRun")
    #expect(XCTestFoundationCallbacks.mayInvokeCallback(runLoop, verifiedCodingSites: [],
        reviewedBridges: inputs.verifiedFoundationOperands(in: runLoop)))
}

@Test func dependencyFileReviewsBindAllPathsAndPreserveCallbackGuards() {
    let read = "$s10Foundation4DataV10contentsOf7optionsAcA3URLVh_So20NSDataReadingOptionsVtKcfC"
    var node = FunctionNode(id: "read-reference", module: "Pinned", name: "referenceImage()")
    node.captureModules = ["Pinned"]; node.compilerReferences = [read]; node.dependencies = [read]
    node.fileOperandCallees = [read]; node.receiverGenericCalls = []
    let review = HelperOwnershipRuntimeFileReview(caller: node.id, body: HelperBindingContracts.digest(node),
        guarantees: HelperOwnershipRuntimeFileReview.requiredGuarantees,
        evidence: "All incoming paths are the pinned PNG reference path; source inputs, aliases and overrides have been independently excluded.")
    func inputs(_ value: HelperOwnershipRuntimeFileReview = review, reviewed: Bool = true) -> XCTestSourceFileAccess.RunnerInputs {
        .init(changedPaths: ["UI.swift"], repositoryModules: ["UI"], reviewedWitnessImports: reviewed,
              runtimeModules: ["UI", "Pinned"], reviewedFiles: [value])
    }
    func blocker(_ value: FunctionNode, _ fileInputs: XCTestSourceFileAccess.RunnerInputs) -> String? {
        XCTestSelectorDispatch.compilerBlocker(for: "UI/Suite/test()",
            graph: .init(functions: [value.id: value], tests: ["UI/Suite/test()": [value.id]]), fileInputs: fileInputs)
    }
    #expect(XCTestSourceFileAccess.isFileInputCandidate(node, in: .init()))
    #expect(blocker(node, inputs(reviewed: false)) != nil)
    #expect(blocker(node, inputs()) == nil)
    for scenario in ["body", "caller", "guarantees", "evidence", "duplicate guarantee"] {
        var invalid = review
        switch scenario {
        case "body": invalid.body = "changed"
        case "caller": invalid.caller = "other"
        case "guarantees": invalid.guarantees.removeLast()
        case "evidence": invalid.evidence = " "
        default: invalid.guarantees.append(invalid.guarantees[0])
        }
        #expect(blocker(node, inputs(invalid)) != nil, "\(scenario)")
    }
    for scenario in ["new input", "missing inventory", "missing references", "repository", "source location", "other process"] {
        var changed = node
        switch scenario {
        case "new input": changed.compilerReferences?.insert("another-path-producer")
        case "missing inventory": changed.fileOperandCallees = nil
        case "missing references": changed.compilerReferences = nil
        case "repository": changed.module = "UI"
        case "source location": changed.regions = [.init(path: "UI.swift", startLine: 1, endLine: 1)]
        default: changed.captureModules = ["App"]
        }
        #expect(!inputs().hasReviewedFileInputs(changed), "\(scenario)")
    }
    var callback = node; callback.dynamicDeclarations = ["Timer.invalidate"]
    var callbackReview = review; callbackReview.body = HelperBindingContracts.digest(callback)
    #expect(inputs(callbackReview).hasReviewedFileInputs(callback))
    #expect(blocker(callback, inputs(callbackReview)) != nil)
}

@Test func aliasedPredicateVarargsRetainSourceReadingEncodingWitnesses() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let path = "Cases.swift"
    let source = #"""
    import XCTest
    struct Argument: CVarArg {
        var _cVarArgEncoding: [Int] {
            _ = try? String(contentsOfFile: #filePath, encoding: .utf8)
            return [1]
        }
    }
    final class Cases: XCTestCase {
        func testLiteral() { _ = NSPredicate(format: "label == %@", "Search") }
        func testDirect() {
            _ = NSPredicate(format: "exists == true")
            _ = NSPredicate(format: "label == %d", Argument())
        }
        func testAlias() {
            _ = NSPredicate(format: "exists == true")
            _ = OtherPredicate(format: "label == %d", Argument())
        }
        func testQualifiedAlias() {
            _ = NSPredicate(format: "exists == true")
            _ = Namespace.Predicate(format: "label == %d", Argument())
        }
    }
    """#
    let aliases = "import XCTest\ntypealias OtherPredicate = NSPredicate\nenum Namespace { typealias Predicate = NSPredicate }"
    let tests = ["Literal", "Direct", "Alias", "QualifiedAlias"].map { "UI/Cases/test" + $0 + "()" }
    let captured = try boundaryGraph([path: source, "Aliases.swift": aliases], tests: tests, root: root)
    for current in [captured, try GraphArchive.decode(GraphArchive.encode(captured))] {
        let evidence = HeadOnlyRuntimeSourceEvidence(baseRevision: "base", headRevision: "head", changedPaths: [path],
            sourcePaths: [path, "Aliases.swift"], regularSourcePaths: [path, "Aliases.swift"],
            sourceBlobIDs: Dictionary(uniqueKeysWithValues: try current.sources.map { entry in
                (String(entry.key.dropFirst(3)), try #require(entry.value.sourceBlobIDs?.first))
            }), structuralFailure: nil, buildInputPaths: [], archiveBuildInputs: [])
        var retained: [String: String] = [:]
        #expect(XCTestSelectorDispatch.blocker(module: "UI", current: current, base: current.sources, evidence: evidence,
            names: ["oldHelper"], excluded: Set(tests), retainedByRuntime: &retained, reviewedRuntimeTests: Set(tests)) == nil)
        #expect(Set(retained.keys) == Set(tests.dropFirst()))
    }
}

@Test func archivedPredicateLiteralProofsRequireAuthenticatedRefresh() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let path = "Cases.swift", key = "UI:" + path
    let source = #"""
    import XCTest
    typealias OtherPredicate = NSPredicate
    func literal() { _ = NSPredicate(format: "label == %@", "Search") }
    func alias(_ custom: any CVarArg) { _ = NSPredicate(format: "exists == true"); _ = OtherPredicate(format: "label == %@", custom) }
    """#
    var old = SwiftSourceSnapshot.parse(source, path: path, module: "UI")
    old.parserVersion = 82
    // The old inventory incorrectly certified both functions. Its serialized
    // key must not be accepted as the complete constructor audit.
    old.ownershipPredicateAudit?.literalConstructorRegions = Set(old.units.filter { $0.kind == "function" }.map(\.region))
    let json = String(decoding: try JSONEncoder().encode(old), as: UTF8.self)
        .replacingOccurrences(of: "\"literalConstructorRegions\":", with: "\"literalFormatRegions\":")
    let legacy = try JSONDecoder().decode(SwiftSourceSnapshot.self, from: Data(json.utf8))
    func blocked(_ snapshot: SwiftSourceSnapshot, line: Int) throws -> Bool {
        var inputs = XCTestSourceFileAccess.RunnerInputs(changedPaths: [], repositoryModules: ["UI"])
        try #require(inputs.record(base: snapshot, head: snapshot, path: path, module: "UI") == nil)
        var node = FunctionNode(id: "root", module: "UI", name: "run()", regions: [.init(path: path, startLine: line, endLine: line)])
        node.compilerReferences = ["$sSo11NSPredicateC10FoundationE6format_ABSSh_s7CVarArg_pdtcfC"]
        node.receiverGenericCalls = []
        return inputs.hasUnverifiedRuntimeWitness(node, in: .init())
    }
    #expect(try blocked(legacy, line: 3))
    #expect(try blocked(legacy, line: 4))
    try Data(source.utf8).write(to: root.appendingPathComponent(path))
    _ = try CommandRunner.run("git", ["init", "-q"], at: root)
    _ = try CommandRunner.run("git", ["add", path], at: root)
    _ = try CommandRunner.run("git", ["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid", "commit", "-qm", "source"], at: root)
    for authenticated in [false, true] {
        var graph = XcodeTestGraph(targets: [], tests: [])
        graph.modules = ["UI": "UI"]
        graph.runtimeInventory = .init(imports: ["UI": []], hosts: [:])
        graph.sources[key] = legacy
        if !authenticated { graph.sources[key]?.sourceBlobIDs = ["different"] }
        graph.mappings = .init(features: [])
        graph.mappings?.helperOwnershipRules = [.init(target: "UI", source: path, declaration: "literal",
            callers: ["UI/Cases/testCaller()"], sharedState: [], excluding: ["UI/Cases/testOther()"], rationale: "Fixture")]
        // An edit elsewhere in the comparison still refreshes this runner file.
        try graph.refreshLegacyComparisonSyntax(paths: ["Other.swift"], revision: "HEAD", root: root)
        let refreshed = try #require(graph.sources[key])
        #expect(try blocked(refreshed, line: 3) == !authenticated)
        #expect(try blocked(refreshed, line: 4))
    }
}

@Test func reviewedValueBridgesRejectSubclassesAliasesAndErasedOperands() throws {
    let bridge = SDKReceiverContracts.dictionaryFromObjectiveC
    func verified(_ extra: String = "", old: String? = nil, arguments: String = "String, String", reviewed: Bool = true,
                  missing: Bool = false) throws -> Set<String> {
        func file(_ extra: String) -> SwiftSourceSnapshot {
            var value = SwiftSourceSnapshot.parse("import XCTest\nfunc run() {}\n" + extra, path: "UI.swift", module: "UI")
            if missing { value.superclasses = nil }
            return value
        }
        let before = file(old ?? extra), after = file(extra)
        var inputs = XCTestSourceFileAccess.RunnerInputs(changedPaths: [], repositoryModules: ["UI"],
            sourceRevisions: [["UI:UI.swift": before], ["UI:UI.swift": after]], reviewedWitnessImports: reviewed)
        try #require(inputs.record(base: before, head: after, path: "UI.swift", module: "UI") == nil)
        var node = FunctionNode(id: "root", module: "UI", name: "run()", regions: [.init(path: "UI.swift", startLine: 2, endLine: 2)])
        node.compilerReferences = [bridge]; node.receiverGenericCalls = [bridge + "\t" + arguments]
        return inputs.verifiedFoundationOperands(in: node)
    }
    #expect(try verified() == [bridge])
    #expect(try verified(reviewed: false).isEmpty)
    #expect(try verified(missing: true).isEmpty)
    for arguments in ["String, Any", "String, Custom", "Self, String", "String"] {
        #expect(try verified(arguments: arguments).isEmpty, "\(arguments)")
    }
    for extra in ["class CustomArray: NSArray {}", "class CustomString: NSString {}", "typealias String = CustomString",
                  "typealias Parent = NSArray\nclass CustomArray: Parent {}", "@_exported import Unknown"] {
        #expect(try verified(extra).isEmpty, "\(extra)")
        #expect(try verified(old: extra).isEmpty, "historical: \(extra)")
    }
}

@Test func concreteStringBridgeStillRequiresCompleteSubclassAndBindingProofs() throws {
    let bridge = SDKReceiverContracts.stringFromObjectiveC
    func verified(_ extra: String = "", old: String? = nil, reviewed: Bool = true, missing: Bool = false) throws -> Set<String> {
        func file(_ extra: String) -> SwiftSourceSnapshot {
            var value = SwiftSourceSnapshot.parse("import XCTest\nfunc run() {}\n" + extra, path: "UI.swift", module: "UI")
            if missing { value.superclasses = nil }
            return value
        }
        let before = file(old ?? extra), after = file(extra)
        var inputs = XCTestSourceFileAccess.RunnerInputs(changedPaths: [], repositoryModules: ["UI"],
            sourceRevisions: [["UI:UI.swift": before], ["UI:UI.swift": after]], reviewedWitnessImports: reviewed)
        try #require(inputs.record(base: before, head: after, path: "UI.swift", module: "UI") == nil)
        var node = FunctionNode(id: "root", module: "UI", name: "run()", regions: [.init(path: "UI.swift", startLine: 2, endLine: 2)])
        node.compilerReferences = [bridge]; node.receiverGenericCalls = []
        return inputs.verifiedFoundationOperands(in: node)
    }
    #expect(try verified() == [bridge])
    #expect(try verified(reviewed: false).isEmpty)
    #expect(try verified(missing: true).isEmpty)
    for declaration in ["class CustomString: NSString {}", "typealias NSString = CustomString", "typealias String = CustomString"] {
        #expect(try verified(declaration).isEmpty)
        #expect(try verified(old: declaration).isEmpty)
    }
}

@Test func importedEnumEqualityRequiresExactReviewedForwarderAndBindings() throws {
    let symbol = "$sSo20XCUIApplicationStateVSQSCSQ2eeoiySbx_xtFZTW"
    let raw = SDKReceiverContracts.rawRepresentableEquality
    let path = "UI.swift", key = "UI:UI.swift"
    func inputs(_ declaration: String = "", reviewed: Bool = true, modules: Set<String>? = ["UI"]) throws -> XCTestSourceFileAccess.RunnerInputs {
        let file = SwiftSourceSnapshot.parse("import XCTest\nimport ImportedSupport\n" + declaration, path: path, module: "UI")
        var result = XCTestSourceFileAccess.RunnerInputs(changedPaths: [], repositoryModules: ["UI"],
            sourceRevisions: [[key: file], [key: file]], reviewedWitnessImports: reviewed, runtimeModules: modules)
        try #require(result.record(base: file, head: file, path: path, module: "UI") == nil)
        return result
    }
    var node = FunctionNode(id: symbol, module: "UI", name: "imported equality", dependencies: [raw])
    node.captureModules = ["UI"]; node.compilerReferences = [raw]
    node.receiverGenericCalls = [raw + "\tXCUIApplication.State"]
    node.hasModeledDiscoveryInstructions = true; node.stateAccesses = []; node.receiverIndirectErrorEffects = []
    #expect(try inputs().hasClosedImportedEnumEquality(node))
    #expect(try !inputs(reviewed: false).hasClosedImportedEnumEquality(node))
    #expect(try !inputs(modules: nil).hasClosedImportedEnumEquality(node))
    #expect(try !inputs("typealias XCUIApplication = CustomApplication").hasClosedImportedEnumEquality(node))
    #expect(try !inputs("extension XCUIApplication { typealias State = CustomState }").hasClosedImportedEnumEquality(node))
    var waiter = node
    waiter.id = "$sSo15XCTWaiterResultVSQSCSQ2eeoiySbx_xtFZTW"
    waiter.receiverGenericCalls = [raw + "\tXCTWaiter.Result"]
    #expect(try inputs().hasClosedImportedEnumEquality(waiter))
    #expect(try !inputs("typealias XCTWaiter = CustomWaiter").hasClosedImportedEnumEquality(waiter))
    #expect(try !inputs("extension XCTWaiter { typealias Result = CustomResult }").hasClosedImportedEnumEquality(waiter))
    for scenario in ["custom witness", "unknown operand", "custom operand", "missing substitutions", "extra operand", "extra callback",
                     "missing references", "unknown instructions", "unknown state", "state write", "indirect call", "dynamic call", "uncertainty",
                     "project source", "other process", "missing origins"] {
        var changed = node
        switch scenario {
        case "custom witness": changed.id = "project-witness"
        case "unknown operand": changed.receiverGenericCalls = [raw + "\tSelf"]
        case "custom operand": changed.receiverGenericCalls = [raw + "\tCustomState"]
        case "missing substitutions": changed.receiverGenericCalls = nil
        case "extra operand": changed.receiverGenericCalls?.insert(raw + "\tCustomState")
        case "extra callback": changed.dependencies.insert("callback")
        case "missing references": changed.compilerReferences = nil
        case "unknown instructions": changed.hasModeledDiscoveryInstructions = nil
        case "unknown state": changed.stateAccesses = nil
        case "state write": changed.stateAccesses = ["state"]
        case "indirect call": changed.receiverIndirectErrorEffects = ["callback"]
        case "dynamic call": changed.dynamicDeclarations = ["NSObject.perform"]
        case "uncertainty": changed.uncertainties = ["unmodeled"]
        case "project source": changed.regions = [.init(path: path, startLine: 1, endLine: 1)]
        case "other process": changed.captureModules = ["Hosted"]
        default: changed.captureModules = nil
        }
        #expect(try !inputs().hasClosedImportedEnumEquality(changed), "\(scenario)")
    }
}

@Test func reviewedRunnerDispatchKeepsExplicitAndUncertainOrigins() {
    func dependencies(reviewed: Bool = true, modules: Set<String>? = ["UI", "Support"], references: Set<String>? = ["direct", "callback"]) -> Set<String> {
        var caller = FunctionNode(id: "root", module: "UI", name: "test()")
        caller.dependencies = ["direct", "callback", "foreign", "local", "shared", "imported", "legacy", "empty", "external"]
        caller.compilerReferences = references
        var graph = DependencyGraph()
        for (id, origins): (String, Set<String>?) in [
            ("direct", ["OtherProcess"]), ("callback", ["OtherProcess"]), ("foreign", ["OtherProcess"]),
            ("local", ["UI"]), ("shared", ["UI", "OtherProcess"]), ("imported", ["Support"]),
            ("legacy", nil), ("empty", [])
        ] {
            var node = FunctionNode(id: id, module: "DisplayOwner", name: id)
            node.captureModules = origins; graph.functions[id] = node
        }
        let inputs = XCTestSourceFileAccess.RunnerInputs(changedPaths: [], repositoryModules: ["UI"],
            reviewedWitnessImports: reviewed, runtimeModules: modules)
        return inputs.runtimeDependencies(of: caller, in: graph)
    }
    let all: Set<String> = ["direct", "callback", "foreign", "local", "shared", "imported", "legacy", "empty", "external"]
    #expect(dependencies() == all.subtracting(["foreign"]))
    #expect(dependencies(reviewed: false) == all)
    #expect(dependencies(modules: nil) == all)
    #expect(dependencies(modules: []) == all)
    #expect(dependencies(references: nil) == all)
}

@Test func reviewedBridgeImportsStillRequireCompleteBridgeFreeRunnerSources() {
    let key = "UI:Tests.swift"
    func modules(_ extra: String = "", reviewed: Bool = true, missing: Bool = false) -> Set<String> {
        let ordinary = SwiftSourceSnapshot.parse("import XCTest\nimport ImportedSupport\n@MainActor final class Cases: XCTestCase {}",
            path: "Tests.swift", module: "UI")
        var changed = SwiftSourceSnapshot.parse("import XCTest\nimport ImportedSupport\n@MainActor final class Cases: XCTestCase {}\n" + extra,
            path: "Tests.swift", module: "UI")
        if missing { changed.helperDeclarationIssues = nil; changed.helperDeclarationsComplete = nil }
        return XCTestFoundationCallbacks.noncopyingArrayModules(base: [key: ordinary], head: [key: changed], keys: [key],
            imports: ["UI": ["ImportedSupport"]], reviewedImports: reviewed)
    }
    #expect(modules(reviewed: false).isEmpty)
    #expect(modules() == ["UI"])
    for declaration in ["struct Payload: Error {}", "typealias Bridge = Swift._ObjectiveCBridgeable",
                        "protocol Bridge: Foundation.ReferenceConvertible {}", "final class Payload { deinit {} }",
                        "@UnknownMacro func value() {}", "@_exported import OtherSupport"] {
        #expect(modules(declaration).isEmpty, "\(declaration)")
    }
    #expect(modules(missing: true).isEmpty)
}

@Test func sharedSDKBridgeOriginsNeedTheReviewedRunnerImportClosure() {
    func inputs(reviewed: Bool = true, modules: Set<String>? = ["UI", "Support"]) -> XCTestSourceFileAccess.RunnerInputs {
        .init(changedPaths: [], repositoryModules: ["UI", "Support"], reviewedWitnessImports: reviewed, runtimeModules: modules)
    }
    #expect(inputs().verifiesBridgeOrigins(["UI", "OtherProcess"], modules: ["UI", "Support"]))
    #expect(!inputs(reviewed: false).verifiesBridgeOrigins(["UI", "OtherProcess"], modules: ["UI", "Support"]))
    #expect(!inputs(modules: nil).verifiesBridgeOrigins(["UI", "OtherProcess"], modules: ["UI", "Support"]))
    #expect(!inputs().verifiesBridgeOrigins(["UI", "Support"], modules: ["UI"]))
    #expect(!inputs().verifiesBridgeOrigins(["OtherProcess"], modules: ["UI", "Support"]))
    #expect(!inputs().verifiesBridgeOrigins(nil, modules: ["UI", "Support"]))
    #expect(!inputs().verifiesBridgeOrigins([], modules: ["UI", "Support"]))
}

@Test func reviewedWitnessImportsPreserveClosedTypesAndLocalBindings() throws {
    let equal = "$s6XCTest14XCTAssertEqual___4file4lineyxyKXK_xyKXKSSyXKs12StaticStringVSutSQRzlF"
    let key = "UI:Tests.swift"
    func blocked(reviewed: Bool, arguments: String = "XCTWaiter.Result", base: String = "", head: String = "",
                 calls: Bool = true, inventory: Bool = true, implicit: Set<String>? = ["ImportedSupport"]) throws -> Bool {
        func snapshot(_ extra: String) -> SwiftSourceSnapshot {
            var result = SwiftSourceSnapshot.parse("import XCTest\nimport ImportedSupport\nfunc test() {}\n" + extra,
                path: "Tests.swift", module: "UI")
            if !inventory {
                for index in result.units.indices { result.units[index].receiverUnsupportedImports = nil }
            }
            return result
        }
        let before = snapshot(base), after = snapshot(head)
        let revisions = [[key: before], [key: after]]
        let formatting = XCTestSourceFileAccess.RunnerInputs.formattingExtensionTypes(in: revisions, runnerKeys: [key],
            reviewedWitnessImports: reviewed)
        var inputs = XCTestSourceFileAccess.RunnerInputs(changedPaths: [], repositoryModules: ["UI"],
            formattingExtensions: formatting, sourceRevisions: revisions, reviewedWitnessImports: reviewed)
        try #require(inputs.record(base: before, head: after, path: "Tests.swift", module: "UI") == nil)
        var node = FunctionNode(id: "test", module: "UI", name: "test()",
            regions: [.init(path: "Tests.swift", startLine: 3, endLine: 3)])
        node.compilerReferences = [equal]
        node.receiverGenericCalls = calls ? [equal + "\t" + arguments] : nil
        var graph = DependencyGraph(functions: [node.id: node])
        graph.compilerImplicitImports = implicit.map { ["UI": $0] }
        return inputs.hasUnverifiedRuntimeWitness(node, in: graph)
    }
    #expect(try blocked(reviewed: false))
    #expect(try !blocked(reviewed: true))
    for arguments in ["Any", "CustomValue", "Foreign.XCTWaiter.Result", "Array<CustomValue>"] {
        #expect(try blocked(reviewed: true, arguments: arguments), "\(arguments)")
    }
    for declaration in ["typealias XCTWaiter = ForeignWaiter", "struct XCTWaiter {}",
                        "extension XCTWaiter.Result: @retroactive TextOutputStreamable {}",
                        "@_exported import OtherSupport"] {
        #expect(try blocked(reviewed: true, base: declaration), "base: \(declaration)")
        #expect(try blocked(reviewed: true, head: declaration), "head: \(declaration)")
    }
    #expect(try blocked(reviewed: true, calls: false))
    #expect(try blocked(reviewed: true, inventory: false))
    #expect(try blocked(reviewed: true, implicit: nil))
}

@Test func reviewedActorImportsDoNotWaiveOtherDeclarationOrLifetimeChecks() {
    func blocker(_ body: String, reviewed: Bool, cleanup: Bool = false, queries: Bool = false) -> String? {
        let source = SwiftSourceSnapshot.parse("import UnknownPackage\n@MainActor final class Example {\n" + body + "\n}",
            path: "UI.swift", module: "UI")
        return XCTestSourceFileAccess.RunnerInputs.valueLifetimeBlocker(in: source, path: "UI.swift",
            reviewedActorImports: reviewed, reviewedSDKCleanup: cleanup, reviewedRuntimeQueries: queries)
    }
    #expect(blocker("", reviewed: false) != nil)
    #expect(blocker("", reviewed: true) == nil)
    #expect(blocker("deinit {}", reviewed: true)?.contains("deinitializer") == true)
    #expect(blocker("@UnknownMacro func value() {}", reviewed: true)?.contains("Missing runner") == true)
    #expect(blocker("let handle: UnsafeRawPointer? = nil", reviewed: true) != nil)
    #expect(blocker("let handle: UnsafeRawPointer? = nil", reviewed: true, cleanup: true) == nil)
    #expect(blocker("deinit {}", reviewed: true, cleanup: true)?.contains("deinitializer") == true)
    #expect(blocker("@UnknownMacro func value() {}", reviewed: true, cleanup: true)?.contains("Missing runner") == true)
    #expect(blocker("let observer: XCTestObservation? = nil", reviewed: true, cleanup: true) != nil)
    #expect(blocker("func value() { objc_getClass(\"Example\") }", reviewed: true, cleanup: true) != nil)
    #expect(blocker("func value() { class_getInstanceMethod(type, selector) }", reviewed: true, cleanup: true) != nil)
    #expect(blocker("func value() { class_getInstanceMethod(type, selector) }", reviewed: true, queries: true) == nil)
    #expect(blocker("func value() { class_replaceMethod(type, selector, implementation, signature) }", reviewed: true, queries: true) != nil)
}

@Test func ownershipRuntimeReviewAuthenticatesSourcesRootsAndScope() throws {
    let snapshot = SwiftSourceSnapshot.parse("func value() {}", path: "UI.swift", module: "UI")
    let node = FunctionNode(id: "root", module: "UI", name: "Suite.test()")
    var graph = XcodeTestGraph(targets: [], tests: ["UI/Suite/test()"])
    graph.modules = ["UI": "UI"]
    graph.dependencies = DependencyGraph()
    graph.dependencies?.functions = ["root": node]
    graph.dependencies?.tests = ["UI/Suite/test()": ["root"]]
    graph.sources = ["UI:UI.swift": snapshot]
    let rule = HelperOwnershipRule(target: "UI", source: "UI.swift", declaration: "Suite.helper", callers: ["UI/Suite"],
        sharedState: [], excluding: graph.tests, rationale: "Reviewed source and runtime effects.")
    var source = XcodeHeadOnlySources(base: graph.sources)
    source.runtimeBoundaryEvidence = .init(baseRevision: "base", headRevision: "head", changedPaths: ["UI.swift"],
        sourcePaths: ["UI.swift"], regularSourcePaths: ["UI.swift"], sourceBlobIDs: [:], buildInputPaths: [])
    graph.buildArtifact = XcodeBuildArtifact(revision: "head", context: [:], toolchain: "sdk", buildLogDigest: "log",
        buildSettingsDigest: "settings", productsDirectory: "", xctestrun: "Tests.xctestrun", products: ["Tests.xctestrun": "run"])
    try authenticateOwnershipReviewBuild(&graph)
    let policy = ExpandedOwnership(rule: rule, states: [:])
    func context(_ current: XcodeTestGraph, _ old: XcodeHeadOnlySources = source, _ scope: ExpandedOwnership = policy) throws -> HelperOwnershipRuntimeContext {
        try #require(HelperOwnershipRuntimeContext.capture(current: current, source: old, tests: Set(current.tests), policy: scope))
    }
    let expected = try context(graph)
    let review = HelperOwnershipRuntimeReview(context: expected, guarantees: HelperOwnershipRuntimeReview.requiredGuarantees,
        evidence: "Reviewed the exact SDK, application and callback closure, including all state observers.")
    #expect(review.matches(expected))
    #expect(try JSONDecoder().decode(HelperOwnershipRuntimeReview.self, from: JSONEncoder().encode(review)) == review)
    var external = graph
    external.dependencies?.functions["root"]?.dependencies.insert("sdk-body")
    #expect(try context(external) != expected)
    var scoped = source
    scoped.base["App:App.swift"] = .parse("func unrelatedAppPlaceholder() {}", path: "App.swift", module: "App")
    #expect(try context(graph, scoped) == expected)
    scoped.runtimeBoundaryEvidence = .init(baseRevision: "different-base", headRevision: "head", changedPaths: ["UI.swift"],
        sourcePaths: ["UI.swift"], regularSourcePaths: ["UI.swift"], sourceBlobIDs: [:], buildInputPaths: [])
    #expect(try context(graph, scoped) != expected)
    for scenario in ["head bytes", "base bytes", "runtime", "runner imports", "compiler effects", "lifecycle", "scope", "build flags", "compiler inputs", "missing binding", "missing source"] {
        var current = graph, old = source, scope = policy
        switch scenario {
        case "head bytes": current.sources["UI:UI.swift"] = .parse("func value() { /* changed */ }", path: "UI.swift", module: "UI")
        case "base bytes": old.base["UI:UI.swift"] = .parse("func other() {}", path: "UI.swift", module: "UI")
        case "runtime": current.buildArtifact?.simulatorRuntimes = "other"
        case "runner imports": current.runtimeInventory = .init(imports: ["UI": ["Other"], "Other": []], hosts: [:])
        case "compiler effects": current.dependencies?.functions["root"]?.dependencies.insert("new-external")
        case "lifecycle": current.dependencies?.tests[current.tests[0]]?.insert("new-lifecycle")
        case "scope": scope.rule.sharedState = [.init(name: "changed state", observers: ["UI/Suite"])]
        case "build flags": current.buildArtifact?.context["flags"] = "changed"
        case "compiler inputs":
            current.buildArtifact?.helperBindingBuild?.inputFiles["sdk"] = "other bytes"
            let fingerprint = current.buildArtifact?.helperBindingBuild?.fingerprint
            current.buildArtifact?.helperBindingInputs = fingerprint
        case "missing binding": current.buildArtifact?.helperBindingBuild = nil
        default: current.sources["UI:UI.swift"]?.sourceBlobIDs = nil
        }
        let changed = HelperOwnershipRuntimeContext.capture(current: current, source: old, tests: Set(current.tests), policy: scope)
        #expect(changed.map(review.matches) != true, "\(scenario)")
    }
    for guarantees in [[], Array(review.guarantees.dropLast()), review.guarantees + [review.guarantees[0]]] {
        var invalid = review; invalid.guarantees = guarantees
        #expect(!invalid.matches(expected))
    }
    var oldReview = review
    oldReview.guarantees.removeAll { $0 == "runner-imported-witness-identities-and-conformances-are-authenticated" }
    #expect(!oldReview.matches(expected))
    oldReview = review; oldReview.context.version = 2
    #expect(!oldReview.matches(expected))
    oldReview = review; oldReview.context.version = 3
    #expect(!oldReview.matches(expected))
    oldReview = review
    oldReview.guarantees.removeAll { $0 == "runner-compiled-dependency-bindings-are-authenticated" }
    #expect(!oldReview.matches(expected))
    var empty = review; empty.evidence = "  "
    #expect(!empty.matches(expected))

    var witnessGraph = graph
    let bridge = "$sSD10FoundationE19_bridgeToObjectiveCSo12NSDictionaryCyF"
    var dependency = FunctionNode(id: "dependency", module: "Pinned", name: "options()")
    dependency.compilerReferences = [bridge]; dependency.receiverGenericCalls = [bridge + "\tString, Any"]
    witnessGraph.dependencies?.functions[dependency.id] = dependency
    witnessGraph.dependencies?.functions["root"]?.dependencies.insert(dependency.id)
    let witnessContext = try context(witnessGraph)
    let candidate = try #require(witnessContext.witnessCandidates?[dependency.id])
    let witness = HelperOwnershipRuntimeWitnessReview(caller: dependency.id, body: candidate.body, symbols: [bridge],
        guarantees: HelperOwnershipRuntimeWitnessReview.requiredGuarantees, evidence: "Reviewed exact SDK-only literal producers.")
    var witnessReview = HelperOwnershipRuntimeReview(context: witnessContext, guarantees: review.guarantees, evidence: review.evidence,
        witnesses: [witness])
    #expect(witnessReview.matches(witnessContext))
    #expect(try JSONDecoder().decode(HelperOwnershipRuntimeReview.self, from: JSONEncoder().encode(witnessReview)) == witnessReview)
    witnessReview.witnesses?.append(witness)
    #expect(!witnessReview.matches(witnessContext))
    witnessReview.witnesses = [witness]
    witnessReview.witnesses?[0].body = "different body"
    #expect(!witnessReview.matches(witnessContext))
    witnessReview.witnesses = [witness]
    witnessReview.witnesses?[0].symbols = [SDKReceiverContracts.objectBridge]
    #expect(!witnessReview.matches(witnessContext))
    witnessReview.witnesses = [witness]
    witnessReview.context.witnessCandidates = nil
    #expect(!witnessReview.matches(witnessContext))
    witnessReview.witnesses = nil; witnessReview.context = witnessContext
    let fileBody = try #require(witnessContext.fileCandidates?[dependency.id])
    let fileReview = HelperOwnershipRuntimeFileReview(caller: dependency.id, body: fileBody,
        guarantees: HelperOwnershipRuntimeFileReview.requiredGuarantees, evidence: "Independently reviewed all paths.")
    witnessReview.files = [fileReview]
    #expect(witnessReview.matches(witnessContext))
    #expect(try JSONDecoder().decode(HelperOwnershipRuntimeReview.self, from: JSONEncoder().encode(witnessReview)) == witnessReview)
    witnessReview.files?.append(fileReview)
    #expect(!witnessReview.matches(witnessContext))
    witnessReview.files = [fileReview]; witnessReview.files?[0].body = "changed"
    #expect(!witnessReview.matches(witnessContext))
    witnessReview.files = [fileReview]; witnessReview.context.fileCandidates = nil
    #expect(!witnessReview.matches(witnessContext))

    var named = policy
    named.states = ["note": .init(readers: ["UI/Notes", "UI/OtherNotes"], neverReads: Set(graph.tests),
        resetBeforeRead: [], resetSources: ["Reset.swift": "reviewed-blob"], rationale: "Reviewed note-state independence.")]
    let namedContext = try context(graph, source, named)
    let namedReview = HelperOwnershipRuntimeReview(context: namedContext, guarantees: review.guarantees, evidence: review.evidence)
    #expect(namedContext != expected)
    for scenario in ["removed state", "renamed state", "added state", "readers", "never reads", "reset before read", "reset sources", "rationale"] {
        var changed = named
        switch scenario {
        case "removed state": changed.states = [:]
        case "renamed state": changed.states = ["other": changed.states["note"]!]
        case "added state": changed.states["other"] = changed.states["note"]
        case "readers": changed.states["note"]?.readers.insert("UI/AdditionalReader")
        case "never reads": changed.states["note"]?.neverReads = []
        case "reset before read": changed.states["note"]?.resetBeforeRead = Set(graph.tests)
        case "reset sources": changed.states["note"]?.resetSources["Reset.swift"] = "changed-blob"
        default: changed.states["note"]?.rationale = "Changed isolation rationale."
        }
        #expect(try !namedReview.matches(context(graph, source, changed)), "\(scenario)")
    }
    var reordered = named
    reordered.states["note"]?.readers = Set(["UI/OtherNotes", "UI/Notes"])
    reordered.rule.runtimeReview = namedReview
    #expect(try context(graph, source, reordered) == namedContext)
}

func authenticateOwnershipReviewBuild(_ graph: inout XcodeTestGraph) throws {
    var artifact = try #require(graph.buildArtifact)
    artifact.simulatorRuntimes = "runtime"
    artifact.helperFormattingBuild = .init(fingerprint: "effective-build", buildLogDigest: artifact.buildLogDigest,
        buildSettingsDigest: artifact.buildSettingsDigest)
    let binding = HelperBindingBuildEvidence(sourceInputs: "sources", inputFiles: ["sdk": "bytes"], importedModules: ["UI": ["XCTest"]],
        buildLogDigest: artifact.buildLogDigest, buildSettingsDigest: artifact.buildSettingsDigest,
        productsDigest: try XcodeGraphCache.key(artifact.products))
    artifact.helperBindingBuild = binding
    artifact.helperBindingInputs = binding.fingerprint
    graph.buildArtifact = artifact
}
