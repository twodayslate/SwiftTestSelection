// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import Testing
@testable import TestImpact

func diagnosticJSON(_ report: ImpactReport) throws -> Data {
    let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
    return try encoder.encode(report.diagnostics)
}

private struct SourceRepository {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("base-syntax-" + UUID().uuidString)
    init() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        _ = try git(["init", "-q"])
        _ = try git(["config", "user.email", "tests@example.invalid"])
        _ = try git(["config", "user.name", "Tests"])
    }
    func git(_ args: [String]) throws -> String {
        try CommandRunner.run("git", args, at: root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func write(_ path: String, _ text: String) throws {
        try Data(text.utf8).write(to: root.appendingPathComponent(path))
    }
    func commit(message: String = "fixture") throws -> String {
        _ = try git(["add", "."]); _ = try git(["commit", "-qm", message])
        return try git(["rev-parse", "HEAD"])
    }
}

@Test func ownershipChecksExportedBuildInputsAndResetDirectories() throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    for directory in ["Ignored/More", "IgnoredSlash/More", "Included"] {
        try FileManager.default.createDirectory(at: repo.root.appendingPathComponent(directory), withIntermediateDirectories: true)
        try repo.write(directory + "/Reset.swift", "func reset() {}")
    }
    try repo.write(".gitattributes", "Ignored export-ignore\nIgnoredSlash/ export-ignore\n*.xcconfig export-subst\nApp.swift export-subst\n")
    let config = "Target Inputs.xcconfig"
    try repo.write(config, "EXCLUDED_SOURCE_FILE_NAMES = $Format:%H$.swift")
    try repo.write("App.swift", "let identifier = \"$Format:%H$\"")
    try repo.write("Plain.xcconfig", "SWIFT_VERSION = 6")
    try repo.write("Subject.xcconfig", "INPUT = $Format:%s$")
    try repo.write("BaseOnly.swift", "// $Format:%s$\n")
    try repo.write(".git/info/attributes", "BaseOnly.swift export-subst\nwindows.bat text eol=crlf\n")
    try repo.write("windows.bat", "@echo off\r\n")
    let base = try repo.commit()
    try repo.write("BaseOnly.swift", "// plain\n")
    try repo.write("Added.swift", "struct Added {}")
    let head = try repo.commit(message: "$Format:%s$")
    // The working checkout is irrelevant to both pinned exports.
    try repo.write(".gitattributes", "")
    let cache = try XcodeBaseSourceCache(root: repo.root, base: base)
    let headExport = repo.root.appendingPathComponent("head-export")
    try GitChanges.export(base: head, from: repo.root, into: headExport)
    let receipt = try CapturedGitExport.capture(root: repo.root, revision: head, baseRevision: base, source: headExport)
    #expect(Set(receipt.revisionDependent ?? []) == [config, "App.swift", "Subject.xcconfig"])
    #expect(Set(receipt.modified) == [config, "App.swift", "windows.bat"])
    let evidence = try cache.ownershipEvidence(headRevision: head, capturedExport: receipt)
    #expect(evidence.unverifiedArchiveSources == ["App.swift", "BaseOnly.swift", "Ignored/More/Reset.swift", "IgnoredSlash/More/Reset.swift"])
    #expect(evidence.archiveBuildInputs == ["BaseOnly.swift", config, "App.swift", "Subject.xcconfig"])
    #expect(evidence.ownershipValidationFailure(ignoringDocumentation: [], allowingAdditions: ["Added.swift"])?.contains("App.swift") == true)
    let export = repo.root.appendingPathComponent("export")
    try GitChanges.export(base: base, from: repo.root, into: export)
    let archive = try cache.exportedInputs()
    for path in ["Ignored/More/Reset.swift", "IgnoredSlash/More/Reset.swift", "Included/Reset.swift"] {
        #expect(archive.verifies(path) == FileManager.default.fileExists(atPath: export.appendingPathComponent(path).path))
    }
    let settings = try String(contentsOf: export.appendingPathComponent(config), encoding: .utf8)
    #expect(settings.contains(base))
    try repo.write(".git/info/attributes", "* -export-subst\nIgnored -export-ignore\nIgnoredSlash/ -export-ignore\n")
    let other = try XcodeBaseSourceCache(root: repo.root, base: base)
    let replay = try other.ownershipEvidence(headRevision: head, capturedExport: receipt)
    #expect(replay.archiveBuildInputs?.contains("BaseOnly.swift") == true)
    #expect(replay.archiveBuildInputs?.contains("windows.bat") == false)
    var legacy = receipt
    legacy.comparison = nil
    #expect(try other.ownershipEvidence(headRevision: head, capturedExport: legacy).archiveFailure != nil)
    #expect(replay.archiveBuildInputs?.contains(config) == true)
    #expect(replay.archiveBuildInputs?.contains("Subject.xcconfig") == true)
    #expect(replay.unverifiedArchiveSources.contains("Ignored/More/Reset.swift"))
    #expect(try other.ownershipEvidence(headRevision: head, capturedExport: nil).archiveFailure != nil)
    let failed = CapturedGitExport.unavailable(baseRevision: base)
    #expect(try other.ownershipEvidence(headRevision: head, capturedExport: failed).archiveFailure != nil)
    let differentBase = try XcodeBaseSourceCache(root: repo.root, base: head)
    #expect(try differentBase.ownershipEvidence(headRevision: head, capturedExport: receipt).archiveFailure != nil)
    try repo.write(".git/info/attributes", "windows.bat filter=unset\nPlain.xcconfig filter=Asset.Local\nAdded.swift filter=cleanOnly\nIncluded/Reset.swift filter=processOnly\n")
    _ = try repo.git(["config", "filter.unset.smudge", "cat"])
    _ = try repo.git(["config", "filter.cleanOnly.clean", "cat"])
    _ = try repo.git(["config", "filter.processOnly.process", "example"])
    let filtered = try XcodeBaseSourceCache(root: repo.root, base: head)
    let drivers = try filtered.exportedInputs()
    #expect(drivers.revisionDependent.contains("windows.bat"))
    #expect(drivers.revisionDependent.contains("Included/Reset.swift"))
    #expect(!drivers.transformed.contains("Plain.xcconfig"))
    #expect(!drivers.transformed.contains("Added.swift"))
    _ = try repo.git(["config", "filter.Asset.Local.smudge", "cat"])
    _ = try repo.git(["config", "--add", "filter.Asset.Local.smudge", ""])
    let disabled = try XcodeBaseSourceCache(root: repo.root, base: head)
    #expect(try !disabled.exportedInputs().transformed.contains("Plain.xcconfig"))
    _ = try repo.git(["config", "filter.Asset.Local.required", "true"])
    let composed = "Caf\u{00e9}", decomposed = "Cafe\u{0301}"
    try repo.write(".git/info/attributes", "Plain.xcconfig filter=Asset.Local\nAdded.swift filter=" + composed + "\nwindows.bat filter=" + decomposed + "\n")
    // Set the raw subsection spelling directly because some Git clients normalize argv.
    let configFile = repo.root.appendingPathComponent(".git/config")
    var contents = try Data(contentsOf: configFile)
    contents.append(Data(("\n[filter \"" + decomposed + "\"]\n  smudge = cat\n").utf8))
    try contents.write(to: configFile)
    let required = try XcodeBaseSourceCache(root: repo.root, base: head)
    let configured = try required.exportedInputs()
    #expect(configured.revisionDependent.contains("Plain.xcconfig"))
    #expect(configured.revisionDependent.contains("windows.bat"))
    #expect(!configured.transformed.contains("Added.swift"))
}

@Test func archiveEvidencePreservesGitPathBytes() throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    _ = try repo.git(["config", "core.precomposeunicode", "false"])
    let setting = "Caf\u{00e9}.xcconfig", source = "Re\u{0301}sume.swift", converted = "literal [*]\nCaf\u{00e9}.bat"
    try repo.write(".gitattributes", "*.xcconfig export-subst\n*.swift ident\n*.bat text eol=crlf\n")
    try repo.write(setting, "#include? \"$Format:%s$.xcconfig\"\n")
    try repo.write(source, "// $Id$\n")
    try repo.write(converted, "@echo off\n")
    let base = try repo.commit(message: "Historical")
    try repo.write("extra", "head")
    let head = try repo.commit(message: "$Format:%s$")

    let exported = repo.root.appendingPathComponent("export")
    try GitChanges.export(base: head, from: repo.root, into: exported)
    // A macOS checkout can apply either argument precomposition setting to this same tree.
    for precompose in ["true", "false"] {
        _ = try repo.git(["config", "core.precomposeunicode", precompose])
        let cache = try XcodeBaseSourceCache(root: repo.root, base: base)
        #expect(try cache.content(path: source) == Data("// $Id$\n".utf8))
        let receipt = try CapturedGitExport.capture(root: repo.root, revision: head, baseRevision: base, source: exported)
        #expect(receipt.comparison?.buildInputs == [setting])
        #expect(receipt.comparison?.unverifiedSources == [source])
        // A pre-fix capture could have called these same inputs unchanged.
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(receipt)) as? [String: Any])
        var pair = try #require(json["comparison"] as? [String: Any])
        for version: Int? in [nil, 2, CapturedGitExport.Comparison.currentVersion + 1] {
            pair["version"] = version
            pair["buildInputs"] = []
            json["comparison"] = pair
            let legacy = try JSONDecoder().decode(CapturedGitExport.self, from: JSONSerialization.data(withJSONObject: json))
            let replay = try cache.ownershipEvidence(headRevision: head, capturedExport: legacy)
            #expect(replay.archiveFailure != nil && replay.archiveBuildInputs == nil)
        }
    }
}

@Test func archiveAuthenticatesEachRevisionsSourceBytes() throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    try repo.write("Unchanged.swift", "// Café\n")
    try repo.write("Edited.swift", "// original\n")
    try repo.write("Converted.swift", "// Café\n")
    try repo.write("BaseOnly.swift", "// Café\n")
    try repo.write("Input.xcconfig", "VALUE = ¥Format:%s¥\n")
    let base = try repo.commit(message: "historical")
    try repo.write("Edited.swift", "// edited\n")
    try repo.write("BaseOnly.swift", "// plain ASCII\n")
    let head = try repo.commit(message: "¥Format:%s¥")
    try repo.write(".git/info/attributes", """
        Unchanged.swift working-tree-encoding=UTF-8
        Edited.swift working-tree-encoding=US-ASCII
        Converted.swift working-tree-encoding=ISO-8859-1
        BaseOnly.swift working-tree-encoding=ISO-8859-1
        Input.xcconfig working-tree-encoding=ISO646-CN export-subst
        """)
    let export = repo.root.appendingPathComponent("export")
    try GitChanges.export(base: head, from: repo.root, into: export)
    let receipt = try CapturedGitExport.capture(root: repo.root, revision: head, baseRevision: base, source: export)
    #expect(receipt.comparison?.version == CapturedGitExport.Comparison.currentVersion)
    #expect(receipt.comparison?.unverifiedSources == ["BaseOnly.swift", "Converted.swift"])
    #expect(receipt.comparison?.buildInputs == ["BaseOnly.swift", "Input.xcconfig"])
}

@Test func onlyCompleteGitMarkersAffectArchiveEvidence() throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    let contents = [
        "Prefix.xcconfig": "// A dollar $ before the prefix doesn't close it: $Format:\n",
        "Multiline.xcconfig": "$Format:first\n%H$",
        "Binary.xcconfig": "\0$Format:%H\0$",
        "Empty.xcconfig": "$Format:$",
        "Encoded.xcconfig": "// $Format:%H日",
        "Prefix.swift": "// $Identity\n// $Id:\n// $",
        "Foreign.swift": "// $Id: other system 123 $",
        "Later.swift": "// $Identifier followed by $Id$",
        "Expanded.swift": "// $Id: original $",
    ]
    for (path, text) in contents { try repo.write(path, text) }
    // Stage raw blobs before enabling conversions. ISO-2022-JP introduces a dollar
    // when switching character sets, which closes the historical format marker.
    _ = try repo.git(["add", "."])
    try repo.write(".gitattributes", "Encoded.xcconfig working-tree-encoding=ISO-2022-JP\n")
    _ = try repo.git(["add", ".gitattributes"])
    _ = try repo.git(["commit", "-qm", "encoded"])
    let base = try repo.git(["rev-parse", "HEAD"])
    _ = try repo.git(["rm", ".gitattributes"])
    _ = try repo.git(["commit", "-qm", "raw"])
    let head = try repo.git(["rev-parse", "HEAD"])
    try repo.write(".git/info/attributes", "*.xcconfig export-subst\n*.swift ident\n")
    let output = repo.root.appendingPathComponent("archive")
    try GitChanges.export(base: head, from: repo.root, into: output)
    let changed = Set(try contents.filter { path, text in
        try Data(contentsOf: output.appendingPathComponent(path)) != Data(text.utf8)
    }.keys)
    #expect(changed == ["Multiline.xcconfig", "Binary.xcconfig", "Empty.xcconfig", "Later.swift", "Expanded.swift"])
    let evidence = try XcodeBaseSourceCache(root: repo.root, base: head).exportedInputs()
    #expect(evidence.transformed == changed)
    #expect(evidence.revisionDependent == changed.filter { $0.hasSuffix(".xcconfig") })
    let historical = repo.root.appendingPathComponent("base-export")
    try GitChanges.export(base: base, from: repo.root, into: historical)
    let encoded = try Data(contentsOf: historical.appendingPathComponent("Encoded.xcconfig"))
    #expect(encoded.range(of: Data(base.utf8)) != nil)
    let receipt = try CapturedGitExport.capture(root: repo.root, revision: head, baseRevision: base, source: output)
    #expect(receipt.comparison?.buildInputs?.contains("Encoded.xcconfig") == true)
}

@Test func filterDriverNamesRemainDistinctFromGitAttributeStates() throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    let directory = repo.root.appendingPathComponent("Inputs")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    for name in ["A", "B", "C", "D", "E", "F", "G"] { try repo.write("Inputs/" + name, name) }
    let baseRules = "A -filter\nB filter=unset\nC filter\nD filter=set\nE !filter\nF filter=unspecified\n"
    try repo.write("Inputs/.gitattributes", baseRules)
    let base = try repo.commit()
    try repo.write("Inputs/.gitattributes", "A filter=unset\nB -filter\nC filter=set\nD filter\n")
    let head = try repo.commit()
    try repo.write("Inputs/.gitattributes", "* -filter\n")
    _ = try repo.git(["add", "Inputs/.gitattributes"])
    try repo.write("Inputs/.gitattributes", "* filter=unset\n")
    // The original checkout's local override participates at both revisions.
    try repo.write(".git/info/attributes", "Inputs/E filter=unspecified\n")
    for name in ["unset", "set", "unspecified"] { _ = try repo.git(["config", "filter." + name + ".smudge", "cat"]) }
    try repo.write("extra-attributes", "Inputs/G filter=unset\n")
    _ = try repo.git(["config", "core.attributesFile", "extra-attributes"])
    let index = try repo.git(["write-tree"])
    try repo.write(".git/hooks/post-index-change", "#!/bin/sh\ntouch index-hook-ran\n")
    try FileManager.default.setAttributes([.posixPermissions: 0o755],
        ofItemAtPath: repo.root.appendingPathComponent(".git/hooks/post-index-change").path)
    _ = try repo.git(["config", "core.hooksPath", ".git/hooks"])
    let prior = try XcodeBaseSourceCache(root: repo.root, base: base).exportedInputs()
    let current = try XcodeBaseSourceCache(root: repo.root, base: head).exportedInputs()
    #expect(prior.revisionDependent == ["Inputs/B", "Inputs/D", "Inputs/E", "Inputs/F", "Inputs/G"])
    #expect(current.revisionDependent == ["Inputs/A", "Inputs/C", "Inputs/E", "Inputs/G"])
    #expect(!FileManager.default.fileExists(atPath: repo.root.appendingPathComponent("index-hook-ran").path))
    #expect(try repo.git(["write-tree"]) == index)
}

@Test func literalSetDoesNotEnableArchiveAttributes() throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    for directory in ["Kept", "Hidden"] {
        try FileManager.default.createDirectory(at: repo.root.appendingPathComponent(directory), withIntermediateDirectories: true)
        try repo.write(directory + "/Reset.swift", "// $Id$\n")
    }
    try repo.write(".gitattributes", "Kept/ export-ignore=set\nHidden/ export-ignore\n*.swift ident=set\nSettings.xcconfig export-subst=set\n")
    try repo.write("Settings.xcconfig", "VALUE = $Format:%s$\n")
    try repo.write("Visible.swift", "let value = 1\n")
    let base = try repo.commit()
    try repo.write("readme", "head")
    let head = try repo.commit()
    let exported = repo.root.appendingPathComponent("head-export")
    try GitChanges.export(base: head, from: repo.root, into: exported)
    let pair = try CapturedGitExport.capture(root: repo.root, revision: head, baseRevision: base, source: exported)
    #expect(pair.omitted == ["Hidden/Reset.swift"] && pair.modified.isEmpty)
    #expect(pair.comparison?.buildInputs == [])
    #expect(pair.comparison?.unverifiedSources == ["Hidden/Reset.swift"])
    // An unchanged blob can have a different omission at base when the attributes changed.
    try repo.write(".gitattributes", "Kept/ export-ignore\nHidden/ export-ignore\n")
    let hidden = try repo.commit()
    let other = try CapturedGitExport.capture(root: repo.root, revision: head, baseRevision: hidden, source: exported)
    #expect(other.comparison?.buildInputs?.contains("Kept/Reset.swift") == true)
    // The excluded spelling may still resolve to a different file on disk.
    _ = try repo.git(["config", "core.ignorecase", "false"])
    let blob = try repo.git(["rev-parse", "HEAD:Visible.swift"])
    _ = try repo.git(["update-index", "--add", "--cacheinfo", "100644," + blob + ",visible.swift"])
    _ = try repo.git(["commit", "-qm", "two spellings"])
    try repo.write(".git/info/attributes", "visible.swift export-ignore\n")
    let revision = try repo.git(["rev-parse", "HEAD"])
    let output = repo.root.appendingPathComponent("case-export")
    try GitChanges.export(base: revision, from: repo.root, into: output)
    let actual = try CapturedGitExport.capture(root: repo.root, revision: revision, baseRevision: revision, source: output)
    #expect(actual.omitted.contains("visible.swift"))
    #expect(!actual.omitted.contains("Visible.swift"))

}

