// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

/// A producer-side contract. Even an app-hosted bundle can promise that its
/// own code, synthesis, registrations and state do not escape to other tests.
/// It makes no claim about what the bundle consumes from its host.
public struct TestBundleIsolation: Codable, Equatable, Sendable {
    public var target: String
    public var rationale: String

    public init(target: String, rationale: String) {
        self.target = target
        self.rationale = rationale
    }

    func owner(in current: XcodeTestGraph) -> XcodeTarget? {
        let owners = current.targets.filter { $0.name == target }
        guard owners.count == 1, let owner = owners.first, owner.isTest, !owner.isUITest,
              current.tests.contains(where: { $0.hasPrefix(target + "/") }) else { return nil }
        return owner
    }

    static func review(_ inputs: TestFileInputReview, changes: [FileChange]) -> TestBundleIsolationDecision? {
        let current = inputs.current
        guard let rules = current.mappings?.testBundleIsolation, !rules.isEmpty else { return nil }
        let paths = Set(changes.flatMap(\.paths).filter { $0.hasSuffix(".swift") })
        guard !paths.isEmpty, let rule = rules.first(where: { rule in
            current.targets.contains { $0.name == rule.target && paths.isSubset(of: $0.sourceFiles) }
        }) else { return nil }
        do {
            let assumptions = try rule.validate(inputs, paths: paths)
            return .init(contract: rule, status: "validated", failure: nil, declaredProcessIsolation: assumptions)
        } catch {
            return .init(contract: rule, status: "unproven", failure: String(describing: error))
        }
    }

    private func validate(_ inputs: TestFileInputReview, paths: Set<String>) throws -> [String: String] {
        let current = inputs.current, source = inputs.source
        guard source.mappings?.testBundleIsolation == current.mappings?.testBundleIsolation,
              source.hasAuditedCallerInputs, current.mappingLoadError == nil,
              let owner = owner(in: current), let module = current.modules[target],
              current.modules.values.filter({ $0 == module }).count == 1,
              let graph = current.dependencies, let inventory = current.runtimeInventory else {
            throw ImpactError("Changed policy, missing compiler evidence or ambiguous test bundle " + target)
        }
        _ = try inputs.verifiedFiles(.testBundle(paths))
        for path in paths {
            let key = module + ":" + path
            guard current.targets.filter({ $0.sourceFiles.contains(path) }).map(\.name) == [owner.name],
                  current.sources[key] != nil, source.base[key] != nil,
                  !current.sources.keys.contains(where: { $0 != key && $0.hasSuffix(":" + path) }) else {
                throw ImpactError("Expected exclusive test bundle ownership of " + path)
            }
        }
        // Source/symbol feature ownership normally applies only to production
        // edits. A test-file overlap or a possible vanished symbol must keep
        // full fallback. Conditional and raw-file observers remain additive.
        for feature in current.mappings?.features ?? [] {
            if (feature.sources ?? []).contains(where: { pattern in
                paths.contains { UIFeatureMappings.matches($0, pattern: pattern) }
            }) || (feature.symbols ?? []).contains(where: { pattern in
                let prefix = String(pattern.prefix { $0 != "." })
                return prefix.contains("*") || prefix == module
            }) {
                throw ImpactError("Possible cross-bundle ownership in feature " + feature.name)
            }
        }
        var assumptions: [String: String] = [:]
        let targets = Set(current.tests.map { String($0.prefix { $0 != "/" }) })
        for name in targets.sorted() {
            let owners = current.targets.filter { $0.name == name }
            guard owners.count == 1, let test = owners.first, test.isTest,
                  let own = current.modules[name], let hosts = inventory.hosts[name], hosts.contains(own),
                  let processes = inventory.processModules(for: name),
                  test.isUITest == processes.keys.contains(.uiRunner),
                  (hosts == [own]) == processes.keys.contains(.hostless),
                  processes.values.contains(where: { $0.contains(module) }) == (name == target) else {
                throw ImpactError("Missing or conflicting process/import inventory for " + name)
            }
            let roots = Set(current.tests.lazy.filter { $0.hasPrefix(name + "/") }.flatMap { graph.tests[$0] ?? [] })
            let linked = graph.swiftTestingFactoriesByTarget?[name]
            if name != target, roots.union(linked ?? []).contains(where: { graph.functions[$0]?.module == module }) {
                throw ImpactError("Cross-bundle entry, lifecycle root or registration in " + name)
            }
            guard roots.contains(SwiftTestingDiscoveryRoots.sharedDiscoveryID) else { continue }
            guard graph.swiftTestingProcessInventoryVersion == LinkedTestingRecords.inventoryVersion,
                  graph.swiftTestingFactoriesByTarget != nil,
                  roots.contains(SwiftTestingDiscoveryRoots.processRoot(name)),
                  let local = graph.swiftTestingRegisteredFactories?[own], !local.isEmpty,
                  local.allSatisfy({ graph.functions[$0]?.module == own }) else {
                throw ImpactError("Missing Swift Testing registration or process roots for " + name)
            }
            if let linked {
                guard graph.swiftTestingProcessFailures?[name] == nil, local.isSubset(of: linked), linked.allSatisfy({ graph.functions[$0] != nil }) else {
                    throw ImpactError("Inconsistent linked Swift Testing registrations for " + name)
                }
            } else {
                // App injection and SDK dynamic loading can prevent a complete
                // native image audit. Only the explicit non-escape promise
                // covers that gap. Never infer it from compiler imports.
                guard let reason = graph.swiftTestingProcessFailures?[name], !reason.isEmpty else {
                    throw ImpactError("Missing Swift Testing process evidence for " + name)
                }
                assumptions[name] = reason
            }
        }
        return assumptions
    }
}

public struct TestBundleIsolationDecision: Codable, Sendable {
    public var contract: TestBundleIsolation
    public var status: String
    public var failure: String?
    public var declaredProcessIsolation: [String: String]? = nil
}
