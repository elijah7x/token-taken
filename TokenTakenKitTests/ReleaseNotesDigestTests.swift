import XCTest
@testable import TokenTakenKit

final class ReleaseNotesDigestTests: XCTestCase {
    func testMatchesInstalledVersionGuardsAgainstStaleNotices() {
        let installed = AppVersion(version: "0.6.0", build: "40")!
        XCTAssertTrue(ReleaseNotesDigest.matchesInstalledVersion("0.6.0 (40)", installed: installed))
        XCTAssertTrue(ReleaseNotesDigest.matchesInstalledVersion("v0.6.0", installed: installed))
        XCTAssertFalse(ReleaseNotesDigest.matchesInstalledVersion("0.5.0 (38)", installed: installed))
        XCTAssertFalse(ReleaseNotesDigest.matchesInstalledVersion("0.6.0 (39)", installed: installed))
        XCTAssertFalse(ReleaseNotesDigest.matchesInstalledVersion("0.6.0-preview.1 (40)", installed: installed))
        XCTAssertFalse(ReleaseNotesDigest.matchesInstalledVersion("", installed: installed))

        let prerelease = AppVersion(version: "0.7.0-preview.2", build: "44")!
        XCTAssertTrue(ReleaseNotesDigest.matchesInstalledVersion("0.7.0-preview.2 (44)", installed: prerelease))
        XCTAssertFalse(ReleaseNotesDigest.matchesInstalledVersion("0.7.0-preview.1 (43)", installed: prerelease))

        XCTAssertTrue(
            ReleaseNotesDigest.matchesInstalledVersion("0.6.0 (40)", installed: nil, fallbackVersionText: "0.6.0")
        )
        XCTAssertFalse(
            ReleaseNotesDigest.matchesInstalledVersion("0.5.0 (38)", installed: nil, fallbackVersionText: "0.6.0")
        )
    }

    func testCategoryIdentifiersAndDigestHelpers() {
        XCTAssertEqual(ReleaseNoteCategory.allCases, [.newFeatures, .refinements, .bugFixes])
        for category in ReleaseNoteCategory.allCases {
            XCTAssertEqual(category.id, category.rawValue)
        }

        let empty = ReleaseNotesDigest(sections: [])
        XCTAssertTrue(empty.isEmpty)
        XCTAssertEqual(empty.totalBulletCount, 0)
        XCTAssertNil(empty.section(for: .newFeatures))
        XCTAssertEqual(empty.bullets(for: .newFeatures), [])
        XCTAssertEqual(empty.count(for: .newFeatures), 0)

        let digest = ReleaseNotesDigest(sections: [
            ReleaseNotesDigest.Section(category: .newFeatures, bullets: ["Channels", "S3 sync"]),
            ReleaseNotesDigest.Section(category: .bugFixes, bullets: ["Fix retry"]),
        ])
        XCTAssertFalse(digest.isEmpty)
        XCTAssertEqual(digest.totalBulletCount, 3)
        XCTAssertEqual(digest.section(for: .newFeatures)?.id, .newFeatures)
        XCTAssertEqual(digest.bullets(for: .newFeatures), ["Channels", "S3 sync"])
        XCTAssertEqual(digest.count(for: .newFeatures), 2)
        XCTAssertNil(digest.section(for: .refinements))
        XCTAssertEqual(digest.bullets(for: .refinements), [])
        XCTAssertEqual(digest.count(for: .refinements), 0)
        XCTAssertEqual(digest.count(for: .bugFixes), 1)
    }

