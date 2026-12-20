// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import Testing
@testable import TestImpact

private func runtimeEffectReasons(_ current: XcodeTestGraph) throws -> [String: String] {
    let paths = Set(current.sources.keys.map { String($0.dropFirst(3)) })
    let blobs = try Dictionary(uniqueKeysWithValues: current.sources.map { key, source in
        (String(key.dropFirst(3)), try #require(source.sourceBlobIDs?.first))
    })
    let evidence = HeadOnlyRuntimeSourceEvidence(baseRevision: "base", headRevision: "head", changedPaths: paths,
        sourcePaths: paths, regularSourcePaths: paths, sourceBlobIDs: blobs,
        structuralFailure: nil, buildInputPaths: [], archiveBuildInputs: [])
    var retained: [String: String] = [:]
    try #require(XCTestSelectorDispatch.blocker(module: "UI", current: current, base: current.sources, evidence: evidence,
        names: ["oldHelper"], excluded: Set(current.tests), retainedByRuntime: &retained) == nil)
    return retained
}

@Test func unknownEffectsRequirePositiveContracts() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let test = "UI/Cases/testValue()"
    let source = """
    import XCTest
    class Support {}
    final class Derived: Support {}
    final class Cases: XCTestCase {
        func testValue() {
            _ = [1, 2].count
            let counts = ["key": 1]
            XCTAssertTrue(counts.keys.sorted().first == "key")
        }
    }
    """
    let graph = try boundaryGraph(["Cases.swift": source], tests: [test], root: root)
    #expect(try runtimeEffectReasons(graph).isEmpty)
    let roots = try #require(graph.dependencies?.tests[test])
    for symbol in ["UnlistedSDKFunction", "$s10Foundation22unlistedRuntimeEffectsyyF"] {
        var current = graph
        for id in roots {
            current.dependencies?.functions[id]?.compilerReferences?.insert(symbol)
            current.dependencies?.functions[id]?.dependencies.insert(symbol)
        }
        #expect(try runtimeEffectReasons(current)[test]?.contains("Unmodeled external callback effects") == true)
    }
    for signatures: Set<String>? in [["objc_method UnlistedSDK.consume : (UnlistedSDK) -> () -> ()"], nil] {
        var current = graph
        for id in roots { current.dependencies?.functions[id]?.dynamicCallSignatures = signatures }
        #expect(try runtimeEffectReasons(current)[test] != nil)
    }
    var legacy = graph
    for id in roots { legacy.dependencies?.functions[id]?.receiverErrorEffects = nil }
    #expect(try runtimeEffectReasons(legacy)[test] != nil)
    legacy = graph
    for id in roots { legacy.dependencies?.functions[id]?.receiverGenericCalls = nil }
    #expect(try runtimeEffectReasons(legacy)[test] != nil)
    legacy = graph
    for id in roots { legacy.dependencies?.functions[id]?.compilerReferences = nil }
    #expect(try runtimeEffectReasons(legacy)[test] != nil)
    legacy = graph
    for id in roots { legacy.dependencies?.functions[id]?.dynamicDeclarations.insert("UnlistedSDK.consume") }
    #expect(try runtimeEffectReasons(legacy)[test] != nil)
    legacy.dependencies?.tests[test] = []
    #expect(try runtimeEffectReasons(legacy)[test] != nil)
    legacy = graph
    for id in roots { legacy.dependencies?.functions[id]?.regions = [] }
    #expect(try runtimeEffectReasons(legacy)[test] != nil)
}

