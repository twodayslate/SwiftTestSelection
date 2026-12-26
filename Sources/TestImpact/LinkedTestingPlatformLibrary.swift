// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

/// Swift Testing's SDK overlays and XCUIAutomation are platform code. A
/// name prefix or a framework copied into products does not establish that
/// ownership. Resolve and authenticate the selected platform's installed SDK.
enum LinkedTestingPlatformLibrary {
    static func verified(_ load: String, platform: String, at directory: URL) -> Bool {
        guard let parts = Pattern.groups(#"^@rpath/(_Testing_[A-Za-z0-9_]+|XCUIAutomation)\.framework/(?:Versions/A/)?(_Testing_[A-Za-z0-9_]+|XCUIAutomation)$"#, in: load),
              parts[0] == parts[1],
              let sdk = ["1": "macosx", "7": "iphonesimulator", "8": "appletvsimulator",
                         "9": "watchsimulator", "12": "xrsimulator"][platform] else { return false }
        do {
            let selected = try CommandRunner.run("xcrun", ["--sdk", sdk, "--show-sdk-platform-path"], at: directory)
                .text.trimmingCharacters(in: .whitespacesAndNewlines)
            let root = URL(fileURLWithPath: selected).resolvingSymlinksInPath()
                .appendingPathComponent("Developer/Library/Frameworks")
            let image = root.appendingPathComponent(parts[0] + ".framework/" + parts[0]).resolvingSymlinksInPath()
            guard image.path.hasPrefix(root.path + "/"), PackageClangInputs.regular(image.path) else { return false }
            let digest = try ArtifactFiles.digest(image)
            _ = try CommandRunner.run("/usr/bin/codesign", ["--verify", "-R=anchor apple", image.path], at: directory)
            let layout = try CommandRunner.run("xcrun", ["otool", "-l", image.path], at: directory).text
            let fields = layout.split(separator: "\n").map { $0.split(whereSeparator: \.isWhitespace) }
            // A zippered SDK image may support macOS and Mac Catalyst. The
            // requested platform must occur in its native build commands.
            guard fields.contains(where: { $0 == ["platform", Substring(platform)] }) else { return false }
            let identities = try CommandRunner.run("xcrun", ["otool", "-D", image.path], at: directory).text
                .split(separator: "\n").map(String.init).filter { !$0.hasSuffix(":") }
            guard !identities.isEmpty, Set(identities) == [load], try ArtifactFiles.digest(image) == digest else { return false }
            return true
        } catch { return false }
    }
}