    func testBilingualSelectionEnglishAndChinese() {
        let releaseNotes = """
        ## English

        ### New Features
        - Add bilingual release notes

        ### Bug Fixes
        - Fix cache bypass on manual update checks

        ## 简体中文

        ### 新功能
        - 新增中英文双语更新日志

        ### 问题修复
        - 修复手动检查更新时的缓存绕过问题

        ## Thanks
        - Everyone who reported bugs
        """

        XCTAssertTrue(ReleaseNotesDigest.hasChineseSection(releaseNotes))

        let english = ReleaseNotesDigest.selectedNotes(releaseNotes, languageCode: "en-US")
        XCTAssertNotNil(english)
        XCTAssertTrue(english?.contains("Add bilingual release notes") == true)
        XCTAssertFalse(english?.contains("新增中英文双语更新日志") == true)
        XCTAssertFalse(english?.contains("Everyone who reported bugs") == true)

        let chinese = ReleaseNotesDigest.selectedNotes(releaseNotes, languageCode: "zh-Hans")
        XCTAssertNotNil(chinese)
        XCTAssertTrue(chinese?.contains("新增中英文双语更新日志") == true)
        XCTAssertFalse(chinese?.contains("Add bilingual release notes") == true)
        XCTAssertFalse(chinese?.contains("Everyone who reported bugs") == true)

        let upperZH = ReleaseNotesDigest.selectedNotes(releaseNotes, languageCode: "ZH-CN")
        XCTAssertEqual(upperZH, chinese)

        let parsedZH = ReleaseNotesDigest.parse(chinese)
        XCTAssertEqual(parsedZH.sections.map(\.category), [.newFeatures, .bugFixes])
        XCTAssertEqual(parsedZH.bullets(for: .newFeatures), ["新增中英文双语更新日志"])
        XCTAssertEqual(parsedZH.bullets(for: .bugFixes), ["修复手动检查更新时的缓存绕过问题"])

        // Also support level-3 language headings as used inside CHANGELOG.md entries.
        let changelogEntryBody = """
        ### English

        #### Refinements
        - Calm relative sync times

        ### 简体中文

        #### 优化改进
        - 以相对同步时间替代旧状态标签

        ### 鸣谢
        - 社区反馈者
        """

        XCTAssertTrue(ReleaseNotesDigest.hasChineseSection(changelogEntryBody))
        let zhBody = ReleaseNotesDigest.selectedNotes(changelogEntryBody, languageCode: "zh")
        XCTAssertTrue(zhBody?.contains("以相对同步时间替代旧状态标签") == true)
        XCTAssertFalse(zhBody?.contains("社区反馈者") == true)
        XCTAssertFalse(zhBody?.contains("Calm relative sync times") == true)
    }

    func testEmptyOrHeadingOnlyChineseFallsBackToEnglish() {
        let emptyChinese = """
        ## English

        ### New Features
        - Added update channels

        ## 简体中文

        ## Thanks
        - Beta testers
        """

        XCTAssertFalse(ReleaseNotesDigest.hasChineseSection(emptyChinese))
        let selectedFromEmpty = ReleaseNotesDigest.selectedNotes(emptyChinese, languageCode: "zh-Hans")
        XCTAssertEqual(selectedFromEmpty, "### New Features\n- Added update channels")

        let headingOnlyChinese = """
        ### English

        #### Bug Fixes
        - Fixed pending digest retry

        ### 简体中文

        #### 新功能

        #### 优化改进

        #### 问题修复

        ---

        ### 鸣谢
        - 测试者
        """

        XCTAssertFalse(ReleaseNotesDigest.hasChineseSection(headingOnlyChinese))
        let selectedFromHeadingOnly = ReleaseNotesDigest.selectedNotes(headingOnlyChinese, languageCode: "zh-CN")
        XCTAssertEqual(selectedFromHeadingOnly, "#### Bug Fixes\n- Fixed pending digest retry")
    }

