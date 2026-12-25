// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

/// These ld inputs are embedded metadata, not native objects. Require a data
/// envelope before omitting their map entries from code-symbol inspection;
/// a renamed Mach-O/archive must never acquire that omission.
enum LinkedEntitlementSections {
    static func isMetadata(_ data: Data, section: String) -> Bool {
        guard !data.isEmpty, data.count <= 4 * 1024 * 1024 else { return false }
        if section == "__entitlements" {
            return (try? PropertyListSerialization.propertyList(from: data, format: nil)) is [String: Any]
        }
        guard section == "__ents_der" else { return false }
        let bytes = Array(data)
        // Legacy SET and current application-tagged entitlement documents.
        // This checks the canonical outer DER envelope, not entitlement grants.
        guard bytes.count >= 2, [0x31, 0x70].contains(bytes[0]) else { return false }
        if bytes[1] < 0x80 { return Int(bytes[1]) == bytes.count - 2 }
        let count = Int(bytes[1] & 0x7f)
        guard (1...4).contains(count), bytes.count >= 2 + count, bytes[2] != 0 else { return false }
        var length = 0
        for byte in bytes[2..<(2 + count)] {
            let shifted = length.multipliedReportingOverflow(by: 256)
            let next = shifted.partialValue.addingReportingOverflow(Int(byte))
            guard !shifted.overflow, !next.overflow else { return false }
            length = next.partialValue
        }
        return length >= 0x80 && length == bytes.count - 2 - count
    }
}
