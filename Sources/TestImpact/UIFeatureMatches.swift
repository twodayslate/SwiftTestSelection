// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

/// Keep an explanation for the strongest available match. Dependency matches
/// advance from absent to possible to confirmed, including through cycles.
struct UIFeatureMatches {
    private(set) var paths: [String: [String]] = [:]
    private(set) var unresolved = Set<String>()

    init(paths: [String: [String]] = [:]) { self.paths = paths }

    @discardableResult
    mutating func record(_ feature: String, path: [String], unresolved: Bool = false) -> Bool {
        guard paths[feature] == nil || self.unresolved.contains(feature) && !unresolved else { return false }
        paths[feature] = path
        if unresolved { self.unresolved.insert(feature) }
        else { self.unresolved.remove(feature) }
        return true
    }

    mutating func propagateDependencies(_ features: [UIFeatureMappings.Feature]) {
        guard !paths.isEmpty else { return }
        var changed = true
        while changed {
            changed = false
            for feature in features {
                let reached = (feature.dependsOn ?? []).filter { paths[$0] != nil }.sorted()
                guard !reached.isEmpty else { continue }
                let confirmed = reached.filter { !unresolved.contains($0) }
                if record(feature.name, path: confirmed.isEmpty ? reached : confirmed, unresolved: confirmed.isEmpty) {
                    changed = true
                }
            }
        }
    }
}
