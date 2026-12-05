import AppKit
import Foundation
import Observation
import Security
import TokenTakenKit
import os

struct AvailableUpdate: Equatable, Sendable {
    let version: AppVersion
    let feed: UpdateFeed
}

@Observable
@MainActor
final class UpdateChecker {
    static let shared = UpdateChecker()

    enum State: Equatable, Sendable {
        case idle
        case checking
        case upToDate
        case available(AvailableUpdate)
        case failed(message: String)
        case unsupported
    }

    private struct UpdateSource: Sendable {
        let kind: UpdateSourceKind
        let url: URL
    }

    // Placeholder endpoints until release hosting is finalized.
    nonisolated private static let updateSources: [UpdateSource] = [
        UpdateSource(
            kind: .staticFeed,
            url: URL(string: "https://elijah.ac.cn/token-taken/updates.json")!
        ),
        UpdateSource(
            kind: .githubReleases,
            url: URL(string: "https://api.github.com/repos/elijah7x/token-taken/releases?per_page=50")!
        ),
    ]

    nonisolated static let allowedDownloadHosts: Set<String> = [
        "elijah.ac.cn",
        "github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com",
    ]

    private static let initialDelay: TimeInterval = 15
    private static let checkInterval: TimeInterval = 6 * 60 * 60
    private static let checkTolerance: TimeInterval = 15 * 60
    nonisolated private static let requestTimeout: TimeInterval = 10
    nonisolated private static let pendingDigestRetryDelay: TimeInterval = 2

    private enum Keys {
        static let lastCheckedAt = "updateChecker.lastCheckedAt"
    }

    private(set) var state: State
    private(set) var lastCheckedAt: Date?
    private(set) var channel: UpdateChannel
    var isChecking: Bool { state == .checking }
    var currentVersion: AppVersion? { Self.bundleAppVersion(.main) }

    @ObservationIgnored private let isSupported: Bool
    @ObservationIgnored private var automaticCheck: (@MainActor () -> Bool)?
    @ObservationIgnored private var checkTask: Task<Void, Never>?
    @ObservationIgnored private var activeCheckTask: Task<Void, Never>?
    @ObservationIgnored private var activeCheckIsManual = false
    @ObservationIgnored private var checkGeneration: UInt64 = 0
    @ObservationIgnored private var activationObserver: NSObjectProtocol?
    @ObservationIgnored private let logger = Logger(subsystem: "io.github.elijah7x.TokenTaken", category: "updater")

    private init() {
        lastCheckedAt = UserDefaults.standard.object(forKey: Keys.lastCheckedAt) as? Date
        channel = UpdateChannel.resolved(from: UserDefaults.standard.string(forKey: UpdateChannel.defaultsKey))
        let supported = Self.signingTeamIdentifier() != nil && Self.bundleAppVersion(.main) != nil
        self.isSupported = supported
        self.state = supported ? .idle : .unsupported
    }

