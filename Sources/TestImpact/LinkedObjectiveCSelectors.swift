// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

/// Resolve relative Objective-C method names through the linked selector
/// reference. A Swift implementation name alone cannot rule out @objc aliases
/// such as +initialize. Unsupported image/relocation layouts remain unknown.
struct LinkedObjectiveCSelectors {
    private struct Section {
        let name: String
        let address: UInt64
        let size: UInt64
        let offset: Int
    }
    private let data: Data
    private let sections: [Section]
    private let selectorTargets: [UInt64: UInt64]

    init?(image: URL, layout: String) {
        guard let bytes = try? Data(contentsOf: image), bytes.count >= 32,
              Array(bytes.prefix(4)) == [0xcf, 0xfa, 0xed, 0xfe] else { return nil }
        let fields = layout.split(separator: "\n").map { $0.split(whereSeparator: \.isWhitespace) }
        var result: [Section] = []
        for i in fields.indices where fields[i].first == "sectname" {
            guard fields[i].count == 2, i + 5 < fields.count,
                  fields[i + 1].first == "segname", fields[i + 1].count == 2,
                  fields[i + 2].first == "addr", fields[i + 2].count == 2,
                  fields[i + 3].first == "size", fields[i + 3].count == 2,
                  fields[i + 4].first == "offset", fields[i + 4].count == 2,
                  fields[i + 2][1].hasPrefix("0x"), fields[i + 3][1].hasPrefix("0x"),
                  let address = UInt64(fields[i + 2][1].dropFirst(2), radix: 16),
                  let size = UInt64(fields[i + 3][1].dropFirst(2), radix: 16),
                  let offset = Int(fields[i + 4][1]), offset >= 0 else { return nil }
            result.append(Section(name: String(fields[i][1]), address: address, size: size, offset: offset))
        }
        // Current linkers encode chained fixups in the stored pointer. Ask the
        // platform's Mach-O decoder for the rebase target instead of masking
        // bits and accidentally accepting a bind, authenticated or future form.
        guard !result.isEmpty,
              let fixups = try? CommandRunner.run("xcrun", ["dyld_info", "-fixups", image.path],
                at: image.deletingLastPathComponent()).text else { return nil }
        var targets: [UInt64: UInt64] = [:]
        for line in fixups.split(separator: "\n") {
            let row = line.split(whereSeparator: \.isWhitespace)
            guard row.count > 1, row[1] == "__objc_selrefs" else { continue }
            guard row.count == 5, row[3] == "rebase", row[2].hasPrefix("0x"), row[4].hasPrefix("0x"),
                  let address = UInt64(row[2].dropFirst(2), radix: 16),
                  let pointer = UInt64(row[4].dropFirst(2), radix: 16), targets[address] == nil else { return nil }
            targets[address] = pointer
        }
        data = bytes
        sections = result
        selectorTargets = targets
    }

    private func position(_ address: UInt64, in name: String, length: Int) -> Int? {
        guard length > 0 else { return nil }
        let matches = sections.filter { $0.name == name && address >= $0.address && address - $0.address < $0.size }
        guard matches.count == 1, let section = matches.first,
              UInt64(length) <= section.size - (address - section.address),
              let delta = Int(exactly: address - section.address) else { return nil }
        let (offset, overflow) = section.offset.addingReportingOverflow(delta)
        guard !overflow, offset >= 0, offset <= data.count, length <= data.count - offset else { return nil }
        return offset
    }

    func selector(atReference address: UInt64) -> String? {
        guard position(address, in: "__objc_selrefs", length: 8) != nil,
              let pointer = selectorTargets[address] else { return nil }
        guard let start = position(pointer, in: "__objc_methname", length: 1) else { return nil }
        var value: [UInt8] = []
        for i in 0..<256 {
            let (address, overflow) = pointer.addingReportingOverflow(UInt64(i))
            guard !overflow, let at = position(address, in: "__objc_methname", length: 1), at >= start, at - start == i else { return nil }
            let byte = data[at]
            if byte == 0 { return value.isEmpty ? nil : String(bytes: value, encoding: .utf8) }
            guard byte >= 0x21 && byte <= 0x7e else { return nil }
            value.append(byte)
        }
        return nil
    }

    func urlProtocolMethods(_ fields: [[Substring]], identity: String, names: [String: String]) -> Bool {
        guard let start = fields.firstIndex(where: { $0.first == "baseMethods" }),
              let end = fields[start...].firstIndex(where: { $0.first == "baseProtocols" }) else { return false }
        let table = Array(fields[start..<end])
        guard table.count >= 3, table[1] == ["entsize", "12", "(relative)"],
              table[2].count == 2, table[2][0] == "count", let count = Int(table[2][1]),
              count > 0, count <= 2, table.count == 3 + count * 3 else { return false }
        let allowed = [
            "canInitWithRequest:": ("@objc static " + identity + ".canInit(with: Foundation.URLRequest) -> Swift.Bool", "B24@0:8@16"),
            "canonicalRequestForRequest:": ("@objc static " + identity + ".canonicalRequest(for: Foundation.URLRequest) -> Foundation.URLRequest", "@24@0:8@16"),
        ]
        var found = Set<String>()
        for i in 0..<count {
            let name = table[3 + i * 3], type = table[4 + i * 3], implementation = table[5 + i * 3]
            guard name.count == 3, name[0] == "name", name[2].hasPrefix("(0x"), name[2].hasSuffix(")"),
                  let address = UInt64(name[2].dropFirst(3).dropLast(), radix: 16),
                  let selector = selector(atReference: address), let expected = allowed[selector],
                  found.insert(selector).inserted,
                  type.count == 4, type[0] == "types", type[3] == Substring(expected.1),
                  implementation.count == 4, implementation[0] == "imp",
                  names[String(implementation[3])] == expected.0 else { return false }
        }
        return true
    }
}
