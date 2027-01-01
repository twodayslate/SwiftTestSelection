// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import Testing
@testable import TestImpact

@Test func cachedPCMProducerReadsAreLocalToOneInventory() throws {
    @Sendable func producer(_ digit: String) throws -> CachedClangInputs {
        let tree = "llvmcas://" + String(repeating: digit, count: 64)
        let argv = ["-emit-pcm", "-direct-clang-cc1-module-build", "-clang-include-tree-root", tree, ""]
        return try CachedClangInputs(commandLine: Data(argv.joined(separator: "\0").utf8))
    }
    var evidence = CASImportEvidence()
    let missing = try evidence.recordIncludeTrees(for: ["first"]) { _ in throw ImpactError("missing producer") }
    #expect(missing.isEmpty)
    #expect(evidence.clangIncludeTrees == nil)
    let pair = try evidence.recordIncludeTrees(for: ["first", "second"]) { try producer($0 == "first" ? "1" : "2") }
    #expect(pair.count == 2)
    let added = try evidence.recordIncludeTrees(for: ["first", "second", "third"]) { key in
        #expect(key == "third")
        return try producer("3")
    }
    #expect(Set(added.keys) == ["third"])
    let expected = try ["first": producer("1").tree, "second": producer("2").tree, "third": producer("3").tree]
    #expect(evidence.clangIncludeTrees == expected)
    var fresh = CASImportEvidence()
    let replacement = try fresh.recordIncludeTrees(for: ["first"]) { _ in try producer("4") }
    #expect(replacement["first"]?.tree != pair["first"]?.tree)
    #expect(fresh.clangIncludeTrees?["first"] == replacement["first"]?.tree)
}

@Test func compilerInputProfileSeparatesRepeatedReadsWithoutExposingIDs() {
    let profile = CompilerInputProfile()
    for id in ["secret", "secret", "different"] { profile.record("query", id: id) }
    profile.record("hit")
    let summary = profile.summary("test")
    #expect(summary.contains("query=3/2"))
    #expect(summary.contains("hit=1"))
    #expect(!summary.contains("secret"))
    #expect(!summary.contains("different"))
}

#if os(macOS)
@Test func pcmDependenciesRequireOneExactBasenameAndKey() {
    let entry = ["clangModulePath": "/tmp/PCM path/Core.pcm", "clangModuleCacheKey": "original"]
    let alternate = ["clangModulePath": "/tmp/Other/Core.pcm", "clangModuleCacheKey": "other"]
    let imports = CachedClangInputs.Imports([entry, alternate])
    #expect(imports.hasUniqueMatch("Core.pcm", key: "original"))
    #expect(!imports.hasUniqueMatch("Core.pcm", key: "unknown"))
    #expect(!imports.hasUniqueMatch("Other.pcm", key: "original"))
    let duplicate = CachedClangInputs.Imports([alternate, entry, entry])
    #expect(!duplicate.hasUniqueMatch("Core.pcm", key: "original"))
}

@Test func cachedPCMHeaderCoveragePreservesAliasAndMissingChecks() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let header = directory.appendingPathComponent("original.h"), alias = directory.appendingPathComponent("alias.h")
    try Data("header".utf8).write(to: header)
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: header)
    let files = [header.path: "digest"]
    #expect(XcodeResourceInputs.ClangImporter.covers([header.path], in: files))
    #expect(XcodeResourceInputs.ClangImporter.covers([header.path, alias.path], in: files))
    try FileManager.default.removeItem(at: alias)
    try Data("header".utf8).write(to: alias)
    #expect(!XcodeResourceInputs.ClangImporter.covers([header.path, alias.path], in: files))
}

@Test func cachedPCMProducerPreservesModuleMapPath() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
    let derived = root.appendingPathComponent("DerivedData")
    let store = derived.appendingPathComponent("CompilationCache.noindex/builtin")
    let include = root.appendingPathComponent("Package Headers 'quoted'")
    try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: include, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let header = include.appendingPathComponent("Value.h")
    try Data("int value(void);\n".utf8).write(to: header)
    try Data("module ReviewShim { header \"Value.h\" export * }\n".utf8)
        .write(to: include.appendingPathComponent("module.modulemap"))
    let source = root.appendingPathComponent("Example.swift")
    try Data("import ReviewShim\npublic func example() {}\n".utf8).write(to: source)
    let compiler = try CommandRunner.run("xcrun", ["--find", "swiftc"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let job = try CommandRunner.run(compiler, ["-v", "-c", "-explicit-module-build", "-cache-compile-job", "-cas-path", store.path,
        "-module-cache-path", root.appendingPathComponent("Modules").path, "-I", include.path, source.path], at: root)
    let line = try #require(String(decoding: job.stdout + job.stderr, as: UTF8.self).components(separatedBy: .newlines).last {
        $0.contains("-primary-file") && $0.contains("-explicit-swift-module-map-file")
    })
    let map = try #require(try CASImportMap(arguments: XcodeSourceFileList.parse(line), compiler: compiler, derived: derived))
    let reader = try CASImportMap.Reader(map)
    let entries = try #require(JSONSerialization.jsonObject(with: reader.blob(map.id)) as? [[String: Any]])
    let entry = try #require(entries.first { $0["moduleName"] as? String == "ReviewShim" })
    let key = try #require(entry["clangModuleCacheKey"] as? String)
    let path = try #require(entry["clangModuleMapPath"] as? String)
    let producer = try CachedClangInputs(reader: reader, key: key)
    try producer.validateIdentity(name: "ReviewShim", map: path, imports: .init(entries))
    var blobs: [String: String] = [:]
    let both = try CachedClangInputs.files(["first": producer, "second": producer], reader: reader, notes: [:], blobs: &blobs)
    let inputs = try #require(both["first"])
    #expect(inputs == both["second"])
    let digest = try ArtifactFiles.digest(header)
    #expect(inputs.contains { URL(fileURLWithPath: $0.key).resolvingSymlinksInPath() == header.resolvingSymlinksInPath() && $0.value == digest })
    #expect(throws: ImpactError.self) {
        try producer.validateIdentity(name: "ReviewShim", map: path + ".substituted", imports: .init(entries))
    }
}

