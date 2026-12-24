// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Testing
import XCUIAutomation

@MainActor
@Suite struct Journeys {
    @Test func settings() throws {
        let app = XCUIApplication()
        app.launchEnvironment["MODE"] = "settings"
        app.launch()
        defer { app.terminate() }
        try #require(app.staticTexts["welcome"].waitForExistence(timeout: 5))
        #expect(app.staticTexts["welcome"].label == "settings")
    }

    @Test func notes() throws {
        let app = XCUIApplication()
        app.launchEnvironment["MODE"] = "notes"
        app.launch()
        defer { app.terminate() }
        try #require(app.staticTexts["welcome"].waitForExistence(timeout: 5))
        #expect(app.staticTexts["welcome"].label == "other")
    }

    @Test func relaunch() throws {
        let app = XCUIApplication()
        app.launchEnvironment["MODE"] = "settings"
        app.launch()
        defer { app.terminate() }
        try #require(app.staticTexts["welcome"].waitForExistence(timeout: 5))
        #expect(app.staticTexts["welcome"].label == "settings")
        app.terminate()
        app.launchEnvironment["MODE"] = "notes"
        app.launch()
        try #require(app.staticTexts["welcome"].waitForExistence(timeout: 5))
        #expect(app.staticTexts["welcome"].label == "other")
    }

    @Test func unknown() throws {
        let app = XCUIApplication()
        app.launch()
        defer { app.terminate() }
        try #require(app.staticTexts["welcome"].waitForExistence(timeout: 5))
        #expect(["settings", "other"].contains(app.staticTexts["welcome"].label))
    }
}
