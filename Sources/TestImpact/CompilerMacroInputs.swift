// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
#if canImport(MachO)
import MachO
#endif

/// Swift records the plugin binary used by each primary input in its make
/// dependencies. This also covers macro declarations imported from binary modules.
enum CompilerMacroInputs {
    static func annotate(_ sources: inout [String: SwiftSourceSnapshot], invocations: [String: [String]], root: URL, freshDerived: URL? = nil, captured: CapturedSIL? = nil, callAudit: IndexCallAudit? = nil) {
        let candidates = sources.keys.filter { key in
            guard let file = sources[key] else { return false }
            return file.attachedAttributeInputs?.isEmpty == false || file.units.contains(where: \.hasFileBindingCandidates) || file.environmentInputSites?.isEmpty == false || file.launchOperationSites?.isEmpty == false
        }
        guard !candidates.isEmpty || callAudit != nil else { return }
        var byModule: [String: [String: String]] = [:]
        for key in candidates {
            guard let id = sources[key]?.sourceIdentity(storedAs: key) else { continue }
            byModule[id.module, default: [:]][root.appendingPathComponent(id.path).resolvingSymlinksInPath().path] = key
            if sources[key]?.attachedAttributeInputs?.isEmpty == false {
                sources[key]?.usesUnmodeledMacroPlugin = true
                sources[key]?.indexedActor = nil
            }
            sources[key]?.indexedArrayAppendSites = nil
            sources[key]?.indexedArrayTypeSites = nil
            sources[key]?.indexedFileInitializers = nil
            sources[key]?.indexedEnvironmentInputs = nil
            sources[key]?.indexedLaunchOperations = nil
        }
        var binaryInputs: [String: Bool] = [:]
        lazy var activeCompiler = (try? CommandRunner.run("xcrun", ["--find", "swiftc"], at: root))?.text
            .trimmingCharacters(in: .whitespacesAndNewlines)
        for (module, args) in invocations {
            let files = byModule[module] ?? [:]
            guard !files.isEmpty || callAudit != nil, let compiler = args.first else { continue }
            guard let i = args.firstIndex(of: "-output-file-map"), i + 1 < args.count,
                  let data = try? Data(contentsOf: URL(fileURLWithPath: args[i + 1])),
                  let outputs = try? JSONDecoder().decode([String: [String: String]].self, from: data) else { continue }
            let stores = args.indices.compactMap { args[$0] == "-index-store-path" && $0 + 1 < args.count ? args[$0 + 1] : nil }
            let expectedStore = freshDerived?.appendingPathComponent("Index.noindex/DataStore").resolvingSymlinksInPath()
            let freshStore = expectedStore != nil && stores.count == 1 && compiler == activeCompiler &&
                URL(fileURLWithPath: stores[0]).resolvingSymlinksInPath().path == expectedStore?.path ? stores[0] : nil
            let testing = URL(fileURLWithPath: compiler).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("lib/swift/host/plugins/testing/libTestingMacros.dylib").resolvingSymlinksInPath()
            for (path, output) in outputs where !path.isEmpty {
                let file = URL(fileURLWithPath: path)
                let unit = output["index-unit-output-path"] ?? output["object"]
                if let callAudit, let store = freshStore, let unit {
                    callAudit.read(file: file, module: module, compiler: URL(fileURLWithPath: compiler), store: store, output: unit)
                }
                guard let key = files[file.resolvingSymlinksInPath().path], let snapshot = sources[key] else { continue }
                if let store = freshStore, let unit {
                    // One traversal for every requested token in this primary.
                    // Preserve strict USR ambiguity and multi-accessor inventories separately.
                    let inputs = Set((snapshot.environmentInputSites ?? [:]).keys)
                    let launches = Set((snapshot.launchOperationSites ?? [:]).keys)
                    let initializers = Set(snapshot.units.compactMap(\.fileObservationInitializerSites).flatMap { $0 })
                    let positions = Set(snapshot.units.compactMap(\.fileObservationAppendSites).flatMap { $0 })
                    let types = positions.isEmpty ? [] : Set(snapshot.units.compactMap(\.fileObservationArrayTypeSites).flatMap { $0 })
                    let requested = inputs.union(launches).union(initializers).union(positions).union(types)
                    if !requested.isEmpty {
                        let refs = IndexedReferences.read(at: requested, file: file, module: module,
                            compiler: URL(fileURLWithPath: compiler), store: store, output: unit)
                        if !inputs.isEmpty { sources[key]?.indexedEnvironmentInputs = refs?.inventories(at: inputs) ?? [:] }
                        if !launches.isEmpty { sources[key]?.indexedLaunchOperations = refs?.inventories(at: launches) ?? [:] }
                        if let bindings = refs?.resolved(at: initializers), !bindings.isEmpty {
                            sources[key]?.indexedFileInitializers = bindings
                        }
                        if let matches = refs?.matching(XCTestSourceFileAccess.arrayAppendUSR, at: positions), !matches.isEmpty {
                            sources[key]?.indexedArrayAppendSites = matches
                            if let bound = refs?.matching("s:Sa", at: types), !bound.isEmpty { sources[key]?.indexedArrayTypeSites = bound }
                        }
                    }
                }
                guard snapshot.attachedAttributeInputs?.isEmpty == false, let dependencyFile = output["dependencies"],
                      let text = try? String(contentsOfFile: dependencyFile, encoding: .utf8),
                      let delimiter = text.range(of: " : "),
                      let inputs = XcodeBuildEvidence.makefileInputs(text[delimiter.upperBound...]),
                      inputs.contains(path) else { continue }
                let usesPlugin = inputs.contains { input in
                    let binary = binaryInputs[input] ?? canLoadPlugin(input)
                    binaryInputs[input] = binary
                    // SDK Testing has its own registration/trait comparison.
                    // A sealed SDK SwiftMacros loader cannot shadow TestingMacros;
                    // Swift macro names themselves still retain full-input comparison.
                    let resolved = URL(fileURLWithPath: input).resolvingSymlinksInPath()
                    let sdkLibrary = captured?.sdkMacroLibraries[module]?.contains(resolved.path) == true &&
                        captured?.pluginBinaries[resolved.path].map { (try? ArtifactFiles.digest(resolved)) == $0 } == true
                    return binary && resolved != testing && !sdkLibrary
                }
                sources[key]?.usesUnmodeledMacroPlugin = usesPlugin
                if let store = freshStore, let snapshot = sources[key], snapshot.attachedAttributeInputs?["MainActor"] != nil,
                   let id = snapshot.sourceIdentity(storedAs: key), let unit {
                    sources[key]?.indexedActor = IndexedActorLocations.capture(file: URL(fileURLWithPath: path),
                        path: id.path, module: module, snapshot: snapshot, compiler: URL(fileURLWithPath: compiler), store: store, output: unit)
                }
            }
        }
    }

    /// Plugin executables and loadable libraries can have arbitrary names.
    /// A missing compiler input leaves the file's expansion provenance unknown.
    private static func canLoadPlugin(_ path: String) -> Bool {
        if FileManager.default.isExecutableFile(atPath: path) { return true }
        #if canImport(MachO)
        guard let file = FileHandle(forReadingAtPath: path) else { return true }
        defer { try? file.close() }
        let header: Data
        do { header = try file.read(upToCount: 4) ?? Data() }
        catch { return true }
        guard header.count == 4 else { return false }
        let magic = header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        return [MH_MAGIC, MH_CIGAM, MH_MAGIC_64, MH_CIGAM_64, FAT_MAGIC, FAT_CIGAM, FAT_MAGIC_64, FAT_CIGAM_64].contains(magic)
        #else
        return true
        #endif
    }
}
