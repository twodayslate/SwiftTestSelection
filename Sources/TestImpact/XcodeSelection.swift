// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

public struct XcodeTarget: Codable, Sendable {
    public var name: String
    public var productType: String
    public var sourceFiles: Set<String>
    public var recoveredRole: RecoveredProductRole? = nil

    var hasProductionRole: Bool {
        !isTest && productType != "unknown" && (productType != XcodeSourceOwnership.productType || recoveredRole != nil)
    }

    public var isTest: Bool {
        ["com.apple.product-type.bundle.ui-testing", "com.apple.product-type.bundle.unit-test"].contains(productType)
    }
    public var isUITest: Bool { productType == "com.apple.product-type.bundle.ui-testing" }

    public init(name: String, productType: String, sourceFiles: Set<String>) {
        self.name = name
        self.productType = productType
        self.sourceFiles = sourceFiles
    }
}

/// Combines build ownership, compiler dependencies and explicit UI mappings.
/// Compiler edges alone never claim to cross the UI automation process boundary.
public struct XcodeTestGraph: Codable, Sendable {
    public var schemaVersion = 4
    public var analysisKind = "xcode-sil-and-ui-mappings"
    public var targets: [XcodeTarget]
    /// Exact identifiers emitted by xcodebuild test enumeration.
    public var tests: [String]
    public var diagnostics: [String]
    public var dependencies: DependencyGraph?
    public var sources: [String: SwiftSourceSnapshot] = [:]
    /// Compiler-owned modules with generated/external inputs outside repository
    /// semantic snapshots. Module edits remain conservative without invalidating
    /// independently resolved test-entry edits in other modules.
    public var unsupportedSourceInputs: [String: [String]]? = nil
    public var generatedSourceBoundaries: [String: [GeneratedSourceBoundary]]? = nil
    public var unresolvedProductRoles: [String: String]? = nil
    public var modules: [String: String] = [:]
    public var mappings: UIFeatureMappings? {
        didSet {
            // Older clients must reject policies whose conditions or ownership
            // constraints they cannot interpret when replaying saved graphs.
            if mappings?.version == 3 {
                schemaVersion = max(schemaVersion, 5)
            } else if mappings?.version == 2 || mappings?.features.contains(where: { $0.when != nil }) == true {
                schemaVersion = max(schemaVersion, 3)
            }
        }
    }
    /// Retain read/decode/schema failures even when invalid mappings are discarded.
    public var mappingLoadError: String? = nil
    public var runtimeInventory: XcodeRuntimeInventory? = nil
    /// Provenance and product fingerprints for an imported build-for-testing result.
    public var buildArtifact: XcodeBuildArtifact?

    public init(targets: [XcodeTarget], tests: [String], diagnostics: [String] = []) {
        self.targets = targets
        self.tests = tests
        self.diagnostics = diagnostics
    }

    /// Match the physical compiler input to its parsed bytes. Older captures
    /// without the source-role evidence keep treating ambiguous names as build inputs.
    func manifestNamedImplementations(in snapshots: [String: SwiftSourceSnapshot]) -> Set<String> {
        var paths = Set<String>()
        for (key, file) in snapshots where file.ordinaryManifestNamedSource == true {
            let separator = key.firstIndex(of: ":")
            let path = separator.map { String(key[key.index(after: $0)...]) } ?? key
            let module = separator.map { String(key[..<$0]) }
            if targets.contains(where: { $0.sourceFiles.contains(path) && (module == nil || modules[$0.name] == module) }) {
                paths.insert(path)
            }
        }
        return paths
    }

    func confirmedManifestSources(comparedWith base: [String: SwiftSourceSnapshot]) -> Set<String> {
        manifestNamedImplementations(in: sources).intersection(manifestNamedImplementations(in: base))
    }

