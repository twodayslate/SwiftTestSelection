// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import Testing
@testable import TestImpact

#if os(macOS)
@Test func capturedCASImportMap() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
    let store = root.appendingPathComponent("CompilationCache.noindex/builtin")
    try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let compiler = try CommandRunner.run("xcrun", ["--find", "swiftc"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let source = root.appendingPathComponent("Example.swift")
    try Data("struct Example {}".utf8).write(to: source)
    let job = try CommandRunner.run(compiler, ["-v", "-c", "-explicit-module-build", "-cache-compile-job", "-cas-path", store.path,
        "-module-cache-path", root.appendingPathComponent("Modules").path, source.path], at: root)
    let line = try #require(String(decoding: job.stdout + job.stderr, as: UTF8.self).components(separatedBy: .newlines).last {
        $0.contains("-primary-file") && $0.contains("-explicit-swift-module-map-file")
    })
    let args = try XcodeSourceFileList.parse(line)
    let map = try #require(try CASImportMap(arguments: args, compiler: compiler, derived: root))
    #expect(throws: ImpactError.self) { try CASImportMap(arguments: args + ["-cas-path", "/other"], compiler: compiler, derived: root) }
    #expect(throws: ImpactError.self) { try CASImportMap(arguments: args + ["-explicit-swift-module-map-file", map.id], compiler: compiler, derived: root) }
    let reader = try CASImportMap.Reader(map)
    let entries = try #require(JSONSerialization.jsonObject(with: reader.blob(map.id)) as? [[String: Any]])
    let list = root.appendingPathComponent("Example.SwiftFileList")
    try Data(source.path.utf8).write(to: list)
    let log = "builtin-SwiftDriver -- \(compiler) -explicit-module-build -module-name Example @\(list.path)"
    var capture = CapturedSIL(modules: [:], fingerprints: [:], diagnostics: [])
    capture.casMaps["Example"] = map
    let cachedLog = log + " -cache-compile-job -cas-path " + store.path
    #expect(throws: ImpactError.self) { try HelperBindingBuildEvidence.compilerInputs(log: log, source: root, captured: capture) }
    let (files, imports, evidence) = try HelperBindingBuildEvidence.compilerInputs(log: cachedLog, source: root, captured: capture)
    #expect(imports["Example"]?.contains("Swift") == true)
    let products = ["Example.xctestrun": "digest"]
    let binding = HelperBindingBuildEvidence(casEvidence: evidence, sourceInputs: "source", inputFiles: files,
        importedModules: imports, buildLogDigest: "log", buildSettingsDigest: "settings", productsDigest: try XcodeGraphCache.key(products))
    var artifact = XcodeBuildArtifact(revision: "head", context: [:], toolchain: "swift",
        buildLogDigest: "log", buildSettingsDigest: "settings", productsDirectory: root.path,
        xctestrun: "Example.xctestrun", products: products)
    artifact.requiredCASMaps = capture.requiredCASMaps
    #expect(throws: ImpactError.self) { try artifact.verifyCAS() }
    artifact.helperBindingBuild = binding
    artifact.helperBindingInputs = binding.fingerprint
    let restored = try JSONDecoder().decode(XcodeBuildArtifact.self, from: JSONEncoder().encode(artifact))
    try restored.verifyCAS()
    artifact.requiredCASMaps?["MissingModule"] = map
    #expect(throws: ImpactError.self) { try artifact.verifyCAS() }
    var altered = binding
    let key = try #require(evidence?.outputs.keys.first)
    altered.casEvidence?.outputs[key] = .init(result: map.id, digest: "wrong")
    #expect(throws: ImpactError.self) { try altered.verifyCAS() }
    #expect(throws: ImpactError.self) { try reader.blob("llvmcas://" + String(repeating: "0", count: 64)) }
    #expect(throws: ImpactError.self) { try reader.blob("llvmcas://invalid") }
    let disk = root.appendingPathComponent("Example-dependencies-1.json")
    try JSONSerialization.data(withJSONObject: entries.map { $0.filter { !$0.key.hasSuffix("CacheKey") } }).write(to: disk)
    #expect(try HelperBindingBuildEvidence.compilerInputs(log: log, source: root).1 == imports)
    #expect(throws: ImpactError.self) { try HelperBindingBuildEvidence.compilerInputs(log: cachedLog, source: root, captured: capture) }
    try FileManager.default.removeItem(at: store)
    #expect(throws: ImpactError.self) { try restored.verifyCAS() }
}
#endif
