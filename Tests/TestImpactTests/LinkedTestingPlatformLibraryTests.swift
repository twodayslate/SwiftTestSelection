// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

@Test func linkedSDKTestingOverlayRequiresPlatformOwnership() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("sdk-testing-overlay-" + UUID().uuidString).resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    func query(_ arguments: [String]) throws -> String {
        try CommandRunner.run("xcrun", arguments, at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    let platform = try query(["--sdk", "macosx", "--show-sdk-platform-path"])
    let sdkImage = URL(fileURLWithPath: platform).appendingPathComponent("Developer/Library/Frameworks/_Testing_Foundation.framework/_Testing_Foundation")
    // Older selected SDKs cannot authorize an overlay they do not contain.
    guard FileManager.default.fileExists(atPath: sdkImage.path) else {
        #expect(!LinkedTestingPlatformLibrary.verified("@rpath/_Testing_Foundation.framework/Versions/A/_Testing_Foundation", platform: "1", at: root))
        return
    }
    let identities = try query(["otool", "-D", sdkImage.path]).split(separator: "\n").map(String.init).filter { !$0.hasSuffix(":") }
    let load = try #require(identities.first)
    #expect(Set(identities) == [load])
    #expect(LinkedTestingPlatformLibrary.verified(load, platform: "1", at: root))
    for invalid in ["@rpath/_Testing_NotAnSDK.framework/_Testing_NotAnSDK", load.replacingOccurrences(of: "_Testing_Foundation.framework", with: "_Testing_UIKit.framework"),
                    load.replacingOccurrences(of: "@rpath/", with: "@rpath/../"), "/tmp/" + load] {
        #expect(!LinkedTestingPlatformLibrary.verified(invalid, platform: "1", at: root))
    }
    #expect(!LinkedTestingPlatformLibrary.verified(load, platform: "unknown", at: root))
    #expect(!LinkedTestingPlatformLibrary.verified(load, platform: "7", at: root))

    let products = root.appendingPathComponent("Products"), bundle = products.appendingPathComponent("Fixture.xctest")
    try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
    let frameworks = products.appendingPathComponent("Frameworks")
    try FileManager.default.createDirectory(at: frameworks, withIntermediateDirectories: true)
    let source = root.appendingPathComponent("Fixture.swift")
    try Data("import Testing\n@Test func independent() {}\n".utf8).write(to: source)
    let compiler = try query(["--find", "swiftc"])
    let plugins = URL(fileURLWithPath: compiler).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lib/swift/host/plugins/testing")
    let image = bundle.appendingPathComponent("Fixture")
    _ = try query(["swiftc", "-module-name", "Fixture", "-parse-as-library", "-plugin-path", plugins.path,
        "-F", platform + "/Developer/Library/Frameworks", "-I", platform + "/Developer/usr/lib", "-framework", "_Testing_Foundation",
        "-Xlinker", "-bundle", source.path, "-o", image.path])
    #expect(try query(["otool", "-L", image.path]).contains(load))
    try PropertyListSerialization.data(fromPropertyList: ["CFBundleExecutable": "Fixture", "CFBundlePackageType": "BNDL"], format: .binary, options: 0)
        .write(to: bundle.appendingPathComponent("Info.plist"))
    let run = products.appendingPathComponent("Fixture.xctestrun")
    let target: [String: Any] = ["BlueprintName": "Fixture", "TestBundlePath": "__TESTROOT__/Fixture.xctest",
        "TestingEnvironmentVariables": ["DYLD_FRAMEWORK_PATH": "__TESTROOT__/Frameworks"]]
    try PropertyListSerialization.data(fromPropertyList: ["TestConfigurations": [["TestTargets": [target]]]], format: .binary, options: 0).write(to: run)
    func capture() -> (records: [String: LinkedTestingRecords.Inventory]?, failures: [String]) {
        var failures: [String] = []
        let result = LinkedTestingRecords.capture(testRun: run, products: products, diagnostic: { _, value in failures.append(value) })
        return (result, failures)
    }
    let positive = capture()
    #expect(positive.failures.isEmpty, "\(positive.failures)")
    #expect(positive.records?["Fixture"]?.records.count == 1)
    // Even a selected-SDK name in a product search directory is an override,
    // not the authenticated installed platform library.
    let shadow = frameworks.appendingPathComponent("_Testing_Foundation.framework")
    try FileManager.default.createDirectory(at: shadow, withIntermediateDirectories: true)
    let substituted = capture()
    #expect(substituted.records == [:])
    #expect(substituted.failures.contains { $0.contains("_Testing_Foundation.framework") && $0.contains("Shadowing") })
    try FileManager.default.removeItem(at: shadow)
    let bare = frameworks.appendingPathComponent("_Testing_Foundation")
    try Data().write(to: bare)
    let bareOverride = capture()
    #expect(bareOverride.records == [:])
    #expect(bareOverride.failures.contains { $0.contains("_Testing_Foundation") && $0.contains("Unknown loader product") })
    try FileManager.default.removeItem(at: bare)
    // Rpaths must receive the same shadow checks as environment search paths.
    _ = try query(["install_name_tool", "-add_rpath", "@loader_path/Frameworks", image.path])
    let embeddedShadow = bundle.appendingPathComponent("Frameworks/_Testing_Foundation.framework")
    try FileManager.default.createDirectory(at: embeddedShadow, withIntermediateDirectories: true)
    let rpathOverride = capture()
    #expect(rpathOverride.records == [:])
    #expect(rpathOverride.failures.contains { $0.contains("_Testing_Foundation.framework") && $0.contains("Shadowing") })
    try FileManager.default.removeItem(at: embeddedShadow)
    #expect(capture().records?["Fixture"]?.records.count == 1)
    _ = try query(["install_name_tool", "-change", load, "@rpath/_Testing_NotAnSDK.framework/_Testing_NotAnSDK", image.path])
    let unknown = capture()
    #expect(unknown.records == [:])
    #expect(unknown.failures.contains { $0.contains("Unverified platform Testing overlay") })
}
