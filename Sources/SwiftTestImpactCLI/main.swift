// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import CryptoKit
import TestImpact
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

private let usage = """
swift-test-impact — compiler-derived test selection for Swift and Xcode

USAGE
  swift-test-impact ai status [--output FILE]
  swift-test-impact ai prepare --repository PATH --cases FILE [--graph FILE] [--mappings REPO_PATH] --output FILE
  swift-test-impact ai render --dataset FILE [--prompt-template FILE] [--instructions-template FILE] [--output FILE]
  swift-test-impact ai evaluate --dataset FILE [--confidence-threshold 75]
                              [--prompt-template FILE] [--instructions-template FILE] [--output FILE]
  AI prepare/render/evaluate are experiment and prompt-inspection tools.
  Normal Xcode selection: select <Xcode options> --base REV --head REV [--ai | --no-ai]
      [--confidence-threshold 75] [--ai-max-pairs 100]
      [--prompt-template FILE] [--instructions-template FILE]
  AI is off by default. --ai supplements compiler/mapping selection, never removes
  its tests, and retains unresolved predictions. --run executes the combined result.
  swift-test-impact mapping-review --graph FILE [--mappings PROPOSED.json]
                           [--base-graph FILE --changes FILE.json] [--output FILE]
  swift-test-impact mapping-review --graph HEAD.json --mappings PROPOSED.json
                           --repository DIR --base REV [--base-graph FILE] [--selection-scopes FILE]
                           [--before-tiers FILE --after-tiers FILE] [--expectations FILE] [--output FILE]
  swift-test-impact runtime-audit --graph FILE [--output FILE]
  swift-test-impact inline-audit --graph FILE [--output FILE]
  swift-test-impact inline-proposal --source FILE --module MODULE --suite CLASS
                           [--method 'testName()'] --payload FILE.json [--output FILE]
  inline-proposal also accepts --coverage-proposal FILE --target TARGET instead of
  --payload/--method, producing a class insertion with original coverage provenance.
  Emits a JSON insertion proposal; never overwrites the source or removes mappings.
  swift-test-impact graph [--package-path PATH] [--format json|dot] [--output FILE]
  swift-test-impact graph --head-graph FILE [--format json|binary|dot] [--output FILE]
  swift-test-impact select --base REVISION [--head REVISION] [--merge-base]
                           [--package-path PATH] [--format text|json|archive]
                           [--output FILE] [--full-suite] [--run]
  swift-test-impact graph|select --project PATH.xcodeproj | --workspace PATH.xcworkspace
                           --scheme NAME --destination DESTINATION [--test-plan NAME]
                           [--configuration NAME] [--mappings REPOSITORY_RELATIVE_PATH]
                           [--extraction-workers 1...8]
                           [--base REVISION] [--head REVISION] [--merge-base]
                           [--format FORMAT] [--output FILE] [--full-suite] [--run]
                           [-- XCODEBUILD_ARGUMENTS...]

Optional UI mapping authoring (JSON output; no coverage required for selection):
  coverage plan --graph FILE --suite Target/Class --app-target App [--output FILE]
  coverage import --graph FILE --artifact FILE [--mappings FILE] [--output FILE]
  coverage apply --graph FILE --artifact FILE --mappings FILE [--output FILE]
Repeat --suite and --app-target as needed. Plan reuses a coverage-enabled captured
build once per suite. Import only proposes additions; apply explicitly writes them.
See Documentation/UICoverageMappings.md for collection and portable artifact format.

Persistent Xcode analysis:
  select <Xcode options> --base REV --head REV [--merge-base]
         --analysis-cache PATH --cache-context EXTERNAL_INPUT_DIGEST
         [--cache-max-bytes BYTES] [--cached-base-policy require|full-suite]
Cache hits validate settings/toolchain and reuse graphs without build or enumeration.
External input context must cover environment/scripts/local dependencies outside Git.
--cached-base-policy checks the resolved base before the head build, never building
that base. require exits 3 with a JSON error on stderr; full-suite selects all head
tests on a miss. Explicit --full-suite skips baseline lookup with either policy.
The default disk limit is 5 GiB. New revisions rebuild; worktrees are not cached.

Head-only selection without baseline artifacts or a persistent cache:
  select <Xcode options> --base REV --head REV --merge-base --head-only
         --build-time-sil HELPER --retain-build NEW_DIRECTORY
Compares native Git source syntax; unsupported changes broaden explicitly.
  --selection-scopes FILE adds scoped reports from the same captured head graph.

Retain the analyzed head for execution after selection exits:
  select <Xcode options> --base REV --head REV --retain-build NEW_DIRECTORY
        [--build-time-sil /path/to/Scripts/capture-build.py]
  run <Xcode options> --report impact.json --head-graph NEW_DIRECTORY/head-graph.json
  verify-build <Xcode options> --report impact.json --head-graph FILE
Retained directories are caller-owned; remove them explicitly after execution.
verify-build emits the validated xctestrun path for custom runners. Empty selections
must be skipped by those runners. --test-products relocates an intact products tree.
select --head REV --run automatically reuses its head build, then cleans it up.
Put additional Xcode argv tokens after --, for example:
  select <Xcode options> --base REV --head REV -- -skipMacroValidation -jobs 3
All analyzer options must precede --. Repeat --xcodebuild-arg ARG to pass individual
tokens before the delimiter; the trailing tokens append to that ordered list.
Arguments are forwarded to build/settings/discovery/execution and recorded in
capture/cache identity. Supply the identical ordered list to saved selection,
run and verify-build. Actions, capture paths and compiler overrides are reserved.

Existing Xcode builds:
  graph <Xcode options> --derived-data PATH --build-log FILE --build-settings FILE
        --xctestrun FILE --revision REVISION --output head-graph.json
        [--sil-capture SEALED_SESSION] [--format json|binary]
        [--discovery-cache PATH --discovery-context INPUT_DIGEST]
  select <Xcode options> --base REVISION [--head REVISION] [--merge-base]
         --base-graph FILE --head-graph FILE [--run] [--test-products PATH]

Capture requires a clean checkout of the built revision and an unfiltered successful
build-for-testing log. Keep original source/DerivedData paths until capture finishes.
Build-time SIL input must be sealed by Scripts/capture-build.py; incomplete modules
replay explicitly. Discovery reuse requires stable runner initialization inputs.
Cached selection uses Git history and saved graphs only; head defaults to HEAD.
Saved head-only selection accepts --head-only --head REV --head-graph FILE
instead of a new build. --helper-binding-reviews FILE applies a reviewed JSON
array to that exact capture without modifying the graph or rebuilding its head.
--run with cached graphs uses test-without-building and fingerprinted products.
--test-products relocates the intact Build/Products directory for execution.

Normal graph builds targets and emits compiled dependency graphs. Without cached
graphs, select analyzes both revisions; omitting --head includes staged, unstaged
and untracked worktree files.
--merge-base compares against the common ancestor of base and head (or HEAD).
--head builds and executes an isolated export of that exact revision.

Xcode mode selects individual test methods through syntax and SIL dependencies.
UI feature mappings bridge the app/test process boundary; missing mappings and
unresolved dependencies produce explicit conservative fallbacks. The default
mapping file is .swift-test-selection.json at the Git repository root.
--strict-mappings requires every head symbols entry to resolve in this build,
even for empty diffs or --full-suite. Available with Xcode select/run/verify-build.
Failures emit JSON diagnostics on stderr and exit 4 before executing tests.
Base mappings retain conservative handling so a head commit can repair them.

Analysis does not execute test bodies; discovery can execute initialization code.
--run executes the selection. --full-suite includes every discovered enabled test
in the chosen scheme/plan. Omit --run to review the report without executing tests.

Requires Swift 6+ and Git. Xcode mode requires macOS and test enumeration (Xcode 15+).
Compiler/build formats are version-sensitive; validate against full runs before CI use.
"""

