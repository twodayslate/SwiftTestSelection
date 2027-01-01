// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

@Test(arguments: ["payload", "filesystem", "stateful", "skip", "repeat", "catch", "escape", "nested"])
func compiledBorrowedTaskLocalContinuations(scenario: String) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("borrowed-tasklocal-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let compiler = try CommandRunner.run("xcrun", ["--find", "swiftc"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let plugins = URL(fileURLWithPath: compiler).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("lib/swift/host/plugins/testing")
    let operation: String
    switch scenario {
    case "skip": operation = "if shared { return }; try await run()"
    case "repeat": operation = "try await run(); try await run()"
    case "catch": operation = "do { try await forward(run) } catch {}"
    case "escape": operation = "try await withoutActuallyEscaping(run) { escaped in try await Task { try await escaped() }.value }"
    case "nested": operation = "try await Scope.$value.withValue(nil) { try await run() }"
    default: operation = "try await run()"
    }
    let setup = scenario == "filesystem" ? """
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        """ : ""
    let state = scenario == "stateful" ? "defer { shared = true }" : ""
    let files = ["Traits.swift": """
    import Foundation
    import Testing
    nonisolated(unsafe) var shared = false
    enum Failure: Error { case setup }
    struct Payload: Sendable { let id: UUID; let factory: @Sendable () -> String }
    enum Scope { @TaskLocal static var value: Payload? }
    func forward(_ run: @Sendable () async throws -> Void) async throws {
        if shared { throw Failure.setup }
        try await run()
    }
    struct Marker: TestTrait, SuiteTrait, TestScoping {
        var isRecursive: Bool { true }
        func scopeProvider(for test: Test, testCase: Test.Case?) -> Self? { testCase == nil ? nil : self }
        func provideScope(for test: Test, testCase: Test.Case?, performing run: @Sendable () async throws -> Void) async throws {
            \(setup)
            \(state)
            let payload = Payload(id: UUID(), factory: { "owned" })
            try await Scope.$value.withValue(payload) { \(operation) }
        }
    }
    """, "Tests.swift": """
    import Testing
    @Suite(Marker()) struct Scoped { @Test func one() {} }
    struct Other { @Test func two() {} }
    """]
    let captured = try boundaryGraph(files, tests: ["UI/Scoped/one()", "UI/Other/two()"], root: root,
        compilerArguments: ["-plugin-path", plugins.path], allowTestDiagnostics: true, compiler: compiler)
    let graph = try #require(captured.dependencies)
    let implementation = try #require(graph.functions.values.first { $0.name == "Marker.provideScope(for:testCase:performing:)" })
    #if compiler(>=6.4)
    let sdkSupported = true
    #else
    let sdkSupported = false
    #endif
    let expected = sdkSupported && ["payload", "filesystem", "stateful", "nested"].contains(scenario)
    for data in [try GraphArchive.encode(captured), try JSONEncoder().encode(captured)] {
        let restored = try #require(GraphArchive.decode(data).dependencies)
        #expect(SwiftTestingRuntimeProof.continuationBounded(implementation.id, in: restored) == expected, "\(scenario)")
        // This ownership proof cannot waive payload construction, file effects,
        // reference lifetime or shared writes, even in its positive cases.
        #expect(!SwiftTestingRuntimeProof.bounded([implementation.id], in: restored, scope: true))
        if expected {
            #expect(implementation.swiftTestingScopeFlow?.taskLocalOperation == true)
            for fault in ["wrapper", "implementation", "key", "shadow", "missingFlow", "missingABI"] {
                var changed = restored
                switch fault {
                case "wrapper": changed.functions[SwiftTestingTaskLocalProof.withValue]?.swiftTestingTaskLocal = nil
                case "implementation": changed.functions[SwiftTestingTaskLocalProof.implementation]?.swiftTestingTaskLocal = nil
                case "key": changed.functions[SwiftTestingTaskLocalProof.key]?.swiftTestingTaskLocal = nil
                case "shadow": changed.functions[SwiftTestingTaskLocalProof.withValue]?.regions = [.init(path: "Shadow.swift", startLine: 1, endLine: 1)]
                case "missingABI": changed.functions[implementation.id]?.swiftTestingScopeFlow?.taskLocalOperation = nil
                default: changed.functions[implementation.id]?.swiftTestingScopeFlow = nil
                }
                #expect(!SwiftTestingRuntimeProof.continuationBounded(implementation.id, in: changed), "\(fault)")
            }
        }
    }
    if expected {
        let sil = try String(contentsOf: root.appendingPathComponent("UI.sil"), encoding: .utf8)
        for (before, after) in [("[on_stack]", ""), ("mark_dependence", "unverified_dependence"),
                                ("@caller_isolated @noescape @async @callee_guaranteed", "@caller_isolated @async @callee_guaranteed")] {
            #expect(sil.contains(before))
            let changed = SILParser.parse(sil.replacingOccurrences(of: before, with: after), module: "UI", sourceRoot: root)
            var projection = graph
            projection.functions[implementation.id]?.swiftTestingScopeFlow = changed.functions[implementation.id]?.swiftTestingScopeFlow
            #expect(!SwiftTestingRuntimeProof.continuationBounded(implementation.id, in: projection), "\(before)")
        }
    }
}