    func testSelectedNotesHandlesNilEmptyMonolingualAndChineseOnly() {
        XCTAssertFalse(ReleaseNotesDigest.hasChineseSection(nil))
        XCTAssertFalse(ReleaseNotesDigest.hasChineseSection("   \n  "))
        XCTAssertNil(ReleaseNotesDigest.selectedNotes(nil, languageCode: "en"))
        XCTAssertNil(ReleaseNotesDigest.selectedNotes("  \n\t  ", languageCode: "zh-Hans"))

        let monolingual = """
        ### Added
        - Local-only mode
        """
        XCTAssertFalse(ReleaseNotesDigest.hasChineseSection(monolingual))
        XCTAssertEqual(ReleaseNotesDigest.selectedNotes(monolingual, languageCode: "en"), monolingual)
        XCTAssertEqual(ReleaseNotesDigest.selectedNotes(monolingual, languageCode: "zh-Hans"), monolingual)

        let chineseOnly = """
        ## 简体中文

        ### 新功能
        - 仅中文更新说明
        """
        XCTAssertTrue(ReleaseNotesDigest.hasChineseSection(chineseOnly))
        XCTAssertEqual(
            ReleaseNotesDigest.selectedNotes(chineseOnly, languageCode: "zh-Hans"),
            "### 新功能\n- 仅中文更新说明"
        )
        // English section is empty -> falls back to trimmed raw.
        XCTAssertEqual(
            ReleaseNotesDigest.selectedNotes(chineseOnly, languageCode: "en"),
            chineseOnly
        )
    }

    func testLegacyKeepAChangelogParsingAndCanonicalOrdering() {
        let legacy = """
        ### Fixed
        - Fixed retry on pending SHA-256 digest

        ### Removed
        - Retired the Cosmos theme

        ### Changed
        - Softened sync status indicators

        ### Added
        - Added Stable, Preview, and Beta update channels
        """

        let digest = ReleaseNotesDigest.parse(legacy)
        XCTAssertEqual(digest.sections.map(\.category), [.newFeatures, .refinements, .bugFixes])
        XCTAssertEqual(digest.bullets(for: .newFeatures), [
            "Added Stable, Preview, and Beta update channels",
        ])
        XCTAssertEqual(digest.bullets(for: .refinements), [
            "Retired the Cosmos theme",
            "Softened sync status indicators",
        ])
        XCTAssertEqual(digest.bullets(for: .bugFixes), [
            "Fixed retry on pending SHA-256 digest",
        ])
    }

    func testTivanoStyleHeadingsBareBoldColonsAndBulletMarkers() {
        let englishNotes = """
        New:
        - Hyphen item
        – En-dash item

        **Improvements:**
        — Em-dash item
        * Asterisk item

        **Bugs**:
        • Bullet dot item
        """

        let englishDigest = ReleaseNotesDigest.parse(englishNotes)
        XCTAssertEqual(englishDigest.bullets(for: .newFeatures), ["Hyphen item", "En-dash item"])
        XCTAssertEqual(englishDigest.bullets(for: .refinements), ["Em-dash item", "Asterisk item"])
        XCTAssertEqual(englishDigest.bullets(for: .bugFixes), ["Bullet dot item"])

        let chineseNotes = """
        新增：
        - 第一项功能

        **优化：**
        • 调整设置字号

        变更
        * 简化托盘层级

        移除：
        – 移除冗余阴影

        修复：
        - 修正关闭按钮位置
        """

        let chineseDigest = ReleaseNotesDigest.parse(chineseNotes)
        XCTAssertEqual(chineseDigest.bullets(for: .newFeatures), ["第一项功能"])
        XCTAssertEqual(chineseDigest.bullets(for: .refinements), ["调整设置字号", "简化托盘层级", "移除冗余阴影"])
        XCTAssertEqual(chineseDigest.bullets(for: .bugFixes), ["修正关闭按钮位置"])
    }

