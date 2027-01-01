// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

struct MappingIndex {
    var unresolvedEntries: [String: [String]] = [:]
    var roots: [String: Set<String>] = [:]
    var tests: [String: Set<String>] = [:]
    var unmatched: [String: [String]] = [:]
    init(_ mappings: UIFeatureMappings, snapshot: XcodeTestGraph, graph: DependencyGraph, index: DependencyIndex) {
        let capturedPaths = mappings.features.contains { !($0.when?.sourcePatterns.isEmpty ?? true) }
            ? UIConditionContext.Side(revision: "head", snapshot: snapshot, changed: []).sourcePaths : []
        let lookup = SymbolLookup(mappings, graph: graph)
        for feature in mappings.features {
            var symbols = Set<String>()
            let boundaries = (feature.sources ?? []).map(Glob.init)
            let conditions = (feature.when?.sourcePatterns ?? []).map(Glob.init)
            let sourcePatterns = boundaries + conditions
            for (path, ids) in index.byFile where sourcePatterns.contains(where: { $0.matches(path) }) { symbols.formUnion(ids) }
            for match in lookup.matches(feature) {
                symbols.formUnion(match.roots)
                if match.roots.isEmpty { unresolvedEntries[feature.name, default: []].append("symbols: " + match.pattern) }
            }
            for pattern in boundaries where !index.byFile.keys.contains(where: pattern.matches) {
                unresolvedEntries[feature.name, default: []].append("sources: " + pattern.literal)
            }
            // Direct-change predicates resolve against captured sources, including
            // files with no emitted functions. Boundary roots still require SIL.
            for pattern in conditions where !capturedPaths.contains(where: pattern.matches) {
                unresolvedEntries[feature.name, default: []].append("sources: " + pattern.literal)
            }
            roots[feature.name] = symbols
            var selected = Set<String>()
            for selector in mappings.selectors(for: feature) {
                let pattern = Glob(selector)
                let matches = snapshot.tests.filter { $0 == selector || $0.hasPrefix(selector + "/") || pattern.matches($0) }
                selected.formUnion(matches)
                if matches.isEmpty { unmatched[feature.name, default: []].append(selector) }
            }
            tests[feature.name] = selected
        }
    }

    /// Resolve all requested literals in one pass. Keep every compiler ID for
    /// a display name and report missing entries in their declaration order.
    struct SymbolLookup {
        private let graph: DependencyGraph
        private var literals: [String: Set<String>] = [:]

        init(_ mappings: UIFeatureMappings, graph: DependencyGraph) {
            self.graph = graph
            for feature in mappings.features {
                for pattern in Self.patterns(feature) where !pattern.contains("*") { literals[pattern] = [] }
            }
            guard !literals.isEmpty else { return }
            for node in graph.functions.values {
                literals[node.module + "." + node.name]?.insert(node.id)
            }
        }

        private static func patterns(_ feature: UIFeatureMappings.Feature) -> [String] {
            (feature.symbols ?? []) + (feature.when?.symbolPatterns ?? [])
        }

        func matches(_ feature: UIFeatureMappings.Feature) -> [(pattern: String, roots: Set<String>)] {
            Self.patterns(feature).map { pattern in
                if let roots = literals[pattern] { return (pattern, roots) }
                let glob = Glob(pattern)
                return (pattern, Set(graph.functions.values.lazy.filter { glob.matches($0.module + "." + $0.name) }.map(\.id)))
            }
        }
    }
}

private struct Glob {
    let literal: String
    let regex: NSRegularExpression?
    init(_ pattern: String) {
        literal = pattern
        guard pattern.contains("*") else { regex = nil; return }
        var expression = "^", cursor = pattern.startIndex
        while cursor < pattern.endIndex {
            let c = pattern[cursor]; cursor = pattern.index(after: cursor)
            if c == "*" {
                if cursor < pattern.endIndex, pattern[cursor] == "*" { expression += ".*"; cursor = pattern.index(after: cursor) }
                else { expression += "[^/]*" }
            } else { expression += NSRegularExpression.escapedPattern(for: String(c)) }
        }
        regex = try! NSRegularExpression(pattern: expression + "$")
    }
    func matches(_ value: String) -> Bool {
        guard let regex else { return value == literal }
        return regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil
    }
}
