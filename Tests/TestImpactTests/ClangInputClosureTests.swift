// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

private final class ClangClosureFixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
    var source: URL { root.appendingPathComponent("source") }
    var derived: URL { root.appendingPathComponent("DerivedData") }
    var developer: URL { root.appendingPathComponent("Xcode/Contents/Developer") }
    var sdk: URL { developer.appendingPathComponent("Platforms/iPhoneSimulator.platform/Developer/SDKs/Test.sdk") }
    var compiler: URL { developer.appendingPathComponent("Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc") }
    init() throws {
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: compiler.deletingLastPathComponent(), withIntermediateDirectories: true)
        let real = try CommandRunner.run("xcrun", ["--find", "clang"], at: source).text.trimmingCharacters(in: .whitespacesAndNewlines)
        try FileManager.default.createSymbolicLink(atPath: compiler.deletingLastPathComponent().appendingPathComponent("clang").path, withDestinationPath: real)
    }
    deinit { try? FileManager.default.removeItem(at: root) }
    func write(_ text: String, _ file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }
    func compile(name: String, map: URL, output: URL, imports: [String] = [], cwd: URL? = nil) throws {
        try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        _ = try CommandRunner.run("xcrun", ["clang", "-cc1", "-emit-module", "-fmodules", "-fmodule-name=" + name,
            "-x", "objective-c", "-fmodule-file-home-is-cwd"] + imports + ["-o", output.path, map.path], at: cwd ?? source)
    }
    func entry(_ name: String, _ pcm: URL, _ map: URL) -> [String: Any] { ["moduleName": name, "clangModulePath": pcm.path, "clangModuleMapPath": map.path] }
    func importer(log: String? = nil, seal: CapturedSIL.PackageClangSeal? = nil) -> XcodeResourceInputs.ClangImporter {
        .init(derived: derived, source: source, log: log, packageSeal: seal)
    }
    func audit(_ entries: [[String: Any]], flags: [String] = [], log: String? = nil, seal: CapturedSIL.PackageClangSeal? = nil) -> XcodeResourceInputs.ClangImporter {
        let result = importer(log: log, seal: seal)
        result.record(compiler.path, ["-module-name", "Consumer", "-sdk", sdk.path] + flags, entries)
        return result
    }
}

@Test(arguments: [false, true])
func relativePCMImportsUseExactSealedInventory(mixed: Bool) throws {
    let f = try ClangClosureFixture()
    let aMap = f.sdk.appendingPathComponent("A/module.modulemap"), bMap = f.sdk.appendingPathComponent("B/module.modulemap")
    try f.write("module A { header \"A.h\" export * }", aMap)
    try f.write("int a(void);", aMap.deletingLastPathComponent().appendingPathComponent("A.h"))
    try f.write("module B { header \"B.h\" export * }", bMap)
    try f.write("@import A;", bMap.deletingLastPathComponent().appendingPathComponent("B.h"))
    let a = f.derived.appendingPathComponent("SDKModules/A.pcm")
    let b = f.derived.appendingPathComponent((mixed ? "BuildModules" : "SDKModules") + "/B.pcm")
    try f.compile(name: "A", map: aMap, output: a)
    try f.compile(name: "B", map: bMap, output: b, imports: ["-fmodule-file=A=A.pcm"], cwd: a.deletingLastPathComponent())
    let entries = [f.entry("A", a, aMap), f.entry("B", b, bMap)]
    let good = f.audit(entries)
    #expect(good.onlySystemInputs, "\(good.failure ?? "")")
    let arguments = ["-module-name", "Consumer", "-sdk", f.sdk.path]
    good.record(f.compiler.path, arguments, [entries[0]])
    #expect(good.inspections.reused == 0)
    good.record(f.compiler.path, arguments, entries)
    #expect(good.onlySystemInputs, "\(good.failure ?? "")")
    #expect(good.inspections.reused == 2)
    try good.verifyInspectors()
    var proof = HeadOnlyBuildEvidence(buildLogDigest: "log", buildSettingsDigest: "settings", documentation: [], resourceInputs: [], hasOnlySystemClangInputs: good.onlySystemInputs)
    let restored = try JSONDecoder().decode(HeadOnlyBuildEvidence.self, from: JSONEncoder().encode(proof))
    #expect(restored.resourceValidationFailure(for: ["Helper.swift"]) == nil)
    let missing = f.audit([entries[1]])
    #expect(!missing.onlySystemInputs)
    #expect(missing.failure?.contains("A.pcm") == true)
    proof.hasOnlySystemClangInputs = false
    proof.clangInputFailure = missing.failure
    let rejected = try JSONDecoder().decode(HeadOnlyBuildEvidence.self, from: JSONEncoder().encode(proof))
    #expect(rejected.resourceValidationFailure(for: ["Helper.swift"])?.contains("A.pcm") == true)
    let duplicate = f.derived.appendingPathComponent("Other/A.pcm")
    try f.write(String(), duplicate)
    #expect(f.audit(entries + [f.entry("Other", duplicate, aMap)]).failure?.contains("Ambiguous PCM basename") == true)
    #expect(!f.audit([entries[0], f.entry("WrongName", b, bMap)]).onlySystemInputs)
    let changedIdentity = f.audit(entries)
    changedIdentity.record(f.compiler.path, arguments, [entries[0], f.entry("WrongName", b, bMap)])
    #expect(changedIdentity.inspections.reused == 2)
    #expect(!changedIdentity.onlySystemInputs)
    // A previously inspected importer must rerun Clang's serialized dependency
    // validation when any PCM in the invocation changes.
    try f.write("int replacement(void);", aMap.deletingLastPathComponent().appendingPathComponent("A.h"))
    try f.compile(name: "A", map: aMap, output: a)
    good.record(f.compiler.path, arguments, entries)
    #expect(!good.onlySystemInputs)
    #expect(good.inspections.reused == 2)
    #expect(good.failure?.contains("A.pcm") == true)
    try FileManager.default.removeItem(at: a)
    try FileManager.default.createSymbolicLink(at: a, withDestinationURL: b)
    #expect(!f.audit(entries).onlySystemInputs)
}

