// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

@Test func capturedSDKMacroLoaderDoesNotObscureTestingOrigins() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("sdk-macro-loader-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let compiler = try CommandRunner.run("xcrun", ["--find", "swiftc"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let sdk = try CommandRunner.run("xcrun", ["--sdk", "iphonesimulator", "--show-sdk-path"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let platform = try CommandRunner.run("xcrun", ["--sdk", "iphonesimulator", "--show-sdk-platform-path"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let developer = URL(fileURLWithPath: compiler).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let host = developer.appendingPathComponent("Platforms/iPhoneOS.platform/Developer/usr")
    let library = host.appendingPathComponent("lib/swift/host/plugins/libSwiftMacros.dylib")
    let server = host.appendingPathComponent("bin/swift-plugin-server")
    let binding = library.path + "#" + server.path + "#SwiftMacros"
    let source = root.appendingPathComponent("Cases.swift"), map = root.appendingPathComponent("outputs.json")
    let dependencies = root.appendingPathComponent("Cases.d")
    let text = """
    import Testing
    import _Concurrency
    enum Context { @TaskLocal static var number: Int = 0 }
    @Suite struct Cases { @Test func one() { #expect(Context.number == 0) } }
    """
    try Data(text.utf8).write(to: source)
    try JSONEncoder().encode([source.path: ["object": root.appendingPathComponent("Cases.o").path,
        "dependencies": dependencies.path]]).write(to: map)
    let args = ["-c", "-emit-dependencies", "-Onone", "-g", "-swift-version", "6", "-module-name", "UI",
        "-target", "arm64-apple-ios17.0-simulator", "-sdk", sdk,
        "-F", platform + "/Developer/Library/Frameworks", "-I", platform + "/Developer/usr/lib",
        "-plugin-path", URL(fileURLWithPath: compiler).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lib/swift/host/plugins/testing").path,
        "-load-resolved-plugin", binding, "-output-file-map", map.path, source.path]
    _ = try CommandRunner.run(compiler, args, at: root)
    let dependencyText = try String(contentsOf: dependencies, encoding: .utf8)
    #expect(dependencyText.contains(library.path))
    let files = try Dictionary(uniqueKeysWithValues: [library, server].map { ($0.path, try ArtifactFiles.digest($0)) })
    let authenticated = SDKMacroLibraries.authenticated(arguments: args, compiler: compiler, files: files)
    #expect(authenticated == [library.path])
    var captured = CapturedSIL(modules: [:], fingerprints: [:], diagnostics: [])
    captured.sdkMacroLibraries = ["UI": authenticated]
    captured.pluginBinaries = files
    let parsed = SwiftSourceSnapshot.parse(text, path: "Cases.swift", module: "UI")
    let inventory = CompilerMacroDeclarations(buildInputs: "fixture", namesByModule: ["UI": ["TaskLocal", "Test", "Suite"]],
        testingOnly: ["UI": ["Test", "Suite"]])
    for evidence in [captured, nil] as [CapturedSIL?] {
        var sources = ["UI:Cases.swift": parsed]
        CompilerMacroInputs.annotate(&sources, invocations: ["UI": [compiler] + args], root: root, captured: evidence)
        let snapshot = try #require(sources["UI:Cases.swift"])
        #expect(snapshot.usesUnmodeledMacroPlugin == (evidence == nil))
        #expect(inventory.unmodeledNames(module: "UI", source: snapshot) == (evidence == nil ? ["TaskLocal", "Test", "Suite"] : ["TaskLocal"]))
    }
    for hash in [nil, "changed"] as [String?] {
        var invalid = captured
        invalid.pluginBinaries[library.path] = hash
        var sources = ["UI:Cases.swift": parsed]
        CompilerMacroInputs.annotate(&sources, invocations: ["UI": [compiler] + args], root: root, captured: invalid)
        #expect(sources["UI:Cases.swift"]?.usesUnmodeledMacroPlugin == true)
    }
    for failure in ["missing-library", "missing-server", "changed-library", "changed-server", "wrong-module", "wrong-server", "wrong-library", "duplicate", "missing", "wrong-sdk", "executable-shadow"] {
        var badFiles = files, badArgs = args
        switch failure {
        case "missing-library": badFiles.removeValue(forKey: library.path)
        case "missing-server": badFiles.removeValue(forKey: server.path)
        case "changed-library": badFiles[library.path] = "changed"
        case "changed-server": badFiles[server.path] = "changed"
        case "wrong-module": badArgs[badArgs.firstIndex(of: binding) ?? 0] = binding + "Other"
        case "wrong-server": badArgs[badArgs.firstIndex(of: binding) ?? 0] = library.path + "#/project/swift-plugin-server#SwiftMacros"
        case "wrong-library": badArgs[badArgs.firstIndex(of: binding) ?? 0] = "/project/libSwiftMacros.dylib#" + server.path + "#SwiftMacros"
        case "duplicate": badArgs += ["-load-resolved-plugin", binding]
        case "missing": badArgs = args.filter { $0 != "-load-resolved-plugin" && $0 != binding }
        case "wrong-sdk": badArgs = args.map { $0 == sdk ? "/other/Platforms/iPhoneSimulator.platform/Developer/SDKs/iPhoneSimulator.sdk" : $0 }
        default: badArgs += ["-load-plugin-executable", "/project/plugin#SwiftMacros"]
        }
        #expect(SDKMacroLibraries.authenticated(arguments: badArgs, compiler: compiler, files: badFiles).isEmpty, "\(failure)")
    }
}