@Test func archiveOmissionsOnlyChangeInputsWhenTheOtherRevisionExportsThePath() throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    let ignored = repo.root.appendingPathComponent("Ignored")
    try FileManager.default.createDirectory(at: ignored, withIntermediateDirectories: false)
    try repo.write("Visible.swift", "struct Visible {}")
    try repo.write("Hidden.swift", "struct Hidden {}")
    try repo.write("Ignored/Old.swift", "struct Old {}")
    try FileManager.default.createSymbolicLink(atPath: ignored.appendingPathComponent("old-link").path,
                                              withDestinationPath: "../Visible.swift")
    try repo.write(".gitattributes", "Ignored/ export-ignore\nHidden.swift export-ignore\n")
    let base = try repo.commit()
    _ = try repo.git(["rm", "Ignored/Old.swift", "Ignored/old-link"])
    try FileManager.default.createDirectory(at: ignored, withIntermediateDirectories: true)
    try repo.write("Ignored/New.swift", "struct New {}")
    try FileManager.default.createSymbolicLink(atPath: ignored.appendingPathComponent("new-link").path,
                                              withDestinationPath: "../Visible.swift")
    try repo.write(".gitattributes", "Ignored/ export-ignore\nVisible.swift export-ignore\n")
    let head = try repo.commit()

    for (old, new) in [(base, head), (head, base)] {
        let output = repo.root.appendingPathComponent(new)
        try GitChanges.export(base: new, from: repo.root, into: output)
        let receipt = try CapturedGitExport.capture(root: repo.root, revision: new, baseRevision: old, source: output)
        #expect(receipt.comparison?.buildInputs == ["Hidden.swift", "Visible.swift"])
        #expect(receipt.comparison?.unverifiedSources == ["Hidden.swift", "Ignored/New.swift", "Ignored/Old.swift", "Visible.swift"])
    }
    // Replay a receipt written before ignored additions were distinguished
    // from paths present at base. A historical conversion still needs evidence.
    let legacy = CapturedGitExport(omitted: ["Ignored/New.swift", "Visible.swift"],
        comparison: .init(version: 3, baseRevision: base, unverifiedSources: ["Ignored/New.swift", "Visible.swift"],
                          buildInputs: ["Ignored/New.swift", "Visible.swift", "converted.xcconfig"]))
    let evidence = try XcodeBaseSourceCache(root: repo.root, base: base).ownershipEvidence(headRevision: head, capturedExport: legacy)
    #expect(evidence.archiveBuildInputs == ["Visible.swift", "converted.xcconfig"])
}

@Test func ownershipAuditUsesOnlyProvenArchiveOmissionsForTreeChanges() throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    let hidden = repo.root.appendingPathComponent("Hidden")
    try FileManager.default.createDirectory(at: hidden, withIntermediateDirectories: false)
    try repo.write(".git/info/attributes", "Hidden/ export-ignore\n")
    try repo.write("Hidden/Removed.swift", "struct Removed {}")
    try repo.write("Hidden/old", "moved")
    try repo.write("Hidden/Removed.xcconfig", "VALUE = base")
    try repo.write("Hidden/edited.xcconfig", "VALUE = before")
    try repo.write("Hidden/type", "original")
    try repo.write("Hidden/unchanged", "same")
    try repo.write("Owned.swift", "struct Owned {}")
    let base = try repo.commit()
    _ = try repo.git(["mv", "Hidden/old", "Hidden/new"])
    _ = try repo.git(["rm", "Hidden/Removed.swift", "Hidden/Removed.xcconfig"])
    try repo.write("Hidden/edited.xcconfig", "VALUE = after")
    _ = try repo.git(["rm", "Hidden/type"])
    try FileManager.default.createSymbolicLink(atPath: hidden.appendingPathComponent("type").path, withDestinationPath: "missing")
    try FileManager.default.createSymbolicLink(atPath: hidden.appendingPathComponent("link").path, withDestinationPath: "missing")
    let head = try repo.commit()
    let output = repo.root.appendingPathComponent("export")
    try GitChanges.export(base: head, from: repo.root, into: output)
    let original = try CapturedGitExport.capture(root: repo.root, revision: head, baseRevision: base, source: output)
    let absent = ["Hidden/Removed.swift", "Hidden/Removed.xcconfig", "Hidden/edited.xcconfig", "Hidden/link", "Hidden/new", "Hidden/old", "Hidden/type"]
    #expect(original.comparison?.omittedTreeChanges == absent)
    try repo.write(".git/info/attributes", "Hidden/ -export-ignore\n")
    let cache = try XcodeBaseSourceCache(root: repo.root, base: base)
    let evidence = try cache.ownershipEvidence(headRevision: head, capturedExport: original)
    #expect(evidence.failure != nil)
    #expect(evidence.mappingReviewEvidence.ownershipValidationFailure(ignoringDocumentation: []) == nil)

    let pair = try #require(original.comparison)
    var old = original
    old.comparison = .init(version: 3, baseRevision: base, unverifiedSources: pair.unverifiedSources, buildInputs: absent)
    let legacy = try cache.ownershipEvidence(headRevision: head, capturedExport: old).mappingReviewEvidence
    #expect(legacy.omittedTreeChanges == ["Hidden/new"])
    #expect(legacy.ownershipValidationFailure(ignoringDocumentation: []) != nil)

    // A visible endpoint of a rename, a real deletion or an exported link still blocks the audit.
    for visible in ["Hidden/old", "Hidden/Removed.swift", "Hidden/Removed.xcconfig", "Hidden/link", "Hidden/edited.xcconfig", "Hidden/type"] {
        var partial = original
        partial.comparison?.omittedTreeChanges = absent.filter { $0 != visible }
        let audit = try cache.ownershipEvidence(headRevision: head, capturedExport: partial).mappingReviewEvidence
        #expect(audit.failure != nil)
    }
}

@Test(arguments: ["hidden", "empty", "populated"])
func replacedLeavesRequireHistoricalEvidenceOnlyForVisibleDirectories(directory: String) throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    try repo.write("File.swift", "content")
    try FileManager.default.createSymbolicLink(atPath: repo.root.appendingPathComponent("Link.swift").path, withDestinationPath: "File.swift")
    let visible = directory != "hidden"
    let attribute = visible ? "-export-ignore" : "export-ignore"
    try repo.write(".git/info/attributes", "File.swift export-ignore\nLink.swift export-ignore\nFile.swift/ \(attribute)\nLink.swift/ \(attribute)\n" +
        (directory == "populated" ? "" : "*/child export-ignore\n"))
    let leaves = try repo.commit()
    _ = try repo.git(["rm", "File.swift", "Link.swift"])
    for path in ["File.swift", "Link.swift"] {
        try FileManager.default.createDirectory(at: repo.root.appendingPathComponent(path), withIntermediateDirectories: false)
        try repo.write(path + "/child", path)
    }
    let directories = try repo.commit()
    for (base, head) in [(leaves, directories), (directories, leaves)] {
        let output = repo.root.appendingPathComponent(head)
        try GitChanges.export(base: head, from: repo.root, into: output)
        let archived = try FileManager.default.contentsOfDirectory(atPath: output.path).sorted()
        #expect(archived == (visible && head == directories ? ["File.swift", "Link.swift"] : []))
        var receipt = try CapturedGitExport.capture(root: repo.root, revision: head, baseRevision: base, source: output)
        var absent = directory == "populated" ? [] : ["File.swift/child", "Link.swift/child"]
        if !visible { absent = (absent + ["File.swift", "Link.swift"]).sorted() }
        #expect(receipt.comparison?.omittedTreeChanges == absent)
        let pair = try #require(receipt.comparison)
        let cache = try XcodeBaseSourceCache(root: repo.root, base: base)
        let audit = try cache.ownershipEvidence(headRevision: head, capturedExport: receipt).mappingReviewEvidence
        #expect((audit.ownershipValidationFailure(ignoringDocumentation: []) != nil) == visible)
        // Older v5 receipts captured empty directory changes but never listed
        // a replaced leaf in omittedTreeChanges, even beneath an ignored folder.
        receipt.comparison?.omittedTreeChanges = absent.filter { $0.hasSuffix("/child") }
        let earlier = try cache.ownershipEvidence(headRevision: head, capturedExport: receipt).mappingReviewEvidence
        #expect((earlier.ownershipValidationFailure(ignoringDocumentation: []) != nil) == visible)
        #expect(earlier.omittedTreeChanges.contains("File.swift") == !visible)
        receipt.comparison = .init(version: 3, baseRevision: base, unverifiedSources: pair.unverifiedSources, buildInputs: ["File.swift", "Link.swift"])
        let evidence = try cache.ownershipEvidence(headRevision: head, capturedExport: receipt)
        #expect(evidence.omittedTreeChanges.isDisjoint(with: ["File.swift", "Link.swift"]))
        #expect(evidence.archiveBuildInputs?.isSuperset(of: ["File.swift", "Link.swift"]) == true)
        if directory != "populated" {
            #expect(evidence.archiveBuildInputs == ["File.swift", "Link.swift", "File.swift/", "Link.swift/"])
        }
    }
}

@Test func ownershipReplaysChangesToEmptyResourceDirectories() throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    let resources = repo.root.appendingPathComponent("Resources")
    for name in ["Removed", "Hidden", "Stable", "Toggled"] {
        try FileManager.default.createDirectory(at: resources.appendingPathComponent(name), withIntermediateDirectories: true)
        try repo.write("Resources/" + name + "/placeholder", name)
    }
    try repo.write("Resources/anchor", "copied resource")
    try repo.write(".git/info/attributes", ".gitattributes export-ignore\nplaceholder export-ignore\nHidden/ export-ignore\n")
    try repo.write(".gitattributes", "Resources/Toggled/ export-ignore\n")
    let before = try repo.commit()
    _ = try repo.git(["rm", "Resources/Removed/placeholder", "Resources/Hidden/placeholder", ".gitattributes"])
    let after = try repo.commit()
    for (base, head) in [(before, after), (after, before)] {
        let output = repo.root.appendingPathComponent(head)
        try GitChanges.export(base: head, from: repo.root, into: output)
        let receipt = try CapturedGitExport.capture(root: repo.root, revision: head, baseRevision: base, source: output)
        #expect(receipt.comparison?.buildInputs == ["Resources/Removed/", "Resources/Toggled/"])
        let cache = try XcodeBaseSourceCache(root: repo.root, base: base)
        for version in [3, 4, CapturedGitExport.Comparison.currentVersion] {
            var saved = receipt
            if version < CapturedGitExport.Comparison.currentVersion {
                saved.comparison = .init(version: version, baseRevision: base, unverifiedSources: [], buildInputs: [],
                                         omittedTreeChanges: receipt.comparison?.omittedTreeChanges)
            }
            let audit = try cache.ownershipEvidence(headRevision: head, capturedExport: saved).mappingReviewEvidence
            #expect(audit.archiveBuildInputs?.isSuperset(of: ["Resources/Removed/", "Resources/Toggled/"]) == true)
            #expect(audit.ownershipValidationFailure(ignoringDocumentation: []) != nil)
        }
    }
}

@Test func submoduleDiffConfigurationCannotHideSelectionInputs() throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    try repo.write("tracked", "initial")
    let commit = try repo.commit()
    try repo.write(".gitmodules", "[submodule \"Fixture\"]\npath = Fixture\nurl = ../Fixture\nignore = all\n")
    _ = try repo.git(["add", ".gitmodules"])
    _ = try repo.git(["update-index", "--add", "--cacheinfo", "160000," + commit + ",Fixture"])
    _ = try repo.git(["commit", "-qm", "copied fixture"])
    let base = try repo.git(["rev-parse", "HEAD"])
    _ = try repo.git(["update-index", "--force-remove", "Fixture"])
    _ = try repo.git(["commit", "-qm", "removed fixture"])
    let head = try repo.git(["rev-parse", "HEAD"])
    _ = try repo.git(["config", "diff.submodule", "log"])
    for setting in ["dirty", "all"] {
        _ = try repo.git(["config", "diff.ignoreSubmodules", setting])
        for revision: String? in [nil, head] {
            let changes = try GitChanges.readComparison(base: base, head: revision, at: repo.root)
            #expect(changes.map(\.path) == ["Fixture"])
            #expect(changes.first?.absentRevision == .head)
        }
        let evidence = try XcodeBaseSourceCache(root: repo.root, base: base).runtimeEvidence(headRevision: head)
        #expect(evidence.changedPaths == ["Fixture"])
        #expect(evidence.failure?.contains("Fixture") == true)
    }
}

@Test func exportedEmptyDirectoryRenamesPreserveGitPathSpelling() throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    try repo.write("anchor", "content")
    _ = try repo.commit()
    let blob = try repo.git(["rev-parse", "HEAD:anchor"])
    let original = "Caf\u{00e9}", renamed = "Cafe\u{0301}"
    try repo.write(".git/info/attributes", "placeholder export-ignore\n")
    var revisions: [String] = []
    for name in [original, renamed] {
        var records = Data()
        if !revisions.isEmpty {
            records.append(Data(("0 " + String(repeating: "0", count: blob.count) + "\t" + original + "/placeholder\0").utf8))
        }
        records.append(Data(("100644 " + blob + "\t" + name + "/placeholder\0").utf8))
        _ = try CommandRunner.run("git", ["update-index", "-z", "--index-info"], at: repo.root, input: records)
        _ = try repo.git(["commit", "-qm", "resource directory"])
        revisions.append(try repo.git(["rev-parse", "HEAD"]))
    }
    let base = revisions[0], head = revisions[1], output = repo.root.appendingPathComponent("export")
    try GitChanges.export(base: head, from: repo.root, into: output)
    var receipt = try CapturedGitExport.capture(root: repo.root, revision: head, baseRevision: base, source: output)
    #expect(receipt.comparison?.buildInputs == [original + "/"])
    receipt.comparison = .init(version: 4, baseRevision: base, unverifiedSources: [], buildInputs: [], omittedTreeChanges: [])
    let replay = try XcodeBaseSourceCache(root: repo.root, base: base).ownershipEvidence(headRevision: head, capturedExport: receipt)
    #expect(replay.archiveBuildInputs == [original + "/"])
}

@Test func archiveAttributesFollowGitPathComponentsBesideCombiningCharacters() throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    let parent = "Resources\u{0600}", child = "\u{0301}Flag"
    let directory = parent + "/" + child, source = directory + "/\u{0301}Reset.swift"
    try FileManager.default.createDirectory(at: repo.root.appendingPathComponent(directory), withIntermediateDirectories: true)
    try repo.write(source, "struct Reset {}")
    try repo.write(".git/info/attributes", "*.swift export-ignore\n.gitattributes export-ignore\n")
    try repo.write(parent + "/.gitattributes", child + "/ export-ignore\n")
    let hidden = try repo.commit()
    try repo.write(parent + "/.gitattributes", "")
    let visible = try repo.commit()
    let output = repo.root.appendingPathComponent("export")
    try GitChanges.export(base: visible, from: repo.root, into: output)
    let receipt = try CapturedGitExport.capture(root: repo.root, revision: visible, baseRevision: hidden, source: output)
    #expect(receipt.comparison?.buildInputs == [directory + "/"])
    let cache = try XcodeBaseSourceCache(root: repo.root, base: hidden)
    var legacy = receipt
    legacy.comparison = .init(version: 4, baseRevision: hidden, unverifiedSources: [source], buildInputs: [])
    #expect(try cache.ownershipEvidence(headRevision: visible, capturedExport: legacy).archiveBuildInputs?.contains(directory + "/") == true)
    try repo.write(".git/info/attributes", "")
    #expect(try cache.exportedInputs().omitted.contains(source))
}

@Test func legacySymlinkOmissionsRequireTheOriginalSealedManifest() throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    try repo.write("file", "base")
    let base = try repo.commit()
    for link in ["hidden", "visible"] {
        try FileManager.default.createSymbolicLink(atPath: repo.root.appendingPathComponent(link).path, withDestinationPath: "missing")
    }
    _ = try repo.git(["add", "hidden", "visible"])
    _ = try repo.git(["update-index", "--add", "--cacheinfo", "160000," + base + ",module"])
    _ = try repo.git(["commit", "-qm", "links"])
    let head = try repo.git(["rev-parse", "HEAD"])
    let cache = try XcodeBaseSourceCache(root: repo.root, base: head)
    let retained = repo.root.appendingPathComponent("retained")
    try FileManager.default.createDirectory(at: retained.appendingPathComponent("SILCapture"), withIntermediateDirectories: true)
    let artifact = XcodeBuildArtifact(revision: head, context: [:], toolchain: "fixture", buildLogDigest: "log", buildSettingsDigest: "settings",
        productsDirectory: retained.appendingPathComponent("DerivedData/Build/Products").path, xctestrun: "fixture", products: ["fixture": "product"])
    let manifest = retained.appendingPathComponent("source-export.json")
    let receipt = CapturedGitExport(comparison: .init(version: 3, baseRevision: base, unverifiedSources: [], buildInputs: ["hidden"]))
    let data = try JSONSerialization.data(withJSONObject: ["revision": head, "files": ["visible": "symlink:missing"]])
    try data.write(to: manifest)
    let seal: [String: Any] = ["schemaVersion": 1, "toolchain": artifact.toolchain, "root": repo.root.path, "revision": head,
        "buildLogDigest": "log", "buildSettingsDigest": "settings", "products": artifact.products, "manifests": [:], "inventory": [:],
        "sourceExportDigest": XcodeGraphCache.digest(data)]
    try JSONSerialization.data(withJSONObject: seal).write(to: retained.appendingPathComponent("SILCapture/build.json"))
    let candidates: Set<String> = ["hidden", "visible", "module"]
    #expect(try receipt.legacyOmittedSymlinks(among: candidates, artifact: artifact, head: cache) == ["hidden"])
    try JSONSerialization.data(withJSONObject: ["revision": head, "files": [:]]).write(to: manifest)
    #expect(try receipt.legacyOmittedSymlinks(among: candidates, artifact: artifact, head: cache).isEmpty)
}