private struct Options {
    var command: String
    var packagePath = FileManager.default.currentDirectoryPath
    var format: String
    var output: String?
    var base: String?
    var run = false
    var head: String?
    var mergeBase = false
    var fullSuite = false
    var xcode: XcodeConfiguration?
    var buildInputs: XcodeBuildInputs?
    var baseGraph: String?
    var headGraph: String?
    var helperBindingReviews: String?
    var testProducts: String?
    var retainedBuild: String?
    var reportPath: String?
    var headOnly = false
    var selectionScopes: SelectionScopes?
    var cachedBasePolicy: XcodeCachedBasePolicy = .build
    var cachePath: String?
    var cacheContext: String?
    var cacheMaxBytes: Int64 = 5 * 1_024 * 1_024 * 1_024
    var aiConfiguration: AISelectionConfiguration?

    init(_ arguments: [String]) throws {
        guard let first = arguments.first, ["graph", "select", "run", "verify-build"].contains(first) else {
            throw ImpactError("Expected 'graph', 'select', 'run' or 'verify-build'. Use --help for usage.")
        }
        command = first
        format = first == "graph" ? "json" : "text"
        var index = 1
        var seen = Set<String>()
        var project: String?
        var workspace: String?
        var scheme: String?
        var destination: String?
        var configuration: String?
        var testPlan: String?
        var xcodebuildArguments: [String] = []
        var mappings: String?
        var strictMappings = false
        var extractionWorkers = 1
        var derivedData: String?
        var buildLog: String?
        var buildSettings: String?
        var xctestrun: String?
        var revision: String?
        var discoveryCache: String?
        var discoveryContext: String?
        var silCapture: String?
        var buildTimeSIL: String?
        var aiEnabled = false
        var confidenceThreshold = 75
        var aiMaxPairs = 100
        var promptTemplate: String?
        var instructionsTemplate: String?
        while index < arguments.count {
            let flag = arguments[index]
            index += 1
            if flag == "--" {
                xcodebuildArguments += arguments[index...]
                break
            }
            if flag == "--xcodebuild-arg" {
                guard index < arguments.count else { throw ImpactError("Missing value: --xcodebuild-arg") }
                xcodebuildArguments.append(arguments[index]); index += 1; continue
            }
            if flag.hasPrefix("--xcodebuild-arg=") {
                xcodebuildArguments.append(String(flag.dropFirst("--xcodebuild-arg=".count))); continue
            }
            guard seen.insert(flag).inserted else { throw ImpactError("Repeated option: \(flag)") }
            if flag == "--ai" || flag == "--no-ai" {
                guard !(seen.contains("--ai") && seen.contains("--no-ai")) else { throw ImpactError("Choose --ai or --no-ai, not both") }
                aiEnabled = flag == "--ai"; continue
            }
            if flag == "--run" { run = true; continue }
            if flag == "--merge-base" { mergeBase = true; continue }
            if flag == "--head-only" { headOnly = true; continue }
            if flag == "--full-suite" { fullSuite = true; continue }
            if flag == "--strict-mappings" { strictMappings = true; continue }
            guard ["--package-path", "--format", "--output", "--base", "--project", "--workspace", "--scheme", "--destination", "--configuration", "--test-plan", "--head", "--mappings", "--derived-data", "--build-log", "--build-settings", "--xctestrun", "--revision", "--base-graph", "--head-graph", "--test-products", "--analysis-cache", "--cache-context", "--cache-max-bytes", "--cached-base-policy", "--retain-build", "--report", "--extraction-workers", "--discovery-cache", "--discovery-context", "--sil-capture", "--build-time-sil", "--selection-scopes", "--helper-binding-reviews", "--confidence-threshold", "--ai-max-pairs", "--prompt-template", "--instructions-template"].contains(flag), index < arguments.count else {
                throw ImpactError("Unknown option or missing value: \(flag)")
            }
            let value = arguments[index]
            index += 1
            switch flag {
            case "--confidence-threshold":
                guard let threshold = Int(value) else { throw ImpactError("Confidence threshold must be an integer from 0 through 100") }
                try UIReachabilitySelection.validateThreshold(threshold)
                confidenceThreshold = threshold
            case "--ai-max-pairs":
                guard let limit = Int(value), limit > 0 else { throw ImpactError("--ai-max-pairs must be positive") }
                aiMaxPairs = limit
            case "--prompt-template": promptTemplate = value
            case "--instructions-template": instructionsTemplate = value
            case "--selection-scopes": selectionScopes = try JSONDecoder().decode(SelectionScopes.self, from: Data(contentsOf: URL(fileURLWithPath: value)))
            case "--discovery-cache": discoveryCache = value
            case "--discovery-context": discoveryContext = value
            case "--sil-capture": silCapture = value
            case "--build-time-sil": buildTimeSIL = value
            case "--extraction-workers":
                guard let count = Int(value), (1...8).contains(count) else { throw ImpactError("--extraction-workers must be between 1 and 8.") }
                extractionWorkers = count
            case "--retain-build": retainedBuild = value
            case "--report": reportPath = value
            case "--analysis-cache": cachePath = value
            case "--cache-context": cacheContext = value
            case "--cached-base-policy":
                guard let policy = XcodeCachedBasePolicy(rawValue: value), policy != .build else {
                    throw ImpactError("--cached-base-policy must be require or full-suite.")
                }
                cachedBasePolicy = policy
            case "--cache-max-bytes":
                guard let size = Int64(value), size > 0 else { throw ImpactError("--cache-max-bytes must be positive.") }
                cacheMaxBytes = size
            case "--package-path": packagePath = value
            case "--format": format = value
            case "--output": output = value
            case "--base": base = value
            case "--head": head = value
            case "--mappings": mappings = value
            case "--derived-data": derivedData = value
            case "--build-log": buildLog = value
            case "--build-settings": buildSettings = value
            case "--xctestrun": xctestrun = value
            case "--revision": revision = value
            case "--base-graph": baseGraph = value
            case "--head-graph": headGraph = value
            case "--helper-binding-reviews": helperBindingReviews = value
            case "--test-products": testProducts = value
            case "--project": project = value
            case "--workspace": workspace = value
            case "--scheme": scheme = value
            case "--destination": destination = value
            case "--configuration": configuration = value
            case "--test-plan": testPlan = value
            default: break
            }
        }
        let aiTuning = !seen.isDisjoint(with: ["--confidence-threshold", "--ai-max-pairs", "--prompt-template", "--instructions-template"])
        try XcodebuildArguments.validate(xcodebuildArguments)
        if aiEnabled || seen.contains("--no-ai") || aiTuning {
            guard command == "select" else { throw ImpactError("AI flags apply to normal select; use select --ai [--run]") }
            guard aiEnabled || seen.contains("--no-ai") || !aiTuning else { throw ImpactError("AI tuning options require --ai (or --no-ai to disable them)") }
        }
        if aiEnabled {
            guard head != nil, project != nil || workspace != nil else {
                throw ImpactError("--ai requires Xcode select with --head so model evidence matches the selected revision")
            }
            if let output {
                let destination = URL(fileURLWithPath: output).standardizedFileURL.resolvingSymlinksInPath()
                guard ![promptTemplate, instructionsTemplate].compactMap({ $0 }).contains(where: {
                    URL(fileURLWithPath: $0).standardizedFileURL.resolvingSymlinksInPath() == destination
                }) else { throw ImpactError("Report output must not overwrite prompt templates") }
            }
            let templates = try UIReachabilityPromptTemplates(
                instructionsTemplate: instructionsTemplate.map { try String(contentsOfFile: $0, encoding: .utf8) } ?? UIReachabilityPrompt.instructions,
                promptTemplate: promptTemplate.map { try String(contentsOfFile: $0, encoding: .utf8) } ?? UIReachabilityPromptTemplates.defaultPrompt)
            aiConfiguration = .init(confidenceThreshold: confidenceThreshold, maximumPairs: aiMaxPairs, templates: templates)
            try aiConfiguration?.validate()
        }
        if cachePath != nil || cacheContext != nil || seen.contains("--cache-max-bytes") || seen.contains("--cached-base-policy") {
            guard cachePath != nil, cacheContext?.isEmpty == false, head != nil, command == "select",
                  project != nil || workspace != nil, baseGraph == nil, headGraph == nil else {
                throw ImpactError("Analysis caching requires Xcode select, --head, --analysis-cache and --cache-context; cannot combine with saved graph inputs.")
            }
        }
        if selectionScopes != nil && !headOnly { throw ImpactError("--selection-scopes requires --head-only") }
        try selectionScopes?.validate()
        if headOnly {
            let saved = headGraph != nil && buildTimeSIL == nil && retainedBuild == nil
            let fresh = headGraph == nil && buildTimeSIL != nil && (retainedBuild != nil || run)
            guard command == "select", head != nil, saved || fresh,
                  project != nil || workspace != nil, baseGraph == nil, cachedBasePolicy == .build else {
                throw ImpactError("--head-only requires Xcode select and --head, with either --head-graph or --build-time-sil plus --retain-build/--run; no base graph or cached-base policy.")
            }
        }
        if helperBindingReviews != nil && !(headOnly && headGraph != nil && command == "select") {
            throw ImpactError("--helper-binding-reviews requires saved --head-only selection with --head-graph")
        }
        if headOnly, headGraph != nil, let output {
            let destination = URL(fileURLWithPath: output).standardizedFileURL.resolvingSymlinksInPath()
            guard ![headGraph, helperBindingReviews].compactMap({ $0 }).contains(where: {
                URL(fileURLWithPath: $0).standardizedFileURL.resolvingSymlinksInPath() == destination
            }) else { throw ImpactError("Report output must differ from the captured graph and review policy") }
        }
        let captureCount = [derivedData, buildLog, buildSettings, xctestrun, revision].compactMap { $0 }.count
        if captureCount > 0 {
            guard captureCount == 5, command == "graph", project != nil || workspace != nil else {
                throw ImpactError("Existing-build capture requires Xcode graph mode and all of --derived-data, --build-log, --build-settings, --xctestrun, --revision.")
            }
            buildInputs = XcodeBuildInputs(derivedData: URL(fileURLWithPath: derivedData!), buildLog: URL(fileURLWithPath: buildLog!),
                buildSettings: URL(fileURLWithPath: buildSettings!), xctestrun: URL(fileURLWithPath: xctestrun!), revision: revision!)
        }
        if discoveryCache != nil || discoveryContext != nil {
            guard buildInputs != nil, let discoveryCache, let discoveryContext, !discoveryContext.isEmpty else {
                throw ImpactError("Discovery caching requires existing-build graph inputs, --discovery-cache and --discovery-context (fingerprint runner initialization inputs).")
            }
            buildInputs!.discoveryCache = XcodeAnalysisCache(directory: URL(fileURLWithPath: discoveryCache), context: discoveryContext)
        }
        if buildTimeSIL != nil {
            guard command == "select", head != nil, project != nil || workspace != nil,
                  baseGraph == nil, headGraph == nil, captureCount == 0, silCapture == nil else {
                throw ImpactError("--build-time-sil HELPER requires Xcode select with --head and fresh revision analysis; use --sil-capture for saved build sessions.")
            }
        }
        if let silCapture {
            guard buildInputs != nil else { throw ImpactError("--sil-capture requires existing-build graph inputs.") }
            buildInputs!.silCapture = URL(fileURLWithPath: silCapture)
        }
        let savedExecution = command == "run" || command == "verify-build"
        if seen.contains("--extraction-workers") && (savedExecution || baseGraph != nil || headGraph != nil) {
            throw ImpactError("--extraction-workers requires fresh Xcode graph extraction.")
        }
        if savedExecution {
            guard reportPath != nil, headGraph != nil, project != nil || workspace != nil,
                  baseGraph == nil, base == nil, head == nil, !mergeBase, !fullSuite, !run,
                  retainedBuild == nil, captureCount == 0 else {
                throw ImpactError("run/verify-build require Xcode options, --report and --head-graph; comparison/build options are not accepted.")
            }
        } else if reportPath != nil { throw ImpactError("--report is only valid with run or verify-build.") }
        if retainedBuild != nil {
            guard command == "select", head != nil, project != nil || workspace != nil, headGraph == nil, baseGraph == nil else {
                throw ImpactError("--retain-build requires Xcode select with an explicit --head and no saved graph inputs.")
            }
        }
        if !savedExecution && !headOnly && (baseGraph != nil || headGraph != nil) {
            guard command == "select", baseGraph != nil, headGraph != nil, project != nil || workspace != nil else {
                throw ImpactError("Cached selection requires Xcode select mode and both --base-graph and --head-graph.")
            }
        }
        if testProducts != nil && !savedExecution && (!(baseGraph != nil || headOnly && headGraph != nil) || !run) {
            throw ImpactError("--test-products requires cached selection with --run.")
        }
        if strictMappings && (command == "graph" || project == nil && workspace == nil) {
            throw ImpactError("--strict-mappings requires Xcode select, run, or verify-build.")
        }
        if command == "select" && base == nil { throw ImpactError("select requires --base REVISION.") }
        if command == "graph" && (base != nil || run || head != nil || mergeBase || fullSuite) { throw ImpactError("Comparison, execution, and full-suite options are only valid with select.") }
        let allowed = command == "graph" ? ["json", "dot", "binary"] : ["text", "json", "archive"]
        if !allowed.contains(format) { throw ImpactError("Unsupported format '\(format)' for \(command).") }
        if format == "binary" && (project == nil && workspace == nil || output == nil) { throw ImpactError("Binary graph output requires Xcode mode and --output FILE.") }
        if project != nil && workspace != nil { throw ImpactError("Choose --project or --workspace, not both.") }
        if let container = project ?? workspace {
            guard !seen.contains("--package-path") else { throw ImpactError("--package-path cannot be combined with an Xcode container.") }
            guard let scheme, !scheme.isEmpty, let destination, !destination.isEmpty else {
                throw ImpactError("Xcode mode requires --scheme and --destination.")
            }
            xcode = XcodeConfiguration(container: project != nil ? .project : .workspace,
                                       path: URL(fileURLWithPath: container), scheme: scheme, destination: destination,
                                       configuration: configuration, testPlan: testPlan)
            xcode!.extractionWorkers = extractionWorkers
            xcode!.additionalXcodebuildArguments = xcodebuildArguments
            xcode!.strictMappings = strictMappings
            xcode!.buildTimeSILHelper = buildTimeSIL.map { URL(fileURLWithPath: $0).standardizedFileURL.resolvingSymlinksInPath() }
            if let mappings { xcode!.mappingsPath = mappings }
        } else if scheme != nil || destination != nil || configuration != nil || testPlan != nil || mappings != nil || !xcodebuildArguments.isEmpty || seen.contains("--extraction-workers") {
            throw ImpactError("Xcode options require --project or --workspace.")
        }
    }
}

