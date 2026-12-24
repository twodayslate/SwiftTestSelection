// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

enum Configuration {
    static let mode = ProcessInfo.processInfo.environment["MODE"]
}

@MainActor func fixtureText() -> String {
    if Configuration.mode == "settings" { return settingsText() }
    return "other"
}
