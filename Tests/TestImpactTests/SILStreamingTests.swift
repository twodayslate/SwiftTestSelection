// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import Testing
@testable import TestImpact

@Test func streamedSILPreservesLocationsDispatchAndValueFlow() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("input.sil")
    let source = root.appendingPathComponent("Café.swift").path
    let text = """
    // Example.test(), loc "\(source)":1:1
    sil hidden @test : $@convention(thin) () -> () {
      %0 = function_ref @callback : $@convention(thin) () -> (), loc "\(source)":2:1
      %1 = copy_value %0 : $@convention(thin) () -> ()
      %2 = partial_apply [callee_guaranteed] %1() : $@convention(thin) () -> ()
      %3 = apply %2() : $@convention(thin) () -> ()
      %4 = class_method\t%self : $Example, #Example.helper : $@convention(method) () -> ()
      %5 = apply %4() : $@convention(method) () -> (), loc "\(source)":9:1
      %6 = global_addr @global : $*Int, loc "/external/Other.swift":8:1
      %7 = apply %unknown() : $@convention(thin) () -> ()
    } // end sil function 'test'
    sil_vtable Example {
      #Example.helper: (Example) -> () -> () : @helper
    }
    """
    // A line larger than the reader's chunk and non-ASCII bytes at boundaries.
    let input = text.replacingOccurrences(of: "  %0", with: "  // " + String(repeating: "é", count: 100_000) + "\n  %0")
        .replacingOccurrences(of: "\n", with: "\r\n")
    try Data(input.utf8).write(to: file)
    let streamed = try SILParser.parse(file: file, module: "Tests", sourceRoot: root)
    let memory = SILParser.parse(input, module: "Tests", sourceRoot: root)
    for parsed in [streamed, memory] {
        let node = try #require(parsed.functions["test"])
        #expect(node.name == "Example.test()")
        #expect(node.regions == [SourceRegion(path: "Café.swift", startLine: 1, endLine: 9)])
        #expect(node.dependencies == ["callback"])
        #expect(node.dynamicDeclarations == ["Example.helper"])
        #expect(node.uncertainties == ["Dynamic dispatch: class_method Example.helper", "Indirect function invocation", "Global state access", "Shared state access"])
        #expect(parsed.dispatchTargets == ["Example.helper": ["helper"],
            SILModule.argumentInventoryPrefix + "Tests": ["version:1"]])
    }
}

@Test func lineReaderHandlesUTF8BoundariesEmptyLinesAndFinalLine() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    try Data("é\n\n😀\r\nlast".utf8).write(to: file)
    for size in [1, 2, 3, 7, 64 * 1024] {
        var lines: [String] = []
        try SILLineReader.read(file: file, chunkSize: size) { lines.append($0) }
        #expect(lines == ["é", "", "😀\r", "last"])
    }
    try Data([0x61, 0x0a, 0xff]).write(to: file)
    #expect(throws: CocoaError.self) { try SILLineReader.read(file: file, chunkSize: 1) { _ in } }
    try FileManager.default.removeItem(at: file)
    #expect(throws: (any Error).self) { try SILParser.parse(file: file, module: "Tests", sourceRoot: file) }
}

@Test func indexedDispatchBindingPreservesPrefixMatchingAndFallbacks() {
    let names = ["Owner.run()", "Owner.run.getter", "Owner.runner()", "static Owner.run()",
                 "closure #1 in Owner.run()", "Owner.run(_:).nested()", "Owner.value.getter"]
    let region = SourceRegion(path: "Owner.swift", startLine: 1, endLine: 1)
    var graph = DependencyGraph()
    for (index, name) in names.enumerated() {
        graph.functions["f\(index)"] = FunctionNode(id: "f\(index)", module: "App", name: name, regions: [region])
    }
    graph.functions["external"] = FunctionNode(id: "external", module: "SDK", name: "Owner.run()")
    let declarations: Set<String> = ["Owner.run", "Owner.value", "Owner.run(_:)", "Owner.missing"]
    for index in 0..<100 {
        graph.functions["caller\(index)"] = FunctionNode(id: "caller\(index)", module: "Tests", name: "caller\(index)()",
            dependencies: ["existing"], dynamicDeclarations: declarations)
    }
    let source = SwiftSourceSnapshot.parse("class Owner {}", path: "Owner.swift", module: "App")
    XcodeCompilerGraph.bind(tests: [], modules: [:], sources: ["App:Owner.swift": source], graph: &graph)
    for index in 0..<100 {
        let node = graph.functions["caller\(index)"]!
        #expect(node.dependencies == ["existing", "f0", "f1", "f5", "f6"])
        #expect(node.resolvedDynamicDeclarations == ["Owner.run", "Owner.value", "Owner.run(_:)"])
        #expect(node.uncertainties == ["Unresolved project dispatch: Owner.missing"])
    }
}

