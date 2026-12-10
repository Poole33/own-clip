import CryptoKit
import Foundation

extension SmokeTests {
    static func testUpdate(at directory: URL) throws {
        let platform = UpdateRelease.architecture
        let other = platform == "arm64" ? "x86_64" : "arm64"
        let archiveName = "OwnClip-1.1.0-\(platform).zip"

        func release(assets: [[String: Any]], tag: String = "v1.1.0") throws -> Data {
            try JSONSerialization.data(withJSONObject: [
                "tag_name": tag, "prerelease": false, "draft": false, "assets": assets
            ])
        }

        func asset(_ name: String, size: Int) -> [String: Any] {
            ["name": name, "size": size, "state": "uploaded"]
        }

        let data = try release(assets: [
            asset("OwnClip-1.1.0-\(other).zip", size: 400_000),
            asset(archiveName, size: 400_001),
            asset(archiveName + ".sig", size: 64)
        ])
        let available = try UpdateService.findUpdate(in: data, currentVersion: "1.0.13")
        try check(available?.package?.archive.lastPathComponent == archiveName && available?.package?.size == 400_001,
                  "Updater chose the wrong platform package")
        try check(available?.page.path.hasSuffix("/releases/tag/v1.1.0") == true,
                  "Manual update URL did not point to the detected release")
        try check(try UpdateService.findUpdate(in: data, currentVersion: "1.1.0") == nil,
                  "The updater offered an install for the current version")

        let oversized = try release(assets: [
            asset(archiveName, size: 1_000_001), asset(archiveName + ".sig", size: 64),
            asset("OwnClip-1.1.0-\(platform).dmg", size: 750_000)
        ])
        let fallback = try UpdateService.findUpdate(in: oversized, currentVersion: "1.0.13")
        try check(fallback?.version == "1.1.0" && fallback?.package == nil,
                  "The updater accepted an oversized ZIP instead of offering the DMG")

        let key = Curve25519.Signing.PrivateKey()
        let archive = Data("test archive".utf8)
        let signature = try key.signature(for: archive)
        try UpdateInstaller.verify(archive: archive, signature: signature, publicKey: key.publicKey.rawRepresentation)
        do {
            try UpdateInstaller.verify(archive: archive + Data([0]), signature: signature, publicKey: key.publicKey.rawRepresentation)
            throw SmokeFailure(description: "A modified archive passed signature verification")
        } catch UpdateError.signature {}

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let old = directory.appendingPathComponent("current.app")
        let new = directory.appendingPathComponent("staged.app")
        let stamp = "version"
        for (bundle, content) in [(old, "old"), (new, "new")] {
            try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: false)
            try Data(content.utf8).write(to: bundle.appendingPathComponent(stamp))
        }

        func content(_ url: URL) -> String? {
            try? String(contentsOf: url.appendingPathComponent(stamp), encoding: .utf8)
        }

        let rolledBack = try UpdateInstaller.replace(target: old, staged: new) { false }
        try check(!rolledBack && content(old) == "old" && content(new) == "new",
                  "An update that failed to launch did not restore the old bundle")
        let installed = try UpdateInstaller.replace(target: old, staged: new) { content(old) == "new" }
        try check(installed && content(old) == "new" && content(new) == "old",
                  "The replacement was not installed with the old bundle preserved")
    }
}
