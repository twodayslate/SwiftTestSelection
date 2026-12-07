// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation

/// Receiver-origin contracts, not effect-purity contracts. Never infer these
/// from module ownership or return type. Unknown SDK entry points fall back.
/// Generic operations additionally require compiler-captured substitutions;
/// protocol dispatch on an arbitrary user type is not a trusted primitive.
enum SDKReceiverContracts {
    /// Importer-synthesized equality forwards to Swift's RawRepresentable
    /// implementation. These exact SDK enums have integer RawValue witnesses;
    /// arbitrary project RawRepresentable conformances do not qualify.
    static let importedEnumEqualityWitnesses: [String: String] = [
        "$sSo20XCUIApplicationStateVSQSCSQ2eeoiySbx_xtFZTW": "XCUIApplication.State",
        "$sSo15XCTWaiterResultVSQSCSQ2eeoiySbx_xtFZTW": "XCTWaiter.Result"
    ]
    static let rawRepresentableEquality = "$ss2eeoiySbx_xtSYRzSQ8RawValueRpzlF"
    static let predicateBlockThunk = "$sypSgSDySSypGSgSbIegngd_yXlSgSo12NSDictionaryCSgSbIeyByyd_TR"
    static let dictionaryFromObjectiveC = "$sSD10FoundationE36_unconditionallyBridgeFromObjectiveCySDyxq_GSo12NSDictionaryCSgFZ"
    static let arrayFromObjectiveC = "$sSa10FoundationE36_unconditionallyBridgeFromObjectiveCySayxGSo7NSArrayCSgFZ"
    static let stringFromObjectiveC = "$sSS10FoundationE36_unconditionallyBridgeFromObjectiveCySSSo8NSStringCSgFZ"
    static let dataFromObjectiveC = "$s10Foundation4DataV36_unconditionallyBridgeFromObjectiveCyACSo6NSDataCSgFZ"
    static let objectBridge = "$ss27_bridgeAnythingToObjectiveCyyXlxlF"
    static let arrayBridge = "$sSa10FoundationE19_bridgeToObjectiveCSo7NSArrayCyF"
    static let unreachableNil = "@unreachable-literal-nil"
    // Concrete SDK values and XCTest assertions. Explicit callback references stay in the caller graph.
    static let primitives: Set<String> = [
        // Importer-synthesized Equatable for the SDK's CGFloat-backed velocity.
        // This exact witness uses the SDK RawValue implementation; it is not a
        // contract for arbitrary RawRepresentable equality or formatting.
        "$sSo19XCUIGestureVelocityaSQSCSQ2eeoiySbx_xtFZTW",
        // Concrete String/Character storage operations cannot dispatch a project conformance.
        "$sSS12makeIteratorSS0B0VyF", "$sSS8IteratorV4nextSJSgyF", "$sSS6appendyySJF", "$sSSySSSJcfC",
        "$sSS1poiyS2S_SStFZ", "$sSS9repeating5countS2S_SitcfC", "$sSS5countSivg", "$sSS7isEmptySbvg", "$sSS10lowercasedSSyF",
        "$sSJ38_builtinExtendedGraphemeClusterLiteral17utf8CodeUnitCount7isASCIISJBp_BwBi1_tcfC",
        "$sSJ8isNumberSbvg", "$sSdySdSgSscfC",
        // These split defaults construct only the standard Int/Bool argument values.
        "$sSlsSQ7ElementRpzrlE5split9separator9maxSplits25omittingEmptySubsequencesSay11SubSequenceQzGAB_SiSbtFfA0_",
        "$sSlsSQ7ElementRpzrlE5split9separator9maxSplits25omittingEmptySubsequencesSay11SubSequenceQzGAB_SiSbtFfA1_",
        // XCTest's default messages are constant closures; payload type parameters are unused.
        "$s6XCTest14XCTAssertEqual___4file4lineyxyKXK_xyKXKSSyXKs12StaticStringVSutSQRzlFfA1_",
        "$s6XCTest14XCTAssertEqual__8accuracy_4file4lineyxyKXK_xyKXKxSSyXKs12StaticStringVSutSFRzlFfA2_",
        "$s6XCTest9XCTUnwrap__4file4linexxSgyKXK_SSyXKs12StaticStringVSutKlFfA0_",
        "$s6XCTest7XCTFail_4file4lineySS_s12StaticStringVSutF",
        "$s6XCTest20XCTAssertGreaterThan___4file4lineyxyKXK_xyKXKSSyXKs12StaticStringVSutSLRzlFfA1_",
        "$s6XCTest17XCTAssertLessThan___4file4lineyxyKXK_xyKXKSSyXKs12StaticStringVSutSLRzlFfA1_",
        "$s6XCTest24XCTAssertLessThanOrEqual___4file4lineyxyKXK_xyKXKSSyXKs12StaticStringVSutSLRzlFfA1_",
        "$s6XCTest27XCTAssertGreaterThanOrEqual___4file4lineyxyKXK_xyKXKSSyXKs12StaticStringVSutSLRzlFfA1_",
        // Unwrap also formats thrown errors; receiver proofs audit its input producers.
        "$s6XCTest9XCTUnwrap__4file4linexxSgyKXK_SSyXKs12StaticStringVSutKlF",
        // Concrete CoreGraphics value operations and the SDK keyboard-key value wrapper.
        "$sSo6CGRectV12CoreGraphicsE4minXAC7CGFloatVvg", "$sSo6CGRectV12CoreGraphicsE4minYAC7CGFloatVvg",
        "$sSo6CGRectV12CoreGraphicsE4maxXAC7CGFloatVvg", "$sSo6CGRectV12CoreGraphicsE4maxYAC7CGFloatVvg",
        "$sSo6CGRectV12CoreGraphicsE7isEmptySbvg", "$sSo6CGRectV12CoreGraphicsE12intersectionyA2BF",
        "$sSo6CGRectV12CoreGraphicsE8containsySbABF", "$sSo6CGRectV12CoreGraphicsE10intersectsySbABF", "$sSo15XCUIKeyboardKeya8rawValueSSvg",
        "$sSo21UIContentSizeCategorya8rawValueSSvg",
        // Wrap an existing continuation handle without resuming it or producing
        // its payload. Resumption and runtime producers remain separate edges.
        "$ss34_createCheckedThrowingContinuationyScCyxs5Error_pGSccyxsAB_pGnlF",
        // Finalize already initialized array storage without invoking element protocols.
        "$ss27_finalizeUninitializedArrayySayxGABnlF",
        // Allocate empty array storage; element initialization remains in the caller.
        "$ss27_allocateUninitializedArrayySayxG_BptBwlF",
        // Foundation.URL._bridgeToObjectiveC() -> __C.NSURL
        "$s10Foundation3URLV19_bridgeToObjectiveCSo5NSURLCyF",
        // Foundation.URL.init(string: __shared Swift.String) -> Foundation.URL?
        "$s10Foundation3URLV6stringACSgSSh_tcfC",
        // XCTest.XCTAssertTrue(_: @autoclosure () throws -> Swift.Bool, _: @autoclosure () -> Swift.String, file: Swift.StaticString, line: Swift.UInt) -> ()
        "$s6XCTest13XCTAssertTrue__4file4lineySbyKXK_SSyXKs12StaticStringVSutF",
        // default argument 1 of XCTest.XCTAssertTrue(_: @autoclosure () throws -> Swift.Bool, _: @autoclosure () -> Swift.String, file: Swift.StaticString, line: Swift.UInt) -> ()
        "$s6XCTest13XCTAssertTrue__4file4lineySbyKXK_SSyXKs12StaticStringVSutFfA0_",
        // XCTest.XCTAssertFalse(_: @autoclosure () throws -> Swift.Bool, _: @autoclosure () -> Swift.String, file: Swift.StaticString, line: Swift.UInt) -> ()
        "$s6XCTest14XCTAssertFalse__4file4lineySbyKXK_SSyXKs12StaticStringVSutF",
        // default argument 1 of XCTest.XCTAssertFalse(_: @autoclosure () throws -> Swift.Bool, _: @autoclosure () -> Swift.String, file: Swift.StaticString, line: Swift.UInt) -> ()
        "$s6XCTest14XCTAssertFalse__4file4lineySbyKXK_SSyXKs12StaticStringVSutFfA0_",
        // XCTest.XCTAssertNotNil(_: @autoclosure () throws -> Any?, _: @autoclosure () -> Swift.String, file: Swift.StaticString, line: Swift.UInt) -> ()
        "$s6XCTest15XCTAssertNotNil__4file4lineyypSgyKXK_SSyXKs12StaticStringVSutF",
        // default argument 1 of XCTest.XCTAssertNotNil(_: @autoclosure () throws -> Any?, _: @autoclosure () -> Swift.String, file: Swift.StaticString, line: Swift.UInt) -> ()
        "$s6XCTest15XCTAssertNotNil__4file4lineyypSgyKXK_SSyXKs12StaticStringVSutFfA0_",
        // (extension in Foundation):Swift.String._bridgeToObjectiveC() -> __C.NSString
        "$sSS10FoundationE19_bridgeToObjectiveCSo8NSStringCyF",
        // static (extension in Foundation):Swift.String._unconditionallyBridgeFromObjectiveC(__C.NSString?) -> Swift.String
        "$sSS10FoundationE36_unconditionallyBridgeFromObjectiveCySSSo8NSStringCSgFZ",
        // Swift.String.init(stringInterpolation: Swift.DefaultStringInterpolation) -> Swift.String
        "$sSS19stringInterpolationSSs013DefaultStringB0V_tcfC",
        // Swift.String.init(_builtinStringLiteral: Builtin.RawPointer, utf8CodeUnitCount: Builtin.Word, isASCII: Builtin.Int1) -> Swift.String
        "$sSS21_builtinStringLiteral17utf8CodeUnitCount7isASCIISSBp_BwBi1_tcfC",
        // static Swift.String.== infix(Swift.String, Swift.String) -> Swift.Bool
        "$sSS2eeoiySbSS_SStFZ",
        // static Swift.String.+= infix(inout Swift.String, Swift.String) -> ()
        "$sSS2peoiyySSz_SStFZ",
        // static Swift.MainActor.shared.getter : Swift.MainActor
        "$sScM6sharedScMvgZ",
        // (extension in Foundation):__C.NSPredicate.init(format: __shared Swift.String, _: Swift.CVarArg...) -> __C.NSPredicate
        "$sSo11NSPredicateC10FoundationE6format_ABSSh_s7CVarArg_pdtcfC",
        // (extension in CoreGraphics):__C.CGRect.isInfinite.getter : Swift.Bool
        "$sSo6CGRectV12CoreGraphicsE10isInfiniteSbvg",
        // (extension in CoreGraphics):__C.CGRect.midX.getter : CoreGraphics.CGFloat
        "$sSo6CGRectV12CoreGraphicsE4midXAC7CGFloatVvg",
        // (extension in CoreGraphics):__C.CGRect.midY.getter : CoreGraphics.CGFloat
        "$sSo6CGRectV12CoreGraphicsE4midYAC7CGFloatVvg",
        // (extension in CoreGraphics):__C.CGRect.width.getter : CoreGraphics.CGFloat
        "$sSo6CGRectV12CoreGraphicsE5widthAC7CGFloatVvg",
        // (extension in CoreGraphics):__C.CGRect.height.getter : CoreGraphics.CGFloat
        "$sSo6CGRectV12CoreGraphicsE6heightAC7CGFloatVvg",
        // (extension in CoreGraphics):__C.CGRect.isNull.getter : Swift.Bool
        "$sSo6CGRectV12CoreGraphicsE6isNullSbvg",
        // (extension in CoreGraphics):__C.CGRect.contains(__C.CGPoint) -> Swift.Bool
        "$sSo6CGRectV12CoreGraphicsE8containsySbSo7CGPointVF",
        // checked @objc completion handler block implementation for @escaping @callee_unowned @convention(block) @Sendable (@unowned __C.NSError?) -> () with result type ()
        "$sSo7NSErrorCSgIeyBhy_ytTZ_",
        // Swift._bridgeAnyObjectToAny(Swift.AnyObject?) -> Any
        "$ss018_bridgeAnyObjectToB0yypyXlSgF",
        // implicit closure #1 () -> Swift.String in default argument 1 of Swift.precondition(_: @autoclosure () -> Swift.Bool, _: @autoclosure () -> Swift.String, file: Swift.StaticString, line: Swift.UInt) -> ()
        "$ss12precondition__4file4lineySbyXK_SSyXKs12StaticStringVSutFfA0_SSycfu_",
        // Swift._assertionFailure(_: Swift.StaticString, _: Swift.StaticString, file: Swift.StaticString, line: Swift.UInt, flags: Swift.UInt32) -> Swift.Never
        "$ss17_assertionFailure__4file4line5flagss5NeverOs12StaticStringV_A2HSus6UInt32VtF",
        // Swift._assertionFailure(_: Swift.StaticString, _: Swift.String, file: Swift.StaticString, line: Swift.UInt, flags: Swift.UInt32) -> Swift.Never
        "$ss17_assertionFailure__4file4line5flagss5NeverOs12StaticStringV_SSAHSus6UInt32VtF",
        // Swift.DefaultStringInterpolation.appendLiteral(Swift.String) -> ()
        "$ss26DefaultStringInterpolationV13appendLiteralyySSF",
        // Swift.DefaultStringInterpolation.init(literalCapacity: Swift.Int, interpolationCount: Swift.Int) -> Swift.DefaultStringInterpolation
        "$ss26DefaultStringInterpolationV15literalCapacity18interpolationCountABSi_SitcfC",
    ]

