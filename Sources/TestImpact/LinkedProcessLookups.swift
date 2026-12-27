// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

/// dlopen(nil, ...) obtains the current process handle; it does not add an
/// image. Authenticate every relocation and final caller before closing only
/// that loader boundary. This grants no purity to dlsym's result, its eventual
/// invocation, eager initialization or runtime callback effects.
struct LinkedProcessLookups {
    var openSites = Set<UInt64>()
    var symbolSites = Set<UInt64>()
    private var objects = Set<String>()

    var protected: Set<String> { openSites.isEmpty ? [] : ["_dlopen", "_dlsym"] }

    func acceptsReference(_ line: String, from path: String) -> Bool {
        objects.contains(path) && line.hasPrefix(path + ":") && line.contains("(undefined)")
    }

    private struct Instruction {
        var address: UInt64
        var text: String
    }
    private struct Function {
        var name: String
        var code: [Instruction] = []
    }

    private static func functions(_ text: String) -> [Function] {
        var result: [Function] = []
        for line in text.components(separatedBy: "\n") {
            let fields = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            if fields.count == 2, fields[0].hasSuffix(":"),
               let address = UInt64(fields[0].dropLast(), radix: 16), !result.isEmpty {
                result[result.count - 1].code.append(.init(address: address,
                    text: fields[1].split(whereSeparator: \.isWhitespace).joined(separator: " ")))
            } else if !line.hasPrefix(" "), line.hasSuffix(":"), !line.contains("/"), !line.contains(" ") {
                result.append(.init(name: String(line.dropLast())))
            }
        }
        return result
    }

    private static func directTargets(in code: [Instruction]) -> Set<UInt64> {
        Set(code.compactMap { instruction in
            let words = instruction.text.split(whereSeparator: \.isWhitespace)
            guard let operation = words.first,
                  operation == "b" || operation == "bl" || operation.hasPrefix("b.") ||
                    ["cbz", "cbnz", "tbz", "tbnz"].contains(operation),
                  let raw = words.dropFirst().first(where: { $0.hasPrefix("0x") }) else { return nil }
            return UInt64(raw.trimmingCharacters(in: CharacterSet(charactersIn: ",")).dropFirst(2), radix: 16)
        })
    }

    private static func nilHandle(at index: Int, in code: [Instruction], incoming: Set<UInt64>) -> Bool {
        guard index >= 2 else { return false }
        let first = code[index - 2], second = code[index - 1], call = code[index]
        guard first.address <= UInt64.max - 8, second.address == first.address + 4,
              call.address == first.address + 8,
              !incoming.contains(second.address), !incoming.contains(call.address),
              ["mov x0, #0x0", "mov w0, #0x0", "mov x0, xzr", "mov w0, wzr"].contains(first.text),
              ["mov w1, #0x0", "mov x1, #0x0", "mov w1, wzr", "mov x1, xzr",
               "mov w1, #0x1", "mov w1, #0x2", "mov x1, #0x1", "mov x1, #0x2"].contains(second.text) else { return false }
        // Darwin defaults to RTLD_LAZY when neither binding flag is set.
        // This still requires the independently proven nil image operand.
        // A direct branch into the flags or call would bypass the nil operand.
        // Unknown/control-flow lowering remains conservative.
        for instruction in code {
            let words = instruction.text.split(whereSeparator: \.isWhitespace)
            guard let operation = words.first else { return false }
            if ["br", "braa", "brab", "braaz", "brabz"].contains(operation) { return false }
        }
        return true
    }