private func log(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

/// A missing report or policy has no file identifier. Compare its remaining
/// path components using the naming rules of the nearest existing ancestor.
private struct ReviewFileLocation {
    let ancestor: URL
    let attributes: URLResourceValues
    let missingComponents: [String]

    init(_ url: URL) throws {
        // Resolve directory links before interpreting "..", including for new reports.
        var existing = URL(fileURLWithPath: "/", isDirectory: true)
        var remaining = Array(url.pathComponents.reversed())
        var links = 0
        while let component = remaining.popLast() {
            switch component {
            case "/", ".": continue
            case "..": existing.deleteLastPathComponent()
            default:
                let child = existing.appendingPathComponent(component)
                if let target = try? FileManager.default.destinationOfSymbolicLink(atPath: child.path) {
                    links += 1
                    guard links <= 40 else { throw ImpactError("Too many symbolic links in review path: " + url.path) }
                    if target.hasPrefix("/") { existing = URL(fileURLWithPath: "/", isDirectory: true) }
                    remaining.append(contentsOf: target.split(separator: "/").reversed().map(String.init))
                } else { existing = child }
            }
        }
        var missing: [String] = []
        while !FileManager.default.fileExists(atPath: existing.path) {
            missing.append(existing.lastPathComponent)
            existing.deleteLastPathComponent()
        }
        ancestor = existing
        attributes = try ancestor.resourceValues(forKeys: [.fileResourceIdentifierKey, .volumeSupportsCaseSensitiveNamesKey])
        missingComponents = missing.reversed()
    }

    var resolvedPath: String {
        missingComponents.reduce(ancestor) { $0.appendingPathComponent($1) }.path
    }

    /// Also protect children reached through directory aliases and existing hard links.
    func conflictsWithContents(of directory: URL) throws -> Bool {
        let root = try Self(directory)
        if conflicts(with: root) { return true }
        guard root.missingComponents.isEmpty else { return false }
        var parent = ancestor
        while parent.path != "/" {
            if try root.conflicts(with: Self(parent)) { return true }
            parent.deleteLastPathComponent()
        }
        if missingComponents.isEmpty,
           (try FileManager.default.attributesOfItem(atPath: ancestor.path)[.referenceCount] as? NSNumber)?.intValue ?? 0 > 1,
           let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.fileResourceIdentifierKey]) {
            for case let file as URL in files {
                if try conflicts(with: Self(file)) { return true }
            }
        }
        return false
    }

    func conflicts(with other: Self) -> Bool {
        let otherID = other.attributes.fileResourceIdentifier
        guard ancestor == other.ancestor || (otherID != nil && attributes.fileResourceIdentifier?.isEqual(otherID) == true)
        else { return false }
        // A matching prefix would create a directory where a file belongs.
        return zip(missingComponents, other.missingComponents).allSatisfy { left, right in
            left == right || (attributes.volumeSupportsCaseSensitiveNames != true && left.caseInsensitiveCompare(right) == .orderedSame)
        }
    }
}

