import XCTest
@testable import TokenTakenKit

final class PricingTests: XCTestCase {
    private let table = PriceTable.bundled

    private func cost(_ model: String, _ counts: TokenCounts) throws -> Double {
        try XCTUnwrap(table.cost(model: model, counts: counts), "expected \(model) to be fully priced")
    }

    func testVersionString() {
        XCTAssertEqual(table.version, "tokscale-4.26.1-2026-12-19+alias-v5")
        XCTAssertEqual(PriceTable.aliasTableVersion, "v5")
    }

    func testBundledVersionTracksAliasTable() {
        XCTAssertTrue(table.version.hasSuffix("+alias-" + PriceTable.aliasTableVersion), table.version)
        XCTAssertTrue(table.version.contains("+alias-v5"), table.version)
    }

    func testClaudeSonnet45UsesFirstPartyRates() throws {
        // Anthropic first-party tariff: $3.00/$15.00 per 1M, $0.30 cache read, $3.75 cache write.
        let counts = TokenCounts(input: 1_000_000, cacheRead: 1_000_000, cacheWrite: 1_000_000, output: 1_000_000)
        let estimate = table.estimate(model: "claude-sonnet-4-5", counts: counts)
        XCTAssertEqual(estimate.usd, 3.0 + 0.3 + 3.75 + 15.0, accuracy: 1e-9)
        XCTAssertEqual(estimate.unpricedTokens, 0)
        // The Cursor spelling of the same tariff is a reviewed alias, not a separate rate.
        XCTAssertEqual(try cost("claude-4-5-sonnet", TokenCounts(input: 1_000_000)), 3.0, accuracy: 1e-9)
    }

    func testEveryAliasResolvesInBundledTable() {
        // Some targets leave cacheWrite unpriced (nil) by design, so check input and output only.
        let counts = TokenCounts(input: 1_000_000, output: 1_000_000)
        for (variant, base) in PriceTable.aliases {
            XCTAssertEqual(PriceTable.normalizedModelID(variant), base, variant)
            // A provider prefix cannot match an exact key, so this exercises the alias target.
            let estimate = table.estimate(model: "router/\(variant)", counts: counts)
            XCTAssertEqual(estimate.unpricedTokens, 0, "\(variant) does not resolve to priced rates")
            XCTAssertGreaterThan(estimate.usd, 0, variant)
        }
    }

    func testAliasKeysDoNotShadowExactEntries() {
        // Exact keys win in `rates(for:)`, so a row is billed at its own rate even when its spelling
        // is also an alias key. A prefixed spelling has no exact key and must reach the base row.
        let counts = TokenCounts(input: 1_000_000)
        for (variant, base) in PriceTable.aliases {
            XCTAssertNotEqual(variant, base)
            let fixture = PriceTable(version: "fixture", rates: [
                base: .init(input: 1, cacheRead: nil, cacheWrite: nil, output: nil),
                variant: .init(input: 2, cacheRead: nil, cacheWrite: nil, output: nil),
            ])
            XCTAssertEqual(fixture.estimate(model: variant, counts: counts).usd, 2, accuracy: 1e-9, variant)
            XCTAssertEqual(fixture.estimate(model: "router/\(variant)", counts: counts).usd, 1, accuracy: 1e-9, variant)
        }
    }

    func testFreeSuffixStaysUnpriced() throws {
        // A `:free` variant has no published tariff and must never borrow the paid base rates.
        let counts = TokenCounts(input: 1_000_000, output: 1_000_000)
        for model in ["z-ai/glm-5.2:free", "glm-5.2:free", "router/z-ai/glm-5.2:free",
                      "claude-sonnet-4-5:free"] {
            let estimate = table.estimate(model: model, counts: counts)
            XCTAssertEqual(estimate.usd, 0, model)
            XCTAssertEqual(estimate.unpricedTokens, counts.total, model)
            XCTAssertNil(table.cost(model: model, counts: counts), model)
        }
        XCTAssertEqual(PriceTable.normalizedModelID("z-ai/glm-5.2:free"), "glm-5.2:free")
        // An exact reviewed key still prices a free id; nothing else about the suffix is guessed.
        let reviewed = PriceTable(version: "fixture", rates: [
            "glm-5.2:free": .init(input: 1, cacheRead: nil, cacheWrite: nil, output: 1),
        ])
        XCTAssertEqual(try XCTUnwrap(reviewed.cost(model: "z-ai/glm-5.2:free", counts: counts)), 2, accuracy: 1e-9)
    }

