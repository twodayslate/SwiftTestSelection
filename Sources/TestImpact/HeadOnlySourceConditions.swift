// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

/// Direct Swift source inputs can be compared using native Git syntax without
/// inventing historical compiler edges. This is additive ownership only: it
/// never waives a runtime fallback or supplies a cross-process UI boundary.
struct HeadOnlySourceConditions {
    var knownPaths: Set<String>
    var semanticPaths: Set<String>
    var failure: String?
    var fileInputs: FileInputConditionContext? = nil
    var fileInputFailure: String? = nil

    func evaluate(_ condition: UIFeatureMappings.Condition) -> UIConditionResult {
        do { try condition.validate() }
        catch { return .init(operation: condition.operation, status: .unresolved, changes: [], children: [], reason: String(describing: error)) }
        switch condition {
        case .all(let items), .any(let items):
            let children = items.map(evaluate)
            let status: UIConditionResult.Status
            if children.contains(where: { $0.status == .unresolved }) { status = .unresolved }
            else if case .all = condition { status = children.allSatisfy { $0.status == .matched } ? .matched : .notMatched }
            else { status = children.contains { $0.status == .matched } ? .matched : .notMatched }
            return .init(operation: condition.operation, status: status, changes: [], children: children)
        case .fileChanged(let pattern):
            return fileInputs?.evaluate(pattern) ?? .init(operation: "fileChanged", pattern: pattern, status: .unresolved,
                changes: [], children: [], reason: fileInputFailure ?? "Missing verified retained Git file inputs")
        case .symbolChanged(let pattern):
            return .init(operation: condition.operation, pattern: pattern, status: .unresolved, changes: [], children: [],
                         reason: "Head-only symbol conditions require historical compiler bindings")
        case .sourceChanged(let pattern):
            let resolved = knownPaths.contains { UIFeatureMappings.matches($0, pattern: pattern) }
            let changed = semanticPaths.filter { UIFeatureMappings.matches($0, pattern: pattern) }.sorted()
            let reason = failure ?? (resolved ? nil : "No verified Swift source input matches this pattern")
            return .init(operation: condition.operation, pattern: pattern,
                         status: reason != nil ? .unresolved : changed.isEmpty ? .notMatched : .matched,
                         changes: changed, children: [], reason: reason)
        }
    }
}
