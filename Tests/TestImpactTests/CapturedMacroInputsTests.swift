// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

@Test func packageMacroContractAuthenticatesFreshAndRetainedCompilerInputs() throws {
    let requested = FileManager.default.temporaryDirectory.appendingPathComponent("macro-contract-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: requested, withIntermediateDirectories: true)
    let resolved = try #require(realpath(requested.path, nil)); defer { free(resolved) }
    let temporary = URL(fileURLWithPath: String(cString: resolved))
    defer { try? FileManager.default.removeItem(at: temporary) }
    let source = temporary.appendingPathComponent("source"), derived = temporary.appendingPathComponent("DerivedData")
    let package = derived.appendingPathComponent("SourcePackages/checkouts/example-macros")
    let products = derived.appendingPathComponent("Build/Products"), sdk = temporary.appendingPathComponent("sdk")
    for path in [source, package, products.appendingPathComponent("Debug"), sdk.appendingPathComponent("bin"), sdk.appendingPathComponent("lib/swift/host/plugins")] {
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
    }
    func write(_ text: String, _ path: URL) throws { try Data(text.utf8).write(to: path) }
    let implementation = package.appendingPathComponent("Macro.swift"), resource = package.appendingPathComponent("resource.json")
    let external = temporary.appendingPathComponent("external.json"), binary = products.appendingPathComponent("Debug/ExampleMacros")
    let compiler = sdk.appendingPathComponent("bin/swiftc"), list = source.appendingPathComponent("UI.SwiftFileList")
    let ui = source.appendingPathComponent("UI.swift"), lock = source.appendingPathComponent("Package.resolved")
    try write("macro implementation", implementation); try write("package resource", resource)
    try write("declared external resource", external); try write("loaded binary", binary)
    try write("compiler", compiler); try write("func ui() {}", ui); try write(ui.path, list); try write("pins", lock)
    try write("toolchain plugin", sdk.appendingPathComponent("lib/swift/host/plugins/SDKPlugin"))
    let contract = source.appendingPathComponent(CapturedMacroInputs.contractName)
    let declaration: [String: Any] = ["version": 1, "plugins": [["module": "ExampleMacros", "package": "example-macros", "access": "syntax-and-declared-files"]],
        "packages": ["example-macros": String(repeating: "a", count: 40)], "files": [], "externalFiles": [external.path: try ArtifactFiles.digest(external)]]
    try JSONSerialization.data(withJSONObject: declaration).write(to: contract)
    let map = source.appendingPathComponent("UI-dependencies-1.json")
    try JSONSerialization.data(withJSONObject: [["moduleName": "Swift", "modulePath": compiler.path]]).write(to: map)
    var files: [String: String] = [:]
    for file in [implementation, resource, external, contract, lock] { files[file.path] = try ArtifactFiles.digest(file) }
    let macro = CapturedMacroInputs(version: 1, contract: contract.path, files: files, packages: ["example-macros": package.path], modules: ["ExampleMacros": "example-macros"])
    let binaryHash = try ArtifactFiles.digest(binary)
    var capture = CapturedSIL(modules: ["ExampleMacros": []], fingerprints: [implementation.path: files[implementation.path]!, binary.path: binaryHash], diagnostics: [])
    capture.macroInputs = macro; capture.pluginBinaries = [binary.path: binaryHash]
    capture.moduleSources = ["ExampleMacros": [implementation.path]]
    capture.buildSeal = (products, try ArtifactFiles.manifest(at: products), "log", "settings")
    let prefix = "cd \(source.path)\nbuiltin-SwiftDriver -- \(compiler.path) -module-name UI -explicit-module-build @\(list.path) "
    let operand = binary.path + "#ExampleMacros"
    let log = prefix + "-load-plugin-executable " + operand
    let fresh = try XcodeFreshExtractionInputs.read(log: log, source: source, captured: capture)
    #expect(fresh.files[binary.path] == binaryHash)
    for (path, hash) in files { #expect(fresh.files[path] == hash) }
    let artifact = XcodeBuildArtifact(revision: "head", context: [:], toolchain: "compiler", buildLogDigest: XcodeGraphCache.digest(Data(log.utf8)), buildSettingsDigest: "settings", productsDirectory: products.path, xctestrun: "Tests.xctestrun", products: capture.buildSeal!.products)
    let evidence = try HelperBindingBuildEvidence.capture(log: log, source: source, sourceInputs: ArtifactFiles.sourceInputs(log: log, directory: source), artifact: artifact, captured: capture)
    #expect(evidence.matches(artifact))
    #expect(evidence.inputFiles == fresh.files)
    for suffix in ["-load-plugin-executable=" + operand, "-Xfrontend -load-plugin-executable -Xfrontend " + operand,
                   "-load-resolved-plugin #" + operand, "-load-resolved-plugin=#" + operand,
                   "-Xfrontend -load-resolved-plugin -Xfrontend #" + operand] {
        #expect(try XcodeFreshExtractionInputs.read(log: prefix + suffix, source: source, captured: capture).files == fresh.files)
    }
    let alias = operand.replacingOccurrences(of: "/private/var/", with: "/var/").replacingOccurrences(of: "/private/tmp/", with: "/tmp/")
    #expect(alias != operand)
    #expect(try XcodeFreshExtractionInputs.read(log: prefix + "-load-plugin-executable " + alias, source: source, captured: capture).files[binary.path] == binaryHash)
    let binaryLink = products.appendingPathComponent("Debug/LinkedMacros")
    try FileManager.default.createSymbolicLink(at: binaryLink, withDestinationURL: binary)
    var linked = capture
    linked.buildSeal = (products, try ArtifactFiles.manifest(at: products), "log", "settings")
    #expect(throws: (any Error).self) {
        try XcodeFreshExtractionInputs.read(log: prefix + "-load-plugin-executable " + binaryLink.path + "#ExampleMacros", source: source, captured: linked)
    }
    try FileManager.default.removeItem(at: binaryLink)
    let response = source.appendingPathComponent("plugin.rsp")
    try write("-load-plugin-executable " + operand, response)
    #expect(try XcodeFreshExtractionInputs.read(log: prefix + "@" + response.path, source: source, captured: capture).files[binary.path] == binaryHash)
    // Joined SDK paths remain bounded, just like the split spelling.
    _ = try XcodeFreshExtractionInputs.read(log: log + " -plugin-path=" + sdk.appendingPathComponent("lib/swift/host/plugins").path, source: source, captured: capture)
    for path in [implementation, resource, external, contract, lock, binary] {
        let original = try Data(contentsOf: path)
        try (original + Data(" changed".utf8)).write(to: path)
        #expect(throws: (any Error).self, "\(path.path)") { try fresh.validate(log: log, source: source, captured: capture) }
        try original.write(to: path)
    }
    let extra = package.appendingPathComponent("unknown-resource")
    try write("new resource", extra)
    #expect(throws: (any Error).self) { try fresh.validate(log: log, source: source, captured: capture) }
    try FileManager.default.removeItem(at: extra)
    try FileManager.default.createSymbolicLink(at: extra, withDestinationURL: external)
    #expect(throws: (any Error).self) { try fresh.validate(log: log, source: source, captured: capture) }
    try FileManager.default.removeItem(at: extra)
    try fresh.validate(log: log, source: source, captured: capture)
    for boundary in ["contract", "binary", "module", "package"] {
        var missing = capture
        switch boundary {
        case "contract": missing.macroInputs = nil
        case "binary": missing.pluginBinaries = [:]
        case "module": missing = CapturedSIL(modules: [:], fingerprints: capture.fingerprints, diagnostics: [],
            macroInputs: capture.macroInputs, pluginBinaries: capture.pluginBinaries,
            moduleSources: capture.moduleSources, buildSeal: capture.buildSeal)
        default: missing.moduleSources = ["ExampleMacros": [ui.path]]
        }
        #expect(throws: (any Error).self, "\(boundary)") { try XcodeFreshExtractionInputs.read(log: log, source: source, captured: missing) }
    }
    for suffix in ["-load-plugin-executable " + binary.path + "#UnknownMacros", "-load-plugin-library " + binary.path, "-external-plugin-path /unknown", "-plugin-path=/unknown"] {
        do {
            _ = try XcodeFreshExtractionInputs.read(log: prefix + suffix, source: source, captured: capture)
            Issue.record("Accepted unknown macro boundary: \(suffix)")
        } catch { #expect(String(describing: error).contains("Module UI")); #expect(String(describing: error).contains("plugin")) }
    }
}

/// Optional inventory audit of a retained real capture. It reads existing
/// journals/products only; it never launches a compiler or a build.
@Test func realPackageMacroCapturedInputCorpus() throws {
    guard let directory = ProcessInfo.processInfo.environment["IMPACT_MACRO_INPUT_CAPTURE"] else { return }
    let bundle = URL(fileURLWithPath: directory)
    let graph = try XcodeAnalysis.executionGraph(at: bundle.appendingPathComponent("head-graph.json"))
    let artifact = try #require(graph.buildArtifact)
    let session = bundle.appendingPathComponent("SILCapture")
    let seal = try JSONDecoder().decode(CapturedSIL.Seal.self, from: Data(contentsOf: session.appendingPathComponent("build.json")))
    let inputs = XcodeBuildInputs(derivedData: bundle.appendingPathComponent("DerivedData"),
        buildLog: bundle.appendingPathComponent("build.log"), buildSettings: bundle.appendingPathComponent("build-settings.json"),
        xctestrun: URL(fileURLWithPath: artifact.productsDirectory).appendingPathComponent(artifact.xctestrun), revision: seal.revision)
    let source = URL(fileURLWithPath: seal.root)
    let capture = try CapturedSIL.load(at: session, root: source, inputs: inputs,
        logDigest: artifact.buildLogDigest, settingsDigest: artifact.buildSettingsDigest,
        products: artifact.products, toolchain: artifact.toolchain,
        exportedRevision: seal.revision, sourceExportDigest: seal.sourceExportDigest)
    let log = try String(contentsOf: inputs.buildLog, encoding: .utf8)
    let fresh = try XcodeFreshExtractionInputs.read(log: log, source: source, captured: capture)
    try fresh.validate(log: log, source: source, captured: capture)
    let evidence = try HelperBindingBuildEvidence.capture(log: log, source: source,
        sourceInputs: ArtifactFiles.sourceInputs(log: log, directory: source), artifact: artifact, captured: capture)
    #expect(evidence.matches(artifact))
    #expect(fresh.imports.count == capture.moduleSources.count)
    for (path, hash) in try #require(capture.macroInputs).files { #expect(fresh.files[path] == hash) }
    for (path, hash) in capture.pluginBinaries { #expect(fresh.files[path] == hash) }
}
