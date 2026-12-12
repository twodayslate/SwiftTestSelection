// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

/// Opt-in, one operation per process so RSS high-water marks are comparable.
/// Config: operation (json/compact/decode/hash), input (saved graph) or nodes
/// (generated inventory), output (metrics), artifact (encoded output for writes).
/// Run in release with IMPACT_RETAINED_GRAPH_BENCHMARK=/path/config.json.
@Test func retainedGraphEncodingBenchmark() throws {
    guard let path = ProcessInfo.processInfo.environment["IMPACT_RETAINED_GRAPH_BENCHMARK"] else { return }
    let config = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: URL(fileURLWithPath: path)))
    let operation = try #require(config["operation"])
    let input = config["input"].map { URL(fileURLWithPath: $0) }
    let start = AnalysisMeasurement()
    var events: [XcodeAnalysisEvent] = []
    var bytes = 0, functions = 0, tests: [String] = []
    if operation == "hash" {
        let file = try #require(input)
        let measurement = AnalysisMeasurement()
        let digest = try ArtifactFiles.digest(file)
        #expect(digest.count == 64)
        events.append(measurement.event("hash", revision: "benchmark"))
        bytes = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
    } else if operation == "decode" {
        let data = try Data(contentsOf: #require(input))
        let measurement = AnalysisMeasurement()
        let graph = try GraphArchive.decode(data)
        events.append(measurement.event("decode", revision: "benchmark"))
        bytes = data.count; functions = graph.dependencies?.functions.count ?? 0; tests = graph.tests
    } else {
        var graph: XcodeTestGraph
        if let input { graph = try XcodeAnalysis.executionGraph(at: input) }
        else {
            let count = Int(config["nodes"] ?? "50000")!
            graph = XcodeTestGraph(targets: [], tests: ["Tests/Suite/testOne()"])
            var nodes: [String: FunctionNode] = [:]
            for i in 0..<count {
                let id = "symbol-\(i)"
                var node = FunctionNode(id: id, module: "Module\(i % 10)", name: "helper\(i)",
                    regions: [.init(path: "Sources/File\(i % 100).swift", startLine: i + 1, endLine: i + 2)],
                    dependencies: Set((0..<8).map { "symbol-\(($0 + i + 1) % count)" }))
                node.compilerReferences = node.dependencies
                node.dynamicCallSites = ["query\tSources/File\(i % 100).swift\t\(i + 1)\t1"]
                node.receiverGenericCalls = []; node.stateAccesses = []
                nodes[id] = node
            }
            graph.dependencies = DependencyGraph(functions: nodes, tests: [graph.tests[0]: ["symbol-0"]])
        }
        #expect(["json", "compact"].contains(operation))
        let measurement = AnalysisMeasurement()
        let data = operation == "json" ? try JSONEncoder().encode(graph) : try GraphArchive.encode(graph)
        events.append(measurement.event("encode", revision: "benchmark"))
        try data.write(to: URL(fileURLWithPath: #require(config["artifact"])), options: .atomic)
        bytes = data.count; functions = graph.dependencies?.functions.count ?? 0; tests = graph.tests
        let loaded = try GraphArchive.decode(data)
        #expect(loaded.dependencies?.functions == graph.dependencies?.functions)
        #expect(loaded.dependencies?.tests == graph.dependencies?.tests)
        #expect(loaded.tests == graph.tests)
        #expect(loaded.buildArtifact?.id == graph.buildArtifact?.id)
    }
    events.append(start.event("total", revision: "benchmark", detail: "Includes setup, file IO and parity checks"))
    struct Result: Encodable {
        var operation: String
        var bytes: Int
        var functions: Int
        var tests: [String]
        var events: [XcodeAnalysisEvent]
    }
    let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(Result(operation: operation, bytes: bytes, functions: functions, tests: tests, events: events))
        .write(to: URL(fileURLWithPath: #require(config["output"])))
}
