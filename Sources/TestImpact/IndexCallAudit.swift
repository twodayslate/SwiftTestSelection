// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import CompilerIndex
import Foundation

/// A direct-call index in shadow mode. Swift USRs can suggest a mangled
/// symbol but do not prove its lowering, especially for accessors, thunks
/// and specialized versions. Admit only exact edges in the compiler graph.
final class IndexCallAudit {
    typealias Edges = [String: Set<String>]
    private final class Unit { var edges: Edges = [:] }
    private var indexed: Edges = [:]
    private var units = 0
    private var attempted = 0
    private(set) var seconds = 0.0

    func read(file: URL, module: String, compiler: URL, store: String, output: String) {
        attempted += 1
        let start = Date()
        defer { seconds += Date().timeIntervalSince(start) }
        let unit = Unit()
        let library = compiler.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lib/libIndexStore.dylib")
        let ok = sts_read_calls(library.path, store, output, module, file.path, Unmanaged.passUnretained(unit).toOpaque()) {
            context, caller, callerLength, callee, calleeLength in
            guard let context, let caller, let callee else { return }
            func symbol(_ bytes: UnsafePointer<CChar>, _ length: UInt) -> String? {
                guard let count = Int(exactly: length), count > 2, bytes[0] == 115, bytes[1] == 58,
                      let name = String(bytes: UnsafeRawBufferPointer(start: bytes + 2, count: count - 2), encoding: .utf8) else { return nil }
                return "$s" + name
            }
            guard let source = symbol(caller, callerLength), let target = symbol(callee, calleeLength) else { return }
            Unmanaged<Unit>.fromOpaque(context).takeUnretainedValue().edges[source, default: []].insert(target)
        }
        guard ok else { return }
        units += 1
        indexed.merge(unit.edges) { $0.union($1) }
    }

    struct Comparison {
        var direct = 0
        var fallback = 0
        var unconfirmed = 0
        var missedReferences = 0
        var matchedReferences = 0
        var exactCallers = 0
        var partialCallers = 0
    }

    /// Compare the full outgoing set for every vertex before selection.
    /// Do not let an indexed edge alter even tie-breaking on dependency paths.
    static func compare(_ indexed: Edges, to graph: DependencyGraph) -> Comparison {
        var result = Comparison()
        result.unconfirmed = indexed.values.reduce(0) { $0 + $1.count }
        for (id, function) in graph.functions {
            let edges = function.dependencies
            let candidates = indexed[id] ?? []
            // Measure how many explicit references an index-first walk
            // would lose even if it retained *all* independent SIL evidence.
            if let references = function.compilerReferences, let additional = function.independentDependencies {
                let replaceable = edges.intersection(references).subtracting(additional)
                let shared = replaceable.intersection(candidates).count
                result.matchedReferences += shared
                result.missedReferences += replaceable.count - shared
            }
            guard !candidates.isEmpty else { result.fallback += edges.count; continue }
            let direct = candidates.intersection(edges)
            if candidates == edges { result.exactCallers += 1 }
            else { result.partialCallers += 1 }
            result.direct += direct.count
            result.unconfirmed -= direct.count
            result.fallback += edges.count - direct.count
        }
        return result
    }

    func report(_ graph: DependencyGraph) -> String {
        let result = Self.compare(indexed, to: graph)
        return "Shadow direct-call index: \(units)/\(attempted) units, \(result.direct) matched edges, " +
            "\(result.fallback) compiler-only edges, \(result.unconfirmed) unconfirmed index edges, " +
            "\(result.exactCallers) exact callers, \(result.partialCallers) mixed callers, " +
            "\(result.matchedReferences) explicit references covered, \(result.missedReferences) missing, " +
            String(format: "%.2f s reading units", seconds)
    }
}
