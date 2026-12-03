import Foundation

public struct AppVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public let marketing: [Int]
    public let build: Int

    public init?(version: String, build: String) {
        var trimmedVersion = version.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedVersion.hasPrefix("v") || trimmedVersion.hasPrefix("V") {
            trimmedVersion.removeFirst()
        }
        guard !trimmedVersion.isEmpty else { return nil }

        let parts = trimmedVersion.split(separator: ".", omittingEmptySubsequences: false)
        var parsedMarketing: [Int] = []
        parsedMarketing.reserveCapacity(parts.count)
        for part in parts {
            guard !part.isEmpty,
                  part.utf8.allSatisfy({ (48...57).contains($0) }),
                  let number = Int(part) else {
                return nil
            }
            parsedMarketing.append(number)
        }

        let trimmedBuild = build.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBuild.isEmpty,
              trimmedBuild.utf8.allSatisfy({ (48...57).contains($0) }),
              let parsedBuild = Int(trimmedBuild) else {
            return nil
        }

        self.marketing = parsedMarketing
        self.build = parsedBuild
    }

    public var description: String {
        "\(marketing.map(String.init).joined(separator: ".")) (\(build))"
    }

    private var normalizedMarketing: [Int] {
        var result = marketing
        while result.last == 0 {
            result.removeLast()
        }
        return result
    }

    public static func == (lhs: AppVersion, rhs: AppVersion) -> Bool {
        lhs.build == rhs.build && lhs.normalizedMarketing == rhs.normalizedMarketing
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(normalizedMarketing)
        hasher.combine(build)
    }

    public static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        let count = max(lhs.marketing.count, rhs.marketing.count)
        for index in 0..<count {
            let left = index < lhs.marketing.count ? lhs.marketing[index] : 0
            let right = index < rhs.marketing.count ? rhs.marketing[index] : 0
            if left != right {
                return left < right
            }
        }
        return lhs.build < rhs.build
    }
}

public struct UpdateFeed: Decodable, Sendable, Equatable {
    public var schemaVersion: Int
    public var version: String
    public var build: String
    public var minimumSystemVersion: String
    public var downloadURL: URL
    public var sha256: String
    public var size: Int64
    public var notes: String
    public var publishedAt: String?

    public init(
        schemaVersion: Int,
        version: String,
        build: String,
        minimumSystemVersion: String,
        downloadURL: URL,
        sha256: String,
        size: Int64,
        notes: String,
        publishedAt: String? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.version = version
        self.build = build
        self.minimumSystemVersion = minimumSystemVersion
        self.downloadURL = downloadURL
        self.sha256 = sha256
        self.size = size
        self.notes = notes
        self.publishedAt = publishedAt
    }

    public var appVersion: AppVersion? {
        AppVersion(version: version, build: build)
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case version
        case build
        case minimumSystemVersion = "minimum_system_version"
        case downloadURL = "download_url"
        case sha256
        case size
        case notes
        case publishedAt = "published_at"
    }
}

public enum UpdateFeedSelection {
    public static func newest(
        _ feeds: [UpdateFeed],
        newerThan current: AppVersion,
        systemVersion: OperatingSystemVersion,
        allowedDownloadHosts: Set<String>
    ) -> UpdateFeed? {
        let allowedHosts = Set(allowedDownloadHosts.map { $0.lowercased() })
        let currentSystem = [
            systemVersion.majorVersion,
            systemVersion.minorVersion,
            systemVersion.patchVersion,
        ]

        var groupedByVersion: [AppVersion: [(feed: UpdateFeed, minimumSystem: [Int])]] = [:]

        for feed in feeds {
            guard feed.schemaVersion == 1,
                  let version = feed.appVersion,
                  isAllowedDownloadURL(feed.downloadURL, normalizedAllowedHosts: allowedHosts),
                  isLowercaseSHA256Hex(feed.sha256),
                  feed.size > 0,
                  let minimumSystem = parseSystemVersion(feed.minimumSystemVersion) else {
                continue
            }
            groupedByVersion[version, default: []].append((feed, minimumSystem))
        }

        var best: (version: AppVersion, feed: UpdateFeed)?
        for (version, candidates) in groupedByVersion {
            guard version > current else { continue }
            guard let highestMinimumSystem = candidates.map(\.minimumSystem).max(by: {
                compareVersionComponents($0, $1) == .orderedAscending
            }),
                  compareVersionComponents(highestMinimumSystem, currentSystem) != .orderedDescending else {
                continue
            }
            let hashes = Set(candidates.map(\.feed.sha256))
            // Conflicting checksums for the same version cannot be trusted from either source.
            guard hashes.count == 1, let chosen = candidates.first?.feed else { continue }
            if let existing = best, existing.version >= version { continue }
            best = (version, chosen)
        }
        return best?.feed
    }