    // Bridge or transform supplied values with explicit substituted-type restrictions.
    static let transport: Set<String> = [
        // Bridge/append only the verified substituted value or receiver types below.
        "$sSa10FoundationE36_unconditionallyBridgeFromObjectiveCySayxGSo7NSArrayCSgFZ",
        "$sSa2peoiyySayxGz_ABtFZ", "$sSa5countSivg", "$sSayxSicig",
        // (extension in Foundation):Swift.Dictionary._bridgeToObjectiveC() -> __C.NSDictionary
        "$sSD10FoundationE19_bridgeToObjectiveCSo12NSDictionaryCyF",
        // static (extension in Foundation):Swift.Dictionary._unconditionallyBridgeFromObjectiveC(__C.NSDictionary?) -> [A : B]
        "$sSD10FoundationE36_unconditionallyBridgeFromObjectiveCySDyxq_GSo12NSDictionaryCSgFZ",
        // (extension in Foundation):Swift.Array._bridgeToObjectiveC() -> __C.NSArray
        arrayBridge,
        // Swift.Optional.map<A, B where A1: Swift.Error, B1: ~Swift.Copyable>((A) throws(A1) -> B1) throws(A1) -> B1?
        "$sSq3mapyqd_0_Sgqd_0_xqd__YKXEqd__YKs5ErrorRd__Ri_d_0_r0_lF",
        // Swift._bridgeAnythingToObjectiveC<A>(A) -> Swift.AnyObject
        "$ss27_bridgeAnythingToObjectiveCyyXlxlF",
    ]

