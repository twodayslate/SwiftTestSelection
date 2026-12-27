// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

extension String {
    /// Scan ordinary SIL once instead of allocating all suffixes for each
    /// metadata delimiter. Callers that interpret literals must still check
    /// whether a quote precedes the delimiter. Generic types often contain τ.
    /// Fall back only when a delimiter abuts a possible Unicode grapheme edge.
    func asciiSILInstructionPrefix(keepingLocations: Bool = false) -> String? {
        var line = self
        return line.withUTF8 { bytes in
            for i in bytes.indices {
                let end: Int
                switch bytes[i] {
                case UInt8(ascii: ",") where !keepingLocations:
                    if bytes[i...].starts(with: ", loc ".utf8) { end = i + 6 }
                    else if bytes[i...].starts(with: ", scope ".utf8) { end = i + 8 }
                    else { continue }
                case UInt8(ascii: " "):
                    guard bytes[i...].starts(with: " // ".utf8) else { continue }
                    end = i + 4
                default: continue
                }
                if i > 0, bytes[i - 1] >= 128 { return nil }
                if end < bytes.count, bytes[end] >= 128 { return nil }
                return String(decoding: bytes[..<i], as: UTF8.self)
            }
            return self
        }
    }

    func silInstructionPrefix() -> String {
        asciiSILInstructionPrefix() ?? components(separatedBy: ", loc ")[0]
            .components(separatedBy: ", scope ")[0].components(separatedBy: " // ")[0]
    }

    /// Fast path for the compiler's ordinary absolute ASCII locations. The
    /// first marker must start at a word boundary and contain a complete
    /// path, line and column. Never step over an earlier malformed candidate.
    /// Escapes, unfamiliar forms and overflow go to the full expression.
    func simpleSILLocation() -> (path: String, line: Int)? {
        var text = self
        return text.withUTF8 { bytes in
            for i in bytes.indices where bytes[i] == UInt8(ascii: "l") {
                guard bytes[i...].starts(with: "loc ".utf8) else { continue }
                guard i > 0, bytes[i - 1] == UInt8(ascii: " "),
                      bytes[i...].starts(with: "loc \"/".utf8) else { return nil }
                let path = i + 5
                var end = path
                while end < bytes.count, bytes[end] != UInt8(ascii: "\"") {
                    guard bytes[end] < 128, bytes[end] != UInt8(ascii: "\\") else { return nil }
                    end += 1
                }
                guard bytes[end...].starts(with: "\":".utf8) else { return nil }
                let start = end + 2
                var colon = start
                while colon < bytes.count, (48...57).contains(bytes[colon]) { colon += 1 }
                guard colon > start, bytes.count - colon >= 2,
                      bytes[colon] == UInt8(ascii: ":"), (48...57).contains(bytes[colon + 1]),
                      let number = Int(String(decoding: bytes[start..<colon], as: UTF8.self)), number > 0 else { return nil }
                return (String(decoding: bytes[path..<end], as: UTF8.self), number)
            }
            return nil
        }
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
