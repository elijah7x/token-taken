import XCTest
@testable import TokenTakenKit

/// One line of Tivano's one-shot usage ledger, shaped and encoded like Tivano's `OneShotUsageLedger` writes it:
/// one sorted-key JSON object per line.
private struct LedgerEntry: Encodable {
    var schemaVersion: Int
    var id: String
    var timestamp: String
    var source: String
    var model: String
    var kind: String
    var input: Int64
    var cacheRead: Int64
    var cacheWrite: Int64
    var cacheWrite1h: Int64
    var output: Int64
    var reasoning: Int64
    var reasoningKnown: Bool

    init(
        schemaVersion: Int = 1, id: String, timestamp: String, source: String, model: String, kind: String = "title",
        input: Int64, cacheRead: Int64 = 0, cacheWrite: Int64 = 0, cacheWrite1h: Int64 = 0,
        output: Int64 = 0, reasoning: Int64 = 0, reasoningKnown: Bool = false
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.timestamp = timestamp
        self.source = source
        self.model = model
        self.kind = kind
        self.input = input
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
        self.cacheWrite1h = cacheWrite1h
        self.output = output
        self.reasoning = reasoning
        self.reasoningKnown = reasoningKnown
    }
}

/// A single-source `codex` collector whose normal and forced collections can be scripted per refresh and which
/// records every `collect(forcedSourceIDs:)` call.
private final class RecordingCodexCollector: UsageCollector, @unchecked Sendable {
    let sourceIDs = ["codex"]

    private let lock = NSLock()
    private var normalBatch: CollectionBatch
    private var forcedBatch: CollectionBatch
    private var failure: Error?
    private var recordedForcedCalls: [Set<String>] = []

    init(normal: CollectionBatch, forced: CollectionBatch? = nil) {
        normalBatch = normal
        forcedBatch = forced ?? normal
    }

    func configure(normal: CollectionBatch? = nil, forced: CollectionBatch? = nil) {
        lock.withLock {
            if let normal { normalBatch = normal }
            if let forced { forcedBatch = forced }
        }
    }

    /// Makes both collection paths throw; `nil` clears the failure.
    func setFailure(_ failure: Error?) {
        lock.withLock { self.failure = failure }
    }

    /// Every `collect(forcedSourceIDs:)` call so far, in order.
    var forcedCalls: [Set<String>] { lock.withLock { recordedForcedCalls } }

    func collect() async throws -> CollectionBatch {
        let (batch, failure): (CollectionBatch, Error?) = lock.withLock { (normalBatch, self.failure) }
        if let failure { throw failure }
        return batch
    }

    func collect(forcedSourceIDs: Set<String>) async throws -> CollectionBatch {
        let (batch, failure): (CollectionBatch, Error?) = lock.withLock {
            recordedForcedCalls.append(forcedSourceIDs)
            return (forcedBatch, self.failure)
        }
        if let failure { throw failure }
        return batch
    }
}

/// Tivano's one-shot usage ledger reader, and how `CollectionRunner` folds its rows into the primary collectors.
final class TivanoOneShotUsageTests: XCTestCase {
    /// Pinned so day keys, hour buckets, and the runner's 48-hour window are deterministic.
    private var now: Date { ISO8601DateFormatter().date(from: "2026-11-09T10:30:00Z")! }
    private let utc = TimeZone(identifier: "UTC")!
    private let device = Device(id: "device-a", name: "Test Mac")

    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private var databaseURL: URL { directory.appendingPathComponent("usage.sqlite") }
    private var stateDirectory: URL { directory.appendingPathComponent("collector-state", isDirectory: true) }

    private func date(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    // MARK: - Fixtures

    private func lines(_ entries: [LedgerEntry]) throws -> [String] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try entries.map { String(decoding: try encoder.encode($0), as: UTF8.self) }
    }

