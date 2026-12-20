// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing

// Only the fault-injection package compiles this file. Its copies of the
// providers use these deterministic doubles for setup failures and UI events.
private enum Exit: Sendable, CaseIterable {
    case normal, setup, throwing, cancelled
}
private enum Failure: Error { case setup, body }

enum FileManager {
    @TaskLocal static var fail = false
    static let `default` = Manager()
    struct Manager: Sendable {
        var temporaryDirectory: URL { Foundation.FileManager.default.temporaryDirectory }
        func createDirectory(at url: URL, withIntermediateDirectories: Bool) throws {
            if FileManager.fail { throw Failure.setup }
            try Foundation.FileManager.default.createDirectory(at: url, withIntermediateDirectories: withIntermediateDirectories)
        }
        func removeItem(at url: URL) throws { try Foundation.FileManager.default.removeItem(at: url) }
        func fileExists(atPath path: String) -> Bool { Foundation.FileManager.default.fileExists(atPath: path) }
    }
}

@MainActor final class XCUIDevice {
    enum Orientation { case landscape, portrait }
    static let shared = XCUIDevice()
    var orientation = Orientation.landscape
}

@MainActor final class XCUIApplication {
    enum State { case runningForeground, notRunning }
    static var fail = false
    static var events: [String] = []
    init(bundleIdentifier: String) {
        #expect(bundleIdentifier == "org.example.SwiftTestSelection.ImpactDemo")
    }
    func launch() { Self.events.append("launch") }
    func terminate() { Self.events.append("terminate") }
    func wait(for state: State, timeout: Double) -> Bool {
        Self.events.append(state == .notRunning ? "stopped" : "ready")
        return state == .notRunning || !Self.fail
    }
}

private actor Observation {
    var directory: URL?
    func record(_ url: URL) { directory = url }
}

private func finish(_ exit: Exit) throws {
    if exit == .throwing { throw Failure.body }
    if exit == .cancelled {
        withUnsafeCurrentTask { $0?.cancel() }
        try Task.checkCancellation()
    }
}

@Test(arguments: Exit.allCases)
private func caseExits(_ exit: Exit) async throws {
    let test = try #require(Test.current)
    let testCase = try #require(Test.Case.current)
    let observation = Observation()
    let task = Task {
        try await FileManager.$fail.withValue(exit == .setup) {
            try await IsolatedStore().provideScope(for: test, testCase: testCase) {
                let store = try #require(CaseStore.current)
                await observation.record(store.directory)
                let file = store.directory.appendingPathComponent("journal")
                try Data([42]).write(to: file)
                store.makePreferences().set(42, forKey: "count")
                try await withThrowingTaskGroup(of: Void.self) { group in
                    for _ in 0..<2 {
                        group.addTask {
                            let inherited = try #require(CaseStore.current)
                            #expect(inherited.directory == store.directory)
                            #expect(try Data(contentsOf: inherited.directory.appendingPathComponent("journal")) == Data([42]))
                            #expect(inherited.makePreferences().integer(forKey: "count") == 42)
                        }
                    }
                    try await group.waitForAll()
                }
                try finish(exit)
            }
        }
    }
    do {
        try await task.value
        #expect(exit == .normal)
    } catch Failure.setup { #expect(exit == .setup) }
      catch Failure.body { #expect(exit == .throwing) }
      catch is CancellationError { #expect(exit == .cancelled) }
    #expect(CaseStore.current == nil)
    let recorded = await observation.directory
    if exit == .setup { #expect(recorded == nil); return }
    let directory = try #require(recorded)
    let suite = directory.lastPathComponent
    #expect(!FileManager.default.fileExists(atPath: directory.path))
    #expect(UserDefaults(suiteName: suite)?.persistentDomain(forName: suite)?.isEmpty != false)
}

@MainActor @Test
private func uiExits() async throws {
    let test = try #require(Test.current)
    let testCase = try #require(Test.Case.current)
    for exit in Exit.allCases {
        XCUIApplication.fail = exit == .setup
        XCUIApplication.events = []
        XCUIDevice.shared.orientation = .landscape
        let operation: @Sendable () async throws -> Void = {
            try await Portrait().provideScope(for: test, testCase: testCase) {
                try await Session().provideScope(for: test, testCase: testCase) {
                    await MainActor.run { XCUIApplication.events.append("body") }
                    try finish(exit)
                }
            }
        }
        if exit == .setup {
            await withKnownIssue("Injected foreground wait failure") { try await operation() }
            #expect(XCUIApplication.events == ["launch", "ready", "terminate", "stopped"])
        } else {
            do {
                try await Task { try await operation() }.value
                #expect(exit == .normal)
            } catch Failure.body { #expect(exit == .throwing) }
              catch is CancellationError { #expect(exit == .cancelled) }
            #expect(XCUIApplication.events == ["launch", "ready", "body", "terminate", "stopped"])
        }
        #expect(XCUIDevice.shared.orientation == .portrait)
    }
}
