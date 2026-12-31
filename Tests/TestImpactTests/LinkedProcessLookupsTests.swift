// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

@Test(arguments: ["lazy", "now", "defaultFlags", "defaultFlagsPartialObject", "handleOnly", "partialObject", "backdeploy", "availability", "namedImage", "parameter", "flags", "address", "extraNamedCaller", "symbolAddress"])
func processLookupInventoryRequiresNilHandlesAndSealedNativeCallers(scenario: String) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("process-lookup-" + UUID().uuidString).resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    func query(_ args: [String]) throws -> String { try CommandRunner.run("xcrun", args, at: root).text.trimmingCharacters(in: .whitespacesAndNewlines) }
    let sdk = try query(["--sdk", "iphonesimulator", "--show-sdk-path"]), driver = try query(["--find", "swiftc"])
    let target = ["backdeploy", "availability"].contains(scenario) ? "arm64-apple-ios15.0-simulator" : "arm64-apple-ios26.0-simulator"
    let source = root.appendingPathComponent("Lookup.swift"), object = root.appendingPathComponent("Lookup.o")
    let map = root.appendingPathComponent("Lookup.map"), list = root.appendingPathComponent("Lookup.LinkFileList")
    let products = root.appendingPathComponent("Build/Products")
    let image = products.appendingPathComponent("Lookup.framework/Lookup")
    try FileManager.default.createDirectory(at: image.deletingLastPathComponent(), withIntermediateDirectories: true)
    let baseline = """
    import Darwin
    public func lookup<F>(_ symbol: String, to type: F.Type) -> F? {
        guard let handle = dlopen(nil, RTLD_LAZY), let pointer = dlsym(handle, symbol) else { return nil }
        return unsafeBitCast(pointer, to: F.self)
    }
    """
    let text: String
    switch scenario {
    case "now": text = baseline.replacingOccurrences(of: "RTLD_LAZY", with: "RTLD_NOW")
    case "defaultFlags", "defaultFlagsPartialObject": text = baseline.replacingOccurrences(of: "RTLD_LAZY", with: "0")
    case "handleOnly": text = "import Darwin\npublic func handle() -> UnsafeMutableRawPointer? { dlopen(nil, RTLD_NOW) }"
    case "namedImage": text = baseline.replacingOccurrences(of: "dlopen(nil,", with: "dlopen(\"Plugin.dylib\",")
    case "parameter": text = "import Darwin\npublic func handle(_ path: UnsafePointer<CChar>?) -> UnsafeMutableRawPointer? { dlopen(path, RTLD_LAZY) }"
    case "flags": text = "import Darwin\npublic func handle(_ flags: Int32) -> UnsafeMutableRawPointer? { dlopen(nil, flags) }"
    case "address": text = baseline + "\npublic func address() -> UInt { unsafeBitCast(dlopen, to: UInt.self) }"
    case "symbolAddress": text = baseline + "\npublic func address() -> UInt { unsafeBitCast(dlsym, to: UInt.self) }"
    case "extraNamedCaller": text = baseline + "\npublic func extra() -> UnsafeMutableRawPointer? { dlopen(\"Plugin.dylib\", RTLD_NOW) }"
    case "availability": text = baseline + "\npublic func version() -> Bool { if #available(iOS 28, *) { return true } else { return false } }"
    default: text = baseline
    }
    try Data(text.utf8).write(to: source)
    let partialObject = ["partialObject", "defaultFlagsPartialObject"].contains(scenario)
    let leaf = partialObject ? root.appendingPathComponent("Leaf.o") : object
    _ = try query(["swiftc", "-parse-as-library", "-module-name", "Lookup", "-sdk", sdk, "-target", target, "-Onone", "-g", "-c", source.path, "-o", leaf.path])
    if partialObject {
        // Xcode combines each Swift package module into a relocatable object
        // before linking its product framework. Audit the actual combined input.
        _ = try query(["clang", "-target", target, "-isysroot", sdk, "-r", "-nostdlib", leaf.path, "-o", object.path])
    }
    try Data((object.path + "\n").utf8).write(to: list)
    let arguments = [driver, "-emit-library", "-sdk", sdk, "-target", target, "@" + list.path,
        "-Xlinker", "-install_name", "-Xlinker", "@rpath/Lookup.framework/Lookup", "-Xlinker", "-map", "-Xlinker", map.path, "-o", image.path]
    _ = try CommandRunner.run(driver, Array(arguments.dropFirst()), at: root)
    let driverFile = URL(fileURLWithPath: driver).resolvingSymlinksInPath()
    var files: [String: String] = [:]
    for file in [source, object, map, list, image, driverFile] { files[file.path] = try ArtifactFiles.digest(file) }
    let mapText = try String(contentsOf: map, encoding: .utf8)
    for line in mapText.components(separatedBy: "\n") where line.hasPrefix("[") && line.contains(".a(") {
        guard let end = line.range(of: ".a("), let separator = line.range(of: "]") else { continue }
        let path = String(line[separator.upperBound..<end.lowerBound]).trimmingCharacters(in: .whitespaces) + ".a"
        files[path] = try ArtifactFiles.digest(URL(fileURLWithPath: path))
    }
    let inputs = LinkedAvailabilityInputs(map: map.path, arguments: arguments, files: files)
    var diagnostics: [String] = []
    let inventory = LinkedTestingImageClosure(productsPath: products.path, searchDirectories: [], plainCases: [],
        availabilityInputs: [image.path: inputs], diagnostic: { diagnostics.append($0) }).records(image)
    let supported = ["lazy", "now", "defaultFlags", "defaultFlagsPartialObject", "handleOnly", "partialObject", "backdeploy", "availability"].contains(scenario)
    #expect((inventory != nil) == supported, "\(scenario): \(diagnostics)")
    #expect(LinkedTestingImageClosure(productsPath: products.path, searchDirectories: [], plainCases: []).records(image) == nil)
    if supported {
        let shared = LinkedObjectIndex()
        let proof = try inputs.lookupProtection(image: image, objectIndex: shared)
        #expect(proof.symbols.isSuperset(of: ["_dlopen", "_dlsym"]))
        for missing in [map.path, object.path, image.path, driverFile.path, list.path] {
            var incomplete = inputs
            incomplete.files.removeValue(forKey: missing)
            #expect(throws: ImpactError.self) { _ = try incomplete.lookupProtection(image: image) }
        }
        let before = try Data(contentsOf: object)
        try (before + Data([0])).write(to: object)
        #expect(throws: ImpactError.self) { _ = try inputs.lookupProtection(image: image, objectIndex: shared) }
        try before.write(to: object)
        #expect(try inputs.lookupProtection(image: image, objectIndex: shared).symbols == proof.symbols)
        let final = try query(["llvm-objdump", "--macho", "--arch=arm64", "--disassemble", "--no-show-raw-insn", image.path])
        let symbols = try LinkedObjectIndex().read([object.path], toolchain: driver, files: files, at: root).inventories
        var objects: [String: String] = [:]
        for line in mapText.components(separatedBy: "\n") where line.hasPrefix("[") {
            let fields = line.dropFirst().split(separator: "]", maxSplits: 1)
            if fields.count == 2 {
                objects[String(fields[0]).trimmingCharacters(in: .whitespaces)] = String(fields[1]).trimmingCharacters(in: .whitespaces)
            }
        }
        func inspect(_ code: String) throws -> LinkedProcessLookups {
            try LinkedProcessLookups.inspect(image: image, objects: objects, map: mapText,
                files: files, disassembly: code, symbolInventories: symbols)
        }
        let native = try inspect(final)
        #expect(!native.openSites.isEmpty)
        // A branch from another symbol must not bypass the nil assignment.
        // This is deliberately outside the lookup function's own instruction list.
        for site in native.openSites {
            let bypass = final + "\n_unrelatedEntry:\nffffffffffff0000:\tb\t0x" + String(site, radix: 16) + "\n"
            #expect(throws: ImpactError.self) { _ = try inspect(bypass) }
        }
        for (original, replacement) in [
            ("mov\tx0, #0x0", "mov\tx0, #0x1"),
            ("symbol stub for: _dlopen", "symbol stub for: _otherLoader"),
        ] {
            let changed = final.replacingOccurrences(of: original, with: replacement)
            try #require(changed != final)
            #expect(throws: ImpactError.self) { _ = try inspect(changed) }
        }
    } else {
        #expect(!diagnostics.isEmpty)
        #expect(throws: ImpactError.self) { _ = try inputs.lookupProtection(image: image) }
    }
}