@Test(arguments: [false, true])
func packageModuleMapsRequirePinnedBuildTimeBytesAndProducer(generated: Bool) throws {
    let f = try ClangClosureFixture()
    let package = f.derived.appendingPathComponent("SourcePackages/checkouts/shims")
    let include = package.appendingPathComponent("Sources/Shims/include"), header = include.appendingPathComponent("Value.h")
    let tracked = include.appendingPathComponent("module.modulemap")
    try f.write("int value(void);", header)
    if !generated { try f.write("module Shims { header \"Value.h\" export * }", tracked) }
    _ = try CommandRunner.run("git", ["init", "-q"], at: package)
    _ = try CommandRunner.run("git", ["add", "."], at: package)
    _ = try CommandRunner.run("git", ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "pin"], at: package)
    let revision = try CommandRunner.run("git", ["rev-parse", "HEAD"], at: package).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let resolution: [String: Any] = ["version": 3, "pins": [["identity": "shims", "kind": "remoteSourceControl", "location": "https://example.invalid/shims", "state": ["revision": revision]]]]
    try JSONSerialization.data(withJSONObject: resolution).write(to: f.source.appendingPathComponent("Package.resolved"))
    let inventory = try PackageClangInputs.inventory(package)
    let seal = CapturedSIL.PackageClangSeal(files: Dictionary(uniqueKeysWithValues: inventory.map { (package.appendingPathComponent($0.key).path, $0.value) }), failures: [:])
    var log: String?, map = tracked
    if generated {
        map = f.derived.appendingPathComponent("Build/Intermediates.noindex/GeneratedModuleMaps-iphonesimulator/Shims.modulemap")
        let producer = f.derived.appendingPathComponent("Build/Intermediates.noindex/shims.build/Shims.modulemap")
        let contents = "module Shims {\numbrella \"\(include.path)\"\nexport *\n}"
        try f.write(contents, map); try f.write(contents, producer)
        let description = f.derived.appendingPathComponent("Build/Intermediates.noindex/XCBuildData/fixture.xcbuilddata")
        let prefix = "P2:target-Shims-PACKAGE-TARGET:Shims-SDKROOT:iphonesimulator:Debug:"
        let token = "<target-Shims-PACKAGE-TARGET:Shims-SDKROOT:iphonesimulator-immediate>"
        let commands: [String: Any] = [prefix + "Copy": ["tool": "file-copy", "inputs": [producer.path + "/", token], "outputs": [map.path]],
            prefix + "Write": ["tool": "auxiliary-file", "inputs": [token], "outputs": [producer.path]]]
        try f.write(String(decoding: JSONSerialization.data(withJSONObject: ["commands": commands]), as: UTF8.self), description.appendingPathComponent("manifest.json"))
        let pif: [String: Any] = ["name": "Shims", "guid": "PACKAGE-TARGET:Shims", "buildConfigurations": [["buildSettings": ["MODULEMAP_FILE_CONTENTS": contents]]]]
        try f.write(String(decoding: JSONSerialization.data(withJSONObject: pif), as: UTF8.self), description.deletingLastPathComponent().appendingPathComponent("PIFCache/target/fixture-json"))
        log = "Build description path: " + description.path + "\n"
    }
    let pcm = f.derived.appendingPathComponent("SDKModules/Shims.pcm")
    try f.compile(name: "Shims", map: map, output: pcm)
    let flags = ["-Xcc", "-fmodule-map-file=" + map.path, "-I", include.path]
    let entries = [f.entry("Shims", pcm, map)]
    let fresh = f.audit(entries, flags: flags, log: log, seal: seal)
    #expect(fresh.onlySystemInputs, "\(fresh.failure ?? "")")
    // Even headers without literal probes must validate the invocation macros.
    let ordinaryMacros = ["-Xcc", "-DSWIFT_PACKAGE", "-Xcc", "-DDEBUG=1", "-Xcc", "-D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_DEBUG"]
    #expect(f.audit(entries, flags: flags + ordinaryMacros, log: log, seal: seal).onlySystemInputs)
    for definition in ["-DVALUE(x)=x", "--define-macro=ALIAS=OTHER", "-Wp,-D,ALIAS=OTHER"] {
        let rejected = f.audit(entries, flags: flags + ["-Xcc", definition], log: log, seal: seal)
        #expect(!rejected.onlySystemInputs)
        #expect(rejected.failure?.contains("macro definitions") == true)
    }
    let evidence = try #require(fresh.packageEvidence)
    #expect(evidence.validationFailure() == nil)
    let alternate = f.derived.path.hasPrefix("/private/") ? String(f.derived.path.dropFirst("/private".count)) : "/private" + f.derived.path
    let aliased = XcodeResourceInputs.ClangImporter(derived: URL(fileURLWithPath: alternate), source: f.source, log: log, packageSeal: seal)
    aliased.record(f.compiler.path, ["-module-name", "Consumer", "-sdk", f.sdk.path] + flags, entries)
    #expect(aliased.onlySystemInputs, "\(aliased.failure ?? "")")
    let saved = try JSONDecoder().decode(PackageClangInputs.Evidence.self, from: JSONEncoder().encode(evidence))
    #expect(saved.validationFailure() == nil)
    #expect(!f.audit(entries, flags: flags, log: log).onlySystemInputs)
    #expect(!f.audit(entries, flags: flags + ["-Xcc", "-remap-file", "-Xcc", header.path + ";/external.h"], log: log, seal: seal).onlySystemInputs)
    try f.write("int changed(void);", header)
    #expect(!f.audit(entries, flags: flags, log: log, seal: seal).onlySystemInputs)
    #expect(saved.validationFailure()?.contains("Value.h") == true)
    try f.write("int value(void);", header)
    let added = include.appendingPathComponent("Added.h")
    try f.write("int added(void);", added)
    #expect(!f.audit(entries, flags: flags, log: log, seal: seal).onlySystemInputs)
    #expect(saved.validationFailure()?.contains("inventory changed") == true)
    try FileManager.default.removeItem(at: added)
    try f.write("module Shims { extern module Injected \"/external.modulemap\" }", map)
    let substituted = f.audit(entries, flags: flags, log: log, seal: seal)
    #expect(!substituted.onlySystemInputs)
    #expect(substituted.failure?.contains(map.path) == true)
    guard !generated else { return }
    try f.write("module Shims { header \"Value.h\" export * }", map)
    let sdkHeader = f.sdk.appendingPathComponent("usr/include/TargetConditionals.h")
    try f.write("#define TARGET_OS_TEST 1\n", sdkHeader)
    let frameworks = f.sdk.appendingPathComponent("System/Library/Frameworks")
    try f.write("int platformValue(void);", frameworks.appendingPathComponent("UIKit.framework/Headers/UIKit.h"))
    var previousRevision = revision
    let probes = [("<TargetConditionals.h>", true, ""), ("<UIKit/UIKit.h>", true, ""), ("<Absent.h>", false, ""),
        ("HEADER_NAME", false, ""), ("<TargetConditionals.h>", false, "#if 0\n#/**/embed \"unaccounted\"\n#endif\n"),
        ("<TargetConditionals.h>", false, "#define JOIN(a,b) a##b\n"),
        ("<TargetConditionals.h>", false, "#define JOIN(a,b) a%:%:b\n"),
        ("<TargetConditionals.h>", false, "#if 0\n_Pragma(\"once\")\n#pragma include_alias(<One.h>, <Two.h>)\n#endif\n")]
    for (expression, accepted, prefix) in probes {
        try f.write(prefix + "#define HEADER_NAME <TargetConditionals.h>\n#if __has_include(\(expression))\n#include \(expression)\n#endif\nint value(void);", header)
        _ = try CommandRunner.run("git", ["add", "."], at: package)
        _ = try CommandRunner.run("git", ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "probe"], at: package)
        let next = try CommandRunner.run("git", ["rev-parse", "HEAD"], at: package).text.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolutionFile = f.source.appendingPathComponent("Package.resolved")
        try f.write(String(contentsOf: resolutionFile, encoding: .utf8).replacingOccurrences(of: previousRevision, with: next), resolutionFile)
        previousRevision = next
        let contents = try PackageClangInputs.inventory(package)
        let nextSeal = CapturedSIL.PackageClangSeal(files: Dictionary(uniqueKeysWithValues: contents.map { (package.appendingPathComponent($0.key).path, $0.value) }), failures: [:])
        try f.compile(name: "Shims", map: map, output: pcm, imports: ["-I", sdkHeader.deletingLastPathComponent().path, "-F", frameworks.path])
        let result = f.audit(entries, flags: flags, seal: nextSeal)
        #expect(result.onlySystemInputs == accepted, "\(result.failure ?? "")")
        if !accepted { #expect(result.failure?.contains(header.path) == true) }
        else { #expect(!f.audit(entries, flags: flags + ["-Xcc", "-nostdinc"], seal: nextSeal).onlySystemInputs) }
    }
}
