// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

private func functionFreeSIL(_ declarations: String) -> String {
    """
    sil_stage canonical
    import Builtin
    import Swift
    import SwiftShims
    \(declarations)
    // Mappings from '#fileID' to '#filePath':
    //   'Fixture/Declarations.swift' => '/fixture/Declarations.swift'

    """
}

@Test func functionFreeCapturedDeclarationsAndTablesPreserveEvidence() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("function-free-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let fixtures = [
        "reexports": """
        @_exported import CasePathsCore
        public import SwiftSyntax
        """,
        "macros": """
        @attached(extension, conformances: CasePathable)
        @attached(member, names: named(AllCasePaths))
        public macro CasePathable() = #externalMacro(
          module: "CasePathsMacros", type: "CasePathableMacro"
        )
        """,
        "declarations": """
        typealias SendableKeyPath<Root, Value> = KeyPath<Root, Value> & Sendable
        public protocol AccessorMacro {
          static func expansion(of node: some Node, in context: some Context) throws -> [Declaration]
          associatedtype Root : CasePathable
          subscript(root: Self.Root) -> PartialKeyPath<Case<Self.Root>> { get }
        }
        @_spi(Testing) public enum Lexer {}
        """,
        "witnesses": """
        package protocol Marker {}
        extension Box : Marker where Element : Marker {}
        sil_witness_table Imported: Marker module Foreign
        sil_witness_table <Element where Element : Marker> Box<Element>: Marker module Fixture {
          conditional_conformance (Element: Marker): dependent Element
        }
        sil_witness_table Local: Worker module Fixture {
          method #Worker.work: <Self where Self : Worker> (Self) -> () -> () : @$sForeignWork
          associated_type Value: Int
          associated_conformance (Value: Equatable): Int: Equatable module Swift
          base_protocol Marker: Local: Marker module Fixture
        }
        sil_vtable Shell {
          #Shell.work: (Shell) -> () -> () : @$sShellWork
        }
        sil_default_witness_table Worker 1 {
          no_default
        }
        """
    ]
    var files: [URL] = []
    for (name, declarations) in fixtures {
        let file = root.appendingPathComponent(name + ".sil")
        try functionFreeSIL(declarations).write(to: file, atomically: true, encoding: .utf8)
        try CapturedSIL.validateEmptyFragment(file)
        #expect(try SILParser.parse(file: file, module: "Fixture", sourceRoot: root).functions.isEmpty)
        files.append(file)
    }
    let capture = CapturedSIL(modules: ["Fixture": files], fingerprints: try Dictionary(uniqueKeysWithValues: files.map {
        ($0.path, try ArtifactFiles.digest($0))
    }), diagnostics: [])
    let parsed = try #require(try capture.parse(module: "Fixture", sourceRoot: root))
    #expect(parsed.functions.isEmpty)
    #expect(parsed.dispatchTargets["Worker.work"] == ["$sForeignWork"])
    #expect(parsed.dispatchTargets["Worker.work@witness:Local"] == ["$sForeignWork"])
    #expect(parsed.dispatchTargets["Shell.work"] == ["$sShellWork"])
    #expect(parsed.externalWitnesses?["Fixture:Marker@witness:Imported"] == ["Foreign"])
    #expect(CompilerMacroDeclarations.names(in: try String(contentsOf: root.appendingPathComponent("macros.sil"), encoding: .utf8)) == ["CasePathable"])
    try capture.validateFiles()
    try "tampered".write(to: files[0], atomically: true, encoding: .utf8)
    #expect(throws: ImpactError.self) { try capture.parse(module: "Fixture", sourceRoot: root) }
}

@Test func functionFreeCapturedFragmentsRejectMalformedOrExecutableEnvelopes() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("malformed-function-free-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("malformed.sil")
    let malformed = [
        "", "sil_stage canonical\nimport Swift\n",
        functionFreeSIL("@_exported import"),
        functionFreeSIL("public macro Broken()"),
        functionFreeSIL("public macro Broken() = #externalMacro(module: \"Plugin\", type: \"Macro\""),
        functionFreeSIL("print(\"unexpected top-level code\")"),
        functionFreeSIL("#if true\nprint(\"unexpected conditional code\")\n#endif"),
        functionFreeSIL("public func hiddenBody() { fatalError() }"),
        functionFreeSIL("public var hiddenBody: Int { fatalError() }"),
        functionFreeSIL("let value = invokeUnmodeledCode()"),
        functionFreeSIL("#unknownMacro()"),
        functionFreeSIL("sil_global @$sHidden: $Int"),
        functionFreeSIL("sil_witness_table Missing: Marker module Fixture {"),
        functionFreeSIL("sil_witness_table Missing Marker module Fixture {\n}"),
        functionFreeSIL("sil_witness_table Local: Worker module Fixture {\n  unknown_entry ignored\n}"),
        functionFreeSIL("sil_witness_table Local: Worker module Fixture {\n  method #Worker.work: (Local -> () : @$sWork\n}"),
        functionFreeSIL("sil_witness_table Local: Worker module Fixture {\n  method #Worker.work: : @$sWork\n}"),
        functionFreeSIL("sil_vtable Local {\n  #Worker.work: (Local) -> () -> () : @$sWork unexpected_trailing_content\n}"),
        functionFreeSIL("sil_stage canonical"),
        functionFreeSIL("/* unterminated comment"),
        functionFreeSIL("").replacingOccurrences(of: "' => '/fixture/Declarations.swift'", with: "' => '/fixture/Declarations.swift"),
        functionFreeSIL("") + "unexpected trailing content\n"
    ]
    for (index, text) in malformed.enumerated() {
        try text.write(to: file, atomically: true, encoding: .utf8)
        #expect(throws: CapturedSIL.UnsupportedLayout.self, "Malformed fixture \(index)") {
            try CapturedSIL.validateEmptyFragment(file)
        }
    }
}

/// Optional validation of every actual function-free fragment inventoried for
/// #109. The corpus stores captured text; this never invokes a compiler.
@Test func functionFreeConsumerCaptureCorpus() throws {
    guard let path = ProcessInfo.processInfo.environment["IMPACT_FUNCTION_FREE_CORPUS"] else { return }
    struct Fragment: Decodable { var module: String; var path: String; var text: String }
    let fragments = try JSONDecoder().decode([Fragment].self, from: Data(contentsOf: URL(fileURLWithPath: path)))
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("function-free-corpus-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    #expect(!fragments.isEmpty)
    for (index, fragment) in fragments.enumerated() {
        do {
            let file = root.appendingPathComponent("\(index).sil")
            try fragment.text.write(to: file, atomically: true, encoding: .utf8)
            try CapturedSIL.validateEmptyFragment(file)
            #expect(try SILParser.parse(file: file, module: fragment.module, sourceRoot: file.deletingLastPathComponent()).functions.isEmpty)
        } catch {
            Issue.record("Function-free \(fragment.module) at \(fragment.path): \(error)")
        }
    }
}
