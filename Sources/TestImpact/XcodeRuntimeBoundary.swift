// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// An explicit closed-world contract, not a coverage observation. All opaque
/// in-process and external effects of these tests must stay inside these modules.
public struct TestRuntimeBoundary: Codable, Sendable, Equatable {
    public var target: String
    public var modules: Set<String>
    public var rationale: String

    public init(target: String, modules: Set<String>, rationale: String) {
        self.target = target; self.modules = modules; self.rationale = rationale
    }
}

/// Compiler-produced transitive import inventories plus Xcode host ownership.
/// Optional on saved graphs: absence never establishes isolation.
public struct XcodeRuntimeInventory: Codable, Sendable {
    /// Project module ownership for each process, not proof of its startup,
    /// registrations, platform agent or external effects. Native UI bundles
    /// execute in a runner separate from the application under test.
    public struct Process: Codable, Sendable, Equatable {
        public enum Role: String, Codable, Sendable {
            case hostless, appHosted, uiRunner, applicationUnderTest
        }
        public var role: Role
        public var modules: Set<String>

        public init(role: Role, modules: Set<String>) {
            self.role = role; self.modules = modules
        }
    }

    public var imports: [String: Set<String>]
    public var hosts: [String: Set<String>]
    public var diagnostics: [String]
    public var unavailableModules: [String: String]? = nil
    public var unavailableTargets: [String: String]? = nil
    public var processes: [String: [Process]]? = nil

    public init(imports: [String: Set<String>], hosts: [String: Set<String>], diagnostics: [String] = []) {
        self.imports = imports; self.hosts = hosts; self.diagnostics = diagnostics
    }

