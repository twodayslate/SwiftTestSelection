// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

/// The consumer's private checkpoint counter subclasses AVPlayer. Registering
/// that class must not instantiate it, and accepting its metadata must not erase
/// the stored counter, effectful initializer or native construction consumer.
@Test(arguments: ["passive", "classHook", "projectSuperclass"])
func linkedPlayerMetadataPreservesConstructionAndRejectsClassHooks(variant: String) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("linked-player-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    func query(_ args: [String]) throws -> String {
        try CommandRunner.run("xcrun", args, at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    let compiler = try query(["--find", "swiftc"]), sdk = try query(["--sdk", "macosx", "--show-sdk-path"])
    let platform = try query(["--sdk", "macosx", "--show-sdk-platform-path"])
    let plugin = URL(fileURLWithPath: compiler).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("lib/swift/host/plugins/testing/libTestingMacros.dylib").path
    let marker = root.appendingPathComponent("constructed")
    let encoder = JSONEncoder(); encoder.outputFormatting = [.withoutEscapingSlashes]
    let literal = String(decoding: try encoder.encode(marker.path), as: UTF8.self)
    let source = root.appendingPathComponent("Fixture.swift"), sil = root.appendingPathComponent("Fixture.sil")
    let object = root.appendingPathComponent("Fixture.o"), executable = root.appendingPathComponent("Fixture")
    let text = """
    import AVFoundation
    import Foundation
    import Synchronization
    import Testing
    \(variant == "projectSuperclass" ? "@objc(AVPlayer) class ProjectPlayer: NSObject, @unchecked Sendable {}" : "")
    final class PlayerFixture: \(variant == "projectSuperclass" ? "ProjectPlayer" : "AVPlayer"), @unchecked Sendable {
        private let reads = Mutex<Int>(0)
        override init() {
            super.init()
            _ = FileManager.default.createFile(atPath: \(literal), contents: nil)
        }
        func checkpoint() -> Int { reads.withLock { $0 += 1; return $0 } }
        \(variant == "classHook" ? "@objc class func discoveryHook() {}" : "")
    }
    @Test func independent() {
        #expect(!FileManager.default.fileExists(atPath: \(literal)))
    }
    @Test func construct() {
        let player = PlayerFixture()
        #expect(player.checkpoint() == 1)
        #expect(player.checkpoint() == 2)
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
    _ = try CommandRunner.run(compiler, ["-frontend", "-c"] + flags + ["-load-plugin-library", plugin,
        "-primary-file", source.path, "-sil-output-path", sil.path, "-o", object.path], at: root)
    _ = try CommandRunner.run(compiler, [object.path, "-L", libraries, "-F", frameworks,
        "-Xlinker", "-rpath", "-Xlinker", libraries, "-Xlinker", "-rpath", "-Xlinker", frameworks,
        "-o", executable.path], at: root)
    let bundle = root.appendingPathComponent("Fixture.bundle")
    _ = try CommandRunner.run(compiler, [object.path, "-emit-library", "-Xlinker", "-bundle",
        "-L", libraries, "-F", frameworks, "-o", bundle.path], at: root)
    let layout = try query(["otool", "-l", bundle.path])
    var failures: [String] = []
    let inventory = LinkedTestingRecords.inspectImage(bundle, layout: layout, plainCases: [], diagnostic: { failures.append($0) })
    if variant == "classHook" {
        #expect(inventory == nil)
        #expect(failures.joined().contains("discoveryHook"))
    } else if variant == "projectSuperclass" {
        #expect(inventory == nil)
        #expect(failures.joined().contains("Missing or unresolved superclass identity"))
    } else {
        #expect(inventory?.records.count == 2, "\(failures)")
        #expect(failures.isEmpty)
        // Execute a separately linked entry from the same native object. The
        // process boundary keeps the two observations independent of this host.
        let independent = try CommandRunner.run(executable.path, ["--filter", "independent"], at: root, allowFailure: true)
        #expect(independent.status == 0)
        #expect(String(decoding: independent.stdout + independent.stderr, as: UTF8.self).contains("Test independent() passed"))
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        let construct = try CommandRunner.run(executable.path, ["--filter", "construct"], at: root, allowFailure: true)
        #expect(construct.status == 0)
        #expect(String(decoding: construct.stdout + construct.stderr, as: UTF8.self).contains("Test construct() passed"))
        #expect(FileManager.default.fileExists(atPath: marker.path))
    }
    let parsed = try SILOwnership.resolve(SILParser.parse(file: sil, module: "Fixture", sourceRoot: root),
        module: "Fixture", compiler: compiler, directory: root)
    let initializer = try #require(parsed.functions.values.first { $0.name == "PlayerFixture.init()" })
    let consumer = try #require(parsed.functions.values.first { $0.name == "construct()" })
    var graph = DependencyGraph(functions: parsed.functions, tests: ["construct": [consumer.id]])
    XcodeCompilerGraph.resolveDispatch(&graph, tables: parsed.dispatchTargets,
        externalWitnesses: parsed.externalWitnesses ?? [:], projectModules: ["Fixture"])
    let sources = ["Fixture:Fixture.swift": SwiftSourceSnapshot.parse(text, path: "Fixture.swift", module: "Fixture")]
    XcodeCompilerGraph.bind(tests: ["Fixture/construct()", "Fixture/independent()"],
        modules: ["Fixture": "Fixture"], sources: sources, graph: &graph)
    let allocator = try #require(graph.functions.values.first { $0.name == "PlayerFixture.__allocating_init()" })
    #expect(graph.dependencyPath(from: [consumer.id], to: [allocator.id]) != nil)
    #expect(graph.dependencyPath(from: [consumer.id], to: [initializer.id]) != nil)
    let independent = try #require(parsed.functions.values.first { $0.name == "independent()" })
    #expect(graph.dependencyPath(from: [independent.id], to: [initializer.id]) == nil)
    #expect(!SwiftTestingRuntimeProof.bounded([allocator.id], in: graph))
    #expect(!SwiftTestingRuntimeProof.bounded([initializer.id], in: graph))
    // At -Onone this stored initializer is folded into init(), rather than
    // emitted as a separate function_ref. Preserve the exact instruction
    // location so a counter edit is still attributed to its constructor.
    let propertyLine = try #require(text.components(separatedBy: "\n").firstIndex {
        $0.contains("private let reads = Mutex<Int>(0)")
    }) + 1
    #expect(initializer.instructionSourceLines?["Fixture.swift"]?.contains(propertyLine) == true)
}