@Test(arguments: [false, true]) func immediateCollectionCallbacksRequireCompleteSourceProof(stored: Bool) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = """
    import XCTest
    func observeSource() { _ = try? String(contentsOfFile: #filePath, encoding: .utf8) }
    \(stored ? "var cached: (Int) -> Int = { observeSource(); return $0 }; func useCached() { _ = [1, 2].map(cached) }" : "")
    final class Cases: XCTestCase {
        func testImmediate() { _ = [1, 2].map { $0 + 1 } }
        func testReader() { _ = [1, 2].map { observeSource(); return $0 } }
        func testIndependent() { _ = [1, 2].count }
        \(stored ? "func testCached() { useCached() }" : "")
    }
    """
    let names = ["Immediate", "Reader", "Independent"] + (stored ? ["Cached"] : [])
    let tests = names.map { "UI/Cases/test" + $0 + "()" }
    let captured = try boundaryGraph(["Cases.swift": source], tests: tests, root: root)
    for graph in [captured, try GraphArchive.decode(GraphArchive.encode(captured))] {
        let reasons = try runtimeEffectReasons(graph)
        #expect(reasons[tests[1]] != nil)
        #expect(reasons[tests[2]] == nil)
        #expect((reasons[tests[0]] != nil) == stored)
        if stored { #expect(reasons[tests[3]] != nil) }
        var legacy = graph
        legacy.sources["UI:Cases.swift"]?.ownershipInlineCallbacks = nil
        #expect(try runtimeEffectReasons(legacy)[tests[0]] != nil)
        legacy.mappings?.helperOwnershipRules = [.init(target: "UI", source: "Cases.swift", declaration: "Cases.oldHelper",
            callers: [tests[1]], sharedState: [], excluding: [tests[0]], rationale: "Fixture")]
        _ = try CommandRunner.run("git", ["init", "-q"], at: root)
        _ = try CommandRunner.run("git", ["add", "Cases.swift"], at: root)
        _ = try CommandRunner.run("git", ["-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "--allow-empty", "-qm", "source"], at: root)
        try legacy.refreshLegacyComparisonSyntax(paths: ["Cases.swift"], revision: "HEAD", root: root)
        #expect(try runtimeEffectReasons(legacy) == reasons)
    }
}

@Test func runnerObserversBlockOwnershipExclusions() {
    for declaration in ["final class Observer: NSObject, XCTestObservation {}", "let center = XCTestObservationCenter.shared"] {
        let source = SwiftSourceSnapshot.parse("import XCTest\n" + declaration, path: "Observer.swift", module: "UI")
        #expect(XCTestSourceFileAccess.RunnerInputs.valueLifetimeBlocker(in: source, path: "Observer.swift")?.contains("XCTest observer") == true)
    }
    for operation in ["object_setClass", "objc_allocateClassPair", "class_addMethod", "imp_implementationWithBlock"] {
        let source = SwiftSourceSnapshot.parse("import Foundation\nlet operation = " + operation, path: "Runtime.swift", module: "UI")
        #expect(XCTestSourceFileAccess.RunnerInputs.valueLifetimeBlocker(in: source, path: "Runtime.swift")?.contains("runtime metadata") == true)
    }
}

@Test func cachedSwiftValuesRequireClosedCocoaStorage() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = """
    import XCTest
    final class SourceString: NSString {
        override var length: Int { _ = try? String(contentsOfFile: #filePath, encoding: .utf8); return 2048 }
        override func character(at index: Int) -> unichar {
            _ = try? String(contentsOfFile: #filePath, encoding: .utf8); return 65
        }
        override func copy(with zone: NSZone? = nil) -> Any { self }
    }
    var cached: String?
    final class Cases: XCTestCase {
        func testSeed() { cached = SourceString() as String }
        func testCount() { _ = cached!.count }
        func testLowercase() { _ = cached!.lowercased() }
        func testEqual() { _ = cached! == String(repeating: "A", count: 2048) }
        func testAssertion() { XCTAssertEqual(cached!, String(repeating: "A", count: 2048)) }
        func testIndependent() { _ = CGRect.zero }
    }
    """
    let tests = ["Seed", "Count", "Lowercase", "Equal", "Assertion", "Independent"].map { "UI/Cases/test" + $0 + "()" }
    let captured = try boundaryGraph(["Cases.swift": source], tests: tests, root: root)
    for graph in [captured, try GraphArchive.decode(GraphArchive.encode(captured))] {
        let reasons = try runtimeEffectReasons(graph)
        #expect(Set(reasons.keys) == Set(tests.dropLast()))
    }
}

@Test func ownershipAuditsImplicitXCTestReportingCallbacks() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let path = "Cases.swift", key = "UI:" + path, test = "UI/Cases/testValue()"
    let source = """
    import XCTest
    final class Cases: XCTestCase {
        override func record(_ issue: XCTIssue) { _ = try? String(contentsOfFile: #filePath, encoding: .utf8) }
        func testValue() { XCTAssertTrue(false) }
    }
    """
    let graph = try boundaryGraph([path: source], tests: [test], root: root)
    let snapshot = try #require(graph.sources[key])
    let evidence = HeadOnlyRuntimeSourceEvidence(baseRevision: "base", headRevision: "head", changedPaths: [path],
        sourcePaths: [path], regularSourcePaths: [path], sourceBlobIDs: [path: try #require(snapshot.sourceBlobIDs?.first)],
        structuralFailure: nil, buildInputPaths: [], archiveBuildInputs: [])
    for current in [graph, try GraphArchive.decode(GraphArchive.encode(graph))] {
        var retained: [String: String] = [:]
        #expect(XCTestSelectorDispatch.blocker(module: "UI", current: current, base: current.sources, evidence: evidence,
            names: ["oldHelper"], excluded: [test], retainedByRuntime: &retained)?.contains("XCTest framework callback") == true)
    }
    for declaration in ["extension XCTestCase { @objc(description) var sourceSummary: String { \"source\" } }",
                        "typealias Case = XCTestCase; extension Case { @objc(description) var sourceSummary: String { \"source\" } }"] {
        let file = SwiftSourceSnapshot.parse("import XCTest\n" + declaration, path: path, module: "UI")
        #expect(XCTestCallbackIsolation.blocker(revisions: [[file], [file]])?.contains("Objective-C callback") == true)
    }
}
