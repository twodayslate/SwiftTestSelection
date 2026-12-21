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
    let dependencies = products.appendingPathComponent("Debug-iphonesimulator/PackageFrameworks")
    let dependency = dependencies.appendingPathComponent("Dependency.framework/Dependency")
    func build(version: Int, loader: Bool = false, definition: Bool = false, activity: Bool = false, withDependency: Bool = false) throws -> LinkedAvailabilityInputs {
        let text = "import Darwin\npublic func version() -> Int { if #available(iOS \(version).0, *) { return 1 } else { return 0 } }\n" +
            (activity ? "import XCTest\npublic func activityType() -> Any.Type { XCTContext.self }\n" : "") +
            (loader ? "public func lookup() { _ = dlsym(UnsafeMutableRawPointer(bitPattern: -2), \"projectHook\") }" : "")
        try Data(text.utf8).write(to: source)
        _ = try query(["--sdk", "iphonesimulator", "swiftc", "-target", "arm64-apple-ios26.0-simulator", "-swift-version", "6", "-F", frameworks.path, "-Onone", "-c", source.path, "-o", object.path])
        if definition { try compileDefinition("CFRelease") }
        var args = [clang, "-dynamiclib", "-target", "arm64-apple-ios26.0-simulator", "-isysroot", sdk, "-F", frameworks.path, "-framework", "Testing", object.path,
            "-Xlinker", "-install_name", "-Xlinker", "@rpath/Version.framework/Version", "-Xlinker", "-map", "-Xlinker", map.path, "-o", image.path] + (definition ? [definitionObject.path] : []) + (activity ? ["-framework", "XCTest"] : [])
        if withDependency {
            args += ["-F", dependencies.path, "-framework", "Dependency", "-Xlinker", "-rpath", "-Xlinker", dependencies.path]
        }
        _ = try CommandRunner.run(clang, Array(args.dropFirst()), at: root)
        let textMap = try String(contentsOf: map, encoding: .utf8)
        var files = [map.path: try ArtifactFiles.digest(map), image.path: try ArtifactFiles.digest(image), clang: try ArtifactFiles.digest(URL(fileURLWithPath: clang)), object.path: try ArtifactFiles.digest(object)]
        if definition { files[definitionObject.path] = try ArtifactFiles.digest(definitionObject) }
        if withDependency { files[dependency.path] = try ArtifactFiles.digest(dependency) }
        let testing = frameworks.appendingPathComponent("Testing.framework/Testing")
        files[testing.path] = try ArtifactFiles.digest(testing)
        for line in textMap.components(separatedBy: "\n") where line.contains("libclang_rt.") && line.contains(".a(") {
            let value = line.split(separator: "]", maxSplits: 1)[1].trimmingCharacters(in: .whitespaces)
            let path = String(value.prefix(upTo: value.range(of: ".a(")!.lowerBound)) + ".a"
            files[path] = try ArtifactFiles.digest(URL(fileURLWithPath: path))
        }
        var resolutions: [String: String] = [:]
        for line in textMap.components(separatedBy: "\n") where line.hasPrefix("[") && line.contains("/Developer/Library/") {
            let value = line.split(separator: "]", maxSplits: 1)[1].trimmingCharacters(in: .whitespaces)
            let canonical = URL(fileURLWithPath: value).resolvingSymlinksInPath()
            files[canonical.path] = try ArtifactFiles.digest(canonical)
            if value != canonical.path { resolutions[value] = canonical.path }
        }
        return .init(map: map.path, arguments: args, files: files, resolutions: resolutions)
    }
    var diagnostic = ""
    func inventory(_ inputs: LinkedAvailabilityInputs? = nil) -> LinkedTestingRecords.Inventory? {
        diagnostic = ""
        return LinkedTestingImageClosure(productsPath: products.path, searchDirectories: [], plainCases: [],
            availabilityInputs: inputs.map { [image.path: $0] } ?? [:], diagnostic: { diagnostic = $0 }).records(image)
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
    let activity = try build(version: 27, activity: true)
    #expect(activity.resolutions?.count == 1)
    #expect(activity.failure(image: image) == nil, "\(activity.failure(image: image) ?? "")")
    #expect(inventory(activity) != nil)
    let savedActivity = try JSONDecoder().decode(LinkedAvailabilityInputs.self, from: JSONSerialization.data(withJSONObject:
        ["map": activity.map, "arguments": activity.arguments, "files": activity.files, "resolutions": activity.resolutions ?? [:]]))
    #expect(savedActivity.failure(image: image) == nil)
    var redirected = activity
    redirected.resolutions = ["/lookalike/XCTest.framework/../../PrivateFrameworks//XCTestCore.framework/XCTestCore": "/lookalike/XCTestCore"]
    #expect(redirected.failure(image: image)?.contains("resolution") == true)
    redirected = activity
    redirected.failure = "Unbounded link input: /unsealed/Custom.framework/Custom"
    #expect(redirected.failure(image: image)?.contains("capture omitted image") == true)
    let activityMixed = try build(version: 27, loader: true, activity: true)
    #expect(activityMixed.failure(image: image)?.contains("Version.o") == true)
    #expect(inventory(activityMixed) == nil)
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

    // SwiftPM products appear alongside the availability archive in the
    // consumer's link map. Only the loader can identify the dynamic inputs.
    try FileManager.default.createDirectory(at: dependency.deletingLastPathComponent(), withIntermediateDirectories: true)
    func linkDependency(_ body: String) throws {
        try Data(body.utf8).write(to: definition)
        _ = try query(["clang", "-dynamiclib", "-target", "arm64-apple-ios26.0-simulator", "-isysroot", sdk,
            "-install_name", "@rpath/Dependency.framework/Dependency", definition.path, "-o", dependency.path])
    }
    try linkDependency("int ordinaryValue;")
    let linked = try build(version: 27, withDependency: true)
    #expect(try String(contentsOf: map, encoding: .utf8).contains(dependency.path))
    #expect(linked.failure(image: image)?.contains("unsupported code input") == true)
    let lookalike = root.appendingPathComponent("Other/Dependency.framework/Dependency")
    #expect(throws: ImpactError.self) {
        try linked.protectedSymbols(image: image, directFrameworks: [lookalike.path])
    }
    let inspected = inventory(linked)
    #expect(inspected != nil, "\(diagnostic)")
    var unsealed = linked
    unsealed.files.removeValue(forKey: dependency.path)
    #expect(inventory(unsealed) == nil)
    try linkDependency("int changedValue;")
    #expect(inventory(linked) == nil)
    try linkDependency("int CFRelease;")
    #expect(try inventory(build(version: 27, withDependency: true)) == nil)
    #expect(diagnostic.contains("Interposed availability runtime symbol _CFRelease") && diagnostic.contains(dependency.path))
    try linkDependency("#include <dlfcn.h>\nvoid *lookup(void) { return dlsym(RTLD_DEFAULT, \"projectHook\"); }")
    #expect(try inventory(build(version: 27, withDependency: true)) == nil)
    #expect(diagnostic.contains("Unverified dynamic loading _dlsym") && diagnostic.contains(dependency.path))
}

