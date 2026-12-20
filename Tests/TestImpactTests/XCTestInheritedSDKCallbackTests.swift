// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import Testing
@testable import TestImpact

@Test func inheritedSDKMethodsRequirePositiveCallbackContracts() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let path = "Cases.swift", key = "UI:" + path
    let source = """
    import XCTest
    import Foundation
    final class SourceTransformer: ValueTransformer {
        override class func allowsReverseTransformation() -> Bool { true }
        override func transformedValue(_ value: Any?) -> Any? {
            _ = try? String(contentsOfFile: #filePath, encoding: .utf8)
            return value
        }
    }
    final class Cases: XCTestCase {
        func testInherited() {
            let transformer: ValueTransformer = SourceTransformer()
            _ = transformer.reverseTransformedValue(nil)
        }
        func testMethodReference() {
            let transformer: ValueTransformer = SourceTransformer()
            let reverse = transformer.reverseTransformedValue
            _ = reverse(nil)
        }
    }
    """
    let tests = ["Inherited", "MethodReference"].map { "UI/Cases/test" + $0 + "()" }
    let captured = try boundaryGraph([path: source], tests: tests, root: root)
    for current in [captured, try GraphArchive.decode(GraphArchive.encode(captured))] {
        let graph = try #require(current.dependencies), snapshot = try #require(current.sources[key])
        var inputs = XCTestSourceFileAccess.RunnerInputs(changedPaths: [path], repositoryModules: ["UI"], formattingExtensions: [])
        try #require(inputs.record(base: snapshot, head: snapshot, path: path) == nil)
        let effects = XCTestRuntimeEffects(graph: graph, inputs: inputs, revisions: [current.sources, current.sources],
            keys: [key], predicateSites: [:], codingSites: [:], expectationOwners: [:], noncopyingArrayModules: [])
        for test in tests {
            // The veto audit has no edge to transformedValue. The positive
            // contract audit must independently reject the inherited SDK call.
            if test == tests[0] {
                #expect(XCTestSelectorDispatch.compilerBlocker(for: test, graph: graph, fileInputs: inputs, perEntry: true) == nil)
                #expect(effects.blocker(for: test, perEntry: true)?.contains("Unmodeled SDK") == true)
            } else {
                #expect(effects.blocker(for: test, perEntry: true) != nil)
            }
        }
    }
}
