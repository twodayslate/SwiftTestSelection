// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Testing
import XCUIAutomation

struct Session: TestTrait, SuiteTrait, TestScoping {
    var isRecursive: Bool { true }
    func provideScope(for test: Test, testCase: Test.Case?,
                      performing run: @Sendable () async throws -> Void) async throws {
        guard testCase != nil else { return try await run() }
        try await withCleanup(run)
    }
    @MainActor private func withCleanup(_ run: @Sendable () async throws -> Void) async throws {
        let app = XCUIApplication(bundleIdentifier: "org.example.SwiftTestSelection.ImpactDemo")
        defer {
            app.terminate()
            #expect(app.wait(for: .notRunning, timeout: 5))
        }
        app.launch()
        try #require(app.wait(for: .runningForeground, timeout: 5))
        try await run()
    }
}

struct Portrait: TestTrait, SuiteTrait, TestScoping {
    var isRecursive: Bool { true }
    func provideScope(for test: Test, testCase: Test.Case?,
                      performing run: @Sendable () async throws -> Void) async throws {
        guard testCase != nil else { return try await run() }
        try await withCleanup(run)
    }
    @MainActor private func withCleanup(_ run: @Sendable () async throws -> Void) async throws {
        defer {
            XCUIDevice.shared.orientation = .portrait
            #expect(XCUIDevice.shared.orientation == .portrait)
        }
        try await run()
    }
}