    public static func resolve(
        _ feeds: [UpdateFeed],
        pendingDigestVersions: [AppVersion],
        newerThan current: AppVersion,
        systemVersion: OperatingSystemVersion,
        allowedDownloadHosts: Set<String>
    ) -> UpdateCheckOutcome {
        let selected = newest(
            feeds,
            newerThan: current,
            systemVersion: systemVersion,
            allowedDownloadHosts: allowedDownloadHosts
        )
        let highestPending = pendingDigestVersions.filter { $0 > current }.max()

        if let selected, let selectedVersion = selected.appVersion {
            let newerPending = highestPending.map { $0 > selectedVersion } ?? false
            return .available(selected, newerPendingDigest: newerPending)
        }
        if let highestPending {
            return .pendingDigest(highestPending)
        }
        return .upToDate
    }

    static func isAllowedDownloadURL(_ url: URL, normalizedAllowedHosts: Set<String>) -> Bool {
        guard url.scheme?.lowercased() == "https",
              url.port == nil || url.port == 443,
              let host = url.host?.lowercased(),
              normalizedAllowedHosts.contains(host) else {
            return false
        }
        return true
    }

    static func isLowercaseSHA256Hex(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { byte in
            (48...57).contains(byte) || (97...102).contains(byte)
        }
    }

    private static func parseSystemVersion(_ raw: String) -> [Int]? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        var components: [Int] = []
        components.reserveCapacity(parts.count)
        for part in parts {
            guard !part.isEmpty,
                  part.utf8.allSatisfy({ (48...57).contains($0) }),
                  let number = Int(part) else {
                return nil
            }
            components.append(number)
        }
        return components
    }

    private static func compareVersionComponents(_ lhs: [Int], _ rhs: [Int]) -> ComparisonResult {
        let count = max(lhs.count, rhs.count)
        for index in 0..<count {
            let left = index < lhs.count ? lhs[index] : 0
            let right = index < rhs.count ? rhs[index] : 0
            if left < right { return .orderedAscending }
            if left > right { return .orderedDescending }
        }
        return .orderedSame
    }
}

public enum UpdateCheckOutcome: Sendable, Equatable {
    case available(UpdateFeed, newerPendingDigest: Bool)
    case pendingDigest(AppVersion)
    case upToDate
}

public enum UpdateSourceKind: Sendable, Equatable {
    case staticFeed
    case githubReleases
}

public enum UpdateFeedRequest {
    public static func cachePolicy(isManual: Bool) -> URLRequest.CachePolicy {
        isManual ? .reloadIgnoringLocalAndRemoteCacheData : .reloadIgnoringLocalCacheData
    }

    public static func makeSessionConfiguration(
        isManual: Bool,
        timeoutInterval: TimeInterval = 10
    ) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = cachePolicy(isManual: isManual)
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = timeoutInterval
        configuration.timeoutIntervalForResource = timeoutInterval
        configuration.waitsForConnectivity = false
        return configuration
    }

    public static func makeRequest(
        url: URL,
        kind: UpdateSourceKind,
        userAgent: String,
        timeoutInterval: TimeInterval = 10,
        isManual: Bool
    ) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.cachePolicy = cachePolicy(isManual: isManual)
        request.timeoutInterval = timeoutInterval
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        switch kind {
        case .staticFeed:
            request.setValue("application/json", forHTTPHeaderField: "Accept")
        case .githubReleases:
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        }

        if isManual {
            request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
            request.setValue("no-cache", forHTTPHeaderField: "Pragma")
        }

        return request
    }
}

public struct GitHubRelease: Decodable, Sendable, Equatable {
    public struct Asset: Decodable, Sendable, Equatable {
        public let name: String
        public let browserDownloadURL: String
        public let size: Int64?
        public let digest: String?

        public init(
            name: String,
            browserDownloadURL: String,
            size: Int64?,
            digest: String?
        ) {
            self.name = name
            self.browserDownloadURL = browserDownloadURL
            self.size = size
            self.digest = digest
        }

        private enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadURL = "browser_download_url"
            case size
            case digest
        }
    }

    public let body: String?
    public let publishedAt: String?
    public let draft: Bool
    public let prerelease: Bool
    public let assets: [Asset]

    public init(
        body: String? = nil,
        publishedAt: String? = nil,
        draft: Bool = false,
        prerelease: Bool = false,
        assets: [Asset]
    ) {
        self.body = body
        self.publishedAt = publishedAt
        self.draft = draft
        self.prerelease = prerelease
        self.assets = assets
    }

    private enum CodingKeys: String, CodingKey {
        case body
        case publishedAt = "published_at"
        case draft
        case prerelease
        case assets
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        body = try container.decodeIfPresent(String.self, forKey: .body)
        publishedAt = try container.decodeIfPresent(String.self, forKey: .publishedAt)
        draft = try container.decodeIfPresent(Bool.self, forKey: .draft) ?? false
        prerelease = try container.decodeIfPresent(Bool.self, forKey: .prerelease) ?? false
        assets = try container.decodeIfPresent([Asset].self, forKey: .assets) ?? []
    }
}