    func testExactModelID() throws {
        // claude-sonnet-5-5: 2.0 in, 10.0 out, 0.1 cache read, 2.5 cache write.
        let counts = TokenCounts(input: 1_000_000, cacheRead: 2_000_000, cacheWrite: 1_000_000, output: 1_000_000)
        let estimate = table.estimate(model: "claude-sonnet-5-5", counts: counts)
        XCTAssertEqual(estimate.usd, 2.0 + 0.2 + 2.5 + 10.0, accuracy: 1e-9)
        XCTAssertEqual(estimate.unpricedTokens, 0)
        XCTAssertEqual(try cost("claude-sonnet-5-5", TokenCounts(input: 1_000_000)), 2.0, accuracy: 1e-9)
    }

    func testAliasProviderPrefix() throws {
        let counts = TokenCounts(input: 1_000_000, output: 1_000_000)
        XCTAssertEqual(try cost("anthropic/claude-sonnet-5-5", counts), 12.0, accuracy: 1e-9)
    }

    func testExplicitAliasesResolveAgainstBaseRates() throws {
        let aliases = [
            "claude-fable-5-1-medium": "claude-fable-5-1",
            "claude-fable-5-1-thinking-high": "claude-fable-5-1",
            "claude-fable-5-1-thinking-medium": "claude-fable-5-1",
            "claude-fable-5-1-thinking-xhigh": "claude-fable-5-1",
            "claude-opus-4-8-thinking-high": "claude-opus-4-8",
            "claude-opus-5-5-medium": "claude-opus-5-5",
            "claude-opus-5-5-xhigh": "claude-opus-5-5",
            "claude-opus-5-low": "claude-opus-5",
            "claude-opus-5-thinking-high": "claude-opus-5",
            "cursor-grok-4.5-high": "cursor-grok-4.5",
            "cursor-grok-4.5-high-fast": "cursor-grok-4.5",
            "cursor-grok-4.5-low": "cursor-grok-4.5",
            "cursor-grok-4.5-low-fast": "cursor-grok-4.5",
            "cursor-grok-4.5-medium": "cursor-grok-4.5",
            "cursor-grok-4.5-medium-fast": "cursor-grok-4.5",
            "cursor-grok-4.5-xhigh": "cursor-grok-4.5",
            "cursor-grok-4.6-high": "cursor-grok-4.6",
            "cursor-grok-4.6-high-fast": "cursor-grok-4.6",
            "cursor-grok-4.6-low": "cursor-grok-4.6",
            "cursor-grok-4.6-low-fast": "cursor-grok-4.6",
            "cursor-grok-4.6-medium": "cursor-grok-4.6",
            "cursor-grok-4.6-medium-fast": "cursor-grok-4.6",
            "cursor-grok-4.6-xhigh": "cursor-grok-4.6",
            "cursor-grok-4.7": "grok-4.7",
            "cursor-grok-4.7-high": "grok-4.7",
            "cursor-grok-4.7-high-fast": "grok-4.7",
            "cursor-grok-4.7-low": "grok-4.7",
            "cursor-grok-4.7-low-fast": "grok-4.7",
            "cursor-grok-4.7-medium": "grok-4.7",
            "cursor-grok-4.7-medium-fast": "grok-4.7",
            "cursor-grok-4.7-xhigh": "grok-4.7",
            "gemini-3.5-flash-high": "gemini-3.5-flash",
            "gemini-3.8-flash-n": "gemini-3.8-flash",
            "gemini-3.8-flash-tiered": "gemini-3.8-flash",
            "gemini-4-argon-c": "gemini-4-argon",
            "gemini-4-argon-trial": "gemini-4-argon",
            "gpt-5-6-sol-medium": "gpt-5.6-sol",
            "gpt-5.6-luna-high": "gpt-5.6-luna",
            "gpt-5.6-sol-medium": "gpt-5.6-sol",
            "gpt-6-astra-low": "gpt-6-astra",
            "grok 4.7 fast": "grok-4.7",
            "grok-4.7-fast": "grok-4.7",
            "grok-4.7-high": "grok-4.7",
            "grok-4.7-low": "grok-4.7",
            "grok-4.7-medium": "grok-4.7",
            "grok-4.7-xhigh": "grok-4.7",
            "grok-composer-2.5": "composer-2.5",
            "grok-composer-2.5-fast": "composer-2.5-fast",
        ]
        let counts = TokenCounts(input: 1_000_000, output: 1_000_000)
        for (alias, base) in aliases {
            let baseTable = PriceTable(version: "fixture", rates: [
                base: .init(input: 2, cacheRead: nil, cacheWrite: nil, output: 3),
            ])
            XCTAssertEqual(PriceTable.normalizedModelID(alias), base)
            let model = "router/provider/\(alias.uppercased()):cloud"
            let estimate = baseTable.estimate(model: model, counts: counts)
            XCTAssertEqual(estimate.usd, 5, accuracy: 1e-9, model)
            XCTAssertEqual(estimate.unpricedTokens, 0, model)
        }
    }