@Test func cachedPCMProducerPreservesWordsInOptionOperands() throws {
    let tree = "llvmcas://" + String(repeating: "0", count: 64)
    let map = "/tmp/remap/overlay/module.modulemap"
    let words = ["-emit-pcm", "-clang-include-tree-root " + tree, "-module-name overlay",
        "-direct-clang-cc1-module-build", map, "-Xcc -I/tmp/overlay/headers",
        "-Xcc -fmodule-map-file='/tmp/remap maps/module.modulemap'", "-Xcc -Dremap=1"]
    let proof = try CachedClangInputs(commandLine: Data((words.joined(separator: "\0") + "\0").utf8))
    try proof.validateIdentity(name: "overlay", map: map, imports: .init([]))
    #expect(proof.tree == tree)
    #expect(proof.command.contains("-I/tmp/overlay/headers"))
    #expect(proof.command.contains("-fmodule-map-file=/tmp/remap maps/module.modulemap"))
    #expect(proof.command.contains("-Dremap=1"))
}

@Test(arguments: ["-vfsoverlay /tmp/vfs.json", "-vfsoverlay=/tmp/vfs.json",
    "-ivfsoverlay /tmp/vfs.json", "-ivfsoverlay/tmp/vfs.json", "--vfsoverlay=/tmp/vfs.json",
    "-remap-file /tmp/One.h;/tmp/Other.h", "-remap-file=/tmp/One.h;/tmp/Other.h",
    "-fprofile-remapping-file=/tmp/profile.txt", "-emit-remap-file-path /tmp/edits.json",
    "-enable-cross-import-overlays", "-disable-cross-import-overlays", "-disable-cross-import-overlay-search",
    "-swift-module-cross-import Kit /tmp/Kit.swiftoverlay", "-cas-plugin-path /tmp/plugin.dylib",
    "-cas-plugin-option name=value", "-fcas-plugin-path=/tmp/plugin.dylib", "-fcas-plugin-option=name=value"],
    ["", "-Xcc ", "-Xfrontend "])
func cachedPCMProducerRejectsUnverifiedInputOptions(_ option: String, _ forwarding: String) throws {
    let words = ["-emit-pcm", "-clang-include-tree-root llvmcas://" + String(repeating: "0", count: 64),
        "-module-name Shim", "-direct-clang-cc1-module-build", "/tmp/module.modulemap", forwarding + option]
    #expect(throws: ImpactError.self) {
        try CachedClangInputs(commandLine: Data((words.joined(separator: "\0") + "\0").utf8))
    }
}

@Test(arguments: ["plain", "overlay", "remap", "-vfsoverlay"])
func cachedPCMInputPathsDoNotActAsCompilerOptions(_ folder: String) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent(folder).resolvingSymlinksInPath()
    let derived = root.appendingPathComponent("DerivedData")
    let store = derived.appendingPathComponent("CompilationCache.noindex/builtin")
    let source = root.appendingPathComponent("source")
    let package = derived.appendingPathComponent("SourcePackages/checkouts/shims")
    let include = package.appendingPathComponent("Sources/Shims/include")
    try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: include, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
    try Data("int value(void);\n".utf8).write(to: include.appendingPathComponent("Value.h"))
    try Data("module ReviewShim { header \"Value.h\" export * }\n".utf8).write(to: include.appendingPathComponent("module.modulemap"))
    _ = try CommandRunner.run("git", ["init", "-q"], at: package)
    _ = try CommandRunner.run("git", ["add", "."], at: package)
    _ = try CommandRunner.run("git", ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "pin"], at: package)
    let revision = try CommandRunner.run("git", ["rev-parse", "HEAD"], at: package).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let resolution: [String: Any] = ["version": 3, "pins": [["identity": "shims", "kind": "remoteSourceControl", "location": "https://example.invalid/shims", "state": ["revision": revision]]]]
    try JSONSerialization.data(withJSONObject: resolution).write(to: source.appendingPathComponent("Package.resolved"))
    let inventory = try PackageClangInputs.inventory(package)
    let seal = CapturedSIL.PackageClangSeal(files: Dictionary(uniqueKeysWithValues: inventory.map { (package.appendingPathComponent($0.key).path, $0.value) }), failures: [:])
    let input = source.appendingPathComponent("Example.swift")
    try Data("import ReviewShim\npublic func example() {}\n".utf8).write(to: input)
    let compiler = try CommandRunner.run("xcrun", ["--find", "swiftc"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let output = try CommandRunner.run(compiler, ["-v", "-c", "-explicit-module-build", "-cache-compile-job", "-cas-path", store.path,
        "-module-cache-path", root.appendingPathComponent("Modules").path, "-I", include.path, input.path], at: root)
    let line = try #require(String(decoding: output.stdout + output.stderr, as: UTF8.self).components(separatedBy: .newlines).last {
        $0.contains("-primary-file") && $0.contains("-explicit-swift-module-map-file")
    })
    let args = try XcodeSourceFileList.parse(line)
    let cas = try #require(try CASImportMap(arguments: args, compiler: compiler, derived: derived))
    let reader = try CASImportMap.Reader(cas)
    let entries = try #require(JSONSerialization.jsonObject(with: reader.blob(cas.id)) as? [[String: Any]])
    let maps = try entries.compactMap { row -> (String, String)? in
        guard let path = row["clangModuleMapPath"] as? String else { return nil }
        let file = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        return (file.path, try ArtifactFiles.digest(file))
    }.reduce(into: [String: String]()) { $0[$1.0] = $1.1 }
    let importer = XcodeResourceInputs.ClangImporter(derived: derived, source: source, packageSeal: seal, systemInputs: maps)
    importer.record(compiler, args, entries, cas)
    let verified = importer.onlySystemInputs
    #expect(verified, "Folder \(folder): \(importer.failure ?? "")")
}

