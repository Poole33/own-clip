import Combine
import Foundation

struct UpdateRelease {
    struct Package {
        let archive: URL
        let signature: URL
        let size: Int
    }

    let version: String
    let page: URL
    let package: Package?

    static let maximumSize = 1_000_000
    static let repository = URL(string: "https://github.com/Poole33/own-clip/releases")!
    #if arch(arm64)
    static let architecture = "arm64"
    #else
    static let architecture = "x86_64"
    #endif

    static func versionParts(_ version: String) -> [Int]? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        let numbers = parts.compactMap { part -> Int? in
            guard part.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            return Int(part)
        }
        return numbers.count == parts.count ? numbers : nil
    }
}

enum UpdateError: LocalizedError {
    case check, download, signature, application, destination, install, rollback

    var errorDescription: String? {
        let message: String
        switch self {
        case .check: message = "暂时无法检查，请稍后重试"
        case .download: message = "无法下载更新，请检查网络后重试。"
        case .signature: message = "更新包验签失败。"
        case .application: message = "更新包内的应用与当前版本不匹配。"
        case .destination: message = "无法写入 OwnClip 的安装位置，请下载并手动安装。"
        case .install, .rollback: message = "无法安装更新，请重试。"
        }
        return AppText.text(message)
    }
}

/// Mutable state belongs to the main queue; network callbacks only parse data before handing it back.
final class UpdateService: ObservableObject, @unchecked Sendable {
    enum State: Equatable {
        case idle, checking, downloading(Double), verifying, installing
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var availableRelease: UpdateRelease?
    let currentVersion: String
    var onCheckResult: ((Result<UpdateRelease?, Error>) -> Void)?
    var onInstallFailure: ((UpdateRelease, Error) -> Void)?
    var onManualDownload: ((URL) -> Void)?
    var onReadyToQuit: (() -> Void)?

    private static let endpoint = URL(string: "https://api.github.com/repos/Poole33/own-clip/releases/latest")!
    private let session: URLSession
    private var checking = false
    private var showResult = false
    private var lastAttempt: Date?
    private var lastSuccessfulCheck: Date?
    private var installation: UUID?

    init(session: URLSession = .shared,
         currentVersion: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") {
        self.session = session
        self.currentVersion = currentVersion
    }

    func check(manual: Bool = false) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard installation == nil else { return }
        if checking {
            if manual {
                showResult = true
                state = .checking
            }
            return
        }

        let now = Date()
        if !manual {
            if let lastSuccessfulCheck, (0..<(6 * 60 * 60)).contains(now.timeIntervalSince(lastSuccessfulCheck)) { return }
            if let lastAttempt, (0..<(5 * 60)).contains(now.timeIntervalSince(lastAttempt)) { return }
        }
        lastAttempt = now
        checking = true
        showResult = manual
        if manual { state = .checking }

        var request = URLRequest(url: Self.endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        session.dataTask(with: request) { [weak self, currentVersion] data, response, error in
            let result = Result {
                guard error == nil, (response as? HTTPURLResponse)?.statusCode == 200, let data else {
                    throw UpdateError.check
                }
                return try Self.findUpdate(in: data, currentVersion: currentVersion)
            }
            DispatchQueue.main.async { [weak self] in self?.finishCheck(result) }
        }.resume()
    }

    private func finishCheck(_ result: Result<UpdateRelease?, Error>) {
        checking = false
        if case .success(let release) = result {
            availableRelease = release
            lastSuccessfulCheck = Date()
        }
        if state == .checking { state = .idle }
        if showResult {
            showResult = false
            onCheckResult?(result)
        }
    }

    func install(_ release: UpdateRelease) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard installation == nil else { return }
        showResult = false
        guard let package = release.package, let publicKey = UpdateInstaller.publicKey else {
            if state == .checking { state = .idle }
            onManualDownload?(release.page)
            return
        }