    func testMarkdownStrippingEmptyBulletsAndCaseInsensitiveDeduplication() {
        let notes = """
        ### New Features
        - Added **Stable** and `Preview` channels ([ADR-0026](docs/decisions/0026-update-channels.md))
        -   added **stable** and `preview` channels ([ADR-0026](https://example.com/adr))
        - Preserved [v2] bracket label and [Swift](https://en.wikipedia.org/wiki/Swift_(programming_language)) link
        - [**`TokenTakenKit`**](https://example.com) parser
        -
        - ****
        - []()

        ### Refinements
        - Preserved [v2] bracket label and [Swift](https://en.wikipedia.org/wiki/Swift_(programming_language)) link
        - Cleaned `double` and **bold** text
        - CLEANED `double` and **bold** TEXT
        """

        let digest = ReleaseNotesDigest.parse(notes)
        XCTAssertEqual(digest.bullets(for: .newFeatures), [
            "Added Stable and Preview channels (ADR-0026)",
            "Preserved [v2] bracket label and Swift link",
            "TokenTakenKit parser",
        ])
        XCTAssertEqual(digest.bullets(for: .refinements), [
            "Preserved [v2] bracket label and Swift link",
            "Cleaned double and bold text",
        ])
        XCTAssertNil(digest.section(for: .bugFixes))
        XCTAssertEqual(digest.totalBulletCount, 5)
    }

    func testThanksAndUnknownHeadingsResetCurrentCategory() {
        let notes = """
        ### New Features
        - Added What's New view

        ### Thanks
        - @alice
        - @bob

        ### Bug Fixes
        - Fixed crash on empty notes

        **鸣谢：**
        - 社区贡献者

        ### Security
        - Hardened signature check

        ### Refinements
        - Flattened settings trays
        """

        let digest = ReleaseNotesDigest.parse(notes)
        XCTAssertEqual(digest.bullets(for: .newFeatures), ["Added What's New view"])
        XCTAssertEqual(digest.bullets(for: .refinements), ["Flattened settings trays"])
        XCTAssertEqual(digest.bullets(for: .bugFixes), ["Fixed crash on empty notes"])
        XCTAssertEqual(digest.totalBulletCount, 3)
        XCTAssertTrue(digest.hasUnparsedContent)
        XCTAssertFalse(digest.isStructuredOnly)
    }

    func testUnparsedContentDistinguishesThanksFromCustomSectionsAndProse() {
        let structuredWithThanks = """
        ## Token Taken 0.6.0

        ### New features
        - Update channels in Settings.

        ### Thanks
        - @alice
        """
        let cleanDigest = ReleaseNotesDigest.parse(structuredWithThanks)
        XCTAssertFalse(cleanDigest.hasUnparsedContent)
        XCTAssertTrue(cleanDigest.isStructuredOnly)

        let mixedHighlights = """
        ### Highlights
        - Major settings refresh.

        ### Bug fixes
        - Fixed cache staleness on manual checks.
        """
        let mixedDigest = ReleaseNotesDigest.parse(mixedHighlights)
        XCTAssertEqual(mixedDigest.bullets(for: .bugFixes), ["Fixed cache staleness on manual checks."])
        XCTAssertTrue(mixedDigest.hasUnparsedContent)
        XCTAssertFalse(mixedDigest.isStructuredOnly)

        let proseAndFixes = """
        Requires macOS 26 or later.

        ### Bug fixes
        - Fixed crash on launch.
        """
        let proseDigest = ReleaseNotesDigest.parse(proseAndFixes)
        XCTAssertTrue(proseDigest.hasUnparsedContent)
        XCTAssertFalse(proseDigest.isStructuredOnly)
    }

