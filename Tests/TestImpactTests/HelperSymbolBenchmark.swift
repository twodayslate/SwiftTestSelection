// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

/// One release process per sample. Input/output loading and reference parity
/// checks are outside the measured index construction and membership queries.
@Test func helperSymbolMembershipBenchmark() throws {
    guard let path = ProcessInfo.processInfo.environment["IMPACT_HELPER_SYMBOL_BENCHMARK"] else { return }
    let config = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: URL(fileURLWithPath: path)))
    let mode = try #require(config["mode"])
    try #require(["reference", "indexed"].contains(mode))
    struct Query: Codable {
        var key: String
        var module: String
        var regions: [SourceRegion]
    }
    let graph: XcodeTestGraph
    let queries: [Query]
    let total = AnalysisMeasurement()
    if let input = config["input"] {
        graph = try XcodeAnalysis.executionGraph(at: URL(fileURLWithPath: input))
        let helpers = try config["helpers"].map {
            try Set(JSONDecoder().decode([String].self, from: Data(contentsOf: URL(fileURLWithPath: $0))))
        }
        queries = graph.sources.values.flatMap(\.units).filter {
            helpers?.contains($0.key) ?? ($0.sdkTestHelper != nil || $0.privateTestHelper != nil)
        }.map { Query(key: $0.key, module: String($0.key.prefix { $0 != ":" }), regions: [$0.region]) }
            .sorted { ($0.key, $0.regions[0].path, $0.regions[0].startLine, $0.regions[0].endLine) < ($1.key, $1.regions[0].path, $1.regions[0].startLine, $1.regions[0].endLine) }
    } else {
        let count = try #require(Int(config["nodes"] ?? "100000"))
        try #require(count > 0)
        var functions: [String: FunctionNode] = [:]
        for i in 0..<count {
            let symbol = "symbol-\(i)"
            let region = SourceRegion(path: "Sources/File\(i % 200).swift", startLine: i / 200 * 4 + 1, endLine: i / 200 * 4 + 3)
            var node = FunctionNode(id: symbol, module: "Module\(i % 10)", name: "helper\(i)", regions: [region],
                dependencies: ["symbol-\((i + 1) % count)"])
            node.compilerReferences = node.dependencies; node.receiverTypeOrigins = ["Type\(i % 50)"]
            if i % 5 == 0 { node.regions += [region, .init(path: "Shared.swift", startLine: i, endLine: i + 1)] }
            functions[symbol] = node
        }
        var generated = XcodeTestGraph(targets: [], tests: [])
        generated.dependencies = .init(functions: functions)
        graph = generated
        queries = (0..<1000).map { i in
            let start = (i / 200 * 37) % max(1, count / 200 * 4)
            return Query(key: "helper-\(i)", module: "Module\(i % 10)",
                regions: [.init(path: "Sources/File\(i % 200).swift", startLine: start, endLine: start + 20)])
        }
    }
    let functions = graph.dependencies?.functions ?? [:]
    try #require(!queries.isEmpty)
    var events: [XcodeAnalysisEvent] = []
    var memberships: [[String]] = []
    let membership = AnalysisMeasurement()
    if mode == "indexed" {
        let build = AnalysisMeasurement()
        let index = HelperSymbolIndex(functions: functions)
        events.append(build.event("indexBuild", revision: "benchmark"))
        let query = AnalysisMeasurement()
        memberships = queries.map { index.symbols(module: $0.module, regions: $0.regions) }
        events.append(query.event("queries", revision: "benchmark"))
    } else {
        memberships = queries.map { referenceHelperSymbols(functions, module: $0.module, regions: $0.regions) }
    }
    events.append(membership.event("membership", revision: "benchmark"))
    if mode == "indexed" {
        for (query, result) in zip(queries, memberships) {
            #expect(result == referenceHelperSymbols(functions, module: query.module, regions: query.regions))
        }
    }
    events.append(total.event("total", revision: "benchmark", detail: "Includes input/setup and reference parity"))
    struct Result: Encodable {
        var mode: String
        var functions: Int
        var queries: [Query]
        var memberships: [[String]]
        var events: [XcodeAnalysisEvent]
    }
    let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
    try encoder.encode(Result(mode: mode, functions: functions.count, queries: queries, memberships: memberships, events: events))
        .write(to: URL(fileURLWithPath: #require(config["output"])))
}