        let id = UUID()
        installation = id
        state = .downloading(0)
        Task { @MainActor [self] in
            do {
                let target = Bundle.main.bundleURL.resolvingSymlinksInPath()
                try UpdateInstaller.checkDestination(target)
                let signature = try await UpdateDownload.fetch(package.signature, size: 64)
                let archive = try await UpdateDownload.fetch(package.archive, size: package.size) { [weak self] progress in
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.installation == id, case .downloading = self.state else { return }
                        self.state = .downloading(progress)
                    }
                }
                state = .verifying
                let stage = try await Task.detached(priority: .userInitiated) {
                    try UpdateInstaller.prepare(archive: archive, signature: signature, publicKey: publicKey,
                                                version: release.version, target: target, id: id)
                }.value

                do {
                    try AppLaunch.scheduleUpdate(id: id, version: release.version)
                } catch {
                    try? FileManager.default.removeItem(at: stage)
                    throw error
                }
                state = .installing
                onReadyToQuit?()
            } catch {
                installation = nil
                state = .idle
                onInstallFailure?(release, error)
            }
        }
    }

    static func findUpdate(in data: Data, currentVersion: String) throws -> UpdateRelease? {
        guard let release = try? JSONDecoder().decode(Release.self, from: data),
              !release.draft, !release.prerelease,
              let installed = UpdateRelease.versionParts(currentVersion),
              let available = UpdateRelease.versionParts(release.version) else { throw UpdateError.check }
        guard installed.lexicographicallyPrecedes(available) else { return nil }

        let base = "OwnClip-\(release.version)"
        let platform = "\(base)-\(UpdateRelease.architecture)"
        let archiveName = "\(platform).zip"
        let signatureName = "\(archiveName).sig"
        let downloads = UpdateRelease.repository.appendingPathComponent("download").appendingPathComponent(release.tagName)
        let package: UpdateRelease.Package?
        if let archive = release.asset(named: archiveName), archive.size <= UpdateRelease.maximumSize,
           release.asset(named: signatureName)?.size == 64 {
            package = .init(archive: downloads.appendingPathComponent(archiveName),
                            signature: downloads.appendingPathComponent(signatureName), size: archive.size)
        } else {
            package = nil
        }
        guard package != nil || ["OwnClip.dmg", "\(base).dmg", "\(platform).dmg"].contains(where: {
            release.asset(named: $0) != nil
        }) else { throw UpdateError.check }
        let page = UpdateRelease.repository.appendingPathComponent("tag").appendingPathComponent(release.tagName)
        return UpdateRelease(version: release.version, page: page, package: package)
    }

    private struct Release: Decodable {
        struct Asset: Decodable {
            let name: String
            let state: String
            let size: Int
        }

        let tagName: String
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case draft, prerelease, assets
        }

        var version: String { tagName.hasPrefix("v") ? String(tagName.dropFirst()) : tagName }

        func asset(named name: String) -> Asset? {
            assets.first { $0.name == name && $0.state == "uploaded" && $0.size > 0 }
        }
    }
}

private final class UpdateDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let size: Int
    private let progress: (@Sendable (Double) -> Void)?
    private let continuation: CheckedContinuation<Data, Error>
    private var data = Data()
    private var lastProgress: TimeInterval = 0

    private init(size: Int, progress: (@Sendable (Double) -> Void)?, continuation: CheckedContinuation<Data, Error>) {
        self.size = size
        self.progress = progress
        self.continuation = continuation
    }

    static func fetch(_ url: URL, size: Int, progress: (@Sendable (Double) -> Void)? = nil) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let delegate = UpdateDownload(size: size, progress: progress, continuation: continuation)
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 15
            configuration.timeoutIntervalForResource = 120
            let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
            session.dataTask(with: url).resume()
            session.finishTasksAndInvalidate()
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let valid = (response as? HTTPURLResponse)?.statusCode == 200
            && response.url?.scheme == "https"
            && (response.expectedContentLength < 0 || response.expectedContentLength == Int64(size))
        completionHandler(valid ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive bytes: Data) {
        guard bytes.count <= size - data.count else {
            dataTask.cancel()
            return
        }
        data.append(bytes)
        let now = ProcessInfo.processInfo.systemUptime
        if data.count == size || now - lastProgress >= 0.1 {
            lastProgress = now
            progress?(Double(data.count) / Double(size))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if error == nil, data.count == size {
            continuation.resume(returning: data)
        } else {
            continuation.resume(throwing: UpdateError.download)
        }
    }
}
