// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Only the builtin LLVM store in the captured DerivedData is supported.
/// Never run a binary or load a CAS plugin supplied by a manifest.
struct CASImportMap: Codable, Hashable, Sendable {
    let store: String
    let id: String
    let compiler: String

    static func valid(_ id: String) -> Bool {
        id.hasPrefix("llvmcas://") && id.utf8.count == 74 && id.dropFirst(10).allSatisfy { "0123456789abcdef".contains($0) }
    }

    init?(arguments: [String], compiler: String?, derived: URL) throws {
        let flag = "-explicit-swift-module-map-file"
        let args = arguments.filter { $0 != "-Xcc" && $0 != "-Xfrontend" }
        func operands(_ flag: String) -> [String] {
            args.indices.compactMap { i in
                if args[i].hasPrefix(flag + "=") { return String(args[i].dropFirst(flag.count + 1)) }
                return args[i] == flag ? (i + 1 < args.count ? args[i+1] : "") : nil
            }
        }
        let maps = operands(flag)
        guard maps.contains(where: { $0.hasPrefix("llvmcas:") }) else { return nil }
        let stores = Set(operands("-cas-path"))
        let expected = derived.resolvingSymlinksInPath().appendingPathComponent("CompilationCache.noindex/builtin")
        guard maps.count == 1, Self.valid(maps[0]), stores.count == 1, let store = stores.first,
              store.hasPrefix("/"), URL(fileURLWithPath: store).resolvingSymlinksInPath().path == expected.path,
              args.contains("-cache-compile-job"), !args.contains(where: { $0.hasPrefix("-cas-plugin") }),
              let compiler, compiler.hasPrefix("/") else { throw ImpactError("Ambiguous or unsupported captured CAS context") }
        self.store = expected.path
        self.id = maps[0]
        self.compiler = compiler
    }

    func matchesDriver(_ arguments: [String]) -> Bool {
        let paths = arguments.indices.filter { arguments[$0] == "-cas-path" }
        guard arguments.first == compiler, arguments.contains("-cache-compile-job"),
              !arguments.contains(where: { $0.hasPrefix("-cas-plugin") || $0.hasPrefix("-cas-path=") ||
                  $0.hasPrefix("-explicit-swift-module-map-file") }),
              paths.count == 1, let i = paths.first, i + 1 < arguments.count, arguments[i + 1].hasPrefix("/") else { return false }
        return URL(fileURLWithPath: arguments[i + 1]).resolvingSymlinksInPath().path == store
    }

    struct Reader: Equatable, Sendable {
        // Independent read-only CAS queries use short-lived subprocesses.
        // Keep the number of simultaneous readers small and
        // bound memory by returning only hashes, never bodies, from workers.
        static let workers = min(4, ProcessInfo.processInfo.activeProcessorCount)

        let tool: String
        let store: URL

        init(_ map: CASImportMap) throws {
            store = URL(fileURLWithPath: map.store)
            guard store.resolvingSymlinksInPath().path == map.store, FileManager.default.fileExists(atPath: map.store) else {
                throw ImpactError("Missing or redirected compiler CAS")
            }
            tool = try CommandRunner.run("/usr/bin/xcrun", ["--find", "llvm-cas"], at: store, waitForTerminationSignal: true).text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard tool.hasPrefix("/"), URL(fileURLWithPath: tool).deletingLastPathComponent().resolvingSymlinksInPath() ==
                URL(fileURLWithPath: map.compiler).deletingLastPathComponent().resolvingSymlinksInPath() else {
                throw ImpactError("CAS toolchain differs from captured compiler")
            }
        }

        func read(_ action: String, _ id: String) throws -> CommandOutput {
            guard CASImportMap.valid(id) else { throw ImpactError("Malformed LLVM CAS identifier") }
            let flags = action == "--validate-object" ? ["--check-hash"] : []
            let arguments = ["--cas=" + store.path, action] + flags + [id]
            #if os(macOS)
            // The reader has already resolved the toolchain's absolute llvm-cas.
            // Avoid a directory and three temporary files per object. Drain binary
            // output while running and keep stderr separate, even on success.
            // No ID, object or mutable action-cache result is cached here.
            guard let diagnostics = tmpfile() else { throw ImpactError("Cannot open compiler CAS diagnostics") }
            defer { fclose(diagnostics) }
            let errors = FileHandle(fileDescriptor: fileno(diagnostics), closeOnDealloc: false)
            let process = Process(), output = Pipe()
            process.executableURL = URL(fileURLWithPath: tool, isDirectory: false)
            process.arguments = arguments
            process.currentDirectoryURL = store
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = output
            process.standardError = errors
            let done = DispatchSemaphore(value: 0)
            process.terminationHandler = { _ in done.signal() }
            try process.run()
            let bytes: Data
            do {
                bytes = try output.fileHandleForReading.readToEnd() ?? Data()
            } catch {
                try? output.fileHandleForReading.close()
                done.wait()
                throw error
            }
            done.wait()
            try errors.seek(toOffset: 0)
            let result = CommandOutput(status: process.terminationStatus, stdout: bytes, stderr: try errors.readToEnd() ?? Data())
            guard process.terminationReason == .exit, result.status == 0 else {
                let detail = String(decoding: result.stderr + result.stdout, as: UTF8.self)
                throw ImpactError("\(tool) \(action) failed (\(result.status)):\n\(detail.suffix(8000))")
            }
            return result
            #else
            return try CommandRunner.run(tool, arguments, at: store, waitForTerminationSignal: true)
            #endif
        }

