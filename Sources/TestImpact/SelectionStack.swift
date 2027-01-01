// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

/// Native syntax and registration comparisons may be called by an embedding
/// client's small cooperative worker stack. Keep synchronous analysis off that
/// stack; no test execution, graph data, or selection policy crosses this API.
enum SelectionStack {
    private final class Outcome: @unchecked Sendable {
        // Published before the semaphore signal and read only after its wait.
        var report: ImpactReport?
    }

    static func run(_ operation: @escaping @Sendable () -> ImpactReport) -> ImpactReport {
        if Thread.isMainThread || Thread.current.stackSize >= 8 * 1024 * 1024 { return operation() }
        let outcome = Outcome(), completed = DispatchSemaphore(value: 0)
        let worker = Thread {
            outcome.report = operation()
            completed.signal()
        }
        worker.name = "SwiftTestSelection comparison"
        worker.stackSize = 64 * 1024 * 1024
        worker.start()
        completed.wait()
        // Thread completion always publishes one report. Do not substitute an
        // empty or full selection if this internal invariant ever changes.
        guard let report = outcome.report else { preconditionFailure("Comparison completed without a report") }
        return report
    }
}