    func testParameterizedModelIDsStripBracketSuffixes() throws {
        XCTAssertEqual(PriceTable.normalizedModelID("grok-4.7[effort=high]"), "grok-4.7")
        XCTAssertEqual(PriceTable.normalizedModelID("xai/Grok-4.7[effort=high]"), "grok-4.7")
        XCTAssertEqual(PriceTable.normalizedModelID("cursor-grok-4.7-high[effort=high]"), "grok-4.7")
        XCTAssertEqual(PriceTable.normalizedModelID("router/grok-4.7[effort=high]:cloud"), "grok-4.7")
        XCTAssertEqual(PriceTable.normalizedModelID("grok-4.7[effort=high]:free"), "grok-4.7:free")
        XCTAssertEqual(PriceTable.normalizedModelID("[effort=high]"), "[effort=high]")

        let counts = TokenCounts(input: 1_000_000, output: 1_000_000)
        XCTAssertEqual(try cost("grok-4.7[effort=high]", counts), 8.0, accuracy: 1e-9)
        XCTAssertEqual(try cost("cursor-grok-4.7[effort=xhigh]", counts), 8.0, accuracy: 1e-9)
        XCTAssertEqual(try cost("grok-composer-2.5", counts), 3.0, accuracy: 1e-9)
        XCTAssertEqual(try cost("grok-composer-2.5[fast=false]", counts), 3.0, accuracy: 1e-9)
        XCTAssertEqual(try cost("grok-composer-2.5[fast=true]", counts), 9.0, accuracy: 1e-9)
        XCTAssertEqual(try cost("grok-composer-2.5[effort=high][fast=true]", counts), 9.0, accuracy: 1e-9)
        XCTAssertEqual(try cost("grok-composer-2.5-fast", counts), 9.0, accuracy: 1e-9)
        XCTAssertEqual(try cost("router/composer-2.5-fast", counts), 9.0, accuracy: 1e-9)
        XCTAssertNil(table.cost(model: "grok-4.7[effort=high]:free", counts: counts))
        XCTAssertNil(table.cost(model: "grok-composer-2.5[fast=true]:free", counts: counts))
    }

    func testUnknownVariantsStayUnpriced() {
        let counts = TokenCounts(input: 1_000_000, output: 250_000)
        for model in ["gpt-5.5-max", "gpt-5.5-c", "gpt-5.5-n", "gpt-5.5-fast",
                      "claude-sonnet-5-5-high", "claude-sonnet-5-5-thinking-xhigh-fast",
                      "claude-opus-5-5-medium-fast"] {
            let estimate = table.estimate(model: model, counts: counts)
            XCTAssertEqual(estimate.usd, 0, model)
            XCTAssertEqual(estimate.unpricedTokens, counts.total, model)
            XCTAssertNil(table.cost(model: model, counts: counts), model)
        }
    }