    static func inspect(image: URL, objects: [String: String], map: String,
                        files: [String: String], disassembly: String, symbolInventories: [String: String]) throws -> Self {
        func reject(_ reason: String) -> ImpactError { ImpactError("Process-handle lookup proof: " + reason) }
        // Most images have SDK lookups only. Check every object inventory
        // first. The full instruction and incoming-branch index is required
        // only if an object actually imports dlopen. The enclosing proof
        // still inspects all final callers and every loader reference.
        let candidates = try Set(objects.values).sorted().filter { path in
            guard path.hasSuffix(".o") else { return false }
            guard let symbols = symbolInventories[path] else { throw reject("missing object symbol inventory " + path) }
            return symbols.contains("_dlopen") && symbols.components(separatedBy: "\n").contains {
                $0.contains("(undefined)") && $0.split(whereSeparator: \.isWhitespace).last == "_dlopen"
            }
        }
        guard !candidates.isEmpty else { return Self() }
        let final = functions(disassembly)
        let finalIncoming = directTargets(in: final.flatMap(\.code))
        let expression = try NSRegularExpression(pattern: #"^(0x[0-9A-Fa-f]+)\s+(0x[0-9A-Fa-f]+)\s+\[\s*([0-9]+)\]\s+([^\s]+)\s*$"#, options: .anchorsMatchLines)
        struct Owner { var address: UInt64; var size: UInt64; var object: String; var name: String }
        let owners: [Owner] = expression.matches(in: map, range: NSRange(map.startIndex..., in: map)).compactMap { match in
            let values = (1...4).compactMap { Range(match.range(at: $0), in: map).map { String(map[$0]) } }
            guard values.count == 4, let address = UInt64(values[0].dropFirst(2), radix: 16),
                  let size = UInt64(values[1].dropFirst(2), radix: 16), size > 0,
                  address <= UInt64.max - size, let object = objects[values[2]] else { return nil }
            return Owner(address: address, size: size, object: object, name: values[3])
        }
        var result = Self()
        for path in candidates {
            let file = URL(fileURLWithPath: path)
            guard PackageClangInputs.regular(path), let digest = files[path], try ArtifactFiles.digest(file) == digest else {
                throw reject("missing or substituted object " + path)
            }
            let assembly = try CommandRunner.run("xcrun", ["llvm-objdump", "--macho", "--arch=arm64", "--disassemble", "--no-show-raw-insn", path], at: image.deletingLastPathComponent()).text
            let relocation = try CommandRunner.run("xcrun", ["llvm-objdump", "--macho", "--arch=arm64", "--reloc", path], at: image.deletingLastPathComponent()).text
            var sites: [String: Set<UInt64>] = ["_dlopen": [], "_dlsym": []]
            var relocations: [String: Set<UInt64>] = ["_dlopen": [], "_dlsym": []]
            var textSection = false
            for line in relocation.components(separatedBy: "\n") {
                if line.hasPrefix("Relocation information ") { textSection = line.hasPrefix("Relocation information (__TEXT,__text) ") }
                let fields = line.split(whereSeparator: \.isWhitespace)
                guard let symbol = fields.last, sites[String(symbol)] != nil else { continue }
                guard textSection, fields.count == 7, fields[1...5] == ["True", "long", "True", "BR26", "False"],
                      let address = UInt64(fields[0], radix: 16), relocations[String(symbol), default: []].insert(address).inserted else {
                    throw reject("unverified loader relocation in " + path + ": " + line)
                }
            }
            let native = functions(assembly)
            let incoming = directTargets(in: native.flatMap(\.code))
            for function in native {
                // A standalone symbol-lookup thunk can be addressed or passed
                // elsewhere by Swift without taking the C function's address.
                // Keep that escape outside this bounded same-caller contract.
                let opensProcess = function.code.enumerated().contains { index, instruction in
                    instruction.text == "bl _dlopen" && nilHandle(at: index, in: function.code, incoming: incoming)
                }
                for (index, instruction) in function.code.enumerated() {
                    let symbol = ["_dlopen", "_dlsym"].first { instruction.text.contains($0) }
                    guard let symbol else { continue }
                    guard instruction.text == "bl " + symbol,
                          symbol != "_dlopen" || nilHandle(at: index, in: function.code, incoming: incoming),
                          symbol != "_dlsym" || opensProcess,
                          let first = function.code.first else { throw reject("non-nil, indirect or unverified process lookup in " + function.name) }
                    let matches = owners.filter { $0.object == path && $0.name == function.name }
                    guard matches.count == 1, let owner = matches.first,
                          instruction.address >= first.address,
                          instruction.address - first.address < owner.size,
                          let linked = final.first(where: { $0.name == owner.name && $0.code.first?.address == owner.address }) else {
                        throw reject("missing or ambiguous final caller ownership for " + function.name)
                    }
                    let offset = instruction.address - first.address
                    guard owner.address <= UInt64.max - offset else { throw reject("overflowed final caller address") }
                    let address = owner.address + offset
                    guard let linkedIndex = linked.code.firstIndex(where: { $0.address == address }),
                          linked.code[linkedIndex].text.range(of: "^bl 0x[0-9a-fA-F]+ ; symbol stub for: " + symbol + "$", options: .regularExpression) != nil,
                          symbol != "_dlopen" || nilHandle(at: linkedIndex, in: linked.code, incoming: finalIncoming) else {
                        throw reject("mismatched final process lookup in " + function.name)
                    }
                    sites[symbol, default: []].insert(instruction.address)
                    if symbol == "_dlopen" { result.openSites.insert(address) }
                    else { result.symbolSites.insert(address) }
                }
            }
            guard sites["_dlopen"]?.isEmpty == false, sites == relocations else { throw reject("unaccounted loader references in " + path) }
            result.objects.insert(path)
        }
        return result
    }
}
