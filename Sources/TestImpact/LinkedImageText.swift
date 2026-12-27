// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

/// LLVM listings can be hundreds of MB. Walk the same LF-delimited lines
/// as components(separatedBy: "\n") without allocating every instruction.
enum LinkedImageText {
    static func lines(_ text: String, _ visit: (UnsafeBufferPointer<UInt8>.SubSequence) throws -> Void) rethrows {
        var value = text
        try value.withUTF8 { bytes in
            var start = 0
            for i in bytes.indices where bytes[i] == 10 {
                try visit(bytes[start..<i])
                start = i + 1
            }
            try visit(bytes[start...])
        }
    }

    /// Keep every occurrence, including malformed instructions, duplicate
    /// addresses and labels. Validation of each caller happens separately.
    static func loaderReferences(_ text: String) -> (symbols: [String], opens: [String]) {
        var symbols: [String] = [], opens: [String] = []
        lines(text) { bytes in
            guard bytes.contains(95) else { return } // Both spellings include "_".
            let line = String(decoding: bytes, as: UTF8.self)
            if line.contains("_dlsym") { symbols.append(line) }
            if line.contains("_dlopen") { opens.append(line) }
        }
        return (symbols, opens)
    }

    /// nm -A repeats the full path to the object on every line. Only its
    /// last field names the symbol. Preserve the Unicode whitespace rules.
    static func symbol(_ line: String) -> Substring? {
        guard let end = line.lastIndex(where: { !$0.isWhitespace }) else { return nil }
        let trimmed = line[...end]
        if let separator = trimmed.lastIndex(where: \.isWhitespace) {
            return trimmed[trimmed.index(after: separator)...]
        }
        return trimmed
    }
}
