// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import SwiftSyntax

/// Names an input, never its value or its consumers. Values come from the
/// compiler-bound launches in each test; unmodified/unknown overrides stay open.
public struct LaunchEnvironmentRule: Codable, Equatable, Sendable {
    public var target: String
    public var applicationTarget: String
    public var source: String
    public var sourceBlob: String
    public var declaration: String
    public var key: String
    public var rationale: String

    public init(target: String, applicationTarget: String, source: String, sourceBlob: String,
                declaration: String, key: String, rationale: String) {
        self.target = target; self.applicationTarget = applicationTarget
        self.source = source; self.sourceBlob = sourceBlob
        self.declaration = declaration; self.key = key; self.rationale = rationale
    }
}

public struct LaunchEnvironmentDecision: Codable, Equatable, Sendable {
    public var target: String
    public var key: String
    public var status: String
    public var reason: String
    public var valuesByTest: [String: [String]]
    public var unprovenTests: [String: String]
    /// A test may launch both with a literal and with the key explicitly removed.
    /// Missing on older reports is not evidence of an absent environment input.
    public var absentValueTests: [String]? = nil
}

extension UIFeatureMappings {
    func validateLaunchEnvironmentRules() throws {
        var targets = Set<String>()
        for rule in launchEnvironmentRules ?? [] {
            guard version == 3, runtimeDependencyPolicy == .declared,
                  targets.insert(rule.target).inserted,
                  [rule.target, rule.applicationTarget].allSatisfy({ !$0.isEmpty && !$0.contains("/") && !$0.contains("*") }),
                  rule.source.hasSuffix(".swift"), !rule.source.hasPrefix("/"),
                  rule.source.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
                  [40, 64].contains(rule.sourceBlob.utf8.count), rule.sourceBlob.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  rule.declaration.split(separator: ".").count == 2,
                  rule.declaration.split(separator: ".").allSatisfy({ String($0).isValidSwiftIdentifier(for: .memberAccess) }),
                  !rule.key.isEmpty, rule.key.utf8.allSatisfy({ $0 >= 32 && $0 < 127 }),
                  !rule.rationale.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ImpactError("Invalid, duplicate or undeclared launch environment rule for " + rule.target)
            }
        }
    }
}

struct LaunchEnvironmentReview {
    let current: XcodeTestGraph
    let source: XcodeHeadOnlySources
    let graph: DependencyGraph
    let baseRevision: String
    let buildFailure: String?

    struct Context {
        var constants: [String: SILBranchReferences.Value]
        var key: String
    }
    struct Result {
        var decisions: [LaunchEnvironmentDecision] = []
        var contexts: [String: [Context]] = [:]
    }

    func evaluate() -> Result {
        var result = Result()
        for rule in current.mappings?.launchEnvironmentRules ?? [] {
            var decision = LaunchEnvironmentDecision(target: rule.target, key: rule.key, status: "unproven", reason: "",
                valuesByTest: [:], unprovenTests: [:])
            do {
                let (files, addressor) = try binding(rule)
                let tests = current.tests.filter { $0.hasPrefix(rule.target + "/") }.sorted()
                for test in tests {
                    do {
                        let values = try launches(test, rule: rule, files: files)
                        decision.valuesByTest[test] = values.compactMap { value in
                            if case .text(let text) = value { return text }; return nil
                        }.sorted()
                        if values.contains(.absent) {
                            decision.absentValueTests = (decision.absentValueTests ?? []) + [test]
                        }
                        let contexts = try values.sorted().map { value in
                            Context(constants: [addressor: .immutablePointer(value.compilerValue)],
                                key: String(decoding: try JSONEncoder().encode([addressor, value.key]), as: UTF8.self))
                        }
                        result.contexts[test] = contexts
                    } catch { decision.unprovenTests[test] = String(describing: error) }
                }
                decision.status = decision.valuesByTest.isEmpty ? "unproven" : "validated"
                decision.reason = rule.rationale
            } catch { decision.reason = String(describing: error) }
            result.decisions.append(decision)
        }
        return result
    }