private func write(_ data: Data, to path: String?, appendNewline: Bool = true) throws {
    if let path {
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        log("Wrote \(url.path)")
    } else {
        FileHandle.standardOutput.write(data)
        if appendNewline { FileHandle.standardOutput.write(Data("\n".utf8)) }
    }
}

private func render(_ report: ImpactReport) -> String {
    var lines = ["Selected \(report.selectedTests.count) of \(report.totalTests) tests", "Base: \(report.baseRevision)"]
    if let mode = report.analysisMode { lines.append("Analysis mode: " + mode) }
    if let head = report.headRevision { lines.append("Head: " + head + " (" + (report.comparisonMode ?? "direct") + ")") }
    if let ai = report.aiSelection {
        lines.append("AI supplement: \(ai.status), threshold \(ai.confidenceThreshold)%, added \(ai.addedTests.count) tests (\(ai.retainedUnknownTests.count) unknown)")
        for note in ai.notes { lines.append("  " + note) }
    }
    for decision in report.uiConditionDecisions ?? [] {
        lines.append("UI condition [\(decision.revision)] \(decision.feature): \(decision.result.status.rawValue)")
        func describe(_ result: UIConditionResult, indent: String) {
            lines.append(indent + result.operation + (result.pattern.map { " " + $0 } ?? "") + ": " + result.status.rawValue)
            if let reason = result.reason { lines.append(indent + "  " + reason) }
            for change in result.changes { lines.append(indent + "  " + change) }
            for child in result.children { describe(child, indent: indent + "  ") }
        }
        describe(decision.result, indent: "  ")
    }
    for diagnostic in report.diagnostics {
        lines.append("Diagnostic [\(diagnostic.code)]: \(diagnostic.message)")
        if let fallback = diagnostic.fallback {
            if !diagnostic.message.contains(fallback.requiredEvidence) { lines.append("  " + fallback.requiredEvidence) }
            lines.append("  Uncertainty-only tests: \(fallback.uncertaintyOnlyTests.count); overlapping positive reasons: \(fallback.overlappingPositiveTests.count)")
            if !fallback.path.isEmpty { lines.append("  Boundary: " + fallback.path.joined(separator: " → ")) }
        }
    }
    for decision in report.helperContractDecisions ?? [] {
        lines.append("Reviewed formatting declaration [\(decision.contractID)]: \(decision.status)")
        for failure in decision.failures { lines.append("  " + failure) }
        for boundary in decision.dischargedBoundaries {
            lines.append("  Discharged formatting only: \(boundary.producerSymbol) → \(boundary.assertionSymbol)<\(boundary.substitutions)>")
        }
    }
    if let preview = report.helperContractPreview {
        lines.append("Contract-dependent selection: \(preview.withoutDeclarations.count) → \(preview.withDeclarations.count); \(preview.removed.count) removed, \(preview.added.count) added. This relies on reviewed declarations, not compiler-proven isolation or observed coverage.")
    }
    for reason in report.fullRunReasons { lines.append("Full-suite fallback: \(reason)") }
    for test in report.selectedTests {
        lines.append("\n\(test)")
        for explanation in report.explanations where explanation.test == test {
            lines.append("  [\(explanation.kind), \(explanation.revision)] \(explanation.reason)")
            if !explanation.path.isEmpty { lines.append("    " + explanation.path.joined(separator: " → ")) }
        }
    }
    if report.selectedTests.isEmpty { lines.append("No tests selected; no execution is needed by this analysis.") }
    if !report.unreferencedChanges.isEmpty {
        lines.append("\nChanged functions with no statically identified test path:")
        lines += report.unreferencedChanges.map { "  " + $0 }
    }
    lines.append("\nExperimental static analysis; inspect fallbacks and validate against full-suite runs before relying on it in CI.")
    return lines.joined(separator: "\n") + "\n"
}

