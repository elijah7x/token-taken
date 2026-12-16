import Foundation
import XCTest
@testable import TokenTakenKit

private struct ShareInscriptionsCatalogDocument: Decodable {
    let sourceLanguage: String
    let strings: [String: ShareInscriptionsCatalogEntry]
    let version: String
}

private struct ShareInscriptionsCatalogEntry: Decodable {
    let extractionState: String?
    let localizations: [String: ShareInscriptionsLocalization]?
}

private struct ShareInscriptionsLocalization: Decodable {
    let stringUnit: ShareInscriptionsStringUnit?
}

private struct ShareInscriptionsStringUnit: Decodable {
    let state: String
    let value: String
}

final class ShareCopyEngineTests: XCTestCase {
    private let referenceDate = Date(timeIntervalSince1970: 1_762_646_400)

    private func makeContext(
        period: Period = .week,
        totalTokens: Int64 = 0,
        outputTokens: Int64 = 0,
        cacheReadTokens: Int64 = 0,
        reasoningTokens: Int64 = 0,
        isSingleItemScope: Bool = false,
        isFieldTheme: Bool = false,
        rankedItems: [ShareCopyItem] = [],
        activeSourceCount: Int = 0,
        activeModelCount: Int = 0
    ) -> ShareCopyContext {
        ShareCopyContext(
            period: period,
            start: referenceDate,
            totalTokens: totalTokens,
            outputTokens: outputTokens,
            cacheReadTokens: cacheReadTokens,
            reasoningTokens: reasoningTokens,
            isSingleItemScope: isSingleItemScope,
            isFieldTheme: isFieldTheme,
            rankedItems: rankedItems,
            activeSourceCount: activeSourceCount,
            activeModelCount: activeModelCount
        )
    }

    private func makeRichContext(isFieldTheme: Bool = false) -> ShareCopyContext {
        makeContext(
            period: .week,
            totalTokens: 150_000_000,
            outputTokens: 300_000,
            cacheReadTokens: 140_000_000,
            reasoningTokens: 200_000,
            isSingleItemScope: false,
            isFieldTheme: isFieldTheme,
            rankedItems: [
                ShareCopyItem(id: "claude", name: "Claude Code", tokens: 75_000_000),
                ShareCopyItem(id: "codex", name: "Codex", tokens: 55_000_000),
                ShareCopyItem(id: "opencode", name: "OpenCode", tokens: 16_000_000),
                ShareCopyItem(id: "cursor", name: "Cursor", tokens: 4_000_000),
            ],
            activeSourceCount: 5,
            activeModelCount: 6
        )
    }