public struct GitHubReleasesParseResult: Sendable, Equatable {
    public let feeds: [UpdateFeed]
    public let pendingDigestVersions: [AppVersion]

    public init(feeds: [UpdateFeed], pendingDigestVersions: [AppVersion] = []) {
        self.feeds = feeds
        self.pendingDigestVersions = pendingDigestVersions
    }

    public func hasPendingDigestCandidate(newerThan currentVersion: AppVersion) -> Bool {
        let highestValidVersion = feeds.compactMap(\.appVersion).max()
        return pendingDigestVersions.contains { candidate in
            guard candidate > currentVersion else { return false }
            if let highestValidVersion, candidate <= highestValidVersion {
                return false
            }
            return true
        }
    }
}

public enum GitHubReleasesFeedParser {
    public static func parse(
        data: Data,
        allowedDownloadHosts: Set<String>
    ) throws -> GitHubReleasesParseResult {
        let releases = try JSONDecoder().decode([GitHubRelease].self, from: data)
        return parse(releases: releases, allowedDownloadHosts: allowedDownloadHosts)
    }

    public static func parse(
        releases: [GitHubRelease],
        allowedDownloadHosts: Set<String>
    ) -> GitHubReleasesParseResult {
        let normalizedAllowedHosts = Set(allowedDownloadHosts.map { $0.lowercased() })
        var feeds: [UpdateFeed] = []
        var pendingDigestVersions: [AppVersion] = []

        for release in releases {
            guard !release.draft, !release.prerelease else { continue }

            var releasePendingVersions: [AppVersion] = []
            var releaseValidVersions: Set<AppVersion> = []

            for asset in release.assets {
                guard let parsed = parseAssetName(asset.name),
                      let downloadURL = URL(string: asset.browserDownloadURL),
                      UpdateFeedSelection.isAllowedDownloadURL(
                          downloadURL,
                          normalizedAllowedHosts: normalizedAllowedHosts
                      ),
                      let size = asset.size,
                      size > 0 else {
                    continue
                }

                switch parseDigest(asset.digest) {
                case .valid(let sha256):
                    feeds.append(
                        UpdateFeed(
                            schemaVersion: 1,
                            version: parsed.version,
                            build: parsed.build,
                            minimumSystemVersion: "26.0",
                            downloadURL: downloadURL,
                            sha256: sha256,
                            size: size,
                            notes: release.body ?? "",
                            publishedAt: release.publishedAt
                        )
                    )
                    releaseValidVersions.insert(parsed.appVersion)
                case .missing:
                    releasePendingVersions.append(parsed.appVersion)
                case .invalid:
                    continue
                }
            }

            for pendingVersion in releasePendingVersions where !releaseValidVersions.contains(pendingVersion) {
                pendingDigestVersions.append(pendingVersion)
            }
        }

        return GitHubReleasesParseResult(
            feeds: feeds,
            pendingDigestVersions: pendingDigestVersions
        )
    }

    public static func parseAssetName(_ name: String) -> (version: String, build: String, appVersion: AppVersion)? {
        let prefix = "TokenTaken-"
        let suffix = ".dmg"
        guard name.hasPrefix(prefix), name.hasSuffix(suffix) else { return nil }
        let start = name.index(name.startIndex, offsetBy: prefix.count)
        let end = name.index(name.endIndex, offsetBy: -suffix.count)
        guard start < end else { return nil }
        let stem = name[start..<end]
        guard let dashIndex = stem.lastIndex(of: "-") else { return nil }
        let versionPart = String(stem[..<dashIndex])
        let buildPart = String(stem[stem.index(after: dashIndex)...])
        guard let appVersion = AppVersion(version: versionPart, build: buildPart) else { return nil }
        return (versionPart, buildPart, appVersion)
    }

    private enum DigestStatus {
        case valid(String)
        case missing
        case invalid
    }

    private static func parseDigest(_ rawDigest: String?) -> DigestStatus {
        guard let rawDigest else { return .missing }
        let trimmed = rawDigest.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .missing }

        let prefix = "sha256:"
        guard trimmed.count >= prefix.count,
              trimmed.prefix(prefix.count).lowercased() == prefix else {
            return .invalid
        }
        let hex = String(trimmed.dropFirst(prefix.count)).lowercased()
        guard !hex.isEmpty else { return .missing }
        guard UpdateFeedSelection.isLowercaseSHA256Hex(hex) else { return .invalid }
        return .valid(hex)
    }
}
