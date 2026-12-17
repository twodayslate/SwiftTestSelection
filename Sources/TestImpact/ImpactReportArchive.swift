// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// A report and all independent scopes share one evidence table. Keep the
/// ordinary Codable model as the metadata so new fields survive by default.
public enum ImpactReportArchive {
    private static let magic = Data("STIREPORT1\n".utf8)
    private struct Envelope: Codable {
        var report: ImpactReport
        var lists: [[String]] = []
        var regions: [[SourceRegion]] = []
        var references: [Int] = []
    }

    // Swift String equality folds canonical equivalents. Never substitute
    // different UTF-8 bytes, even in a path or mangled name.
    private struct Pool<T: Hashable> {
        var indices: [[T]: Int] = [:]
        var values: [[T]] = []
        mutating func intern(_ value: [T], identical: (T, T) -> Bool) -> Int {
            if let index = indices[value] {
                let prior = values[index]
                let shared = prior.withUnsafeBufferPointer { lhs in
                    value.withUnsafeBufferPointer { rhs in lhs.baseAddress == rhs.baseAddress && lhs.count == rhs.count }
                }
                if shared || prior.elementsEqual(value, by: identical) { return index }
            }
            indices[value] = values.count
            values.append(value)
            return values.count - 1
        }
    }

    // One traversal defines both packing and unpacking order for this version.
    private static func visit(_ report: inout ImpactReport, strings: (inout [String]) throws -> Void, reason: (inout String) throws -> Void,
                              regions: (inout [SourceRegion]) throws -> Void) rethrows {
        for i in report.diagnostics.indices {
            try strings(&report.diagnostics[i].tests)
            guard var proof = report.diagnostics[i].fallback else { continue }
            try strings(&proof.changedSymbols)
            try regions(&proof.changedRegions)
            try strings(&proof.path)
            try strings(&proof.validationFailures)
            try strings(&proof.uncertaintyOnlyTests)
            try strings(&proof.overlappingPositiveTests)
            if proof.incompleteTestRoots != nil { try strings(&proof.incompleteTestRoots!) }
            report.diagnostics[i].fallback = proof
        }
        for i in report.explanations.indices {
            try reason(&report.explanations[i].reason)
            try strings(&report.explanations[i].path)
        }
        if var scopes = report.selectionScopes {
            for i in scopes.indices { try visit(&scopes[i].report, strings: strings, reason: reason, regions: regions) }
            report.selectionScopes = scopes
        }
    }

    public static func encode(_ input: ImpactReport) throws -> Data {
        var report = input, lists = Pool<String>(), regions = Pool<SourceRegion>(), refs = [Int]()
        visit(&report) { list in
            refs.append(lists.intern(list) { $0.utf8.elementsEqual($1.utf8) })
            list = []
        } reason: { reason in
            refs.append(lists.intern([reason]) { $0.utf8.elementsEqual($1.utf8) })
            reason = ""
        } regions: { list in
            refs.append(regions.intern(list) { $0 == $1 && $0.path.utf8.elementsEqual($1.path.utf8) })
            list = []
        }
        let payload = try JSONEncoder().encode(Envelope(report: report, lists: lists.values, regions: regions.values, references: refs))
        return magic + Data(XcodeGraphCache.digest(payload).utf8) + payload
    }

    public static func decode(_ data: Data) throws -> ImpactReport {
        guard data.starts(with: magic) else { return try JSONDecoder().decode(ImpactReport.self, from: data) }
        let payload = data.dropFirst(magic.count + 64)
        guard data.dropFirst(magic.count).prefix(64).elementsEqual(XcodeGraphCache.digest(payload).utf8) else {
            throw ImpactError("Report archive checksum mismatch")
        }
        let envelope = try JSONDecoder().decode(Envelope.self, from: payload)
        var report = envelope.report, refs = envelope.references.makeIterator()
        func resolve<T>(_ value: inout [T], from table: [[T]]) throws {
            guard value.isEmpty, let index = refs.next(), table.indices.contains(index) else {
                throw ImpactError("Invalid report evidence reference")
            }
            value = table[index]
        }
        try visit(&report) { try resolve(&$0, from: envelope.lists) } reason: { reason in
            var list: [String] = []
            try resolve(&list, from: envelope.lists)
            guard reason.isEmpty, list.count == 1 else { throw ImpactError("Invalid explanation reference") }
            reason = list[0]
        } regions: { try resolve(&$0, from: envelope.regions) }
        guard refs.next() == nil else { throw ImpactError("Unexpected report evidence references") }
        return report
    }
}
