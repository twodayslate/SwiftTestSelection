// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

@Test(arguments: ["throwingSetup", "statefulSetup", "opaqueSetup", "requiredSetup", "requiredSetupAndDefer", "swallowedFailure", "doubleRun", "normalSkip", "alwaysThrow", "alwaysTrap", "propagatedSetup", "swallowedForwardFailure", "nestedPropagatedSetup", "nestedSwallowedSetup", "throwAfterRun"])
func compiledScopesDistinguishSetupFailureFromSkippedExecution(scenario: String) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("scope-setup-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let compiler = try CommandRunner.run("xcrun", ["--find", "swiftc"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let plugins = URL(fileURLWithPath: compiler).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("lib/swift/host/plugins/testing")
    let invocation = "try await run()"
    let body: String
    switch scenario {
    case "requiredSetup": body = "try #require(ready()); " + invocation
    case "requiredSetupAndDefer": body = "defer { shared = true }; try #require(ready()); " + invocation
    case "swallowedFailure": body = "do { try setup(false) } catch { return }; " + invocation
    case "doubleRun": body = "try setup(false); " + invocation + "; " + invocation
    case "normalSkip": body = "if testCase != nil { return }; " + invocation
    case "alwaysThrow": body = "throw SetupFailure.failed"
    case "alwaysTrap": body = "fatalError(\"No continuation\")"
    case "propagatedSetup": body = "try await forward(run)"
    case "swallowedForwardFailure": body = "do { try await forward(run) } catch {}"
    case "nestedPropagatedSetup": body = "try await propagate(run)"
    case "nestedSwallowedSetup": body = "do { try await propagate(run) } catch {}"
    case "throwAfterRun": body = invocation + "; throw SetupFailure.failed"
    default: body = "try setup(false); " + invocation
    }
    let effect = scenario == "statefulSetup" ? "shared = true; " : (scenario == "opaqueSetup" ? "opaque(); " : "")
    let files = ["Traits.swift": """
    import Testing
    enum SetupFailure: Error { case failed }
    func ready() -> Bool { true }
    nonisolated(unsafe) var shared = false
    @_silgen_name("runtime_setup_effect") func opaque()
    func setup(_ fail: Bool) throws { \(effect)if fail { throw SetupFailure.failed } }
    func forward(_ run: @Sendable () async throws -> Void) async throws {
        try setup(false)
        try await run()
    }
    func propagate(_ run: @Sendable () async throws -> Void) async throws {
        try await forward(run)
    }
    struct Marker: TestTrait, SuiteTrait, TestScoping {
        var isRecursive: Bool { true }
        func scopeProvider(for test: Test, testCase: Test.Case?) -> Self? {
            testCase == nil ? nil : self
        }
        func provideScope(for test: Test, testCase: Test.Case?,
                          performing run: @Sendable () async throws -> Void) async throws {
            \(body)
        }
    }
    """, "Tests.swift": """
    import Testing
    @Suite(Marker()) struct Scoped { @Test func one() {} }
    struct Other { @Test func two() { let _ = 2 } }
    """]
    var link: [String] = []
    if scenario == "opaqueSetup" {
        let source = root.appendingPathComponent("opaque.c"), object = root.appendingPathComponent("opaque.o")
        try Data("void runtime_setup_effect(void) {}".utf8).write(to: source)
        _ = try CommandRunner.run("xcrun", ["clang", "-c", source.path, "-o", object.path], at: root)
        link = [object.path]
    }
    let tests = ["UI/Scoped/one()", "UI/Other/two()"]
    let captured = try boundaryGraph(files, tests: tests, root: root,
        compilerArguments: ["-plugin-path", plugins.path], allowTestDiagnostics: true, compiler: compiler, linkArguments: link)
    let graph = try #require(captured.dependencies)
    let implementation = try #require(graph.functions.values.first {
        $0.name == "Marker.provideScope(for:testCase:performing:)"
    })
    let bounded = ["throwingSetup", "statefulSetup", "opaqueSetup", "requiredSetup", "requiredSetupAndDefer", "propagatedSetup", "nestedPropagatedSetup", "throwAfterRun"].contains(scenario)
    for data in [try GraphArchive.encode(captured), try JSONEncoder().encode(captured)] {
        let restored = try #require(GraphArchive.decode(data).dependencies)
        #expect(SwiftTestingRuntimeProof.continuationBounded(implementation.id, in: restored) == bounded, "\(scenario)")
        if bounded {
            #expect(restored.functions[implementation.id]?.swiftTestingScopeFlow?.version == 4)
            for fault in ["missing", "version", "callee", "errorBounds", "errorPropagation"] {
                var changed = restored
                switch fault {
                case "missing": changed.functions[implementation.id]?.swiftTestingScopeFlow = nil
                case "version": changed.functions[implementation.id]?.swiftTestingScopeFlow?.version = 0
                case "errorBounds": changed.functions[implementation.id]?.swiftTestingScopeFlow?.errorMaySkipContinuation = nil
                case "errorPropagation": changed.functions[implementation.id]?.swiftTestingScopeFlow?.escapingForwardedErrors = nil
                default: changed.functions[implementation.id]?.swiftTestingScopeFlow?.forwards["unverified"] = 0
                }
                #expect(!SwiftTestingRuntimeProof.continuationBounded(implementation.id, in: changed), "\(fault)")
            }
        }
        if ["statefulSetup", "opaqueSetup", "requiredSetupAndDefer"].contains(scenario) {
            #expect(!SwiftTestingRuntimeProof.bounded([implementation.id], in: restored, scope: true))
            #expect(restored.testDiagnostics[tests[0]]?.isEmpty == false)
        }
    }
}
