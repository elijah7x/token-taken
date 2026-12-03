import XCTest
@testable import TokenTakenKit

final class UpdateFeedTests: XCTestCase {
    private let allowedHosts: Set<String> = ["updates.example.com", "cdn.example.net"]
    private let system26 = OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0)
    private let validHashA = String(repeating: "a", count: 64)
    private let validHashB = String(repeating: "b", count: 64)

    func testAppVersionParsingAndDescription() {
        let plain = AppVersion(version: "0.1.0", build: "29")
        XCTAssertEqual(plain?.marketing, [0, 1, 0])
        XCTAssertEqual(plain?.build, 29)
        XCTAssertEqual(plain?.description, "0.1.0 (29)")

        let withLowerV = AppVersion(version: "v0.1.0", build: "29")
        XCTAssertEqual(withLowerV, plain)

        let withUpperV = AppVersion(version: "V0.1.0", build: "29")
        XCTAssertEqual(withUpperV, plain)

        XCTAssertNil(AppVersion(version: "", build: "1"))
        XCTAssertNil(AppVersion(version: "0.1.0-beta.1", build: "1"))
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
        XCTAssertEqual(
            UpdateFeedSelection.newest(
                [feedA, matchingMirror],
                newerThan: current,
                systemVersion: system26,
                allowedDownloadHosts: allowedHosts
            ),
            feedA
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

    private func makeFeed(
        schemaVersion: Int = 1,
        version: String = "0.2.0",
        build: String = "10",
        minimumSystemVersion: String = "26.0",
        downloadURL: URL = URL(string: "https://updates.example.com/App-0.2.0-10.dmg")!,
        sha256: String? = nil,
        size: Int64 = 1024,
        notes: String = "Release notes"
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
            publishedAt: "2026-11-14T10:00:00Z"
        )
    }
}
