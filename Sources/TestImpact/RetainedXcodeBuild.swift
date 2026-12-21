// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Caller-owned bundles have stable paths, an exclusive creation operation and a
/// completion marker published last. They never belong to the graph cache LRU.
enum RetainedXcodeBuild {
    static func create(at path: URL, cache: URL) throws -> URL {
        let path = path.standardizedFileURL.resolvingSymlinksInPath()
        let cache = cache.standardizedFileURL.resolvingSymlinksInPath()
        guard path != cache, !path.path.hasPrefix(cache.path + "/"), !cache.path.hasPrefix(path.path + "/") else {
            throw ImpactError("Retained builds and analysis cache must use separate directories.")
        }
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        // withIntermediateDirectories:false refuses an existing leaf; no run can
        // overwrite another run's products or adopt a cancelled partial export.
        guard !FileManager.default.fileExists(atPath: path.path) else {
            throw ImpactError("Retained build directory already exists. Choose a new path or explicitly remove the old caller-owned bundle.")
        }
        // Foundation may accept an existing directory in a racing mkdir. Use the
        // POSIX exclusive operation for a hard ownership boundary.
        guard mkdir(path.path, 0o700) == 0 else { throw ImpactError("Cannot exclusively create retained build directory: \(path.path)") }
        try Data("incomplete".utf8).write(to: path.appendingPathComponent("state"), options: .atomic)
        return path
    }

    private struct Completion: Codable {
        var schemaVersion = 1
        var graphDigest: String
        var inputIdentity: [String: String]
    }

    static func publish(graph: inout XcodeTestGraph, revision: String, context: [String: String], toolchain: String,
                        workspace: URL, settings: Data, inputIdentity: [String: String], capture: CapturedSIL? = nil,
                        headOnlyEvidence: HeadOnlyBuildEvidence? = nil, changedMacroPaths: Set<String> = []) throws -> URL {
        let products = workspace.appendingPathComponent("DerivedData/Build/Products")
        let runs = try FileManager.default.contentsOfDirectory(at: products, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "xctestrun" }
        guard runs.count == 1 else { throw ImpactError("Retained build requires exactly one .xctestrun; found \(runs.count). Specify one complete test plan.") }
        try ArtifactFiles.validateTestRun(runs[0], plan: context["testPlan"].flatMap { $0.isEmpty ? nil : $0 }, scheme: context["scheme"])
        let settingsFile = workspace.appendingPathComponent("build-settings.json")
        let logFile = workspace.appendingPathComponent("build.log")
        try settings.write(to: settingsFile, options: .atomic)
        var context = context
        let decoded = try JSONDecoder().decode([XcodeBuildSettings].self, from: settings)
        context["sdkAndArchitecture"] = Set(decoded.map { entry in
            ["CONFIGURATION", "SDK_NAME", "PLATFORM_NAME", "ARCHS"].map { entry.buildSettings[$0] ?? "" }.joined(separator: "|")
        }).sorted().joined(separator: "\n")
        let productManifest = try ArtifactFiles.manifest(at: products)
        let logDigest = try ArtifactFiles.digest(logFile), settingsDigest = try ArtifactFiles.digest(settingsFile)
        // Publish the snapshot checked against the original seal, never a newly
        // adopted product set after the base revision has finished building.
        if let capture {
            guard let seal = capture.buildSeal,
                  seal.productsDirectory.standardizedFileURL.resolvingSymlinksInPath() == products.standardizedFileURL.resolvingSymlinksInPath(),
                  seal.products == productManifest, seal.logDigest == logDigest, seal.settingsDigest == settingsDigest else {
                throw ImpactError("Retained products, log or settings no longer match the original SIL capture seal")
            }
        }
        graph.buildArtifact = XcodeBuildArtifact(revision: revision, context: context, toolchain: toolchain,
            buildLogDigest: logDigest, buildSettingsDigest: settingsDigest,
            productsDirectory: products.path, xctestrun: runs[0].lastPathComponent, products: productManifest)
        graph.buildArtifact?.simulatorRuntimes = inputIdentity["simulatorRuntimes"]
        if let headOnlyEvidence {
            guard headOnlyEvidence.matches(graph.buildArtifact!) else { throw ImpactError("Head-only audit does not match retained build inputs") }
            graph.buildArtifact?.headOnlyBuildEvidence = headOnlyEvidence
        }
        graph.buildArtifact?.helperFormattingBuild = try? .capture(log: Data(contentsOf: logFile), settings: settings,
            source: workspace.appendingPathComponent("source"), derived: workspace.appendingPathComponent("DerivedData"), captured: capture)
        let clang = XcodeResourceInputs.ClangImporter(derived: workspace.appendingPathComponent("DerivedData"),
            source: workspace.appendingPathComponent("source"), log: String(decoding: try Data(contentsOf: logFile), as: UTF8.self), packageSeal: capture?.packageClangInputs, systemInputs: capture?.systemClangInputs ?? [:])
        try graph.buildArtifact?.captureBindingInputs(log: String(decoding: Data(contentsOf: logFile), as: UTF8.self),
            source: workspace.appendingPathComponent("source"), captured: capture, inspectClangImports: clang.record)
        if let evidence = graph.buildArtifact?.helperBindingBuild {
            graph.buildArtifact?.headOnlyBuildEvidence?.hasOnlySystemClangInputs = clang.onlySystemInputs
            graph.buildArtifact?.headOnlyBuildEvidence?.clangInputFailure = clang.failure
            graph.buildArtifact?.headOnlyBuildEvidence?.clangPackageInputs = clang.packageEvidence
            if let capture, capture.diagnostics.isEmpty, let headOnlyEvidence, headOnlyEvidence.uncertainty == nil {
                let uiModules = Set(graph.targets.filter(\.isUITest).compactMap { graph.modules[$0.name] })
                let modules = Set(graph.sources.compactMap { key, snapshot -> String? in
                    guard snapshot.ordinaryMacroImports != nil,
                          let id = snapshot.sourceIdentity(storedAs: key), changedMacroPaths.contains(id.path),
                          snapshot.usesUnmodeledMacroPlugin == true || snapshot.indexedActor != nil ||
                            (uiModules.contains(id.module) && snapshot.hasTestingMacroSites) else { return nil }
                    return id.module
                })
                if !modules.isEmpty {
                    graph.buildArtifact?.macroDeclarations = try? CompilerMacroDeclarations.capture(modules: modules, sil: capture, build: evidence)
                }
            }
        }
        graph.restoreCASRuntimeInventory()
        let graphFile = workspace.appendingPathComponent("head-graph.json")
        // Keep the public bundle path stable; GraphArchive detects compact and
        // legacy JSON contents. Seal the bytes actually written to disk.
        try GraphArchive.encode(graph).write(to: graphFile, options: .atomic)
        let encoder = JSONEncoder()
        let completion = Completion(graphDigest: try ArtifactFiles.digest(graphFile), inputIdentity: inputIdentity)
        try encoder.encode(completion).write(to: workspace.appendingPathComponent("complete.json"), options: .atomic)
        try FileManager.default.removeItem(at: workspace.appendingPathComponent("state"))
        return graphFile
    }

