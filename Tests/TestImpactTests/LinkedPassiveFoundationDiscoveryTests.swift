// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

/// Inspect real linked metadata and run the native Testing entry point in a
/// separate process. Discovery must not construct a passive SDK subclass; an
/// actual consumer must still execute its effectful initializer.
@Test(arguments: ["UserDefaults", "FileManager", "NSExtensionContext"], [false, true])
func linkedFoundationInstancesArePassiveOnlyWithoutMetaclassHooks(family: String, classHook: Bool) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("linked-preferences-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    func query(_ args: [String]) throws -> String {
        try CommandRunner.run("xcrun", args, at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    let compiler = try query(["--find", "swiftc"]), sdk = try query(["--sdk", "macosx", "--show-sdk-path"])
    let platform = try query(["--sdk", "macosx", "--show-sdk-platform-path"])
    let plugins = URL(fileURLWithPath: compiler).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("lib/swift/host/plugins/testing/libTestingMacros.dylib").path
    let source = root.appendingPathComponent("Fixture.swift"), sil = root.appendingPathComponent("Fixture.sil")
    let object = root.appendingPathComponent("Fixture.o"), image = root.appendingPathComponent("Fixture")
    let marker = root.appendingPathComponent("constructed")
    // UUID paths contain no quote/backslash characters. JSON encodes the
    // absolute path as a literal rather than shell-interpolating it.
    let encoder = JSONEncoder(); encoder.outputFormatting = [.withoutEscapingSlashes]
    let literal = String(decoding: try encoder.encode(marker.path), as: UTF8.self)
    let text = """
    import Foundation
    import Testing
    final class PreferencesFixture: \(family), @unchecked Sendable {
        init?(ownedSuite: String) {
            \(family == "UserDefaults" ? "super.init(suiteName: ownedSuite)" : "super.init()")
            _ = FileManager.default.createFile(atPath: \(literal), contents: nil)
        }
        \(family == "UserDefaults" ? "override " : "")func data(forKey name: String) -> Data? { Data(name.utf8) }
        \(classHook ? "@objc class func discoveryHook() {}" : "")
    }
    @Test func independent() {
        #expect(!FileManager.default.fileExists(atPath: \(literal)))
    }
    @Test func construct() throws {
        let preferences = try #require(PreferencesFixture(ownedSuite: "PreferencesFixture.\(UUID().uuidString)"))
        #expect(preferences.data(forKey: "owned") == Data("owned".utf8))
        #expect(FileManager.default.fileExists(atPath: \(literal)))
    }
    @main struct Main {
        static func main() async { exit(await Testing.__swiftPMEntryPoint()) }
    }
    """
    try Data(text.utf8).write(to: source)
    let frameworks = platform + "/Developer/Library/Frameworks", libraries = platform + "/Developer/usr/lib"
    let flags = ["-sdk", sdk, "-module-name", "Fixture", "-parse-as-library", "-g", "-Onone",
                 "-F", frameworks, "-I", libraries]
    _ = try CommandRunner.run(compiler, ["-frontend", "-c"] + flags + ["-load-plugin-library", plugins,
        "-primary-file", source.path, "-sil-output-path", sil.path, "-o", object.path], at: root)
    _ = try CommandRunner.run(compiler, [object.path, "-L", libraries, "-F", frameworks,
        "-Xlinker", "-rpath", "-Xlinker", libraries, "-Xlinker", "-rpath", "-Xlinker", frameworks,
        "-o", image.path], at: root)
    // The supported hostless image is an MH_BUNDLE. Execute a separately
    // linked entry point from the same native object to observe discovery.
    let bundleDirectory = root.appendingPathComponent("Fixture.xctest")
    try FileManager.default.createDirectory(at: bundleDirectory, withIntermediateDirectories: false)
    let bundle = bundleDirectory.appendingPathComponent("Fixture")
    _ = try CommandRunner.run(compiler, [object.path, "-emit-library", "-Xlinker", "-bundle",
        "-L", libraries, "-F", frameworks, "-o", bundle.path], at: root)
    let layout = try query(["otool", "-l", bundle.path])
    var failures: [String] = []
    let inventory = LinkedTestingRecords.inspectImage(bundle, layout: layout, plainCases: [], diagnostic: { failures.append($0) })
    if classHook {
        #expect(inventory == nil)
        #expect(failures.joined().contains("discoveryHook"))
    } else {
        #expect(inventory?.records.count == 2, "\(failures)")
        #expect(failures.isEmpty)
        // The passive metadata contract is not available to an extension host.
        // Validate raw bundle metadata as well as the linked image itself.
        let run = root.appendingPathComponent("Fixture.xctestrun")
        try PropertyListSerialization.data(fromPropertyList: ["TestConfigurations": [["TestTargets": [[
            "BlueprintName": "Fixture", "TestBundlePath": "__TESTROOT__/Fixture.xctest"
        ]]]]], format: .binary, options: 0).write(to: run)
        var info: [String: Any] = ["CFBundleExecutable": "Fixture", "CFBundlePackageType": "BNDL"]
        func writeInfo() throws {
            try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
                .write(to: bundleDirectory.appendingPathComponent("Info.plist"))
        }
        try writeInfo()
        #expect(LinkedTestingRecords.capture(testRun: run, products: root)?["Fixture"]?.records.count == 2)
        info["NSExtension"] = ["NSExtensionPrincipalClass": "Fixture.PreferencesFixture"]
        try writeInfo()
        #expect(LinkedTestingRecords.capture(testRun: run, products: root) == [:])
    }
    let parsed = try SILParser.parse(file: sil, module: "Fixture", sourceRoot: root)
    let initializer = try #require(parsed.functions.values.first { $0.name == "PreferencesFixture.init(ownedSuite:)" })
    var graph = DependencyGraph(); graph.functions = parsed.functions
    #expect(!SwiftTestingRuntimeProof.bounded([initializer.id], in: graph))
    let independent = try CommandRunner.run(image.path, ["--filter", "independent"], at: root, allowFailure: true)
    #expect(independent.status == 0)
    #expect(String(decoding: independent.stdout + independent.stderr, as: UTF8.self).contains("Test independent() passed"))
    #expect(!FileManager.default.fileExists(atPath: marker.path))
    let construct = try CommandRunner.run(image.path, ["--filter", "construct"], at: root, allowFailure: true)
    #expect(construct.status == 0)
    #expect(String(decoding: construct.stdout + construct.stderr, as: UTF8.self).contains("Test construct() passed"))
    #expect(FileManager.default.fileExists(atPath: marker.path))
}
