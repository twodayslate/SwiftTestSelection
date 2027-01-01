// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

/// Exact input identities from the completed build's explicit import maps. No
/// dependency scan, compiler replay, base build, or inferred import ownership.
public struct HelperBindingBuildEvidence: Codable, Sendable {
    public var version = 2
    var casEvidence: CASImportEvidence? = nil
    public var sourceInputs: String
    public var inputFiles: [String: String]
    public var importedModules: [String: [String]]
    public var buildLogDigest: String
    public var buildSettingsDigest: String
    public var productsDigest: String

    var fingerprint: String { HelperBindingContracts.digest(self) }
    func matches(_ artifact: XcodeBuildArtifact) -> Bool {
        version == 2 && !sourceInputs.isEmpty && !inputFiles.isEmpty && inputFiles.values.allSatisfy { !$0.isEmpty } &&
            !importedModules.isEmpty && importedModules.values.allSatisfy { !$0.isEmpty } &&
            buildLogDigest == artifact.buildLogDigest && buildSettingsDigest == artifact.buildSettingsDigest &&
            productsDigest == (try? XcodeGraphCache.key(artifact.products))
    }

    typealias ClangInspection = (String, [String], [[String: Any]], CASImportMap?, CachedClangInputs.Batch?) -> [String: String]

    static func capture(log: String, source: URL, sourceInputs: [String: String], artifact: XcodeBuildArtifact,
                        captured: CapturedSIL? = nil,
                        inspectClangImports: ClangInspection? = nil) throws -> Self {
        try collect(log: log, source: source, sourceInputs: sourceInputs, artifact: artifact, captured: captured,
                    casOnly: false, inspectClangImports: inspectClangImports)
    }

    /// A reduced inventory must never be exposed as a helper or macro proof.
    struct CASSeal: Codable, Sendable {
        private let inputs: HelperBindingBuildEvidence
        private let fingerprint: String

        init(log: String, source: URL, sourceInputs: [String: String], artifact: XcodeBuildArtifact, captured: CapturedSIL) throws {
            inputs = try HelperBindingBuildEvidence.collect(log: log, source: source, sourceInputs: sourceInputs,
                artifact: artifact, captured: captured, casOnly: true, inspectClangImports: nil)
            fingerprint = inputs.fingerprint
        }

        func verify(_ artifact: XcodeBuildArtifact, required: [String: CASImportMap]) throws {
            guard inputs.casEvidence?.maps == required, inputs.matches(artifact), inputs.fingerprint == fingerprint else {
                throw ImpactError("Mismatched CAS seal for the captured build")
            }
            try inputs.verifyCAS()
        }

        func runtimeImports(_ artifact: XcodeBuildArtifact, required: [String: CASImportMap]) throws -> [String: [String]] {
            try verify(artifact, required: required)
            return inputs.importedModules
        }
    }

    private static func collect(log: String, source: URL, sourceInputs: [String: String], artifact: XcodeBuildArtifact,
                                captured: CapturedSIL?, casOnly: Bool,
                                inspectClangImports: ClangInspection?) throws -> Self {
        guard XcodeGraphCache.digest(Data(log.utf8)) == artifact.buildLogDigest else {
            throw ImpactError("Binding-review compiler log does not match the captured artifact")
        }
        try captured?.validateFiles()
        let (files, imported, cas) = try readInputs(log: log, source: source, captured: captured, casOnly: casOnly,
                                                    inspectClangImports: inspectClangImports)
        guard try sourceInputs == ArtifactFiles.sourceInputs(log: log, directory: source) else {
            throw ImpactError("Compiler source input bytes changed during binding evidence capture")
        }
        return .init(casEvidence: cas, sourceInputs: try XcodeGraphCache.key(sourceInputs), inputFiles: files, importedModules: imported,
            buildLogDigest: artifact.buildLogDigest, buildSettingsDigest: artifact.buildSettingsDigest,
            productsDigest: try XcodeGraphCache.key(artifact.products))
    }

    /// Exact inputs to this build, without cross-build normalization or a new
    /// dependency scan. Fresh extraction validates these independently of reuse.
    static func compilerInputs(log: String, source: URL,
                               captured: CapturedSIL? = nil,
                               inspectClangImports: ClangInspection? = nil) throws -> ([String: String], [String: [String]], CASImportEvidence?) {
        try readInputs(log: log, source: source, captured: captured, casOnly: false, inspectClangImports: inspectClangImports)
    }

