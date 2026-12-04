// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import Testing
@testable import TestImpact

@Test func predicateExpectationKeepsOnlyCallersThatCanEnterAnObjectGetter() throws {
    let source = """
    import XCTest
    final class Cases: XCTestCase {
        func testConstructor() {
            _ = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "current"), object: self)
        }
        func testFactory() {
            let p = NSPredicate(format: "label == nil")
            _ = expectation(for: p, evaluatedWith: self)
        }
        func testValue() {
            _ = XCTNSPredicateExpectation(predicate: NSPredicate(value: true), object: self)
        }
        func testBlock() {
            _ = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in true }, object: self)
        }
        func testNil() {
            _ = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == nil"), object: nil)
        }
        func testStore() {
            let p = NSPredicate(format: "label == nil")
            Record().record(predicate: p, object: self)
            discard(predicate: p, object: self)
        }
        func testIndependent() {}
    }
    """
    let path = "Cases.swift"
    func parse(_ text: String) -> SwiftSourceSnapshot {
        SwiftSourceSnapshot.parse(text, path: path, module: "UI")
    }
    let head = parse(source)
    let library = parse("struct Record { func record(predicate: NSPredicate, object: Any) {} }; func discard(predicate: NSPredicate, object: Any) {}")
    let files = ["UI:Cases.swift": head, "UI:Record.swift": library]
    let free = try #require(head.ownershipPredicateAudit?.namedFormats.first { $0.name == "discard" })
    #expect(free.isOrdinaryFunction(module: "UI", in: files, runnerKeys: Set(files.keys)))
    let method = XCTestPredicateDispatch.ValueMethod(receiver: "Record", signature: "record(predicate:object:)")
    #expect(head.ownershipPredicateAudit?.requiredMethods.contains(method) == true)
    #expect(XCTestPredicateDispatch.verifies(method, module: "UI", in: files, runnerKeys: Set(files.keys)))
    let current = parse(source.replacingOccurrences(of: #"NSPredicate(format: "label == nil")"#, with: "NSPredicate(value: true)"))
    func readers(_ snapshot: SwiftSourceSnapshot, base: SwiftSourceSnapshot) throws -> Set<String> {
        var inputs = XCTestSourceFileAccess.RunnerInputs(changedPaths: [path], repositoryModules: ["UI"])
        try #require(inputs.record(base: base, head: snapshot, path: path) == nil)
        return Set(snapshot.units.compactMap { unit in
            guard let name = unit.helperCallableName else { return nil }
            let function = FunctionNode(id: name, module: "UI", name: name, regions: [unit.region])
            return inputs.observesSource(function) ? name : nil
        })
    }
    #expect(try readers(head, base: head) == ["testConstructor", "testFactory"])
    #expect(try readers(current, base: current) == ["testConstructor"])
    #expect(try readers(current, base: parse("\n" + source)) == ["testConstructor", "testFactory"])
}

@Test func macOSProcessLaunchesRemainInOwnershipFallback() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = """
    import AppKit
    import XCTest
    final class Cases: XCTestCase {
        func testProcess() {
            let worker = Process()
            worker.launchPath = "/usr/bin/grep"
            worker.arguments = ["-Fq", "needle", ProcessInfo.processInfo.environment["REVIEWED_INPUT"]!]
            worker.launch()
            worker.waitUntilExit()
            XCTAssertEqual(worker.terminationStatus, 0)
        }
        func testFactory() { _ = Process.launchedProcess(launchPath: "/usr/bin/true", arguments: []) }
        func testRun() throws {
            let worker = Process()
            worker.launchPath = "/usr/bin/true"
            try worker.run()
        }
        func testWorkspace() { _ = NSWorkspace.shared.openFile("fixture") }
        func testIndependent() { _ = Process().isRunning }
    }
    """
    let names = ["testProcess", "testFactory", "testRun", "testWorkspace", "testIndependent"]
    let tests = names.map { "UI/Cases/" + $0 + "()" }
    let current = try boundaryGraph(["Cases.swift": source], tests: tests, root: root)
    let graph = try #require(current.dependencies)
    for test in tests.dropLast() {
        #expect(XCTestSelectorDispatch.compilerBlocker(for: test, graph: graph)?.contains("unverified runtime file inputs") == true, "\(test)")
    }
    #expect(XCTestSelectorDispatch.compilerBlocker(for: tests.last!, graph: graph) == nil)
}

@Test func elementFormatPredicatesRequireAnSDKAttribute() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = """
    import XCTest
    extension XCUIElement {
        @objc var projectMarker: String { "project" }
    }
    @MainActor final class Cases: XCTestCase {
        func testStandard() { standard(XCUIApplication()) }
        func testProject() { project(XCUIApplication()) }
        private func standard(_ subject: XCUIElement) {
            let p = NSPredicate(format: "label == nil OR enabled == true")
            _ = XCTNSPredicateExpectation(predicate: p, object: subject)
            _ = p.evaluate(with: subject)
        }
        private func project(_ subject: XCUIElement) {
            let p = NSPredicate(format: "projectMarker == nil")
            _ = XCTNSPredicateExpectation(predicate: p, object: subject)
            _ = p.evaluate(with: subject)
        }
    }
    """
    let path = "Cases.swift", id = "UI:" + path
    let tests = ["UI/Cases/testStandard()", "UI/Cases/testProject()"]
    let graph = try boundaryGraph([path: source], tests: tests, root: root)
    let file = try #require(graph.sources[id])
    let blob = try #require(file.sourceBlobIDs?.first)
    let evidence = HeadOnlyRuntimeSourceEvidence(baseRevision: "base", headRevision: "head", changedPaths: [path],
        sourcePaths: [path], regularSourcePaths: [path], sourceBlobIDs: [path: blob], structuralFailure: nil, buildInputPaths: [], archiveBuildInputs: [])
    func check(_ current: XcodeTestGraph, historical: SwiftSourceSnapshot? = nil) -> (String?, Set<String>) {
        var reasons: [String: String] = [:]
        let blocker = XCTestSelectorDispatch.blocker(module: "UI", current: current, base: historical.map { [id: $0] } ?? current.sources,
            evidence: evidence, names: ["oldHelper"], excluded: Set(tests), retainedByRuntime: &reasons)
        return (blocker, Set(reasons.keys))
    }
    let (failure, retained) = check(graph)
    #expect(failure == nil)
    #expect(retained == [tests[1]])
    #expect(file.ownershipPredicateAudit?.unverifiedPredicateSubjectOffsets?.count == 2)
    for declaration in ["extension XCUIElement { @objc(getLabel) var customMarker: String { \"override\" } }",
                        "typealias Base = XCUIElement; class ProjectElement: Base {}"] {
        let old = SwiftSourceSnapshot.parse(source + "\n" + declaration, path: path, module: "UI")
        #expect(check(graph, historical: old).0?.contains("KVC getter") == true)
    }

    var archived = graph
    archived.sources[id]?.ownershipPredicateAudit?.unverifiedPredicateSubjectOffsets = nil
    #expect(check(archived).0 != nil)
    archived.sources[id]?.ownershipExplicitPropertySelectors = nil
    archived.mappings?.helperOwnershipRules = [.init(target: "UI", source: path, declaration: "Cases.oldHelper",
        callers: [tests[0]], sharedState: [], excluding: [tests[1]], rationale: "Independent fixture")]
    _ = try CommandRunner.run("git", ["init", "-q"], at: root)
    _ = try CommandRunner.run("git", ["add", path], at: root)
    _ = try CommandRunner.run("git", ["-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-qm", "source"], at: root)
    try archived.refreshLegacyComparisonSyntax(paths: [path], revision: "HEAD", root: root)
    #expect(check(archived).0 == nil)
    #expect(check(archived).1 == [tests[1]])
}