@Test func savedGraphSurvivesCachedPCMIntermediateCleanup() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
    let derived = root.appendingPathComponent("DerivedData")
    let store = derived.appendingPathComponent("CompilationCache.noindex/builtin")
    let intermediate = derived.appendingPathComponent("Build/Intermediates.noindex")
    try fm.createDirectory(at: store, withIntermediateDirectories: true)
    try fm.createDirectory(at: intermediate, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let source = root.appendingPathComponent("Example.swift")
    try Data("import SwiftShims\nstruct Example {}\n".utf8).write(to: source)
    let compiler = try CommandRunner.run("xcrun", ["--find", "swiftc"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let output = try CommandRunner.run(compiler, ["-v", "-c", "-explicit-module-build", "-cache-compile-job", "-cas-path", store.path,
        "-module-cache-path", intermediate.appendingPathComponent("Modules").path, source.path], at: root)
    let line = try #require(String(decoding: output.stdout + output.stderr, as: UTF8.self).components(separatedBy: .newlines).last {
        $0.contains("-primary-file") && $0.contains("-explicit-swift-module-map-file")
    })
    let args = try XcodeSourceFileList.parse(line)
    let cas = try #require(try CASImportMap(arguments: args, compiler: compiler, derived: derived))
    let reader = try CASImportMap.Reader(cas)
    let entries = try #require(JSONSerialization.jsonObject(with: reader.blob(cas.id)) as? [[String: Any]])
    let maps = try entries.compactMap { row -> (String, String)? in
        guard let path = row["clangModuleMapPath"] as? String else { return nil }
        let file = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        return (file.path, try ArtifactFiles.digest(file))
    }.reduce(into: [String: String]()) { $0[$1.0] = $1.1 }
    let pcmPaths = Set(entries.compactMap { $0["clangModulePath"] as? String }.map {
        URL(fileURLWithPath: $0).resolvingSymlinksInPath().path
    })
    #expect(!pcmPaths.isEmpty)
    let sdkIndex = try #require(args.firstIndex(of: "-sdk"))
    let list = root.appendingPathComponent("Example.SwiftFileList")
    try Data(source.path.utf8).write(to: list)
    let log = "builtin-SwiftDriver -- \(compiler) -explicit-module-build -module-name Example @\(list.path) -output-file-map \(root.path)/outputs.json -sdk \(args[sdkIndex + 1]) -cache-compile-job -cas-path \(store.path)"
    var capture = CapturedSIL(modules: [:], fingerprints: [:], diagnostics: [])
    capture.casMaps["Example"] = cas
    let clang = XcodeResourceInputs.ClangImporter(derived: derived, systemInputs: maps)
    let (files, imports, evidence) = try HelperBindingBuildEvidence.compilerInputs(log: log, source: root, captured: capture, inspectClangImports: clang.record)
    let expectedKeys = Set(entries.compactMap { $0["clangModuleCacheKey"] as? String })
    #expect(!expectedKeys.isEmpty)
    #expect(clang.sharedProducers == expectedKeys.count)
    try clang.verifyInspectors()
    let other = root.appendingPathComponent("OtherDerived")
    let alternateStore = other.appendingPathComponent("CompilationCache.noindex/builtin")
    try fm.createDirectory(at: alternateStore, withIntermediateDirectories: true)
    let otherArgs = args.map { $0 == store.path ? alternateStore.path : $0 }
    let otherMap = try #require(try CASImportMap(arguments: otherArgs, compiler: compiler, derived: other))
    let alternate = try CASImportMap.Reader(otherMap)
    let firstKey = try #require(expectedKeys.first)
    let proof = try CachedClangInputs(reader: reader, key: firstKey)
    var recordedOutputs: [String: CASImportEvidence.Output] = [:]
    let firstDigest = try #require(evidence?.outputs[firstKey]?.digest)
    let outputs = try reader.authenticate([(firstKey, firstDigest)], recording: &recordedOutputs)
    let batch = CachedClangInputs.Batch(outputs: outputs, producers: [firstKey: proof])
    var checks = CASImportMap.Reader.PCMChecks()
    #expect(throws: ImpactError.self) { try checks.verify([(firstKey, "changed")], with: reader, initial: outputs) }
    try checks.verify([(firstKey, firstDigest)], with: reader, initial: outputs)
    #expect(throws: ImpactError.self) { try checks.verify([(firstKey, firstDigest)], with: alternate, initial: outputs) }
    #expect(batch.producer(firstKey, for: reader)?.tree == proof.tree)
    #expect(batch.producer(firstKey, for: alternate) == nil)
    #expect(batch.producer("unknown", for: reader) == nil)
    let missingProducer = XcodeResourceInputs.ClangImporter(derived: derived, systemInputs: maps)
    let partial = CachedClangInputs.Batch(outputs: outputs, producers: [:])
    let refused = missingProducer.record(compiler, args, entries, cas, partial)
    #expect(refused.isEmpty)
    #expect(!missingProducer.onlySystemInputs)
    #expect(missingProducer.failure?.contains("Missing sealed Clang producer") == true)
    let verified = clang.onlySystemInputs
    #expect(verified, "\(clang.failure ?? "")")
    let liveInputs = try #require(evidence?.clangInputFiles)
    #expect(pcmPaths.isDisjoint(with: liveInputs.keys))
    #expect(liveInputs.keys.contains { $0.hasSuffix(".h") })
    #expect(pcmPaths.isSubset(of: Set(files.keys)))
    let products = ["Tests.xctestrun": "digest"]
    let binding = HelperBindingBuildEvidence(casEvidence: evidence, sourceInputs: "source", inputFiles: files, importedModules: imports,
        buildLogDigest: "log", buildSettingsDigest: "settings", productsDigest: try XcodeGraphCache.key(products))
    try binding.verifyCAS()
    var artifact = XcodeBuildArtifact(revision: "head", context: [:], toolchain: "swift", buildLogDigest: "log",
        buildSettingsDigest: "settings", productsDirectory: derived.appendingPathComponent("Build/Products").path,
        xctestrun: "Tests.xctestrun", products: products)
    artifact.helperBindingBuild = binding
    artifact.helperBindingInputs = binding.fingerprint
    var graph = XcodeTestGraph(targets: [], tests: [])
    graph.buildArtifact = artifact
    let archive = root.appendingPathComponent("graph.json")
    try GraphArchive.encode(graph).write(to: archive)
    _ = try XcodeAnalysis.executionGraph(at: archive)
    try fm.removeItem(at: intermediate)
    #expect(!fm.fileExists(atPath: intermediate.path))
    #expect(pcmPaths.allSatisfy { !fm.fileExists(atPath: $0) })
    try artifact.verifyCAS()
    _ = try XcodeAnalysis.executionGraph(at: archive)
    // Both archive formats remain usable as completed retained graphs too.
    for payload in [try GraphArchive.encode(graph), try JSONEncoder().encode(graph)] {
        try payload.write(to: archive)
        try JSONSerialization.data(withJSONObject: ["schemaVersion": 1, "graphDigest": XcodeGraphCache.digest(payload), "inputIdentity": [:]])
            .write(to: root.appendingPathComponent("complete.json"))
        let loaded = try XcodeAnalysis.executionGraph(at: archive)
        try #require(loaded.buildArtifact).verifyCAS()
    }
    var altered = binding
    let key = try #require(evidence?.outputs.keys.first)
    altered.casEvidence?.outputs[key] = .init(result: cas.id, digest: "wrong")
    #expect(throws: ImpactError.self) { try altered.verifyCAS() }
    try fm.removeItem(at: store)
    #expect(throws: ImpactError.self) { try artifact.verifyCAS() }
    try fm.createDirectory(at: store, withIntermediateDirectories: true)
    var emptyChecks = CASImportMap.Reader.PCMChecks()
    #expect(throws: ImpactError.self) { try emptyChecks.verify([(firstKey, firstDigest)], with: reader, initial: outputs) }
}