    private func binding(_ rule: LaunchEnvironmentRule) throws -> (TestingReviewFiles, String) {
        if let failure = source.reviewFailure ?? buildFailure { throw ImpactError(failure) }
        guard current.mappings?.launchEnvironmentRules == source.mappings?.launchEnvironmentRules else {
            throw ImpactError("Launch environment policy differs between review revisions")
        }
        guard source.hasAuditedCallerInputs, let files = source.reviewFiles else {
            throw ImpactError("Launch environment binding requires the complete historical caller inventory")
        }
        for (kind, diagnostics) in [("historical sources", source.diagnostics),
                                    ("head ownership", current.diagnostics), ("compiler graph", graph.diagnostics)] {
            if let diagnostic = diagnostics.sorted().first {
                throw ImpactError("Launch environment binding has incomplete " + kind + ": " + diagnostic)
            }
        }
        guard let artifact = current.buildArtifact, let build = artifact.headOnlyBuildEvidence,
              build.matches(artifact), build.uncertainty == nil else {
            throw ImpactError("Launch environment binding requires verified captured build evidence" +
                (current.buildArtifact?.headOnlyBuildEvidence?.uncertainty.map { ": " + $0 } ?? ""))
        }
        guard files.evidence.headRevision == artifact.revision, files.evidence.baseRevision == baseRevision else {
            throw ImpactError("Launch environment Git comparison does not match the captured head and review base")
        }
        guard let application = current.targets.first(where: { $0.name == rule.applicationTarget }),
              current.targets.filter({ $0.name == rule.applicationTarget }).count == 1,
              application.productType == "com.apple.product-type.application", application.sourceFiles.contains(rule.source),
              let module = current.modules[application.name],
              current.targets.filter({ $0.name == rule.target && $0.isUITest }).count == 1 else {
            throw ImpactError("Missing unique UI/application target or launch source ownership for " + rule.target)
        }
        guard let processes = current.runtimeInventory?.processModules(for: rule.target),
              let applicationModules = processes[.applicationUnderTest], let runnerModules = processes[.uiRunner],
              applicationModules.contains(module),
              current.runtimeInventory?.processes?[rule.target]?.filter({ $0.role == .applicationUnderTest }).map(\.modules) == [[module]] else {
            throw ImpactError("Missing complete UI runner/application process ownership for " + rule.target)
        }
        for name in applicationModules.union(runnerModules).sorted() {
            if let path = current.unsupportedSourceInputs?[name]?.sorted().first {
                throw ImpactError("Launch environment binding has uninspected Swift input in " + name +
                    ": " + path)
            }
            for boundary in (current.generatedSourceBoundaries?[name] ?? []).sorted(by: { $0.logicalPath < $1.logicalPath }) {
                do {
                    guard boundary.module == name else { throw ImpactError("Generated module ownership differs") }
                    try GeneratedLaunchInputs.validate(boundary, artifact: artifact)
                } catch {
                    throw ImpactError("Launch environment binding has uninspected Swift input in " + name +
                        ": " + boundary.logicalPath + ": " + String(describing: error))
                }
            }
            if let failure = current.unresolvedProductRoles?[name] {
                throw ImpactError("Launch environment binding has unresolved product role for " + name + ": " + failure)
            }
        }
        try current.mappings?.validate()
        guard Set(current.modules.values).isDisjoint(with: ["Foundation", "DeveloperToolsSupport", "XCUIAutomation"]) else {
            throw ImpactError("Project module shadows generated launch-input SDK contracts")
        }
        _ = try files.pinned(rule.source, blob: rule.sourceBlob)
        let tree = try files.tree(rule.source)
        guard LaunchEnvironmentSyntax.immutableInput(tree, declaration: rule.declaration, key: rule.key),
              let snapshot = current.sources[module + ":" + rule.source],
              snapshot.sourceBlobIDs?.contains(rule.sourceBlob) == true,
              LaunchEnvironmentSyntax.sdkInputIsBound(snapshot, in: tree, path: rule.source) else {
            throw ImpactError("Input is not the reviewed immutable ProcessInfo environment lookup")
        }
        // A namesake Foundation class or alias cannot satisfy the SDK contract.
        guard current.sources.values.allSatisfy({ snapshot in
            ["ProcessInfo", "Foundation", "DeveloperToolsSupport", "XCUIAutomation", "XCUIApplication"].allSatisfy { name in
                snapshot.ownershipTypeBindings?[name] == nil && snapshot.typeAliases?.contains(name) == false
            }
        }) else { throw ImpactError("Unverified or shadowed launch-input SDK type identity") }
        let runnerRevisions = [current.sources, source.base].map { sources in
            sources.filter { runnerModules.contains(String($0.key.prefix { $0 != ":" })) }.map(\.value)
        }
        guard SDKTestHelperIsolation.overridesUnshadowed(revisions: runnerRevisions,
            members: ["launch", "launchEnvironment"], sdkReceivers: ["XCUIApplication"]) else {
            throw ImpactError("Unverified SDK application receiver override")
        }
        // A let freezes the first lookup, not the inherited process environment
        // before initialization. Reject native access to its mutable C storage
        // anywhere in the captured application process, including helpers which
        // are not reachable from the selected fixture branch. getenv exposes a
        // writable pointer too. Unknown startup/dynamic effects retain their
        // independent runtime fallback; this check does not close that boundary.
        let environmentStorage: Set<String> = ["setenv", "putenv", "unsetenv", "clearenv",
            "getenv", "secure_getenv", "_NSGetEnviron", "environ"]
        func environmentReference(_ symbol: String) -> Bool {
            let symbol = symbol.hasPrefix("global:") ? String(symbol.dropFirst("global:".count)) : symbol
            return environmentStorage.contains(symbol) || environmentStorage.contains { name in
                // The native compiler may reference the imported C thunk rather
                // than its underlying C symbol. The length is part of the name.
                symbol.hasPrefix("$sSo\(name.utf8.count)" + name)
            }
        }
        guard graph.functions.values.filter({ applicationModules.contains($0.module) && $0.hasProjectRuntimeContext }).allSatisfy({ node in
            guard let refs = node.compilerReferences, let state = node.stateAccesses else { return false }
            return !refs.contains(where: environmentReference) && !state.contains(where: environmentReference)
        }) else { throw ImpactError("Application process can access mutable C environment storage") }
        let candidates = SILProcessEnvironment.addressors(key: rule.key, module: module, source: rule.source, graph: graph).filter {
            graph.functions[$0]?.name == rule.declaration + ".unsafeMutableAddressor"
        }
        guard candidates.count == 1, let addressor = candidates.first else {
            throw ImpactError("Missing exact compiler environment initializer/addressor chain")
        }
        return (files, addressor)
    }

