// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

@Test(arguments: ["var value: String { \"head\" }", "var value: String { get { \"head\" } }",
                  "static var value: String { \"head\" }", "var value: String { get async throws { \"head\" } }"])
func computedGetterSeparatesOnlyItsExecutableBody(member: String) throws {
    let before = "struct Subject { " + member + " }"
    let after = before.replacingOccurrences(of: "\"head\"", with: "\"base\"")
    let old = try #require(SwiftSourceSnapshot.parse(before, path: "Getter.swift", module: "Core").units.first { $0.kind == "computedGetter" })
    let new = try #require(SwiftSourceSnapshot.parse(after, path: "Getter.swift", module: "Core").units.first { $0.kind == "computedGetter" })
    #expect(old.key == new.key)
    #expect(old.fingerprint != new.fingerprint)
    #expect(old.isExecutableBody && old.headOnlyBodySupported == true)
    for source in [before.replacingOccurrences(of: ": String", with: ": Substring"),
                   before.replacingOccurrences(of: "var value", with: "var other"),
                   before.replacingOccurrences(of: "var value", with: "private var value")] {
        let changed = try #require(SwiftSourceSnapshot.parse(source, path: "Getter.swift", module: "Core").units.first { $0.kind == "computedGetter" })
        #expect(changed.key != old.key)
    }
}

@Test(arguments: ["var value { \"head\" }", "var value: some Equatable { \"head\" }",
                  "@Wrapper var value: String { \"head\" }", "var value: String { get { \"head\" } set {} }",
                  "var value: String { _read { yield \"head\" } }", "var value: String { #makeValue() }",
                  "var first: String { \"head\" }, second: String { \"head\" }"])
func unsupportedComputedGetterKeepsItsDeclarationBoundary(member: String) {
    #expect(!SwiftSourceSnapshot.parse("struct Subject { " + member + " }", path: "Getter.swift", module: "Core")
        .units.contains { $0.kind == "computedGetter" })
}

@Test(arguments: ["var value: String { \"head\" }", "protocol Subject { var value: String { get } }",
                  "@Observable class Subject { var value: String { \"head\" } }",
                  "@MainActor struct Subject { var value: String { \"head\" } }",
                  "@Wrapper struct Outer { struct Subject { var value: String { \"head\" } } }"])
func unprovedComputedGetterOwnershipKeepsItsDeclarationBoundary(source: String) {
    #expect(!SwiftSourceSnapshot.parse(source, path: "Getter.swift", module: "Core")
        .units.contains { $0.kind == "computedGetter" })
}

@Test(arguments: [false, true])
func compiledComputedGetterRetainsCurrentAndHistoricalSharedObservers(removedEffect: Bool) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("getter-effects-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let compiler = try CommandRunner.run("xcrun", ["--find", "swiftc"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let plugins = URL(fileURLWithPath: compiler).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lib/swift/host/plugins/testing")
    let template = """
    import Testing
    nonisolated(unsafe) var shared = false
    private func previousValue() -> String { shared = true; return "base" }
    struct Subject { var value: String { BODY } }
    struct Cases {
        @Test func reader() { let _ = Subject().value }
        @Test func observer() { #expect(!shared) }
        @Test func unrelated() { let _ = 1 }
    }
    """
    let source = template.replacingOccurrences(of: "BODY", with: removedEffect ? "return \"head\"" : "return previousValue()")
    let previous = template.replacingOccurrences(of: "BODY", with: removedEffect ? "return previousValue()" : "return \"head\"")
    let tests = ["UI/Cases/reader()", "UI/Cases/observer()", "UI/Cases/unrelated()"]
    let head = try boundaryGraph(["Cases.swift": source], tests: tests, root: root,
        compilerArguments: ["-plugin-path", plugins.path], allowTestDiagnostics: true, compiler: compiler)
    for payload in [try GraphArchive.encode(head), try JSONEncoder().encode(head)] {
        let saved = try GraphArchive.decode(payload)
        let base = SwiftSourceSnapshot.parse(previous, path: "Cases.swift", module: "UI")
        let report = XcodeHeadOnlySelector.select(current: saved, source: .init(base: ["UI:Cases.swift": base], mappings: saved.mappings),
            changes: [.init(path: "Cases.swift")], baseRevision: "base")
        #expect(Set(tests.prefix(2)).isSubset(of: Set(report.selectedTests)), "\(report.diagnostics.map(\.message))")
    }
}