@Test func submoduleArchiveVisibilityUsesDirectoryAttributesAndSurvivesReplay() throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    try repo.write("tracked", "base")
    let link = try repo.commit()
    try repo.write(".git/info/attributes", ".gitattributes export-ignore\nElsewhere/Module/ export-ignore\nGroup/RemovedModule export-ignore\n")
    try FileManager.default.createDirectory(at: repo.root.appendingPathComponent("Group"), withIntermediateDirectories: false)
    try repo.write("Group/.gitattributes", "Module/ export-ignore\n")
    _ = try repo.git(["add", "Group/.gitattributes"])
    for path in ["Group/Module", "Elsewhere/Module", "Group/RemovedModule"] {
        _ = try repo.git(["update-index", "--add", "--cacheinfo", "160000," + link + "," + path])
    }
    _ = try repo.git(["commit", "-qm", "hidden submodule"])
    let base = try repo.git(["rev-parse", "HEAD"])
    _ = try repo.git(["rm", "Group/.gitattributes"])
    _ = try repo.git(["update-index", "--force-remove", "Group/RemovedModule"])
    _ = try repo.git(["commit", "-qm", "visible submodule"])
    let head = try repo.git(["rev-parse", "HEAD"])
    for revision in [base, head] {
        let directory = repo.root.appendingPathComponent(revision)
        try GitChanges.export(base: revision, from: repo.root, into: directory)
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("Group/Module").path) == (revision == head))
    }
    var receipt = try CapturedGitExport.capture(root: repo.root, revision: head, baseRevision: base, source: repo.root.appendingPathComponent(head))
    let pair = try #require(receipt.comparison)
    #expect(pair.buildInputs == ["Group/Module"])
    #expect(pair.omittedTreeChanges == ["Group/.gitattributes", "Group/RemovedModule"])
    try repo.write(".git/info/attributes", "Group/Module/ -export-ignore\n")
    let cache = try XcodeBaseSourceCache(root: repo.root, base: base)
    for version in [3, CapturedGitExport.Comparison.currentVersion] {
        if version == 3 {
            receipt.comparison = .init(version: 3, baseRevision: base, unverifiedSources: [], buildInputs: ["Elsewhere/Module"], omittedTreeChanges: pair.omittedTreeChanges)
        } else { receipt.comparison = pair }
        let evidence = try cache.ownershipEvidence(headRevision: head, capturedExport: receipt).mappingReviewEvidence
        #expect(evidence.archiveBuildInputs == ["Group/Module"])
        #expect(evidence.ownershipValidationFailure(ignoringDocumentation: [])?.contains("Group/Module") == true)
    }
}

@Test func historicalArchiveVisibilityUsesGitWithoutRunningContentFilters() throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    let directory = repo.root.appendingPathComponent("Inputs")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    try repo.write("Inputs/file", "payload")
    try FileManager.default.createSymbolicLink(atPath: directory.appendingPathComponent("link").path,
                                              withDestinationPath: "missing")
    try repo.write(".gitattributes", "Inputs/ export-ignore=set\nInputs/file filter=driver\n")
    let visible = try repo.commit()
    try repo.write(".gitattributes", "Inputs/ export-ignore\nInputs/file filter=driver\n")
    let hidden = try repo.commit()
    _ = try repo.git(["config", "filter.driver.smudge", "touch filter-ran && cat"])
    let marker = repo.root.appendingPathComponent("filter-ran")
    for (old, new) in [(visible, hidden), (hidden, visible)] {
        let output = repo.root.appendingPathComponent(new)
        try GitChanges.export(base: new, from: repo.root, into: output)
        #expect(FileManager.default.fileExists(atPath: marker.path) == (new == visible))
        if new == visible { try FileManager.default.removeItem(at: marker) }
        let capture = try CapturedGitExport.capture(root: repo.root, revision: new, baseRevision: old, source: output)
        #expect(capture.comparison?.buildInputs == ["Inputs/file", "Inputs/link"])
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }
}

@Test func retainedComparisonSyntaxRequiresTheCapturedHeadBytes() throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    let path = "Caller.swift", key = "App:Caller.swift"
    let text = "#if DEBUG\nfunc call() { record() }\n#endif"
    try repo.write(path, text)
    let head = try repo.commit()
    let native = SwiftSourceSnapshot.parse(text, path: path, module: "App")
    var archived = native
    archived.parserVersion = 4
    // Old parsers used the presumed file for both kinds, even when it
    // disagreed with the physical path supplied to the macro or SDK.
    let index = try #require(native.units.firstIndex { $0.kind == "function" })
    archived.units[index].conditionalBranch = nil
    archived.units[index].callerLocations?["filePath"] = native.units[index].callerLocations?["file"]
    let original = try #require(archived.units[index].callerLocations)
    #expect(original != native.units[index].callerLocations)
    var graph = XcodeTestGraph(targets: [], tests: [])
    graph.sources[key] = archived
    try repo.write(path, text + " // different bytes")
    let other = try repo.commit()
    try graph.refreshLegacyComparisonSyntax(paths: [path], revision: other, root: repo.root)
    #expect(graph.sources[key]?.units[index].callerLocations == original)
    #expect(SwiftSourceSnapshot.legacyConditionalPaths(in: graph.sources, touching: [path]) == [path])
    try graph.refreshLegacyComparisonSyntax(paths: [], revision: head, root: repo.root)
    #expect(graph.sources[key]?.units[index].callerLocations == original)
    try graph.refreshLegacyComparisonSyntax(paths: [path], revision: head, root: repo.root)
    #expect(graph.sources[key]?.units[index].callerLocations == native.units[index].callerLocations)
    #expect(graph.sources[key]?.units[index].conditionalBranch == native.units[index].conditionalBranch)
    #expect(SwiftSourceSnapshot.legacyConditionalPaths(in: graph.sources, touching: [path]).isEmpty)
    #expect(graph.sources[key]?.parserVersion == 4)
}

@Test(arguments: [59, 60, 65, 66, 73, 74, 75]) func legacyOwnershipRecoversEvidenceInUnchangedRunnerSources(_ version: Int) throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    let path = "Runner.swift", key = "UI:Runner.swift"
    let call: String
    switch version {
    case 75: call = "CGDataProvider(filename: (u as URL).path)"
    case 74: call = "CGDataProvider(url: u)"
    default: call = "CFReadStreamCreateWithFile(nil, u)"
    }
    let text = """
    let order = NSSortDescriptor(key: "testInner", ascending: true)
    struct Choice {}
    typealias Alias = Choice
    extension Alias: Equatable {}
    func request() { let method = { "GET" }; _ = method() }
    func dispatch() { DispatchWorkItem(block: {}).perform() }
    func reader(_ u: CFURL) { var a = [1]; a.append(contentsOf: [2]); _ = \(call) }
    func array() { var a = [1]; a.append(contentsOf: [2]) }
    """
    try repo.write(path, text)
    let head = try repo.commit()
    var archived = SwiftSourceSnapshot.parse(text, path: path, module: "UI")
    archived.parserVersion = version
    archived.ownershipPredicateAudit = nil
    archived.ownershipTypeBindings = nil
    archived.ownershipMayLookupMethod = true
    archived.ownershipPerformUse = nil
    let reader = try #require(archived.units.firstIndex { $0.helperCallableName == "reader" })
    let array = try #require(archived.units.firstIndex { $0.helperCallableName == "array" })
    let arraySites = try #require(archived.units[array].fileObservationAppendSites)
    if version >= 73 {
        // The old parser classified both units as append-only, and the index
        // recorded both Swift.Array calls at their actual source positions.
        let oldSyntax = SwiftSourceSnapshot.parse(text.replacingOccurrences(of: call, with: "make(u)"),
                                                  path: path, module: "UI")
        let sites = try #require(oldSyntax.units[reader].fileObservationAppendSites)
        archived.units[reader].fileObservationAppendSites = sites
        archived.indexedArrayAppendSites = sites.union(arraySites)
    }
    var graph = XcodeTestGraph(targets: [], tests: [])
    graph.sources[key] = archived
    graph.mappings = .init(features: [])
    graph.mappings?.helperOwnershipRules = [.init(target: "UI", source: "Tests.swift", declaration: "Tests.effect",
        callers: [], sharedState: [], excluding: [], rationale: "Separate fixture.")]
    try repo.write(path, text + " // different bytes")
    let other = try repo.commit()
    try graph.refreshLegacyComparisonSyntax(paths: ["Tests.swift"], revision: other, root: repo.root)
    #expect(graph.sources[key]?.ownershipPredicateAudit?.keys == nil)
    #expect(graph.sources[key]?.ownershipTypeBindings == nil)
    #expect(graph.sources[key]?.ownershipMayLookupMethod == true)
    #expect(graph.sources[key]?.ownershipPerformUse == nil)
    try graph.refreshLegacyComparisonSyntax(paths: ["Tests.swift"], revision: head, root: repo.root)
    #expect(graph.sources[key]?.ownershipPredicateAudit?.keys == ["testInner"])
    let refreshed = try #require(graph.sources[key])
    #expect(OwnershipTypeIndex([refreshed], module: "UI").conformingTypes() == ["UI.Choice"])
    #expect(refreshed.ownershipMayLookupMethod == false)
    #expect(refreshed.ownershipPerformUse == .workItem)
    if version >= 73 {
        var inputs = XCTestSourceFileAccess.RunnerInputs(changedPaths: ["Tests.swift"], repositoryModules: ["UI"])
        #expect(inputs.record(base: nil, head: refreshed, path: path) == nil)
        #expect(inputs.observesSource(.init(id: "reader", module: "UI", name: "reader", regions: [refreshed.units[reader].region])))
        #expect(!inputs.observesSource(.init(id: "array", module: "UI", name: "array", regions: [refreshed.units[array].region])))
    }
}

@Test func legacySourceKeysRequireIndependentModuleOwnership() throws {
    let path = "Shared:Tests.swift"
    let ui = SwiftSourceSnapshot.parse("func value() {}", path: path, module: "UI")
    let other = SwiftSourceSnapshot.parse("func value() {}", path: path, module: "Other")
    var graph = XcodeTestGraph(targets: [
        .init(name: "UITests", productType: "com.apple.product-type.bundle.ui-testing", sourceFiles: [path]),
        .init(name: "OtherTests", productType: "com.apple.product-type.bundle.unit-test", sourceFiles: [path])
    ], tests: [])
    graph.modules = ["UITests": "UI", "OtherTests": "Other"]
    graph.sources = [path: ui]
    #expect(Set(graph.comparisonGraph.sources.keys) == [path])
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    try repo.write(path, "func value() {}")
    let revision = try repo.commit()
    let read = try XcodeHeadOnlySources.read(current: graph, changes: [], base: revision, root: repo.root, mappingPath: "mapping.json")
    #expect(read.diagnostics.contains("Invalid source snapshot key: " + path))

    graph.sources["Other:" + path] = ui
    #expect(graph.comparisonGraph.sources[path] != nil)
    graph.sources["Other:" + path] = other
    #expect(Set(graph.comparisonGraph.sources.keys) == ["UI:" + path, "Other:" + path])
    graph.sources["UI:" + path] = ui
    #expect(Set(graph.comparisonGraph.sources.keys) == Set(graph.sources.keys))
}

@Test func emptyArchiveRecordsRequireUnambiguousTargetMembership() {
    let path = "UI:Shared.swift"
    let empty = SwiftSourceSnapshot.parse("// placeholder", path: path, module: "Other")
    var graph = XcodeTestGraph(targets: [
        .init(name: "OtherTests", productType: "test", sourceFiles: [path])
    ], tests: [])
    graph.modules = ["OtherTests": "Other", "UITests": "UI"]
    graph.sources = [path: empty]
    #expect(Set(graph.comparisonGraph.sources.keys) == ["Other:" + path])
    #expect(graph.comparisonGraph.diagnostics.isEmpty)

    graph.targets.append(.init(name: "UITests", productType: "test", sourceFiles: [path]))
    #expect(!graph.comparisonGraph.diagnostics.isEmpty)
    graph.targets[1].sourceFiles = ["Shared.swift"]
    #expect(!graph.comparisonGraph.diagnostics.isEmpty)
    graph.sources["Other:" + path] = empty
    #expect(!graph.comparisonGraph.diagnostics.isEmpty)
    graph.sources[path] = SwiftSourceSnapshot.parse("", path: "Shared.swift", module: "UI")
    #expect(Set(graph.comparisonGraph.sources.keys) == [path, "Other:" + path])
    #expect(graph.comparisonGraph.diagnostics.isEmpty)
    graph.targets.removeLast()
    graph.sources = [path: empty]
    graph.sources[path]?.inlineMappings?.module = nil
    #expect(Set(graph.comparisonGraph.sources.keys) == ["Other:" + path])
    #expect(graph.comparisonGraph.diagnostics.isEmpty)
}

@Test(arguments: [false, true])
func legacyPathCanOccupyAnotherRecordsQualifiedKey(empty: Bool) {
    let path = "Shared.swift", prefixed = "UI:" + path
    let contents = empty ? "// placeholder" : "func value() {}"
    var graph = XcodeTestGraph(targets: [
        .init(name: "UI", productType: "test", sourceFiles: [path]),
        .init(name: "Other", productType: "test", sourceFiles: [prefixed])
    ], tests: [])
    graph.modules = ["UI": "UI", "Other": "Other"]
    graph.sources = [path: .parse(contents, path: path, module: "UI"),
                     prefixed: .parse(contents, path: prefixed, module: "Other")]
    for key in graph.sources.keys { graph.sources[key]?.inlineMappings?.module = nil }
    let comparison = graph.comparisonGraph
    #expect(comparison.diagnostics.isEmpty)
    #expect(Set(comparison.sources.keys) == ["UI:" + path, "Other:" + prefixed])
    #expect(Set(graph.sources.keys) == [path, prefixed])
}

@Test(arguments: ["otherFile", "getter", "builder"])
func savedGraphLocationComparisonAcrossParserVersions(edit: String) throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    let options = XcodeConfiguration(container: .project, path: repo.root.appendingPathComponent("Fixture.xcodeproj"),
                                     scheme: "Fixture", destination: "fixture")
    let analysis = XcodeAnalysis(options: options)
    var context = try analysis.artifactContext(root: repo.root)
    context["sdkAndArchitecture"] = "fixture"
    let path = "Helpers.swift", key = "UI:" + path
    let entry = "UI/Suite/observes()", control = "UI/Control/unrelated()"
    let tests = "import Testing\nstruct Suite { @Test func observes() { #expect(caller() == 2) } }\nstruct Control { @Test func unrelated() {} }"
    let declaration = edit == "builder" ? "@B func caller() -> Int {\n    2\n\n}" :
        "private struct Plain { var value: Int {\n    return 2\n\n} }\nfunc caller() -> Int { Plain().value }"
    let support = "import Dispatch\n@resultBuilder enum B { static func buildExpression(_ x: Int, line: Int = #line) -> Int { line }; static func buildBlock(_ x: Int) -> Int { x } }"
    let compiler = try CommandRunner.run("xcrun", ["--find", "swiftc"], at: repo.root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let plugins = URL(fileURLWithPath: compiler).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lib/swift/host/plugins/testing")
    func capture(_ helper: String, support: String) throws -> (XcodeTestGraph, String) {
        let files = [path: helper, "Tests.swift": tests, "Support.swift": support, "Placeholder.swift": "// Reserved."]
        for (path, text) in files { try repo.write(path, text) }
        _ = try repo.git(["add"] + files.keys.sorted())
        _ = try repo.git(["commit", "-qm", "source revision"])
        let revision = try repo.git(["rev-parse", "HEAD"])
        var graph = try boundaryGraph(files, tests: [entry, control], root: repo.root,
                                      compilerArguments: ["-plugin-path", plugins.path], compiler: compiler)
        graph.mappings = nil
        graph.buildArtifact = .init(revision: revision, context: context, toolchain: "fixture", buildLogDigest: "log",
                                    buildSettingsDigest: "settings", productsDirectory: repo.root.path,
                                    xctestrun: "Tests.xctestrun", products: ["Tests.xctestrun": "fixture"])
        return (graph, revision)
    }
    let before = try capture(declaration, support: support)
    let after = try capture(edit == "otherFile" ? declaration :
        declaration.replacingOccurrences(of: "\n    ", with: "\n\n    ").replacingOccurrences(of: "2\n\n}", with: "2\n}"),
        support: edit == "otherFile" ? support + "\n// documentation" : support)
    func legacy(_ native: XcodeTestGraph) throws -> XcodeTestGraph {
        var graph = native
        graph.sources[key]!.parserVersion = 32
        for i in graph.sources[key]!.units.indices {
            graph.sources[key]!.units[i].builderLocations = ["line": "v32 positions"]
        }
        return try GraphArchive.decode(GraphArchive.encode(graph))
    }
    let pairs = try [(legacy(before.0), after.0), (before.0, legacy(after.0))]
    for (base, head) in pairs {
        for barePath in [false, true] {
            var previous = base
            if barePath {
                for file in [path, "Placeholder.swift"] { previous.sources[file] = previous.sources.removeValue(forKey: "UI:" + file) }
            }
            let report = try analysis.select(base: before.1, head: after.1, baseGraph: previous, headGraph: head)
            #expect(report.selectedTests == (edit == "builder" ? [entry] : []))
            #expect(report.diagnostics.isEmpty)
        }
    }
    if edit == "getter" {
        var retained = try legacy(after.0)
        for file in [path, "Placeholder.swift"] { retained.sources[file] = retained.sources.removeValue(forKey: "UI:" + file) }
        retained.sources["Placeholder.swift"]?.inlineMappings?.module = nil
        retained.buildArtifact?.headOnlyBuildEvidence = .init(buildLogDigest: "log", buildSettingsDigest: "settings", documentation: [])
        let replay = try analysis.selectHeadOnly(base: before.1, head: after.1, headGraph: retained)
        #expect(replay.selectedTests.isEmpty)
        #expect(replay.ignoredChanges.contains(path))
        #expect(replay.diagnostics.isEmpty)
    }
}

@Test(arguments: [false, true])
func savedReplayProjectsUnchangedConditionalCallersOfRemovedOverload(barePaths: Bool) throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    let caller = """
    import XCTest
    final class Cases: XCTestCase {
    #if DEBUG
        func testReading() { queryHelper(1) }
    #else
        func testReading() { queryHelper(2) }
    #endif
    }
    """
    let surviving = "func queryHelper<T>(_ value: T) {}"
    try repo.write("Suite.swift", caller)
    try repo.write("Helpers.swift", surviving + "\nfunc queryHelper(_ value: Int) {}")
    let base = try repo.commit()
    try repo.write("Helpers.swift", surviving)
    let head = try repo.commit()
    let entry = "UI/Cases/testReading()"
    var graph = try boundaryGraph(["Suite.swift": caller, "Helpers.swift": surviving], tests: [entry],
                                  root: repo.root, compilerArguments: ["-DDEBUG"])
    for key in graph.sources.keys {
        graph.sources[key]!.parserVersion = 4
        for i in graph.sources[key]!.units.indices { graph.sources[key]!.units[i].conditionalBranch = nil }
    }
    let options = XcodeConfiguration(container: .project, path: repo.root.appendingPathComponent("Fixture.xcodeproj"),
                                     scheme: "Fixture", destination: "fixture")
    let analysis = XcodeAnalysis(options: options)
    var context = try analysis.artifactContext(root: repo.root)
    context["sdkAndArchitecture"] = "fixture"
    graph.buildArtifact = .init(revision: head, context: context, toolchain: "fixture", buildLogDigest: "log",
                                buildSettingsDigest: "settings", productsDirectory: repo.root.path,
                                xctestrun: "Tests.xctestrun", products: ["Tests.xctestrun": "fixture"])
    graph.buildArtifact?.headOnlyBuildEvidence = .init(buildLogDigest: "log", buildSettingsDigest: "settings", documentation: [])
    let scopes = SelectionScopes(scopes: [.init(name: "helper", paths: ["Helpers.swift"])])
    let key = "UI:Suite.swift"
    let capturedBlobs = try #require(graph.sources[key]?.sourceBlobIDs)
    let identities: [Set<String>?] = [capturedBlobs, ["unrelated"], nil]
    for blobs in identities {
        graph.sources[key]?.sourceBlobIDs = blobs
        var stored = graph
        if barePaths {
            for path in ["Suite.swift", "Helpers.swift"] { stored.sources[path] = stored.sources.removeValue(forKey: "UI:" + path) }
        }
        let saved = try GraphArchive.decode(GraphArchive.encode(stored))
        let report = try analysis.selectHeadOnly(base: base, head: head, headGraph: saved, selectionScopes: scopes)
        for replay in [report, try #require(report.selectionScopes?.first?.report)] {
            #expect(!replay.diagnostics.contains { $0.code == "head_only_source_unavailable" })
            let removed = try #require(replay.headOnlyDeclarationChanges?.first { $0.change == "removed" })
            let callers = removed.historicalReferences.filter { $0.sourceKey == key }.flatMap { $0.possibleCallers ?? [] }
            #expect(Set(callers.map { $0.baseRegion.startLine }) == [4, 6])
            for caller in callers {
                let expected = blobs == capturedBlobs && caller.baseRegion.startLine == 4 ? [entry] : []
                #expect(caller.survivingTestEntries == expected)
            }
            #expect(replay.selectedTests == [entry])
        }
    }
}

