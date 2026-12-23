// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import Testing
@testable import TestImpact

@Test(arguments: ["App/A.swift", "App/Info.plist", "UI/Test.swift", "Core/Model.swift"])
func fileInputConditionsKeepDirectRawReaders(path: String) throws {
    let context = FileInputConditionContext(known: ["App/A.swift", "App/Info.plist", "UI/Test.swift", "Core/Model.swift"],
                                            unverified: [], changed: [path])
    let inputs = HeadOnlySourceConditions(knownPaths: context.known, semanticPaths: [], fileInputs: context)
    let condition = UIFeatureMappings.Condition.any([.fileChanged("App/**.swift"), .fileChanged("App/**.plist")])
    #expect(inputs.evaluate(condition).status == (path.hasPrefix("App/") ? .matched : .notMatched))
    // Raw comments remain dependencies of file readers while their executable
    // Swift syntax is unchanged. Callee changes outside the read set are not.
    #expect(inputs.evaluate(.sourceChanged("App/A.swift")).status == .notMatched)
    let decoded = try JSONDecoder().decode(UIFeatureMappings.Condition.self, from: JSONEncoder().encode(condition))
    #expect(decoded.filePatterns == ["App/**.swift", "App/**.plist"])
    #expect(decoded.sourcePatterns.isEmpty)
    #expect(decoded.symbolPatterns.isEmpty)
}

@Test func fileInputConditionsKeepMissingAndTransformedInputsUnresolved() {
    let context = FileInputConditionContext(known: ["App/A.swift", "App/Link.swift"],
                                            unverified: ["App/Link.swift"], changed: ["App/A.swift"])
    #expect(context.evaluate("App/A.swift").status == .unresolved)
    #expect(context.evaluate("App/**.swift").status == .unresolved)
    #expect(context.evaluate("Missing/**").status == .unresolved)
    let complete = FileInputConditionContext(known: ["App/A.swift"], unverified: [], changed: [])
    #expect(complete.evaluate("Future/**.plist").status == .notMatched)
    let missing = HeadOnlySourceConditions(knownPaths: context.known, semanticPaths: [])
    #expect(missing.evaluate(.fileChanged("App/A.swift")).status == .unresolved)
    #expect(missing.evaluate(.fileChanged("../escape")).status == .unresolved)
    #expect(UIConditionContext(sides: []).evaluate(.fileChanged("App/A.swift")).status == .unresolved)
}

@Test func fileInputConditionsRequireActualCapturedGitEvidence() {
    let graph = XcodeTestGraph(targets: [], tests: [])
    #expect(throws: (any Error).self) {
        try FileInputConditionContext.verified(current: graph, source: .init(base: [:]), baseRevision: "base",
                                               changes: [], buildFailure: nil)
    }
}