    /// Writes one Tivano edition's ledger, `<edition>/token-usage/one-shot-usage.jsonl`, and returns its URL.
    private func writeLedger(edition: String, lines: [String]) throws -> URL {
        let url = directory.appendingPathComponent(edition, isDirectory: true)
            .appendingPathComponent("token-usage", isDirectory: true)
            .appendingPathComponent("one-shot-usage.jsonl")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url)
        return url
    }

    /// Appends entries the way Tivano's append-only writer does, without rewriting earlier lines.
    private func appendLedger(_ url: URL, _ entries: [LedgerEntry]) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        let payload = try lines(entries).joined(separator: "\n") + "\n"
        try handle.write(contentsOf: Data(payload.utf8))
    }

    private func makeReader(ledgers: [URL], stateDirectory: URL? = nil, timeZone: TimeZone? = nil) -> TivanoOneShotUsageReader {
        TivanoOneShotUsageReader(ledgerURLs: ledgers, stateDirectory: stateDirectory, timeZone: timeZone ?? utc)
    }

    private func makeRunner(store: SQLiteUsageStore, collector: any UsageCollector, ledgers: [URL]) -> CollectionRunner {
        CollectionRunner(
            store: store,
            device: device,
            collectors: [collector],
            supplementalReader: makeReader(ledgers: ledgers, stateDirectory: stateDirectory)
        )
    }

    private func record(_ source: String, modelID: String, rawModelID: String? = nil, day: String, counts: TokenCounts,
                        eventCount: Int64, timeZoneID: String? = nil) -> UsageRecord {
        UsageRecord(day: day, timeZoneID: timeZoneID ?? utc.identifier, deviceID: "device-a", sourceID: source, modelID: modelID,
            rawModelID: rawModelID ?? modelID, counts: counts, eventCount: eventCount)
    }

    private func hour(_ source: String, hourStart: Date, counts: TokenCounts, eventCount: Int64,
                      reasoningKnown: Bool, deviceID: String = "device-a") -> HourlyUsage {
        HourlyUsage(hourStart: hourStart, deviceID: deviceID, sourceID: source, counts: counts,
            eventCount: eventCount, reasoningKnown: reasoningKnown)
    }

    /// The runner pads `hourly_usage` with zero-coverage rows; keep only rows that carry usage.
    private func usageHours(_ rows: [HourlyUsage]) -> [HourlyUsage] {
        rows.filter { $0.counts.total > 0 || $0.eventCount > 0 }
    }

    /// Files anywhere under `url`; empty when the directory does not exist.
    private func filesUnder(_ url: URL) -> [String] {
        guard let enumerator = FileManager.default.enumerator(atPath: url.path) else { return [] }
        return enumerator.compactMap { $0 as? String }
    }

    // MARK: - Reader: parsing

    func testReadsValidEntriesAcrossEditionLedgers() throws {
        let stable = try writeLedger(edition: "Tivano", lines: try lines([
            LedgerEntry(id: "codex-1", timestamp: "2026-11-08T23:30:00Z", source: "codex", model: "GPT-6.1-Terra",
                input: 1_000, cacheRead: 200, output: 300, reasoning: 50, reasoningKnown: true),
            LedgerEntry(id: "codex-2", timestamp: "2026-11-08T23:45:00Z", source: "codex", model: "gpt-6.1-terra",
                input: 500, cacheRead: 100, output: 100, reasoning: 20, reasoningKnown: true),
            // cacheWrite1h exceeds cacheWrite and must be clamped to it before summing (900 -> 400, then + 10).
            LedgerEntry(id: "claude-1", timestamp: "2026-11-09T09:40:00Z", source: "claude", model: "Claude-Sonnet-4-5",
                input: 300, cacheRead: 1_000, cacheWrite: 400, cacheWrite1h: 900, output: 200),
            LedgerEntry(id: "pi-1", timestamp: "2026-11-09T09:50:00Z", source: "pi", model: "Kimi-K2",
                input: 40, output: 15, reasoning: 5, reasoningKnown: true),
        ]))
        let dev = try writeLedger(edition: "Tivano Dev", lines: try lines([
            LedgerEntry(id: "claude-2", timestamp: "2026-11-09T09:20:00Z", source: "claude", model: "claude-sonnet-4-5",
                input: 10, cacheRead: 20, cacheWrite: 30, cacheWrite1h: 10, output: 40, reasoningKnown: true),
            LedgerEntry(id: "pi-2", timestamp: "2026-11-09T09:55:00Z", source: "pi", model: "Kimi-K2",
                input: 60, output: 5, reasoning: 5, reasoningKnown: true),
        ]))
        let stableBefore = try Data(contentsOf: stable)
        let devBefore = try Data(contentsOf: dev)

        let snapshot = makeReader(ledgers: [stable, dev], stateDirectory: stateDirectory).read(deviceID: "device-a", now: now)

        XCTAssertEqual(snapshot.sourceIDsWithData, ["codex", "claude", "pi"])
        XCTAssertTrue(snapshot.skippedRecordsBySource.isEmpty)

        // Model IDs are lowercased so both spellings share one row; the first raw spelling is retained.
        let codexCounts = TokenCounts(input: 1_500, cacheRead: 300, output: 400, reasoning: 70)
        XCTAssertEqual(snapshot.dailyBySource["codex"], [
            record("codex", modelID: "gpt-6.1-terra", rawModelID: "GPT-6.1-Terra", day: "2026-11-08",
                counts: codexCounts, eventCount: 2),
        ])
        let claudeCounts = TokenCounts(input: 310, cacheRead: 1_020, cacheWrite: 430, output: 240, cacheWrite1h: 410)
        XCTAssertEqual(snapshot.dailyBySource["claude"], [
            record("claude", modelID: "claude-sonnet-4-5", rawModelID: "Claude-Sonnet-4-5", day: "2026-11-09",
                counts: claudeCounts, eventCount: 2),
        ])
        let piCounts = TokenCounts(input: 100, output: 20, reasoning: 10)
        XCTAssertEqual(snapshot.dailyBySource["pi"], [
            record("pi", modelID: "kimi-k2", rawModelID: "Kimi-K2", day: "2026-11-09", counts: piCounts, eventCount: 2),
        ])

        // Hourly buckets AND reasoningKnown across the events they hold.
        XCTAssertEqual(snapshot.hourlyBySource["codex"], [
            hour("codex", hourStart: date("2026-11-08T23:00:00Z"), counts: codexCounts, eventCount: 2, reasoningKnown: true),
        ])
        XCTAssertEqual(snapshot.hourlyBySource["claude"], [
            hour("claude", hourStart: date("2026-11-09T09:00:00Z"), counts: claudeCounts, eventCount: 2, reasoningKnown: false),
        ])
        XCTAssertEqual(snapshot.hourlyBySource["pi"], [
            hour("pi", hourStart: date("2026-11-09T09:00:00Z"), counts: piCounts, eventCount: 2, reasoningKnown: true),
        ])

        // The ledgers are read strictly read-only.
        XCTAssertEqual(try Data(contentsOf: stable), stableBefore)
        XCTAssertEqual(try Data(contentsOf: dev), devBefore)
    }

    func testDeduplicatesIdenticalIDAcrossEditionsFirstWins() throws {
        let original = LedgerEntry(id: "codex-1", timestamp: "2026-11-08T23:30:00Z", source: "codex", model: "gpt-6.1-terra",
            input: 100, output: 10)
        let conflictingCopy = LedgerEntry(id: "codex-1", timestamp: "2026-11-08T23:30:00Z", source: "codex", model: "gpt-6.1-terra",
            input: 9_999, output: 9_999)
        let stable = try writeLedger(edition: "Tivano", lines: try lines([original, original]))
        let dev = try writeLedger(edition: "Tivano Dev", lines: try lines([
            conflictingCopy,
            LedgerEntry(id: "codex-2", timestamp: "2026-11-08T23:40:00Z", source: "codex", model: "gpt-6.1-terra", input: 1),
        ]))

        let snapshot = makeReader(ledgers: [stable, dev]).read(deviceID: "device-a", now: now)

        XCTAssertEqual(snapshot.dailyBySource["codex"], [
            record("codex", modelID: "gpt-6.1-terra", day: "2026-11-08",
                counts: TokenCounts(input: 101, output: 10), eventCount: 2),
        ])
        XCTAssertEqual(snapshot.hourlyBySource["codex"], [
            hour("codex", hourStart: date("2026-11-08T23:00:00Z"), counts: TokenCounts(input: 101, output: 10),
                eventCount: 2, reasoningKnown: false),
        ])
        XCTAssertTrue(snapshot.skippedRecordsBySource.isEmpty)
    }

    func testUnknownSchemaVersionIsIgnoredWithoutSkippedRecords() throws {
        let ledger = try writeLedger(edition: "Tivano", lines: try lines([
            LedgerEntry(id: "codex-1", timestamp: "2026-11-09T09:10:00Z", source: "codex", model: "gpt-6.1-terra", input: 100),
            // A newer writer's entry is left alone, whatever else it contains, until this build understands it.
            LedgerEntry(schemaVersion: 2, id: "codex-future", timestamp: "2026-11-09T09:20:00Z", source: "codex",
                model: "gpt-6.1-terra", input: 9_999),
            LedgerEntry(schemaVersion: 2, id: "codex-future-2", timestamp: "2026-11-09T09:30:00Z", source: "codex",
                model: "gpt-6.1-terra", input: 1),
        ]) + [#"{"schemaVersion":2,"id":"codex-sparse"}"#])

        let snapshot = makeReader(ledgers: [ledger]).read(deviceID: "device-a", now: now)

        XCTAssertEqual(snapshot.dailyBySource["codex"], [
            record("codex", modelID: "gpt-6.1-terra", day: "2026-11-09", counts: TokenCounts(input: 100), eventCount: 1),
        ])
        XCTAssertEqual(snapshot.sourceIDsWithData, ["codex"])
        XCTAssertEqual(snapshot.skippedRecordsBySource["codex"] ?? 0, 0)
    }

    func testDisallowedSourcesAreIgnoredToAvoidDoubleCounting() throws {
        let ledger = try writeLedger(edition: "Tivano", lines: try lines([
            LedgerEntry(id: "grok-1", timestamp: "2026-11-09T09:10:00Z", source: "grok", model: "grok-4", input: 500, output: 50),
            LedgerEntry(id: "antigravity-1", timestamp: "2026-11-09T09:20:00Z", source: "antigravity", model: "gemini-3-pro",
                input: 700, output: 70),
            LedgerEntry(id: "unknown-1", timestamp: "2026-11-09T09:25:00Z", source: "opencode", model: "some-model", input: 50),
            LedgerEntry(id: "codex-1", timestamp: "2026-11-09T09:30:00Z", source: "codex", model: "gpt-6.1-terra", input: 100, output: 10),
        ]))

        let snapshot = makeReader(ledgers: [ledger]).read(deviceID: "device-a", now: now)

        // grok and antigravity are already counted by their native collectors, so the ledger must add nothing for them.
        XCTAssertEqual(Set(snapshot.dailyBySource.keys), ["codex"])
        XCTAssertEqual(Set(snapshot.hourlyBySource.keys), ["codex"])
        XCTAssertEqual(snapshot.sourceIDsWithData, ["codex"])
        XCTAssertEqual(snapshot.changedSourceIDs, ["codex"])
        XCTAssertTrue(snapshot.skippedRecordsBySource.isEmpty)
        XCTAssertEqual(snapshot.dailyBySource["codex"], [
            record("codex", modelID: "gpt-6.1-terra", day: "2026-11-09",
                counts: TokenCounts(input: 100, output: 10), eventCount: 1),
        ])
    }

    func testZeroTokenEntriesAreIgnored() throws {
        let stable = try writeLedger(edition: "Tivano", lines: try lines([
            LedgerEntry(id: "codex-1", timestamp: "2026-11-09T09:10:00Z", source: "codex", model: "gpt-6.1-terra",
                input: 100, output: 10),
            LedgerEntry(id: "codex-empty", timestamp: "2026-11-09T09:20:00Z", source: "codex", model: "gpt-6.1-terra", input: 0),
        ]))
        let dev = try writeLedger(edition: "Tivano Dev", lines: try lines([
            LedgerEntry(id: "claude-empty", timestamp: "2026-11-09T09:30:00Z", source: "claude", model: "claude-sonnet-4-5", input: 0),
        ]))

        let snapshot = makeReader(ledgers: [stable, dev]).read(deviceID: "device-a", now: now)

        XCTAssertEqual(snapshot.dailyBySource["codex"], [
            record("codex", modelID: "gpt-6.1-terra", day: "2026-11-09",
                counts: TokenCounts(input: 100, output: 10), eventCount: 1),
        ])
        XCTAssertEqual(snapshot.hourlyBySource["codex"], [
            hour("codex", hourStart: date("2026-11-09T09:00:00Z"), counts: TokenCounts(input: 100, output: 10),
                eventCount: 1, reasoningKnown: false),
        ])
        XCTAssertEqual(snapshot.sourceIDsWithData, ["codex"])
        XCTAssertTrue(snapshot.skippedRecordsBySource.isEmpty)
    }

    func testMalformedLinesAreCountedForSourcesWithData() throws {
        let wrongType = #"{"cacheRead":0,"cacheWrite":0,"cacheWrite1h":0,"id":"codex-wrong-type","input":"many","kind":"title","model":"gpt-6.1-terra","output":1,"reasoning":0,"reasoningKnown":false,"schemaVersion":1,"source":"codex","timestamp":"2026-11-09T09:20:00Z"}"#
        let ledger = try writeLedger(edition: "Tivano", lines: try lines([
            LedgerEntry(id: "codex-1", timestamp: "2026-11-09T09:10:00Z", source: "codex", model: "gpt-6.1-terra", input: 100),
            LedgerEntry(id: "claude-1", timestamp: "2026-11-09T09:30:00Z", source: "claude", model: "claude-sonnet-4-5", input: 200),
        ]) + [
            wrongType,
            "not json at all",
            #"{"schemaVersion":1,"id":"truncated""#,
        ])

        let snapshot = makeReader(ledgers: [ledger]).read(deviceID: "device-a", now: now)

        // Three unreadable lines: every source that still has data reports them; a source without data gets no entry.
        XCTAssertEqual(snapshot.skippedRecordsBySource, ["codex": 3, "claude": 3])
        XCTAssertEqual(snapshot.dailyBySource["codex"], [
            record("codex", modelID: "gpt-6.1-terra", day: "2026-11-09", counts: TokenCounts(input: 100), eventCount: 1),
        ])
        XCTAssertEqual(snapshot.dailyBySource["claude"], [
            record("claude", modelID: "claude-sonnet-4-5", day: "2026-11-09", counts: TokenCounts(input: 200), eventCount: 1),
        ])
    }

    func testTimestampsBefore2020OrBeyondTheCurrentHourAreDropped() throws {
        let ledger = try writeLedger(edition: "Tivano", lines: try lines([
            LedgerEntry(id: "codex-old", timestamp: "2019-12-31T23:59:59Z", source: "codex", model: "gpt-6.1-terra", input: 111),
            LedgerEntry(id: "codex-floor", timestamp: "2020-01-01T00:00:00Z", source: "codex", model: "gpt-6.1-terra", input: 222),
            LedgerEntry(id: "codex-now", timestamp: "2026-11-09T10:30:00Z", source: "codex", model: "gpt-6.1-terra", input: 333),
            LedgerEntry(id: "codex-future", timestamp: "2026-11-09T12:30:00Z", source: "codex", model: "gpt-6.1-terra", input: 444),
        ]))

        // `now` is 2026-11-09T10:30:00Z: the 12:30 entry is two hours ahead and the 2019 one predates the floor.
        let snapshot = makeReader(ledgers: [ledger]).read(deviceID: "device-a", now: now)

        XCTAssertEqual(snapshot.dailyBySource["codex"], [
            record("codex", modelID: "gpt-6.1-terra", day: "2020-01-01", counts: TokenCounts(input: 222), eventCount: 1),
            record("codex", modelID: "gpt-6.1-terra", day: "2026-11-09", counts: TokenCounts(input: 333), eventCount: 1),
        ])
        XCTAssertEqual(snapshot.hourlyBySource["codex"]?.map(\.hourStart), [
            date("2020-01-01T00:00:00Z"), date("2026-11-09T10:00:00Z"),
        ])
        XCTAssertTrue(snapshot.skippedRecordsBySource.isEmpty)
        XCTAssertEqual(snapshot.changedSourceIDs, ["codex"])
    }

    func testDayAndHourBucketsFollowTheReaderTimeZone() throws {
        let ledger = try writeLedger(edition: "Tivano", lines: try lines([
            // 2026-11-08T15:59Z is still 2026-11-08 in UTC+08:00; 17:00Z is already 2026-11-09 there.
            LedgerEntry(id: "claude-late", timestamp: "2026-11-08T15:59:00Z", source: "claude", model: "claude-sonnet-4-5", input: 10),
            LedgerEntry(id: "claude-next", timestamp: "2026-11-08T17:00:00Z", source: "claude", model: "claude-sonnet-4-5", input: 20),
        ]))
        let shanghai = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))

        let snapshot = makeReader(ledgers: [ledger], timeZone: shanghai).read(deviceID: "device-a", now: now)

        XCTAssertEqual(snapshot.dailyBySource["claude"], [
            record("claude", modelID: "claude-sonnet-4-5", day: "2026-11-08", counts: TokenCounts(input: 10), eventCount: 1,
                timeZoneID: "Asia/Shanghai"),
            record("claude", modelID: "claude-sonnet-4-5", day: "2026-11-09", counts: TokenCounts(input: 20), eventCount: 1,
                timeZoneID: "Asia/Shanghai"),
        ])
        XCTAssertEqual(snapshot.hourlyBySource["claude"]?.map(\.hourStart), [
            date("2026-11-08T15:00:00Z"), date("2026-11-08T17:00:00Z"),
        ])
    }

    // MARK: - Reader: change detection

    func testCommitAdvancesOnlyTheSucceededSources() throws {
        let ledger = try writeLedger(edition: "Tivano", lines: try lines([
            LedgerEntry(id: "codex-1", timestamp: "2026-11-09T09:10:00Z", source: "codex", model: "gpt-6.1-terra", input: 100),
            LedgerEntry(id: "claude-1", timestamp: "2026-11-09T09:20:00Z", source: "claude", model: "claude-sonnet-4-5", input: 200),
        ]))
        let reader = makeReader(ledgers: [ledger], stateDirectory: stateDirectory)

        // Without state every source with data counts as changed.
        let first = reader.read(deviceID: "device-a", now: now)
        XCTAssertEqual(first.changedSourceIDs, ["codex", "claude"])
        XCTAssertTrue(filesUnder(stateDirectory).isEmpty, "Reading alone must not write state.")

        first.commit(succeededSourceIDs: ["codex"])
        XCTAssertFalse(filesUnder(stateDirectory).isEmpty)

        let second = reader.read(deviceID: "device-a", now: now)
        XCTAssertEqual(second.changedSourceIDs, ["claude"], "Only the committed source stops being changed.")

        second.commit(succeededSourceIDs: ["codex", "claude"])
        XCTAssertEqual(reader.read(deviceID: "device-a", now: now).changedSourceIDs, [])

        // A new entry for a source that was already committed makes it changed again.
        try appendLedger(ledger, [
            LedgerEntry(id: "pi-1", timestamp: "2026-11-09T09:40:00Z", source: "pi", model: "kimi-k2", input: 50),
        ])
        let fourth = reader.read(deviceID: "device-a", now: now)
        XCTAssertEqual(fourth.changedSourceIDs, ["pi"])
        XCTAssertEqual(fourth.sourceIDsWithData, ["codex", "claude", "pi"])
    }

    func testNilStateDirectoryWritesNothingAndKeepsReportingChanges() throws {
        let ledger = try writeLedger(edition: "Tivano", lines: try lines([
            LedgerEntry(id: "codex-1", timestamp: "2026-11-09T09:10:00Z", source: "codex", model: "gpt-6.1-terra", input: 100),
        ]))
        let reader = makeReader(ledgers: [ledger], stateDirectory: nil)

        let first = reader.read(deviceID: "device-a", now: now)
        XCTAssertEqual(first.changedSourceIDs, ["codex"])
        first.commit(succeededSourceIDs: ["codex"])

        // Nothing remembered the commit, so the same ledger is reported as changed again.
        let second = reader.read(deviceID: "device-a", now: now)
        XCTAssertEqual(second.changedSourceIDs, ["codex"])
        XCTAssertEqual(second.dailyBySource, first.dailyBySource)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stateDirectory.path))
    }

    func testAbsentLedgerFilesProduceEmptySnapshotWithoutStateFile() throws {
        let missing = [
            directory.appendingPathComponent("Tivano/token-usage/one-shot-usage.jsonl"),
            directory.appendingPathComponent("Tivano Dev", isDirectory: true)
                .appendingPathComponent("token-usage", isDirectory: true)
                .appendingPathComponent("one-shot-usage.jsonl"),
        ]
        // A directory sitting where a ledger is expected is not a ledger either.
        let directoryInstead = directory.appendingPathComponent("Tivano Preview/token-usage/one-shot-usage.jsonl", isDirectory: true)
        try FileManager.default.createDirectory(at: directoryInstead, withIntermediateDirectories: true)
        let reader = makeReader(ledgers: missing + [directoryInstead], stateDirectory: stateDirectory)

        let snapshot = reader.read(deviceID: "device-a", now: now)

        XCTAssertTrue(snapshot.dailyBySource.isEmpty)
        XCTAssertTrue(snapshot.hourlyBySource.isEmpty)
        XCTAssertTrue(snapshot.skippedRecordsBySource.isEmpty)
        XCTAssertTrue(snapshot.sourceIDsWithData.isEmpty)
        XCTAssertTrue(snapshot.changedSourceIDs.isEmpty)
        XCTAssertTrue(filesUnder(stateDirectory).isEmpty, "An empty read must not leave a state file behind.")
        // The ledgers are never created by the reader.
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing[0].path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing[1].path))
    }

    func testSupportedSourceIDsAndDefaultLedgerURLsMatchTheTivanoContract() {
        XCTAssertEqual(TivanoOneShotUsageReader.supportedSourceIDs, ["codex", "claude", "pi"])

        let urls = TivanoOneShotUsageReader.defaultLedgerURLs
        XCTAssertFalse(urls.isEmpty)
        XCTAssertEqual(Set(urls).count, urls.count, "Each Tivano edition has its own ledger.")
        let appSupport = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true).path
        for url in urls {
            XCTAssertEqual(url.lastPathComponent, "one-shot-usage.jsonl")
            XCTAssertEqual(url.deletingLastPathComponent().lastPathComponent, "token-usage")
            XCTAssertTrue(url.path.hasPrefix(appSupport + "/"), "Ledgers live in a Tivano edition's Application Support folder.")
        }
    }

    // MARK: - Runner: merging

    private var usageDay: String { "2026-11-09" }
    private var hourStart: Date { date("2026-11-09T09:00:00Z") }

    /// The primary collector's own rows: three events on the ledger's day, hour, and model.
    private var primaryCounts: TokenCounts { TokenCounts(input: 1_000, cacheRead: 200, output: 300, reasoning: 50) }
    private var primaryDaily: UsageRecord {
        UsageRecord(day: usageDay, timeZoneID: utc.identifier, deviceID: "device-a", sourceID: "codex", modelID: "gpt-6.1-terra",
            rawModelID: "gpt-6.1-terra", counts: primaryCounts, eventCount: 3)
    }
    private var primaryHourly: HourlyUsage {
        hour("codex", hourStart: hourStart, counts: primaryCounts, eventCount: 3, reasoningKnown: true)
    }
    private var freshPrimaryBatch: CollectionBatch { CollectionBatch(daily: [primaryDaily], hourly: [primaryHourly]) }

    /// Ledger entries on the same `(day, modelID)` and hour as the primary rows, written with mixed-case model names.
    private var ledgerEntry1: LedgerEntry {
        LedgerEntry(id: "one-1", timestamp: "2026-11-09T09:10:00Z", source: "codex", model: "GPT-6.1-Terra",
            input: 500, cacheRead: 100, output: 100)
    }
    private var ledgerEntry2: LedgerEntry {
        LedgerEntry(id: "one-2", timestamp: "2026-11-09T09:40:00Z", source: "codex", model: "gpt-6.1-terra", input: 250, output: 50)
    }

    private func codexRecord(_ counts: TokenCounts, eventCount: Int64, rawModelID: String = "gpt-6.1-terra") -> UsageRecord {
        record("codex", modelID: "gpt-6.1-terra", rawModelID: rawModelID, day: usageDay, counts: counts, eventCount: eventCount)
    }

    private func codexHour(_ counts: TokenCounts, eventCount: Int64, reasoningKnown: Bool) -> HourlyUsage {
        hour("codex", hourStart: hourStart, counts: counts, eventCount: eventCount, reasoningKnown: reasoningKnown)
    }

    private func codexHealth(_ store: SQLiteUsageStore) throws -> SourceHealth {
        try XCTUnwrap(try store.health().first { $0.sourceID == "codex" })
    }

    func testFreshCollectionSumsPrimaryAndSupplementalRows() async throws {
        let store = try SQLiteUsageStore(url: databaseURL)
        let ledger = try writeLedger(edition: "Tivano", lines: try lines([ledgerEntry1, ledgerEntry2]))
        let collector = RecordingCodexCollector(normal: freshPrimaryBatch)

        let results = await makeRunner(store: store, collector: collector, ledgers: [ledger]).runAll(now: now)

        XCTAssertEqual(results.map(\.sourceID), ["codex"])
        XCTAssertEqual(results.first?.state, .ok)
        XCTAssertNil(results.first?.errorMessage)
        XCTAssertEqual(results.first?.recordCount, 1)
        XCTAssertEqual(results.first?.skippedRecords, 0)

        // One row for the colliding (device, source, model, day) key: primary 3 events + ledger 2 events.
        let merged = TokenCounts(input: 1_750, cacheRead: 300, output: 450, reasoning: 50)
        XCTAssertEqual(try store.records(), [codexRecord(merged, eventCount: 5)])
        let hourly = try store.hourly()
        XCTAssertEqual(usageHours(hourly), [codexHour(merged, eventCount: 5, reasoningKnown: false)])
        XCTAssertEqual(try store.hourlyHistory(), [codexHour(merged, eventCount: 5, reasoningKnown: false)])
        XCTAssertEqual(try codexHealth(store).state, .ok)
    }

    func testSupplementalChangeForcesRecollectionOfUnchangedPrimary() async throws {
        let store = try SQLiteUsageStore(url: databaseURL)
        let ledger = try writeLedger(edition: "Tivano", lines: try lines([ledgerEntry1]))
        let collector = RecordingCodexCollector(normal: freshPrimaryBatch)
        let runner = makeRunner(store: store, collector: collector, ledgers: [ledger])
        let unchangedPrimary = CollectionBatch(unchangedSourceIDs: ["codex"])
        let afterFirst = TokenCounts(input: 1_500, cacheRead: 300, output: 400, reasoning: 50)
        let afterSecond = TokenCounts(input: 1_750, cacheRead: 300, output: 450, reasoning: 50)

        // Refresh 1: the primary is fresh; its rows and ledger entry #1 are stored together.
        let first = await runner.runAll(now: now)
        XCTAssertEqual(first.first?.state, .ok)
        XCTAssertEqual(try store.records(), [codexRecord(afterFirst, eventCount: 4)])
        let forcedCallsAfterFirst = collector.forcedCalls

        // Refresh 2: the ledger grows while the primary alone would report codex unchanged. Adding the whole
        // ledger to the cached (primary + #1) rows would count #1 twice, so the primary must be re-collected.
        try appendLedger(ledger, [ledgerEntry2])
        collector.configure(normal: unchangedPrimary, forced: freshPrimaryBatch)
        let second = await runner.runAll(now: now)
        XCTAssertEqual(second.first?.state, .ok)
        XCTAssertEqual(collector.forcedCalls.count, forcedCallsAfterFirst.count + 1)
        XCTAssertEqual(collector.forcedCalls.last, ["codex"], "A changed ledger must force re-collection of the unchanged primary.")
        XCTAssertEqual(try store.records(), [codexRecord(afterSecond, eventCount: 5)])
        XCTAssertEqual(usageHours(try store.hourly()), [codexHour(afterSecond, eventCount: 5, reasoningKnown: false)])
        XCTAssertEqual(try store.hourlyHistory(), [codexHour(afterSecond, eventCount: 5, reasoningKnown: false)])
        let forcedCallsAfterSecond = collector.forcedCalls

        // Refresh 3: nothing changed, so the unchanged fast path stays and the ledger is not merged a second time.
        let third = await runner.runAll(now: now)
        XCTAssertEqual(third.first?.state, .ok)
        XCTAssertEqual(third.first?.recordCount, 1)
        XCTAssertEqual(collector.forcedCalls, forcedCallsAfterSecond, "An unchanged ledger must not force re-collection.")
        XCTAssertEqual(try store.records(), [codexRecord(afterSecond, eventCount: 5)])
        XCTAssertEqual(usageHours(try store.hourly()), [codexHour(afterSecond, eventCount: 5, reasoningKnown: false)])
        XCTAssertEqual(try codexHealth(store).state, .ok)
    }

    func testUnavailablePrimaryStoresSupplementalRowsAsHealthy() async throws {
        let store = try SQLiteUsageStore(url: databaseURL)
        let ledger = try writeLedger(edition: "Tivano", lines: try lines([ledgerEntry1, ledgerEntry2]))
        let collector = RecordingCodexCollector(normal: freshPrimaryBatch)
        collector.setFailure(CollectorError.sourceUnavailable)
        let runner = makeRunner(store: store, collector: collector, ledgers: [ledger])
        let supplementalOnly = TokenCounts(input: 750, cacheRead: 100, output: 150)
        let supplementalRow = codexRecord(supplementalOnly, eventCount: 2, rawModelID: "GPT-6.1-Terra")
        let supplementalHour = codexHour(supplementalOnly, eventCount: 2, reasoningKnown: false)

        // The primary throws sourceUnavailable, yet the ledger alone is real usage for codex.
        let first = await runner.runAll(now: now)
        XCTAssertEqual(first.first?.state, .ok)
        XCTAssertNil(first.first?.errorMessage)
        XCTAssertEqual(first.first?.recordCount, 1)
        XCTAssertEqual(first.first?.skippedRecords, 0)
        XCTAssertEqual(try store.records(), [supplementalRow])
        XCTAssertEqual(usageHours(try store.hourly()), [supplementalHour])
        XCTAssertEqual(try store.hourlyHistory(), [supplementalHour])

        // A repeated refresh over the same ledger keeps exactly those totals: nothing is counted twice.
        let second = await runner.runAll(now: now.addingTimeInterval(60))
        XCTAssertEqual(second.first?.state, .ok)
        XCTAssertEqual(try store.records(), [supplementalRow])
        XCTAssertEqual(usageHours(try store.hourly()), [supplementalHour])
    }

    func testUnavailableSourceInBatchStoresSupplementalRowsAsHealthy() async throws {
        let store = try SQLiteUsageStore(url: databaseURL)
        let ledger = try writeLedger(edition: "Tivano", lines: try lines([ledgerEntry1, ledgerEntry2]))
        let unavailable = CollectionBatch(unavailableSourceIDs: ["codex"])
        let collector = RecordingCodexCollector(normal: unavailable, forced: unavailable)
        let supplementalOnly = TokenCounts(input: 750, cacheRead: 100, output: 150)
        let supplementalHour = codexHour(supplementalOnly, eventCount: 2, reasoningKnown: false)

        // The collector reports codex unavailable through its batch instead of throwing.
        let results = await makeRunner(store: store, collector: collector, ledgers: [ledger]).runAll(now: now)

        XCTAssertEqual(results.first?.state, .ok)
        XCTAssertNil(results.first?.errorMessage)
        XCTAssertEqual(results.first?.recordCount, 1)
        XCTAssertEqual(try store.records(), [
            codexRecord(supplementalOnly, eventCount: 2, rawModelID: "GPT-6.1-Terra"),
        ])
        XCTAssertEqual(usageHours(try store.hourly()), [supplementalHour])
        XCTAssertEqual(try store.hourlyHistory(), [supplementalHour])
    }

    func testFailedPrimaryKeepsCachedRowsAndLeavesSupplementalStateUncommitted() async throws {
        let store = try SQLiteUsageStore(url: databaseURL)
        let ledger = try writeLedger(edition: "Tivano", lines: try lines([ledgerEntry1]))
        let collector = RecordingCodexCollector(normal: freshPrimaryBatch)
        let runner = makeRunner(store: store, collector: collector, ledgers: [ledger])
        let cachedCounts = TokenCounts(input: 1_500, cacheRead: 300, output: 400, reasoning: 50)

        let first = await runner.runAll(now: now)
        XCTAssertEqual(first.first?.state, .ok)
        XCTAssertEqual(try store.records(), [codexRecord(cachedCounts, eventCount: 4)])
        let forcedCallsAfterFirst = collector.forcedCalls

        // Entry #2 is large enough that the store's day floor alone could not mask a supplemental-only overwrite.
        try appendLedger(ledger, [
            LedgerEntry(id: "one-2", timestamp: "2026-11-09T09:40:00Z", source: "codex", model: "gpt-6.1-terra",
                input: 5_000, output: 500),
        ])
        collector.setFailure(CollectorError.invalidOutput("synthetic failure"))
        let second = await runner.runAll(now: now.addingTimeInterval(60))
        XCTAssertEqual(second.first?.state, .failed)
        XCTAssertNotNil(second.first?.errorMessage)
        XCTAssertEqual(second.first?.lastSuccess, now)
        XCTAssertEqual(try store.records(), [codexRecord(cachedCounts, eventCount: 4)],
            "A failed primary must not be replaced by supplemental-only rows.")
        XCTAssertEqual(usageHours(try store.hourly()), [codexHour(cachedCounts, eventCount: 4, reasoningKnown: false)])
        XCTAssertEqual(try store.hourlyHistory(), [codexHour(cachedCounts, eventCount: 4, reasoningKnown: false)])

        // Refresh 3: the primary recovers but its own inputs are unchanged, so entry #2 can only be picked up if
        // the failed refresh did not commit the ledger state.
        collector.setFailure(nil)
        collector.configure(normal: CollectionBatch(unchangedSourceIDs: ["codex"]), forced: freshPrimaryBatch)
        let recovered = TokenCounts(input: 6_500, cacheRead: 300, output: 900, reasoning: 50)
        let third = await runner.runAll(now: now.addingTimeInterval(120))
        XCTAssertEqual(third.first?.state, .ok)
        XCTAssertNil(third.first?.errorMessage)
        XCTAssertEqual(collector.forcedCalls.count, forcedCallsAfterFirst.count + 1)
        XCTAssertEqual(collector.forcedCalls.last, ["codex"], "The ledger state must still count as changed after the failure.")
        XCTAssertEqual(try store.records(), [codexRecord(recovered, eventCount: 5)])
        XCTAssertEqual(usageHours(try store.hourly()), [codexHour(recovered, eventCount: 5, reasoningKnown: false)])
        XCTAssertEqual(try codexHealth(store).state, .ok)
    }

    func testUnavailablePrimaryPreservesCachedPrimaryDailyAndHourlyWhenMergingLargerSupplemental() async throws {
        let store = try SQLiteUsageStore(url: databaseURL)
        let primaryHourStart = date("2026-11-09T08:00:00Z")
        let primaryHourRow = hour("codex", hourStart: primaryHourStart, counts: primaryCounts, eventCount: 3, reasoningKnown: true)
        let distinctHourPrimaryBatch = CollectionBatch(daily: [primaryDaily], hourly: [primaryHourRow])

        let ledger = try writeLedger(edition: "Tivano", lines: try lines([ledgerEntry1]))
        let collector = RecordingCodexCollector(normal: distinctHourPrimaryBatch)
        let runner = makeRunner(store: store, collector: collector, ledgers: [ledger])

        // Refresh 1: primary (08:00, 1,550) and ledger entry #1 (09:00, 700) are stored together.
        let first = await runner.runAll(now: now)
        XCTAssertEqual(first.first?.state, .ok)
        let initialSupp = TokenCounts(input: 500, cacheRead: 100, output: 100)
        XCTAssertEqual(try store.records(), [codexRecord(primaryCounts + initialSupp, eventCount: 4)])
        XCTAssertEqual(usageHours(try store.hourly()), [
            hour("codex", hourStart: primaryHourStart, counts: primaryCounts, eventCount: 3, reasoningKnown: true),
            codexHour(initialSupp, eventCount: 1, reasoningKnown: false),
        ])

        // Refresh 2: primary becomes unavailable via batch while supplemental grows larger than the entire cached day.
        let largeEntry = LedgerEntry(
            id: "one-large",
            timestamp: "2026-11-09T09:45:00Z",
            source: "codex",
            model: "gpt-6.1-terra",
            input: 5_000,
            output: 500
        )
        try appendLedger(ledger, [largeEntry])
        let unavailableBatch = CollectionBatch(unavailableSourceIDs: ["codex"])
        collector.configure(normal: unavailableBatch, forced: unavailableBatch)
        let second = await runner.runAll(now: now.addingTimeInterval(60))

        let grownSupp = initialSupp + TokenCounts(input: 5_000, output: 500)
        let expectedMerged = primaryCounts + grownSupp
        XCTAssertEqual(second.first?.state, .unavailable)
        XCTAssertEqual(try store.records(), [codexRecord(expectedMerged, eventCount: 5)],
            "Supplemental-only totals larger than the cached day must merge with preserved primary totals, not overwrite them.")
        XCTAssertEqual(usageHours(try store.hourly()), [
            hour("codex", hourStart: primaryHourStart, counts: primaryCounts, eventCount: 3, reasoningKnown: true),
            codexHour(grownSupp, eventCount: 2, reasoningKnown: false),
        ], "Cached primary hourly rows must survive when primary is unavailable and supplemental data is merged.")

        // Refresh 3: primary recovers and reports unchanged; uncommitted supplemental digest still forces re-collection.
        let forcedBeforeRecovery = collector.forcedCalls.count
        collector.configure(normal: CollectionBatch(unchangedSourceIDs: ["codex"]), forced: distinctHourPrimaryBatch)
        let third = await runner.runAll(now: now.addingTimeInterval(120))
        XCTAssertEqual(third.first?.state, .ok)
        XCTAssertEqual(collector.forcedCalls.count, forcedBeforeRecovery + 1)
        XCTAssertEqual(try store.records(), [codexRecord(expectedMerged, eventCount: 5)])
        XCTAssertEqual(usageHours(try store.hourly()), [
            hour("codex", hourStart: primaryHourStart, counts: primaryCounts, eventCount: 3, reasoningKnown: true),
            codexHour(grownSupp, eventCount: 2, reasoningKnown: false),
        ])
    }

    func testUnreadableLedgerIsIncompleteAndPreservesCachedSupplementalAcrossRefreshes() async throws {
        let store = try SQLiteUsageStore(url: databaseURL)
        let primaryHourStart = date("2026-11-09T08:00:00Z")
        let primaryHour2Start = date("2026-11-09T10:00:00Z")
        let primaryHour1 = hour("codex", hourStart: primaryHourStart, counts: primaryCounts, eventCount: 3, reasoningKnown: true)
        let initialPrimaryBatch = CollectionBatch(daily: [primaryDaily], hourly: [primaryHour1])

        let ledger = try writeLedger(edition: "Tivano", lines: try lines([ledgerEntry1]))
        let collector = RecordingCodexCollector(normal: initialPrimaryBatch)
        let runner = makeRunner(store: store, collector: collector, ledgers: [ledger])

        let initialSupp = TokenCounts(input: 500, cacheRead: 100, output: 100)
        let first = await runner.runAll(now: now)
        XCTAssertEqual(first.first?.state, .ok)
        XCTAssertEqual(try store.records(), [codexRecord(primaryCounts + initialSupp, eventCount: 4)])

        // Make the ledger unreadable and verify the reader treats it as incomplete while preserving cached rows.
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: ledger.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: ledger.path) }

        let unreadableSnapshot = makeReader(ledgers: [ledger], stateDirectory: stateDirectory).read(deviceID: "device-a", now: now)
        XCTAssertTrue(unreadableSnapshot.isIncomplete)
        XCTAssertEqual(unreadableSnapshot.unreadableLedgerCount, 1)
        XCTAssertTrue(unreadableSnapshot.changedSourceIDs.isEmpty)
        XCTAssertEqual(unreadableSnapshot.dailyBySource["codex"], [
            codexRecord(initialSupp, eventCount: 1, rawModelID: "GPT-6.1-Terra"),
        ])

        // Refresh 2: primary emits new usage at 10:00 while the ledger cannot be read.
        let extraPrimary = TokenCounts(input: 300, output: 100)
        let grownPrimaryDaily = UsageRecord(
            day: usageDay,
            timeZoneID: utc.identifier,
            deviceID: "device-a",
            sourceID: "codex",
            modelID: "gpt-6.1-terra",
            rawModelID: "gpt-6.1-terra",
            counts: primaryCounts + extraPrimary,
            eventCount: 4
        )
        let primaryHour2 = hour("codex", hourStart: primaryHour2Start, counts: extraPrimary, eventCount: 1, reasoningKnown: true)
        let grownPrimaryBatch = CollectionBatch(daily: [grownPrimaryDaily], hourly: [primaryHour1, primaryHour2])
        collector.configure(normal: grownPrimaryBatch, forced: grownPrimaryBatch)

        let second = await runner.runAll(now: now.addingTimeInterval(60))
        XCTAssertEqual(second.first?.state, .ok)
        XCTAssertEqual(try store.records(), [codexRecord(primaryCounts + extraPrimary + initialSupp, eventCount: 5)])
        XCTAssertEqual(usageHours(try store.hourly()), [
            primaryHour1,
            codexHour(initialSupp, eventCount: 1, reasoningKnown: false),
            primaryHour2,
        ], "Previously merged supplemental hourly usage must not be replaced with primary-only rows when the ledger is unreadable.")

        // Restore readability and append entry #2; the incomplete refresh must not have committed away change tracking.
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: ledger.path)
        try appendLedger(ledger, [ledgerEntry2])
        let forcedBeforeThird = collector.forcedCalls.count
        collector.configure(normal: CollectionBatch(unchangedSourceIDs: ["codex"]), forced: grownPrimaryBatch)

        let third = await runner.runAll(now: now.addingTimeInterval(120))
        XCTAssertEqual(third.first?.state, .ok)
        XCTAssertEqual(collector.forcedCalls.count, forcedBeforeThird + 1)
        let fullSupp = initialSupp + TokenCounts(input: 250, output: 50)
        XCTAssertEqual(try store.records(), [codexRecord(primaryCounts + extraPrimary + fullSupp, eventCount: 6)])
        XCTAssertEqual(usageHours(try store.hourly()), [
            primaryHour1,
            codexHour(fullSupp, eventCount: 2, reasoningKnown: false),
            primaryHour2,
        ])
    }

    func testLostStateFileDoesNotDoubleCountMixedCacheWhenPrimaryUnavailable() async throws {
        let store = try SQLiteUsageStore(url: databaseURL)
        let primaryHourStart = date("2026-11-09T08:00:00Z")
        let primaryHourRow = hour("codex", hourStart: primaryHourStart, counts: primaryCounts, eventCount: 3, reasoningKnown: true)
        let distinctHourPrimaryBatch = CollectionBatch(daily: [primaryDaily], hourly: [primaryHourRow])

        let ledger = try writeLedger(edition: "Tivano", lines: try lines([ledgerEntry1]))
        let collector = RecordingCodexCollector(normal: distinctHourPrimaryBatch)
        let runner = makeRunner(store: store, collector: collector, ledgers: [ledger])

        let initialSupp = TokenCounts(input: 500, cacheRead: 100, output: 100)
        let merged = primaryCounts + initialSupp
        let first = await runner.runAll(now: now)
        XCTAssertEqual(first.first?.state, .ok)
        XCTAssertEqual(try store.records(), [codexRecord(merged, eventCount: 4)])

        // Delete the persisted supplemental state file while SQLite retains the already-merged rows.
        let stateFile = stateDirectory.appendingPathComponent("tivano-one-shot.json")
        try FileManager.default.removeItem(at: stateFile)

        let unavailableBatch = CollectionBatch(unavailableSourceIDs: ["codex"])
        collector.configure(normal: unavailableBatch, forced: unavailableBatch)
        let second = await runner.runAll(now: now.addingTimeInterval(60))

        XCTAssertEqual(second.first?.state, .unavailable)
        XCTAssertEqual(try store.records(), [codexRecord(merged, eventCount: 4)],
            "Lost state must not treat mixed SQLite history as primary-only and double-count the ledger.")
        XCTAssertEqual(usageHours(try store.hourly()), [
            primaryHourRow,
            codexHour(initialSupp, eventCount: 1, reasoningKnown: false),
        ])
    }

    func testIncompletePrimaryBatchPreservesLastCompletePrimaryContribution() async throws {
        let store = try SQLiteUsageStore(url: databaseURL)
        let primaryHourStart = date("2026-11-09T08:00:00Z")
        let fullPrimaryHour = hour("codex", hourStart: primaryHourStart, counts: primaryCounts, eventCount: 3, reasoningKnown: true)
        let fullPrimaryBatch = CollectionBatch(daily: [primaryDaily], hourly: [fullPrimaryHour])

        let ledger = try writeLedger(edition: "Tivano", lines: try lines([ledgerEntry1]))
        let collector = RecordingCodexCollector(normal: fullPrimaryBatch)
        let runner = makeRunner(store: store, collector: collector, ledgers: [ledger])

        let initialSupp = TokenCounts(input: 500, cacheRead: 100, output: 100)
        let first = await runner.runAll(now: now)
        XCTAssertEqual(first.first?.state, .ok)
        XCTAssertEqual(try store.records(), [codexRecord(primaryCounts + initialSupp, eventCount: 4)])

        // Refresh 2: primary returns a partial read with skipped records; cached primary must remain the complete read.
        let partialPrimaryCounts = TokenCounts(input: 400)
        let partialPrimaryDaily = UsageRecord(
            day: usageDay, timeZoneID: utc.identifier, deviceID: "device-a", sourceID: "codex",
            modelID: "gpt-6.1-terra", rawModelID: "gpt-6.1-terra", counts: partialPrimaryCounts, eventCount: 1
        )
        let partialPrimaryHour = hour("codex", hourStart: primaryHourStart, counts: partialPrimaryCounts, eventCount: 1, reasoningKnown: true)
        let partialPrimaryBatch = CollectionBatch(daily: [partialPrimaryDaily], hourly: [partialPrimaryHour], skippedRecords: 2)
        collector.configure(normal: partialPrimaryBatch, forced: partialPrimaryBatch)
        let second = await runner.runAll(now: now.addingTimeInterval(60))
        XCTAssertEqual(second.first?.state, .ok)
        XCTAssertEqual(try store.records(), [codexRecord(primaryCounts + initialSupp, eventCount: 4)])

        // Refresh 3: primary becomes unavailable while supplemental grows by 300 tokens (less than the missing primary slice).
        try appendLedger(ledger, [ledgerEntry2])
        let unavailableBatch = CollectionBatch(unavailableSourceIDs: ["codex"])
        collector.configure(normal: unavailableBatch, forced: unavailableBatch)
        let third = await runner.runAll(now: now.addingTimeInterval(120))

        let grownSupp = initialSupp + TokenCounts(input: 250, output: 50)
        XCTAssertEqual(third.first?.state, .unavailable)
        XCTAssertEqual(try store.records(), [codexRecord(primaryCounts + grownSupp, eventCount: 5)],
            "Growing supplemental usage must merge with the last complete primary contribution rather than a skipped partial batch.")
        XCTAssertEqual(usageHours(try store.hourly()), [
            fullPrimaryHour,
            codexHour(grownSupp, eventCount: 2, reasoningKnown: false),
        ])
    }

    func testUnchangedPrimaryDoesNotPadZeroCoverageForNewHoursWhenLedgerUnreadable() async throws {
        let store = try SQLiteUsageStore(url: databaseURL)
        let primaryHourStart = date("2026-11-09T08:00:00Z")
        let primaryHourRow = hour("codex", hourStart: primaryHourStart, counts: primaryCounts, eventCount: 3, reasoningKnown: true)
        let distinctHourPrimaryBatch = CollectionBatch(daily: [primaryDaily], hourly: [primaryHourRow])

        let ledger = try writeLedger(edition: "Tivano", lines: try lines([ledgerEntry1]))
        let collector = RecordingCodexCollector(normal: distinctHourPrimaryBatch)
        let runner = makeRunner(store: store, collector: collector, ledgers: [ledger])

        let first = await runner.runAll(now: now)
        XCTAssertEqual(first.first?.state, .ok)

        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: ledger.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: ledger.path) }

        // Advance into the next hour (11:00Z) with an unchanged primary while the ledger cannot be read.
        let nextHour = date("2026-11-09T11:00:00Z")
        collector.configure(normal: CollectionBatch(unchangedSourceIDs: ["codex"]), forced: distinctHourPrimaryBatch)
        let second = await runner.runAll(now: date("2026-11-09T11:30:00Z"))
        XCTAssertEqual(second.first?.state, .ok)

        let storedHours = try store.hourly().map(\.hourStart)
        XCTAssertFalse(storedHours.contains(nextHour),
            "Unchanged primaries must not pad new hours with zero coverage while the supplemental ledger is unreadable.")
    }

    func testCorruptedStatePreservesUnknownProvenanceAcrossUnavailableRefreshesUntilCompletePrimaryRecovery() async throws {
        let store = try SQLiteUsageStore(url: databaseURL)
        let primaryHourStart = date("2026-11-09T08:00:00Z")
        let primaryHourRow = hour("codex", hourStart: primaryHourStart, counts: primaryCounts, eventCount: 3, reasoningKnown: true)
        let distinctHourPrimaryBatch = CollectionBatch(daily: [primaryDaily], hourly: [primaryHourRow])

        let ledger = try writeLedger(edition: "Tivano", lines: try lines([ledgerEntry1]))
        let collector = RecordingCodexCollector(normal: distinctHourPrimaryBatch)
        let runner = makeRunner(store: store, collector: collector, ledgers: [ledger])

        let initialSupp = TokenCounts(input: 500, cacheRead: 100, output: 100)
        let merged = primaryCounts + initialSupp
        let first = await runner.runAll(now: now)
        XCTAssertEqual(first.first?.state, .ok)
        XCTAssertEqual(try store.records(), [codexRecord(merged, eventCount: 4)])

        // Corrupt the persisted state file so it still exists on disk but fails decoding.
        let stateFile = stateDirectory.appendingPathComponent("tivano-one-shot.json")
        try Data("{corrupt".utf8).write(to: stateFile)

        // Refresh 2: primary is unavailable; commit rewrites valid state carrying unknown provenance for codex.
        let unavailableBatch = CollectionBatch(unavailableSourceIDs: ["codex"])
        collector.configure(normal: unavailableBatch, forced: unavailableBatch)
        let second = await runner.runAll(now: now.addingTimeInterval(60))
        XCTAssertEqual(second.first?.state, .unavailable)
        XCTAssertEqual(try store.records(), [codexRecord(merged, eventCount: 4)])

        // Refresh 3: the rewritten state file is now valid JSON, yet codex must still not be treated as primary-only.
        try appendLedger(ledger, [ledgerEntry2])
        let third = await runner.runAll(now: now.addingTimeInterval(120))
        XCTAssertEqual(third.first?.state, .unavailable)
        XCTAssertEqual(try store.records(), [codexRecord(merged, eventCount: 4)],
            "A rewritten state file after corruption must retain unknown provenance and never double-count mixed history.")
        XCTAssertEqual(usageHours(try store.hourly()), [
            primaryHourRow,
            codexHour(initialSupp, eventCount: 1, reasoningKnown: false),
        ])

        // Refresh 4: a partial primary read (skippedRecords > 0) must not clear unknown provenance either.
        let partialCounts = TokenCounts(input: 400)
        let partialDaily = UsageRecord(
            day: usageDay, timeZoneID: utc.identifier, deviceID: "device-a", sourceID: "codex",
            modelID: "gpt-6.1-terra", rawModelID: "gpt-6.1-terra", counts: partialCounts, eventCount: 1
        )
        let partialHour = hour("codex", hourStart: primaryHourStart, counts: partialCounts, eventCount: 1, reasoningKnown: true)
        let partialBatch = CollectionBatch(daily: [partialDaily], hourly: [partialHour], skippedRecords: 1)
        collector.configure(normal: partialBatch, forced: partialBatch)
        let fourth = await runner.runAll(now: now.addingTimeInterval(180))
        XCTAssertEqual(fourth.first?.state, .ok)

        collector.configure(normal: unavailableBatch, forced: unavailableBatch)
        let fifth = await runner.runAll(now: now.addingTimeInterval(240))
        XCTAssertEqual(fifth.first?.state, .unavailable)
        XCTAssertEqual(try store.records(), [codexRecord(merged, eventCount: 4)],
            "Partial primary reads must not clear unknown provenance or shrink cached totals on later outages.")

        // Refresh 6: a complete primary collection rebuilds state and clears unknown provenance.
        collector.configure(normal: distinctHourPrimaryBatch, forced: distinctHourPrimaryBatch)
        let sixth = await runner.runAll(now: now.addingTimeInterval(300))
        let suppAfterTwo = initialSupp + TokenCounts(input: 250, output: 50)
        XCTAssertEqual(sixth.first?.state, .ok)
        XCTAssertEqual(try store.records(), [codexRecord(primaryCounts + suppAfterTwo, eventCount: 5)])

        // Refresh 7: once rebuilt, a later outage merges the separated primary cleanly with new supplemental growth.
        let entry3 = LedgerEntry(
            id: "one-3",
            timestamp: "2026-11-09T09:50:00Z",
            source: "codex",
            model: "gpt-6.1-terra",
            input: 150,
            output: 50
        )
        try appendLedger(ledger, [entry3])
        collector.configure(normal: unavailableBatch, forced: unavailableBatch)
        let seventh = await runner.runAll(now: now.addingTimeInterval(360))
        let suppAfterThree = suppAfterTwo + TokenCounts(input: 150, output: 50)
        XCTAssertEqual(seventh.first?.state, .unavailable)
        XCTAssertEqual(try store.records(), [codexRecord(primaryCounts + suppAfterThree, eventCount: 6)])
        XCTAssertEqual(usageHours(try store.hourly()), [
            primaryHourRow,
            codexHour(suppAfterThree, eventCount: 3, reasoningKnown: false),
        ])
    }

    func testPartialPrimaryGrowthSurvivesSubsequentPrimaryOutage() async throws {
        let store = try SQLiteUsageStore(url: databaseURL)
        let yesterday = "2026-11-08"
        let hour07 = date("2026-11-09T07:00:00Z")
        let hour08 = date("2026-11-09T08:00:00Z")
        let hour10 = date("2026-11-09T10:00:00Z")

        let yesterdayFull = TokenCounts(input: 500)
        let todayInitial = TokenCounts(input: 100)
        let initialBatch = CollectionBatch(
            daily: [
                record("codex", modelID: "gpt-6.1-terra", day: yesterday, counts: yesterdayFull, eventCount: 2),
                record("codex", modelID: "gpt-6.1-terra", day: usageDay, counts: todayInitial, eventCount: 2),
            ],
            hourly: [
                hour("codex", hourStart: hour07, counts: TokenCounts(input: 200), eventCount: 2, reasoningKnown: true),
                hour("codex", hourStart: hour08, counts: TokenCounts(input: 100), eventCount: 2, reasoningKnown: true),
            ]
        )

        let suppEntry1 = LedgerEntry(
            id: "supp-grow-1",
            timestamp: "2026-11-09T09:15:00Z",
            source: "codex",
            model: "gpt-6.1-terra",
            input: 50
        )
        let suppEntry2 = LedgerEntry(
            id: "supp-grow-2",
            timestamp: "2026-11-09T09:45:00Z",
            source: "codex",
            model: "gpt-6.1-terra",
            input: 30
        )
        let ledger = try writeLedger(edition: "Tivano", lines: try lines([suppEntry1]))
        let collector = RecordingCodexCollector(normal: initialBatch)
        let runner = makeRunner(store: store, collector: collector, ledgers: [ledger])

        let first = await runner.runAll(now: now)
        XCTAssertEqual(first.first?.state, .ok)

        // Refresh 2: partial primary read (skippedRecords = 1) drops yesterday and 07:00,
        // while confirming real growth on today (100 -> 150), 08:00 (100 -> 150), and a new hour 10:00 (40).
        let todayGrown = TokenCounts(input: 150)
        let partialBatch = CollectionBatch(
            daily: [
                record("codex", modelID: "gpt-6.1-terra", day: yesterday, counts: TokenCounts(input: 200), eventCount: 1),
                record("codex", modelID: "gpt-6.1-terra", day: usageDay, counts: todayGrown, eventCount: 3),
            ],
            hourly: [
                hour("codex", hourStart: hour07, counts: TokenCounts(input: 80), eventCount: 1, reasoningKnown: true),
                hour("codex", hourStart: hour08, counts: TokenCounts(input: 150), eventCount: 3, reasoningKnown: true),
                hour("codex", hourStart: hour10, counts: TokenCounts(input: 40), eventCount: 1, reasoningKnown: true),
            ],
            skippedRecords: 1
        )
        collector.configure(normal: partialBatch, forced: partialBatch)
        let second = await runner.runAll(now: now.addingTimeInterval(60))
        XCTAssertEqual(second.first?.state, .ok)

        // Refresh 3: primary becomes unavailable while supplemental grows by 30.
        try appendLedger(ledger, [suppEntry2])
        let unavailableBatch = CollectionBatch(unavailableSourceIDs: ["codex"])
        collector.configure(normal: unavailableBatch, forced: unavailableBatch)
        let third = await runner.runAll(now: now.addingTimeInterval(120))

        let totalSupp = TokenCounts(input: 80)
        XCTAssertEqual(third.first?.state, .unavailable)
        XCTAssertEqual(try store.records(), [
            record("codex", modelID: "gpt-6.1-terra", day: yesterday, counts: yesterdayFull, eventCount: 2),
            record("codex", modelID: "gpt-6.1-terra", day: usageDay, counts: todayGrown + totalSupp, eventCount: 5),
        ], "Partial primary growth must survive a subsequent outage without losing earlier complete days.")
        XCTAssertEqual(usageHours(try store.hourly()), [
            hour("codex", hourStart: hour07, counts: TokenCounts(input: 200), eventCount: 2, reasoningKnown: true),
            hour("codex", hourStart: hour08, counts: TokenCounts(input: 150), eventCount: 3, reasoningKnown: true),
            codexHour(totalSupp, eventCount: 2, reasoningKnown: false),
            hour("codex", hourStart: hour10, counts: TokenCounts(input: 40), eventCount: 1, reasoningKnown: true),
        ], "Outage recovery must preserve both earlier complete hours and confirmed hourly growth from partial reads.")
    }
}
