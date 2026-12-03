// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import CompilerIndex
import Foundation

/// Resolves exact source tokens against the compiler unit for one primary file.
enum IndexedReferences {
    private final class References {
        let requested: Set<UInt64>
        let usr: String
        init(_ requested: Set<UInt64>, usr: String) {
            self.requested = requested
            self.usr = usr
        }
        var matches = Set<UInt64>()
        var others = Set<UInt64>()
    }

    static func matching(_ expectedUSR: String, at positions: Set<UInt64>, file: URL, module: String,
                         compiler: URL, store: String, output: String) -> Set<UInt64> {
        let refs = References(positions, usr: expectedUSR)
        let library = compiler.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lib/libIndexStore.dylib")
        let read = sts_read_index(library.path, store, output, module, file.path, Unmanaged.passUnretained(refs).toOpaque()) {
            context, line, column, usr, length, roles in
            guard let context else { return }
            let refs = Unmanaged<References>.fromOpaque(context).takeUnretainedValue()
            let point = UInt64(line) << 32 | UInt64(column)
            guard refs.requested.contains(point) else { return }
            // INDEXSTORE_SYMBOL_ROLE_REFERENCE on the exact primary-file token.
            if roles & 4 != 0, length == refs.usr.utf8.count, let usr, memcmp(usr, refs.usr, refs.usr.utf8.count) == 0 {
                refs.matches.insert(point)
            } else { refs.others.insert(point) }
        }
        return read ? refs.matches.subtracting(refs.others) : []
    }
}