@Test func unauditedRetainedSourceReadSkipsFullComparison() throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    let before = "func value() -> Int { 0 }"
    let after = "func value() -> Int { 1 }"
    try repo.write("App.swift", before)
    for index in 0..<200 { try repo.write("File\(index).txt", "before") }
    let base = try repo.commit()
    try repo.write("App.swift", after)
    for index in 0..<200 { try repo.write("File\(index).txt", "after") }
    let head = try repo.commit()
    var current = XcodeTestGraph(targets: [], tests: [])
    current.sources = ["App:App.swift": .parse(after, path: "App.swift", module: "App")]
    current.buildArtifact = .init(revision: head, context: [:], toolchain: "fixture", buildLogDigest: "log", buildSettingsDigest: "settings", productsDirectory: repo.root.path, xctestrun: "fixture", products: [:])
    let cache = try XcodeBaseSourceCache(root: repo.root, base: base)
    let result = try XcodeHeadOnlySources.read(current: current, changes: [.init(path: "App.swift")], base: base, root: repo.root, mappingPath: "mapping.json", cache: cache)
    #expect(result.runtimeBoundaryEvidence == nil)
    #expect(cache.counts.treeReads == 0)
    #expect(cache.counts.parses == 1)
    #expect(cache.counts.headSyntaxReuse == 0)
    #expect(result.base["App:App.swift"]?.units.map(\.fingerprint) == SwiftSourceSnapshot.parse(before, path: "App.swift", module: "App").units.map(\.fingerprint))
}

@Test(arguments: ["sdk", "local", "crossFile", "unverifiedInputs"])
func scopedIndentationAuditsOnlyEligibleLocalCalls(callee: String) throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    let call = callee == "sdk" ? "print(1)" : "local()"
    let declaration = callee == "crossFile" ? "" : "func local() {}\n"
    let before = declaration + "func caller() {\n    " + call + "\n}"
    let after = before.replacingOccurrences(of: "    ", with: "        ")
    try repo.write("Caller.swift", before)
    try repo.write("Unowned.swift", "func other() {}")
    var files = ["Caller.swift": after]
    if callee == "crossFile" {
        files["Support.swift"] = "func local() {}"
        try repo.write("Support.swift", "func local() {}")
    }
    let base = try repo.commit()
    var current = try boundaryGraph(files, tests: [], root: repo.root)
    current.mappings = nil
    let discovery = SwiftTestingDiscoveryRoots.sharedDiscoveryID
    current.dependencies?.functions[discovery] = FunctionNode(id: discovery, module: "Testing", name: "discovery")
    let cache = try XcodeBaseSourceCache(root: repo.root, base: base)
    let result = try XcodeHeadOnlySources.read(current: current, changes: [.init(path: "Caller.swift")], base: base,
                                                root: repo.root, mappingPath: "mapping.json", cache: cache,
                                                allowHistoricalCallerProofs: callee != "unverifiedInputs")
    #expect(cache.counts.treeReads == (callee == "local" ? 1 : 0))
    #expect(cache.counts.parses == (callee == "local" ? 2 : 1))
    #expect((result.unownedBaseSources["Unowned.swift"] != nil) == (callee == "local"))
}

@Test(arguments: ["manifest", "competingName", "competingStorage", "competingType", "unknownExpansion"])
func unownedBaseFilesOnlyBlockAffectedLocationProofs(scenario: String) throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    let before = "func name() -> Bool { true }\nfunc caller() -> Bool {\n    return name()\n}"
    let after = before.replacingOccurrences(of: "    return", with: "        return")
    let tests = "import Testing\nstruct Cases { @Test func check() { #expect(caller()) } }"
    try repo.write("Caller.swift", before)
    try repo.write("Tests.swift", tests)
    try repo.write("Package.swift", "// swift-tools-version: 6.0\nimport PackageDescription\nlet package = Package(name: \"Fixture\")")
    if scenario == "competingName" { try repo.write("Removed.swift", "func name(_ line: Int = #line) -> Int { line }") }
    if scenario == "competingStorage" { try repo.write("Removed.swift", "let (name, other) = ({ true }, 0)") }
    if scenario == "competingType" { try repo.write("Removed.swift", "struct name {}") }
    if scenario == "unknownExpansion" { try repo.write("Removed.swift", "#makeHelpers()") }
    let base = try repo.commit()
    let compiler = try CommandRunner.run("xcrun", ["--find", "swiftc"], at: repo.root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let plugins = URL(fileURLWithPath: compiler).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lib/swift/host/plugins/testing")
    let id = "UI/Cases/check()"
    var graph = try boundaryGraph(["Caller.swift": after, "Tests.swift": tests], tests: [id], root: repo.root,
                                  compilerArguments: ["-plugin-path", plugins.path], compiler: compiler)
    graph.mappings = nil
    let changes = [FileChange(path: "Caller.swift")]
    let source = try XcodeHeadOnlySources.read(current: graph, changes: changes, base: base, root: repo.root, mappingPath: "mapping.json")
    #expect(source.unownedBaseSources["Package.swift"] != nil)
    let report = XcodeHeadOnlySelector.select(current: graph, source: source, changes: changes, baseRevision: base)
    #expect(report.selectedTests == (scenario == "manifest" ? [] : [id]))
}

