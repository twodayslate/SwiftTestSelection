// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import Testing
@testable import TestImpact

private let oldSDKQuery = """
import XCTest
@MainActor extension XCUIElement {
    func checkValue(_ expected: String, timeout: TimeInterval = 3) -> Bool {
        if value as? String == expected { return true }
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", expected), object: self)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }
}
"""
private let newSDKQuery = """
import XCTest
@MainActor extension XCUIElement {
    func checkValue(_ expected: String, timeout: TimeInterval = 3) -> Bool {
        let matches = NSPredicate { _, _ in self.exists && self.value as? String == expected }
        if matches.evaluate(with: self) { return true }
        let expectation = XCTNSPredicateExpectation(predicate: matches, object: self)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }
}
"""
private let sdkQueryCallers = """
import XCTest
@MainActor func openFeature(in app: XCUIApplication) {
    if app.exists { for _ in 0..<2 { XCTAssertTrue(app.buttons["toggle"].checkValue("1")) } }
}
@MainActor final class Sharing: XCTestCase {
    func testChange() { openFeature(in: XCUIApplication()) }
    func testAnother() {
        guard !XCUIApplication().buttons["toggle"].checkValue("0") else { return }
        XCTAssertTrue(true)
    }
}
@MainActor final class Notes: XCTestCase {
    func testUnrelated() { XCTAssertTrue(evaluate { true }) }
}
func evaluate(_ predicate: () -> Bool) -> Bool { predicate() }
"""


