// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

/// Keep the bodies that can own a lookup. A branch from *any* symbol can
/// bypass a nil-handle check, so its destination is always indexed.
struct LinkedProcessAssembly {
    struct Instruction {
        var address: UInt64
        var text: String
    }

    struct Function {
        var name: String
        var code: [Instruction] = []

        var usesLoader: Bool {
            code.contains { $0.text.contains("_dlopen") || $0.text.contains("_dlsym") }
        }
    }

    var functions: [Function] = []
    var incoming = Set<UInt64>()

    private enum Branch {
        case none, direct(UInt64), parse
    }

    /// LLVM's ordinary arm64 lines are space-padded hex, colon, tab,
    /// mnemonic, tab, operands. Read the common b/bl encoding directly,
    /// keeping unusual formatting and all other branch forms on the full
    /// parser. Never ignore a non-ASCII separator.
    private static func branch(_ bytes: UnsafeBufferPointer<UInt8>.SubSequence) -> Branch {
        guard let colon = bytes.firstIndex(of: 58) else { return .none }
        let rhs = bytes[(colon + 1)...]
        guard rhs.first == 9, rhs.count >= 2 else { return .parse }
        switch rhs[colon + 2] {
        case 98: break // b
        case 99, 116, 9...13, 32, 128...255: return .parse // c, t or whitespace
        default: return .none
        }
        let prefix: Int
        if rhs.starts(with: "\tb\t0x".utf8) { prefix = 5 }
        else if rhs.starts(with: "\tbl\t0x".utf8) { prefix = 6 }
        else { return .parse }
        let address = bytes[..<colon].drop(while: { $0 == 32 })
        let target = rhs.dropFirst(prefix).prefix(while: { $0 != 32 && $0 != 9 })
        guard UInt64(String(decoding: address, as: UTF8.self), radix: 16) != nil,
              let value = UInt64(String(decoding: target, as: UTF8.self), radix: 16) else { return .parse }
        return .direct(value)
    }

    init(_ listing: String, keeping names: Set<String>? = nil) {
        var sawLabel = false, keep = false
        LinkedImageText.lines(listing) { bytes in
            // Never skip a label, including duplicates and local boundaries.
            if !keep && bytes.last != 58 {
                guard sawLabel else { return }
                switch Self.branch(bytes) {
                case .none: return
                case .direct(let target): incoming.insert(target); return
                case .parse: break
                }
            }
            let line = String(decoding: bytes, as: UTF8.self)
            let fields = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            if sawLabel, fields.count == 2, fields[0].hasSuffix(":"),
               let address = UInt64(fields[0].dropLast(), radix: 16) {
                let words = fields[1].split(whereSeparator: \.isWhitespace)
                if let operation = words.first,
                   operation == "b" || operation == "bl" || operation.hasPrefix("b.") ||
                    ["cbz", "cbnz", "tbz", "tbnz"].contains(operation),
                   let raw = words.dropFirst().first(where: { $0.hasPrefix("0x") }),
                   let destination = UInt64(raw.trimmingCharacters(in: CharacterSet(charactersIn: ",")).dropFirst(2), radix: 16) {
                    incoming.insert(destination)
                }
                if keep {
                    functions[functions.count - 1].code.append(.init(address: address, text: words.joined(separator: " ")))
                }
            } else if !line.hasPrefix(" "), line.hasSuffix(":"), !line.contains("/"), !line.contains(" ") {
                let name = String(line.dropLast())
                sawLabel = true
                keep = names?.contains(name) ?? true
                if keep { functions.append(.init(name: name)) }
            }
        }
    }
}