@Test(arguments: ["Types.swift", "Kit/Package.swift", "Kit/Package@swift-6.swift", "Generator.swift"])
func scopedCallerLocationsSurviveAnImportedOverloadInTheBase(input: String) throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    let path = "Helpers.swift", entry = "UI/Cases/observes()"
    let before = "import External\nfunc record(_ value: Payload) -> Int { 0 }\nfunc position() -> Int { record(0) }"
    let after = before.replacingOccurrences(of: "\nfunc position", with: "\n\nfunc position")
    let tests = "import Testing\nstruct Cases { @Test func observes() { #expect(position() == 3) } }"
    try repo.write(path, before)
    let conditionalAlias = "#if BASE_TYPE\ntypealias Payload = String\n#else\ntypealias Payload = Int\n#endif"
    func writeBuildInput(define: Bool) throws {
        if input.hasPrefix("Kit/") {
            try FileManager.default.createDirectory(at: repo.root.appendingPathComponent("Kit"), withIntermediateDirectories: true)
            let settings = define ? #".define("BASE_TYPE")"# : ""
            try repo.write(input, """
                // swift-tools-version: 6.0
                import PackageDescription
                let package = Package(name: "Fixture", targets: [.testTarget(name: "UI", swiftSettings: [\(settings)])])
                """)
        } else if input == "Generator.swift" {
            try repo.write(input, define ? #"print("-D BASE_TYPE")"# : #"print("")"#)
        }
    }
    try writeBuildInput(define: true)
    try repo.write("Types.swift", input == "Types.swift" ? "typealias Payload = String" : conditionalAlias)
    try repo.write("Tests.swift", tests)
    let base = try repo.commit()
    try writeBuildInput(define: false)
    let files = [path: after, "Types.swift": input == "Types.swift" ? "typealias Payload = Int" : conditionalAlias, "Tests.swift": tests]
    for (path, text) in files { try repo.write(path, text) }
    let head = try repo.commit()

    // The base overload supplies #line at the call. The unchanged signature of
    // the local overload becomes applicable only after the out-of-scope change.
    try repo.write("External.swift", "public func record(_ value: Int, line: Int = #line) -> Int { line }")
    let library = repo.root.appendingPathComponent("libExternal.a")
    _ = try CommandRunner.run("xcrun", ["swiftc", "-emit-library", "-static", "-emit-module", "-module-name", "External",
        "External.swift", "-o", library.path], at: repo.root)
    let compiler = try CommandRunner.run("xcrun", ["--find", "swiftc"], at: repo.root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let plugins = URL(fileURLWithPath: compiler).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lib/swift/host/plugins/testing")
    var graph = try boundaryGraph(files, tests: [entry], root: repo.root, compilerArguments: ["-plugin-path", plugins.path, "-I", repo.root.path],
                                  compiler: compiler, linkArguments: [library.path])
    graph.mappings = nil
    let scopes = try XcodeHeadOnlySelector.scopedReports(current: graph, requests: .init(scopes: [.init(name: "helper", paths: [path])]),
        changes: GitChanges.readComparison(base: base, head: head, at: repo.root), baseRevision: base, headRevision: head,
        root: repo.root, mappingPath: "mapping.json", documentation: [], buildEvidenceFailure: nil)
    let report = try #require(scopes.first?.report)
    #expect(!report.ignoredChanges.contains(path))
    #expect(report.explanations.contains { $0.test == entry && $0.kind == "dependency" })
}

@Test func omittedBuildInputPreservesPotentialInlinedCallers() throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    let path = "Helpers.swift", entry = "UI/Suite/observes()"
    let before = "@_transparent func gate() -> Bool { false }"
    let after = "@_transparent func gate() -> Bool { true }"
    let tests = "import Testing\nstruct Suite { @Test func observes() { #expect(!result()) } }"
    let resultSource = "#if HEAD\nfunc result() -> Bool { false }\n#endif"
    // The base target compiles a generated implementation. At head it compiles
    // the tracked implementation instead and no longer includes Generated.swift.
    try repo.write(path, before)
    try repo.write("Tests.swift", tests)
    try repo.write("Result.swift", resultSource)
    try repo.write("Build.xcconfig", "SWIFT_ACTIVE_COMPILATION_CONDITIONS = BASE")
    let base = try repo.commit()
    try repo.write("Build.xcconfig", "SWIFT_ACTIVE_COMPILATION_CONDITIONS = HEAD\nEXCLUDED_SOURCE_FILE_NAMES = Generated.swift")
    try repo.write(path, after)
    let head = try repo.commit()
    try repo.write("Generated.swift", "func result() -> Bool { gate() }")
    try repo.write("main.swift", "print(result())")
    for (implementation, expected) in [(before, "false"), (after, "true")] {
        try repo.write(path, implementation)
        _ = try CommandRunner.run("xcrun", ["swiftc", path, "Generated.swift", "Result.swift", "main.swift", "-o", "probe"], at: repo.root)
        #expect(try CommandRunner.run(repo.root.appendingPathComponent("probe").path, [], at: repo.root).text.trimmingCharacters(in: .whitespacesAndNewlines) == expected)
    }
    let files = [path: after, "Tests.swift": tests, "Result.swift": resultSource]
    let compiler = try CommandRunner.run("xcrun", ["--find", "swiftc"], at: repo.root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let plugins = URL(fileURLWithPath: compiler).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lib/swift/host/plugins/testing")
    var graph = try boundaryGraph(files, tests: [entry], root: repo.root, compilerArguments: ["-plugin-path", plugins.path, "-D", "HEAD"], compiler: compiler)
    graph.mappings = nil
    let scopes = try XcodeHeadOnlySelector.scopedReports(current: graph, requests: .init(scopes: [.init(name: "helper", paths: [path])]),
        changes: GitChanges.readComparison(base: base, head: head, at: repo.root), baseRevision: base, headRevision: head,
        root: repo.root, mappingPath: "mapping.json", documentation: [], buildEvidenceFailure: nil)
    let report = try #require(scopes.first?.report)
    #expect(report.selectedTests == [entry])
    #expect(report.diagnostics.contains { $0.code == "head_only_unsupported_body" })
}

private let closureLiteralBucket = """
    struct Bucket: ExpressibleByArrayLiteral {
        let value: Int
        init(arrayLiteral elements: (() -> Int)...) { value = elements[0]() }
        init(@LineBuilder arrayLiteral single: () -> Int) { value = single() }
    }
    """

@Test(arguments: ["interpolation", "trailingClosure", "keyPathSubscript", "explicitReturn", "shorthandGetter", "explicitGetter", "subscriptGetter",
                  "setter", "observer", "closureBinding", "wrappedClosureBinding", "returnedClosure", "implicitlyReturnedClosure", "implicitMethod", "implicitGetter",
                  "unusedPrivateInitializer", "unusedPrivateStep", "inlinedPrivateInitializer", "nestedPrivateInitializer", "nestedPrivateStep", "nestedImplicitMethod", "unrelatedInlineAttribute", "availableMethod", "escapedCompilerAttribute", "escapedAvailableMethod",
                  "unrelatedExtension", "unrelatedConformance", "privateExtensionMember", "arrayOfClosures", "inferredClosureArray", "aliasedClosureArray", "customClosureArray", "nestedClosureArray", "returnedClosureArray", "argumentClosureArray",
                  "returnedClosureDictionary", "functionLocal", "closureLocal", "getterLocal", "conformingLocalParent", "conformingPrivateParent"])
func callerLocationsAcrossWhitespaceEdits(form: String) throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    let entry = "UI/Suite/observes()", control = "UI/Control/unrelated()"
    let path = "Helpers.swift", key = "UI:" + path
    let before: String, after: String, support: String
    let ordinaryBodies = [
        "explicitReturn": ("func value() -> Int { BODY }", "Plain().value()", "return 2"),
        "shorthandGetter": ("var value: Int { BODY }", "Plain().value", "return 2"),
        "explicitGetter": ("var value: Int { get { BODY } }", "Plain().value", "return 2"),
        "subscriptGetter": ("subscript(_ i: Int) -> Int { get { BODY } set {} }", "Plain()[0]", "return 2"),
        "setter": ("var storage = 1; var value: Int { get { storage } set { BODY } }",
                   "var p = Plain(); p.value = 2; return p.value", "storage = newValue"),
        "observer": ("var storage = 1; var value = 0 { didSet { BODY } }",
                     "var p = Plain(); p.value = 2; return p.storage", "storage = value"),
        "closureBinding": ("func value() -> Int { let f: () -> Int = { BODY }; return f() }", "Plain().value()", "2"),
        "wrappedClosureBinding": ("func value() -> Int { let f = ({ BODY }); return f() }", "Plain().value()", "2"),
        "returnedClosure": ("func value() -> () -> Int { return { BODY } }", "Plain().value()()", "2"),
        "implicitlyReturnedClosure": ("func value() -> () -> Int { ({ BODY }) }", "Plain().value()()", "2"),
        "implicitMethod": ("func value() -> Int { BODY }", "Plain().value()", "2"),
        "nestedImplicitMethod": ("func value() -> Int { BODY }", "Container.Plain().value()", "2"),
        "unrelatedInlineAttribute": ("func value() -> Int { BODY }", "Plain().value()", "2"),
        "availableMethod": ("@available(macOS 10.15, *) func value() -> Int { BODY }", "Plain().value()", "2"),
        "escapedCompilerAttribute": ("@`discardableResult` func value() -> Int { BODY }", "Plain().value()", "2"),
        "escapedAvailableMethod": ("@`available`(macOS 10.15, *) func value() -> Int { BODY }", "Plain().value()", "2"),
        "implicitGetter": ("var value: Int { BODY }", "Plain().value", "2")
    ]
    let privateMembers = [
        "unusedPrivateInitializer": "init(line: Int = #line) {}",
        "unusedPrivateStep": "static func buildExpression(_ value: Int, line: Int = #line) -> Int { line }",
        "inlinedPrivateInitializer": "@inline(__always) init(line: Int = #line) {}",
        "nestedPrivateInitializer": "init(line: Int = #line) {}",
        "nestedPrivateStep": "static func buildExpression(_ value: Int, line: Int = #line) -> Int { line }"
    ]
    let plainMemberCases = [
        "privateExtensionMember": "func caller() -> Int { Plain().value() }; private struct Plain {}; extension Plain { func value() -> Int { BODY } }",
        "unrelatedConformance": "struct Other {}; protocol Marker {}; extension Other: Marker {}; private struct Plain { func value() -> Int { BODY } }; func caller() -> Int { Plain().value() }",
        "unrelatedExtension": "private struct Plain { func value() -> Int { BODY } }; func caller() -> Int { Plain().value() }",
        "arrayOfClosures": "func caller() -> Int { let values: [() -> Int] = [{ BODY }]; return values[0]() }",
        "inferredClosureArray": "func caller() -> Int { let values = [{ BODY }]; return values[0]() }",
        "aliasedClosureArray": "private typealias Callbacks = [() -> Int]; func caller() -> Int { let values: Callbacks = [{ BODY }]; return values[0]() }",
        "customClosureArray": closureLiteralBucket + "\nfunc caller() -> Int { let values: Bucket = [{ BODY }]; return values.value }",
        "nestedClosureArray": "func caller() -> Int { let values: [[() -> Int]] = [([{ BODY }])]; return values[0][0]() }",
        "returnedClosureArray": "func caller() -> Int { callbacks()[0]() }; private func callbacks() -> [() -> Int] { return [{ BODY }] }",
        "argumentClosureArray": "private func first(_ values: [() -> Int]) -> Int { values[0]() }\nfunc caller() -> Int { first([({ BODY })]) }",
        "returnedClosureDictionary": #"func caller() -> Int { callbacks()["title"]!() }; private func callbacks() -> [String: () -> Int] { return ["title": { BODY }] }"#,
        "functionLocal": "func caller() -> Int { struct Local { func value() -> Int { BODY } }; return Local().value() }",
        "closureLocal": "func caller() -> Int { let f = { struct Local { struct Inner { var value: Int { BODY } } }; return Local.Inner().value }; return f() }",
        "getterLocal": "struct Container { var value: Int { struct Local { subscript(_ i: Int) -> Int { BODY } }; return Local()[0] } }; func caller() -> Int { Container().value }",
        "conformingLocalParent": "func caller() -> Int { struct Outer: Equatable { struct Inner { func value() -> Int { BODY } } }; return Outer.Inner().value() }",
        "conformingPrivateParent": "private struct Outer: Equatable { struct Inner { func value() -> Int { BODY } } }; func caller() -> Int { Outer.Inner().value() }"
    ]
    if let member = privateMembers[form] {
        switch form {
        case "nestedPrivateInitializer": support = "private enum Namespace { struct Stamp { \(member) } }"
        case "nestedPrivateStep": support = "enum Namespace { private struct Stamp { \(member) } }"
        default: support = "private struct Stamp { \(member) }"
        }
        before = "struct Plain { func answer() -> Int {\n    2\n\n} }\nfunc caller() -> Int { Plain().answer() }"
        after = before.replacingOccurrences(of: "\n    2\n\n", with: "\n\n    2\n")
    } else if let local = plainMemberCases[form] {
        support = form == "customClosureArray" ? """
            @resultBuilder enum LineBuilder {
                static func buildExpression(_ value: Int, line: Int = #line) -> Int { line }
                static func buildBlock(_ value: Int) -> Int { value }
            }
            """ : "import Dispatch"
        let source = form == "conformingPrivateParent" ? local : "extension Int {}\n" + local
        before = source.replacingOccurrences(of: " BODY ", with: "\n    2\n\n")
        after = ["privateExtensionMember", "returnedClosureArray", "argumentClosureArray", "returnedClosureDictionary"].contains(form) ? before.replacingOccurrences(of: "\n    2", with: "\n\n    2") :
            source.replacingOccurrences(of: " BODY ", with: "\n\n    2\n")
    } else if let (declaration, call, statement) = ordinaryBodies[form] {
        support = "import Dispatch"
        let nominal = form == "nestedImplicitMethod" ? "private enum Container { struct Plain { \(declaration) } }" : "private struct Plain { \(declaration) }"
        let prefix = form == "unrelatedInlineAttribute" ? "@inline(never) func other() -> Int { 0 }\n" : ""
        let source = prefix + "\(nominal)\nfunc caller() -> Int { \(call) }"
        before = source.replacingOccurrences(of: " BODY ", with: "\n    \(statement)\n\n")
        after = source.replacingOccurrences(of: " BODY ", with: "\n\n    \(statement)\n")
    } else if form == "trailingClosure" {
        support = "func read(line: Int = #line, _ f: () -> Int, next: () -> Int) -> Int { line }"
        before = "func caller() -> Int { read\n    { 2 } next: { 3 }\n\n}"
        after = "func caller() -> Int { read\n\n    { 2 } next: { 3 }\n}"
    } else if form == "keyPathSubscript" {
        support = "struct Source { subscript(_ i: Int, line: Int = #line) -> Int { line } }"
        let literal = #"    let path = \Source.[0]"#
        let apply = "    return Source()[keyPath: path]\n}"
        before = "func caller() -> Int {\n" + literal + "\n\n" + apply
        after = "func caller() -> Int {\n\n" + literal + "\n" + apply
    } else {
        before = "func pass(_ value: Output) -> Int { value.line }" + "\n" + #"func caller() -> Int { pass("\(2)") }"#
        after = "\n" + before
        support = """
        struct Output: ExpressibleByStringInterpolation {
            struct Builder: StringInterpolationProtocol {
                var line: Int
                @_transparent init(literalCapacity: Int, interpolationCount: Int) { line = 0 }
                @_transparent mutating func appendLiteral(_ value: StaticString) {}
                @_transparent mutating func appendInterpolation(_ value: Int, line: Int = #line) { self.line = line }
            }
            var line: Int
            @_transparent init(stringLiteral value: StaticString) { line = 0 }
            @_transparent init(stringInterpolation: Builder) { line = stringInterpolation.line }
        }
        """
    }
    let tests = "import Testing\nstruct Suite { @Test func observes() { #expect(caller() == 2) } }\nstruct Control { @Test func unrelated() {} }"
    try repo.write("Support.swift", support)
    try repo.write("Tests.swift", tests)
    try repo.write(path, before)
    let base = try repo.commit()
    try repo.write(path, after)
    let head = try repo.commit()
    let compiler = try CommandRunner.run("xcrun", ["--find", "swiftc"], at: repo.root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let plugins = URL(fileURLWithPath: compiler).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lib/swift/host/plugins/testing")
    func capture(_ text: String) throws -> XcodeTestGraph {
        var graph = try boundaryGraph([path: text, "Support.swift": support, "Tests.swift": tests], tests: [entry, control],
            root: repo.root, compilerArguments: ["-plugin-path", plugins.path], compiler: compiler)
        graph.mappings = nil
        return graph
    }
    let previous = try capture(before), current = try capture(after)
    let changes = try GitChanges.readComparison(base: base, head: head, at: repo.root)
    func reports(_ graph: XcodeTestGraph) throws -> [ImpactReport] {
        let source = try XcodeHeadOnlySources.read(current: graph, changes: changes, base: base, root: repo.root, mappingPath: "mapping.json")
        return [XcodeFineSelector.select(current: graph, previous: previous, changes: changes, baseRevision: base),
                XcodeHeadOnlySelector.select(current: graph, source: source, changes: changes, baseRevision: base)]
    }
    // Some SwiftSyntax versions parse escaped availability arguments as
    // ordinary expressions. A partial parse cannot certify the body.
    if form == "escapedAvailableMethod", current.sources[key]?.diagnostics.isEmpty == false {
        for report in try reports(current) {
            #expect(Set(report.selectedTests) == [control, entry])
            #expect(report.diagnostics.contains { $0.message.contains("could not be parsed completely") })
        }
        return
    }
    let index = try #require(current.sources[key]?.units.firstIndex { $0.helperCallableName == "caller" })
    let caller = try #require(current.sources[key]?.units[index])
    if form == "interpolation" {
        #expect(caller.invocationNames == ["pass", "appendInterpolation"])
        #expect(caller.hasOnlyDirectSourceCalls != true)
    }
    if form == "keyPathSubscript" {
        #expect(caller.invocationNames?.contains("subscript") == true)
        #expect(caller.hasOnlyDirectSourceCalls != true)
    }
    let ignoresEdit = ordinaryBodies[form] != nil || privateMembers[form] != nil || plainMemberCases[form] != nil
    for report in try reports(current) {
        if ignoresEdit {
            #expect(report.selectedTests.isEmpty)
            #expect(report.ignoredChanges.contains(path))
        } else {
            #expect(report.selectedTests.contains(entry))
            #expect(!report.ignoredChanges.contains(path))
        }
        #expect(report.diagnostics.isEmpty)
    }
    var legacy = current
    if privateMembers[form] != nil {
        let provider = "UI:Support.swift"
        legacy.sources[provider]?.parserVersion = form.hasPrefix("nested") ? 37 : 35
        for index in legacy.sources[provider]!.units.indices {
            legacy.sources[provider]!.units[index].privateLocationDefaultScope = nil
        }
        legacy = try GraphArchive.decode(GraphArchive.encode(legacy))
        for report in try reports(legacy) { #expect(report.selectedTests.contains(entry)) }

        if form == "nestedPrivateInitializer" {
            var incomplete = legacy
            incomplete.sources[provider]?.units.removeAll { $0.kind == "type" }
            try incomplete.refreshLegacyComparisonSyntax(paths: [path], revision: head, root: repo.root)
            #expect(incomplete.sources[provider]?.units.allSatisfy { $0.privateLocationDefaultScope == nil } == true)
            for report in try reports(incomplete) { #expect(report.selectedTests.contains(entry)) }
        }

        var differentBlob = legacy
        differentBlob.sources[provider]?.sourceBlobIDs = ["different"]
        try differentBlob.refreshLegacyComparisonSyntax(paths: [path], revision: head, root: repo.root)
        #expect(differentBlob.sources[provider]?.units.allSatisfy { $0.privateLocationDefaultScope == nil } == true)
    }
    if ignoresEdit {
        let literalVersion = form == "returnedClosureDictionary" ? 46 : 45
        legacy.sources[key]?.parserVersion = plainMemberCases[form] != nil ? literalVersion : (form == "explicitReturn" ? 31 : 32)
        for i in legacy.sources[key]!.units.indices {
            legacy.sources[key]!.units[i].builderLocations = ["line": "legacy body"]
        }
        if form == "argumentClosureArray" { legacy.sources[key]?.units[index].callerLocations = ["line": "v45 closing parenthesis"] }
        try legacy.refreshLegacyComparisonSyntax(paths: [path], revision: head, root: repo.root)
        if form == "argumentClosureArray" { #expect(legacy.sources[key]?.units[index].callerLocations == caller.callerLocations) }
        if privateMembers[form] != nil {
            #expect(legacy.sources["UI:Support.swift"]?.units.map(\.privateLocationDefaultScope) ==
                    current.sources["UI:Support.swift"]?.units.map(\.privateLocationDefaultScope))
        }
        #expect(legacy.sources[key]?.units.map(\.builderLocations) == current.sources[key]?.units.map(\.builderLocations))
        for report in try reports(legacy) { #expect(report.selectedTests.isEmpty) }
        return
    }
    legacy.sources[key]?.parserVersion = form == "interpolation" ? 28 : 31
    legacy.sources[key]?.units[index].hasOnlyDirectSourceCalls = true
    legacy.sources[key]?.units[index].invocationNames = ["pass"]
    legacy.sources[key]?.units[index].callerLocations = [:]
    legacy = try GraphArchive.decode(GraphArchive.encode(legacy))
    for report in try reports(legacy) {
        #expect(report.selectedTests.contains(entry))
        #expect(report.diagnostics.contains { $0.code == "incomplete_caller_locations" })
    }
    try legacy.refreshLegacyComparisonSyntax(paths: [path], revision: head, root: repo.root)
    #expect(legacy.sources[key]?.units[index].callerLocations == caller.callerLocations)
    #expect(legacy.sources[key]?.units[index].invocationNames == caller.invocationNames)
    #expect(legacy.sources[key]?.units[index].hasOnlyDirectSourceCalls == caller.hasOnlyDirectSourceCalls)
    for report in try reports(legacy) {
        #expect(report.selectedTests.contains(entry))
        #expect(!report.diagnostics.contains { $0.code == "incomplete_caller_locations" })
    }
}

@Test func dictionaryClosureInsideMacroKeepsBuilderLocations() throws {
    func lineDigest(_ body: String) throws -> String {
        let source = "func caller() -> Int { #splice([0: {\n" + body + "\n}]) }"
        let snapshot = SwiftSourceSnapshot.parse(source, path: "Caller.swift", module: "App")
        let caller = try #require(snapshot.units.first { $0.helperCallableName == "caller" })
        return try #require(caller.builderLocations?["line"])
    }
    #expect(try lineDigest("1\n") != lineDigest("\n1"))
}

@Test func unrelatedInitializerCannotMakeAnOrdinaryMethodABuilder() {
    let path = "Caller.swift"
    let caller = SwiftSourceSnapshot.parse("struct Plain { func answer() -> Int { 2 } }", path: path, module: "App")
    let stamp = SwiftSourceSnapshot.parse("struct Stamp { init(line: Int = #line) {} }", path: "Stamp.swift", module: "App")
    let sources = ["App:" + path: caller, "App:Stamp.swift": stamp]
    let locations = ResultBuilderLocations(policy: .semantic, sources: [sources], modules: ["App"],
        incompleteInputs: false, touching: [path])
    #expect(caller.units.allSatisfy { locations.kinds[$0].isEmpty })
}

@Test(arguments: [false, true]) func unusedPrivateDefaultsDoNotAffectOtherCompiledCalls(sameTypeName: Bool) throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    let path = "Helpers.swift", test = "UI/Suite/testObserves()"
    let owner = sameTypeName ? "Stamp" : "Plain"
    let support = "private struct Stamp { init(line: Int = #line) {}; func answer() -> Int { identity(1) } }"
    let tests = "import XCTest\nfinal class Suite: XCTestCase { func testObserves() { XCTAssertEqual(caller(), 2) } }"
    let before = "func identity(_ x: Int) -> Int { x }\nprivate struct \(owner) { func answer() -> Int {\n    identity(2)\n\n} }\nfunc caller() -> Int { \(owner)().answer() }"
    let after = before.replacingOccurrences(of: "\n    identity(2)\n\n", with: "\n\n    identity(2)\n")
    func capture(_ text: String) throws -> XcodeTestGraph {
        var graph = try boundaryGraph([path: text, "Support.swift": support, "Tests.swift": tests], tests: [test], root: repo.root)
        graph.mappings = nil
        return graph
    }
    let previous = try capture(before), current = try capture(after)
    let report = XcodeFineSelector.select(current: current, previous: previous, changes: [.init(path: path)], baseRevision: "base")
    #expect(report.selectedTests.isEmpty)
    #expect(report.ignoredChanges.contains(path))
    #expect(report.diagnostics.isEmpty)
}

@Test func privateLocationDefaultsStayWithTheirOwnerAndNestedTypes() throws {
    let path = "Helpers.swift"
    let text = """
        #if !OTHER
        @resultBuilder private struct Stamp {
            @inline(__always) static func buildExpression(_ x: Int, line: Int = #line) -> Int { line }
            static func buildBlock(_ x: Int) -> Int { x }
            struct Nested { func inside() -> Int { buildExpression(1) } }
        }
        #endif
        struct Other { func outside() -> Int { 2 } }
        """
    let file = SwiftSourceSnapshot.parse(text, path: path, module: "App")
    let otherFile = SwiftSourceSnapshot.parse("struct Stamp { func elsewhere() -> Int { 2 } }", path: "Other.swift", module: "App")
    let otherModule = SwiftSourceSnapshot.parse("struct Stamp { func elsewhere() -> Int { 2 } }", path: path, module: "Other")
    let sources = ["App:Helpers.swift": file, "App:Other.swift": otherFile, "Other:Helpers.swift": otherModule]
    let locations = ResultBuilderLocations(policy: .semantic, sources: [sources], modules: ["App", "Other"],
        incompleteInputs: false, touching: [path])
    #expect(file.units.compactMap(\.privateLocationDefaultScope) == ["Stamp"])
    let inside = try #require(file.units.first { $0.helperCallableName == "inside" })
    #expect(locations.kinds[inside] == ["line"])
    let outside = try #require(file.units.first { $0.helperCallableName == "outside" })
    #expect(locations.kinds[outside].isEmpty)
    #expect((otherFile.units + otherModule.units).allSatisfy { locations.kinds[$0].isEmpty })
}

@Test func nestedLocationDefaultsRespectLexicalCallersAndEscapes() throws {
    let source = """
        private enum Namespace {
            #if !OTHER
            struct Stamp { init(line: Int = #line) {} }
            #endif
            struct Payload: Equatable {}
            struct Sibling { func inside() { _ = Stamp() } }
        }
        struct Plain { func outside() {} }
        """
    let file = SwiftSourceSnapshot.parse(source, path: "Defaults.swift", module: "App")
    let provider = try #require(file.units.first { $0.locationDefaultKinds == ["line"] })
    #expect(provider.privateLocationDefaultScope == "Namespace")
    var kinds = ScopedLocationKinds()
    kinds.include(["line"], owner: provider.privateDefaultOwner)
    let inside = try #require(file.units.first { $0.helperCallableName == "inside" })
    let outside = try #require(file.units.first { $0.helperCallableName == "outside" })
    #expect(kinds[inside] == ["line"])
    #expect(kinds[outside].isEmpty)

    let escaped = source + "\nextension Namespace { static func make() -> Stamp { .init() } }"
    let extended = SwiftSourceSnapshot.parse(escaped, path: "Defaults.swift", module: "App")
    let used = try #require(extended.units.first { $0.locationDefaultKinds == ["line"] })
    #expect(used.privateDefaultOwner == nil)

    // An associated type can take its witness from the enclosing type by name.
    let witness = """
        struct Outer: ImportedProtocol { fileprivate struct Member { init(line: Int = #line) {} } }
        """
    let conforming = SwiftSourceSnapshot.parse(witness, path: "Witness.swift", module: "App")
    let member = try #require(conforming.units.first { $0.locationDefaultKinds == ["line"] })
    #expect(member.privateDefaultOwner == nil)
}

@Test(arguments: ["class", "nestedActor", "nestedClass"])
func objcDefaultsRemainVisibleToDynamicMemberLookup(form: String) throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    let path = "Helpers.swift", entry = "UI/Suite/testCaller()"
    let method = "@objc func stamped(_ value: Int = #line) -> Int { value }"
    let declaration: String
    switch form {
    case "nestedActor":
        declaration = "private struct Stamp { actor Inner { @objc nonisolated func stamped(_ value: Int = #line) -> Int { value } } }"
    case "nestedClass": declaration = "private struct Stamp { final class Inner { \(method) } }"
    default: declaration = "private final class Stamp { \(method) }"
    }
    let before = """
        import Foundation
        \(declaration)
        func caller(_ value: AnyObject) -> Int {
            return value.stamped?() ?? 0

        }
        """
    let after = before.replacingOccurrences(of: "    return value.stamped?() ?? 0\n\n", with: "\n    return value.stamped?() ?? 0\n")
    // Swift binds the default from stamped(_:), then Objective-C dispatches
    // its selector to a receiver that returns the supplied caller line.
    let tests = """
        import XCTest
        final class Receiver: NSObject { @objc(stamped:) func echo(_ line: Int) -> Int { line } }
        final class Suite: XCTestCase { func testCaller() { XCTAssertEqual(caller(Receiver()), 4) } }
        """
    try repo.write(path, before)
    try repo.write("Tests.swift", tests)
    let base = try repo.commit()
    try repo.write(path, after)
    let head = try repo.commit()
    func capture(_ text: String) throws -> XcodeTestGraph {
        var graph = try boundaryGraph([path: text, "Tests.swift": tests], tests: [entry], root: repo.root)
        graph.mappings = nil
        return graph
    }
    let previous = try capture(before), current = try capture(after)
    let file = try #require(current.sources["UI:" + path])
    let provider = try #require(file.units.first { $0.locationDefaultNames?["stamped"] != nil })
    #expect(provider.privateDefaultOwner == nil)
    // Older file-wide fields cannot establish ownership for a particular default.
    var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(file)) as? [String: Any])
    json["parserVersion"] = form == "class" ? 36 : 37
    json["unreferencedPrivateTypes"] = ["Stamp"]
    json["privateLocationDefaultOwners"] = ["Stamp"]
    let archived = try JSONDecoder().decode(SwiftSourceSnapshot.self, from: JSONSerialization.data(withJSONObject: json))
    #expect(archived.units.allSatisfy { $0.privateLocationDefaultScope == nil })
    var legacy = current
    legacy.sources["UI:" + path] = archived
    let changes = try GitChanges.readComparison(base: base, head: head, at: repo.root)
    for graph in [current, legacy] {
        let source = try XcodeHeadOnlySources.read(current: graph, changes: changes, base: base, root: repo.root, mappingPath: "mapping.json")
        #expect(XcodeFineSelector.select(current: graph, previous: previous, changes: changes, baseRevision: base).selectedTests == [entry])
        #expect(XcodeHeadOnlySelector.select(current: graph, source: source, changes: changes, baseRevision: base).selectedTests == [entry])
    }
}

