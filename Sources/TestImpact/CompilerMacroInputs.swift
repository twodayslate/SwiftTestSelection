// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
#if canImport(MachO)
import MachO
#endif

/// Swift records the plugin binary used by each primary input in its make
/// dependencies. This also covers macro declarations imported from binary modules.
enum CompilerMacroInputs {
    static func annotate(_ sources: inout [String: SwiftSourceSnapshot], invocations: [String: [String]], root: URL, freshDerived: URL? = nil, captured: CapturedSIL? = nil) {
        let candidates = sources.keys.filter { key in
            guard let file = sources[key] else { return false }
            return file.attachedAttributeInputs?.isEmpty == false || file.units.contains(where: \.hasFileBindingCandidates) || file.environmentInputSites?.isEmpty == false || file.launchOperationSites?.isEmpty == false
        }
        guard !candidates.isEmpty else { return }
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
            guard let files = byModule[module], let compiler = args.first else { continue }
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
                guard let key = files[file.resolvingSymlinksInPath().path], let snapshot = sources[key] else { continue }
                if let store = freshStore, let unit = output["index-unit-output-path"] ?? output["object"] {
                    if let inputs = snapshot.environmentInputSites, !inputs.isEmpty {
                        sources[key]?.indexedEnvironmentInputs = IndexedReferences.inventories(at: Set(inputs.keys), file: file, module: module,
                            compiler: URL(fileURLWithPath: compiler), store: store, output: unit)
                    }
                    if let launches = snapshot.launchOperationSites, !launches.isEmpty {
                        sources[key]?.indexedLaunchOperations = IndexedReferences.inventories(at: Set(launches.keys), file: file, module: module,
                            compiler: URL(fileURLWithPath: compiler), store: store, output: unit)
                    }
                    let initializers = Set(snapshot.units.compactMap(\.fileObservationInitializerSites).flatMap { $0 })
                    if !initializers.isEmpty {
                        let bindings = IndexedReferences.resolved(at: initializers, file: file, module: module,
                            compiler: URL(fileURLWithPath: compiler), store: store, output: unit)
                        if !bindings.isEmpty { sources[key]?.indexedFileInitializers = bindings }
                    }
                    let positions = Set(snapshot.units.compactMap(\.fileObservationAppendSites).flatMap { $0 })
                    if !positions.isEmpty {
                        let matches = IndexedReferences.matching(XCTestSourceFileAccess.arrayAppendUSR, at: positions, file: file, module: module,
                            compiler: URL(fileURLWithPath: compiler), store: store, output: unit)
                        if !matches.isEmpty { sources[key]?.indexedArrayAppendSites = matches }
                        let types = Set(snapshot.units.compactMap(\.fileObservationArrayTypeSites).flatMap { $0 })
                        if !matches.isEmpty && !types.isEmpty {
                            let bound = IndexedReferences.matching("s:Sa", at: types, file: file, module: module,
                                compiler: URL(fileURLWithPath: compiler), store: store, output: unit)
                            if !bound.isEmpty { sources[key]?.indexedArrayTypeSites = bound }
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
                   let id = snapshot.sourceIdentity(storedAs: key), let unit = output["index-unit-output-path"] ?? output["object"] {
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
