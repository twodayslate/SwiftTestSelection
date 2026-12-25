// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import Testing
@testable import TestImpact

@Test func sealedCaptureChecksProvenanceCoverageAndEveryFile() throws {
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent("sealed-sil-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temp) }
    _ = try CommandRunner.run("git", ["init"], at: temp)
    _ = try CommandRunner.run("git", ["-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "--allow-empty", "-m", "fixture"], at: temp)
    let root = try GitChanges.repositoryRoot(at: temp)
    let revision = try GitChanges.revision("HEAD", at: root)
    let source = root.appendingPathComponent("A.swift")
    let missing = root.appendingPathComponent("B.swift")
    try Data("func a() {}".utf8).write(to: source)
    try Data("func b() {}".utf8).write(to: missing)
    let job = root.appendingPathComponent("job")
    try FileManager.default.createDirectory(at: job, withIntermediateDirectories: true)
    let sil = job.appendingPathComponent("output.sil")
    try Data("// a(), loc \"\(source.path)\":1:1\nsil hidden @a : $@convention(thin) () -> () {\n} // end sil function\n".utf8).write(to: sil)
    let record: [String: Any] = ["status": "complete", "arguments": ["-module-name", "M", "-g", "-Onone"],
        "directory": root.path, "sources": [source.path: try ArtifactFiles.digest(source), missing.path: try ArtifactFiles.digest(missing)],
        "sourceFiles": [source.path, missing.path], "primaryFiles": [source.path], "silFiles": ["output.sil"], "silSHA256": ["output.sil": try ArtifactFiles.digest(sil)]]
    let manifest = job.appendingPathComponent("manifest.json")
    try JSONSerialization.data(withJSONObject: record).write(to: manifest)
    var seal: [String: Any] = ["schemaVersion": 1, "root": root.path, "revision": revision, "toolchain": "compiler",
        "buildLogDigest": "log", "buildSettingsDigest": "settings", "products": ["app": "digest"],
        "manifests": ["job/manifest.json": try ArtifactFiles.digest(manifest)], "inventory": ["M": [source.path, missing.path]]]
    let sealPath = root.appendingPathComponent("build.json")
    let log = root.appendingPathComponent("build.log")
    try Data("builtin-SwiftDriver -- swiftc -module-name M \"\(source.path)\" \"\(missing.path)\"\n".utf8).write(to: log)
    let settings = root.appendingPathComponent("settings.json")
    try Data("[]".utf8).write(to: settings)
    let products = root.appendingPathComponent("Build/Products")
    try FileManager.default.createDirectory(at: products, withIntermediateDirectories: true)
    let product = products.appendingPathComponent("app")
    try Data("binary".utf8).write(to: product)
    let productManifest = try ArtifactFiles.manifest(at: products)
    let logDigest = try ArtifactFiles.digest(log), settingsDigest = try ArtifactFiles.digest(settings)
    seal["buildLogDigest"] = logDigest; seal["buildSettingsDigest"] = settingsDigest; seal["products"] = productManifest
    let inputs = XcodeBuildInputs(derivedData: root, buildLog: log, buildSettings: settings, xctestrun: product, revision: revision)
    func load(context: String? = nil, helper: String? = nil, arguments: [String]? = nil) throws -> CapturedSIL {
        try JSONSerialization.data(withJSONObject: seal).write(to: sealPath)
        return try CapturedSIL.load(at: root, root: root, inputs: inputs, logDigest: logDigest, settingsDigest: settingsDigest, products: productManifest, toolchain: "compiler", expectedContext: context, expectedHelper: helper, expectedXcodebuildArguments: arguments)
    }
    let incomplete = try load()
    #expect(incomplete.modules.isEmpty)
    #expect(incomplete.diagnostics.contains { $0.contains("replaying") })
    // A later package snapshot cannot replace the compiler job's original bytes.
    let originalSource = try Data(contentsOf: source)
    try Data("func changed() {}".utf8).write(to: source)
    seal["packageClangInputs"] = ["files": [source.path: try ArtifactFiles.digest(source)], "failures": [:]]
    #expect(throws: ImpactError.self) { try load() }
    try originalSource.write(to: source)
    seal.removeValue(forKey: "packageClangInputs")
    var partialCAS = record
    partialCAS["compiler"] = "/usr/bin/swiftc"
    partialCAS["arguments"] = ["-module-name", "M", "-g", "-Onone", "-cache-compile-job",
        "-cas-path", root.appendingPathComponent("CompilationCache.noindex/builtin").path,
        "-explicit-swift-module-map-file", "llvmcas://" + String(repeating: "a", count: 64)]
    try JSONSerialization.data(withJSONObject: partialCAS).write(to: manifest)
    seal["manifests"] = ["job/manifest.json": try ArtifactFiles.digest(manifest)]
    let replay = try load()
    #expect(replay.modules["M"] == nil)
    #expect(replay.diagnostics == incomplete.diagnostics)
    #expect(replay.casMaps.isEmpty)
    #expect(replay.requiredCASMaps?["M"] != nil)
    #expect(throws: ImpactError.self) {
        try HelperBindingBuildEvidence.compilerInputs(log: "", source: root, captured: replay)
    }

    // The cached driver is authoritative even if the frontend journal
    // disappeared altogether or only supplied a non-CAS job.
    let originalLog = try Data(contentsOf: log)
    let list = root.appendingPathComponent("M.SwiftFileList")
    try Data("\(source.path)\n\(missing.path)".utf8).write(to: list)
    let flags = root.appendingPathComponent("flags.rsp"), nested = root.appendingPathComponent("nested.rsp")
    try Data("@\(nested.path)".utf8).write(to: flags)
    try Data("-cache-compile-job".utf8).write(to: nested)
    let stale = root.appendingPathComponent("M-dependencies-stale.json")
    try JSONSerialization.data(withJSONObject: [["moduleName": "Neighbor", "modulePath": sil.path]]).write(to: stale)
    var diskJob = record
    diskJob["primaryFiles"] = []
    try JSONSerialization.data(withJSONObject: diskJob).write(to: manifest)
    for journals in [[:], ["job/manifest.json": try ArtifactFiles.digest(manifest)]] {
        let caching = journals.isEmpty ? "-cache-compile-job" : "@\(flags.path)"
        let cachedLog = "builtin-SwiftDriver -- /usr/bin/swiftc -module-name M -explicit-module-build \(caching) -cas-path \(root.path)/CompilationCache.noindex/builtin @\(list.path)"
        try Data(cachedLog.utf8).write(to: log)
        let cachedDigest = try ArtifactFiles.digest(log)
        var cachedSeal = seal
        cachedSeal["buildLogDigest"] = cachedDigest
        cachedSeal["manifests"] = journals
        func loadCached() throws -> CapturedSIL {
            try JSONSerialization.data(withJSONObject: cachedSeal).write(to: sealPath)
            return try CapturedSIL.load(at: root, root: root, inputs: inputs, logDigest: cachedDigest,
                settingsDigest: settingsDigest, products: productManifest, toolchain: "compiler")
        }
        #expect(throws: ImpactError.self) { try loadCached() }
        let files = journals.isEmpty ? [list] : [list, flags, nested]
        cachedSeal["responseFiles"] = try Dictionary(uniqueKeysWithValues: files.map { file in
            // Python's Path.resolve preserves /private on macOS.
            let path = try #require(realpath(file.path, nil))
            defer { free(path) }
            return (String(cString: path), try ArtifactFiles.digest(file))
        })
        let absent = try loadCached()
        #expect(absent.modules.isEmpty)
        #expect(absent.missingCASModules == ["M"])
        #expect(absent.diagnostics.contains { $0.contains("replaying module") })
        var artifact = XcodeBuildArtifact(revision: revision, context: [:], toolchain: "compiler",
            buildLogDigest: cachedDigest, buildSettingsDigest: settingsDigest, productsDirectory: products.path,
            xctestrun: "app", products: productManifest)
        try artifact.captureBindingInputs(log: cachedLog, source: root, captured: absent)
        #expect(artifact.helperBindingBuild == nil)
        #expect(artifact.helperBindingBuildFailure?.contains("Incomplete CAS module coverage for M") == true)
        let restored = try JSONDecoder().decode(XcodeBuildArtifact.self, from: JSONEncoder().encode(artifact))
        #expect(throws: ImpactError.self) { try restored.verifyCAS() }
        for file in files {
            let original = try Data(contentsOf: file)
            // The same source inventory cannot authenticate a removed cache flag.
            try (file == list ? original + Data(" ".utf8) : Data("-g".utf8)).write(to: file)
            #expect(throws: ImpactError.self) { try absent.validateFiles() }
            #expect(throws: ImpactError.self) { try loadCached() }
            try original.write(to: file)
        }
        try absent.validateFiles()
    }
    try originalLog.write(to: log)
    try FileManager.default.removeItem(at: stale)

    var complete = record
    complete["primaryFiles"] = [] // Whole-module capture covers both inputs.
    try JSONSerialization.data(withJSONObject: complete).write(to: manifest)
    seal["manifests"] = ["job/manifest.json": try ArtifactFiles.digest(manifest)]
    let capture = try load()
    #expect(capture.diagnostics.isEmpty)
    #expect(try capture.parse(module: "M", sourceRoot: root)?.functions["a"] != nil)
    // Loaded binary bytes belong to the frontend journal, independently of
    // whether this consumer supplied the access contract needed for inventory.
    let originalJournal = try Data(contentsOf: manifest), originalSeal = try Data(contentsOf: sealPath)
    let resolvedBinary = try #require(realpath(product.path, nil)); defer { free(resolvedBinary) }
    let binaryPath = String(cString: resolvedBinary)
    var withPlugin = complete
    withPlugin["arguments"] = ["-module-name", "M", "-g", "-Onone", "-load-resolved-plugin", "#" + binaryPath + "#Plugin"]
    withPlugin["pluginBinaries"] = [binaryPath: try ArtifactFiles.digest(product)]
    try JSONSerialization.data(withJSONObject: withPlugin).write(to: manifest)
    seal["manifests"] = ["job/manifest.json": try ArtifactFiles.digest(manifest)]
    #expect(try load().pluginBinaries[binaryPath] == ArtifactFiles.digest(product))
    withPlugin.removeValue(forKey: "pluginBinaries")
    try JSONSerialization.data(withJSONObject: withPlugin).write(to: manifest)
    seal["manifests"] = ["job/manifest.json": try ArtifactFiles.digest(manifest)]
    #expect(throws: ImpactError.self) { try load() }
    withPlugin["pluginBinaries"] = [binaryPath: "stale-plugin-bytes"]
    try JSONSerialization.data(withJSONObject: withPlugin).write(to: manifest)
    seal["manifests"] = ["job/manifest.json": try ArtifactFiles.digest(manifest)]
    #expect(throws: (any Error).self) { try load() }

    // Resolved SDK libraries can load in process or through a server. Seal
    // both loaded files even when no package macro contract is available.
    let server = root.appendingPathComponent("sdk-plugin-server")
    try Data("server bytes".utf8).write(to: server)
    let serverRealpath = try #require(realpath(server.path, nil)); defer { free(serverRealpath) }
    let serverPath = String(cString: serverRealpath)
    for serverOperand in ["", serverPath] {
        withPlugin["arguments"] = ["-module-name", "M", "-g", "-Onone", "-load-resolved-plugin", binaryPath + "#" + serverOperand + "#SDKMacro"]
        var binaries = [binaryPath: try ArtifactFiles.digest(product)]
        if !serverOperand.isEmpty { binaries[serverPath] = try ArtifactFiles.digest(server) }
        withPlugin["pluginBinaries"] = binaries
        try JSONSerialization.data(withJSONObject: withPlugin).write(to: manifest)
        seal["manifests"] = ["job/manifest.json": try ArtifactFiles.digest(manifest)]
        let sdkCapture = try load()
        #expect(sdkCapture.pluginBinaries == binaries)
        var sdkRetained = XcodeBuildArtifact(revision: revision, context: [:], toolchain: "compiler",
            buildLogDigest: logDigest, buildSettingsDigest: settingsDigest, productsDirectory: products.path,
            xctestrun: "app", products: productManifest)
        try sdkRetained.captureBindingInputs(log: "unsupported", source: root, captured: sdkCapture)
        let sdkRestored = try JSONDecoder().decode(XcodeBuildArtifact.self, from: JSONEncoder().encode(sdkRetained))
        try sdkRestored.verifyCapturedCompilerInputs()
        for path in binaries.keys {
            let file = URL(fileURLWithPath: path), original = try Data(contentsOf: file)
            try Data("changed SDK plugin".utf8).write(to: file)
            #expect(throws: (any Error).self) { try sdkCapture.validateFiles() }
            #expect(throws: (any Error).self) { try sdkRestored.verifyCapturedCompilerInputs() }
            try original.write(to: file)
        }
        if !serverOperand.isEmpty {
            withPlugin["pluginBinaries"] = [binaryPath: try ArtifactFiles.digest(product)]
            try JSONSerialization.data(withJSONObject: withPlugin).write(to: manifest)
            seal["manifests"] = ["job/manifest.json": try ArtifactFiles.digest(manifest)]
            #expect(throws: ImpactError.self) { try load() }
        }
    }

    // Opting in requires a receipt for every executable operand. The graph
    // retains the original plugin identity and separately seals its bootstrap.
    let encoding = "0x1f5:0x0:0x0"
    seal["inputIdentity"] = ["macroTextEncoding": encoding]
    withPlugin["arguments"] = ["-module-name", "M", "-g", "-Onone", "-load-plugin-executable", binaryPath + "#Plugin", "-load-resolved-plugin", "#" + binaryPath + "#Plugin"]
    withPlugin["pluginBinaries"] = [binaryPath: try ArtifactFiles.digest(product)]
    try JSONSerialization.data(withJSONObject: withPlugin).write(to: manifest)
    seal["manifests"] = ["job/manifest.json": try ArtifactFiles.digest(manifest)]
    #expect(throws: ImpactError.self) { try load() }
    let canonicalRoot = try #require(realpath(root.path, nil)); defer { free(canonicalRoot) }
    let launcherDirectory = URL(fileURLWithPath: String(cString: canonicalRoot)).appendingPathComponent("wrapper/macro-launchers/test-key")
    try FileManager.default.createDirectory(at: launcherDirectory, withIntermediateDirectories: true)
    let launcher = launcherDirectory.appendingPathComponent("launcher")
    let launcherSource = launcherDirectory.appendingPathComponent("launcher.c")
    let receipt = launcherDirectory.appendingPathComponent("receipt.json")
    try Data("sealed native launcher".utf8).write(to: launcher)
    try Data(CapturedMacroLauncher.source(binary: binaryPath, encoding: encoding).utf8).write(to: launcherSource)
    let launcherRecord: [String: Any] = ["version": 1, "binary": binaryPath,
        "binarySHA256": try ArtifactFiles.digest(product), "launcher": launcher.path,
        "launcherSHA256": try ArtifactFiles.digest(launcher), "source": launcherSource.path,
        "sourceSHA256": try ArtifactFiles.digest(launcherSource), "textEncoding": encoding]
    try JSONSerialization.data(withJSONObject: launcherRecord).write(to: receipt)
    seal["macroLaunchers"] = [receipt.path: try ArtifactFiles.digest(receipt)]
    let bootstrapped = try load()
    #expect(bootstrapped.macroLauncherFiles.count == 4)
    #expect(bootstrapped.pluginBinaries == [binaryPath: try ArtifactFiles.digest(product)])
    seal["inputIdentity"] = ["macroTextEncoding": encoding, "macroActivityMode": "disable"]
    #expect(throws: ImpactError.self) { try load() }
    let originalLauncherSource = try Data(contentsOf: launcherSource)
    let originalLauncherReceipt = try Data(contentsOf: receipt)
    try Data(CapturedMacroLauncher.source(binary: binaryPath, encoding: encoding, activity: "disable").utf8).write(to: launcherSource)
    var activityRecord = launcherRecord
    activityRecord["version"] = 2
    activityRecord["activityMode"] = "disable"
    activityRecord["sourceSHA256"] = try ArtifactFiles.digest(launcherSource)
    try JSONSerialization.data(withJSONObject: activityRecord).write(to: receipt)
    seal["macroLaunchers"] = [receipt.path: try ArtifactFiles.digest(receipt)]
    let quietMacro = try load()
    #expect(quietMacro.macroLauncherFiles.count == 4)
    try quietMacro.validateFiles()
    // Logging is an independent, explicit host input. Version 2 and a missing
    // policy cannot authorize a version-3 launcher, even with matching hashes.
    seal["inputIdentity"] = ["macroTextEncoding": encoding, "macroActivityMode": "disable", "macroLogMode": "disable"]
    #expect(throws: ImpactError.self) { try load() }
    let activitySource = try Data(contentsOf: launcherSource)
    let activityReceipt = try Data(contentsOf: receipt)
    try Data(CapturedMacroLauncher.source(binary: binaryPath, encoding: encoding, activity: "disable", log: "disable").utf8).write(to: launcherSource)
    var logRecord = activityRecord
    logRecord["version"] = 3
    logRecord["logMode"] = "disable"
    logRecord["sourceSHA256"] = try ArtifactFiles.digest(launcherSource)
    try JSONSerialization.data(withJSONObject: logRecord).write(to: receipt)
    seal["macroLaunchers"] = [receipt.path: try ArtifactFiles.digest(receipt)]
    let quietLogging = try load()
    try quietLogging.validateFiles()
    #expect(quietLogging.macroLauncherFiles.count == 4)
    for identity in [["macroTextEncoding": encoding, "macroActivityMode": "disable"],
                     ["macroTextEncoding": encoding, "macroActivityMode": "disable", "macroLogMode": "YES"],
                     ["macroTextEncoding": encoding, "macroLogMode": "disable"]] {
        seal["inputIdentity"] = identity
        #expect(throws: ImpactError.self) { try load() }
    }
    try Data(CapturedMacroLauncher.source(binary: binaryPath, encoding: encoding, log: "disable").utf8).write(to: launcherSource)
    logRecord.removeValue(forKey: "activityMode")
    logRecord["sourceSHA256"] = try ArtifactFiles.digest(launcherSource)
    try JSONSerialization.data(withJSONObject: logRecord).write(to: receipt)
    seal["macroLaunchers"] = [receipt.path: try ArtifactFiles.digest(receipt)]
    seal["inputIdentity"] = ["macroTextEncoding": encoding, "macroLogMode": "disable"]
    try load().validateFiles()
    try activitySource.write(to: launcherSource)
    try activityReceipt.write(to: receipt)
    seal["macroLaunchers"] = [receipt.path: try ArtifactFiles.digest(receipt)]
    seal["inputIdentity"] = ["macroTextEncoding": encoding]
    #expect(throws: ImpactError.self) { try load() }
    try originalLauncherSource.write(to: launcherSource)
    try originalLauncherReceipt.write(to: receipt)
    seal["macroLaunchers"] = [receipt.path: try ArtifactFiles.digest(receipt)]
    var retained = XcodeBuildArtifact(revision: revision, context: [:], toolchain: "compiler",
        buildLogDigest: logDigest, buildSettingsDigest: settingsDigest, productsDirectory: products.path,
        xctestrun: "app", products: productManifest)
    // Even an unsupported binding input cannot drop bootstrap verification.
    try retained.captureBindingInputs(log: "unsupported", source: root, captured: bootstrapped)
    #expect(retained.helperBindingBuild == nil)
    let restoredLauncher = try JSONDecoder().decode(XcodeBuildArtifact.self, from: JSONEncoder().encode(retained))
    try restoredLauncher.verifyCapturedCompilerInputs()
    var conflicting = restoredLauncher
    conflicting.compilerPluginFiles = [launcher.path: "different-sealed-digest"]
    #expect(throws: ImpactError.self) { try conflicting.verifyCapturedCompilerInputs() }
    for file in [receipt, launcher, launcherSource] {
        let original = try Data(contentsOf: file)
        try Data("changed".utf8).write(to: file)
        #expect(throws: (any Error).self) { try bootstrapped.validateFiles() }
        #expect(throws: (any Error).self) { try restoredLauncher.verifyCapturedCompilerInputs() }
        #expect(throws: (any Error).self) { try load() }
        try original.write(to: file)
    }
    seal.removeValue(forKey: "inputIdentity")
    #expect(throws: ImpactError.self) { try load() }
    seal.removeValue(forKey: "macroLaunchers")
    try originalJournal.write(to: manifest)
    seal["manifests"] = ["job/manifest.json": try ArtifactFiles.digest(manifest)]
    try originalSeal.write(to: sealPath)
    for file in [product, log, settings] {
        let original = try Data(contentsOf: file)
        try Data("changed after load".utf8).write(to: file)
        #expect(throws: (any Error).self) { try capture.validateFiles() }
        try original.write(to: file)
    }
    let added = products.appendingPathComponent("extra-resource")
    try Data("added".utf8).write(to: added)
    #expect(throws: (any Error).self) { try capture.validateFiles() }
    try FileManager.default.removeItem(at: added)
    try capture.validateFiles()
    seal["helperIdentity"] = "helper"
    seal["inputIdentity"] = ["context": "context", "helper": "helper"]
    _ = try load(context: "context", helper: "helper")
    _ = try load(arguments: []) // Legacy captures have the default empty argument policy.
    #expect(throws: (any Error).self) { try load(arguments: ["-skipMacroValidation"]) }
    seal["inputIdentity"] = ["context": "context", "helper": "helper", "xcodebuildArguments": ["-skipMacroValidation", "CUSTOM_SETTING=one"]] as [String: Any]
    _ = try load(arguments: ["-skipMacroValidation", "CUSTOM_SETTING=one"])
    #expect(throws: (any Error).self) { try load(arguments: []) }
    #expect(throws: (any Error).self) { try load(arguments: ["CUSTOM_SETTING=one", "-skipMacroValidation"]) }
    #expect(throws: (any Error).self) { try load(context: "stale", helper: "helper") }
    #expect(throws: (any Error).self) { try load(context: "context", helper: "changed") }
    seal["toolchain"] = "different"
    #expect(throws: (any Error).self) { try load() }
    seal["toolchain"] = "compiler"
    try Data("tampered".utf8).write(to: sil)
    #expect(throws: (any Error).self) { try load() }
    try FileManager.default.removeItem(at: sil)
    #expect(throws: (any Error).self) { try load() }
}

@Test func hashingAndSourceInventoriesDetectChangesAndPreserveParallelResults() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    for i in 0..<20 { try Data(repeating: UInt8(i), count: 16384).write(to: root.appendingPathComponent("\(i).swift")) }
    #expect(try ArtifactFiles.manifest(at: root, workers: 1) == ArtifactFiles.manifest(at: root, workers: 4))
    let list = root.appendingPathComponent("M.SwiftFileList")
    try Data("\"\(root.path)/0.swift\"\n".utf8).write(to: list)
    let log = "builtin-SwiftDriver -- swiftc -module-name M @\"\(list.path)\""
    let before = try ArtifactFiles.sourceInputs(log: log, directory: root)
    try Data("new source".utf8).write(to: root.appendingPathComponent("0.swift"))
    #expect(try before != ArtifactFiles.sourceInputs(log: log, directory: root))
}

@Test func compilerSourceFingerprintIgnoresInactiveListsButRejectsMissingActiveInputs() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("Active.swift")
    let list = root.appendingPathComponent("Active.SwiftFileList")
    try Data("func active() {}".utf8).write(to: source)
    try Data("Active.swift\n".utf8).write(to: list)
    let log = "builtin-SwiftDriver -- swiftc -module-name Active @Active.SwiftFileList"
    let before = try ArtifactFiles.sourceInputs(log: log, directory: root)
    let stale = root.appendingPathComponent("Inactive.SwiftFileList")
    try Data("Deleted.swift\n".utf8).write(to: stale)
    #expect(try ArtifactFiles.sourceInputs(log: log, directory: root) == before)
    // Adding an active source must change the fingerprint, even when its bytes
    // match another source. A missing active source or response file must fail.
    let added = root.appendingPathComponent("Added.swift")
    try Data(contentsOf: source).write(to: added)
    try Data("Active.swift Added.swift\n".utf8).write(to: list)
    #expect(try ArtifactFiles.sourceInputs(log: log, directory: root) != before)
    try FileManager.default.removeItem(at: added)
    #expect(throws: (any Error).self) { try ArtifactFiles.sourceInputs(log: log, directory: root) }
    try FileManager.default.removeItem(at: list)
    #expect(throws: (any Error).self) { try ArtifactFiles.sourceInputs(log: log, directory: root) }
}