@Test func asciiFastPathsPreserveUnicodeWhitespaceEscapedPathsAndMalformedLocations() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let path = root.appendingPathComponent("Café\\\"😀.swift").path
    let escaped = path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    let text = """
    \u{a0}// Example.run(), loc "\(escaped)":1:1\u{a0}
    \u{a0}sil hidden @unicode : $@convention(thin) () -> () {\u{a0}
      %0 = function_ref @callback : $@convention(thin) () -> (), loc "\(escaped)":2:1
      %1 = convert_function %0 : $@convention(thin) () -> ()
      %2 = convert_escape_to_noescape %1 : $@convention(thin) () -> ()
      %3 = apply %2() : $@convention(thin) () -> (), loc "\(escaped)":999999999999999999999999:1
      %4 = global_value @value : $Int, loc "\(escaped)":0:1
    \u{2003}} // end sil function 'unicode'\u{2003}
    """
    let parsed = SILParser.parse(text, module: "Tests", sourceRoot: root)
    let node = try #require(parsed.functions["unicode"])
    #expect(node.name == "Example.run()")
    #expect(node.dependencies == ["callback"])
    #expect(node.regions == [.init(path: "Café\\\"😀.swift", startLine: 1, endLine: 2)])
    #expect(node.uncertainties == ["Global state access", "Shared state access"])
}

@Test func dynamicSignaturesRetainOverloadsAndRejectIncompleteCalls() throws {
    let prefix = """
    sil hidden @helper : $@convention(thin) () -> () {
      %0 = objc_method %app, #XCUIElement.screenshot!foreign : (XCUIElement) -> () -> XCUIScreenshot, $@convention(objc_method) (XCUIElement) -> @autoreleased XCUIScreenshot
      %1 = objc_method %app, #XCUIElement.screenshot!foreign : (XCUIElement) -> (Bool) -> Bool, $@convention(objc_method) (ObjCBool, XCUIElement) -> ObjCBool
    """
    for malformed in [false, true] {
        let body = prefix + (malformed ? "\n  %2 = objc_method %app, #XCUIElement.exists!getter.foreign" : "") + "\n} // end sil function 'helper'"
        let node = try #require(SILParser.parse(body, module: "UI", sourceRoot: URL(fileURLWithPath: "/")).functions["helper"])
        #expect(malformed ? node.dynamicCallSignatures == nil : node.dynamicCallSignatures?.count == 2)
        #expect(!ExternalHelperEffects.allowsDynamicCalls(node))
    }
}

@Test func sharedStateCaptureKeepsDeclarationIdentity() {
    let sil = """
    sil @entry : $@convention(thin) () -> () {
      %0 = global_addr @shared : $*Optional<XCUIApplication>
      %1 = ref_element_addr %self : $Suite, #Suite.app
      %2 = tuple ()
      return %2 : $()
    } // end sil function 'entry'
    """
    let graph = SILParser.parse(sil, module: "UI", sourceRoot: URL(fileURLWithPath: "/tmp"))
    #expect(graph.functions["entry"]?.stateAccesses == ["global:shared", "field:Suite.app"])
}

