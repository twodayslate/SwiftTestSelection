// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

private func assetSource() -> String {
    GeneratedLaunchInputs.scaffolding.replacingOccurrences(of: "extension DeveloperToolsSupport.ColorResource {}", with: """
    extension DeveloperToolsSupport.ColorResource {
        /// A native generated asset declaration.
        static let accent = DeveloperToolsSupport.ColorResource(name: "AccentColor", bundle: resourceBundle)
    }
    """).replacingOccurrences(of: "extension DeveloperToolsSupport.ImageResource {}", with: """
    extension DeveloperToolsSupport.ImageResource {
        static let icon = DeveloperToolsSupport.ImageResource(name: "Icon", bundle: resourceBundle)
        static let other = DeveloperToolsSupport.ImageResource(name: "Other", bundle: resourceBundle)
    }
    """)
}

@Test(arguments: ["ProcessInfo", "Bundle", "URL", "Foundation", "DeveloperToolsSupport", "XCUIAutomation", "XCUIApplication"])
func generatedLaunchInputsRejectProjectSDKTypeIdentity(name: String) {
    let sdk = SwiftSourceSnapshot.parse("import Foundation\n", path: "Input.swift", module: "App")
    #expect(GeneratedLaunchInputs.unshadowedSDKTypes(in: [sdk]))
    for declaration in ["struct \(name) {}", "typealias \(name) = Int"] {
        let replacement = SwiftSourceSnapshot.parse(declaration, path: "Other.swift", module: "Support")
        #expect(!GeneratedLaunchInputs.unshadowedSDKTypes(in: [sdk, replacement]))
        #expect(!GeneratedLaunchInputs.unshadowedSDKTypes(in: [replacement, sdk]))
    }
}