    func testParseChangelogSkipsUnreleasedEmptyBodiesAndSupportsPrereleases() throws {
        let changelog = """
        # Changelog

        ## [Unreleased]

        ### English
        #### New Features
        - Work in progress

        ## [0.6.0] - 2026-12-06

        ### English
        #### New Features
        - Stable 0.6.0

        ### 简体中文
        #### 新功能
        - 0.6.0 正式版

        ## [0.6.0-preview.1] - 2026-12-05

        ### New Features
        - First preview

        ## [0.6.0-beta.2] - 2026-12-04

        ### Bug Fixes
        - Beta fix

        ## [0.5.1] - 2026-12-03

        ## [0.5.0]

        ### Added
        - S3 sync
        """

        let entries = ReleaseNotesDigest.parseChangelog(changelog)
        XCTAssertEqual(entries.map(\.versionText), [
            "0.6.0",
            "0.6.0-preview.1",
            "0.6.0-beta.2",
            "0.5.0",
        ])

        XCTAssertEqual(entries[0].version, try XCTUnwrap(AppVersion(string: "0.6.0")))
        XCTAssertEqual(entries[0].version.channel, .stable)
        XCTAssertTrue(ReleaseNotesDigest.hasChineseSection(entries[0].body))

        XCTAssertEqual(entries[1].version, try XCTUnwrap(AppVersion(string: "0.6.0-preview.1")))
        XCTAssertEqual(entries[1].version.prerelease, ["preview", "1"])
        XCTAssertEqual(entries[1].version.channel, .preview)

        XCTAssertEqual(entries[2].version, try XCTUnwrap(AppVersion(string: "0.6.0-beta.2")))
        XCTAssertEqual(entries[2].version.prerelease, ["beta", "2"])
        XCTAssertEqual(entries[2].version.channel, .beta)

        XCTAssertEqual(entries[3].version, try XCTUnwrap(AppVersion(string: "0.5.0")))
        XCTAssertEqual(entries[3].body, "### Added\n- S3 sync")

        // CRLF line endings should parse identically.
        let crlfEntries = ReleaseNotesDigest.parseChangelog(changelog.replacingOccurrences(of: "\n", with: "\r\n"))
        XCTAssertEqual(crlfEntries, entries)
    }

    func testEntryForVersionTextMatchingWithAndWithoutBuildSuffix() {
        let changelog = """
        ## [Unreleased]

        - Draft item

        ## [0.6.0] - 2026-12-06

        ### New Features
        - Stable release

        ## [0.6.0-preview.1] - 2026-12-05

        ### New Features
        - Preview release

        ## [0.6.0-beta.2] - 2026-12-04

        ### Bug Fixes
        - Beta fix
        """

        XCTAssertEqual(
            ReleaseNotesDigest.entry(forVersionText: "0.6.0", in: changelog)?.versionText,
            "0.6.0"
        )
        XCTAssertEqual(
            ReleaseNotesDigest.entry(forVersionText: "0.6.0 (40)", in: changelog)?.versionText,
            "0.6.0"
        )
        XCTAssertEqual(
            ReleaseNotesDigest.entry(forVersionText: "v0.6.0 (40)", in: changelog)?.versionText,
            "0.6.0"
        )
        XCTAssertEqual(
            ReleaseNotesDigest.entry(forVersionText: "V0.6 (40)", in: changelog)?.versionText,
            "0.6.0"
        )
        XCTAssertEqual(
            ReleaseNotesDigest.entry(forVersionText: "0.6.0-preview.1 (42)", in: changelog)?.versionText,
            "0.6.0-preview.1"
        )
        XCTAssertEqual(
            ReleaseNotesDigest.entry(forVersionText: "v0.6.0-PREVIEW.1 (42)", in: changelog)?.versionText,
            "0.6.0-preview.1"
        )
        XCTAssertEqual(
            ReleaseNotesDigest.entry(forVersionText: "0.6.0-beta.2", in: changelog)?.versionText,
            "0.6.0-beta.2"
        )

        XCTAssertNil(ReleaseNotesDigest.entry(forVersionText: "Unreleased", in: changelog))
        XCTAssertNil(ReleaseNotesDigest.entry(forVersionText: "vv0.6.0", in: changelog))
        XCTAssertNil(ReleaseNotesDigest.entry(forVersionText: "0.7.0 (50)", in: changelog))
        XCTAssertNil(ReleaseNotesDigest.entry(forVersionText: "   ", in: changelog))

        // Stable version must not match a prerelease entry.
        let prereleaseOnly = """
        ## [0.7.0-preview.1] - 2026-12-07

        ### New Features
        - Preview only
        """
        XCTAssertNil(ReleaseNotesDigest.entry(forVersionText: "0.7.0 (50)", in: prereleaseOnly))
    }

