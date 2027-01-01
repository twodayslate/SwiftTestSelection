// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Testing
@testable import TestImpact

@Test func mixedBodyReviewRequiresCapturedUnchangedUnownedDocumentation() {
    let policy = UIFeatureMappings(version: 3, features: [], ignoredDocumentation: ["**.md"])
    func documents(_ captured: [String] = ["AGENTS.md", "Documentation/Guide.md", "Compiled.md", "config.json"],
                   before: UIFeatureMappings? = policy, after: UIFeatureMappings? = policy) -> Set<String> {
        HeadOnlyRuntimeSourceEvidence.reviewedDocumentation(captured: captured, current: after,
            historical: before, owned: ["Compiled.md", "Tests/Entry.swift"])
    }
    #expect(documents() == ["AGENTS.md", "Documentation/Guide.md"])
    #expect(documents([]).isEmpty)
    #expect(documents(before: nil).isEmpty)
    #expect(documents(after: nil).isEmpty)
    var changedPolicy = policy
    changedPolicy.ignoredDocumentation = ["AGENTS.md"]
    #expect(documents(before: changedPolicy).isEmpty)
    #expect(documents(after: changedPolicy).isEmpty)

    let changed: Set<String> = ["Tests/Entry.swift", "AGENTS.md"]
    #expect(changed.subtracting(documents()) == ["Tests/Entry.swift"])
    // An unsealed document, a compiled Markdown input or another build input
    // cannot acquire the one-body proof by sharing a comparison with a test.
    for unsupported in ["Uncaptured.md", "Compiled.md", "config.json", "Tests/Other.swift"] {
        #expect(changed.union([unsupported]).subtracting(documents()) != ["Tests/Entry.swift"])
    }
}
