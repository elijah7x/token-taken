import XCTest
@testable import TokenTakenKit

final class LensSeriesTests: XCTestCase {
    private let store = SyntheticUsageStore()

    private func calendar(_ identifier: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: identifier)!
        return calendar
    }

    private func aggregator(_ zone: String) -> UsageAggregator {
        UsageAggregator(store: store, calendar: calendar(zone), now: SyntheticUsageStore.defaultToday)
    }

    private func sum(_ groups: [Breakdown]) -> TokenCounts {
        groups.reduce(.zero) { $0 + $1.counts }
    }

    func testBucketsMatchSummarySeriesAcrossPeriodsAndZones() throws {
        for zone in ["UTC", "Asia/Shanghai", "America/Los_Angeles"] {
            let agg = aggregator(zone)
            for period in Period.allCases {
                let summary = try agg.summary(for: period)
                let buckets = try agg.lensBuckets(for: period)
                let context = "\(zone) \(period)"
                XCTAssertEqual(buckets.count, summary.series.count, context)
                for (bucket, point) in zip(buckets, summary.series) {
                    XCTAssertEqual(bucket.id, point.id, context)
                    XCTAssertEqual(bucket.start, point.start, context)
                    XCTAssertLessThan(bucket.start, bucket.end, context)
                    XCTAssertEqual(bucket.label, point.label, context)
                    XCTAssertEqual(bucket.isFuture, point.isFuture, context)
                    XCTAssertEqual(bucket.isKnown, point.isKnown, context)
                    XCTAssertEqual(bucket.total, bucket.counts.total, context)
                    XCTAssertEqual(bucket.total, point.total, context)
                    XCTAssertEqual(bucket.bySource.mapValues(\.total), point.bySource, context)
                }
                for index in 0..<max(0, buckets.count - 1) {
                    XCTAssertEqual(buckets[index].end, buckets[index + 1].start, context)
                }
            }
        }

        // 23-hour spring-forward DST day in America/New_York.
        let viewer = calendar("America/New_York")
        let now = ISO8601DateFormatter().date(from: "2026-03-09T03:30:00Z")!
        let bundle = Bundle(for: LensSeriesTests.self)
        let url = try XCTUnwrap(bundle.url(forResource: "tokscale-hourly", withExtension: "json"))
        let hourly = try TokscaleCollector.parseHourly(
            data: Data(contentsOf: url),
            client: "claude",
            deviceID: "test",
            timeZone: viewer.timeZone,
            now: now
        )
        let record = UsageRecord(
            day: "2026-03-08",
            timeZoneID: viewer.timeZone.identifier,
            deviceID: "test",
            sourceID: "claude",
            modelID: "fixture",
            counts: TokenCounts(input: 1_000, cacheRead: 300, cacheWrite: 100, output: 200, reasoning: 100)
        )
        let dstAggregator = UsageAggregator(
            store: LensFixtureStore(daily: [record], hours: hourly),
            calendar: viewer,
            now: now
        )
        let dstSummary = try dstAggregator.summary(for: .day)
        let dstBuckets = try dstAggregator.lensBuckets(for: .day)
        XCTAssertEqual(dstBuckets.count, 23)
        XCTAssertEqual(dstBuckets.map(\.start), dstSummary.series.map(\.start))
        XCTAssertEqual(dstBuckets.map(\.label), dstSummary.series.map(\.label))
        XCTAssertEqual(dstBuckets.map(\.isFuture), dstSummary.series.map(\.isFuture))
        XCTAssertEqual(dstBuckets.map(\.isKnown), dstSummary.series.map(\.isKnown))
    }

    func testNonFutureBucketsMatchSummaryTotalsAndCosts() throws {
        for zone in ["UTC", "Asia/Shanghai", "America/Los_Angeles"] {
            let agg = aggregator(zone)
            for period in [Period.week, .month] {
                let summary = try agg.summary(for: period)
                let buckets = try agg.lensBuckets(for: period)
                let context = "\(zone) \(period)"

                let active = buckets.filter { !$0.isFuture }
                let countsSum = active.reduce(TokenCounts.zero) { $0 + $1.counts }
                XCTAssertEqual(countsSum, summary.total, context)

                var usd = 0.0
                var unpriced: Int64 = 0
                for bucket in active {
                    let cost = try XCTUnwrap(bucket.cost, "\(context) bucket \(bucket.id)")
                    usd += cost.estimatedUSD
                    unpriced += cost.unpricedTokens
                    XCTAssertEqual(cost.priceTableVersion, summary.cost.priceTableVersion, context)
                    XCTAssertEqual(bucket.bySource.values.reduce(TokenCounts.zero) { $0 + $1 }, bucket.counts, context)
                    XCTAssertEqual(bucket.byModel.values.reduce(TokenCounts.zero) { $0 + $1 }, bucket.counts, context)
                    XCTAssertEqual(bucket.byDevice.values.reduce(TokenCounts.zero) { $0 + $1 }, bucket.counts, context)
                }
                XCTAssertEqual(usd, summary.cost.estimatedUSD, accuracy: 1e-6, context)
                XCTAssertEqual(unpriced, summary.cost.unpricedTokens, context)

                let fullSlice = agg.lensSlice(buckets, range: 0...(buckets.count - 1), period: period)
                XCTAssertEqual(fullSlice.counts, summary.total, context)
                XCTAssertEqual(fullSlice.bySource, summary.bySource, context)
                XCTAssertEqual(fullSlice.byModel, summary.byModel, context)
                XCTAssertEqual(fullSlice.byDevice, summary.byDevice, context)
                XCTAssertTrue(fullSlice.hasModelDetail, context)
                let sliceCost = try XCTUnwrap(fullSlice.cost, context)
                XCTAssertEqual(sliceCost.estimatedUSD, summary.cost.estimatedUSD, accuracy: 1e-6, context)
                XCTAssertEqual(sliceCost.unpricedTokens, summary.cost.unpricedTokens, context)
                XCTAssertEqual(sliceCost.priceTableVersion, summary.cost.priceTableVersion, context)
            }
        }
    }

    func testDayPeriodOmitsModelDetailAndCost() throws {
        let agg = aggregator("UTC")
        let buckets = try agg.lensBuckets(for: .day)
        XCTAssertEqual(buckets.count, 24)
        for bucket in buckets {
            XCTAssertTrue(bucket.byModel.isEmpty)
            XCTAssertNil(bucket.cost)
        }

        let slice = agg.lensSlice(buckets, range: 0...23, period: .day)
        XCTAssertFalse(slice.hasModelDetail)
        XCTAssertTrue(slice.byModel.isEmpty)
        XCTAssertNil(slice.cost)
        XCTAssertGreaterThan(slice.counts.total, 0)
        XCTAssertEqual(sum(slice.bySource), slice.counts)
        XCTAssertEqual(sum(slice.byDevice), slice.counts)

        // Explicit zero hourly coverage rows establish `isKnown` without polluting slice breakdowns.
        let viewer = calendar("UTC")
        let dayStart = ISO8601DateFormatter().date(from: "2026-11-09T00:00:00Z")!
        let now = dayStart.addingTimeInterval(10 * 3_600 + 1_800)
        let hour8 = dayStart.addingTimeInterval(8 * 3_600)
        let fixture = LensFixtureStore(
            devices: [Device(id: "mac-1", name: "Desk Studio")],
            daily: [
                UsageRecord(
                    day: "2026-11-09",
                    timeZoneID: "UTC",
                    deviceID: "mac-1",
                    sourceID: "claude",
                    modelID: "claude-opus-5-5",
                    counts: TokenCounts(input: 120, output: 30)
                ),
                UsageRecord(
                    day: "2026-11-09",
                    timeZoneID: "UTC",
                    deviceID: "mac-1",
                    sourceID: "codex",
                    modelID: "gpt-6.1",
                    counts: TokenCounts(input: 50)
                ),
            ],
            hours: [
                HourlyUsage(
                    hourStart: hour8,
                    deviceID: "mac-1",
                    sourceID: "claude",
                    counts: TokenCounts(input: 120, output: 30),
                    eventCount: 2,
                    reasoningKnown: false
                ),
                HourlyUsage(
                    hourStart: hour8,
                    deviceID: "mac-1",
                    sourceID: "codex",
                    counts: .zero,
                    eventCount: 0,
                    reasoningKnown: false
                ),
            ]
        )
        let dayAgg = UsageAggregator(store: fixture, calendar: viewer, now: now)
        let dayBuckets = try dayAgg.lensBuckets(for: .day)
        XCTAssertTrue(dayBuckets[8].isKnown)
        XCTAssertTrue(dayBuckets[8].byModel.isEmpty)
        XCTAssertNil(dayBuckets[8].cost)

        let hour8Slice = dayAgg.lensSlice(dayBuckets, range: 8...8, period: .day)
        XCTAssertFalse(hour8Slice.hasModelDetail)
        XCTAssertTrue(hour8Slice.byModel.isEmpty)
        XCTAssertNil(hour8Slice.cost)
        XCTAssertEqual(hour8Slice.bySource, [
            Breakdown(id: "claude", name: "Claude Code", counts: TokenCounts(input: 120, output: 30)),
        ])
        XCTAssertEqual(hour8Slice.byDevice, [
            Breakdown(id: "mac-1", name: "Desk Studio", counts: TokenCounts(input: 120, output: 30)),
        ])
    }

    func testLensSliceSummationSortingClampingAndFutureSkipping() throws {
        var viewer = calendar("Asia/Shanghai")
        viewer.locale = Locale(identifier: "en_US_POSIX")
        viewer.firstWeekday = 1

        let devices = [
            Device(id: "dev-a", name: "Studio Mac"),
            Device(id: "dev-b", name: "Travel Air"),
        ]
        let prices = PriceTable(version: "fixture-v1", rates: [
            "model-fast": .init(input: 2, cacheRead: 0.2, cacheWrite: 0, output: 10),
            "model-deep": .init(input: 5, cacheRead: 0.5, cacheWrite: 1, output: 20),
        ])
        let fixture = LensFixtureStore(
            devices: devices,
            daily: [
                // Mon 2026-11-09 (bucket 0): 1.5M tokens, $15.00
                UsageRecord(
                    day: "2026-11-09",
                    timeZoneID: viewer.timeZone.identifier,
                    deviceID: "dev-a",
                    sourceID: "claude",
                    modelID: "model-deep",
                    counts: TokenCounts(input: 1_000_000, output: 500_000)
                ),
                // Tue 2026-11-10 (bucket 1): 3.0M tokens ($14.00) + 0.4M unpriced tokens
                UsageRecord(
                    day: "2026-11-10",
                    timeZoneID: viewer.timeZone.identifier,
                    deviceID: "dev-b",
                    sourceID: "codex",
                    modelID: "model-fast",
                    counts: TokenCounts(input: 2_000_000, output: 1_000_000)
                ),
                UsageRecord(
                    day: "2026-11-10",
                    timeZoneID: viewer.timeZone.identifier,
                    deviceID: "dev-a",
                    sourceID: "kimi",
                    modelID: "model-unpriced",
                    counts: TokenCounts(input: 400_000)
                ),
                // Wed 2026-11-11 (bucket 2): 0.6M tokens, $3.00
                UsageRecord(
                    day: "2026-11-11",
                    timeZoneID: viewer.timeZone.identifier,
                    deviceID: "dev-b",
                    sourceID: "claude",
                    modelID: "model-deep",
                    counts: TokenCounts(input: 600_000)
                ),
            ]
        )

        // Wednesday 2026-11-11 12:00: buckets 0..2 (Mon..Wed) are active; buckets 3..6 (Thu..Sun) are future.
        let wednesdayNow = UsageDay.date(from: "2026-11-11", in: viewer.timeZone)!.addingTimeInterval(12 * 3_600)
        let agg = UsageAggregator(store: fixture, calendar: viewer, now: wednesdayNow, priceTable: prices)
        let buckets = try agg.lensBuckets(for: .week)
        XCTAssertEqual(buckets.count, 7)
        XCTAssertEqual(buckets.map(\.isFuture), [false, false, false, true, true, true, true])

        // Sub-range Tue..Wed (1...2): sums counts, resolves names, sorts descending by total.
        let subSlice = agg.lensSlice(buckets, range: 1...2, period: .week)
        XCTAssertEqual(subSlice.range, 1...2)
        XCTAssertEqual(subSlice.start, buckets[1].start)
        XCTAssertEqual(subSlice.end, buckets[2].end)
        XCTAssertEqual(subSlice.counts, TokenCounts(input: 3_000_000, output: 1_000_000))
        XCTAssertTrue(subSlice.hasModelDetail)
        XCTAssertEqual(subSlice.bySource, [
            Breakdown(id: "codex", name: "Codex", counts: TokenCounts(input: 2_000_000, output: 1_000_000)),
            Breakdown(id: "claude", name: "Claude Code", counts: TokenCounts(input: 600_000)),
            Breakdown(id: "kimi", name: "Kimi Code", counts: TokenCounts(input: 400_000)),
        ])
        XCTAssertEqual(subSlice.byModel, [
            Breakdown(id: "model-fast", name: "model-fast", counts: TokenCounts(input: 2_000_000, output: 1_000_000), cacheSavingsUSD: 0),
            Breakdown(id: "model-deep", name: "model-deep", counts: TokenCounts(input: 600_000), cacheSavingsUSD: 0),
            Breakdown(id: "model-unpriced", name: "model-unpriced", counts: TokenCounts(input: 400_000)),
        ])
        XCTAssertEqual(subSlice.byDevice, [
            Breakdown(id: "dev-b", name: "Travel Air", counts: TokenCounts(input: 2_600_000, output: 1_000_000)),
            Breakdown(id: "dev-a", name: "Studio Mac", counts: TokenCounts(input: 400_000)),
        ])
        let subCost = try XCTUnwrap(subSlice.cost)
        XCTAssertEqual(subCost.estimatedUSD, 17.0, accuracy: 1e-9)
        XCTAssertEqual(subCost.unpricedTokens, 400_000)
        XCTAssertEqual(subCost.priceTableVersion, "fixture-v1")

        // Out-of-bounds range is clamped to 0...6 and future buckets are skipped even if populated.
        var syntheticFuture = buckets
        syntheticFuture[4] = LensBucket(
            id: 4,
            start: buckets[4].start,
            end: buckets[4].end,
            label: buckets[4].label,
            counts: TokenCounts(input: 9_000_000),
            bySource: ["grok": TokenCounts(input: 9_000_000)],
            byModel: ["grok-5": TokenCounts(input: 9_000_000)],
            byDevice: ["dev-a": TokenCounts(input: 9_000_000)],
            cost: CostEstimate(estimatedUSD: 999, unpricedTokens: 0, priceTableVersion: "fixture-v1"),
            isFuture: true
        )
        let clampedSlice = agg.lensSlice(syntheticFuture, range: -5...99, period: .week)
        XCTAssertEqual(clampedSlice.range, 0...6)
        XCTAssertEqual(clampedSlice.start, buckets[0].start)
        XCTAssertEqual(clampedSlice.end, buckets[2].end)
        XCTAssertEqual(clampedSlice.counts, TokenCounts(input: 4_000_000, output: 1_500_000))
        XCTAssertFalse(clampedSlice.bySource.contains { $0.id == "grok" })
        let clampedCost = try XCTUnwrap(clampedSlice.cost)
        XCTAssertEqual(clampedCost.estimatedUSD, 32.0, accuracy: 1e-9)
        XCTAssertEqual(clampedCost.unpricedTokens, 400_000)
        XCTAssertEqual(clampedCost.priceTableVersion, "fixture-v1")

        // Ranges completely outside either bound clamp cleanly without crashing.
        let leftClamped = agg.lensSlice(buckets, range: -10 ... -2, period: .week)
        XCTAssertEqual(leftClamped.range, 0...0)
        XCTAssertEqual(leftClamped.counts, buckets[0].counts)

        let rightClamped = agg.lensSlice(buckets, range: 20...30, period: .week)
        XCTAssertEqual(rightClamped.range, 6...6)
        XCTAssertEqual(rightClamped.counts, .zero)
        XCTAssertTrue(rightClamped.bySource.isEmpty)
        XCTAssertTrue(rightClamped.byModel.isEmpty)
        XCTAssertTrue(rightClamped.byDevice.isEmpty)

        // Any nil cost among non-future buckets in the interval makes the whole slice cost nil.
        var missingCost = buckets
        missingCost[1] = LensBucket(
            id: 1,
            start: buckets[1].start,
            end: buckets[1].end,
            label: buckets[1].label,
            counts: buckets[1].counts,
            bySource: buckets[1].bySource,
            byModel: buckets[1].byModel,
            byDevice: buckets[1].byDevice,
            cost: nil,
            isFuture: false
        )
        XCTAssertNil(agg.lensSlice(missingCost, range: 0...2, period: .week).cost)
    }

    func testPreloadedRowsServeLensWithoutExtraStoreReads() throws {
        let counting = LensCountingStore(devices: store.devices, daily: store.records(), hours: store.hourly())
        let rows = try UsageAggregator.preload(counting)
        let agg = UsageAggregator(
            store: counting,
            rows: rows,
            calendar: calendar("UTC"),
            now: SyntheticUsageStore.defaultToday
        )
        _ = try agg.summary(for: .month)
        _ = try agg.summary(for: .day)
        let monthBuckets = try agg.lensBuckets(for: .month)
        let dayBuckets = try agg.lensBuckets(for: .day)
        _ = agg.lensSlice(monthBuckets, range: 0...5, period: .month)
        _ = agg.lensSlice(dayBuckets, range: 0...5, period: .day)
        XCTAssertEqual(counting.recordReads, 1)
        XCTAssertEqual(counting.hourReads, 1)
    }

    // MARK: - Callout placement

    private func calloutBarOverlap(_ card: LensCalloutRect, _ bars: [LensCalloutBarObstacle]) -> Double {
        bars.reduce(0) { $0 + $1.rect.intersectionArea(card) }
    }

    private func calloutOcclusion(_ card: LensCalloutRect, lensRect: LensCalloutRect, bars: [LensCalloutBarObstacle]) -> Double {
        card.intersectionArea(lensRect) + calloutBarOverlap(card, bars)
    }

    func testCalloutRectGeometryAndIntersectionArea() {
        let rect = LensCalloutRect(x: 10, y: 20, width: 30, height: 40)
        XCTAssertEqual(rect.minX, 10)
        XCTAssertEqual(rect.maxX, 40)
        XCTAssertEqual(rect.minY, 20)
        XCTAssertEqual(rect.maxY, 60)
        XCTAssertEqual(rect.area, 1_200)

        // Partial overlap shares a 10 × 10 region, symmetrically.
        let corner = LensCalloutRect(x: 30, y: 50, width: 30, height: 40)
        XCTAssertEqual(rect.intersectionArea(corner), 100, accuracy: 1e-9)
        XCTAssertEqual(corner.intersectionArea(rect), 100, accuracy: 1e-9)
        // Containment shares the smaller rect's area.
        let inner = LensCalloutRect(x: 15, y: 25, width: 5, height: 5)
        XCTAssertEqual(rect.intersectionArea(inner), 25, accuracy: 1e-9)
        XCTAssertEqual(inner.intersectionArea(rect), 25, accuracy: 1e-9)
        XCTAssertEqual(rect.intersectionArea(rect), 1_200, accuracy: 1e-9)
        // Disjoint, edge-touching, and degenerate rects share no area.
        XCTAssertEqual(rect.intersectionArea(LensCalloutRect(x: 40, y: 20, width: 30, height: 40)), 0, accuracy: 1e-9)
        XCTAssertEqual(rect.intersectionArea(LensCalloutRect(x: 10, y: 60, width: 30, height: 40)), 0, accuracy: 1e-9)
        XCTAssertEqual(rect.intersectionArea(LensCalloutRect(x: 45, y: 65, width: 30, height: 40)), 0, accuracy: 1e-9)
        let degenerate = LensCalloutRect(x: 20, y: 30, width: 0, height: 10)
        XCTAssertEqual(degenerate.area, 0)
        XCTAssertEqual(rect.intersectionArea(degenerate), 0, accuracy: 1e-9)
        XCTAssertEqual(rect.intersectionArea(LensCalloutRect(x: 20, y: 30, width: 10, height: 0)), 0, accuracy: 1e-9)
    }

    func testCalloutPlacementValueTypesAreEquatable() {
        let rect = LensCalloutRect(x: 1, y: 2, width: 3, height: 4)
        XCTAssertEqual(rect, LensCalloutRect(x: 1, y: 2, width: 3, height: 4))
        XCTAssertNotEqual(rect, LensCalloutRect(x: 1, y: 2, width: 3, height: 5))

        let obstacle = LensCalloutBarObstacle(index: 7, rect: rect)
        XCTAssertEqual(obstacle, LensCalloutBarObstacle(index: 7, rect: rect))
        XCTAssertNotEqual(obstacle, LensCalloutBarObstacle(index: 8, rect: rect))
        XCTAssertNotEqual(obstacle, LensCalloutBarObstacle(index: 7, rect: LensCalloutRect(x: 0, y: 2, width: 3, height: 4)))

        XCTAssertEqual(LensCalloutPlacement.Side.left.rawValue, "left")
        XCTAssertEqual(LensCalloutPlacement.Side.right.rawValue, "right")
        let placement = LensCalloutPlacement(x: 5, y: 6, side: .left)
        XCTAssertEqual(placement.x, 5)
        XCTAssertEqual(placement.y, 6)
        XCTAssertEqual(placement, LensCalloutPlacement(x: 5, y: 6, side: .left))
        XCTAssertNotEqual(placement, LensCalloutPlacement(x: 5, y: 6, side: .right))
        XCTAssertNotEqual(placement, LensCalloutPlacement(x: 5, y: 7, side: .left))
    }

    func testCalloutPlacementMovesRightWhenTheLeftmostBucketLeavesNoRoomOnTheLeft() {
        let chart = CalloutChart.month
        let lensRect = chart.lens(at: 0, count: 30) // x 23…79
        let bars = chart.bars(count: 30) { _ in 10 }

        let result = chart.place(lensRect: lensRect, activeRange: 0...0, bars: bars)
        XCTAssertEqual(result.placement.side, .right)
        XCTAssertEqual(result.placement.x, lensRect.maxX + 10, accuracy: 1e-9)
        XCTAssertEqual(result.card.intersectionArea(lensRect), 0, accuracy: 1e-9)
        XCTAssertEqual(calloutBarOverlap(result.card, bars), 0, accuracy: 1e-9)
        XCTAssertGreaterThanOrEqual(result.card.minX, 4)
        XCTAssertLessThanOrEqual(result.card.maxX, chart.width - 4)

        let gapped = chart.place(lensRect: lensRect, activeRange: 0...0, bars: bars, lensGap: 24)
        XCTAssertEqual(gapped.placement.side, .right)
        XCTAssertEqual(gapped.placement.x, lensRect.maxX + 24, accuracy: 1e-9)
        XCTAssertEqual(gapped.card.intersectionArea(lensRect), 0, accuracy: 1e-9)
    }

    func testCalloutPlacementMovesLeftWhenTheRightmostBucketLeavesNoRoomOnTheRight() {
        let chart = CalloutChart.month
        let lensRect = chart.lens(at: 29, count: 30) // x 313…369
        let bars = chart.bars(count: 30) { _ in 10 }

        let result = chart.place(lensRect: lensRect, activeRange: 29...29, bars: bars)
        XCTAssertEqual(result.placement.side, .left)
        XCTAssertEqual(result.placement.x, lensRect.minX - 10 - 140, accuracy: 1e-9)
        XCTAssertEqual(result.card.maxX, lensRect.minX - 10, accuracy: 1e-9)
        XCTAssertEqual(result.card.intersectionArea(lensRect), 0, accuracy: 1e-9)
        XCTAssertEqual(calloutBarOverlap(result.card, bars), 0, accuracy: 1e-9)
        XCTAssertGreaterThanOrEqual(result.card.minX, 4)

        let gapped = chart.place(lensRect: lensRect, activeRange: 29...29, bars: bars, lensGap: 24)
        XCTAssertEqual(gapped.placement.side, .left)
        XCTAssertEqual(gapped.placement.x, lensRect.minX - 24 - 140, accuracy: 1e-9)
        XCTAssertEqual(gapped.card.intersectionArea(lensRect), 0, accuracy: 1e-9)
    }

    func testCalloutPlacementPrefersTheClearFutureSideOfAMonthChart() {
        let chart = CalloutChart.month
        let lensRect = chart.lens(at: 15, count: 30) // x 173…229
        // Tall history to the left of the lens; the active bucket, a few short buckets, then an empty future on the right.
        let bars = chart.bars(count: 30) { index in index <= 14 ? 150 : (index <= 18 ? 10 : 0) }

        let result = chart.place(lensRect: lensRect, activeRange: 15...15, bars: bars)
        XCTAssertEqual(result.placement.side, .right)
        XCTAssertEqual(result.placement.x, lensRect.maxX + 10, accuracy: 1e-9)
        XCTAssertEqual(result.placement.y, lensRect.minY, accuracy: 1e-9) // aligned with the lens top rim
        XCTAssertEqual(result.card.intersectionArea(lensRect), 0, accuracy: 1e-9)
        XCTAssertEqual(calloutBarOverlap(result.card, bars), 0, accuracy: 1e-9)

        // Both slots fit; the left one would cover the tall bars beside the y axis.
        let leftCard = LensCalloutRect(x: lensRect.minX - 10 - 140, y: lensRect.minY, width: 140, height: 96)
        XCTAssertGreaterThanOrEqual(leftCard.minX, 4)
        XCTAssertGreaterThan(calloutBarOverlap(leftCard, bars), 0)
    }

    func testCalloutPlacementMovesLeftIntoTheAxisGutterWhenTallBarsAreOnTheRight() {
        let chart = CalloutChart.month
        let lensRect = chart.lens(at: 15, count: 30) // x 173…229
        // Low and empty history on the left; tall bars from the active bucket rightwards.
        let bars = chart.bars(count: 30) { index in index < 15 ? (index % 2 == 0 ? 10 : 0) : 150 }

        let result = chart.place(lensRect: lensRect, activeRange: 15...15, bars: bars)
        XCTAssertEqual(result.placement.side, .left)
        XCTAssertEqual(result.placement.x, lensRect.minX - 10 - 140, accuracy: 1e-9)
        XCTAssertGreaterThanOrEqual(result.placement.x, 4)
        XCTAssertLessThan(result.card.minX, chart.plotRect.minX) // reaches into the y-axis label gutter
        XCTAssertEqual(result.card.intersectionArea(lensRect), 0, accuracy: 1e-9)
        XCTAssertEqual(calloutBarOverlap(result.card, bars), 0, accuracy: 1e-9)

        let rightCard = LensCalloutRect(x: lensRect.maxX + 10, y: 4, width: 140, height: 96)
        XCTAssertLessThanOrEqual(rightCard.maxX, chart.width - 4)
        XCTAssertGreaterThan(calloutBarOverlap(rightCard, bars), 0)
    }

    func testCalloutPlacementBreaksTiesTowardsTheRightEvenWhenTheLeftSlotReachesTheAxisGutter() {
        let chart = CalloutChart.month
        let bars = chart.bars(count: 30) { _ in 10 } // every slot is clear where the card sits
        let cases: [(name: String, lensRect: LensCalloutRect, activeRange: ClosedRange<Int>)] = [
            // Left slot x = 33, inside the gutter.
            ("left slot starts inside the gutter", chart.lens(at: 14, count: 30), 14...14),
            // Left slot x = 46, flush with the plot's left edge.
            ("left slot starts flush with the plot", LensCalloutRect(x: 176, y: 14, width: 56, height: 168), 15...15),
            // Left slot x = 63, fully inside the plot.
            ("left slot sits inside the plot", chart.lens(at: 17, count: 30), 17...17),
        ]
        for testCase in cases {
            let result = chart.place(lensRect: testCase.lensRect, activeRange: testCase.activeRange, cardWidth: 120, bars: bars)
            XCTAssertEqual(result.placement.side, .right, testCase.name)
            XCTAssertEqual(result.placement.x, testCase.lensRect.maxX + 10, accuracy: 1e-9, testCase.name)
            XCTAssertEqual(calloutBarOverlap(result.card, bars), 0, accuracy: 1e-9, testCase.name)
        }
    }

    func testCalloutPlacementHysteresisKeepsThePreferredSideWithinTheMargin() {
        let chart = CalloutChart.month
        let lensRect = chart.lens(at: 15, count: 30) // left slot x 23, right slot x 239
        // Left slot clear; three bars poke 48pt into the right slot (≈6% of the 140 × 96 card).
        let slightlyClearerLeft = chart.bars(count: 30) { index in index <= 15 ? 10 : ((20...22).contains(index) ? 124 : 0) }
        // Right slot clear; three bars poke 48pt into the left slot (≈6% of the card).
        let slightlyClearerRight = chart.bars(count: 30) { index in index >= 15 ? 10 : ((0...2).contains(index) ? 124 : 0) }
        // Left slot clear; eleven tall bars fill ≈36% of the right slot.
        let substantiallyClearerLeft = chart.bars(count: 30) { index in index <= 15 ? 10 : (index >= 19 ? 150 : 0) }
        let clear = chart.bars(count: 30) { _ in 10 }

        // Preferred .right while the left is only slightly clearer: the card stays put.
        let kept = chart.place(lensRect: lensRect, activeRange: 15...15, bars: slightlyClearerLeft, preferredSide: .right)
        XCTAssertEqual(kept.placement.side, .right)
        XCTAssertEqual(kept.placement.x, lensRect.maxX + 10, accuracy: 1e-9)
        XCTAssertGreaterThan(calloutBarOverlap(kept.card, slightlyClearerLeft), 0)

        // Mirror: preferred .left while the right is only slightly clearer.
        let keptLeft = chart.place(lensRect: lensRect, activeRange: 15...15, bars: slightlyClearerRight, preferredSide: .left)
        XCTAssertEqual(keptLeft.placement.side, .left)
        XCTAssertEqual(keptLeft.placement.x, lensRect.minX - 10 - 140, accuracy: 1e-9)

        // Exact tie: the preferred side outranks the .right tie-breaker.
        let tied = chart.place(lensRect: lensRect, activeRange: 15...15, bars: clear, preferredSide: .left)
        XCTAssertEqual(tied.placement.side, .left)

        // A wider margin tolerates even the substantially clearer side.
        let lenient = chart.place(
            lensRect: lensRect,
            activeRange: 15...15,
            bars: substantiallyClearerLeft,
            preferredSide: .right,
            hysteresisMargin: 0.5
        )
        XCTAssertEqual(lenient.placement.side, .right)
    }

    func testCalloutPlacementHysteresisFlipsWhenTheOtherSideIsSubstantiallyClearerOrInfeasible() {
        let chart = CalloutChart.month
        let lensRect = chart.lens(at: 15, count: 30)
        let slightlyClearerLeft = chart.bars(count: 30) { index in index <= 15 ? 10 : ((20...22).contains(index) ? 124 : 0) }
        // Right slot clear; twelve tall bars fill ≈40% of the left slot.
        let substantiallyClearerRight = chart.bars(count: 30) { index in index >= 15 ? 10 : (index <= 11 ? 150 : 0) }
        let substantiallyClearerLeft = chart.bars(count: 30) { index in index <= 15 ? 10 : (index >= 19 ? 150 : 0) }

        // Preferred .right, but the left is substantially clearer: flip.
        let flipped = chart.place(lensRect: lensRect, activeRange: 15...15, bars: substantiallyClearerLeft, preferredSide: .right)
        XCTAssertEqual(flipped.placement.side, .left)
        XCTAssertEqual(flipped.placement.x, lensRect.minX - 10 - 140, accuracy: 1e-9)

        // Mirror: preferred .left, but the right is substantially clearer: flip.
        let flippedRight = chart.place(
            lensRect: lensRect,
            activeRange: 15...15,
            bars: substantiallyClearerRight,
            preferredSide: .left
        )
        XCTAssertEqual(flippedRight.placement.side, .right)
        XCTAssertEqual(flippedRight.placement.x, lensRect.maxX + 10, accuracy: 1e-9)

        // A margin below the small ≈6% difference flips on it as well.
        let strict = chart.place(
            lensRect: lensRect,
            activeRange: 15...15,
            bars: slightlyClearerLeft,
            preferredSide: .right,
            hysteresisMargin: 0.005
        )
        XCTAssertEqual(strict.placement.side, .left)

        // Preferred .right on the rightmost bucket: the right slot is off-chart, so flip regardless of bar overlap.
        let edgeLens = chart.lens(at: 29, count: 30) // x 313…369
        let tallBars = chart.bars(count: 30) { _ in 150 }
        let forced = chart.place(lensRect: edgeLens, activeRange: 29...29, bars: tallBars, preferredSide: .right)
        XCTAssertEqual(forced.placement.side, .left)
        XCTAssertEqual(forced.placement.x, edgeLens.minX - 10 - 140, accuracy: 1e-9)
        XCTAssertEqual(forced.card.intersectionArea(edgeLens), 0, accuracy: 1e-9)
        XCTAssertGreaterThan(calloutBarOverlap(forced.card, tallBars), 0) // feasibility beats occlusion
    }

    func testCalloutPlacementWithoutAPreferredSideTakesTheClearerSide() {
        let chart = CalloutChart.month
        let lensRect = chart.lens(at: 15, count: 30)
        let slightlyClearerLeft = chart.bars(count: 30) { index in index <= 15 ? 10 : ((20...22).contains(index) ? 124 : 0) }
        let slightlyClearerRight = chart.bars(count: 30) { index in index >= 15 ? 10 : ((0...2).contains(index) ? 124 : 0) }
        let clear = chart.bars(count: 30) { _ in 10 }

        // No hysteresis without a preferred side: even a small difference picks the clearer side.
        XCTAssertEqual(chart.place(lensRect: lensRect, activeRange: 15...15, bars: slightlyClearerLeft).placement.side, .left)
        XCTAssertEqual(chart.place(lensRect: lensRect, activeRange: 15...15, bars: slightlyClearerRight).placement.side, .right)
        XCTAssertEqual(chart.place(lensRect: lensRect, activeRange: 15...15, bars: clear).placement.side, .right)
    }

    func testCalloutPlacementHonoursTopInsetAndClampsInsideTheChart() {
        let chart = CalloutChart.day
        let lensRect = chart.lens(at: 5, count: 24) // x 95…151; the left slot is off-chart
        let bars = chart.bars(count: 24) { index in index <= 5 ? 150 : 0 }

        let baseline = chart.place(lensRect: lensRect, activeRange: 5...5, cardWidth: 150, cardHeight: 120, bars: bars)
        XCTAssertEqual(baseline.placement.side, .right)
        XCTAssertEqual(baseline.placement.y, lensRect.minY, accuracy: 1e-9)

        // Day + Models reserves the top 28pt for the degradation banner.
        let shifted = chart.place(
            lensRect: lensRect,
            activeRange: 5...5,
            cardWidth: 150,
            cardHeight: 120,
            bars: bars,
            topInset: 28
        )
        XCTAssertEqual(shifted.placement.side, .right)
        XCTAssertEqual(shifted.placement.x, lensRect.maxX + 10, accuracy: 1e-9)
        XCTAssertGreaterThanOrEqual(shifted.placement.y, 28)
        XCTAssertGreaterThanOrEqual(shifted.card.minY, 28)
        XCTAssertLessThanOrEqual(shifted.card.maxY, chart.height - 4)

        // A card that exactly fills the remaining height still starts at the inset.
        let exact = chart.place(lensRect: lensRect, activeRange: 5...5, cardWidth: 150, cardHeight: 168, bars: bars, topInset: 28)
        XCTAssertEqual(exact.placement.y, 28, accuracy: 1e-9)
        XCTAssertEqual(exact.card.maxY, chart.height - 4, accuracy: 1e-9)

        // A taller card clamps upward toward the top inset instead of overflowing the bottom inset.
        let tall = chart.place(lensRect: lensRect, activeRange: 5...5, cardWidth: 150, cardHeight: 190, bars: bars, topInset: 4)
        XCTAssertEqual(tall.placement.y, 6, accuracy: 1e-9)
        XCTAssertGreaterThanOrEqual(tall.card.minY, 4)
        XCTAssertLessThanOrEqual(tall.card.maxY, chart.height - 4)
    }

    func testCalloutPlacementHonoursInsetWhenJudgingFeasibility() {
        let chart = CalloutChart.month
        let lensRect = chart.lens(at: 14, count: 30) // x 163…219; the left slot starts at x = 13
        let bars = chart.bars(count: 30) { index in index < 14 ? 10 : 150 }

        let tight = chart.place(lensRect: lensRect, activeRange: 14...14, bars: bars)
        XCTAssertEqual(tight.placement.side, .left) // x = 13 clears the default 4pt inset
        XCTAssertEqual(tight.placement.x, 13, accuracy: 1e-9)
        XCTAssertEqual(calloutBarOverlap(tight.card, bars), 0, accuracy: 1e-9)

        let wide = chart.place(lensRect: lensRect, activeRange: 14...14, bars: bars, inset: 20)
        XCTAssertEqual(wide.placement.side, .right) // x = 13 sits inside a 20pt inset
        XCTAssertEqual(wide.placement.x, lensRect.maxX + 10, accuracy: 1e-9)
        XCTAssertGreaterThanOrEqual(wide.card.minX, 20)
        XCTAssertLessThanOrEqual(wide.card.maxX, chart.width - 20)

        // An infeasible preferred side never wins, whatever the overlap on the other side.
        let forced = chart.place(lensRect: lensRect, activeRange: 14...14, bars: bars, inset: 20, preferredSide: .left)
        XCTAssertEqual(forced.placement.side, .right)
        XCTAssertGreaterThan(calloutBarOverlap(forced.card, bars), 0)
    }

    func testCalloutPlacementFallsBackToTheClearerCornerWhenNeitherSideFits() {
        let chart = CalloutChart.narrow
        // Ten-bucket pinned ranges on a 30-day month; the 140pt card fits on neither side of the lens.
        let scenarios: [
            (name: String, lensRect: LensCalloutRect, activeRange: ClosedRange<Int>, side: LensCalloutPlacement.Side, x: Double)
        ] = [
            ("lens on the right", LensCalloutRect(x: 137, y: 14, width: 78, height: 168), 20...29, .left, 4),
            ("lens on the left", LensCalloutRect(x: 12, y: 14, width: 78, height: 168), 0...9, .right, 76),
        ]
        for scenario in scenarios {
            // Only the pinned buckets are tall; the rest of the month is low.
            let bars = chart.bars(count: 30, barWidth: 3) { index in scenario.activeRange.contains(index) ? 150 : 10 }
            let result = chart.place(lensRect: scenario.lensRect, activeRange: scenario.activeRange, bars: bars)
            XCTAssertEqual(result.placement.side, scenario.side, scenario.name)
            XCTAssertEqual(result.placement.x, scenario.x, accuracy: 1e-9, scenario.name)
            XCTAssertGreaterThanOrEqual(result.card.minX, 4, scenario.name)
            XCTAssertLessThanOrEqual(result.card.maxX, chart.width - 4, scenario.name)
            XCTAssertGreaterThanOrEqual(result.card.minY, 4, scenario.name)
            XCTAssertLessThanOrEqual(result.card.maxY, chart.height - 4, scenario.name)

            // Centring the card over the lens (clamped into the chart) would occlude more lens + bar area.
            let lensCenterX = (scenario.lensRect.minX + scenario.lensRect.maxX) / 2
            let centeredX = min(max(lensCenterX - 70, 4), chart.width - 4 - 140)
            let centered = LensCalloutRect(x: centeredX, y: result.placement.y, width: 140, height: 96)
            XCTAssertNotEqual(result.placement.x, centeredX, scenario.name)
            XCTAssertLessThan(
                calloutOcclusion(result.card, lensRect: scenario.lensRect, bars: bars),
                calloutOcclusion(centered, lensRect: scenario.lensRect, bars: bars),
                scenario.name
            )
        }
    }
}

