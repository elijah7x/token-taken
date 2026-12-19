import XCTest
@testable import TokenTakenKit

final class MobileReportBuilderTests: XCTestCase {
    private var directory: URL!
    private let device = Device(id: "device-a", name: "Desk Mac")
    private let zone = TimeZone(identifier: "Asia/Shanghai")!
    /// 2026-11-12 17:41 local in Asia/Shanghai.
    private var now: Date { ISO8601DateFormatter().date(from: "2026-11-12T09:41:07Z")! }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private func record(
        day: String,
        model: String = "model-a",
        source: String = "claude",
        input: Int64 = 0,
        output: Int64 = 0,
        uncategorized: Int64 = 0
    ) -> UsageRecord {
        UsageRecord(day: day, timeZoneID: zone.identifier, deviceID: device.id, sourceID: source,
            modelID: model, counts: TokenCounts(input: input, output: output, uncategorized: uncategorized))
    }

    private func report(_ records: [UsageRecord], remotes: [RemoteDeviceStatus] = []) -> MobileReport {
        MobileReportBuilder.build(records: records, device: device, appVersion: "0.1.0 (12)",
            generatedAt: now, timeZone: zone, remotes: remotes)
    }

    func testLast30DaysIsThirtyLocalDaysEndingToday() {
        let built = report([
            record(day: "2026-10-13", input: 1), // 30 days before today
            record(day: "2026-10-14", input: 100), // first day of the window
            record(day: "2026-11-12", input: 20), // today
        ])
        XCTAssertEqual(built.totals.last30Days.input, 120)
        XCTAssertEqual(built.totals.today.input, 20)
        XCTAssertEqual(built.totals.allTime.input, 121)
    }

    func testThisMonthStartsOnTheFirstAndStopsAtToday() {
        let built = report([
            record(day: "2026-10-31", input: 5),
            record(day: "2026-11-01", input: 7),
            record(day: "2026-11-13", input: 11), // after today
        ])
        XCTAssertEqual(built.totals.thisMonth.input, 7)
        XCTAssertEqual(built.totals.last30Days.input, 12)
        XCTAssertEqual(built.totals.allTime.input, 23)
    }

    func testMonthKeepsEightModelsPlusOther() throws {
        let records = (0..<10).map { index in
            record(day: "2026-11-05", model: "model-\(index)", input: Int64((10 - index) * 10))
        }
        let built = report(records)
        let month = try XCTUnwrap(built.months.first)
        XCTAssertEqual(month.month, "2026-11")
        XCTAssertEqual(month.models.count, 9)
        XCTAssertEqual(month.models.prefix(8).map(\.id), (0..<8).map { "model-\($0)" })
        XCTAssertEqual(month.models.map(\.total), [100, 90, 80, 70, 60, 50, 40, 30, 30])
        XCTAssertEqual(month.models.last?.id, MobileReportBuilder.otherSliceID)
        XCTAssertEqual(month.models.reduce(Int64(0)) { $0 + $1.total }, month.total)
    }

    func testEightModelsHaveNoOtherEntry() {
        let records = (0..<8).map { index in
            record(day: "2026-11-05", model: "model-\(index)", input: Int64(index + 1))
        }
        let built = report(records)
        XCTAssertEqual(built.months.first?.models.count, 8)
        XCTAssertFalse(built.months.first?.models.contains { $0.id == MobileReportBuilder.otherSliceID } ?? true)
    }

    func testTotalKeepsUncategorizedTokensOutOfTheNamedComponents() {
        let built = report([
            record(day: "2026-11-12", model: "unpriced-model", uncategorized: 40),
            record(day: "2026-11-12", input: 10, output: 5),
        ])
        XCTAssertEqual(built.totals.allTime.total, 55)
        XCTAssertEqual(built.totals.allTime.uncategorizedComponentSum, 15)
        XCTAssertEqual(built.totals.allTime.input, 10)
        XCTAssertEqual(built.totals.allTime.output, 5)
        XCTAssertEqual(built.months.first?.models.first { $0.id == "unpriced-model" }?.total, 40)
    }

    func testDaysAscendAndSkipDaysWithoutUsage() {
        let built = report([
            record(day: "2026-11-12", input: 1),
            record(day: "2026-10-14", input: 2),
            record(day: "2026-11-01", input: 3),
        ])
        XCTAssertEqual(built.days.map(\.day), ["2026-10-14", "2026-11-01", "2026-11-12"])
        XCTAssertEqual(built.days.map(\.total), [2, 3, 1])
        XCTAssertEqual(built.days.reduce(Int64(0)) { $0 + $1.total }, built.totals.allTime.total)
        XCTAssertEqual(built.months.map(\.month), ["2026-10", "2026-11"])
    }

