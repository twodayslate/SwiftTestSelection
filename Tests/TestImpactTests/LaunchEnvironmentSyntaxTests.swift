// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Testing
import SwiftParser
import SwiftSyntax
@testable import TestImpact

private func launchProof(_ body: String) throws -> LaunchEnvironmentSyntax.Proof? {
    let tree = Parser.parse(source: "func test() {\n" + body + "\n}")
    #expect(!tree.hasError)
    let function = try #require(tree.statements.first?.item.as(FunctionDeclSyntax.self))
    let block = try #require(function.body)
    return LaunchEnvironmentSyntax.inspect(block, key: "MODE", locations: .init(fileName: "Tests.swift", tree: tree), path: "Tests.swift")
}

@Test func launchEnvironmentProofPreservesEveryRelaunch() throws {
    let body = """
    let app = XCUIApplication.make(initialTab: .settings)
    app.launchEnvironment["MODE"] = "settings"
    app.launch()
    let theme = app.buttons["theme"]
    #expect(theme.exists)
    for _ in 0..<3 { app.swipeUp() }
    app.terminate()
    app.launchEnvironment["RESET"] = "0"
    app.launch()
    """
    let proof = try #require(try launchProof(body))
    #expect(proof.launches.count == 2)
    #expect(Set(proof.launches.values) == ["settings"])
    let changed = try #require(try launchProof(body.replacingOccurrences(of: "app.launchEnvironment[\"RESET\"] = \"0\"", with: "app.launchEnvironment[\"MODE\"] = \"other\"")))
    #expect(Set(changed.launches.values) == ["settings", "other"])
}

@Test(arguments: [
    "let app = XCUIApplication(); app.launch()",
    "let app = XCUIApplication(); app.launch(); app.launchEnvironment[\"MODE\"] = \"settings\"",
    "let app = XCUIApplication(); if enabled { app.launchEnvironment[\"MODE\"] = \"settings\" }; app.launch()",
    "let app = XCUIApplication(); app.launchEnvironment[\"MODE\"] = \"settings\"; if enabled { app.launch() }",
    "let app = XCUIApplication(); app.launchEnvironment[\"MODE\"] = optionalMode; app.launch()",
    "let app = XCUIApplication(); if enabled { app.launchEnvironment[\"MODE\"] = nil }; app.launch()",
    "let app = XCUIApplication(); app.launchEnvironment = [\"MODE\": \"settings\"]; app.launch()",
    "let app = XCUIApplication(); app.launchEnvironment[dynamicKey] = \"settings\"; app.launch()",
    "let app = XCUIApplication(); let alias = app; app.launchEnvironment[\"MODE\"] = \"settings\"; alias.launch()",
    "var app = XCUIApplication(); app.launchEnvironment[\"MODE\"] = \"settings\"; app.launch()",
    "let app = XCUIApplication(); app.launchEnvironment[\"MODE\"] = \"settings\"; let later = app.launch; later()",
    "let app = XCUIApplication(); app.launchEnvironment[\"MODE\"] = \"settings\"; let other = XCUIApplication(); other.launchEnvironment[\"MODE\"] = \"other\"; app.launch()",
    "let app = XCUIApplication(); app.launchEnvironment[\"MODE\"] = \"settings\"; shared = app; app.launch()",
    "let app = XCUIApplication(); app.launchEnvironment[\"MODE\"] = \"settings\"; register(app); app.launch()",
    "let app = XCUIApplication(); app.launchEnvironment[\"MODE\"] = \"settings\"; app.perform(selector); app.launch()",
]) func launchEnvironmentUnknownOrUnsupportedPathsRefuseProof(_ body: String) throws {
    #expect(try launchProof(body) == nil)
}

@Test func launchEnvironmentExplicitRemovalPreservesAbsentAndLiteralSessions() throws {
    let removed = try #require(try launchProof("""
        let app = XCUIApplication()
        app.launchEnvironment["MODE"] = "settings"
        app.launchEnvironment["MODE"] = nil
        app.launch()
        """))
    #expect(Array(removed.launches.values) == [.absent])
    let relaunched = try #require(try launchProof("""
        let app = XCUIApplication()
        app.launchEnvironment["MODE"] = nil
        app.launch()
        app.terminate()
        app.launchEnvironment["MODE"] = "settings"
        app.launch()
        app.terminate()
        app.launchEnvironment["MODE"] = nil
        app.launch()
        """))
    #expect(relaunched.launches.count == 3)
    #expect(Set(relaunched.launches.values) == [.absent, .text("settings")])
    #expect(LaunchEnvironmentValue.absent.compilerValue == .none)
    #expect(LaunchEnvironmentValue.text("").compilerValue == .some(.text("")))
    #expect(LaunchEnvironmentValue.absent.key != LaunchEnvironmentValue.text("absent").key)
}

@Test func immutableEnvironmentInputRequiresTheEntireLookupShape() {
    let valid = "enum Configuration { static let mode = ProcessInfo.processInfo.environment[\"MODE\"] }"
    #expect(LaunchEnvironmentSyntax.immutableInput(Parser.parse(source: valid), declaration: "Configuration.mode", key: "MODE"))
    for invalid in [valid.replacingOccurrences(of: "let mode", with: "var mode"),
                    valid.replacingOccurrences(of: "MODE", with: "OTHER"),
                    valid.replacingOccurrences(of: "ProcessInfo.processInfo", with: "customInfo"),
                    valid.replacingOccurrences(of: "static let", with: "@Wrapper static var"),
                    valid + valid,
                    valid.replacingOccurrences(of: "= ProcessInfo", with: ": String? = ProcessInfo")] {
        #expect(!LaunchEnvironmentSyntax.immutableInput(Parser.parse(source: invalid), declaration: "Configuration.mode", key: "MODE"))
    }
}
