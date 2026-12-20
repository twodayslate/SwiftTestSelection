// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing

@Suite(IsolatedStore())
struct Recovery {
    @Test func first() async throws {
        let store = try #require(CaseStore.current)
        store.makePreferences().set(1, forKey: "count")
        #expect(store.makePreferences().integer(forKey: "count") == 1)
    }

    @Test func second() async throws {
        let store = try #require(CaseStore.current)
        store.makePreferences().set(2, forKey: "count")
        #expect(store.makePreferences().integer(forKey: "count") == 2)
    }
}