@Test func capturedCASImportMap() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
    let bundle = try RetainedXcodeBuild.create(at: root.appendingPathComponent("bundle"), cache: root.appendingPathComponent("cache"))
    let derived = bundle.appendingPathComponent("DerivedData")
    let store = derived.appendingPathComponent("CompilationCache.noindex/builtin")
    try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let compiler = try CommandRunner.run("xcrun", ["--find", "swiftc"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let source = root.appendingPathComponent("Example.swift")
    try Data("import CoreGraphics\nstruct Example {}".utf8).write(to: source)
    let job = try CommandRunner.run(compiler, ["-v", "-c", "-explicit-module-build", "-cache-compile-job", "-cas-path", store.path,
        "-module-cache-path", root.appendingPathComponent("Modules").path, source.path], at: root)
    let line = try #require(String(decoding: job.stdout + job.stderr, as: UTF8.self).components(separatedBy: .newlines).last {
        $0.contains("-primary-file") && $0.contains("-explicit-swift-module-map-file")
    })
    let args = try XcodeSourceFileList.parse(line)
    let map = try #require(try CASImportMap(arguments: args, compiler: compiler, derived: derived))
    #expect(throws: ImpactError.self) { try CASImportMap(arguments: args + ["-cas-path", "/other"], compiler: compiler, derived: derived) }
    #expect(throws: ImpactError.self) { try CASImportMap(arguments: args + ["-explicit-swift-module-map-file", map.id], compiler: compiler, derived: derived) }
    let reader = try CASImportMap.Reader(map)
    let entries = try #require(JSONSerialization.jsonObject(with: reader.blob(map.id)) as? [[String: Any]])
    // Cached PCMs can omit both the module-map line and imported header inputs.
    // Bind the full include tree to the authenticated producer and build map seal.
    var maps = try entries.compactMap { row -> (String, String)? in
        guard let path = row["clangModuleMapPath"] as? String else { return nil }
        let canonical = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        return (canonical.path, try ArtifactFiles.digest(canonical))
    }.reduce(into: [String: String]()) { $0[$1.0] = $1.1 }
    let sdkIndex = try #require(args.firstIndex(of: "-sdk"))
    let sdk = URL(fileURLWithPath: args[sdkIndex + 1]).resolvingSymlinksInPath()
    for case let file as URL in FileManager.default.enumerator(at: sdk, includingPropertiesForKeys: nil)! where file.pathExtension == "apinotes" {
        maps[file.resolvingSymlinksInPath().path] = try ArtifactFiles.digest(file)
    }
    let importer = XcodeResourceInputs.ClangImporter(derived: derived, systemInputs: maps)
    let sealed = importer.record(compiler, args, entries, map)
    let verifiedClang = importer.onlySystemInputs
    #expect(verifiedClang, "\(importer.failure ?? "")")
    #expect(sealed.count > entries.count)
    let parallel = XcodeResourceInputs.ClangImporter(derived: derived, systemInputs: maps, workers: 3)
    #expect(parallel.record(compiler, args, entries, map) == sealed)
    #expect(parallel.onlySystemInputs && parallel.failure == nil)
    // A build-wide capture can include an iOS target alongside the macOS job.
    // Each invocation seals its own platform and still checks selected bytes.
    let otherSDK = try CommandRunner.run("xcrun", ["--sdk", "iphonesimulator", "--show-sdk-path"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let otherMap = URL(fileURLWithPath: otherSDK).appendingPathComponent("usr/include/module.modulemap").resolvingSymlinksInPath()
    let otherDigest = try ArtifactFiles.digest(otherMap)
    var mixedMaps = maps
    mixedMaps[otherMap.path] = otherDigest
    let swiftEntry = try #require(entries.first { $0["moduleName"] as? String == "Swift" })
    let multiSDK = XcodeResourceInputs.ClangImporter(derived: derived, systemInputs: mixedMaps)
    let macSeals = multiSDK.record(compiler, args, [swiftEntry], map)
    let verifiedMac = multiSDK.onlySystemInputs
    #expect(verifiedMac, "\(multiSDK.failure ?? "")")
    #expect(Set(maps.keys).isSubset(of: Set(macSeals.keys)))
    #expect(macSeals[otherMap.path] == nil)
    let otherArguments = ["-module-name", "OtherPlatform", "-sdk", otherSDK]
    let otherSeals = multiSDK.record(compiler, otherArguments, [swiftEntry], map)
    let verifiedOther = multiSDK.onlySystemInputs
    #expect(verifiedOther, "\(multiSDK.failure ?? "")")
    #expect(otherSeals[otherMap.path] == otherDigest)
    #expect(!otherSeals.keys.contains { $0.hasPrefix(sdk.path + "/") })
    mixedMaps[otherMap.path] = "changed"
    let staleOther = XcodeResourceInputs.ClangImporter(derived: derived, systemInputs: mixedMaps)
    staleOther.record(compiler, args, [swiftEntry], map)
    let unaffectedMac = staleOther.onlySystemInputs
    #expect(unaffectedMac, "\(staleOther.failure ?? "")")
    staleOther.record(compiler, otherArguments, [swiftEntry], map)
    #expect(staleOther.failure?.contains("sealed PCM module map") == true)
    let missingMaps = XcodeResourceInputs.ClangImporter(derived: derived)
    missingMaps.record(compiler, args, entries, map)
    #expect(missingMaps.failure?.contains("module map bytes") == true)
    let missingCAS = XcodeResourceInputs.ClangImporter(derived: derived, systemInputs: maps)
    missingCAS.record(compiler, args, entries)
    #expect(missingCAS.failure?.contains("CAS evidence") == true)
    var substituted = entries
    let clangIndex = try #require(substituted.firstIndex { $0["clangModulePath"] != nil })
    substituted[clangIndex]["clangModuleMapPath"] = "/substituted/module.modulemap"
    let changedMap = XcodeResourceInputs.ClangImporter(derived: derived, systemInputs: maps)
    changedMap.record(compiler, args, substituted, map)
    #expect(!changedMap.onlySystemInputs)
    #expect(changedMap.failure?.contains("Unsupported Clang") == true)
    let pcmKey = try #require(entries[clangIndex]["clangModuleCacheKey"] as? String)
    let producer = try CachedClangInputs(reader: reader, key: pcmKey)
    #expect(throws: ImpactError.self) {
        try producer.validateIdentity(name: entries[clangIndex]["moduleName"] as? String ?? "", map: "/substituted/module.modulemap", imports: .init(entries))
    }
    let list = root.appendingPathComponent("Example.SwiftFileList")
    try Data(source.path.utf8).write(to: list)
    let log = "builtin-SwiftDriver -- \(compiler) -explicit-module-build -module-name Example @\(list.path) -output-file-map \(root.path)/outputs.json"
    var capture = CapturedSIL(modules: [:], fingerprints: [:], diagnostics: [])
    capture.casMaps["Example"] = map
    let cachedLog = log + " -cache-compile-job -cas-path " + store.path
    #expect(throws: ImpactError.self) { try HelperBindingBuildEvidence.compilerInputs(log: log, source: root, captured: capture) }
    let (files, imports, evidence) = try HelperBindingBuildEvidence.compilerInputs(log: cachedLog, source: root, captured: capture,
        inspectClangImports: { _, _, _, _, _ in sealed })
    #expect(imports["Example"]?.contains("Swift") == true)
    let products = ["Example.xctestrun": "digest"]
    let binding = HelperBindingBuildEvidence(casEvidence: evidence, sourceInputs: "source", inputFiles: files,
        importedModules: imports, buildLogDigest: "log", buildSettingsDigest: "settings", productsDigest: try XcodeGraphCache.key(products))
    let trees = try #require(evidence?.clangIncludeTrees)
    #expect(!trees.isEmpty)
    #expect(evidence?.clangInputFiles?.isEmpty == false)
    var staleTree = binding
    let treeKey = try #require(trees.keys.first)
    staleTree.casEvidence?.clangIncludeTrees?[treeKey] = map.id
    #expect(throws: ImpactError.self) { try staleTree.verifyCAS() }
    // Cached PCMs retain CAS include-tree references when the interface
    // printer reads a disk copy of the explicit import map.
    let recordedJob = CapturedSIL.Job(status: "complete", compiler: compiler, arguments: args, directory: root.path,
        sources: [:], sourceFiles: [], primaryFiles: [], silFiles: [], silSHA256: [:])
    let interfaceCommand = try #require(recordedJob.moduleInterfaceCommand())
    capture.moduleInterfaceCommands["Example"] = interfaceCommand
    capture.compiledSourcePaths = [source.path]
    capture.fingerprints[source.path] = try ArtifactFiles.digest(source)
    let declarations = try CompilerMacroDeclarations.capture(modules: ["Example"], sil: capture, build: binding)
    #expect(declarations.namesByModule["Example"]?.contains("fileID") == true)
    let parallelDeclarations = try CompilerMacroDeclarations.capture(modules: ["Example"], sil: capture, build: binding, workers: 3)
    #expect(parallelDeclarations.namesByModule == declarations.namesByModule)
    #expect(parallelDeclarations.buildInputs == declarations.buildInputs)
    var artifact = XcodeBuildArtifact(revision: "head", context: [:], toolchain: "swift",
        buildLogDigest: "log", buildSettingsDigest: "settings", productsDirectory: root.path,
        xctestrun: "Example.xctestrun", products: products)
    artifact.requiredCASMaps = capture.requiredCASMaps
    #expect(throws: ImpactError.self) { try artifact.verifyCAS() }
    artifact.helperBindingBuild = binding
    artifact.helperBindingInputs = binding.fingerprint
    let restored = try JSONDecoder().decode(XcodeBuildArtifact.self, from: JSONEncoder().encode(artifact))
    #expect(try restored.verifyCAS() == imports)
    let first = try #require(evidence?.outputs.first)
    var recorded: [String: CASImportEvidence.Output] = [:]
    // One matching duplicate can share the proof. A conflict within this
    // batch or with an earlier import must abort the seal.
    #expect(throws: ImpactError.self) {
        try reader.authenticate([(first.key, first.value.digest), (first.key, "other")], recording: &recorded)
    }
    #expect(recorded.isEmpty)
    try reader.authenticate([(first.key, first.value.digest), (first.key, first.value.digest)], recording: &recorded)
    #expect(recorded == [first.key: first.value])
    var repeatedPCM = CASImportMap.Reader.PCMChecks()
    let repeatedInput = [(pcmKey, try #require(evidence?.outputs[pcmKey]).digest)]
    try repeatedPCM.verify(repeatedInput, with: reader)
    try repeatedPCM.verify(repeatedInput, with: reader)
    #expect(throws: ImpactError.self) { try repeatedPCM.verify([(pcmKey, "changed")], with: reader) }
    #expect(throws: ImpactError.self) { try reader.authenticate([(first.key, "other")], recording: &recorded) }
    artifact.requiredCASMaps?["MissingModule"] = map
    #expect(throws: ImpactError.self) { try artifact.verifyCAS() }
    var altered = binding
    let key = try #require(evidence?.outputs.keys.first)
    altered.casEvidence?.outputs[key] = .init(result: map.id, digest: "wrong")
    #expect(throws: ImpactError.self) { try altered.verifyCAS() }
    #expect(throws: ImpactError.self) { try reader.blob("llvmcas://" + String(repeating: "0", count: 64)) }
    #expect(throws: ImpactError.self) { try reader.blob("llvmcas://invalid") }
    // A plugin without a contract disables helper proofs. The retained
    // build still requires authentic maps and module outputs.
    let directory = derived.appendingPathComponent("Build/Products")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let plist: [String: Any] = ["__xctestrun_metadata__": ["FormatVersion": 2], "TestPlan": ["Name": "All"],
        "TestConfigurations": [["TestTargets": [["TestBundlePath": "__TESTROOT__/Test.xctest"]]]]]
    try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: directory.appendingPathComponent("All.xctestrun"))
    try Data("binary".utf8).write(to: directory.appendingPathComponent("Test.xctest"))
    let logFile = bundle.appendingPathComponent("build.log")
    let settings = try JSONSerialization.data(withJSONObject: [["buildSettings": [
        "PRODUCT_TYPE": "com.apple.product-type.bundle.unit-test", "TARGET_NAME": "Tests",
        "PRODUCT_MODULE_NAME": "Example", "TEST_HOST": ""]]])
    try Data((cachedLog + " -load-plugin-executable /tmp/Macros#Macros").utf8).write(to: logFile)
    capture.buildSeal = (directory, try ArtifactFiles.manifest(at: directory), try ArtifactFiles.digest(logFile), XcodeGraphCache.digest(settings))
    _ = try CommandRunner.run("git", ["init", "-q"], at: root)
    var options = XcodeConfiguration(container: .project, path: root.appendingPathComponent("App.xcodeproj"),
        scheme: "Example", destination: "platform=macOS", testPlan: "All")
    options.strictMappings = true
    let analysis = XcodeAnalysis(options: options)
    var graph = XcodeTestGraph(targets: [], tests: ["Tests/Suite/test()"])
    graph.dependencies = DependencyGraph()
    func publish() throws -> URL {
        try RetainedXcodeBuild.publish(graph: &graph, revision: "head", context: analysis.artifactContext(root: root),
            toolchain: ArtifactFiles.toolchain(at: root), workspace: bundle, settings: settings, inputIdentity: [:], capture: capture)
    }
    let disk = root.appendingPathComponent("Example-dependencies-1.json")
    try JSONSerialization.data(withJSONObject: entries.map { $0.filter { !$0.key.hasSuffix("CacheKey") } }).write(to: disk)
    #expect(try HelperBindingBuildEvidence.compilerInputs(log: log, source: root).1 == imports)
    #expect(throws: ImpactError.self) { try HelperBindingBuildEvidence.compilerInputs(log: cachedLog, source: root, captured: capture) }
    #expect(throws: ImpactError.self) { try publish() }
    #expect(FileManager.default.fileExists(atPath: bundle.appendingPathComponent("state").path))
    try FileManager.default.removeItem(at: disk)
    let file = try publish()
    let loaded = try RetainedXcodeBuild.load(from: file)
    #expect(loaded.runtimeInventory?.requiredModules(for: "Tests") == ["Example"])
    #expect(loaded.runtimeInventory?.unavailableModules?.isEmpty == true)
    let retained = try #require(loaded.buildArtifact)
    #expect(retained.helperBindingBuildFailure?.contains("macro plugin boundary") == true)
    #expect(retained.helperBindingBuild == nil)
    #expect(retained.helperBindingInputs == nil)
    try retained.verifyCAS()
    let report = ImpactReport(baseRevision: "base", totalTests: 1, selectedTests: loaded.tests, explanations: [],
        fullRunReasons: [], changedFiles: [], unreferencedChanges: [], limitations: [], headRevision: "head",
        buildArtifactID: retained.id)
    let testRun = try analysis.verifyBuild(report, graphAt: file)
    #expect(testRun.path == directory.appendingPathComponent("All.xctestrun").path)
    var foreign = report
    foreign.buildArtifactID = "other"
    #expect(throws: ImpactError.self) { try analysis.verifyBuild(foreign, graphAt: file) }
    let binary = directory.appendingPathComponent("Test.xctest")
    try Data("modified".utf8).write(to: binary)
    #expect(throws: ImpactError.self) { try analysis.verifyBuild(report, graphAt: file) }
    try Data("binary".utf8).write(to: binary)
    // Recovering an old graph never adopts changed settings as host evidence.
    let settingsFile = bundle.appendingPathComponent("build-settings.json")
    try Data("[]".utf8).write(to: settingsFile)
    let stale = try RetainedXcodeBuild.load(from: file)
    #expect(stale.runtimeInventory?.requiredModules(for: "Tests") == nil)
    #expect(stale.runtimeInventory?.diagnostics.contains(where: { $0.contains("log/settings differ") }) == true)
    #expect(throws: ImpactError.self) { try analysis.verifyBuild(report, graphAt: file) }
    try settings.write(to: settingsFile)
    var mismatched = retained
    mismatched.buildLogDigest = "changed"
    #expect(throws: ImpactError.self) { try mismatched.verifyCAS() }
    mismatched = retained
    mismatched.requiredCASMaps = nil
    #expect(throws: ImpactError.self) { try mismatched.verifyCAS() }
    try FileManager.default.removeItem(at: store)
    #expect(throws: ImpactError.self) { try repeatedPCM.verify(repeatedInput, with: reader) }
    var missing = loaded
    missing.restoreCASRuntimeInventory()
    #expect(missing.runtimeInventory?.requiredModules(for: "Tests") == nil)
    #expect(missing.runtimeInventory?.diagnostics.isEmpty == false)
    #expect(throws: ImpactError.self) { try restored.verifyCAS() }
    #expect(throws: ImpactError.self) { try retained.verifyCAS() }
    #expect(throws: ImpactError.self) { try analysis.verifyBuild(report, graphAt: file) }
}

