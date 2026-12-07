import XCTest
import AppUpdateKit

private extension UpdateChannel {
    static let defaultsKey = "updateChannel"
}

private extension GitHubReleasesFeedParser {
    static func parse(
        data: Data,
        allowedDownloadHosts: Set<String>,
        channel: UpdateChannel = .stable
    ) throws -> GitHubReleasesParseResult {
        try parse(
            data: data,
            assetPrefix: "TokenTaken",
            defaultMinimumSystemVersion: "26.0",
            allowedDownloadHosts: allowedDownloadHosts,
            channel: channel
        )
    }

    static func parse(
        releases: [GitHubRelease],
        allowedDownloadHosts: Set<String>,
        channel: UpdateChannel = .stable
    ) -> GitHubReleasesParseResult {
        parse(
            releases: releases,
            assetPrefix: "TokenTaken",
            defaultMinimumSystemVersion: "26.0",
            allowedDownloadHosts: allowedDownloadHosts,
            channel: channel
        )
    }
}

final class UpdateFeedTests: XCTestCase {
    private let allowedHosts: Set<String> = ["updates.example.com", "cdn.example.net"]
    private let system26 = OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0)
    private let validHashA = String(repeating: "a", count: 64)
    private let validHashB = String(repeating: "b", count: 64)

    func testAppVersionParsingAndDescription() {
        let plain = AppVersion(version: "0.1.0", build: "29")
        XCTAssertEqual(plain?.marketing, [0, 1, 0])
        XCTAssertEqual(plain?.prerelease, [])
        XCTAssertEqual(plain?.build, 29)
        XCTAssertEqual(plain?.isPrerelease, false)
        XCTAssertEqual(plain?.numericVersionString, "0.1.0")
        XCTAssertEqual(plain?.releaseVersionString, "0.1.0")
        XCTAssertEqual(plain?.description, "0.1.0 (29)")
        XCTAssertEqual(plain?.channel, .stable)

        let withLowerV = AppVersion(version: "v0.1.0", build: "29")
        XCTAssertEqual(withLowerV, plain)

        let withUpperV = AppVersion(version: "V0.1.0", build: "29")
        XCTAssertEqual(withUpperV, plain)

        let beta = AppVersion(version: "0.1.0-beta.1", build: "1")
        XCTAssertEqual(beta?.marketing, [0, 1, 0])
        XCTAssertEqual(beta?.prerelease, ["beta", "1"])
        XCTAssertEqual(beta?.build, 1)
        XCTAssertEqual(beta?.isPrerelease, true)
        XCTAssertEqual(beta?.numericVersionString, "0.1.0")
        XCTAssertEqual(beta?.releaseVersionString, "0.1.0-beta.1")
        XCTAssertEqual(beta?.description, "0.1.0-beta.1 (1)")
        XCTAssertEqual(beta?.channel, .beta)

        XCTAssertNil(AppVersion(version: "", build: "1"))
        XCTAssertNil(AppVersion(version: "0..1", build: "1"))
        XCTAssertNil(AppVersion(version: "0.1.", build: "1"))
        XCTAssertNil(AppVersion(version: "vv0.1.0", build: "1"))
        XCTAssertNil(AppVersion(version: "0.1.0", build: ""))
        XCTAssertNil(AppVersion(version: "0.1.0", build: "29a"))
        XCTAssertNil(AppVersion(version: "0.1.0", build: "-1"))
    }

    func testAppVersionOrdering() throws {
        let base = try XCTUnwrap(AppVersion(version: "0.1.0", build: "28"))
        let buildBump = try XCTUnwrap(AppVersion(version: "0.1.0", build: "29"))
        XCTAssertLessThan(base, buildBump)

        let nine = try XCTUnwrap(AppVersion(version: "0.1.9", build: "100"))
        let ten = try XCTUnwrap(AppVersion(version: "0.1.10", build: "1"))
        XCTAssertLessThan(nine, ten)

        let twoParts = try XCTUnwrap(AppVersion(version: "0.1", build: "28"))
        XCTAssertEqual(twoParts, base)
        XCTAssertLessThan(twoParts, buildBump)

        let ledV = try XCTUnwrap(AppVersion(version: "v0.1.10", build: "1"))
        XCTAssertEqual(ledV, ten)
        XCTAssertGreaterThan(ledV, nine)
    }

    func testDecodeSampleFeedJSON() throws {
        let json = """
        {
          "schema_version": 1,
          "version": "0.2.0",
          "build": "42",
          "minimum_system_version": "26.0",
          "download_url": "https://updates.example.com/App-0.2.0-42.dmg",
          "sha256": "\(validHashA)",
          "size": 12345678,
          "notes": "## What's New\\n- Faster refresh",
          "published_at": "2026-11-14T10:00:00Z"
        }
        """
        let feed = try JSONDecoder().decode(UpdateFeed.self, from: Data(json.utf8))
        XCTAssertEqual(feed.schemaVersion, 1)
        XCTAssertEqual(feed.version, "0.2.0")
        XCTAssertEqual(feed.build, "42")
        XCTAssertEqual(feed.minimumSystemVersion, "26.0")
        XCTAssertEqual(feed.downloadURL.absoluteString, "https://updates.example.com/App-0.2.0-42.dmg")
        XCTAssertEqual(feed.sha256, validHashA)
        XCTAssertEqual(feed.size, 12_345_678)
        XCTAssertEqual(feed.notes, "## What's New\n- Faster refresh")
        XCTAssertEqual(feed.publishedAt, "2026-11-14T10:00:00Z")
        XCTAssertEqual(feed.appVersion, AppVersion(version: "0.2.0", build: "42"))

        let minimalJSON = """
        {
          "schema_version": 1,
          "version": "v0.2.1",
          "build": "43",
          "minimum_system_version": "26.0",
          "download_url": "https://updates.example.com/App-0.2.1-43.dmg",
          "sha256": "\(validHashB)",
          "size": 1000,
          "notes": ""
        }
        """
        let minimal = try JSONDecoder().decode(UpdateFeed.self, from: Data(minimalJSON.utf8))
        XCTAssertNil(minimal.publishedAt)
        XCTAssertEqual(minimal.notes, "")
        XCTAssertEqual(minimal.appVersion, AppVersion(version: "0.2.1", build: "43"))
    }

    func testSelectionPicksHighestValidNewerFeed() throws {
        let current = try XCTUnwrap(AppVersion(version: "0.1.0", build: "28"))
        let same = makeFeed(version: "0.1.0", build: "28")
        let older = makeFeed(version: "0.0.9", build: "99")
        let newerBuild = makeFeed(version: "0.1.0", build: "29", sha256: validHashA)
        let newerMinor = makeFeed(version: "0.2.0", build: "1", sha256: validHashB)

        let selected = UpdateFeedSelection.newest(
            [same, older, newerBuild, newerMinor],
            newerThan: current,
            systemVersion: system26,
            allowedDownloadHosts: allowedHosts
        )
        XCTAssertEqual(selected, newerMinor)
    }

    func testSelectionRejectsNotNewerThanCurrent() throws {
        let current = try XCTUnwrap(AppVersion(version: "0.1.0", build: "29"))
        let same = makeFeed(version: "0.1.0", build: "29")
        let olderBuild = makeFeed(version: "0.1.0", build: "28")
        let olderVersion = makeFeed(version: "0.0.9", build: "100")

        XCTAssertNil(UpdateFeedSelection.newest(
            [same, olderBuild, olderVersion],
            newerThan: current,
            systemVersion: system26,
            allowedDownloadHosts: allowedHosts
        ))
    }

    func testSelectionRejectsInvalidSchemaVersion() throws {
        let current = try XCTUnwrap(AppVersion(version: "0.1.0", build: "1"))
        let schemaZero = makeFeed(schemaVersion: 0)
        let schemaTwo = makeFeed(schemaVersion: 2)

        XCTAssertNil(UpdateFeedSelection.newest(
            [schemaZero, schemaTwo],
            newerThan: current,
            systemVersion: system26,
            allowedDownloadHosts: allowedHosts
        ))
    }

    func testSelectionRejectsUnparsableVersionOrBuild() throws {
        let current = try XCTUnwrap(AppVersion(version: "0.1.0", build: "1"))
        let badVersion = makeFeed(version: "0.2.0-rc1")
        let badBuild = makeFeed(build: "abc")

        XCTAssertNil(UpdateFeedSelection.newest(
            [badVersion, badBuild],
            newerThan: current,
            systemVersion: system26,
            allowedDownloadHosts: allowedHosts
        ))
    }

    func testSelectionRejectsNonHTTPSDownloadURL() throws {
        let current = try XCTUnwrap(AppVersion(version: "0.1.0", build: "1"))
        let httpFeed = makeFeed(downloadURL: URL(string: "http://updates.example.com/App.dmg")!)
        let fileFeed = makeFeed(downloadURL: URL(string: "file:///tmp/App.dmg")!)

        XCTAssertNil(UpdateFeedSelection.newest(
            [httpFeed, fileFeed],
            newerThan: current,
            systemVersion: system26,
            allowedDownloadHosts: allowedHosts
        ))
    }

    func testSelectionRejectsDisallowedHost() throws {
        let current = try XCTUnwrap(AppVersion(version: "0.1.0", build: "1"))
        let untrusted = makeFeed(downloadURL: URL(string: "https://untrusted.example.org/App.dmg")!)

        XCTAssertNil(UpdateFeedSelection.newest(
            [untrusted],
            newerThan: current,
            systemVersion: system26,
            allowedDownloadHosts: allowedHosts
        ))
    }

    func testSelectionRejectsInvalidSHA256() throws {
        let current = try XCTUnwrap(AppVersion(version: "0.1.0", build: "1"))
        let shortHash = makeFeed(sha256: String(repeating: "a", count: 63))
        let uppercaseHash = makeFeed(sha256: String(repeating: "A", count: 64))
        let nonHexHash = makeFeed(sha256: String(repeating: "g", count: 64))

        XCTAssertNil(UpdateFeedSelection.newest(
            [shortHash, uppercaseHash, nonHexHash],
            newerThan: current,
            systemVersion: system26,
            allowedDownloadHosts: allowedHosts
        ))
    }

    func testSelectionRejectsNonPositiveSize() throws {
        let current = try XCTUnwrap(AppVersion(version: "0.1.0", build: "1"))
        let zeroSize = makeFeed(size: 0)
        let negativeSize = makeFeed(size: -512)

        XCTAssertNil(UpdateFeedSelection.newest(
            [zeroSize, negativeSize],
            newerThan: current,
            systemVersion: system26,
            allowedDownloadHosts: allowedHosts
        ))
    }

    func testSelectionRejectsHigherMinimumSystemVersion() throws {
        let current = try XCTUnwrap(AppVersion(version: "0.1.0", build: "1"))
        let tooHighMinor = makeFeed(minimumSystemVersion: "26.1")
        let tooHighMajor = makeFeed(minimumSystemVersion: "27.0")
        let unparsableOS = makeFeed(minimumSystemVersion: "26.x")

        XCTAssertNil(UpdateFeedSelection.newest(
            [tooHighMinor, tooHighMajor, unparsableOS],
            newerThan: current,
            systemVersion: system26,
            allowedDownloadHosts: allowedHosts
        ))

        let exactMatch = makeFeed(minimumSystemVersion: "26.0")
        XCTAssertEqual(
            UpdateFeedSelection.newest(
                [exactMatch],
                newerThan: current,
                systemVersion: system26,
                allowedDownloadHosts: allowedHosts
            ),
            exactMatch
        )
    }

    func testSelectionDropsBothOnConflictingSHA256ForSameVersion() throws {
        let current = try XCTUnwrap(AppVersion(version: "0.1.0", build: "1"))
        let feedA = makeFeed(
            version: "0.2.0",
            build: "10",
            downloadURL: URL(string: "https://updates.example.com/App.dmg")!,
            sha256: validHashA
        )
        let feedB = makeFeed(
            version: "v0.2.0",
            build: "10",
            downloadURL: URL(string: "https://cdn.example.net/App.dmg")!,
            sha256: validHashB
        )

        XCTAssertNil(UpdateFeedSelection.newest(
            [feedA, feedB],
            newerThan: current,
            systemVersion: system26,
            allowedDownloadHosts: allowedHosts
        ))

        let safeLower = makeFeed(version: "0.1.5", build: "5", sha256: validHashA)
        XCTAssertEqual(
            UpdateFeedSelection.newest(
                [feedA, feedB, safeLower],
                newerThan: current,
                systemVersion: system26,
                allowedDownloadHosts: allowedHosts
            ),
            safeLower
        )

        let matchingMirror = makeFeed(
            version: "0.2.0",
            build: "10",
            downloadURL: URL(string: "https://cdn.example.net/App.dmg")!,
            sha256: validHashA
        )
        var expectedMerged = feedA
        expectedMerged.fallbackDownloadURLs = [matchingMirror.downloadURL]
        XCTAssertEqual(
            UpdateFeedSelection.newest(
                [feedA, matchingMirror],
                newerThan: current,
                systemVersion: system26,
                allowedDownloadHosts: allowedHosts
            ),
            expectedMerged
        )
    }

    func testSelectionAllowsNilOr443PortAndRejectsOtherPorts() throws {
        let current = try XCTUnwrap(AppVersion(version: "0.1.0", build: "1"))
        let customPort = makeFeed(downloadURL: URL(string: "https://updates.example.com:8443/App.dmg")!)
        let port80 = makeFeed(downloadURL: URL(string: "https://updates.example.com:80/App.dmg")!)

        XCTAssertNil(UpdateFeedSelection.newest(
            [customPort, port80],
            newerThan: current,
            systemVersion: system26,
            allowedDownloadHosts: allowedHosts
        ))

        let explicit443 = makeFeed(downloadURL: URL(string: "https://updates.example.com:443/App.dmg")!)
        XCTAssertEqual(
            UpdateFeedSelection.newest(
                [explicit443],
                newerThan: current,
                systemVersion: system26,
                allowedDownloadHosts: allowedHosts
            ),
            explicit443
        )
    }

    func testSelectionRejectsVersionGroupIfAnySourceExceedsSystemVersion() throws {
        let current = try XCTUnwrap(AppVersion(version: "0.1.0", build: "1"))
        let staticFeed27 = makeFeed(
            version: "0.2.0",
            build: "10",
            minimumSystemVersion: "27.0",
            downloadURL: URL(string: "https://updates.example.com/App-0.2.0-10.dmg")!,
            sha256: validHashA
        )
        let githubFallback26 = makeFeed(
            version: "0.2.0",
            build: "10",
            minimumSystemVersion: "26.0",
            downloadURL: URL(string: "https://cdn.example.net/App-0.2.0-10.dmg")!,
            sha256: validHashA
        )

        XCTAssertNil(UpdateFeedSelection.newest(
            [staticFeed27, githubFallback26],
            newerThan: current,
            systemVersion: system26,
            allowedDownloadHosts: allowedHosts
        ))
        XCTAssertNil(UpdateFeedSelection.newest(
            [githubFallback26, staticFeed27],
            newerThan: current,
            systemVersion: system26,
            allowedDownloadHosts: allowedHosts
        ))

        let compatibleLower = makeFeed(
            version: "0.1.5",
            build: "5",
            minimumSystemVersion: "26.0",
            sha256: validHashB
        )
        XCTAssertEqual(
            UpdateFeedSelection.newest(
                [githubFallback26, staticFeed27, compatibleLower],
                newerThan: current,
                systemVersion: system26,
                allowedDownloadHosts: allowedHosts
            ),
            compatibleLower
        )
    }

    func testUpdateFeedRequestManualVsAutomaticCachePolicyAndHeaders() {
        let staticURL = URL(string: "https://elijah.ac.cn/token-taken/updates.json")!
        let githubURL = URL(string: "https://api.github.com/repos/elijah7x/token-taken/releases?per_page=10")!

        let autoConfig = UpdateFeedRequest.makeSessionConfiguration(isManual: false, timeoutInterval: 10)
        XCTAssertEqual(autoConfig.requestCachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertNil(autoConfig.urlCache)
        XCTAssertFalse(autoConfig.waitsForConnectivity)

        let manualConfig = UpdateFeedRequest.makeSessionConfiguration(isManual: true, timeoutInterval: 10)
        XCTAssertEqual(manualConfig.requestCachePolicy, .reloadIgnoringLocalAndRemoteCacheData)
        XCTAssertNil(manualConfig.urlCache)
        XCTAssertFalse(manualConfig.waitsForConnectivity)

        let autoStatic = UpdateFeedRequest.makeRequest(
            url: staticURL,
            kind: .staticFeed,
            userAgent: "TokenTaken/0.5.0",
            timeoutInterval: 10,
            isManual: false
        )
        XCTAssertEqual(autoStatic.url, staticURL)
        XCTAssertEqual(autoStatic.httpMethod, "GET")
        XCTAssertEqual(autoStatic.cachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertEqual(autoStatic.value(forHTTPHeaderField: "User-Agent"), "TokenTaken/0.5.0")
        XCTAssertEqual(autoStatic.value(forHTTPHeaderField: "Accept"), "application/json")
        XCTAssertNil(autoStatic.value(forHTTPHeaderField: "X-GitHub-Api-Version"))
        XCTAssertNil(autoStatic.value(forHTTPHeaderField: "Cache-Control"))
        XCTAssertNil(autoStatic.value(forHTTPHeaderField: "Pragma"))

        let manualStatic = UpdateFeedRequest.makeRequest(
            url: staticURL,
            kind: .staticFeed,
            userAgent: "TokenTaken/0.5.0",
            timeoutInterval: 10,
            isManual: true
        )
        XCTAssertEqual(manualStatic.url, staticURL)
        XCTAssertEqual(manualStatic.httpMethod, "GET")
        XCTAssertEqual(manualStatic.cachePolicy, .reloadIgnoringLocalAndRemoteCacheData)
        XCTAssertEqual(manualStatic.value(forHTTPHeaderField: "User-Agent"), "TokenTaken/0.5.0")
        XCTAssertEqual(manualStatic.value(forHTTPHeaderField: "Accept"), "application/json")
        XCTAssertEqual(manualStatic.value(forHTTPHeaderField: "Cache-Control"), "no-cache")
        XCTAssertEqual(manualStatic.value(forHTTPHeaderField: "Pragma"), "no-cache")
        XCTAssertEqual(
            Set((manualStatic.allHTTPHeaderFields ?? [:]).keys),
            ["User-Agent", "Accept", "Cache-Control", "Pragma"]
        )

        let autoGitHub = UpdateFeedRequest.makeRequest(
            url: githubURL,
            kind: .githubReleases,
            userAgent: "TokenTaken/0.5.0",
            timeoutInterval: 10,
            isManual: false
        )
        XCTAssertEqual(autoGitHub.url, githubURL)
        XCTAssertEqual(autoGitHub.cachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertEqual(autoGitHub.value(forHTTPHeaderField: "Accept"), "application/vnd.github+json")
        XCTAssertEqual(autoGitHub.value(forHTTPHeaderField: "X-GitHub-Api-Version"), "2022-11-28")
        XCTAssertNil(autoGitHub.value(forHTTPHeaderField: "Cache-Control"))
        XCTAssertNil(autoGitHub.value(forHTTPHeaderField: "Pragma"))

        let manualGitHub = UpdateFeedRequest.makeRequest(
            url: githubURL,
            kind: .githubReleases,
            userAgent: "TokenTaken/0.5.0",
            timeoutInterval: 10,
            isManual: true
        )
        XCTAssertEqual(manualGitHub.url, githubURL)
        XCTAssertEqual(manualGitHub.cachePolicy, .reloadIgnoringLocalAndRemoteCacheData)
        XCTAssertEqual(manualGitHub.value(forHTTPHeaderField: "User-Agent"), "TokenTaken/0.5.0")
        XCTAssertEqual(manualGitHub.value(forHTTPHeaderField: "Accept"), "application/vnd.github+json")
        XCTAssertEqual(manualGitHub.value(forHTTPHeaderField: "X-GitHub-Api-Version"), "2022-11-28")
        XCTAssertEqual(manualGitHub.value(forHTTPHeaderField: "Cache-Control"), "no-cache")
        XCTAssertEqual(manualGitHub.value(forHTTPHeaderField: "Pragma"), "no-cache")
        XCTAssertEqual(
            Set((manualGitHub.allHTTPHeaderFields ?? [:]).keys),
            ["User-Agent", "Accept", "X-GitHub-Api-Version", "Cache-Control", "Pragma"]
        )
    }

    func testGitHubReleasesParserSkipsInvalidMatchingAssetsBeforeValidAsset() throws {
        let current = try XCTUnwrap(AppVersion(version: "0.5.0", build: "39"))
        let json = """
        [
          {
            "body": "Release notes for 0.6.0",
            "published_at": "2026-12-03T00:00:00Z",
            "draft": false,
            "prerelease": false,
            "assets": [
              {
                "name": "TokenTaken-0.6.0-40.dmg",
                "browser_download_url": "https://updates.example.com/missing-digest/TokenTaken-0.6.0-40.dmg",
                "size": 12345678,
                "digest": null
              },
              {
                "name": "TokenTaken-0.6.0-40.dmg",
                "browser_download_url": "https://updates.example.com/bad-digest/TokenTaken-0.6.0-40.dmg",
                "size": 12345678,
                "digest": "sha256:not-a-valid-hash"
              },
              {
                "name": "TokenTaken-0.6.0-40.dmg",
                "browser_download_url": "https://updates.example.com/zero-size/TokenTaken-0.6.0-40.dmg",
                "size": 0,
                "digest": "sha256:\(validHashB)"
              },
              {
                "name": "TokenTaken-0.6.0-40.dmg",
                "browser_download_url": "https://untrusted.example.org/TokenTaken-0.6.0-40.dmg",
                "size": 12345678,
                "digest": "sha256:\(validHashB)"
              },
              {
                "name": "TokenTaken-0.6.0-40.dmg",
                "browser_download_url": "http://updates.example.com/insecure/TokenTaken-0.6.0-40.dmg",
                "size": 12345678,
                "digest": "sha256:\(validHashB)"
              },
              {
                "name": "TokenTaken-0.6.0-40.dmg",
                "browser_download_url": "https://updates.example.com/valid/TokenTaken-0.6.0-40.dmg",
                "size": 12345678,
                "digest": "sha256:\(validHashA.uppercased())"
              }
            ]
          }
        ]
        """

        let parsed = try GitHubReleasesFeedParser.parse(
            data: Data(json.utf8),
            allowedDownloadHosts: allowedHosts
        )
        XCTAssertEqual(parsed.feeds.count, 1)
        let feed = try XCTUnwrap(parsed.feeds.first)
        XCTAssertEqual(feed.version, "0.6.0")
        XCTAssertEqual(feed.build, "40")
        XCTAssertEqual(feed.downloadURL.absoluteString, "https://updates.example.com/valid/TokenTaken-0.6.0-40.dmg")
        XCTAssertEqual(feed.sha256, validHashA)
        XCTAssertEqual(feed.size, 12_345_678)
        XCTAssertEqual(feed.notes, "Release notes for 0.6.0")
        XCTAssertEqual(feed.publishedAt, "2026-12-03T00:00:00Z")
        XCTAssertFalse(parsed.hasPendingDigestCandidate(newerThan: current))

        let selected = UpdateFeedSelection.newest(
            parsed.feeds,
            newerThan: current,
            systemVersion: system26,
            allowedDownloadHosts: allowedHosts
        )
        XCTAssertEqual(selected, feed)
    }

    func testGitHubReleasesParserDetectsPendingDigestCandidateAndSelectionRejectsDigestlessFeed() throws {
        let current = try XCTUnwrap(AppVersion(version: "0.5.0", build: "39"))
        let pendingJSON = """
        [
          {
            "body": "Just published",
            "published_at": "2026-12-03T00:05:00Z",
            "draft": false,
            "prerelease": false,
            "assets": [
              {
                "name": "TokenTaken-0.6.0-40.dmg",
                "browser_download_url": "https://updates.example.com/TokenTaken-0.6.0-40.dmg",
                "size": 9876543,
                "digest": null
              }
            ]
          },
          {
            "body": "Previous patch",
            "published_at": "2026-12-02T12:00:00Z",
            "draft": false,
            "prerelease": false,
            "assets": [
              {
                "name": "TokenTaken-0.5.1-40.dmg",
                "browser_download_url": "https://updates.example.com/TokenTaken-0.5.1-40.dmg",
                "size": 9000000,
                "digest": "sha256:\(validHashA)"
              }
            ]
          }
        ]
        """

        let pendingResult = try GitHubReleasesFeedParser.parse(
            data: Data(pendingJSON.utf8),
            allowedDownloadHosts: allowedHosts
        )
        XCTAssertEqual(pendingResult.feeds.count, 1)
        XCTAssertEqual(pendingResult.feeds.first?.version, "0.5.1")
        XCTAssertTrue(pendingResult.hasPendingDigestCandidate(newerThan: current))
        XCTAssertFalse(pendingResult.hasPendingDigestCandidate(newerThan: try XCTUnwrap(AppVersion(version: "0.6.0", build: "40"))))

        let emptyDigestJSON = """
        [
          {
            "draft": false,
            "prerelease": false,
            "assets": [
              {
                "name": "TokenTaken-0.6.0-40.dmg",
                "browser_download_url": "https://cdn.example.net/TokenTaken-0.6.0-40.dmg",
                "size": 9876543,
                "digest": ""
              }
            ]
          }
        ]
        """
        let emptyDigestResult = try GitHubReleasesFeedParser.parse(
            data: Data(emptyDigestJSON.utf8),
            allowedDownloadHosts: allowedHosts
        )
        XCTAssertTrue(emptyDigestResult.feeds.isEmpty)
        XCTAssertTrue(emptyDigestResult.hasPendingDigestCandidate(newerThan: current))

        let nonRetryableJSON = """
        [
          {
            "draft": true,
            "prerelease": false,
            "assets": [
              {
                "name": "TokenTaken-0.6.0-40.dmg",
                "browser_download_url": "https://updates.example.com/TokenTaken-0.6.0-40.dmg",
                "size": 9876543,
                "digest": null
              }
            ]
          },
          {
            "draft": false,
            "prerelease": true,
            "assets": [
              {
                "name": "TokenTaken-0.6.0-41.dmg",
                "browser_download_url": "https://updates.example.com/TokenTaken-0.6.0-41.dmg",
                "size": 9876543,
                "digest": null
              }
            ]
          },
          {
            "draft": false,
            "prerelease": false,
            "assets": [
              {
                "name": "TokenTaken-0.6.0-42.dmg",
                "browser_download_url": "https://updates.example.com/TokenTaken-0.6.0-42.dmg",
                "size": 0,
                "digest": null
              },
              {
                "name": "TokenTaken-0.6.0-43.dmg",
                "browser_download_url": "https://untrusted.example.org/TokenTaken-0.6.0-43.dmg",
                "size": 9876543,
                "digest": null
              },
              {
                "name": "TokenTaken-0.6.0-44.dmg",
                "browser_download_url": "https://updates.example.com/TokenTaken-0.6.0-44.dmg",
                "size": 9876543,
                "digest": "sha256:deadbeef"
              }
            ]
          }
        ]
        """
        let nonRetryableResult = try GitHubReleasesFeedParser.parse(
            data: Data(nonRetryableJSON.utf8),
            allowedDownloadHosts: allowedHosts
        )
        XCTAssertTrue(nonRetryableResult.feeds.isEmpty)
        XCTAssertFalse(nonRetryableResult.hasPendingDigestCandidate(newerThan: current))

        let digestlessFeed = makeFeed(version: "0.6.0", build: "40", sha256: "")
        XCTAssertNil(UpdateFeedSelection.newest(
            [digestlessFeed],
            newerThan: current,
            systemVersion: system26,
            allowedDownloadHosts: allowedHosts
        ))
    }

    func testResolvePreservesPendingDigestWithoutReportingUpToDate() throws {
        let current = try XCTUnwrap(AppVersion(version: "0.5.0", build: "39"))
        let v051 = try XCTUnwrap(AppVersion(version: "0.5.1", build: "40"))
        let v060 = try XCTUnwrap(AppVersion(version: "0.6.0", build: "41"))
        let feed051 = makeFeed(version: "0.5.1", build: "40", sha256: validHashA)
        let feed060 = makeFeed(version: "0.6.0", build: "41", sha256: validHashB)

        // Newer release still pending digest with no valid newer feed -> inconclusive .pendingDigest (never .upToDate)
        XCTAssertEqual(
            UpdateFeedSelection.resolve(
                [makeFeed(version: "0.5.0", build: "39", sha256: validHashA)],
                pendingDigestVersions: [v060],
                newerThan: current,
                systemVersion: system26,
                allowedDownloadHosts: allowedHosts
            ),
            .pendingDigest(v060)
        )

        // Intermediate valid release available while an even newer release is pending digest -> .available with newerPendingDigest = true
        XCTAssertEqual(
            UpdateFeedSelection.resolve(
                [feed051],
                pendingDigestVersions: [v060],
                newerThan: current,
                systemVersion: system26,
                allowedDownloadHosts: allowedHosts
            ),
            .available(feed051, newerPendingDigest: true)
        )

        // Valid newest release outweighs older pending digest -> .available with newerPendingDigest = false
        XCTAssertEqual(
            UpdateFeedSelection.resolve(
                [feed060],
                pendingDigestVersions: [v051],
                newerThan: current,
                systemVersion: system26,
                allowedDownloadHosts: allowedHosts
            ),
            .available(feed060, newerPendingDigest: false)
        )

        // Pending digest on current or older version only -> .upToDate
        XCTAssertEqual(
            UpdateFeedSelection.resolve(
                [],
                pendingDigestVersions: [current],
                newerThan: current,
                systemVersion: system26,
                allowedDownloadHosts: allowedHosts
            ),
            .upToDate
        )
    }

    func testUpdateChannelOrderResolutionAndInclusion() {
        XCTAssertEqual(UpdateChannel.allCases, [.stable, .preview, .beta])
        XCTAssertEqual(UpdateChannel.defaultsKey, "updateChannel")
        for channel in UpdateChannel.allCases {
            XCTAssertEqual(channel.id, channel.rawValue)
        }

        XCTAssertEqual(UpdateChannel.resolved(from: nil), .stable)
        XCTAssertEqual(UpdateChannel.resolved(from: ""), .stable)
        XCTAssertEqual(UpdateChannel.resolved(from: "stable"), .stable)
        XCTAssertEqual(UpdateChannel.resolved(from: "preview"), .preview)
        XCTAssertEqual(UpdateChannel.resolved(from: "beta"), .beta)
        XCTAssertEqual(UpdateChannel.resolved(from: "nightly"), .stable)
        XCTAssertEqual(UpdateChannel.resolved(from: "BETA"), .stable)

        XCTAssertTrue(UpdateChannel.stable.includes(.stable))
        XCTAssertFalse(UpdateChannel.stable.includes(.preview))
        XCTAssertFalse(UpdateChannel.stable.includes(.beta))

        XCTAssertTrue(UpdateChannel.preview.includes(.stable))
        XCTAssertTrue(UpdateChannel.preview.includes(.preview))
        XCTAssertFalse(UpdateChannel.preview.includes(.beta))

        XCTAssertTrue(UpdateChannel.beta.includes(.stable))
        XCTAssertTrue(UpdateChannel.beta.includes(.preview))
        XCTAssertTrue(UpdateChannel.beta.includes(.beta))
    }

    func testAppVersionPrereleaseParsingAndMalformedRejection() throws {
        let preview = try XCTUnwrap(AppVersion(version: "v0.6.0-preview.1", build: "40"))
        XCTAssertEqual(preview.marketing, [0, 6, 0])
        XCTAssertEqual(preview.prerelease, ["preview", "1"])
        XCTAssertEqual(preview.build, 40)
        XCTAssertTrue(preview.isPrerelease)
        XCTAssertEqual(preview.numericVersionString, "0.6.0")
        XCTAssertEqual(preview.releaseVersionString, "0.6.0-preview.1")
        XCTAssertEqual(preview.description, "0.6.0-preview.1 (40)")
        XCTAssertEqual(preview.channel, .preview)

        let upperPreview = try XCTUnwrap(AppVersion(version: "V0.6.0-Preview.12", build: "41"))
        XCTAssertEqual(upperPreview.prerelease, ["Preview", "12"])
        XCTAssertEqual(upperPreview.channel, .preview)

        let upperBeta = try XCTUnwrap(AppVersion(version: " 0.6.0-BETA.3 ", build: " 42 "))
        XCTAssertEqual(upperBeta.prerelease, ["BETA", "3"])
        XCTAssertEqual(upperBeta.build, 42)
        XCTAssertEqual(upperBeta.channel, .beta)

        // Valid SemVer prereleases that do not map to a supported release channel.
        let zeroOrdinal = try XCTUnwrap(AppVersion(version: "0.6.0-beta.0", build: "1"))
        XCTAssertEqual(zeroOrdinal.prerelease, ["beta", "0"])
        XCTAssertNil(zeroOrdinal.channel)

        let singleTag = try XCTUnwrap(AppVersion(version: "0.6.0-beta", build: "1"))
        XCTAssertEqual(singleTag.prerelease, ["beta"])
        XCTAssertNil(singleTag.channel)

        let threeParts = try XCTUnwrap(AppVersion(version: "0.6.0-beta.1.2", build: "1"))
        XCTAssertEqual(threeParts.prerelease, ["beta", "1", "2"])
        XCTAssertNil(threeParts.channel)

        let hyphenTag = try XCTUnwrap(AppVersion(version: "0.6.0-beta-1", build: "1"))
        XCTAssertEqual(hyphenTag.prerelease, ["beta-1"])
        XCTAssertNil(hyphenTag.channel)

        let alphaTag = try XCTUnwrap(AppVersion(version: "0.6.0-alpha.1", build: "1"))
        XCTAssertNil(alphaTag.channel)

        let rcTag = try XCTUnwrap(AppVersion(version: "0.6.0-rc.1", build: "1"))
        XCTAssertNil(rcTag.channel)

        let alphanumericLeadingZero = try XCTUnwrap(AppVersion(version: "0.6.0-01a", build: "1"))
        XCTAssertEqual(alphanumericLeadingZero.prerelease, ["01a"])
        XCTAssertNil(alphanumericLeadingZero.channel)

        // Malformed prereleases must be rejected.
        XCTAssertNil(AppVersion(version: "0.6.0-", build: "1"))
        XCTAssertNil(AppVersion(version: "0.6.0-.beta.1", build: "1"))
        XCTAssertNil(AppVersion(version: "0.6.0-beta.1.", build: "1"))
        XCTAssertNil(AppVersion(version: "0.6.0-beta..1", build: "1"))
        XCTAssertNil(AppVersion(version: "0.6.0-beta.01", build: "1"))
        XCTAssertNil(AppVersion(version: "0.6.0-00.beta", build: "1"))
        XCTAssertNil(AppVersion(version: "0.6.0-beta_1", build: "1"))
        XCTAssertNil(AppVersion(version: "0.6.0-beta.1+meta", build: "1"))
        XCTAssertNil(AppVersion(version: "0.6.0-beta. 1", build: "1"))
        XCTAssertNil(AppVersion(version: "0.6.0-β.1", build: "1"))
        XCTAssertNil(AppVersion(version: "-beta.1", build: "1"))

        // Equality and hashing use normalizedMarketing + prerelease + build.
        let shortBeta = try XCTUnwrap(AppVersion(version: "0.6-beta.1", build: "10"))
        let fullBeta = try XCTUnwrap(AppVersion(version: "0.6.0-beta.1", build: "10"))
        XCTAssertEqual(shortBeta, fullBeta)
        XCTAssertEqual(Set([shortBeta, fullBeta]).count, 1)
        XCTAssertNotEqual(fullBeta, try XCTUnwrap(AppVersion(version: "0.6.0-beta.2", build: "10")))
        XCTAssertNotEqual(fullBeta, try XCTUnwrap(AppVersion(version: "0.6.0", build: "10")))
        XCTAssertNotEqual(fullBeta, try XCTUnwrap(AppVersion(version: "0.6.0-Beta.1", build: "10")))
    }

    func testAppVersionSemVerAndBuildOrdering() throws {
        let beta1HighBuild = try XCTUnwrap(AppVersion(version: "0.6.0-beta.1", build: "999"))
        let preview1LowBuild = try XCTUnwrap(AppVersion(version: "0.6.0-preview.1", build: "1"))
        let stableLowBuild = try XCTUnwrap(AppVersion(version: "0.6.0", build: "1"))

        // beta < preview < stable even when the earlier channel has a much higher build number.
        XCTAssertLessThan(beta1HighBuild, preview1LowBuild)
        XCTAssertLessThan(preview1LowBuild, stableLowBuild)
        XCTAssertLessThan(beta1HighBuild, stableLowBuild)

        // Numeric prerelease identifiers compare numerically, not lexicographically.
        let beta2 = try XCTUnwrap(AppVersion(version: "0.6.0-beta.2", build: "100"))
        let beta10 = try XCTUnwrap(AppVersion(version: "0.6.0-beta.10", build: "1"))
        XCTAssertLessThan(beta2, beta10)

        // Build number breaks ties when marketing and prerelease are identical.
        let beta1Build40 = try XCTUnwrap(AppVersion(version: "0.6.0-beta.1", build: "40"))
        let beta1Build41 = try XCTUnwrap(AppVersion(version: "0.6.0-beta.1", build: "41"))
        XCTAssertLessThan(beta1Build40, beta1Build41)

        // SemVer identifier precedence rules: numeric < non-numeric, fewer < more, UTF-8 order.
        let numericID = try XCTUnwrap(AppVersion(version: "0.6.0-1", build: "10"))
        let nonNumericID = try XCTUnwrap(AppVersion(version: "0.6.0-alpha", build: "1"))
        let moreIDs = try XCTUnwrap(AppVersion(version: "0.6.0-alpha.1", build: "1"))
        let upperBeta = try XCTUnwrap(AppVersion(version: "0.6.0-Beta.1", build: "10"))
        let lowerBeta = try XCTUnwrap(AppVersion(version: "0.6.0-beta.1", build: "1"))
        XCTAssertLessThan(numericID, nonNumericID)
        XCTAssertLessThan(nonNumericID, moreIDs)
        XCTAssertLessThan(upperBeta, lowerBeta)

        // Next marketing prerelease is newer than previous stable, and stable never downgrades to prerelease.
        let nextBeta = try XCTUnwrap(AppVersion(version: "0.6.1-beta.1", build: "1"))
        XCTAssertLessThan(stableLowBuild, nextBeta)
        XCTAssertFalse(beta1HighBuild.isEligibleUpdate(over: stableLowBuild, channel: .beta))
        XCTAssertFalse(preview1LowBuild.isEligibleUpdate(over: stableLowBuild, channel: .beta))

        // Channel eligibility checks.
        let current = try XCTUnwrap(AppVersion(version: "0.5.0", build: "39"))
        XCTAssertFalse(beta1HighBuild.isEligibleUpdate(over: current, channel: .stable))
        XCTAssertFalse(beta1HighBuild.isEligibleUpdate(over: current, channel: .preview))
        XCTAssertTrue(beta1HighBuild.isEligibleUpdate(over: current, channel: .beta))

        XCTAssertFalse(preview1LowBuild.isEligibleUpdate(over: current, channel: .stable))
        XCTAssertTrue(preview1LowBuild.isEligibleUpdate(over: current, channel: .preview))
        XCTAssertTrue(preview1LowBuild.isEligibleUpdate(over: current, channel: .beta))

        XCTAssertTrue(stableLowBuild.isEligibleUpdate(over: preview1LowBuild, channel: .stable))
        XCTAssertTrue(stableLowBuild.isEligibleUpdate(over: preview1LowBuild, channel: .preview))
        XCTAssertTrue(stableLowBuild.isEligibleUpdate(over: preview1LowBuild, channel: .beta))

        let rc = try XCTUnwrap(AppVersion(version: "0.6.0-rc.1", build: "1"))
        XCTAssertFalse(rc.isEligibleUpdate(over: current, channel: .beta))

        // releaseChannel(for:isGitHubPrerelease:)
        XCTAssertEqual(AppVersion.releaseChannel(for: stableLowBuild, isGitHubPrerelease: false), .stable)
        XCTAssertNil(AppVersion.releaseChannel(for: stableLowBuild, isGitHubPrerelease: true))
        XCTAssertEqual(AppVersion.releaseChannel(for: preview1LowBuild, isGitHubPrerelease: true), .preview)
        XCTAssertNil(AppVersion.releaseChannel(for: preview1LowBuild, isGitHubPrerelease: false))
        XCTAssertEqual(AppVersion.releaseChannel(for: beta1HighBuild, isGitHubPrerelease: true), .beta)
        XCTAssertNil(AppVersion.releaseChannel(for: beta1HighBuild, isGitHubPrerelease: false))
        XCTAssertNil(AppVersion.releaseChannel(for: rc, isGitHubPrerelease: true))
        XCTAssertNil(AppVersion.releaseChannel(for: rc, isGitHubPrerelease: false))
    }

    func testAppVersionReleaseChannelRequiresSymmetricGitHubPrereleaseFlag() throws {
        let stable = try XCTUnwrap(AppVersion(version: "0.6.0", build: "40"))
        let preview = try XCTUnwrap(AppVersion(version: "0.6.0-preview.1", build: "41"))
        let beta = try XCTUnwrap(AppVersion(version: "0.6.0-beta.1", build: "42"))
        let unsupported = try XCTUnwrap(AppVersion(version: "0.6.0-rc.1", build: "43"))

        XCTAssertEqual(AppVersion.releaseChannel(for: stable, isGitHubPrerelease: false), .stable)
        XCTAssertNil(AppVersion.releaseChannel(for: stable, isGitHubPrerelease: true))

        XCTAssertEqual(AppVersion.releaseChannel(for: preview, isGitHubPrerelease: true), .preview)
        XCTAssertNil(AppVersion.releaseChannel(for: preview, isGitHubPrerelease: false))

        XCTAssertEqual(AppVersion.releaseChannel(for: beta, isGitHubPrerelease: true), .beta)
        XCTAssertNil(AppVersion.releaseChannel(for: beta, isGitHubPrerelease: false))

        XCTAssertNil(AppVersion.releaseChannel(for: unsupported, isGitHubPrerelease: false))
        XCTAssertNil(AppVersion.releaseChannel(for: unsupported, isGitHubPrerelease: true))
    }

    func testAppVersionFromBundleInfo() {
        XCTAssertEqual(
            AppVersion.fromBundleInfo(shortVersion: "0.6.0", releaseVersion: nil, build: "40"),
            AppVersion(version: "0.6.0", build: "40")
        )
        XCTAssertEqual(
            AppVersion.fromBundleInfo(shortVersion: "0.6.0", releaseVersion: "   ", build: "40"),
            AppVersion(version: "0.6.0", build: "40")
        )
        XCTAssertEqual(
            AppVersion.fromBundleInfo(
                shortVersion: "0.6.0",
                releaseVersion: "$(TOKEN_TAKEN_RELEASE_VERSION)",
                build: "40"
            ),
            AppVersion(version: "0.6.0", build: "40")
        )

        let preview = AppVersion.fromBundleInfo(
            shortVersion: "0.6.0",
            releaseVersion: "0.6.0-preview.2",
            build: "41"
        )
        XCTAssertEqual(preview, AppVersion(version: "0.6.0-preview.2", build: "41"))
        XCTAssertEqual(preview?.channel, .preview)

        let normalizedMatch = AppVersion.fromBundleInfo(
            shortVersion: "0.6",
            releaseVersion: "0.6.0-beta.1",
            build: "42"
        )
        XCTAssertEqual(normalizedMatch, AppVersion(version: "0.6.0-beta.1", build: "42"))

        // Mismatched marketing, prerelease shortVersion, malformed releaseVersion, or missing fields -> nil.
        XCTAssertNil(
            AppVersion.fromBundleInfo(shortVersion: "0.6.0", releaseVersion: "0.7.0-beta.1", build: "40")
        )
        XCTAssertNil(
            AppVersion.fromBundleInfo(shortVersion: "0.6.0-beta.1", releaseVersion: nil, build: "40")
        )
        XCTAssertNil(
            AppVersion.fromBundleInfo(shortVersion: "0.6.0", releaseVersion: "0.6.0-beta.01", build: "40")
        )
        XCTAssertNil(
            AppVersion.fromBundleInfo(shortVersion: nil, releaseVersion: "0.6.0", build: "40")
        )
        XCTAssertNil(
            AppVersion.fromBundleInfo(shortVersion: "0.6.0", releaseVersion: "0.6.0", build: nil)
        )
    }

    func testUpdateFeedExplicitChannelDecodingAndMismatchRejection() throws {
        let previewJSON = """
        {
          "schema_version": 1,
          "version": "0.6.0-preview.1",
          "build": "41",
          "minimum_system_version": "26.0",
          "download_url": "https://updates.example.com/TokenTaken-0.6.0-preview.1-41.dmg",
          "sha256": "\(validHashA)",
          "size": 12345678,
          "notes": "Preview release",
          "published_at": "2026-12-04T00:00:00Z",
          "channel": "preview"
        }
        """
        let previewFeed = try JSONDecoder().decode(UpdateFeed.self, from: Data(previewJSON.utf8))
        XCTAssertEqual(previewFeed.channel, .preview)
        XCTAssertEqual(previewFeed.resolvedChannel, .preview)

        let legacyStableJSON = """
        {
          "schema_version": 1,
          "version": "0.6.0",
          "build": "40",
          "minimum_system_version": "26.0",
          "download_url": "https://updates.example.com/TokenTaken-0.6.0-40.dmg",
          "sha256": "\(validHashB)",
          "size": 12345678,
          "notes": "Stable release"
        }
        """
        let legacyStableFeed = try JSONDecoder().decode(UpdateFeed.self, from: Data(legacyStableJSON.utf8))
        XCTAssertNil(legacyStableFeed.channel)
        XCTAssertEqual(legacyStableFeed.resolvedChannel, .stable)

        let mismatchedBetaAsStable = makeFeed(
            version: "0.6.0-beta.1",
            build: "42",
            sha256: validHashA,
            channel: .stable
        )
        XCTAssertNil(mismatchedBetaAsStable.resolvedChannel)

        let mismatchedStableAsBeta = makeFeed(
            version: "0.6.0",
            build: "42",
            sha256: validHashA,
            channel: .beta
        )
        XCTAssertNil(mismatchedStableAsBeta.resolvedChannel)

        let current = try XCTUnwrap(AppVersion(version: "0.5.0", build: "39"))
        XCTAssertNil(
            UpdateFeedSelection.newest(
                [mismatchedBetaAsStable, mismatchedStableAsBeta],
                newerThan: current,
                channel: .beta,
                systemVersion: system26,
                allowedDownloadHosts: allowedHosts
            )
        )

        let stable060 = makeFeed(version: "0.6.0", build: "40", sha256: validHashA, channel: .stable)
        let preview061 = makeFeed(version: "0.6.1-preview.1", build: "41", sha256: validHashA, channel: .preview)
        let beta062 = makeFeed(version: "0.6.2-beta.1", build: "42", sha256: validHashA, channel: .beta)

        XCTAssertEqual(
            UpdateFeedSelection.newest(
                [stable060, preview061, beta062],
                newerThan: current,
                channel: .stable,
                systemVersion: system26,
                allowedDownloadHosts: allowedHosts
            ),
            stable060
        )
        XCTAssertEqual(
            UpdateFeedSelection.newest(
                [stable060, preview061, beta062],
                newerThan: current,
                channel: .preview,
                systemVersion: system26,
                allowedDownloadHosts: allowedHosts
            ),
            preview061
        )
        XCTAssertEqual(
            UpdateFeedSelection.newest(
                [stable060, preview061, beta062],
                newerThan: current,
                channel: .beta,
                systemVersion: system26,
                allowedDownloadHosts: allowedHosts
            ),
            beta062
        )
    }

    func testGitHubReleasesParserChannelFilteringAndPendingDigestIsolation() throws {
        let current = try XCTUnwrap(AppVersion(version: "0.5.0", build: "39"))
        let json = """
        [
          {
            "body": "Stable 0.6.0",
            "published_at": "2026-12-03T00:00:00Z",
            "draft": false,
            "prerelease": false,
            "assets": [
              {
                "name": "TokenTaken-0.6.0-40.dmg",
                "browser_download_url": "https://updates.example.com/TokenTaken-0.6.0-40.dmg",
                "size": 10000000,
                "digest": "sha256:\(validHashA)"
              }
            ]
          },
          {
            "body": "Preview 0.6.1",
            "published_at": "2026-12-04T00:00:00Z",
            "draft": false,
            "prerelease": true,
            "assets": [
              {
                "name": "TokenTaken-0.6.1-preview.1-41.dmg",
                "browser_download_url": "https://updates.example.com/TokenTaken-0.6.1-preview.1-41.dmg",
                "size": 10000000,
                "digest": "sha256:\(validHashA)"
              }
            ]
          },
          {
            "body": "Beta 0.6.2",
            "published_at": "2026-12-05T00:00:00Z",
            "draft": false,
            "prerelease": true,
            "assets": [
              {
                "name": "TokenTaken-0.6.2-beta.1-42.dmg",
                "browser_download_url": "https://updates.example.com/TokenTaken-0.6.2-beta.1-42.dmg",
                "size": 10000000,
                "digest": "sha256:\(validHashA)"
              }
            ]
          },
          {
            "body": "Rejected prerelease with stable tag",
            "published_at": "2026-12-05T01:00:00Z",
            "draft": false,
            "prerelease": true,
            "assets": [
              {
                "name": "TokenTaken-0.7.0-50.dmg",
                "browser_download_url": "https://updates.example.com/TokenTaken-0.7.0-50.dmg",
                "size": 10000000,
                "digest": "sha256:\(validHashB)"
              }
            ]
          },
          {
            "body": "Rejected malformed hyphen beta asset",
            "published_at": "2026-12-05T02:00:00Z",
            "draft": false,
            "prerelease": true,
            "assets": [
              {
                "name": "TokenTaken-0.6.0-beta-1.dmg",
                "browser_download_url": "https://updates.example.com/TokenTaken-0.6.0-beta-1.dmg",
                "size": 10000000,
                "digest": "sha256:\(validHashB)"
              }
            ]
          },
          {
            "body": "Rejected draft beta",
            "published_at": "2026-12-05T03:00:00Z",
            "draft": true,
            "prerelease": true,
            "assets": [
              {
                "name": "TokenTaken-0.8.0-beta.1-60.dmg",
                "browser_download_url": "https://updates.example.com/TokenTaken-0.8.0-beta.1-60.dmg",
                "size": 10000000,
                "digest": "sha256:\(validHashB)"
              }
            ]
          }
        ]
        """

        let stableParsed = try GitHubReleasesFeedParser.parse(
            data: Data(json.utf8),
            allowedDownloadHosts: allowedHosts,
            channel: .stable
        )
        XCTAssertEqual(stableParsed.feeds.map(\.version), ["0.6.0"])
        XCTAssertEqual(stableParsed.feeds.map(\.channel), [.stable])

        let previewParsed = try GitHubReleasesFeedParser.parse(
            data: Data(json.utf8),
            allowedDownloadHosts: allowedHosts,
            channel: .preview
        )
        XCTAssertEqual(previewParsed.feeds.map(\.version), ["0.6.0", "0.6.1-preview.1"])
        XCTAssertEqual(previewParsed.feeds.map(\.channel), [.stable, .preview])

        let betaParsed = try GitHubReleasesFeedParser.parse(
            data: Data(json.utf8),
            allowedDownloadHosts: allowedHosts,
            channel: .beta
        )
        XCTAssertEqual(betaParsed.feeds.map(\.version), ["0.6.0", "0.6.1-preview.1", "0.6.2-beta.1"])
        XCTAssertEqual(betaParsed.feeds.map(\.channel), [.stable, .preview, .beta])

        // Beta pending digest must not poison stable or preview checks.
        let pendingBetaJSON = """
        [
          {
            "body": "Pending beta",
            "published_at": "2026-12-05T04:00:00Z",
            "draft": false,
            "prerelease": true,
            "assets": [
              {
                "name": "TokenTaken-0.7.0-beta.1-50.dmg",
                "browser_download_url": "https://updates.example.com/TokenTaken-0.7.0-beta.1-50.dmg",
                "size": 10000000,
                "digest": null
              }
            ]
          }
        ]
        """
        let pendingOnStable = try GitHubReleasesFeedParser.parse(
            data: Data(pendingBetaJSON.utf8),
            allowedDownloadHosts: allowedHosts,
            channel: .stable
        )
        XCTAssertTrue(pendingOnStable.pendingDigestVersions.isEmpty)
        XCTAssertFalse(pendingOnStable.hasPendingDigestCandidate(newerThan: current, channel: .stable))

        let pendingOnPreview = try GitHubReleasesFeedParser.parse(
            data: Data(pendingBetaJSON.utf8),
            allowedDownloadHosts: allowedHosts,
            channel: .preview
        )
        XCTAssertTrue(pendingOnPreview.pendingDigestVersions.isEmpty)
        XCTAssertFalse(pendingOnPreview.hasPendingDigestCandidate(newerThan: current, channel: .preview))

        let pendingOnBeta = try GitHubReleasesFeedParser.parse(
            data: Data(pendingBetaJSON.utf8),
            allowedDownloadHosts: allowedHosts,
            channel: .beta
        )
        let v070Beta = try XCTUnwrap(AppVersion(version: "0.7.0-beta.1", build: "50"))
        XCTAssertEqual(pendingOnBeta.pendingDigestVersions, [v070Beta])
        XCTAssertTrue(pendingOnBeta.hasPendingDigestCandidate(newerThan: current, channel: .beta))
        XCTAssertFalse(pendingOnBeta.hasPendingDigestCandidate(newerThan: current, channel: .stable))

        // Direct resolve with beta pending digest on stable channel returns .upToDate.
        XCTAssertEqual(
            UpdateFeedSelection.resolve(
                [],
                pendingDigestVersions: [v070Beta],
                newerThan: current,
                channel: .stable,
                systemVersion: system26,
                allowedDownloadHosts: allowedHosts
            ),
            .upToDate
        )
        XCTAssertEqual(
            UpdateFeedSelection.resolve(
                [],
                pendingDigestVersions: [v070Beta],
                newerThan: current,
                channel: .beta,
                systemVersion: system26,
                allowedDownloadHosts: allowedHosts
            ),
            .pendingDigest(v070Beta)
        )

        // Ineligible higher beta feed must not hide an eligible lower stable pending digest.
        let v060Stable = try XCTUnwrap(AppVersion(version: "0.6.0", build: "40"))
        let higherBetaFeed = makeFeed(version: "0.8.0-beta.1", build: "60", channel: .beta)
        let mixedResult = GitHubReleasesParseResult(
            feeds: [higherBetaFeed],
            pendingDigestVersions: [v060Stable]
        )
        XCTAssertTrue(mixedResult.hasPendingDigestCandidate(newerThan: current, channel: .stable))
        XCTAssertFalse(mixedResult.hasPendingDigestCandidate(newerThan: current, channel: .beta))
    }

    func testGitHubReleasesParserIgnoresSymmetricPrereleaseFlagConflicts() throws {
        let current = try XCTUnwrap(AppVersion(version: "0.5.0", build: "39"))
        let json = """
        [
          {
            "body": "Valid stable release",
            "published_at": "2026-12-03T00:00:00Z",
            "draft": false,
            "prerelease": false,
            "assets": [
              {
                "name": "TokenTaken-0.6.0-40.dmg",
                "browser_download_url": "https://updates.example.com/TokenTaken-0.6.0-40.dmg",
                "size": 10000000,
                "digest": "sha256:\(validHashA)"
              }
            ]
          },
          {
            "body": "Conflict: stable asset on prerelease: true",
            "published_at": "2026-12-05T01:00:00Z",
            "draft": false,
            "prerelease": true,
            "assets": [
              {
                "name": "TokenTaken-0.7.0-50.dmg",
                "browser_download_url": "https://updates.example.com/TokenTaken-0.7.0-50.dmg",
                "size": 10000000,
                "digest": "sha256:\(validHashB)"
              },
              {
                "name": "TokenTaken-0.7.0-51.dmg",
                "browser_download_url": "https://updates.example.com/TokenTaken-0.7.0-51.dmg",
                "size": 10000000,
                "digest": null
              }
            ]
          },
          {
            "body": "Conflict: preview asset on prerelease: false",
            "published_at": "2026-12-05T02:00:00Z",
            "draft": false,
            "prerelease": false,
            "assets": [
              {
                "name": "TokenTaken-0.7.1-preview.1-52.dmg",
                "browser_download_url": "https://updates.example.com/TokenTaken-0.7.1-preview.1-52.dmg",
                "size": 10000000,
                "digest": "sha256:\(validHashB)"
              },
              {
                "name": "TokenTaken-0.7.1-preview.2-53.dmg",
                "browser_download_url": "https://updates.example.com/TokenTaken-0.7.1-preview.2-53.dmg",
                "size": 10000000,
                "digest": null
              }
            ]
          },
          {
            "body": "Conflict: beta asset on prerelease: false",
            "published_at": "2026-12-05T03:00:00Z",
            "draft": false,
            "prerelease": false,
            "assets": [
              {
                "name": "TokenTaken-0.7.2-beta.1-54.dmg",
                "browser_download_url": "https://updates.example.com/TokenTaken-0.7.2-beta.1-54.dmg",
                "size": 10000000,
                "digest": "sha256:\(validHashB)"
              },
              {
                "name": "TokenTaken-0.7.2-beta.2-55.dmg",
                "browser_download_url": "https://updates.example.com/TokenTaken-0.7.2-beta.2-55.dmg",
                "size": 10000000,
                "digest": null
              }
            ]
          }
        ]
        """

        for channel in UpdateChannel.allCases {
            let parsed = try GitHubReleasesFeedParser.parse(
                data: Data(json.utf8),
                allowedDownloadHosts: allowedHosts,
                channel: channel
            )
            XCTAssertEqual(parsed.feeds.map(\.version), ["0.6.0"])
            XCTAssertEqual(parsed.feeds.map(\.channel), [.stable])
            XCTAssertTrue(parsed.pendingDigestVersions.isEmpty)
            XCTAssertFalse(parsed.hasPendingDigestCandidate(newerThan: current, channel: channel))
        }
    }

    func testEvaluateCheckFailureAndFallbackCombinations() throws {
        let current = try XCTUnwrap(AppVersion(version: "0.5.0", build: "39"))
        let sameStableFeed = makeFeed(version: "0.5.0", build: "39", sha256: validHashA, channel: .stable)
        let newerStableFeed = makeFeed(version: "0.6.0", build: "40", sha256: validHashA, channel: .stable)
        let newerPreviewFeed = makeFeed(version: "0.6.1-preview.1", build: "41", sha256: validHashB, channel: .preview)
        let pendingStableVersion = try XCTUnwrap(AppVersion(version: "0.6.0", build: "40"))
        let pendingBetaVersion = try XCTUnwrap(AppVersion(version: "0.6.1-beta.1", build: "41"))

        let emptyParsed = GitHubReleasesParseResult(feeds: [])
        let sameStableParsed = GitHubReleasesParseResult(feeds: [sameStableFeed])
        let newerStableParsed = GitHubReleasesParseResult(feeds: [newerStableFeed])
        let newerPreviewParsed = GitHubReleasesParseResult(feeds: [newerPreviewFeed])
        let pendingStableParsed = GitHubReleasesParseResult(feeds: [], pendingDigestVersions: [pendingStableVersion])
        let pendingBetaParsed = GitHubReleasesParseResult(feeds: [], pendingDigestVersions: [pendingBetaVersion])

        // 1. Both sources failed -> returns first failure message (staticFeed).
        XCTAssertEqual(
            UpdateFeedSelection.evaluateCheck(
                staticFeed: .failed("Static failed"),
                githubReleases: .failed("GitHub failed"),
                newerThan: current,
                channel: .stable,
                systemVersion: system26,
                allowedDownloadHosts: allowedHosts
            ),
            .failed("Static failed")
        )

        // 2. staticFeed failed, githubReleases succeeded with usable feeds -> checked.
        XCTAssertEqual(
            UpdateFeedSelection.evaluateCheck(
                staticFeed: .failed("Static failed"),
                githubReleases: .feeds(newerPreviewParsed),
                newerThan: current,
                channel: .preview,
                systemVersion: system26,
                allowedDownloadHosts: allowedHosts
            ),
            .checked(.available(newerPreviewFeed, newerPendingDigest: false))
        )

        // 3. staticFeed failed, githubReleases has eligible pending digest -> checked(.pendingDigest).
        XCTAssertEqual(
            UpdateFeedSelection.evaluateCheck(
                staticFeed: .failed("Static failed"),
                githubReleases: .feeds(pendingStableParsed),
                newerThan: current,
                channel: .stable,
                systemVersion: system26,
                allowedDownloadHosts: allowedHosts
            ),
            .checked(.pendingDigest(pendingStableVersion))
        )

        // 4. staticFeed failed, githubReleases has only ineligible pending digest or empty / noData -> failed.
        XCTAssertEqual(
            UpdateFeedSelection.evaluateCheck(
                staticFeed: .failed("Static failed"),
                githubReleases: .feeds(pendingBetaParsed),
                newerThan: current,
                channel: .stable,
                systemVersion: system26,
                allowedDownloadHosts: allowedHosts
            ),
            .failed("Static failed")
        )
        XCTAssertEqual(
            UpdateFeedSelection.evaluateCheck(
                staticFeed: .failed("Static failed"),
                githubReleases: .feeds(emptyParsed),
                newerThan: current,
                channel: .stable,
                systemVersion: system26,
                allowedDownloadHosts: allowedHosts
            ),
            .failed("Static failed")
        )
        XCTAssertEqual(
            UpdateFeedSelection.evaluateCheck(
                staticFeed: .failed("Static failed"),
                githubReleases: .noData,
                newerThan: current,
                channel: .beta,
                systemVersion: system26,
                allowedDownloadHosts: allowedHosts
            ),
            .failed("Static failed")
        )

        // 5. githubReleases failed, staticFeed has stale (current) Stable feed:
        //    - on .stable -> checked(.upToDate)
        //    - on .preview / .beta -> failed (never falsely report upToDate when GitHub failed)
        XCTAssertEqual(
            UpdateFeedSelection.evaluateCheck(
                staticFeed: .feeds(sameStableParsed),
                githubReleases: .failed("GitHub failed"),
                newerThan: current,
                channel: .stable,
                systemVersion: system26,
                allowedDownloadHosts: allowedHosts
            ),
            .checked(.upToDate)
        )
        XCTAssertEqual(
            UpdateFeedSelection.evaluateCheck(
                staticFeed: .feeds(sameStableParsed),
                githubReleases: .failed("GitHub failed"),
                newerThan: current,
                channel: .preview,
                systemVersion: system26,
                allowedDownloadHosts: allowedHosts
            ),
            .failed("GitHub failed")
        )
        XCTAssertEqual(
            UpdateFeedSelection.evaluateCheck(
                staticFeed: .feeds(sameStableParsed),
                githubReleases: .failed("GitHub failed"),
                newerThan: current,
                channel: .beta,
                systemVersion: system26,
                allowedDownloadHosts: allowedHosts
            ),
            .failed("GitHub failed")
        )

        // 6. githubReleases failed, staticFeed offers a strictly newer eligible Stable release:
        //    succeeds with .available across .stable, .preview, and .beta.
        for channel in UpdateChannel.allCases {
            XCTAssertEqual(
                UpdateFeedSelection.evaluateCheck(
                    staticFeed: .feeds(newerStableParsed),
                    githubReleases: .failed("GitHub failed"),
                    newerThan: current,
                    channel: channel,
                    systemVersion: system26,
                    allowedDownloadHosts: allowedHosts
                ),
                .checked(.available(newerStableFeed, newerPendingDigest: false))
            )
        }

        // 7. githubReleases failed, staticFeed has empty feeds or noData -> failed.
        XCTAssertEqual(
            UpdateFeedSelection.evaluateCheck(
                staticFeed: .feeds(emptyParsed),
                githubReleases: .failed("GitHub failed"),
                newerThan: current,
                channel: .stable,
                systemVersion: system26,
                allowedDownloadHosts: allowedHosts
            ),
            .failed("GitHub failed")
        )
        XCTAssertEqual(
            UpdateFeedSelection.evaluateCheck(
                staticFeed: .noData,
                githubReleases: .failed("GitHub failed"),
                newerThan: current,
                channel: .stable,
                systemVersion: system26,
                allowedDownloadHosts: allowedHosts
            ),
            .failed("GitHub failed")
        )

        // 8. Neither source failed -> combines feeds and resolves normally.
        XCTAssertEqual(
            UpdateFeedSelection.evaluateCheck(
                staticFeed: .feeds(newerStableParsed),
                githubReleases: .feeds(newerPreviewParsed),
                newerThan: current,
                channel: .preview,
                systemVersion: system26,
                allowedDownloadHosts: allowedHosts
            ),
            .checked(.available(newerPreviewFeed, newerPendingDigest: false))
        )
        XCTAssertEqual(
            UpdateFeedSelection.evaluateCheck(
                staticFeed: .noData,
                githubReleases: .feeds(newerPreviewParsed),
                newerThan: current,
                channel: .stable,
                systemVersion: system26,
                allowedDownloadHosts: allowedHosts
            ),
            .checked(.upToDate)
        )
        XCTAssertEqual(
            UpdateFeedSelection.evaluateCheck(
                staticFeed: .noData,
                githubReleases: .noData,
                newerThan: current,
                channel: .beta,
                systemVersion: system26,
                allowedDownloadHosts: allowedHosts
            ),
            .checked(.upToDate)
        )

        // 9. Static updates.json is Stable-only: prerelease entries in staticFeed are ignored
        //    even on Preview/Beta, and cannot mask a GitHub Releases failure on Stable.
        let misconfiguredStaticBeta = GitHubReleasesParseResult(
            feeds: [makeFeed(version: "0.7.0-beta.1", build: "50", sha256: validHashB)]
        )
        XCTAssertEqual(
            UpdateFeedSelection.evaluateCheck(
                staticFeed: .feeds(misconfiguredStaticBeta),
                githubReleases: .noData,
                newerThan: current,
                channel: .beta,
                systemVersion: system26,
                allowedDownloadHosts: allowedHosts
            ),
            .checked(.upToDate)
        )
        XCTAssertEqual(
            UpdateFeedSelection.evaluateCheck(
                staticFeed: .feeds(misconfiguredStaticBeta),
                githubReleases: .failed("GitHub failed"),
                newerThan: current,
                channel: .stable,
                systemVersion: system26,
                allowedDownloadHosts: allowedHosts
            ),
            .failed("GitHub failed")
        )
    }

    private func makeFeed(
        schemaVersion: Int = 1,
        version: String = "0.2.0",
        build: String = "10",
        minimumSystemVersion: String = "26.0",
        downloadURL: URL = URL(string: "https://updates.example.com/App-0.2.0-10.dmg")!,
        sha256: String? = nil,
        size: Int64 = 1024,
        notes: String = "Release notes",
        channel: UpdateChannel? = nil
    ) -> UpdateFeed {
        UpdateFeed(
            schemaVersion: schemaVersion,
            version: version,
            build: build,
            minimumSystemVersion: minimumSystemVersion,
            downloadURL: downloadURL,
            sha256: sha256 ?? validHashA,
            size: size,
            notes: notes,
            publishedAt: "2026-11-14T10:00:00Z",
            channel: channel
        )
    }
}
