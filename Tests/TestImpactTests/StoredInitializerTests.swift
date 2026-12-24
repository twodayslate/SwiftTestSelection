// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

@Test func typedStoredInitializerPreservesOnlyTheDeclarationIdentity() throws {
    let before = "final class Counter { private let value: Int = 0 }"
    let after = before.replacingOccurrences(of: "= 0", with: "= 1")
    let old = try #require(SwiftSourceSnapshot.parse(before, path: "Counter.swift", module: "Core").units.first { $0.kind == "storedInitializer" })
    let new = try #require(SwiftSourceSnapshot.parse(after, path: "Counter.swift", module: "Core").units.first { $0.kind == "storedInitializer" })
    #expect(old.key == new.key)
    #expect(old.fingerprint != new.fingerprint)
    #expect(old.headOnlyBodySupported == true && new.headOnlyBodySupported == true)
    for source in [before.replacingOccurrences(of: ": Int", with: ": Int64"),
                   before.replacingOccurrences(of: "let value", with: "var value"),
                   before.replacingOccurrences(of: "let value", with: "let other")] {
        let changed = try #require(SwiftSourceSnapshot.parse(source, path: "Counter.swift", module: "Core").units.first { $0.kind == "storedInitializer" })
        #expect(changed.key != old.key)
    }
}

@Test(arguments: [
    "let value = 0", "let value: some Equatable = 0", "lazy var value: Int = 0",
    "static let value: Int = 0", "@Wrapper var value: Int = 0",
    "var value: Int = 0 { didSet {} }", "let first: Int = 0, second: Int = 1",
    "let value: Int = #line", "var value: Int { 0 }"
])
func unsupportedStoredInitializerRetainsDeclarationBoundary(member: String) {
    let source = "final class Counter { " + member + " }"
    #expect(!SwiftSourceSnapshot.parse(source, path: "Counter.swift", module: "Core").units.contains { $0.kind == "storedInitializer" })
}

@Test func enclosingMacrosAndGlobalStorageRetainDeclarationBoundary() {
    for source in ["let value: Int = 0", "@Observable final class Counter { let value: Int = 0 }",
                   "extension Counter { static let value: Int = 0 }"] {
        #expect(!SwiftSourceSnapshot.parse(source, path: "Counter.swift", module: "Core").units.contains { $0.kind == "storedInitializer" })
    }
}

@Test func storedInitializerUsesExactInstructionsInsteadOfSpanningRegions() throws {
    let source = SwiftSourceSnapshot.parse("""
    final class Counter {
        let value: Int = 1
    }
    """, path: "Counter.swift", module: "Core")
    let unit = try #require(source.units.first { $0.kind == "storedInitializer" })
    var node = FunctionNode(id: "ctor", module: "Core", name: "Counter.init()",
        regions: [.init(path: "Counter.swift", startLine: 1, endLine: 10)])
    #expect(!unit.containsCompilerLocation(of: node, physicalModules: ["Core"]))
    node.instructionSourceLines = ["Counter.swift": [1, 10]]
    #expect(!unit.containsCompilerLocation(of: node, physicalModules: ["Core"]))
    node.instructionSourceLines?["Counter.swift"]?.insert(2)
    #expect(unit.containsCompilerLocation(of: node, physicalModules: ["Core"]))
    #expect(!unit.containsCompilerLocation(of: node, physicalModules: []))
    node.module = "Other"
    #expect(!unit.containsCompilerLocation(of: node, physicalModules: ["Core", "Other"]))
}

