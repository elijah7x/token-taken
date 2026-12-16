import AppUpdateKit
import Foundation
import TokenTakenKit

@MainActor
final class TokenTakenUpdates {
    static let shared = TokenTakenUpdates()

    nonisolated static let bundleIdentifier = "io.github.elijah7x.TokenTaken"
    nonisolated static let teamIdentifier = "5WF7HRPLRX"
    nonisolated static let assetPrefix = "TokenTaken"
    nonisolated static let appBundleName = "Token Taken.app"
    nonisolated static let releaseVersionInfoKey = "TokenTakenReleaseVersion"
    nonisolated static let defaultMinimumSystemVersion = "26.0"

    nonisolated static let staticFeedURLs: [URL] = [
        URL(string: "https://elijah.ac.cn/token-taken/updates.json")!,
    ]
    nonisolated static let githubReleasesURL = URL(
        string: "https://api.github.com/repos/elijah7x/token-taken/releases?per_page=50"
    )!
    nonisolated static let releasesPageURL = URL(
        string: "https://github.com/elijah7x/token-taken/releases"
    )!
    nonisolated static let allowedDownloadHosts: Set<String> = [
        "elijah.ac.cn",
        "github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com",
    ]
    nonisolated static let defaultsKeys: UpdateDefaultsKeys = .prefixed()

    nonisolated static var updatesRootDirectory: URL {
        AppPaths.supportDirectory.appendingPathComponent("Updates", isDirectory: true)
    }

    let configuration: UpdateConfiguration
    let updater: AppUpdater
    let checker: UpdateChecker

    private weak var boundSettings: AppSettings?

    var isAutoUpdateEnabled: Bool {
        if let boundSettings {
            return boundSettings.autoUpdateEnabled
        }
        return UserDefaults.standard.object(forKey: "autoUpdateEnabled") as? Bool ?? true
    }

    private init() {
        let configuration = UpdateConfiguration(
            bundleIdentifier: Self.bundleIdentifier,
            teamIdentifier: Self.teamIdentifier,
            assetPrefix: Self.assetPrefix,
            appBundleName: Self.appBundleName,
            releaseVersionInfoKey: Self.releaseVersionInfoKey,
            userAgentName: Self.assetPrefix,
            staticFeedURLs: Self.staticFeedURLs,
            githubReleasesURL: Self.githubReleasesURL,
            releasesPageURL: Self.releasesPageURL,
            allowedDownloadHosts: Self.allowedDownloadHosts,
            defaultMinimumSystemVersion: Self.defaultMinimumSystemVersion,
            defaultsKeys: Self.defaultsKeys,
            automaticCheckEnabled: { TokenTakenUpdates.shared.isAutoUpdateEnabled },
            automaticInstallEnabled: { TokenTakenUpdates.shared.isAutoUpdateEnabled }
        )

        let updater = AppUpdater(
            configuration: configuration,
            updatesRootDirectory: Self.updatesRootDirectory,
            bundledChangelogProvider: {
                guard let url = Bundle.main.url(forResource: "CHANGELOG", withExtension: "md") else {
                    return nil
                }
                return try? String(contentsOf: url, encoding: .utf8)
            }
        )
        updater.canInstallSilently = { false }

        let checker = UpdateChecker(
            configuration: configuration,
            onUpdateAvailable: { update in
                updater.prepare(update)
            },
            onChannelChanged: { newChannel in
                updater.updateChannelChanged(to: newChannel)
            }
        )

        self.configuration = configuration
        self.updater = updater
        self.checker = checker
    }

    func bind(settings: AppSettings) {
        boundSettings = settings
    }

    nonisolated static func bundleAppVersion(_ bundle: Bundle = .main) -> AppVersion? {
        UpdateChecker.bundleAppVersion(bundle, releaseVersionInfoKey: releaseVersionInfoKey)
    }

    nonisolated static func bundleReleaseVersionString(_ bundle: Bundle = .main) -> String {
        UpdateChecker.bundleReleaseVersionString(bundle, releaseVersionInfoKey: releaseVersionInfoKey)
    }
}

