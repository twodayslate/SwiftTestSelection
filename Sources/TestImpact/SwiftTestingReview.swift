// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation
import SwiftParser
import SwiftSyntax

/// Process and callback policies have different trust boundaries. In particular
/// a verified post-filter callback says nothing about linked registrations.
public struct SwiftTestingDiscoveryRule: Codable, Equatable, Sendable {
    public var target: String
    public var hosts: [String]
    public var modules: [String]
    public var factories: [String]
    public var eagerDependencies: [String]
    public var inputs: [String: String]
    public var rationale: String
}

public struct SwiftTestingScopeRule: Codable, Equatable, Sendable {
    public enum Effect: String, Codable, Sendable { case caseStorage, applicationSession, portrait }
    public var target: String
    public var trait: String
    public var effect: Effect
    public var source: String
    public var sourceBlob: String
    public var consumers: [String]
    public var state: String
    public var store: String?
    public var application: String?
    public var runner: String?
    public var runnerBlob: String?
    public var rationale: String
}

public struct SwiftTestingReviewDecision: Codable, Equatable, Sendable {
    public var target: String
    public var effect: String
    public var trait: String?
    public var status: String
    public var reason: String
    public var tests: [String]
    public var excludedFromFallback: [String]
    public var retainedObservers: [String]
}

extension UIFeatureMappings {
    var reviewsTestingEffects: Bool {
        swiftTestingDiscoveryRules?.isEmpty == false || swiftTestingScopeRules?.isEmpty == false ||
            helperOwnershipRules?.contains { $0.swiftTestingRuntime == true } == true
    }

    func validateTestingEffects() throws {
        guard reviewsTestingEffects else { return }
        guard version == 3 else { throw ImpactError("Swift Testing effect rules require mapping version 3") }
        func exact(_ values: [String]) -> Bool {
            Set(values).count == values.count && values.allSatisfy { !$0.isEmpty && !$0.contains("*") }
        }
        func pin(_ path: String, _ blob: String) -> Bool {
            path.components(separatedBy: "/").allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." } &&
                [40, 64].contains(blob.utf8.count) && blob.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }
        for rule in helperOwnershipRules ?? [] where rule.swiftTestingRuntime == true {
            guard rule.runtimeReview == nil, exact(rule.callers),
                  rule.callers.allSatisfy({ $0.hasPrefix(rule.target + "/") && $0.split(separator: "/").count == 3 }) else {
                throw ImpactError("Swift Testing runtime ownership requires exact callers and cannot mix runtime review modes")
            }
        }
        var targets = Set<String>(), traits = Set<[String]>()
        for rule in swiftTestingDiscoveryRules ?? [] {
            guard targets.insert(rule.target).inserted, exact([rule.target]), exact(rule.hosts), !rule.hosts.isEmpty,
                  exact(rule.modules), !rule.modules.isEmpty, exact(rule.factories), !rule.factories.isEmpty,
                  exact(rule.eagerDependencies), rule.inputs.allSatisfy({ pin($0.key, $0.value) }),
                  !rule.rationale.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ImpactError("Invalid or duplicate discovery rule for " + rule.target)
            }
        }
        for rule in swiftTestingScopeRules ?? [] {
            guard traits.insert([rule.target, rule.trait]).inserted, exact([rule.target]),
                  rule.trait.isValidSwiftIdentifier(for: .memberAccess), rule.source.hasSuffix(".swift"),
                  pin(rule.source, rule.sourceBlob), fixtureStates?[rule.state] != nil,
                  !rule.consumers.isEmpty, exact(rule.consumers),
                  rule.consumers.allSatisfy({ $0.hasPrefix(rule.target + "/") && $0.split(separator: "/").count == 3 }),
                  !rule.rationale.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ImpactError("Invalid or duplicate scope rule for " + rule.target + "." + rule.trait)
            }
            if rule.effect == .caseStorage {
                guard rule.store?.isValidSwiftIdentifier(for: .memberAccess) == true,
                      rule.application == nil, rule.runner == nil, rule.runnerBlob == nil else {
                    throw ImpactError("Case storage requires a concrete store and no application contract")
                }
            } else {
                guard rule.store == nil, let app = rule.application, !app.isEmpty,
                      app.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [45, 46].contains($0) }),
                      let runner = rule.runner, let blob = rule.runnerBlob, pin(runner, blob) else {
                    throw ImpactError("UI scopes require an application identifier and pinned runner evidence")
                }
            }
        }
    }
}

/// Read only Git objects. Replaying against a different direct base must not
/// reuse an export comparison made against the original base.
struct TestingReviewFiles {
    let head: XcodeBaseSourceCache
    let base: XcodeBaseSourceCache
    let evidence: HeadOnlyRuntimeSourceEvidence
    private let unavailableInputs: Set<String>

