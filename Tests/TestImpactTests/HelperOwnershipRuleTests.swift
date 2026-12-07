// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

private func captureExport(root: URL, base: String, head: String) throws -> CapturedGitExport {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    try GitChanges.export(base: head, from: root, into: directory)
    return try CapturedGitExport.capture(root: root, revision: head, baseRevision: base, source: directory)
}

@Test func runtimeReadsFollowTheExcludedTestsAndHistoricalDeclarationIdentity() throws {
    let path = "Runner.swift"
    let source = """
    func testDay() {}
    func observe() { readSource(#filePath) }
    func readSource(_ path: String = #filePath) { _ = try? Data(contentsOf: URL(fileURLWithPath: path)) }
    """
    func parse(_ text: String) -> SwiftSourceSnapshot { .parse(text, path: path, module: "UI") }
    let base = parse(source)
    let head = parse("\n\n" + source.replacingOccurrences(of: "readSource(#filePath)", with: "print(0)"))
    var inputs = XCTestSourceFileAccess.RunnerInputs(changedPaths: [path], repositoryModules: ["UI"])
    #expect(inputs.record(base: base, head: head, path: path) == nil)
    func node(_ name: String, _ line: Int) -> FunctionNode {
        .init(id: name, module: "UI", name: name, regions: [.init(path: path, startLine: line, endLine: line)])
    }
    var graph = DependencyGraph(functions: ["test": node("test", 3), "observe": node("observe", 4),
        "read": node("read", 5)], tests: ["day": ["test"]])
    func blocker(_ graph: DependencyGraph) -> String? {
        XCTestSelectorDispatch.compilerBlocker(for: "day", graph: graph, fileInputs: inputs)
    }
    #expect(blocker(graph) == nil)
    for name in ["observe", "read"] {
        graph.functions["test"]?.dependencies = [name]
        #expect(blocker(graph)?.contains(name) == true)
    }
    // A package can receive a caller's source path via an implicit parameter default.
    var external = FunctionNode(id: "package", module: "Library", name: "read")
    external.fileOperandCallees = []
    graph.functions["test"]?.dependencies = ["package"]
    for symbol in ["$s10Foundation4DataV10contentsOf7optionsACAA3URLV_AC14ReadingOptionsVtKcfC",
                   "$sSo12NSFileHandleC14forReadingFromAB10Foundation3URLV_tKcfCTO",
                   "$sSo5fopenySpySo7__sFILEVGSgSPys4Int8VGSg_AItFTo", "getattrlist", "getattrlistat", "fstatat", "fopen"] {
        external.compilerReferences = [symbol]
        graph.functions["package"] = external
        #expect(blocker(graph) != nil)
    }
    var separate = graph
    separate.functions["test"]?.dependencies = []
    separate.tests["other"] = ["package"]
    for test in ["day", "other"] {
        #expect(XCTestSelectorDispatch.compilerBlocker(for: test, graph: separate, fileInputs: inputs) == nil)
    }
    for method in ["XCUIApplication.launch", "XCUIApplication.activate", "XCUIApplication.open", "XCUISystem.open", "XCUISiriService.activate"] {
        var launcher = external
        launcher.compilerReferences = []
        launcher.dynamicDeclarations = [method]
        separate.functions["package"] = launcher
        #expect(blocker(separate) == nil)
        var throughHelper = separate
        throughHelper.functions["test"]?.dependencies = ["package"]
        #expect(blocker(throughHelper)?.contains("unverified runtime file inputs") == true)
    }
    inputs.changedPaths = ["Unrelated.swift"]
    #expect(blocker(graph) == nil)
    // The URL can come from build settings. An SDK or package read need not receive #filePath.
    for symbol in ["$sSo18NSAttributedStringC5UIKitE3url7options18documentAttributesAB10Foundation3URLV_SDySo0aB24DocumentReadingOptionKeyaypGSAySo12NSDictionaryCSgGSgtKcfC",
                   "$sSo18NSAttributedStringC5UIKitE7fileURL7options18documentAttributesAB10Foundation0E0V_SDys11AnyHashableVypGSAySo12NSDictionaryCSgGSgtKcfC",
                   "$sSo18NSAttributedStringC6AppKitE3url7options18documentAttributesAB10Foundation3URLV_SDySo0aB24DocumentReadingOptionKeyaypGSAySo12NSDictionaryCSgGSgtKcfC",
                   "$sSo25NSMutableAttributedStringC3url7options18documentAttributesAB10Foundation3URLV_SDySo012NSAttributedC24DocumentReadingOptionKeyaypGSAySo12NSDictionaryCSgGSgtKcfC",
                   "$s10Foundation3URLV14resourceValues7forKeysAA011URLResourceD0VShySo16NSURLResourceKeyaG_tKF",
                   "$sSo12NSURLSessionC10FoundationE4data4from8delegateAC4DataV_So13NSURLResponseCtAC3URLV_So0A12TaskDelegate_pSgtYaKF",
                   "$sSo12NSURLSessionC10FoundationE8download3for8delegateAC3URLV_So13NSURLResponseCtAC10URLRequestV_So0A12TaskDelegate_pSgtYaKF",
                   "$s10Foundation3URLV13resourceBytesAC05AsyncD0Vvg",
                   "$sSo26CFReadStreamCreateWithFileySo0aB3RefaSgSo011CFAllocatorF0aSg_So8CFURLRefaSgtFTo",
                   "CFReadStreamCreateWithFile", "CFURLCreateDataAndPropertiesFromResource",
                   "$sSo17CGDataProviderRefa3urlABSgSo8CFURLRefa_tcfCTo", "CGDataProviderCreateWithURL",
                   "$sSo17CGDataProviderRefa8filenameABSgSPys4Int8VG_tcfCTo", "CGDataProviderCreateWithFilename"] {
        external.compilerReferences = [symbol]
        graph.functions["package"] = external
        #expect(blocker(graph) != nil)
        separate.functions["package"] = external
        #expect(blocker(separate) == nil)
    }
    // Memory-backed streams are not themselves file readers, but an opaque
    // stream can dispatch to an InputStream subclass's open/read overrides.
    for symbol in ["CFReadStreamCreateWithBytesNoCopy", "CFReadStreamOpen", "CFReadStreamRead"] {
        external.compilerReferences = [symbol]
        graph.functions["package"] = external
        #expect(!XCTestSourceFileAccess.mayReadExternalFile(external, in: graph))
        #expect(blocker(graph)?.contains("Foundation callback") == true)
    }
    for symbol in ["$sSo17CGDataProviderRefa4dataABSgSo06CFDataC0a_tcfCTo", "CGDataProviderCreateWithCFData"] {
        external.compilerReferences = [symbol]
        graph.functions["package"] = external
        #expect(!XCTestSourceFileAccess.mayReadExternalFile(external, in: graph))
        #expect(blocker(graph)?.contains("Foundation callback") == true)
    }
    external.compilerReferences = []
    external.dynamicDeclarations = ["URLSession.dataTask"]
    graph.functions["package"] = external
    #expect(blocker(graph) != nil)
    external.dynamicDeclarations = ["URLSession.shared"]
    external.dynamicCallSignatures = ["objc_method URLSession.shared!getter.foreign : (URLSession.Type) -> () -> URLSession"]
    graph.functions["package"] = external
    #expect(blocker(graph) == nil)
    for method in ["NSAttributedString.init", "NSMutableAttributedString.read"] {
        external.dynamicDeclarations = [method]
        for (parameter, reads) in [("URL, [NSAttributedString.DocumentReadingOptionKey : Any]", true), ("String", false), ("Data, [:]", false)] {
            external.dynamicCallSignatures = ["objc_method " + method + "!foreign : (Self) -> (" + parameter + ") -> Self"]
            #expect(XCTestSourceFileAccess.mayReadExternalFile(external, in: graph) == reads)
        }
    }
    for method in ["NSData.init", "NSMutableData.init"] {
        external.dynamicDeclarations = [method]
        for (parameter, reads) in [("String", true), ("String, NSData.ReadingOptions", true),
                                   ("String, NSData.Base64DecodingOptions", false), ("Data", false)] {
            external.dynamicCallSignatures = ["objc_method " + method + "!initializer.foreign : (Self.Type) -> (" + parameter + ") -> Self?"]
            #expect(XCTestSourceFileAccess.mayReadExternalFile(external, in: graph) == reads)
        }
        external.dynamicCallSignatures = ["class_method " + method + "!allocator : (Self.Type) -> (String) -> Self?"]
        #expect(!XCTestSourceFileAccess.mayReadExternalFile(external, in: graph))
    }
    for statement in ["_ = try? NSAttributedString(url: u, options: [:], documentAttributes: nil)",
                      "consume(NSAttributedString.init(url:options:documentAttributes:))",
                      "consume(NSAttributedString.init(fileURL:options:documentAttributes:))",
                      "_ = CFReadStreamCreateWithFile(nil, u as CFURL)", "consume(CFReadStreamCreateWithFile)",
                      "consume(CFURLCreateDataAndPropertiesFromResource)", "_ = CGDataProvider(url: u as CFURL)",
                      "consume(CoreGraphics.CGDataProvider.init(url:))", "_ = CGDataProvider(filename: u.path)",
                      "consume(CGDataProvider.init(filename:))", "consume(CGDataProviderCreateWithFilename)",
                      "consume(getattrlist)", "consume(getattrlistat)", "consume(fstatat)",
                      "_ = DispatchIO(type: .random, path: path, oflag: 0, mode: 0, queue: q) { _ in }",
                      "consume(DispatchIO.init(type:path:oflag:mode:queue:cleanupHandler:))",
                      "_ = NSMutableData(contentsOfMappedFile: name)", "consume(NSData.init(contentsOfMappedFile:))",
                      "consume(NSURLConnection.sendSynchronousRequest(_:returning:))", "_ = NSURLConnection(request: req, delegate: nil)"] {
        let text = parse("func read(_ u: URL) { " + statement + " }")
        #expect(text.ownershipFileObservations == text.units.map(\.region), "\(statement)")
    }
    #expect(parse("func text() { _ = NSAttributedString(string: \"local\") }").ownershipFileObservations == [])
    #expect(parse("func stream() { consume(CFReadStreamCreateWithBytesNoCopy) }").ownershipFileObservations == [])
    #expect(parse("func memory(_ d: CFData) { _ = CGDataProvider(data: d) }").ownershipFileObservations == [])
    #expect(parse("func display(_ name: String) { _ = Title(filename: name) }").ownershipFileObservations == [])
    #expect(parse("func display(_ name: String) { _ = Title(contentsOfMappedFile: name); _ = Custom.sendSynchronousRequest(name) }").ownershipFileObservations == [])
    let metadata = parse("func read(_ url: URL) { _ = try? url.resourceValues(forKeys: [.fileSizeKey]) }")
    #expect(metadata.ownershipFileObservations == metadata.units.map(\.region))
    #expect(inputs.record(base: base, head: parse("func testDay() {}"), path: path) != nil)
}

@Test func runtimeFileEvidenceFollowsOpaqueURLParameters() throws {
    let sil = """
    sil hidden @caller : $@convention(thin) () -> () {
      %0 = function_ref @external : $@convention(c) (Optional<CFURL>) -> Int32
      %1 = function_ref @make : $@convention(method) (@thin URL.Type) -> @out Optional<URL>
      %2 = function_ref @memory : $@convention(c) (CFData) -> Optional<CGDataProvider>
      %3 = function_ref @local : $@convention(thin) (@in_guaranteed URL) -> ()
      %4 = function_ref @factory : $@convention(thin) () -> @owned @callee_guaranteed (URL) -> ()
      %5 = function_ref @callbackThenURL : $@convention(thin) (@callee_guaranteed (Int) -> (), @guaranteed NSURL) -> ()
    } // end sil function 'caller'
    sil hidden @local : $@convention(thin) (@in_guaranteed URL) -> () {
    } // end sil function 'local'
    """
    let parsed = SILParser.parse(sil, module: "UI", sourceRoot: FileManager.default.temporaryDirectory)
    let packed = try GraphArchive.decodeValue(SILModule.self, from: GraphArchive.encodeValue(parsed))
    let graph = DependencyGraph(functions: packed.functions)
    var caller = try #require(graph.functions["caller"])
    #expect(caller.fileOperandCallees == ["external", "local", "callbackThenURL"])
    #expect(XCTestSourceFileAccess.mayReadExternalFile(caller, in: graph))
    caller.fileOperandCallees?.subtract(["external", "callbackThenURL"])
    caller.fileOperandCallees?.formUnion(["$s10Foundation3URLV14absoluteStringSSvg", "$s10Foundation3URLV19_bridgeToObjectiveCSo5NSURLCyF"])
    #expect(!XCTestSourceFileAccess.mayReadExternalFile(caller, in: graph))
    caller.dynamicCallSignatures = ["objc_method Provider.read!foreign : (Provider) -> (NSURL) -> Data"]
    #expect(XCTestSourceFileAccess.mayReadExternalFile(caller, in: graph))
    caller.dynamicCallSignatures = ["objc_method Provider.location!foreign : (Provider) -> () -> NSURL"]
    #expect(!XCTestSourceFileAccess.mayReadExternalFile(caller, in: graph))
    for dispatch in ["class_method", "super_method", "witness_method", "objc_method"] {
        caller.dynamicCallSignatures = [dispatch + " Loader.load : (Loader) -> (URLRequest) throws -> Data"]
        #expect(XCTestSourceFileAccess.mayReadExternalFile(caller, in: graph))
        caller.dynamicCallSignatures = [dispatch + " Loader.read : (Loader) -> (UnsafePointer<CChar>?) -> Data"]
        #expect(XCTestSourceFileAccess.mayReadExternalFile(caller, in: graph))
        caller.dynamicCallSignatures = [dispatch + " Loader.request : (Loader) -> () -> URLRequest"]
        #expect(!XCTestSourceFileAccess.mayReadExternalFile(caller, in: graph))
    }
    caller.dynamicCallSignatures = ["witness_method Loader.load"]
    #expect(XCTestSourceFileAccess.mayReadExternalFile(caller, in: graph))
}

