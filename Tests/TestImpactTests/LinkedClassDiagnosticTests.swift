// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

@Test(arguments: [0, 35])
func linkedDiscoveryReportsEveryUnsupportedClassWithoutAcceptingThem(extraClasses: Int) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("class-audit-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = """
    import Foundation
    final class PreferencesFixture: UserDefaults, @unchecked Sendable {}
    final class FilesFixture: FileManager, @unchecked Sendable {}
    final class HookFixture: NSObject {
        @objc class func discoveryHook() {}
    }
    final class PlainFixture: NSObject {}
    """ + (0..<extraClasses).map {
        "\nfinal class ExtraFixture\($0): UserDefaults, @unchecked Sendable {}"
    }.joined()
    let file = root.appendingPathComponent("Classes.swift"), image = root.appendingPathComponent("Classes")
    try Data(source.utf8).write(to: file)
    _ = try CommandRunner.run("xcrun", ["swiftc", "-module-name", "Classes", "-emit-library", "-Xlinker", "-bundle",
        file.path, "-o", image.path], at: root)
    let layout = try CommandRunner.run("xcrun", ["otool", "-l", image.path], at: root).text
    var messages: [String] = []
    let inventory = LinkedTestingRecords.inspectImage(image, layout: layout, plainCases: [], diagnostic: { messages.append($0) })
    #expect(inventory == nil)
    let report = messages.joined(separator: "\n")
    if extraClasses == 0 {
        #expect(report.contains("PreferencesFixture"))
        #expect(report.contains("_OBJC_CLASS_$_NSUserDefaults"))
        #expect(report.contains("FilesFixture"))
        #expect(report.contains("_OBJC_CLASS_$_NSFileManager"))
        #expect(report.contains("HookFixture"))
        #expect(report.contains("discoveryHook"))
        #expect(!report.contains("failures omitted"))
    } else {
        #expect(report.contains("6 further class failures omitted"))
        #expect(report.count < 12_000)
    }
    #expect(!report.contains("PlainFixture"))
}
