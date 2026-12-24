// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Immutable dense adjacency and source indexes shared by all queries in one
/// revision. Unknown symbols remain vertices, matching DependencyGraph's BFS.
struct DependencyIndex {
    let symbols: [String]
    let ids: [String: Int]
    let forward: [[Int]]
    let reverse: [[Int]]
    let byFile: [String: Set<String>]
    let byModule: [String: Set<String>]

    init(_ graph: DependencyGraph) {
        symbols = Set(graph.functions.keys).union(graph.functions.values.flatMap(\.dependencies))
            .union(graph.tests.values.flatMap { $0 }).sorted()
        let ids = Dictionary(uniqueKeysWithValues: symbols.enumerated().map { ($1, $0) })
        self.ids = ids
        var forward = Array(repeating: [Int](), count: symbols.count)
        var reverse = forward
        var files: [String: Set<String>] = [:], modules: [String: Set<String>] = [:]
        for node in graph.functions.values {
            let source = ids[node.id]!
            forward[source] = node.dependencies.map { ids[$0]! }.sorted()
            for target in forward[source] { reverse[target].append(source) }
            for region in node.regions { files[region.path, default: []].insert(node.id) }
            if !node.regions.isEmpty { modules[node.module, default: []].insert(node.id) }
        }
        self.forward = forward; self.reverse = reverse
        byFile = files; byModule = modules
    }

    func paths(to destinations: Set<String>, excludingEdges excluded: [String: Set<String>] = [:]) -> Paths {
        var distance = Array(repeating: -1, count: symbols.count)
        var queue = destinations.compactMap { ids[$0] }
        for id in queue { distance[id] = 0 }
        var cursor = 0
        while cursor < queue.count {
            let id = queue[cursor]; cursor += 1
            for parent in reverse[id] where distance[parent] == -1 {
                if excluded[symbols[parent]]?.contains(symbols[id]) == true { continue }
                distance[parent] = distance[id] + 1
                queue.append(parent)
            }
        }
        return Paths(index: self, distance: distance, destinations: destinations, excluded: excluded)
    }

    struct Paths {
        let index: DependencyIndex
        let distance: [Int]
        let destinations: Set<String>
        let excluded: [String: Set<String>]
        func path(from roots: Set<String>) -> [String]? {
            if let same = roots.intersection(destinations).min() { return [same] }
            // Original BFS breaks equal-length ties by sorted roots, then sorted
            // edges. Distances allow reconstruction of exactly that same path.
            guard var cursor = roots.compactMap({ index.ids[$0] }).filter({ distance[$0] >= 0 })
                .min(by: { (distance[$0], $0) < (distance[$1], $1) }) else { return nil }
            var result = [index.symbols[cursor]]
            while distance[cursor] > 0 {
                cursor = index.forward[cursor].first {
                    distance[$0] == distance[cursor] - 1 && excluded[index.symbols[cursor]]?.contains(index.symbols[$0]) != true
                }!
                result.append(index.symbols[cursor])
            }
            return result
        }
    }
}