        func blob(_ id: String) throws -> Data {
            _ = try read("--validate-object", id)
            return try read("--cat-blob", id).stdout
        }

        // A cache key addresses a mutable action-cache mapping. Bind both
        // the resolved result and its primary output to the captured files.
        fileprivate typealias CheckedOutput = (proof: CASImportEvidence.Output, blob: String)

        fileprivate func authenticate(_ key: String, digest: String, previous: CheckedOutput? = nil) throws -> CheckedOutput {
            _ = try read("--validate-object", key)
            let result = try read("--get-cache-result", key).text.trimmingCharacters(in: .whitespacesAndNewlines)
            _ = try read("--validate-object", result)
            if let previous {
                // The authenticated result ID binds its primary blob. Even on
                // a repeat, check the live mapping, disk bytes and every CAS
                // object (including blob content) before accepting this proof.
                guard previous.proof.result == result, previous.proof.digest == digest else {
                    throw ImpactError("Cached PCM mapping or module bytes changed")
                }
                _ = try read("--validate-object", previous.blob)
                return previous
            }
            guard let first = try read("--ls-node-refs", result).text.split(whereSeparator: \.isWhitespace).first else {
                throw ImpactError("Missing cached module output")
            }
            guard try XcodeGraphCache.digest(blob(String(first))) == digest else {
                throw ImpactError("Cached module bytes disagree with compiler input")
            }
            return (.init(result: result, digest: digest), String(first))
        }

        /// Dedicated to one importer's lifetime. Never serialized, shared
        /// across stores or used by execution-time verification.
        struct PCMChecks {
            private var context: Reader?
            private var checked: [String: CheckedOutput] = [:]

            mutating func verify(_ inputs: [(key: String, digest: String)], with reader: Reader) throws {
                guard reader.store.resolvingSymlinksInPath().path == reader.store.path,
                      FileManager.default.fileExists(atPath: reader.store.path) else {
                    throw ImpactError("Missing or redirected compiler CAS")
                }
                if context != reader { context = reader; checked.removeAll() }
                var unique: [String: String] = [:]
                for (key, digest) in inputs {
                    guard unique[key] == nil || unique[key] == digest else {
                        throw ImpactError("Conflicting cached PCM input")
                    }
                    unique[key] = digest
                }
                let previous = checked
                let verified = try BoundedWork.map(unique.sorted { $0.key < $1.key }, workers: Reader.workers) { key, digest in
                    (key, try reader.authenticate(key, digest: digest, previous: previous[key]))
                }
                for (key, output) in verified { checked[key] = output }
            }
        }

        /// The caller owns the results for exactly one evidence collection.
        /// Never drop a conflicting digest for a repeated action-cache key.
        func authenticate(_ inputs: [(key: String, digest: String)],
                          recording outputs: inout [String: CASImportEvidence.Output]) throws {
            var pending: [String: String] = [:]
            for (key, digest) in inputs {
                if let previous = outputs[key]?.digest ?? pending[key] {
                    guard previous == digest else { throw ImpactError("Cached module bytes disagree with compiler input") }
                } else {
                    pending[key] = digest
                }
            }
            let checked = try BoundedWork.map(pending.sorted { $0.key < $1.key }, workers: Self.workers) { key, digest in
                (key, try authenticate(key, digest: digest).proof)
            }
            for (key, proof) in checked { outputs[key] = proof }
        }
    }
}

struct CASImportEvidence: Codable, Equatable, Sendable {
    struct Output: Codable, Equatable, Sendable {
        let result: String
        let digest: String
    }
    var maps: [String: CASImportMap] = [:]
    var outputs: [String: Output] = [:]
    var clangIncludeTrees: [String: String]? = nil
    var clangInputFiles: [String: String]? = nil

