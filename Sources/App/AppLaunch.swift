import CoreGraphics
import Darwin
import Foundation

private let permissionCheckArgument = "--check-paste-access"
private let relaunchArgument = "--relaunch-after"
private let reopenedArgument = "--reopened-for-paste"

enum AppLaunch {
    static var reopenedForPaste: Bool { CommandLine.arguments.contains(reopenedArgument) }

    static func runLaunchCommandIfRequested() {
        let arguments = CommandLine.arguments
        if arguments.dropFirst() == [permissionCheckArgument] {
            exit(CGPreflightPostEventAccess() ? 0 : 1)
        }
        if arguments.count == 5, arguments[1] == UpdateInstaller.updateArgument,
           let pid = pid_t(arguments[2]), pid > 0, let id = UUID(uuidString: arguments[3]) {
            let target = Bundle.main.bundleURL.resolvingSymlinksInPath()
            exit(UpdateInstaller.run(target: target, oldPID: pid, id: id, version: arguments[4]) ? 0 : 1)
        }
        guard arguments.count == 3, arguments[1] == relaunchArgument,
              let pid = pid_t(arguments[2]), pid > 0 else { return }

        guard waitForExit(pid, timeout: 6) else { exit(1) }
        exit(openApp(at: Bundle.main.bundleURL, arguments: [reopenedArgument]) ? 0 : 1)
    }

    static func waitForExit(_ pid: pid_t, timeout: TimeInterval) -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while kill(pid, 0) == 0 || errno == EPERM {
            guard ProcessInfo.processInfo.systemUptime < deadline else { return false }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return true
    }

    static func openApp(at url: URL, arguments: [String]) -> Bool {
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-n", "-a", url.path, "--args"] + arguments
        do {
            try open.run()
            open.waitUntilExit()
            return open.terminationStatus == 0
        } catch {
            return false
        }
    }

    static func checkPasteAccessInFreshProcess(_ completion: @escaping (Bool) -> Void) {
        guard let executable = Bundle.main.executableURL else { completion(false); return }
        let process = Process()
        process.executableURL = executable
        process.arguments = [permissionCheckArgument]
        process.terminationHandler = { completed in
            let granted = completed.terminationReason == .exit && completed.terminationStatus == 0
            DispatchQueue.main.async { completion(granted) }
        }
        do {
            try process.run()
        } catch {
            completion(false)
        }
    }

    static func scheduleRelaunch() throws {
        try launchHelper([relaunchArgument, String(ProcessInfo.processInfo.processIdentifier)])
    }

    static func scheduleUpdate(id: UUID, version: String) throws {
        try launchHelper([UpdateInstaller.updateArgument, String(ProcessInfo.processInfo.processIdentifier), id.uuidString, version])
    }

    private static func launchHelper(_ arguments: [String]) throws {
        guard let executable = Bundle.main.executableURL else { throw CocoaError(.fileNoSuchFile) }
        let helper = Process()
        helper.executableURL = executable
        helper.arguments = arguments
        try helper.run()
    }
}