@Test func archivedFileArgumentsDistinguishMissingFromAuditedEmptyInventories() throws {
    let inputs = XCTestSourceFileAccess.RunnerInputs(changedPaths: ["Runner.swift"], repositoryModules: ["UI"])
    let sil = """
    sil hidden @caller : $@convention(thin) () -> () {
      %0 = function_ref @opaque : $@convention(c) (Int32) -> Int32
    } // end sil function 'caller'
    """
    let module = SILParser.parse(sil, module: "UI", sourceRoot: FileManager.default.temporaryDirectory)
    let captured = try #require(module.functions["caller"])
    #expect(captured.fileOperandCallees == [])
    let incomplete = SILParser.parse(sil.replacingOccurrences(of: " : $@convention(c) (Int32) -> Int32", with: ""),
                                     module: "UI", sourceRoot: FileManager.default.temporaryDirectory)
    #expect(incomplete.functions["caller"]?.fileOperandCallees == nil)
    // Early sparse captures cannot prove that all contributions to this function
    // were scanned, even when they recorded a positive reference to a local body.
    let legacyJSON = """
    {"id":"caller","module":"UI","name":"caller","regions":[],"dependencies":["opaque"],
     "compilerReferences":["opaque"],"urlArgumentReferences":["local"],"uncertainties":[],
     "dynamicDeclarations":[],"resolvedDynamicDeclarations":[]}
    """
    let legacy = try JSONDecoder().decode(FunctionNode.self, from: Data(legacyJSON.utf8))
    #expect(legacy.fileOperandCallees == nil)
    let urlOnlyJSON = legacyJSON.replacingOccurrences(of: #""urlArgumentReferences":["local"]"#, with: #""urlArgumentInventory":[]"#)
    let urlOnly = try JSONDecoder().decode(FunctionNode.self, from: Data(urlOnlyJSON.utf8))
    #expect(urlOnly.fileOperandCallees == nil)
    let previousJSON = urlOnlyJSON.replacingOccurrences(of: "urlArgumentInventory", with: "fileArgumentInventory")
    let previous = try JSONDecoder().decode(FunctionNode.self, from: Data(previousJSON.utf8))
    #expect(previous.fileOperandCallees == nil)
    var mixed = captured
    mixed.mergeEvidence(legacy)
    #expect(mixed.fileOperandCallees == nil)
    var reverse = legacy
    reverse.mergeEvidence(captured)
    #expect(reverse.fileOperandCallees == nil)
    func blocker(_ node: FunctionNode, extra: [String: FunctionNode] = [:]) throws -> String? {
        var graph = DependencyGraph(functions: extra, tests: ["day": ["caller"]])
        graph.functions[node.id] = node
        let fragment = SILModule(functions: graph.functions, dispatchTargets: [:])
        graph.functions = try GraphArchive.decodeValue(SILModule.self, from: GraphArchive.encodeValue(fragment)).functions
        #expect(graph.functions[node.id]?.fileOperandCallees == node.fileOperandCallees)
        return XCTestSelectorDispatch.compilerBlocker(for: "day", graph: graph, fileInputs: inputs)
    }
    #expect(try blocker(captured) == nil)
    #expect(try blocker(mixed)?.contains("cannot verify the file inputs") == true)
    #expect(try blocker(urlOnly)?.contains("cannot verify the file inputs") == true)
    #expect(try blocker(previous)?.contains("cannot verify the file inputs") == true)
    let leaf = FunctionNode(id: "opaque", module: "UI", name: "audited locally")
    #expect(try blocker(mixed, extra: ["opaque": leaf]) == nil)
    var assertion = legacy
    assertion.dependencies = ["$s6XCTest14XCTAssertEqual___4file4lineyxyKXK_xyKXKSSyXKs12StaticStringVSutSQRzlF"]
    assertion.compilerReferences = assertion.dependencies
    #expect(try blocker(assertion)?.contains("unverified protocol witness") == true)
}

@Test func ownershipRequiresBoundComparisonWitnessesAtEverySpecialization() throws {
    let path = "Tests.swift"
    let equal = "$s6XCTest14XCTAssertEqual___4file4lineyxyKXK_xyKXKSSyXKs12StaticStringVSutSQRzlF"
    func blocker(_ symbols: Set<String>, _ calls: Set<String>?, shadow: String = "", imports: Set<String>? = [],
                 sites: Set<String>? = nil, definition: String? = nil) throws -> String? {
        let source = SwiftSourceSnapshot.parse("import XCTest\nfunc test() {}\n" + shadow, path: path, module: "UI")
        let key = "UI:" + path
        let extensions = XCTestSourceFileAccess.RunnerInputs.formattingExtensionTypes(in: [[key: source]], runnerKeys: [key])
        var inputs = XCTestSourceFileAccess.RunnerInputs(changedPaths: [path], repositoryModules: ["UI"], formattingExtensions: extensions)
        try #require(inputs.record(base: source, head: source, path: path) == nil)
        var node = FunctionNode(id: definition ?? "caller", module: "UI", name: "test()",
            regions: definition == nil ? [.init(path: path, startLine: 2, endLine: 2)] : [])
        node.dependencies = symbols; node.compilerReferences = symbols; node.receiverGenericCalls = calls
        node.assertionFormattingSites = sites
        node.fileOperandCallees = []
        var graph = DependencyGraph(functions: [node.id: node], tests: ["test": [node.id]])
        graph.compilerImplicitImports = imports.map { ["UI": $0] }
        return XCTestSelectorDispatch.compilerBlocker(for: "test", graph: graph, fileInputs: inputs)
    }
    for symbol in SDKReceiverContracts.comparisonConsumers {
        let arguments = symbol.hasSuffix("SFRzlF") ? "Double" : "Int"
        #expect(try blocker([symbol], [symbol + "\t" + arguments]) == nil)
        #expect(try blocker([symbol], [symbol + "\t" + arguments, symbol + "\tSourceProbe"])?.contains("protocol witness") == true)
        #expect(try blocker([symbol], nil)?.contains("protocol witness") == true)
        #expect(try blocker([symbol], [])?.contains("protocol witness") == true)
    }
    #expect(try blocker([equal], [equal + "\tArray<Optional<String>>"]) == nil)
    #expect(try blocker([equal], [equal + "\tArray<Optional<SourceProbe>>"]) != nil)
    #expect(try blocker([equal], [equal + "\tString"], shadow: "struct String {}") != nil)
    #expect(try blocker([equal], [equal + "\tInt"], imports: ["OtherModule"]) != nil)
    #expect(try blocker([equal], [equal + "\tOptional<String>"], shadow: "extension Optional: @retroactive TextOutputStreamable {}") != nil)
    #expect(try blocker([equal], [equal + "\tInt"], shadow: "struct Label: CustomStringConvertible {}") == nil)
    #expect(try blocker([equal], [equal + "\tInt"], shadow: "extension Optional: @retroactive TextOutputStreamable {}") == nil)
    #expect(try blocker([equal], [equal + "\tArray<Optional<Int>>"], shadow: "extension Optional: @retroactive TextOutputStreamable {}") != nil)
    #expect(try blocker([equal], [equal + "\tInt"], shadow: "extension Swift.Int: @retroactive TextOutputStreamable {}") != nil)
    #expect(try blocker([equal], [equal + "\tInt8"], shadow: "extension Swift.CChar: @retroactive TextOutputStreamable {}") != nil)
    let contains = "$sSTsSQ7ElementRpzrlE8containsySbABF"
    let copy = "$sSaySayxGqd__c7ElementQyd__RszSTRd__lufC"
    let sorted = "$sSTsSL7ElementRpzrlE6sortedSayABGyF"
    #expect(try blocker([contains], [contains + "\tArray<Optional<String>>"]) == nil)
    let collectionUses = [
        (contains, "ArraySlice<String>", "Array<SourceProbe>"),
        ("$sSlsSQ7ElementRpzrlE10firstIndex2of0C0QzSgAB_tF", "Array<Int>", "Array<SourceProbe>"),
        ("$sSTsSQ7ElementRpzrlE13elementsEqualySbqd__STRd__AAQyd__ABRSlF", "Array<Int>, Set<Int>", "Array<Int>, ProjectSequence<Int>"),
        (sorted, "Array<Int>", "Array<Array<Int>>"),
        (sorted, "Dictionary<String, SourceProbe>.Keys", "Dictionary<SourceProbe, String>.Keys"),
        (sorted, "Dictionary<String, Int>.Values", "Dictionary<Int, SourceProbe>.Values"),
        ("$sSMsSkRzSL7ElementSTRpzrlE4sortyyF", "Array<Int>", "Array<SourceProbe>"),
        ("$sSMsSkRzrlE4sort2byySb7ElementSTQz_ADtKXE_tKF", "Array<SourceProbe>", "ProjectCollection<Int>"),
        (copy, "T, ContiguousArray<T>", "Int, ProbeSequence"),
        ("$sSmsE2peoiyyxz_qd__tSTRd__7ElementQyd__ABRtzlFZ", "Array<Int>, Array<Int>", "Array<Int>, ProbeSequence"),
        ("$sSmsE14removeSubrangeyyqd__SXRd__5BoundQyd__5IndexRtzlF", "Array<Int>, Range<Int>", "Array<Int>, ProjectRange"),
        ("$sSMsE6swapAtyy5IndexQz_ACtF", "Array<Int>", "Set<Int>"),
        ("$sSMsSkRzrlE7shuffle5usingyqd__z_tSGRd__lF", "Array<Int>, SystemRandomNumberGenerator", "Array<Int>, ProjectGenerator"),
        ("$sSSySSxcSTRzSJ7ElementRtzlufC", "Array<Character>", "CharacterSequence"),
        ("$sSTsE8contains5whereS2b7ElementQzKXE_tKF", "Array<SourceProbe>", "ProjectSequence<Int>"),
        ("$sSh8containsySbxF", "Int", "SourceProbe"),
        ("$sShyShyxGqd__nc7ElementQyd__RszSTRd__lufC", "Int, Array<Int>", "Int, ProjectSequence<Int>"),
        ("$sSDyq_Sgxcig", "Int, SourceProbe", "SourceProbe, Int"),
        ("$sSDsSQR_rlE2eeoiySbSDyxq_G_ABtFZ", "Int, String", "Int, SourceProbe"),
        ("$sSN8containsySbxF", "Int", "SourceProbe"),
        ("$sSasSQRzlE2eeoiySbSayxG_ABtFZ", "String", "SourceProbe")
    ]
    for (symbol, closed, custom) in collectionUses {
        #expect(try blocker([symbol], [symbol + "\t" + closed]) == nil)
        #expect(try blocker([symbol], [symbol + "\t" + closed, symbol + "\t" + custom]) != nil)
        #expect(try blocker([symbol], []) != nil)
    }
    #expect(try blocker([copy], [copy + "\t(key: String, value: Int), Dictionary<String, Int>"], shadow: "enum Int {}") == nil)
    #expect(try blocker([copy], [copy + "\t(Int) -> Bool, Array<(Int) -> Bool>"]) == nil)
    #expect(try blocker([copy], [copy + "\tInt, Array<Int>.ProjectSequence<Int>"]) != nil)
    #expect(try blocker([copy], [copy + "\tInt, Array<Int>"], shadow: "enum Array {}") != nil)
    #expect(try blocker([copy], [copy + "\tInt, Range<Int>"], shadow: "enum Int {}") != nil)
    #expect(try blocker([sorted], [sorted + "\tDictionary<String, Int>.Keys"], shadow: "enum Int {}") == nil)
    #expect(try blocker([sorted], [sorted + "\tDictionary<String, (Int) -> Bool>.Keys"]) == nil)
    #expect(try blocker([sorted], [sorted + "\tDictionary.Keys<String, Int>"]) != nil)
    #expect(try blocker([sorted], [sorted + "\tDictionary<String, Int>.Keys"], shadow: "enum Dictionary {}") != nil)
    let stockMap = "$sSlsE3mapySayqd__Gqd__7ElementQzqd_0_YKXEqd_0_YKs5ErrorRd_0_r0_lF"
    #expect(try blocker([copy], [copy + "\tT, ContiguousArray<T>"], shadow: "enum ContiguousArray {}", definition: stockMap) == nil)
    #expect(try blocker([copy], [copy + "\tT, ProbeSequence"], definition: stockMap) != nil)
    #expect(try blocker([copy], [copy + "\tT, ContiguousArray<T>"], definition: "unknown body") != nil)
    for owner in ["$sSh", "$sSD"] {
        for accessor in ["5countSivg", "7isEmptySbvg", "8capacitySivg"] {
            let symbol = owner + accessor
            let arguments = owner == "$sSh" ? "SourceProbe" : "SourceProbe, Int"
            #expect(try blocker([symbol], [symbol + "\t" + arguments]) == nil)
        }
    }
    let describe = "$sSD11descriptionSSvg"
    #expect(try blocker([describe], [describe + "\tString, SourceProbe"]) != nil)
    #expect(try blocker([describe], [describe + "\tString, Int"], shadow: "extension Swift.Int: @retroactive TextOutputStreamable {}") != nil)
    #expect(try blocker([contains], [contains + "\tSourceSequence<Int>"]) != nil)
    #expect(try blocker([contains], [contains + "\tArray<Int>"], shadow: "struct Array<T> {}") != nil)
    let stringSequence = "$sSSySSxcSTRzSJ7ElementRtzlufC"
    #expect(try blocker([stringSequence], [stringSequence + "\tArray<Character>"], shadow: "struct String {}") != nil)
    let concatenate = "$sSmsE2peoiyyxz_qd__tSTRd__7ElementQyd__ABRtzlFZ"
    #expect(try blocker([concatenate], [concatenate + "\tSet<Int>, Array<Int>"]) != nil)
    let shuffle = "$sSMsSkRzrlE7shuffle5usingyqd__z_tSGRd__lF"
    #expect(try blocker([shuffle], [shuffle + "\tArray<Int>, SystemRandomNumberGenerator"], shadow: "struct SystemRandomNumberGenerator {}") != nil)
    #expect(try blocker([shuffle], [shuffle + "\tSet<Int>, SystemRandomNumberGenerator"]) != nil)
    #expect(try blocker([shuffle], [shuffle + "\tArray<Int>"]) != nil)
    #expect(try blocker([equal], [equal + "\tString"], sites: [equal + "\tSourceProbe\tTests.swift:2"]) != nil)
}

@Test func collectionCallbacksAuthenticateCompilerCapturedProtocolRoles() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = """
    import XCTest
    struct Generator: RandomNumberGenerator { mutating func next() -> UInt64 { 0 } }
    extension Set: @retroactive MutableCollection {
        public subscript(position: Index) -> Element { get { first! } set {} }
    }
    final class Cases: XCTestCase {
        func testProjectGenerator() { var a = [1, 2]; var g = Generator(); a.shuffle(using: &g) }
        func testProjectMutable() { var a: Set<Int> = [1, 2]; a.swapAt(a.startIndex, a.index(after: a.startIndex)) }
        func testStockGenerator() { var a = [1, 2]; var g = SystemRandomNumberGenerator(); a.shuffle(using: &g) }
        func testStockMutable() { var a = [1, 2]; a.swapAt(0, 1) }
        func testStockValues() { var a = [1: 2, 3: 4].values; a.swapAt(a.startIndex, a.index(after: a.startIndex)) }
        func testStockSequence() { _ = Set([1, 2]).sorted() }
    }
    """
    let path = "Cases.swift", key = "UI:" + path
    let methods = ["ProjectGenerator", "ProjectMutable", "StockGenerator", "StockMutable", "StockValues", "StockSequence"]
    let tests = methods.map { "UI/Cases/test" + $0 + "()" }
    let current = try boundaryGraph([path: source], tests: tests, root: root)
    let graph = try #require(current.dependencies), file = try #require(current.sources[key])
    let formatting = XCTestSourceFileAccess.RunnerInputs.formattingExtensionTypes(in: [[key: file]], runnerKeys: [key])
    var inputs = XCTestSourceFileAccess.RunnerInputs(changedPaths: [path], repositoryModules: ["UI"], formattingExtensions: formatting)
    try #require(inputs.record(base: file, head: file, path: path) == nil)
    for (method, test) in zip(methods, tests) {
        let reason = XCTestSelectorDispatch.compilerBlocker(for: test, graph: graph, fileInputs: inputs)
        if method.hasPrefix("Project") { #expect(reason?.contains("protocol witness") == true, "\(method): \(reason ?? "")") }
        else { #expect(reason == nil, "\(method): \(reason ?? "")") }
    }
}

@Test func dictionaryViewWitnessesBindTheNestedTypeAcrossRevisions() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let path = "Views.swift", file = root.appendingPathComponent(path)
    let otherPath = "Other.swift", other = root.appendingPathComponent(otherPath)
    let otherSource = SwiftSourceSnapshot.parse("struct Other {}", path: otherPath, module: "UI")
    try Data("struct Other {}".utf8).write(to: other)
    let compiler = try CommandRunner.run("xcrun", ["--find", "swiftc"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let sdk = try CommandRunner.run("xcrun", ["--sdk", "macosx", "--show-sdk-path"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    func compile(shadowing view: String? = nil) throws -> (SwiftSourceSnapshot, DependencyGraph) {
        let keys = view == "Keys" ? "Dictionary<Int, Int>.Keys()" : "dictionary.keys"
        let values = view == "Values" ? "Dictionary<Int, Int>.Values()" : "dictionary.values"
        var source = """
        enum Keys {}
        extension Other { enum Values {} }
        func copyKeys(_ dictionary: [Int: Int]) -> [Int] { Array(\(keys)) }
        func sortKeys(_ dictionary: [Int: Int]) -> [Int] { \(keys).sorted() }
        func copyValues(_ dictionary: [Int: Int]) -> [Int] { Array(\(values)) }
        func sortValues(_ dictionary: [Int: Int]) -> [Int] { \(values).sorted() }
        """
        if let view {
            source += """

            typealias Table<Key: Hashable, Value> = Dictionary<Key, Value>
            extension \(view == "Keys" ? "Dictionary" : "Table") {
                struct \(view): Sequence {
                    func makeIterator() -> IndexingIterator<[Int]> { [42].makeIterator() }
                }
            }
            """
        }
        try Data(source.utf8).write(to: file)
        let sil = try CommandRunner.run(compiler, ["-frontend", "-module-name", "UI", "-emit-silgen", "-g", "-sdk", sdk, "-primary-file", file.path, other.path], at: root).text
        var graph = DependencyGraph(functions: SILParser.parse(sil, module: "UI", sourceRoot: root).functions)
        graph.compilerImplicitImports = ["UI": []]
        return (SwiftSourceSnapshot.parse(source, path: path, module: "UI"), graph)
    }
    let (stock, stockGraph) = try compile()
    for view in ["Keys", "Values"] {
        let (custom, customGraph) = try compile(shadowing: view)
        for (base, head, graph, hasShadow) in [(stock, stock, stockGraph, false), (stock, custom, customGraph, true), (custom, stock, stockGraph, true)] {
            var inputs = XCTestSourceFileAccess.RunnerInputs(changedPaths: [path], repositoryModules: ["UI"], sourceRevisions: [
                ["UI:" + path: base, "UI:" + otherPath: otherSource], ["UI:" + path: head, "UI:" + otherPath: otherSource]
            ])
            try #require(inputs.record(base: base, head: head, path: path) == nil)
            for name in ["copyKeys", "sortKeys", "copyValues", "sortValues"] {
                let caller = try #require(graph.functions.values.first { $0.name.hasPrefix(name + "(") })
                let operand = "Dictionary<Int, Int>." + (name.hasSuffix("Keys") ? "Keys" : "Values")
                let call = name.hasPrefix("copy") ? "$sSaySayxGqd__c7ElementQyd__RszSTRd__lufC\tInt, " : "$sSTsSL7ElementRpzrlE6sortedSayABGyF\t"
                #expect(caller.receiverGenericCalls?.contains(call + operand) == true)
                #expect(inputs.hasUnverifiedRuntimeWitness(caller, in: graph) == (hasShadow && name.hasSuffix(view)), "\(name) / \(view)")
            }
        }
    }
}

@Test func runtimeFileEvidenceRecordsDirectCPathInputs() throws {
    let signatures = [
        "@convention(c) (UnsafePointer<Int8>) -> Int32",
        "@convention(c) (Int32, Swift.Optional<Swift.UnsafeMutablePointer<Swift.CChar>>) -> ()",
        "@convention(c) (Optional<@convention(c) (Int32) -> Int32>, @guaranteed UnsafePointer<CChar>) -> ()",
        "@convention(c) () -> Optional<UnsafePointer<Int8>>",
        "@convention(c) (Optional<@convention(c) (Int32, UnsafePointer<CChar>) -> UnsafePointer<Int8>>, Int32) -> ()",
        "@convention(thin) (UnsafePointer<Int8>, @convention(c) (Int32) -> ()) -> Int32",
        "@convention(c) (UnsafePointer<UnsafePointer<Int8>>, UnsafeRawPointer, UnsafePointer<UInt8>) -> ()",
        "@convention(c) (Other.UnsafePointer<Int8>, UnsafeMutablePointer<Other.CChar>, @out UnsafePointer<Int8>) -> ()",
        "@convention(method) (@guaranteed NSURLRequest, @guaranteed Provider) -> ()",
        "@convention(thin) (Optional<@callee_guaranteed (URLRequest) -> URLRequest>) -> URLRequest",
        "@convention(thin) (NSURLRequest.CachePolicy, URLRequest.Type) -> URLRequest",
        "@convention(method) (Bool, @guaranteed Provider) -> @owned Optional<UnsafePointer<Int8>>",
        "@convention(thin) (Array<(URL, @callee_guaranteed () -> ())>) -> ()",
        "@convention(thin) (@callee_guaranteed () -> @out Optional<URL>) -> ()",
        "@convention(thin) <T where T.Element == (Int) -> Int> (@guaranteed T, UnsafePointer<Int8>) -> ()",
        "@convention(method) (UnsafePointer<Int8>, @guaranteed Loader) -> ()"
    ]
    let instructions = signatures.enumerated().map { "  %\($0.offset) = function_ref @f\($0.offset) : $" + $0.element }
    func parse(_ instructions: [String]) throws -> FunctionNode {
        let lines = ["sil hidden @caller : $@convention(thin) () -> () {"] + instructions + ["} // end sil function 'caller'"]
        return try #require(SILParser.parse(lines.joined(separator: "\n"), module: "UI", sourceRoot: FileManager.default.temporaryDirectory).functions["caller"])
    }
    #expect(try parse(instructions).fileOperandCallees == ["f0", "f1", "f2", "f5", "f8", "f9", "f12", "f13", "f14", "f15"])
    #expect(try parse(instructions + ["  %9 = function_ref @bad : $@convention(c) (Optional<UnsafePointer<Int8>) -> Int32"]).fileOperandCallees == nil)
    #expect(try parse(instructions + ["  %9 = function_ref @bad : $@convention(c) (UnsafePointer<Int8> -> Int32"]).fileOperandCallees == nil)

    let graph = DependencyGraph(functions: [:])
    for line in ["  %0 = function_ref", "  %0 = dynamic_function_ref [unrecognized] @reader : $@convention(thin) (URL) -> ()"] {
        let unknown = try parse([line])
        #expect(unknown.fileOperandCallees == nil)
        #expect(XCTestSourceFileAccess.hasUnverifiedFileArguments(unknown, in: graph))
    }
    #expect(try parse([#"  %0 = string_literal utf8 "x = function_ref text""#]).fileOperandCallees == [])
    var caller = try parse(["  %0 = function_ref @strcmp : $@convention(c) (UnsafePointer<Int8>, UnsafePointer<Int8>) -> Int32"])
    #expect(caller.fileOperandCallees == ["strcmp"])
    #expect(!XCTestSourceFileAccess.mayReadExternalFile(caller, in: graph))
    caller.fileOperandCallees = ["strcmp_path"]
    #expect(XCTestSourceFileAccess.mayReadExternalFile(caller, in: graph))
    caller.fileOperandCallees = nil
    #expect(!XCTestSourceFileAccess.hasUnverifiedFileArguments(caller, in: graph))
}

@Test func runtimeFileEvidenceResolvesEachAppendOverload() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("Runner.swift"), store = root.appendingPathComponent("store")
    let object = root.appendingPathComponent("Runner.o")
    let source = """
    import Foundation
    import CoreGraphics
    struct Reader { func append(contentsOf input: [Int]) {} }
    func filenameProvider(_ url: URL) -> CGDataProvider? { CGDataProvider(filename: url.path) }
    func memoryProvider(_ bytes: CFData) -> CGDataProvider? { CGDataProvider(data: bytes) }
    func walkTree(_ path: UnsafePointer<CChar>) -> Int32 { ftw(path, { _, _, kind in kind }, 5) }
    func compareBytes(_ lhs: UnsafePointer<CChar>, _ rhs: UnsafePointer<CChar>) -> Int { strlen(lhs) + Int(strcmp(lhs, rhs)) }
    func copyString(_ p: UnsafePointer<CChar>) -> String { String(cString: p) }
    func dispatchPath(_ path: String) -> DispatchIO? { DispatchIO(type: .random, path: path, oflag: O_RDONLY, mode: 0, queue: .main) { _ in } }
    func mappedFile(_ path: String) -> NSData? { NSData(contentsOfMappedFile: path) }
    func mutableFile(_ path: String) -> NSMutableData? { NSMutableData(contentsOfFile: path) }
    func base64Data(_ text: String) -> NSData? { NSData(base64Encoded: text, options: []) }
    func fetch(_ request: URLRequest) throws -> Data { try NSURLConnection.sendSynchronousRequest(request, returning: nil) }
    @_silgen_name("loadExternalRequest") func loadRequest(_ request: URLRequest)
    func forwardRequest(_ request: URLRequest) { loadRequest(request) }
    func request(_ url: URL) -> URLRequest { URLRequest(url: url) }
    func prepareRequest(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("fixture", forHTTPHeaderField: "X-Client")
        return request
    }
    func requestParts(_ r: URLRequest) -> (URL?, String?) { (r.url, r.httpMethod) }
    func urlPath(_ url: URL) -> String { url.path(percentEncoded: false) }
    func urlComponents(_ url: URL) {
        _ = url.absoluteURL.absoluteString
        _ = (url.path, url.host, url.port, url.user, url.password, url.query, url.fragment)
        _ = (url.path(), url.host(), url.user(), url.password(), url.query(), url.fragment())
    }
    func arrayOnly() { var a = [1]; a.append(contentsOf: [2]); a.append(contentsOf: [3]) }
    func arrays(_ parameter: [Int]) { var a = [1]; let b = [2]; a.append(contentsOf: b); a.append(contentsOf: parameter) }
    func mutated() { var a = [1]; var b = [2]; b.append(3); a.append(contentsOf: b) }
    func nestedArrays(_ tuples: [(Int, [Int])], _ maps: [[String: Int]], _ callbacks: [(Int, Int) -> Bool]) {
        var a: [(Int, [Int])] = []; a.append(contentsOf: tuples)
        var b: [[String: Int]] = []; b.append(contentsOf: maps)
        var c: [(Int, Int) -> Bool] = []; c.append(contentsOf: callbacks)
    }
    func named(_ input: Swift.Array<Int>) { var a = [1]; var b: Array<Int> = [2]; b.append(3); a.append(contentsOf: b); a.append(contentsOf: input) }
    enum Shadow { struct Array<T>: Sequence { func makeIterator() -> Swift.Array<T>.Iterator { [].makeIterator() } } }
    func shadowed(_ input: Shadow.Array<Int>) { var a = [1]; a.append(contentsOf: input) }
    func both(_ r: Reader) { var a = [1]; a.append(contentsOf: [2]); r.append(contentsOf: [3]) }
    func fromURL(_ u: URL) { var a = [1]; a.append(contentsOf: [2]); _ = try? Data(contentsOf: u) }
    func sequence<S: Sequence>(_ s: S) where S.Element == Int { var a = [1]; a.append(contentsOf: s) }
    """
    try Data(source.utf8).write(to: file)
    let compiler = URL(fileURLWithPath: try CommandRunner.run("xcrun", ["--find", "swiftc"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines))
    let sil = try CommandRunner.run(compiler.path, ["-module-name", "UI", "-parse-as-library", "-emit-silgen", "-g",
                                                    "-index-store-path", store.path, "-index-unit-output-path", object.path, file.path], at: root).text
    func parse(_ source: String) -> SwiftSourceSnapshot { .parse(source, path: "Runner.swift", module: "UI") }
    var head = parse(source)
    let positions = Set(head.units.compactMap(\.fileObservationAppendSites).flatMap { $0 })
    #expect(positions.count == 13)
    head.indexedArrayAppendSites = IndexedReferences.matching(XCTestSourceFileAccess.arrayAppendUSR, at: positions, file: file, module: "UI", compiler: compiler,
                                                              store: store.path, output: object.path)
    #expect(head.indexedArrayAppendSites?.count == 12)
    let types = Set(head.units.compactMap(\.fileObservationArrayTypeSites).flatMap { $0 })
    #expect(types.count == 3)
    head.indexedArrayTypeSites = IndexedReferences.matching("s:Sa", at: types, file: file, module: "UI", compiler: compiler,
                                                            store: store.path, output: object.path)
    #expect(head.indexedArrayTypeSites?.count == 2)
    func inputs(_ current: SwiftSourceSnapshot, _ original: SwiftSourceSnapshot, reuse: Bool = true) throws -> XCTestSourceFileAccess.RunnerInputs {
        var inputs = XCTestSourceFileAccess.RunnerInputs(changedPaths: ["Runner.swift"], repositoryModules: ["UI"])
        try #require(inputs.record(base: original, head: current, path: "Runner.swift", reuseFileBindings: reuse) == nil)
        return inputs
    }
    func node(_ name: String) throws -> FunctionNode {
        let unit = try #require(head.units.first { $0.helperCallableName == name })
        return .init(id: name, module: "UI", name: name, regions: [unit.region])
    }
    let old = parse("\n" + source)
    let verified = try inputs(head, old)
    let compiled = SILParser.parse(sil, module: "UI", sourceRoot: root)
    let graph = DependencyGraph(functions: compiled.functions)
    for (name, reads) in [("filenameProvider(", true), ("memoryProvider(", false), ("walkTree(", true), ("compareBytes(", false),
                          ("copyString(", false), ("dispatchPath(", true), ("mappedFile(", true), ("mutableFile(", true),
                          ("base64Data(", false), ("fetch(", true), ("forwardRequest(", true), ("request(", false),
                          ("prepareRequest(", false), ("requestParts(", false), ("urlPath(", false), ("urlComponents(", false)] {
        let node = try #require(compiled.functions.values.first { $0.name.hasPrefix(name) })
        #expect(XCTestSourceFileAccess.mayReadExternalFile(node, in: graph) == reads)
        if name == "prepareRequest(" || name == "urlComponents(" {
            var legacy = node
            legacy.fileOperandCallees = nil
            #expect(!XCTestSourceFileAccess.hasUnverifiedFileArguments(legacy, in: graph))
        }
    }
    let nested = try #require(compiled.functions.values.first { $0.name.hasPrefix("nestedArrays(") })
    #expect(nested.receiverGenericCalls?.filter { $0.hasPrefix(XCTestSourceFileAccess.arrayAppend + "\t") }.count == 3)
    #expect(!verified.observesSource(nested))
    #expect(!verified.canReadFiles(nested))
    var array = try node("arrayOnly")
    #expect(!verified.observesSource(array))
    #expect(try !verified.observesSource(node("arrays")))
    var mutated = try node("mutated")
    mutated.compilerReferences = [XCTestSourceFileAccess.arrayAppend]
    mutated.receiverGenericCalls = [XCTestSourceFileAccess.arrayAppend + "\tInt, Array<Int>"]
    #expect(!verified.observesSource(mutated))
    #expect(!verified.canReadFiles(mutated))
    #expect(try !verified.observesSource(node("named")))
    var missingTypes = head
    missingTypes.indexedArrayTypeSites = nil
    #expect(try inputs(missingTypes, old).observesSource(node("named")))
    for name in ["both", "fromURL", "sequence", "shadowed"] { #expect(try verified.observesSource(node(name))) }
    array.compilerReferences = [XCTestSourceFileAccess.arrayAppend]
    array.receiverGenericCalls = [XCTestSourceFileAccess.arrayAppend + "\tInt, Array<Int>"]
    #expect(!verified.canReadFiles(array))
    array.receiverGenericCalls?.insert(XCTestSourceFileAccess.arrayAppend + "\tInt, ReaderSequence")
    #expect(verified.canReadFiles(array))
    #expect(try inputs(head, old, reuse: false).observesSource(array))
    let historicalReader = parse(source.replacingOccurrences(of: "var a = [1]; a.append(contentsOf: [2]); a.append(contentsOf: [3])",
        with: "_ = try? Data(contentsOf: URL(fileURLWithPath: #filePath))"))
    #expect(try inputs(head, historicalReader).observesSource(array))
    head.indexedArrayAppendSites = nil
    #expect(try inputs(head, old).observesSource(array))
}

@Test func runtimeFileEvidenceBindsContextualURLInitializers() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("Runner.swift"), store = root.appendingPathComponent("store"), object = root.appendingPathComponent("Runner.o")
    let source = """
    import Foundation
    import CoreGraphics
    import Darwin
    struct Other { init(url: URL) { print(url) } }
    struct Model { let filename: String }
    func observedLength() -> Int32 { var byte: UInt8 = 0; return Int32(getxattr("input", "fixture", &byte, 1, 0, 0)) }
    struct DefaultedURL { let url: String; var length: Int32 = observedLength() }
    struct DefaultedFile { let filename: String; var length: Int32 = observedLength() }
    func defaultedURL(_ p: String) -> DefaultedURL { .init(url: p) }
    func defaultedFile(_ p: String) -> DefaultedFile { .init(filename: p) }
    struct ReadingModel { init(filename: String) { var info = stat(); _ = fstatat(AT_FDCWD, filename, &info, 0) } }
    func model(_ path: String) -> Model { .init(filename: path) }
    func readingModel(_ path: String) -> ReadingModel { .init(filename: path) }
    func request(_ u: URL) -> URLRequest { .init(url: u) }
    func both(_ u: URL) { let _: URLRequest = .init(url: u); let _: CGDataProvider? = .init(url: u as CFURL) }
    func other(_ u: URL) -> Other { .init(url: u) }
    func filename(_ path: String) -> CGDataProvider? { .init(filename: path) }
    func explicit(_ path: String) -> CGDataProvider? { CGDataProvider(filename: path) }
    func mixed(_ u: URL) { let _: URLRequest = .init(url: u); var a = [1]; a.append(contentsOf: [2]) }
    func reads(_ u: URL) { let _: URLRequest = .init(url: u); _ = try? Data(contentsOf: u) }
    """
    try Data(source.utf8).write(to: file)
    let compiler = URL(fileURLWithPath: try CommandRunner.run("xcrun", ["--find", "swiftc"], at: root).text.trimmingCharacters(in: .whitespacesAndNewlines))
    let sil = try CommandRunner.run(compiler.path, ["-module-name", "UI", "-parse-as-library", "-emit-silgen", "-g",
                                                    "-index-store-path", store.path, "-index-unit-output-path", object.path, file.path], at: root).text
    let graph = DependencyGraph(functions: SILParser.parse(sil, module: "UI", sourceRoot: root).functions)
    // The memberwise allocator only assembles the fields. The caller invokes
    // a separate default argument generator to obtain the second field.
    for name in ["DefaultedURL.init(url:length:)", "DefaultedFile.init(filename:length:)"] {
        let allocator = try #require(graph.functions.values.first { $0.name == name })
        #expect(allocator.hasModeledDiscoveryInstructions == true && allocator.compilerReferences == [] && allocator.mayDestroyValue == false)
        #expect(graph.functions.values.contains { $0.name == "default argument 1 of " + name })
    }
    func parse(_ source: String) -> SwiftSourceSnapshot { .parse(source, path: "Runner.swift", module: "UI") }
    var head = parse(source)
    let sites = Set(head.units.compactMap(\.fileObservationInitializerSites).flatMap { $0 })
    #expect(sites.count == 10)
    head.indexedFileInitializers = IndexedReferences.resolved(at: sites, file: file, module: "UI",
                                                            compiler: compiler, store: store.path, output: object.path)
    #expect(head.indexedFileInitializers?.count == 10)
    let appendSites = Set(head.units.compactMap(\.fileObservationAppendSites).flatMap { $0 })
    head.indexedArrayAppendSites = IndexedReferences.matching(XCTestSourceFileAccess.arrayAppendUSR, at: appendSites, file: file, module: "UI",
                                                             compiler: compiler, store: store.path, output: object.path)
    func readers(_ current: SwiftSourceSnapshot, base: SwiftSourceSnapshot, reuse: Bool = true, compiled: DependencyGraph = graph) throws -> Set<String> {
        var inputs = XCTestSourceFileAccess.RunnerInputs(changedPaths: ["Runner.swift"], repositoryModules: ["UI"])
        try #require(inputs.record(base: base, head: current, path: "Runner.swift", reuseFileBindings: reuse, graph: compiled) == nil)
        return Set(current.units.compactMap { unit in
            guard let name = unit.helperCallableName else { return nil }
            let node = FunctionNode(id: name, module: "UI", name: name, regions: [unit.region])
            return inputs.observesSource(node) ? name : nil
        })
    }
    let base = parse("\n" + source)
    let retained: Set<String> = ["both", "defaultedURL", "defaultedFile", "other", "readingModel", "filename", "explicit", "reads"]
    let capturedReaders = try readers(head, base: base)
    #expect(capturedReaders == retained)
    let contextual: Set<String> = ["request", "mixed", "model"]
    #expect(try readers(head, base: base, reuse: false) == retained.union(contextual))
    #expect(try readers(head, base: base, compiled: .init()) == retained.union(["model"]))
    let changed = parse(source.replacingOccurrences(of: "func request(_ u: URL) -> URLRequest { .init(url: u) }",
        with: "func request(_ u: URL) -> URLRequest { _ = CGDataProvider(filename: u.path); return .init(url: u) }"))
    #expect(try readers(head, base: changed).contains("request"))
    head.indexedArrayAppendSites = nil
    #expect(try readers(head, base: base) == retained.union(["mixed"]))
    head.indexedFileInitializers = nil
    #expect(try readers(head, base: base) == retained.union(contextual))
}

@Test func reviewedHelperOwnershipIsLocalToOneFallback() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let fixture = ReviewedOwnershipFixture(root: root)
    let inputs = try fixture.prepare()
    let expected = try fixture.verifyDirectSelection(inputs)

    let policies = try verifyFixtureStateReview(current: inputs.current, evidence: inputs.evidence, base: inputs.base, rule: inputs.rule,
        observer: fixture.observer, calendar: fixture.calendar, future: fixture.future, expected: expected)
    try verifyOwnershipReplay(current: inputs.current, evidence: inputs.evidence, root: root, base: inputs.base, rule: inputs.rule,
        grouped: policies.grouped, resetPolicies: policies.resets, calendar: fixture.calendar, future: fixture.future, expected: expected)
    verifyOwnershipFallbacks(current: inputs.current, evidence: inputs.evidence, base: inputs.base, rule: inputs.rule,
                             observer: fixture.observer, calendar: fixture.calendar)
    try verifyArchiveSubstitution(current: inputs.current, root: root, before: inputs.before, after: inputs.after,
                                  calendar: fixture.calendar, write: fixture.write, git: fixture.git)
}

@Test func reviewedOwnershipRuntimeEffectsRequireExactReviewAndPreserveSourceReaders() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let fixture = ReviewedOwnershipFixture(root: root)
    let inputs = try fixture.prepare(calendarBody: "let app = XCUIApplication(); app.launch()")
    var current = inputs.current, source = inputs.evidence, rule = inputs.rule
    try authenticateOwnershipReviewBuild(&current)
    func select() -> ImpactReport {
        current.mappings?.helperOwnershipRules = [rule]
        source.mappings = current.mappings
        return XcodeHeadOnlySelector.select(current: current, source: source,
            changes: [.init(path: "Package.swift")], baseRevision: inputs.base)
    }
    let denied = select()
    #expect(Set(denied.selectedTests) == Set(fixture.tests))
    #expect(denied.helperOwnershipDecisions?.first?.retainedByRuntime?[fixture.calendar]?.contains("Application launched") == true)
    let context = try #require(denied.helperOwnershipDecisions?.first?.runtimeReviewContext)
    rule.runtimeReview = .init(context: context, guarantees: HelperOwnershipRuntimeReview.requiredGuarantees,
        evidence: "Fixture app and SDK effects were reviewed, including callback lifetimes and source access.")
    let accepted = select()
    #expect(accepted.helperOwnershipDecisions?.first?.excludedFromFallback == [fixture.calendar])
    #expect(Set(accepted.selectedTests) == Set([fixture.caller, fixture.observer, fixture.future]))
    let originalGraph = try #require(current.dependencies)
    let entry = try #require(originalGraph.functions.values.first { $0.name == "Calendar.testDay()" }?.id)
    for declaration in ["Process.run", "NSObject.setValue", "XCTest.run"] {
        current.dependencies = originalGraph
        current.dependencies?.functions[entry]?.dynamicDeclarations.insert(declaration)
        let mapping = try #require(current.mappings)
        let reviewedHazard = try #require(HelperOwnershipRuntimeContext.capture(
            current: current, source: source, tests: [fixture.calendar], policy: mapping.expanded(rule)))
        rule.runtimeReview?.context = reviewedHazard
        #expect(Set(select().selectedTests) == Set(fixture.tests), "\(declaration)")
    }
    current.dependencies = originalGraph
    // Even a newly reviewed scope cannot authorize a compiled source reader.
    rule.excluding = [fixture.calendar, fixture.future]
    let mapping = try #require(current.mappings)
    let expandedContext = try #require(HelperOwnershipRuntimeContext.capture(
        current: current, source: source, tests: [fixture.calendar, fixture.future], policy: mapping.expanded(rule)))
    rule.runtimeReview?.context = expandedContext
    let reader = select()
    #expect(reader.helperOwnershipDecisions?.first?.excludedFromFallback == [fixture.calendar])
    #expect(reader.helperOwnershipDecisions?.first?.retainedByRuntime?[fixture.future]?.contains("changed source path") == true)
    #expect(reader.selectedTests == accepted.selectedTests)
    // Scope edits cannot reuse the earlier review, even when source bytes match.
    rule.callers = [fixture.caller, fixture.observer]
    let stale = select()
    #expect(Set(stale.selectedTests) == Set(fixture.tests))
}