    init(root: URL, base: XcodeBaseSourceCache, artifact: XcodeBuildArtifact) throws {
        self.base = base
        head = try XcodeBaseSourceCache(root: root, base: artifact.revision)
        guard let receipt = artifact.headOnlyBuildEvidence?.gitExport, let pair = receipt.comparison,
              pair.version == CapturedGitExport.Comparison.currentVersion, pair.buildInputs != nil,
              let revisionDependent = receipt.revisionDependent else {
            throw ImpactError("Missing captured Git export inventory")
        }
        unavailableInputs = Set(receipt.modified + receipt.omitted + revisionDependent)
        let checked = try base.reviewReceipt(for: artifact.revision, original: receipt)
        evidence = try base.ownershipEvidence(headRevision: artifact.revision, capturedExport: checked)
    }

    func pinned(_ path: String, blob: String) throws -> Data {
        guard !unavailableInputs.contains(path), !evidence.changedPaths.contains(path),
              !evidence.unverifiedArchiveSources.contains(path),
              try head.sourceTree()?.regularBlobs[path] == blob, try base.sourceTree()?.regularBlobs[path] == blob,
              let data = try head.content(path: path) else { throw ImpactError("Changed or missing reviewed input " + path) }
        return data
    }

    func tree(_ path: String, historical: Bool = false) throws -> SourceFileSyntax {
        guard !evidence.unverifiedArchiveSources.contains(path),
              let data = try (historical ? base : head).content(path: path),
              let text = String(data: data, encoding: .utf8) else { throw ImpactError("Missing Git source " + path) }
        let tree = Parser.parse(source: text)
        guard !tree.hasError else { throw ImpactError("Invalid Swift source " + path) }
        return tree
    }
}

struct SwiftTestingReview {
    let current: XcodeTestGraph
    let source: XcodeHeadOnlySources
    let graph: DependencyGraph
    let index: DependencyIndex
    let baseRevision: String
    let buildFailure: String?
    let changed: [SourceUnit]
    let affected: Set<String>

    func verifiedFiles() throws -> TestingReviewFiles {
        if let failure = source.reviewFailure ?? buildFailure { throw ImpactError(failure) }
        guard let files = source.reviewFiles, source.hasAuditedCallerInputs, source.diagnostics.isEmpty,
              current.diagnostics.isEmpty, graph.diagnostics.isEmpty,
              let artifact = current.buildArtifact, let build = artifact.headOnlyBuildEvidence,
              build.matches(artifact), build.uncertainty == nil,
              files.evidence.headRevision == artifact.revision, files.evidence.baseRevision == baseRevision,
              let head = current.mappings, let base = source.mappings else {
            throw ImpactError("Incomplete build, Git or compiler inventory")
        }
        try head.validate()
        try base.validate()
        let evidence = files.evidence
        let documentation = HeadOnlyRuntimeSourceEvidence.reviewedDocumentation(
            captured: build.documentation, current: head, historical: base,
            owned: Set(current.targets.flatMap(\.sourceFiles)))
        if let failure = evidence.ownershipValidationFailure(ignoringDocumentation: documentation) ??
            build.resourceValidationFailure(for: evidence.changedPaths.subtracting(documentation)) { throw ImpactError(failure) }
        guard changed.count == 1, let unit = changed.first, unit.kind == "function", !affected.isEmpty,
              evidence.changedPaths.subtracting(documentation) == [unit.region.path], !evidence.unverifiedArchiveSources.contains(unit.region.path),
              let blob = evidence.sourceBlobIDs[unit.region.path],
              let file = current.sources[unit.qualifiedSourcePath], file.sourceBlobIDs?.contains(blob) == true,
              let old = source.base[unit.qualifiedSourcePath], old.units.map(\.key) == file.units.map(\.key),
              old.units.filter({ $0.key == unit.key }).count == 1, unit.conditionalBranch == nil,
              zip(old.units, file.units).allSatisfy({ $0.key == unit.key || $0.fingerprint == $1.fingerprint }),
              current.targets.filter({ $0.sourceFiles.contains(unit.region.path) }).map(\.isTest) == [true] else {
            throw ImpactError("Expected a single surviving, unconditionally compiled test-target body across the full Git comparison")
        }
        return files
    }

    func target(_ name: String) throws -> (XcodeTarget, String) {
        let owners = current.targets.filter { $0.name == name && $0.isTest }
        guard owners.count == 1, let owner = owners.first, let module = current.modules[name],
              !current.hasUninspectedSwiftInputs(in: module), current.unresolvedProductRoles?[module] == nil,
              let evidence = source.reviewFiles?.evidence else { throw ImpactError("Missing or ambiguous target inventory for " + name) }
        for path in owner.sourceFiles.sorted() where path.hasSuffix(".swift") {
            guard let blob = evidence.sourceBlobIDs[path], !evidence.unverifiedArchiveSources.contains(path),
                  let file = current.sources[module + ":" + path], file.sourceBlobIDs?.contains(blob) == true,
                  let old = source.base[module + ":" + path], old.diagnostics.isEmpty, file.diagnostics.isEmpty,
                  evidence.changedPaths.contains(path) || old.sourceBlobIDs?.contains(blob) == true else {
                throw ImpactError("Unverified module input " + path)
            }
        }
        return (owner, module)
    }
}