@Test(arguments: ["function", "closure", "nestedClosure", "nestedGetterClosure", "nestedSetterClosure", "nestedBindingClosure",
                  "attributedSetter", "extensionMemberWitness", "extensionWitness", "aliasExtensionWitness", "arrayBuilderArgument", "returnedNestedBuilder", "dictionaryNestedBuilder", "explicitLiteralInitializer", "groupedArgument", "builderExpressionClosure", "callableStep", "constructorStep", "privateConstructorStep", "conditionalReturn", "witness", "explicitGetWitness", "localWitness", "nestedLocalWitness", "localAttribute", "binary", "implicitBinary", "macro"])
func implicitResultBuilderLocationsSelectTheirTest(form: String) throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    let path = "Helpers.swift", key = "UI:" + path
    var support = """
        @resultBuilder enum LineBuilder {
            @_transparent static func buildExpression(_ value: Int, line: Int = #line) -> Int { line }
            @_transparent static func buildBlock(_ value: Int) -> Int { value }
        }
        func evaluate(@LineBuilder _ body: () -> Int) -> Int { body() }
        protocol Reading { @LineBuilder var value: Int { get } }
        """
    let library = FileManager.default.temporaryDirectory.appendingPathComponent("builder-kit-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: library) }
    var compilerArguments: [String] = [], linkArguments: [String] = []
    let helperSource: String
    switch form {
    case "macro":
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        let plugin = try macroPlugin(expansion: "@_transparent static func buildExpression(_ value: Int, line: Int = #line) -> Int { line }", root: library)
        compilerArguments = ["-load-plugin-executable", plugin]
        support = """
            @attached(member, names: named(buildExpression))
            macro addBuilderStep() = #externalMacro(module: "ReviewMacros", type: "MakeBindings")
            @resultBuilder @addBuilderStep enum LineBuilder {
                @_transparent static func buildBlock(_ value: Int) -> Int { value }
            }
            """
        helperSource = "@LineBuilder func caller() -> Int {\n    1\n}"
    case "binary", "implicitBinary":
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        let source = library.appendingPathComponent("Builder.swift")
        try support.replacingOccurrences(of: "enum LineBuilder", with: "public enum LineBuilder")
            .replacingOccurrences(of: "static func", with: "public static func")
            .write(to: source, atomically: true, encoding: .utf8)
        _ = try CommandRunner.run("xcrun", ["swiftc", "-parse-as-library", "-emit-module", "-emit-library",
            "-static", "-module-name", "BuilderKit", "Builder.swift"], at: library)
        compilerArguments = ["-I", library.path]
        linkArguments = [library.appendingPathComponent("libBuilderKit.a").path]
        support = ""
        let imported: String
        if form == "implicitBinary" {
            compilerArguments += ["-Xfrontend", "-import-module", "-Xfrontend", "BuilderKit"]
            imported = ""
        } else {
            imported = "import BuilderKit\n"
        }
        helperSource = imported + "@LineBuilder func caller() -> Int {\n    1\n}"
    case "constructorStep", "privateConstructorStep":
        // The String overload enables buildExpression. For integer literals,
        // Swift resolves the same name to an initializer through the type alias.
        let access = form == "privateConstructorStep" ? "private " : ""
        support = """
        \(access)struct Step {
            let line: Int
            init(_ value: Int, line: Int = #line) { self.line = line }
        }
        \(access)protocol Expressions {}
        extension Expressions { static func buildExpression(_ text: String) -> Step { Step(0) } }
        @resultBuilder \(access)enum LineBuilder: Expressions {
            typealias buildExpression = Step
            static func buildBlock(_ step: Step) -> Int { step.line }
        }
        """
        let caller = "@LineBuilder func caller() -> Int {\n    1\n}"
        if form == "privateConstructorStep" {
            helperSource = support + "\n" + caller
            support = ""
        } else {
            helperSource = caller
        }
    case "callableStep":
        support = """
        struct Step { @_transparent func callAsFunction(_ value: Int, line: Int = #line) -> Int { line } }
        @resultBuilder enum LineBuilder {
            static let buildExpression = Step()
            static func buildExpression(_ text: String) -> Int { 0 }
            static func buildBlock(_ value: Int) -> Int { value }
        }
        """
        helperSource = "@LineBuilder func caller() -> Int {\n    1\n}"
    case "conditionalReturn":
        helperSource = "@LineBuilder func caller() -> Int {\n#if NEVER_DEFINED\nreturn 0\n#endif\n    1\n}"
    case "nestedClosure":
        helperSource = "struct Plain { func value() -> Int { return evaluate {\n    1\n} } }\nfunc caller() -> Int { Plain().value() }"
    case "nestedGetterClosure":
        helperSource = "struct Plain { var value: Int { get { return evaluate {\n    1\n} } } }\nfunc caller() -> Int { Plain().value }"
    case "groupedArgument":
        helperSource = "func caller() -> Int { evaluate(({\n    1\n})) }"
    case "builderExpressionClosure":
        support += "\n@resultBuilder enum Outer { static func buildExpression(@LineBuilder _ f: () -> Int) -> Int { f() }; static func buildBlock(_ x: Int) -> Int { x } }"
        helperSource = "@Outer func caller() -> Int {\n    {\n    1\n    }\n}"
    case "nestedSetterClosure":
        helperSource = "struct Plain { var storage = 0; var value: Int { get { storage } set { storage = evaluate {\n    1\n} } } }\nfunc caller() -> Int { var p = Plain(); p.value = 2; return p.value }"
    case "nestedBindingClosure":
        helperSource = "func caller() -> Int { let f: () -> Int = { evaluate {\n    1\n} }; return f() }"
    case "attributedSetter":
        support += "\n@resultBuilder enum SetterBuilder { static func buildExpression(_ x: Int, line: Int = #line) -> Int { line }; static func buildBlock(_ x: Int) { saved = x } }; var saved = 0"
        helperSource = "struct Plain { var value: Int { get { saved } @SetterBuilder set {\n    1\n} } }\nfunc caller() -> Int { var p = Plain(); p.value = 2; return p.value }"
    case "explicitLiteralInitializer":
        helperSource = closureLiteralBucket + "\nfunc caller() -> Int { Bucket(arrayLiteral: {\n    1\n}).value }"
    case "returnedNestedBuilder":
        helperSource = "func caller() -> Int { callbacks()[0]() }; private func callbacks() -> [() -> Int] { return [{ evaluate {\n    1\n} }] }"
    case "dictionaryNestedBuilder":
        helperSource = "func caller() -> Int { callbacks()[0]!() }; private func callbacks() -> [Int: () -> Int] { return [0: { evaluate {\n    1\n} }] }"
    case "arrayBuilderArgument":
        helperSource = "func caller() -> Int { let values: [Int] = [evaluate {\n    1\n}]; return values[0] }"
    case "aliasExtensionWitness":
        helperSource = "private struct Reader { var value: Int {\n    1\n} }; private typealias Alias = Reader\nextension Alias: Reading {}\nfunc caller() -> Int { Reader().value }"
    case "extensionMemberWitness":
        helperSource = "private struct Reader {}; extension Reader: Reading {}; extension Reader { var value: Int {\n    1\n} }; func caller() -> Int { Reader().value }"
    case "extensionWitness":
        helperSource = "private struct Reader { var value: Int {\n    1\n} }\nextension Reader: Reading {}\nfunc caller() -> Int { Reader().value }"
    case "explicitGetWitness":
        helperSource = "struct Reader: Reading { var value: Int { get {\n    1\n} } }\nfunc caller() -> Int { Reader().value }"
    case "localWitness":
        helperSource = "func caller() -> Int { struct Reader: Reading { var value: Int {\n    1\n} }; return Reader().value }"
    case "nestedLocalWitness":
        helperSource = "func caller() -> Int { struct Outer { struct Reader: Reading { var value: Int {\n    1\n} } }; return Outer.Reader().value }"
    case "localAttribute":
        helperSource = "func caller() -> Int { struct Reader { @LineBuilder func read() -> Int {\n    1\n} }; return Reader().read() }"
    case "function": helperSource = "@LineBuilder func caller() -> Int {\n    1\n}"
    case "closure": helperSource = "func caller() -> Int { evaluate {\n    1\n} }"
    default: helperSource = "struct Reader: Reading { var value: Int {\n    1\n} }\nfunc caller() -> Int { Reader().value }"
    }
    // Move only the builder expression. Callers and enclosing source bounds stay fixed.
    let before = helperSource.replacingOccurrences(of: "    1\n", with: "    1\n\n")
    let after = helperSource.replacingOccurrences(of: "    1\n", with: "\n    1\n")
    let entry = "UI/Suite/observes()", control = "UI/Control/unrelated()"
    let expected = try #require(before.components(separatedBy: "\n").firstIndex(of: "    1")) + 1
    let tests = "import Testing\nstruct Suite { @Test func observes() { #expect(caller() == \(expected)) } }\nstruct Control { @Test func unrelated() {} }"
    try repo.write("Support.swift", support)
    try repo.write("Tests.swift", tests)
    try repo.write(path, before)
    let base = try repo.commit()
    try repo.write(path, after)
    let head = try repo.commit()
    let compiler = try CommandRunner.run("xcrun", ["--find", "swiftc"], at: repo.root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let plugins = URL(fileURLWithPath: compiler).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lib/swift/host/plugins/testing")
    func capture(_ text: String) throws -> XcodeTestGraph {
        var graph = try boundaryGraph([path: text, "Support.swift": support, "Tests.swift": tests], tests: [entry, control],
            root: repo.root, compilerArguments: ["-plugin-path", plugins.path] + compilerArguments, compiler: compiler, linkArguments: linkArguments)
        graph.mappings = nil
        return graph
    }
    let old = try capture(before), current = try capture(after)
    let changes = try GitChanges.readComparison(base: base, head: head, at: repo.root)
    func reports(_ baseGraph: XcodeTestGraph, _ headGraph: XcodeTestGraph) throws -> [ImpactReport] {
        let source = try XcodeHeadOnlySources.read(current: headGraph, changes: changes, base: base, root: repo.root, mappingPath: "mapping.json")
        return [XcodeFineSelector.select(current: headGraph, previous: baseGraph, changes: changes, baseRevision: base),
                XcodeHeadOnlySelector.select(current: headGraph, source: source, changes: changes, baseRevision: base)]
    }
    for report in try reports(old, current) {
        #expect(report.selectedTests.contains(entry))
        #expect(!report.ignoredChanges.contains(path))
    }
    if form == "implicitBinary" {
        var savedBase = old, savedHead = current
        savedBase.dependencies?.compilerImplicitImports = nil
        savedHead.dependencies?.compilerImplicitImports = nil
        for report in try reports(savedBase, savedHead) {
            #expect(report.selectedTests.contains(entry))
            #expect(!report.ignoredChanges.contains(path))
        }
    }
    var diagnostic = current, previousDiagnostic = old
    diagnostic.mappings = UIFeatureMappings(features: [])
    diagnostic.mappings?.sourceLocationPolicy = .diagnosticLineColumn
    previousDiagnostic.mappings = diagnostic.mappings
    let diagnosticSource = XcodeHeadOnlySources(base: old.sources, mappings: diagnostic.mappings)
    #expect(XcodeFineSelector.select(current: diagnostic, previous: previousDiagnostic, changes: changes, baseRevision: base).selectedTests.isEmpty)
    #expect(XcodeHeadOnlySelector.select(current: diagnostic, source: diagnosticSource, changes: changes, baseRevision: base).selectedTests.isEmpty)

    var legacy = current
    for i in legacy.sources[key]!.units.indices { legacy.sources[key]!.units[i].builderLocations = nil }
    for version in [SwiftSourceSnapshot.currentParserVersion, 30, 29] {
        legacy.sources[key]?.parserVersion = version
        for report in try reports(old, legacy) {
            #expect(report.selectedTests.contains(entry))
            #expect(report.diagnostics.contains { $0.code == "incomplete_caller_locations" })
        }
    }
    try legacy.refreshLegacyComparisonSyntax(paths: [path], revision: head, root: repo.root)
    for report in try reports(old, legacy) {
        #expect(report.selectedTests.contains(entry))
        #expect(!report.diagnostics.contains { $0.code == "incomplete_caller_locations" })
    }
    if form == "closure" {
        // Another changed file removes the builder's only location default at
        // head. A scope containing only the caller still needs base evidence.
        support = support.replacingOccurrences(of: "line: Int = #line", with: "line: Int = 0")
        try repo.write("Support.swift", support)
        let next = try repo.commit()
        let graph = try capture(after)
        let scoped = try XcodeHeadOnlySelector.scopedReports(current: graph, requests: .init(scopes: [.init(name: "caller", paths: [path])]),
            changes: GitChanges.readComparison(base: base, head: next, at: repo.root), baseRevision: base, headRevision: next,
            root: repo.root, mappingPath: "mapping.json", documentation: [], buildEvidenceFailure: nil)
        #expect(scoped.first?.report.selectedTests.contains(entry) == true)
    }
}

@Test func versionedPackageManifestsAreTrackedAsBuildInputs() throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    try FileManager.default.createDirectory(at: repo.root.appendingPathComponent("Nested"), withIntermediateDirectories: true)
    let manifests: Set<String> = ["Package.swift", "Nested/Package.swift", "Nested/Package@swift-6.0.swift"]
    let implementations = ["Nested/PackageTools.swift", "Notes.swift"]
    let paths = manifests.union(implementations)
    for path in paths { try repo.write(path, "// base") }
    let base = try repo.commit()
    for path in paths { try repo.write(path, "// head") }
    let head = try repo.commit()
    let evidence = try HeadOnlyRuntimeSourceEvidence.read(head: head, root: repo.root, cache: XcodeBaseSourceCache(root: repo.root, base: base))
    #expect(evidence.buildInputPaths == manifests)
    let inputs = try XcodeBuildEvidence.repositoryInputFiles(root: repo.root, derived: repo.root.appendingPathComponent("DerivedData"))
    #expect(Set(inputs.keys) == manifests)
}

@Test(arguments: ["@Test", "@`Test`", "@Testing /* module */ .Test"])
func equivalentTestSpellingsSelectTheEditedBody(attribute: String) throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    let path = "Cases.swift", key = "UI:" + path
    let entry = "UI/Suite/observes()", control = "UI/Control/unrelated()"
    let before = "import Testing\nstruct Suite { \(attribute) func observes() { let _ = false } }\nstruct Control { @Test func unrelated() {} }"
    let after = before.replacingOccurrences(of: "false", with: "true")
    try repo.write(path, after)
    let head = try repo.commit()
    let compiler = try CommandRunner.run("xcrun", ["--find", "swiftc"], at: repo.root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let plugins = URL(fileURLWithPath: compiler).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("lib/swift/host/plugins/testing")
    let fresh = try boundaryGraph([path: after], tests: [entry, control], root: repo.root, compilerArguments: ["-plugin-path", plugins.path], compiler: compiler)
    func selected(_ graph: XcodeTestGraph) -> [String] {
        XcodeHeadOnlySelector.select(current: graph, source: .init(base: [key: .parse(before, path: path, module: "UI")]),
                                     changes: [.init(path: path)], baseRevision: "base").selectedTests
    }
    #expect(selected(fresh) == [entry])
    if attribute != "@Test" {
        var legacy = fresh
        var file = try #require(legacy.sources[key])
        let index = try #require(file.units.firstIndex { $0.helperCallableName == "observes" })
        file.parserVersion = 27
        file.units[index].swiftTestingBodyCandidate = nil
        file.units[index].swiftTestingRegistrationDeclaration = nil
        legacy.sources[key] = file
        legacy = try GraphArchive.decode(GraphArchive.encode(legacy))
        #expect(Set(selected(legacy)) == [control, entry])
        try legacy.refreshLegacyComparisonSyntax(paths: [path], revision: head, root: repo.root)
        #expect(selected(legacy) == [entry])
    }
}

@Test(arguments: ["current", "legacy-parser", "missing-head", "archive-substitution"])
func headSyntaxReuseAuthenticatesFullGitDiffAndParser(scenario: String) throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    let helper = "import XCTest\nextension XCUIElement { func waiting() -> Bool { exists } }"
    let caller = "import XCTest\nfunc call(_ element: XCUIElement) { _ = element.waiting() }\nfunc commit() -> String { \"$Format:%H$\" }"
    let old = ["Helper.swift": helper, "Caller.swift": caller, "Changed.swift": caller]
    for (path, text) in old { try repo.write(path, text) }
    if scenario == "archive-substitution" { try repo.write(".gitattributes", "Caller.swift export-subst\n") }
    let base = try repo.commit()
    var headFiles = old
    headFiles["Helper.swift"] = helper.replacingOccurrences(of: "exists", with: "isHittable")
    headFiles["Changed.swift"] = "func call() {}"
    for (path, text) in headFiles { try repo.write(path, text) }
    // A non-Swift edit forbids runtime isolation, but does not change the
    // source-only parse of an independently authenticated identical file.
    try repo.write("Config.xcconfig", "changed settings")
    let head = try repo.commit()
    if scenario == "archive-substitution" {
        let exported = repo.root.appendingPathComponent("exported")
        try GitChanges.export(base: head, from: repo.root, into: exported)
        headFiles["Caller.swift"] = try String(contentsOf: exported.appendingPathComponent("Caller.swift"), encoding: .utf8)
        #expect(headFiles["Caller.swift"]?.contains(head) == true)
        #expect(headFiles["Caller.swift"] != old["Caller.swift"])
    }
    var current = XcodeTestGraph(targets: [], tests: [])
    current.sources = Dictionary(uniqueKeysWithValues: headFiles.map { path, text in
        ("UI:" + path, SwiftSourceSnapshot.parse(text, path: path, module: "UI"))
    })
    if scenario == "legacy-parser" { current.sources["UI:Caller.swift"]?.parserVersion = nil }
    current.buildArtifact = .init(revision: scenario == "missing-head" ? "missing" : head, context: [:], toolchain: "fixture", buildLogDigest: "log", buildSettingsDigest: "settings", productsDirectory: repo.root.path, xctestrun: "fixture", products: [:])
    let cache = try XcodeBaseSourceCache(root: repo.root, base: base)
    let changes = [FileChange(path: "Helper.swift")]
    let result = try XcodeHeadOnlySources.read(current: current, changes: changes, base: base, root: repo.root, mappingPath: "mapping.json", cache: cache)
    let reference = try uncachedHeadOnlySources(current: current, changes: changes, base: base, root: repo.root, mappingPath: "mapping.json")
    #expect(cache.counts.headSyntaxReuse == (scenario == "current" ? 1 : 0))
    #expect(cache.counts.parses == (scenario == "current" ? 2 : 3))
    for key in result.base.keys {
        #expect(result.base[key]?.units.map(\.fingerprint) == reference.base[key]?.units.map(\.fingerprint))
    }
    #expect(result.base["UI:Changed.swift"]?.units.map(\.fingerprint) != current.sources["UI:Changed.swift"]?.units.map(\.fingerprint))
}

