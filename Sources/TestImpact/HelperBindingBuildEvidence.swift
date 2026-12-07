// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

/// Exact input identities from the completed build's explicit import maps. No
/// dependency scan, compiler replay, base build, or inferred import ownership.
public struct HelperBindingBuildEvidence: Codable, Sendable {
    public var version = 2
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

    static func capture(log: String, source: URL, sourceInputs: [String: String], artifact: XcodeBuildArtifact,
                        captured: CapturedSIL? = nil,
                        inspectClangImports: ((String, [String], [[String: Any]]) -> Void)? = nil) throws -> Self {
        guard XcodeGraphCache.digest(Data(log.utf8)) == artifact.buildLogDigest else {
            throw ImpactError("Binding-review compiler log does not match the captured artifact")
        }
        try captured?.validateFiles()
        let (files, imported) = try compilerInputs(log: log, source: source, captured: captured, inspectClangImports: inspectClangImports)
        guard try sourceInputs == ArtifactFiles.sourceInputs(log: log, directory: source) else {
            throw ImpactError("Compiler source input bytes changed during binding evidence capture")
        }
        return .init(sourceInputs: try XcodeGraphCache.key(sourceInputs), inputFiles: files, importedModules: imported,
            buildLogDigest: artifact.buildLogDigest, buildSettingsDigest: artifact.buildSettingsDigest,
            productsDigest: try XcodeGraphCache.key(artifact.products))
    }

    /// Exact inputs to this build, without cross-build normalization or a new
    /// dependency scan. Fresh extraction validates these independently of reuse.
    static func compilerInputs(log: String, source: URL,
                               captured: CapturedSIL? = nil,
                               inspectClangImports: ((String, [String], [[String: Any]]) -> Void)? = nil) throws -> ([String: String], [String: [String]]) {
        var files: [String: String] = [:], imported: [String: [String]] = [:], invocations: [String: [String]] = [:]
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
        for raw in log.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("cd ") {
                let paths = try XcodeSourceFileList.parse(String(line.dropFirst(3)))
                guard paths.count == 1 else { throw ImpactError("Ambiguous binding-review compiler directory") }
                working = URL(fileURLWithPath: paths[0], relativeTo: source).standardizedFileURL
            }
            guard let marker = line.range(of: "builtin-SwiftDriver -- ") else { continue }
            var responseFiles = Set<URL>()
            func expand(_ arguments: [String], visiting: Set<String> = []) throws -> [String] {
                var expanded: [String] = []
                for argument in arguments {
                    guard argument.hasPrefix("@") else { expanded.append(argument); continue }
                    let file = URL(fileURLWithPath: String(argument.dropFirst()), relativeTo: working).standardizedFileURL
                    let canonical = file.resolvingSymlinksInPath().path
                    guard visiting.count < 64, !visiting.contains(canonical) else { throw ImpactError("Recursive binding-review response file") }
                    responseFiles.insert(file)
                    try record(file)
                    expanded += try expand(XcodeSourceFileList.parse(String(contentsOf: file, encoding: .utf8)), visiting: visiting.union([canonical]))
                }
                return expanded
            }
            let args = try expand(XcodeSourceFileList.parse(String(line[marker.upperBound...])))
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
            let operands = args.filter { !["-Xcc", "-Xfrontend"].contains($0) }
            let pluginFlags = ["-load-plugin-executable", "-load-plugin-library", "-external-plugin-path", "-plugin-path"]
            let plugins = URL(fileURLWithPath: compiler).resolvingSymlinksInPath().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("lib/swift/host/plugins")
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
                } else if flag == "-load-plugin-executable", let captured, let macro = captured.macroInputs {
                    let (binary, hash) = try macro.authenticate(executable: operand, consumer: module, inputDirectory: inputDirectory, capture: captured)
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
            let lists = responseFiles.filter { $0.pathExtension == "SwiftFileList" }
            guard lists.count == 1 else { throw ImpactError("Missing unique compiler source list for binding review") }
            let list = lists.first!
            let maps = try FileManager.default.contentsOfDirectory(at: list.deletingLastPathComponent(), includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix(module + "-dependencies-") && $0.pathExtension == "json" }
            guard maps.count == 1, let map = maps.first,
                  let entries = try JSONSerialization.jsonObject(with: Data(contentsOf: map)) as? [[String: Any]], !entries.isEmpty else {
                throw ImpactError("Missing unique explicit import map for " + module)
            }
            try record(map)
            var names = Set<String>()
            for entry in entries {
                guard Set(entry.keys).isSubset(of: ["moduleName", "modulePath", "isFramework", "clangModulePath", "clangModuleMapPath", "isBridgingHeaderDependency"]),
                      let name = entry["moduleName"] as? String, !name.isEmpty,
                      entry["modulePath"] is String || entry["clangModulePath"] is String else {
                    throw ImpactError("Incomplete or unsupported import record for " + module)
                }
                names.insert(name)
                for key in ["modulePath", "clangModulePath", "clangModuleMapPath"] {
                    if let value = entry[key] {
                        guard let path = value as? String, path.hasPrefix("/") else { throw ImpactError("Invalid explicit import path") }
                        try record(URL(fileURLWithPath: path))
                    }
                }
            }
            inspectClangImports?(compiler, args, entries)
            imported[module] = names.sorted()
            try directory(plugins)
        }
        guard !imported.isEmpty else { throw ImpactError("No captured import inventories") }
        // Ensure the captured map and module bytes remained stable throughout
        // evidence extraction; missing files never become an empty proof.
        for (path, digest) in files {
            let current = digest.hasPrefix("symlink:")
                ? "symlink:" + (try FileManager.default.destinationOfSymbolicLink(atPath: path))
                : try ArtifactFiles.digest(URL(fileURLWithPath: path))
            guard current == digest else { throw ImpactError("Binding-review input changed: " + path) }
        }
        return (files, imported)
    }
}