    static func capture(log: String, settings: [XcodeBuildSettings], verifiedCASImports: [String: [String]]? = nil) -> Self {
        do {
            var invocations: [String: [String]] = [:]
            for line in log.components(separatedBy: .newlines) {
                guard let marker = line.range(of: "builtin-SwiftDriver -- ") else { continue }
                let args = try XcodeSourceFileList.parse(String(line[marker.upperBound...]))
                guard let i = args.firstIndex(of: "-module-name"), i + 1 < args.count else {
                    throw ImpactError("Missing compiler module name")
                }
                let module = args[i + 1]
                if let old = invocations[module], old != args { throw ImpactError("Ambiguous compiler module: \(module)") }
                invocations[module] = args
            }
            guard !invocations.isEmpty else { throw ImpactError("Missing compiler module inventory") }
            var imports: [String: Set<String>] = [:]
            var unavailable: [String: String] = [:]
            for (module, args) in invocations {
                do {
                    guard args.contains("-explicit-module-build"),
                          !args.contains("-import-objc-header"),
                          let i = args.firstIndex(of: "-output-file-map"), i + 1 < args.count else {
                        throw ImpactError("Unsupported compiler import inventory: \(module)")
                    }
                    if args.contains("-cache-compile-job") || verifiedCASImports != nil {
                        guard let names = verifiedCASImports?[module], !names.isEmpty else {
                            throw ImpactError("Missing authenticated CAS import map: \(module)")
                        }
                        imports[module] = Set(names).intersection(invocations.keys)
                        continue
                    }
                    let directory = URL(fileURLWithPath: args[i + 1]).deletingLastPathComponent()
                    let maps = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                        .filter { $0.lastPathComponent.hasPrefix(module + "-dependencies-") && $0.pathExtension == "json" }
                    guard maps.count == 1 else { throw ImpactError("Missing/ambiguous compiler import map: \(module)") }
                    imports[module] = try projectImports(Data(contentsOf: maps[0]), inventory: Set(invocations.keys))
                } catch { unavailable[module] = String(describing: error) }
            }
            var hosts: [String: Set<String>] = [:]
            var processes: [String: [Process]] = [:]
            var unavailableTargets: [String: String] = [:]
            let uiProduct = "com.apple.product-type.bundle.ui-testing"
            let testSettings = settings.filter {
                ["com.apple.product-type.bundle.unit-test", uiProduct].contains($0.buildSettings["PRODUCT_TYPE"] ?? "")
            }
            // Without a target name we cannot scope the failure safely. All other
            // host/import failures belong to the identified test target only.
            guard testSettings.allSatisfy({ !($0.buildSettings["TARGET_NAME"] ?? "").isEmpty }) else {
                throw ImpactError("Missing test target name")
            }
            for (target, entries) in Dictionary(grouping: testSettings, by: { $0.buildSettings["TARGET_NAME"]! }) {
                do {
                    guard entries.count == 1 else { throw ImpactError("Ambiguous test host inventory: \(target)") }
                    let values = entries[0].buildSettings
                    guard let module = values["PRODUCT_MODULE_NAME"], imports[module] != nil else {
                        let reason = values["PRODUCT_MODULE_NAME"].flatMap { unavailable[$0] } ?? "Missing test target compiler inventory"
                        throw ImpactError(reason)
                    }
                    var roots: Set<String> = [module]
                    if values["PRODUCT_TYPE"] == uiProduct {
                        guard (values["TEST_HOST"] ?? "").isEmpty,
                              let application = values["TEST_TARGET_NAME"], !application.isEmpty else {
                            throw ImpactError("Missing or conflicting UI application target: \(target)")
                        }
                        // TEST_TARGET_NAME names the target, not its Swift module
                        // or product. Never guess ownership from a bundle suffix.
                        let owners = settings.filter { $0.buildSettings["TARGET_NAME"] == application }
                        guard owners.count == 1,
                              owners[0].buildSettings["PRODUCT_TYPE"] == "com.apple.product-type.application",
                              let appModule = owners[0].buildSettings["PRODUCT_MODULE_NAME"],
                              appModule != module, imports[appModule] != nil else {
                            throw ImpactError("Cannot resolve UI application compiler inventory for \(target)")
                        }
                        roots.insert(appModule)
                        processes[target] = [.init(role: .uiRunner, modules: [module]),
                                             .init(role: .applicationUnderTest, modules: [appModule])]
                        hosts[target] = roots
                        continue
                    }
                    if let host = values["TEST_HOST"], !host.isEmpty {
                        let path = URL(fileURLWithPath: host).standardizedFileURL.path
                        let owners = settings.filter { candidate in
                            guard let directory = candidate.buildSettings["TARGET_BUILD_DIR"],
                                  let executable = candidate.buildSettings["EXECUTABLE_PATH"] else { return false }
                            return URL(fileURLWithPath: directory).appendingPathComponent(executable).standardizedFileURL.path == path
                        }
                        guard owners.count == 1, let hostModule = owners[0].buildSettings["PRODUCT_MODULE_NAME"], imports[hostModule] != nil else {
                            throw ImpactError("Cannot resolve test host for \(target)")
                        }
                        roots.insert(hostModule)
                    }
                    processes[target] = [.init(role: roots == [module] ? .hostless : .appHosted, modules: roots)]
                    hosts[target] = roots
                } catch { unavailableTargets[target] = String(describing: error) }
            }
            var result = Self(imports: imports, hosts: hosts)
            result.unavailableModules = unavailable
            result.unavailableTargets = unavailableTargets
            result.processes = processes
            return result
        } catch {
            return Self(imports: [:], hosts: [:], diagnostics: ["Runtime boundary inventory unavailable: \(error)"])
        }
    }

