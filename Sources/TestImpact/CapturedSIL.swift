// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Only sealed builds from capture-build.py are eligible. Missing/stale primary
/// coverage is a per-module replay, never an empty dependency graph.
struct CapturedSIL: Sendable {
    let modules: [String: [URL]]
    var fingerprints: [String: String]
    // Runtime budget supplied by the caller, never read from an input seal.
    var verificationWorkers = 1
    let diagnostics: [String]
    /// Exact frontend executable and SDK/target arguments shared by the sealed jobs.
    var moduleInterfaceCommands: [String: [String]] = [:]
    var compiledSourcePaths: Set<String>? = nil
    var frontendPath: String? = nil
    var helperIdentity: String? = nil
    var exportedSources: (root: URL, files: [String: String])? = nil
    var macroInputs: CapturedMacroInputs? = nil
    var packageClangInputs: PackageClangSeal? = nil
    var systemClangInputs: [String: String] = [:]
    var linkedInputs: [String: LinkedAvailabilityInputs] = [:]
    var pluginBinaries: [String: String] = [:]
    var sdkMacroLibraries: [String: Set<String>] = [:]
    var macroLauncherFiles: [String: String] = [:]
    // Keep the sealed requirement even when partial coverage forces replay.
    // Such maps cannot establish the complete compiler input inventory.
    var casMaps: [String: CASImportMap] = [:]
    var replayCASMaps: [String: CASImportMap] = [:]
    // A cached driver may have no frontend journal at all. There is then
    // no map ID to retain, but execution must still require that inventory.
    var missingCASModules = Set<String>()
    var incompleteCASModules: Set<String> { missingCASModules.union(replayCASMaps.keys) }
    var requiredCASMaps: [String: CASImportMap]? {
        guard !casMaps.isEmpty || !replayCASMaps.isEmpty else { return nil }
        return casMaps.merging(replayCASMaps) { _, replay in replay }
    }
    var summaries: BuildSILSummaries?
    var moduleSources: [String: [String]] = [:]

    var buildSeal: (productsDirectory: URL, products: [String: String], logDigest: String, settingsDigest: String)? = nil

    private static func canonical(_ path: String) -> String {
        if let resolved = realpath(path, nil) { defer { free(resolved) }; return String(cString: resolved) }
        return URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }

    struct PackageClangSeal: Decodable, Sendable {
        var files: [String: String]
        var failures: [String: String]
    }

    struct Seal: Decodable {
        struct Identity: Decodable { var context: String?; var helper: String?; var xcodebuildArguments: [String]?; var macroTextEncoding: String?; var macroActivityMode: String? }
        var inputIdentity: Identity?
        var schemaVersion: Int
        var root: String
        var revision: String
        var toolchain: String
        var buildLogDigest: String
        var buildSettingsDigest: String
        var products: [String: String]
        var manifests: [String: String]
        var inventory: [String: [String]]
        var responseFiles: [String: String]?
        var sourceExportDigest: String?
        var helperIdentity: String?
        var buildSeconds: Double?
        var macroInputs: CapturedMacroInputs?
        var packageClangInputs: PackageClangSeal?
        var systemClangInputs: [String: String]?
        var linkedInputs: [String: LinkedAvailabilityInputs]?
        var macroLaunchers: [String: String]?
    }
    struct Job: Decodable {
        var status: String
        var compiler: String?
        var arguments: [String]
        var directory: String
        var sources: [String: String]
        var sourceFiles: [String]
        var primaryFiles: [String]
        var silFiles: [String]
        var silSHA256: [String: String]
        var pluginBinaries: [String: String]?