@Test func baseSourceCachePinsRevisionModuleAndLogicalPath() throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    let text = "func location() -> String { #fileID }"
    try repo.write("One.swift", text); try repo.write("Two.swift", text); try repo.write("Late.swift", text)
    let base = try repo.commit()
    let cache = try XcodeBaseSourceCache(root: repo.root, base: "HEAD")
    let one = try #require(try cache.snapshot(path: "One.swift", module: "One"))
    let two = try #require(try cache.snapshot(path: "One.swift", module: "Two"))
    let moved = try #require(try cache.snapshot(path: "Two.swift", module: "One"))
    let unowned = try #require(try cache.snapshot(path: "One.swift", module: ""))
    #expect(one.units.map(\.key) != two.units.map(\.key))
    #expect(one.units.map(\.region.path) != moved.units.map(\.region.path))
    #expect(one.units.map(\.key) != unowned.units.map(\.key))
    #expect(cache.counts.blobReads == 2)
    #expect(cache.counts.parses == 4)
    try repo.write("One.swift", "struct Changed {}")
    try repo.write("Late.swift", "struct Changed {}")
    let head = try repo.commit()
    // Even a not-yet-read path is pinned to the initial commit.
    #expect(try cache.snapshot(path: "Late.swift", module: "One")?.units.map(\.fingerprint) == SwiftSourceSnapshot.parse(text, path: "Late.swift", module: "One").units.map(\.fingerprint))
    _ = try cache.snapshot(path: "One.swift", module: "One")
    #expect(cache.counts.parseHits == 1)
    let fresh = try XcodeBaseSourceCache(root: repo.root, base: "HEAD")
    #expect(try fresh.snapshot(path: "One.swift", module: "One")?.units.map(\.fingerprint) != one.units.map(\.fingerprint))
    #expect(throws: (any Error).self) { try cache.validate(root: repo.root, base: head) }
    #expect(throws: (any Error).self) { try cache.validate(root: repo.root.appendingPathComponent("other"), base: "HEAD") }
    // A stacked branch's merge base, not its newer base tip, owns the cache.
    _ = try repo.git(["checkout", "-qb", "stack", base])
    try repo.write("Stack.swift", "struct Stack {}")
    let stack = try repo.commit()
    let comparison = try RevisionComparison(base: head, head: stack, mergeBase: true, root: repo.root)
    #expect(comparison.base == base)
    let merged = try XcodeBaseSourceCache(root: repo.root, base: comparison.base)
    #expect(try merged.snapshot(path: "One.swift", module: "One")?.units.map(\.fingerprint) == one.units.map(\.fingerprint))
}

@Test(arguments: ["valid", "invalid-mapping", "missing-source", "invalid-utf8", "unowned-read-failure", "missing-revision"])
func baseSourceCachePreservesIndependentEvidence(scenario: String) throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    let helper = "import XCTest\nextension XCUIElement { func waiting() -> Bool { exists } }"
    let caller = "import XCTest\nfunc oldCaller(_ element: XCUIElement) { _ = element.waiting() }"
    let files = ["Helper.swift": helper, "Caller.swift": caller, "Unowned.swift": caller,
                 "Deleted.swift": "struct Deleted {}", "Old.swift": "func moved() -> String { #fileID }"]
    for (path, text) in files { try repo.write(path, text) }
    if scenario == "invalid-utf8" { try Data([0xff]).write(to: repo.root.appendingPathComponent("Caller.swift")) }
    if scenario == "unowned-read-failure" { try Data([0xff]).write(to: repo.root.appendingPathComponent("Unowned.swift")) }
    if scenario == "missing-source" { try FileManager.default.removeItem(at: repo.root.appendingPathComponent("Caller.swift")) }
    try repo.write("mapping.json", scenario == "invalid-mapping" ? "{" : "{\"version\":1,\"features\":[]}")
    let revision = try repo.commit()
    let base = scenario == "missing-revision" ? "unavailable" : revision
    var current = XcodeTestGraph(targets: [.init(name: "UI", productType: "com.apple.product-type.bundle.ui-testing", sourceFiles: ["Helper.swift", "Caller.swift", "Added.swift", "New.swift"])], tests: ["UI/Tests/testOne()"])
    current.mappings = UIFeatureMappings(features: [.init(name: "changed", sources: ["Helper.swift"], tests: current.tests)])
    current.sources = [
        "UI:Helper.swift": .parse(helper.replacingOccurrences(of: "exists", with: "isHittable"), path: "Helper.swift", module: "UI"),
        "UI:Caller.swift": .parse("func oldCaller() {}", path: "Caller.swift", module: "UI"),
        "Other:Caller.swift": .parse("func oldCaller() {}", path: "Caller.swift", module: "Other"),
        "UI:Added.swift": .parse("struct Added {}", path: "Added.swift", module: "UI"),
        "UI:New.swift": .parse(files["Old.swift"]!, path: "New.swift", module: "UI")
    ]
    #expect(current.sources["UI:Helper.swift"]!.units.contains { $0.sdkTestHelper != nil })
    var move = FileChange(path: "New.swift"); move.previousPath = "Old.swift"; move.isPureMove = true
    let all = [FileChange(path: "Helper.swift"), .init(path: "Caller.swift"), .init(path: "Added.swift"), .init(path: "Deleted.swift"), .init(path: "mapping.json"), move]
    let cache = try XcodeBaseSourceCache(root: repo.root, base: base)
    let queries: [[FileChange]] = [all, [.init(path: "Helper.swift")], [], [.init(path: "Helper.swift"), move], [.init(path: "mapping.json")]]
    var initial: XcodeBaseSourceCache.Counts?
    for changes in queries {
        let cached = try XcodeHeadOnlySources.read(current: current, changes: changes, base: base, root: repo.root, mappingPath: "mapping.json", cache: cache)
        let original = try uncachedHeadOnlySources(current: current, changes: changes, base: base, root: repo.root, mappingPath: "mapping.json")
        #expect(cached.diagnostics == original.diagnostics)
        #expect(Set(cached.base.keys) == Set(original.base.keys))
        #expect(Set(cached.unownedBaseSources.keys) == Set(original.unownedBaseSources.keys))
        for key in cached.base.keys {
            #expect(cached.base[key]?.units.map(\.fingerprint) == original.base[key]?.units.map(\.fingerprint))
        }
        let report = XcodeHeadOnlySelector.select(current: current, source: cached, changes: changes, baseRevision: base)
        let reference = XcodeHeadOnlySelector.select(current: current, source: original, changes: changes, baseRevision: base)
        #expect(report.selectedTests == reference.selectedTests)
        #expect(try diagnosticJSON(report) == diagnosticJSON(reference))
        if let initial {
            #expect(cache.counts.blobReads == initial.blobReads)
            #expect(cache.counts.parses == initial.parses)
            #expect(cache.counts.treeReads == initial.treeReads)
        } else { initial = cache.counts }
        if changes.count == 1 && changes[0].path == "Helper.swift" && scenario == "valid" {
            #expect(cached.diagnostics.isEmpty)
            #expect(cached.base["UI:Added.swift"] == nil)
            #expect(cached.unownedBaseSources["Unowned.swift"] != nil)
            #expect(cached.base["UI:Caller.swift"]?.units.map(\.fingerprint) != current.sources["UI:Caller.swift"]?.units.map(\.fingerprint))
        }
    }
}

@Test func removedFunctionAuditsHistoricalCallersOutsideTheRequestedScope() throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    try repo.write("Helper.swift", "func removed() {}")
    try repo.write("Caller.swift", "func caller() { removed() }")
    let base = try repo.commit()
    var current = XcodeTestGraph(targets: [], tests: [])
    current.sources = [
        "UI:Helper.swift": .parse("", path: "Helper.swift", module: "UI"),
        "UI:Caller.swift": .parse("func caller() {}", path: "Caller.swift", module: "UI")
    ]
    let source = try XcodeHeadOnlySources.read(current: current, changes: [.init(path: "Helper.swift")],
        base: base, root: repo.root, mappingPath: ".swift-test-selection.json")
    let oldCaller = try #require(source.base["UI:Caller.swift"])
    #expect(oldCaller.identifierNames?.contains("removed") == true)
}

@Test(arguments: [1, 2])
func ambiguousFunctionsUseBaseCallersOutsideTheScope(headAlternatives: Int) throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    let before = "#if DEBUG\nfunc helper() { print(1) }\n#else\nfunc helper() { print(2) }\n#endif"
    let after = headAlternatives == 1 ? "func helper() { print(1) }" : before.replacingOccurrences(of: "print(2)", with: "print(3)")
    try repo.write("Helper.swift", before)
    try repo.write("Caller.swift", "func original() { helper() }\nfunc added() {}")
    let base = try repo.commit()
    var current = XcodeTestGraph(targets: [], tests: [])
    current.sources = [
        "UI:Helper.swift": .parse(after, path: "Helper.swift", module: "UI"),
        "UI:Caller.swift": .parse("func original() {}\nfunc added() { helper() }", path: "Caller.swift", module: "UI")
    ]
    let changes = [FileChange(path: "Helper.swift")]
    let source = try XcodeHeadOnlySources.read(current: current, changes: changes, base: base, root: repo.root, mappingPath: "mapping.json")
    let report = XcodeHeadOnlySelector.select(current: current, source: source, changes: changes, baseRevision: base)
    let ambiguous = try #require(report.headOnlyDeclarationChanges?.first { $0.change == "ambiguous" && $0.key.contains("helper") })
    let lines = ambiguous.historicalReferences.filter { $0.sourceKey == "UI:Caller.swift" }.flatMap(\.callerLines)
    #expect(Set(lines) == [1])
}

@Test func unchangedConditionalAlternativesKeepBaseReadsScoped() throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    let before = "#if DEBUG\nfunc helper() { print(1) }\n#else\nfunc helper() { print(2) }\n#endif\nfunc touched() {}"
    try repo.write("Conditional.swift", before)
    try repo.write("Unowned.swift", "func unrelated() {}")
    let base = try repo.commit()
    var current = XcodeTestGraph(targets: [], tests: [])
    let after = before.replacingOccurrences(of: "touched() {}", with: "touched() { print(3) }")
    current.sources["UI:Conditional.swift"] = .parse(after, path: "Conditional.swift", module: "UI")
    let changes = [FileChange(path: "Conditional.swift")]
    let cache = try XcodeBaseSourceCache(root: repo.root, base: base)
    let source = try XcodeHeadOnlySources.read(current: current, changes: changes, base: base, root: repo.root, mappingPath: "mapping.json", cache: cache)
    #expect(cache.counts.parses == 1)
    #expect(cache.counts.treeReads == 0)
    let report = XcodeHeadOnlySelector.select(current: current, source: source, changes: changes, baseRevision: base)
    #expect(report.headOnlyDeclarationChanges?.isEmpty ?? true)
}

@Test func exchangingConditionalBodiesSelectsTheirCompiledCaller() throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    func feature(first: Int, second: Int) -> String {
        """
        #if DEBUG
        #if ALTERNATE
        func reading() -> Int { 0 }
        #elseif TEST
        func reading() -> Int { \(first) }
        #else
        func reading() -> Int { \(second) }
        #endif
        #endif
        """
    }
    let caller = "import XCTest\nfinal class Cases: XCTestCase {\n    func testReading() { XCTAssertEqual(reading(), 1) }\n}"
    try repo.write("Feature.swift", feature(first: 1, second: 2))
    try repo.write("Tests.swift", caller)
    let base = try repo.commit()
    let entry = "UI/Cases/testReading()"
    let current = try boundaryGraph(["Feature.swift": feature(first: 2, second: 1), "Tests.swift": caller],
        tests: [entry], root: repo.root, compilerArguments: ["-D", "DEBUG", "-D", "TEST"])
    let changes = [FileChange(path: "Feature.swift")]
    let cache = try XcodeBaseSourceCache(root: repo.root, base: base)
    let source = try XcodeHeadOnlySources.read(current: current, changes: changes, base: base,
        root: repo.root, mappingPath: "mapping.json", cache: cache)
    #expect(cache.counts.treeReads == 1)
    let report = XcodeHeadOnlySelector.select(current: current, source: source, changes: changes, baseRevision: base)
    #expect(report.selectedTests == [entry])
    #expect(report.headOnlyDeclarationChanges?.contains { $0.change == "ambiguous" && $0.key.contains("reading") } == true)
}

@Test func legacyConditionalSnapshotsSelectWhenAnOverloadBecomesInactive() throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    let overload = "func choose(_ value: Int) -> Int { 1 }"
    let generic = "func choose<T>(_ value: T) -> Int { 2 }"
    let before = "#if OPTIONAL\n#endif\n" + overload + "\n" + generic
    let after = "#if OPTIONAL\n" + overload + "\n#endif\n" + generic
    let caller = "import XCTest\nfinal class Cases: XCTestCase { func testValue() { XCTAssertEqual(choose(0), 1) } }"
    try repo.write("Feature.swift", before)
    try repo.write("Tests.swift", caller)
    let base = try repo.commit()
    let entry = "UI/Cases/testValue()"
    let previous = try boundaryGraph(["Feature.swift": before, "Tests.swift": caller], tests: [entry], root: repo.root)
    var current = try boundaryGraph(["Feature.swift": after, "Tests.swift": caller], tests: [entry], root: repo.root)
    var legacy = try #require(current.sources["UI:Feature.swift"])
    legacy.parserVersion = 4
    for index in legacy.units.indices { legacy.units[index].conditionalBranch = nil }
    current.sources["UI:Feature.swift"] = legacy
    let changes = [FileChange(path: "Feature.swift")]
    let source = try XcodeHeadOnlySources.read(current: current, changes: changes, base: base, root: repo.root, mappingPath: "mapping.json")
    let head = XcodeHeadOnlySelector.select(current: current, source: source, changes: changes, baseRevision: base)
    #expect(head.selectedTests == [entry])
    #expect(head.diagnostics.contains { $0.code == "head_only_conditional_metadata" })
    let dual = XcodeFineSelector.select(current: current, previous: previous, changes: changes, baseRevision: base)
    #expect(dual.selectedTests == [entry])
    #expect(dual.diagnostics.contains { $0.code == "incomplete_conditional_metadata" })
}

@Test func exchangedFilePrivateBodiesSelectOnlyTheirCompiledCallers() throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    let entries = ["UI/Cases/testFirst()", "UI/Cases/testSecond()", "UI/Cases/testThird()"]
    func capture(_ values: [Int]) throws -> XcodeTestGraph {
        var files = ["Tests.swift": """
            import XCTest
            final class Cases: XCTestCase {
                func testFirst() { XCTAssertEqual(fromFirst(), 1) }
                func testSecond() { XCTAssertEqual(fromSecond(), 2) }
                func testThird() { XCTAssertEqual(fromThird(), 3) }
            }
            """]
        for (name, value) in zip(["First", "Second", "Third"], values) {
            files[name + ".swift"] = "#if DEBUG\nprivate func reading() -> Int { \(value) }\n#else\nprivate func reading() -> Int { 91 }\n#endif\nfunc from\(name)() -> Int { reading() }"
        }
        var graph = try boundaryGraph(files, tests: entries, root: repo.root, compilerArguments: ["-D", "DEBUG"])
        graph.targets = [.init(name: "UI", productType: "com.apple.product-type.bundle.unit-test", sourceFiles: Set(files.keys))]
        return graph
    }
    let previous = try capture([1, 2, 3])
    let current = try capture([2, 1, 3])
    let result = XcodeFineSelector.select(current: current, previous: previous,
        changes: [.init(path: "First.swift"), .init(path: "Second.swift")], baseRevision: "base")
    #expect(result.selectedTests == Array(entries.prefix(2)))
    #expect(result.diagnostics.isEmpty)
}

@Test func renamingAFileWithOnlyDuplicatedDeclarationKeysIgnoresTrivia() throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    let entries = ["UI/Cases/testFirst()", "UI/Cases/testSecond()"]
    let first = "#if DEBUG\nfunc result() -> Int { 1 }\n#else\nprivate func shadow() {}\n#endif"
    func capture(path: String, source: String) throws -> XcodeTestGraph {
        let files = [
            path: source,
            "Second.swift": "#if DEBUG\nprivate func shadow() {}\n#else\nfunc result() -> Int { 2 }\n#endif",
            "Tests.swift": """
            import XCTest
            final class Cases: XCTestCase {
                func testFirst() { XCTAssertEqual(result(), 1) }
                func testSecond() { XCTAssertTrue(true) }
            }
            """
        ]
        var graph = try boundaryGraph(files, tests: entries, root: repo.root, compilerArguments: ["-D", "DEBUG"])
        graph.targets = [.init(name: "UI", productType: "com.apple.product-type.bundle.unit-test", sourceFiles: Set(files.keys))]
        return graph
    }
    let base = try capture(path: "First.swift", source: first)
    let head = try capture(path: "Renamed.swift", source: "// moved\n" + first)
    var rename = FileChange(path: "Renamed.swift")
    rename.previousPath = "First.swift"
    for changes in [[rename], [FileChange(path: "First.swift"), FileChange(path: "Renamed.swift")]] {
        let report = XcodeFineSelector.select(current: head, previous: base, changes: changes, baseRevision: "base")
        #expect(report.selectedTests.isEmpty)
        #expect(report.diagnostics.isEmpty)
    }
}

