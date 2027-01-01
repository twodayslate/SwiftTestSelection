// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

/// Apply a test's verified launches to indirect feature paths only. Direct
/// source ownership, dependsOn and every unrelated fallback remain intact.
enum LaunchFeatureSelection {
    struct Change {
        var path: String
        var functions: Set<String>
    }

    static func matches(mappings: UIFeatureMappings, roots: [String: Set<String>], graph: DependencyGraph,
                        index: DependencyIndex, changes: [Change], registrations: [String: [String]],
                        contexts: [LaunchEnvironmentReview.Context]) -> UIFeatureMatches {
        var result = UIFeatureMatches(paths: registrations)
        let exclusions = contexts.map { graph.branchExcludedEdges($0.constants) }
        for change in changes {
            let queries = exclusions.map { index.paths(to: change.functions, excludingEdges: $0) }
            for feature in mappings.features where feature.when == nil {
                let direct = (feature.sources ?? []).contains { UIFeatureMappings.matches(change.path, pattern: $0) }
                let paths = queries.compactMap { $0.path(from: roots[feature.name] ?? []) }
                if direct || !paths.isEmpty {
                    let confirmed = paths.first { !SILGenericDispatch.hasUnresolvedDispatch(on: $0, in: graph) }
                    let chain = confirmed ?? paths.first
                    result.record(feature.name,
                        path: (chain ?? []).map { graph.functions[$0].map { $0.module + "." + $0.name } ?? $0 } + [change.path],
                        unresolved: !direct && chain != nil && confirmed == nil)
                }
            }
        }
        result.propagateDependencies(mappings.features)
        return result
    }
}
