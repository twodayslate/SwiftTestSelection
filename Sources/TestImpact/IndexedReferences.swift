// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import CompilerIndex
import Foundation

/// Resolves exact source tokens against the compiler unit for one primary file.
enum IndexedReferences {
    private final class References {
        let requested: Set<UInt64>
        var matches: [UInt64: String] = [:]
        var ambiguous = Set<UInt64>()
        init(_ requested: Set<UInt64>) { self.requested = requested }
    }

    static func matching(_ expectedUSR: String, at positions: Set<UInt64>, file: URL, module: String,
                         compiler: URL, store: String, output: String) -> Set<UInt64> {
        let references = resolved(at: positions, file: file, module: module, compiler: compiler, store: store, output: output)
        return Set(references.filter { $0.value == expectedUSR }.keys)
    }

    static func resolved(at positions: Set<UInt64>, file: URL, module: String,
                         compiler: URL, store: String, output: String) -> [UInt64: String] {
        let refs = References(positions)
        let library = compiler.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lib/libIndexStore.dylib")
        let read = sts_read_index(library.path, store, output, module, file.path, Unmanaged.passUnretained(refs).toOpaque()) {
            context, line, column, usr, length, roles in
            guard let context else { return }
            let refs = Unmanaged<References>.fromOpaque(context).takeUnretainedValue()
            let point = UInt64(line) << 32 | UInt64(column)
            guard refs.requested.contains(point) else { return }
            // INDEXSTORE_SYMBOL_ROLE_REFERENCE on the exact primary-file token.
            guard roles & 4 != 0, let usr, length > 0 else { refs.ambiguous.insert(point); return }
            let bytes = UnsafeRawBufferPointer(start: usr, count: Int(length))
            let symbol = String(decoding: bytes, as: UTF8.self)
            if let previous = refs.matches[point], previous != symbol { refs.ambiguous.insert(point) }
            refs.matches[point] = symbol
        }
        return read ? refs.matches.filter { !refs.ambiguous.contains($0.key) } : [:]
    }
}