let arguments = Array(CommandLine.arguments.dropFirst())
let analyzerArguments = arguments.prefix { $0 != "--" }
if arguments.isEmpty || analyzerArguments.contains("--help") || analyzerArguments.contains("-h") {
    print(usage)
} else if arguments.first == "ai" {
    do { exit(try await AICommand.run(Array(arguments.dropFirst()))) }
    catch {
        FileHandle.standardError.write(Data("error: \(error)\n".utf8)); exit(1)
    }
} else if arguments.first == "coverage" {
    do { try CoverageCommand.run(Array(arguments.dropFirst())) }
    catch {
        let data = try! JSONSerialization.data(withJSONObject: ["code": "coverage_command_failed", "message": String(describing: error)], options: [.sortedKeys])
        FileHandle.standardError.write(data + Data("\n".utf8)); exit(1)
    }
} else {
    do {
        // Export saved graphs without invoking Xcode or changing the retained
        // bundle. Its completion seal is checked before decoding either format.
        if arguments.first == "graph", arguments.contains("--head-graph") {
            var values: [String: String] = [:]
            var cursor = 1
            while cursor < arguments.count {
                let key = arguments[cursor]
                guard ["--head-graph", "--format", "--output"].contains(key),
                      values[key] == nil, cursor + 1 < arguments.count else { throw ImpactError("Invalid saved graph export option: " + key) }
                values[key] = arguments[cursor + 1]; cursor += 2
            }
            guard let path = values["--head-graph"] else { throw ImpactError("Saved graph export requires --head-graph") }
            let format = values["--format"] ?? "json"
            guard ["json", "binary", "dot"].contains(format) else { throw ImpactError("Unsupported saved graph format: " + format) }
            if let output = values["--output"] {
                let destination = try ReviewFileLocation(URL(fileURLWithPath: output))
                let input = URL(fileURLWithPath: path)
                for protected in [input, input.deletingLastPathComponent().appendingPathComponent("complete.json"),
                                  input.deletingLastPathComponent().appendingPathComponent("state")] {
                    guard try !destination.conflicts(with: ReviewFileLocation(protected)) else {
                        throw ImpactError("Graph export must not overwrite its input or completion markers")
                    }
                }
                values["--output"] = destination.resolvedPath
            }
            let graph = try XcodeAnalysis.executionGraph(at: URL(fileURLWithPath: path))
            if let output = values["--output"], let workspace = graph.buildArtifact?.retainedWorkspace,
               ["complete.json", "state"].contains(where: { FileManager.default.fileExists(atPath: workspace.appendingPathComponent($0).path) }),
               try ReviewFileLocation(URL(fileURLWithPath: output)).conflictsWithContents(of: workspace) {
                throw ImpactError("Graph export must not overwrite retained build inputs")
            }
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            let data = format == "binary" ? try GraphArchive.encode(graph) : format == "dot" ? Data(graph.dot().utf8) : try encoder.encode(graph)
            try write(data, to: values["--output"], appendNewline: format != "binary")
            exit(0)
        }
        if arguments.first == "mapping-review" {
            var values: [String: String] = [:]
            var cursor = 1
            while cursor < arguments.count {
                let key = arguments[cursor]
                guard ["--graph", "--mappings", "--base-graph", "--changes", "--repository", "--base", "--selection-scopes", "--before-tiers", "--after-tiers", "--expectations", "--output"].contains(key),
                      values[key] == nil, cursor + 1 < arguments.count else { throw ImpactError("Invalid mapping-review option: " + key) }
                values[key] = arguments[cursor + 1]; cursor += 2
            }
            guard let path = values["--graph"] else { throw ImpactError("mapping-review requires --graph") }
            if values["--expectations"] != nil, values["--repository"] == nil {
                throw ImpactError("Selection expectations require repository-backed mapping review with resolved revisions")
            }
            if values["--repository"] == nil, (values["--base-graph"] == nil) != (values["--changes"] == nil) {
                throw ImpactError("mapping-review requires --graph and both --base-graph/--changes for a comparison")
            }
            if values["--repository"] != nil, values["--changes"] != nil {
                throw ImpactError("Repository-backed mapping review reads changes from Git. Omit --changes.")
            }
            func data(_ path: String) throws -> Data { try Data(contentsOf: URL(fileURLWithPath: path)) }
            let graphData = try data(path)
            let graph = try GraphArchive.decode(graphData)
            let base = try values["--base-graph"].map { try GraphArchive.decode(data($0)) }
            if let output = values["--output"] {
                let fileOptions = ["--graph", "--mappings", "--base-graph", "--changes", "--selection-scopes", "--before-tiers", "--after-tiers", "--expectations"]
                var inputs = fileOptions.compactMap { values[$0] }.map { URL(fileURLWithPath: $0) }
                if let repository = values["--repository"], let mappings = graph.buildArtifact?.context["mappings"] {
                    let root = try GitChanges.repositoryRoot(at: URL(fileURLWithPath: repository))
                    inputs.append(root.appendingPathComponent(mappings))
                }
                let destination = try ReviewFileLocation(URL(fileURLWithPath: output))
                values["--output"] = destination.resolvedPath
                for artifact in [graph.buildArtifact, base?.buildArtifact].compactMap({ $0 }) {
                    guard let workspace = artifact.retainedWorkspace else { continue }
                    // Manual captures can use <checkout>/DerivedData too. Only an
                    // owned bundle reserves the whole parent directory for capture.
                    let bundle = artifact.headOnlyBuildEvidence != nil || ["complete.json", "head-graph.json"].allSatisfy {
                        FileManager.default.fileExists(atPath: workspace.appendingPathComponent($0).path)
                    }
                    let directories = bundle ? [workspace] : ["source", "DerivedData", "SILCapture"].map { workspace.appendingPathComponent($0) }
                    for directory in directories where try destination.conflictsWithContents(of: directory) {
                        throw ImpactError("Review output must differ from retained build inputs: " + directory.path)
                    }
                    if !bundle {
                        inputs += ["build.log", "build-settings.json", "source-export.json"].map { workspace.appendingPathComponent($0) }
                    }
                }
                for input in inputs {
                    if try destination.conflicts(with: ReviewFileLocation(input)) {
                        throw ImpactError("Review output must differ from every input: " + input.path)
                    }
                }
            }
            let proposedData = try values["--mappings"].map(data)
            let proposed = try proposedData.map { try JSONDecoder().decode(UIFeatureMappings.self, from: $0) }
            let changes = try values["--changes"].map { try JSONDecoder().decode([FileChange].self, from: data($0)) }
            var review: MappingMaintenance
            if let repository = values["--repository"] {
                guard let revision = values["--base"], let proposed,
                      (values["--before-tiers"] == nil) == (values["--after-tiers"] == nil) else {
                    throw ImpactError("Repository-backed mapping review requires --base and --mappings. Supply execution tiers in pairs.")
                }
                let scopes = try values["--selection-scopes"].map { try JSONDecoder().decode(SelectionScopes.self, from: data($0)) }
                func tiers(_ flag: String) throws -> [String: [String]]? {
                    try values[flag].map { try JSONDecoder().decode([String: [String]].self, from: data($0)) }
                }
                review = try MappingMaintenance.reviewHeadOnly(graph: graph, proposed: proposed, repository: URL(fileURLWithPath: repository),
                    base: revision, scopes: scopes, tiersBefore: tiers("--before-tiers"), tiersAfter: tiers("--after-tiers"), baseGraph: base)
            } else {
                guard ["--base", "--selection-scopes", "--before-tiers", "--after-tiers"].allSatisfy({ values[$0] == nil }) else {
                    throw ImpactError("Head-only mapping review options require --repository")
                }
                review = MappingMaintenance.review(current: graph, proposed: proposed, previous: base, changes: changes)
            }
            if let path = values["--expectations"], let proposedData {
                let expected = try JSONDecoder().decode(MappingSelectionExpectations.self, from: data(path))
                func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
                try review.checkSelection(expected, graphDigest: digest(graphData), mappingsDigest: digest(proposedData), inventory: graph.tests)
            }
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try write(encoder.encode(review), to: values["--output"])
            exit(review.selectionAccuracy?.passed == false ? 2 : 0)
        }
        if arguments.first == "inline-audit" || arguments.first == "runtime-audit" {
            let command = arguments[0]
            var values: [String: String] = [:]
            var cursor = 1
            while cursor < arguments.count {
                let key = arguments[cursor]
                guard ["--graph", "--output"].contains(key), values[key] == nil, cursor + 1 < arguments.count else {
                    throw ImpactError("\(command) requires --graph FILE and optional --output FILE")
                }
                values[key] = arguments[cursor + 1]; cursor += 2
            }
            guard let path = values["--graph"] else { throw ImpactError("\(command) requires --graph FILE") }
            if let output = values["--output"], URL(fileURLWithPath: output).standardizedFileURL.resolvingSymlinksInPath() == URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath() {
                throw ImpactError("Audit output must differ from its input graph")
            }
            let graph = try command == "runtime-audit"
                ? XcodeAnalysis.executionGraph(at: URL(fileURLWithPath: path))
                : GraphArchive.decode(Data(contentsOf: URL(fileURLWithPath: path)))
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            if command == "runtime-audit" {
                try write(encoder.encode(SwiftTestingRuntimeAudit.inspect(graph)), to: values["--output"])
            } else {
                try write(encoder.encode(InlineMappingAudit.inspect(graph)), to: values["--output"])
            }
            exit(0)
        }
        if arguments.first == "inline-proposal" {
            var values: [String: String] = [:]
            var cursor = 1
            let allowed: Set<String> = ["--source", "--module", "--suite", "--method", "--payload", "--output", "--coverage-proposal", "--target"]
            while cursor < arguments.count {
                let key = arguments[cursor]
                guard allowed.contains(key), values[key] == nil, cursor + 1 < arguments.count else {
                    throw ImpactError("inline-proposal expects unique --source, --module, --suite, --payload and optional --method/--output values")
                }
                values[key] = arguments[cursor + 1]; cursor += 2
            }
            guard let path = values["--source"], let module = values["--module"], let suite = values["--suite"] else {
                throw ImpactError("inline-proposal requires --source, --module and --suite")
            }
            if let output = values["--output"], [path, values["--payload"], values["--coverage-proposal"]].compactMap({ $0 }).contains(where: { URL(fileURLWithPath: output).standardizedFileURL.resolvingSymlinksInPath() == URL(fileURLWithPath: $0).standardizedFileURL.resolvingSymlinksInPath() }) {
                throw ImpactError("Proposal output must differ from source and evidence inputs; review and apply proposedSource separately")
            }
            let source = try String(contentsOfFile: path, encoding: .utf8)
            let proposal: InlineMappingAuthoring.Proposal
            if let coverage = values["--coverage-proposal"], let target = values["--target"], values["--payload"] == nil, values["--method"] == nil {
                proposal = try InlineMappingAuthoring.proposeCoverage(source: source, path: path, module: module, target: target, suite: suite,
                    proposalData: Data(contentsOf: URL(fileURLWithPath: coverage)))
            } else if let payload = values["--payload"], values["--coverage-proposal"] == nil, values["--target"] == nil {
                proposal = try InlineMappingAuthoring.propose(source: source, path: path, module: module, suite: suite, method: values["--method"],
                    payload: String(contentsOfFile: payload, encoding: .utf8))
            } else { throw ImpactError("Provide --payload, or --coverage-proposal with --target and no --method") }
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try write(encoder.encode(proposal), to: values["--output"])
            exit(0)
        }
        let options = try Options(arguments)
        let package = URL(fileURLWithPath: options.packagePath)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if let xcode = options.xcode {
            let analysis = XcodeAnalysis(options: xcode, progress: log)
            if options.command == "run" || options.command == "verify-build" {
                let report = try ImpactReportArchive.decode(Data(contentsOf: URL(fileURLWithPath: options.reportPath!)))
                let path = URL(fileURLWithPath: options.headGraph!)
                let products = options.testProducts.map { URL(fileURLWithPath: $0) }
                if options.command == "run" {
                    let graph = try XcodeAnalysis.executionGraph(at: path)
                    exit(try analysis.run(report, using: graph, productsDirectory: products))
                }
                let testRun = try analysis.verifyBuild(report, graphAt: path, productsDirectory: products)
                try write(try JSONSerialization.data(withJSONObject: ["xctestrun": testRun.path,
                    "headRevision": report.headRevision!, "buildArtifactID": report.buildArtifactID!,
                    "shouldRun": !report.selectedTests.isEmpty, "selectedTests": report.selectedTests,
                    "onlyTestingArguments": report.selectedTests.map { "-only-testing:" + $0 }], options: [.prettyPrinted, .sortedKeys]), to: options.output)
            } else if options.command == "graph" {
                let graph = try options.buildInputs.map { try analysis.graph(from: $0) } ?? analysis.graph()
                let data = options.format == "binary" ? try GraphArchive.encode(graph) : options.format == "dot" ? Data(graph.dot().utf8) : try encoder.encode(graph)
                try write(data, to: options.output, appendNewline: options.format != "binary")
            } else {
                let graphReadStart = Date()
                let headGraph = try options.headGraph.map { try XcodeAnalysis.executionGraph(at: URL(fileURLWithPath: $0)) }
                let graphReadSeconds = Date().timeIntervalSince(graphReadStart)
                let temporaryRetention = options.run && options.head != nil && headGraph == nil && options.retainedBuild == nil
                    ? FileManager.default.temporaryDirectory.appendingPathComponent("swift-impact-execution-" + UUID().uuidString) : nil
                defer { if let temporaryRetention { try? FileManager.default.removeItem(at: temporaryRetention) } }
                let retained = options.retainedBuild.map { URL(fileURLWithPath: $0) } ?? temporaryRetention
                let computeBaseline: (XcodeAnalysis) throws -> ImpactReport = { selectionAnalysis in
                    if let headGraph, options.headOnly {
                        let reviews = try options.helperBindingReviews.map {
                            try JSONDecoder().decode([HelperBindingContract].self, from: Data(contentsOf: URL(fileURLWithPath: $0)))
                        }
                        return try selectionAnalysis.selectHeadOnly(base: options.base!, head: options.head!, mergeBase: options.mergeBase,
                            fullSuite: options.fullSuite, headGraph: headGraph, bindingReviews: reviews,
                            selectionScopes: options.selectionScopes, retainedGraphPath: options.headGraph)
                    } else if let headGraph, let basePath = options.baseGraph {
                        let baseGraph = try XcodeAnalysis.executionGraph(at: URL(fileURLWithPath: basePath))
                        return try selectionAnalysis.select(base: options.base!, head: options.head, mergeBase: options.mergeBase,
                            fullSuite: options.fullSuite, baseGraph: baseGraph, headGraph: headGraph)
                    } else {
                        return try selectionAnalysis.select(base: options.base!, head: options.head, mergeBase: options.mergeBase, fullSuite: options.fullSuite,
                            cache: options.cachePath.map { XcodeAnalysisCache(directory: URL(fileURLWithPath: $0), context: options.cacheContext!, maximumBytes: options.cacheMaxBytes) }, retainingBuildAt: retained, cachedBasePolicy: options.cachedBasePolicy, headOnly: options.headOnly, selectionScopes: options.selectionScopes)
                    }
                }
                var report: ImpactReport
                if let ai = options.aiConfiguration {
                    report = try await analysis.selectWithAI(configuration: ai, baseline: computeBaseline)
                } else {
                    report = try computeBaseline(analysis)
                }
                if let headGraph {
                    report.analysisEvents = (report.analysisEvents ?? []) + [.init(phase: "savedGraphLoad", revision: headGraph.buildArtifact?.revision ?? "head",
                        seconds: graphReadSeconds, detail: "Read, decode and validate retained graph archive")]
                }
                let data = options.format == "archive" ? try ImpactReportArchive.encode(report)
                    : options.format == "json" ? try encoder.encode(report) : Data(render(report).utf8)
                try write(data, to: options.output, appendNewline: options.format != "archive")
                if options.run {
                    if let headGraph {
                        exit(try analysis.run(report, using: headGraph, productsDirectory: options.testProducts.map { URL(fileURLWithPath: $0) }))
                    }
                    let status = try analysis.run(report)
                    // exit() does not execute Swift defers. Release only the
                    // automatically owned bundle before terminating the CLI.
                    if let temporaryRetention { try FileManager.default.removeItem(at: temporaryRetention) }
                    exit(status)
                }
            }
        } else if options.command == "graph" {
            let root = (try? GitChanges.repositoryRoot(at: package)) ?? package
            let graph = try PackageAnalyzer(packagePath: package, sourceRoot: root, progress: log).analyze()
            let data = options.format == "dot" ? Data(graph.dot().utf8) : try encoder.encode(graph)
            try write(data, to: options.output)
        } else {
            let analysis = ImpactAnalysis(packagePath: package, progress: log)
            let report = try analysis.select(base: options.base!, head: options.head, mergeBase: options.mergeBase, fullSuite: options.fullSuite)
            let data = options.format == "archive" ? try ImpactReportArchive.encode(report)
                : options.format == "json" ? try encoder.encode(report) : Data(render(report).utf8)
            try write(data, to: options.output, appendNewline: options.format != "archive")
            if options.run { exit(try analysis.run(report)) }
        }
    } catch let validation as MappingValidationError {
        if let data = try? JSONEncoder().encode(validation) {
            FileHandle.standardError.write(data + Data("\n".utf8))
        }
        exit(4)
    } catch let miss as XcodeCachedBaseUnavailable {
        if let data = try? JSONEncoder().encode(miss) {
            FileHandle.standardError.write(data + Data("\n".utf8))
        }
        exit(3)
    } catch {
        log("error: \(error)")
        exit(1)
    }
}