    func testResolvedNotesPrefersBundledChineseWhenRemoteNotesAreEnglishOnly() {
        let englishOnlyRemote = """
        ### New Features
        - Remote English feature
        """

        let bilingualRemote = """
        ## English

        ### New Features
        - Remote English feature

        ## 简体中文

        ### 新功能
        - 远端中文功能
        """

        let bundledChangelog = """
        ## [0.6.0] - 2026-12-06

        ### English

        #### New Features
        - Bundled English feature

        ### 简体中文

        #### 新功能
        - 内置中文功能

        ## [0.5.0] - 2026-12-02

        ### Added
        - Legacy English-only bundled entry
        """

        // Persisted English-only remote notes + Chinese UI -> prefer bundled Chinese entry.
        let zhFromBundled = ReleaseNotesDigest.resolvedNotes(
            remoteNotes: englishOnlyRemote,
            bundledChangelog: bundledChangelog,
            versionText: "0.6.0 (40)",
            languageCode: "zh-Hans"
        )
        XCTAssertEqual(zhFromBundled, "#### 新功能\n- 内置中文功能")

        // English UI keeps non-empty remote notes.
        let enFromRemote = ReleaseNotesDigest.resolvedNotes(
            remoteNotes: englishOnlyRemote,
            bundledChangelog: bundledChangelog,
            versionText: "0.6.0 (40)",
            languageCode: "en"
        )
        XCTAssertEqual(enFromRemote, "### New Features\n- Remote English feature")

        // Bilingual remote notes already have Chinese -> use remote Chinese rather than bundled.
        let zhFromBilingualRemote = ReleaseNotesDigest.resolvedNotes(
            remoteNotes: bilingualRemote,
            bundledChangelog: bundledChangelog,
            versionText: "0.6.0 (40)",
            languageCode: "zh-CN"
        )
        XCTAssertEqual(zhFromBilingualRemote, "### 新功能\n- 远端中文功能")

        // Bundled entry lacks Chinese -> fall back to English-only remote notes.
        let zhFallbackToRemote = ReleaseNotesDigest.resolvedNotes(
            remoteNotes: englishOnlyRemote,
            bundledChangelog: bundledChangelog,
            versionText: "0.5.0 (39)",
            languageCode: "zh-Hans"
        )
        XCTAssertEqual(zhFallbackToRemote, "### New Features\n- Remote English feature")

        // Missing or empty remote notes -> use bundled entry for both English and Chinese.
        let enWhenRemoteNil = ReleaseNotesDigest.resolvedNotes(
            remoteNotes: nil,
            bundledChangelog: bundledChangelog,
            versionText: "0.6.0 (40)",
            languageCode: "en"
        )
        XCTAssertEqual(enWhenRemoteNil, "#### New Features\n- Bundled English feature")

        let zhWhenRemoteEmpty = ReleaseNotesDigest.resolvedNotes(
            remoteNotes: "   \n ",
            bundledChangelog: bundledChangelog,
            versionText: "0.6.0 (40)",
            languageCode: "zh-Hans"
        )
        XCTAssertEqual(zhWhenRemoteEmpty, "#### 新功能\n- 内置中文功能")

        // Neither remote nor matching bundled entry -> nil.
        let noneAvailable = ReleaseNotesDigest.resolvedNotes(
            remoteNotes: nil,
            bundledChangelog: bundledChangelog,
            versionText: "0.9.0 (99)",
            languageCode: "zh-Hans"
        )
        XCTAssertNil(noneAvailable)
    }
}
