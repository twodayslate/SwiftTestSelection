// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

extension String {
    /// Scan ordinary SIL once instead of allocating all suffixes for each
    /// metadata delimiter. Callers that interpret literals must still check
    /// whether a quote precedes the delimiter. Unicode uses the original path.
    func asciiSILInstructionPrefix() -> String? {
        var line = self
        return line.withUTF8 { bytes in
            guard bytes.allSatisfy({ $0 < 128 }) else { return nil }
            for i in bytes.indices {
                switch bytes[i] {
                case UInt8(ascii: ","):
                    guard bytes[i...].starts(with: ", loc ".utf8) || bytes[i...].starts(with: ", scope ".utf8) else { continue }
                case UInt8(ascii: " "):
                    guard bytes[i...].starts(with: " // ".utf8) else { continue }
                default: continue
                }
                return String(decoding: bytes[..<i], as: UTF8.self)
            }
            return self
        }
    }

    func silInstructionPrefix() -> String {
        asciiSILInstructionPrefix() ?? components(separatedBy: ", loc ")[0]
            .components(separatedBy: ", scope ")[0].components(separatedBy: " // ")[0]
    }

    /// Match SIL keywords in contiguous UTF-8. Preserve Foundation matching
    /// at a Unicode grapheme edge as in the character-indexed scan.
    func containsASCII(_ token: StaticString) -> Bool {
        token.withUTF8Buffer { needle in
            guard let first = needle.first else { return true }
            var line = self
            return line.withUTF8 { bytes in
                guard needle.count <= bytes.count else { return false }
                for start in 0...(bytes.count - needle.count) where bytes[start] == first {
                    let end = start + needle.count
                    guard bytes[start..<end].elementsEqual(needle) else { continue }
                    if end < bytes.count, bytes[end] >= 128 {
                        return contains(String(decoding: needle, as: UTF8.self))
                    }
                    return true
                }
                return false
            }
        }
    }

    func trimmingSILWhitespace() -> String {
        var line = self
        return line.withUTF8 { bytes in
            func isSpace(_ byte: UInt8) -> Bool { byte == 32 || (9...13).contains(byte) }
            var start = 0, end = bytes.count
            while start < end, isSpace(bytes[start]) { start += 1 }
            while start < end, isSpace(bytes[end - 1]) { end -= 1 }
            guard start < end else { return "" }
            // Preserve Foundation handling of non-ASCII whitespace at either edge.
            if bytes[start] >= 128 || bytes[end - 1] >= 128 {
                return trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if start == 0, end == bytes.count { return self }
            return String(decoding: bytes[start..<end], as: UTF8.self)
        }
    }
}