    // Standard collection traversal: only builtin concrete collections may supply the witnesses.
    static let collections: Set<String> = [
        "$sSTsE5first5where7ElementQzSgSbADKXE_tKF",
        "$sSTsE3max2by7ElementQzSgSbAD_ADtKXE_tKF",
        "$sSTsE10compactMapySayqd__Gqd__Sg7ElementQzKXEKlF",
        "$sSmsE6filteryxSb7ElementQzqd__YKXEqd__YKs5ErrorRd__lF", "$sSmsE6filteryxSb7ElementQzKXEKF",
        // Collection.first forwards a stored element; its collection must be builtin.
        "$sSlsE5first7ElementQzSgvg",
        // (extension in Swift):Swift.BidirectionalCollection< where A.Element == Swift.String>.joined(separator: Swift.String) -> Swift.String
        "$sSKsSS7ElementRtzrlE6joined9separatorS2S_tF",
        // (extension in Swift):Swift.Sequence.allSatisfy((A.Element) throws -> Swift.Bool) throws -> Swift.Bool
        "$sSTsE10allSatisfyyS2b7ElementQzKXEKF",
        // (extension in Swift):Swift.Collection.map<A, B where B1: Swift.Error>((A.Element) throws(B1) -> A1) throws(B1) -> [A1]
        "$sSlsE3mapySayqd__Gqd__7ElementQzqd_0_YKXEqd_0_YKs5ErrorRd_0_r0_lF",
        // (extension in Swift):Swift.Collection.isEmpty.getter : Swift.Bool
        "$sSlsE7isEmptySbvg",
        // (extension in Swift):Swift.Collection< where A.Iterator == Swift.IndexingIterator<A>>.makeIterator() -> Swift.IndexingIterator<A>
        "$sSlss16IndexingIteratorVyxG0B0RtzrlE04makeB0ACyF",
        // Swift.IndexingIterator.next() -> A.Element?
        "$ss16IndexingIteratorV4next7ElementQzSgyF",
    ]

    // Value protocols and bridging: all substituted types must have closed builtin value semantics.
    static let values: Set<String> = [
        // These operations invoke protocols; custom substituted conformances remain unproven.
        "$sSSySSxcs25LosslessStringConvertibleRzlufC", "$sSS10describingSSx_tclufC",
        "$sSS10describingSSx_tcs23CustomStringConvertibleRzlufC",
        "$sSS10describingSSx_tcs23CustomStringConvertibleRzs20TextOutputStreamableRzlufC",
        "$sSy10FoundationE8containsySbqd__SyRd__lF",
        "$sSy10FoundationE32localizedCaseInsensitiveContainsySbqd__SyRd__lF",
        "$sSlsSQ7ElementRpzrlE5split9separator9maxSplits25omittingEmptySubsequencesSay11SubSequenceQzGAB_SiSbtF",
        "$ss26DefaultStringInterpolationV06appendC0yyxs06CustomB11ConvertibleRzlF", "$ss26DefaultStringInterpolationV06appendC0yyxlF",
        "$ss17FixedWidthIntegerPsEyxSgSScfC", "$ss3maxyxx_xtSLRzlF", "$ss3minyxx_xtSLRzlF", "$ss3absyxxSLRzs13SignedNumericRzlF",
        "$s6XCTest14XCTAssertEqual__8accuracy_4file4lineyxyKXK_xyKXKxSSyXKs12StaticStringVSutSFRzlF",
        "$s6XCTest20XCTAssertGreaterThan___4file4lineyxyKXK_xyKXKSSyXKs12StaticStringVSutSLRzlF",
        "$s6XCTest17XCTAssertLessThan___4file4lineyxyKXK_xyKXKSSyXKs12StaticStringVSutSLRzlF",
        "$s6XCTest24XCTAssertLessThanOrEqual___4file4lineyxyKXK_xyKXKSSyXKs12StaticStringVSutSLRzlF",
        "$s6XCTest27XCTAssertGreaterThanOrEqual___4file4lineyxyKXK_xyKXKSSyXKs12StaticStringVSutSLRzlF",
        // XCTest.XCTAssertEqual<A where A: Swift.Equatable>(_: @autoclosure () throws -> A, _: @autoclosure () throws -> A, _: @autoclosure () -> Swift.String, file: Swift.StaticString, line: Swift.UInt) -> ()
        "$s6XCTest14XCTAssertEqual___4file4lineyxyKXK_xyKXKSSyXKs12StaticStringVSutSQRzlF",
        // Swift.Dictionary.subscript.setter : (A) -> B?
        "$sSDyq_Sgxcis",
        // Swift.DefaultStringInterpolation.appendInterpolation<A where A: Swift.CustomStringConvertible, A: Swift.TextOutputStreamable>(A) -> ()
        "$ss26DefaultStringInterpolationV06appendC0yyxs06CustomB11ConvertibleRzs20TextOutputStreamableRzlF",
    ]

    static let declarations = primitives.union(transport).union(collections).union(values)
    static let generic = transport.union(collections).union(values)
    private static let objectiveCBridges = Set(transport.filter { $0 == objectBridge || $0.contains("bridgeToObjectiveC") })
    /// These SDK bodies can format a caught Error through runtime protocols.
    /// Default-message closures do not evaluate or catch input expressions.
    static let errorFormatting = Set(declarations.filter {
        $0.hasPrefix("$s6XCTest") && ($0.contains("XCTAssert") || $0.contains("XCTUnwrap")) && $0.hasSuffix("F")
    })