    func start(automatic: @escaping @MainActor () -> Bool, channel: UpdateChannel = .stable) {
        automaticCheck = automatic
        self.channel = channel
        AppUpdater.shared.configureChannel(channel)
        guard isSupported, checkTask == nil else { return }

        if activationObserver == nil {
            activationObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    await self?.handleDidBecomeActive()
                }
            }
        }

        checkTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(Self.initialDelay), tolerance: .seconds(2))
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            if self.automaticCheck?() == true, !self.isChecking {
                let checkedRecently = self.lastCheckedAt.map { Date.now.timeIntervalSince($0) < 60 } ?? false
                if !checkedRecently {
                    await self.performCheck(isManual: false)
                }
            }

            while !Task.isCancelled {
                let delay: TimeInterval
                if let lastCheckedAt = self.lastCheckedAt {
                    let remaining = Self.checkInterval - Date.now.timeIntervalSince(lastCheckedAt)
                    delay = remaining > 0 ? remaining : Self.checkInterval
                } else {
                    delay = Self.checkInterval
                }
                do {
                    try await Task.sleep(
                        for: .seconds(delay),
                        tolerance: .seconds(Self.checkTolerance)
                    )
                } catch {
                    break
                }
                guard !Task.isCancelled else { break }
                guard self.automaticCheck?() == true, !self.isChecking else { continue }
                if let lastCheckedAt = self.lastCheckedAt,
                   Date.now.timeIntervalSince(lastCheckedAt) < Self.checkInterval {
                    continue
                }
                await self.performCheck(isManual: false)
            }
        }
    }

    func checkNow() async {
        guard isSupported else {
            state = .unsupported
            return
        }
        await performCheck(isManual: true)
    }

    func channelChanged(to newChannel: UpdateChannel) {
        guard newChannel != channel else { return }
        channel = newChannel
        checkGeneration &+= 1
        activeCheckTask?.cancel()
        activeCheckTask = nil
        activeCheckIsManual = false
        lastCheckedAt = nil
        UserDefaults.standard.removeObject(forKey: Keys.lastCheckedAt)
        AppUpdater.shared.updateChannelChanged(to: newChannel)
        guard isSupported else {
            state = .unsupported
            return
        }
        state = .idle
        Task { [weak self] in
            await self?.checkNow()
        }
    }

    // MARK: - Checking

    private func handleDidBecomeActive() async {
        guard isSupported, automaticCheck?() == true, !isChecking else { return }
        let stale = lastCheckedAt.map { Date.now.timeIntervalSince($0) >= Self.checkInterval } ?? true
        if stale {
            await performCheck(isManual: false)
        }
    }

    private func performCheck(isManual: Bool) async {
        guard isSupported, let currentVersion else {
            if isManual { state = .unsupported }
            return
        }

        if let existingTask = activeCheckTask {
            if isManual && !activeCheckIsManual {
                checkGeneration &+= 1
                existingTask.cancel()
                activeCheckTask = nil
                activeCheckIsManual = false
            } else if isManual {
                await existingTask.value
                return
            } else {
                return
            }
        }

        checkGeneration &+= 1
        let generation = checkGeneration
        let targetChannel = channel
        let previousState = state == .checking ? .idle : state
        state = .checking
        activeCheckIsManual = isManual

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.checkGeneration == generation {
                    self.activeCheckTask = nil
                    self.activeCheckIsManual = false
                    if self.state == .checking {
                        self.state = previousState
                    }
                }
            }

            let outcomes = await Self.fetchAllSources(
                userAgentVersion: currentVersion.releaseVersionString,
                currentVersion: currentVersion,
                channel: targetChannel,
                isManual: isManual
            )

            guard generation == self.checkGeneration, !Task.isCancelled else {
                return
            }

            let evaluation = UpdateFeedSelection.evaluateCheck(
                staticFeed: outcomes.staticFeed,
                githubReleases: outcomes.githubReleases,
                newerThan: currentVersion,
                channel: targetChannel,
                systemVersion: ProcessInfo.processInfo.operatingSystemVersion,
                allowedDownloadHosts: Self.allowedDownloadHosts
            )

            switch evaluation {
            case .failed(let message):
                let resolvedMessage = message.isEmpty ? String(localized: "Could not check for updates.") : message
                self.logger.error("Update check failed: \(resolvedMessage, privacy: .public)")
                if isManual {
                    self.state = .failed(message: resolvedMessage)
                } else {
                    self.state = previousState
                }
            case .checked(let outcome):
                switch outcome {
                case .available(let selected, let newerPendingDigest):
                    if !newerPendingDigest {
                        let now = Date.now
                        self.lastCheckedAt = now
                        UserDefaults.standard.set(now, forKey: Keys.lastCheckedAt)
                    }
                    if let version = selected.appVersion {
                        let update = AvailableUpdate(version: version, feed: selected)
                        self.state = .available(update)
                        if self.automaticCheck?() == true {
                            AppUpdater.shared.prepare(update)
                        }
                    } else {
                        self.state = .upToDate
                    }
                case .pendingDigest(let pendingVersion):
                    self.logger.info("Newer release \(pendingVersion.description, privacy: .public) still has a pending SHA-256 digest; deferring check timestamp.")
                    if isManual {
                        self.state = .failed(message: String(localized: "A new release is still being finalized. Try again in a moment."))
                    } else {
                        self.state = previousState
                    }
                case .upToDate:
                    let now = Date.now
                    self.lastCheckedAt = now
                    UserDefaults.standard.set(now, forKey: Keys.lastCheckedAt)
                    self.state = .upToDate
                }
            }
        }

        activeCheckTask = task
        await task.value
    }

    // MARK: - Fetching

    private struct SourceFetchOutcomes: Sendable {
        let staticFeed: UpdateSourceOutcome
        let githubReleases: UpdateSourceOutcome
    }

    private enum HTTPDataResult: Sendable {
        case data(Data)
        case noData
        case failed(String)
    }

    nonisolated private static func fetchAllSources(
        userAgentVersion: String,
        currentVersion: AppVersion,
        channel: UpdateChannel,
        isManual: Bool
    ) async -> SourceFetchOutcomes {
        let configuration = UpdateFeedRequest.makeSessionConfiguration(
            isManual: isManual,
            timeoutInterval: requestTimeout
        )

        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let redirectDelegate = OriginPinnedRedirectDelegate()
        let userAgent = "TokenTaken/\(userAgentVersion)"

        return await withTaskGroup(
            of: (UpdateSourceKind, UpdateSourceOutcome).self,
            returning: SourceFetchOutcomes.self
        ) { group in
            for source in updateSources {
                group.addTask {
                    let outcome = await fetchSource(
                        source,
                        session: session,
                        redirectDelegate: redirectDelegate,
                        userAgent: userAgent,
                        currentVersion: currentVersion,
                        channel: channel,
                        isManual: isManual
                    )
                    return (source.kind, outcome)
                }
            }

            var staticFeed: UpdateSourceOutcome = .noData
            var githubReleases: UpdateSourceOutcome = .noData
            for await (kind, outcome) in group {
                switch kind {
                case .staticFeed:
                    staticFeed = outcome
                case .githubReleases:
                    githubReleases = outcome
                }
            }
            return SourceFetchOutcomes(staticFeed: staticFeed, githubReleases: githubReleases)
        }
    }

    nonisolated private static func fetchSource(
        _ source: UpdateSource,
        session: URLSession,
        redirectDelegate: OriginPinnedRedirectDelegate,
        userAgent: String,
        currentVersion: AppVersion,
        channel: UpdateChannel,
        isManual: Bool
    ) async -> UpdateSourceOutcome {
        let request = UpdateFeedRequest.makeRequest(
            url: source.url,
            kind: source.kind,
            userAgent: userAgent,
            timeoutInterval: requestTimeout,
            isManual: isManual
        )

        switch source.kind {
        case .staticFeed:
            return await fetchStaticFeed(
                request: request,
                session: session,
                redirectDelegate: redirectDelegate
            )
        case .githubReleases:
            return await fetchGitHubReleases(
                request: request,
                session: session,
                redirectDelegate: redirectDelegate,
                currentVersion: currentVersion,
                channel: channel,
                isManual: isManual
            )
        }
    }

    nonisolated private static func fetchHTTPData(
        request: URLRequest,
        session: URLSession,
        redirectDelegate: OriginPinnedRedirectDelegate
    ) async -> HTTPDataResult {
        do {
            let (data, response) = try await session.data(for: request, delegate: redirectDelegate)
            guard let http = response as? HTTPURLResponse else {
                return .failed(String(localized: "Could not check for updates."))
            }
            if http.statusCode == 404 {
                return .noData
            }
            guard (200...299).contains(http.statusCode) else {
                return .failed(String(localized: "Update check failed (HTTP \(http.statusCode))."))
            }
            return .data(data)
        } catch is CancellationError {
            return .noData
        } catch let error as URLError where error.code == .cancelled {
            return .noData
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    nonisolated private static func fetchStaticFeed(
        request: URLRequest,
        session: URLSession,
        redirectDelegate: OriginPinnedRedirectDelegate
    ) async -> UpdateSourceOutcome {
        switch await fetchHTTPData(request: request, session: session, redirectDelegate: redirectDelegate) {
        case .data(let data):
            do {
                let feed = try JSONDecoder().decode(UpdateFeed.self, from: data)
                return .feeds(GitHubReleasesParseResult(feeds: [feed]))
            } catch is DecodingError {
                return .failed(String(localized: "Could not read update information."))
            } catch {
                return .failed(error.localizedDescription)
            }
        case .noData:
            return .noData
        case .failed(let message):
            return .failed(message)
        }
    }

    nonisolated private static func fetchGitHubReleases(
        request: URLRequest,
        session: URLSession,
        redirectDelegate: OriginPinnedRedirectDelegate,
        currentVersion: AppVersion,
        channel: UpdateChannel,
        isManual: Bool
    ) async -> UpdateSourceOutcome {
        let initial: GitHubReleasesParseResult
        switch await fetchHTTPData(request: request, session: session, redirectDelegate: redirectDelegate) {
        case .data(let data):
            do {
                initial = try GitHubReleasesFeedParser.parse(
                    data: data,
                    allowedDownloadHosts: allowedDownloadHosts,
                    channel: channel
                )
            } catch is DecodingError {
                return .failed(String(localized: "Could not read update information."))
            } catch {
                return .failed(error.localizedDescription)
            }
        case .noData:
            return .noData
        case .failed(let message):
            return .failed(message)
        }

        guard isManual, initial.hasPendingDigestCandidate(newerThan: currentVersion, channel: channel) else {
            return .feeds(initial)
        }

        do {
            try await Task.sleep(for: .seconds(pendingDigestRetryDelay))
        } catch {
            return .noData
        }

        guard !Task.isCancelled else {
            return .noData
        }

        switch await fetchHTTPData(request: request, session: session, redirectDelegate: redirectDelegate) {
        case .data(let retryData):
            if let retried = try? GitHubReleasesFeedParser.parse(
                data: retryData,
                allowedDownloadHosts: allowedDownloadHosts,
                channel: channel
            ) {
                return .feeds(retried)
            }
            return .feeds(initial)
        case .noData:
            return Task.isCancelled ? .noData : .feeds(initial)
        case .failed:
            return .feeds(initial)
        }
    }

    // MARK: - Shared signature and bundle helpers

    nonisolated static func bundleAppVersion(_ bundle: Bundle) -> AppVersion? {
        AppVersion.fromBundleInfo(
            shortVersion: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
            releaseVersion: bundle.object(forInfoDictionaryKey: "TokenTakenReleaseVersion") as? String,
            build: bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        )
    }

    nonisolated static func bundleReleaseVersionString(_ bundle: Bundle) -> String {
        bundleAppVersion(bundle)?.releaseVersionString
            ?? (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0")
    }

    nonisolated static func signingTeamIdentifier() -> String? {
        #if DEBUG
        return nil
        #else
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(staticCode, flags, &info) == errSecSuccess,
              let dict = info as? [String: Any],
              let teamID = dict[kSecCodeInfoTeamIdentifier as String] as? String,
              !teamID.isEmpty,
              teamID.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }) else {
            return nil
        }
        // Require Developer ID Application signing rather than ad-hoc or Apple Development.
        let requirementText = """
        anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] \
        and certificate leaf[field.1.2.840.113635.100.6.1.13] \
        and certificate leaf[subject.OU] = "\(teamID)"
        """
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(requirementText as CFString, [], &requirement) == errSecSuccess,
              let requirement,
              SecStaticCodeCheckValidityWithErrors(staticCode, [], requirement, nil) == errSecSuccess else {
            return nil
        }
        return teamID
        #endif
    }
}

private final class OriginPinnedRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard let original = task.originalRequest?.url,
              let redirected = request.url,
              redirected.scheme?.lowercased() == "https",
              redirected.host?.lowercased() == original.host?.lowercased(),
              redirected.port == nil || redirected.port == 443 else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}
