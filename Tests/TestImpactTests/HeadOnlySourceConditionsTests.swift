// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Testing
@testable import TestImpact

@Test(arguments: ["App/Fixture.swift", "Extension/Entry.swift", "Core/Model.swift", "UI/Tests.swift"])
func headOnlyInputConditionsUseDirectSourceIdentity(path: String) {
    let condition = UIFeatureMappings.Condition.any([
        .sourceChanged("App/**.swift"), .sourceChanged("Extension/**.swift")
    ])
    let context = HeadOnlySourceConditions(knownPaths: ["App/Fixture.swift", "Extension/Entry.swift", "Core/Model.swift", "UI/Tests.swift"],
                                          semanticPaths: [path])
    let result = context.evaluate(condition)
    #expect(result.status == (["App/Fixture.swift", "Extension/Entry.swift"].contains(path) ? .matched : .notMatched))
    #expect(result.children.flatMap(\.changes) == (["App/Fixture.swift", "Extension/Entry.swift"].contains(path) ? [path] : []))
}

@Test func headOnlyInputConditionsKeepMissingHistoricalOrUnsupportedInputsOpen() {
    let context = HeadOnlySourceConditions(knownPaths: ["App/A.swift"], semanticPaths: ["App/A.swift"])
    for condition in [UIFeatureMappings.Condition.any([.sourceChanged("App/A.swift"), .sourceChanged("Missing/**")]),
                      .all([.sourceChanged("App/A.swift"), .symbolChanged("App.a()")]),
                      .sourceChanged("App/Info.plist"), .any([]), .sourceChanged("../outside.swift")] {
        #expect(context.evaluate(condition).status == .unresolved)
    }
    var incomplete = context
    incomplete.failure = "Historical Git syntax unavailable"
    let result = incomplete.evaluate(.sourceChanged("App/A.swift"))
    #expect(result.status == .unresolved)
    #expect(result.reason == incomplete.failure)
}

@Test func headOnlyInputConditionsKeepNoopsAndBooleanCombinations() {
    let known: Set<String> = ["App/A.swift", "App/B.swift"]
    let condition = UIFeatureMappings.Condition.all([.sourceChanged("App/A.swift"), .sourceChanged("App/B.swift")])
    for paths: Set<String> in [[], ["App/A.swift"], known] {
        let context = HeadOnlySourceConditions(knownPaths: known, semanticPaths: paths)
        #expect(context.evaluate(condition).status == (paths == known ? .matched : .notMatched))
    }
}