    // Printed type names are accepted only alongside the caller's source import,
    // alias and declaration checks. These sets must not grow to arbitrary SDK types.
    static let valueTypes: Set<String> = ["String", "Substring", "Character", "Bool", "Int", "UInt", "Int64", "UInt64", "Int32", "UInt32", "Int16", "UInt16", "Int8", "UInt8", "Float", "Double", "CGFloat", "Never", "StaticString", "Array", "Dictionary", "Set", "Optional", "IndexingIterator", "ReversedCollection", "Range", "ClosedRange", "DefaultStringInterpolation", "XCTWaiter.Result", "XCUIElement.ElementType"]
    static let receiverTypes: Set<String> = ["XCUIApplication", "XCUIElement", "XCTestExpectation", "XCTAttachment", "XCUIScreenshot", "NSPredicate", "XCTNSPredicateExpectation", "Any", "AnyObject"]
    // Shared with the historical binding audit: accepting an SDK type at head
    // cannot authenticate a base-only alias with the same spelling.
    static let literalTypes: Set<String> = ["XCUIGestureVelocity", "MainActor", "DefaultStringInterpolation", "URL", "UUID", "UIDeviceOrientation", "XCUIApplication.State", "String", "Character", "Bool", "Int", "UInt", "Int64", "UInt64", "Double", "Float", "CGFloat", "Array", "Dictionary", "Set", "Optional", "Any",
        "XCUIApplication", "XCUIElement", "XCUIElement.ElementType", "XCTestCase", "XCTAttachment", "XCTAttachment.Lifetime", "NSPredicate", "XCTNSPredicateExpectation",
        "XCTWaiter", "XCTWaiter.Result", "XCTestExpectation", "UIDevice", "XCUIScreen", "XCUIDevice", "JSONSerialization"]
    private static let boundTypes = valueTypes.union(receiverTypes).union(literalTypes)
    static let bindingNames = Set(boundTypes.map { String($0.split(separator: ".")[0]) })
    static let nestedBindingNames = Set(boundTypes.flatMap { $0.split(separator: ".").dropFirst().map(String.init) })
    private static let collectionRoots: Set<String> = ["Array", "Dictionary", "String", "Substring", "Set", "Range", "ClosedRange"]

    private struct Nominal: Equatable {
        var name: String
        var arguments: [Nominal] = []
        func scalar(in names: Set<String>) -> Bool { arguments.isEmpty && names.contains(name) }
    }
    private typealias Types = (names: Set<String>, first: String, parameters: [Nominal])
    private static let integers: Set<String> = ["Int", "UInt", "Int64", "UInt64", "Int32", "UInt32", "Int16", "UInt16", "Int8", "UInt8"]
    private static let floating: Set<String> = ["Float", "Double", "CGFloat"]
    private static let numbers = integers.union(floating)
    private static let comparableScalars = numbers.union(["String", "Substring", "Character"])
    private static let equatableScalars = comparableScalars.union(["Bool", "XCTWaiter.Result", "XCUIElement.ElementType"])
    // These types already have the standard-library printing witnesses. An
    // unconstrained print can prefer TextOutputStreamable over description, so
    // an Int's existing CustomStringConvertible alone is insufficient there.
    private static let textOutputScalars: Set<String> = ["String", "Substring", "Character", "Float", "Double"]
    private static let descriptionScalars = integers.union(textOutputScalars).union(["Bool", "StaticString"])
    private static let relationalAssertions: Set<String> = [
        "$s6XCTest20XCTAssertGreaterThan___4file4lineyxyKXK_xyKXKSSyXKs12StaticStringVSutSLRzlF",
        "$s6XCTest17XCTAssertLessThan___4file4lineyxyKXK_xyKXKSSyXKs12StaticStringVSutSLRzlF",
        "$s6XCTest24XCTAssertLessThanOrEqual___4file4lineyxyKXK_xyKXKSSyXKs12StaticStringVSutSLRzlF",
        "$s6XCTest27XCTAssertGreaterThanOrEqual___4file4lineyxyKXK_xyKXKSSyXKs12StaticStringVSutSLRzlF"
    ]
    private static let equalityAssertions = Set(["14XCTAssertEqual", "17XCTAssertNotEqual"].map {
        "$s6XCTest" + $0 + "___4file4lineyxyKXK_xyKXKSSyXKs12StaticStringVSutSQRzlF"
    })
    private static let accuracyAssertions = Set(["14XCTAssertEqual", "17XCTAssertNotEqual"].flatMap { name in
        ["SF", "Sj"].map { "$s6XCTest" + name + "__8accuracy_4file4lineyxyKXK_xyKXKxSSyXKs12StaticStringVSut" + $0 + "RzlF" }
    } + ["$s6XCTest26XCTAssertEqualWithAccuracy__8accuracy_4file4lineyxyKXK_xyKXKxSSyXKs12StaticStringVSutSFRzlF",
         "$s6XCTest29XCTAssertNotEqualWithAccuracy____4file4lineyxyKXK_xyKXKxSSyXKs12StaticStringVSutSFRzlF"])
    static let comparisonConsumers = relationalAssertions.union(equalityAssertions).union(accuracyAssertions).union([
        "$ss3minyxx_xtSLRzlF", "$ss3maxyxx_xtSLRzlF", "$ss3minyxx_xxxdtSLRzlF", "$ss3maxyxx_xxxdtSLRzlF"
    ])

    private enum CollectionWitness {
        case elementEquality, elementOrdering, iteration, equality, ordering, set, dictionaryKey, dictionaryEquality, collectionValue
    }

    private enum CollectionProtocol: String, CaseIterable {
        case sequence = "ST", collection = "Sl", bidirectional = "SK", randomAccess = "Sk", mutable = "SM", rangeReplaceable = "Sm"

        var prefix: String { "$s" + rawValue + "s" }

        func allows(_ receiver: String) -> Bool {
            let arrays: Set<String> = ["Array", "ArraySlice", "ContiguousArray"]
            switch self {
            case .sequence, .collection: return true // traversalTypes has already verified storage and range bounds.
            case .bidirectional: return arrays.union(["String", "Substring", "Range", "ClosedRange"]).contains(receiver)
            case .randomAccess: return arrays.union(["Range", "ClosedRange"]).contains(receiver)
            case .mutable: return arrays.contains(receiver) || receiver == "Dictionary.Values"
            case .rangeReplaceable: return arrays.union(["String", "Substring"]).contains(receiver)
            }
        }
    }

