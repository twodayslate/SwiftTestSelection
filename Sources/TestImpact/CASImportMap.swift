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

    struct Reader {
        let tool: String
        let store: URL
        var outputs: [String: (result: String, digest: String)] = [:]

        init(_ map: CASImportMap) throws {
            store = URL(fileURLWithPath: map.store)
            guard store.resolvingSymlinksInPath().path == map.store, FileManager.default.fileExists(atPath: map.store) else {
                throw ImpactError("Missing or redirected compiler CAS")
            }
            tool = try CommandRunner.run("/usr/bin/xcrun", ["--find", "llvm-cas"], at: store).text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard tool.hasPrefix("/"), URL(fileURLWithPath: tool).deletingLastPathComponent().resolvingSymlinksInPath() ==
                URL(fileURLWithPath: map.compiler).deletingLastPathComponent().resolvingSymlinksInPath() else {
                throw ImpactError("CAS toolchain differs from captured compiler")
            }
        }

        func read(_ action: String, _ id: String) throws -> CommandOutput {
            guard CASImportMap.valid(id) else { throw ImpactError("Malformed LLVM CAS identifier") }
            let flags = action == "--validate-object" ? ["--check-hash"] : []
            return try CommandRunner.run(tool, ["--cas=" + store.path, action] + flags + [id], at: store, waitForTerminationSignal: true)
        }

        func blob(_ id: String) throws -> Data {
            _ = try read("--validate-object", id)
            return try read("--cat-blob", id).stdout
        }

        // A cache key addresses a mutable action-cache mapping. Bind both
        // the resolved result and its primary output to the captured files.
        mutating func authenticate(_ key: String, digest: String) throws -> String {
            if outputs[key] == nil {
                _ = try read("--validate-object", key)
                let result = try read("--get-cache-result", key).text.trimmingCharacters(in: .whitespacesAndNewlines)
                _ = try read("--validate-object", result)
                guard let first = try read("--ls-node-refs", result).text.split(whereSeparator: \.isWhitespace).first else {
                    throw ImpactError("Missing cached module output")
                }
                outputs[key] = (result, try XcodeGraphCache.digest(blob(String(first))))
            }
            guard let output = outputs[key], output.digest == digest else { throw ImpactError("Cached module bytes disagree with compiler input") }
            return output.result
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
}

extension HelperBindingBuildEvidence {
    func verifyClangInputs() throws {
        for (path, digest) in (casEvidence?.clangInputFiles ?? [:]).sorted(by: { $0.key < $1.key }) {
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
        var reader = try CASImportMap.Reader(first)
        let tool = URL(fileURLWithPath: reader.tool).resolvingSymlinksInPath()
        guard try ArtifactFiles.digest(tool) == inputFiles[tool.path] else { throw ImpactError("CAS tool changed") }
        for map in casEvidence.maps.values {
            guard map.store == first.store, map.compiler == first.compiler else { throw ImpactError("CAS context changed") }
            _ = try reader.blob(map.id)
        }
        for (key, tree) in casEvidence.clangIncludeTrees ?? [:] {
            guard casEvidence.outputs[key] != nil, try CachedClangInputs(reader: reader, key: key).tree == tree else { throw ImpactError("Cached PCM include tree changed") }
            _ = try reader.read("--validate-object", tree)
        }
        for (key, output) in casEvidence.outputs {
            guard try reader.authenticate(key, digest: output.digest) == output.result else {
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

    func verifyCAS() throws {
        try verifyCapturedCompilerInputs()
        if let missingCASModules {
            throw ImpactError("Missing required CAS import maps for " + missingCASModules.joined(separator: ", "))
        }
        if let casSeal {
            guard let requiredCASMaps, !requiredCASMaps.isEmpty, helperBindingBuild == nil, helperBindingInputs == nil else {
                throw ImpactError("Missing or conflicting CAS seal requirements")
            }
            return try casSeal.verify(self, required: requiredCASMaps)
        }
        // Older archives may carry verified maps without the separate requirement.
        guard let required = requiredCASMaps ?? helperBindingBuild?.casEvidence?.maps else { return }
        guard !required.isEmpty, let binding = helperBindingBuild,
              binding.casEvidence?.maps == required, binding.matches(self),
              binding.fingerprint == helperBindingInputs else {
            throw ImpactError("Missing or mismatched required CAS evidence for the captured build")
        }
        try binding.verifyCAS()
    }
}
