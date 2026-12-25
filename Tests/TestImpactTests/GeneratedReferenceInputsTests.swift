// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

@Test func generatedReferenceInputsAuthenticateNativePackageAccessorAndRejectOtherReaders() throws {
    let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/GeneratedReferences/resource_bundle_accessor.swift")
    let code = try String(contentsOf: fixture, encoding: .utf8)
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("generated-reference-" + UUID().uuidString)
        .standardizedFileURL.resolvingSymlinksInPath()
    defer { try? FileManager.default.removeItem(at: root) }
    let relative = "Build/Intermediates.noindex/Fixture.build/DerivedSources/resource_bundle_accessor.swift"
    let file = root.appendingPathComponent("DerivedData/" + relative)
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    let data = Data(code.utf8)
    try data.write(to: file)
    let settings = #"[{"buildSettings":{"GENERATE_RESOURCE_ACCESSORS":"YES","PACKAGE_RESOURCE_BUNDLE_NAME":"Fixture_Fixture"}}]"#
    let inputs = ["generator": "xcode-auxiliary-file-v1", "type": "org.swift.product-type.library.static", "settings": settings]
    let repository = ["Package.swift": "blob"]
    let boundary = GeneratedSourceBoundary(module: "Fixture", logicalPath: "<DerivedData>/" + relative,
        contentDigest: XcodeGraphCache.digest(data), generatorIdentity: try XcodeGraphCache.key(inputs),
        repositoryInputs: try XcodeGraphCache.key(repository), repositoryInputFiles: repository,
        hasPhysicalLocations: true, generatorInputs: inputs)
    let artifact = XcodeBuildArtifact(revision: "head", context: [:], toolchain: "explicit build-seal unit double",
        buildLogDigest: "log", buildSettingsDigest: "settings", productsDirectory: root.appendingPathComponent("DerivedData/Build/Products").path,
        xctestrun: "Tests.xctestrun", products: [:])
    try GeneratedReferenceInputs.validate(boundary, artifact: artifact)
    // The same native accessor only reads its environment overrides. It must
    // not block immutable launch-input analysis or receive a purity exemption.
    try GeneratedLaunchInputs.validate(boundary, artifact: artifact)
    #expect(GeneratedReferenceInputs.supports(code, bundleName: "Fixture_Fixture"))
    #expect(!GeneratedReferenceInputs.supports(code, bundleName: "Other"))
    let mutations = [
        code + "\nlet raw = try! Data(contentsOf: URL(fileURLWithPath: \"Reference.png\"))",
        code + "\nstruct ProcessInfo {}",
        code.replacingOccurrences(of: "private class BundleFinder {}", with: "private class BundleFinder { init() { print(\"other\") } }"),
        code.replacingOccurrences(of: "Bundle.main.resourceURL", with: "differentURL()"),
        code.replacingOccurrences(of: "PACKAGE_RESOURCE_BUNDLE_PATH", with: "TEST_REFERENCE_PATH"),
        code.replacingOccurrences(of: "static nonisolated let module", with: "static var module"),
        code.replacingOccurrences(of: "import class Foundation.ProcessInfo", with: "import Other"),
        code.replacingOccurrences(of: "bundlePath.flatMap(Bundle.init(url:))", with: "readReference(bundlePath)"),
        code.replacingOccurrences(of: "let bundleName =", with: "setenv(\"MODE\", \"other\", 1); let bundleName ="),
    ]
    for changed in mutations {
        #expect(!GeneratedReferenceInputs.supports(changed, bundleName: "Fixture_Fixture"))
        try Data(changed.utf8).write(to: file)
        var candidate = boundary
        candidate.contentDigest = XcodeGraphCache.digest(Data(changed.utf8))
        #expect(throws: (any Error).self) { try GeneratedReferenceInputs.validate(candidate, artifact: artifact) }
        #expect(throws: (any Error).self) { try GeneratedLaunchInputs.validate(candidate, artifact: artifact) }
    }
    try data.write(to: file)
    for failure in ["generator", "settings", "conflicting-settings", "type", "path", "digest", "repository", "physical", "legacy"] {
        var candidate = boundary
        switch failure {
        case "generator": candidate.generatorInputs?["generator"] = "custom-script"
        case "settings": candidate.generatorInputs?["settings"] = "[]"
        case "conflicting-settings": candidate.generatorInputs?["settings"] = settings.dropLast() + ", {\"buildSettings\":{\"GENERATE_RESOURCE_ACCESSORS\":\"YES\",\"PACKAGE_RESOURCE_BUNDLE_NAME\":\"Other\"}}]"
        case "type": candidate.generatorInputs?["type"] = "com.apple.product-type.application"
        case "path": candidate.logicalPath = "<DerivedData>/Build/Intermediates.noindex/Other.swift"
        case "digest": candidate.contentDigest = "different"
        case "repository": candidate.repositoryInputFiles?["Other"] = "different"
        case "physical": candidate.hasPhysicalLocations = false
        default: candidate.generatorInputs = nil
        }
        // Bad native producer/settings remain rejected even with a matching
        // seal; the negative control does not rely solely on stale hashing.
        if let inputs = candidate.generatorInputs { candidate.generatorIdentity = try XcodeGraphCache.key(inputs) }
        #expect(throws: (any Error).self) { try GeneratedReferenceInputs.validate(candidate, artifact: artifact) }
        #expect(throws: (any Error).self) { try GeneratedLaunchInputs.validate(candidate, artifact: artifact) }
    }
    try FileManager.default.removeItem(at: file)
    #expect(throws: (any Error).self) { try GeneratedReferenceInputs.validate(boundary, artifact: artifact) }
    #expect(throws: (any Error).self) { try GeneratedLaunchInputs.validate(boundary, artifact: artifact) }
    try FileManager.default.createSymbolicLink(at: file, withDestinationURL: fixture)
    #expect(throws: (any Error).self) { try GeneratedReferenceInputs.validate(boundary, artifact: artifact) }
    #expect(throws: (any Error).self) { try GeneratedLaunchInputs.validate(boundary, artifact: artifact) }

    // Compile and execute the independent native Xcode-output fixture, not the
    // validator's expected syntax. Its bundle lookup must actually work.
    let bundle = root.appendingPathComponent("Fixture_Fixture.bundle")
    try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
    try Data(#"<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>invalid.example.fixture</string></dict></plist>"#.utf8).write(to: bundle.appendingPathComponent("Info.plist"))
    let main = root.appendingPathComponent("main.swift"), executable = root.appendingPathComponent("RunReference")
    try Data("import Foundation\nprint(Bundle.module.bundleURL.lastPathComponent)\n".utf8).write(to: main)
    _ = try CommandRunner.run("xcrun", ["swiftc", fixture.path, main.path, "-o", executable.path], at: root)
    let execution = try CommandRunner.run(executable.path, [], at: root)
    #expect(execution.text.trimmingCharacters(in: .whitespacesAndNewlines) == "Fixture_Fixture.bundle")
}