    /// Standard-library ABI substitutions identify the receiver and extension's
    /// conformance even when an older capture contains only the symbol and its
    /// generic apply operands. Group by those constraints, independently of the
    /// method name (contains, firstIndex, elementsEqual, sorted, and others).
    private static func collectionWitness(_ symbol: String) -> CollectionWitness? {
        for requirement in CollectionProtocol.allCases where symbol.hasPrefix(requirement.prefix) {
            let prefix = requirement.prefix
            let extensionContext = symbol.dropFirst(prefix.count)
            if extensionContext.hasPrefix("SQ7ElementRpzrlE") || extensionContext.hasPrefix("SH7ElementRpzrlE") { return .elementEquality }
            if extensionContext.hasPrefix("SL7ElementRpzrlE") || extensionContext.hasPrefix("SkRzSL7ElementSTRpzrlE") { return .elementOrdering }
            if extensionContext.hasPrefix("SkRzrlE") || extensionContext.hasPrefix("E") { return .iteration }
        }
        if symbol.hasPrefix("$sSD") || symbol.hasPrefix("$sSh") {
            // Reading storage metadata does not consult stored keys or values.
            let member = symbol.dropFirst(4)
            if ["5countSivg", "7isEmptySbvg", "8capacitySivg", "4keysSD4KeysVyxq__Gvg",
                "6valuesSD6ValuesVyxq__Gvg", "15minimumCapacityShyxGSi_tcfC",
                "15minimumCapacitySDyxq_GSi_tcfC"].contains(member) { return nil }
            if symbol.hasPrefix("$sSDsSQR") || symbol.hasPrefix("$sSDsSHR") { return .dictionaryEquality }
            if symbol.hasPrefix("$sSD"), ["yq_Sgxc", "5index6forKey", "11removeValue6forKey",
                "11updateValue_6forKey", "17dictionaryLiteral"].contains(where: member.hasPrefix) { return .dictionaryKey }
            if symbol.hasPrefix("$sSh"), ["8contains", "6insert", "6remove", "2eeoi", "yShyxGqd", "10isDisjoint",
                "5union", "9formUnion", "12intersection", "16formIntersection", "8subtract", "11subtracting"].contains(where: member.hasPrefix) { return .set }
            // Other operations can use the value as well as the key, including
            // its formatting witnesses. Verify every substitution in that case.
            return .collectionValue
        }
        if symbol.hasPrefix("$sSn") || symbol.hasPrefix("$sSN") || symbol.hasPrefix("$sSLsE") { return .ordering }
        if ["$sSasSQR", "$sSasSHR", "$ss10ArraySliceVsSQR", "$ss10ArraySliceVsSHR", "$ss15ContiguousArrayVsSQR",
            "$ss15ContiguousArrayVsSHR", "$sSqsSQR", "$sSqsSHR", "$sSQsE", "$sSHsE"].contains(where: symbol.hasPrefix) {
            return .equality
        }
        return nil
    }

    private static let sequenceInitializers = Set(["$sSaySayxGqd__c", "$ss10ArraySliceVyAByxGqd__c", "$ss15ContiguousArrayVyAByxGqd__c"].map {
        $0 + "7ElementQyd__RszSTRd__lufC"
    })
    private static let stringSequenceInitializer = "$sSSySSxcSTRzSJ7ElementRtzlufC"
    private static let hasherCombine = "$ss6HasherV7combineyyxSHRzlF"
    // The element substitution does not identify the stored iterator or
    // collection implementation. Even AnyIterator<Int>.next() can enter a
    // project witness hidden behind the standard library's erasure box.
    private static let erasedWitnessConsumers = [
        "AnyHashable", "AnySequence", "AnyIterator", "AnyCollection",
        "AnyBidirectionalCollection", "AnyRandomAccessCollection"
    ].map { "$ss" + String($0.utf8.count) + $0 + "V" }
    private static let unlockedFormattingConsumers = ["_print_unlocked", "_debugPrint_unlocked"].map {
        "$ss" + String($0.utf8.count) + $0
    }
    private static let containerDescriptions: [String: String] = [
        "$sSa11descriptionSSvg": "Array", "$sSa16debugDescriptionSSvg": "Array",
        "$ss10ArraySliceV11descriptionSSvg": "ArraySlice", "$ss10ArraySliceV16debugDescriptionSSvg": "ArraySlice",
        "$ss15ContiguousArrayV11descriptionSSvg": "ContiguousArray", "$ss15ContiguousArrayV16debugDescriptionSSvg": "ContiguousArray",
        "$sSq16debugDescriptionSSvg": "Optional"
    ]

    static func consumesComparisonWitness(_ symbol: String) -> Bool {
        comparisonConsumers.contains(symbol) || sequenceInitializers.contains(symbol) || symbol == stringSequenceInitializer || collectionWitness(symbol) != nil
    }

    /// Formatting can dynamically open Any and choose a runtime conformance.
    /// A direct function reference to print is not an edge to the printed
    /// value's TextOutputStreamable/description/reflection implementation.
    static func consumesRuntimeWitness(_ symbol: String) -> Bool {
        consumesComparisonWitness(symbol) || consumesFormattingWitness(symbol) || symbol == hasherCombine || objectiveCBridges.contains(symbol) || symbol == dataFromObjectiveC ||
            erasedWitnessConsumers.contains(where: symbol.hasPrefix) ||
            // SDK varargs APIs erase the encoding witness into [any CVarArg].
            // Constructing a project argument is not an edge to its encoding
            // witness. The protocol in the ABI does not close that operand.
            (symbol.contains("s7CVarArg") &&
             ["$ss", "$sSS10FoundationE", "$sSo", "$s10Foundation"].contains(where: symbol.hasPrefix)) ||
            // Foundation invokes the supplied FormatStyle/ParseStrategy inside
            // its generic body. The value being formatted is not the callback.
            ((symbol.hasPrefix("$s10Foundation") || symbol.contains("10FoundationE")) &&
             (symbol.contains("9formatted") || symbol.contains("8strategy") ||
              symbol.hasPrefix("$s10Foundation11FormatStyleP") || symbol.hasPrefix("$s10Foundation13ParseStrategyP")))
    }

    private static func consumesFormattingWitness(_ symbol: String) -> Bool {
        containerDescriptions[symbol] != nil ||
            unlockedFormattingConsumers.contains(where: symbol.hasPrefix) ||
            ["$sSS10describing", "$sSS10reflecting", "$sSSySSxcs25LosslessStringConvertible",
             "$ss26DefaultStringInterpolationV06appendC0", "$ss5print", "$ss10debugPrint",
             "$ss4dump", "$ss6MirrorV10reflecting"].contains(where: symbol.hasPrefix)
    }

    private static let geometryFormattingTypes: Set<String> = ["CGPoint", "CGSize", "CGRect", "CGVector", "CGAffineTransform"]
    static let comparisonBindingNames = bindingNames.union(nestedBindingNames).union(geometryFormattingTypes).union([
        "ArraySlice", "ContiguousArray", "_ArrayBuffer", "_ContiguousArrayBuffer", "SystemRandomNumberGenerator", "Swift", "Foundation", "StringLiteralType", "NSString"
    ])
    static let dictionaryViewNames: Set<String> = ["Keys", "Values"]