    /// Generated boundaries can establish stable bytes and physical locations,
    /// but contain no inventory of names, calls, macros, or overloads.
    func hasUninspectedSwiftInputs(in module: String? = nil) -> Bool {
        if let module {
            return unsupportedSourceInputs?[module]?.isEmpty == false || generatedSourceBoundaries?[module]?.isEmpty == false
        }
        return unsupportedSourceInputs?.values.contains(where: { !$0.isEmpty }) == true ||
            generatedSourceBoundaries?.values.contains(where: { !$0.isEmpty }) == true
    }

    /// Resolve path-only archive records before any comparison or discovery lookup.
    /// A file without declarations can still be identified by its captured target.
    var comparisonGraph: Self {
        var normalized = sources
        var candidates: [String: Set<String>] = [:]
        var required: [String: (path: String, module: String)] = [:]
        var unresolved = Set<String>()
        for (key, file) in sources {
            guard file.units.isEmpty || file.units.first?.region.path == key else { continue }
            var options = Set<String>()
            func consider(path: String, module: String) {
                let qualified = module + ":" + path
                required[qualified] = (path, module)
                if file.matchesSourceMembership(path: path, module: module) { options.insert(qualified) }
            }
            for target in targets where target.sourceFiles.contains(key) {
                if let module = modules[target.name], !module.isEmpty { consider(path: key, module: module) }
                else { unresolved.insert(key) }
            }
            // A colon in a filename can make a raw key identical to another
            // file's qualified key. Consider both target memberships.
            if let colon = key.firstIndex(of: ":") {
                let module = String(key[..<colon]), path = String(key[key.index(after: colon)...])
                if targets.contains(where: { modules[$0.name] == module && $0.sourceFiles.contains(path) }) {
                    consider(path: path, module: module)
                }
            }
            candidates[key] = options
            normalized.removeValue(forKey: key)
        }
        // Assign from the original records into a separate dictionary. A legacy
        // key may need to vacate the very slot another legacy record belongs in.
        while !candidates.isEmpty {
            let assignments = candidates.compactMapValues { options -> String? in
                let available = options.filter { normalized[$0] == nil }
                return available.count == 1 ? available.first : nil
            }
            guard !assignments.isEmpty else { unresolved.formUnion(candidates.keys); break }
            for (key, destination) in assignments {
                if normalized[destination] != nil { unresolved.insert(destination) }
                normalized[destination] = sources[key]
                candidates.removeValue(forKey: key)
            }
        }
        for (key, id) in required where normalized[key]?.matchesSourceMembership(path: id.path, module: id.module) != true {
            unresolved.insert(key)
        }
        var result = self
        if unresolved.isEmpty { result.sources = normalized }
        else {
            result.diagnostics += unresolved.sorted().map { "Cannot resolve captured source ownership for " + $0 }
        }
        return result
    }

    func hasCompleteSwiftSourceInventory(_ snapshots: [String: SwiftSourceSnapshot], allowUnqualifiedPaths: Bool = false) -> Bool {
        diagnostics.isEmpty && !hasUninspectedSwiftInputs() &&
            targets.allSatisfy { target in
                guard let module = modules[target.name] else { return target.sourceFiles.isEmpty }
                return target.sourceFiles.filter { $0.hasSuffix(".swift") }.allSatisfy { path in
                    if snapshots[module + ":" + path] != nil { return true }
                    guard allowUnqualifiedPaths, let file = snapshots[path], !file.units.isEmpty else { return false }
                    return file.units.allSatisfy { $0.key.hasPrefix(module + ":") && $0.region.path == path }
                }
            }
    }

    /// A frontend import can make a binary builder visible without any Swift
    /// import declaration. Only captured modules have inspectable builder steps.
    var hasUninspectedBuilderInputs: Bool {
        guard hasCompleteSwiftSourceInventory(sources, allowUnqualifiedPaths: true),
              let imports = dependencies?.compilerImplicitImports else { return true }
        let captured = Set(modules.values)
        return captured.contains { imports[$0]?.isSubset(of: captured) != true }
    }