@Test func ownershipRuntimeReviewRequiresUnchangedNamedFixtureStates() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let fixture = ReviewedOwnershipFixture(root: root)
    let inputs = try fixture.prepare(calendarBody: "let app = XCUIApplication(); app.launch()")
    var current = inputs.current, source = inputs.evidence, rule = inputs.rule
    try authenticateOwnershipReviewBuild(&current)
    current.mappings?.version = 3
    current.mappings?.fixtures = ["readers": [fixture.observer], "isolated": [fixture.calendar]]
    current.mappings?.fixtureStates = ["note": .init(readerGroups: ["readers"], neverReadsGroups: ["isolated"],
        resetBeforeReadGroups: [], rationale: "Reviewed note-state independence.")]
    rule.sharedState = []
    rule.writesFixtureState = ["note"]
    func select() -> ImpactReport {
        current.mappings?.helperOwnershipRules = [rule]
        source.mappings = current.mappings
        return XcodeHeadOnlySelector.select(current: current, source: source,
            changes: [.init(path: "Package.swift")], baseRevision: inputs.base)
    }
    let context = try #require(select().helperOwnershipDecisions?.first?.runtimeReviewContext)
    rule.runtimeReview = .init(context: context, guarantees: HelperOwnershipRuntimeReview.requiredGuarantees,
        evidence: "Independently reviewed SDK and application effects for the note-state ownership policy.")
    #expect(select().helperOwnershipDecisions?.first?.excludedFromFallback == [fixture.calendar])
    let originalRule = rule, originalMapping = current.mappings
    for scenario in ["removed association", "renamed association", "readers", "reset contract"] {
        rule = originalRule
        current.mappings = originalMapping
        switch scenario {
        case "removed association": rule.writesFixtureState = nil
        case "renamed association":
            current.mappings?.fixtureStates?["other"] = originalMapping?.fixtureStates?["note"]
            rule.writesFixtureState = ["other"]
        case "readers": current.mappings?.fixtures?["readers"] = [fixture.caller, fixture.observer]
        default:
            current.mappings?.fixtures?["readers"] = [fixture.calendar, fixture.observer]
            current.mappings?.fixtureStates?["note"]?.neverReadsGroups = []
            current.mappings?.fixtureStates?["note"]?.resetBeforeReadGroups = ["isolated"]
            current.mappings?.fixtureStates?["note"]?.resetSources = ["Reset.swift": try #require(source.runtimeBoundaryEvidence?.sourceBlobIDs["Reset.swift"])]
        }
        let stale = select()
        let decision = try #require(stale.helperOwnershipDecisions?.first)
        let updated = try #require(decision.runtimeReviewContext)
        // These edits leave the proposed candidate unchanged. They still need
        // a new effect review, independently of fixture-state retention.
        #expect(Set(updated.compiledTests.keys) == [fixture.calendar], "\(scenario)")
        #expect(updated != context, "\(scenario)")
        #expect(Set(stale.selectedTests) == Set(fixture.tests), "\(scenario)")
        #expect(decision.excludedFromFallback.isEmpty, "\(scenario)")
        rule.runtimeReview?.context = updated
        #expect(select().helperOwnershipDecisions?.first?.excludedFromFallback == [fixture.calendar], "\(scenario)")
    }
}