    func testAliasCloudSuffix() {
        // Resolves to the first-party deepseek/deepseek-v4.1-flash rate of 0.05 per 1M input tokens.
        let estimate = table.estimate(model: "deepseek-v4.1-flash:cloud", counts: TokenCounts(input: 1_000_000))
        XCTAssertEqual(estimate.usd, 0.05, accuracy: 1e-9)
        XCTAssertEqual(estimate.unpricedTokens, 0)
    }

    func testAliasDoesNotShadowExactKey() throws {
        // The model name includes -max; it is not a generic effort alias.
        XCTAssertEqual(PriceTable.normalizedModelID("qwen3.7-max"), "qwen3.7-max")
        XCTAssertEqual(
            try cost("qwen3.7-max", TokenCounts(input: 1_000_000, output: 1_000_000)),
            1.475 + 4.425,
            accuracy: 1e-9
        )
    }

    func testUnknownModelIsFullyUnpriced() {
        let counts = TokenCounts(input: 10, cacheRead: 20, cacheWrite: 30, output: 40, reasoning: 50, uncategorized: 60)
        let estimate = table.estimate(model: "no-such-model-99", counts: counts)
        XCTAssertEqual(estimate.usd, 0)
        XCTAssertEqual(estimate.unpricedTokens, 210)
        XCTAssertNil(table.cost(model: "no-such-model-99", counts: counts))
    }

    func testDroppedSnapshotEntriesAreUnpriced() {
        XCTAssertNil(table.cost(model: "k3.1-pro", counts: TokenCounts(input: 1_000_000)))
        XCTAssertNil(table.cost(model: "swe-2-max", counts: TokenCounts(input: 1_000_000)))
        XCTAssertNil(table.cost(model: "swe-2-medium", counts: TokenCounts(input: 1_000_000)))
    }

    func testNullCacheRateUnpricesOnlyThatCategory() throws {
        // gemini-3.7-flash: 0.75 in, 3.75 out, 0.075 cache read, cache write unpriced.
        let estimate = table.estimate(model: "gemini-3.7-flash", counts: TokenCounts(input: 1_000_000, cacheWrite: 500))
        XCTAssertEqual(estimate.usd, 0.75, accuracy: 1e-9)
        XCTAssertEqual(estimate.unpricedTokens, 500)
        XCTAssertNil(table.cost(model: "gemini-3.7-flash", counts: TokenCounts(cacheWrite: 500)))
        XCTAssertEqual(try cost("gemini-3.7-flash", TokenCounts(input: 1_000_000)), 0.75, accuracy: 1e-9)
    }

    func testOneHourCacheWriteUsesTwiceTheInputRate() throws {
        // claude-sonnet-4-5: input 3.0, 5-minute cache write 3.75, 1-hour cache write 6.0.
        let counts = TokenCounts(cacheWrite: 1_000_000, cacheWrite1h: 1_000_000)
        XCTAssertEqual(try cost("claude-sonnet-4-5", counts), 6.0, accuracy: 1e-9)
        XCTAssertEqual(try cost("claude-sonnet-5-5", counts), 4.0, accuracy: 1e-9)
        // A mixed row pays the 1-hour rate on the subset and the 5-minute rate on the rest.
        let mixed = TokenCounts(cacheWrite: 1_000_000, cacheWrite1h: 400_000)
        XCTAssertEqual(try cost("claude-sonnet-4-5", mixed), 0.4 * 6.0 + 0.6 * 3.75, accuracy: 1e-9)
        // The subset never enters the total, so it cannot inflate any token count.
        XCTAssertEqual(mixed.total, 1_000_000)
        XCTAssertEqual(TokenCounts(cacheWrite: 1_000_000).total, 1_000_000)
        // Zero means the whole cache write is a 5-minute write, exactly as before the subset existed.
        XCTAssertEqual(try cost("claude-sonnet-4-5", TokenCounts(cacheWrite: 1_000_000)), 3.75, accuracy: 1e-9)
    }