@Test(arguments: [true, false])
func mixedCASRuntimeInventoryPreservesOnlyAuthenticatedImports(fullBinding: Bool) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("mixed-cas-" + UUID().uuidString).resolvingSymlinksInPath()
    defer { try? FileManager.default.removeItem(at: root) }
    let bundle = root.appendingPathComponent("bundle")
    let derived = bundle.appendingPathComponent("DerivedData")
    let store = derived.appendingPathComponent("CompilationCache.noindex/builtin")
    try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
    let compiler = try CommandRunner.run("xcrun", ["--find", "swiftc"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let source = root.appendingPathComponent("Example.swift")
    try Data("struct Example {}".utf8).write(to: source)
    let job = try CommandRunner.run(compiler, ["-v", "-c", "-explicit-module-build", "-cache-compile-job", "-cas-path", store.path,
        "-module-cache-path", root.appendingPathComponent("Modules").path, source.path], at: root)
    let line = try #require(String(decoding: job.stdout + job.stderr, as: UTF8.self).components(separatedBy: .newlines).last {
        $0.contains("-primary-file") && $0.contains("-explicit-swift-module-map-file")
    })
    let map = try #require(try CASImportMap(arguments: XcodeSourceFileList.parse(line), compiler: compiler, derived: derived))
    let reader = try CASImportMap.Reader(map)
    let rows = try #require(JSONSerialization.jsonObject(with: reader.blob(map.id)) as? [[String: Any]])
    var capture = CapturedSIL(modules: [:], fingerprints: [:], diagnostics: [])
    capture.casMaps["Example"] = map
    var lines: [String] = []
    for module in ["Example", "Other"] {
        let directory = root.appendingPathComponent(module)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let list = directory.appendingPathComponent(module + ".SwiftFileList")
        try Data(source.path.utf8).write(to: list)
        if module == "Other" {
            try JSONSerialization.data(withJSONObject: rows.map { $0.filter { !$0.key.hasSuffix("CacheKey") } })
                .write(to: directory.appendingPathComponent("Other-dependencies-1.json"))
        }
        lines.append("builtin-SwiftDriver -- \(compiler) -explicit-module-build -module-name \(module) @\(list.path) -output-file-map \(directory.path)/outputs.json" +
            (module == "Example" ? " -cache-compile-job -cas-path " + store.path : ""))
    }
    let log = lines.joined(separator: "\n")
    let settings = [XcodeBuildSettings(buildSettings: ["PRODUCT_TYPE": "com.apple.product-type.bundle.unit-test",
        "TARGET_NAME": "OtherTests", "PRODUCT_MODULE_NAME": "Other", "TEST_HOST": ""])]
    let settingsData = try JSONSerialization.data(withJSONObject: settings.map { ["buildSettings": $0.buildSettings] })
    try Data(log.utf8).write(to: bundle.appendingPathComponent("build.log"))
    try settingsData.write(to: bundle.appendingPathComponent("build-settings.json"))
    var artifact = XcodeBuildArtifact(revision: "head", context: [:], toolchain: "swift",
        buildLogDigest: XcodeGraphCache.digest(Data(log.utf8)), buildSettingsDigest: XcodeGraphCache.digest(settingsData),
        productsDirectory: derived.appendingPathComponent("Build/Products").path, xctestrun: "Tests.xctestrun", products: [:])
    artifact.requiredCASMaps = capture.requiredCASMaps
    let sourceInputs = try ArtifactFiles.sourceInputs(log: log, directory: root)
    if fullBinding {
        let binding = try HelperBindingBuildEvidence.capture(log: log, source: root, sourceInputs: sourceInputs, artifact: artifact, captured: capture)
        #expect(Set(binding.importedModules.keys) == ["Example", "Other"])
        artifact.helperBindingBuild = binding
        artifact.helperBindingInputs = binding.fingerprint
        // Loading uses the sealed names, rather than rereading a disk map.
        try FileManager.default.removeItem(at: root.appendingPathComponent("Other/Other-dependencies-1.json"))
    } else {
        artifact.casSeal = try .init(log: log, source: root, sourceInputs: sourceInputs, artifact: artifact, captured: capture)
    }
    try artifact.verifyCAS()
    var graph = XcodeTestGraph(targets: [], tests: [])
    graph.buildArtifact = artifact
    for payload in [try GraphArchive.encode(graph), try JSONEncoder().encode(graph)] {
        let file = bundle.appendingPathComponent("head-graph.json")
        try payload.write(to: file)
        try JSONSerialization.data(withJSONObject: ["schemaVersion": 1, "graphDigest": XcodeGraphCache.digest(payload), "inputIdentity": [:]])
            .write(to: bundle.appendingPathComponent("complete.json"))
        let inventory = try #require(try RetainedXcodeBuild.load(from: file).runtimeInventory)
        #expect(inventory.imports["Example"] == [])
        #expect(inventory.requiredModules(for: "OtherTests") == (fullBinding ? ["Other"] : nil))
        #expect((inventory.unavailableModules?["Other"] == nil) == fullBinding)
    }
}
#endif

