// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

/// Authenticate only Swift 5.6's lazy, constant-name SDK symbol lookups.
/// This grants neither callback ownership nor a shared-state isolation proof.
struct LinkedSwift56Lookups {
    var sites = Set<UInt64>()
    var protected = Set<String>()
    var definitions = Set<String>()
    private var archiveDefinitions = Set<String>()
    private var archive: String?
    private var members = Set<String>()

    func acceptsReference(_ line: String, from path: String) -> Bool {
        guard path == archive, line.hasPrefix(path + ":"),
              let member = line.dropFirst(path.count + 1).split(separator: ":", maxSplits: 1).first else { return false }
        return members.contains(String(member)) && line.contains("(undefined)")
    }

    func acceptsDefinition(_ symbol: String, from path: String) -> Bool {
        path == archive && archiveDefinitions.contains(symbol)
    }

    private struct Instruction {
        let address: UInt64
        let text: String
    }
    private struct Function {
        let name: String
        var code: [Instruction]
    }
    private static func functions(_ text: String, keeping names: Set<String>? = nil) -> [Function] {
        var result: [Function] = []
        var sawLabel = false, keep = false
        LinkedImageText.lines(text) { bytes in
            // The SDK object itself needs a complete scan. In a final image,
            // only functions with an SDK link-map owner can satisfy the proof.
            // Always visit potential labels, including duplicates, so a local
            // label cannot extend the body of the previous function.
            guard keep || bytes.last == 58 else { return }
            let line = String(decoding: bytes, as: UTF8.self)
            let fields = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            if sawLabel, fields.count == 2, fields[0].hasSuffix(":"),
               let address = UInt64(fields[0].dropLast(), radix: 16) {
                guard keep else { return }
                result[result.count - 1].code.append(.init(address: address,
                    text: fields[1].split(whereSeparator: \.isWhitespace).joined(separator: " ")))
            } else if !line.hasPrefix(" "), line.hasSuffix(":"), !line.contains("/"), !line.contains(" ") {
                let name = String(line.dropLast())
                sawLabel = true
                keep = names?.contains(name) ?? true
                if keep { result.append(.init(name: name, code: [])) }
            }
        }
        return result
    }

    private static func body(_ code: [Instruction]) -> Bool {
        guard code.count == 12, let first = code.first,
              code.enumerated().allSatisfy({ first.address <= UInt64.max - UInt64($0.offset * 4) &&
                  $0.element.address == first.address + UInt64($0.offset * 4) }) else { return false }
        let fixed = [0: "stp x20, x19, [sp, #-0x20]!", 1: "stp x29, x30, [sp, #0x10]",
                     2: "add x29, sp, #0x10", 3: "mov x19, x0", 6: "mov x0, #-0x2",
                     8: "str x0, [x19]", 9: "ldp x29, x30, [sp, #0x10]",
                     10: "ldp x20, x19, [sp], #0x20", 11: "ret"]
        return fixed.allSatisfy { code[$0.key].text == $0.value }
    }

