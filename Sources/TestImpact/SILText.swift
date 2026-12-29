// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Streaming equivalents of the two ICU searches used to audit SIL uses.
/// Scan the entire RHS, including repeated and embedded operands. For Unicode
/// use the original expressions so word and whitespace classes stay identical.
enum SILToken {
    case value, symbol

    private static let values = try! NSRegularExpression(pattern: #"%\w+"#)
    private static let symbols = try! NSRegularExpression(pattern: #"@([^\s:]+)"#)

    func forEach(in text: String, _ visit: (String) -> Void) {
        let marker = self == .value ? UInt8(ascii: "%") : UInt8(ascii: "@")
        var line = text
        line.withUTF8 { bytes in
            guard let first = bytes.firstIndex(of: marker) else { return }
            guard bytes[first...].allSatisfy({ $0 < 128 }) else {
                let pattern = self == .value ? Self.values : Self.symbols
                let string = text as NSString
                for match in pattern.matches(in: text, range: NSRange(location: 0, length: string.length)) {
                    visit(string.substring(with: match.range(at: self == .value ? 0 : 1)))
                }
                return
            }
            var i = first
            while i < bytes.count {
                guard bytes[i] == marker else { i += 1; continue }
                let start = i
                i += 1
                while i < bytes.count {
                    let byte = bytes[i]
                    if self == .value {
                        guard (48...57).contains(byte) || (65...90).contains(byte) ||
                              (97...122).contains(byte) || byte == 95 else { break }
                    } else if byte == 58 || byte == 32 || (9...13).contains(byte) { break }
                    i += 1
                }
                guard i > start + 1 else { continue }
                let lower = self == .value ? start : start + 1
                visit(String(decoding: bytes[lower..<i], as: UTF8.self))
            }
        }
    }
}

extension String {
    /// Avoid a Foundation substring search for the common ASCII assignment.
    func silRightHandSide() -> String {
        var line = self
        return line.withUTF8 { bytes in
            guard let equal = bytes.firstIndex(of: UInt8(ascii: "=")) else { return self }
            if equal > 0, equal + 1 < bytes.count, bytes[equal - 1] == 32, bytes[equal + 1] == 32,
               equal + 2 == bytes.count || bytes[equal + 2] < 128 {
                return String(decoding: bytes[(equal + 2)...], as: UTF8.self)
            }
            return range(of: " = ").map { String(self[$0.upperBound...]) } ?? self
        }
    }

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

    /// Fast path for ordinary ASCII locations including macro pseudo-files.
    /// Return the first complete match even for a non-absolute path so the
    /// caller can reject it without accidentally accepting a later location.
    /// The first marker must start at a word boundary and contain a complete
    /// path, line and column. Never step over an earlier malformed candidate.
    /// Escapes, unfamiliar forms and overflow go to the full expression.
    func simpleSILLocation() -> (path: String, line: Int)? {
        var text = self
        return text.withUTF8 { bytes in
            for i in bytes.indices where bytes[i] == UInt8(ascii: "l") {
                guard bytes[i...].starts(with: "loc ".utf8) else { continue }
                guard i > 0, bytes[i - 1] == UInt8(ascii: " ") else { return nil }
                let path: Int
                if bytes[i...].starts(with: "loc \"".utf8) { path = i + 5 }
                else if bytes[i...].starts(with: "loc * \"".utf8) { path = i + 7 }
                else { return nil }
                var end = path
                while end < bytes.count, bytes[end] != UInt8(ascii: "\"") {
                    guard bytes[end] < 128, bytes[end] != UInt8(ascii: "\\") else { return nil }
                    end += 1
                }
                guard end > path, bytes[end...].starts(with: "\":".utf8) else { return nil }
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
            guard !needle.isEmpty, let key = needle.baseAddress else { return true }
            var line = self
            return line.withUTF8 { bytes in
                guard needle.count <= bytes.count, let base = bytes.baseAddress else { return false }
                // Most searches miss. Scan for a distinctive byte first, skipping
                // the very common " = " prefix when possible. Only search the
                // range of starts with enough bytes left for a full match.
                let offset = needle.firstIndex(where: { $0 != 32 && $0 != 61 }) ?? 0
                let anchor = base.advanced(by: offset)
                let limit = bytes.count - needle.count + 1
                var cursor = 0
                while cursor < limit,
                      let hit = memchr(anchor.advanced(by: cursor), Int32(needle[offset]), limit - cursor) {
                    let start = UnsafeRawPointer(anchor).distance(to: UnsafeRawPointer(hit))
                    cursor = start + 1
                    guard memcmp(base.advanced(by: start), key, needle.count) == 0 else { continue }
                    let end = start + needle.count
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