    func testSourcesCarryCatalogDisplayNamesAndAscend() {
        let built = report([
            record(day: "2026-11-12", source: "pi", input: 3),
            record(day: "2026-11-12", source: "claude", input: 1),
        ])
        XCTAssertEqual(built.sources.map(\.id), ["claude", "pi"])
        XCTAssertEqual(built.sources.map(\.displayName), ["Claude Code", "pi"])
        XCTAssertEqual(built.months.first?.sources.map(\.id), ["pi", "claude"])
    }

    func testCoverageListsThisMacFirstAndSortsRemainingRemotesByNameThenLastWrite() {
        let alpha = RemoteDeviceStatus(deviceID: "device-b", displayName: "Alpha Mac",
            lastWrite: now.addingTimeInterval(-86_500), state: .stale)
        let betaLater = RemoteDeviceStatus(deviceID: "device-d", displayName: "Beta Mac",
            lastWrite: now.addingTimeInterval(-10), state: .ok)
        let betaEarlier = RemoteDeviceStatus(deviceID: "device-e", displayName: "Beta Mac",
            lastWrite: now.addingTimeInterval(-60), state: .partial)
        let zeta = RemoteDeviceStatus(deviceID: "device-f", displayName: "Zeta Mac",
            lastWrite: now, state: .ok)
        let unknown = RemoteDeviceStatus(deviceID: "device-c", displayName: "device-c", lastWrite: nil, state: .unavailable)
        let built = report([record(day: "2026-11-12", input: 1)], remotes: [zeta, betaLater, unknown, alpha, betaEarlier])
        XCTAssertEqual(built.coverage.devices.map(\.displayName), ["Desk Mac", "Alpha Mac", "Beta Mac", "Beta Mac", "Zeta Mac"])
        XCTAssertEqual(built.coverage.devices.map(\.status), [.ok, .stale, .partial, .ok, .ok])
        XCTAssertEqual(built.coverage.devices.first?.lastWriteUTC, built.generatedAt)
        XCTAssertEqual(built.coverage.devices[2].lastWriteUTC, now.addingTimeInterval(-60))
        XCTAssertEqual(built.coverage.devices[3].lastWriteUTC, now.addingTimeInterval(-10))
        XCTAssertEqual(built.generator.deviceId, device.id)
        XCTAssertEqual(built.timeZoneID, zone.identifier)
        XCTAssertEqual(built.schemaVersion, 1)
        XCTAssertEqual(built.kind, "token-taken.mobile-report")
    }

    func testCoverageOmitsAccountPublications() {
        let mac = RemoteDeviceStatus(deviceID: "device-b", displayName: "Alpha Mac", lastWrite: now, state: .ok)
        let account = RemoteDeviceStatus(deviceID: "account-cursor-" + String(repeating: "a", count: 32),
            displayName: "Cursor", lastWrite: now, state: .ok)
        let built = report([record(day: "2026-11-12", input: 1)], remotes: [account, mac])
        XCTAssertEqual(built.coverage.devices.map(\.displayName), ["Desk Mac", "Alpha Mac"])
    }

    func testEncodeThenDecodeRoundTrips() throws {
        let built = report([
            record(day: "2026-11-12", model: "model-a", input: 128, output: 64, uncategorized: 8),
            record(day: "2026-10-20", model: "model-b", source: "codex", input: 9),
        ])
        let encoded = try MobileReport.makeEncoder().encode(built)
        XCTAssertEqual(try MobileReport.decode(encoded), built)

        let text = try XCTUnwrap(String(data: encoded, encoding: .utf8))
        XCTAssertTrue(text.contains("\"generatedAt\":\"2026-11-12T09:41:07Z\""))
        XCTAssertTrue(text.contains("\"kind\":\"token-taken.mobile-report\""))
        XCTAssertFalse(text.lowercased().contains("cost"))
        XCTAssertFalse(text.contains("/Users/"))
    }