@Test func receiverTypeCaptureRetainsMetatypesAndEnumConstructors() {
    let input = """
    sil hidden @factory : $@convention(thin) (@thick XCUIApplication.Type) -> () {
      %0 = metatype $@thick StatefulApp.Type, loc "/tmp/Tests.swift":1:1
      %1 = metatype $@thin Dictionary<String, Int>.Type
      %2 = value_metatype $@thick XCUIApplication.Type, %object : $XCUIApplication
      %3 = enum $Int, #Int.foreignCase
      %4 = metatype $@objc_metatype XCTWaiter.Type
    } // end sil function 'factory'
    """
    let parsed = SILParser.parse(input, module: "UI", sourceRoot: URL(fileURLWithPath: "/tmp"))
    #expect(parsed.functions["factory"]?.receiverTypeOrigins == ["input:XCUIApplication", "literal:StatefulApp", "literal:Dictionary<String, Int>", "dynamic", "enum:Int.foreignCase", "literal:XCTWaiter"])
    let malformed = input.replacingOccurrences(of: "metatype $@thin Dictionary<String, Int>.Type", with: "metatype $unrecognized")
    #expect(SILParser.parse(malformed, module: "UI", sourceRoot: URL(fileURLWithPath: "/tmp")).functions["factory"]?.receiverTypeOrigins == nil)
}

@Test(arguments: ["unused", "forwarded", "aliased", "unknownBinding", "samePrefix", "nestedSignature"])
func receiverMetatypeInputsExcludeOnlyProvenUnusedValues(kind: String) {
    let extra = kind == "nestedSignature" ? ", @callee_guaranteed (@thick XCUIApplication.Type) -> ()" : ""
    let binding = kind == "unknownBinding" ? "" : "bb0(%0 : $@thick XCUIApplication.Type):"
    let operation = kind == "forwarded" ? "%1 = apply %factory(%0)" : kind == "aliased" ? "%1 = copy_value %0" : kind == "samePrefix" ? "%1 = apply %factory(%01)" : "%1 = tuple ()"
    let sil = """
    sil hidden @factory : $@convention(thin) (@thick XCUIApplication.Type\(extra)) -> () {
    \(binding)
      debug_value %0 : $@thick XCUIApplication.Type, let, name "self"
      \(operation)
    } // end sil function 'factory'
    """
    let node = SILParser.parse(sil, module: "UI", sourceRoot: URL(fileURLWithPath: "/tmp")).functions["factory"]!
    #expect(node.receiverTypeOrigins?.contains("input:XCUIApplication") == !["unused", "samePrefix"].contains(kind))
}

