// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Diagnostic only, with an independent lifetime per collection or verification.
/// Worker times can overlap. No object IDs, file names or command lines are emitted.
final class CompilerInputProfile: @unchecked Sendable {
    private struct Counter {
        var calls = 0
        var ids = Set<String>()
        var seconds = 0.0
    }
    private let lock = NSLock()
    private var counters: [String: Counter] = [:]
    private let start = ContinuousClock.now

    static func enabled() -> CompilerInputProfile? {
        ProcessInfo.processInfo.environment["IMPACT_PROFILE_BINDINGS"] == "1" ? CompilerInputProfile() : nil
    }

    func record(_ operation: String, id: String? = nil, since: ContinuousClock.Instant? = nil) {
        let elapsed = since?.duration(to: .now).components
        lock.withLock {
            counters[operation, default: Counter()].calls += 1
            if let id { counters[operation, default: Counter()].ids.insert(id) }
            if let elapsed {
                counters[operation, default: Counter()].seconds += Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
            }
        }
    }

    func summary(_ phase: String) -> String {
        let elapsed = start.duration(to: .now).components
        let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
        return lock.withLock {
            let fields = counters.sorted { $0.key < $1.key }.map { key, value in
                let unique = value.ids.isEmpty ? "" : "/\(value.ids.count)"
                let duration = value.seconds == 0 ? "" : String(format: "@%.3fs", value.seconds)
                return "\(key)=\(value.calls)\(unique)\(duration)"
            }.joined(separator: " ")
            return String(format: "Compiler inputs %@ %.3fs ", phase, seconds) + fields
        }
    }

    func report(_ phase: String) {
        FileHandle.standardError.write(Data((summary(phase) + "\n").utf8))
    }
}
