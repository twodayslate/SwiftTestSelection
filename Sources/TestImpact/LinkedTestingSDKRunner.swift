// SPDX-FileCopyrightText: 2026 Zachary Gorak
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
import Foundation

/// Authenticate Xcode's copied iOS Simulator UI agent. Re-signing changes the
/// signature size and the enclosing __LINKEDIT sizes, never executable code,
/// load commands, constants, symbols or registration sections.
enum LinkedTestingSDKRunner {
    static func verified(_ host: URL, testBundle: URL, at directory: URL) -> Bool {
        do {
            func query(_ args: [String]) throws -> String {
                try CommandRunner.run("xcrun", args, at: directory).text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let platform = try query(["--sdk", "iphonesimulator", "--show-sdk-platform-path"])
            let sdk = URL(fileURLWithPath: platform).appendingPathComponent("Developer/Library/Xcode/Agents/XCTRunner.app")
            let original = sdk.appendingPathComponent("XCTRunner")
            let originalDigest = try ArtifactFiles.digest(original)
            _ = try CommandRunner.run("/usr/bin/codesign", ["--verify", "-R=anchor apple and identifier \"com.apple.XCTRunner\"", original.path], at: directory)
            let sdkInfo = try Data(contentsOf: sdk.appendingPathComponent("Info.plist"))
            let hostInfo = try Data(contentsOf: host.appendingPathComponent("Info.plist"))
            guard var expected = try PropertyListSerialization.propertyList(from: sdkInfo, format: nil) as? [String: Any],
                  let actual = try PropertyListSerialization.propertyList(from: hostInfo, format: nil) as? [String: Any],
                  let executable = actual["CFBundleExecutable"] as? String, !executable.isEmpty,
                  executable == URL(fileURLWithPath: executable).lastPathComponent,
                  let identifier = actual["CFBundleIdentifier"] as? String, !identifier.isEmpty,
                  actual["CFBundleName"] as? String == executable else { return false }
            expected["CFBundleExecutable"] = executable
            expected["CFBundleIdentifier"] = identifier
            expected["CFBundleName"] = executable
            func ordinary(_ url: URL) -> Bool {
                var path = url
                while path.path == host.path || path.path.hasPrefix(host.path + "/") {
                    if (try? FileManager.default.destinationOfSymbolicLink(atPath: path.path)) != nil { return false }
                    path.deleteLastPathComponent()
                }
                return true
            }
            guard NSDictionary(dictionary: expected).isEqual(to: actual),
                  try Data(contentsOf: sdk.appendingPathComponent("PkgInfo")) == Data(contentsOf: host.appendingPathComponent("PkgInfo")),
                  Set(try FileManager.default.contentsOfDirectory(atPath: host.path)) ==
                    [executable, "Info.plist", "PkgInfo", "PlugIns", "_CodeSignature"],
                  Set(try FileManager.default.contentsOfDirectory(atPath: host.appendingPathComponent("PlugIns").path)) == [testBundle.lastPathComponent],
                  Set(try FileManager.default.contentsOfDirectory(atPath: host.appendingPathComponent("_CodeSignature").path)) == ["CodeResources"],
                  testBundle.path == host.appendingPathComponent("PlugIns/" + testBundle.lastPathComponent).path,
                  [host, host.appendingPathComponent("PlugIns"), testBundle, host.appendingPathComponent(executable),
                   host.appendingPathComponent("Info.plist"), host.appendingPathComponent("PkgInfo"), host.appendingPathComponent("_CodeSignature"),
                   host.appendingPathComponent("_CodeSignature/CodeResources")].allSatisfy(ordinary) else { return false }
            _ = try CommandRunner.run("/usr/bin/codesign", ["--verify", host.path], at: directory)
            let image = host.appendingPathComponent(executable), digest = try ArtifactFiles.digest(image)
            let architectures = try query(["lipo", "-archs", image.path]).split(whereSeparator: \.isWhitespace).map(String.init)
            let sdkArchitectures = Set(try query(["lipo", "-archs", original.path]).split(whereSeparator: \.isWhitespace).map(String.init))
            guard !architectures.isEmpty, Set(architectures).count == architectures.count,
                  Set(architectures).isSubset(of: ["arm64", "x86_64"]), Set(architectures).isSubset(of: sdkArchitectures) else { return false }
            let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("verified-sdk-runner-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: temporary) }
            for architecture in architectures {
                func slice(_ source: URL, name: String) throws -> Data? {
                    let bytes = try Data(contentsOf: source)
                    if bytes.prefix(4) == Data([0xcf, 0xfa, 0xed, 0xfe]) { return normalized(bytes) }
                    let output = temporary.appendingPathComponent(name + architecture)
                    _ = try query(["lipo", source.path, "-thin", architecture, "-output", output.path])
                    return normalized(try Data(contentsOf: output))
                }
                guard let before = try slice(original, name: "sdk-"), let after = try slice(image, name: "retained-"), before == after else { return false }
            }
            return try ArtifactFiles.digest(original) == originalDigest && ArtifactFiles.digest(image) == digest &&
                Data(contentsOf: sdk.appendingPathComponent("Info.plist")) == sdkInfo && Data(contentsOf: host.appendingPathComponent("Info.plist")) == hostInfo
        } catch { return false }
    }

    /// Only normalize the three size fields which must change on re-signing.
    /// Their arithmetic is checked against the complete native file first.
    static func normalized(_ data: Data) -> Data? {
        guard data.count >= 32, data.prefix(4) == Data([0xcf, 0xfa, 0xed, 0xfe]) else { return nil }
        func integer(_ offset: Int, _ count: Int) -> UInt64? {
            guard offset >= 0, count <= 8, offset <= data.count, count <= data.count - offset else { return nil }
            return data[offset..<(offset + count)].enumerated().reduce(UInt64(0)) { $0 | UInt64($1.element) << ($1.offset * 8) }
        }
        guard let cpu = integer(4, 4), [0x0100000c, 0x01000007].contains(cpu), integer(12, 4) == 2,
              let commands = integer(16, 4), commands > 0, commands <= 4096,
              let size = integer(20, 4), size <= UInt64(data.count - 32), let end = Int(exactly: size).map({ $0 + 32 }) else { return nil }
        var cursor = 32, signature: (offset: Int, size: Int, field: Int)?, linkedit: (offset: UInt64, size: UInt64, vmSize: UInt64, field: Int)?
        for _ in 0..<commands {
            guard cursor <= end - 8, let command = integer(cursor, 4), let bytes = integer(cursor + 4, 4),
                  bytes >= 8, bytes % 8 == 0, bytes <= UInt64(end - cursor), let count = Int(exactly: bytes) else { return nil }
            if command == 0x1d {
                guard count == 16, signature == nil, let rawOffset = integer(cursor + 8, 4), let rawSize = integer(cursor + 12, 4),
                      let offset = Int(exactly: rawOffset), let size = Int(exactly: rawSize), offset >= end, size > 0,
                      offset <= data.count, size == data.count - offset else { return nil }
                signature = (offset, size, cursor + 12)
            }
            if command == 0x19, count >= 72,
               data[(cursor + 8)..<(cursor + 24)] == Data("__LINKEDIT".utf8) + Data(repeating: 0, count: 6) {
                guard linkedit == nil, integer(cursor + 64, 4) == 0,
                      let offset = integer(cursor + 40, 8), let size = integer(cursor + 48, 8), let vmSize = integer(cursor + 32, 8),
                      offset <= UInt64(data.count), size == UInt64(data.count) - offset else { return nil }
                linkedit = (offset, size, vmSize, cursor)
            }
            cursor += count
        }
        guard cursor == end, let signature, let linkedit, linkedit.offset <= UInt64(signature.offset) else { return nil }
        let page: UInt64 = cpu == 0x0100000c ? 16384 : 4096
        let (rounded, overflow) = linkedit.size.addingReportingOverflow(page - 1)
        guard !overflow, linkedit.vmSize == rounded / page * page else { return nil }
        var result = data.prefix(signature.offset)
        result.replaceSubrange(signature.field..<(signature.field + 4), with: repeatElement(UInt8(0), count: 4))
        result.replaceSubrange((linkedit.field + 32)..<(linkedit.field + 40), with: repeatElement(UInt8(0), count: 8))
        result.replaceSubrange((linkedit.field + 48)..<(linkedit.field + 56), with: repeatElement(UInt8(0), count: 8))
        return Data(result)
    }
}