extension UpdateError {
    func localizedMessage(locale: Locale = .autoupdatingCurrent) -> String {
        switch self {
        case .unsupportedEnvironment:
            return String(localized: "Updates are only supported in Developer ID signed builds.", locale: locale)
        case .missingBundleVersion, .invalidResponse, .cancelled:
            return String(localized: "Could not check for updates.", locale: locale)
        case .httpStatus(let statusCode):
            return String(localized: "Update check failed (HTTP \(statusCode)).", locale: locale)
        case .decodingFailed:
            return String(localized: "Could not read update information.", locale: locale)
        case .networkFailure(let detail):
            return detail.isEmpty
                ? String(localized: "Could not check for updates.", locale: locale)
                : detail
        case .pendingDigest:
            return String(localized: "A new release is still being finalized. Try again in a moment.", locale: locale)
        case .allSourcesFailed(let errors):
            if let first = errors.first {
                return first.localizedMessage(locale: locale)
            }
            return String(localized: "Could not check for updates.", locale: locale)
        case .disallowedDownloadURL:
            return String(localized: "The update download URL is not allowed.", locale: locale)
        case .disallowedRedirect:
            return String(localized: "The update download redirected to an untrusted host.", locale: locale)
        case .downloadFailed(let statusCode):
            if let statusCode {
                return String(localized: "Update download failed (HTTP \(statusCode)).", locale: locale)
            }
            return String(localized: "Update download failed.", locale: locale)
        case .allDownloadMirrorsFailed(let errors):
            if let first = errors.first {
                return first.localizedMessage(locale: locale)
            }
            return String(localized: "Update download failed.", locale: locale)
        case .fileSizeMismatch:
            return String(localized: "The downloaded update size did not match.", locale: locale)
        case .checksumMismatch:
            return String(localized: "The downloaded update failed its checksum check.", locale: locale)
        case .diskImageAttachFailed:
            return String(localized: "The downloaded disk image could not be opened.", locale: locale)
        case .missingAppBundleInDiskImage:
            return String(localized: "The disk image does not contain Token Taken.app.", locale: locale)
        case .extractionFailed:
            return String(localized: "The update could not be copied.", locale: locale)
        case .verificationTimedOut:
            return String(localized: "An update verification step timed out.", locale: locale)
        case .unsignedBundle:
            return String(localized: "The downloaded app is not signed.", locale: locale)
        case .invalidSigningRequirement:
            return String(localized: "Could not build the update code-signing requirement.", locale: locale)
        case .invalidCodeSignature, .bundleIdentifierMismatch:
            return String(localized: "The downloaded app signature is not valid for Token Taken.", locale: locale)
        case .gatekeeperRejected:
            return String(localized: "Gatekeeper did not accept the downloaded update.", locale: locale)
        case .bundleVersionMismatch:
            return String(localized: "The downloaded app version did not match the update feed.", locale: locale)
        case .destinationNotWritable(let path):
            if URL(fileURLWithPath: path).standardizedFileURL.path == "/Applications" {
                return String(
                    localized: "Token Taken lacks permission to write to /Applications. Update manually from the download page.",
                    locale: locale
                )
            }
            return String(
                localized: "Token Taken cannot update itself in this folder. Move it to Applications or update manually.",
                locale: locale
            )
        case .stagingFailed:
            return String(localized: "The update could not be copied.", locale: locale)
        case .backupFailed, .swapFailed, .rollbackFailed, .installHelperFailed:
            return String(localized: "The update could not be installed.", locale: locale)
        case .relaunchTimedOut:
            return String(localized: "The update could not restart Token Taken.", locale: locale)
        case .ioFailure(let detail):
            return detail.isEmpty
                ? String(localized: "The update could not be installed.", locale: locale)
                : detail
        }
    }
}

extension UpdateCheckState {
    func localizedMessage(locale: Locale = .autoupdatingCurrent) -> String? {
        switch self {
        case .idle:
            return nil
        case .checking:
            return String(localized: "Checking…", locale: locale)
        case .upToDate:
            return String(localized: "Up to date", locale: locale)
        case .available(let update):
            return String(localized: "Version \(update.version.description) available", locale: locale)
        case .pendingDigest:
            return String(localized: "A new release is still being finalized. Try again in a moment.", locale: locale)
        case .failed(let error):
            return error.localizedMessage(locale: locale)
        case .unsupported:
            return String(localized: "Updates are disabled in development builds", locale: locale)
        }
    }
}

extension AppUpdater.Phase {
    func localizedMessage(locale: Locale = .autoupdatingCurrent) -> String? {
        switch self {
        case .idle:
            return nil
        case .downloading:
            return String(localized: "Downloading update…", locale: locale)
        case .verifying:
            return String(localized: "Verifying update…", locale: locale)
        case .ready(let update):
            return String(localized: "Version \(update.version.description) ready to install", locale: locale)
        case .installing:
            return String(localized: "Installing update…", locale: locale)
        case .failed(let error):
            return error.localizedMessage(locale: locale)
        }
    }
}