@Test func movingAFunctionBetweenFilesSelectsItsFilePrivateValueConsumer() throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    let entries = ["UI/Cases/testReading()", "UI/Cases/testOther()"]
    func capture(implementationIn first: Bool) throws -> XcodeTestGraph {
        let function = "\nfunc reading() -> Int { value }"
        let files = [
            "First.swift": "private let value = 1" + (first ? function : ""),
            "Second.swift": "private let value = 2" + (first ? "" : function),
            "Tests.swift": """
            import XCTest
            final class Cases: XCTestCase {
                func testReading() { XCTAssertEqual(reading(), 1) }
                func testOther() { XCTAssertTrue(true) }
            }
            """
        ]
        var graph = try boundaryGraph(files, tests: entries, root: repo.root)
        graph.targets = [.init(name: "UI", productType: "com.apple.product-type.bundle.unit-test", sourceFiles: Set(files.keys))]
        return graph
    }
    let base = try capture(implementationIn: true)
    let head = try capture(implementationIn: false)
    let report = XcodeFineSelector.select(current: head, previous: base,
        changes: [.init(path: "First.swift"), .init(path: "Second.swift")], baseRevision: "base")
    #expect(report.selectedTests == [entries[0]])
    #expect(report.explanations.contains { $0.test == entries[0] && $0.kind == "dependency" })
}

@Test func reorderingConditionalEnumCasesSelectsRawValueConsumers() throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    let entries = ["UI/Cases/testEncodedValue()", "UI/Cases/testRawValue()"]
    let caller = """
    import XCTest
    final class Cases: XCTestCase {
        func testRawValue() { XCTAssertEqual(Mode.enabled.rawValue, 0) }
        func testEncodedValue() throws { XCTAssertEqual(try encodeEnabled(), "0") }
    }
    """
    let conditional = "#if DEBUG\ncase enabled\n#endif"
    let encoder = "\nfunc encodeEnabled() throws -> String { String(decoding: try JSONEncoder().encode(Mode.enabled), as: UTF8.self) }"
    let before = "import Foundation\nenum Mode: Int, Codable {\n" + conditional + "\ncase disabled\n}" + encoder
    let after = "import Foundation\nenum Mode: Int, Codable {\ncase disabled\n" + conditional + "\n}" + encoder
    try repo.write("Mode.swift", before)
    try repo.write("Tests.swift", caller)
    let base = try repo.commit()
    func capture(_ text: String) throws -> XcodeTestGraph {
        let files = ["Mode.swift": text, "Tests.swift": caller]
        var graph = try boundaryGraph(files, tests: entries, root: repo.root, compilerArguments: ["-D", "DEBUG"])
        graph.targets = [.init(name: "UI", productType: "com.apple.product-type.bundle.unit-test", sourceFiles: Set(files.keys))]
        return graph
    }
    let old = try GraphArchive.decode(GraphArchive.encode(capture(before)))
    let head = try GraphArchive.decode(GraphArchive.encode(capture(after)))
    let changes = [FileChange(path: "Mode.swift")]
    let source = try XcodeHeadOnlySources.read(current: head, changes: changes, base: base, root: repo.root, mappingPath: "mapping.json")
    let reports = [XcodeFineSelector.select(current: head, previous: old, changes: changes, baseRevision: base),
                   XcodeHeadOnlySelector.select(current: head, source: source, changes: changes, baseRevision: base)]
    for report in reports {
        #expect(report.selectedTests == entries)
        #expect(!report.ignoredChanges.contains("Mode.swift"))
    }
}

@Test func archivedAttachedMacroInputsRequireMatchingSourceBytes() throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    let path = "Hooks.swift", key = "App:" + path
    let macro = "@attached(peer) macro Observe() = #externalMacro(module: \"Plugin\", type: \"Observe\")"
    let body = "@Observe func hook() {\n  work()\n}"
    let control = "\nfunc ordinary() {\n  work()\n}"
    func snapshot(_ source: String) -> SwiftSourceSnapshot { .parse(source, path: path, module: "App") }
    let before = snapshot(macro + "\n" + body + control)
    let changed = macro + "\n" + body.replacingOccurrences(of: "  work()", with: "\n  work()") + control
    let head = snapshot(changed)
    try repo.write(path, changed)
    let revision = try repo.commit()
    let ordinary = snapshot(macro + "\n" + body + control.replacingOccurrences(of: "  work()", with: "\n  work()"))
    #expect(AttachedMacroInputs.changedPaths(base: [key: before], head: [key: ordinary], touching: [path]).isEmpty)
    let nested = "struct One { @Lib.Observe<Int> func hook() {} }"
    let oldContext = snapshot(nested), newContext = snapshot(nested.replacingOccurrences(of: "One", with: "Two"))
    #expect(oldContext.attachedAttributeInputs?["Observe"]?.isEmpty == false)
    #expect(AttachedMacroInputs.changedPaths(base: [key: oldContext], head: [key: newContext],
        unowned: ["Macros.swift": snapshot(macro)], touching: [path]) == [path])
    for authenticated in [true, false] {
        var graph = XcodeTestGraph(targets: [], tests: [])
        var previous = head
        previous.parserVersion = 47
        previous.attachedAttributeInputs = nil
        if !authenticated { previous.sourceBlobIDs = ["unrelated"] }
        graph.sources[key] = previous
        try graph.refreshLegacyComparisonSyntax(paths: [path], revision: revision, root: repo.root)
        let restored = try #require(graph.sources[key])
        #expect((restored.attachedAttributeInputs != nil) == authenticated)
        if authenticated { #expect(restored.usesUnmodeledMacroPlugin == true) }
        #expect(AttachedMacroInputs.changedPaths(base: [key: before], head: graph.sources, touching: [path]) == [path])
    }
}

@Test(arguments: [false, true])
func scopedMacroComparisonReadsHistoricalImportsOutsideTheScope(binaryChanges: Bool) throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    let path = "Sharing.swift", key = "UI:" + path
    let test = "UI/Suite/testSharing()"
    let code = "@MainActor private func callbacks() -> [String: () -> String] {\n    [\"title\": {\n        \"Sharing\"\n    }]\n}"
    let edited = code.replacingOccurrences(of: "        \"Sharing\"", with: "\n        \"Sharing\"")
    let caller = "import XCTest\nimport FallbackKit\nfinal class Suite: XCTestCase { func testSharing() { XCTAssertEqual(observedLine(), 3) } }"
    let plugin = try macroPlugin(expansion: "func observedLine() -> Int { 3 }", afterBlankLine: "func observedLine() -> Int { 4 }", root: repo.root)
    let arguments = ["-load-plugin-executable", plugin, "-I", repo.root.path]
    let modules = ["ActorKit": "@attached(peer, names: named(observedLine)) public macro MainActor() = #externalMacro(module: \"ReviewMacros\", type: \"CaptureLine\")",
                   "FallbackKit": "public func observedLine() -> Int { 99 }"]
    for (module, source) in modules {
        let file = module + ".swift"
        try repo.write(file, source)
        _ = try CommandRunner.run("xcrun", ["swiftc", "-emit-module", "-module-name", module, file] + arguments, at: repo.root)
        try FileManager.default.removeItem(at: repo.root.appendingPathComponent(file))
    }
    let imports = binaryChanges ? "import ActorKit\n" : ""
    let before = [path: imports + code, "Bridge.swift": binaryChanges ? "" : "@_exported import ActorKit", "Tests.swift": caller]
    let base = try boundaryGraph(before, tests: [test], root: repo.root, compilerArguments: arguments)
    let map = "mapping.json"
    try JSONEncoder().encode(base.mappings).write(to: repo.root.appendingPathComponent(map))
    let tracked = [path, "Bridge.swift", "Tests.swift", map] + (binaryChanges ? ["ActorKit.swiftmodule"] : [])
    _ = try repo.git(["add"] + tracked)
    _ = try repo.git(["commit", "-qm", "base"])
    let revision = try repo.git(["rev-parse", "HEAD"])
    if binaryChanges {
        try repo.write("ActorKit.swift", "public struct Empty {}")
        _ = try CommandRunner.run("xcrun", ["swiftc", "-emit-module", "-module-name", "ActorKit", "ActorKit.swift"], at: repo.root)
        try FileManager.default.removeItem(at: repo.root.appendingPathComponent("ActorKit.swift"))
    }
    var head = try boundaryGraph([path: imports + edited, "Bridge.swift": binaryChanges ? "" : "import ActorKit", "Tests.swift": caller],
                                 tests: [test], root: repo.root, compilerArguments: arguments)
    let compiler = try CommandRunner.run("xcrun", ["--find", "swiftc"], at: repo.root).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let primary = repo.root.appendingPathComponent(path).path
    let mapURL = repo.root.appendingPathComponent("outputs.json")
    let output = [primary: ["dependencies": repo.root.appendingPathComponent("Sharing.d").path,
                            "object": repo.root.appendingPathComponent("Sharing.o").path]]
    try JSONEncoder().encode(output).write(to: mapURL)
    let driver = ["-c", "-emit-dependencies", "-module-name", "UI", "-output-file-map", mapURL.path] + arguments +
        [primary, repo.root.appendingPathComponent("Bridge.swift").path]
    _ = try CommandRunner.run(compiler, driver, at: repo.root)
    CompilerMacroInputs.annotate(&head.sources, invocations: ["UI": [compiler] + driver], root: repo.root)
    #expect(head.sources[key]?.usesUnmodeledMacroPlugin == false)
    let changes = [FileChange(path: path)]
    let old = try XcodeHeadOnlySources.read(current: head, changes: changes, base: revision, root: repo.root, mappingPath: map)
    _ = try repo.git(["add"] + tracked)
    _ = try repo.git(["commit", "-qm", "head"])
    let headRevision = try repo.git(["rev-parse", "HEAD"])
    let diff = try GitChanges.readComparison(base: revision, head: headRevision, at: repo.root)
    let scopes = try XcodeHeadOnlySelector.scopedReports(current: head, requests: .init(scopes: [.init(name: "sharing", paths: [path])]),
        changes: diff, baseRevision: revision, headRevision: headRevision, root: repo.root, mappingPath: map,
        documentation: [], buildEvidenceFailure: nil)
    let report = try #require(scopes.first?.report)
    #expect(old.base[key]?.usesUnmodeledMacroPlugin == nil)
    #expect(report.selectedTests == [test])
    #expect(!report.ignoredChanges.contains(path))
    #expect(report.diagnostics.contains { $0.code == "attached_macro_inputs" })
}

@Test func callerLocationDefaultsDoNotBecomeExpansionSites() throws {
    let path = "Helpers.swift", key = "App:Helpers.swift"
    let declaration = "func stamp(file: StaticString = #filePath, line: UInt = #line) {}"
    let source = "func use() { stamp() }\n" + declaration
    func snapshot(_ text: String) -> SwiftSourceSnapshot { .parse(text, path: path, module: "App") }
    let before = snapshot(source), after = snapshot(source.replacingOccurrences(of: declaration, with: "\n" + declaration))
    let unit = try #require(after.units.first { $0.locationDefaultNames?["stamp"] != nil })
    #expect(unit.locationDefaultNames?["stamp"] == ["filePath", "line"])
    #expect(after.attachedAttributeInputs?.isEmpty == true)
    #expect(AttachedMacroInputs.changedPaths(base: [key: before], head: [key: after], touching: [path]).isEmpty)
    for (text, site) in [("func direct() -> Int { #line }", "#line"),
                         ("func caller(value: Int = #PluginLine()) {}", "#PluginLine"),
                         ("func caller(value: Int = #`line`()) {}", "#line"),
                         ("func caller(value: Int = #Outer(#line)) {}", "#Outer")] {
        #expect(snapshot(text).attachedAttributeInputs?[site]?.count == 1)
    }
}

@Test func macroComparisonPreservesInvocationLocationsAndRedactsLaterSiblings() throws {
    let path = "Sharing.swift", key = "App:" + path
    func source(_ text: String) -> SwiftSourceSnapshot { .parse(text, path: path, module: "App") }
    let macro = "@freestanding(declaration) macro Emit() = #externalMacro(module: \"Plugin\", type: \"Impl\")"
    let call = macro + "\nfunc helper() {\n    print(1)\n}\n#Emit()"
    let before = source(call), after = source(call.replacingOccurrences(of: "    print", with: "\n    print"))
    #expect(AttachedMacroInputs.changedPaths(base: [key: before], head: [key: after], touching: [path]) == [path])
    let expression = "@freestanding(expression) macro ReadLine() -> Int = #externalMacro(module: \"Plugin\", type: \"Impl\")"
    for use in ["return #ReadLine()", "return 2 + #ReadLine()", "return abs(#ReadLine())"] {
        let function = "\nfunc value() -> Int {\n    " + use + "\n}"
        let a = source(expression + function)
        let b = source(expression + function.replacingOccurrences(of: "    return", with: "\n    return"))
        #expect(a.attachedAttributeInputs?["#ReadLine"]?.count == 1)
        #expect(AttachedMacroInputs.changedPaths(base: [key: a], head: [key: b], touching: [path]) == [path])
    }
    // A v48 archive stored an empty attribute inventory for this freestanding site.
    var legacy = after
    legacy.parserVersion = 48
    legacy.macroInputVersion = nil
    legacy.attachedAttributeInputs = [:]
    var oldLegacy = legacy
    oldLegacy.sourceBlobIDs = before.sourceBlobIDs
    #expect(AttachedMacroInputs.changedPaths(base: [key: oldLegacy], head: [key: legacy], touching: [path]) == [path])

    let declaration = "@attached(peer) macro Capture() = #externalMacro(module: \"Plugin\", type: \"Impl\")"
    let body = declaration + "\nenum Helpers {\n#if FLAG\n    @Capture static func first() {}\n#endif\n    static func later() {\n        print(1)\n    }\n}"
    let old = source(body)
    for (token, replacement, expected) in [("        print", "\n        print", false),
                                           ("FLAG", "ELSE", true), ("Helpers", "Another", true)] {
        let new = source(body.replacingOccurrences(of: token, with: replacement))
        #expect(AttachedMacroInputs.changedPaths(base: [key: old], head: [key: new], touching: [path]).contains(path) == expected)
    }
}

@Test(arguments: ["ordinary", "changed-build", "removed-import", "base-symlink", "testable", "changed-inventory", "older-inventory"])
func macroExclusionsRequireBothRevisionInputs(scenario: String) throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    let path = "View.swift", key = "UI:" + path, other = "Imports.swift"
    let modifier = scenario == "testable" ? "@testable " : ""
    let old = modifier + "import ActorKit\n@MainActor func render() -> String {\n    \"old\"\n}"
    let new = old.replacingOccurrences(of: "    \"old\"", with: "\n    \"old\"")
    try repo.write(path, old)
    try repo.write(other, "import RemovedKit")
    if scenario == "base-symlink" {
        try FileManager.default.createSymbolicLink(atPath: repo.root.appendingPathComponent("Alias.swift").path, withDestinationPath: other)
    }
    let base = try repo.commit()
    try repo.write(path, new)
    var headImports = "import RemovedKit"
    if scenario == "removed-import" { headImports = "struct Empty {}"; try repo.write(other, headImports) }
    if scenario == "changed-build" { try repo.write("Package.resolved", "{}") }
    if scenario == "base-symlink" {
        try FileManager.default.removeItem(at: repo.root.appendingPathComponent("Alias.swift"))
        try repo.write("Alias.swift", "struct Alias {}")
    }
    let head = try repo.commit()
    var graph = XcodeTestGraph(targets: [.init(name: "UI", productType: "test", sourceFiles: [path, other])], tests: [])
    var view = SwiftSourceSnapshot.parse(new, path: path, module: "UI")
    view.usesUnmodeledMacroPlugin = true
    graph.sources = [key: view, "UI:" + other: .parse(headImports, path: other, module: "UI")]
    if scenario == "base-symlink" {
        graph.targets[0].sourceFiles.insert("Alias.swift")
        graph.sources["UI:Alias.swift"] = .parse("struct Alias {}", path: "Alias.swift", module: "UI")
    }
    var artifact = XcodeBuildArtifact(revision: head, context: [:], toolchain: "compiler", buildLogDigest: "log", buildSettingsDigest: "settings",
        productsDirectory: "/products", xctestrun: "UI.xctestrun", products: ["UI": "product"])
    let build = HelperBindingBuildEvidence(sourceInputs: "sources", inputFiles: ["SDK": "digest"], importedModules: ["UI": ["ActorKit", "RemovedKit"]],
        buildLogDigest: "log", buildSettingsDigest: "settings", productsDigest: try XcodeGraphCache.key(artifact.products))
    artifact.helperBindingBuild = build
    artifact.helperBindingInputs = build.fingerprint
    artifact.headOnlyBuildEvidence = .init(buildLogDigest: "log", buildSettingsDigest: "settings", documentation: [])
    artifact.macroDeclarations = .init(buildInputs: build.fingerprint, namesByModule: ["UI": ["OtherMacro"]])
    if scenario == "changed-inventory" { artifact.macroDeclarations?.namesByModule["UI"] = [] }
    if scenario == "older-inventory" { artifact.macroDeclarations?.version = 1 }
    graph.buildArtifact = artifact
    let source = try XcodeHeadOnlySources.read(current: graph, changes: [.init(path: path)], base: base, root: repo.root, mappingPath: "mapping.json")
    let verified = scenario == "ordinary"
    #expect((source.verifiedMacroImports[key] != nil) == verified)
    let changed = AttachedMacroInputs.changedPaths(base: source.base, head: graph.sources, historicalNames: source.historicalMacroNames,
        uncertainImports: source.uncertainMacroImports, verifiedImports: source.verifiedMacroImports, touching: [path])
    #expect(changed.contains(path) != verified)
}

@Test(arguments: ["import Testing", "import Testing\nimport class Foundation.NSObject"])
func retainedUITestingEditsRequireMacroInventory(imports: String) throws {
    let repo = try SourceRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    let path = "Tests.swift", key = "UI:" + path
    let old = imports + "\n@Test func welcome() { #expect(1 == 1) }"
    let new = old.replacingOccurrences(of: "1 == 1", with: "1 == 2")
    try repo.write(path, old)
    let base = try repo.commit()
    try repo.write(path, new)
    let head = try repo.commit()
    var graph = XcodeTestGraph(targets: [.init(name: "UITests", productType: "com.apple.product-type.bundle.ui-testing",
                                             sourceFiles: [path])], tests: ["UITests/welcome()"])
    graph.modules = ["UITests": "UI"]
    var file = SwiftSourceSnapshot.parse(new, path: path, module: "UI")
    file.usesUnmodeledMacroPlugin = false
    graph.sources = [key: file]
    graph.buildArtifact = XcodeBuildArtifact(revision: head, context: [:], toolchain: "compiler", buildLogDigest: "log",
        buildSettingsDigest: "settings", productsDirectory: "/products", xctestrun: "UI.xctestrun", products: [:])
    let source = try XcodeHeadOnlySources.read(current: graph, changes: [.init(path: path)], base: base,
                                              root: repo.root, mappingPath: "mapping.json")
    #expect(source.uncertainMacroImports.contains(path))
    #expect(AttachedMacroInputs.changedPaths(base: source.base, head: graph.sources,
        uncertainImports: source.uncertainMacroImports, verifiedImports: source.verifiedMacroImports, touching: [path]) == [path])
}
