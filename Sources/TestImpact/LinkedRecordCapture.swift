// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Linked-image inspection reads the sealed build, independent of captured
/// primaries. Publish its complete result before resolving any discovery roots.
/// Only the producer writes the outcome. All reads join its dispatch group.
final class LinkedRecordCapture: @unchecked Sendable {
    struct Outcome: Sendable {
        var records: [String: LinkedTestingRecords.Inventory]?
        var failures: [String: String] = [:]
        var seconds = 0.0
    }

    private let group = DispatchGroup()
    private var outcome = Outcome()

    init(overlap: Bool, inspect: @escaping @Sendable () -> Outcome) {
        let work: @Sendable () -> Void = { [self] in
            let start = Date()
            outcome = inspect()
            outcome.seconds = Date().timeIntervalSince(start)
        }
        if overlap {
            DispatchQueue.global(qos: .userInitiated).async(group: group, execute: work)
        } else {
            work()
        }
    }

    /// Reserve one slot while inspection is running. The parser snapshots
    /// the available budget once per module and never waits for another slot.
    func parserWorkers(_ limit: Int) -> Int {
        group.wait(timeout: .now()) == .success ? limit : max(1, limit - 1)
    }

    func finish() -> Outcome {
        group.wait()
        return outcome
    }
}