    static func inspect(image: URL, toolchain: String, sdk: String, objects: [String: String], map: String,
                        files: [String: String], disassembly: String) throws -> Self {
        func reject(_ reason: String) -> ImpactError { ImpactError("Swift 5.6 runtime lookup proof: " + reason) }
        let archiveNames = Set(objects.values.compactMap { value -> String? in
            guard let end = value.range(of: "libswiftCompatibility56.a(") else { return nil }
            return String(value[..<end.lowerBound]) + "libswiftCompatibility56.a"
        })
        guard !archiveNames.isEmpty else { return .init() }
        let platforms = ["iPhoneSimulator": "iphonesimulator", "MacOSX": "macosx",
                         "AppleTVSimulator": "appletvsimulator", "WatchSimulator": "watchsimulator",
                         "XRSimulator": "xrsimulator"]
        let selected = platforms.first { sdk.contains("/Platforms/" + $0.key + ".platform/Developer/SDKs/" + $0.key) }
        guard let platform = selected?.value, archiveNames.count == 1, let archive = archiveNames.first,
              archive == toolchain + "/usr/lib/swift/" + platform + "/libswiftCompatibility56.a",
              PackageClangInputs.regular(archive), let digest = files[archive],
              try ArtifactFiles.digest(URL(fileURLWithPath: archive)) == digest else {
            throw reject("missing or substituted selected-toolchain archive")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("swift56-lookups-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        func query(_ args: [String]) throws -> String { try CommandRunner.run("xcrun", args, at: directory, waitForTerminationSignal: true).text }
        let thin = directory.appendingPathComponent("Runtime.a")
        let architectures = try query(["lipo", "-archs", archive]).split(whereSeparator: \.isWhitespace)
        guard architectures.contains("arm64"), Set(architectures).isSubset(of: ["arm64", "x86_64"]) else {
            throw reject("unsupported archive architecture")
        }
        if architectures.count == 1 { try Data(contentsOf: URL(fileURLWithPath: archive)).write(to: thin) }
        else { _ = try query(["lipo", archive, "-thin", "arm64", "-output", thin.path]) }
        let allowed: [String: Set<String>] = [
            "TaskStatus.cpp.o": ["swift_task_escalate"],
            "Actor.cpp.o": ["_Z19voucher_needs_adoptP9voucher_s"],
            "ThreadSanitizer.cpp.o": ["__tsan_acquire", "__tsan_release"],
            "Exclusivity.cpp.o": ["swift_task_enterThreadLocalContext", "swift_task_exitThreadLocalContext"]
        ]
        let allSymbols = try query(["nm", "-arch", "arm64", "-A", "-a", "-m", archive])
        var imported = Set<String>(), defined = Set<String>(), lookupMembers = Set<String>()
        for line in allSymbols.components(separatedBy: "\n") where line.hasPrefix(archive + ":") {
            guard let name = line.split(whereSeparator: \.isWhitespace).last else { continue }
            if line.contains("(undefined)") {
                imported.insert(String(name))
                if name == "_dlsym" {
                    guard let member = line.dropFirst(archive.count + 1).split(separator: ":", maxSplits: 1).first,
                          allowed[String(member)] != nil else { throw reject("unsupported archive lookup member") }
                    lookupMembers.insert(String(member))
                }
            } else if !line.contains("non-external"), line.contains(" external ") {
                // Local outlined routines and literal labels have independent
                // identities in each object. Their spelling cannot interpose
                // a runtime symbol in another input or image.
                defined.insert(String(name))
            }
        }
        guard !lookupMembers.isEmpty else { throw reject("missing SDK lookup operands") }
        let symbolPattern = try NSRegularExpression(pattern: #"^(0x[0-9A-Fa-f]+)\s+(0x[0-9A-Fa-f]+)\s+\[\s*([0-9]+)\]\s+(\S+)\s*$"#,
                                                     options: .anchorsMatchLines)
        var ranges: [String: [(UInt64, UInt64, String)]] = [:]
        for match in symbolPattern.matches(in: map, range: NSRange(map.startIndex..., in: map)) {
            let fields = (1...4).compactMap { Range(match.range(at: $0), in: map).map { String(map[$0]) } }
            guard fields.count == 4, let address = UInt64(fields[0].dropFirst(2), radix: 16),
                  let size = UInt64(fields[1].dropFirst(2), radix: 16) else { throw reject("invalid final symbol range") }
            ranges[fields[3], default: []].append((address, size, fields[2]))
        }
        let memberIDs = Set(objects.compactMap { id, path in
            path.hasPrefix(archive + "(") ? id : nil
        })
        let names = Set(ranges.compactMap { name, entries in
            entries.contains { memberIDs.contains($0.2) } ? name : nil
        })
        let final = functions(disassembly, keeping: names)
        var proof = Self()
        proof.archive = archive
        proof.members = lookupMembers
        proof.protected = imported.union(defined)
        proof.archiveDefinitions = defined
        for (name, entries) in ranges where defined.contains(name) {
            // A project object must not replace a weak SDK runtime definition.
            guard entries.count == 1, let owner = entries.first,
                  objects[owner.2]?.hasPrefix(archive + "(") == true else {
                throw reject("interposed SDK definition " + name)
            }
            proof.definitions.insert(name)
        }
        for member in lookupMembers.sorted() {
            let object = directory.appendingPathComponent(member)
            let bytes = try CommandRunner.run("/usr/bin/ar", ["-p", thin.path, member], at: directory, waitForTerminationSignal: true).stdout
            guard !bytes.isEmpty else { throw reject("missing SDK object " + member) }
            try bytes.write(to: object)
            let assembly = try query(["llvm-objdump", "--macho", "--disassemble", "--no-show-raw-insn", object.path])
            let symbols = try query(["nm", "-a", "-m", object.path])
            let strings = try query(["llvm-objdump", "--macho", "--section=__cstring", object.path])
            var stringAddresses: [String: UInt64] = [:], names: [UInt64: String] = [:]
            for line in symbols.components(separatedBy: "\n") where line.contains("(__TEXT,__cstring)") {
                let fields = line.split(whereSeparator: \.isWhitespace)
                if let first = fields.first, let address = UInt64(first, radix: 16), let name = fields.last {
                    stringAddresses[String(name)] = address
                }
            }
            for line in strings.components(separatedBy: "\n") {
                let fields = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
                if fields.count == 2, let address = UInt64(fields[0], radix: 16) { names[address] = String(fields[1]).trimmingCharacters(in: .whitespaces) }
            }
            var objectSites = Set<UInt64>(), foundNames = Set<String>()
            for function in functions(assembly) where function.code.contains(where: { $0.text.contains("_dlsym") }) {
                let name = function.name, code = function.code
                guard body(code), code[4].text.hasPrefix("adrp x1, "), code[4].text.hasSuffix("@PAGE"),
                      code[7].text == "bl _dlsym" else { throw reject("unsupported SDK lookup body in " + member) }
                let constant = String(code[4].text.dropFirst("adrp x1, ".count).dropLast("@PAGE".count))
                guard code[5].text == "add x1, x1, " + constant + "@PAGEOFF",
                      let address = stringAddresses[constant], let lookup = names[address],
                      allowed[member]?.contains(lookup) == true else { throw reject("unknown SDK lookup name in " + member) }
                objectSites.insert(code[7].address)
                foundNames.insert(lookup)
                guard let entries = ranges[name] else { continue } // Dead-stripped SDK routine.
                guard entries.count == 1, let entry = entries.first, entry.1 == 48,
                      entry.0 <= UInt64.max - entry.1,
                      objects[entry.2] == archive + "(" + member + ")" else {
                    throw reject("final SDK lookup range/owner mismatch for " + name)
                }
                let candidates = final.filter { $0.name == name && $0.code.first?.address == entry.0 }
                guard candidates.count == 1, let function = candidates.first else {
                    throw reject("missing or ambiguous final SDK lookup symbol " + name)
                }
                // Linker alignment may follow a routine before the next label.
                // Inspect exactly its authenticated map range. The enclosing
                // proof checks every final lookup call, including outside it.
                let linked = function.code.filter { $0.address < entry.0 + entry.1 }
                guard body(linked), linked.first?.address == entry.0,
                      linked[4].text.range(of: #"^adrp x1, -?[0-9]+ ; 0x[0-9a-fA-F]+$"#, options: .regularExpression) != nil,
                      linked[5].text.hasPrefix("add x1, x1, #0x"),
                      linked[5].text.hasSuffix("; literal pool for: \"" + lookup + "\""),
                      linked[7].text.range(of: #"^bl 0x[0-9a-fA-F]+ ; symbol stub for: _dlsym$"#, options: .regularExpression) != nil else {
                    throw reject("final SDK lookup body/owner mismatch for " + name)
                }
                proof.sites.insert(linked[7].address)
                proof.protected.insert("_" + lookup)
            }
            guard foundNames == allowed[member] else { throw reject("incomplete SDK lookup inventory in " + member) }
            let relocations = try query(["llvm-objdump", "--macho", "--reloc", object.path])
            var relocationsSeen = Set<UInt64>()
            for line in relocations.components(separatedBy: "\n") where line.split(whereSeparator: \.isWhitespace).last == "_dlsym" {
                let fields = line.split(whereSeparator: \.isWhitespace)
                guard fields.count == 7, fields[1...5] == ["True", "long", "True", "BR26", "False"],
                      let address = UInt64(fields[0], radix: 16), relocationsSeen.insert(address).inserted else {
                    throw reject("escaped or unsupported SDK lookup relocation")
                }
            }
            guard relocationsSeen == objectSites else { throw reject("unaccounted SDK lookup reference in " + member) }
        }
        guard try ArtifactFiles.digest(URL(fileURLWithPath: archive)) == digest else { throw reject("SDK archive changed during inspection") }
        return proof
    }
}