    private func extractPlaceholders(in text: String) throws -> Set<String> {
        let regex = try NSRegularExpression(pattern: #"\{([^{}]+)\}"#)
        let range = NSRange(text.startIndex..., in: text)
        var placeholders = Set<String>()
        for match in regex.matches(in: text, range: range) {
            if let captureRange = Range(match.range(at: 1), in: text) {
                placeholders.insert(String(text[captureRange]))
            }
        }
        return placeholders
    }

    // MARK: - Rule Eligibility & Thresholds

    func testPhysicalRuleThresholds() {
        XCTAssertFalse(ShareCopyEngine.isEligible(.physicalGeneral, for: makeContext(totalTokens: 0)))
        XCTAssertFalse(ShareCopyEngine.isEligible(.physicalGeneral, for: makeContext(totalTokens: 49_999)))
        XCTAssertTrue(ShareCopyEngine.isEligible(.physicalGeneral, for: makeContext(totalTokens: 50_000)))

        XCTAssertFalse(ShareCopyEngine.isEligible(.physicalHeavy, for: makeContext(totalTokens: 4_999_999)))
        XCTAssertTrue(ShareCopyEngine.isEligible(.physicalHeavy, for: makeContext(totalTokens: 5_000_000)))

        XCTAssertFalse(ShareCopyEngine.isEligible(.physicalMassive, for: makeContext(totalTokens: 99_999_999)))
        XCTAssertTrue(ShareCopyEngine.isEligible(.physicalMassive, for: makeContext(totalTokens: 100_000_000)))

        // Below 200_000 fails even at >95% cache read ratio.
        XCTAssertFalse(ShareCopyEngine.isEligible(
            .physicalContextWear,
            for: makeContext(totalTokens: 199_999, cacheReadTokens: 190_000)
        ))
        // At 200_000, 89% and 89.9995% fail while exact 90% passes.
        XCTAssertFalse(ShareCopyEngine.isEligible(
            .physicalContextWear,
            for: makeContext(totalTokens: 200_000, cacheReadTokens: 178_000)
        ))
        XCTAssertFalse(ShareCopyEngine.isEligible(
            .physicalContextWear,
            for: makeContext(totalTokens: 200_000, cacheReadTokens: 179_999)
        ))
        XCTAssertTrue(ShareCopyEngine.isEligible(
            .physicalContextWear,
            for: makeContext(totalTokens: 200_000, cacheReadTokens: 180_000)
        ))
        XCTAssertTrue(ShareCopyEngine.isEligible(
            .physicalContextWear,
            for: makeContext(totalTokens: 200_000, cacheReadTokens: 195_000)
        ))
    }

    func testWorkplaceContrastEligibilityAndBoundaries() {
        // Requires at least 2 positive-token items.
        XCTAssertFalse(ShareCopyEngine.isEligible(.workplaceContrast, for: makeContext(rankedItems: [])))
        XCTAssertFalse(ShareCopyEngine.isEligible(
            .workplaceContrast,
            for: makeContext(rankedItems: [ShareCopyItem(id: "claude", name: "Claude Code", tokens: 100_000)])
        ))
        XCTAssertFalse(ShareCopyEngine.isEligible(
            .workplaceContrast,
            for: makeContext(rankedItems: [
                ShareCopyItem(id: "claude", name: "Claude Code", tokens: 100_000),
                ShareCopyItem(id: "codex", name: "Codex", tokens: 0),
            ])
        ))

        // Exact 15x ratio passes (topShare = 15/16 >= 0.45, quietShare = 1/16 = 0.0625 <= 0.08).
        XCTAssertTrue(ShareCopyEngine.isEligible(
            .workplaceContrast,
            for: makeContext(rankedItems: [
                ShareCopyItem(id: "claude", name: "Claude Code", tokens: 15_000),
                ShareCopyItem(id: "codex", name: "Codex", tokens: 1_000),
            ])
        ))
        // Just below 15x fails even with high topShare and low quietShare.
        XCTAssertFalse(ShareCopyEngine.isEligible(
            .workplaceContrast,
            for: makeContext(rankedItems: [
                ShareCopyItem(id: "claude", name: "Claude Code", tokens: 14_999),
                ShareCopyItem(id: "codex", name: "Codex", tokens: 1_000),
            ])
        ))

        // Unsorted rankedItems are sorted internally before comparison.
        XCTAssertTrue(ShareCopyEngine.isEligible(
            .workplaceContrast,
            for: makeContext(rankedItems: [
                ShareCopyItem(id: "codex", name: "Codex", tokens: 1_000),
                ShareCopyItem(id: "claude", name: "Claude Code", tokens: 20_000),
            ])
        ))

        // Exact topShare == 0.45 passes while topShare == 0.44 fails.
        XCTAssertTrue(ShareCopyEngine.isEligible(
            .workplaceContrast,
            for: makeContext(rankedItems: [
                ShareCopyItem(id: "a", name: "Alpha", tokens: 450),
                ShareCopyItem(id: "b", name: "Beta", tokens: 300),
                ShareCopyItem(id: "c", name: "Gamma", tokens: 220),
                ShareCopyItem(id: "d", name: "Delta", tokens: 30),
            ])
        ))
        XCTAssertFalse(ShareCopyEngine.isEligible(
            .workplaceContrast,
            for: makeContext(rankedItems: [
                ShareCopyItem(id: "a", name: "Alpha", tokens: 440),
                ShareCopyItem(id: "b", name: "Beta", tokens: 310),
                ShareCopyItem(id: "c", name: "Gamma", tokens: 230),
                ShareCopyItem(id: "d", name: "Delta", tokens: 20),
            ])
        ))

        // quietShare > 0.08 fails.
        XCTAssertFalse(ShareCopyEngine.isEligible(
            .workplaceContrast,
            for: makeContext(rankedItems: [
                ShareCopyItem(id: "a", name: "Alpha", tokens: 910),
                ShareCopyItem(id: "b", name: "Beta", tokens: 90),
            ])
        ))

        // Colliding shortened display names fail even when ratios & shares pass.
        XCTAssertFalse(ShareCopyEngine.isEligible(
            .workplaceContrast,
            for: makeContext(rankedItems: [
                ShareCopyItem(id: "m1", name: "anthropic/claude-sonnet-4-5-20250929", tokens: 95_000),
                ShareCopyItem(id: "m2", name: "claude-sonnet-4-5", tokens: 5_000),
            ])
        ))
        // Same ratios with distinct shortened names pass.
        XCTAssertTrue(ShareCopyEngine.isEligible(
            .workplaceContrast,
            for: makeContext(rankedItems: [
                ShareCopyItem(id: "m1", name: "anthropic/claude-sonnet-4-5-20250929", tokens: 95_000),
                ShareCopyItem(id: "m2", name: "claude-haiku-4-5", tokens: 5_000),
            ])
        ))

        // Blank names and ids fail.
        XCTAssertFalse(ShareCopyEngine.isEligible(
            .workplaceContrast,
            for: makeContext(rankedItems: [
                ShareCopyItem(id: "  ", name: "   ", tokens: 95_000),
                ShareCopyItem(id: "codex", name: "Codex", tokens: 5_000),
            ])
        ))

        // Overflow guard on quiet * 15 returns false safely without trapping.
        XCTAssertFalse(ShareCopyEngine.isEligible(
            .workplaceContrast,
            for: makeContext(rankedItems: [
                ShareCopyItem(id: "a", name: "Alpha", tokens: 1_000_000_000_000_000_000),
                ShareCopyItem(id: "b", name: "Beta", tokens: 700_000_000_000_000_000),
            ])
        ))
    }

    func testWorkplaceSoloAnyAndSoloSkewedEligibility() {
        let empty = makeContext(rankedItems: [])
        XCTAssertFalse(ShareCopyEngine.isEligible(.workplaceSoloAny, for: empty))
        XCTAssertFalse(ShareCopyEngine.isEligible(.workplaceSoloSkewed, for: empty))

        // 1 item at 100%: soloAny passes, soloSkewed fails.
        let singleItem = makeContext(rankedItems: [
            ShareCopyItem(id: "claude", name: "Claude Code", tokens: 100_000),
        ])
        XCTAssertTrue(ShareCopyEngine.isEligible(.workplaceSoloAny, for: singleItem))
        XCTAssertFalse(ShareCopyEngine.isEligible(.workplaceSoloSkewed, for: singleItem))

        // Second item with 0 tokens is ignored, so positive.count == 1.
        let singlePositive = makeContext(rankedItems: [
            ShareCopyItem(id: "claude", name: "Claude Code", tokens: 100_000),
            ShareCopyItem(id: "codex", name: "Codex", tokens: 0),
        ])
        XCTAssertTrue(ShareCopyEngine.isEligible(.workplaceSoloAny, for: singlePositive))
        XCTAssertFalse(ShareCopyEngine.isEligible(.workplaceSoloSkewed, for: singlePositive))

        // 2 items at 80/20: both pass.
        let split8020 = makeContext(rankedItems: [
            ShareCopyItem(id: "claude", name: "Claude Code", tokens: 80_000),
            ShareCopyItem(id: "codex", name: "Codex", tokens: 20_000),
        ])
        XCTAssertTrue(ShareCopyEngine.isEligible(.workplaceSoloAny, for: split8020))
        XCTAssertTrue(ShareCopyEngine.isEligible(.workplaceSoloSkewed, for: split8020))

        // 2 items at 79/21: both fail.
        let split7921 = makeContext(rankedItems: [
            ShareCopyItem(id: "claude", name: "Claude Code", tokens: 79_000),
            ShareCopyItem(id: "codex", name: "Codex", tokens: 21_000),
        ])
        XCTAssertFalse(ShareCopyEngine.isEligible(.workplaceSoloAny, for: split7921))
        XCTAssertFalse(ShareCopyEngine.isEligible(.workplaceSoloSkewed, for: split7921))

        // Whitespace-only name and id fail.
        let unnamed = makeContext(rankedItems: [
            ShareCopyItem(id: "   ", name: "", tokens: 100_000),
            ShareCopyItem(id: "codex", name: "Codex", tokens: 10_000),
        ])
        XCTAssertFalse(ShareCopyEngine.isEligible(.workplaceSoloAny, for: unnamed))
        XCTAssertFalse(ShareCopyEngine.isEligible(.workplaceSoloSkewed, for: unnamed))
    }

    func testWorkplaceRivalsEligibilityAndBoundaries() {
        // Requires at least 2 positive items.
        XCTAssertFalse(ShareCopyEngine.isEligible(
            .workplaceRivals,
            for: makeContext(rankedItems: [ShareCopyItem(id: "claude", name: "Claude Code", tokens: 100)])
        ))

        // Ratio boundary: second/first == 0.65 passes; 0.64 fails.
        XCTAssertTrue(ShareCopyEngine.isEligible(
            .workplaceRivals,
            for: makeContext(rankedItems: [
                ShareCopyItem(id: "a", name: "Claude Code", tokens: 100),
                ShareCopyItem(id: "b", name: "Codex", tokens: 65),
            ])
        ))
        XCTAssertFalse(ShareCopyEngine.isEligible(
            .workplaceRivals,
            for: makeContext(rankedItems: [
                ShareCopyItem(id: "a", name: "Claude Code", tokens: 100),
                ShareCopyItem(id: "b", name: "Codex", tokens: 64),
            ])
        ))

        // Combined share boundary: (first + second)/total == 0.60 passes; 0.599 fails.
        XCTAssertTrue(ShareCopyEngine.isEligible(
            .workplaceRivals,
            for: makeContext(rankedItems: [
                ShareCopyItem(id: "a", name: "Alpha", tokens: 300),
                ShareCopyItem(id: "b", name: "Beta", tokens: 300),
                ShareCopyItem(id: "c", name: "Gamma", tokens: 200),
                ShareCopyItem(id: "d", name: "Delta", tokens: 200),
            ])
        ))
        XCTAssertFalse(ShareCopyEngine.isEligible(
            .workplaceRivals,
            for: makeContext(rankedItems: [
                ShareCopyItem(id: "a", name: "Alpha", tokens: 300),
                ShareCopyItem(id: "b", name: "Beta", tokens: 299),
                ShareCopyItem(id: "c", name: "Gamma", tokens: 201),
                ShareCopyItem(id: "d", name: "Delta", tokens: 200),
            ])
        ))

        // Exact simultaneous boundary: 65/100 == 0.65 and (100+65)/275 == 0.60.
        XCTAssertTrue(ShareCopyEngine.isEligible(
            .workplaceRivals,
            for: makeContext(rankedItems: [
                ShareCopyItem(id: "a", name: "Alpha", tokens: 100),
                ShareCopyItem(id: "b", name: "Beta", tokens: 65),
                ShareCopyItem(id: "c", name: "Gamma", tokens: 55),
                ShareCopyItem(id: "d", name: "Delta", tokens: 55),
            ])
        ))

        // Distinct shortened names required.
        XCTAssertFalse(ShareCopyEngine.isEligible(
            .workplaceRivals,
            for: makeContext(rankedItems: [
                ShareCopyItem(id: "m1", name: "openai/gpt-5-2026-01-15", tokens: 500),
                ShareCopyItem(id: "m2", name: "gpt-5", tokens: 450),
            ])
        ))
        XCTAssertTrue(ShareCopyEngine.isEligible(
            .workplaceRivals,
            for: makeContext(rankedItems: [
                ShareCopyItem(id: "m1", name: "openai/gpt-5-2026-01-15", tokens: 500),
                ShareCopyItem(id: "m2", name: "gpt-5-mini", tokens: 450),
            ])
        ))
    }

    func testWorkplaceEnsembleSourcesAndModelsEligibility() {
        XCTAssertFalse(ShareCopyEngine.isEligible(
            .workplaceEnsembleSources,
            for: makeContext(isSingleItemScope: false, activeSourceCount: 3)
        ))
        XCTAssertTrue(ShareCopyEngine.isEligible(
            .workplaceEnsembleSources,
            for: makeContext(isSingleItemScope: false, activeSourceCount: 4)
        ))
        XCTAssertFalse(ShareCopyEngine.isEligible(
            .workplaceEnsembleSources,
            for: makeContext(isSingleItemScope: true, activeSourceCount: 4)
        ))
        XCTAssertFalse(ShareCopyEngine.isEligible(
            .workplaceEnsembleSources,
            for: makeContext(isSingleItemScope: true, activeSourceCount: 7)
        ))

        XCTAssertFalse(ShareCopyEngine.isEligible(
            .workplaceEnsembleModels,
            for: makeContext(isSingleItemScope: false, activeModelCount: 4)
        ))
        XCTAssertTrue(ShareCopyEngine.isEligible(
            .workplaceEnsembleModels,
            for: makeContext(isSingleItemScope: false, activeModelCount: 5)
        ))
        XCTAssertFalse(ShareCopyEngine.isEligible(
            .workplaceEnsembleModels,
            for: makeContext(isSingleItemScope: true, activeModelCount: 5)
        ))
        XCTAssertFalse(ShareCopyEngine.isEligible(
            .workplaceEnsembleModels,
            for: makeContext(isSingleItemScope: true, activeModelCount: 9)
        ))
    }

    func testDevRuleThresholds() {
        XCTAssertFalse(ShareCopyEngine.isEligible(.devGeneral, for: makeContext(totalTokens: 49_999)))
        XCTAssertTrue(ShareCopyEngine.isEligible(.devGeneral, for: makeContext(totalTokens: 50_000)))

        XCTAssertFalse(ShareCopyEngine.isEligible(.devBigScale, for: makeContext(totalTokens: 4_999_999)))
        XCTAssertTrue(ShareCopyEngine.isEligible(.devBigScale, for: makeContext(totalTokens: 5_000_000)))

        // Below 100_000 reasoning tokens fails even at 100% reasoning share.
        XCTAssertFalse(ShareCopyEngine.isEligible(
            .devReasoning,
            for: makeContext(outputTokens: 0, reasoningTokens: 99_999)
        ))
        XCTAssertFalse(ShareCopyEngine.isEligible(
            .devReasoning,
            for: makeContext(outputTokens: 100_000, reasoningTokens: 99_999)
        ))
        // 100_000 / (400_000 + 100_000) == 20% fails; 100_000 / 400_001 fails.
        XCTAssertFalse(ShareCopyEngine.isEligible(
            .devReasoning,
            for: makeContext(outputTokens: 400_000, reasoningTokens: 100_000)
        ))
        XCTAssertFalse(ShareCopyEngine.isEligible(
            .devReasoning,
            for: makeContext(outputTokens: 300_001, reasoningTokens: 100_000)
        ))
        // 100_000 / (300_000 + 100_000) == 25% passes.
        XCTAssertTrue(ShareCopyEngine.isEligible(
            .devReasoning,
            for: makeContext(outputTokens: 300_000, reasoningTokens: 100_000)
        ))
        XCTAssertTrue(ShareCopyEngine.isEligible(
            .devReasoning,
            for: makeContext(outputTokens: 0, reasoningTokens: 100_000)
        ))
    }

    func testUnderstatedAndFieldPoeticEligibilityAndRuleCount() {
        XCTAssertEqual(ShareCopyRule.allCases.count, 16)

        let zeroContext = makeContext(totalTokens: 0, isFieldTheme: false)
        for rule in ShareCopyRule.allCases {
            switch rule {
            case .understatedGeneral, .understatedPeriod:
                XCTAssertTrue(ShareCopyEngine.isEligible(rule, for: zeroContext), "Expected \(rule) eligible at zero usage")
            default:
                XCTAssertFalse(ShareCopyEngine.isEligible(rule, for: zeroContext), "Expected \(rule) ineligible at zero usage")
            }
        }

        let fieldZeroContext = makeContext(totalTokens: 0, isFieldTheme: true)
        XCTAssertTrue(ShareCopyEngine.isEligible(.fieldPoetic, for: fieldZeroContext))
        XCTAssertTrue(ShareCopyEngine.isEligible(.understatedGeneral, for: fieldZeroContext))
        XCTAssertTrue(ShareCopyEngine.isEligible(.understatedPeriod, for: fieldZeroContext))
    }

    // MARK: - Tiny Usage Fallback

    func testTinyUsageFallbackAlwaysReturnsUnderstated() throws {
        let tinyContext = makeContext(
            period: .day,
            totalTokens: 500,
            isFieldTheme: false,
            rankedItems: [],
            activeSourceCount: 0,
            activeModelCount: 0
        )

        for seed: UInt64 in 1...100 {
            let withPeriod = try XCTUnwrap(
                ShareCopyEngine.select(for: tinyContext, seed: seed, periodText: "today"),
                "Expected fallback selection with periodText for seed \(seed)"
            )
            XCTAssertEqual(withPeriod.entry.category, .understated, "Seed \(seed) returned \(withPeriod.entry.id)")
            XCTAssertTrue(
                withPeriod.entry.rule == .understatedGeneral || withPeriod.entry.rule == .understatedPeriod,
                "Unexpected rule \(withPeriod.entry.rule)"
            )

            let withoutPeriod = try XCTUnwrap(
                ShareCopyEngine.select(for: tinyContext, seed: seed, periodText: nil),
                "Expected fallback selection without periodText for seed \(seed)"
            )
            XCTAssertEqual(withoutPeriod.entry.category, .understated)
            XCTAssertEqual(withoutPeriod.entry.rule, .understatedGeneral)
        }
    }

    // MARK: - Display Name Shortening

    func testShortenDisplayName() {
        XCTAssertEqual(ShareCopyEngine.shortenDisplayName("anthropic/claude-opus-4-6"), "claude-opus-4-6")
        XCTAssertEqual(ShareCopyEngine.shortenDisplayName("openrouter/anthropic/claude-sonnet-4-5-20250929"), "claude-sonnet-4-5")
        XCTAssertEqual(ShareCopyEngine.shortenDisplayName("claude-sonnet-4-5-20250929"), "claude-sonnet-4-5")
        XCTAssertEqual(ShareCopyEngine.shortenDisplayName("gpt-5-2026-01-15"), "gpt-5")
        XCTAssertEqual(ShareCopyEngine.shortenDisplayName("claude_opus_20251101"), "claude_opus")
        XCTAssertEqual(ShareCopyEngine.shortenDisplayName("gemini-2.5@2026-03-01"), "gemini-2.5")
        XCTAssertEqual(ShareCopyEngine.shortenDisplayName("  Claude   Code  "), "Claude Code")
        XCTAssertEqual(ShareCopyEngine.shortenDisplayName("anthropic/  Claude\t\tCode  "), "Claude Code")
        XCTAssertEqual(ShareCopyEngine.shortenDisplayName("Claude Code"), "Claude Code")
        XCTAssertEqual(ShareCopyEngine.shortenDisplayName(""), "")
        XCTAssertEqual(ShareCopyEngine.shortenDisplayName("   \n\t  "), "")
        XCTAssertEqual(ShareCopyEngine.shortenDisplayName("anthropic/"), "anthropic/")
    }

    // MARK: - Substitutions

    func testSubstitutionsBuildAndRejectIncompleteInputs() {
        let contrastEntry = ShareCopyEntry(
            id: "test.contrast",
            category: .workplace,
            rule: .workplaceContrast,
            requiredPlaceholders: ["top", "quiet"]
        )
        let idFallbackContext = makeContext(rankedItems: [
            ShareCopyItem(id: "anthropic/claude-opus-4-6-20260101", name: "", tokens: 95_000),
            ShareCopyItem(id: "codex-mini", name: "", tokens: 5_000),
        ])
        XCTAssertEqual(
            ShareCopyEngine.substitutions(for: contrastEntry, context: idFallbackContext),
            ["top": "claude-opus-4-6", "quiet": "codex-mini"]
        )

        let collidingContext = makeContext(rankedItems: [
            ShareCopyItem(id: "a", name: "anthropic/claude-sonnet-4-5-20250929", tokens: 95_000),
            ShareCopyItem(id: "b", name: "claude-sonnet-4-5", tokens: 5_000),
        ])
        XCTAssertNil(ShareCopyEngine.substitutions(for: contrastEntry, context: collidingContext))

        let periodEntry = ShareCopyEntry(
            id: "test.period",
            category: .understated,
            rule: .understatedPeriod,
            requiredPlaceholders: ["period"]
        )
        XCTAssertNil(ShareCopyEngine.substitutions(for: periodEntry, context: makeContext(), periodText: nil))
        XCTAssertNil(ShareCopyEngine.substitutions(for: periodEntry, context: makeContext(), periodText: "   \n "))
        XCTAssertEqual(
            ShareCopyEngine.substitutions(for: periodEntry, context: makeContext(), periodText: "  this week  "),
            ["period": "this week"]
        )

        let sourcesEntry = ShareCopyEntry(
            id: "test.sources",
            category: .workplace,
            rule: .workplaceEnsembleSources,
            requiredPlaceholders: ["count"]
        )
        XCTAssertNil(ShareCopyEngine.substitutions(for: sourcesEntry, context: makeContext(activeSourceCount: 0)))
        XCTAssertEqual(
            ShareCopyEngine.substitutions(for: sourcesEntry, context: makeContext(activeSourceCount: 5)),
            ["count": "5"]
        )

        let modelsEntry = ShareCopyEntry(
            id: "test.models",
            category: .workplace,
            rule: .workplaceEnsembleModels,
            requiredPlaceholders: ["count"]
        )
        XCTAssertNil(ShareCopyEngine.substitutions(for: modelsEntry, context: makeContext(activeModelCount: 0)))
        XCTAssertEqual(
            ShareCopyEngine.substitutions(for: modelsEntry, context: makeContext(activeModelCount: 7)),
            ["count": "7"]
        )

        let unknownPlaceholderEntry = ShareCopyEntry(
            id: "test.unknown",
            category: .understated,
            rule: .understatedGeneral,
            requiredPlaceholders: ["nonexistent"]
        )
        XCTAssertNil(ShareCopyEngine.substitutions(for: unknownPlaceholderEntry, context: makeContext()))
    }

    // MARK: - Deterministic SplitMix64 & Category Weighting

    func testDeterministicSplitMix64AndCategoryWeighting() throws {
        var rngA = ShareCopyEngine.SplitMix64(seed: 0x1234_5678_9ABC_DEF0)
        var rngB = ShareCopyEngine.SplitMix64(seed: 0x1234_5678_9ABC_DEF0)
        var rngC = ShareCopyEngine.SplitMix64(seed: 0x1234_5678_9ABC_DEF1)
        let seqA = (0..<10).map { _ in rngA.next() }
        let seqB = (0..<10).map { _ in rngB.next() }
        let seqC = (0..<10).map { _ in rngC.next() }
        XCTAssertEqual(seqA, seqB)
        XCTAssertNotEqual(seqA, seqC)

        for _ in 0..<50 {
            let unit = rngA.nextUnitDouble()
            XCTAssertGreaterThanOrEqual(unit, 0.0)
            XCTAssertLessThan(unit, 1.0)
        }

        let richContext = makeRichContext(isFieldTheme: false)
        let firstPick = try XCTUnwrap(ShareCopyEngine.select(for: richContext, seed: 42_000, periodText: "this week"))
        let repeatPick = try XCTUnwrap(ShareCopyEngine.select(for: richContext, seed: 42_000, periodText: "this week"))
        XCTAssertEqual(firstPick, repeatPick)

        var counts: [ShareCopyCategory: Int] = [:]
        for seed: UInt64 in 1...200 {
            let selection = try XCTUnwrap(
                ShareCopyEngine.select(for: richContext, seed: seed, periodText: "this week")
            )
            counts[selection.entry.category, default: 0] += 1
        }

        XCTAssertEqual(counts[.fieldPoetic, default: 0], 0)
        let workplaceCount = counts[.workplace, default: 0]
        let physicalCount = counts[.physical, default: 0]
        let devHumorCount = counts[.devHumor, default: 0]
        let understatedCount = counts[.understated, default: 0]

        XCTAssertGreaterThan(workplaceCount, 0)
        XCTAssertGreaterThan(physicalCount, 0)
        XCTAssertGreaterThan(devHumorCount, 0)
        XCTAssertGreaterThan(understatedCount, 0)
        XCTAssertEqual(workplaceCount + physicalCount + devHumorCount + understatedCount, 200)

        XCTAssertGreaterThan(workplaceCount, understatedCount)
        XCTAssertGreaterThan(physicalCount, understatedCount)
        XCTAssertGreaterThan(devHumorCount, understatedCount)

        // Field theme adds .fieldPoetic to the eligible category mix.
        let fieldContext = makeRichContext(isFieldTheme: true)
        var fieldCategories = Set<ShareCopyCategory>()
        for seed: UInt64 in 1...200 {
            if let selection = ShareCopyEngine.select(for: fieldContext, seed: seed, periodText: "this week") {
                fieldCategories.insert(selection.entry.category)
            }
        }
        XCTAssertEqual(fieldCategories, Set(ShareCopyCategory.allCases))
    }

    // MARK: - Anti-Repeat & Recent History

    func testAntiRepeatExcludingIDAndRecentIDs() throws {
        let context = makeContext(totalTokens: 100_000)
        let entryA = ShareCopyEntry(id: "entry.a", category: .understated, rule: .understatedGeneral, weight: 1.0)
        let entryB = ShareCopyEntry(id: "entry.b", category: .understated, rule: .understatedGeneral, weight: 1.0)
        let entryC = ShareCopyEntry(id: "entry.c", category: .understated, rule: .understatedGeneral, weight: 1.0)
        let zeroWeight = ShareCopyEntry(id: "entry.zero", category: .understated, rule: .understatedGeneral, weight: 0.0)

        // Empty or zero-weight pools return nil.
        XCTAssertNil(ShareCopyEngine.select(for: context, seed: 1, entries: []))
        XCTAssertNil(ShareCopyEngine.select(for: context, seed: 1, entries: [zeroWeight]))

        // excludingID avoids the excluded entry whenever >1 candidate exists.
        for seed: UInt64 in 1...30 {
            let pick = try XCTUnwrap(ShareCopyEngine.select(
                for: context,
                seed: seed,
                excludingID: entryA.id,
                entries: [entryA, entryB]
            ))
            XCTAssertEqual(pick.entry.id, entryB.id)
        }

        // Single candidate gracefully falls back even when it matches excludingID.
        let singleFallback = try XCTUnwrap(ShareCopyEngine.select(
            for: context,
            seed: 7,
            excludingID: entryA.id,
            entries: [entryA]
        ))
        XCTAssertEqual(singleFallback.entry.id, entryA.id)

        // Full catalog respects excludingID even on the same seed.
        let rich = makeRichContext()
        let baseline = try XCTUnwrap(ShareCopyEngine.select(for: rich, seed: 999, periodText: "this week"))
        let rerolled = try XCTUnwrap(ShareCopyEngine.select(
            for: rich,
            seed: 999,
            excludingID: baseline.entry.id,
            periodText: "this week"
        ))
        XCTAssertNotEqual(rerolled.entry.id, baseline.entry.id)

        // recentIDs avoids recently seen entries until exhausted.
        let pool = [entryA, entryB, entryC]
        for seed: UInt64 in 1...30 {
            let avoidOne = try XCTUnwrap(ShareCopyEngine.select(
                for: context,
                seed: seed,
                recentIDs: [entryA.id],
                entries: pool
            ))
            XCTAssertNotEqual(avoidOne.entry.id, entryA.id)

            let avoidTwo = try XCTUnwrap(ShareCopyEngine.select(
                for: context,
                seed: seed,
                recentIDs: [entryA.id, entryB.id],
                entries: pool
            ))
            XCTAssertEqual(avoidTwo.entry.id, entryC.id)
        }

        // When all eligible IDs are in recentIDs, select gracefully falls back instead of returning nil.
        let exhaustedFallback = try XCTUnwrap(ShareCopyEngine.select(
            for: context,
            seed: 12,
            recentIDs: [entryA.id, entryB.id, entryC.id],
            entries: pool
        ))
        XCTAssertTrue([entryA.id, entryB.id, entryC.id].contains(exhaustedFallback.entry.id))

        // When excludingID removes entryA and remaining candidates are all in recentIDs, still avoids entryA.
        for seed: UInt64 in 1...20 {
            let pick = try XCTUnwrap(ShareCopyEngine.select(
                for: context,
                seed: seed,
                recentIDs: [entryB.id, entryC.id],
                excludingID: entryA.id,
                entries: pool
            ))
            XCTAssertNotEqual(pick.entry.id, entryA.id)
        }
    }

    func testShareCopyRecentHistoryEvictionLRUResetAndSeeds() throws {
        XCTAssertEqual(ShareCopyRecentHistory().capacity, 24)

        let zeroCap = ShareCopyRecentHistory(capacity: -3)
        XCTAssertEqual(zeroCap.capacity, 0)
        zeroCap.record("a")
        XCTAssertEqual(zeroCap.recentIDs(), [])

        let history = ShareCopyRecentHistory(capacity: 3)
        history.record("")
        XCTAssertEqual(history.recentIDs(), [])

        history.record("a")
        history.record("b")
        history.record("c")
        XCTAssertEqual(history.recentIDs(), ["a", "b", "c"])

        // Capacity eviction removes oldest ("a").
        history.record("d")
        XCTAssertEqual(history.recentIDs(), ["b", "c", "d"])

        // LRU re-recording promotes "b" to most recent, so "c" is evicted next.
        history.record("b")
        XCTAssertEqual(history.recentIDs(), ["c", "d", "b"])
        history.record("e")
        XCTAssertEqual(history.recentIDs(), ["d", "b", "e"])

        // reset() clears history cleanly.
        history.reset()
        XCTAssertEqual(history.recentIDs(), [])
        history.record("x")
        XCTAssertEqual(history.recentIDs(), ["x"])

        // nextSeed() generates unique seeds across successive calls.
        let seeds = (0..<200).map { _ in history.nextSeed() }
        XCTAssertEqual(Set(seeds).count, 200)

        // End-to-end pool exhaustion cycle with ShareCopyRecentHistory.
        history.reset()
        let poolHistory = ShareCopyRecentHistory(capacity: 5)
        let pool = (1...5).map { idx in
            ShareCopyEntry(id: "pool.\(idx)", category: .understated, rule: .understatedGeneral, weight: 1.0)
        }
        let context = makeContext()
        var firstCycle: [String] = []
        for _ in 0..<5 {
            let pick = try XCTUnwrap(ShareCopyEngine.select(
                for: context,
                seed: poolHistory.nextSeed(),
                recentIDs: poolHistory.recentIDs(),
                excludingID: firstCycle.last,
                entries: pool
            ))
            firstCycle.append(pick.entry.id)
            poolHistory.record(pick.entry.id)
        }
        XCTAssertEqual(Set(firstCycle).count, 5)

        // 6th draw falls back cleanly once all 5 are in recentIDs and still avoids repeating the 5th.
        let sixth = try XCTUnwrap(ShareCopyEngine.select(
            for: context,
            seed: poolHistory.nextSeed(),
            recentIDs: poolHistory.recentIDs(),
            excludingID: firstCycle.last,
            entries: pool
        ))
        XCTAssertNotEqual(sixth.entry.id, firstCycle.last)
    }

    func testShareCopyRecentHistoryConcurrentSafety() async {
        let history = ShareCopyRecentHistory(capacity: 12)
        let allSeeds = await withTaskGroup(of: [UInt64].self) { group in
            for worker in 0..<8 {
                group.addTask {
                    var seeds: [UInt64] = []
                    seeds.reserveCapacity(50)
                    for step in 0..<50 {
                        history.record("worker-\(worker)-step-\(step)")
                        _ = history.recentIDs()
                        seeds.append(history.nextSeed())
                    }
                    return seeds
                }
            }
            var combined: [UInt64] = []
            for await batch in group {
                combined.append(contentsOf: batch)
            }
            return combined
        }
        XCTAssertEqual(allSeeds.count, 400)
        XCTAssertEqual(Set(allSeeds).count, 400)
        XCTAssertLessThanOrEqual(history.recentIDs().count, 12)
    }

    // MARK: - Single-Pass Rendering

    func testRenderSinglePassSubstitution() {
        XCTAssertEqual(
            ShareCopyEngine.render(
                template: "{top} carries the shift while {quiet} watches.",
                substitutions: ["top": "Claude Code", "quiet": "Codex"]
            ),
            "Claude Code carries the shift while Codex watches."
        )

        XCTAssertEqual(
            ShareCopyEngine.render(
                template: "{top} outpaces {top}.",
                substitutions: ["top": "Claude Code"]
            ),
            "Claude Code outpaces Claude Code."
        )

        // Single-pass guarantee: a substituted value containing `{quiet}` is never re-expanded.
        XCTAssertEqual(
            ShareCopyEngine.render(
                template: "{top} vs {quiet}",
                substitutions: ["top": "{quiet}", "quiet": "Codex"]
            ),
            "{quiet} vs Codex"
        )
        XCTAssertEqual(
            ShareCopyEngine.render(
                template: "{first} / {second}",
                substitutions: ["first": "a {second} b", "second": "c {first} d"]
            ),
            "a {second} b / c {first} d"
        )

        // Unknown placeholders, empty substitutions, plain text, and unclosed braces stay intact.
        XCTAssertEqual(
            ShareCopyEngine.render(template: "Keep {unknown} and {top}", substitutions: ["top": "Codex"]),
            "Keep {unknown} and Codex"
        )
        XCTAssertEqual(
            ShareCopyEngine.render(template: "Unchanged {top}", substitutions: [:]),
            "Unchanged {top}"
        )
        XCTAssertEqual(
            ShareCopyEngine.render(template: "Plain copy.", substitutions: ["top": "Codex"]),
            "Plain copy."
        )
        XCTAssertEqual(
            ShareCopyEngine.render(template: "Open {top", substitutions: ["top": "Codex"]),
            "Open {top"
        )
        XCTAssertEqual(
            ShareCopyEngine.render(template: "Open {top and {quiet}", substitutions: ["top": "Claude", "quiet": "Codex"]),
            "Open {top and Codex"
        )
    }

    // MARK: - String Catalog Integrity

    func testShareInscriptionsCatalogIntegrity() throws {
        let catalogURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("TokenTaken/ShareInscriptions.xcstrings")
        let data = try Data(contentsOf: catalogURL)
        let document = try JSONDecoder().decode(ShareInscriptionsCatalogDocument.self, from: data)

        // Manifest integrity.
        XCTAssertEqual(ShareCopyCatalog.smartEntries.count, 178)
        XCTAssertEqual(ShareCopyCatalog.fieldPoeticEntries.count, 8)
        XCTAssertEqual(ShareCopyCatalog.allEntries.count, 186)
        XCTAssertEqual(Set(ShareCopyCatalog.allEntries.map(\.id)).count, ShareCopyCatalog.allEntries.count)
        XCTAssertTrue(ShareCopyCatalog.allEntries.allSatisfy { $0.weight > 0 })
        XCTAssertEqual(Set(ShareCopyCatalog.allEntries.map(\.rule)), Set(ShareCopyRule.allCases))

        // Exact 1-to-1 key set equality between xcstrings and smartEntries.
        let manifestKeys = Set(ShareCopyCatalog.smartEntries.map(\.id))
        let catalogKeys = Set(document.strings.keys)
        XCTAssertEqual(manifestKeys.count, 178)
        XCTAssertEqual(catalogKeys.count, 178)
        XCTAssertEqual(catalogKeys, manifestKeys)

        let sampleEN: [String: String] = [
            "top": "Claude Code",
            "quiet": "Codex",
            "first": "Claude Code",
            "second": "Codex",
            "count": "5",
            "period": "this week",
        ]
        let sampleZH: [String: String] = [
            "top": "Claude Code",
            "quiet": "Codex",
            "first": "Claude Code",
            "second": "Codex",
            "count": "5",
            "period": "这周",
        ]

        var seenEN: [String: String] = [:]
        var seenZH: [String: String] = [:]

        for entry in ShareCopyCatalog.smartEntries {
            let catalogEntry = try XCTUnwrap(document.strings[entry.id], "Missing xcstrings entry for \(entry.id)")
            let enUnit = try XCTUnwrap(
                catalogEntry.localizations?["en"]?.stringUnit,
                "Missing 'en' stringUnit for \(entry.id)"
            )
            let zhUnit = try XCTUnwrap(
                catalogEntry.localizations?["zh-Hans"]?.stringUnit,
                "Missing 'zh-Hans' stringUnit for \(entry.id)"
            )

            // Translated & non-empty.
            XCTAssertEqual(enUnit.state, "translated", "'en' state not translated for \(entry.id)")
            XCTAssertEqual(zhUnit.state, "translated", "'zh-Hans' state not translated for \(entry.id)")
            XCTAssertFalse(
                enUnit.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                "Empty 'en' copy for \(entry.id)"
            )
            XCTAssertFalse(
                zhUnit.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                "Empty 'zh-Hans' copy for \(entry.id)"
            )

            // Exact placeholder match in both languages.
            let enPlaceholders = try extractPlaceholders(in: enUnit.value)
            let zhPlaceholders = try extractPlaceholders(in: zhUnit.value)
            XCTAssertEqual(enPlaceholders, entry.requiredPlaceholders, "'en' placeholders mismatch for \(entry.id)")
            XCTAssertEqual(zhPlaceholders, entry.requiredPlaceholders, "'zh-Hans' placeholders mismatch for \(entry.id)")

            // Zero duplicates across the catalog in each language.
            if let existingKey = seenEN[enUnit.value] {
                XCTFail("Duplicate 'en' copy shared by \(existingKey) and \(entry.id): \(enUnit.value)")
            } else {
                seenEN[enUnit.value] = entry.id
            }
            if let existingKey = seenZH[zhUnit.value] {
                XCTFail("Duplicate 'zh-Hans' copy shared by \(existingKey) and \(entry.id): \(zhUnit.value)")
            } else {
                seenZH[zhUnit.value] = entry.id
            }

            // Length bounds and exclamation mark ban.
            XCTAssertLessThanOrEqual(enUnit.value.count, 92, "'en' copy exceeds 92 chars (\(enUnit.value.count)) for \(entry.id)")
            XCTAssertLessThanOrEqual(zhUnit.value.count, 34, "'zh-Hans' copy exceeds 34 chars (\(zhUnit.value.count)) for \(entry.id)")
            XCTAssertFalse(enUnit.value.contains("!"), "ASCII '!' in 'en' copy for \(entry.id)")
            XCTAssertFalse(enUnit.value.contains("！"), "Full-width '！' in 'en' copy for \(entry.id)")
            XCTAssertFalse(zhUnit.value.contains("!"), "ASCII '!' in 'zh-Hans' copy for \(entry.id)")
            XCTAssertFalse(zhUnit.value.contains("！"), "Full-width '！' in 'zh-Hans' copy for \(entry.id)")

            // Clean rendering using only declared requiredPlaceholders leaves zero brace characters.
            let scopedEN = entry.requiredPlaceholders.reduce(into: [String: String]()) { result, key in
                result[key] = sampleEN[key]
            }
            let scopedZH = entry.requiredPlaceholders.reduce(into: [String: String]()) { result, key in
                result[key] = sampleZH[key]
            }
            let renderedEN = ShareCopyEngine.render(template: enUnit.value, substitutions: scopedEN)
            let renderedZH = ShareCopyEngine.render(template: zhUnit.value, substitutions: scopedZH)

            XCTAssertFalse(renderedEN.contains("{"), "Unresolved '{' in rendered 'en' for \(entry.id): \(renderedEN)")
            XCTAssertFalse(renderedEN.contains("}"), "Unresolved '}' in rendered 'en' for \(entry.id): \(renderedEN)")
            XCTAssertFalse(renderedZH.contains("{"), "Unresolved '{' in rendered 'zh-Hans' for \(entry.id): \(renderedZH)")
            XCTAssertFalse(renderedZH.contains("}"), "Unresolved '}' in rendered 'zh-Hans' for \(entry.id): \(renderedZH)")
            XCTAssertFalse(renderedEN.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            XCTAssertFalse(renderedZH.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }
}
