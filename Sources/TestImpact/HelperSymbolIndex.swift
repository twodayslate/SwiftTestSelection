// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

/// Immutable compiler-region membership for one captured function inventory.
/// Keep only symbol identities and regions, not copies of FunctionNode evidence.
struct HelperSymbolIndex {
    private struct Source: Hashable {
        let module: String
        let path: String
    }
    private struct Entry {
        let owner: Int
        let start: Int
        let end: Int
    }
    private let symbols: [String]
    private let sources: [Source: [Entry]]

    init(functions: [String: FunctionNode]) {
        var symbols: [String] = []
        var sources: [Source: [Entry]] = [:]
        for node in functions.values {
            let owner = symbols.count
            symbols.append(node.id)
            for region in node.regions {
                sources[Source(module: node.module, path: region.path), default: []]
                    .append(Entry(owner: owner, start: region.startLine, end: region.endLine))
            }
        }
        self.symbols = symbols
        self.sources = sources.mapValues { $0.sorted { $0.start < $1.start } }
    }

    /// Match the original existential containment test exactly. Repeated or
    /// overlapping regions contribute each function once; distinct functions
    /// with the same display identity retain their original multiplicity.
    func symbols(module: String, regions: [SourceRegion]) -> [String] {
        var owners = Set<Int>()
        for region in regions {
            guard let entries = sources[Source(module: module, path: region.path)] else { continue }
            var low = 0, high = entries.count
            while low < high {
                let middle = low + (high - low) / 2
                if entries[middle].start < region.startLine { low = middle + 1 }
                else { high = middle }
            }
            // Do not assume well-ordered line ranges: the previous predicate
            // requires only start >= helper.start and end <= helper.end.
            for entry in entries[low...] where entry.end <= region.endLine {
                owners.insert(entry.owner)
            }
        }
        return owners.map { symbols[$0] }.sorted()
    }
}
