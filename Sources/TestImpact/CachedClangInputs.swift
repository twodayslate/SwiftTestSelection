// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

/// Xcode's cached PCM key wraps a Swift producer command. Its include tree is
/// the complete filesystem inventory; the PCM printer lists only a subset.
struct CachedClangInputs: Sendable {
    /// Transient hand-off from the import seal to its immediately following
    /// Clang inspection. A new importer, store or verification gets no hits.
    struct Batch {
        let outputs: CASImportMap.Reader.OutputBatch
        let producers: [String: CachedClangInputs]

        func producer(_ key: String, for reader: CASImportMap.Reader) -> CachedClangInputs? {
            guard outputs.reader == reader else { return nil }
            return producers[key]
        }
    }

    let command: [String]
    let tree: String

    init(reader: CASImportMap.Reader, key: String) throws {
        reader.profile?.record("producer", id: key)
        let refs = try reader.read("--ls-node-refs", key).text.split(whereSeparator: \.isWhitespace)
        guard refs.count == 1, let root = refs.first else { throw ImpactError("Unsupported cached PCM key schema") }
        let rows = try reader.read("--ls-tree", String(root)).text.split(separator: "\n").map { $0.split(separator: " ", maxSplits: 2).map(String.init) }
        guard rows.count == 2, rows.allSatisfy({ $0.count == 3 && $0[0] == "file" }),
              Set(rows.map { $0[2] }) == ["command-line", "version"], let row = rows.first(where: { $0[2] == "command-line" }) else {
            throw ImpactError("Missing cached PCM producer command")
        }
        try self.init(commandLine: reader.blob(row[1]))
    }

    init(commandLine: Data) throws {
        guard let text = String(data: commandLine, encoding: .utf8), text.hasSuffix("\0") else {
            throw ImpactError("Missing cached PCM producer command")
        }
        // Options contain printed, quoted operands, but standalone absolute
        // input paths are stored verbatim, including spaces and quote characters.
        let command = try text.split(separator: "\0").flatMap { item in
            item.hasPrefix("/") ? [String(item)] : try XcodeSourceFileList.parse(String(item))
        }
        let indices = command.indices.filter { command[$0] == "-clang-include-tree-root" }
        // Match option spellings, including joined forms and forwarded options.
        // Paths and other operands can legitimately contain "overlay" or "remap".
        let unsupportedOptions = ["-ivfsoverlay", "-vfsoverlay", "--vfsoverlay", "-remap-file",
            "-fprofile-remapping-file", "-emit-remap-file-path", "-enable-cross-import-overlay",
            "-disable-cross-import-overlay", "-swift-module-cross-import", "-cas-plugin", "-fcas-plugin"]
        guard command.first == "-emit-pcm", command.contains("-direct-clang-cc1-module-build"),
              indices.count == 1, let i = indices.first, i + 1 < command.count, CASImportMap.valid(command[i + 1]),
              !command.contains(where: { option in unsupportedOptions.contains(where: option.hasPrefix) }) else {
            throw ImpactError("Missing or unsupported cached PCM input coverage")
        }
        self.command = command
        tree = command[i + 1]
    }

    /// Preserve multiplicity. A duplicate matching row is ambiguous even
    /// when both entries refer to the same PCM.
    struct Imports {
        private var counts: [String: [String: Int]] = [:]

        init(_ entries: [[String: Any]]) {
            for entry in entries {
                guard let path = entry["clangModulePath"] as? String,
                      let key = entry["clangModuleCacheKey"] as? String else { continue }
                let name = URL(fileURLWithPath: path).lastPathComponent
                counts[name, default: [:]][key, default: 0] += 1
            }
        }

        func hasUniqueMatch(_ file: String, key: String) -> Bool { counts[file]?[key] == 1 }
    }

    func validateIdentity(name: String, map: String, imports: Imports) throws {
        let names = command.indices.filter { command[$0] == "-module-name" }
        guard names.count == 1, let i = names.first, i + 2 < command.count, command[i + 1] == name,
              command[i + 2] == "-direct-clang-cc1-module-build", i + 3 < command.count, command[i + 3] == map else {
            throw ImpactError("Cached PCM module/map identity mismatch: " + name)
        }
        let clang = command.enumerated().compactMap { index, word in word == "-Xcc" && index + 1 < command.count ? command[index + 1] : nil }
        for index in clang.indices where clang[index] == "-fmodule-file-cache-key" {
            guard index + 2 < clang.count, imports.hasUniqueMatch(clang[index + 1], key: clang[index + 2]) else {
                throw ImpactError("Missing or ambiguous cached PCM dependency: " + name)
            }
        }
    }