    func testOneHourCacheWriteFallsBackToTheCacheWriteRate() throws {
        // gpt-6.1-sol publishes no 1-hour tariff: those tokens are priced, never unpriced or free.
        let counts = TokenCounts(cacheWrite: 1_000_000, cacheWrite1h: 1_000_000)
        let estimate = table.estimate(model: "gpt-6.1-sol", counts: counts)
        XCTAssertEqual(estimate.usd, 2.5, accuracy: 1e-9)
        XCTAssertEqual(estimate.unpricedTokens, 0)
        XCTAssertEqual(try cost("gpt-6.1-sol", counts), 2.5, accuracy: 1e-9)
        // With no cache-write rate either, the tokens stay unpriced.
        let unpriced = table.estimate(model: "grok-4.7", counts: counts)
        XCTAssertEqual(unpriced.usd, 0)
        XCTAssertEqual(unpriced.unpricedTokens, 1_000_000)
    }

    func testOneHourSubsetIsClampedToCacheWrite() throws {
        // A row claiming more 1-hour writes than cache writes cannot charge for tokens it does not have.
        let overclaimed = TokenCounts(cacheWrite: 1_000_000, cacheWrite1h: 4_000_000)
        XCTAssertEqual(try cost("claude-sonnet-4-5", overclaimed), 6.0, accuracy: 1e-9)
        XCTAssertEqual(try cost("claude-sonnet-4-5", TokenCounts(cacheWrite1h: 500_000)), 0, accuracy: 1e-9)
    }

    func testReasoningBilledAtOutputRate() {
        // claude-sonnet-5-5 output rate is 10.0.
        let estimate = table.estimate(model: "claude-sonnet-5-5", counts: TokenCounts(output: 250_000, reasoning: 750_000))
        XCTAssertEqual(estimate.usd, 10.0, accuracy: 1e-9)
        XCTAssertEqual(estimate.unpricedTokens, 0)
    }

    func testUncategorizedTokensAreNeverPriced() {
        let counts = TokenCounts(input: 1_000_000, uncategorized: 42)
        let estimate = table.estimate(model: "claude-sonnet-5-5", counts: counts)
        XCTAssertEqual(estimate.usd, 2.0, accuracy: 1e-9)
        XCTAssertEqual(estimate.unpricedTokens, 42)
        XCTAssertNil(table.cost(model: "claude-sonnet-5-5", counts: counts))
    }

    func testSyntheticTableIsUnchanged() throws {
        XCTAssertEqual(try XCTUnwrap(PriceTable.synthetic.cost(model: "claude-sonnet-5-5", counts: TokenCounts(input: 1_000_000))), 3, accuracy: 1e-9)
        XCTAssertNil(PriceTable.synthetic.cost(model: "kimi-k3.1-pro", counts: TokenCounts(input: 1_000_000)))
    }

    func testCacheSavingsCoversRatesAliasesMissingAndZeroReads() throws {
        // claude-sonnet-4-5: input 3.0, cacheRead 0.30, cacheWrite 3.75 -> read-side saving ignores cacheWrite.
        let counts = TokenCounts(input: 500_000, cacheRead: 2_000_000, cacheWrite: 1_000_000, output: 100_000)
        XCTAssertEqual(try XCTUnwrap(table.cacheSavings(model: "claude-sonnet-4-5", counts: counts)), 5.4, accuracy: 1e-9)
        // Alias + provider prefix resolves through the same lookup as estimate(model:counts:).
        XCTAssertEqual(try XCTUnwrap(table.cacheSavings(model: "router/claude-4-5-sonnet", counts: counts)), 5.4, accuracy: 1e-9)
        // Zero cache reads with valid rates returns 0 rather than nil.
        XCTAssertEqual(try XCTUnwrap(table.cacheSavings(model: "claude-sonnet-4-5", counts: TokenCounts(input: 1_000_000))), 0, accuracy: 1e-9)
        // Unknown model returns nil.
        XCTAssertNil(table.cacheSavings(model: "no-such-model-99", counts: counts))

        let missingRates = PriceTable(version: "fixture", rates: [
            "no-input": .init(input: nil, cacheRead: 0.1, cacheWrite: nil, output: 1),
            "no-cache-read": .init(input: 2, cacheRead: nil, cacheWrite: nil, output: 1),
        ])
        XCTAssertNil(missingRates.cacheSavings(model: "no-input", counts: counts))
        XCTAssertNil(missingRates.cacheSavings(model: "no-cache-read", counts: counts))
        XCTAssertNil(missingRates.cacheSavings(model: "no-cache-read", counts: .zero))
    }
}
