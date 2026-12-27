// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

@Test(arguments: ["clang", "swiftc", "swiftc-backdeploy"])
func availabilityRuntimeRequiresSealedObjectsAndActualCallers(driver: String) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    func query(_ args: [String]) throws -> String { try CommandRunner.run("xcrun", args, at: root).text.trimmingCharacters(in: .whitespacesAndNewlines) }
    let sdk = try query(["--sdk", "iphonesimulator", "--show-sdk-path"]), clang = try query(["--find", "clang"])
    let isSwift = driver.hasPrefix("swiftc")
    let backdeploy = driver == "swiftc-backdeploy"
    let target = backdeploy ? "arm64-apple-ios15.0-simulator" : "arm64-apple-ios26.0-simulator"
    let selectedDriver = isSwift ? try query(["--find", "swiftc"]) : clang
    let frameworks = URL(fileURLWithPath: sdk).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Library/Frameworks")
    let source = root.appendingPathComponent("Version.swift"), object = root.appendingPathComponent("Version.o")
    let products = root.appendingPathComponent("Build/Products")
    let packages = products.appendingPathComponent("PackageFrameworks")
    let image = packages.appendingPathComponent("Version.framework/Version"), map = root.appendingPathComponent("Version.map")
    try FileManager.default.createDirectory(at: image.deletingLastPathComponent(), withIntermediateDirectories: true)
    let definition = root.appendingPathComponent("Definition.c"), definitionObject = root.appendingPathComponent("Definition.o")
    let child = packages.appendingPathComponent("Nested.framework/Nested")
    func compileChild(_ kind: String, installName: String = "@rpath/Nested.framework/Nested") throws {
        let source = root.appendingPathComponent("Nested.c")
        let text: String
        switch kind {
        case "loader": text = "#include <dlfcn.h>\nvoid nestedLookup(void) { (void)dlsym(RTLD_DEFAULT, \"projectHook\"); }"
        case "interposed": text = "int CFRelease;"
        case "interposed-swift": text = "int swift_task_escalate;"
        default: text = "int nestedValue(void) { return 7; }"
        }
        try FileManager.default.createDirectory(at: child.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: source)
        _ = try query(["clang", "-dynamiclib", "-target", "arm64-apple-ios26.0-simulator", "-isysroot", sdk,
            source.path, "-Xlinker", "-install_name", "-Xlinker", installName, "-o", child.path])
    }
    func compileDefinition(_ name: String) throws {
        try Data("int \(name);".utf8).write(to: definition)
        _ = try query(["clang", "-target", "arm64-apple-ios26.0-simulator", "-isysroot", sdk, "-c", definition.path, "-o", definitionObject.path])
    }
    func build(version: Int, loader: Bool = false, definition: Bool = false, activity: Bool = false,
               dynamicChild: String? = nil, definitionName: String = "CFRelease", entitlements: Bool = false,
               automation: Bool = false) throws -> LinkedAvailabilityInputs {
        let text = "import Darwin\npublic func version() -> Int { if #available(iOS \(version).0, *) { return 1 } else { return 0 } }\n" +
            (activity ? "import XCTest\npublic func activityType() -> Any.Type { XCTContext.self }\n" : "") +
            (automation ? "import XCUIAutomation\npublic func applicationType() -> Any.Type { XCUIApplication.self }\n" : "") +
            (loader ? "public func lookup() { _ = dlsym(UnsafeMutableRawPointer(bitPattern: -2), \"projectHook\") }" : "")
        try Data(text.utf8).write(to: source)
        _ = try query(["--sdk", "iphonesimulator", "swiftc", "-target", target, "-swift-version", "6", "-F", frameworks.path, "-Onone", "-c", source.path, "-o", object.path])
        if definition { try compileDefinition(definitionName) }
        if let dynamicChild { try compileChild(dynamicChild) }
        let list = root.appendingPathComponent("Version.LinkFileList")
        let sectionFiles = [root.appendingPathComponent("Version.xcent"), root.appendingPathComponent("Version.xcent.der")]
        if entitlements {
            try PropertyListSerialization.data(fromPropertyList: ["get-task-allow": true], format: .xml, options: 0)
                .write(to: sectionFiles[0])
            try Data([0x31, 0x00]).write(to: sectionFiles[1])
        }
        let sectionArguments = entitlements ? zip(["__entitlements", "__ents_der"], sectionFiles).flatMap { name, file in
            ["-sectcreate", "__TEXT", name, file.path].flatMap { ["-Xlinker", $0] }
        } : []
        let objects = [object.path] + (definition ? [definitionObject.path] : [])
        if isSwift { try Data((objects.joined(separator: "\n") + "\n").utf8).write(to: list) }
        let args = [selectedDriver, isSwift ? "-emit-library" : "-dynamiclib", "-target", target,
            isSwift ? "-sdk" : "-isysroot", sdk, "-F", frameworks.path, "-framework", "Testing"] +
            (isSwift ? ["@" + list.path] : objects) + sectionArguments + [
            "-Xlinker", "-install_name", "-Xlinker", "@rpath/Version.framework/Version", "-Xlinker", "-map", "-Xlinker", map.path, "-o", image.path] + (activity ? ["-framework", "XCTest"] : []) +
            (automation ? ["-framework", "XCUIAutomation"] : []) +
            (dynamicChild == nil ? [] : ["-F", packages.path, "-framework", "Nested", "-Xlinker", "-rpath", "-Xlinker", packages.path])
        _ = try CommandRunner.run(selectedDriver, Array(args.dropFirst()), at: root)
        let textMap = try String(contentsOf: map, encoding: .utf8)
        let executable = URL(fileURLWithPath: selectedDriver).resolvingSymlinksInPath()
        var files = [map.path: try ArtifactFiles.digest(map), image.path: try ArtifactFiles.digest(image), executable.path: try ArtifactFiles.digest(executable), object.path: try ArtifactFiles.digest(object)]
        if isSwift { files[list.path] = try ArtifactFiles.digest(list) }
        if entitlements { for file in sectionFiles { files[file.path] = try ArtifactFiles.digest(file) } }
        if definition { files[definitionObject.path] = try ArtifactFiles.digest(definitionObject) }
        if dynamicChild != nil {
            #expect(textMap.contains(child.path))
            files[child.path] = try ArtifactFiles.digest(child)
        }
        let testing = frameworks.appendingPathComponent("Testing.framework/Testing")
        files[testing.path] = try ArtifactFiles.digest(testing)
        for line in textMap.components(separatedBy: "\n") where line.hasPrefix("[") && line.contains(".a(") {
            let value = line.split(separator: "]", maxSplits: 1)[1].trimmingCharacters(in: .whitespaces)
            let path = String(value.prefix(upTo: value.range(of: ".a(")!.lowerBound)) + ".a"
            files[path] = try ArtifactFiles.digest(URL(fileURLWithPath: path))
        }
        var resolutions: [String: String] = [:]
        for line in textMap.components(separatedBy: "\n") where line.hasPrefix("[") && line.contains("/Developer/Library/") {
            let value = line.split(separator: "]", maxSplits: 1)[1].trimmingCharacters(in: .whitespaces)
            let canonical = URL(fileURLWithPath: value).resolvingSymlinksInPath()
            files[canonical.path] = try ArtifactFiles.digest(canonical)
            if value != canonical.path { resolutions[value] = canonical.path }
        }
        return .init(map: map.path, arguments: args, files: files, resolutions: resolutions)
    }
    func inventory(_ inputs: LinkedAvailabilityInputs? = nil) -> LinkedTestingRecords.Inventory? {
        LinkedTestingImageClosure(productsPath: products.path, searchDirectories: [], plainCases: [],
            availabilityInputs: inputs.map { [image.path: $0] } ?? [:]).records(image)
    }
    let basic = try build(version: backdeploy ? 15 : 16)
    if backdeploy {
        // No clang availability calls: every lazy lookup must be accounted for
        // by the authenticated Swift back-deployment archive instead.
        #expect(basic.failure(image: image) == nil, "\(basic.failure(image: image) ?? "")")
        #expect(inventory() == nil)
        #expect(inventory(basic) != nil)
        let proof = try basic.lookupProtection(image: image)
        #expect(proof.symbols.contains("_swift_task_escalate"))
        #expect(!proof.sdkDefinitions.isEmpty)
        let mapText = try String(contentsOfFile: basic.map, encoding: .utf8)
        var nativeObjects: [String: String] = [:]
        for line in mapText.components(separatedBy: "\n") where line.hasPrefix("[") {
            let fields = line.dropFirst().split(separator: "]", maxSplits: 1)
            if fields.count == 2 {
                nativeObjects[String(fields[0]).trimmingCharacters(in: .whitespaces)] =
                    String(fields[1]).trimmingCharacters(in: .whitespaces)
            }
        }
        let assembly = try query(["llvm-objdump", "--macho", "--disassemble", "--no-show-raw-insn", image.path])
        let toolchain = String(selectedDriver.dropLast("/usr/bin/swiftc".count))
        func inspect(objects: [String: String]? = nil, text: String? = nil, code: String? = nil,
                     seals: [String: String]? = nil, platform: String? = nil) throws -> LinkedSwift56Lookups {
            try LinkedSwift56Lookups.inspect(image: image, toolchain: toolchain, sdk: platform ?? sdk,
                objects: objects ?? nativeObjects, map: text ?? mapText,
                files: seals ?? basic.files, disassembly: code ?? assembly)
        }
        let native = try inspect()
        #expect(native.sites.count == 6)
        // Filtering the final listing by SDK name must still reject two
        // matching records at the same address.
        #expect(throws: ImpactError.self) { _ = try inspect(code: assembly + "\n" + assembly) }
        for (before, after) in [
            ("mov\tx0, #-0x2", "mov\tx0, #-0x1"),
            ("str\tx0, [x19]", "str\tx0, [x20]"),
            ("literal pool for: \"swift_task_escalate\"", "literal pool for: \"projectHook\""),
            ("symbol stub for: _dlsym", "symbol stub for: _projectLookup"),
        ] {
            let changed = assembly.replacingOccurrences(of: before, with: after)
            try #require(changed != assembly)
            #expect(throws: ImpactError.self) { _ = try inspect(code: changed) }
        }
        let runtime = try #require(basic.files.keys.first { $0.hasSuffix("/iphonesimulator/libswiftCompatibility56.a") })
        var missing = basic.files
        missing.removeValue(forKey: runtime)
        #expect(throws: ImpactError.self) { _ = try inspect(seals: missing) }
        #expect(throws: ImpactError.self) {
            _ = try inspect(platform: sdk.replacingOccurrences(of: "iPhoneSimulator", with: "MacOSX"))
        }
        let sdkObject = try #require(nativeObjects.first { $0.value == runtime + "(Actor.cpp.o)" })
        var replaced = nativeObjects
        replaced[sdkObject.key] = object.path
        #expect(throws: ImpactError.self) { _ = try inspect(objects: replaced) }
        let range = try #require(mapText.components(separatedBy: "\n").first {
            $0.hasPrefix("0x") && $0.contains("__ZZZL25swift_voucher_needs_adopt") && $0.contains("__invoke")
        })
        let shortened = range.replacingOccurrences(of: "0x00000030", with: "0x0000002C")
        try #require(shortened != range)
        #expect(throws: ImpactError.self) { _ = try inspect(text: mapText.replacingOccurrences(of: range, with: shortened)) }
    } else { #expect(inventory() != nil) }
    let availability = try build(version: 27, entitlements: true)
    #expect(availability.failure(image: image) == nil, "\(availability.failure(image: image) ?? "")")
    #expect(inventory() == nil)
    #expect(inventory(availability) != nil)
    for name in ["Version.xcent", "Version.xcent.der"] {
        let file = root.appendingPathComponent(name)
        var missingSection = availability
        missingSection.files.removeValue(forKey: file.path)
        #expect(missingSection.failure(image: image)?.contains("unsealed link object/input") == true)
        let original = try Data(contentsOf: file)
        try Data("substituted metadata".utf8).write(to: file)
        #expect(availability.failure(image: image)?.contains(file.path) == true)
        try original.write(to: file)
    }
    var badSection = availability
    badSection.arguments = badSection.arguments.map { $0 == "__entitlements" ? "__mod_init_func" : $0 }
    #expect(badSection.failure(image: image)?.contains("embedded linker section") == true)
    badSection = availability
    badSection.arguments += ["-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__entitlements",
        "-Xlinker", root.appendingPathComponent("Version.xcent").path]
    #expect(badSection.failure(image: image)?.contains("embedded linker section") == true)
    let restored = try JSONDecoder().decode(LinkedAvailabilityInputs.self, from: JSONSerialization.data(withJSONObject: ["map": availability.map, "arguments": availability.arguments, "files": availability.files]))
    #expect(restored.failure(image: image) == nil)
    var mismatch = availability
    mismatch.arguments += ["-alias", "_userLookup", "_dlsym"]
    #expect(mismatch.failure(image: image) != nil)
    if isSwift {
        let list = root.appendingPathComponent("Version.LinkFileList")
        mismatch = availability
        mismatch.files.removeValue(forKey: list.path)
        #expect(mismatch.failure(image: image)?.contains("response file") == true)
        let original = try Data(contentsOf: list)
        try Data((object.path + "\n-alias _projectHook _dlsym\n").utf8).write(to: list)
        mismatch = availability
        mismatch.files[list.path] = try ArtifactFiles.digest(list)
        #expect(mismatch.failure(image: image)?.contains("response operands") == true)
        try original.write(to: list)
        mismatch = availability
        mismatch.files.removeValue(forKey: URL(fileURLWithPath: selectedDriver).resolvingSymlinksInPath().path)
        #expect(mismatch.failure(image: image)?.contains("selected link driver") == true)
    }
    mismatch = availability
    mismatch.files.removeValue(forKey: object.path)
    let missingObjectReason = isSwift ? "response operands" : "unsealed link object"
    #expect(mismatch.failure(image: image)?.contains(missingObjectReason) == true)
    try Data("substituted object".utf8).write(to: object)
    #expect(availability.failure(image: image)?.contains(object.path) == true)
    let activity = try build(version: 27, activity: true)
    #expect(activity.resolutions?.count == 1)
    #expect(activity.failure(image: image) == nil, "\(activity.failure(image: image) ?? "")")
    #expect(inventory(activity) != nil)
    let savedActivity = try JSONDecoder().decode(LinkedAvailabilityInputs.self, from: JSONSerialization.data(withJSONObject:
        ["map": activity.map, "arguments": activity.arguments, "files": activity.files, "resolutions": activity.resolutions ?? [:]]))
    #expect(savedActivity.failure(image: image) == nil)
    let automation = try build(version: 27, automation: true)
    #expect(automation.failure(image: image) == nil, "\(automation.failure(image: image) ?? "")")
    #expect(inventory(automation) != nil)
    let automationImage = frameworks.appendingPathComponent("XCUIAutomation.framework/XCUIAutomation").path
    try #require(automation.files[automationImage] != nil)
    var missingAutomation = automation
    missingAutomation.files.removeValue(forKey: automationImage)
    #expect(missingAutomation.failure(image: image)?.contains(automationImage) == true)
    let mixedAutomation = try build(version: 27, loader: true, automation: true)
    #expect(mixedAutomation.failure(image: image)?.contains("Version.o") == true)
    #expect(inventory(mixedAutomation) == nil)
    var redirected = activity
    redirected.resolutions = ["/lookalike/XCTest.framework/../../PrivateFrameworks//XCTestCore.framework/XCTestCore": "/lookalike/XCTestCore"]
    #expect(redirected.failure(image: image)?.contains("resolution") == true)
    redirected = activity
    redirected.failure = "Unbounded link input: /unsealed/Custom.framework/Custom"
    #expect(redirected.failure(image: image)?.contains("capture omitted image") == true)
    let activityMixed = try build(version: 27, loader: true, activity: true)
    #expect(activityMixed.failure(image: image)?.contains("Version.o") == true)
    #expect(inventory(activityMixed) == nil)
    let mixed = try build(version: 27, loader: true)
    #expect(mixed.failure(image: image)?.contains("Version.o") == true)
    #expect(inventory(mixed) == nil)
    let plain = try build(version: 16, loader: true)
    #expect(plain.failure(image: image) != nil)
    #expect(inventory(plain) == nil)
    // Inspect inert definitions without executing the linked images. Both direct
    // objects and another image in the same process must leave SDK lookup names alone.
    let defined = try build(version: 27, definition: true)
    #expect(defined.failure(image: image)?.contains("Definition.o") == true)
    #expect(inventory(defined) == nil)
    let framework = try build(version: 27)
    #expect(try framework.protectedSymbols(image: image).contains("_CFRelease"))
    let container = products.appendingPathComponent("Fixture.xctest/Fixture")
    try FileManager.default.createDirectory(at: container.deletingLastPathComponent(), withIntermediateDirectories: true)
    func containerInventory(_ name: String, proof: LinkedAvailabilityInputs? = nil) throws -> (LinkedTestingRecords.Inventory?, String) {
        try compileDefinition(name)
        _ = try query(["clang", "-dynamiclib", "-target", "arm64-apple-ios26.0-simulator", "-isysroot", sdk, "-F", packages.path,
            "-framework", "Version", "-Xlinker", "-rpath", "-Xlinker", packages.path, definitionObject.path, "-o", container.path])
        var failure = ""
        let records = LinkedTestingImageClosure(productsPath: products.path, searchDirectories: [], plainCases: [],
            availabilityInputs: [image.path: proof ?? framework], diagnostic: { failure = $0 }).records(container)
        return (records, failure)
    }
    let ordinary = try containerInventory("projectValue")
    #expect(ordinary.0 != nil, "\(ordinary.1)")
    let shadow = try containerInventory("CFRelease")
    #expect(shadow.0 == nil)
    #expect(shadow.1.contains("Interposed availability runtime symbol _CFRelease") && shadow.1.contains(container.path))
    let dynamic = try build(version: 27, dynamicChild: "ordinary")
    // A file seal alone grants no dynamic-image exception. The loader closure
    // must resolve and inspect that exact framework, then recheck its bytes.
    #expect(dynamic.failure(image: image)?.contains("unsupported code input") == true)
    let linked = try containerInventory("projectValue", proof: dynamic)
    #expect(linked.0 != nil, "\(linked.1)")
    var unsealed = dynamic
    unsealed.files.removeValue(forKey: child.path)
    #expect(try containerInventory("projectValue", proof: unsealed).0 == nil)
    let original = try Data(contentsOf: child)
    try Data("substituted dynamic input".utf8).write(to: child)
    #expect(try containerInventory("projectValue", proof: dynamic).0 == nil)
    try original.write(to: child)
    try compileChild("ordinary", installName: "@rpath/Other.framework/Other")
    var wrongIdentity = dynamic
    wrongIdentity.files[child.path] = try ArtifactFiles.digest(child)
    let wrong = try containerInventory("projectValue", proof: wrongIdentity)
    #expect(wrong.0 == nil && wrong.1.contains("Mismatched framework install name"), "\(wrong.1)")
    let dynamicLoader = try build(version: 27, dynamicChild: "loader")
    let loading = try containerInventory("projectValue", proof: dynamicLoader)
    #expect(loading.0 == nil && loading.1.contains("missing sealed caller/object proof"), "\(loading.1)")
    let dynamicInterposition = try build(version: 27, dynamicChild: "interposed")
    let interposed = try containerInventory("projectValue", proof: dynamicInterposition)
    #expect(interposed.0 == nil && interposed.1.contains("Interposed availability runtime symbol _CFRelease"), "\(interposed.1)")
    if backdeploy {
        let substituted = try build(version: 27, definition: true, definitionName: "swift_task_escalate")
        #expect(substituted.failure(image: image)?.contains("Definition.o") == true)
        #expect(inventory(substituted) == nil)
        let swiftFramework = try build(version: 27)
        let swiftShadow = try containerInventory("swift_task_escalate", proof: swiftFramework)
        #expect(swiftShadow.0 == nil && swiftShadow.1.contains("Interposed availability runtime symbol _swift_task_escalate"), "\(swiftShadow.1)")
        let dynamicSwift = try build(version: 27, dynamicChild: "interposed-swift")
        let childShadow = try containerInventory("projectValue", proof: dynamicSwift)
        #expect(childShadow.0 == nil && childShadow.1.contains("Interposed availability runtime symbol _swift_task_escalate"), "\(childShadow.1)")
    }
}

