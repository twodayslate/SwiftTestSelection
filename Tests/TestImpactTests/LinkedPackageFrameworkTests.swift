// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

@Test(arguments: [false, true])
func hostlessDiscoveryFollowsTransitiveRetainedFrameworks(versioned: Bool) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
    let products = root.appendingPathComponent("Products"), packages = products.appendingPathComponent("PackageFrameworks")
    try FileManager.default.createDirectory(at: packages, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    func query(_ args: [String]) throws -> String {
        try CommandRunner.run("xcrun", args, at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    let platform = try query(["--sdk", "macosx", "--show-sdk-platform-path"])
    let compiler = try query(["--find", "swiftc"])
    let plugins = URL(fileURLWithPath: compiler).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lib/swift/host/plugins/testing").path
    let flags = ["-plugin-path", plugins, "-parse-as-library", "-g", "-Onone", "-F", platform + "/Developer/Library/Frameworks", "-I", platform + "/Developer/usr/lib",
                 "-L", platform + "/Developer/usr/lib", "-I", root.path, "-F", packages.path]
    let binaryPrefix = versioned ? "Versions/A/" : ""
    func framework(_ name: String, source: String, extra: [String] = []) throws {
        let file = root.appendingPathComponent(name + ".swift"), directory = packages.appendingPathComponent(name + ".framework")
        try FileManager.default.createDirectory(at: directory.appendingPathComponent(binaryPrefix), withIntermediateDirectories: true)
        if versioned, !FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path) {
            try FileManager.default.createSymbolicLink(atPath: directory.appendingPathComponent(name).path, withDestinationPath: binaryPrefix + name)
        }
        try Data(source.utf8).write(to: file)
        _ = try query(["swiftc"] + flags + ["-module-name", name, "-emit-library", "-emit-module", "-emit-module-path", root.appendingPathComponent(name + ".swiftmodule").path,
            "-Xlinker", "-install_name", "-Xlinker", "@rpath/" + name + ".framework/" + binaryPrefix + name, file.path, "-o", directory.appendingPathComponent(binaryPrefix + name).path] + extra)
    }
    try framework("Leaf", source: "import Testing\npublic func leaf() -> Int { 3 }\n@Test func packageRegistration() {}")
    try framework("Middle", source: "import Leaf\npublic func middle() -> Int { leaf() }", extra: ["-framework", "Leaf"])
    let bundle = products.appendingPathComponent("Fixture.xctest"), image = bundle.appendingPathComponent("Fixture")
    try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
    let source = root.appendingPathComponent("Fixture.swift")
    try Data("import Testing\nimport Middle\n@Test func local() { _ = middle() }".utf8).write(to: source)
    _ = try query(["swiftc"] + flags + ["-module-name", "Fixture", "-Xlinker", "-bundle", "-Xlinker", "-rpath", "-Xlinker", packages.path,
        "-Xlinker", "-rpath", "-Xlinker", "@loader_path/Frameworks", "-framework", "Middle", source.path, "-o", image.path])
    try PropertyListSerialization.data(fromPropertyList: ["CFBundleExecutable": "Fixture", "CFBundlePackageType": "BNDL"], format: .binary, options: 0)
        .write(to: bundle.appendingPathComponent("Info.plist"))
    // Normal XCBuild products that cannot supply a framework/dylib install name.
    for path in ["Support.o", "Resources.bundle", "Extension.appex"] { try Data().write(to: products.appendingPathComponent(path)) }
    let run = products.appendingPathComponent("Fixture.xctestrun")
    func capture(_ environment: [String: String] = [:], hosted: Bool = false, copies: [String: String] = [:], failures: @escaping (String, String) -> Void = { _, _ in }) throws -> [String: LinkedTestingRecords.Inventory]? {
        let target: [String: Any] = ["BlueprintName": "Fixture", "TestBundlePath": "__TESTROOT__/Fixture.xctest", "IsAppHostedTestBundle": hosted,
            "TestingEnvironmentVariables": ["DYLD_FRAMEWORK_PATH": "__TESTROOT__/PackageFrameworks", "DYLD_LIBRARY_PATH": "__TESTROOT__/PackageFrameworks"].merging(environment) { _, new in new }]
        try PropertyListSerialization.data(fromPropertyList: ["TestConfigurations": [["TestTargets": [target]]]], format: .binary, options: 0).write(to: run)
        return LinkedTestingRecords.capture(testRun: run, products: products, frameworkCopies: copies, diagnostic: failures)
    }
    var positiveFailures: [String] = []
    let positive = try #require(capture(failures: { _, value in positiveFailures.append(value) })?["Fixture"], "\(positiveFailures)")
    #expect(positive.records.count == 2)
    #expect(positive.records.contains { $0.contains("Leaf") })
    let unreferenced = packages.appendingPathComponent("Unreferenced.framework")
    try FileManager.default.copyItem(at: packages.appendingPathComponent("Leaf.framework"), to: unreferenced)
    var unreferencedFailure = ""
    #expect(try capture(failures: { _, value in unreferencedFailure = value }) == [:])
    #expect(unreferencedFailure.contains("Unreferenced.framework"))
    try FileManager.default.removeItem(at: unreferenced)
    let embedded = bundle.appendingPathComponent("Frameworks/Middle.framework")
    try FileManager.default.createDirectory(at: embedded.deletingLastPathComponent(), withIntermediateDirectories: false)
    try FileManager.default.copyItem(at: packages.appendingPathComponent("Middle.framework"), to: embedded)
    #expect(try capture() == [:])
    let copyMap = [XcodeResourceInputs.path(embedded.path, relativeTo: "")!: XcodeResourceInputs.path(packages.appendingPathComponent("Middle.framework").path, relativeTo: "")!]
    #expect(try capture(copies: copyMap)?["Fixture"] == positive)
    // DYLD_LIBRARY_PATH supplies bare library names, not framework directories.
    // It must not hide an invalid image reached through the actual rpath.
    let originalImage = try Data(contentsOf: image)
    _ = try query(["install_name_tool", "-delete_rpath", packages.path, image.path])
    try Data().write(to: embedded.appendingPathComponent(binaryPrefix + "Middle"))
    try FileManager.default.createDirectory(at: products.appendingPathComponent("Empty"), withIntermediateDirectories: false)
    var libraryPathFailure = ""
    #expect(try capture(["DYLD_FRAMEWORK_PATH": "__TESTROOT__/Empty"], copies: copyMap,
        failures: { _, value in libraryPathFailure = value }) == [:])
    #expect(libraryPathFailure.contains("Middle.framework/" + binaryPrefix + "Middle"))
    try originalImage.write(to: image)
    try FileManager.default.removeItem(at: embedded)
    #expect(try capture(hosted: true) == [:])
    #expect(try capture(["DYLD_INSERT_LIBRARIES": "__TESTROOT__/PackageFrameworks/Leaf.framework/Leaf"]) == [:])
    #expect(try capture(["DYLD_IMAGE_SUFFIX": "_debug"]) == [:])
    #expect(try capture(["DYLD_VERSIONED_FRAMEWORK_PATH": "__TESTROOT__/PackageFrameworks"]) == [:])
    var failure = ""
    var shadowNames = ["Testing.framework", "testing.framework", "AE.framework"]
    let sdk = try query(["--sdk", "macosx", "--show-sdk-path"])
    let appKit = try String(contentsOfFile: sdk + "/System/Library/Frameworks/AppKit.framework/AppKit.tbd", encoding: .utf8)
    if appKit.contains("UIKit.framework/") { shadowNames.append("UIKit.framework") }
    for name in shadowNames {
        let shadow = packages.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: shadow, withIntermediateDirectories: false)
        #expect(try capture(failures: { _, value in failure = value }) == [:])
        #expect(failure.contains(name))
        try FileManager.default.removeItem(at: shadow)
    }
    let second = products.appendingPathComponent("Other")
    try FileManager.default.createDirectory(at: second, withIntermediateDirectories: false)
    try FileManager.default.copyItem(at: packages.appendingPathComponent("Middle.framework"), to: second.appendingPathComponent("Middle.framework"))
    #expect(try capture(["DYLD_FRAMEWORK_PATH": "__TESTROOT__/Other:__TESTROOT__/PackageFrameworks"], failures: { _, value in failure = value }) == [:])
    #expect(failure.contains("ambiguous") && failure.contains("Middle.framework"))
    let leaf = packages.appendingPathComponent("Leaf.framework/" + binaryPrefix + "Leaf")
    let original = try Data(contentsOf: leaf)
    try Data().write(to: leaf)
    #expect(try capture(failures: { _, value in failure = value }) == [:])
    #expect(failure.contains("Leaf.framework/" + binaryPrefix + "Leaf"))
    try FileManager.default.removeItem(at: leaf)
    #expect(try capture() == [:])
    let outside = root.appendingPathComponent("OutsideLeaf")
    try original.write(to: outside)
    try FileManager.default.createSymbolicLink(at: leaf, withDestinationURL: outside)
    #expect(try capture() == [:])
    try FileManager.default.removeItem(at: leaf)
    try Data(contentsOf: packages.appendingPathComponent("Middle.framework/" + binaryPrefix + "Middle")).write(to: leaf)
    #expect(try capture(failures: { _, value in failure = value }) == [:])
    #expect(failure.contains("install name"))
    try original.write(to: leaf)
    try framework("Leaf", source: "import Testing\npublic func leaf() -> Int { 3 }\n@Test func packageRegistration() {}\n@Test func extraRegistration() {}")
    let extra = try #require(capture()?["Fixture"])
    #expect(extra.records.count == 3)
    var graph = DependencyGraph()
    XcodeCompilerGraph.resolveDispatch(&graph, tables: [:], linkedTestingRecords: ["Fixture": extra])
    #expect(graph.swiftTestingFactoriesByTarget?["Fixture"] == nil)
    #expect(graph.swiftTestingProcessFailures?["Fixture"]?.contains("registration") == true)
    // A constructor in a transitive framework can register or load arbitrary code.
    let startup = root.appendingPathComponent("Startup.c"), object = root.appendingPathComponent("Startup.o")
    try Data("int started; __attribute__((constructor)) static void start(void) { started = 1; }".utf8).write(to: startup)
    _ = try query(["clang", "-c", startup.path, "-o", object.path])
    try framework("Leaf", source: "public func leaf() -> Int { 3 }", extra: [object.path])
    #expect(try capture(failures: { _, value in failure = value }) == [:])
    #expect(failure.contains("startup") && failure.contains("Leaf.framework/" + binaryPrefix + "Leaf"))
    try Data("""
        #include <unistd.h>
        static pid_t replacement(void) { return 1; }
        __attribute__((used, section("__DATA,__interpose")))
        static const struct { const void *replacement, *original; } hooks[] = {
            { (const void *)replacement, (const void *)getpid }
        };
        """.utf8).write(to: startup)
    _ = try query(["clang", "-c", startup.path, "-o", object.path])
    try framework("Leaf", source: "public func leaf() -> Int { 3 }", extra: [object.path])
    #expect(try capture(failures: { _, value in failure = value }) == [:])
    #expect(failure.contains("startup") && failure.contains("Leaf.framework/" + binaryPrefix + "Leaf"))
    try framework("Leaf", source: "import Darwin\npublic func leaf() -> Int { _ = dlopen(\"plugin.dylib\", RTLD_NOW); return 3 }")
    #expect(try capture(failures: { _, value in failure = value }) == [:])
    #expect(failure.contains("dynamic loading"))
}

@Test func platformFrameworkNamesIncludeStubInstallNamesAndReexports() {
    let stub = """
        --- !tapi-tbd
        install-name: /System/Library/Frameworks/Public.framework/Public
        reexported-libraries:
          - libraries: [ '/System/Library/PrivateFrameworks/Hidden.framework/Hidden', '@rpath/Other.framework/Other' ]
        exports: [ _public_symbol ]
        """
    #expect(LinkedTestingImageClosure.frameworkNames(inStub: stub) == ["Public.framework", "Hidden.framework", "Other.framework"])
}

@Test func linkedProcessFailureSurvivesCompactArchives() throws {
    var snapshot = XcodeTestGraph(targets: [], tests: [])
    var graph = DependencyGraph()
    graph.swiftTestingProcessInventoryVersion = LinkedTestingRecords.inventoryVersion
    graph.swiftTestingProcessFailures = ["Tests": "Uncaptured linked Swift Testing registration: missing"]
    snapshot.dependencies = graph
    let restored = try GraphArchive.decode(GraphArchive.encode(snapshot))
    #expect(restored.dependencies?.swiftTestingProcessFailures == graph.swiftTestingProcessFailures)
}