private struct ReviewedOwnershipFixture {
    let root: URL
    let caller = "UI/Notes/testCaller()", observer = "UI/Notes/testObserver()"
    let calendar = "UI/Calendar/testDay()", future = "UI/Calendar/testNewCase()"
    var tests: [String] { [caller, observer, calendar, future] }

    struct Inputs {
        let current: XcodeTestGraph
        let evidence: XcodeHeadOnlySources
        let base: String
        let rule: HelperOwnershipRule
        let before: String
        let after: String
    }

    func write(_ string: String) throws { try Data(string.utf8).write(to: root.appendingPathComponent("Package.swift")) }
    func git(_ args: [String]) throws -> String {
        try CommandRunner.run("git", ["-c", "user.name=Test", "-c", "user.email=test@example.invalid"] + args, at: root)
            .text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func prepare(calendarBody: String = "") throws -> Inputs {
        let before = """
        import XCTest
        final class Notes: XCTestCase {
            func testCaller() -> () { oldHelper() }
            func testObserver() {}
            private func oldHelper() { XCTAssertTrue(true) }
        }
        @MainActor final class Calendar: XCTestCase {
            func testDay() { \(calendarBody) }
            func testNewCase() { _ = callerPathLength() }
            private func callerPathLength(_ path: String = #filePath) -> Int {
                path.utf8.count
            }
        }
        """
        let after = before.replacingOccurrences(of: "oldHelper()", with: "XCTAssertTrue(true)", options: [], range: before.range(of: "oldHelper()"))
            .replacingOccurrences(of: "    private func oldHelper() { XCTAssertTrue(true) }\n", with: "")
        var current = try boundaryGraph(["Package.swift": after], tests: tests, root: root)
        let rule = HelperOwnershipRule(target: "UI", source: "Package.swift", declaration: "Notes.oldHelper",
            callers: [caller], sharedState: [.init(name: "note state", observers: [observer])],
            excluding: [calendar], rationale: "The calendar case initializes its own fixture.")
        current.mappings?.helperOwnershipRules = [rule]
        try write("// swift-tools-version: 6.0\nimport PackageDescription\nlet package = Package(name: \"Fixture\")\n")
        try Data("func resetReceiptStore() {}\n".utf8).write(to: root.appendingPathComponent("Reset.swift"))
        try JSONEncoder().encode(current.mappings).write(to: root.appendingPathComponent(".swift-test-selection.json"))
        _ = try git(["init", "-q"])
        _ = try git(["add", "Package.swift", "Reset.swift", ".swift-test-selection.json"])
        _ = try git(["commit", "-qm", "base with a SwiftPM manifest"])
        try write(before)
        _ = try git(["add", "Package.swift"])
        let deletedSource = "Removed.swift"
        try Data("extension Notes { fileprivate func oldHelper(_ value: Int) {} }".utf8)
            .write(to: root.appendingPathComponent(deletedSource))
        _ = try git(["add", deletedSource])
        _ = try git(["commit", "-qm", "base with sibling overload"])
        _ = try git(["rm", deletedSource])
        _ = try git(["commit", "-qm", "base"])
        let base = try git(["rev-parse", "HEAD"])
        try write(after)
        let added = "public struct Added {}"
        try Data(added.utf8).write(to: root.appendingPathComponent("Added.swift"))
        _ = try git(["add", "Added.swift"])
        _ = try git(["commit", "-qam", "head"])
        current.targets.append(.init(name: "App", productType: "com.apple.product-type.application", sourceFiles: ["Added.swift"]))
        current.modules["App"] = "App"
        current.sources["App:Added.swift"] = SwiftSourceSnapshot.parse(added, path: "Added.swift", module: "App")
        let head = try git(["rev-parse", "HEAD"])
        current.buildArtifact = .init(revision: head, context: [:], toolchain: "fixture", buildLogDigest: "log",
            buildSettingsDigest: "settings", productsDirectory: "", xctestrun: "", products: [:])
        current.buildArtifact?.headOnlyBuildEvidence = .init(buildLogDigest: "log", buildSettingsDigest: "settings", documentation: [],
            gitExport: try captureExport(root: root, base: base, head: head), resourceInputs: ["UnchangedFixtures"], hasOnlySystemClangInputs: true)
        let evidence = try XcodeHeadOnlySources.read(current: current, changes: [.init(path: "Package.swift")], base: base, root: root, mappingPath: ".swift-test-selection.json")
        return Inputs(current: current, evidence: evidence, base: base, rule: rule, before: before, after: after)
    }

    func verifyDirectSelection(_ inputs: Inputs) throws -> [String] {
        let changes = [FileChange(path: "Package.swift")]
        func select(_ graph: XcodeTestGraph, _ source: XcodeHeadOnlySources, changes: [FileChange]) -> ImpactReport {
            XcodeHeadOnlySelector.select(current: graph, source: source, changes: changes, baseRevision: inputs.base)
        }
        #expect(inputs.evidence.runtimeBoundaryEvidence?.addedOnlySourcePaths == ["Added.swift"])
        // Other runtime contracts still see the complete structural uncertainty.
        #expect(inputs.evidence.runtimeBoundaryEvidence?.failure != nil)
        let report = select(inputs.current, inputs.evidence, changes: changes)
        let decision = try #require(report.helperOwnershipDecisions?.first)
        #expect(decision.status == "applied", "\(decision.reason)")
        #expect(decision.excludedFromFallback == [calendar])
        #expect(Set(report.selectedTests) == Set([caller, observer, future]))
        let fullChanges = try GitChanges.readComparison(base: inputs.base, head: inputs.current.buildArtifact!.revision, at: root)
        let fullSources = try XcodeHeadOnlySources.read(current: inputs.current, changes: fullChanges, base: inputs.base,
            root: root, mappingPath: ".swift-test-selection.json")
        #expect(fullSources.diagnostics == ["No base source boundary for Added.swift at \(inputs.base)"])
        let full = select(inputs.current, fullSources, changes: fullChanges)
        #expect(full.helperOwnershipDecisions?.first?.status == "applied")
        // The added app file has no historical compiler body. That separate
        // edit must retain coverage even though the helper proof succeeds.
        #expect(full.selectedTests.contains(calendar))
        var missingExisting = fullSources
        missingExisting.diagnostics.append("No base source boundary for Existing.swift at \(inputs.base)")
        #expect(select(inputs.current, missingExisting, changes: fullChanges).helperOwnershipDecisions?.first?.status == "unproven")
        var readerRule = inputs.rule, readerGraph = inputs.current, readerInputs = inputs.evidence
        readerRule.excluding = [future]
        readerGraph.mappings?.helperOwnershipRules = [readerRule]
        readerInputs.mappings?.helperOwnershipRules = [readerRule]
        let readsSource = select(readerGraph, readerInputs, changes: changes)
        #expect(readsSource.helperOwnershipDecisions?.first?.reason.contains("changed source path") == true)
        #expect(Set(readsSource.selectedTests) == Set(tests))
        readerRule.excluding = [future, calendar]
        readerGraph.mappings?.helperOwnershipRules = [readerRule]
        readerInputs.mappings?.helperOwnershipRules = [readerRule]
        let mixed = select(readerGraph, readerInputs, changes: changes)
        let partial = try #require(mixed.helperOwnershipDecisions?.first)
        #expect(partial.status == "applied")
        #expect(partial.retainedByRuntime?[future]?.contains("changed source path") == true)
        #expect(partial.excludedFromFallback == [calendar])
        #expect(mixed.selectedTests == report.selectedTests)
        let independent = select(inputs.current, inputs.evidence, changes: changes + [.init(path: "Fixture.png")])
        #expect(independent.selectedTests.contains(calendar))
        #expect(independent.diagnostics.contains { $0.code == "head_only_build_input" && $0.tests.contains(calendar) })
        return report.selectedTests
    }
}

private func verifyOwnershipFallbacks(current: XcodeTestGraph, evidence: XcodeHeadOnlySources, base: String,
                                      rule: HelperOwnershipRule, observer: String, calendar: String) {
    for scenario in ["missing policy", "stale head", "unbound exclusion", "dangling root", "partially bound exclusion", "shared observer", "historical caller", "no audit", "copied helper", "copied addition", "unknown copy inputs", "added to UI", "mismatched added blob"] {
        var graph = current, inputs = evidence, policy = rule
        switch scenario {
        case "added to UI": graph.targets[0].sourceFiles.insert("Added.swift")
        case "mismatched added blob": graph.sources["App:Added.swift"]?.sourceBlobIDs = []
        case "missing policy": inputs.mappings?.helperOwnershipRules = nil
        case "stale head": graph.buildArtifact?.revision = base
        case "unbound exclusion": graph.dependencies?.tests[calendar] = []
        case "dangling root": graph.dependencies?.tests[calendar] = ["missing.compiler.root"]
        case "partially bound exclusion": graph.dependencies?.tests[calendar]?.insert("missing.compiler.root")
        case "copied helper": graph.buildArtifact?.headOnlyBuildEvidence?.resourceInputs = ["Package.swift"]
        case "copied addition": graph.buildArtifact?.headOnlyBuildEvidence?.resourceInputs = ["Added.swift"]
        case "unknown copy inputs": graph.buildArtifact?.headOnlyBuildEvidence?.resourceInputs = nil
        case "no audit": inputs.hasAuditedCallerInputs = false
        case "shared observer": policy.sharedState[0].observers = [calendar]
        default: policy.callers = [observer]
        }
        if policy != rule {
            graph.mappings?.helperOwnershipRules = [policy]
            inputs.mappings?.helperOwnershipRules = [policy]
        }
        let denied = XcodeHeadOnlySelector.select(current: graph, source: inputs, changes: [.init(path: "Package.swift")], baseRevision: base)
        #expect(denied.helperOwnershipDecisions?.first?.status == "unproven", "\(scenario)")
        #expect(denied.selectedTests == current.tests.sorted(), "\(scenario)")
        if ["unbound exclusion", "dangling root", "partially bound exclusion"].contains(scenario) {
            #expect(MappingMaintenance.inspect(graph).errors.contains(rule.declaration + ": missing compiled exclusion " + calendar))
        }
    }
}

private func verifyArchiveSubstitution(current: XcodeTestGraph, root: URL, before: String, after: String, calendar: String,
                                       write: (String) throws -> Void, git: ([String]) throws -> String) throws {
    var current = current
    // git archive expands the commit body into a second declaration at base.
    // The identical attribute on the marker-free head does not change its bytes.
    let attributes = root.appendingPathComponent(".gitattributes")
    try Data("*.swift export-subst\n".utf8).write(to: attributes)
    try write(before + "\n// $Format:%b$\n")
    _ = try git(["add", ".gitattributes", "Package.swift"])
    let overload = "extension Notes { fileprivate func oldHelper(_ count: Int) {} }"
    _ = try git(["commit", "-qm", "historical substitution", "-m", "exported source\n" + overload])
    let substitutedBase = try git(["rev-parse", "HEAD"])
    let archive = try CommandRunner.run("git", ["archive", substitutedBase, "--", "Package.swift"], at: root)
    let exported = try CommandRunner.run("tar", ["-xOf", "-", "Package.swift"], at: root, input: archive.stdout)
    #expect(exported.text.contains(overload))
    try write(after)
    _ = try git(["commit", "-qam", "remove helper and substitution"])
    let substitutedHead = try git(["rev-parse", "HEAD"])
    current.buildArtifact?.revision = substitutedHead
    current.buildArtifact?.headOnlyBuildEvidence?.gitExport = try captureExport(root: root, base: substitutedBase, head: substitutedHead)
    current.buildArtifact?.context = ["container": "project", "path": "Fixture.xcodeproj", "scheme": "Fixture",
        "destination": "fixture", "configuration": "", "testPlan": "", "mappings": ".swift-test-selection.json", "sdkAndArchitecture": "fixture"]
    current.buildArtifact?.xctestrun = "Fixture.xctestrun"
    current.buildArtifact?.products = ["Fixture.xctestrun": "fixture"]
    try Data("*.swift -export-subst\n".utf8).write(to: attributes)
    let reviewed = try MappingMaintenance.reviewHeadOnly(graph: current, proposed: #require(current.mappings), repository: root, base: substitutedBase)
    #expect(reviewed.proposed?.errors.contains { $0.contains("Git export") && $0.contains("Package.swift") } == true)
    #expect(reviewed.preview?.after.helperOwnershipDecisions?.first?.status == "unproven")
    #expect(reviewed.preview?.after.selectedTests.contains(calendar) == true)
}

private func verifyFixtureStateReview(current: XcodeTestGraph, evidence: XcodeHeadOnlySources,
                                      base: String, rule: HelperOwnershipRule,
                                      observer: String, calendar: String, future: String, expected: [String]) throws -> (grouped: UIFeatureMappings, resets: [UIFeatureMappings]) {
    let tests = current.tests
    var grouped = try #require(current.mappings)
    grouped.version = 3
    grouped.fixtures = ["calendar": [calendar, future], "readers": [observer], "isolated": [calendar]]
    grouped.fixtureStates = ["note": .init(readerGroups: ["readers"], neverReadsGroups: ["isolated"],
                                           resetBeforeReadGroups: [], rationale: "The calendar fixture never opens notes.")]
    var groupedRule = rule
    groupedRule.excluding = []
    groupedRule.excludingGroups = ["calendar"]
    groupedRule.sharedState = [.init(name: "note state", observers: [], observerGroups: ["readers"])]
    groupedRule.writesFixtureState = ["note"]
    grouped.helperOwnershipRules = [groupedRule]
    func groupedReport(base basePolicy: UIFeatureMappings, head: UIFeatureMappings) -> ImpactReport {
        var graph = current, inputs = evidence
        graph.mappings = head
        inputs.mappings = basePolicy
        return XcodeHeadOnlySelector.select(current: graph, source: inputs, changes: [.init(path: "Package.swift")], baseRevision: base)
    }
    let groupedReportResult = groupedReport(base: grouped, head: grouped)
    #expect(groupedReportResult.selectedTests == expected)
    #expect(groupedReportResult.helperOwnershipDecisions?.first?.retainedByFixtureState == [future: ["note"]])
    for directOverlap in [true, false] {
        var conflict = grouped
        if directOverlap {
            conflict.helperOwnershipRules?[0].callers = ["UI/Calendar"]
        } else {
            conflict.fixtures?["readers"] = ["UI/Calendar"]
        }
        var head = current
        head.mappings = conflict
        let audit = MappingMaintenance.inspect(head)
        #expect(!audit.valid)
        #expect(audit.errors.contains { $0.contains("Declared consumer also appears in exclusions: " + calendar) })
        #expect(groupedReport(base: conflict, head: conflict).helperOwnershipDecisions?.first?.status == "unproven")
    }
    var reset = grouped
    reset.fixtures?["readers"] = [observer, calendar]
    reset.fixtureStates?["note"]?.neverReadsGroups = []
    reset.fixtureStates?["note"]?.resetBeforeReadGroups = ["isolated"]
    reset.fixtureStates?["note"]?.resetSources = ["Reset.swift": try #require(evidence.runtimeBoundaryEvidence?.sourceBlobIDs["Reset.swift"])]
    // An independently declared observer remains protected even if state is reset.
    #expect(groupedReport(base: reset, head: reset).selectedTests == tests.sorted())
    reset.helperOwnershipRules?[0].sharedState = []
    #expect(groupedReport(base: reset, head: reset).selectedTests == expected)
    var staleReset = reset
    staleReset.fixtureStates?["note"]?.resetSources = ["Reset.swift": String(repeating: "a", count: 40)]
    #expect(groupedReport(base: staleReset, head: staleReset).selectedTests == tests.sorted())
    reset.fixtureStates?["other"] = .init(readerGroups: ["calendar"], neverReadsGroups: [], resetBeforeReadGroups: [],
                                          rationale: "Both calendar cases can observe a second persistent store.")
    reset.helperOwnershipRules?[0].writesFixtureState = ["note", "other"]
    #expect(groupedReport(base: reset, head: reset).selectedTests == tests.sorted())

    for change in ["changed members", "observer expansion", "state drift", "missing group", "suite exclusion", "wildcard",
                   "obsolete test", "contradictory reader", "missing state", "old version"] {
        var head = grouped
        switch change {
        case "changed members": head.fixtures?["calendar"] = [calendar]
        case "observer expansion": head.fixtures?["readers"] = [observer, future]
        case "state drift": head.fixtureStates?["note"]?.neverReadsGroups = []
        case "missing group": head.fixtures?["isolated"] = nil
        case "suite exclusion": head.fixtures?["calendar"] = ["UI/Calendar"]
        case "wildcard": head.fixtures?["calendar"] = ["UI/Calendar/test*"]
        case "obsolete test": head.fixtures?["isolated"] = ["UI/Calendar/testRemoved()"]
        case "contradictory reader": head.fixtures?["readers"] = [calendar]
        case "missing state": head.fixtureStates = [:]
        default: head.version = 2
        }
        let base = ["changed members", "observer expansion", "state drift"].contains(change) ? grouped : head
        #expect(groupedReport(base: base, head: head).selectedTests == tests.sorted(), "\(change)")
    }
    var reordered = grouped
    reordered.fixtures?["calendar"] = [future, calendar]
    #expect(groupedReport(base: grouped, head: reordered).selectedTests == expected)
    var archived = current
    archived.mappings = grouped
    #expect(try GraphArchive.decode(GraphArchive.encode(archived)).schemaVersion == 5)
    archived.schemaVersion = 4
    #expect(throws: ImpactError.self) { try GraphArchive.decode(GraphArchive.encode(archived)) }

    return (grouped, [reset, staleReset])
}

private func verifyOwnershipReplay(current: XcodeTestGraph, evidence: XcodeHeadOnlySources, root: URL, base: String,
                                   rule: HelperOwnershipRule, grouped: UIFeatureMappings, resetPolicies: [UIFeatureMappings],
                                   calendar: String, future: String, expected: [String]) throws {
    // Replay both primary and scoped queries through the read-only review entry point.
    var capture = current
    capture.mappings?.helperOwnershipRules = nil
    capture.buildArtifact?.context = ["container": "project", "path": "Sparse/Mobile/Fixture.xcodeproj", "scheme": "Fixture",
        "destination": "fixture", "configuration": "", "testPlan": "", "mappings": ".swift-test-selection.json",
        "sdkAndArchitecture": "fixture"]
    capture.buildArtifact?.xctestrun = "Fixture.xctestrun"
    capture.buildArtifact?.products = ["Fixture.xctestrun": "fixture"]
    let scopes = SelectionScopes(scopes: [.init(name: "ui", paths: ["Package.swift"])])
    let selected = try verifyScopedOwnership(capture: capture, grouped: grouped, root: root, base: base,
        scopes: scopes, calendar: calendar, future: future, expected: expected)
    try verifyOwnershipSourceReviews(capture: capture, grouped: grouped, root: root, base: base, rule: rule)
    try verifyMissingOwnershipComparison(capture: capture, grouped: grouped, root: root, base: base,
                                         scopes: scopes, calendar: calendar)
    try verifyHistoricalOwnership(capture: capture, grouped: grouped, root: root, base: base, rule: rule)
    try verifyOwnershipResetAndRepair(capture: capture, grouped: grouped, resetPolicies: resetPolicies, evidence: evidence,
                                      root: root, base: base, scopes: scopes, selected: selected, expected: expected)
}

private func verifyOwnershipResetAndRepair(capture: XcodeTestGraph, grouped: UIFeatureMappings, resetPolicies: [UIFeatureMappings],
                                           evidence: XcodeHeadOnlySources, root: URL, base: String, scopes: SelectionScopes,
                                           selected: [String], expected: [String]) throws {
    for policy in resetPolicies {
        // Reset.swift is committed but outside the capture's compiler inputs.
        let audit = try MappingMaintenance.reviewHeadOnly(graph: capture, proposed: policy, repository: root, base: base)
        let pin = policy.fixtureStates?["note"]?.resetSources?["Reset.swift"]
        let matches = pin == evidence.runtimeBoundaryEvidence?.sourceBlobIDs["Reset.swift"]
        #expect(audit.proposed?.valid == matches)
        #expect(audit.proposed?.errors.contains { $0.contains("Reset.swift") } == !matches)
    }

    var capture = capture
    capture.mappings = nil
    capture.mappingLoadError = "Malformed JSON"
    let loadError = "Invalid UI mappings: Malformed JSON"
    capture.diagnostics.append(loadError)
    let repair = try MappingMaintenance.reviewHeadOnly(graph: capture, proposed: grouped, repository: root,
                                                      base: base, scopes: scopes)
    let repaired = try #require(repair.preview)
    #expect(repair.proposed?.valid == true)
    #expect(repaired.before.diagnostics.contains { $0.message.contains(loadError) })
    #expect(!repaired.after.diagnostics.contains { $0.message.contains(loadError) })
    #expect(repaired.after.selectedTests == selected)
    #expect(repaired.after.selectionScopes?.first?.report.selectedTests == expected)
    #expect(capture.mappingLoadError == "Malformed JSON")
    capture.diagnostics.append("Unresolved compiler input")
    capture.applyReviewMappings(grouped)
    #expect(capture.diagnostics.contains("Unresolved compiler input"))
}

private func verifyScopedOwnership(capture: XcodeTestGraph, grouped: UIFeatureMappings, root: URL, base: String,
                                   scopes: SelectionScopes, calendar: String, future: String, expected: [String]) throws -> [String] {
    let review = try MappingMaintenance.reviewHeadOnly(graph: capture, proposed: grouped, repository: root,
                                                      base: base, scopes: scopes)
    var invalid = grouped
    invalid.helperOwnershipRules?[0].excludingGroups = ["absentGroup"]
    let invalidReview = try MappingMaintenance.reviewHeadOnly(graph: capture, proposed: invalid, repository: root, base: base)
    #expect(invalidReview.proposed?.valid == false)
    #expect(invalidReview.proposed?.errors.contains { $0.contains("absentGroup") } == true)
    #expect(invalidReview.preview == nil && invalidReview.runComparison == nil)
    #expect(invalidReview.current.errors == review.current.errors)
    let preview = try #require(review.preview)
    let scoped = try #require(preview.after.selectionScopes?.first?.report)
    #expect(scoped.selectedTests == expected)
    #expect(scoped.helperOwnershipDecisions?.first?.status == "applied")
    #expect(review.runComparison?.scopes["ui"]?.delta.removed == [calendar])
    #expect(review.runComparison?.finalExecution == nil)
    #expect(review.runComparison?.scopes["ui"]?.retainedCandidates[future]?.isEmpty == false)
    #expect(capture.mappings?.helperOwnershipRules == nil)
    #expect(review.proposed?.valid == true) // The declaration exists only at base.
    let localProject = root.appendingPathComponent("Other/Mobile/Fixture.xcodeproj")
    try FileManager.default.createDirectory(at: localProject, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("Sparse"), withDestinationURL: root.appendingPathComponent("Other"))
    let redirected = try MappingMaintenance.reviewHeadOnly(graph: capture, proposed: grouped, repository: root, base: base, scopes: scopes)
    #expect(redirected.runComparison?.scopes["ui"]?.delta.removed == [calendar])

    return preview.after.selectedTests
}

private func verifyOwnershipSourceReviews(capture: XcodeTestGraph, grouped: UIFeatureMappings, root: URL, base: String,
                                          rule: HelperOwnershipRule) throws {
    // A capture may have compiled archive-substituted bytes. The Git copy
    // alone cannot verify which declarations belonged to the compiled target.
    var substituted = capture
    substituted.sources["UI:Package.swift"] = .parse("extension Notes { func oldHelper(_ count: Int) {} }",
                                                     path: "Package.swift", module: "UI")
    let substitutedReview = try MappingMaintenance.reviewHeadOnly(graph: substituted, proposed: grouped, repository: root, base: base)
    #expect(substitutedReview.proposed?.valid == false)
    #expect(substitutedReview.proposed?.errors.contains { $0.contains("Package.swift") } == true)

    var typo = grouped
    typo.helperOwnershipRules?[0].declaration = "Notes.missingHelper"
    let typoReview = try MappingMaintenance.reviewHeadOnly(graph: capture, proposed: typo, repository: root, base: base)
    #expect(typoReview.proposed?.valid == false)
    #expect(typoReview.proposed?.errors.contains { $0.contains("Notes.missingHelper") && $0.contains("Package.swift") } == true)

    // A member found in a sibling target source cannot satisfy the named file.
    var misplaced = grouped, extraSource = capture
    extraSource.targets[0].sourceFiles.insert("Reset.swift")
    extraSource.sources["UI:Reset.swift"] = .parse("func resetReceiptStore() {}\n", path: "Reset.swift", module: "UI")
    misplaced.helperOwnershipRules?[0].source = "Reset.swift"
    let misplacedReview = try MappingMaintenance.reviewHeadOnly(graph: extraSource, proposed: misplaced, repository: root, base: base)
    #expect(misplacedReview.proposed?.errors.contains { $0.contains("Package.swift") && $0.contains("Reset.swift") && $0.contains(rule.declaration) } == true)
}

private func verifyMissingOwnershipComparison(capture: XcodeTestGraph, grouped: UIFeatureMappings, root: URL, base: String,
                                             scopes: SelectionScopes, calendar: String) throws {
    var capture = capture
    capture.buildArtifact?.headOnlyBuildEvidence?.gitExport?.comparison = nil
    let legacy = try MappingMaintenance.reviewHeadOnly(graph: capture, proposed: grouped, repository: root, base: base, scopes: scopes)
    let legacyPreview = try #require(legacy.preview)
    for report in [legacyPreview.after, try #require(legacyPreview.after.selectionScopes?.first?.report)] {
        #expect(report.selectedTests.contains(calendar))
        #expect(report.helperOwnershipDecisions?.first?.status == "unproven")
    }
}

private func verifyHistoricalOwnership(capture: XcodeTestGraph, grouped: UIFeatureMappings, root: URL, base: String,
                                      rule: HelperOwnershipRule) throws {
    var capture = capture
    let head = try #require(capture.buildArtifact?.revision)
    func receipt(for ref: String) throws -> CapturedGitExport {
        let revision = try GitChanges.revision(ref, at: root)
        return try captureExport(root: root, base: revision, head: head)
    }
    capture.buildArtifact?.headOnlyBuildEvidence?.gitExport = try receipt(for: base + "^")
    let deleted = try MappingMaintenance.reviewHeadOnly(graph: capture, proposed: grouped, repository: root, base: base + "^")
    #expect(deleted.proposed?.valid == false)
    #expect(deleted.proposed?.errors.contains { $0.contains(rule.declaration) && $0.contains("historical target membership") } == true)
    let attributes = root.appendingPathComponent(".git/info/attributes")
    try Data("Removed.swift export-ignore\n".utf8).write(to: attributes)
    let hidden = try receipt(for: base + "^")
    try FileManager.default.removeItem(at: attributes)
    let pair = try #require(hidden.comparison)
    #expect(pair.omittedTreeChanges == ["Removed.swift"])
    capture.buildArtifact?.headOnlyBuildEvidence?.gitExport = hidden
    let original = try MappingMaintenance.reviewHeadOnly(graph: capture, proposed: grouped, repository: root, base: pair.baseRevision)
    #expect(original.proposed?.errors == [])

    // Early v3 could record exactly this warning for a transformed, visible
    // base source. A matching compiled base can resolve both cases on replay.
    capture.buildArtifact?.headOnlyBuildEvidence?.gitExport?.comparison = .init(version: 3, baseRevision: pair.baseRevision,
        unverifiedSources: pair.unverifiedSources, buildInputs: ["Removed.swift"])
    let uncertain = try MappingMaintenance.reviewHeadOnly(graph: capture, proposed: grouped, repository: root, base: pair.baseRevision)
    #expect(uncertain.proposed?.errors.contains { $0.contains("Removed.swift") } == true)
    let historical = try XcodeBaseSourceCache(root: root, base: pair.baseRevision)
    var compiled = capture
    compiled.buildArtifact?.revision = pair.baseRevision
    compiled.targets.removeAll { $0.name == "App" }
    compiled.sources["UI:Package.swift"] = try historical.regularSnapshot(path: "Package.swift", module: "UI")
    let resolved = try MappingMaintenance.reviewHeadOnly(graph: capture, proposed: grouped, repository: root, base: pair.baseRevision, baseGraph: compiled)
    #expect(resolved.proposed?.errors == [])
    #expect(resolved.preview?.after.selectedTests == uncertain.preview?.after.selectedTests)
    compiled.targets[0].sourceFiles.insert("Removed.swift")
    compiled.sources["UI:Removed.swift"] = try historical.regularSnapshot(path: "Removed.swift", module: "UI")
    let visible = try MappingMaintenance.reviewHeadOnly(graph: capture, proposed: grouped, repository: root, base: pair.baseRevision, baseGraph: compiled)
    #expect(visible.proposed?.errors.contains { $0.contains("Removed.swift") } == true)
    #expect(throws: ImpactError.self) {
        try MappingMaintenance.reviewHeadOnly(graph: capture, proposed: grouped, repository: root, base: base, baseGraph: compiled)
    }
    capture.buildArtifact?.headOnlyBuildEvidence?.gitExport = try receipt(for: base + "^^")
    let manifest = try MappingMaintenance.reviewHeadOnly(graph: capture, proposed: grouped, repository: root, base: base + "^^")
    #expect(manifest.proposed?.errors.contains { $0.contains("Changed build, resource or policy input") && $0.contains("Package.swift") } == true)
}

@Test(arguments: ["surviving", "historical only", "compiler only", "private wrappers", "compiled wrapper caller",
                  "escaped wrapper", "wrapper predicate", "test-prefixed wrapper", "test-prefixed member", "aliased overload"])
func removedHelperRetainsIndirectTestCallers(chain: String) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let inner = "UI/Notes/testInner()", middle = "UI/Notes/testMiddle()", outer = "UI/Notes/testOuter()"
    let other = "UI/Calendar/testOther()"
    // Removing the member rebinds the unchanged call to the file-level function.
    let helperName = chain == "test-prefixed member" ? "testFixture" : "effect"
    let parameters = chain == "test-prefixed member" ? "_ value: Int = 0" : ""
    let member = "    private func \(helperName)(\(parameters)) { XCTFail() }\n"
    let wraps = chain.contains("wrapper")
    let forward = chain == "test-prefixed wrapper" ? "testFixture" : "forwardEffect"
    let compiledOnly = chain == "compiler only" || chain == "compiled wrapper caller"
    var innerBody = wraps ? "prepareFixture()" : "\(helperName)()"
    if chain == "escaped wrapper" { innerBody = "let prepare = prepareFixture; prepare()" }
    let base = """
    import XCTest
    private func \(helperName)() {}
    final class Notes: XCTestCase {
    \(member.dropLast())
        \(wraps ? "private func \(forward)(_ value: Int) { effect() }\n    private func prepareFixture() { \(forward)(1) }" : "")
        func testInner() { \(innerBody) }
        func testMiddle() { testInner() }
        func testOuter() { \(compiledOnly ? "" : "testMiddle()") }
    }
    final class Calendar: XCTestCase {
        func testOther() { \(chain == "wrapper predicate" ? #"_ = NSPredicate(format: "prepareFixture == nil").evaluate(with: self)"# : "") }
    }
    """
    var head = base.replacingOccurrences(of: member, with: "")
    if chain == "historical only" {
        head = head.replacingOccurrences(of: "testOuter() { testMiddle() }", with: "testOuter() {}")
    }
    var files = ["UI.swift": head]
    if chain == "aliased overload" {
        files["Other.swift"] = "private typealias Case = Notes; extension Case { fileprivate func effect(_ count: Int) {} }"
    }
    var graph = try boundaryGraph(files, tests: [inner, middle, outer, other], root: root)
    if compiledOnly {
        let outerID = try #require(graph.dependencies?.tests[outer]?.first { graph.dependencies?.functions[$0]?.name == "Notes.testOuter()" })
        let innerID = try #require(graph.dependencies?.functions.values.first { $0.name == (wraps ? "Notes.prepareFixture()" : "Notes.testInner()") }?.id)
        graph.dependencies?.functions[outerID]?.dependencies.insert(innerID)
    }
    graph.buildArtifact = .init(revision: "head", context: [:], toolchain: "fixture", buildLogDigest: "log",
        buildSettingsDigest: "settings", productsDirectory: "", xctestrun: "", products: [:])
    graph.buildArtifact?.headOnlyBuildEvidence = .init(buildLogDigest: "log", buildSettingsDigest: "settings", documentation: [], resourceInputs: [], hasOnlySystemClangInputs: true)
    var inputs = XcodeHeadOnlySources(base: graph.sources)
    inputs.base["UI:UI.swift"] = SwiftSourceSnapshot.parse(base, path: "UI.swift", module: "UI")
    let blob = try #require(graph.sources["UI:UI.swift"]?.sourceBlobIDs?.first)
    inputs.runtimeBoundaryEvidence = .init(baseRevision: "base", headRevision: "head", changedPaths: ["UI.swift"],
        sourcePaths: ["UI.swift"], regularSourcePaths: ["UI.swift"], sourceBlobIDs: ["UI.swift": blob], structuralFailure: nil, buildInputPaths: [], archiveBuildInputs: [])
    func select(callers: [String], excluding: String) -> ImpactReport {
        graph.mappings?.helperOwnershipRules = [.init(target: "UI", source: "UI.swift", declaration: "Notes." + helperName,
            callers: callers, sharedState: [], excluding: [excluding], rationale: "Separate fixture.")]
        inputs.mappings = graph.mappings
        return XcodeHeadOnlySelector.select(current: graph, source: inputs, changes: [.init(path: "UI.swift")], baseRevision: "base")
    }
    let denied = select(callers: [inner, middle], excluding: outer)
    #expect(denied.helperOwnershipDecisions?.first?.status == "unproven")
    #expect(denied.selectedTests.contains(outer))
    let covered = select(callers: [inner, middle, outer], excluding: other)
    if chain == "aliased overload" {
        #expect(covered.helperOwnershipDecisions?.first?.reason.contains("another file") == true)
    }
    if ["escaped wrapper", "wrapper predicate", "aliased overload"].contains(chain) {
        #expect(covered.helperOwnershipDecisions?.first?.status == "unproven")
        #expect(covered.selectedTests.contains(other))
        return
    }
    #expect(covered.helperOwnershipDecisions?.first?.excludedFromFallback == [other])
    #expect(!covered.selectedTests.contains(other))
}

@Test(arguments: ["implicit", "protocol witness", "selector", "base selector", "head selector", "base suite", "head suite", "base KVC", "head KVC", "base predicate", "head predicate", "base alias", "head alias", "base expression", "head collection", "base sort", "head shadow", "head expectation", "base substitution", "head bound variable", "base bound variable", "autoclosure", "lazy local", "computed local"])
func helperOwnershipKeepsCallersWithoutSpelledEdges(_ scenario: String) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let suite = scenario.hasSuffix("suite")
    let inner = "UI/Notes/testInner()", outer = suite ? "UI/Runner/testOuter()" : "UI/Notes/testOuter()"
    let implicit = scenario == "implicit"
    let deferred = ["autoclosure", "lazy local", "computed local"].contains(scenario)
    let name = implicit ? "callAsFunction" : "effect"
    let member = "    private func " + name + "() { XCTFail() }"
    func source(base: Bool) -> String {
        if scenario == "protocol witness" {
            return """
            import XCTest
            private protocol ReviewIterator: IteratorProtocol where Element == Int {}
            extension ReviewIterator { func next() -> Int? { nil } }
            extension IteratorCase: ReviewIterator { typealias Element = Int }
            fileprivate final class IteratorCase: XCTestCase {
                \(base ? "fileprivate func next() -> Int? { 1 }" : "")
            }
            final class Notes: XCTestCase {
                func testInner() { IteratorCase().next() }
                func testOuter() { for _ in IteratorSequence(IteratorCase()) { return }; XCTFail() }
            }
            """
        }
        let dynamic = base ? scenario != "head selector" : scenario != "base selector"
        let call: String
        if implicit { call = "self()" }
        else if suite { call = (base == (scenario == "base suite")) ? "Notes.defaultTestSuite.run()" : "" }
        else if scenario.hasSuffix("KVC") {
            call = (base == (scenario == "base KVC")) ? #"let lookup = self.value(forKey:); _ = lookup("testInner")"# : ""
        }
        else if scenario.hasSuffix("predicate") {
            if scenario == "base predicate" {
                call = base ? #"_ = NSPredicate(format: "testInner == nil").evaluate(with: self)"# : ""
            } else {
                call = base ? "" : #"let check = NSPredicate(format: "%K == nil", "testInner").evaluate(with:); _ = check(self)"#
            }
        }
        else if scenario.hasSuffix("alias") {
            call = (base == (scenario == "base alias")) ? """
                let subject = self
                let predicate = NSComparisonPredicate(leftExpression: NSExpression(forKeyPath: "testInner"),
                    rightExpression: NSExpression(forConstantValue: nil), modifier: .direct, type: .equalTo, options: [])
                _ = predicate.evaluate(with: subject)
                """ : ""
        }
        else if scenario == "base expression" {
            call = base ? #"_ = NSExpression(forKeyPath: "testInner").expressionValue(with: self, context: nil)"# : ""
        }
        else if scenario == "base sort" {
            call = base ? #"_ = NSSortDescriptor(key: "testInner", ascending: true).compare(self, to: self)"# : ""
        }
        else if scenario == "head shadow" {
            call = base ? "" : """
                typealias String = NSPredicate
                let p = String(format: "testInner == nil")
                _ = XCTNSPredicateExpectation(predicate: p, object: self)
                """
        }
        else if scenario == "base substitution" {
            call = base ? """
                let value = try! NSKeyedUnarchiver.unarchivedObject(ofClass: NSExpression.self, from: Data())!
                let p = NSPredicate(format: "SELF == %@", argumentArray: [value])
                _ = XCTNSPredicateExpectation(predicate: p, object: self)
                """ : ""
        }
        else if scenario.hasSuffix("bound variable") {
            call = (base == (scenario == "base bound variable")) ? """
                func check(_ p: NSPredicate, element: XCUIElement) { _ = p.evaluate(with: element) }
                let p = try! NSKeyedUnarchiver.unarchivedObject(ofClass: NSPredicate.self, from: Data())!
                check(p.withSubstitutionVariables(["target": self]), element: XCUIApplication())
                """ : ""
        }
        else if scenario == "head expectation" {
            call = base ? "" : """
                let p = try! NSKeyedUnarchiver.unarchivedObject(ofClass: NSPredicate.self, from: Data())!
                _ = expectation(for: p, evaluatedWith: self, handler: nil)
                """
        }
        else if scenario == "head collection" {
            call = base ? "" : """
                let p = NSComparisonPredicate(leftExpression: NSExpression(forKeyPath: "testInner"),
                    rightExpression: NSExpression(forConstantValue: nil), modifier: .direct, type: .equalTo, options: [])
                _ = ([self] as NSArray).filtered(using: p)
                """
        }
        else if deferred { call = "pending?()" }
        else { call = dynamic ? #"_ = perform(NSSelectorFromString("testInner"))"# : "" }
        let innerCall: String
        switch scenario {
        case "autoclosure": innerCall = "store(self.effect())"
        case "lazy local": innerCall = "lazy var value: Void = self.effect(); pending = { value }"
        case "computed local": innerCall = "var value: Void { self.effect() }; pending = { value }"
        default: innerCall = implicit ? "" : "effect()"
        }

        return """
        import XCTest
        private func effect() {}
        \(deferred ? "private var pending: (() -> Void)?\nprivate func store(_ body: @autoclosure @escaping () -> Void) { pending = body }" : "")
        \(deferred ? "extension XCTestCase { func effect(_ count: Int = 0) {} }" : "")
        extension XCTestCase { func callAsFunction(_ count: Int = 0) {} }
        final class Notes: XCTestCase {
        \(base ? member : "")
            func testInner() { \(innerCall) }
        \(suite ? "}\nfinal class Runner: XCTestCase {" : "")
            func testOuter() { \(call) }
        }
        """
    }
    let base = try boundaryGraph(["UI.swift": source(base: true)], tests: [inner, outer], root: root)
    var head = try boundaryGraph(["UI.swift": source(base: false)], tests: [inner, outer], root: root)
    if suite {
        let graph = try #require((scenario == "base suite" ? base : head).dependencies)
        #expect(XCTestSelectorDispatch.compilerBlocker(for: outer, graph: graph)?.contains("run XCTest entries") == true)
    }
    if scenario.hasSuffix("KVC") {
        let graph = try #require((scenario == "base KVC" ? base : head).dependencies)
        #expect(XCTestSelectorDispatch.compilerBlocker(for: outer, graph: graph)?.contains("key-value coding") == true)
    }
    if implicit {
        let graph = try #require(base.dependencies)
        let ids = Set(graph.functions.values.filter { $0.name == "Notes.callAsFunction()" }.map(\.id))
        #expect(DependencyIndex(graph).paths(to: ids).path(from: graph.tests[outer] ?? []) != nil)
    }
    head.buildArtifact = .init(revision: "head", context: [:], toolchain: "fixture", buildLogDigest: "log",
        buildSettingsDigest: "settings", productsDirectory: "", xctestrun: "", products: [:])
    head.buildArtifact?.headOnlyBuildEvidence = .init(buildLogDigest: "log", buildSettingsDigest: "settings", documentation: [], resourceInputs: [], hasOnlySystemClangInputs: true)
    head.mappings?.helperOwnershipRules = [.init(target: "UI", source: "UI.swift", declaration: scenario == "protocol witness" ? "IteratorCase.next" : "Notes." + name,
        callers: [inner], sharedState: [], excluding: [outer], rationale: "Separate fixtures.")]
    var inputs = XcodeHeadOnlySources(base: base.sources, mappings: head.mappings)
    let blob = try #require(head.sources["UI:UI.swift"]?.sourceBlobIDs?.first)
    inputs.runtimeBoundaryEvidence = .init(baseRevision: "base", headRevision: "head", changedPaths: ["UI.swift"],
        sourcePaths: ["UI.swift"], regularSourcePaths: ["UI.swift"], sourceBlobIDs: ["UI.swift": blob],
        structuralFailure: nil, buildInputPaths: [], archiveBuildInputs: [])
    let report = XcodeHeadOnlySelector.select(current: head, source: inputs, changes: [.init(path: "UI.swift")], baseRevision: "base")
    let decision = try #require(report.helperOwnershipDecisions?.first)
    #expect(decision.status == "unproven")
    let expectedReason: String
    if suite { expectedReason = "nested XCTest execution" }
    else if implicit { expectedReason = "Implicit Swift invocation" }
    else if scenario == "protocol witness" { expectedReason = "protocol witness" }
    else { expectedReason = deferred ? "direct uses" : "selector" }
    #expect(decision.reason.contains(expectedReason), "\(decision.reason)")
    #expect(decision.excludedFromFallback.isEmpty)
    #expect(report.selectedTests.contains(outer))
}

@Test func ownershipChecksProtocolConformancesAcrossTheClassHierarchy() throws {
    func parse(_ source: String) -> SwiftSourceSnapshot {
        SwiftSourceSnapshot.parse(source, path: "UI.swift", module: "UI")
    }
    let classes = parse("class Parent: XCTestCase {}; final class Reviewed: Parent {}; struct Other {}")
    for owner in ["Reviewed", "UI.Reviewed", "Parent", "Other"] {
        let files = [classes, parse("extension " + owner + ": ReviewIterator {}")]
        let conformances = try #require(OwnershipTypeIndex(files, module: "UI").conformingTypes())
        #expect(PrivateTestHelperIsolation.safeHierarchy("Reviewed", module: "UI", sources: files, excluding: conformances) == (owner == "Other"))
    }
    for owner in ["Reviewed", "Parent", "Other"] {
        let alias = parse("typealias Hidden = " + owner)
        let use = parse("private typealias Local = Hidden; extension Local: ReviewIterator {}")
        let files = [classes, alias, use]
        let conformances = try #require(OwnershipTypeIndex(files, module: "UI").conformingTypes())
        #expect(conformances == ["UI." + owner])
        #expect(PrivateTestHelperIsolation.safeHierarchy("Reviewed", module: "UI", sources: files, excluding: conformances) == (owner == "Other"))
    }
    let use = parse("extension Hidden: ReviewIterator {}")
    for declaration in ["private typealias Hidden = Other", "typealias Hidden = Missing",
                        "typealias Hidden = Again; typealias Again = Hidden", "typealias Hidden<T> = T",
                        "#if FLAG\ntypealias Hidden = Reviewed\n#else\ntypealias Hidden = Other\n#endif"] {
        #expect(OwnershipTypeIndex([classes, parse(declaration), use], module: "UI").conformingTypes() == nil)
    }
    let other = parse("private struct Choice {}; private typealias Hidden = Choice; extension Hidden: Equatable {}")
    let reviewed = parse("private typealias Hidden = Reviewed; extension Hidden: ReviewIterator {}")
    #expect(OwnershipTypeIndex([classes, other, reviewed], module: "UI").conformingTypes() == ["UI.Choice", "UI.Reviewed"])
    let scoped = parse("import typealias Support.Other\ntypealias Hidden = Other; extension Hidden: ReviewIterator {}")
    #expect(OwnershipTypeIndex([classes, scoped], module: "UI").conformingTypes() == nil)
    let nested = parse("enum LocalViewDefinitions { final class Worker {} }")
    let nestedUse = parse("private typealias WorkerAlias = LocalViewDefinitions.Worker; extension WorkerAlias: ReviewIterator {}")
    #expect(OwnershipTypeIndex([classes, nested, nestedUse], module: "UI").conformingTypes() == ["UI.LocalViewDefinitions.Worker"])
    let nestedOwner = parse("private typealias HostAlias = LocalViewDefinitions; extension HostAlias.Worker: ReviewIterator {}")
    #expect(OwnershipTypeIndex([classes, nested, nestedOwner], module: "UI").conformingTypes() == ["UI.LocalViewDefinitions.Worker"])
    let moduleOwner = parse("private typealias HostAlias = UI.LocalViewDefinitions; extension HostAlias.Worker: ReviewIterator {}")
    #expect(OwnershipTypeIndex([classes, nested, moduleOwner], module: "UI").conformingTypes() == ["UI.LocalViewDefinitions.Worker"])
    let privateOwner = parse("private typealias HostAlias = LocalViewDefinitions")
    let otherFile = SwiftSourceSnapshot.parse("extension HostAlias.Worker: ReviewIterator {}", path: "Other.swift", module: "UI")
    #expect(OwnershipTypeIndex([classes, nested, privateOwner, otherFile], module: "UI").conformingTypes() == nil)
    let reviewedAlias = parse("private typealias WorkerAlias = UI.Reviewed; extension WorkerAlias: ReviewIterator {}")
    #expect(OwnershipTypeIndex([classes, reviewedAlias], module: "UI").conformingTypes() == ["UI.Reviewed"])
    let cycle = parse("typealias First = Second.Worker; typealias Second = First.Worker; extension First: ReviewIterator {}")
    #expect(OwnershipTypeIndex([classes, cycle], module: "UI").conformingTypes() == nil)
    var legacy = other
    legacy.ownershipTypeBindings = nil
    #expect(OwnershipTypeIndex([classes, legacy], module: "UI").conformingTypes() == nil)
}

@Test func helperOwnershipAuditsSelectorsInRunnerDependencies() {
    func snapshot(_ text: String, module: String) -> SwiftSourceSnapshot {
        SwiftSourceSnapshot.parse(text, path: module + ".swift", module: module)
    }
    let runner = snapshot("import Support", module: "UI")
    let lookup = snapshot(#"let selectors: [(Int, [Selector])] = [(0, [NSSelectorFromString("layout:")])]"#, module: "Support")
    #expect(lookup.ownershipSelectorLiterals == ["layout:"])
    let computed = snapshot("let dispatch = NSSelectorFromString", module: "Support")
    let target = XcodeTarget(name: "UI", productType: "com.apple.product-type.bundle.ui-testing", sourceFiles: ["UI.swift"])
    var graph = XcodeTestGraph(targets: [target], tests: [])
    graph.modules = ["UI": "UI"]
    graph.runtimeInventory = .init(imports: ["UI": ["Support"], "Support": [], "App": []], hosts: [:])
    graph.sources = ["UI:UI.swift": runner, "Support:Support.swift": lookup, "App:App.swift": computed]
    let blobs = Dictionary(uniqueKeysWithValues: graph.sources.map { key, file in
        (String(key.split(separator: ":")[1]), file.sourceBlobIDs!.first!)
    })
    let evidence = HeadOnlyRuntimeSourceEvidence(baseRevision: "base", headRevision: "head", changedPaths: [],
        sourcePaths: Set(blobs.keys), regularSourcePaths: Set(blobs.keys), sourceBlobIDs: blobs, structuralFailure: nil, buildInputPaths: [], archiveBuildInputs: [])
    func blocker(_ old: [String: SwiftSourceSnapshot], names: Set<String> = ["helper"]) -> String? {
        var reasons: [String: String] = [:]
        return XCTestSelectorDispatch.blocker(module: "UI", current: graph, base: old, evidence: evidence, names: names,
            excluded: [], retainedByRuntime: &reasons)
    }
    #expect(blocker(graph.sources) == nil)
    graph.dependencies = DependencyGraph()
    graph.dependencies?.compilerImplicitImports = ["Support": []]
    for body in ["DispatchWorkItem(block: {}).perform()", "let local = Dispatch.DispatchWorkItem {}; local.perform()",
                 "item.perform()"] {
        let file = snapshot("func f(_ item: DispatchWorkItem) { " + body + " }", module: "Support")
        var files = graph.sources
        files["Support:Support.swift"] = file
        #expect(blocker(files) == nil, "\(body)")
        files["UI:UI.swift"] = snapshot("import Support\nextension DateFormatter { convenience init(custom: Int) { self.init() } }", module: "UI")
        #expect(blocker(files) == nil)
        files["UI:UI.swift"] = snapshot("import Support\nextension DispatchWorkItem { func perform(extra: Int = 1) {} }", module: "UI")
        #expect(blocker(files) != nil)
        files["UI:UI.swift"] = snapshot("import Support\ntypealias DispatchWorkItem = CustomItem", module: "UI")
        #expect(blocker(files) != nil)
    }
    for code in [#"func f() { let method = "GET"; consume(method) }"#,
                 #"func f() { let method = { "GET" }; consume(method()) }"#,
                 "func f(method: () -> String) { consume(method()) }",
                 #"func f() { var method = "GET"; method = "PUT"; consume(method) }"#,
                 "func f(method: String) { consume(method: method) }"] {
        var base = graph.sources
        base["Support:Support.swift"] = snapshot(code, module: "Support")
        #expect(blocker(base) == nil, "\(code)")
    }
    for code in ["let get = method(for:)", "func f(method: String) { use(self.method) }",
                 "func f(_ item: NSObject) { item.perform(selector) }", "func f(_ item: Custom) { item.perform() }",
                 "func f(_ item: DispatchWorkItem) { consume(item.perform) }",
                 "func f() { let method = self.method(for:); method(selector) }",
                 "func f() { let method = { 1 }; self.method(for: selector) }",
                 "func f() { if ok { let method = 1 }; use(method) }"] {
        var base = graph.sources
        base["Support:Support.swift"] = snapshot(code, module: "Support")
        #expect(blocker(base)?.contains("selector invocation") == true, "\(code)")
    }
    for name in ["mutableArrayValue", "mutableOrderedSetValue", "mutableSetValue"] {
        for label in ["forKey", "forKeyPath"] {
            for code in ["let lookup = self." + name + "(" + label + ":)",
                         "func read() { _ = " + name + "(" + label + ": \"items\").count }"] {
                var base = graph.sources
                base["Support:Support.swift"] = snapshot(code, module: "Support")
                #expect(blocker(base)?.contains("selector invocation") == true, "\(code)")
            }
        }
    }
    for source in ["Helper.run(points) { finish() }", "func f() { let run = 1; consume(run) }",
                   "func f(_ run: Int) { consume(run: run) }"] {
        #expect(snapshot(source, module: "Support").ownershipMayRunTests == false, "\(source)")
    }
    for source in ["func f() { let run = self.run; consume(run) }", "func f() { let run = run }",
                   "func f() { if ok { let run = 1 }; consume(run) }",
                   "func f() { let run = 1; consume(other.run) }"] {
        #expect(snapshot(source, module: "Support").ownershipMayRunTests == true, "\(source)")
    }
    for source in ["let lookup = value(forKey:)", "let lookup = object.value(forKeyPath:)",
                   "let register = control.addTarget(_:action:for:)"] {
        #expect(snapshot(source, module: "Support").ownershipReferencesDispatchMethod == true, "\(source)")
    }
    #expect(snapshot("let remove = dict.removeValue(forKey:)", module: "Support").ownershipReferencesDispatchMethod == false)
    for (source, expected) in [
        (#"let p = NSPredicate(format: "(label ==[c] %@ OR value.length > 0) AND exists == true", text)"#, Set(["label", "value", "length", "exists"])),
        (#"let p: NSPredicate = .init(format: "SELF.testInner == nil")"#, ["SELF", "testInner"]),
        (#"let text = String(format: template, number)"#, []),
        (#"let p: NSExpression = .init(forKeyPath: "row.label")"#, ["row", "label"]),
        ("let make = String.init(format:arguments:)", []),
        ("let evaluate = 1; let text = evaluate.description", []),
        ("func poll() { let p = NSPredicate { _, _ in true }; if p.evaluate(with: self) {} }", []),
    ] {
        #expect(snapshot(source, module: "Support").ownershipPredicateAudit?.keys == expected)
    }
    var getter = graph.sources
    getter["Support:Support.swift"] = snapshot(#"let p = NSPredicate(format: "nested.someURL == true")"#, module: "Support")
    for name in ["getSomeURL", "someURL", "isSomeURL", "_someURL", "_getSomeURL",
                 "countOfSomeURL", "enumeratorOfSomeURL", "memberOfSomeURL", "someURLAtIndexes",
                 "objectInSomeURLAtIndex", "indexInSomeURLOfObject", "getNested"] {
        #expect(blocker(getter, names: [name])?.contains("predicate selector") == true, "\(name)")
    }
    #expect(blocker(getter, names: ["getOtherURL"]) == nil)
    getter["UI:UI.swift"] = snapshot("import Support\n@objc protocol Flags { @objc(isSomeURL) optional func enabled() -> Bool }", module: "UI")
    #expect(getter["UI:UI.swift"]?.ownershipExplicitSelectors == ["enabled": ["isSomeURL"]])
    #expect(blocker(getter, names: ["enabled"])?.contains("predicate selector") == true)
    for source in [#"let p = NSPredicate(format: "nested.helper == nil")"#,
                   #"let p: NSPredicate = .init(format: "%K == nil", key)"#,
                   #"let p = PredicateAlias(format: template)"#,
                   #"let p = NSPredicate(format: "FUNCTION(SELF, %@) == nil", key)"#,
                   #"let make = NSPredicate.init(format:argumentArray:)"#,
                   #"let e = ExpressionAlias(forKeyPath: "row.helper")"#,
                   "let e = NSExpression(forKeyPath: key)",
                   "let f = NSExpression.init(forKeyPath:)",
                   "let e = NSExpression(forFunction: function, arguments: [])",
                   "func invoke(_ p: NSPredicate) { _ = p.evaluate(with: self) }",
                   "let evaluateLater = supplied.evaluate(with:)",
                   "let evaluateLater: (Any?) -> Bool = supplied.evaluate"] {
        var old = graph.sources
        old["Support:Support.swift"] = snapshot(source, module: "Support")
        #expect(blocker(old)?.contains("predicate selector") == true, "\(source)")
    }
    graph.dependencies = DependencyGraph()
    graph.dependencies?.compilerImplicitImports = ["UI": [], "Support": []]
    var inherited = graph.sources
    inherited["Support:Support.swift"] = snapshot("func f(_ items: NSArray, _ p: NSPredicate) { _ = items.filtered(using: p) }", module: "Support")
    #expect(blocker(inherited) != nil)
    var constructor = graph.sources
    constructor["Support:Support.swift"] = snapshot("func f() { _ = XCTNSPredicateExpectation(predicate: NSPredicate(value: true), object: object) }", module: "Support")
    #expect(blocker(constructor) == nil)
    constructor["UI:UI.swift"] = snapshot("import Support\nextension NSPredicate { convenience init(value: CustomValue) { self.init(value: false) } }", module: "UI")
    #expect(blocker(constructor) != nil)
    let ordinary = #"func render(format: String) -> String { format }; let s = render(format: "compact")"#
    var formatted = graph.sources
    formatted["Support:Support.swift"] = snapshot(ordinary, module: "Support")
    #expect(blocker(formatted) == nil)
    // A nested type alias in another file can shadow a visible free function.
    formatted["UI:UI.swift"] = snapshot("import Support\nextension Owner { typealias render = NSPredicate }", module: "UI")
    #expect(blocker(formatted) != nil)
    for expression in [#"let s: Selector = "testInner""#, "let s = NSSelectorFromString(name)",
                       #"let s: Selector = "helper""#, "func relay(_ s: Selector) {}", "let send = service.perform"] {
        var old = graph.sources
        old["Support:Support.swift"] = snapshot(expression, module: "Support")
        #expect(blocker(old) != nil, "\(expression)")
    }
    for expression in ["let action = instance.run", "let action = Case.run(instance)", "factory().run()"] {
        var old = graph.sources
        old["Support:Support.swift"] = snapshot(expression, module: "Support")
        #expect(blocker(old)?.contains("nested XCTest execution") == true)
    }
    var old = graph.sources
    var legacy = snapshot("Helper.run(points) { finish() }", module: "Support")
    legacy.ownershipMayRunTests = nil
    old["Support:Support.swift"] = legacy
    #expect(blocker(old)?.contains("nested XCTest execution") == true)
    old = graph.sources
    old["UI:UI.swift"] = snapshot("import App", module: "UI")
    #expect(blocker(old) != nil)

    // Imported or generated adapters can carry selector signatures absent from
    // the project source. Only excluded roots reaching the adapter are affected.
    var dependencies = DependencyGraph()
    var adapter = FunctionNode(id: "adapter", module: "Support", name: "adapter()")
    adapter.dynamicCallSignatures = ["objc_method Runtime.send.foreign : (Runtime) -> (Selector) -> Void"]
    dependencies.functions = ["adapter": adapter, "other": .init(id: "other", module: "UI", name: "Other.testDay()")]
    dependencies.tests = ["UI/Notes/testOuter()": ["adapter"], "UI/Other/testDay()": ["other"]]
    #expect(XCTestSelectorDispatch.compilerBlocker(for: "UI/Other/testDay()", graph: dependencies) == nil)
    #expect(XCTestSelectorDispatch.compilerBlocker(for: "UI/Notes/testOuter()", graph: dependencies) != nil)
    adapter.dynamicCallSignatures = []
    adapter.dynamicDeclarations = ["XCTest.run"]
    dependencies.functions["adapter"] = adapter
    #expect(XCTestSelectorDispatch.compilerBlocker(for: "UI/Notes/testOuter()", graph: dependencies)?.contains("run XCTest entries") == true)
    #expect(XCTestSelectorDispatch.compilerBlocker(for: "UI/Other/testDay()", graph: dependencies) == nil)
    for symbol in ["NSSortDescriptor.compare", "NSObject.mutableArrayValue", "NSObject.mutableOrderedSetValue", "NSObject.mutableSetValue"] {
        adapter.dynamicDeclarations = [symbol]
        dependencies.functions["adapter"] = adapter
        #expect(XCTestSelectorDispatch.compilerBlocker(for: "UI/Notes/testOuter()", graph: dependencies)?.contains("key-value coding") == true)
    }
    let expectation = "$sSo25XCTNSPredicateExpectationC9predicate6objectABSo11NSPredicateC_ypSgtcfC"
    adapter.dynamicDeclarations = []
    adapter.compilerReferences = [expectation]
    dependencies.functions["adapter"] = adapter
    #expect(XCTestSelectorDispatch.compilerBlocker(for: "UI/Notes/testOuter()", graph: dependencies)?.contains("audited source caller") == true)
    #expect(XCTestSelectorDispatch.compilerBlocker(for: "UI/Other/testDay()", graph: dependencies) == nil)
    adapter.regions = [.init(path: "Support.swift", startLine: 3, endLine: 4)]
    dependencies.functions["adapter"] = adapter
    #expect(XCTestSelectorDispatch.compilerBlocker(for: "UI/Notes/testOuter()", graph: dependencies,
        expectationOwners: ["Support": [.init(path: "Support.swift", startLine: 2, endLine: 5)]]) == nil)
    adapter.compilerReferences = []
    let evaluate = "objc_method NSPredicate.evaluate!foreign : (NSPredicate) -> (Any?) -> Bool"
    let point = "Support.swift\t3\t10"
    adapter.dynamicDeclarations = ["NSPredicate.evaluate"]
    adapter.dynamicCallSignatures = [evaluate]
    adapter.dynamicCallSites = [evaluate + "\t" + point]
    dependencies.functions["adapter"] = adapter
    #expect(XCTestSelectorDispatch.compilerBlocker(for: "UI/Notes/testOuter()", graph: dependencies) != nil)
    #expect(XCTestSelectorDispatch.compilerBlocker(for: "UI/Other/testDay()", graph: dependencies) == nil)
    #expect(XCTestSelectorDispatch.compilerBlocker(for: "UI/Notes/testOuter()", graph: dependencies,
                                                   predicateSites: ["Support": [point]]) == nil)
}

@Test func predicateSubjectsRequirePositiveEvidence() {
    func parse(_ source: String) -> SwiftSourceSnapshot {
        SwiftSourceSnapshot.parse(source, path: "UI.swift", module: "UI")
    }
    let reader = """
    import XCTest
    struct Condition { let element: XCUIElement; let predicate: NSPredicate }
    func checks(_ inputs: [Condition]) -> [() -> Bool] {
        inputs.map { row in { row.predicate.evaluate(with: row.element) } }
    }
    """
    #expect(parse(reader).ownershipPredicateAudit?.requiredBindings == ["NSPredicate", "XCUIElement", "map"])
    #expect(parse(reader).ownershipPredicateAudit?.evaluatesRecords == ["Condition"])
    let record = parse(reader)
    func acceptsInput(_ source: String, declarations: String = "") -> Bool {
        let files = ["UI:Reader.swift": record, "UI:Client.swift": parse(source), "UI:Other.swift": parse(declarations)]
        return XCTestPredicateDispatch.verifiedRecordInputs(in: files, keys: Set(files.keys), implicitImports: ["UI": []])
    }
    #expect(acceptsInput("let a: [Condition] = [.init(element: button, predicate: NSPredicate(value: true))]"))
    #expect(acceptsInput("let condition = Condition(element: button, predicate: NSPredicate(value: true))"))
    #expect(acceptsInput("let build: () -> UUID = UUID.init"))
    #expect(acceptsInput("let build = Factory.init(text:)"))
    let choice = "struct Choice { let element: Int; let predicate: Bool }"
    for call in ["Choice(element: 1, predicate: false)", "Choice.init(element: 1, predicate: false)"] {
        #expect(acceptsInput(choice + "\nlet result = " + call))
        #expect(acceptsInput("let result = " + call, declarations: choice))
        #expect(!acceptsInput(choice + "\nlet result = " + call, declarations: "extension Owner { typealias Choice = Self }"))
    }
    let choose = "func choose(element: Int, predicate: Bool) -> Bool { predicate }"
    let use = "func run() { _ = choose(element: 1, predicate: false) }"
    #expect(acceptsInput(choose + "\n" + use))
    #expect(acceptsInput(use, declarations: choose))
    #expect(acceptsInput(use, declarations: "func choose(element: Int, defaultValue: Int = 0, predicate: Bool) {}"))
    #expect(!acceptsInput(use))
    #expect(!acceptsInput(choose + "\n" + use, declarations: "extension Owner { typealias choose = Self }"))
    for source in ["let condition = Condition(element: button, predicate: supplied)",
                   "let a: [Condition] = [.init(element: button, predicate: supplied)]",
                   "let a: [Condition] = [.init(element: button, predicate: p.withSubstitutionVariables(vars))]",
                   "let record = instanceType.init(element: button, predicate: supplied)",
                   "let make: (XCUIElement, NSPredicate) -> Any = instanceType.init",
                   "let make = instanceType.init", "let make = Self.init(element:predicate:)",
                   "let record = Self.init(element:predicate:)(element, supplied)",
                   "extension Condition: Decodable {}", "typealias Conditions = [Condition]"] {
        #expect(!acceptsInput(source), "\(source)")
    }
    #expect(parse("func check(_ p: NSPredicate, item: XCUIElement) { _ = p.evaluate(with: item) }")
        .ownershipPredicateAudit == nil)
    for source in [reader.replacingOccurrences(of: "element: XCUIElement", with: "element: XCTestCase"),
                   reader.replacingOccurrences(of: "let element", with: "var element"),
                   reader.replacingOccurrences(of: "row.predicate.evaluate", with: "let row = makeRow(); return row.predicate.evaluate"),
                   "func check(_ p: NSPredicate, subject: Any) { _ = p.evaluate(with: subject) }",
                   "func check(_ p: NSPredicate) { let alias = self; _ = p.evaluate(with: alias) }",
                   "func check(_ p: NSPredicate) { _ = p.evaluate(with: makeSubject()) }"] {
        #expect(parse(source).ownershipPredicateAudit == nil, "\(source)")
    }
    let call = parse(#"let text = render(format: "compact")"#).ownershipPredicateAudit?.namedFormats.first
    let declarations = ["UI:Caller.swift": parse(#"let text = render(format: "compact")"#),
                        "UI:Formatter.swift": parse("func render(format: String) -> String { format }")]
    #expect(call?.isOrdinaryFunction(module: "UI", in: declarations, runnerKeys: Set(declarations.keys)) == true)
    var conflicting = declarations
    conflicting["UI:Renderer.swift"] = parse("protocol Renderer { associatedtype render = NSPredicate }")
    #expect(call?.isOrdinaryFunction(module: "UI", in: conflicting, runnerKeys: Set(conflicting.keys)) == false)
    var legacyReference = parse("let formatter = render")
    legacyReference.ownershipPredicateShadows = nil
    var legacy = declarations
    legacy["UI:Reference.swift"] = legacyReference
    #expect(call?.isOrdinaryFunction(module: "UI", in: legacy, runnerKeys: Set(legacy.keys)) == true)
    conflicting["UI:Renderer.swift"]?.ownershipPredicateShadows = nil
    #expect(call?.isOrdinaryFunction(module: "UI", in: conflicting, runnerKeys: Set(conflicting.keys)) == false)
    #expect(call?.isOrdinaryFunction(module: "Other", in: declarations, runnerKeys: Set(declarations.keys)) == false)
    #expect(parse("extension Array { func map(_ f: (XCTestCase) -> Bool) {} }").ownershipPredicateShadows == ["map"])
    #expect(parse("typealias XCUIElement = XCTestCase").ownershipPredicateShadows == ["XCUIElement"])
}

@Test func ownershipResolvesSwiftEvaluatorReceiversAndDefaultArguments() throws {
    func parse(_ text: String) -> SwiftSourceSnapshot {
        SwiftSourceSnapshot.parse(text, path: "Runner.swift", module: "UI")
    }
    let type = "private struct Evaluator { func evaluate(with input: Int) -> Int { input } }"
    for body in ["_ = Evaluator().evaluate(with: 42)", "_ = supplied.evaluate(with: 42)",
                 "let check = supplied.evaluate(with:); _ = check(42)",
                 "let evaluator = Evaluator(); _ = evaluator.evaluate(with: 42)"] {
        let caller = parse("func f(_ supplied: Evaluator) { " + body + " }")
        let sources = ["UI:Client.swift": caller, "UI:Evaluator.swift": parse(type)]
        #expect(caller.ownershipPredicateAudit?.requiredMethods == [.init(receiver: "Evaluator", signature: "evaluate(with:)")])
        #expect(caller.ownershipPredicateAudit?.foundationEvaluationSites.isEmpty == true)
        #expect(XCTestPredicateDispatch.verifies(.init(receiver: "Evaluator", signature: "evaluate(with:)"), module: "UI", in: sources, runnerKeys: Set(sources.keys)))
        var shadowed = sources
        shadowed["UI:Scope.swift"] = parse("extension Owner { typealias Evaluator = NSPredicate }")
        #expect(!XCTestPredicateDispatch.verifies(.init(receiver: "Evaluator", signature: "evaluate(with:)"), module: "UI", in: shadowed, runnerKeys: Set(shadowed.keys)))
    }
    let caller = parse(#"let value = render(format: "compact", count: 1)"#)
    let call = try #require(caller.ownershipPredicateAudit?.namedFormats.first)
    for (option, matches) in [(" = false", true), ("", false)] {
        let declarations = ["UI:Client.swift": caller, "UI:Formatting.swift":
            parse("func render(format: String, uppercase: Bool" + option + ", count: Int, pad: Int = 0) {}")]
        #expect(call.isOrdinaryFunction(module: "UI", in: declarations, runnerKeys: Set(declarations.keys)) == matches)
    }
}

@Test func ownershipDistinguishesFoundationSelectorsFromSwiftMethods() throws {
    func parse(_ text: String) -> SwiftSourceSnapshot {
        SwiftSourceSnapshot.parse(text, path: "UI.swift", module: "UI")
    }
    for suffix in ["", ": Sendable", ": Swift.Sendable", ": @unchecked Sendable"] {
        let definition = parse("struct Rows" + suffix + " { func filtered(using value: Int) {} }")
        for use in ["Rows().filtered(using: 1)", "let rows = Rows(); rows.filtered(using: 1)",
                    "let rows = Rows(); let apply = rows.filtered(using:); apply(1)"] {
            let client = parse("func run() { " + use + " }")
            let sources = ["UI:Rows.swift": definition, "UI:UI.swift": client]
            let method = XCTestPredicateDispatch.ValueMethod(receiver: "Rows", signature: "filtered(using:)")
            #expect(client.ownershipPredicateAudit?.requiredMethods == [method])
            #expect(XCTestPredicateDispatch.verifies(method, module: "UI", in: sources, runnerKeys: Set(sources.keys)))
            if !suffix.isEmpty {
                var shadowed = sources
                shadowed["UI:Bindings.swift"] = parse("typealias Sendable = CustomMarker; enum Swift {}")
                #expect(!XCTestPredicateDispatch.verifies(method, module: "UI", in: shadowed, runnerKeys: Set(shadowed.keys)))
            }
        }
    }
    #expect(parse(#"let order: NSSortDescriptor = .init(key: "row.name", ascending: true)"#).ownershipPredicateAudit?.keys == ["row", "name"])
    for source in ["let order = D(key: name, ascending: true)", "let create = D.init(key:ascending:)",
                   "func check(_ p: NSPredicate) { _ = XCTNSPredicateExpectation(predicate: p, object: self) }",
                   "let check = XCTestCase.expectation(for:evaluatedWith:handler:)",
                   "func f() { let build = XCTNSPredicateExpectation.init }",
                   "func f() { let check = self.expectation }",
                   "let watch = XCTKVOExpectation(keyPath: key, object: subject)",
                   "func f() { var p = NSPredicate(value: true); _ = expectation(for: p, evaluatedWith: self, handler: nil) }"] {
        #expect(parse(source).ownershipPredicateAudit == nil, "\(source)")
    }
    #expect(parse(#"let w = XCTKVOExpectation(keyPath: "testInner", object: self)"#).ownershipPredicateAudit?.keys == ["testInner"])
    for type in ["NSPredicate", "Foundation.NSPredicate", "Foundation.NSPredicate.init"] {
        let expectation = parse("func f() { _ = XCTNSPredicateExpectation(predicate: " + type + "(value: true), object: self) }")
        let required: Set<String> = type.hasPrefix("Foundation.") ? ["Foundation"] : ["NSPredicate"]
        #expect(expectation.ownershipPredicateAudit?.requiredBindings == required)
    }
    for (rhs, names) in [("let p: NSPredicate = Foundation.NSPredicate(value: true)", ["Foundation", "NSPredicate"]),
                         ("let p: Foundation.NSPredicate = .init(value: true)", ["Foundation"]),
                         ("let p: Foundation.NSPredicate = NSPredicate(value: true)", ["Foundation", "NSPredicate"])] {
        #expect(parse("func f() { " + rhs + "; _ = XCTNSPredicateExpectation(predicate: p, object: self) }")
            .ownershipPredicateAudit?.requiredBindings == Set(names))
    }
    #expect(parse("enum Foundation {}").ownershipPredicateShadows == ["Foundation"])
    let filtered = parse("func f() { let rows = [1,2]; let pick: ((Int) -> Bool) -> [Int] = rows.filter; _ = pick { $0 > 0 } }")
    #expect(filtered.ownershipPredicateAudit?.requiredMethods.isEmpty == true)
    #expect(parse("func f(_ items: NSMutableArray) { let remove: (NSPredicate) -> Void = items.filter }")
        .ownershipPredicateAudit?.requiredMethods == [.init(receiver: "NSMutableArray", signature: "filter(using:)")])
    let methods = parse("struct Rows { func choose(predicate: Bool, object: Int) {} }; func f() { Rows().choose(predicate: true, object: 1) }")
    let ordinary = XCTestPredicateDispatch.ValueMethod(receiver: "Rows", signature: "choose(predicate:object:)")
    #expect(methods.ownershipPredicateAudit?.requiredMethods == [ordinary])
    #expect(XCTestPredicateDispatch.verifies(ordinary, module: "UI", in: ["UI:UI.swift": methods], runnerKeys: ["UI:UI.swift"]))
    let free = parse("func choose(predicate: Bool, object: Int) {}; func f() { choose(predicate: true, object: 1) }")
    #expect(free.ownershipPredicateAudit?.namedFormats.first?.isOrdinaryFunction(module: "UI", in: ["UI:UI.swift": free], runnerKeys: ["UI:UI.swift"]) == true)
    #expect(parse("func f(_ path: KeyPath<Row, Int>) { project(keyPath: path) }").ownershipPredicateAudit != nil)
    let local = parse(#"func f() { let p = NSPredicate(format: "label == nil"); prepare(); _ = XCTNSPredicateExpectation(predicate: p, object: x) }"#)
    #expect(local.ownershipPredicateAudit?.requiredBindings == ["NSPredicate"])
    #expect(local.ownershipPredicateAudit?.keys == ["label"])
    #expect(parse("let f = Swift.String.init(format:arguments:)").ownershipPredicateAudit?.requiredBindings == ["Swift"])
    #expect(parse("typealias String = NSPredicate").ownershipPredicateShadows == ["String"])
}

@Test func predicateExpectationSubstitutionsRequireScalarValues() {
    func parse(_ declaration: String, argument: String) -> XCTestPredicateDispatch.Evidence? {
        SwiftSourceSnapshot.parse("""
        import XCTest
        func check(_ supplied: XCUIElement, value: String, unknown: CVarArg) {
            \(declaration)
            let p = NSPredicate(format: "value == %@", \(argument))
            _ = XCTNSPredicateExpectation(predicate: p, object: self)
        }
        """, path: "UI.swift", module: "UI").ownershipPredicateAudit
    }
    for argument in ["unknown", "argumentArray: [unknown]", "argumentArray: load()", "make()", "other.label"] {
        #expect(parse("", argument: argument) == nil, "\(argument)")
    }
    #expect(parse("", argument: "value")?.requiredBindings == ["NSPredicate", "String"])
    #expect(parse("", argument: "argumentArray: [42]")?.requiredBindings == ["NSPredicate", "IntegerLiteralType"])
    #expect(parse("let name = supplied.label", argument: "name")?.requiredSDKMembers == ["init", "label"])
    let query = parse(#"let app = launch(); let item = app.buttons["OK"].firstMatch; let name = item.label"#, argument: "name")
    #expect(query?.requiredApplicationFactories == ["launch"])
    #expect(query?.requiredSDKMembers == ["init", "buttons", "subscript", "firstMatch", "label"])
}

@Test func helperOwnershipRejectsEscapesDynamicDispatchAndLifecycle() throws {
    for (definition, use) in [
        ("private func helper() {}", "store(helper())"),
        ("private func helper() {}", "let escaped = helper; escaped()"),
        ("private func helper() {}", "let delayed = { self.helper() }; delayed()"),
        ("private func helper() {}", "func later() { helper() }; register(later)"),
        ("@objc dynamic func helper() {}", "perform(#selector(helper))"),
        ("override func setUp() {}", "setUp()"),
    ] {
        let snapshot = SwiftSourceSnapshot.parse("""
        import XCTest
        final class Suite: XCTestCase {
            \(definition)
            func testCaller() { \(use) }
        }
        """, path: "UI.swift", module: "UI")
        let helper = try #require(snapshot.units.first { ["helper", "setUp"].contains($0.helperCallableName) })
        #expect(helper.immediateOwnershipUses == nil)
    }
}

@Test func helperOwnershipRejectsContradictoryHeadCompilerEdges() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let text = """
    import XCTest
    final class Notes: XCTestCase {
        private func inspect() { XCTAssertTrue(true) }
        private func `repeat`() { XCTAssertTrue(true) }
        func testRead() {
            inspect()
            `repeat`()
        }
        func testOtherReader() { let run: Int = 1; XCTAssertEqual(run, 1); inspect() }
    }
    final class Calendar: XCTestCase { func testDay() {} }
    """
    let read = "UI/Notes/testRead()", other = "UI/Notes/testOtherReader()", day = "UI/Calendar/testDay()"
    var current = try boundaryGraph(["UI.swift": text], tests: [day, read, other], root: root)
    let snapshot = try #require(current.sources["UI:UI.swift"])
    let blob = try #require(snapshot.sourceBlobIDs?.first)
    current.buildArtifact = .init(revision: "head", context: [:], toolchain: "fixture", buildLogDigest: "log",
        buildSettingsDigest: "settings", productsDirectory: "", xctestrun: "", products: [:])
    current.buildArtifact?.headOnlyBuildEvidence = .init(buildLogDigest: "log", buildSettingsDigest: "settings", documentation: [], resourceInputs: [], hasOnlySystemClangInputs: true)
    var rule = HelperOwnershipRule(target: "UI", source: "UI.swift", declaration: "Notes.inspect", callers: [read],
        sharedState: [], excluding: [day], rationale: "Separate fixture.")
    var inputs = XcodeHeadOnlySources(base: ["UI:UI.swift": SwiftSourceSnapshot.parse(text.replacingOccurrences(of: "inspect()", with: "prior()"), path: "UI.swift", module: "UI")])
    inputs.runtimeBoundaryEvidence = .init(baseRevision: "base", headRevision: "head", changedPaths: ["UI.swift"],
        sourcePaths: ["UI.swift"], regularSourcePaths: ["UI.swift"], sourceBlobIDs: ["UI.swift": blob], structuralFailure: nil, buildInputPaths: [], archiveBuildInputs: [])
    func evaluate(_ rule: HelperOwnershipRule) throws -> HelperOwnershipDecision {
        rule.decision(code: "head_only_declaration_change", current: current, sourceEvidence: inputs, baseRevision: "base",
            buildFailure: nil, index: DependencyIndex(try #require(current.dependencies)), callerIndex: .init(current))
    }
    let grouped = try ownershipMapping(#""declarations":["Notes.inspect","Notes.`repeat`"]"#)
    let singles = try ownershipMapping(#""declaration":"Notes.inspect""#, #""declaration":"Notes.repeat""#, version: 1)
    for (base, head) in [(singles, grouped), (grouped, singles)] {
        inputs.mappings = base
        current.mappings = head
        let decisions = try #require(head.helperOwnershipRules).map(evaluate)
        try #require(decisions.map(\.rule.canonicalDeclaration) == ["Notes.inspect", "Notes.repeat"])
        #expect(decisions[0].reason == "Compiled caller outside the declared callers: " + other)
        #expect(decisions[0].excludedFromFallback.isEmpty)
        #expect(decisions[1].status == "applied", "\(decisions[1].reason)")
        #expect(decisions[1].excludedFromFallback == [day])
    }
    rule.callers = ["UI/Notes"]
    current.mappings?.helperOwnershipRules = [rule]
    inputs.mappings = current.mappings
    let applied = try evaluate(rule)
    #expect(applied.status == "applied", "\(applied.reason)")
    #expect(applied.excludedFromFallback == [day])
}

private func ownershipMapping(_ members: String..., version: Int = 3) throws -> UIFeatureMappings {
    let rules = members.map {
        """
        {\($0),"target":"UI","source":"UI.swift","callers":["UI/Notes/testRead()"],
         "excluding":["UI/Calendar/testDay()"],"sharedState":[],"rationale":"Separate fixture."}
        """
    }.joined(separator: ",")
    let data = Data("""
    {"version":\(version),"features":[],"helperOwnershipRules":[\(rules)]}
    """.utf8)
    let mapping = try JSONDecoder().decode(UIFeatureMappings.self, from: data)
    try mapping.validate()
    return mapping
}

@Test func ownershipDeclarationListsRoundTripAndRejectAmbiguousRules() throws {
    let pair = #""declarations":["Notes.inspect","Notes.readOnly"]"#
    let mapping = try ownershipMapping(pair)
    let data = try JSONEncoder().encode(mapping)
    let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    let entries = try #require(object["helperOwnershipRules"] as? [[String: Any]])
    #expect(entries.count == 1)
    #expect(entries.first?["declarations"] as? [String] == ["Notes.inspect", "Notes.readOnly"])
    #expect(entries.first?["declaration"] == nil)
    let restored = try JSONDecoder().decode(UIFeatureMappings.self, from: data)
    #expect(restored.helperOwnershipRules == mapping.helperOwnershipRules)

    for invalid in [
        #""declarations":[]"#, #""declarations":null"#, #""declarations":"Notes.inspect""#,
        #""declarations":["Notes.inspect","Notes.inspect"]"#, #""declarations":["Notes.*"]"#,
        #""declarations":["Notes."]"#, #""declarations":[""]"#, #""declarations":["inspect"]"#,
        #""declaration":"Notes.inspect","declarations":["Notes.readOnly"]"#,
    ] {
        #expect(throws: (any Error).self, "\(invalid)") { try ownershipMapping(invalid) }
    }
    for name in ["Suite.*", "Suite.he?p", "Suite..helper", "Suite.", "helper", "Suite. helper", "Suite.helper()", "Suite.a/b"] {
        for field in ["\"declaration\":\"\(name)\"", "\"declarations\":[\"Notes.valid\",\"\(name)\"]"] {
            #expect(throws: ImpactError.self, "\(field)") { try ownershipMapping(field) }
        }
    }
    #expect(throws: ImpactError.self) { try ownershipMapping(pair, #""declaration":"Notes.readOnly""#) }
    #expect(throws: ImpactError.self) { try ownershipMapping(pair, #""declaration":"`Notes`.`inspect`""#) }
    #expect(throws: ImpactError.self) { try ownershipMapping(pair, version: 2) }
}