    private struct FileList: Sendable {
        var notes: [String: String]
        var pending: [String: String]
    }

    private func list(reader: CASImportMap.Reader, notes: [String: String]) throws -> FileList {
        reader.profile?.record("includeTree", id: tree)
        _ = try reader.read("--validate-object", tree)
        let printer = URL(fileURLWithPath: reader.tool).deletingLastPathComponent().appendingPathComponent("clang-cas-test")
        let text = try CASReadCommand.run(printer.path, ["--cas=" + reader.store.path, "--print-include-tree", tree],
            at: reader.store).text
        let parts = text.components(separatedBy: "\nFiles:\n")
        guard parts.count == 2, parts[0].contains("\nModule Map:\n"), !parts[1].isEmpty else {
            throw ImpactError("Incomplete cached PCM input coverage: " + tree)
        }
        var result: [String: String] = [:], pending: [String: String] = [:]
        var remaining = parts[1][...]
        while !remaining.isEmpty {
            if remaining.hasPrefix("APINotes:\n") {
                let lines = remaining.split(separator: "\n", maxSplits: 2, omittingEmptySubsequences: false)
                guard lines.count == 3, CASImportMap.valid(String(lines[1])) else { throw ImpactError("Malformed cached PCM API notes") }
                let bytes = try reader.blob(String(lines[1]))
                let digest = XcodeGraphCache.digest(bytes)
                let matches = notes.filter { $0.key.hasSuffix(".apinotes") && $0.value == digest }
                guard !matches.isEmpty, let content = String(data: bytes, encoding: .utf8) else { throw ImpactError("Missing sealed PCM API notes") }
                let prefix = "APINotes:\n" + lines[1] + "\n" + content + "\n"
                guard remaining.hasPrefix(prefix) else { throw ImpactError("Mismatched cached PCM API notes") }
                // SDK and toolchain copies may have identical bytes. Seal all
                // candidate paths rather than choosing an inferred owner.
                result.merge(matches) { saved, _ in saved }
                remaining = remaining.dropFirst(prefix.count)
                continue
            }
            let end = remaining.firstIndex(of: "\n") ?? remaining.endIndex
            let line = remaining[..<end]
            remaining = end == remaining.endIndex ? remaining[end...] : remaining[remaining.index(after: end)...]
            if line.isEmpty { continue }
            guard let split = line.range(of: " llvmcas://", options: .backwards) else { throw ImpactError("Malformed cached PCM input: " + String(line)) }
            let path = String(line[..<split.lowerBound]), id = String(line[split.lowerBound...].dropFirst())
            guard path.hasPrefix("/"), result[path] == nil, pending[path] == nil else {
                throw ImpactError("Ambiguous cached PCM input: " + path)
            }
            pending[path] = id
        }
        return FileList(notes: result, pending: pending)
    }

    /// Stage at most one tree per worker. Many PCMs reference the same
    /// headers. Read each unique blob only once for this authenticated store.
    /// Failed reads cannot publish a partial inventory.
    static func files(_ producers: [String: Self], reader: CASImportMap.Reader, notes: [String: String],
                      blobs: inout [String: String]) throws -> [String: [String: String]] {
        let workers = CASImportMap.Reader.workers
        let sorted = producers.sorted { $0.key < $1.key }
        var files: [String: [String: String]] = [:]
        for start in stride(from: 0, to: sorted.count, by: workers) {
            let group = Array(sorted[start...].prefix(workers))
            let lists = try BoundedWork.map(group, workers: workers) { key, producer in
                (key, try producer.list(reader: reader, notes: notes))
            }
            let missing = Set(lists.flatMap { $0.1.pending.values }).filter { blobs[$0] == nil }.sorted()
            let digests = try BoundedWork.map(missing, workers: workers) { id in
                (id, XcodeGraphCache.digest(try reader.blob(id)))
            }
            for (id, digest) in digests { blobs[id] = digest }
            for (key, list) in lists {
                var result = list.notes
                for (path, id) in list.pending {
                    guard let digest = blobs[id] else { throw ImpactError("Missing cached PCM input: " + path) }
                    result[path] = digest
                }
                files[key] = result
            }
        }
        return files
    }
}
