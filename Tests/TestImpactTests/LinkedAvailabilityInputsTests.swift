// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

@Test func availabilityRuntimeRequiresSealedObjectsAndActualCallers() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    func query(_ args: [String]) throws -> String { try CommandRunner.run("xcrun", args, at: root).text.trimmingCharacters(in: .whitespacesAndNewlines) }
    let sdk = try query(["--sdk", "iphonesimulator", "--show-sdk-path"]), clang = try query(["--find", "clang"])
    let frameworks = URL(fileURLWithPath: sdk).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Library/Frameworks")
    let source = root.appendingPathComponent("Version.swift"), object = root.appendingPathComponent("Version.o")
    let products = root.appendingPathComponent("Build/Products")
    let packages = products.appendingPathComponent("PackageFrameworks")
    let image = packages.appendingPathComponent("Version.framework/Version"), map = root.appendingPathComponent("Version.map")
    try FileManager.default.createDirectory(at: image.deletingLastPathComponent(), withIntermediateDirectories: true)
    let definition = root.appendingPathComponent("Definition.c"), definitionObject = root.appendingPathComponent("Definition.o")
    func compileDefinition(_ name: String) throws {
        try Data("int \(name);".utf8).write(to: definition)
        _ = try query(["clang", "-target", "arm64-apple-ios26.0-simulator", "-isysroot", sdk, "-c", definition.path, "-o", definitionObject.path])
    }
    func build(version: Int, loader: Bool = false, definition: Bool = false) throws -> LinkedAvailabilityInputs {
        let text = "import Darwin\npublic func version() -> Int { if #available(iOS \(version).0, *) { return 1 } else { return 0 } }\n" +
            (loader ? "public func lookup() { _ = dlsym(UnsafeMutableRawPointer(bitPattern: -2), \"projectHook\") }" : "")
        try Data(text.utf8).write(to: source)
        _ = try query(["--sdk", "iphonesimulator", "swiftc", "-target", "arm64-apple-ios26.0-simulator", "-swift-version", "6", "-Onone", "-c", source.path, "-o", object.path])
        if definition { try compileDefinition("CFRelease") }
        let args = [clang, "-dynamiclib", "-target", "arm64-apple-ios26.0-simulator", "-isysroot", sdk, "-F", frameworks.path, "-framework", "Testing", object.path,
            "-Xlinker", "-install_name", "-Xlinker", "@rpath/Version.framework/Version", "-Xlinker", "-map", "-Xlinker", map.path, "-o", image.path] + (definition ? [definitionObject.path] : [])
        _ = try CommandRunner.run(clang, Array(args.dropFirst()), at: root)
        let textMap = try String(contentsOf: map, encoding: .utf8)
        var files = [map.path: try ArtifactFiles.digest(map), image.path: try ArtifactFiles.digest(image), clang: try ArtifactFiles.digest(URL(fileURLWithPath: clang)), object.path: try ArtifactFiles.digest(object)]
        if definition { files[definitionObject.path] = try ArtifactFiles.digest(definitionObject) }
        let testing = frameworks.appendingPathComponent("Testing.framework/Testing")
        files[testing.path] = try ArtifactFiles.digest(testing)
        for line in textMap.components(separatedBy: "\n") where line.contains("libclang_rt.") && line.contains(".a(") {
            let value = line.split(separator: "]", maxSplits: 1)[1].trimmingCharacters(in: .whitespaces)
            let path = String(value.prefix(upTo: value.range(of: ".a(")!.lowerBound)) + ".a"
            files[path] = try ArtifactFiles.digest(URL(fileURLWithPath: path))
        }
        return .init(map: map.path, arguments: args, files: files)
    }
    func inventory(_ inputs: LinkedAvailabilityInputs? = nil) -> LinkedTestingRecords.Inventory? {
        LinkedTestingImageClosure(productsPath: products.path, searchDirectories: [], plainCases: [],
            availabilityInputs: inputs.map { [image.path: $0] } ?? [:]).records(image)
    }
    _ = try build(version: 16)
    #expect(inventory() != nil)
    let availability = try build(version: 27)
    #expect(availability.failure(image: image) == nil, "\(availability.failure(image: image) ?? "")")
    #expect(inventory() == nil)
    #expect(inventory(availability) != nil)
    let restored = try JSONDecoder().decode(LinkedAvailabilityInputs.self, from: JSONSerialization.data(withJSONObject: ["map": availability.map, "arguments": availability.arguments, "files": availability.files]))
    #expect(restored.failure(image: image) == nil)
    var mismatch = availability
    mismatch.arguments += ["-alias", "_userLookup", "_dlsym"]
    #expect(mismatch.failure(image: image) != nil)
    mismatch = availability
    mismatch.files.removeValue(forKey: object.path)
    #expect(mismatch.failure(image: image)?.contains("unsealed link object") == true)
    try Data("substituted object".utf8).write(to: object)
    #expect(availability.failure(image: image)?.contains(object.path) == true)
    let mixed = try build(version: 27, loader: true)
    #expect(mixed.failure(image: image)?.contains("Version.o") == true)
    #expect(inventory(mixed) == nil)
    let plain = try build(version: 16, loader: true)
    #expect(plain.failure(image: image) != nil)
    #expect(inventory(plain) == nil)
    // Inspect inert definitions without executing the linked images. Both direct
    // objects and another image in the same process must leave SDK lookup names alone.
    let defined = try build(version: 27, definition: true)
    #expect(defined.failure(image: image)?.contains("Definition.o") == true)
    #expect(inventory(defined) == nil)
    let framework = try build(version: 27)
    #expect(try framework.protectedSymbols(image: image).contains("_CFRelease"))
    let container = products.appendingPathComponent("Fixture.xctest/Fixture")
    try FileManager.default.createDirectory(at: container.deletingLastPathComponent(), withIntermediateDirectories: true)
    func containerInventory(_ name: String) throws -> (LinkedTestingRecords.Inventory?, String) {
        try compileDefinition(name)
        _ = try query(["clang", "-dynamiclib", "-target", "arm64-apple-ios26.0-simulator", "-isysroot", sdk, "-F", packages.path,
            "-framework", "Version", "-Xlinker", "-rpath", "-Xlinker", packages.path, definitionObject.path, "-o", container.path])
        var failure = ""
        let records = LinkedTestingImageClosure(productsPath: products.path, searchDirectories: [], plainCases: [],
            availabilityInputs: [image.path: framework], diagnostic: { failure = $0 }).records(container)
        return (records, failure)
    }
    let ordinary = try containerInventory("projectValue")
    #expect(ordinary.0 != nil, "\(ordinary.1)")
    let shadow = try containerInventory("CFRelease")
    #expect(shadow.0 == nil)
    #expect(shadow.1.contains("Interposed availability runtime symbol _CFRelease") && shadow.1.contains(container.path))
}