    private static func readInputs(log: String, source: URL, captured: CapturedSIL?, casOnly: Bool,
                                   inspectClangImports: ClangInspection?) throws -> ([String: String], [String: [String]], CASImportEvidence?) {
        if let captured, !captured.incompleteCASModules.isEmpty {
            // Never substitute a neighboring disk map for a partial CAS job.
            throw ImpactError("Incomplete CAS module coverage for " + captured.incompleteCASModules.sorted().joined(separator: ", "))
        }
        let profile = CompilerInputProfile.enabled()
        defer { profile?.report(casOnly ? "seal" : inspectClangImports == nil ? "inventory" : "bindings") }
        var cas = CASImportEvidence()
        var reader: CASImportMap.Reader?
        var files: [String: String] = [:], imported: [String: [String]] = [:], invocations: [String: [String]] = [:]
        // The log retains original plugin operands. Also bind the sealed
        // bootstrap used for execution, without changing macro ownership.
        files = captured?.macroLauncherFiles ?? [:]
        for (path, hash) in captured?.pluginBinaries ?? [:] {
            if let prior = files[path], prior != hash { throw ImpactError("Macro plugin input disagreement: " + path) }
            files[path] = hash
        }
        func record(_ file: URL) throws {
            let path = file.standardizedFileURL.resolvingSymlinksInPath().path
            if files[path] == nil { files[path] = try ArtifactFiles.digest(URL(fileURLWithPath: path)) }
        }
        func directory(_ url: URL) throws {
            for (path, digest) in try ArtifactFiles.manifest(at: url) {
                guard !digest.hasPrefix("symlink:") else { throw ImpactError("Unbounded plugin resource symlink: " + path) }
                files[url.path + "/" + path] = digest
            }
        }
        var working = source
        func recordHelperInputs(args: [String], operands: [String], module: String, compiler: String) throws {
            let plugins = URL(fileURLWithPath: compiler).resolvingSymlinksInPath().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("lib/swift/host/plugins")
            // Include explicit auxiliary operands (overlays, headers, lists,
            // plugins) as well as imports. Cache-specific output normalization
            // is unnecessary when checking one immutable build in place.
            let inputDirectory: URL
            if let index = args.lastIndex(of: "-working-directory"), index + 1 < args.count {
                let path = args[index + 1]
                inputDirectory = path.hasPrefix("/") ? URL(fileURLWithPath: path)
                    : working.appendingPathComponent(path).standardizedFileURL
            } else { inputDirectory = working }
            func inputFile(_ operand: String) -> URL {
                operand.hasPrefix("/") ? URL(fileURLWithPath: operand)
                    : inputDirectory.appendingPathComponent(operand).standardizedFileURL
            }
            // Unlike optional output paths, named compiler inputs must exist
            // even at the initial snapshot. Preserve forwarded/joined forms.
            let inputFlags = XcodeResourceInputs.swiftHeaderInputs.union(["-vfsoverlay", "-ivfsoverlay",
                "-fmodule-map-file", "-explicit-swift-module-map-file"])
            let pluginFlags = ["-load-plugin-executable", "-load-plugin-library", "-load-resolved-plugin", "-external-plugin-path", "-plugin-path"]
            for index in operands.indices {
                let parts = operands[index].split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                guard let flag = parts.first, pluginFlags.contains(flag) else { continue }
                let operand = parts.count == 2 ? parts[1] : index + 1 < operands.count ? operands[index + 1] : ""
                guard !operand.isEmpty, !operand.hasPrefix("-") else { throw ImpactError("Module \(module): missing macro plugin operand for \(flag)") }
                if flag == "-plugin-path" {
                    let path = inputFile(operand).resolvingSymlinksInPath().path
                    let pluginRoot = plugins.resolvingSymlinksInPath().path
                    guard path == pluginRoot || path.hasPrefix(pluginRoot + "/") else {
                        throw ImpactError("Module \(module): unbounded custom plugin search path: \(operand)")
                    }
                } else if ["-load-plugin-executable", "-load-resolved-plugin"].contains(flag), let captured, let macro = captured.macroInputs {
                    let executable: String
                    if flag == "-load-resolved-plugin" {
                        let parts = operand.split(separator: "#", omittingEmptySubsequences: false)
                        guard parts.count == 3, parts[0].isEmpty, !parts[1].isEmpty, !parts[2].isEmpty else {
                            throw ImpactError("Module \(module): unsupported resolved macro library/server boundary")
                        }
                        executable = String(parts[1]) + "#" + String(parts[2])
                    } else { executable = operand }
                    let (binary, hash) = try macro.authenticate(executable: executable, consumer: module, inputDirectory: inputDirectory, capture: captured)
                    for (path, hash) in macro.files {
                        if let existing = files[path], existing != hash { throw ImpactError("Macro plugin input disagreement: \(path)") }
                        files[path] = hash
                    }
                    files[binary] = hash
                } else {
                    throw ImpactError("Module \(module): macro plugin boundary \(flag) \(operand) needs sealed package/resource evidence and an explicit \(CapturedMacroInputs.contractName) contract; library/server search inputs remain unsupported")
                }
            }
            for index in operands.indices {
                let parts = operands[index].split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard let flag = parts.first, inputFlags.contains(String(flag)) else { continue }
                let operand = parts.count == 2 ? String(parts[1]) : index + 1 < operands.count ? operands[index + 1] : ""
                guard !operand.isEmpty, !operand.hasPrefix("-") else { throw ImpactError("Missing compiler input operand for " + flag) }
                try record(inputFile(operand))
            }
            for argument in args.dropFirst() {
                let operand = argument.hasPrefix("-") && argument.contains("=")
                    ? String(argument.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)[1]) : argument
                guard !operand.isEmpty, !operand.hasPrefix("-") else { continue }
                let file = inputFile(operand)
                var isDirectory: ObjCBool = false
                if FileManager.default.fileExists(atPath: file.path, isDirectory: &isDirectory), !isDirectory.boolValue {
                    try record(file)
                }
            }
            try directory(plugins)
        }
        for raw in log.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("cd ") {
                let paths = try XcodeSourceFileList.parse(String(line.dropFirst(3)))
                guard paths.count == 1 else { throw ImpactError("Ambiguous binding-review compiler directory") }
                working = URL(fileURLWithPath: paths[0], relativeTo: source).standardizedFileURL
            }
            guard let marker = line.range(of: "builtin-SwiftDriver -- ") else { continue }
            var responseFiles = Set<URL>()
            let args = try XcodeSourceFileList.expandedArguments(XcodeSourceFileList.parse(String(line[marker.upperBound...])), at: working) { file, data in
                responseFiles.insert(file)
                let path = file.resolvingSymlinksInPath().path
                let digest = XcodeGraphCache.digest(data)
                if let prior = files[path], prior != digest { throw ImpactError("Compiler response file changed: " + path) }
                files[path] = digest
            }
            if casOnly, let i = args.firstIndex(of: "-module-name"), i + 1 < args.count,
               captured?.casMaps[args[i + 1]] == nil { continue }
            guard let i = args.firstIndex(of: "-module-name"), i + 1 < args.count,
                  args.contains("-explicit-module-build"), let compiler = args.first, compiler.hasPrefix("/") else {
                throw ImpactError("Missing explicit compiler import inventory for binding review")
            }
            let module = args[i + 1]
            let invocation = [working.path] + args
            guard invocations[module] == nil || invocations[module] == invocation else { throw ImpactError("Ambiguous binding-review module invocation") }
            if invocations[module] != nil { continue }
            invocations[module] = invocation
            try record(URL(fileURLWithPath: compiler))
            let operands = args.filter { !["-Xcc", "-Xfrontend"].contains($0) }
            if !casOnly { try recordHelperInputs(args: args, operands: operands, module: module, compiler: compiler) }
            let lists = responseFiles.filter { $0.pathExtension == "SwiftFileList" }
            guard lists.count == 1 else { throw ImpactError("Missing unique compiler source list for binding review") }
            let list = lists.first!
            let maps = try FileManager.default.contentsOfDirectory(at: list.deletingLastPathComponent(), includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix(module + "-dependencies-") && $0.pathExtension == "json" }
            let data: Data
            let casMap = captured?.casMaps[module]
            if let casMap {
                guard maps.isEmpty, casMap.matchesDriver(operands) else { throw ImpactError("Conflicting compiler or explicit maps for " + module) }
                if reader == nil { reader = try CASImportMap.Reader(casMap, profile: profile) }
                guard let active = reader, active.store.path == casMap.store else { throw ImpactError("Conflicting CAS stores") }
                try record(URL(fileURLWithPath: active.tool))
                data = try active.blob(casMap.id)
                cas.maps[module] = casMap
            } else {
                guard !operands.contains("-cache-compile-job") else {
                    throw ImpactError("Missing captured CAS import map for " + module)
                }
                guard maps.count == 1, let map = maps.first else { throw ImpactError("Missing unique explicit import map for " + module) }
                try record(map)
                data = try Data(contentsOf: map)
            }
            guard let entries = try JSONSerialization.jsonObject(with: data) as? [[String: Any]], !entries.isEmpty else {
                throw ImpactError("Invalid explicit import map for " + module)
            }
            var fields: Set<String> = ["moduleName", "modulePath", "isFramework", "clangModulePath", "clangModuleMapPath", "isBridgingHeaderDependency"]
            if casMap != nil { fields.formUnion(["moduleCacheKey", "clangModuleCacheKey"]) }
            var names = Set<String>(), clangOutputs = Set<String>()
            var cachedOutputs: [(key: String, digest: String)] = [], clangKeys = Set<String>()
            for entry in entries {
                guard Set(entry.keys).isSubset(of: fields),
                      let name = entry["moduleName"] as? String, !name.isEmpty,
                      entry["modulePath"] is String || entry["clangModulePath"] is String else {
                    throw ImpactError("Incomplete or unsupported import record for " + module)
                }
                names.insert(name)
                if casMap != nil {
                    let swift = entry["modulePath"] != nil
                    guard swift != (entry["clangModulePath"] != nil),
                          entry[swift ? "clangModuleCacheKey" : "moduleCacheKey"] == nil,
                          let key = entry[swift ? "moduleCacheKey" : "clangModuleCacheKey"] as? String,
                          let path = entry[swift ? "modulePath" : "clangModulePath"] as? String, path.hasPrefix("/") else {
                        throw ImpactError("Incomplete cached module record for " + name)
                    }
                    let file = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
                    try record(file)
                    guard let digest = files[file.path] else { throw ImpactError("Missing cached compiler input for " + name) }
                    cachedOutputs.append((key, digest))
                    if !swift { clangOutputs.insert(file.path); clangKeys.insert(key) }
                }
                for key in ["modulePath", "clangModulePath", "clangModuleMapPath"] {
                    if let value = entry[key] {
                        guard let path = value as? String, path.hasPrefix("/") else { throw ImpactError("Invalid explicit import path") }
                        try record(URL(fileURLWithPath: path))
                    }
                }
            }
            var batch: CachedClangInputs.Batch?
            if casMap != nil {
                guard let reader else { throw ImpactError("Missing captured CAS reader for " + module) }
                let outputs = try reader.authenticate(cachedOutputs, recording: &cas.outputs)
                // One authenticated producer command per key in this seal.
                // A refusal must never become an empty input inventory.
                let producers = try cas.recordIncludeTrees(for: clangKeys) { key in
                    try CachedClangInputs(reader: reader, key: key)
                }
                batch = .init(outputs: outputs, producers: producers)
            }
            let started = profile == nil ? nil : ContinuousClock.now
            let clangInputs = inspectClangImports?(compiler, args, entries, casMap, batch) ?? [:]
            if inspectClangImports != nil { profile?.record("clang", since: started) }
            let resolved = try BoundedWork.map(Array(clangInputs), workers: captured?.verificationWorkers ?? 1) { rawPath, digest in
                (URL(fileURLWithPath: rawPath).standardizedFileURL.resolvingSymlinksInPath().path, digest)
            }
            for (path, digest) in resolved {
                if let prior = files[path], prior != digest { throw ImpactError("Clang input changed: " + path) }
                files[path] = digest
                // PCM outputs remain in the capture-time byte seal above and
                // are authenticated through CAS on replay. Only their source
                // inputs must remain live after intermediate files are removed.
                if casMap != nil, !clangOutputs.contains(path) {
                    if cas.clangInputFiles == nil { cas.clangInputFiles = [:] }
                    cas.clangInputFiles?[path] = digest
                }
            }
            imported[module] = names.sorted()
        }
        guard !imported.isEmpty else { throw ImpactError("No captured import inventories") }
        // Ensure the captured map and module bytes remained stable throughout
        // evidence extraction; missing files never become an empty proof.
        _ = try BoundedWork.map(Array(files), workers: captured?.verificationWorkers ?? 1) { path, digest in
            let current = digest.hasPrefix("symlink:")
                ? "symlink:" + (try FileManager.default.destinationOfSymbolicLink(atPath: path))
                : try ArtifactFiles.digest(URL(fileURLWithPath: path))
            guard current == digest else { throw ImpactError("Binding-review input changed: " + path) }
        }
        guard cas.maps == (captured?.casMaps ?? [:]) else { throw ImpactError("Incomplete CAS driver inventory") }
        return (files, imported, cas.maps.isEmpty ? nil : cas)
    }
}