    private static let launch = "objc_method XCUIApplication.launch!foreign : (XCUIApplication) -> () -> ()"
    private static let environment = "objc_method XCUIApplication.launchEnvironment!"

    private func launches(_ test: String, rule: LaunchEnvironmentRule, files: TestingReviewFiles) throws -> Set<LaunchEnvironmentValue> {
        let name = test.split(separator: "/").dropFirst().joined(separator: ".")
        guard let module = current.modules[rule.target], let entries = graph.swiftTestingEntryRoots?[test],
              let entry = entries.compactMap({ graph.functions[$0] }).first(where: { $0.module == module && $0.name == name }),
              !entries.isEmpty else { throw ImpactError("Missing exact Swift Testing entry") }
        // Discovery uncertainty retains its independent selector fallback.
        // Include every per-test registration/provider/scope root as well as
        // the entry: a trait or argument provider can launch another app too.
        let roots = (graph.tests[test] ?? []).filter { !SwiftTestingDiscoveryRoots.isDiscoveryRoot($0) }
        var visited = Set<String>(), pending = Array(roots), rootBody: CodeBlockSyntax?, rootPath: String?
        var launchPoints = Set<String>(), environmentPoints = Set<String>()
        while let id = pending.popLast() {
            guard visited.count < 4096 else { throw ImpactError("Launch caller traversal exceeds proof limit") }
            guard visited.insert(id).inserted else { continue }
            guard let node = graph.functions[id] else { continue }
            pending.append(contentsOf: node.dependencies)
            guard node.hasProjectRuntimeContext else { continue }
            // Ordinary SDK Objective-C calls carry dispatch uncertainty. This
            // input projection never waives that independent runtime fallback;
            // requiring an empty uncertainty set would reject launch itself.
            guard let signatures = node.dynamicCallSignatures, let sites = node.dynamicCallSites,
                  node.compilerReferences != nil else { throw ImpactError("Missing compiler caller evidence") }
            guard !signatures.contains(where: {
                $0.hasPrefix("objc_method XCUIApplication.activate!") || $0.hasPrefix("objc_method XCUIApplication.open!") ||
                    $0.hasPrefix("objc_method XCUISystem.open!") || $0.hasPrefix("objc_method XCUISiriService.activate!")
            }) else { throw ImpactError("Additional system application entry point requires launch evidence") }
            let relevant = signatures.filter { $0 == Self.launch || $0.hasPrefix(Self.environment) }
            if relevant.isEmpty && id != entry.id { continue }
            guard node.module == module, let path = node.regions.first?.path,
                  let blob = files.evidence.sourceBlobIDs[path],
                  current.sources[module + ":" + path]?.sourceBlobIDs?.contains(blob) == true else { throw ImpactError("Unknown launch source ownership") }
            _ = try files.pinned(path, blob: blob)
            let tree = try files.tree(path)
            let locations = SourceLocationConverter(fileName: path, tree: tree)
            let bodies = tree.tokens(viewMode: .sourceAccurate).compactMap { token -> FunctionDeclSyntax? in
                guard let function = token.parent?.as(FunctionDeclSyntax.self), function.name.id == token.id,
                      function.body != nil, let snapshot = current.sources[module + ":" + path],
                      snapshot.units.contains(where: { $0.kind == "function" && $0.region.startLine == locations.location(for: function.positionAfterSkippingLeadingTrivia).line &&
                          $0.containsCompilerLocation(of: node, physicalModules: [module]) }) else { return nil }
                return function
            }
            guard bodies.count == 1, let body = bodies.first?.body,
                  let accesses = LaunchEnvironmentSyntax.environmentAccesses(Syntax(body), key: rule.key, locations: locations, path: path) else {
                throw ImpactError("Unbounded environment operation or compiler/source caller mismatch")
            }
            let relevantSites = sites.filter { site in relevant.contains { site.hasPrefix($0 + "\t") } }
            guard relevant.allSatisfy({ signature in relevantSites.contains { $0.hasPrefix(signature + "\t") } }) else {
                throw ImpactError("Missing physical SDK launch/environment call site")
            }
            let compiledEnvSites = Set(relevantSites.filter { $0.hasPrefix(Self.environment) }.map { $0.split(separator: "\t", omittingEmptySubsequences: false).dropFirst().joined(separator: "\t") })
            var envSites = Set<String>()
            for site in compiledEnvSites {
                let owners = accesses.compilerSites.filter { $0.value.contains(site) }
                guard owners.count == 1, let owner = owners.keys.first else { throw ImpactError("Ambiguous compiler environment assignment location") }
                envSites.insert(owner)
            }
            guard let snapshot = current.sources[module + ":" + path], let indexed = snapshot.indexedLaunchOperations,
                  envSites.allSatisfy({ site in
                      let fields = site.split(separator: "\t", omittingEmptySubsequences: false)
                      guard fields.count == 3, let line = UInt32(fields[1]), let column = UInt32(fields[2]) else { return false }
                      return LaunchEnvironmentSyntax.binds(indexed[UInt64(line) << 32 | UInt64(column)], to: LaunchEnvironmentSyntax.launchUSRs["launchEnvironment"])
                  }), relevantSites.filter({ $0.hasPrefix(Self.launch + "\t") }).allSatisfy({ site in
                      let fields = site.split(separator: "\t", omittingEmptySubsequences: false)
                      guard fields.count == 4, let line = UInt32(fields[2]), let column = UInt32(fields[3]) else { return false }
                      return LaunchEnvironmentSyntax.binds(indexed[UInt64(line) << 32 | UInt64(column)], to: LaunchEnvironmentSyntax.launchUSRs["launch"])
                  }) else { throw ImpactError("Launch/environment operations lack exact SDK compiler index bindings") }
            guard envSites == accesses.sites else { throw ImpactError("Source accesses do not match every compiled environment access") }
            if id != entry.id {
                guard accesses.writes.isEmpty, !relevant.contains(Self.launch) else { throw ImpactError("Launch or tracked input mutation in a transitive helper") }
            } else {
                rootBody = body; rootPath = path; environmentPoints = envSites
                launchPoints = Set(relevantSites.filter { $0.hasPrefix(Self.launch + "\t") }.map { $0.split(separator: "\t").dropFirst().joined(separator: "\t") })
            }
        }
        guard let body = rootBody, let path = rootPath else { throw ImpactError("No compiler-bound application launch") }
        let tree = try files.tree(path)
        guard let proof = LaunchEnvironmentSyntax.inspect(body, key: rule.key, locations: .init(fileName: path, tree: tree), path: path),
              Set(proof.launches.keys) == launchPoints, proof.environmentSites == environmentPoints else {
            throw ImpactError("Not every launch has a dominating explicit environment override")
        }
        return Set(proof.launches.values)
    }
}
