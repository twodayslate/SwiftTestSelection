// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

func referenceHelperSymbols(_ functions: [String: FunctionNode], module: String, regions: [SourceRegion]) -> [String] {
    functions.values.filter { node in
        node.module == module && regions.contains { helper in
            node.regions.contains {
                $0.path == helper.path && $0.startLine >= helper.startLine && $0.endLine <= helper.endLine
            }
        }
    }.map(\.id).sorted()
}

@Test func helperSymbolIndexPreservesExactContainmentAndMultiplicity() {
    func region(_ start: Int, _ end: Int, path: String = "Helpers.swift") -> SourceRegion {
        .init(path: path, startLine: start, endLine: end)
    }
    var functions: [String: FunctionNode] = [:]
    func add(_ key: String, id: String? = nil, module: String = "UI", _ regions: [SourceRegion]) {
        functions[key] = .init(id: id ?? key, module: module, name: key, regions: regions)
    }
    add("exact", [region(10, 20)])
    add("inside", [region(11, 19)])
    add("before", [region(9, 20)])
    add("after", [region(10, 21)])
    add("point", [region(10, 10)])
    add("repeated", [region(11, 12), region(11, 12), region(18, 19)])
    add("shared", [region(1, 2, path: "Other.swift"), region(12, 13)])
    add("crossing", [region(9, 11), region(19, 21)])
    add("foreign", module: "Other", [region(10, 20)])
    add("case-path", [region(10, 20, path: "helpers.swift")])
    add("relative-path", [region(10, 20, path: "./Helpers.swift")])
    add("no-region", [])
    add("alias-a", id: "same-symbol", [region(12, 13)])
    add("alias-b", id: "same-symbol", [region(14, 15)])
    add("reversed", [region(30, 5)])
    let index = HelperSymbolIndex(functions: functions)
    let cases: [[SourceRegion]] = [[], [region(10, 20)], [region(10, 10)], [region(20, 10)],
        [region(10, 20), region(10, 20)], [region(10, 15), region(14, 20)],
        [region(1, 2, path: "Other.swift"), region(10, 20)], [region(0, 100, path: "Missing.swift")],
        [region(10, 20, path: "helpers.swift")], [region(10, 20, path: "./Helpers.swift")],
        [region(Int.min, Int.max)], [region(Int.max, Int.max)]]
    for module in ["UI", "Other", "ui", "Missing"] {
        for regions in cases {
            #expect(index.symbols(module: module, regions: regions) == referenceHelperSymbols(functions, module: module, regions: regions))
        }
    }
    #expect(index.symbols(module: "UI", regions: [region(10, 20)]).filter { $0 == "same-symbol" }.count == 2)
    #expect(HelperSymbolIndex(functions: [:]).symbols(module: "UI", regions: [region(10, 20)]) == [])
}

@Test func helperSymbolIndexMatchesGeneratedRegionQueries() {
    let functions = Dictionary(uniqueKeysWithValues: (0..<600).map { i in
        let id = "symbol-\(i)"
        let regions = (0..<(i % 4)).map { j in
            SourceRegion(path: "File\((i + j) % 7).swift", startLine: (i * 13 + j) % 100, endLine: (i * 17 + j) % 110)
        }
        return (id, FunctionNode(id: id, module: "Module\(i % 3)", name: id, regions: regions))
    })
    let index = HelperSymbolIndex(functions: functions)
    for i in 0..<250 {
        let regions = (0..<(i % 3)).map { j in
            SourceRegion(path: "File\((i + j) % 8).swift", startLine: (i * 11 + j) % 120, endLine: (i * 19 + j) % 120)
        }
        let module = "Module\(i % 4)"
        #expect(index.symbols(module: module, regions: regions) == referenceHelperSymbols(functions, module: module, regions: regions))
    }
}

@Test func helperSymbolIndexReuseRequiresExactCompilerGraphAndCurrentSourceRegions() throws {
    var graph = XcodeTestGraph(targets: [], tests: [])
    graph.sources["UI:Helpers.swift"] = .parse("func candidate() {}", path: "Helpers.swift", module: "UI")
    let unit = try #require(graph.sources["UI:Helpers.swift"]?.units.first)
    graph.dependencies = .init(functions: ["symbol": .init(id: "symbol", module: "UI", name: "candidate", regions: [unit.region])])
    let cache = HelperBindingDigestCache(current: graph)
    func context(_ current: XcodeTestGraph, base: String = "base") -> HelperBindingReviewContext {
        HelperBindingContracts.context(current: current, source: .init(base: current.sources), baseRevision: base,
            helpers: [unit.key, "UI:missing"], digestCache: cache)
    }
    #expect(context(graph).helperSymbols == [unit.key: ["symbol"]])
    #expect(context(graph, base: "other-base").baseRevision == "other-base")
    #expect(cache.helperSymbolIndexComputations == 1)
    var changedSource = graph
    changedSource.sources["UI:Helpers.swift"]!.units[0].region.startLine += 1
    changedSource.sources["UI:Helpers.swift"]!.units[0].region.endLine += 1
    #expect(context(changedSource).helperSymbols == [unit.key: []])
    #expect(cache.helperSymbolIndexComputations == 1)
    for mutation in ["region", "module", "id", "evidence", "missing", "added"] {
        var changed = graph
        switch mutation {
        case "region": changed.dependencies!.functions["symbol"]!.regions = []
        case "module": changed.dependencies!.functions["symbol"]!.module = "Other"
        case "id": changed.dependencies!.functions["symbol"]!.id = "renamed"
        case "evidence": changed.dependencies!.functions["symbol"]!.compilerReferences = ["changed"]
        case "missing": changed.dependencies = nil
        default: changed.dependencies!.functions["extra"] = .init(id: "extra", module: "UI", name: "candidate", regions: [unit.region])
        }
        #expect(cache.matching(changed) !== cache)
        let fresh = HelperBindingContracts.context(current: changed, source: .init(base: changed.sources), baseRevision: "base", helpers: [unit.key])
        #expect(context(changed).helperSymbols == fresh.helperSymbols, "\(mutation)")
    }
    #expect(cache.helperSymbolIndexComputations == 1)
    let unused = HelperBindingDigestCache(current: graph)
    #expect(unused.helperSymbols(module: "UI", regions: []) == [])
    #expect(unused.helperSymbolIndexComputations == 0)
}