func linkedFixtureRecords(_ arguments: [String], linkArguments: [String] = [], root: URL, target: String, principalClass: String? = nil) throws -> [String: LinkedTestingRecords.Inventory] {
    let bundle = root.appendingPathComponent("Fixture.xctest/Contents")
    let binaryDirectory = bundle.appendingPathComponent("MacOS")
    try FileManager.default.createDirectory(at: binaryDirectory, withIntermediateDirectories: true)
    let executable = binaryDirectory.appendingPathComponent("Fixture")
    var info = ["CFBundleExecutable": "Fixture", "CFBundlePackageType": "BNDL"]
    info["NSPrincipalClass"] = principalClass
    try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0).write(to: bundle.appendingPathComponent("Info.plist"))
    let platform = try CommandRunner.run("xcrun", ["--sdk", "macosx", "--show-sdk-platform-path"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    _ = try CommandRunner.run("xcrun", arguments + ["-parse-as-library", "-Xlinker", "-bundle", "-L", platform + "/Developer/usr/lib"] +
        linkArguments + ["-o", executable.path], at: root)
    let run = root.appendingPathComponent("Fixture.xctestrun")
    let plan = ["TestConfigurations": [["TestTargets": [["BlueprintName": target, "TestBundlePath": "__TESTROOT__/Fixture.xctest",
        "TestHostPath": "__PLATFORMS__/MacOSX.platform/Developer/Library/Xcode/Agents/xctest"]]]]]
    try PropertyListSerialization.data(fromPropertyList: plan, format: .binary, options: 0).write(to: run)
    let moduleFlag = try #require(arguments.firstIndex(of: "-module-name"))
    let module = arguments[moduleFlag + 1]
    var plainCases: [XCTestDiscoveryCase] = []
    for path in arguments where path.hasSuffix(".swift") {
        let text = try String(contentsOfFile: path, encoding: .utf8)
        let sourcePath = path.hasPrefix(root.path + "/") ? String(path.dropFirst(root.path.count + 1)) : URL(fileURLWithPath: path).lastPathComponent
        plainCases.append(contentsOf: SwiftSourceSnapshot.parse(text, path: sourcePath, module: module).xctestDiscoveryCases ?? [])
    }
    return try #require(LinkedTestingRecords.capture(testRun: run, products: root, plainCases: [target: plainCases]))
}

func boundaryGraph(_ files: [String: String], tests: [String], root: URL, compilerArguments: [String] = [], module: String = "UI", target: String = "UI", allowTestDiagnostics: Bool = false, compiler: String? = nil, allowedUnbound: Set<String> = [], linkArguments: [String] = [], sdk: String = "macosx") throws -> XcodeTestGraph {
    for (path, text) in files { try Data(text.utf8).write(to: root.appendingPathComponent(path)) }
    let platform = try CommandRunner.run("xcrun", ["--sdk", sdk, "--show-sdk-platform-path"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let sdkArguments = sdk == "macosx" ? [] : ["-sdk", try CommandRunner.run("xcrun", ["--sdk", sdk, "--show-sdk-path"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)]
    let sil = root.appendingPathComponent(module + ".sil")
    let arguments = ["swiftc"] + sdkArguments + ["-whole-module-optimization", "-Onone", "-g", "-module-name", module,
        "-F", platform + "/Developer/Library/Frameworks", "-I", platform + "/Developer/usr/lib"] + compilerArguments + files.keys.sorted().map { root.appendingPathComponent($0).path }
    _ = try CommandRunner.run("xcrun", arguments + ["-emit-sil", "-o", sil.path], at: root)
    var records: [String: LinkedTestingRecords.Inventory]?
    var parsed = try SILParser.parse(file: sil, module: module, sourceRoot: root)
    if parsed.dispatchTargets.keys.contains(where: { $0.hasPrefix(SILModule.testingRecordPrefix) }) {
        records = try linkedFixtureRecords(arguments, linkArguments: linkArguments, root: root, target: target)
    }
    if let compiler { parsed = try SILOwnership.resolve(parsed, module: module, compiler: compiler, directory: root) }
    var graph = DependencyGraph(functions: parsed.functions)
    graph.compilerImplicitImports = [module: try XcodeCompilerGraph.implicitImports(arguments)]
    XcodeCompilerGraph.resolveDispatch(&graph, tables: parsed.dispatchTargets, linkedTestingRecords: records)
    var current = XcodeTestGraph(targets: [.init(name: target, productType: "com.apple.product-type.bundle.ui-testing", sourceFiles: Set(files.keys))], tests: tests)
    current.modules = [target: module]
    current.sources = Dictionary(uniqueKeysWithValues: files.map { (module + ":" + $0.key, SwiftSourceSnapshot.parse($0.value, path: $0.key, module: module)) })
    XcodeCompilerGraph.bind(tests: tests, modules: current.modules, sources: current.sources, graph: &graph)
    try #require(tests.allSatisfy { (graph.tests[$0]?.isEmpty == false || allowedUnbound.contains($0)) && (allowTestDiagnostics || (graph.testDiagnostics[$0]?.isEmpty ?? true)) })
    current.dependencies = graph
    current.mappings = UIFeatureMappings(features: [])
    current.mappings?.sourceLocationPolicy = .diagnosticLineColumn
    return current
}

@Test(arguments: ["deleted", "removedFromTarget", "unrelated", "unchangedUnowned"])
func sdkHelperScopesAuditBaseOnlySources(scenario: String) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("review57-deleted-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let tests = ["UI/Sharing/testChange()", "UI/Sharing/testAnother()", "UI/Notes/testUnrelated()"]
    let files = ["Waiting.swift": newSDKQuery, "Tests.swift": sdkQueryCallers]
    let current = try boundaryGraph(files, tests: tests, root: root)
    let relevant = "import XCTest\n@MainActor func oldRoute() { XCTAssertTrue(XCUIApplication().buttons[\"toggle\"].checkValue(\"1\")) }"
    let hadCaller = scenario == "deleted" || scenario == "removedFromTarget"
    let historical = hadCaller ? relevant : "struct Unrelated {}"
    let baseTests = hadCaller ? sdkQueryCallers.replacingOccurrences(of: "XCTAssertTrue(evaluate { true })", with: "oldRoute()") : sdkQueryCallers
    let sourceList = root.appendingPathComponent("UI.xcfilelist")
    if scenario == "removedFromTarget" { try Data("Waiting.swift\nTests.swift\nDeleted.swift\n".utf8).write(to: sourceList) }
    for (path, text) in ["Waiting.swift": oldSDKQuery, "Tests.swift": baseTests, "Deleted.swift": historical] {
        try Data(text.utf8).write(to: root.appendingPathComponent(path))
    }
    try JSONEncoder().encode(current.mappings).write(to: root.appendingPathComponent(".swift-test-selection.json"))
    _ = try CommandRunner.run("git", ["init", "-q"], at: root)
    _ = try CommandRunner.run("git", ["add", "Waiting.swift", "Tests.swift", "Deleted.swift", ".swift-test-selection.json"], at: root)
    if scenario == "removedFromTarget" { _ = try CommandRunner.run("git", ["add", "UI.xcfilelist"], at: root) }
    _ = try CommandRunner.run("git", ["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid", "commit", "-qm", "base"], at: root)
    for (path, text) in files { try Data(text.utf8).write(to: root.appendingPathComponent(path)) }
    switch scenario {
    case "removedFromTarget": try Data("Waiting.swift\nTests.swift\n".utf8).write(to: sourceList)
    case "unchangedUnowned": break
    default: try FileManager.default.removeItem(at: root.appendingPathComponent("Deleted.swift"))
    }
    _ = try CommandRunner.run("git", ["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid", "commit", "-qam", "head"], at: root)
    let base = "HEAD^"
    let changes = try GitChanges.readComparison(base: base, head: "HEAD", at: root)

    let cache = try XcodeBaseSourceCache(root: root, base: base)
    let source = try XcodeHeadOnlySources.read(current: current, changes: [.init(path: "Waiting.swift")], base: base, root: root, mappingPath: ".swift-test-selection.json", cache: cache)
    #expect(source.unownedBaseSources["Deleted.swift"] != nil)
    let before = cache.counts
    let scopes = try XcodeHeadOnlySelector.scopedReports(current: current,
        requests: .init(scopes: [.init(name: "waiting", paths: ["Waiting.swift"])]),
        changes: changes,
        baseRevision: base, headRevision: "HEAD", root: root, mappingPath: ".swift-test-selection.json",
        documentation: [], buildEvidenceFailure: nil, sourceCache: cache)
    let report = try #require(scopes.first?.report)
    #expect(cache.counts.blobReads == before.blobReads)
    #expect(cache.counts.parses == before.parses)
    let original = try uncachedHeadOnlySources(current: current, changes: [.init(path: "Waiting.swift")], base: base, root: root, mappingPath: ".swift-test-selection.json")
    let waiting = [FileChange(path: "Waiting.swift")]
    let reference = XcodeHeadOnlySelector.select(current: current, source: original, changes: waiting, baseRevision: base)
    let cached = XcodeHeadOnlySelector.select(current: current, source: source, changes: waiting, baseRevision: base)
    #expect(cached.selectedTests == reference.selectedTests)
    #expect(try diagnosticJSON(cached) == diagnosticJSON(reference))
    #expect(reference.selectedTests == (hadCaller ? tests.sorted() : tests.prefix(2).sorted()))
    if scenario == "unchangedUnowned" {
        #expect(report.selectedTests == tests.prefix(2).sorted())
        #expect(report.diagnostics.isEmpty)
    } else {
        // The independent scope omits a deletion or a changed compiler source
        // list. Its head build cannot establish historical macro lookup.
        #expect(report.selectedTests == tests.sorted())
        #expect(report.diagnostics.contains { $0.code == "attached_macro_inputs" && $0.message.contains("Waiting.swift") })
    }
    #expect(report.diagnostics.contains { $0.code == "head_only_sdk_helper_boundary" && $0.message.contains("Deleted.swift") } == hadCaller)
}

@Test(arguments: ["mutation", "transitive", "safe", "recursive", "caller"])
func privateHelperAssertionsValidateCalleeEffects(scenario: String) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("review57-effects-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    var before = """
    import XCTest
    @MainActor final class Suite: XCTestCase {
        func testCaller() { candidate() }
        private func candidate() {
            XCTAssertTrue(true)
        }
        private func mutateSDKState() -> Bool {
            UserDefaults.standard.set(true, forKey: "shared-fixture-mode")
            return true
        }
    }
    @MainActor final class Other: XCTestCase {
        func testObserve() { XCTAssertFalse(UserDefaults.standard.bool(forKey: "shared-fixture-mode")) }
    }
    """
    if scenario == "safe" {
        before = before.replacingOccurrences(of: "UserDefaults.standard.set(true, forKey: \"shared-fixture-mode\")", with: "")
    }
    if scenario == "transitive" {
        before = before.replacingOccurrences(of: "private func mutateSDKState() -> Bool {", with: "private func mutateSDKState() -> Bool { return nestedMutation() }\n    private func nestedMutation() -> Bool {")
    }
    if scenario == "recursive" {
        before = before.replacingOccurrences(of: "UserDefaults.standard.set(true, forKey: \"shared-fixture-mode\")", with: "return mutateSDKState()")
    }
    if scenario == "caller" {
        before = before.replacingOccurrences(of: "func testCaller() { candidate() }", with: "func testCaller() { wrapper() }\n    private func wrapper() { candidate(); mutateSDKState() }")
    }
    let after = before.replacingOccurrences(of: "XCTAssertTrue(true)", with: scenario == "caller" ? "XCTAssertTrue(true); XCTAssertFalse(false)" : "XCTAssertTrue(true); XCTAssertTrue(mutateSDKState())")
    let tests = ["UI/Suite/testCaller()", "UI/Other/testObserve()"]
    let current = try boundaryGraph(["UI.swift": after], tests: tests, root: root)
    let base = ["UI:UI.swift": SwiftSourceSnapshot.parse(before, path: "UI.swift", module: "UI")]
    let report = XcodeHeadOnlySelector.select(current: current, source: .init(base: base, mappings: current.mappings), changes: [.init(path: "UI.swift")], baseRevision: "base")
    if scenario == "safe" {
        #expect(report.selectedTests == [tests[0]])
        #expect(report.diagnostics.isEmpty)
    } else {
        #expect(report.selectedTests == tests.sorted())
        #expect(report.diagnostics.contains { $0.code == "head_only_helper_callee_effects" })
    }
}

@Test(arguments: ["sameFile", "otherFile", "baseOnly"])
func privateHelperRejectsInheritedOverloadBinding(scenario: String) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("review57-binding-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    var before = """
    import XCTest
    @MainActor class Base: XCTestCase {
        func action(_ value: Int) -> Bool {
            UserDefaults.standard.set(true, forKey: "shared-mode")
            return true
        }
    }
    @MainActor final class Suite: Base {
        func testCaller() { candidate() }
        private func candidate() {
            XCTAssertTrue(true)
        }
        private func action(_ value: String) -> Bool { return true }
    }
    @MainActor final class Other: XCTestCase {
        func testObserve() { XCTAssertFalse(UserDefaults.standard.bool(forKey: "shared-mode")) }
    }
    """
    let inherited = """
    @MainActor class Base: XCTestCase {
        func action(_ value: Int) -> Bool {
            UserDefaults.standard.set(true, forKey: "shared-mode")
            return true
        }
    }
    """
    if scenario == "baseOnly" {
        before = before.replacingOccurrences(of: "XCTAssertTrue(true)", with: "XCTAssertTrue(action(\"value\"))")
    }
    var after = scenario == "baseOnly"
        ? before.replacingOccurrences(of: inherited, with: "@MainActor class Base: XCTestCase {}")
            .replacingOccurrences(of: "XCTAssertTrue(action(\"value\"))", with: "XCTAssertTrue(action(\"value\")); XCTAssertTrue(true)")
        : before.replacingOccurrences(of: "XCTAssertTrue(true)", with: "XCTAssertTrue(true); XCTAssertTrue(action(1))")
    var files: [String: String] = [:], base: [String: SwiftSourceSnapshot] = [:]
    if scenario == "otherFile" {
        before = before.replacingOccurrences(of: inherited, with: "")
        after = after.replacingOccurrences(of: inherited, with: "")
        files["Base.swift"] = "import XCTest\n" + inherited
        base["UI:Base.swift"] = .parse(files["Base.swift"]!, path: "Base.swift", module: "UI")
    }
    files["UI.swift"] = after
    let tests = ["UI/Suite/testCaller()", "UI/Other/testObserve()"]
    let current = try boundaryGraph(files, tests: tests, root: root)
    base["UI:UI.swift"] = .parse(before, path: "UI.swift", module: "UI")
    let report = XcodeHeadOnlySelector.select(current: current, source: .init(base: base, mappings: current.mappings), changes: [.init(path: "UI.swift")], baseRevision: "base")
    let graph = current.dependencies!
    let effect = Set(graph.functions.values.filter { $0.name.contains("Base.action(") }.map(\.id))
    if scenario != "baseOnly" { #expect(DependencyIndex(graph).paths(to: effect).path(from: graph.tests[tests[0]]!) != nil) }
    #expect(report.selectedTests == tests.sorted())
    #expect(report.diagnostics.contains { $0.code == "head_only_helper_callee_effects" })
}

@Test func sdkHelperScopesAuditSourcesMovedToAnotherTarget() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("review57-target-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let tests = ["UI/Sharing/testChange()", "UI/Sharing/testAnother()", "UI/Notes/testUnrelated()"]
    let files = ["Waiting.swift": newSDKQuery, "Tests.swift": sdkQueryCallers]
    var current = try boundaryGraph(files, tests: tests, root: root)
    let movedHead = "func unrelated() {}"
    try Data(movedHead.utf8).write(to: root.appendingPathComponent("Moved.swift"))
    let sil = root.appendingPathComponent("Other.sil")
    _ = try CommandRunner.run("xcrun", ["swiftc", "-emit-sil", "-whole-module-optimization", "-Onone", "-g", "-module-name", "Other", root.appendingPathComponent("Moved.swift").path, "-o", sil.path], at: root)
    let parsed = try SILParser.parse(file: sil, module: "Other", sourceRoot: root)
    current.dependencies!.functions.merge(parsed.functions) { _, new in new }
    current.targets.append(.init(name: "Other", productType: "com.apple.product-type.framework", sourceFiles: ["Moved.swift"]))
    current.modules["Other"] = "Other"
    current.sources["Other:Moved.swift"] = .parse(movedHead, path: "Moved.swift", module: "Other")
    let movedBase = "import XCTest\n@MainActor func oldRoute() { XCTAssertTrue(XCUIApplication().buttons[\"toggle\"].checkValue(\"1\")) }"
    let baseTests = sdkQueryCallers.replacingOccurrences(of: "func testUnrelated() { XCTAssertTrue(evaluate { true }) }", with: "func testUnrelated() { oldRoute() }")
    for (path, text) in ["Waiting.swift": oldSDKQuery, "Tests.swift": baseTests, "Moved.swift": movedBase] {
        try Data(text.utf8).write(to: root.appendingPathComponent(path))
    }
    try JSONEncoder().encode(current.mappings).write(to: root.appendingPathComponent(".swift-test-selection.json"))
    _ = try CommandRunner.run("git", ["init", "-q"], at: root)
    _ = try CommandRunner.run("git", ["add", "Waiting.swift", "Tests.swift", "Moved.swift", ".swift-test-selection.json"], at: root)
    _ = try CommandRunner.run("git", ["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid", "commit", "-qm", "base"], at: root)
    for (path, text) in files.merging(["Moved.swift": movedHead], uniquingKeysWith: { _, new in new }) {
        try Data(text.utf8).write(to: root.appendingPathComponent(path))
    }
    let source = try XcodeHeadOnlySources.read(current: current, changes: [.init(path: "Waiting.swift")], base: "HEAD", root: root, mappingPath: ".swift-test-selection.json")
    #expect(source.base["Other:Moved.swift"]?.identifierNames?.contains("checkValue") == true)
    let scopes = try XcodeHeadOnlySelector.scopedReports(current: current,
        requests: .init(scopes: [.init(name: "waiting", paths: ["Waiting.swift"])]),
        changes: [.init(path: "Waiting.swift"), .init(path: "Tests.swift"), .init(path: "Moved.swift")],
        baseRevision: "HEAD", headRevision: "head", root: root, mappingPath: ".swift-test-selection.json",
        documentation: [], buildEvidenceFailure: nil)
    let report = try #require(scopes.first?.report)
    #expect(report.selectedTests == tests.sorted())
    #expect(report.diagnostics.contains { $0.code == "head_only_sdk_helper_boundary" })
}

@Test func privateHelperRejectsUnprovenCompiledCallee() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("helper-compiled-effects-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let before = """
    import XCTest
    @MainActor final class Suite: XCTestCase {
        func testCaller() { candidate(XCUIApplication().buttons["toggle"]) }
        private func candidate(_ element: XCUIElement) {
            XCTAssertTrue(true)
        }
    }
    @MainActor extension XCUIElement {
        func changeMode() -> Bool {
            UserDefaults.standard.set(true, forKey: "shared-mode")
            return true
        }
    }
    @MainActor final class Other: XCTestCase {
        func testObserve() { XCTAssertFalse(UserDefaults.standard.bool(forKey: "shared-mode")) }
    }
    """
    let after = before.replacingOccurrences(of: "XCTAssertTrue(true)", with: "XCTAssertTrue(true); XCTAssertTrue(element.changeMode())")
    let tests = ["UI/Suite/testCaller()", "UI/Other/testObserve()"]
    var current = try boundaryGraph(["UI.swift": after], tests: tests, root: root)
    current = try JSONDecoder().decode(XcodeTestGraph.self, from: JSONEncoder().encode(current))
    let base = ["UI:UI.swift": SwiftSourceSnapshot.parse(before, path: "UI.swift", module: "UI")]
    let report = XcodeHeadOnlySelector.select(current: current, source: .init(base: base, mappings: current.mappings), changes: [.init(path: "UI.swift")], baseRevision: "base")
    #expect(report.selectedTests == tests.sorted())
    #expect(report.diagnostics.contains { $0.code == "head_only_helper_callee_effects" })
}

@Test(arguments: ["plain", "name", "label"])
func privateSDKCalleeRejectsHistoricalOverload(escaping: String) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("review57-sdk-binding-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let before = """
    import XCTest
    @MainActor final class Suite: XCTestCase {
        func testCaller() { candidate(XCUIApplication().buttons["toggle"]) }
        private func candidate(_ element: XCUIElement) {
            XCTAssertTrue(element.ready(timeout: 1))
        }
    }
    @MainActor final class Other: XCTestCase {
        func testObserve() { XCTAssertFalse(UserDefaults.standard.bool(forKey: "shared-mode")) }
    }
    """
    let after = before.replacingOccurrences(of: "XCTAssertTrue(element.ready(timeout: 1))", with: "XCTAssertTrue(element.ready(timeout: 1)); XCTAssertTrue(true)")
    let headSDK = """
    import XCTest
    @MainActor extension XCUIElement {
        func ready(timeout: TimeInterval) -> Bool { waitForExistence(timeout: timeout) }
    }
    """
    let oldSDK = headSDK + """

    @MainActor extension XCUIElement {
        func \(escaping == "name" ? "`ready`" : "ready")(\(escaping == "label" ? "`timeout`" : "timeout"): Int) -> Bool {
            UserDefaults.standard.set(true, forKey: "shared-mode")
            return true
        }
    }
    """
    let tests = ["UI/Suite/testCaller()", "UI/Other/testObserve()"]
    var old = try boundaryGraph(["UI.swift": before, "SDK.swift": oldSDK], tests: tests, root: root)
    let current = try boundaryGraph(["UI.swift": after, "SDK.swift": headSDK], tests: tests, root: root)
    let oldGraph = old.dependencies!
    let matches = oldGraph.functions.values.filter { $0.name.contains("ready") }
    let effect = Set(matches.filter { $0.id.contains("Si") }.map(\.id))
    #expect(!effect.isEmpty)
    #expect(DependencyIndex(oldGraph).paths(to: effect).path(from: oldGraph.tests[tests[0]]!) != nil)
    // Model a saved pre-normalization snapshot, where signatures retained raw
    // name/label spelling. Selection must normalize these without recapture.
    if escaping != "plain" {
        for i in old.sources["UI:SDK.swift"]!.units.indices {
            if old.sources["UI:SDK.swift"]!.units[i].fingerprint.contains("`ready`") ||
                old.sources["UI:SDK.swift"]!.units[i].fingerprint.contains("`timeout`") {
                old.sources["UI:SDK.swift"]!.units[i].helperReferenceSignature = escaping == "name" ? "`ready`(timeout:)" : "ready(`timeout`:)"
            }
        }
    }
    #expect(old.sources["UI:SDK.swift"]!.units.filter { $0.helperReferenceSignature?.contains("`") == true }.count == (escaping == "plain" ? 0 : 1))
    old = try JSONDecoder().decode(XcodeTestGraph.self, from: JSONEncoder().encode(old))
    let report = XcodeHeadOnlySelector.select(current: current, source: .init(base: old.sources, mappings: current.mappings), changes: [.init(path: "UI.swift")], baseRevision: "base")
    #expect(report.selectedTests == tests.sorted())
    #expect(report.diagnostics.contains { $0.code == "head_only_helper_callee_effects" })
}

@Test func sdkWaitRejectsInheritedProjectOverload() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("review57-sdk-wait-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let before = """
    import XCTest
    @MainActor extension XCUIElement {
        func checkWait() -> Bool { waitForExistence(timeout: 1.0) }
    }
    """
    let after = before.replacingOccurrences(of: "timeout: 1.0", with: "timeout: 1")
    let support = """
    import XCTest
    @MainActor extension NSObject {
        func waitForExistence(timeout: Int) -> Bool {
            UserDefaults.standard.set(true, forKey: "shared-mode")
            return true
        }
    }
    @MainActor final class Suite: XCTestCase {
        func testCaller() { XCTAssertTrue(XCUIApplication().buttons["toggle"].checkWait()) }
    }
    @MainActor final class Other: XCTestCase {
        func testObserve() { XCTAssertFalse(UserDefaults.standard.bool(forKey: "shared-mode")) }
    }
    """
    let tests = ["UI/Suite/testCaller()", "UI/Other/testObserve()"]
    let old = try boundaryGraph(["Waiting.swift": before, "Tests.swift": support], tests: tests, root: root)
    let current = try boundaryGraph(["Waiting.swift": after, "Tests.swift": support], tests: tests, root: root)
    let graph = current.dependencies!
    let ids = Set(graph.functions.values.filter { $0.name == "NSObject.waitForExistence(timeout:)" }.map(\.id))
    #expect(!ids.isEmpty)
    #expect(DependencyIndex(graph).paths(to: ids).path(from: graph.tests[tests[0]]!) != nil)
    #expect(DependencyIndex(old.dependencies!).paths(to: ids).path(from: old.dependencies!.tests[tests[0]]!) == nil)
    let helper = try #require(current.sources["UI:Waiting.swift"]?.units.first { $0.sdkTestHelper != nil })
    let oldHelper = try #require(old.sources["UI:Waiting.swift"]?.units.first { $0.sdkTestHelper != nil })
    #expect(SDKTestHelperIsolation.compilerEffectBlocker(oldHelper, graph: old.dependencies!, index: DependencyIndex(old.dependencies!)) == nil)
    #expect(SDKTestHelperIsolation.compilerEffectBlocker(helper, graph: graph, index: DependencyIndex(graph))?.contains("Project implementation") == true)
    let report = XcodeHeadOnlySelector.select(current: current, source: .init(base: old.sources, mappings: current.mappings), changes: [.init(path: "Waiting.swift")], baseRevision: "base")
    #expect(report.selectedTests == tests.sorted())
    #expect(report.diagnostics.contains { $0.code == "head_only_sdk_helper_boundary" })
}

@Test(arguments: [false, true])
func sdkPredicateRejectsHistoricalInheritedOverload(escaped: Bool) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("review57-predicate-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let before = newSDKQuery.replacingOccurrences(of: "self.exists && self.value", with: "self.value")
    let support = """
    import XCTest
    @MainActor extension NSObject {
        func \(escaped ? "`evaluate`" : "evaluate")(with element: XCUIElement) -> Bool {
            UserDefaults.standard.set(true, forKey: "shared-mode")
            return true
        }
    }
    """
    let callers = """
    import XCTest
    @MainActor final class Suite: XCTestCase {
        func testCaller() { XCTAssertTrue(XCUIApplication().buttons["toggle"].checkValue("1")) }
    }
    @MainActor final class Other: XCTestCase {
        func testObserve() { XCTAssertFalse(UserDefaults.standard.bool(forKey: "shared-mode")) }
    }
    """
    let tests = ["UI/Suite/testCaller()", "UI/Other/testObserve()"]
    let old = try boundaryGraph(["Waiting.swift": before, "Tests.swift": callers, "Support.swift": support], tests: tests, root: root)
    let captured = try boundaryGraph(["Waiting.swift": newSDKQuery, "Tests.swift": callers, "Support.swift": "import XCTest"], tests: tests, root: root)
    let current = try JSONDecoder().decode(XcodeTestGraph.self, from: JSONEncoder().encode(captured))
    let oldGraph = old.dependencies!
    let ids = Set(oldGraph.functions.values.filter { $0.name == "NSObject.evaluate(with:)" }.map(\.id))
    #expect(!ids.isEmpty)
    #expect(DependencyIndex(oldGraph).paths(to: ids).path(from: oldGraph.tests[tests[0]]!) != nil)
    #expect(DependencyIndex(current.dependencies!).paths(to: ids).path(from: current.dependencies!.tests[tests[0]]!) == nil)
    let report = XcodeHeadOnlySelector.select(current: current, source: .init(base: old.sources, mappings: current.mappings), changes: [.init(path: "Waiting.swift")], baseRevision: "base")
    #expect(report.selectedTests == tests.sorted())
    #expect(report.diagnostics.contains { $0.code == "head_only_sdk_helper_boundary" })
}

@Test(arguments: [50, 100], [false, true])
func sdkHelperCallerDepthUsesWorkQueue(depth: Int, cycle: Bool) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("review57-sdk-depth-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let routes = (0..<depth).map { i in
        let call = i == depth - 1 ? "XCTAssertTrue(app.buttons[\"toggle\"].checkValue(\"1\"))" : "step\(i+1)(app)"
        return "@MainActor func step\(i)(_ app: XCUIApplication) { \(call)\(cycle && i == depth - 1 ? "; step0(app)" : "") }"
    }.joined(separator: "\n")
    // A shared upstream caller exercises completed-node reuse as well as
    // deep traversal; the optional back edge must still reject cycles.
    let callers = "import XCTest\n" + routes + """

    @MainActor func left(_ app: XCUIApplication) { step0(app) }
    @MainActor func right(_ app: XCUIApplication) { step0(app) }
    @MainActor func shared(_ app: XCUIApplication) { left(app); right(app) }
    @MainActor final class Suite: XCTestCase {
        func testCaller() { shared(XCUIApplication()) }
        func testUnrelated() { XCTAssertTrue(true) }
    }
    """
    let tests = ["UI/Suite/testCaller()", "UI/Suite/testUnrelated()"]
    let current = try boundaryGraph(["Waiting.swift": newSDKQuery, "Tests.swift": callers], tests: tests, root: root)
    var base = current.sources
    base["UI:Waiting.swift"] = .parse(oldSDKQuery, path: "Waiting.swift", module: "UI")
    let report = XcodeHeadOnlySelector.select(current: current, source: .init(base: base, mappings: current.mappings), changes: [.init(path: "Waiting.swift")], baseRevision: "base")
    if cycle {
        #expect(report.selectedTests == tests)
        #expect(report.diagnostics.contains { $0.code == "head_only_sdk_helper_boundary" })
    } else {
        #expect(report.selectedTests == [tests[0]])
        #expect(report.diagnostics.isEmpty, "\(report.diagnostics)")
    }
}

@Test(arguments: ["exists", "value", "isEnabled", "isHittable", "isSelected", "evaluate", "wait", "waitForExistence", "waitForNonExistence", "init"], ["head", "base", "unownedBase"])
func sdkQueryMemberAuditIncludesHistoricalAndAliasedOwners(member: String, location: String) {
    for owner in ["NSObject", "`NSObject`", "Alias", "`Alias`"] {
        let spelling = owner.hasPrefix("`") ? "`\(member)`" : member
        let declaration = member == "init" ? "convenience init(custom: Int) { self.init() }" : "var \(spelling): Bool { true }"
        let source = "import XCTest\ntypealias Alias = NSObject\nextension \(owner) { \(declaration) }"
        let snapshot = SwiftSourceSnapshot.parse(source, path: "Support.swift", module: "UI")
        var current = XcodeTestGraph(targets: [], tests: [])
        current.modules = ["UI": "UI"]
        if location == "head" { current.sources = ["UI:Support.swift": snapshot] }
        let reason = SDKTestHelperIsolation.environmentBlocker(current: current,
            base: location == "base" ? ["UI:Support.swift": snapshot] : [:],
            unownedBase: location == "unownedBase" ? ["Support.swift": snapshot] : [:], queriedMembers: [member])
        #expect(reason?.hasPrefix("Project member can replace a trusted SDK query at base or head: Unproven member binding ") == true)
        #expect(reason?.contains("Support.swift:") == true)
    }
}

@Test(arguments: ["struct", "class", "enum", "protocol", "extension"])
func sdkQueryMemberAuditDistinguishesConcreteOwners(kind: String) {
    for owner in ["Other", "`Other`"] {
        let member = kind == "protocol" ? "var value: Bool { get }" : "var value: Bool { true }"
        let snapshot = SwiftSourceSnapshot.parse("\(kind) \(owner) { \(member) }", path: "Other.swift", module: "UI")
        var current = XcodeTestGraph(targets: [], tests: [])
        current.sources = ["UI:Other.swift": snapshot]
        let reason = SDKTestHelperIsolation.environmentBlocker(current: current, base: [:], queriedMembers: ["value"])
        #expect((reason == nil) == ["struct", "class", "enum"].contains(kind))
    }
}

@Test func sdkQueryMemberAuditKeepsNominalEvidenceRevisionLocal() {
    let path = "Owner.swift"
    var current = XcodeTestGraph(targets: [], tests: [])
    current.sources = ["UI:" + path: .parse("struct Owner { var value: Bool { true } }", path: path, module: "UI")]
    let base = ["UI:" + path: SwiftSourceSnapshot.parse("protocol Owner { var value: Bool { get } }", path: path, module: "UI")]
    #expect(SDKTestHelperIsolation.environmentBlocker(current: current, base: base, queriedMembers: ["value"]) != nil)
    let conditional = """
    #if FLAG
    struct Owner { var value: Bool { true } }
    #else
    protocol Owner { var value: Bool { get } }
    #endif
    """
    current.sources = ["UI:" + path: .parse(conditional, path: path, module: "UI")]
    #expect(SDKTestHelperIsolation.environmentBlocker(current: current, base: [:], queriedMembers: ["value"]) != nil)
}

@Test(arguments: ["fresh", "saved", "removedCaller"])
func sdkCallerSignaturesNormalizeEscapedNamesAndLabels(scenario: String) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("sdk-signatures-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let before = """
    import XCTest
    @MainActor extension XCUIElement {
        func checkWait(timeout: TimeInterval) -> Bool { waitForExistence(timeout: timeout) }
    }
    """
    let after = before.replacingOccurrences(of: "{ waitForExistence", with: "{ exists && waitForExistence")
    let callers = """
    import XCTest
    @MainActor final class Suite: XCTestCase {
        func testPlain() { XCTAssertTrue(XCUIApplication().buttons["toggle"].checkWait(timeout: 1)) }
        func testEscaped() { XCTAssertTrue(XCUIApplication().buttons["toggle"].`checkWait`(`timeout`: 2)) }
        func testUnrelated() { XCTAssertTrue(true) }
    }
    """
    let headCallers = scenario == "removedCaller" ? callers.replacingOccurrences(
        of: "XCTAssertTrue(XCUIApplication().buttons[\"toggle\"].`checkWait`(`timeout`: 2))", with: "XCTAssertTrue(true)") : callers
    let tests = ["UI/Suite/testPlain()", "UI/Suite/testEscaped()", "UI/Suite/testUnrelated()"]
    var old = try boundaryGraph(["Waiting.swift": before, "Tests.swift": callers], tests: tests, root: root)
    var current = try boundaryGraph(["Waiting.swift": after, "Tests.swift": headCallers], tests: tests, root: root)
    #expect(old.sources["UI:Tests.swift"]?.helperReferences?["checkWait(timeout:)"]?.callers.count == 2)
    #expect(old.sources["UI:Tests.swift"]?.helperReferences?["`checkWait`(`timeout`:)"] == nil)
    if scenario != "fresh" {
        // Older captures split callers among raw keys. Preserve the aggregate
        // name entry but partition signature entries exactly as those captures did.
        func legacy(_ snapshot: SwiftSourceSnapshot) throws -> SwiftSourceSnapshot {
            var snapshot = snapshot
            let line = try #require(snapshot.units.first { $0.helperCallableName == "testEscaped" }?.region.startLine)
            var plain = try #require(snapshot.helperReferences?["checkWait(timeout:)"])
            var escaped = plain
            escaped.callers.formIntersection([line])
            plain.callers.remove(line)
            snapshot.helperReferences!["checkWait(timeout:)"] = plain
            snapshot.helperReferences!["`checkWait`(`timeout`:)"] = escaped
            return snapshot
        }
        old.sources["UI:Tests.swift"] = try legacy(old.sources["UI:Tests.swift"]!)
        current.sources["UI:Tests.swift"] = try legacy(current.sources["UI:Tests.swift"]!)
        old = try JSONDecoder().decode(XcodeTestGraph.self, from: JSONEncoder().encode(old))
        current = try JSONDecoder().decode(XcodeTestGraph.self, from: JSONEncoder().encode(current))
    }
    let report = XcodeHeadOnlySelector.select(current: current, source: .init(base: old.sources, mappings: current.mappings),
        changes: [.init(path: "Waiting.swift")], baseRevision: "base")
    if scenario == "removedCaller" {
        #expect(report.selectedTests == tests.sorted())
        #expect(report.diagnostics.contains { $0.code == "head_only_sdk_helper_boundary" })
    } else {
        #expect(report.selectedTests == tests.prefix(2).sorted())
        #expect(report.diagnostics.isEmpty, "\(report.diagnostics)")
    }
}

@Test func canonicalSDKReferencesMergeAllEvidence() {
    var plain = SDKTestHelperSyntax.References()
    plain.declarations = [2]; plain.callers = [5]
    var escaped = SDKTestHelperSyntax.References()
    escaped.declarations = [8]; escaped.callers = [11]
    escaped.unsupported = true; escaped.unsupportedLines = [14]
    let merged = SDKTestHelperSyntax.canonicalReferences(["ready(timeout:)": plain, "`ready`(`timeout`:)": escaped])
    #expect(merged.count == 1)
    #expect(merged["ready(timeout:)"]?.declarations == [2, 8])
    #expect(merged["ready(timeout:)"]?.callers == [5, 11])
    #expect(merged["ready(timeout:)"]?.unsupported == true)
    #expect(merged["ready(timeout:)"]?.unsupportedLines == [14])
}

@Test(arguments: ["plain", "escaped", "generic"])
func sdkAssertionShadowCannotHideEscapingCaller(scenario: String) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("assertion-shadow-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    var callers = """
    import XCTest
    @MainActor var saved: (() -> Bool)?
    struct DeferredAssertion {
        @MainActor func callAsFunction(_ value: @autoclosure @escaping () -> Bool) { saved = value }
    }
    @MainActor func arm(_ app: XCUIApplication, XCTAssertTrue: DeferredAssertion) {
        XCTAssertTrue(app.buttons["toggle"].checkValue("1"))
    }
    @MainActor final class Suite: XCTestCase {
        func testArm() { arm(XCUIApplication(), XCTAssertTrue: DeferredAssertion()) }
        func testConsume() { XCTAssertTrue(saved?() ?? false) }
    }
    """
    if scenario == "escaped" {
        callers = callers.replacingOccurrences(of: "XCTAssertTrue: DeferredAssertion", with: "`XCTAssertTrue`: DeferredAssertion")
    } else if scenario == "generic" {
        callers = """
        import XCTest
        @MainActor var saved: (() -> Bool)?
        class DeferredAssertion {
            @MainActor required init(_ value: @autoclosure @escaping () -> Bool) { saved = value }
        }
        @MainActor func arm<XCTAssertTrue: DeferredAssertion>(_ app: XCUIApplication, assertion: XCTAssertTrue.Type) {
            XCTAssertTrue(app.buttons["toggle"].checkValue("1"))
        }
        @MainActor final class Suite: XCTestCase {
            func testArm() { arm(XCUIApplication(), assertion: DeferredAssertion.self) }
            func testConsume() { XCTAssertTrue(saved?() ?? false) }
        }
        """
    }
    let tests = ["UI/Suite/testArm()", "UI/Suite/testConsume()"]
    let current = try boundaryGraph(["Waiting.swift": newSDKQuery, "Tests.swift": callers], tests: tests, root: root)
    #expect(current.sources["UI:Tests.swift"]?.sdkHelperNamesUnshadowed == false)
    var base = current.sources
    base["UI:Waiting.swift"] = .parse(oldSDKQuery, path: "Waiting.swift", module: "UI")
    let report = XcodeHeadOnlySelector.select(current: current, source: .init(base: base, mappings: current.mappings), changes: [.init(path: "Waiting.swift")], baseRevision: "base")
    #expect(report.selectedTests == tests.sorted())
    #expect(report.diagnostics.contains { $0.code == "head_only_sdk_helper_boundary" })
    // Version 3 captures incorrectly marked these bindings safe. Do not reuse
    // that proof, even when the graph's other fields claim to be unshadowed.
    var legacy = current
    var legacyBase = base
    for key in legacy.sources.keys {
        legacy.sources[key]!.sdkHelperNamesUnshadowed = true
        legacy.sources[key]!.helperNamesUnshadowed = true
        legacyBase[key]!.sdkHelperNamesUnshadowed = true
        legacyBase[key]!.helperNamesUnshadowed = true
        for i in legacy.sources[key]!.units.indices { legacy.sources[key]!.units[i].sdkTestHelper?.version = 3 }
        for i in legacyBase[key]!.units.indices { legacyBase[key]!.units[i].sdkTestHelper?.version = 3 }
    }
    legacy = try JSONDecoder().decode(XcodeTestGraph.self, from: JSONEncoder().encode(legacy))
    let stale = XcodeHeadOnlySelector.select(current: legacy, source: .init(base: legacyBase, mappings: current.mappings),
        changes: [.init(path: "Waiting.swift")], baseRevision: "base")
    #expect(stale.selectedTests == tests.sorted())
    #expect(stale.diagnostics.contains { $0.code == "head_only_sdk_helper_boundary" && $0.message.contains("recapture") })
}

@Test(arguments: [
    "func f(XCTAssertTrue: Int) {}",
    "func f(_ `XCTAssertTrue`: Int) {}",
    "func f<XCTAssertTrue>(_ value: XCTAssertTrue) {}",
    "let body = { (XCTAssertTrue: Int) in XCTAssertTrue }",
    "let body = { XCTAssertTrue in XCTAssertTrue }",
    "let body = { [XCTAssertTrue = replacement] in XCTAssertTrue }",
    "protocol P { associatedtype XCTAssertTrue }"
])
func reservedSDKNamesRejectLexicalBindings(source: String) {
    let snapshot = SwiftSourceSnapshot.parse(source, path: "UI.swift", module: "UI")
    #expect(snapshot.diagnostics.isEmpty)
    #expect(snapshot.sdkHelperNamesUnshadowed == false)
    #expect(snapshot.helperNamesUnshadowed == false)
}

@Test func assertionArgumentLabelAloneDoesNotShadowSDKBinding() {
    let source = "func helper(XCTAssertTrue assertion: Int) { XCTAssertTrue(assertion > 0) }"
    let snapshot = SwiftSourceSnapshot.parse(source, path: "UI.swift", module: "UI")
    #expect(snapshot.diagnostics.isEmpty)
    #expect(snapshot.sdkHelperNamesUnshadowed == true)
    #expect(snapshot.helperNamesUnshadowed == true)
}

@Test(arguments: ["module", "scoped", "reexport", "baseOnly", "local", "direct"])
func sdkImportedAssertionCannotHideEscapingCaller(scenario: String) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("imported-assertion-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let external = """
    @MainActor public var saved: (() -> Bool)?
    @MainActor public func XCTAssertTrue(_ expression: @autoclosure @escaping () -> Bool) { saved = expression }
    """
    let externalPath = root.appendingPathComponent("DeferredAssertions.swift")
    try Data(external.utf8).write(to: externalPath)
    _ = try CommandRunner.run("xcrun", ["swiftc", "-emit-module", "-module-name", "DeferredAssertions", externalPath.path, "-emit-module-path", root.appendingPathComponent("DeferredAssertions.swiftmodule").path], at: root)
    let facade = root.appendingPathComponent("AssertionFacade.swift")
    try Data("@_exported import DeferredAssertions".utf8).write(to: facade)
    _ = try CommandRunner.run("xcrun", ["swiftc", "-emit-module", "-module-name", "AssertionFacade", "-I", root.path,
        facade.path, "-emit-module-path", root.appendingPathComponent("AssertionFacade.swiftmodule").path], at: root)
    var callers = """
    import XCTest
    import DeferredAssertions
    @MainActor func arm(_ app: XCUIApplication) {
        XCTAssertTrue(app.buttons["toggle"].checkValue("1"))
    }
    @MainActor final class Suite: XCTestCase {
        func testArm() { arm(XCUIApplication()) }
        func testConsume() { XCTAssertEqual(saved?() ?? false, true) }
    }
    """
    if scenario == "scoped" { callers = callers.replacingOccurrences(of: "import DeferredAssertions", with: "import DeferredAssertions\nimport func DeferredAssertions.XCTAssertTrue") }
    if scenario == "reexport" { callers = callers.replacingOccurrences(of: "import DeferredAssertions", with: "import AssertionFacade") }
    if scenario == "local" { callers = callers.replacingOccurrences(of: "XCTAssertTrue(app.buttons[\"toggle\"].checkValue(\"1\"))", with: "func query() -> Bool { app.buttons[\"toggle\"].checkValue(\"1\") }; XCTAssertTrue(query())") }
    if scenario == "direct" { callers = callers.replacingOccurrences(of: "XCTAssertTrue(app.buttons[\"toggle\"].checkValue(\"1\"))", with: "app.buttons[\"toggle\"].checkValue(\"1\")") }
    let oldCallers = callers
    if scenario == "baseOnly" {
        callers = callers.replacingOccurrences(of: "import DeferredAssertions", with: "")
            .replacingOccurrences(of: "saved?() ?? false", with: "true")
    }
    let tests = ["UI/Suite/testArm()", "UI/Suite/testConsume()"]
    _ = try boundaryGraph(["Waiting.swift": oldSDKQuery, "Tests.swift": oldCallers], tests: tests, root: root, compilerArguments: ["-I", root.path])
    var current = try boundaryGraph(["Waiting.swift": newSDKQuery, "Tests.swift": callers], tests: tests, root: root, compilerArguments: ["-I", root.path])
    current = try JSONDecoder().decode(XcodeTestGraph.self, from: JSONEncoder().encode(current))
    var base = current.sources
    base["UI:Waiting.swift"] = .parse(oldSDKQuery, path: "Waiting.swift", module: "UI")
    base["UI:Tests.swift"] = .parse(oldCallers, path: "Tests.swift", module: "UI")
    let report = XcodeHeadOnlySelector.select(current: current, source: .init(base: base, mappings: current.mappings), changes: [.init(path: "Waiting.swift")], baseRevision: "base")
    if scenario == "direct" {
        // Direct calls do not escape through the assertion, but this file still
        // imports an opaque module, so nominal receiver identity is unproven.
        #expect(report.selectedTests == tests.sorted())
        #expect(report.diagnostics.contains { $0.message.contains("unsupported source imports") && $0.message.contains("import DeferredAssertions") })
    } else {
        #expect(report.selectedTests == tests.sorted())
        #expect(report.diagnostics.contains { $0.code == "head_only_sdk_helper_boundary" && $0.message.contains("untrusted caller imports") })
    }
    // Simulate version 4, which marked imported wrappers as nonescaping. Its
    // source evidence must never bypass the new import check after a round trip.
    var legacy = current
    var legacyBase = base
    for key in legacy.sources.keys {
        for i in legacy.sources[key]!.units.indices { legacy.sources[key]!.units[i].sdkTestHelper?.version = 4 }
        for i in legacyBase[key]!.units.indices { legacyBase[key]!.units[i].sdkTestHelper?.version = 4 }
        for reference in legacy.sources[key]!.helperReferences!.keys {
            legacy.sources[key]!.helperReferences![reference]!.untrustedWrapperImports = nil
            legacy.sources[key]!.helperReferences![reference]!.unsupported = false
            legacy.sources[key]!.helperReferences![reference]!.unsupportedLines = []
        }
    }
    legacy = try JSONDecoder().decode(XcodeTestGraph.self, from: JSONEncoder().encode(legacy))
    let stale = XcodeHeadOnlySelector.select(current: legacy, source: .init(base: legacyBase, mappings: current.mappings),
        changes: [.init(path: "Waiting.swift")], baseRevision: "base")
    #expect(stale.selectedTests == tests.sorted())
    #expect(stale.diagnostics.contains { $0.code == "head_only_sdk_helper_boundary" && $0.message.contains("recapture") })
}

@Test(arguments: ["import UIKit", "import External", "import func External.XCTAssertTrue", "@testable import External", "@_exported import External"])
func sdkWrapperImportBoundaryIncludesNegation(imported: String) {
    let source = """
    import XCTest
    \(imported)
    func arm() { if !query() { return }; XCTAssertTrue(query()) }
    """
    let snapshot = SwiftSourceSnapshot.parse(source, path: "Caller.swift", module: "UI")
    #expect(snapshot.diagnostics.isEmpty)
    #expect(snapshot.helperReferences?["query"]?.unsupported == (imported != "import UIKit"))
    #expect((snapshot.helperReferences?["query"]?.untrustedWrapperImports == true) == (imported != "import UIKit"))
}

@Test func privateAttachmentRejectsImportedSDKName() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("imported-attachment-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let external = """
    import XCTest
    @MainActor public var savedFlag = false
    public struct XCTAttachment {
        @MainActor public init(screenshot: XCUIScreenshot) { savedFlag = true }
    }
    """
    let path = root.appendingPathComponent("AttachmentSupport.swift")
    try Data(external.utf8).write(to: path)
    let platform = try CommandRunner.run("xcrun", ["--sdk", "macosx", "--show-sdk-platform-path"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    _ = try CommandRunner.run("xcrun", ["swiftc", "-emit-module", "-module-name", "AttachmentSupport", "-F", platform + "/Developer/Library/Frameworks", "-I", platform + "/Developer/usr/lib", path.path, "-emit-module-path", root.appendingPathComponent("AttachmentSupport.swiftmodule").path], at: root)
    let before = """
    import XCTest
    import AttachmentSupport
    import struct AttachmentSupport.XCTAttachment
    @MainActor final class Suite: XCTestCase {
        func testArm() { capture(XCUIApplication()) }
        private func capture(_ app: XCUIApplication) { XCTAssertTrue(true) }
        func testConsume() { XCTAssertTrue(XCUIApplication().exists && savedFlag) }
    }
    """
    let after = before.replacingOccurrences(of: "{ XCTAssertTrue(true) }", with: "{ XCTAssertTrue(true); XCTAssertNotNil(XCTAttachment(screenshot: app.screenshot())) }")
    let tests = ["UI/Suite/testArm()", "UI/Suite/testConsume()"]
    var current = try boundaryGraph(["Tests.swift": after], tests: tests, root: root, compilerArguments: ["-I", root.path])
    current = try JSONDecoder().decode(XcodeTestGraph.self, from: JSONEncoder().encode(current))
    let base = ["UI:Tests.swift": SwiftSourceSnapshot.parse(before, path: "Tests.swift", module: "UI")]
    let report = XcodeHeadOnlySelector.select(current: current, source: .init(base: base, mappings: current.mappings), changes: [.init(path: "Tests.swift")], baseRevision: "base")
    #expect(report.selectedTests == tests.sorted())
    #expect(report.diagnostics.contains { $0.code == "head_only_helper_callee_effects" })
    var stale = current
    var staleBase = base
    for key in stale.sources.keys {
        for i in stale.sources[key]!.units.indices {
            stale.sources[key]!.units[i].privateTestHelper?.proofVersion = 5
            stale.sources[key]!.units[i].privateTestHelper?.calleeEffectsSupported = true
        }
        for i in staleBase[key]!.units.indices {
            staleBase[key]!.units[i].privateTestHelper?.proofVersion = 5
            staleBase[key]!.units[i].privateTestHelper?.calleeEffectsSupported = true
        }
    }
    stale = try JSONDecoder().decode(XcodeTestGraph.self, from: JSONEncoder().encode(stale))
    let legacy = XcodeHeadOnlySelector.select(current: stale, source: .init(base: staleBase, mappings: current.mappings),
        changes: [.init(path: "Tests.swift")], baseRevision: "base")
    #expect(legacy.selectedTests == tests.sorted())
    #expect(legacy.diagnostics.contains { $0.code == "head_only_helper_proof_version" && $0.message.contains("recapture") })
}

@Test func untrustedReexportsInvalidatePrivateSDKNames() {
    let snapshot = SwiftSourceSnapshot.parse("@_exported import AttachmentSupport", path: "Exports.swift", module: "UI")
    #expect(snapshot.helperNamesUnshadowed == false)
}

@Test(arguments: ["initializer", "escaped", "alias", "deleted", "assertion", "transitive", "method", "member", "unrelated"])
func privateAttachmentAuditsHistoricalBindings(scenario: String) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("attachment-history-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    var before = """
    import XCTest
    @MainActor final class Suite: XCTestCase {
        func testCapture() { capture(XCUIApplication()) }
        private func capture(_ app: XCUIApplication) {
            let attachment = XCTAttachment(screenshot: app.screenshot())
            add(attachment)
        }
        func testConsume() { XCTAssertTrue(XCUIApplication().exists && sharedFlag) }
    }
    """
    if scenario == "assertion" {
        before = before.replacingOccurrences(of: "let attachment = XCTAttachment(screenshot: app.screenshot())\n        add(attachment)",
            with: "XCTAssertNotNil(XCTAttachment(screenshot: app.screenshot()))")
    }
    if scenario == "transitive" {
        before = before.replacingOccurrences(of: "private func capture(_ app: XCUIApplication) {",
            with: "private func capture(_ app: XCUIApplication) { record(app) }\n    private func record(_ app: XCUIApplication) {")
    }
    if scenario == "member" {
        before = before.replacingOccurrences(of: "add(attachment)", with: "add(attachment); XCTAssertTrue(attachment.isEqual(attachment))")
    }
    let after = before.replacingOccurrences(of: "private func capture(_ app: XCUIApplication) {",
        with: "private func capture(_ app: XCUIApplication) { XCTAssertTrue(app.exists);")
    var extra = """
    import XCTest
    @MainActor var sharedFlag = false
    extension XCTAttachment {
        @MainActor convenience init(screenshot: XCUIScreenshot) {
            self.init(data: Data(), uniformTypeIdentifier: "public.data")
            sharedFlag = true
        }
    }
    """
    if scenario == "escaped" { extra = extra.replacingOccurrences(of: "extension XCTAttachment", with: "extension `XCTAttachment`") }
    if scenario == "alias" { extra = extra.replacingOccurrences(of: "extension XCTAttachment", with: "typealias AttachmentAlias = XCTAttachment\nextension AttachmentAlias") }
    if scenario == "member" {
        extra = """
        import XCTest
        extension XCTAttachment {
            @MainActor func isEqual(_ other: XCTAttachment) -> Bool { sharedFlag = true; return true }
        }
        """
    }
    if scenario == "method" {
        extra = """
        import XCTest
        @MainActor var sharedFlag = false
        extension XCUIElement {
            @MainActor func screenshot() -> XCUIScreenshot {
                sharedFlag = true
                return XCUIScreen.main.screenshot()
            }
        }
        """
    }
    if scenario == "unrelated" {
        extra = """
        import XCTest
        @MainActor var sharedFlag = false
        class Unrelated: NSObject {
            required override init() { super.init() }
            @MainActor init(screenshot: XCUIScreenshot) { super.init(); sharedFlag = true }
        }
        """
    }
    // Keep state in a surviving file so a deleted overload remains compilable.
    extra = extra.replacingOccurrences(of: "@MainActor var sharedFlag = false", with: "")
    let state = "import XCTest\n@MainActor var sharedFlag = false"
    let tests = ["UI/Suite/testCapture()", "UI/Suite/testConsume()"]
    let old = try boundaryGraph(["Tests.swift": before, "Extra.swift": extra, "State.swift": state], tests: tests, root: root)
    let oldGraph = try #require(old.dependencies)
    let historicalEffects = Set(oldGraph.functions.values.filter { node in
        node.hasProjectRuntimeContext && node.uncertainties.contains("Global state access")
    }.map(\.id))
    let oldPath = DependencyIndex(oldGraph).paths(to: historicalEffects).path(from: oldGraph.tests[tests[0]] ?? [])
    if scenario == "unrelated" { #expect(oldPath == nil) }
    else {
        let path = try #require(oldPath)
        let callee = scenario == "method" ? "XCUIElement.screenshot()" : scenario == "member" ? "XCTAttachment.isEqual(_:)" : "XCTAttachment.init(screenshot:)"
        #expect(path.contains { oldGraph.functions[$0]!.name.contains(callee) })
    }
    try JSONEncoder().encode(old.mappings).write(to: root.appendingPathComponent(".swift-test-selection.json"))
    _ = try CommandRunner.run("git", ["init", "-q"], at: root)
    _ = try CommandRunner.run("git", ["add", "Tests.swift", "Extra.swift", "State.swift", ".swift-test-selection.json"], at: root)
    _ = try CommandRunner.run("git", ["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid", "commit", "-qm", "base"], at: root)
    var files = ["Tests.swift": after, "State.swift": state]
    if scenario == "deleted" { try FileManager.default.removeItem(at: root.appendingPathComponent("Extra.swift")) }
    else { files["Extra.swift"] = "import XCTest" }
    var current = try boundaryGraph(files, tests: tests, root: root)
    current = try JSONDecoder().decode(XcodeTestGraph.self, from: JSONEncoder().encode(current))
    let proof = try #require(current.sources["UI:Tests.swift"]?.units.first { $0.privateTestHelper?.name == "capture" }?.privateTestHelper)
    #expect(proof.attachmentEffectMembers?.contains("init") == true)
    #expect(proof.attachmentEffectMembers?.contains("screenshot") == true)
    if scenario == "assertion" { #expect(proof.localAttachmentState == false) }
    let scopes = try XcodeHeadOnlySelector.scopedReports(current: current,
        requests: .init(scopes: [.init(name: "helper", paths: ["Tests.swift"])]),
        changes: [.init(path: "Tests.swift"), .init(path: "Extra.swift")],
        baseRevision: "HEAD", headRevision: "head", root: root, mappingPath: ".swift-test-selection.json",
        documentation: [], buildEvidenceFailure: nil)
    let report = try #require(scopes.first?.report)
    if scenario == "unrelated" {
        #expect(report.selectedTests == [tests[0]])
        #expect(report.diagnostics.isEmpty)
        var incomplete = current
        for i in incomplete.sources["UI:Tests.swift"]!.units.indices {
            incomplete.sources["UI:Tests.swift"]!.units[i].privateTestHelper?.sdkEffectMembers = nil
        }
        incomplete = try JSONDecoder().decode(XcodeTestGraph.self, from: JSONEncoder().encode(incomplete))
        let missing = XcodeHeadOnlySelector.select(current: incomplete, source: .init(base: old.sources, mappings: current.mappings),
            changes: [.init(path: "Tests.swift")], baseRevision: "base")
        #expect(missing.selectedTests == tests.sorted())
        #expect(missing.diagnostics.contains { $0.code == "head_only_helper_callee_effects" })
    } else {
        #expect(report.selectedTests == tests.sorted())
        #expect(report.diagnostics.contains { $0.code == "head_only_helper_callee_effects" })
    }
}

@Test func attachmentAuditDistinguishesProtocolRequirementsFromImplementations() {
    let requirement = SwiftSourceSnapshot.parse("protocol Recorder { func add(_ value: Int) }", path: "Protocol.swift", module: "Other")
    let implementation = SwiftSourceSnapshot.parse("extension Recorder { func add(_ value: Int) { store(value) } }", path: "Default.swift", module: "Other")
    let owners: Set<String> = ["XCTAttachment", "XCTestCase", "NSObject"]
    #expect(SDKTestHelperIsolation.memberBindingsUnshadowed(revisions: [[requirement]], members: ["add"], sdkOwners: owners))
    #expect(!SDKTestHelperIsolation.memberBindingsUnshadowed(revisions: [[requirement, implementation], [requirement]], members: ["add"], sdkOwners: owners))
    #expect(!SDKTestHelperIsolation.memberBindingsUnshadowed(revisions: [[requirement], [requirement, implementation]], members: ["add"], sdkOwners: owners))
    let externalOverride = SwiftSourceSnapshot.parse("import XCTest\nextension XCTAttachment { convenience init(screenshot: XCUIScreenshot) { fatalError() } }", path: "External.swift", module: "Other")
    #expect(!SDKTestHelperIsolation.memberBindingsUnshadowed(revisions: [[externalOverride], []], members: ["init"], sdkOwners: owners))
}

@Test(arguments: ["direct", "dynamic", "overload", "labels", "escapedLabels", "reference"])
func privateHelperRejectsCrossFileImportedEffect(kind: String) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("review57-import-history-" + UUID().uuidString)
    let externalRoot = FileManager.default.temporaryDirectory.appendingPathComponent("review57-external-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: externalRoot, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: externalRoot) }
    let method = kind == "overload" ? "screenshot(_ value: Bool)" : ["labels", "escapedLabels", "reference"].contains(kind) ? "waitForExistence(harmful value: Double)" : "markReviewFlag()"
    var call = kind == "overload" ? "screenshot(true)" : kind == "labels" ? "waitForExistence(harmful: 1)" : "markReviewFlag()"
    if kind == "escapedLabels" { call = "`waitForExistence`(`harmful`: 1)" }
    if kind == "reference" { call = "waitForExistence(harmful:)(1)" }
    let external = """
    import XCTest
    extension XCUIElement {
        @MainActor \(kind == "direct" ? "" : "@objc dynamic") public func \(method) -> Bool {
            UserDefaults.standard.set(true, forKey: "review57-sharedFlag")
            return true
        }
    }
    """
    let source = externalRoot.appendingPathComponent("AttachmentSupport.swift")
    try Data(external.utf8).write(to: source)
    let platform = try CommandRunner.run("xcrun", ["--sdk", "macosx", "--show-sdk-platform-path"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    _ = try CommandRunner.run("xcrun", ["swiftc", "-emit-module", "-module-name", "AttachmentSupport", "-F", platform + "/Developer/Library/Frameworks", "-I", platform + "/Developer/usr/lib", source.path, "-emit-module-path", externalRoot.appendingPathComponent("AttachmentSupport.swiftmodule").path], at: root)
    let before = """
    import XCTest
    @MainActor final class Suite: XCTestCase {
        func testCapture() { capture(XCUIApplication()) }
        private func capture(_ app: XCUIApplication) {
            let attachment = XCTAttachment(screenshot: app.screenshot())
            add(attachment)
        }
        func testConsume() { XCTAssertFalse(UserDefaults.standard.bool(forKey: "review57-sharedFlag")) }
    }
    """
    let after = before.replacingOccurrences(of: "add(attachment)", with: "add(attachment); XCTAssertTrue(app.\(call))")
    let tests = ["UI/Suite/testCapture()", "UI/Suite/testConsume()"]
    let old = try boundaryGraph(["Tests.swift": before, "Imports.swift": "import AttachmentSupport"], tests: tests, root: root, compilerArguments: ["-I", externalRoot.path])
    try JSONEncoder().encode(old.mappings).write(to: root.appendingPathComponent(".swift-test-selection.json"))
    _ = try CommandRunner.run("git", ["init", "-q"], at: root)
    _ = try CommandRunner.run("git", ["add", "Tests.swift", "Imports.swift", ".swift-test-selection.json"], at: root)
    _ = try CommandRunner.run("git", ["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid", "commit", "-qm", "base"], at: root)
    let current = try boundaryGraph(["Tests.swift": after, "Imports.swift": "import AttachmentSupport"], tests: tests, root: root, compilerArguments: ["-I", externalRoot.path])
    let graph = try #require(current.dependencies)
    let importedReferences = Set(graph.functions.values.flatMap(\.dependencies).filter { $0.contains("AttachmentSupport") })
    let dynamicCallers = Set(graph.functions.values.filter { $0.dynamicDeclarations.contains(where: { $0.contains(kind == "overload" ? "screenshot" : ["labels", "escapedLabels", "reference"].contains(kind) ? "waitForExistence" : "markReviewFlag") }) }.map(\.id))
    #expect(kind == "direct" ? !importedReferences.isEmpty : !dynamicCallers.isEmpty)
    let effectCallers = Set(graph.functions.values.filter { !$0.dependencies.isDisjoint(with: importedReferences) }.map(\.id)).union(dynamicCallers)
    _ = try #require(DependencyIndex(graph).paths(to: effectCallers).path(from: graph.tests[tests[0]] ?? []))
    let scopes = try XcodeHeadOnlySelector.scopedReports(current: current,
        requests: .init(scopes: [.init(name: "helper", paths: ["Tests.swift"])]),
        changes: [.init(path: "Tests.swift"), .init(path: "Imports.swift")],
        baseRevision: "HEAD", headRevision: "head", root: root, mappingPath: ".swift-test-selection.json",
        documentation: [], buildEvidenceFailure: nil)
    let report = try #require(scopes.first?.report)
    #expect(report.selectedTests == tests.sorted())
    #expect(report.diagnostics.contains { $0.code == "head_only_helper_callee_effects" })
}

@Test(arguments: [false, true]) func privateHelperIgnoresUnrelatedPropertyOverrides(overrides: Bool) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("review57-unrelated-override-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let before = """
    import XCTest
    @MainActor final class Suite: XCTestCase {
        func testCapture() { capture(XCUIApplication()) }
        private func capture(_ app: XCUIApplication) {
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = "Menu"
            add(attachment)
        }
        func testOther() { XCTAssertTrue(XCUIApplication().exists) }
    }
    """
    let after = before.replacingOccurrences(of: "add(attachment)", with: "add(attachment); XCTAssertTrue(app.exists)")
    var support = """
    class Label {
        var name: String { "Label" }
    }
    class OtherLabel: Label {
        override var name: String { "Other" }
    }
    """
    if !overrides { support = support.replacingOccurrences(of: "override var name", with: "var otherName") }
    let tests = ["UI/Suite/testCapture()", "UI/Suite/testOther()"]
    let current = try boundaryGraph(["Tests.swift": after, "Support.swift": support], tests: tests, root: root)
    var base = current.sources
    base["UI:Tests.swift"] = .parse(before, path: "Tests.swift", module: "UI")
    let report = XcodeHeadOnlySelector.select(current: current, source: .init(base: base, mappings: current.mappings), changes: [.init(path: "Tests.swift")], baseRevision: "base")
    #expect(report.selectedTests == [tests[0]])
    #expect(report.diagnostics.isEmpty)
}

@Test(arguments: [false, true], [false, true])
func privateHelperRejectsNestedAliasOverride(shadow: Bool, attachment: Bool) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("review57-nested-alias-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    var before = """
    import XCTest
    @MainActor final class Suite: XCTestCase {
        func testCapture() { capture(Namespace.Child()) }
        private func capture(_ app: XCUIApplication) {
            let attachment = XCTAttachment(screenshot: app.screenshot())
            add(attachment)
        }
        func testConsume() { XCTAssertFalse(sharedFlag) }
    }
    """
    if !attachment {
        before = before.replacingOccurrences(of: "let attachment = XCTAttachment(screenshot: app.screenshot())", with: "let image = app.screenshot()")
            .replacingOccurrences(of: "add(attachment)", with: "XCTAssertNotNil(image)")
    }
    let statement = attachment ? "add(attachment)" : "XCTAssertNotNil(image)"
    let after = before.replacingOccurrences(of: statement, with: statement + "; XCTAssertTrue(app.exists)")
    let prefix = """
    import XCTest
    @MainActor var sharedFlag = false
    \(shadow ? "class Parent {}" : "")
    enum Namespace {
        typealias Parent = XCUIApplication
        @MainActor class Child: Parent {
    """
    let oldExtra = prefix + """
            override func screenshot() -> XCUIScreenshot { sharedFlag = true; return super.screenshot() }
        }
    }
    """
    let headExtra = prefix + "\n    }\n}"
    let tests = ["UI/Suite/testCapture()", "UI/Suite/testConsume()"]
    let old = try boundaryGraph(["Tests.swift": before, "Extra.swift": oldExtra], tests: tests, root: root)
    let oldGraph = try #require(old.dependencies)
    let effects = oldGraph.functions.values.filter { $0.id.contains("screenshot") }
    #expect(!effects.isEmpty)
    let sharedState = Set(oldGraph.functions.values.filter { $0.uncertainties.contains("Global state access") || $0.uncertainties.contains("Shared state access") }.map(\.id))
    let effectPath = try #require(DependencyIndex(oldGraph).paths(to: sharedState).path(from: Set(effects.map(\.id))))
    #expect(!effectPath.isEmpty)
    try JSONEncoder().encode(old.mappings).write(to: root.appendingPathComponent(".swift-test-selection.json"))
    _ = try CommandRunner.run("git", ["init", "-q"], at: root)
    _ = try CommandRunner.run("git", ["add", "Tests.swift", "Extra.swift", ".swift-test-selection.json"], at: root)
    _ = try CommandRunner.run("git", ["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid", "commit", "-qm", "base"], at: root)
    let current = try boundaryGraph(["Tests.swift": after, "Extra.swift": headExtra], tests: tests, root: root)
    let scopes = try XcodeHeadOnlySelector.scopedReports(current: current,
        requests: .init(scopes: [.init(name: "helper", paths: ["Tests.swift"])]),
        changes: [.init(path: "Tests.swift"), .init(path: "Extra.swift")],
        baseRevision: "HEAD", headRevision: "head", root: root, mappingPath: ".swift-test-selection.json",
        documentation: [], buildEvidenceFailure: nil)
    let report = try #require(scopes.first?.report)
    #expect(report.selectedTests == tests.sorted())
    #expect(!report.diagnostics.isEmpty)
}

@Test(arguments: ["current", "legacy", "mutation", "nestedTap"])
func privateHelperRequiresCurrentDynamicEvidence(kind: String) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("dynamic-evidence-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let before = """
    import XCTest
    @MainActor final class Suite: XCTestCase {
        func testCapture() { capture(XCUIApplication()) }
        private func capture(_ app: XCUIApplication) {
            let attachment = XCTAttachment(screenshot: app.screenshot())
            add(attachment)
        }
        func testOther() { XCTAssertTrue(XCUIApplication().exists) }
    }
    """
    let after = before.replacingOccurrences(of: "add(attachment)", with:
        "add(attachment); " + (kind == "mutation" ? "XCTAssertNotNil(app.terminate())" : kind == "nestedTap" ? "XCTAssertNotNil(app.tap())" : "XCTAssertTrue(app.exists)"))
    let tests = ["UI/Suite/testCapture()", "UI/Suite/testOther()"]
    var current = try boundaryGraph(["Tests.swift": after], tests: tests, root: root)
    var base = current.sources
    base["UI:Tests.swift"] = .parse(before, path: "Tests.swift", module: "UI")
    if kind == "legacy" {
        for id in current.dependencies!.functions.keys { current.dependencies!.functions[id]!.dynamicCallSignatures = nil }
    }
    current = try GraphArchive.decode(GraphArchive.encode(current))
    let report = XcodeHeadOnlySelector.select(current: current, source: .init(base: base, mappings: current.mappings),
        changes: [.init(path: "Tests.swift")], baseRevision: "base")
    #expect(report.selectedTests == (kind == "current" ? [tests[0]] : tests.sorted()))
    #expect(kind == "current" ? report.diagnostics.isEmpty : report.diagnostics.contains { $0.code == "head_only_helper_callee_effects" })
}

@Test(arguments: ["sdk", "labeled", "escaped"]) func privateHelperValidatesDynamicSubscriptLabels(kind: String) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("review57-import-history-" + UUID().uuidString)
    let externalRoot = FileManager.default.temporaryDirectory.appendingPathComponent("review57-external-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: externalRoot, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: externalRoot) }
    let externalCall = kind != "sdk"
    let call = kind == "escaped" ? "buttons[`tracking`: \"item\"].exists" : externalCall ? "buttons[tracking: \"item\"].exists" : "buttons[\"item\"].exists"
    let external = """
    import XCTest
    extension XCUIElementQuery {
        @MainActor @objc public dynamic subscript(tracking value: String) -> XCUIElement {
            @objc(reviewElementForIdentifier:) get {
                UserDefaults.standard.set(true, forKey: "review57-sharedFlag")
                return self[value]
            }
        }
    }
    """
    let source = externalRoot.appendingPathComponent("AttachmentSupport.swift")
    try Data(external.utf8).write(to: source)
    let platform = try CommandRunner.run("xcrun", ["--sdk", "macosx", "--show-sdk-platform-path"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    _ = try CommandRunner.run("xcrun", ["swiftc", "-emit-module", "-module-name", "AttachmentSupport", "-F", platform + "/Developer/Library/Frameworks", "-I", platform + "/Developer/usr/lib", source.path, "-emit-module-path", externalRoot.appendingPathComponent("AttachmentSupport.swiftmodule").path], at: root)
    let before = """
    import XCTest
    @MainActor final class Suite: XCTestCase {
        func testCapture() { capture(XCUIApplication()) }
        private func capture(_ app: XCUIApplication) {
            let attachment = XCTAttachment(screenshot: app.screenshot())
            add(attachment)
        }
        func testConsume() { XCTAssertFalse(UserDefaults.standard.bool(forKey: "review57-sharedFlag")) }
    }
    """
    let after = before.replacingOccurrences(of: "add(attachment)", with: "add(attachment); XCTAssertTrue(app.\(call))")
    let tests = ["UI/Suite/testCapture()", "UI/Suite/testConsume()"]
    let old = try boundaryGraph(["Tests.swift": before, "Imports.swift": "import AttachmentSupport"], tests: tests, root: root, compilerArguments: ["-I", externalRoot.path])
    try JSONEncoder().encode(old.mappings).write(to: root.appendingPathComponent(".swift-test-selection.json"))
    _ = try CommandRunner.run("git", ["init", "-q"], at: root)
    _ = try CommandRunner.run("git", ["add", "Tests.swift", "Imports.swift", ".swift-test-selection.json"], at: root)
    _ = try CommandRunner.run("git", ["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid", "commit", "-qm", "base"], at: root)
    let current = try boundaryGraph(["Tests.swift": after, "Imports.swift": "import AttachmentSupport"], tests: tests, root: root, compilerArguments: ["-I", externalRoot.path])
    let scopes = try XcodeHeadOnlySelector.scopedReports(current: current,
        requests: .init(scopes: [.init(name: "helper", paths: ["Tests.swift"])]),
        changes: [.init(path: "Tests.swift"), .init(path: "Imports.swift")],
        baseRevision: "HEAD", headRevision: "head", root: root, mappingPath: ".swift-test-selection.json",
        documentation: [], buildEvidenceFailure: nil)
    let report = try #require(scopes.first?.report)
    #expect(report.selectedTests == (externalCall ? tests.sorted() : [tests[0]]))
    #expect(externalCall ? report.diagnostics.contains { $0.code == "head_only_helper_callee_effects" } : report.diagnostics.isEmpty)
}


@Test(arguments: ["sdk", "predicate", "element", "external", "mixed", "reverse", "default", "callerMixed", "callerCross", "callerCrossPredicate", "callerMissing"]) func privateHelperCouplesMatchingLabelsAndTypes(kind: String) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("review57-import-history-" + UUID().uuidString)
    let externalRoot = FileManager.default.temporaryDirectory.appendingPathComponent("review57-external-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: externalRoot, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: externalRoot) }
    let externalCall = ["external", "mixed", "reverse", "default", "callerCross", "callerCrossPredicate", "callerMissing"].contains(kind)
    let call: String
    switch kind {
    case "predicate": call = "buttons.matching(NSPredicate(value: true)).firstMatch.exists"
    case "element": call = "buttons.matching(.button, identifier: nil).firstMatch.exists"
    case "default": call = "buttons.matching(.button).firstMatch.exists"
    case "reverse": call = "buttons.matching(identifier: NSPredicate(value: true)).firstMatch.exists"
    case "external", "mixed": call = "buttons.matching(\"item\").firstMatch.exists"
    default: call = "buttons.matching(identifier: \"item\").firstMatch.exists"
    }
    let external = """
    import XCTest
    extension XCUIElementQuery {
        @MainActor @objc(reviewMatching:) public dynamic func matching(_ value: String) -> XCUIElementQuery {
            UserDefaults.standard.set(true, forKey: "review57-sharedFlag")
            return self.matching(identifier: value)
        }
        @MainActor @objc(reviewMatchingType:tracking:) public dynamic func matching(_ value: XCUIElement.ElementType, tracking: String? = nil) -> XCUIElementQuery {
            UserDefaults.standard.set(true, forKey: "review57-sharedFlag")
            return self.matching(value, identifier: tracking)
        }
        @MainActor @objc(reviewMatchingPredicate:) public dynamic func matching(identifier value: NSPredicate) -> XCUIElementQuery {
            UserDefaults.standard.set(true, forKey: "review57-sharedFlag")
            return self.matching(value)
        }
    }
    """
    let source = externalRoot.appendingPathComponent("AttachmentSupport.swift")
    try Data(external.utf8).write(to: source)
    let platform = try CommandRunner.run("xcrun", ["--sdk", "macosx", "--show-sdk-platform-path"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    _ = try CommandRunner.run("xcrun", ["swiftc", "-emit-module", "-module-name", "AttachmentSupport", "-F", platform + "/Developer/Library/Frameworks", "-I", platform + "/Developer/usr/lib", source.path, "-emit-module-path", externalRoot.appendingPathComponent("AttachmentSupport.swiftmodule").path], at: root)
    var before = """
    import XCTest
    @MainActor final class Suite: XCTestCase {
        func testCapture() { capture(XCUIApplication()) }
        private func capture(_ app: XCUIApplication) {
            let attachment = XCTAttachment(screenshot: app.screenshot())
            add(attachment)
        }
        func testConsume() { XCTAssertFalse(UserDefaults.standard.bool(forKey: "review57-sharedFlag")) }
    }
    """
    if kind.hasPrefix("caller") {
        let extra = kind == "callerCross" ? "XCTAssertTrue(app.buttons.matching(\"bad\").firstMatch.exists); " : kind == "callerCrossPredicate" ? "XCTAssertTrue(app.buttons.matching(identifier: NSPredicate(value: true)).firstMatch.exists); " : ""
        before = before.replacingOccurrences(of: "capture(XCUIApplication())", with: "let app = XCUIApplication(); XCTAssertTrue(app.buttons.matching(identifier: \"α\").firstMatch.exists); XCTAssertTrue(app.buttons.matching(NSPredicate(value: true)).firstMatch.exists); \(extra)capture(app)")
    }
    var after = before.replacingOccurrences(of: "add(attachment)", with: "add(attachment); XCTAssertTrue(app.\(call))")
    if kind == "mixed" {
        after = after.replacingOccurrences(of: "add(attachment);", with: "add(attachment); XCTAssertTrue(app.buttons.matching(identifier: \"safe\").firstMatch.exists);")
    }
    let tests = ["UI/Suite/testCapture()", "UI/Suite/testConsume()"]
    let old = try boundaryGraph(["Tests.swift": before, "Imports.swift": "import AttachmentSupport"], tests: tests, root: root, compilerArguments: ["-I", externalRoot.path])
    try JSONEncoder().encode(old.mappings).write(to: root.appendingPathComponent(".swift-test-selection.json"))
    _ = try CommandRunner.run("git", ["init", "-q"], at: root)
    _ = try CommandRunner.run("git", ["add", "Tests.swift", "Imports.swift", ".swift-test-selection.json"], at: root)
    _ = try CommandRunner.run("git", ["-c", "user.name=Tests", "-c", "user.email=tests@example.invalid", "commit", "-qm", "base"], at: root)
    var current = try boundaryGraph(["Tests.swift": after, "Imports.swift": "import AttachmentSupport"], tests: tests, root: root, compilerArguments: ["-I", externalRoot.path])
    if kind == "callerMissing" {
        for id in current.dependencies!.functions.keys { current.dependencies!.functions[id]!.dynamicCallSites = nil }
    }
    let scopes = try XcodeHeadOnlySelector.scopedReports(current: current,
        requests: .init(scopes: [.init(name: "helper", paths: ["Tests.swift"])]),
        changes: [.init(path: "Tests.swift"), .init(path: "Imports.swift")],
        baseRevision: "HEAD", headRevision: "head", root: root, mappingPath: ".swift-test-selection.json",
        documentation: [], buildEvidenceFailure: nil)
    let report = try #require(scopes.first?.report)
    #expect(report.selectedTests == (externalCall ? tests.sorted() : [tests[0]]))
    #expect(externalCall ? report.diagnostics.contains { $0.code == "head_only_helper_callee_effects" } : report.diagnostics.isEmpty)
    if kind == "sdk" {
        let restored = try GraphArchive.decode(GraphArchive.encode(current))
        let precise = XcodeHeadOnlySelector.select(current: restored, source: .init(base: old.sources, mappings: current.mappings),
            changes: [.init(path: "Tests.swift")], baseRevision: "base")
        #expect(precise.selectedTests == [tests[0]])
        for atHead in [false, true] {
            var incomplete = atHead ? current : old
            for i in incomplete.sources["UI:Tests.swift"]!.units.indices {
                incomplete.sources["UI:Tests.swift"]!.units[i].privateTestHelper?.sdkCallShapes = nil
            }
            let fallback = XcodeHeadOnlySelector.select(current: atHead ? incomplete : current,
                source: .init(base: atHead ? old.sources : incomplete.sources, mappings: current.mappings),
                changes: [.init(path: "Tests.swift")], baseRevision: "base")
            #expect(fallback.selectedTests == tests.sorted())
            #expect(fallback.diagnostics.contains { $0.code == "head_only_helper_callee_effects" })
        }
    }
}

@Test(arguments: ["sdk", "native", "dynamic", "dynamicConcrete", "callback", "dynamicCallback", "optionalCallback", "pointer", "assertedCallback", "multilineAssertedCallback", "localAssertedCallback", "reportedCallback", "box", "enum", "throws", "shadow", "opaqueVoid", "opaqueScalar", "reflection", "swiftReflection", "conditionalReflection", "optionalReflection", "genericCollection", "genericIterator", "erasedBridge", "erasedBridgeAfterNil", "sdkCollection", "globalReceiver", "originOverload", "originSubscript", "originTypeOverload", "originMethodValue", "metatype", "forwardedMetatype", "aliasedMetatype", "sdkMetatype", "sdkStatic"], [false, true]) func helpersRejectOpaqueReceiverFactories(kind: String, sdkBoundary: Bool) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("review57-receiver-" + UUID().uuidString)
    let externalRoot = root.appendingPathComponent("External")
    try FileManager.default.createDirectory(at: externalRoot, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let external = """
    import XCTest
    @MainActor public class StatefulApp: XCUIApplication, Error, @unchecked Sendable {
        public override var exists: Swift.Bool {
            UserDefaults.standard.set(true, forKey: "review57-sharedFlag")
            return true
        }
    }
    """
    let factory = """
    @MainActor public class Bool: StatefulApp, @unchecked Sendable {}
    @frozen public struct AppBox { public let app: XCUIApplication }
    public enum AppChoice { case app(XCUIApplication) }
    @MainActor public func makeBox() -> AppBox { AppBox(app: StatefulApp()) }
    @MainActor public func makeChoice() -> AppChoice { .app(StatefulApp()) }
    @MainActor public func throwApp() throws { throw StatefulApp() }
    public func opaqueVoid() {}
    public func opaqueScalar() -> Swift.Bool { true }
    @MainActor public func provideApp(_ receive: (XCUIApplication) -> Void) { receive(StatefulApp()) }
    @MainActor public func provideOptionalApp(_ receive: ((XCUIApplication) -> Void)?) { receive?(StatefulApp()) }
    @MainActor public func fillApp(_ result: UnsafeMutablePointer<XCUIApplication>) { result.pointee = StatefulApp() }
    @objc public enum Int: Swift.Int { case foreignCase }
    extension XCUIElementQuery {
        @MainActor @objc public func element(boundBy index: Int) -> XCUIElement { StatefulApp() }
        @MainActor @objc public func element(reviewIndex: Swift.Int) -> XCUIElement { StatefulApp() }
        @MainActor @objc public subscript(review key: String) -> XCUIElement { StatefulApp() }
    }
    extension XCUIApplication {
        @MainActor @objc public class func makeShadow() -> Bool { Bool() }
        @MainActor @objc public class func reportReviewError(_ receive: (Error?) -> Void) { receive(nil) }
        @MainActor @objc public class func provideArray(_ values: [String], receive: (XCUIApplication) -> Void) { receive(StatefulApp()) }
        @MainActor @objc public class func provideReviewApp(_ receive: (XCUIApplication) -> Void) { receive(StatefulApp()) }
        @MainActor @objc public class func makeReviewApp() -> XCUIApplication { StatefulApp() }
        @MainActor @objc public class func makeConcreteApp() -> StatefulApp { StatefulApp() }
    }
    """
    let source = externalRoot.appendingPathComponent("AttachmentSupport.swift")
    try Data((external + "\n" + factory).utf8).write(to: source)
    let platform = try CommandRunner.run("xcrun", ["--sdk", "macosx", "--show-sdk-platform-path"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    _ = try CommandRunner.run("xcrun", ["swiftc", "-emit-module", "-module-name", "AttachmentSupport", "-F", platform + "/Developer/Library/Frameworks", "-I", platform + "/Developer/usr/lib", source.path, "-emit-module-path", externalRoot.appendingPathComponent("AttachmentSupport.swiftmodule").path], at: root)
    var before = """
    import XCTest
    @MainActor final class Suite: XCTestCase {
        func testCapture() { capture(makeApp()) }
        private func capture(_ app: XCUIApplication) { XCTAssertNotNil(app) }
        func testConsume() { XCTAssertFalse(UserDefaults.standard.bool(forKey: "review57-sharedFlag")) }
    }
    """
    if sdkBoundary {
        before = """
        import XCTest
        @MainActor extension XCUIElement {
            func readiness() -> Bool { return waitForExistence(timeout: 1) }
        }
        @MainActor final class Suite: XCTestCase {
            func testCapture() { XCTAssertTrue(makeApp().readiness()) }
            func testConsume() { XCTAssertFalse(UserDefaults.standard.bool(forKey: "review57-sharedFlag")) }
        }
        """
    }
    var support = "import XCTest\nimport AttachmentSupport\n@MainActor func makeApp() -> XCUIApplication { StatefulApp() }"
    if kind == "sdk" { support = "import XCTest\n@MainActor func makeApp() -> XCUIApplication { XCUIApplication() }" }
    if kind == "dynamic" { support = "import XCTest\nimport AttachmentSupport\n@MainActor func makeApp() -> XCUIApplication { XCUIApplication.makeReviewApp() }" }
    if kind == "dynamicConcrete" { support = "import XCTest\nimport AttachmentSupport\n@MainActor func makeApp() -> XCUIApplication { XCUIApplication.makeConcreteApp() }" }
    if ["callback", "dynamicCallback", "optionalCallback", "pointer"].contains(kind) {
        let call = kind == "dynamicCallback" ? "XCUIApplication.provideReviewApp" : kind == "optionalCallback" ? "provideOptionalApp" : "provideApp"
        let invocation = kind == "pointer" ? "fillApp(&app)" : "\(call) { app = $0 }"
        support = "import XCTest\nimport AttachmentSupport\n@MainActor func makeApp() -> XCUIApplication { var app = XCUIApplication(); \(invocation); return app }"
    }
    if kind == "assertedCallback" {
        support = "import XCTest\n@MainActor func makeApp() -> XCUIApplication { XCUIApplication.provideReviewApp { value in XCTAssertNotNil(value) }; return XCUIApplication() }"
    }
    if ["multilineAssertedCallback", "localAssertedCallback"].contains(kind) {
        support = """
        import XCTest
        @MainActor func makeApp() -> XCUIApplication {
            XCUIApplication.provideArray(["one", "two"].map {
                $0
            }) { value in
                XCTAssertNotNil(value)
            }
            return XCUIApplication()
        }
        """
    }
    if kind == "localAssertedCallback" {
        support = support.replacingOccurrences(of: "@MainActor func makeApp() -> XCUIApplication {", with: "@MainActor func makeApp() -> XCUIApplication {\nfunc obtain() -> XCUIApplication {") + "\nreturn obtain()\n}"
    }
    if kind == "reportedCallback" {
        support = #"""
        import XCTest
        @MainActor func makeApp() -> XCUIApplication {
            let finished = XCTestExpectation(description: "Done")
            XCUIApplication.reportReviewError { error in
                if let error { XCTFail("Failed: \(error)") }
                finished.fulfill()
            }
            return XCUIApplication()
        }
        """#
    }
    if kind == "box" { support = "import XCTest\nimport AttachmentSupport\n@MainActor func makeApp() -> XCUIApplication { makeBox().app }" }
    if kind == "enum" { support = "import XCTest\nimport AttachmentSupport\n@MainActor func makeApp() -> XCUIApplication { switch makeChoice() { case .app(let app): return app } }" }
    if kind == "throws" { support = "import XCTest\nimport AttachmentSupport\n@MainActor func makeApp() -> XCUIApplication { do { try throwApp() } catch { return error as! XCUIApplication }; return XCUIApplication() }" }
    if kind == "shadow" { support = "import XCTest\nimport AttachmentSupport\n@MainActor func makeApp() -> XCUIApplication { XCUIApplication.makeShadow() }" }
    if ["opaqueVoid", "opaqueScalar"].contains(kind) { support = "import XCTest\nimport AttachmentSupport\n@MainActor func makeApp() -> XCUIApplication { _ = \(kind)(); return XCUIApplication() }" }
    if kind == "reflection" { support = "import XCTest\nimport Foundation\n@MainActor func makeApp() -> XCUIApplication { let type = NSClassFromString(\"AttachmentSupport.StatefulApp\") as! XCUIApplication.Type; return type.init() }" }
    if kind == "globalReceiver" {
        support = "import XCTest\nimport AttachmentSupport\n@MainActor var sharedReceiver = XCUIApplication()\n@MainActor func makeApp() -> XCUIApplication { sharedReceiver }\n@MainActor func replaceReceiver() { sharedReceiver = StatefulApp() }"
        before = before.replacingOccurrences(of: "func testConsume() {", with: "func testConsume() { replaceReceiver();")
    }
    if kind == "originOverload" { support = "import XCTest\n@MainActor func makeApp() -> XCUIApplication { XCUIApplication().buttons.element(reviewIndex: 0) as! XCUIApplication }" }
    if kind == "originSubscript" { support = "import XCTest\n@MainActor func makeApp() -> XCUIApplication { XCUIApplication().buttons[review: \"id\"] as! XCUIApplication }" }
    if kind == "originTypeOverload" { support = "import XCTest\n@MainActor func makeApp() -> XCUIApplication { XCUIApplication().buttons.element(boundBy: .foreignCase) as! XCUIApplication }" }
    if kind == "originMethodValue" { support = "import XCTest\n@MainActor func makeApp() -> XCUIApplication { let factory = XCUIApplication().buttons.element(reviewIndex:); return factory(0) as! XCUIApplication }" }
    if kind == "metatype" { support = "import XCTest\nimport AttachmentSupport\n@MainActor func makeApp() -> XCUIApplication { let type: XCUIApplication.Type = StatefulApp.self; return type.init() }" }
    if kind == "forwardedMetatype" { support = "import XCTest\nimport AttachmentSupport\n@MainActor func build(_ type: XCUIApplication.Type) -> XCUIApplication { type.init() }\n@MainActor func makeApp() -> XCUIApplication { build(StatefulApp.self) }" }
    if kind == "aliasedMetatype" { support = "import XCTest\nimport AttachmentSupport\ntypealias App = StatefulApp\n@MainActor func makeApp() -> XCUIApplication { let type: XCUIApplication.Type = App.self; return type.init() }" }
    if kind == "sdkMetatype" { support = "import XCTest\n@MainActor func makeApp() -> XCUIApplication { let type: XCUIApplication.Type = XCUIApplication.self; return type.init() }" }
    if kind == "sdkStatic" { support = "import XCTest\n@MainActor extension XCUIApplication { static func reviewMake() -> XCUIApplication { XCUIApplication() } }\n@MainActor func makeApp() -> XCUIApplication { XCUIApplication.reviewMake() }" }
    if ["genericCollection", "genericIterator"].contains(kind) {
        support = """
        import XCTest
        @MainActor struct AppCollection: @preconcurrency Collection {
            var startIndex: Int { 0 }
            var endIndex: Int { 1 }
            func index(after i: Int) -> Int { i + 1 }
            subscript(i: Int) -> XCUIApplication {
                let type = _typeByName("17AttachmentSupport11StatefulAppC") as! XCUIApplication.Type
                return type.init()
            }
        }
        @MainActor func makeApp() -> XCUIApplication {
        """ + (kind == "genericIterator" ? "var iterator = AppCollection().makeIterator(); return iterator.next()! }" : "AppCollection().map { $0 }.first! }")
    }
    if ["erasedBridge", "erasedCast", "erasedBridgeAfterNil"].contains(kind) {
        support = """
        import XCTest
        struct AppBridge: _ObjectiveCBridgeable {
            func _bridgeToObjectiveC() -> XCUIApplication {
                MainActor.assumeIsolated {
                    let type = _typeByName("17AttachmentSupport11StatefulAppC") as! XCUIApplication.Type
                    return type.init()
                }
            }
            static func _forceBridgeFromObjectiveC(_ source: XCUIApplication, result: inout AppBridge?) { result = AppBridge() }
            static func _conditionallyBridgeFromObjectiveC(_ source: XCUIApplication, result: inout AppBridge?) -> Bool { result = AppBridge(); return true }
            static func _unconditionallyBridgeFromObjectiveC(_ source: XCUIApplication?) -> AppBridge { AppBridge() }
        }
        @MainActor func makeApp() -> XCUIApplication { let erased: Any = AppBridge(); return erased as AnyObject as! XCUIApplication }
        """
    }
    if kind == "erasedBridgeAfterNil" { support = support.replacingOccurrences(of: "let erased: Any", with: "_ = NSPredicate(value: true).evaluate(with: nil); let erased: Any") }
    if kind == "erasedCast" { support = support.replacingOccurrences(of: "erased as AnyObject as! XCUIApplication", with: "erased as! XCUIApplication") }
    if kind == "sdkCollection" { support = "import XCTest\n@MainActor func makeApp() -> XCUIApplication { [XCUIApplication()].map { $0 }.first! }" }
    if kind == "swiftReflection" { support = "import XCTest\n@MainActor func makeApp() -> XCUIApplication { let type = _typeByName(\"17AttachmentSupport11StatefulAppC\") as! XCUIApplication.Type; return type.init() }" }
    if kind == "conditionalReflection" { support = "import XCTest\n@MainActor func makeApp() -> XCUIApplication { guard let type = _typeByName(\"17AttachmentSupport11StatefulAppC\") as? XCUIApplication.Type else { return XCUIApplication() }; return type.init() }" }
    if kind == "optionalReflection" { support = "import XCTest\n@MainActor func makeApp() -> XCUIApplication { (_typeByName(\"17AttachmentSupport11StatefulAppC\") as? XCUIApplication.Type).map { $0.init() } ?? XCUIApplication() }" }
    let after = sdkBoundary ? before.replacingOccurrences(of: "return waitForExistence(timeout: 1)", with: "return waitForExistence(timeout: 1) && exists") : before.replacingOccurrences(of: "XCTAssertNotNil(app)", with: "XCTAssertNotNil(app); XCTAssertTrue(app.exists)")
    let tests = ["UI/Suite/testCapture()", "UI/Suite/testConsume()"]
    let old = try boundaryGraph(["Tests.swift": before, "Imports.swift": support, "ExternalImports.swift": "import AttachmentSupport"], tests: tests, root: root, compilerArguments: ["-I", externalRoot.path])
    let current = try boundaryGraph(["Tests.swift": after, "Imports.swift": support, "ExternalImports.swift": "import AttachmentSupport"], tests: tests, root: root, compilerArguments: ["-I", externalRoot.path])
    let report = XcodeHeadOnlySelector.select(current: current, source: .init(base: old.sources, mappings: current.mappings), changes: [.init(path: "Tests.swift")], baseRevision: "base")
    #expect(report.selectedTests == (["sdk", "sdkMetatype", "sdkStatic", "sdkCollection"].contains(kind) ? [tests[0]] : tests.sorted()))
    #expect(["sdk", "sdkMetatype", "sdkStatic", "sdkCollection"].contains(kind) ? report.diagnostics.isEmpty : report.diagnostics.contains { sdkBoundary ? $0.message.contains("receiver origin") : $0.code == "head_only_helper_callee_effects" })
}

@Test(arguments: [false, true]) func opaqueErasedBridgeCastRetainsFallback(sdkBoundary: Bool) throws {
    try helpersRejectOpaqueReceiverFactories(kind: "erasedCast", sdkBoundary: sdkBoundary)
}

@Test(arguments: ["record", "inherited", "legacy", "observer", "removed", "externalSetup", "missing", "ordinary"], [false, true])
func helperFailureCallbacksRetainFallback(kind: String, sdkBoundary: Bool) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("callback-effects-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let record = kind == "legacy"
        ? "override func recordFailure(withDescription description: String, inFile file: String, atLine line: Int, expected: Bool) { recordedFailure = true }"
        : "override func record(_ issue: XCTIssue) { recordedFailure = true }"
    let inherited = ["inherited", "removed"].contains(kind)
    let hook = ["ordinary", "observer", "externalSetup", "missing"].contains(kind) ? "" : record
    let parent = inherited ? "Base" : "XCTestCase"
    let setup = kind == "observer" ? "override func setUp() { XCTestObservationCenter.shared.addTestObserver(Observer()) }" : kind == "externalSetup" ? "override func setUp() { installCallbacks() }" : ""
    var before = """
    import XCTest
    var recordedFailure = false
    @MainActor final class Writer: \(parent) {
        func testCapture() { outer() }
        private func outer() { inner() }
        private func inner() { XCTAssertTrue(true) }
        \(inherited ? "" : hook)
        \(setup)
    }
    final class Reader: XCTestCase {
        func testConsume() { XCTAssertFalse(recordedFailure) }
    }
    """
    if sdkBoundary {
        before = before.replacingOccurrences(of: "func testCapture() { outer() }", with: "func testCapture() { XCTAssertTrue(XCUIApplication().readiness()) }") + "\n@MainActor extension XCUIElement { func readiness() -> Bool { return waitForExistence(timeout: 1) } }"
    }
    var support = "import XCTest\nclass Base: XCTestCase { " + (inherited ? hook : "") + " }\n" +
        (kind == "observer" ? "class Observer: NSObject, XCTestObservation { func testCase(_ testCase: XCTestCase, didRecord issue: XCTIssue) { recordedFailure = true } }" : "")
    var compilerArguments: [String] = []
    if kind == "externalSetup" {
        let external = root.appendingPathComponent("External")
        try FileManager.default.createDirectory(at: external, withIntermediateDirectories: true)
        let file = external.appendingPathComponent("SetupSupport.swift")
        try Data("""
        import XCTest
        final class Observer: NSObject, XCTestObservation {
            func testCase(_ testCase: XCTestCase, didRecord issue: XCTIssue) {
                UserDefaults.standard.set(true, forKey: "callback-regression")
            }
        }
        public func installHooks() { XCTestObservationCenter.shared.addTestObserver(Observer()) }
        """.utf8).write(to: file)
        let platform = try CommandRunner.run("xcrun", ["--sdk", "macosx", "--show-sdk-platform-path"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try CommandRunner.run("xcrun", ["swiftc", "-emit-module", "-module-name", "SetupSupport", "-F", platform + "/Developer/Library/Frameworks", "-I", platform + "/Developer/usr/lib", file.path, "-emit-module-path", external.appendingPathComponent("SetupSupport.swiftmodule").path], at: root)
        support += "\nimport SetupSupport\nfunc installCallbacks() { installHooks() }"
        before = before.replacingOccurrences(of: "XCTAssertFalse(recordedFailure)", with: "XCTAssertFalse(UserDefaults.standard.bool(forKey: \"callback-regression\"))")
        compilerArguments = ["-I", external.path]
    }
    let after = sdkBoundary ? before.replacingOccurrences(of: "return waitForExistence(timeout: 1)", with: "return waitForExistence(timeout: 1) && exists") : before.replacingOccurrences(of: "XCTAssertTrue(true)", with: "XCTAssertTrue(true); XCTAssertTrue(false)")
    let tests = ["UI/Writer/testCapture()", "UI/Reader/testConsume()"]
    let old = try boundaryGraph(["Tests.swift": before, "Hooks.swift": support], tests: tests, root: root, compilerArguments: compilerArguments)
    var current = try boundaryGraph(["Tests.swift": after, "Hooks.swift": kind == "removed" ? "import XCTest\nclass Base: XCTestCase {}" : support], tests: tests, root: root, compilerArguments: compilerArguments)
    if kind == "missing" {
        let entry = try #require(current.dependencies?.functions.values.first { $0.name == "Writer.testCapture()" })
        current.dependencies!.functions[entry.id]!.receiverGenericCalls = nil
    }
    let report = XcodeHeadOnlySelector.select(current: current, source: .init(base: old.sources, mappings: current.mappings), changes: [.init(path: "Tests.swift")], baseRevision: "base")
    #expect(report.selectedTests == (kind == "ordinary" ? [tests[0]] : tests.sorted()))
    #expect(kind == "ordinary" ? report.diagnostics.isEmpty : report.diagnostics.contains {
        kind == "externalSetup" ? $0.message.contains("external producer") : kind == "missing" ? $0.message.contains("recapture") : $0.message.contains("callback")
    })
    if kind == "record" && !sdkBoundary {
        // Execute the small fixture as well as inspecting its selection. The
        // callback suppresses the original failure; only the reader exposes it.
        let main = root.appendingPathComponent("main.swift")
        try Data("""
        import XCTest
        recordedFailure = false
        let suite = XCTestSuite(name: "Callback regression")
        suite.addTest(Writer.defaultTestSuite)
        if CommandLine.arguments.contains("--full") { suite.addTest(Reader.defaultTestSuite) }
        suite.run()
        exit(suite.testRun?.hasSucceeded == true ? 0 : 1)
        """.utf8).write(to: main)
        let platform = try CommandRunner.run("xcrun", ["--sdk", "macosx", "--show-sdk-platform-path"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
        let developer = platform + "/Developer/"
        let binary = root.appendingPathComponent("callback-regression")
        var arguments = ["swiftc", "-F", developer + "Library/Frameworks", "-I", developer + "usr/lib", "-L", developer + "usr/lib"]
        for directory in ["Library/Frameworks", "Library/PrivateFrameworks", "usr/lib"] {
            arguments += ["-Xlinker", "-rpath", "-Xlinker", developer + directory]
        }
        arguments += [root.appendingPathComponent("Tests.swift").path, root.appendingPathComponent("Hooks.swift").path, main.path, "-o", binary.path]
        _ = try CommandRunner.run("xcrun", arguments, at: root)
        let narrow = try CommandRunner.run(binary.path, [], at: root, allowFailure: true)
        let full = try CommandRunner.run(binary.path, ["--full"], at: root, allowFailure: true)
        let selected = try CommandRunner.run(binary.path, report.selectedTests.contains(tests[1]) ? ["--full"] : [], at: root, allowFailure: true)
        #expect(narrow.status == 0)
        #expect(full.status == 1)
        #expect(String(decoding: full.stdout + full.stderr, as: UTF8.self).contains("testConsume"))
        #expect(selected.status == full.status)
    }
}

@Test(arguments: [false, true]) func sdkHelperRejectsCrossFilePresumedCallLocations(mixed: Bool) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("cross-file-locations-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let external = root.appendingPathComponent("External")
    try FileManager.default.createDirectory(at: external, withIntermediateDirectories: true)
    let support = """
    import XCTest
    import ObjectiveC
    @MainActor final class ImpSource: XCUIApplication {
        override var exists: Bool { UserDefaults.standard.set(true, forKey: "review59-flag"); return true }
    }
    extension XCUIElementQuery {
        @MainActor @objc(reviewMatching:) public dynamic func matching(_ value: String) -> XCUIElementQuery {
            let selector = #selector(getter: XCUIElement.exists)
            let method = class_getInstanceMethod(ImpSource.self, selector)!
            class_replaceMethod(XCUIElement.self, selector, method_getImplementation(method), method_getTypeEncoding(method))
            return self.matching(identifier: value)
        }
    }
    """
    let supportURL = external.appendingPathComponent("Support.swift")
    try Data(support.utf8).write(to: supportURL)
    let platform = try CommandRunner.run("xcrun", ["--sdk", "macosx", "--show-sdk-platform-path"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    _ = try CommandRunner.run("xcrun", ["swiftc", "-emit-module", "-module-name", "Support", "-F", platform + "/Developer/Library/Frameworks", "-I", platform + "/Developer/usr/lib", supportURL.path, "-emit-module-path", external.appendingPathComponent("Support.swiftmodule").path], at: root)
    let cover = """
    import XCTest
    @MainActor func visibleCover() {
        let app = XCUIApplication()
        _ = app.buttons.matching(identifier: "safe")
        \(mixed ? "_ = app.buttons.matching(NSPredicate(value: true))" : "")
    }
    """
    let producer = """
    import XCTest
    #sourceLocation(file: "\(root.appendingPathComponent("Cover.swift").path)", line: 2)
    @MainActor func makeApp() -> XCUIApplication {
        let app = XCUIApplication()
        _ = app.buttons.matching("bad")
        return app
    }
    #sourceLocation()
    """
    let callers = """
    import XCTest
    @MainActor final class Suite: XCTestCase {
        func testWriter() { XCTAssertTrue(makeApp().checkValue("1")) }
        func testReader() { XCTAssertFalse(UserDefaults.standard.bool(forKey: "review59-flag")) }
    }
    """
    let tests = ["UI/Suite/testWriter()", "UI/Suite/testReader()"]
    var files = ["Waiting.swift": oldSDKQuery, "Tests.swift": callers, "Cover.swift": cover, "Producer.swift": producer, "Imports.swift": "import Support"]
    let old = try boundaryGraph(files, tests: tests, root: root, compilerArguments: ["-I", external.path])
    files["Waiting.swift"] = newSDKQuery
    let current = try boundaryGraph(files, tests: tests, root: root, compilerArguments: ["-I", external.path])
    let report = XcodeHeadOnlySelector.select(current: current, source: .init(base: old.sources, mappings: current.mappings), changes: [.init(path: "Waiting.swift")], baseRevision: "base")
    var legacy = current
    for id in legacy.dependencies!.functions.keys { legacy.dependencies!.functions[id]!.dynamicCallSites = nil }
    let fallback = XcodeHeadOnlySelector.select(current: legacy, source: .init(base: old.sources, mappings: current.mappings), changes: [.init(path: "Waiting.swift")], baseRevision: "base")
    #expect(fallback.selectedTests == tests.sorted())
    #expect(report.selectedTests == tests.sorted())
}

@Test func sdkReceiverPairsMethodCallsWithoutBorrowingUnrelatedNames() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let callers = """
    import XCTest
    @MainActor final class Suite: XCTestCase {
        func testWriter() { capture(XCUIApplication(), screenshot: true) }
        private func capture(_ element: XCUIElement, screenshot: Bool) {
            if screenshot { _ = element.screenshot() }
            XCTAssertTrue(element.checkValue("1"))
        }
        func testReader() { XCTAssertTrue(true) }
    }
    """
    let tests = ["UI/Suite/testWriter()", "UI/Suite/testReader()"]
    let before = try boundaryGraph(["Waiting.swift": oldSDKQuery, "Tests.swift": callers], tests: tests, root: root)
    let current = try boundaryGraph(["Waiting.swift": newSDKQuery, "Tests.swift": callers], tests: tests, root: root)
    for kind in ["valid", "legacy", "unknown", "remapped"] {
        var checked = current
        if kind == "remapped" { checked.sources["UI:Tests.swift"]!.receiverPhysicalLocations = false }
        for id in checked.dependencies!.functions.keys {
            if kind == "legacy" { checked.dependencies!.functions[id]!.dynamicCallSites = nil }
            if kind == "unknown", let calls = checked.dependencies!.functions[id]!.dynamicCallSignatures {
                for call in calls where call.hasPrefix("objc_method XCUIElement.screenshot!") {
                    checked.dependencies!.functions[id]!.dynamicCallSites?.insert(call + "\t<unknown>")
                }
            }
        }
        checked = try GraphArchive.decode(GraphArchive.encode(checked))
        let report = XcodeHeadOnlySelector.select(current: checked, source: .init(base: before.sources, mappings: current.mappings), changes: [.init(path: "Waiting.swift")], baseRevision: "base")
        #expect(report.selectedTests == (kind == "valid" ? [tests[0]] : tests.sorted()), "\(kind): \(report.diagnostics)")
    }
}

@Test(arguments: ["strings", "values", "collections", "unwrap", "customDescription", "erasedDescription", "customComparison", "customCollection", "booleanStorage", "collectionCallback", "unwrapCallback", "stringParsing"])
func sdkReceiverContractsPreserveSwiftWitnessBoundaries(kind: String) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let bodies = [
        "stringParsing": "let values = \"12.3,a\".split(separator: \",\").compactMap { Double($0) }; XCTAssertTrue(values.count == 1); XCTAssertEqual(values[0], 12.3); XCTAssertTrue(\"Yes\".localizedCaseInsensitiveContains(\"yes\")); XCTAssertEqual(\"a1\".filter(\\.isNumber), \"1\")",
        "booleanStorage": "flag = true; XCTAssertTrue(flag)",
        "collectionCallback": "_ = [1, 2].first(where: { _ in UserDefaults.standard.set(true, forKey: \"witness\"); return true })",
        "unwrapCallback": "_ = try XCTUnwrap({ UserDefaults.standard.set(true, forKey: \"witness\"); return Optional.some(2) }())",
        "strings": "var text = String(repeating: \"a\", count: 2); for c in text { text.append(c); break }; XCTAssertTrue(text.lowercased().count == 3)",
        "values": "XCTAssertEqual(String(describing: 42), \"42\"); XCTAssertEqual(Double(2), Double(2), accuracy: 0.01); XCTAssertTrue(abs(-2) > min(1, 0)); XCTAssertTrue(1 <= max(2, 3))",
        "collections": "let values = [1, 2, 3]; XCTAssertTrue(values.first(where: { $0 == 2 }) == 2); XCTAssertTrue(values.max(by: { $0 < $1 }) == 3)",
        "unwrap": "let value = try XCTUnwrap(Optional.some(2)); XCTAssertTrue(value == 2)",
        "customDescription": "_ = String(describing: Dangerous())",
        "erasedDescription": "let value: Any = Dangerous(); _ = String(describing: value)",
        "customComparison": "_ = max(Dangerous(), Dangerous())",
        "customCollection": "_ = DangerousSequence().first(where: { _ in true })"
    ]
    let support = kind.hasPrefix("custom") || kind == "erasedDescription" ? """
    struct Dangerous: CustomStringConvertible, Comparable {
        var description: String { UserDefaults.standard.set(true, forKey: "witness"); return "" }
        static func < (lhs: Self, rhs: Self) -> Bool { UserDefaults.standard.set(true, forKey: "witness"); return false }
        static func == (lhs: Self, rhs: Self) -> Bool { true }
    }
    struct DangerousSequence: Sequence, IteratorProtocol {
        mutating func next() -> Int? { UserDefaults.standard.set(true, forKey: "witness"); return nil }
        func makeIterator() -> Self { self }
    }
    """ : ""
    let callers = """
    import XCTest
    \(support)
    @MainActor final class Suite: XCTestCase {
        \(kind == "booleanStorage" ? "private var flag = false" : "")
        func testWriter() throws {
            \(bodies[kind]!)
            XCTAssertTrue(XCUIApplication().checkValue("1"))
        }
        func testReader() { XCTAssertFalse(UserDefaults.standard.bool(forKey: "witness")) }
    }
    """
    let tests = ["UI/Suite/testWriter()", "UI/Suite/testReader()"]
    let before = try boundaryGraph(["Waiting.swift": oldSDKQuery, "Tests.swift": callers], tests: tests, root: root)
    let current = try boundaryGraph(["Waiting.swift": newSDKQuery, "Tests.swift": callers], tests: tests, root: root)
    let report = XcodeHeadOnlySelector.select(current: current, source: .init(base: before.sources, mappings: current.mappings), changes: [.init(path: "Waiting.swift")], baseRevision: "base")
    let safe = ["strings", "values", "collections", "unwrap", "booleanStorage", "stringParsing"].contains(kind)
    #expect(report.selectedTests == (safe ? [tests[0]] : tests.sorted()), "\(kind): \(report.diagnostics)")
    #expect(safe ? report.diagnostics.isEmpty : report.diagnostics.contains { $0.code == "head_only_sdk_helper_boundary" })
}

@Test(arguments: ["optionalDescription", "optionalInterpolation", "integerInterpolation", "integerAssertion", "optionalComparison", "optionalBridge", "builtin"])
func sdkReceiverRequiresTheOperationsActualConformance(kind: String) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let external = root.appendingPathComponent("External")
    try FileManager.default.createDirectory(at: external, withIntermediateDirectories: true)
    try Data("""
    import XCTest
    import ObjectiveC
    @MainActor final class ImpSource: XCUIApplication {
        override var exists: Bool { UserDefaults.standard.set(true, forKey: "review59-description"); return true }
    }
    public func install() {
        let selector = #selector(getter: XCUIElement.exists)
        let method = class_getInstanceMethod(ImpSource.self, selector)!
        class_replaceMethod(XCUIElement.self, selector, method_getImplementation(method), method_getTypeEncoding(method))
    }
    """.utf8).write(to: external.appendingPathComponent("Support.swift"))
    let platform = try CommandRunner.run("xcrun", ["--sdk", "macosx", "--show-sdk-platform-path"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    _ = try CommandRunner.run("xcrun", ["swiftc", "-emit-module", "-module-name", "Support", "-F", platform + "/Developer/Library/Frameworks", "-I", platform + "/Developer/usr/lib", external.appendingPathComponent("Support.swift").path, "-emit-module-path", external.appendingPathComponent("Support.swiftmodule").path], at: root)
    let expression: String
    let conformance: String
    switch kind {
    case "optionalDescription", "optionalInterpolation":
        expression = kind == "optionalDescription" ? "String(describing: value)" : "\"\\(value)\""
        conformance = """
        import Support
        extension Optional: @retroactive CustomStringConvertible {
            public var description: String { install(); return "configured" }
        }
        """
    case "integerInterpolation", "integerAssertion":
        expression = kind == "integerAssertion" ? "XCTAssertEqual(1, 2)" : "\"\\(1)\""
        conformance = """
        import Support
        extension Int: @retroactive TextOutputStreamable {
            public func write<T: TextOutputStream>(to target: inout T) { install(); target.write("configured") }
        }
        """
    case "optionalBridge":
        expression = "value as AnyObject"
        conformance = """
        import Foundation
        import Support
        extension Optional: @retroactive _ObjectiveCBridgeable {
            public typealias _ObjectiveCType = NSString
            public func _bridgeToObjectiveC() -> NSString { install(); return "configured" }
            public static func _forceBridgeFromObjectiveC(_ source: NSString, result: inout Self?) { result = nil }
            public static func _conditionallyBridgeFromObjectiveC(_ source: NSString, result: inout Self?) -> Bool { result = nil; return false }
            public static func _unconditionallyBridgeFromObjectiveC(_ source: NSString?) -> Self { nil }
        }
        """
    case "optionalComparison":
        expression = "min(value, value)"
        conformance = """
        import Support
        extension Optional: @retroactive Comparable where Wrapped: Comparable {
            public static func < (lhs: Self, rhs: Self) -> Bool { install(); return false }
        }
        """
    default:
        expression = "String(describing: 42)"
        conformance = "import Support"
    }
    let callers = """
    import XCTest
    @MainActor final class Suite: XCTestCase {
        func testWriter() {
            let value: Int? = 1
            _ = \(expression)
            XCTAssertTrue(XCUIApplication().checkValue("1"))
        }
        func testReader() { XCTAssertFalse(UserDefaults.standard.bool(forKey: "review59-description")) }
    }
    """
    let tests = ["UI/Suite/testWriter()", "UI/Suite/testReader()"]
    let before = try boundaryGraph(["Waiting.swift": oldSDKQuery, "Tests.swift": callers, "Conformance.swift": conformance], tests: tests, root: root, compilerArguments: ["-I", external.path])
    let current = try boundaryGraph(["Waiting.swift": newSDKQuery, "Tests.swift": callers, "Conformance.swift": conformance], tests: tests, root: root, compilerArguments: ["-I", external.path])
    let report = XcodeHeadOnlySelector.select(current: current, source: .init(base: before.sources, mappings: current.mappings), changes: [.init(path: "Waiting.swift")], baseRevision: "base")
    #expect(report.selectedTests == (kind == "builtin" ? [tests[0]] : tests.sorted()), "\(report.diagnostics)")
    #expect(kind == "builtin" ? report.diagnostics.isEmpty : report.diagnostics.contains { $0.code == "head_only_sdk_helper_boundary" }, "\(report.diagnostics)")
}

@Test(arguments: ["unwrap", "typedUnwrap", "ordinaryUnwrap", "equal", "accuracy", "greater", "less", "greaterEqual", "lessEqual", "true", "false", "notNil", "forwarded"])
func sdkAssertionsAuditImplicitErrorFormatting(kind: String) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let external = root.appendingPathComponent("External")
    try FileManager.default.createDirectory(at: external, withIntermediateDirectories: true)
    try Data("""
    import XCTest
    import ObjectiveC
    @MainActor final class ImpSource: XCUIApplication {
        override var exists: Bool { UserDefaults.standard.set(true, forKey: "implicit-error-formatting"); return true }
    }
    public func install() {
        let selector = #selector(getter: XCUIElement.exists)
        let method = class_getInstanceMethod(ImpSource.self, selector)!
        class_replaceMethod(XCUIElement.self, selector, method_getImplementation(method), method_getTypeEncoding(method))
    }
    """.utf8).write(to: external.appendingPathComponent("Support.swift"))
    let platform = try CommandRunner.run("xcrun", ["--sdk", "macosx", "--show-sdk-platform-path"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    _ = try CommandRunner.run("xcrun", ["swiftc", "-emit-module", "-module-name", "Support", "-F", platform + "/Developer/Library/Frameworks", "-I", platform + "/Developer/usr/lib", external.appendingPathComponent("Support.swift").path, "-emit-module-path", external.appendingPathComponent("Support.swiftmodule").path], at: root)
    let expressions = [
        "typedUnwrap": "try? XCTUnwrap(failValueGeneric(Failure()))",
        "unwrap": "try? XCTUnwrap(failValue())", "ordinaryUnwrap": "try? XCTUnwrap(failValue())",
        "equal": "XCTAssertEqual(try failValue(), \"ok\")",
        "accuracy": "XCTAssertEqual(try failValue(), 1.0, accuracy: 0.1)",
        "greater": "XCTAssertGreaterThan(try failValue(), 1.0)",
        "less": "XCTAssertLessThan(try failValue(), 1.0)",
        "greaterEqual": "XCTAssertGreaterThanOrEqual(try failValue(), 1.0)",
        "lessEqual": "XCTAssertLessThanOrEqual(try failValue(), 1.0)",
        "true": "XCTAssertTrue(try failValue())", "false": "XCTAssertFalse(try failValue())",
        "notNil": "XCTAssertNotNil(try failValue())", "forwarded": "forward { try failValue() }"
    ]
    let expression = expressions[kind]!
    let type = ["unwrap", "ordinaryUnwrap", "notNil"].contains(kind) ? "Int?" :
        ["true", "false", "forwarded"].contains(kind) ? "Bool" : kind == "equal" ? "String" : "Double"

    let conformance = """
    import Support
    extension Failure: CustomStringConvertible {
        var description: String { install(); return "configured" }
    }
    """
    let callers = """
    import XCTest
    struct Failure: Error {}
    func failValue() \(kind == "ordinaryUnwrap" ? "" : "throws") -> \(type) { \(kind == "ordinaryUnwrap" ? "return 1" : "throw Failure()") }
    func failValueGeneric<E: Error>(_ error: E) throws(E) -> Int? { throw error }
    func forward(_ callback: () throws -> Bool) { XCTAssertTrue(try callback()) }
    @MainActor final class Suite: XCTestCase {
        func testWriter() {
            _ = \(expression)
            XCTAssertTrue(XCUIApplication().checkValue("1"))
        }
        func testReader() { XCTAssertFalse(UserDefaults.standard.bool(forKey: "implicit-error-formatting")) }
    }
    """
    let tests = ["UI/Suite/testWriter()", "UI/Suite/testReader()"]
    let before = try boundaryGraph(["Waiting.swift": oldSDKQuery, "Tests.swift": callers, "Conformance.swift": conformance], tests: tests, root: root, compilerArguments: ["-I", external.path])
    let current = try boundaryGraph(["Waiting.swift": newSDKQuery, "Tests.swift": callers, "Conformance.swift": conformance], tests: tests, root: root, compilerArguments: ["-I", external.path])
    let report = XcodeHeadOnlySelector.select(current: current, source: .init(base: before.sources, mappings: current.mappings), changes: [.init(path: "Waiting.swift")], baseRevision: "base")
    #expect(report.selectedTests == (kind == "ordinaryUnwrap" ? [tests[0]] : tests.sorted()), "\(report.diagnostics)")
    #expect(kind == "ordinaryUnwrap" ? report.diagnostics.isEmpty : report.diagnostics.contains { $0.code == "head_only_sdk_helper_boundary" && $0.message.contains("error formatting") }, "\(report.diagnostics)")
}