@Test func savedGraphRechecksOriginalPlatformLinkResolution() throws {
    let fm = FileManager.default
    let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: directory, withIntermediateDirectories: true)
    let physical = try #require(realpath(directory.path, nil))
    defer { free(physical) }
    let root = URL(fileURLWithPath: String(cString: physical))
    defer { try? fm.removeItem(at: root) }
    let developer = root.appendingPathComponent("Xcode.app/Contents/Developer")
    let platform = developer.appendingPathComponent("Platforms/iPhoneSimulator.platform/Developer")
    let removed = platform.appendingPathComponent("Library/Frameworks/XCTest.framework")
    let target = platform.appendingPathComponent("Library/PrivateFrameworks/XCTestCore.framework/XCTestCore")
    try fm.createDirectory(at: removed, withIntermediateDirectories: true)
    try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("sealed XCTestCore".utf8).write(to: target)
    let alias = removed.path + "/../../PrivateFrameworks//XCTestCore.framework/XCTestCore"
    let proof = LinkedAvailabilityInputs(map: "unused", arguments: [
        developer.path + "/Toolchains/XcodeDefault.xctoolchain/usr/bin/clang", "-isysroot", platform.path + "/SDKs/iPhoneSimulator27.3.sdk"],
        files: [target.path: try ArtifactFiles.digest(target)], resolutions: [alias: target.path])
    var artifact = XcodeBuildArtifact(revision: "head", context: [:], toolchain: "swift", buildLogDigest: "log",
        buildSettingsDigest: "settings", productsDirectory: root.path, xctestrun: "Tests.xctestrun", products: [:])
    artifact.linkedPlatformInputs = ["image": proof]
    var graph = XcodeTestGraph(targets: [], tests: [])
    graph.buildArtifact = artifact
    let archive = root.appendingPathComponent("graph.json")
    try GraphArchive.encode(graph).write(to: archive)
    _ = try XcodeAnalysis.executionGraph(at: archive)
    let bytes = try Data(contentsOf: target)
    try Data("substituted XCTestCore".utf8).write(to: target)
    #expect(throws: ImpactError.self) { try XcodeAnalysis.executionGraph(at: archive) }
    try bytes.write(to: target)
    try fm.removeItem(at: removed)
    #expect(throws: ImpactError.self) { try XcodeAnalysis.executionGraph(at: archive) }
    try Data("not a directory".utf8).write(to: removed)
    #expect(throws: ImpactError.self) { try XcodeAnalysis.executionGraph(at: archive) }
    try fm.removeItem(at: removed)
    let alternate = root.appendingPathComponent("alternate")
    try fm.createDirectory(at: alternate, withIntermediateDirectories: true)
    try fm.createSymbolicLink(at: removed, withDestinationURL: alternate)
    #expect(throws: ImpactError.self) { try XcodeAnalysis.executionGraph(at: archive) }
}