    static func load(from path: URL) throws -> XcodeTestGraph {
        var graph = try readSealedGraph(from: path)
        graph.restoreCASRuntimeInventory()
        return graph
    }

    fileprivate static func readSealedGraph(from path: URL) throws -> XcodeTestGraph {
        guard !FileManager.default.fileExists(atPath: path.deletingLastPathComponent().appendingPathComponent("state").path) else {
            throw ImpactError("Retained build is incomplete. Build and select again into a new directory.")
        }
        let completion = try JSONDecoder().decode(Completion.self, from: Data(contentsOf: path.deletingLastPathComponent().appendingPathComponent("complete.json")))
        guard completion.schemaVersion == 1, completion.graphDigest == (try ArtifactFiles.digest(path)) else {
            throw ImpactError("Retained head graph is incomplete, corrupt, or incompatible. Build and select again.")
        }
        let graph = try GraphArchive.decodeValue(XcodeTestGraph.self, from: Data(contentsOf: path))
        try graph.buildArtifact?.verifyCapturedCompilerInputs()
        return graph
    }
}

extension XcodeAnalysis {
    /// Loads manual captures or completed retained bundles; partial retained builds
    /// cannot be adopted as ordinary saved graphs after cancellation.
    public static func executionGraph(at path: URL) throws -> XcodeTestGraph {
        try loadGraph(at: path, restoreRuntime: true)
    }

    /// Verification consumes an existing selection. Reconstructing the runtime
    /// inventory here would walk the entire CAS before the mandatory final check
    /// in verifyBuild. Keep the graph without that inventory private to this path.
    package func verifyBuild(_ report: ImpactReport, usingGraphAt path: URL, productsDirectory: URL? = nil) throws -> URL {
        try verifyBuild(report, using: Self.loadGraph(at: path, restoreRuntime: false), productsDirectory: productsDirectory)
    }

    private static func loadGraph(at path: URL, restoreRuntime: Bool) throws -> XcodeTestGraph {
        let parent = path.deletingLastPathComponent()
        if ["state", "complete.json"].contains(where: { FileManager.default.fileExists(atPath: parent.appendingPathComponent($0).path) }) {
            if !restoreRuntime { return try RetainedXcodeBuild.readSealedGraph(from: path) }
            return try RetainedXcodeBuild.load(from: path)
        }
        let graph = try GraphArchive.decodeValue(XcodeTestGraph.self, from: Data(contentsOf: path))
        try graph.buildArtifact?.verifyCapturedCompilerInputs()
        return graph
    }
}