@Test func compiledStoredInitializerFindsConstructorConsumersWithoutSelectingOtherMethods() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("typed-initializer-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = """
    import Testing
    private final class Counter {
        let value: Int = 1
        func unrelated() -> Int { 42 }
    }
    struct Cases {
        @Test func reads() { #expect(Counter().value == 1) }
        @Test func constructs() { _ = Counter() }
        @Test func other() { #expect(true) }
    }
    """
    let tests = ["UI/Cases/reads()", "UI/Cases/constructs()", "UI/Cases/other()"]
    let compiler = try CommandRunner.run("xcrun", ["--find", "swiftc"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let plugins = URL(fileURLWithPath: compiler).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lib/swift/host/plugins/testing")
    let head = try boundaryGraph(["Cases.swift": source], tests: tests, root: root,
        compilerArguments: ["-plugin-path", plugins.path], compiler: compiler)
    let before = source.replacingOccurrences(of: "value: Int = 1", with: "value: Int = 0")
    let base = SwiftSourceSnapshot.parse(before, path: "Cases.swift", module: "UI")
    let report = XcodeHeadOnlySelector.select(current: head, source: .init(base: ["UI:Cases.swift": base], mappings: head.mappings),
        changes: [.init(path: "Cases.swift")], baseRevision: "base")
    #expect(report.selectedTests == Array(tests.prefix(2)).sorted(), "\(report.diagnostics)")
    #expect(report.diagnostics.isEmpty)
    let saved = try GraphArchive.decode(GraphArchive.encode(head))
    #expect(saved.sources["UI:Cases.swift"]?.units.contains { $0.kind == "storedInitializer" } == true)
    let replay = XcodeHeadOnlySelector.select(current: saved, source: .init(base: ["UI:Cases.swift": base], mappings: saved.mappings),
        changes: [.init(path: "Cases.swift")], baseRevision: "base")
    #expect(replay.selectedTests == report.selectedTests)
    #expect(replay.diagnostics.isEmpty)
    var partial = saved
    let constructor = try #require(partial.dependencies?.functions.values.first {
        $0.name == "Counter.init()" && $0.instructionSourceLines?["Cases.swift"]?.isEmpty == false
    })
    partial.dependencies?.functions[constructor.id]?.instructionSourceLines = nil
    let incomplete = XcodeHeadOnlySelector.select(current: partial, source: .init(base: ["UI:Cases.swift": base], mappings: partial.mappings),
        changes: [.init(path: "Cases.swift")], baseRevision: "base")
    #expect(Set(tests.prefix(2)).isSubset(of: Set(incomplete.selectedTests)))
    #expect(incomplete.diagnostics.contains { $0.code == "head_only_initializer_locations" })
    var legacy = saved
    var dependencies = try #require(legacy.dependencies)
    for key in dependencies.functions.keys { dependencies.functions[key]?.instructionSourceLines = nil }
    legacy.dependencies = dependencies
    let rejected = XcodeHeadOnlySelector.select(current: legacy, source: .init(base: ["UI:Cases.swift": base], mappings: legacy.mappings),
        changes: [.init(path: "Cases.swift")], baseRevision: "base")
    #expect(Set(tests.prefix(2)).isSubset(of: Set(rejected.selectedTests)))
    #expect(rejected.diagnostics.contains { $0.code == "head_only_initializer_locations" })
}

@Test func changedStoredInitializerDoesNotWaiveHistoricalSharedEffects() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("initializer-effects-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = """
    import Testing
    nonisolated(unsafe) private var shared = 0
    private func previousValue() -> Int { shared += 1; return shared }
    private final class Counter { let value: Int = 1 }
    struct Cases {
        @Test func constructs() { _ = Counter() }
        @Test func observes() { #expect(shared == 0) }
    }
    """
    let compiler = try CommandRunner.run("xcrun", ["--find", "swiftc"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let plugins = URL(fileURLWithPath: compiler).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lib/swift/host/plugins/testing")
    let tests = ["UI/Cases/constructs()", "UI/Cases/observes()"]
    let head = try boundaryGraph(["Cases.swift": source], tests: tests, root: root,
        compilerArguments: ["-plugin-path", plugins.path], compiler: compiler)
    let base = SwiftSourceSnapshot.parse(source.replacingOccurrences(of: "value: Int = 1", with: "value: Int = previousValue()"),
        path: "Cases.swift", module: "UI")
    let report = XcodeHeadOnlySelector.select(current: head, source: .init(base: ["UI:Cases.swift": base], mappings: head.mappings),
        changes: [.init(path: "Cases.swift")], baseRevision: "base")
    #expect(Set(tests).isSubset(of: Set(report.selectedTests)))
    #expect(report.explanations.contains { $0.test == tests[1] && $0.kind == "fallback" })
}

@Test(arguments: [false, true], [false, true])
func compiledParameterizedInitializerKeepsDeferredBodyOffDiscoveryPaths(mainActor: Bool, eagerCapture: Bool) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("parameterized-initializer-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = """
    import Testing
    private final class Counter { let value: Int = 1 }
    private struct Observe: TestTrait { let value: Int }
    \(mainActor ? "@MainActor" : "")
    struct Cases {
        @Test(\(eagerCapture ? "Observe(value: Counter().value), " : "")arguments: [false, true]) func reads(detail: Bool) async { #expect(Counter().value == 1) }
        @Test func constructs() { _ = Counter() }
        @Test func other() { #expect(true) }
    }
    """
    let tests = ["UI/Cases/reads(detail:)", "UI/Cases/constructs()", "UI/Cases/other()"]
    let compiler = try CommandRunner.run("xcrun", ["--find", "swiftc"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let plugins = URL(fileURLWithPath: compiler).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lib/swift/host/plugins/testing")
    let head = try boundaryGraph(["Cases.swift": source], tests: tests, root: root,
        compilerArguments: ["-plugin-path", plugins.path], allowTestDiagnostics: true, compiler: compiler)
    let base = SwiftSourceSnapshot.parse(source.replacingOccurrences(of: "value: Int = 1", with: "value: Int = 0"), path: "Cases.swift", module: "UI")
    let report = XcodeHeadOnlySelector.select(current: head, source: .init(base: ["UI:Cases.swift": base], mappings: head.mappings),
        changes: [.init(path: "Cases.swift")], baseRevision: "base")
    #expect(Set(tests.prefix(2)).isSubset(of: Set(report.selectedTests)))
    let consumers = Set(report.explanations.filter { $0.kind == "dependency" }.map(\.test))
    let expected = eagerCapture ? Set(tests) : Set(tests.prefix(2))
    #expect(consumers == expected, "Keep actual eager trait construction; a deferred test body is not a discovery consumer")
    if !mainActor && !eagerCapture { #expect(report.selectedTests == Array(tests.prefix(2)).sorted()) }
    // An unsupported actor/runtime proof must still retain conservative entries.
    for test in Set(report.selectedTests).subtracting(expected) {
        #expect(report.explanations.contains { $0.test == test && $0.kind == "fallback" })
    }
    let saved = try GraphArchive.decode(GraphArchive.encode(head))
    let replay = XcodeHeadOnlySelector.select(current: saved, source: .init(base: ["UI:Cases.swift": base], mappings: saved.mappings),
        changes: [.init(path: "Cases.swift")], baseRevision: "base")
    #expect(replay.selectedTests == report.selectedTests)
    #expect(Set(replay.explanations.filter { $0.kind == "dependency" }.map(\.test)) == expected)
}
