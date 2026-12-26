// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

@Test(arguments: [false, true])
func capturedMacroLauncherBindsOriginalPluginClosedSourceAndEncoding(disableActivity: Bool) throws {
    let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("macro-launcher-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    let resolved = try #require(realpath(temporary.path, nil)); defer { free(resolved) }
    let root = URL(fileURLWithPath: String(cString: resolved))
    defer { try? FileManager.default.removeItem(at: root) }
    let session = root.appendingPathComponent("SILCapture"), products = root.appendingPathComponent("Products")
    let folder = session.appendingPathComponent("wrapper/macro-launchers/key")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: products, withIntermediateDirectories: true)
    let binary = products.appendingPathComponent("Plugin space café"), source = folder.appendingPathComponent("launcher.c")
    let executable = folder.appendingPathComponent("launcher"), receipt = folder.appendingPathComponent("receipt.json")
    let encoding = "0x1f5:0x0:0x0"
    let activity = disableActivity ? "disable" : nil
    try Data("original plugin".utf8).write(to: binary)
    try Data(CapturedMacroLauncher.source(binary: binary.path, encoding: encoding, activity: activity).utf8).write(to: source)
    try Data("native bootstrap".utf8).write(to: executable)
    try Data("receipt".utf8).write(to: receipt)
    let record = try CapturedMacroLauncher(version: disableActivity ? 2 : 1, binary: binary.path, binarySHA256: ArtifactFiles.digest(binary),
        launcher: executable.path, launcherSHA256: ArtifactFiles.digest(executable),
        source: source.path, sourceSHA256: ArtifactFiles.digest(source), textEncoding: encoding, activityMode: activity)
    let manifest = try ArtifactFiles.manifest(at: products)
    func verify(_ value: CapturedMacroLauncher, encoding: String? = encoding, activity: String? = activity) throws -> [String: String] {
        try value.verifiedFiles(receipt: receipt, session: session, encoding: encoding, activity: activity, products: products, productManifest: manifest)
    }
    #expect(try verify(record).count == 3)
    for path in [binary, source, executable] {
        let original = try Data(contentsOf: path)
        try Data("substituted".utf8).write(to: path)
        #expect(throws: (any Error).self) { try verify(record) }
        try original.write(to: path)
    }
    #expect(throws: (any Error).self) { try verify(record, encoding: nil) }
    #expect(throws: (any Error).self) { try verify(record, encoding: "0x1f5:0x1:0x0") }
    #expect(throws: (any Error).self) { try verify(record, activity: disableActivity ? nil : "disable") }
    #expect(throws: (any Error).self) { try verify(record, activity: "arbitrary") }
    var altered = record
    altered.textEncoding = "0x1f5:0x0:0x0\n"
    #expect(throws: (any Error).self) { try verify(altered, encoding: altered.textEncoding) }
    // A freshly sealed arbitrary source is not the closed bootstrap.
    try Data("int main() { return 0; }".utf8).write(to: source)
    altered = record; altered.sourceSHA256 = try ArtifactFiles.digest(source)
    #expect(throws: (any Error).self) { try verify(altered) }
}