@Test func silMetadataFastPathsPreserveDelimiterAndQuotationRules() {
    let markers = ["", ", loc ", ", scope ", " // ", ", loc", ", scope", " //", " //x", ", locate ", ", loc \u{301}"]
    for instruction in ["", "bb0:", "  %0 = load %1 : $*Int\t", "%2 = function_ref @Café", "%3 = apply %4<τ_0_0>()", "😀"] {
        for first in markers {
            for second in markers {
                let line = instruction + first + "body" + second + "tail"
                let expected = line.components(separatedBy: ", loc ")[0].components(separatedBy: ", scope ")[0]
                    .components(separatedBy: " // ")[0]
                #expect(line.silInstructionPrefix() == expected)
                if let commentFree = line.asciiSILInstructionPrefix(keepingLocations: true) {
                    #expect(commentFree == line.components(separatedBy: " // ")[0])
                }
            }
        }
    }
    // A branch constant can include literal metadata bytes and escaped quotes.
    let instruction = #"%1 = string_literal utf8 "a\" // b, loc c, scope d""#
    #expect(SILBranchReferences.clean("  " + instruction + #", loc "/tmp/Test.swift":1:1"#) == instruction)
    #expect(SILBranchReferences.clean("  %2 = apply %1() // comment") == "%2 = apply %1()")
    for line in ["", " \t\r\n", " global_addr ", "xglobal_addr \u{301}", "global_addr 😀", "\u{A0}x\u{2003}"] {
        #expect(line.containsASCII("global_addr ") == line.contains("global_addr "))
        #expect(line.trimmingSILWhitespace() == line.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

@Test func silOperandScanningPreservesEveryRegexMatch() throws {
    let cases = [
        "", "%", "@", "%%%12 %z_3%X %0 %0", "@@first @second:third @%1\t@last",
        "apply %12<T>(%12, %1) : $@convention(thin) (@owned Foo) -> ()",
        "store %value to [init] %3 : $*τ_0_0", "é @café:%été %\u{301} %17χ @α\u{2003}@β",
        "string_literal utf8 \"%1@quoted:%_2\" // %trailing @comment",
    ] + (0...127).compactMap { value in
        UnicodeScalar(value).map { "%1\($0)X %2 @a\($0)b @c" }
    }
    for (token, pattern, group) in [(SILToken.value, #"%\w+"#, 0), (.symbol, #"@([^\s:]+)"#, 1)] {
        let expression = try NSRegularExpression(pattern: pattern)
        for line in cases {
            var observed: [String] = []
            token.forEach(in: line) { observed.append($0) }
            let expected = expression.matches(in: line, range: NSRange(line.startIndex..., in: line))
                .map { (line as NSString).substring(with: $0.range(at: group)) }
            #expect(observed == expected, "\(line.debugDescription)")
        }
    }
}

@Test func silAssignmentAndKeywordScansPreserveBoundaries() {
    let keys: [StaticString] = ["", " ", " = ", " = load", " = function_ref ", "_method", "apply", "="]
    for line in ["", "=", " = ", "a = b = c", "%2 = load %1", "== = apply", "%τ = apply %a",
                 " = \u{301}x = @name", " = function_ref ", " = function_ref \u{301}", "a_method",
                 "apply\u{301}", "a =  =  = load", "apply\0apply", "x = loadé"] {
        let expected = line.range(of: " = ").map { String(line[$0.upperBound...]) } ?? line
        #expect(line.silRightHandSide() == expected)
        for key in keys {
            let literal = key.description
            #expect(line.containsASCII(key) == (literal.isEmpty || line.contains(literal)))
        }
    }
}

@Test func simpleSILLocationsPreserveFirstMatchAndFullGrammar() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("File.swift").path
    let next = " loc \"\(file)\":99:1"
    let ordinary = " loc \"\(file)\":005:2, scope 1"
    #expect(ordinary.simpleSILLocation()?.line == 5)
    #expect(ordinary.simpleSILLocation()?.path == file)
    #expect(" loc * \"\(file)\":8:1".simpleSILLocation()?.line == 8)
    #expect(" loc \"@__swiftmacro_Test.swift\":7:1".simpleSILLocation()?.path == "@__swiftmacro_Test.swift")

    let cases: [(String, Int?)] = [
        (ordinary + next, 5), (" loc * \"\(file)\":7:0" + next, 7),
        ("\tloc \"\(file)\":3:4", 3), (" alloc " + next, 99),
        (" loc \"\(file)\":8:" + next, 99), (" loc \"\(file)\":9", nil),
        (" loc \"\(file)\":99999999999999999999999999:8" + next, nil),
        (" loc \"\(file)\":0:1" + next, nil),
        (" loc \"relative.swift\":1:1" + next, nil),
        (" loc \"@__swiftmacro_Test.swift\":7:1" + next, nil),
        (" loc * \"@__swiftmacro_Test.swift\":7:1" + next, nil),
        (" loc \"\":1:1" + next, 99),
        (" loc \"\(file)\":9:99999999999999999999999", 9),
        (" loc \"\(file)", nil), (" loc \"\(file)\":", nil)
    ]
    for (annotation, expected) in cases {
        let body = """
        sil hidden @read : $@convention(thin) () -> () {
          %0 = integer_literal $Builtin.Int64, 1,\(annotation)
        } // end sil function 'read'
        """
        let parsed = SILParser.parse(body, module: "Fixture", sourceRoot: root)
        let node = try #require(parsed.functions["read"])
        let regions = expected.map { [SourceRegion(path: "File.swift", startLine: $0, endLine: $0)] } ?? []
        #expect(node.regions == regions, "\(annotation)")
    }
}
