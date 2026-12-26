// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

@Test(arguments: [false, true])
func compiledArgumentProtocolOwnershipSurvivesImportedModules(collidingLocalProtocol: Bool) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("imported-argument-protocol-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let compiler = try CommandRunner.run("xcrun", ["--find", "swiftc"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let platform = try CommandRunner.run("xcrun", ["--sdk", "macosx", "--show-sdk-platform-path"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let plugins = URL(fileURLWithPath: compiler).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lib/swift/host/plugins/testing")
    let products = root.appendingPathComponent("Products")
    let framework = products.appendingPathComponent("SnapshotSupport.framework")
    try FileManager.default.createDirectory(at: framework, withIntermediateDirectories: true)
    let flags = ["-g", "-Onone", "-I", root.path, "-F", products.path, "-plugin-path", plugins.path,
                 "-F", platform + "/Developer/Library/Frameworks", "-I", platform + "/Developer/usr/lib"]
    let support = """
    nonisolated(unsafe) public var shared = false
    public protocol SnapshotString { var snapshotDescription: String { get } }
    extension String: SnapshotString {
        public var snapshotDescription: String { shared = true; return "head" }
    }
    """
    let client = """
    import Testing
    import SnapshotSupport
    \(collidingLocalProtocol ? "protocol SnapshotString { var localDescription: String { get } }; extension String: SnapshotString { var localDescription: String { \"local\" } }" : "")
    struct Selected { @Test(arguments: ["value"]) func value(_ value: String) {} }
    struct Other { @Test func unrelated() { let _ = 2 } }
    struct Consumer { @Test func explicitReader() { let _ = "value".snapshotDescription } }
    """
    let tests = ["UI/Consumer/explicitReader()", "UI/Other/unrelated()", "UI/Selected/value(_:)"]
    var graph = DependencyGraph(), tables: [String: Set<String>] = [:], sources: [String: SwiftSourceSnapshot] = [:]
    var records: [String: LinkedTestingRecords.Inventory]?
    for (module, source) in [("SnapshotSupport", support), ("UI", client)] {
        let path = module + ".swift", file = root.appendingPathComponent(path), sil = root.appendingPathComponent(module + ".sil")
        try Data(source.utf8).write(to: file)
        let arguments = ["-module-name", module] + flags + [file.path]
        if module == "SnapshotSupport" {
            _ = try CommandRunner.run(compiler, arguments + ["-emit-library", "-emit-module", "-emit-module-path", root.appendingPathComponent("SnapshotSupport.swiftmodule").path, "-Xlinker", "-install_name", "-Xlinker", "@rpath/SnapshotSupport.framework/SnapshotSupport", "-o", framework.appendingPathComponent("SnapshotSupport").path], at: root)
        } else {
            records = try linkedFixtureRecords(["swiftc"] + arguments,
                linkArguments: ["-framework", "SnapshotSupport", "-Xlinker", "-rpath", "-Xlinker", products.path], root: root, target: "UI")
        }
        _ = try CommandRunner.run(compiler, arguments + ["-emit-sil", "-whole-module-optimization", "-o", sil.path], at: root)
        let fragment = try SILOwnership.resolve(SILParser.parse(file: sil, module: module, sourceRoot: root),
            module: module, compiler: compiler, directory: root)
        for (id, node) in fragment.functions where graph.functions[id] == nil || !node.regions.isEmpty { graph.functions[id] = node }
        tables.merge(fragment.dispatchTargets) { $0.union($1) }
        sources[module + ":" + path] = .parse(source, path: path, module: module)
    }
    XcodeCompilerGraph.resolveDispatch(&graph, tables: tables, compiler: compiler, linkedTestingRecords: records)
    XcodeCompilerGraph.bind(tests: tests, modules: ["UI": "UI"], sources: sources, graph: &graph)
    var head = XcodeTestGraph(targets: [
        .init(name: "UI", productType: "com.apple.product-type.bundle.unit-test", sourceFiles: ["UI.swift"]),
        .init(name: "SnapshotSupport", productType: "com.apple.product-type.framework", sourceFiles: ["SnapshotSupport.swift"])
    ], tests: tests)
    head.modules = ["UI": "UI", "SnapshotSupport": "SnapshotSupport"]
    head.sources = sources; head.dependencies = graph
    head.runtimeInventory = .init(imports: ["UI": ["SnapshotSupport", "Testing"], "SnapshotSupport": [], "Testing": []], hosts: ["UI": ["UI"]])
    head.mappings = UIFeatureMappings(features: [])
    head.mappings?.sourceLocationPolicy = .diagnosticLineColumn
    head.mappings?.testRuntimeBoundaries = [.init(target: "UI", modules: ["UI", "SnapshotSupport"],
        rationale: "Hostless native bundle and its sole retained helper framework; no application, IPC or app-owned state.")]
    #expect(graph.swiftTestingFactoriesByTarget?["UI"]?.count == 3)
    for payload in [try GraphArchive.encode(head), try JSONEncoder().encode(head)] {
        let saved = try GraphArchive.decode(payload), dependencies = try #require(saved.dependencies)
        let factory = try #require(dependencies.functions.values.first { $0.swiftTestingRuntimeArguments != nil })
        #expect(SwiftTestingRuntimeProof.arguments(factory, in: dependencies))
        let element = try #require(factory.swiftTestingRuntimeArguments?.scalarElements?.values.first)
        #expect(element.projectConformanceCount == (collidingLocalProtocol ? 2 : 1))
        #expect(Set(element.conformances.map(\.module)) == (collidingLocalProtocol ? ["SnapshotSupport", "UI"] : ["SnapshotSupport"]))
        for (path, old, expected) in [("UI.swift", client.replacingOccurrences(of: "let _ = 2", with: "let _ = 1"), [tests[1]]),
                                      ("SnapshotSupport.swift", support.replacingOccurrences(of: "return \"head\"", with: "return \"base\""), [tests[0]])] {
            let module = path == "UI.swift" ? "UI" : "SnapshotSupport"
            var base = saved.sources
            base[module + ":" + path] = .parse(old, path: path, module: module)
            let report = XcodeHeadOnlySelector.select(current: saved, source: .init(base: base, mappings: saved.mappings),
                changes: [.init(path: path)], baseRevision: "base")
            #expect(report.selectedTests == expected, "\(report.diagnostics.map(\.message))")
        }
    }
}