    var modulesWithPhysicalSourceLocations: Set<String> {
        // A SIL location can point into a different input of the same module.
        // Prove every input uses physical coordinates before matching any root.
        var physical = Set(modules.values)
        for target in targets {
            guard let module = modules[target.name], physical.contains(module) else { continue }
            if unsupportedSourceInputs?[module]?.isEmpty == false ||
                generatedSourceBoundaries?[module]?.allSatisfy({ $0.hasPhysicalLocations == true }) == false ||
                !target.sourceFiles.allSatisfy({ path in
                    if let source = sources[module + ":" + path] { return source.receiverPhysicalLocations == true }
                    // Bare-path snapshots must also identify the owning module.
                    guard let source = sources[path], source.receiverPhysicalLocations == true, !source.units.isEmpty else { return false }
                    return source.units.allSatisfy { $0.key.hasPrefix(module + ":") && $0.region.path == path }
                }) {
                physical.remove(module)
            }
        }
        return physical
    }

    // Changing the required source key makes old synthesized readers reject
    // new policy-bearing graphs, instead of silently dropping directive metadata.
    enum CodingKeys: String, CodingKey {
        case schemaVersion
        case analysisKind
        case targets
        case tests
        case diagnostics
        case dependencies
        case sources = "sourceSnapshots"
        case unsupportedSourceInputs
        case generatedSourceBoundaries
        case unresolvedProductRoles
        case modules
        case mappings
        case mappingLoadError
        case runtimeInventory
        case buildArtifact
    }
    private enum LegacyKeys: String, CodingKey { case sources }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let legacy = try decoder.container(keyedBy: LegacyKeys.self)
        schemaVersion = try values.decode(Int.self, forKey: .schemaVersion)
        analysisKind = try values.decode(String.self, forKey: .analysisKind)
        targets = try values.decode([XcodeTarget].self, forKey: .targets)
        tests = try values.decode([String].self, forKey: .tests)
        diagnostics = try values.decode([String].self, forKey: .diagnostics)
        dependencies = try values.decodeIfPresent(DependencyGraph.self, forKey: .dependencies)
        sources = try values.decodeIfPresent([String: SwiftSourceSnapshot].self, forKey: .sources) ?? legacy.decode([String: SwiftSourceSnapshot].self, forKey: .sources)
        unsupportedSourceInputs = try values.decodeIfPresent([String: [String]].self, forKey: .unsupportedSourceInputs)
        generatedSourceBoundaries = try values.decodeIfPresent([String: [GeneratedSourceBoundary]].self, forKey: .generatedSourceBoundaries)
        unresolvedProductRoles = try values.decodeIfPresent([String: String].self, forKey: .unresolvedProductRoles)
        modules = try values.decode([String: String].self, forKey: .modules)
        mappings = try values.decodeIfPresent(UIFeatureMappings.self, forKey: .mappings)
        mappingLoadError = try values.decodeIfPresent(String.self, forKey: .mappingLoadError)
        runtimeInventory = try values.decodeIfPresent(XcodeRuntimeInventory.self, forKey: .runtimeInventory)
        buildArtifact = try values.decodeIfPresent(XcodeBuildArtifact.self, forKey: .buildArtifact)
        guard hasSupportedMappingSchema else { throw ImpactError("Unsupported Xcode graph schema: \(schemaVersion)") }
    }

    var hasSupportedMappingSchema: Bool {
        (2...5).contains(schemaVersion) && (mappings?.version != 3 || schemaVersion >= 5) &&
            (mappings?.version != 2 || schemaVersion >= 3)
    }

    public func dot() -> String {
        func quote(_ string: String) -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .withoutEscapingSlashes
            return String(decoding: try! encoder.encode(string), as: UTF8.self)
        }
        var lines = ["digraph XcodeTestTargets {", "  rankdir=LR;", "  label=\"Build-target ownership; UI interaction crosses a process boundary\";"]
        for target in targets.sorted(by: { $0.name < $1.name }) {
            let label = target.name + (target.isUITest ? " (XCUITest runner)" : "")
            lines.append("  \(quote("target:" + target.name)) [label=\(quote(label)), shape=box];")
            for file in target.sourceFiles.sorted() {
                lines.append("  \(quote("target:" + target.name)) -> \(quote(file)) [label=\"compiles\"];")
            }
        }
        for test in tests.sorted() {
            let target = String(test.prefix(while: { $0 != "/" }))
            lines.append("  \(quote(test)) -> \(quote("target:" + target)) [label=\"belongs to\"];")
        }
        return (lines + ["}"]).joined(separator: "\n") + "\n"
    }
}