    private static func collectionTypeNames(_ arguments: String, for symbol: String, witness: CollectionWitness,
                                            formattingExtensions: Set<String>?) -> Set<String>? {
        guard let operands = typeComponents(arguments[...]), let first = operands.first else { return nil }
        // Each SDK protocol must already have its own built-in conformance.
        // A project can add MutableCollection to Set, or RandomAccessCollection
        // to String, without changing the receiver's nominal SDK identity.
        let receiverProtocol = CollectionProtocol.allCases.first { symbol.hasPrefix($0.prefix) }
        if let receiverProtocol {
            guard let receiver = traversalTypes(first), receiverProtocol.allows(receiver.first),
                  CollectionProtocol.allCases.filter({ symbol.contains($0.rawValue + "Rz") })
                    .allSatisfy({ $0.allows(receiver.first) }) else { return nil }
        }
        // Only constraints in the member signature introduce another operand.
        // MutableCollection.sort() constrains Self to RandomAccessCollection.
        let member = symbol.range(of: "rlE").map { symbol[$0.upperBound...] } ?? symbol[...]
        let sequenceProtocols = CollectionProtocol.allCases.filter { member.contains($0.rawValue + "Rd") }
        let sequenceOperand = !sequenceProtocols.isEmpty || member.contains("SXRd")
        let randomOperand = member.contains("SGRd")
        var names = Set<String>()
        if randomOperand {
            guard !sequenceOperand, operands.count == 2, let generator = parsedTypes(String(operands[1])),
                  generator.parameters.count == 1,
                  generator.parameters[0].scalar(in: ["SystemRandomNumberGenerator", "Swift.SystemRandomNumberGenerator"]) else { return nil }
            names.formUnion(generator.names)
        }
        let sequences: ArraySlice<Substring>
        switch witness {
        case .elementEquality, .elementOrdering:
            guard operands.count == (sequenceOperand ? 2 : 1) else { return nil }
            sequences = operands[...]
        case .iteration:
            guard !sequenceOperand || operands.count >= 2 else { return nil }
            sequences = sequenceOperand ? operands[...] : operands.prefix(1)
        case .dictionaryKey, .dictionaryEquality, .set:
            let stored = witness == .set ? 1 : 2
            guard sequenceOperand ? operands.count > stored : operands.count == stored else { return nil }
            // Key lookup never calls a value witness. Dictionary equality needs both.
            for operand in operands.prefix(witness == .dictionaryEquality ? 2 : 1) {
                guard let type = parsedTypes(String(operand)), type.parameters.count == 1,
                      closedEquality(type.parameters[0]) else { return nil }
                names.formUnion(type.names)
            }
            sequences = operands.dropFirst(stored)
        case .collectionValue:
            guard let types = parsedTypes(arguments), types.parameters.count == (symbol.hasPrefix("$sSh") ? 1 : 2),
                  types.parameters.allSatisfy(closedEquality), formattingExtensions?.isDisjoint(with: types.names) == true else { return nil }
            return types.names
        case .ordering, .equality:
            guard operands.count == 1, let types = parsedTypes(String(first)), let type = types.parameters.first,
                  witness == .ordering ? type.scalar(in: comparableScalars) : closedEquality(type) else { return nil }
            return types.names
        }
        for index in sequences.indices {
            guard let types = traversalTypes(sequences[index], requiring: witness),
                  (index == 0 && receiverProtocol != nil) || sequenceProtocols.allSatisfy({ $0.allows(types.first) }) else { return nil }
            names.formUnion(types.names)
        }
        return names
    }

    /// These SDK implementations call a conformance without a direct SIL edge
    /// from the caller. Its printed substitution still requires a source binding.
    static func runtimeWitnessTypeNames(_ arguments: String, for symbol: String, formattingExtensions: Set<String>?,
                                       reviewedStorage: Bool = false) -> Set<String>? {
        // Bridging Any, Error or collection elements can discover CustomNSError,
        // LocalizedError or _ObjectiveCBridgeable inside the runtime. Reuse the
        // closed bridge contract; erasure is not a witness proof.
        if objectiveCBridges.contains(symbol) {
            return allows(arguments, for: symbol) ? requiredTypeIdentities(arguments, for: symbol) : nil
        }
        if symbol == hasherCombine || containerDescriptions[symbol] != nil {
            guard let types = parsedTypes(arguments), types.parameters.count == 1,
                  closedEquality(types.parameters[0]) else { return nil }
            let names = types.names.union(containerDescriptions[symbol].map { [$0] } ?? [])
            guard containerDescriptions[symbol] == nil || formattingExtensions?.isDisjoint(with: names) == true else { return nil }
            return names
        }
        if consumesFormattingWitness(symbol) {
            // These C structs contain only CGFloat fields. Their SDK mirror
            // and debug-description implementations cannot open project values.
            // Unconstrained interpolation can prefer a retroactive text-output
            // conformance, so the complete extension inventory is mandatory.
            if ["$sSS10describingSSx_tclufC", "$ss26DefaultStringInterpolationV06appendC0yyxlF"].contains(symbol),
               let types = parsedTypes(arguments), types.parameters.count == 1,
               types.parameters[0].scalar(in: geometryFormattingTypes),
               formattingExtensions?.isDisjoint(with: types.names) == true { return types.names }
            // Erased/variadic print, debugPrint, dump and reflection have no
            // closed generic value operand. Do not authenticate them using a
            // stream's specialization or a type name printed as Any.
            guard values.contains(symbol), let types = parsedTypes(arguments),
                  valueWitnesses(types.parameters, symbol: symbol) else { return nil }
            return types.names
        }
        if symbol == stringSequenceInitializer {
            guard let operands = typeComponents(arguments[...]), operands.count == 1,
                  let names = traversalTypes(operands[0])?.names else { return nil }
            return names.union(["String"])
        }
        if sequenceInitializers.contains(symbol) {
            // The first substitution is the result Element. Only the second
            // supplies the iterator, including for tuples and closure elements.
            guard let operands = typeComponents(arguments[...]), operands.count == 2 else { return nil }
            // Swift's serialized Array fast path supplies its internal storage
            // to ContiguousArray. Only a dependency-binding review can establish
            // this otherwise unqualified, non-public nominal identity. Keep
            // elements with reference storage opaque even under that review.
            if reviewedStorage, let storage = parsedTypes(String(operands[1])),
               storage.parameters.count == 1, let type = storage.parameters.first,
               ["_ArrayBuffer", "_ContiguousArrayBuffer"].contains(type.name),
               type.arguments.count == 1, type.arguments[0].scalar(in: numbers.union(["Bool"])),
               let element = parsedTypes(String(operands[0])), element.parameters == type.arguments {
                return storage.names.union(element.names)
            }
            return traversalTypes(operands[1])?.names
        }
        if let witness = collectionWitness(symbol) {
            return collectionTypeNames(arguments, for: symbol, witness: witness, formattingExtensions: formattingExtensions)
        }
        guard let types = parsedTypes(arguments), types.parameters.count == 1, let type = types.parameters.first else { return nil }
        // An assertion can print either value on failure. These scalar values
        // already implement the standard text-output witness.
        if symbol.hasPrefix("$s6XCTest"), !type.scalar(in: textOutputScalars),
           formattingExtensions?.isDisjoint(with: types.names) != true { return nil }
        if equalityAssertions.contains(symbol) { return closedEquality(type) ? types.names : nil }
        if accuracyAssertions.contains(symbol) { return type.scalar(in: symbol.hasSuffix("SFRzlF") ? floating : numbers) ? types.names : nil }
        return comparisonConsumers.contains(symbol) && type.scalar(in: comparableScalars) ? types.names : nil
    }

