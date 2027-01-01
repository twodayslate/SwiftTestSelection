// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

public struct UIFeatureMappings: Codable, Sendable {
    public enum RuntimeDependencyPolicy: String, Codable, Sendable {
        case conservative, declared
    }
    public enum SourceLocationPolicy: String, Codable, Sendable {
        case semantic, diagnosticLineColumn, diagnostic

        static func agreed(head: UIFeatureMappings?, base: UIFeatureMappings?) -> Self {
            guard let head, let base, let policy = head.sourceLocationPolicy, base.sourceLocationPolicy == policy,
                  (try? head.validate()) != nil, (try? base.validate()) != nil else { return .semantic }
            return policy
        }
    }
    /// Opt in only when the ignored location kinds are diagnostic, never behavior.
    public var sourceLocationPolicy: SourceLocationPolicy? = nil

    public struct Feature: Codable, Sendable {
        public var name: String
        public var sources: [String]?
        public var symbols: [String]?
        public var tests: [String]?
        public var fixtures: [String]?
        public var dependsOn: [String]?
        public var when: Condition?

        private enum CodingKeys: String, CodingKey { case name, sources, symbols, tests, fixtures, dependsOn, when }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = try container.decode(String.self, forKey: .name)
            sources = try container.decodeIfPresent([String].self, forKey: .sources)
            symbols = try container.decodeIfPresent([String].self, forKey: .symbols)
            tests = try container.decodeIfPresent([String].self, forKey: .tests)
            fixtures = try container.decodeIfPresent([String].self, forKey: .fixtures)
            dependsOn = try container.decodeIfPresent([String].self, forKey: .dependsOn)
            // An explicitly null condition must not silently become a legacy rule.
            when = container.contains(.when) ? try container.decode(Condition.self, forKey: .when) : nil
        }