@Test func compilerSourceFingerprintHandlesWorkingDirectoriesAndResponseFiles() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let nested = root.appendingPathComponent("Nested")
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let direct = nested.appendingPathComponent("Direct.swift")
    let literal = nested.appendingPathComponent("Space Name.swift")
    try Data("func direct() {}".utf8).write(to: direct)
    try Data("func literal() {}".utf8).write(to: literal)
    try Data("Space Name.swift\n".utf8).write(to: nested.appendingPathComponent("sources.list"))
    try Data("@nested.rsp".utf8).write(to: nested.appendingPathComponent("outer.rsp"))
    try Data("Direct.swift -filelist sources.list".utf8).write(to: nested.appendingPathComponent("nested.rsp"))
    let log = "cd \"\(nested.path)\"\nbuiltin-SwiftDriver -- swiftc -module-name M @outer.rsp"
    let fingerprints = try ArtifactFiles.sourceInputs(log: log, directory: root)
    #expect(fingerprints.count == 5)
    #expect(fingerprints[direct.path] != nil && fingerprints[literal.path] != nil)
    let working = "builtin-SwiftDriver -- swiftc -working-directory Nested Direct.swift"
    #expect(try ArtifactFiles.sourceInputs(log: working, directory: root)[direct.path] == fingerprints[direct.path])
    try Data("@outer.rsp".utf8).write(to: nested.appendingPathComponent("nested.rsp"))
    #expect(throws: ImpactError.self) { try ArtifactFiles.sourceInputs(log: log, directory: root) }
    #expect(throws: ImpactError.self) { try ArtifactFiles.sourceInputs(log: "", directory: root) }
}