    /// Keep nesting and argument roles: a flat set of builtin names cannot prove
    /// a conditional conformance (or distinguish Optional<Int> from Int).
    private static func parsedTypes(_ arguments: String) -> Types? {
        guard arguments.utf8.count <= 4096 else { return nil }
        let chars = Array(arguments)
        var index = 0, names = Set<String>()
        func spaces() { while index < chars.count && chars[index] == " " { index += 1 } }
        func take(_ c: Character) -> Bool {
            spaces()
            guard index < chars.count && chars[index] == c else { return false }
            index += 1; return true
        }
        func type(_ depth: Int) -> Nominal? {
            guard depth < 32 else { return nil }
            spaces()
            var result: Nominal
            if take("[") {
                guard let first = type(depth + 1) else { return nil }
                if take(":") {
                    guard let second = type(depth + 1) else { return nil }
                    result = Nominal(name: "Dictionary", arguments: [first, second])
                } else { result = Nominal(name: "Array", arguments: [first]) }
                guard take("]") else { return nil }
            } else {
                let start = index
                while index < chars.count && (chars[index].isLetter || chars[index].isNumber || chars[index] == "_" || chars[index] == ".") { index += 1 }
                guard index > start else { return nil }
                result = Nominal(name: String(chars[start..<index]))
                if take("<") {
                    guard let first = type(depth + 1) else { return nil }
                    result.arguments.append(first)
                    while take(",") {
                        guard let next = type(depth + 1) else { return nil }
                        result.arguments.append(next)
                    }
                    guard take(">") else { return nil }
                }
            }
            names.insert(result.name)
            if take("?") {
                names.insert("Optional")
                result = Nominal(name: "Optional", arguments: [result])
            }
            return result
        }
        guard let first = type(0) else { return nil }
        var parameters = [first]
        while take(",") {
            guard let next = type(0) else { return nil }
            parameters.append(next)
        }
        spaces()
        return index == chars.count ? (names, first.name, parameters) : nil
    }

    // Only the SDK's existing Equatable/Hashable conformances, including their
    // recursively checked conditions. No retroactive conformance is inferred.
    private static func closedEquality(_ type: Nominal) -> Bool {
        if type.scalar(in: equatableScalars) { return true }
        switch type.name {
        case "Optional", "Array", "Set":
            return type.arguments.count == 1 && type.arguments.allSatisfy(closedEquality)
        case "Dictionary":
            return type.arguments.count == 2 && type.arguments.allSatisfy(closedEquality)
        case "Range", "ClosedRange":
            return type.arguments.count == 1 && type.arguments[0].scalar(in: comparableScalars)
        default: return false
        }
    }

    private static func closedBridge(_ type: Nominal) -> Bool {
        let scalars = integers.union(["String", "Bool", "Float", "Double"])
        let objects = receiverTypes.subtracting(["Any", "AnyObject"])
        if type.scalar(in: scalars.union(objects)) { return true }
        switch type.name {
        case "Array": return type.arguments.count == 1 && type.arguments.allSatisfy(closedBridge)
        case "Set": return type.arguments.count == 1 && type.arguments.allSatisfy { closedEquality($0) && closedBridge($0) }
        case "Dictionary": return type.arguments.count == 2 && closedEquality(type.arguments[0]) && type.arguments.allSatisfy(closedBridge)
        default: return false
        }
    }

    private static func valueWitnesses(_ types: [Nominal], symbol: String) -> Bool {
        guard !types.isEmpty else { return false }
        func one(_ names: Set<String>) -> Bool { types.count == 1 && types[0].scalar(in: names) }
        switch symbol {
        case "$sSS10describingSSx_tclufC", "$ss26DefaultStringInterpolationV06appendC0yyxlF",
             "$sSS10describingSSx_tcs23CustomStringConvertibleRzs20TextOutputStreamableRzlufC",
             "$ss26DefaultStringInterpolationV06appendC0yyxs06CustomB11ConvertibleRzs20TextOutputStreamableRzlF":
            return one(textOutputScalars)
        case "$sSS10describingSSx_tcs23CustomStringConvertibleRzlufC",
             "$ss26DefaultStringInterpolationV06appendC0yyxs06CustomB11ConvertibleRzlF":
            return one(descriptionScalars)
        case "$sSSySSxcs25LosslessStringConvertibleRzlufC":
            return one(integers.union(["String", "Bool", "Float", "Double"]))
        case "$ss17FixedWidthIntegerPsEyxSgSScfC": return one(integers)
        case "$ss3absyxxSLRzs13SignedNumericRzlF": return one(numbers.subtracting(integers.filter { $0.hasPrefix("U") }))
        case "$ss3maxyxx_xtSLRzlF", "$ss3minyxx_xtSLRzlF": return one(comparableScalars)
        case "$s6XCTest20XCTAssertGreaterThan___4file4lineyxyKXK_xyKXKSSyXKs12StaticStringVSutSLRzlF",
             "$s6XCTest17XCTAssertLessThan___4file4lineyxyKXK_xyKXKSSyXKs12StaticStringVSutSLRzlF",
             "$s6XCTest24XCTAssertLessThanOrEqual___4file4lineyxyKXK_xyKXKSSyXKs12StaticStringVSutSLRzlF",
             "$s6XCTest27XCTAssertGreaterThanOrEqual___4file4lineyxyKXK_xyKXKSSyXKs12StaticStringVSutSLRzlF":
            return one(comparableScalars.intersection(textOutputScalars))
        case "$s6XCTest14XCTAssertEqual__8accuracy_4file4lineyxyKXK_xyKXKxSSyXKs12StaticStringVSutSFRzlF": return one(floating.intersection(textOutputScalars))
        case "$sSy10FoundationE8containsySbqd__SyRd__lF", "$sSy10FoundationE32localizedCaseInsensitiveContainsySbqd__SyRd__lF":
            return types.count == 2 && types.allSatisfy { $0.scalar(in: ["String", "Substring"]) }
        case "$sSlsSQ7ElementRpzrlE5split9separator9maxSplits25omittingEmptySubsequencesSay11SubSequenceQzGAB_SiSbtF":
            guard types.count == 1 else { return false }
            let type = types[0]
            return type.scalar(in: ["String", "Substring"]) ||
                (type.name == "Array" && type.arguments.count == 1 && type.arguments.allSatisfy(closedEquality))
        case "$s6XCTest14XCTAssertEqual___4file4lineyxyKXK_xyKXKSSyXKs12StaticStringVSutSQRzlF":
            // Failure diagnostics also print the values through runtime protocols.
            return one(equatableScalars.intersection(textOutputScalars))
        case "$sSDyq_Sgxcis": return types.count == 2 && types.allSatisfy(closedEquality)
        default: return false
        }
    }

    static func typeNames(_ arguments: String) -> Set<String>? { parsedTypes(arguments)?.names }