    static func projectImports(_ data: Data, inventory: Set<String>) throws -> Set<String> {
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]], !rows.isEmpty else {
            throw ImpactError("Empty compiler import map")
        }
        var result = Set<String>(), seen = Set<String>()
        for row in rows {
            guard Set(row.keys).isSubset(of: ["moduleName", "modulePath", "isFramework", "clangModulePath", "clangModuleMapPath", "isBridgingHeaderDependency"]),
                  let name = row["moduleName"] as? String, !name.isEmpty,
                  seen.insert((row["modulePath"] is String ? "swift:" : "clang:") + name).inserted,
                  row["isBridgingHeaderDependency"] as? Bool != true,
                  row["modulePath"] is String || row["clangModulePath"] is String else {
                throw ImpactError("Unsupported compiler import record")
            }
            if inventory.contains(name) { result.insert(name) }
        }
        return result
    }

    func requiredModules(for target: String) -> Set<String>? {
        guard diagnostics.isEmpty, unavailableTargets?[target] == nil, let roots = hosts[target], !roots.isEmpty else { return nil }
        return importedModules(from: roots)
    }

    /// Keep the application out of the UI runner's in-process closure. Absence
    /// on older graphs means unknown roles, never an inferred hostless process.
    func processModules(for target: String) -> [Process.Role: Set<String>]? {
        guard diagnostics.isEmpty, unavailableTargets?[target] == nil,
              let records = processes?[target], !records.isEmpty else { return nil }
        let roles = Set(records.map(\.role))
        guard roles == [.hostless] || roles == [.appHosted] || roles == [.uiRunner, .applicationUnderTest] else { return nil }
        var result: [Process.Role: Set<String>] = [:]
        for process in records {
            guard result[process.role] == nil, !process.modules.isEmpty,
                  let modules = importedModules(from: process.modules) else { return nil }
            result[process.role] = modules
        }
        guard Set(records.flatMap(\.modules)) == hosts[target] else { return nil }
        return result
    }

    func importedModules(from roots: Set<String>) -> Set<String>? {
        guard diagnostics.isEmpty else { return nil }
        var modules = roots, pending = Array(roots)
        while let module = pending.popLast() {
            guard unavailableModules?[module] == nil, let dependencies = imports[module] else { return nil }
            for dependency in dependencies where modules.insert(dependency).inserted { pending.append(dependency) }
        }
        return modules
    }
}

extension XcodeTestGraph {
    /// Recover runtime imports from the same sealed build, including older
    /// retained graphs whose inventory reader understood only filesystem maps.
    /// This reduced CAS evidence grants no helper, macro or effect proof.
    mutating func restoreCASRuntimeInventory() {
        guard let artifact = buildArtifact, artifact.requiredCASMaps?.isEmpty == false,
              artifact.retainedWorkspace != nil else { return }
        do {
            try verifyAndRestoreCASRuntimeInventory()
        } catch {
            runtimeInventory = .init(imports: [:], hosts: [:], diagnostics: ["Runtime CAS inventory unavailable: \(error)"])
        }
    }

    /// CLI execution validates CAS after checking the products and reuses only
    /// this invocation's verified imports for strict inline mapping validation.
    /// Authentication errors are fatal here, even on legacy or non-CAS builds
    /// with other mandatory compiler inputs.
    mutating func verifyAndRestoreCASRuntimeInventory() throws {
        guard let artifact = buildArtifact else { throw ImpactError("Missing captured build") }
        let verified = try artifact.verifyCAS()
        guard let required = artifact.requiredCASMaps, !required.isEmpty,
              let workspace = artifact.retainedWorkspace else { return }
        let log = try Data(contentsOf: workspace.appendingPathComponent("build.log"))
        let settings = try Data(contentsOf: workspace.appendingPathComponent("build-settings.json"))
        guard XcodeGraphCache.digest(log) == artifact.buildLogDigest,
              XcodeGraphCache.digest(settings) == artifact.buildSettingsDigest else {
            throw ImpactError("Runtime inventory log/settings differ from the captured build")
        }
        guard let imported = verified else { throw ImpactError("Missing authenticated runtime imports") }
        guard Set(required.keys).isSubset(of: Set(imported.keys)) else { throw ImpactError("Incomplete authenticated runtime import inventory") }
        // Full binding evidence also seals disk-module imports. Reduced
        // CAS seals contain only their authenticated CAS modules.
        runtimeInventory = .capture(log: String(decoding: log, as: UTF8.self),
            settings: try JSONDecoder().decode([XcodeBuildSettings].self, from: settings),
            verifiedCASImports: imported)
    }
}

public struct RuntimeBoundaryDecision: Codable, Sendable {
    public var target: String
    public var revision: String
    public var modules: [String]
    public var changedModules: [String]
    /// Only the uncertainty fallback is excluded; direct dependency selection wins.
    public var boundedUncertaintyTests: [String]
    public var rationale: String
    public var status: String? = nil
    public var failures: [String]? = nil
}

