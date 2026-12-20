// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

/// Each list names groups from the mapping's fixtures dictionary. Reset and
/// independence are attestations about individual methods across all launches.
public struct FixtureState: Codable, Sendable {
    public var readerGroups: [String]
    public var neverReadsGroups: [String]
    public var resetBeforeReadGroups: [String]
    public var resetSources: [String: String]?
    public var rationale: String

    public init(readerGroups: [String], neverReadsGroups: [String], resetBeforeReadGroups: [String], rationale: String,
                resetSources: [String: String]? = nil) {
        self.readerGroups = readerGroups
        self.neverReadsGroups = neverReadsGroups
        self.resetBeforeReadGroups = resetBeforeReadGroups
        self.resetSources = resetSources
        self.rationale = rationale
    }
}

struct ExpandedFixtureState: Encodable, Equatable {
    var readers: Set<String>
    var neverReads: Set<String>
    var resetBeforeRead: Set<String>
    var resetSources: [String: String]
    var rationale: String

    func validateInventory(_ inventory: Set<String>) throws {
        let readerTests = try HelperOwnershipRule.matching(readers, in: inventory)
        guard neverReads.union(resetBeforeRead).isSubset(of: inventory) else {
            throw ImpactError("Fixture state contains a missing exact test")
        }
        guard neverReads.isDisjoint(with: readerTests), resetBeforeRead.isSubset(of: readerTests) else {
            throw ImpactError("Fixture state readers conflict with the reviewed independence or reset declarations")
        }
    }
}

struct ExpandedOwnership: Encodable, Equatable {
    var rule: HelperOwnershipRule
    var states: [String: ExpandedFixtureState]
}

extension HelperOwnershipRule {
    func sameDeclaration(_ other: Self) -> Bool {
        target == other.target && source == other.source && canonicalDeclaration == other.canonicalDeclaration
    }

    /// Expand the same inventory constraints for selection and mapping review.
    func validatedCallers(in inventory: Set<String>, graph: DependencyGraph) throws -> Set<String> {
        let direct = try Self.matching(Set(callers), in: inventory)
        let observers = try Self.matching(Set(sharedState.flatMap(\.observers)), in: inventory)
        let excluded = Set(excluding)
        if let overlap = excluded.intersection(direct.union(observers)).sorted().first {
            throw ImpactError("Declared consumer also appears in exclusions: " + overlap)
        }
        let independent = SwiftTestingDiscoveryRoots.runtimeDiagnostics.union([SwiftTestingDiscoveryRoots.unresolvedEffects])
        for test in excluded.sorted() {
            guard test.hasPrefix(target + "/"), inventory.contains(test), graph.hasCompleteTestRoots(for: test),
                  (graph.testDiagnostics[test] ?? []).allSatisfy({ swiftTestingRuntime == true && independent.contains($0) }) else {
                throw ImpactError("missing compiled exclusion " + test)
            }
        }
        return direct
    }

    static func matching(_ selectors: Set<String>, in inventory: Set<String>) throws -> Set<String> {
        var tests = Set<String>()
        for selector in selectors.sorted() {
            let matches = inventory.filter { $0 == selector || $0.hasPrefix(selector + "/") }
            guard !matches.isEmpty else { throw ImpactError("No enumerated test matches " + selector) }
            tests.formUnion(matches)
        }
        return tests
    }
}

extension UIFeatureMappings {
    func groupMembers(_ names: [String], exact: Bool) throws -> Set<String> {
        var members = Set<String>()
        for name in names {
            guard !name.isEmpty, let entries = fixtures?[name], !entries.isEmpty else {
                throw ImpactError("Missing or empty ownership group: " + name)
            }
            for entry in entries {
                let fields = entry.components(separatedBy: "/")
                guard (exact ? fields.count == 3 : (2...3).contains(fields.count)),
                      fields.allSatisfy({ !$0.isEmpty && !$0.contains("*") && !$0.contains("?") }) else {
                    throw ImpactError("Invalid reviewed test selector in group " + name + ": " + entry)
                }
                members.insert(entry)
            }
        }
        return members
    }

    func expanded(_ state: FixtureState) throws -> ExpandedFixtureState {
        guard !state.rationale.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ImpactError("Fixture state requires an isolation rationale")
        }
        let sources = state.resetSources ?? [:]
        guard state.resetBeforeReadGroups.isEmpty || !sources.isEmpty else {
            throw ImpactError("A reset-before-read declaration requires reviewed resetSources")
        }
        for (path, blob) in sources.sorted(by: { $0.key < $1.key }) {
            guard path.hasSuffix(".swift"), path.components(separatedBy: "/").allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
                  [40, 64].contains(blob.utf8.count), blob.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
                throw ImpactError("Invalid reviewed reset source or Git blob ID: " + path)
            }
        }
        return try .init(readers: groupMembers(state.readerGroups, exact: false),
                         neverReads: groupMembers(state.neverReadsGroups, exact: true),
                         resetBeforeRead: groupMembers(state.resetBeforeReadGroups, exact: true), resetSources: sources, rationale: state.rationale)
    }

    func expanded(_ original: HelperOwnershipRule) throws -> ExpandedOwnership {
        var rule = original
        if rule.excludingGroups != nil || rule.writesFixtureState != nil || rule.sharedState.contains(where: { $0.observerGroups != nil }) {
            guard version == 3 else { throw ImpactError("Ownership groups and named state require mapping version 3") }
        }
        rule.excluding = try groupMembers(rule.excludingGroups ?? [], exact: true).union(rule.excluding).sorted()
        rule.excludingGroups = nil
        rule.callers = Set(rule.callers).sorted()
        rule.sharedState = try rule.sharedState.map { state in
            .init(name: state.name, observers: try groupMembers(state.observerGroups ?? [], exact: false).union(state.observers).sorted())
        }.sorted { $0.name < $1.name }
        var states: [String: ExpandedFixtureState] = [:]
        if rule.writesFixtureState?.isEmpty == true { throw ImpactError("writesFixtureState requires a named state") }
        for name in rule.writesFixtureState ?? [] {
            guard let state = fixtureStates?[name] else { throw ImpactError("Unknown fixture state: " + name) }
            states[name] = try expanded(state)
        }
        rule.writesFixtureState = nil
        try rule.validate()
        rule.declaration = rule.canonicalDeclaration
        return ExpandedOwnership(rule: rule, states: states)
    }
}