    static func closedCollectionBridgeTypes(_ arguments: String, for symbol: String) -> Set<String>? {
        let count = symbol == dictionaryFromObjectiveC ? 2 : symbol == arrayFromObjectiveC ? 1 : 0
        guard count > 0, let types = parsedTypes(arguments), types.parameters.count == count,
              types.parameters.allSatisfy(closedBridge) else { return nil }
        return types.names
    }

    /// Split only at the outer type level, respecting SIL function arrows.
    private static func typeComponents(_ text: Substring, separatedBy separator: Character = ",") -> [Substring]? {
        guard text.utf8.count <= 4096 else { return nil }
        var parts = [Substring](), closers = [Character](), start = text.startIndex, previous: Character?
        for index in text.indices {
            let c = text[index]
            switch c {
            case "<": closers.append(">")
            case "[": closers.append("]")
            case "(": closers.append(")")
            case ">" where previous == "-": break
            case ">", "]", ")": guard closers.popLast() == c else { return nil }
            case separator where closers.isEmpty:
                parts.append(text[start..<index])
                start = text.index(after: index)
            default: break
            }
            previous = c
        }
        guard closers.isEmpty else { return nil }
        parts.append(text[start...])
        return parts.allSatisfy { $0.contains { !$0.isWhitespace } } ? parts : nil
    }

    /// Only the source storage supplies an iterator. Ordering and equality also
    /// use the element, which is the key or value for a dictionary projection.
    private static func traversalTypes(_ operand: Substring, requiring witness: CollectionWitness = .iteration) -> Types? {
        var type = Substring(operand.trimmingCharacters(in: .whitespaces))
        let view = [".Keys", ".Values"].first(where: type.hasSuffix)
        if let view { type = type.dropLast(view.count) }
        let root: String, arguments: [Substring]
        if type.first == "[", type.last == "]" {
            guard let parts = typeComponents(type.dropFirst().dropLast(), separatedBy: ":"), parts.count <= 2 else { return nil }
            root = parts.count == 2 ? "Dictionary" : "Array"
            arguments = parts
        } else if let open = type.firstIndex(of: "<"), type.last == ">" {
            root = String(type[..<open])
            guard let parts = typeComponents(type[type.index(after: open)...].dropLast()) else { return nil }
            arguments = parts
            switch root {
            case "Range", "ClosedRange":
                guard view == nil, parts.count == 1, let types = parsedTypes(String(type)),
                      types.parameters.first?.arguments.first?.scalar(in: integers) == true else { return nil }
                return types
            case "Array", "ArraySlice", "ContiguousArray", "Set": guard parts.count == 1 else { return nil }
            case "Dictionary": guard parts.count == 2 else { return nil }
            default: return nil
            }
        } else {
            guard view == nil, type == "String" || type == "Substring" else { return nil }
            return ([String(type)], String(type), [Nominal(name: String(type))])
        }
        guard view == nil || root == "Dictionary" else { return nil }
        let receiver = root + (view ?? "")
        // A project extension can introduce its own Dictionary.Keys or Values.
        // SIL prints the same qualified name as the standard library view.
        var names: Set<String> = [receiver]
        if witness == .elementOrdering || witness == .elementEquality {
            guard root != "Dictionary" || view != nil,
                  let element = parsedTypes(String(arguments[view == ".Values" ? 1 : 0])), element.parameters.count == 1,
                  witness == .elementOrdering ? element.parameters[0].scalar(in: comparableScalars) : closedEquality(element.parameters[0]) else { return nil }
            names.formUnion(element.names)
        }
        return (names, receiver, [Nominal(name: receiver)])
    }

    private static func relevantTypes(_ arguments: String, for symbol: String) -> Types? {
        guard collections.contains(symbol) else { return parsedTypes(arguments) }
        // The remaining substitutions can be callbacks, thrown errors or results.
        guard let first = typeComponents(arguments[...])?.first, let types = traversalTypes(first),
              collectionRoots.contains(types.first) else { return nil }
        return types
    }

    static func requiredTypeIdentities(_ arguments: String, for symbol: String) -> Set<String>? {
        if symbol == objectBridge && arguments == unreachableNil { return [] }
        guard let types = relevantTypes(arguments, for: symbol) else { return nil }
        if collections.contains(symbol), !["Range", "ClosedRange"].contains(types.first) { return [types.first] }
        return types.names
    }

    /// Explain the missing effect proof separately from a known comparison
    /// witness. Nominal SDK type identity does not close runtime formatting.
    static func missingWitnessProof(_ arguments: String, for symbol: String) -> String? {
        guard let types = parsedTypes(arguments), types.parameters.count == 1,
              !allows(arguments, for: symbol) else { return nil }
        let witness: String
        if symbol == "$s6XCTest14XCTAssertEqual___4file4lineyxyKXK_xyKXKSSyXKs12StaticStringVSutSQRzlF",
           closedEquality(types.parameters[0]) {
            witness = "Equatable"
        } else if relationalAssertions.contains(symbol), types.parameters[0].scalar(in: comparableScalars) {
            // A scalar SDK Comparable conformance is known, but its failure
            // printing can still dispatch through project/runtime protocols.
            // Containers and arbitrary project Comparable witnesses stay opaque.
            witness = "Comparable"
        } else { return nil }
        return "Even with a supported \(witness) witness, XCTest assertion failure formatting for " + arguments +
            " may invoke TextOutputStreamable, CustomStringConvertible, CustomDebugStringConvertible or CustomReflectable; " +
            "the capture does not prove absence or effects of project/foreign runtime formatting conformances"
    }

    static func allows(_ arguments: String, for symbol: String) -> Bool {
        guard generic.contains(symbol) else { return false }
        if symbol == objectBridge && arguments == unreachableNil { return true }
        guard let types = relevantTypes(arguments, for: symbol) else { return false }
        let names = types.names
        if values.contains(symbol) { return valueWitnesses(types.parameters, symbol: symbol) }
        if collections.contains(symbol) {
            guard collectionRoots.contains(types.first) else { return false }
            // Only built-in conformances to the protocol used by this operation.
            if symbol == "$sSmsE6filteryxSb7ElementQzqd__YKXEqd__YKs5ErrorRd__lF" || symbol == "$sSmsE6filteryxSb7ElementQzKXEKF" ||
               symbol == "$sSKsSS7ElementRtzrlE6joined9separatorS2S_tF" {
                return ["Array", "String", "Substring"].contains(types.first)
            }
            if ["Range", "ClosedRange"].contains(types.first) {
                let bound = types.parameters.first?.arguments ?? []
                return bound.count == 1 && bound[0].scalar(in: integers)
            }
            return true
        }
        guard names.isSubset(of: valueTypes.union(receiverTypes)) else { return false }
        // Bridging can invoke a retroactive _ObjectiveCBridgeable witness even
        // for a nominally builtin wrapper such as Optional. Require a known
        // bridging conformance recursively, not just a whitelist of type names.
        if symbol == objectBridge || symbol.contains("BridgeFromObjectiveC") || symbol.contains("bridgeToObjectiveC") {
            return types.parameters.allSatisfy(closedBridge)
        }
        return transport.contains(symbol)
    }
}