    func testDecodeRejectsAnotherSchemaVersion() throws {
        let built = report([record(day: "2026-11-12", input: 1)])
        var text = try XCTUnwrap(String(data: try MobileReport.makeEncoder().encode(built), encoding: .utf8))
        text = text.replacingOccurrences(of: "\"schemaVersion\":1", with: "\"schemaVersion\":2")
        XCTAssertThrowsError(try MobileReport.decode(Data(text.utf8))) { error in
            XCTAssertEqual(error as? MobileReportError, .unsupportedSchemaVersion(2))
        }
    }

    func testPublisherWritesThenRemovesOnlyThisMacsReport() throws {
        let mine = report([record(day: "2026-11-12", input: 7)])
        let other = MobileReportBuilder.build(
            records: [], device: Device(id: "device-b", name: "Travel Mac"),
            appVersion: "0.1.0 (12)", generatedAt: now, timeZone: zone)
        try MobileReportPublisher.write(mine, into: directory)
        try MobileReportPublisher.write(other, into: directory)

        let expected = directory.appendingPathComponent("Documents/mobile/v1/report-device-a.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: expected.path))
        XCTAssertEqual(try MobileReport.decode(Data(contentsOf: expected)), mine)

        try MobileReportPublisher.remove(deviceId: device.id, from: directory)
        XCTAssertFalse(FileManager.default.fileExists(atPath: expected.path))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: directory.appendingPathComponent("Documents/mobile/v1/report-device-b.json").path))
    }

    func testPublisherRemoveHandlesEvictedPlaceholderWithoutThrowing() throws {
        let other = MobileReportBuilder.build(
            records: [], device: Device(id: "device-b", name: "Travel Mac"),
            appVersion: "0.1.0 (12)", generatedAt: now, timeZone: zone)
        try MobileReportPublisher.write(other, into: directory)
        let mobileDir = MobileReportPublisher.directory(in: directory)
        let placeholder = mobileDir.appendingPathComponent(".report-\(device.id).json.icloud")
        try Data().write(to: placeholder)

        try MobileReportPublisher.remove(deviceId: device.id, from: directory)
        try MobileReportPublisher.remove(deviceId: "device-missing", from: directory)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: mobileDir.appendingPathComponent("report-device-b.json").path))
    }

    func testPublisherRefusesUnsafeDeviceId() {
        XCTAssertThrowsError(try MobileReportPublisher.fileURL(deviceId: "../escape", in: directory))
        XCTAssertEqual(MobileReportPublisher.directory(in: directory).lastPathComponent, "v1")
    }

    func testContainerOverrideUsesAnExistingDirectory() async {
        let resolved = await MobileReportPublisher.containerURL(
            environment: [MobileReportPublisher.rootEnvironmentKey: directory.path])
        XCTAssertEqual(resolved?.resolvingSymlinksInPath().path, directory.resolvingSymlinksInPath().path)
        let missing = await MobileReportPublisher.containerURL(
            environment: [MobileReportPublisher.rootEnvironmentKey: directory.appendingPathComponent("absent").path])
        XCTAssertNil(missing)
    }

    func testPublishWithSettingOffDoesNothing() async {
        let status = await MobileReportPublisher.publish(
            report([record(day: "2026-11-12", input: 1)]), enabled: false,
            environment: [MobileReportPublisher.rootEnvironmentKey: directory.path])
        XCTAssertEqual(status, .disabled)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: directory.appendingPathComponent("Documents/mobile/v1").path))
    }

    func testStopRemovesOnlyThisMacsReportAndReportsUnavailableWhenContainerMissing() async throws {
        let mine = report([record(day: "2026-11-12", input: 7)])
        let other = MobileReportBuilder.build(
            records: [], device: Device(id: "device-b", name: "Travel Mac"),
            appVersion: "0.1.0 (12)", generatedAt: now, timeZone: zone)
        let environment = [MobileReportPublisher.rootEnvironmentKey: directory.path]

        let published = await MobileReportPublisher.publish(mine, enabled: true, now: now, environment: environment)
        XCTAssertEqual(published, .published(now))
        try MobileReportPublisher.write(other, into: directory)

        let stopped = await MobileReportPublisher.stop(deviceId: device.id, environment: environment)
        XCTAssertEqual(stopped, .disabled)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: try MobileReportPublisher.fileURL(deviceId: device.id, in: directory).path))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: try MobileReportPublisher.fileURL(deviceId: "device-b", in: directory).path))

        let missingEnvironment = [
            MobileReportPublisher.rootEnvironmentKey: directory.appendingPathComponent("absent").path
        ]
        let unavailable = await MobileReportPublisher.stop(deviceId: device.id, environment: missingEnvironment)
        XCTAssertEqual(unavailable, .unavailable)
    }

    func testBuildKeepsRawCursorAndGrokSourcesForV1Contract() throws {
        let built = report([
            record(day: "2026-11-12", model: "model-a", source: "cursor", input: 40),
            record(day: "2026-11-12", model: "model-b", source: "grok", input: 100),
        ])
        XCTAssertEqual(built.sources.map(\.id), ["cursor", "grok"])
        XCTAssertEqual(built.sources.map(\.displayName), ["Cursor", "Grok Build"])
        let month = try XCTUnwrap(built.months.first)
        XCTAssertEqual(month.month, "2026-11")
        XCTAssertEqual(month.sources.map(\.id), ["grok", "cursor"])
        XCTAssertEqual(month.sources.map(\.total), [100, 40])
        XCTAssertEqual(month.total, 140)
    }

    func testPresentedSourcesMergesCursorIntoGrokAndSortsLikeV1() throws {
        let built = report([
            record(day: "2026-11-12", source: "claude", input: 100),
            record(day: "2026-11-12", source: "codex", input: 100),
            record(day: "2026-11-12", source: "pi", input: 200),
            record(day: "2026-11-12", source: "grok", input: 50),
            record(day: "2026-11-12", source: "cursor", input: 30),
        ])
        let month = try XCTUnwrap(built.months.first)
        XCTAssertEqual(month.sources.map(\.id), ["pi", "claude", "codex", "grok", "cursor"])
        let presented = built.presentedSources(for: month)
        XCTAssertEqual(presented.map(\.id), ["pi", "claude", "codex", "grok"])
        XCTAssertEqual(presented.map(\.displayName), ["pi", "Claude Code", "Codex", "Grok Build"])
        XCTAssertEqual(presented.map(\.total), [200, 100, 100, 80])
    }

    func testPresentedSourcesWithOnlyCursorStillShowsGrokBuild() throws {
        let built = report([record(day: "2026-11-12", source: "cursor", input: 45)])
        XCTAssertEqual(built.sources.map(\.id), ["cursor"])
        let month = try XCTUnwrap(built.months.first)
        XCTAssertEqual(month.sources.map(\.id), ["cursor"])
        let presented = built.presentedSources(for: month)
        XCTAssertEqual(presented.map(\.id), ["grok"])
        XCTAssertEqual(presented.map(\.displayName), ["Grok Build"])
        XCTAssertEqual(presented.map(\.total), [45])
    }

    func testPresentedSourcesUpgradesLegacyGrokNameAndLeavesOthersUntouched() throws {
        let legacy = rawReport(
            months: [
                MobileReport.Month(month: "2026-10", total: 250, sources: [
                    MobileReport.Slice(id: "claude", total: 160),
                    MobileReport.Slice(id: "grok", total: 70),
                    MobileReport.Slice(id: "cursor", total: 20),
                ], models: [])
            ],
            sources: [
                MobileReport.Source(id: "claude", displayName: "Claude Code"),
                MobileReport.Source(id: "cursor", displayName: "Cursor"),
                MobileReport.Source(id: "grok", displayName: "Grok"),
            ]
        )
        let month = try XCTUnwrap(legacy.months.first)
        let presented = legacy.presentedSources(for: month)
        XCTAssertEqual(presented.map(\.id), ["claude", "grok"])
        XCTAssertEqual(presented.map(\.displayName), ["Claude Code", "Grok Build"])
        XCTAssertEqual(presented.map(\.total), [160, 90])
    }

    private func rawReport(months: [MobileReport.Month], sources: [MobileReport.Source]) -> MobileReport {
        func summary(_ total: Int64) -> MobileReport.TokenSummary {
            MobileReport.TokenSummary(total: total, input: total, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0)
        }
        return MobileReport(
            generatedAt: now,
            generator: .init(deviceId: device.id, displayName: device.name, appVersion: "0.1.0 (12)"),
            timeZoneID: zone.identifier,
            coverage: .init(devices: [.init(displayName: device.name, lastWriteUTC: now, status: .ok)]),
            totals: .init(today: summary(0), last30Days: summary(0), thisMonth: summary(0), allTime: summary(0)),
            days: [],
            months: months,
            sources: sources
        )
    }
}

private extension MobileReport.TokenSummary {
    /// Sum of the five named components; `total` may exceed it by uncategorized tokens.
    var uncategorizedComponentSum: Int64 { input + output + cacheRead + cacheWrite + reasoning }
}
