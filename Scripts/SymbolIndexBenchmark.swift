// SPDX-FileCopyrightText: 2027 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
// Standalone macOS experiment. No persistent cache or selector inputs.
// xcrun swiftc -O -whole-module-optimization Scripts/SymbolIndexBenchmark.swift Sources/TestImpact/LinkedImageText.swift -o /tmp/index-bench
// xcrun nm -arch arm64 -A -m "$object" > "$listing"
// /tmp/index-bench nm "$listing" set-first
// /tmp/index-bench nm "$listing" mapped-first
// Use "keys" instead of "nm" for LF-separated paths. Alternate the order across runs.
// The heap delta counts live malloc allocations, excluding the shared workload.
// Report the table's mapped length separately. Neither value measures peak RSS.
// The first sweep uses a new index with normal filesystem caching still enabled.
import Darwin
import Foundation

private enum InputError: Error { case usage, empty, nonASCII, tooLarge, mismatch }

// Use the production symbol extraction rules for a single object. Limit this
// bytewise prototype to ASCII so it never changes Swift Unicode equality.
private func keys(_ path: String, nm: Bool) throws -> [String] {
    let text = try String(contentsOfFile: path, encoding: .utf8)
    var keys = [String]()
    try LinkedImageText.lines(text) { bytes in
        guard !bytes.isEmpty else { return }
        let line = String(decoding: bytes, as: UTF8.self)
        let key: String
        if nm {
            guard !line.contains("(undefined)"), let name = LinkedImageText.symbol(line) else { return }
            key = String(name)
        } else { key = line }
        guard key.utf8.allSatisfy({ $0 < 128 }) else { throw InputError.nonASCII }
        keys.append(key)
    }
    guard !keys.isEmpty else { throw InputError.empty }
    return keys
}

private struct MappedKeys {
    let count: Int
    let bytes: Data

    init(_ keys: [String]) throws {
        var offsets: [UInt32] = [0], payload = Data()
        var prior: String?
        for key in keys.sorted() where key != prior {
            payload.append(contentsOf: key.utf8)
            guard let end = UInt32(exactly: payload.count) else { throw InputError.tooLarge }
            offsets.append(end)
            prior = key
        }
        count = offsets.count - 1
        var data = offsets.withUnsafeBytes { Data($0) }
        data.append(payload)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try data.write(to: file, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: file) }
        bytes = try Data(contentsOf: file, options: .alwaysMapped)
    }

    func probe(_ queries: [String]) -> [Bool] {
        bytes.withUnsafeBytes { (storage: UnsafeRawBufferPointer) in
            let base = (count + 1) * MemoryLayout<UInt32>.stride
            func offset(_ i: Int) -> Int {
                base + Int(storage.loadUnaligned(fromByteOffset: i * MemoryLayout<UInt32>.stride, as: UInt32.self))
            }
            return queries.map { query in
                var value = query
                return value.withUTF8 { key in
                    guard let start = storage.baseAddress, let name = key.baseAddress else { return false }
                    var low = 0, high = count
                    while low < high {
                        let mid = low + (high - low) / 2
                        let begin = offset(mid), end = offset(mid + 1)
                        guard begin >= base, begin < end, end <= storage.count else { return false }
                        let length = end - begin
                        let order = memcmp(start + begin, name, min(key.count, length))
                        if order == 0 && length == key.count { return true }
                        if order < 0 || (order == 0 && length < key.count) { low = mid + 1 }
                        else { high = mid }
                    }
                    return false
                }
            }
        }
    }
}

private func heapBytes() -> Int {
    var stats = malloc_statistics_t()
    malloc_zone_statistics(nil, &stats)
    return stats.size_in_use
}

private func measure<T>(_ work: () throws -> T) rethrows -> (T, Double) {
    let start = DispatchTime.now().uptimeNanoseconds
    let result = try work()
    return (result, Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
}

@main private enum Benchmark {
    static func main() {
        do { try compare() }
        catch {
            FileHandle.standardError.write(Data("Expected nm|keys FILE set-first|mapped-first. Benchmark failed (\(error)).\n".utf8))
            exit(1)
        }
    }

    static func compare() throws {
        let args = CommandLine.arguments
        guard args.count == 4, ["nm", "keys"].contains(args[1]), ["set-first", "mapped-first"].contains(args[3])
        else { throw InputError.usage }
        func read() throws -> [String] { try autoreleasepool { try keys(args[2], nm: args[1] == "nm") } }
        // Exercise every real spelling and extra misses, including common prefixes.
        let originals = try read()
        var queries = originals + stride(from: 0, to: originals.count, by: 8).map { originals[$0] + "#missing" }
        // Break nm's alphabetical locality, identically across both orders.
        var cursor = 0
        for i in queries.indices.reversed() {
            cursor = (cursor + 1723) % (i + 1)
            queries.swapAt(i, cursor)
        }
        func run(mapped: Bool) throws -> [Bool] {
            // Include the index's own key storage in the heap delta. Parse an
            // independent copy outside the timer and release it before sampling.
            let initial = heapBytes()
            var source = try read()
            guard source == originals else { throw InputError.mismatch }
            let count: Int, file: Int, build: Double, lookup: ([String]) -> [Bool]
            if mapped {
                let (index, ms) = try measure { try autoreleasepool { try MappedKeys(source) } }
                (count, file, build, lookup) = (index.count, index.bytes.count, ms, index.probe)
            } else {
                let (set, ms) = measure {
                    var names = Set<String>()
                    for name in source { names.insert(name) }
                    return names
                }
                (count, file, build, lookup) = (set.count, 0, ms, { $0.map(set.contains) })
            }
            source.removeAll()
            let heap = heapBytes() - initial
            let (results, first) = measure { lookup(queries) }
            var warm = [Double]()
            for _ in 0..<5 {
                let (values, ms) = measure { lookup(queries) }
                guard values == results else { throw InputError.mismatch }
                warm.append(ms)
            }
            print(mapped ? "mapped" : "set", "unique", count, "heapDeltaBytes", heap, "mappedBytes", file,
                  "buildMs", build, "firstMs", first, "warmMedianMs", warm.sorted()[2])
            return results
        }
        let first = try run(mapped: args[3] == "mapped-first")
        let second = try run(mapped: args[3] != "mapped-first")
        guard first == second, first.contains(true), first.contains(false) else {
            throw InputError.mismatch
        }
        print("matched", first.count, "hits", first.filter { $0 }.count)
    }
}