@Test func savedGraphRechecksOriginalPlatformLinkResolution() throws {
    let fm = FileManager.default
    let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: directory, withIntermediateDirectories: true)
    let physical = try #require(realpath(directory.path, nil))
    defer { free(physical) }
    let root = URL(fileURLWithPath: String(cString: physical))
    defer { try? fm.removeItem(at: root) }
    let developer = root.appendingPathComponent("Xcode.app/Contents/Developer")
    let platform = developer.appendingPathComponent("Platforms/iPhoneSimulator.platform/Developer")
    let removed = platform.appendingPathComponent("Library/Frameworks/XCTest.framework")
    let target = platform.appendingPathComponent("Library/PrivateFrameworks/XCTestCore.framework/XCTestCore")
    try fm.createDirectory(at: removed, withIntermediateDirectories: true)
    try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("sealed XCTestCore".utf8).write(to: target)
    let alias = removed.path + "/../../PrivateFrameworks//XCTestCore.framework/XCTestCore"
    let proof = LinkedAvailabilityInputs(map: "unused", arguments: [
        developer.path + "/Toolchains/XcodeDefault.xctoolchain/usr/bin/clang", "-isysroot", platform.path + "/SDKs/iPhoneSimulator27.3.sdk"],
        files: [target.path: try ArtifactFiles.digest(target)], resolutions: [alias: target.path])
    var artifact = XcodeBuildArtifact(revision: "head", context: [:], toolchain: "swift", buildLogDigest: "log",
        buildSettingsDigest: "settings", productsDirectory: root.path, xctestrun: "Tests.xctestrun", products: [:])
    artifact.linkedPlatformInputs = ["image": proof]
    var graph = XcodeTestGraph(targets: [], tests: [])
    graph.buildArtifact = artifact
    let archive = root.appendingPathComponent("graph.json")
    try GraphArchive.encode(graph).write(to: archive)
    _ = try XcodeAnalysis.executionGraph(at: archive)
    let bytes = try Data(contentsOf: target)
    try Data("substituted XCTestCore".utf8).write(to: target)
    #expect(throws: ImpactError.self) { try XcodeAnalysis.executionGraph(at: archive) }
    try bytes.write(to: target)
    try fm.removeItem(at: removed)
    #expect(throws: ImpactError.self) { try XcodeAnalysis.executionGraph(at: archive) }
    try Data("not a directory".utf8).write(to: removed)
    #expect(throws: ImpactError.self) { try XcodeAnalysis.executionGraph(at: archive) }
    try fm.removeItem(at: removed)
    let alternate = root.appendingPathComponent("alternate")
    try fm.createDirectory(at: alternate, withIntermediateDirectories: true)
    try fm.createSymbolicLink(at: removed, withDestinationURL: alternate)
    #expect(throws: ImpactError.self) { try XcodeAnalysis.executionGraph(at: archive) }
}