public enum XcodeSelector {
    public static func select(
        current: XcodeTestGraph, previous: XcodeTestGraph?, changes: [FileChange],
        baseRevision: String, additionalFallbacks: [String] = []
    ) -> ImpactReport {
        if current.dependencies != nil || [current.mappings, previous?.mappings].contains(where: { $0?.features.contains { $0.when != nil } == true }) {
            return XcodeFineSelector.select(current: current, previous: previous, changes: changes, baseRevision: baseRevision, additionalFallbacks: additionalFallbacks)
        }
        var reasons = additionalFallbacks
        var explanations: [TestExplanation] = []
        var selected = Set<String>()
        let inventory = Set(current.tests)
        if !changes.isEmpty {
            reasons += current.diagnostics
            reasons += previous?.diagnostics ?? ["Base Xcode build-target ownership is unavailable."]
        }
        // Ownership in both builds is necessary for removed/moved/shared files.
        let targets = current.targets + (previous?.targets ?? [])
        let confirmed = FileChange.confirmedImplementations(base: previous.map { $0.manifestNamedImplementations(in: $0.sources) } ?? [],
            head: current.manifestNamedImplementations(in: current.sources), changes: changes)
        for change in changes {
            let paths = Set(change.paths)
            let owners = targets.filter { !$0.sourceFiles.isDisjoint(with: paths) }
            let hasOwners = paths.allSatisfy { path in owners.contains { $0.sourceFiles.contains(path) } }
            if !paths.allSatisfy({ FileChange.isSwiftImplementation($0, confirmed: confirmed) }) || !hasOwners || owners.contains(where: { !$0.isTest }) || change.requiresFallback {
                reasons.append("App, resource, build, or unclassified change requires the full Xcode test selection: \(change.path). XCUITest app interactions cross a process boundary.")
                continue
            }
            let names = Set(owners.map(\.name))
            for test in current.tests where names.contains(String(test.prefix(while: { $0 != "/" }))) {
                selected.insert(test)
                explanations.append(TestExplanation(
                    test: test, reason: "Changed source belongs to this test target; conservatively include its tests",
                    revision: "base/current", path: [change.path, String(test.prefix(while: { $0 != "/" })), test]
                ))
            }
        }
        if !changes.isEmpty {
            for test in inventory.subtracting(previous.map { Set($0.tests) } ?? []) {
                selected.insert(test)
                explanations.append(TestExplanation(test: test, reason: "New or previously undiscovered Xcode test", revision: "current", path: []))
            }
        }
        reasons = Array(Set(reasons)).sorted()
        if !reasons.isEmpty { selected = inventory }
        return ImpactReport(
            baseRevision: baseRevision, totalTests: inventory.count, selectedTests: selected.sorted(),
            explanations: explanations.sorted { ($0.test, $0.reason, $0.path.joined()) < ($1.test, $1.reason, $1.path.joined()) },
            fullRunReasons: reasons, changedFiles: changes.map(\.path).sorted(), unreferencedChanges: [],
            limitations: [
                "Xcode selection currently uses build-target ownership, not function-level SIL reachability.",
                "UI automation crosses into the app process. App, resource, configuration, and unclassified changes select all discovered tests in the chosen scheme/test plan.",
                "Test-only Swift changes select their owning test targets, including setup, helpers, and shared source files.",
                "The inventory and build ownership apply only to the chosen scheme, destination, configuration, and test plan."
            ]
        )
    }
}