extension TestRuntimeBoundary {
    func validationFailure(in snapshot: XcodeTestGraph) -> String? {
        if let reason = snapshot.runtimeInventory?.unavailableTargets?[target] {
            return "Runtime boundary inventory unavailable for \(target): \(reason)"
        }
        guard let targetInfo = snapshot.targets.first(where: { $0.name == target }), targetInfo.isTest, !targetInfo.isUITest,
              let ownModule = snapshot.modules[target], modules.contains(ownModule),
              let inventory = snapshot.runtimeInventory, inventory.diagnostics.isEmpty,
              inventory.hosts[target]?.contains(ownModule) == true,
              let required = inventory.requiredModules(for: target) else {
            return "Missing compiler imports or test-host evidence for \(target)"
        }
        guard modules.isSubset(of: Set(inventory.imports.keys)), required.isSubset(of: modules) else {
            return "Contract for \(target) omits compiler-imported/host modules or names unavailable modules; required: \(required.sorted().joined(separator: ", "))"
        }
        guard let graph = snapshot.dependencies, graph.diagnostics.isEmpty, snapshot.diagnostics.isEmpty,
              snapshot.sources.values.allSatisfy({ $0.diagnostics.isEmpty }) else {
            return "Incomplete compiler/source graph for \(target)"
        }
        let tests = snapshot.tests.filter { $0.hasPrefix(target + "/") }
        guard !tests.isEmpty else { return "No enumerated test entries for \(target)" }
        // A closed runtime contract can contain stateful case callbacks.
        // Their effects remain inside the declared module universe; requiring
        // purity here would make the ownership contract circular. Startup and
        // registration completeness are independent and must still be proved.
        let scopedDiagnostics = SwiftTestingDiscoveryRoots.runtimeDiagnostics.union([
            SwiftTestingDiscoveryRoots.unresolvedEffects
        ])
        var startupAudit: SwiftTestingProcessAudit?
        for test in tests.sorted() {
            guard let roots = graph.tests[test], !roots.isEmpty,
                  roots.allSatisfy({ graph.functions[$0] != nil }) else {
                return "Missing test entry/lifecycle compiler roots for " + test
            }
            if let reasons = graph.testDiagnostics[test], !reasons.isEmpty {
                guard Set(reasons).isSubset(of: scopedDiagnostics) else {
                    return "Incomplete test entry/lifecycle evidence for " + test + ": " + reasons.sorted().joined(separator: "; ")
                }
                if startupAudit == nil {
                    guard let processes = inventory.processModules(for: target),
                          Set(processes.keys) == [.hostless], processes[.hostless] == required else {
                        return "Missing hostless native process-role evidence for " + target
                    }
                    startupAudit = SwiftTestingProcessAudit(target: target, current: snapshot, graph: graph)
                }
                if let failure = startupAudit?.failure {
                    return "Incomplete linked startup evidence for " + target + ": " + failure
                }
            }
        }
        let knownModules = Set(snapshot.modules.values).union(inventory.imports.keys)
            .union(inventory.unavailableModules?.keys ?? [:].keys).sorted()
        func owner(_ node: FunctionNode) -> String? {
            if !node.regions.isEmpty { return node.module }
            // Compiler-generated witness thunks can have no debug source range.
            // Recognize only an exact Swift nominal module prefix; SDK symbols
            // and unfamiliar manglings remain unclassified, never guessed.
            return knownModules.first { node.id.hasPrefix("$s" + String($0.utf8.count) + $0) }
        }
        var visited = Set(tests.flatMap { graph.tests[$0] ?? [] }), pending = visited.sorted().reversed().map { $0 }
        while let symbol = pending.popLast() {
            guard let node = graph.functions[symbol] else { continue }
            for dependency in node.dependencies.sorted() {
                if let destination = graph.functions[dependency], let destinationModule = owner(destination),
                   !modules.contains(destinationModule) {
                    guard let references = node.compilerReferences else {
                        return "Missing compiler-reference provenance for \(target): \(node.module).\(node.name)"
                    }
                    if references.contains(dependency) {
                        return "Compiled reference contradicts \(target)'s contract: \(node.module).\(node.name) reaches \(destination.module).\(destination.name)"
                    }
                    // A whole-program dispatch candidate cannot run in the closed
                    // module universe asserted here. Explicit function references
                    // (including escaped callback addresses) are never discarded.
                    continue
                }
                if visited.insert(dependency).inserted { pending.append(dependency) }
            }
        }
        return nil
    }
}