        func moduleInterfaceCommand() -> [String]? {
            guard let compiler, compiler.hasPrefix("/") else { return nil }
            let specialImports = ["-testable-import-module", "-import-module", "-package-name", "-module-alias",
                                  "-disable-access-control", "-enable-private-imports", "-debugger-support", "-disable-availability-checking"]
            guard !arguments.contains(where: { arg in specialImports.contains { arg == $0 || arg.hasPrefix($0 + "=") } }) else { return nil }
            let frontend = URL(fileURLWithPath: compiler).deletingLastPathComponent().appendingPathComponent("swift-frontend")
            var command = [frontend.resolvingSymlinksInPath().path]
            let required = ["-sdk", "-target"]
            for flag in required + ["-clang-target", "-target-variant", "-target-sdk-version", "-target-sdk-name", "-target-variant-sdk-version"] {
                let indices = arguments.indices.filter { arguments[$0] == flag }
                if indices.isEmpty && !required.contains(flag) { continue }
                guard indices.count == 1, let i = indices.first, i + 1 < arguments.count, !arguments[i + 1].hasPrefix("-") else { return nil }
                command += [flag, arguments[i + 1]]
            }
            return command
        }
    }
    static func load(at directory: URL, root: URL, inputs: XcodeBuildInputs,
                     logDigest: String, settingsDigest: String, products: [String: String], toolchain: String, exportedRevision: String? = nil, sourceExportDigest: String? = nil, expectedContext: String? = nil, expectedHelper: String? = nil,
                     expectedXcodebuildArguments: [String]? = nil, verificationWorkers: Int = 1) throws -> Self {
        let sealPath = directory.appendingPathComponent("build.json")
        let seal = try JSONDecoder().decode(Seal.self, from: Data(contentsOf: sealPath))
        guard seal.schemaVersion == 1, URL(fileURLWithPath: seal.root).resolvingSymlinksInPath() == root.resolvingSymlinksInPath(),
              seal.revision == (try exportedRevision ?? GitChanges.revision(inputs.revision, at: root)),
              seal.sourceExportDigest == sourceExportDigest, (exportedRevision == nil || exportedRevision == inputs.revision),
              (expectedContext == nil || seal.inputIdentity?.context == expectedContext),
              (expectedHelper == nil || seal.helperIdentity == expectedHelper && seal.inputIdentity?.helper == expectedHelper),
              (expectedXcodebuildArguments == nil || (seal.inputIdentity?.xcodebuildArguments ?? []) == expectedXcodebuildArguments),
              seal.toolchain == toolchain,
              seal.buildLogDigest == logDigest, seal.buildSettingsDigest == settingsDigest, seal.products == products else {
            throw ImpactError("SIL capture does not belong to this revision, toolchain, log, settings and exact test products. Run capture-build.py again.")
        }
        // Independently reconcile the seal with the compiler's complete source
        // lists. A self-consistent but partial capture inventory is insufficient.
        var expected: [String: Set<String>] = [:]
        var cachedDrivers = Set<String>()
        var responses: [String: String] = [:]
        let log = try String(contentsOf: inputs.buildLog, encoding: .utf8)
        var working = root
        for raw in log.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("cd ") {
                let paths = try XcodeSourceFileList.parse(String(line.dropFirst(3)))
                guard paths.count == 1 else { throw ImpactError("Ambiguous capture compiler directory") }
                working = URL(fileURLWithPath: paths[0], relativeTo: root).standardizedFileURL
            }
            guard let marker = line.range(of: "builtin-SwiftDriver -- ") else { continue }
            let arguments = try XcodeSourceFileList.expandedArguments(XcodeSourceFileList.parse(String(line[marker.upperBound...])), at: working) { file, data in
                let path = canonical(file.path)
                let digest = XcodeGraphCache.digest(data)
                guard seal.responseFiles?[path] == digest else {
                    throw ImpactError("Missing or changed sealed compiler response file: " + path + ". Run capture-build.py again.")
                }
                responses[path] = digest
            }
            guard let i = arguments.firstIndex(of: "-module-name"), i + 1 < arguments.count else { throw ImpactError("Capture compiler inventory has no module") }
            let module = arguments[i + 1]
            if arguments.contains("-cache-compile-job") { cachedDrivers.insert(module) }
            expected[module, default: []].formUnion(arguments.filter { $0.hasSuffix(".swift") }.map {
                canonical(URL(fileURLWithPath: $0, relativeTo: root).path)
            })
        }
        guard responses == (seal.responseFiles ?? [:]) else {
            throw ImpactError("Compiler response inventory differs from the SIL capture seal")
        }
        guard !expected.isEmpty, expected == seal.inventory.mapValues({ Set($0.map(canonical)) }) else {
            throw ImpactError("SIL capture inventory differs from the build's complete compiler source inventory")
        }
        var modules: [String: [URL]] = [:], covered: [String: Set<String>] = [:]
        var fingerprints = [sealPath.path: try ArtifactFiles.digest(sealPath), inputs.buildLog.path: logDigest, inputs.buildSettings.path: settingsDigest]
        func record(_ path: String, _ digest: String) throws {
            if let earlier = fingerprints[path], earlier != digest {
                throw ImpactError("Captured jobs disagree about input bytes: \(path)")
            }
            fingerprints[path] = digest
        }
        for (path, digest) in responses { try record(path, digest) }
        var invalid = Set<String>(), diagnostics: [String] = []
        var pluginBinaries: [String: String] = [:]
        var wrappedPlugins = Set<String>()
        var launcherFiles: [String: String] = [:]
        for (path, hash) in seal.macroLaunchers ?? [:] {
            let receipt = URL(fileURLWithPath: path)
            guard try ArtifactFiles.digest(receipt) == hash else { throw ImpactError("Captured macro launcher receipt changed") }
            let launcher = try JSONDecoder().decode(CapturedMacroLauncher.self, from: Data(contentsOf: receipt))
            let files = try launcher.verifiedFiles(receipt: receipt, session: directory, encoding: seal.inputIdentity?.macroTextEncoding,
                activity: seal.inputIdentity?.macroActivityMode,
                products: inputs.derivedData.appendingPathComponent("Build/Products"), productManifest: products)
            try record(path, hash)
            launcherFiles[path] = hash
            for (path, hash) in files { try record(path, hash); launcherFiles[path] = hash }
            pluginBinaries[launcher.binary] = launcher.binarySHA256
            wrappedPlugins.insert(launcher.binary)
        }
        var maps: [String: Set<CASImportMap?>] = [:]
        var printingArguments: [String: [String]] = [:], conflictingArguments = Set<String>()
        var sdkMacroLibraries: [String: Set<String>] = [:]
        for (relative, digest) in seal.manifests.sorted(by: { $0.key < $1.key }) {
            let path = directory.appendingPathComponent(relative).standardizedFileURL.resolvingSymlinksInPath()
            guard path.path.hasPrefix(directory.resolvingSymlinksInPath().path + "/"), try ArtifactFiles.digest(path) == digest else {
                throw ImpactError("SIL capture manifest changed or escapes its session: \(relative)")
            }
            fingerprints[path.path] = digest
            let job = try JSONDecoder().decode(Job.self, from: Data(contentsOf: path))
            guard let i = job.arguments.firstIndex(of: "-module-name"), i + 1 < job.arguments.count else { throw ImpactError("Captured job has no module") }
            let module = job.arguments[i + 1]
            maps[module, default: []].insert(try CASImportMap(arguments: job.arguments, compiler: job.compiler, derived: inputs.derivedData))
            do {
                let arguments = job.arguments.filter { $0 != "-Xfrontend" }
                var loaded = Set<String>()
                var executables = Set<String>()
                for index in arguments.indices {
                    let parts = arguments[index].split(separator: "=", maxSplits: 1).map(String.init)
                    guard let flag = parts.first, ["-load-plugin-executable", "-load-plugin-library", "-load-resolved-plugin"].contains(flag) else { continue }
                    var operand = parts.count == 2 ? parts[1] : index + 1 < arguments.count ? arguments[index + 1] : ""
                    var paths: [String]
                    var executable: String?
                    if flag == "-load-resolved-plugin" {
                        let fields = operand.split(separator: "#", omittingEmptySubsequences: false).map(String.init)
                        guard fields.count == 3, !fields[0].isEmpty || !fields[1].isEmpty, !fields[2].isEmpty else {
                            throw ImpactError("Module \(module): malformed resolved macro plugin operand")
                        }
                        paths = fields.prefix(2).filter { !$0.isEmpty }
                        if fields[0].isEmpty { executable = fields[1] }
                    } else {
                        if flag == "-load-plugin-executable" {
                            guard let separator = operand.lastIndex(of: "#"), separator < operand.index(before: operand.endIndex) else {
                                throw ImpactError("Module \(module): missing executable macro module")
                            }
                            operand = String(operand[..<separator]); executable = operand
                        }
                        paths = [operand]
                    }
                    guard !operand.isEmpty, !operand.hasPrefix("-") else { throw ImpactError("Module \(module): missing captured macro plugin operand") }
                    for path in paths {
                        let binary = canonical(URL(fileURLWithPath: path, relativeTo: URL(fileURLWithPath: job.directory)).path)
                        loaded.insert(binary)
                        if path == executable { executables.insert(binary) }
                    }
                }
                guard Set(job.pluginBinaries?.keys.map { $0 } ?? []) == loaded else {
                    throw ImpactError("Module \(module): missing exact loaded macro plugin binary inventory")
                }
                if seal.inputIdentity?.macroTextEncoding != nil, !executables.isSubset(of: wrappedPlugins) {
                    throw ImpactError("Module \(module): missing sealed encoding launcher for an executable macro")
                }
            }
            for (binary, hash) in job.pluginBinaries ?? [:] {
                guard binary.hasPrefix("/"), canonical(binary) == binary else {
                    throw ImpactError("Module \(module): unbounded captured macro plugin binary: \(binary)")
                }
                try record(binary, hash)
                pluginBinaries[binary] = hash
            }
            let optimizations = job.arguments.filter { ["-Onone", "-O", "-Osize", "-Ounchecked"].contains($0) }
            guard job.status == "complete", optimizations.last == "-Onone", job.arguments.contains("-g"),
                  Set(job.sourceFiles) == Set(job.sources.keys), !job.sources.isEmpty,
                  Set(job.primaryFiles).isSubset(of: Set(job.sourceFiles)),
                  job.silFiles.count == max(1, job.primaryFiles.count), Set(job.silFiles).count == job.silFiles.count else {
                invalid.insert(module); continue
            }
            func absolute(_ s: String) -> URL {
                let url = URL(fileURLWithPath: s, relativeTo: URL(fileURLWithPath: job.directory, isDirectory: true)).standardizedFileURL.resolvingSymlinksInPath()
                if let resolved = realpath(url.path, nil) { defer { free(resolved) }; return URL(fileURLWithPath: String(cString: resolved)) }
                return url
            }
            let sources = Set(job.sourceFiles.map { absolute($0).path })
            guard sources == Set((seal.inventory[module] ?? []).map(canonical)) else { invalid.insert(module); continue }
            for (source, hash) in job.sources { try record(absolute(source).path, hash) }
            let sdkLibraries = SDKMacroLibraries.authenticated(arguments: job.arguments, compiler: job.compiler, files: job.pluginBinaries ?? [:])
            sdkMacroLibraries[module] = sdkMacroLibraries[module].map { $0.intersection(sdkLibraries) } ?? sdkLibraries
            if let command = job.moduleInterfaceCommand(), printingArguments[module].map({ $0 == command }) != false {
                printingArguments[module] = command
            } else {
                conflictingArguments.insert(module)
            }
            covered[module, default: []].formUnion((job.primaryFiles.isEmpty ? job.sourceFiles : job.primaryFiles).map { absolute($0).path })
            for name in job.silFiles {
                guard name == URL(fileURLWithPath: name).lastPathComponent, let hash = job.silSHA256[name] else {
                    throw ImpactError("Invalid captured SIL file")
                }
                let file = path.deletingLastPathComponent().appendingPathComponent(name)
                guard file.resolvingSymlinksInPath().path.hasPrefix(directory.resolvingSymlinksInPath().path + "/") else { throw ImpactError("SIL file escapes capture directory") }
                fingerprints[file.path] = hash; modules[module, default: []].append(file)
            }
        }
        let missingMaps = cachedDrivers.filter { module in
            maps[module]?.contains { $0 != nil } != true
        }
        for (module, inventory) in seal.inventory {
            if missingMaps.contains(module) {
                modules.removeValue(forKey: module)
                diagnostics.append("Capture \(module): missing cached frontend import map; replaying module")
            } else if invalid.contains(module) || covered[module] != Set(inventory.map(canonical)) {
                modules.removeValue(forKey: module)
                diagnostics.append("Capture \(module): incomplete or unsupported primary coverage; replaying module")
            }
        }
        var result = Self(modules: modules, fingerprints: fingerprints, diagnostics: diagnostics, frontendPath: directory.appendingPathComponent("wrapper/bin/swift-frontend").path, helperIdentity: seal.helperIdentity)
        result.missingCASModules = missingMaps
        for (module, candidates) in maps {
            guard candidates.count == 1 else { throw ImpactError("Conflicting explicit map jobs for " + module) }
            if let map = candidates.first ?? nil {
                if modules[module] == nil {
                    result.replayCASMaps[module] = map
                } else {
                    result.casMaps[module] = map
                }
            }
        }
        result.compiledSourcePaths = Set(seal.inventory.values.flatMap { $0.map(canonical) })
        result.moduleSources = seal.inventory.mapValues { $0.map(canonical) }
        result.macroInputs = seal.macroInputs
        result.packageClangInputs = seal.packageClangInputs
        result.systemClangInputs = seal.systemClangInputs ?? [:]
        result.linkedInputs = seal.linkedInputs ?? [:]
        for inputs in result.linkedInputs.values {
            for (path, digest) in inputs.files {
                if let old = result.fingerprints[path], old != digest { throw ImpactError("Conflicting linked input: " + path) }
                result.fingerprints[path] = digest
            }
        }
        for (path, digest) in seal.packageClangInputs?.files ?? [:] {
            if let old = result.fingerprints[path], old != digest { throw ImpactError("Conflicting package Clang input: " + path) }
            result.fingerprints[path] = digest
        }
        result.pluginBinaries = pluginBinaries
        result.sdkMacroLibraries = sdkMacroLibraries.filter { modules[$0.key] != nil }
        result.macroLauncherFiles = launcherFiles
        result.moduleInterfaceCommands = printingArguments.filter { modules[$0.key] != nil && !conflictingArguments.contains($0.key) }
        result.buildSeal = (inputs.derivedData.appendingPathComponent("Build/Products"), products, logDigest, settingsDigest)
        try result.macroInputs?.validate(root: root, derived: inputs.derivedData)
        result.verificationWorkers = verificationWorkers
        try result.validateFiles()
        return result
    }
    func replayLog(_ log: String) throws -> String {
        try log.components(separatedBy: .newlines).map { line in
            guard let marker = line.range(of: "builtin-SwiftDriver -- ") else { return line }
            let arguments = try XcodeSourceFileList.parse(String(line[marker.upperBound...]))
            return String(line[..<marker.upperBound]) + replayArguments(arguments).map { argument in
                "'" + argument.replacingOccurrences(of: "'", with: "'\\''") + "'"
            }.joined(separator: " ")
        }.joined(separator: "\n")
    }

    func replayArguments(_ arguments: [String]) -> [String] {
        var result: [String] = [], index = 0
        while index < arguments.count {
            if arguments[index] == "-driver-use-frontend-path", index + 1 < arguments.count,
               let frontendPath,
               URL(fileURLWithPath: arguments[index + 1]).resolvingSymlinksInPath() == URL(fileURLWithPath: frontendPath).resolvingSymlinksInPath() {
                index += 2
            } else { result.append(arguments[index]); index += 1 }
        }
        return result
    }
    func validateFiles() throws {
        if let macroInputs, let buildSeal {
            try macroInputs.validate(root: URL(fileURLWithPath: macroInputs.contract).deletingLastPathComponent(),
                derived: buildSeal.productsDirectory.deletingLastPathComponent().deletingLastPathComponent())
        }
        if let buildSeal, try ArtifactFiles.manifest(at: buildSeal.productsDirectory, workers: verificationWorkers) != buildSeal.products {
            throw ImpactError("Test products changed after SIL capture")
        }
        if let exportedSources, try ArtifactFiles.manifest(at: exportedSources.root, workers: verificationWorkers) != exportedSources.files {
            throw ImpactError("Exported sources changed after capture")
        }
        // Each barrier hashes live files again. Only independent reads within
        // the same barrier overlap, returning no file data to the caller.
        _ = try BoundedWork.map(Array(fingerprints), workers: verificationWorkers) { path, digest in
            guard try ArtifactFiles.digest(URL(fileURLWithPath: path)) == digest else {
                throw ImpactError("SIL capture input/output changed: \(path)")
            }
        }
    }
    struct UnsupportedLayout: Error, CustomStringConvertible {
        var description: String
    }

    /// Zero functions is legitimate only in a complete declaration/table envelope.
    static func validateEmptyFragment(_ file: URL) throws {
        try FunctionFreeSIL.validate(file)
    }

    func parse(module: String, sourceRoot: URL, workers: Int = 1,
               cancellation: XcodeExtractionCancellation = .init()) throws -> SILModule? {
        guard let files = modules[module] else { return nil }
        @Sendable func parsePrimary(_ file: URL) throws -> SILModule {
            try cancellation.check()
            // A changed/missing sealed file is an integrity failure, not a
            // layout fallback. Do not silently replay a tampered capture.
            if let expected = fingerprints[file.path], try ArtifactFiles.digest(file) != expected {
                throw ImpactError("SIL capture input/output changed: \(file.path)")
            }
            if let digest = fingerprints[file.path],
               let fragment = summaries?.take(file, module: module, sourceRoot: sourceRoot, digest: digest) {
                return fragment
            }
            let parsed = try SILParser.parse(file: file, module: module, sourceRoot: sourceRoot)
            if parsed.functions.isEmpty { try Self.validateEmptyFragment(file) }
            return parsed
        }

        var result = SILModule(importedSymbols: [], sharedSymbols: [], functions: [:], dispatchTargets: [:])
        func merge(_ parsed: SILModule) {
            result.sharedSymbols!.formUnion(parsed.sharedSymbols ?? [])
            for (id, node) in parsed.functions {
                if parsed.importedSymbols?.contains(id) == true {
                    if result.functions[id] == nil { result.importedSymbols!.insert(id) }
                } else { result.importedSymbols!.remove(id) }
                if var old = result.functions[id] {
                    old.mergeEvidence(node)
                    old.regions = Set(old.regions + node.regions).sorted { ($0.path, $0.startLine, $0.endLine) < ($1.path, $1.startLine, $1.endLine) }
                    result.functions[id] = old
                } else { result.functions[id] = node }
            }
            for (key, values) in parsed.dispatchTargets { result.dispatchTargets[key, default: []].formUnion(values) }
            if result.externalWitnesses == nil { result.externalWitnesses = [:] }
            for (key, owners) in parsed.externalWitnesses ?? [:] { result.externalWitnesses![key, default: []].formUnion(owners) }
        }

        // Retain at most one batch of primaries. Use file sizes only for
        // scheduling. Every fragment is still hashed and parsed independently.
        // Oversized or unknown-size inputs run alone. Both errors and evidence
        // merge in the same path order as a single worker.
        let limit = min(max(1, workers), 8)
        // Give each worker a few small primaries to pull from while a larger
        // one is still parsing. The active worker and aggregate byte limits
        // stay fixed, and BoundedWork reports results in input order.
        let window = 4 * limit
        let budget = 48 * 1024 * 1024
        var batch: [URL] = [], remaining = budget
        func flush() throws {
            if batch.count == 1, let file = batch.first {
                merge(try parsePrimary(file))
            } else {
                for parsed in try BoundedWork.map(batch, workers: limit, parsePrimary) { merge(parsed) }
            }
            batch.removeAll(keepingCapacity: true)
            remaining = budget
        }
        for file in files.sorted(by: { $0.path < $1.path }) {
            if limit == 1 {
                merge(try parsePrimary(file))
                continue
            }
            let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize
            let cost = size.flatMap { (0...budget).contains($0) ? max($0, 1) : nil } ?? budget
            if !batch.isEmpty, cost > remaining { try flush() }
            batch.append(file)
            remaining -= cost
            if batch.count == window || remaining == 0 { try flush() }
        }
        if !batch.isEmpty { try flush() }
        return result
    }
}
