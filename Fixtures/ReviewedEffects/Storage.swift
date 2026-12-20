// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing

struct CaseStore: Sendable {
    let directory: URL
    let makePreferences: @Sendable () -> UserDefaults
    @TaskLocal static var current: CaseStore?
}

struct IsolatedStore: TestTrait, SuiteTrait, TestScoping {
    var isRecursive: Bool { true }

    func provideScope(for test: Test, testCase: Test.Case?,
                      performing run: @Sendable () async throws -> Void) async throws {
        guard testCase != nil else { return try await run() }
        let id = UUID().uuidString
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer {
            UserDefaults(suiteName: id)?.removePersistentDomain(forName: id)
            #expect(UserDefaults(suiteName: id)?.persistentDomain(forName: id)?.isEmpty != false)
            try? FileManager.default.removeItem(at: directory)
            #expect(!FileManager.default.fileExists(atPath: directory.path))
        }
        let store = CaseStore(directory: directory, makePreferences: { UserDefaults(suiteName: id)! })
        try await CaseStore.$current.withValue(store) { try await run() }
    }
}
