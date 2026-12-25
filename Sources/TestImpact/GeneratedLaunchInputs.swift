// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import SwiftParser
import SwiftSyntax

/// A native producer seal alone says nothing about generated Swift effects.
/// This closed contract admits only Apple's package resource accessor and
/// literal asset declarations when reviewing a process-environment input. It
/// grants no startup, resource-reader, callback or cross-test isolation proof.
enum GeneratedLaunchInputs {
    static func unshadowedSDKTypes(in sources: [SwiftSourceSnapshot]) -> Bool {
        sources.allSatisfy { snapshot in
            guard let bindings = snapshot.ownershipTypeBindings, let aliases = snapshot.typeAliases else { return false }
            return ["ProcessInfo", "Bundle", "URL", "Foundation", "DeveloperToolsSupport", "XCUIAutomation", "XCUIApplication"].allSatisfy { name in
                bindings[name] == nil && !aliases.contains(name)
            }
        }
    }

    static func validate(_ boundary: GeneratedSourceBoundary, artifact: XcodeBuildArtifact) throws {
        if boundary.generatorInputs?["generator"] == "xcode-auxiliary-file-v1" {
            // This complete native template reads two resource-lookup overrides;
            // it does not write the process environment. Preserve its bundle and
            // environment dependencies and every independent runtime fallback.
            try GeneratedReferenceInputs.validatePackageAccessor(boundary, artifact: artifact)
            return
        }
        let text = try verifiedText(boundary, artifact: artifact) { $0.hasPrefix("xcode-actool-symbols-v1\n") }
        guard supports(text) else { throw ImpactError("Generated actool bytes contain unmodeled declarations") }
    }

    /// Revalidate the sealed native producer and physical output before a
    /// scope-specific syntax contract examines it. This proves no isolation.
    static func verifiedText(_ boundary: GeneratedSourceBoundary, artifact: XcodeBuildArtifact,
                             allowsGenerator: (String) -> Bool) throws -> String {
        guard let inputs = boundary.generatorInputs,
              let generator = inputs["generator"], allowsGenerator(generator),
              try XcodeGraphCache.key(inputs) == boundary.generatorIdentity,
              let repository = boundary.repositoryInputFiles,
              try XcodeGraphCache.key(repository) == boundary.repositoryInputs,
              boundary.hasPhysicalLocations == true,
              boundary.logicalPath.hasPrefix("<DerivedData>/Build/Intermediates.noindex/"),
              let workspace = artifact.retainedWorkspace else {
            throw ImpactError("Missing captured generated-source provenance")
        }
        let relative = String(boundary.logicalPath.dropFirst("<DerivedData>/".count))
        guard relative.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw ImpactError("Invalid generated input path")
        }
        let derived = workspace.appendingPathComponent("DerivedData").standardizedFileURL.resolvingSymlinksInPath()
        let file = derived.appendingPathComponent(relative)
        guard file.resolvingSymlinksInPath() == file,
              try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]).isRegularFile == true,
              try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            throw ImpactError("Generated input is missing, redirected or nonregular")
        }
        let data = try Data(contentsOf: file)
        guard XcodeGraphCache.digest(data) == boundary.contentDigest,
              let text = String(data: data, encoding: .utf8) else {
            throw ImpactError("Generated source bytes differ or are not UTF-8")
        }
        return text
    }

    static func supports(_ text: String) -> Bool {
        var tree = Parser.parse(source: text)
        guard !tree.hasError else { return false }
        for index in tree.statements.indices {
            guard var declaration = tree.statements[index].item.as(ExtensionDeclSyntax.self) else { continue }
            let type = declaration.extendedType.trimmedDescription
            guard ["DeveloperToolsSupport.ColorResource", "DeveloperToolsSupport.ImageResource"].contains(type) else { return false }
            for member in declaration.memberBlock.members {
                guard let variable = member.decl.as(VariableDeclSyntax.self), variable.bindings.count == 1,
                      let binding = variable.bindings.first,
                      let name = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier,
                      let call = binding.initializer?.value.as(FunctionCallExprSyntax.self),
                      let literal = call.arguments.first?.expression.as(StringLiteralExprSyntax.self),
                      literal.segments.count == 1, literal.segments.first?.is(StringSegmentSyntax.self) == true else { return false }
                let expected = Parser.parse(source: "static let " + name.trimmedDescription + " = " + type +
                    "(name: " + literal.trimmedDescription + ", bundle: resourceBundle)")
                guard let pattern = expected.statements.first?.item,
                      same(Syntax(member.decl), Syntax(pattern)) else { return false }
            }
            declaration.memberBlock.members = []
            tree.statements[index].item = .decl(DeclSyntax(declaration))
        }
        return same(Syntax(tree), Syntax(Parser.parse(source: scaffolding)))
    }

    static func same(_ lhs: Syntax, _ rhs: Syntax) -> Bool {
        guard lhs.kind == rhs.kind else { return false }
        if let token = lhs.as(TokenSyntax.self) { return token.tokenKind == rhs.as(TokenSyntax.self)?.tokenKind }
        return lhs.children(viewMode: .sourceAccurate).elementsEqual(rhs.children(viewMode: .sourceAccurate), by: same)
    }

    static let scaffolding = """
    import Foundation
    #if canImport(DeveloperToolsSupport)
    import DeveloperToolsSupport
    #endif
    #if SWIFT_PACKAGE
    private let resourceBundle = Foundation.Bundle.module
    #else
    private class ResourceBundleClass {}
    private let resourceBundle = Foundation.Bundle(for: ResourceBundleClass.self)
    #endif
    @available(iOS 17.0, macOS 14.0, tvOS 17.0, watchOS 10.0, *)
    extension DeveloperToolsSupport.ColorResource {}
    @available(iOS 17.0, macOS 14.0, tvOS 17.0, watchOS 10.0, *)
    extension DeveloperToolsSupport.ImageResource {}
    """
}