private struct LensFixtureStore: UsageStore {
    var devices: [Device] = []
    var daily: [UsageRecord]
    var hours: [HourlyUsage] = []
    func records() -> [UsageRecord] { daily }
    func hourly() -> [HourlyUsage] { hours }
}

private final class LensCountingStore: UsageStore, @unchecked Sendable {
    let devices: [Device]
    private let daily: [UsageRecord]
    private let hours: [HourlyUsage]
    private(set) var recordReads = 0
    private(set) var hourReads = 0

    init(devices: [Device], daily: [UsageRecord], hours: [HourlyUsage]) {
        self.devices = devices
        self.daily = daily
        self.hours = hours
    }

    func records() -> [UsageRecord] {
        recordReads += 1
        return daily
    }

    func hourly() -> [HourlyUsage] {
        hourReads += 1
        return hours
    }
}

/// Geometry for `LensCalloutPlacement` tests, mirroring `LensBarLayout`'s plot rect and single-bucket lens capsule.
private struct CalloutChart {
    let width: Double
    let height: Double
    let plotRect: LensCalloutRect

    /// 400 × 200 month chart: 30 slots of 10pt after the 46pt y-axis gutter.
    static let month = CalloutChart(width: 400, height: 200, plotRect: LensCalloutRect(x: 46, y: 22, width: 300, height: 154))
    /// 400 × 200 day chart: 24 slots of 14pt.
    static let day = CalloutChart(width: 400, height: 200, plotRect: LensCalloutRect(x: 46, y: 22, width: 336, height: 154))
    /// 220 × 200 narrow month chart: 30 slots of 5.2pt.
    static let narrow = CalloutChart(width: 220, height: 200, plotRect: LensCalloutRect(x: 46, y: 22, width: 156, height: 154))