@Test func mappingFingerprintTracksExistenceContentsAndResolvedPath() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("GeneratedMappings.json")
    let missing = try ArtifactFiles.mappingInputs(path: file.lastPathComponent, root: root)
    try Data(#"{"version":1,"features":[]}"#.utf8).write(to: file)
    let first = try ArtifactFiles.mappingInputs(path: file.lastPathComponent, root: root)
    #expect(first != missing)
    try Data("invalid JSON".utf8).write(to: file)
    #expect(try ArtifactFiles.mappingInputs(path: file.lastPathComponent, root: root) != first)
    try FileManager.default.removeItem(at: file)
    #expect(try ArtifactFiles.mappingInputs(path: file.lastPathComponent, root: root) == missing)
    let target = root.appendingPathComponent("Target.json")
    try Data(#"{"version":1,"features":[]}"#.utf8).write(to: target)
    try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
    #expect(try ArtifactFiles.mappingInputs(path: file.lastPathComponent, root: root) != first)
    #expect(throws: ImpactError.self) { try ArtifactFiles.mappingInputs(path: "../outside.json", root: root) }
    #expect(throws: ImpactError.self) { try ArtifactFiles.mappingInputs(path: file.path, root: root) }
}

@Test func emptyAndPlatformExcludedPrimariesPreserveMixedCapturedModules() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("empty-primary-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let sources = ["Aliases.swift": "import Foundation\ntypealias Object = NSObject\n", "Empty.swift": "", "Excluded.swift": "#if os(Linux)\npublic func linuxOnly() {}\n#endif\n", "Real.swift": "public func value() -> Int { 42 }\n"]
    let sdk = try CommandRunner.run("xcrun", ["--show-sdk-path"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    var args = ["-frontend", "-c", "-parse-as-library", "-sdk", sdk, "-g", "-Onone", "-module-name", "CaptureEmpty"]
    var map: [String: [String: String]] = [:]
    for (name, text) in sources.sorted(by: { $0.key < $1.key }) {
        let file = root.appendingPathComponent(name)
        try text.write(to: file, atomically: true, encoding: .utf8)
        args += ["-primary-file", file.path]
        map[file.path] = ["sil": root.appendingPathComponent(name + ".sil").path]
    }
    let fileMap = root.appendingPathComponent("outputs.json")
    try JSONEncoder().encode(map).write(to: fileMap)
    args += ["-supplementary-output-file-map", fileMap.path]
    for name in sources.keys.sorted() { args += ["-o", root.appendingPathComponent(name + ".o").path] }
    _ = try CommandRunner.run("swiftc", args, at: root)
    let files = sources.keys.sorted().map { root.appendingPathComponent($0 + ".sil") }
    for name in ["Empty.swift", "Excluded.swift", "Aliases.swift"] {
        let file = root.appendingPathComponent(name + ".sil")
        #expect(try SILParser.parse(file: file, module: "CaptureEmpty", sourceRoot: root).functions.isEmpty)
        try CapturedSIL.validateEmptyFragment(file)
    }
    let capture = CapturedSIL(modules: ["CaptureEmpty": files], fingerprints: try Dictionary(uniqueKeysWithValues: files.map { ($0.path, try ArtifactFiles.digest($0)) }), diagnostics: [])
    let fragment = try capture.parse(module: "CaptureEmpty", sourceRoot: root)
    let parsed = try #require(fragment)
    #expect(parsed.functions.values.contains { $0.name == "value()" })
    for malformed in ["", "sil_stage canonical\nimport Swift\n", "sil_stage raw\nimport Swift\n", "sil_stage canonical\nunsupported declaration"] {
        let file = root.appendingPathComponent("malformed.sil")
        try malformed.write(to: file, atomically: true, encoding: .utf8)
        #expect(throws: CapturedSIL.UnsupportedLayout.self) { try CapturedSIL.validateEmptyFragment(file) }
    }
}

@Test func unsupportedCapturedLayoutReplaysButIntegrityFailuresDoNot() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("capture-replay-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("Value.swift"), sil = root.appendingPathComponent("captured.sil")
    try "public func value() -> Int { 42 }".write(to: source, atomically: true, encoding: .utf8)
    try "unsupported capture layout".write(to: sil, atomically: true, encoding: .utf8)
    let compiler = try CommandRunner.run("xcrun", ["--find", "swiftc"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let log = "builtin-SwiftDriver -- \(compiler) -module-name CaptureReplay -parse-as-library -g -Onone \(source.path)"
    let captured = CapturedSIL(modules: ["CaptureReplay": [sil]], fingerprints: [sil.path: try ArtifactFiles.digest(sil)], diagnostics: [])
    // Do not block a Swift Testing cooperative executor while waiting for the
    // extractor's bounded worker queue (other compiled suites run concurrently).
    func extract(allowReplay: Bool = true) async -> (DependencyGraph, [String]) {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                var messages: [String] = []
                let graph = XcodeCompilerGraph.extract(log: log, sourceRoot: root, directory: root, derived: root,
                    progress: { messages.append($0) }, ownership: ["CaptureReplay": ["Value.swift"]], captured: captured, allowCompilerReplay: allowReplay)
                continuation.resume(returning: (graph, messages))
            }
        }
    }
    let (graph, messages) = await extract()
    #expect(graph.diagnostics.isEmpty)
    #expect(graph.functions.values.contains { $0.name == "value()" })
    #expect(messages.contains { $0.contains("replaying module") })
    let (forbidden, forbiddenMessages) = await extract(allowReplay: false)
    #expect(forbidden.functions.isEmpty)
    #expect(forbidden.diagnostics.contains {
        $0.contains("CaptureReplay") && $0.contains(sil.path) &&
        $0.contains("expected canonical SIL header") && $0.contains("Compiler replay is forbidden")
    })
    #expect(!forbiddenMessages.contains { $0.contains("replaying module") || $0.contains("Compiled ") })
    try "tampered".write(to: sil, atomically: true, encoding: .utf8)
    let (invalid, invalidMessages) = await extract()
    #expect(!invalid.diagnostics.isEmpty && invalid.functions.isEmpty)
    #expect(!invalidMessages.contains { $0.contains("replaying module") })
}

/// Read-only replay of the sealed real-app evidence from #44. No enumeration,
/// test bodies, source edits or artifact execution claims are involved.
@Test func sealedConsumerCaptureReplay() throws {
    guard let path = ProcessInfo.processInfo.environment["IMPACT_SEALED_CAPTURE_REPLAY"] else { return }
    let folder = URL(fileURLWithPath: path), session = folder.appendingPathComponent("head-capture")
    let seal = try JSONDecoder().decode(CapturedSIL.Seal.self, from: Data(contentsOf: session.appendingPathComponent("build.json")))
    let root = URL(fileURLWithPath: seal.root), derived = folder.appendingPathComponent("head-derived")
    let products = derived.appendingPathComponent("Build/Products")
    let runs = try FileManager.default.contentsOfDirectory(at: products, includingPropertiesForKeys: nil)
    let run = try #require(runs.first { $0.pathExtension == "xctestrun" })
    let inputs = XcodeBuildInputs(derivedData: derived, buildLog: session.appendingPathComponent("build.log"), buildSettings: session.appendingPathComponent("settings.json"), xctestrun: run, revision: seal.revision)
    let capture = try CapturedSIL.load(at: session, root: root, inputs: inputs, logDigest: ArtifactFiles.digest(inputs.buildLog),
        settingsDigest: ArtifactFiles.digest(inputs.buildSettings), products: ArtifactFiles.manifest(at: products), toolchain: ArtifactFiles.toolchain(at: root))
    var reference = try GraphArchive.decode(Data(contentsOf: folder.appendingPathComponent("head-graph.json")))
    let ownership = reference.targets.reduce(into: [String: Set<String>]()) { result, target in
        if let module = reference.modules[target.name] { result[module, default: []].formUnion(target.sourceFiles) }
    }
    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("sealed-replay-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: scratch) }
    let log = try String(contentsOf: inputs.buildLog, encoding: .utf8)
    var messages: [String] = []
    var graph = XcodeCompilerGraph.extract(log: log, sourceRoot: root, directory: root, derived: scratch,
        progress: { message in messages.append(message); print(message) }, ownership: ownership, captured: capture)
    #expect(graph.diagnostics.isEmpty, "\(graph.diagnostics)")
    for module in ["CloudKitSyncMonitor", "SnapshotTesting"] {
        #expect(messages.contains { $0.contains("Captured SIL " + module + ": validated primary coverage") })
        #expect(graph.functions.values.contains { $0.module == module })
    }
    XcodeCompilerGraph.bind(tests: reference.tests, modules: reference.modules, sources: reference.sources, graph: &graph)
    reference.dependencies = graph; reference.buildArtifact = nil
    try capture.validateFiles()
    let output = folder.appendingPathComponent("issue44-repaired-graph.json")
    try JSONEncoder().encode(reference).write(to: output)
    print("Validated \(capture.modules.count) captured modules, \(reference.tests.count) enumerated entries, \(graph.functions.count) functions; output \(output.path)")
}

/// Opt-in comparison on an actual retained Xcode fixture. The same sealed
/// products/sources feed independent capture and ordinary compiler extraction.
@Test func retainedCaptureMatchesReplayedProjectDependencies() throws {
    guard let path = ProcessInfo.processInfo.environment["IMPACT_RETAINED_CAPTURE_PARITY"] else { return }
    let folder = URL(fileURLWithPath: path), session = folder.appendingPathComponent("SILCapture")
    let seal = try JSONDecoder().decode(CapturedSIL.Seal.self, from: Data(contentsOf: session.appendingPathComponent("build.json")))
    let root = URL(fileURLWithPath: seal.root, isDirectory: true)
    let derived = folder.appendingPathComponent("DerivedData"), products = derived.appendingPathComponent("Build/Products")
    let runs = try FileManager.default.contentsOfDirectory(at: products, includingPropertiesForKeys: nil)
    let run = try #require(runs.first { $0.pathExtension == "xctestrun" })
    let inputs = XcodeBuildInputs(derivedData: derived, buildLog: session.appendingPathComponent("build.log"), buildSettings: session.appendingPathComponent("settings.json"), xctestrun: run, revision: seal.revision)
    let captured = try CapturedSIL.load(at: session, root: root, inputs: inputs, logDigest: ArtifactFiles.digest(inputs.buildLog),
        settingsDigest: ArtifactFiles.digest(inputs.buildSettings), products: ArtifactFiles.manifest(at: products), toolchain: ArtifactFiles.toolchain(at: root),
        exportedRevision: seal.revision, sourceExportDigest: ArtifactFiles.digest(folder.appendingPathComponent("source-export.json")),
        expectedContext: seal.inputIdentity?.context, expectedHelper: seal.helperIdentity)
    let reference = try GraphArchive.decode(Data(contentsOf: folder.appendingPathComponent("head-graph.json")))
    let ownership = reference.targets.reduce(into: [String: Set<String>]()) { result, target in
        if let module = reference.modules[target.name] { result[module, default: []].formUnion(target.sourceFiles) }
    }
    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("capture-parity-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: scratch) }
    let log = try String(contentsOf: inputs.buildLog, encoding: .utf8)
    var graphs: [DependencyGraph] = []
    for useCapture in [true, false] {
        var graph = XcodeCompilerGraph.extract(log: useCapture ? log : try captured.replayLog(log), sourceRoot: root,
            directory: root, derived: scratch, progress: { print($0) }, ownership: ownership, captured: useCapture ? captured : nil)
        #expect(graph.diagnostics.isEmpty, "\(graph.diagnostics)")
        XcodeCompilerGraph.bind(tests: reference.tests, modules: reference.modules, sources: reference.sources, graph: &graph)
        graphs.append(graph)
    }
    #expect(graphs[0].tests == graphs[1].tests)
    func projectFunctions(_ graph: DependencyGraph) -> Set<String> {
        Set(graph.functions.values.filter { node in
            node.regions.contains { ownership[node.module]?.contains($0.path) == true }
        }.map(\.id))
    }
    let project = projectFunctions(graphs[0]).union(projectFunctions(graphs[1]))
    for test in reference.tests {
        for id in project {
            let capturedPath = graphs[0].dependencyPath(from: graphs[0].tests[test] ?? [], to: [id])
            let replayedPath = graphs[1].dependencyPath(from: graphs[1].tests[test] ?? [], to: [id])
            #expect((capturedPath != nil) == (replayedPath != nil), "\(test) -> \(id)")
        }
    }
    print("Capture/replay reachability agrees for \(reference.tests.count) tests and \(project.count) project functions")
}
