import CryptoKit
import Darwin
import Foundation
import MachO
import Security

enum UpdateInstaller {
    static let updateArgument = "--apply-update"
    static let startupArgument = "--updated-ownclip"
    static let rollbackArgument = "--ownclip-update-restored"
    private static let fileManager = FileManager.default
    private static let permissions: [FileAttributeKey: Any] = [.posixPermissions: 0o700]

    static var publicKey: Data? {
        guard let encoded = Bundle.main.object(forInfoDictionaryKey: "OwnClipUpdatePublicKey") as? String,
              let key = Data(base64Encoded: encoded), key.count == 32 else { return nil }
        return key
    }

    static func checkDestination(_ target: URL) throws {
        guard target.pathExtension == "app", fileManager.isWritableFile(atPath: target.path),
              fileManager.isWritableFile(atPath: target.deletingLastPathComponent().path) else {
            throw UpdateError.destination
        }
    }

    static func verify(archive: Data, signature: Data, publicKey: Data) throws {
        guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey),
              key.isValidSignature(signature, for: archive) else { throw UpdateError.signature }
    }

    static func prepare(archive: Data, signature: Data, publicKey: Data, version: String,
                        target: URL, id: UUID) throws -> URL {
        try verify(archive: archive, signature: signature, publicKey: publicKey)
        let stage = stageURL(target: target, id: id)
        do {
            try fileManager.createDirectory(at: stage, withIntermediateDirectories: false, attributes: permissions)
        } catch {
            throw UpdateError.destination
        }

        do {
            let zip = stage.appendingPathComponent("update.zip")
            try archive.write(to: zip)
            let extract = Process()
            extract.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            extract.arguments = ["-x", "-k", zip.path, stage.path]
            extract.standardOutput = FileHandle.nullDevice
            extract.standardError = FileHandle.nullDevice
            try extract.run()
            extract.waitUntilExit()
            guard extract.terminationStatus == 0 else { throw UpdateError.application }
            try fileManager.removeItem(at: zip)
            try verifyApplication(stage.appendingPathComponent("OwnClip.app"), replacing: target, version: version)
            return stage
        } catch {
            try? fileManager.removeItem(at: stage)
            throw error
        }
    }

    static func stageURL(target: URL, id: UUID) -> URL {
        target.deletingLastPathComponent().appendingPathComponent(".OwnClip-update-\(id.uuidString)", isDirectory: true)
    }

    static func run(target: URL, oldPID: pid_t, id: UUID, version: String) -> Bool {
        let stage = stageURL(target: target, id: id)
        let staged = stage.appendingPathComponent("OwnClip.app")
        let lockName = SHA256.hash(data: Data(target.path.utf8)).description.replacingOccurrences(of: " ", with: "")
        let lockPath = fileManager.temporaryDirectory.appendingPathComponent(".ownclip-\(lockName).lock").path
        let lock = open(lockPath, O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_RDWR, S_IRUSR | S_IWUSR)
        guard lock >= 0 else {
            try? fileManager.removeItem(at: stage)
            if AppLaunch.waitForExit(oldPID, timeout: 15) {
                _ = AppLaunch.openApp(at: target, arguments: [rollbackArgument])
            }
            return false
        }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            try? fileManager.removeItem(at: stage)
            return false
        }
        guard AppLaunch.waitForExit(oldPID, timeout: 15) else {
            try? fileManager.removeItem(at: stage)
            return false
        }

        do {
            try verifyApplication(staged, replacing: target, version: version)
            let installed = try replace(target: target, staged: staged) {
                startUpdatedApp(at: target, stage: stage, id: id)
            }
            if installed {
                try? fileManager.removeItem(at: stage)
                return true
            }
        } catch UpdateError.rollback {
            NSLog("OwnClip could not restore its backup at %@", staged.path)
            return false
        } catch {
            NSLog("OwnClip could not install the update: %@", error.localizedDescription)
        }
        try? fileManager.removeItem(at: stage)
        _ = AppLaunch.openApp(at: target, arguments: [rollbackArgument])
        return false
    }

    /// Both bundles are on the same volume. The staged path holds the rollback copy after the exchange.
    static func replace(target: URL, staged: URL, startNew: () -> Bool) throws -> Bool {
        try exchange(target, staged)
        if startNew() { return true }
        do { try exchange(target, staged) } catch { throw UpdateError.rollback }
        return false
    }

    private static func exchange(_ first: URL, _ second: URL) throws {
        let result = first.withUnsafeFileSystemRepresentation { a in
            second.withUnsafeFileSystemRepresentation { b in
                renameatx_np(AT_FDCWD, a, AT_FDCWD, b, UInt32(RENAME_SWAP))
            }
        }
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    static func markStartupReady() {
        let arguments = CommandLine.arguments
        guard arguments.count == 3, arguments[1] == startupArgument,
              let id = UUID(uuidString: arguments[2]) else { return }
        let target = Bundle.main.bundleURL.resolvingSymlinksInPath()
        let ready = stageURL(target: target, id: id).appendingPathComponent("ready")
        try? Data(String(ProcessInfo.processInfo.processIdentifier).utf8).write(to: ready, options: .atomic)
    }

    private static func startUpdatedApp(at target: URL, stage: URL, id: UUID) -> Bool {
        guard let executable = Bundle(url: target)?.executableURL else { return false }
        let process = Process()
        process.executableURL = executable
        process.arguments = [startupArgument, id.uuidString]
        do { try process.run() } catch { return false }

        let ready = stage.appendingPathComponent("ready")
        let expected = Data(String(process.processIdentifier).utf8)
        let deadline = ProcessInfo.processInfo.systemUptime + 20
        while process.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
            if (try? Data(contentsOf: ready)) == expected { return true }
            Thread.sleep(forTimeInterval: 0.1)
        }
        if process.isRunning {
            process.terminate()
            if !AppLaunch.waitForExit(process.processIdentifier, timeout: 2) && process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                process.waitUntilExit()
            }
        }
        return false
    }

    private static func verifyApplication(_ staged: URL, replacing target: URL, version: String) throws {
        #if arch(arm64)
        let architecture = CPU_TYPE_ARM64
        #else
        let architecture = CPU_TYPE_X86_64
        #endif
        guard staged.resolvingSymlinksInPath() == staged.standardizedFileURL,
              let current = Bundle(url: target), let next = Bundle(url: staged),
              let identifier = current.bundleIdentifier, next.bundleIdentifier == identifier,
              let installedVersion = current.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let installed = UpdateRelease.versionParts(installedVersion),
              let available = UpdateRelease.versionParts(version), installed.lexicographicallyPrecedes(available),
              next.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == version,
              next.executableArchitectures?.contains(NSNumber(value: architecture)) == true else {
            throw UpdateError.application
        }

        let defaultFlags = SecCSFlags()
        var oldCode: SecStaticCode?
        var newCode: SecStaticCode?
        var requirement: SecRequirement?
        let verifyFlags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode | kSecCSCheckAllArchitectures)
        guard SecStaticCodeCreateWithPath(target as CFURL, defaultFlags, &oldCode) == errSecSuccess,
              let oldCode,
              SecCodeCopyDesignatedRequirement(oldCode, defaultFlags, &requirement) == errSecSuccess,
              let requirement,
              SecStaticCodeCreateWithPath(staged as CFURL, defaultFlags, &newCode) == errSecSuccess,
              let newCode, SecStaticCodeCheckValidity(newCode, verifyFlags, requirement) == errSecSuccess else {
            throw UpdateError.application
        }
    }
}