        public init(name: String, sources: [String] = [], symbols: [String] = [], tests: [String] = [], fixtures: [String] = [], dependsOn: [String] = [], when: Condition? = nil) {
            self.name = name; self.sources = sources; self.symbols = symbols
            self.tests = tests; self.fixtures = fixtures; self.dependsOn = dependsOn; self.when = when
        }
    }
    public var version: Int
    /// Opt in only when feature boundaries and dependsOn declare runtime dependencies.
    public var runtimeDependencyPolicy: RuntimeDependencyPolicy?
    /// Explicit Markdown-only exclusions, agreed by both review revisions.
    public var ignoredDocumentation: [String]?
    /// Non-UI closed-module contracts, checked against compiler imports and hosts.
    public var helperBindingContracts: [HelperBindingContract]? = nil
    public var helperFormattingContracts: [HelperFormattingContract]? = nil
    public var fixtureStates: [String: FixtureState]? = nil
    private enum CodingKeys: String, CodingKey {
        case version, sourceLocationPolicy, runtimeDependencyPolicy, ignoredDocumentation, helperBindingContracts
        case helperFormattingContracts, fixtureStates, testRuntimeBoundaries, fixtures, features
        case swiftTestingDiscoveryRules, swiftTestingScopeRules
        case launchEnvironmentRules
        case testFileInputs, literalInputs, testBundleIsolation
        case ownershipEntries = "helperOwnershipRules"
    }
    public var swiftTestingDiscoveryRules: [SwiftTestingDiscoveryRule]? = nil
    public var swiftTestingScopeRules: [SwiftTestingScopeRule]? = nil
    public var launchEnvironmentRules: [LaunchEnvironmentRule]? = nil
    public var literalInputs: ReviewedLiteralInputs? = nil
    public var testFileInputs: [TestFileInput]? = nil
    private var ownershipEntries: [HelperOwnershipRuleEntry]?
    public var helperOwnershipRules: [HelperOwnershipRule]? {
        get { ownershipEntries?.flatMap(\.rules) }
        set { ownershipEntries = newValue?.map(HelperOwnershipRuleEntry.init) }
    }
    public var testBundleIsolation: [TestBundleIsolation]? = nil
    public var testRuntimeBoundaries: [TestRuntimeBoundary]? = nil
    public var fixtures: [String: [String]]?
    public var features: [Feature]

    public init(version: Int = 1, fixtures: [String: [String]] = [:], features: [Feature],
                runtimeDependencyPolicy: RuntimeDependencyPolicy? = nil, ignoredDocumentation: [String] = []) {
        self.version = version; self.fixtures = fixtures; self.features = features
        self.runtimeDependencyPolicy = runtimeDependencyPolicy
        self.ignoredDocumentation = ignoredDocumentation
    }

    public func validate() throws {
        guard (1...3).contains(version) else { throw ImpactError("Unsupported UI mapping version: \(version)") }
        try validateTestingEffects()
        try validateLaunchEnvironmentRules()
        try validateTestFileInputs()
        try literalInputs?.validate(in: self)
        for pattern in ignoredDocumentation ?? [] {
            guard !pattern.hasPrefix("/"), pattern.hasSuffix(".md"),
                  !pattern.split(separator: "/").contains("..") else {
                throw ImpactError("Ignored documentation must be a repository-relative Markdown pattern: \(pattern)")
            }
        }
        for (name, state) in (fixtureStates ?? [:]).sorted(by: { $0.key < $1.key }) {
            guard version == 3, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ImpactError("Named fixture state requires mapping version 3 and a nonempty name")
            }
            _ = try expanded(state)
        }
        if version < 3, ownershipEntries?.contains(where: { $0.declarations != nil }) == true {
            throw ImpactError("Ownership declaration lists require mapping version 3")
        }
        let ownership = helperOwnershipRules ?? []
        var declarations = Set<[String]>()
        for rule in ownership {
            let expanded = try expanded(rule).rule
            guard declarations.insert([expanded.target, expanded.source, expanded.declaration]).inserted else {
                throw ImpactError("Duplicate helper ownership rule for " + rule.declaration)
            }
        }
        let names = Set(features.map(\.name))
        var isolatedTargets = Set<String>()
        for contract in testBundleIsolation ?? [] {
            let name = contract.target
            guard version == 3, runtimeDependencyPolicy == .declared,
                  !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !name.contains("/"), !name.contains("*"), isolatedTargets.insert(name).inserted,
                  !contract.rationale.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ImpactError("Test bundle isolation requires mapping version 3, declared runtime dependencies, a unique target and an isolation rationale")
            }
        }
        let boundaries = testRuntimeBoundaries ?? []
        guard Set(boundaries.map(\.target)).count == boundaries.count else {
            throw ImpactError("Test runtime boundary targets must be unique")
        }
        for boundary in boundaries {
            guard !boundary.target.isEmpty, !boundary.target.contains("/"),
                  !boundary.modules.isEmpty, !boundary.modules.contains(""),
                  !boundary.rationale.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ImpactError("Test runtime boundaries require a target, modules, and an isolation rationale")
            }
        }
        guard names.count == features.count, !names.contains("") else { throw ImpactError("UI feature names must be unique and nonempty.") }
        let conditionalNames = Set(features.filter { $0.when != nil }.map(\.name))
        for feature in features {
            if let condition = feature.when {
                guard version >= 2 else { throw ImpactError("UI conditions require mapping version 2 or later") }
                guard (feature.sources ?? []).isEmpty, (feature.symbols ?? []).isEmpty,
                      (feature.dependsOn ?? []).isEmpty else {
                    throw ImpactError("Conditional feature \(feature.name) cannot combine when with sources, symbols or dependsOn")
                }
                try condition.validate()
            }
            guard Set(feature.dependsOn ?? []).isDisjoint(with: conditionalNames) else {
                throw ImpactError("dependsOn cannot reference a conditional feature: \(feature.name)")
            }
            for dependency in feature.dependsOn ?? [] where !names.contains(dependency) {
                throw ImpactError("Unknown dependency \(dependency) in UI feature \(feature.name)")
            }
            for fixture in feature.fixtures ?? [] where fixtures?[fixture] == nil {
                throw ImpactError("Unknown fixture \(fixture) in UI feature \(feature.name)")
            }
            for pattern in (feature.sources ?? []) + (feature.symbols ?? []) where pattern.isEmpty {
                throw ImpactError("Empty source/symbol boundary in UI feature \(feature.name)")
            }
        }
        // Cycles are supported: traversal is a fixed point over a finite set.
    }

    static func fileURL(path: String, root: URL) throws -> URL {
        guard !path.hasPrefix("/") else { throw ImpactError("--mappings must be repository-relative.") }
        let file = root.appendingPathComponent(path).standardizedFileURL.resolvingSymlinksInPath()
        guard file.path.hasPrefix(root.standardizedFileURL.resolvingSymlinksInPath().path + "/") else {
            throw ImpactError("Mapping file must be inside the repository.")
        }
        return file
    }

    func selectors(for feature: Feature) -> [String] {
        (feature.tests ?? []) + (feature.fixtures ?? []).flatMap { fixtures?[$0] ?? [] }
    }

    /// A registration can change a mapped production source without changing a callable body.
    func registrationSourceMatches(_ changedPaths: Set<String>, targets: [XcodeTarget]) -> [String: [String]] {
        guard !changedPaths.isEmpty else { return [:] }
        let paths = changedPaths.filter { path in
            targets.contains { !$0.isTest && $0.sourceFiles.contains(path) }
        }.sorted()
        var matches: [String: [String]] = [:]
        for feature in features where feature.when == nil {
            if let path = paths.first(where: { path in
                feature.sources?.contains { Self.matches(path, pattern: $0) } == true
            }) { matches[feature.name] = [path] }
        }
        return matches
    }

    static func matches(_ value: String, pattern: String) -> Bool {
        guard pattern.contains("*") else { return value == pattern }
        var expression = "^"
        let chars = Array(pattern)
        var i = 0
        while i < chars.count {
            if chars[i] == "*" {
                if i + 1 < chars.count, chars[i + 1] == "*" { expression += ".*"; i += 1 }
                else { expression += "[^/]*" }
            } else { expression += NSRegularExpression.escapedPattern(for: String(chars[i])) }
            i += 1
        }
        expression += "$"
        return value.range(of: expression, options: .regularExpression) != nil
    }

    static func selects(_ test: String, selector: String) -> Bool {
        test == selector || test.hasPrefix(selector + "/") || matches(test, pattern: selector)
    }
}
