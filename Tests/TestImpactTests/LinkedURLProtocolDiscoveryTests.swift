// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

@Test(arguments: [false, true])
func linkedURLProtocolRequestCallbacksDoNotRunDuringDiscovery(extraHook: Bool) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("linked-url-protocol-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    func query(_ arguments: [String]) throws -> String {
        try CommandRunner.run("xcrun", arguments, at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    let compiler = try query(["--find", "swiftc"]), sdk = try query(["--sdk", "macosx", "--show-sdk-path"])
    let platform = try query(["--sdk", "macosx", "--show-sdk-platform-path"])
    let frameworks = platform + "/Developer/Library/Frameworks", libraries = platform + "/Developer/usr/lib"
    let plugins = URL(fileURLWithPath: compiler).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("lib/swift/host/plugins/testing/libTestingMacros.dylib").path
    let source = root.appendingPathComponent("Fixture.swift"), object = root.appendingPathComponent("Fixture.o")
    let sil = root.appendingPathComponent("Fixture.sil"), image = root.appendingPathComponent("Fixture")
    let bundle = root.appendingPathComponent("Fixture.xctest")
    let marker = root.appendingPathComponent("request-callback")
    let encoder = JSONEncoder(); encoder.outputFormatting = [.withoutEscapingSlashes]
    let literal = String(decoding: try encoder.encode(marker.path), as: UTF8.self)
    try Data("""
    import Foundation
    import Testing
    final class ProtocolFixture: URLProtocol, @unchecked Sendable {
        override class func canInit(with request: URLRequest) -> Bool {
            _ = FileManager.default.createFile(atPath: \(literal), contents: nil)
            return true
        }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            guard let url = request.url else {
                client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                return
            }
            client?.urlProtocol(self, didReceive: URLResponse(url: url, mimeType: "text/plain",
                expectedContentLength: 14, textEncodingName: nil), cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data("owned response".utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
        \(extraHook ? "@objc class func discoveryHook() {}" : "")
    }
    func registerGlobally() { _ = URLProtocol.registerClass(ProtocolFixture.self) }
    @Test func independent() { #expect(!FileManager.default.fileExists(atPath: \(literal))) }
    @Test func consume() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ProtocolFixture.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let url = try #require(URL(string: "https://fixture.invalid/owned"))
        let (data, _) = try await session.data(from: url)
        #expect(data == Data("owned response".utf8))
        #expect(FileManager.default.fileExists(atPath: \(literal)))
    }
    @main struct Main {
        static func main() async { exit(await Testing.__swiftPMEntryPoint()) }
    }
    """.utf8).write(to: source)
    _ = try CommandRunner.run(compiler, ["-frontend", "-c", "-sdk", sdk, "-module-name", "Fixture", "-parse-as-library",
        "-g", "-Onone", "-F", frameworks, "-I", libraries, "-load-plugin-library", plugins,
        "-primary-file", source.path, "-sil-output-path", sil.path, "-o", object.path], at: root)
    let links = ["-L", libraries, "-F", frameworks]
    _ = try CommandRunner.run(compiler, [object.path] + links + ["-Xlinker", "-rpath", "-Xlinker", libraries,
        "-Xlinker", "-rpath", "-Xlinker", frameworks, "-o", image.path], at: root)
    _ = try CommandRunner.run(compiler, [object.path, "-emit-library", "-Xlinker", "-bundle"] + links + ["-o", bundle.path], at: root)
    let layout = try query(["otool", "-l", bundle.path])
    var failures: [String] = []
    let inventory = LinkedTestingRecords.inspectImage(bundle, layout: layout, plainCases: [], diagnostic: { failures.append($0) })
    if extraHook {
        #expect(inventory == nil)
        #expect(failures.joined().contains("discoveryHook"))
    } else {
        #expect(inventory?.records.count == 2, "\(failures)")
        #expect(failures.isEmpty)
        let selectors = try #require(LinkedObjectiveCSelectors(image: bundle, layout: layout))
        #expect(selectors.selector(atReference: 0) == nil)
        #expect(selectors.selector(atReference: UInt64.max) == nil)
        for section in ["__objc_selrefs", "__objc_methname"] {
            let missing = layout.replacingOccurrences(of: section, with: "__unreviewed")
            #expect(LinkedTestingRecords.inspectImage(bundle, layout: missing, plainCases: [], diagnostic: { _ in }) == nil)
        }
        // Preserve the exact Swift implementation symbol but change its linked
        // selector to +initialize. A demangled-name-only contract would miss it.
        var bytes = try Data(contentsOf: bundle)
        let old = Data("canInitWithRequest:\0".utf8)
        let range = try #require(bytes.range(of: old))
        var replacement = Data("initialize\0".utf8)
        replacement.append(Data(repeating: 0, count: old.count - replacement.count))
        bytes.replaceSubrange(range, with: replacement)
        let aliased = root.appendingPathComponent("Aliased.xctest")
        try bytes.write(to: aliased)
        #expect(LinkedTestingRecords.inspectImage(aliased, layout: layout, plainCases: [], diagnostic: { _ in }) == nil)
        #expect(LinkedObjectiveCSelectors(image: aliased, layout: layout) != nil)
    }
    let parsed = try SILParser.parse(file: sil, module: "Fixture", sourceRoot: root)
    var graph = DependencyGraph(); graph.functions = parsed.functions
    let callback = try #require(parsed.functions.values.first { $0.name == "static ProtocolFixture.canInit(with:)" })
    let registration = try #require(parsed.functions.values.first { $0.name == "registerGlobally()" })
    #expect(!SwiftTestingRuntimeProof.bounded([callback.id], in: graph))
    #expect(!SwiftTestingRuntimeProof.bounded([registration.id], in: graph))
    for filter in ["independent", "consume"] {
        let result = try CommandRunner.run(image.path, ["--filter", filter], at: root, allowFailure: true)
        #expect(result.status == 0, "\(String(decoding: result.stdout + result.stderr, as: UTF8.self))")
        #expect(String(decoding: result.stdout + result.stderr, as: UTF8.self).contains("Test \(filter)() passed"))
        #expect(FileManager.default.fileExists(atPath: marker.path) == (filter == "consume"))
    }
}