@Test func savedGraphRechecksCachedClangInputBytes() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let header = root.appendingPathComponent("Header.h")
    let bytes = Data("typedef int Value;".utf8)
    try bytes.write(to: header)
    let binding = HelperBindingBuildEvidence(casEvidence: .init(clangInputFiles: [header.path: try ArtifactFiles.digest(header)]),
        sourceInputs: "source", inputFiles: [:], importedModules: [:], buildLogDigest: "log", buildSettingsDigest: "settings", productsDigest: "products")
    var artifact = XcodeBuildArtifact(revision: "head", context: [:], toolchain: "swift", buildLogDigest: "log",
        buildSettingsDigest: "settings", productsDirectory: root.path, xctestrun: "Tests.xctestrun", products: [:])
    artifact.helperBindingBuild = binding
    var graph = XcodeTestGraph(targets: [], tests: [])
    graph.buildArtifact = artifact
    let archive = root.appendingPathComponent("graph.json")
    try GraphArchive.encode(graph).write(to: archive)
    _ = try XcodeAnalysis.executionGraph(at: archive)
    try Data("typedef long Value;".utf8).write(to: header)
    #expect(throws: ImpactError.self) { try XcodeAnalysis.executionGraph(at: archive) }
    try fm.removeItem(at: header)
    #expect(throws: ImpactError.self) { try XcodeAnalysis.executionGraph(at: archive) }
    let replacement = root.appendingPathComponent("Replacement.h")
    try bytes.write(to: replacement)
    try fm.createSymbolicLink(at: header, withDestinationURL: replacement)
    #expect(throws: ImpactError.self) { try XcodeAnalysis.executionGraph(at: archive) }
}

#if os(macOS)
@Test func retainedCASReaderPreservesLargeBinaryOutputAndRejectsMissingIDs() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
    let store = root.appendingPathComponent("CompilationCache.noindex/builtin")
    try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let binary = root.appendingPathComponent("large blob")
    var data = Data(repeating: 0xff, count: 2_097_152)
    data.append(contentsOf: [0, 1, 255])
    try data.write(to: binary)
    let compiler = try CommandRunner.run("xcrun", ["--find", "swiftc"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let id = try CommandRunner.run("xcrun", ["llvm-cas", "--cas=" + store.path, "--make-blob", "--data=" + binary.path],
        at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let map = try #require(try CASImportMap(arguments: ["-cache-compile-job", "-cas-path", store.path,
        "-explicit-swift-module-map-file", id], compiler: compiler, derived: root))
    let reader = try CASImportMap.Reader(map)
    let restored = try reader.blob(id)
    #expect(restored.count == data.count)
    #expect(restored.elementsEqual(data))
    #expect(throws: ImpactError.self) {
        try reader.blob("llvmcas://" + String(repeating: "a", count: 64))
    }
}
#endif