    // One inventory can import the same PCM from many Swift modules. Only
    // successful producer reads are reusable, within this inventory alone.
    mutating func recordIncludeTrees(for keys: Set<String>, read: @escaping @Sendable (String) throws -> String) throws {
        let missing = keys.filter { clangIncludeTrees?[$0] == nil }.sorted()
        let trees = try BoundedWork.map(missing, workers: CASImportMap.Reader.workers) { key in
            (key, try? read(key))
        }
        for (key, tree) in trees {
            if let tree {
                if clangIncludeTrees == nil { clangIncludeTrees = [:] }
                clangIncludeTrees?[key] = tree
            }
        }
    }
}

extension HelperBindingBuildEvidence {
    func verifyClangInputs() throws {
        let inputs = (casEvidence?.clangInputFiles ?? [:]).sorted { $0.key < $1.key }
        _ = try BoundedWork.map(inputs, workers: CASImportMap.Reader.workers) { path, digest in
            guard PackageClangInputs.regular(path),
                  try ArtifactFiles.digest(URL(fileURLWithPath: path)) == digest else {
                throw ImpactError("Cached PCM input changed or redirected: " + path)
            }
        }
    }

    func verifyCAS() throws {
        try verifyClangInputs()
        guard let casEvidence else { return }
        guard let first = casEvidence.maps.values.first, !casEvidence.outputs.isEmpty else { throw ImpactError("Incomplete CAS inventory") }
        let reader = try CASImportMap.Reader(first)
        let tool = URL(fileURLWithPath: reader.tool).resolvingSymlinksInPath()
        guard try ArtifactFiles.digest(tool) == inputFiles[tool.path] else { throw ImpactError("CAS tool changed") }
        let workers = CASImportMap.Reader.workers
        let maps = casEvidence.maps.sorted { $0.key < $1.key }
        guard maps.allSatisfy({ $0.value.store == first.store && $0.value.compiler == first.compiler }) else {
            throw ImpactError("CAS context changed")
        }
        _ = try BoundedWork.map(maps, workers: workers) { _, map in
            _ = try reader.blob(map.id)
        }
        let trees = (casEvidence.clangIncludeTrees ?? [:]).sorted { $0.key < $1.key }
        _ = try BoundedWork.map(trees, workers: workers) { key, tree in
            guard casEvidence.outputs[key] != nil, try CachedClangInputs(reader: reader, key: key).tree == tree else {
                throw ImpactError("Cached PCM include tree changed")
            }
            _ = try reader.read("--validate-object", tree)
        }
        // Each action-cache mapping is mutable. Authenticate every key again
        // with a fresh reader, even after another verify in the same process.
        _ = try BoundedWork.map(casEvidence.outputs.sorted { $0.key < $1.key }, workers: workers) { key, output in
            guard try reader.authenticate(key, digest: output.digest).proof == output else {
                throw ImpactError("Compiler cache result changed")
            }
        }
    }
}

extension XcodeBuildArtifact {
    func verifyCapturedCompilerInputs() throws {
        var pluginInputs = compilerPluginFiles ?? [:]
        for (path, digest) in macroLauncherFiles ?? [:] {
            guard pluginInputs[path] == nil || pluginInputs[path] == digest else {
                throw ImpactError("Conflicting captured compiler plugin input: " + path)
            }
            pluginInputs[path] = digest
        }
        for (path, digest) in pluginInputs.sorted(by: { $0.key < $1.key }) {
            guard PackageClangInputs.regular(path),
                  try ArtifactFiles.digest(URL(fileURLWithPath: path)) == digest else {
                throw ImpactError("Captured compiler plugin input changed or redirected: " + path)
            }
        }
        try helperBindingBuild?.verifyClangInputs()
        for (_, proof) in (linkedPlatformInputs ?? [:]).sorted(by: { $0.key < $1.key }) {
            try proof.verifyPlatformResolutions()
        }
    }

    /// Return only imports from the seal authenticated by this verification.
    @discardableResult
    func verifyCAS() throws -> [String: [String]]? {
        try verifyCapturedCompilerInputs()
        if let missingCASModules {
            throw ImpactError("Missing required CAS import maps for " + missingCASModules.joined(separator: ", "))
        }
        if let casSeal {
            guard let requiredCASMaps, !requiredCASMaps.isEmpty, helperBindingBuild == nil, helperBindingInputs == nil else {
                throw ImpactError("Missing or conflicting CAS seal requirements")
            }
            return try casSeal.runtimeImports(self, required: requiredCASMaps)
        }
        // Older archives may carry verified maps without the separate requirement.
        guard let required = requiredCASMaps ?? helperBindingBuild?.casEvidence?.maps else { return nil }
        guard !required.isEmpty, let binding = helperBindingBuild,
              binding.casEvidence?.maps == required, binding.matches(self),
              binding.fingerprint == helperBindingInputs else {
            throw ImpactError("Missing or mismatched required CAS evidence for the captured build")
        }
        try binding.verifyCAS()
        return binding.importedModules
    }
}