    /// Single-bucket lens capsule: 56pt wide, plot height + 14pt tall, centred on `index`.
    func lens(at index: Int, count: Int) -> LensCalloutRect {
        let centerX = plotRect.minX + (Double(index) + 0.5) * (plotRect.width / Double(count))
        let lensHeight = plotRect.height + 14
        return LensCalloutRect(
            x: centerX - 28,
            y: (plotRect.minY + plotRect.maxY) / 2 - 1 - lensHeight / 2,
            width: 56,
            height: lensHeight
        )
    }

    /// Bars grow from the plot baseline; zero-height buckets are empty or future and emit no obstacle.
    func bars(count: Int, barWidth: Double = 6, heightAtIndex: (Int) -> Double) -> [LensCalloutBarObstacle] {
        let slotWidth = plotRect.width / Double(count)
        var obstacles: [LensCalloutBarObstacle] = []
        for index in 0..<count {
            let height = heightAtIndex(index)
            guard height > 0 else { continue }
            let centerX = plotRect.minX + (Double(index) + 0.5) * slotWidth
            obstacles.append(LensCalloutBarObstacle(index: index, rect: LensCalloutRect(
                x: centerX - barWidth / 2,
                y: plotRect.maxY - height,
                width: barWidth,
                height: height
            )))
        }
        return obstacles
    }

    func place(
        lensRect: LensCalloutRect,
        activeRange: ClosedRange<Int>,
        cardWidth: Double = 140,
        cardHeight: Double = 96,
        bars: [LensCalloutBarObstacle],
        topInset: Double = 4,
        inset: Double = 4,
        lensGap: Double = 10,
        preferredSide: LensCalloutPlacement.Side? = nil,
        hysteresisMargin: Double = 0.10
    ) -> CalloutResult {
        let placement = LensCalloutPlacement.resolve(
            chartWidth: width,
            chartHeight: height,
            plotRect: plotRect,
            lensRect: lensRect,
            activeRange: activeRange,
            cardWidth: cardWidth,
            cardHeight: cardHeight,
            bars: bars,
            topInset: topInset,
            inset: inset,
            lensGap: lensGap,
            preferredSide: preferredSide,
            hysteresisMargin: hysteresisMargin
        )
        return CalloutResult(
            placement: placement,
            card: LensCalloutRect(x: placement.x, y: placement.y, width: cardWidth, height: cardHeight)
        )
    }
}

private struct CalloutResult {
    let placement: LensCalloutPlacement
    /// The card rectangle the placement positions.
    let card: LensCalloutRect
}