@Test func generatedLaunchInputsRequireTheCompleteClosedAssetSyntax() {
    #expect(GeneratedLaunchInputs.supports(GeneratedLaunchInputs.scaffolding))
    let source = assetSource()
    #expect(GeneratedLaunchInputs.supports(source))
    let changes = [
        source + "\nlet eager = setenv(\"MODE\", \"other\", 1)",
        source + "\nstruct ProcessInfo {}",
        source + "\n@_silgen_name(\"setenv\") func mutate()",
        source.replacingOccurrences(of: "private class ResourceBundleClass {}", with: "private class ResourceBundleClass { init() { mutate() } }"),
        source.replacingOccurrences(of: "static let accent", with: "static var accent"),
        source.replacingOccurrences(of: "static let accent", with: "@MainActor static let accent"),
        source.replacingOccurrences(of: "name: \"AccentColor\"", with: "name: environmentName()"),
        source.replacingOccurrences(of: "name: \"AccentColor\"", with: #"name: "\(environmentName())""#),
        source.replacingOccurrences(of: "bundle: resourceBundle", with: "bundle: otherBundle"),
        source.replacingOccurrences(of: "Foundation.Bundle(for:", with: "Other.Bundle(for:"),
        source.replacingOccurrences(of: "private let resourceBundle = Foundation.Bundle.module", with: "private let resourceBundle = environmentBundle()"),
        source.replacingOccurrences(of: "import Foundation", with: "import Foundation\nimport Other"),
        source.replacingOccurrences(of: "static let accent =", with: "static let accent: DeveloperToolsSupport.ColorResource ="),
        source + "\nextension DeveloperToolsSupport.ImageResource {}",
        source.replacingOccurrences(of: "extension DeveloperToolsSupport.ImageResource {", with: "extension DeveloperToolsSupport.ImageResource { func extra() {}"),
    ]
    for (index, changed) in changes.enumerated() {
        #expect(!GeneratedLaunchInputs.supports(changed), "Unmodeled generated syntax \(index)")
    }
}

@Test func generatedLaunchInputsRejectMissingSDKTypeInventory() {
    let complete = SwiftSourceSnapshot.parse("import Foundation\n", path: "Input.swift", module: "App")
    #expect(GeneratedLaunchInputs.unshadowedSDKTypes(in: [complete]))
    var missingBindings = complete
    missingBindings.ownershipTypeBindings = nil
    var missingAliases = complete
    missingAliases.typeAliases = nil
    for incomplete in [missingBindings, missingAliases] {
        #expect(!GeneratedLaunchInputs.unshadowedSDKTypes(in: [complete, incomplete]))
        #expect(!GeneratedLaunchInputs.unshadowedSDKTypes(in: [incomplete, complete]))
    }
}

@Test func generatedLaunchInputsRevalidateBytesProducerAndPath() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("generated-launch-" + UUID().uuidString)
        .standardizedFileURL.resolvingSymlinksInPath()
    defer { try? FileManager.default.removeItem(at: root) }
    let derived = root.appendingPathComponent("DerivedData")
    let relative = "Build/Intermediates.noindex/App.build/DerivedSources/GeneratedAssetSymbols.swift"
    let file = derived.appendingPathComponent(relative)
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    let bytes = Data(assetSource().utf8)
    try bytes.write(to: file)
    let inputs = ["generator": "xcode-actool-symbols-v1\ninstalled-actool", "captureHelper": "captured-helper"]
    let repository = ["Assets.xcassets/Contents.json": "blob"]
    let boundary = GeneratedSourceBoundary(module: "App", logicalPath: "<DerivedData>/" + relative,
        contentDigest: XcodeGraphCache.digest(bytes), generatorIdentity: try XcodeGraphCache.key(inputs),
        repositoryInputs: try XcodeGraphCache.key(repository), repositoryInputFiles: repository,
        hasPhysicalLocations: true, generatorInputs: inputs)
    var artifact = XcodeBuildArtifact(revision: "head", context: [:], toolchain: "explicit unit-test double",
        buildLogDigest: "log", buildSettingsDigest: "settings", productsDirectory: derived.appendingPathComponent("Build/Products").path,
        xctestrun: "Tests.xctestrun", products: [:])
    var snapshot = XcodeTestGraph(targets: [], tests: [])
    snapshot.dependencies = DependencyGraph()
    snapshot.generatedSourceBoundaries = ["App": [boundary]]
    snapshot.unsupportedSourceInputs = ["Other": ["Opaque.swift"]]
    let audit = try SwiftTestingRuntimeAudit.inspect(snapshot)
    #expect(audit.generatedSourceBoundaries == snapshot.generatedSourceBoundaries)
    #expect(audit.unsupportedSourceInputs == snapshot.unsupportedSourceInputs)
    let encoded = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(audit)) as? [String: Any])
    #expect(encoded["generatedSourceBoundaries"] != nil)
    #expect(encoded["unsupportedSourceInputs"] != nil)
    try GeneratedLaunchInputs.validate(boundary, artifact: artifact)
    for failure in ["generator", "repository", "physical", "digest", "traversal", "legacy", "unmodeledBytes"] {
        var changed = boundary
        switch failure {
        case "generator": changed.generatorInputs?["generator"] = "arbitrary-script"
        case "repository": changed.repositoryInputFiles?["Other"] = "other"
        case "physical": changed.hasPhysicalLocations = false
        case "digest": changed.contentDigest = "different"
        case "traversal": changed.logicalPath = "<DerivedData>/Build/Intermediates.noindex/../Generated.swift"
        case "legacy": changed.generatorInputs = nil
        case "unmodeledBytes":
            let extra = bytes + Data("\nlet hook = setenv(\"MODE\", \"other\", 1)".utf8)
            try extra.write(to: file)
            changed.contentDigest = XcodeGraphCache.digest(extra)
        default: Issue.record("Unknown control")
        }
        #expect(throws: (any Error).self) { try GeneratedLaunchInputs.validate(changed, artifact: artifact) }
        try bytes.write(to: file)
    }
    try FileManager.default.removeItem(at: file)
    #expect(throws: (any Error).self) { try GeneratedLaunchInputs.validate(boundary, artifact: artifact) }
    let actual = root.appendingPathComponent("Other.swift")
    try bytes.write(to: actual)
    try FileManager.default.createSymbolicLink(at: file, withDestinationURL: actual)
    #expect(throws: (any Error).self) { try GeneratedLaunchInputs.validate(boundary, artifact: artifact) }
    artifact.productsDirectory = root.path
    #expect(throws: (any Error).self) { try GeneratedLaunchInputs.validate(boundary, artifact: artifact) }
}
