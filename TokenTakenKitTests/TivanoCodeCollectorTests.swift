import XCTest
@testable import TokenTakenKit

final class TivanoCodeCollectorTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private let utc = TimeZone(identifier: "UTC")!
    private let fixedNow = ISO8601DateFormatter().date(from: "2026-12-19T12:00:00Z")!

    private func messageLine(
        id: String? = "msg-1",
        role: String = "assistant",
        timestamp: Any? = "2026-12-19T08:27:48Z",
        origin: Any? = ["endpointID": "ep-1", "modelID": "Claude-Sonnet-4", "wireProtocol": "anthropic"],
        usage: Any? = nil
    ) -> [String: Any] {
        var payload: [String: Any] = ["role": role]
        if let id { payload["id"] = id }
        if let timestamp { payload["timestamp"] = timestamp }
        if let origin { payload["origin"] = origin }
        if let usage { payload["usage"] = usage }
        return ["message": ["_0": payload]]
    }

    private func writeJSONL(_ lines: [Any], to url: URL, prependBOM: Bool = false) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        var data = Data()
        if prependBOM {
            data.append(contentsOf: [0xEF, 0xBB, 0xBF])
        }
        for line in lines {
            if let text = line as? String {
                data.append(contentsOf: text.utf8)
            } else {
                data.append(try JSONSerialization.data(withJSONObject: line))
            }
            data.append(0x0A)
        }
        try data.write(to: url)
    }

    private func stateDirectory() -> URL {
        directory.appendingPathComponent("collector-state", isDirectory: true)
    }

    private func collector(
        sessionDirectories: [URL],
        stateDirectory: URL? = nil,
        now: Date? = nil,
        timeZone: TimeZone? = nil
    ) -> TivanoCodeCollector {
        let pinnedNow = now ?? fixedNow
        return TivanoCodeCollector(
            deviceID: "device-a",
            sessionDirectories: sessionDirectories,
            stateDirectory: stateDirectory,
            now: { pinnedNow },
            timeZone: timeZone ?? utc
        )
    }

    private func commit(_ batch: CollectionBatch) throws {
        for action in batch.stateCommits {
            try action()
        }
    }

    func testMissingDirectoriesThrowSourceUnavailable() async throws {
        let missingA = directory.appendingPathComponent("missing-a", isDirectory: true)
        let missingB = directory.appendingPathComponent("missing-b", isDirectory: true)
        let subject = collector(sessionDirectories: [missingA, missingB])

        do {
            _ = try await subject.collect()
            XCTFail("Expected CollectorError.sourceUnavailable when no session directories exist")
        } catch CollectorError.sourceUnavailable {
        }
    }

    func testNonDirectorySessionRootThrowsInvalidOutput() async throws {
        let fileRoot = directory.appendingPathComponent("not-a-dir", isDirectory: false)
        try Data("x".utf8).write(to: fileRoot)
        let subject = collector(sessionDirectories: [fileRoot])

        do {
            _ = try await subject.collect()
            XCTFail("Expected CollectorError.invalidOutput when a session root is not a directory")
        } catch CollectorError.invalidOutput {
        }
    }

    func testParsesValidMessageRecordsAndSubtractsCachedInput() async throws {
        let sessions = directory.appendingPathComponent("Tivano/tivano-code/sessions", isDirectory: true)
        let previewSessions = directory.appendingPathComponent("Tivano Preview/tivano-code/sessions", isDirectory: true)
        try writeJSONL([
            messageLine(
                id: "msg-1",
                timestamp: "2026-12-19T08:27:48Z",
                origin: ["endpointID": "ep-1", "modelID": "  Claude-Sonnet-4  ", "wireProtocol": "anthropic"],
                usage: ["inputTokens": 1234, "outputTokens": 567, "cachedInputTokens": 800]
            ),
            messageLine(
                id: "msg-2",
                timestamp: "2026-12-19T08:45:12.345Z",
                origin: ["endpointID": "ep-1", "modelID": "claude-sonnet-4", "wireProtocol": "anthropic"],
                usage: ["inputTokens": 100, "outputTokens": 50, "cachedInputTokens": 150]
            ),
        ], to: sessions.appendingPathComponent("alpha.jsonl"), prependBOM: true)

        try writeJSONL([
            messageLine(
                id: "msg-3",
                timestamp: "2026-12-19T09:10:00Z",
                origin: nil,
                usage: ["inputTokens": 40, "outputTokens": 10]
            ),
            messageLine(
                id: "msg-4",
                timestamp: "2026-12-19T09:20:00Z",
                origin: ["endpointID": "ep-2", "modelID": "   "],
                usage: ["inputTokens": -5, "outputTokens": 12, "cachedInputTokens": -3]
            ),
            messageLine(
                id: "msg-zero",
                timestamp: "2026-12-19T09:30:00Z",
                origin: ["modelID": "gpt-5"],
                usage: ["inputTokens": 0, "outputTokens": 0, "cachedInputTokens": 0]
            ),
        ], to: previewSessions.appendingPathComponent("nested/beta.jsonl"))

        let batch = try await collector(sessionDirectories: [sessions, previewSessions]).collect()

        XCTAssertEqual(batch.skippedRecords, 0)
        XCTAssertEqual(batch.daily.count, 2)

        let claude = batch.daily[0]
        XCTAssertEqual(claude.sourceID, "tivano-code")
        XCTAssertEqual(claude.deviceID, "device-a")
        XCTAssertEqual(claude.day, "2026-12-19")
        XCTAssertEqual(claude.timeZoneID, utc.identifier)
        XCTAssertEqual(claude.modelID, "claude-sonnet-4")
        XCTAssertEqual(claude.rawModelID, "Claude-Sonnet-4")
        XCTAssertEqual(claude.counts, TokenCounts(input: 434, cacheRead: 900, cacheWrite: 0, output: 617, reasoning: 0))
        XCTAssertEqual(claude.eventCount, 2)

        let unknown = batch.daily[1]
        XCTAssertEqual(unknown.modelID, "unknown")
        XCTAssertEqual(unknown.rawModelID, "unknown")
        XCTAssertEqual(unknown.counts, TokenCounts(input: 40, cacheRead: 0, cacheWrite: 0, output: 22, reasoning: 0))
        XCTAssertEqual(unknown.eventCount, 2)

        XCTAssertEqual(batch.hourly.count, 2)
        XCTAssertEqual(batch.hourly[0].sourceID, "tivano-code")
        XCTAssertEqual(batch.hourly[0].hourStart, ISO8601DateFormatter().date(from: "2026-12-19T08:00:00Z"))
        XCTAssertEqual(batch.hourly[0].counts, claude.counts)
        XCTAssertEqual(batch.hourly[0].eventCount, 2)
        XCTAssertFalse(batch.hourly[0].reasoningKnown)
        XCTAssertEqual(batch.hourly[1].hourStart, ISO8601DateFormatter().date(from: "2026-12-19T09:00:00Z"))
        XCTAssertEqual(batch.hourly[1].counts, unknown.counts)
        XCTAssertEqual(batch.hourly[1].eventCount, 2)
        XCTAssertFalse(batch.hourly[1].reasoningKnown)
    }

    func testIgnoresCompactionNonAssistantRolesAndAssistantWithoutUsage() async throws {
        let sessions = directory.appendingPathComponent("sessions", isDirectory: true)
        try writeJSONL([
            ["compaction": ["_0": ["id": "cmp-1", "summary": "condensed"]]],
            ["metadata": ["version": 1]],
            messageLine(id: "u1", role: "user", usage: ["inputTokens": 999, "outputTokens": 999, "cachedInputTokens": 0]),
            messageLine(id: "t1", role: "toolResult", timestamp: nil, origin: nil, usage: nil),
            messageLine(id: "s1", role: "steering", timestamp: "not-a-date", origin: nil, usage: nil),
            messageLine(id: "a-no-usage", role: "assistant", timestamp: "2026-12-19T08:00:00Z", usage: nil),
            messageLine(id: "a-null-usage", role: "assistant", timestamp: "2026-12-19T08:01:00Z", usage: NSNull()),
            messageLine(
                id: "a-valid",
                role: "assistant",
                timestamp: "2026-12-19T08:05:00Z",
                origin: ["modelID": "model-a"],
                usage: ["inputTokens": 100, "outputTokens": 20, "cachedInputTokens": 25]
            ),
        ], to: sessions.appendingPathComponent("session.jsonl"))

        let batch = try await collector(sessionDirectories: [sessions]).collect()

        XCTAssertEqual(batch.skippedRecords, 0)
        XCTAssertEqual(batch.daily.count, 1)
        XCTAssertEqual(batch.daily[0].counts, TokenCounts(input: 75, cacheRead: 25, output: 20))
        XCTAssertEqual(batch.daily[0].eventCount, 1)
    }

    func testDeduplicatesByNonEmptyIDAndKeepsIDLessRows() async throws {
        let sessions = directory.appendingPathComponent("sessions", isDirectory: true)
        try writeJSONL([
            messageLine(
                id: "dup-1",
                timestamp: "2026-12-19T08:00:00Z",
                origin: ["modelID": "first-model"],
                usage: ["inputTokens": 100, "outputTokens": 10, "cachedInputTokens": 40]
            ),
            messageLine(
                id: nil,
                timestamp: "2026-12-19T08:01:00Z",
                origin: ["modelID": "no-id-model"],
                usage: ["inputTokens": 20, "outputTokens": 5, "cachedInputTokens": 0]
            ),
            messageLine(
                id: "   ",
                timestamp: "2026-12-19T08:01:00Z",
                origin: ["modelID": "no-id-model"],
                usage: ["inputTokens": 20, "outputTokens": 5, "cachedInputTokens": 0]
            ),
        ], to: sessions.appendingPathComponent("01-first.jsonl"))

        try writeJSONL([
            messageLine(
                id: " dup-1 ",
                timestamp: "2026-12-19T09:00:00Z",
                origin: ["modelID": "second-model"],
                usage: ["inputTokens": 999, "outputTokens": 999, "cachedInputTokens": 0]
            ),
        ], to: sessions.appendingPathComponent("02-second.jsonl"))

        let batch = try await collector(sessionDirectories: [sessions]).collect()

        XCTAssertEqual(batch.skippedRecords, 0)
        XCTAssertEqual(batch.daily.map(\.modelID), ["first-model", "no-id-model"])
        XCTAssertEqual(batch.daily[0].counts, TokenCounts(input: 60, cacheRead: 40, output: 10))
        XCTAssertEqual(batch.daily[0].eventCount, 1)
        XCTAssertEqual(batch.daily[1].counts, TokenCounts(input: 40, cacheRead: 0, output: 10))
        XCTAssertEqual(batch.daily[1].eventCount, 2)
    }

    func testSkipsMalformedLinesInvalidUsageAndOutOfRangeTimestamps() async throws {
        let sessions = directory.appendingPathComponent("sessions", isDirectory: true)
        try writeJSONL([
            "{broken-json",
            "not-an-object",
            ["message": "invalid-envelope"],
            ["message": NSNull()],
            messageLine(
                id: "bad-usage-type",
                timestamp: "2026-12-19T08:00:00Z",
                usage: ["inputTokens": "100", "outputTokens": 5]
            ),
            messageLine(
                id: "empty-usage",
                timestamp: "2026-12-19T08:00:00Z",
                usage: [String: Any]()
            ),
            messageLine(
                id: "bad-timestamp",
                timestamp: "not-a-timestamp",
                usage: ["inputTokens": 10, "outputTokens": 5]
            ),
            messageLine(
                id: "missing-timestamp",
                timestamp: nil,
                usage: ["inputTokens": 10, "outputTokens": 5]
            ),
            messageLine(
                id: "too-old",
                timestamp: "2019-12-31T23:59:59Z",
                usage: ["inputTokens": 10, "outputTokens": 5]
            ),
            messageLine(
                id: "too-future",
                timestamp: "2026-12-19T13:01:00Z",
                usage: ["inputTokens": 10, "outputTokens": 5]
            ),
            // 60 minutes ahead of fixedNow (exact 1-hour boundary): valid for daily, withheld from future hourly bucket.
            messageLine(
                id: "within-grace",
                timestamp: "2026-12-19T13:00:00Z",
                origin: ["modelID": "model-ok"],
                usage: ["inputTokens": 50, "outputTokens": 10, "cachedInputTokens": 20]
            ),
        ], to: sessions.appendingPathComponent("mixed.jsonl"))

        let batch = try await collector(sessionDirectories: [sessions]).collect()

        XCTAssertEqual(batch.skippedRecords, 10)
        XCTAssertEqual(batch.daily.count, 1)
        XCTAssertEqual(batch.daily[0].counts, TokenCounts(input: 30, cacheRead: 20, output: 10))
        XCTAssertTrue(batch.hourly.isEmpty)
    }

    func testIncrementalCachingHandlesUnchangedEditDeleteTimezoneAndFormatVersion() async throws {
        let sessions = directory.appendingPathComponent("sessions", isDirectory: true)
        let state = stateDirectory()
        let fileA = sessions.appendingPathComponent("01-a.jsonl")
        let fileB = sessions.appendingPathComponent("02-b.jsonl")

        try writeJSONL([
            messageLine(
                id: "shared-1",
                timestamp: "2026-12-19T02:30:00Z",
                origin: ["modelID": "model-a"],
                usage: ["inputTokens": 100, "outputTokens": 10, "cachedInputTokens": 20]
            ),
        ], to: fileA)

        try writeJSONL([
            messageLine(
                id: "shared-1",
                timestamp: "2026-12-19T02:30:00Z",
                origin: ["modelID": "model-b"],
                usage: ["inputTokens": 200, "outputTokens": 20, "cachedInputTokens": 50]
            ),
            messageLine(
                id: "only-b",
                timestamp: "2026-12-19T03:00:00Z",
                origin: ["modelID": "model-b"],
                usage: ["inputTokens": 30, "outputTokens": 5, "cachedInputTokens": 10]
            ),
        ], to: fileB)

        let subject = collector(sessionDirectories: [sessions], stateDirectory: state)

        // 1. Initial full scan.
        let first = try await subject.collect()
        XCTAssertTrue(first.unchangedSourceIDs.isEmpty)
        XCTAssertEqual(first.daily.map(\.modelID), ["model-a", "model-b"])
        XCTAssertEqual(first.daily[0].counts, TokenCounts(input: 80, cacheRead: 20, output: 10))
        XCTAssertEqual(first.daily[1].counts, TokenCounts(input: 20, cacheRead: 10, output: 5))
        try commit(first)

        // 2. Unchanged second run short-circuits.
        let second = try await subject.collect()
        XCTAssertEqual(second.unchangedSourceIDs, ["tivano-code"])
        XCTAssertTrue(second.daily.isEmpty && second.hourly.isEmpty)
        XCTAssertTrue(second.stateCommits.isEmpty)

        // 3. Editing file B re-parses and emits updated totals while keeping file A.
        try writeJSONL([
            messageLine(
                id: "shared-1",
                timestamp: "2026-12-19T02:30:00Z",
                origin: ["modelID": "model-b"],
                usage: ["inputTokens": 200, "outputTokens": 20, "cachedInputTokens": 50]
            ),
            messageLine(
                id: "only-b",
                timestamp: "2026-12-19T03:00:00Z",
                origin: ["modelID": "model-b"],
                usage: ["inputTokens": 60, "outputTokens": 15, "cachedInputTokens": 20]
            ),
            messageLine(
                id: "new-b",
                timestamp: "2026-12-19T04:00:00Z",
                origin: ["modelID": "model-b"],
                usage: ["inputTokens": 40, "outputTokens": 4, "cachedInputTokens": 0]
            ),
        ], to: fileB)
        try FileManager.default.setAttributes(
            [.modificationDate: Date.now.addingTimeInterval(60)],
            ofItemAtPath: fileB.path
        )

        let third = try await subject.collect()
        XCTAssertTrue(third.unchangedSourceIDs.isEmpty)
        XCTAssertEqual(third.daily.map(\.modelID), ["model-a", "model-b"])
        XCTAssertEqual(third.daily[0].counts, TokenCounts(input: 80, cacheRead: 20, output: 10))
        XCTAssertEqual(third.daily[1].counts, TokenCounts(input: 80, cacheRead: 20, output: 19))
        try commit(third)

        // 4. Deleting file A drops it from state and promotes file B's copy of shared-1.
        try FileManager.default.removeItem(at: fileA)
        let fourth = try await subject.collect()
        XCTAssertTrue(fourth.unchangedSourceIDs.isEmpty)
        XCTAssertEqual(fourth.daily.map(\.modelID), ["model-b"])
        XCTAssertEqual(fourth.daily[0].counts, TokenCounts(input: 230, cacheRead: 70, output: 39))
        XCTAssertEqual(fourth.daily[0].eventCount, 3)
        try commit(fourth)

        // 5. Timezone change forces full re-parse and shifts UTC 2026-12-19T02:30Z to 2026-12-18 in LA.
        let losAngeles = TimeZone(identifier: "America/Los_Angeles")!
        let tzSubject = collector(
            sessionDirectories: [sessions],
            stateDirectory: state,
            timeZone: losAngeles
        )
        let fifth = try await tzSubject.collect()
        XCTAssertTrue(fifth.unchangedSourceIDs.isEmpty)
        XCTAssertEqual(fifth.daily.map(\.day), ["2026-12-18"])
        XCTAssertEqual(fifth.daily[0].timeZoneID, "America/Los_Angeles")
        try commit(fifth)

        // 6. stateFormatVersion mismatch forces full re-parse and rewrites the current version.
        let stateURL = state.appendingPathComponent("tivano-code.json")
        var stateObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: stateURL)) as? [String: Any]
        )
        var stamp = try XCTUnwrap(stateObject["stamp"] as? [String: Any])
        stamp["formatVersion"] = TivanoCodeCollector.stateFormatVersion + 99
        stateObject["stamp"] = stamp
        try JSONSerialization.data(withJSONObject: stateObject).write(to: stateURL)

        let sixth = try await tzSubject.collect()
        XCTAssertTrue(sixth.unchangedSourceIDs.isEmpty)
        XCTAssertEqual(sixth.daily.count, 1)
        try commit(sixth)

        let refreshedData = try Data(contentsOf: stateURL)
        let refreshedText = String(decoding: refreshedData, as: UTF8.self)
        XCTAssertFalse(refreshedText.contains("session.jsonl"))
        XCTAssertFalse(refreshedText.contains("extra.jsonl"))
        let refreshedObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: refreshedData) as? [String: Any]
        )
        let refreshedStamp = try XCTUnwrap(refreshedObject["stamp"] as? [String: Any])
        XCTAssertEqual(refreshedStamp["formatVersion"] as? Int, TivanoCodeCollector.stateFormatVersion)
    }

    func testFutureRecordsBecomeEligibleAsClockAdvancesWithoutFileChanges() async throws {
        let sessions = directory.appendingPathComponent("sessions", isDirectory: true)
        let state = directory.appendingPathComponent("state", isDirectory: true)
        let file = sessions.appendingPathComponent("future.jsonl")
        let iso = ISO8601DateFormatter()

        // At 10:30Z:
        // - msg-next-hour (11:15Z) is within the +1h window (daily-eligible, hourly-pending)
        // - msg-far-future (12:30Z) is >1h ahead (skipped initially, cached for later evaluation)
        try writeJSONL([
            messageLine(
                id: "msg-next-hour",
                timestamp: "2026-12-19T11:15:00Z",
                origin: ["modelID": "claude-sonnet-4"],
                usage: ["inputTokens": 200, "outputTokens": 50, "cachedInputTokens": 0]
            ),
            messageLine(
                id: "msg-far-future",
                timestamp: "2026-12-19T12:30:00Z",
                origin: ["modelID": "claude-sonnet-4"],
                usage: ["inputTokens": 300, "outputTokens": 70, "cachedInputTokens": 0]
            ),
        ], to: file)

        // 1. T0 = 10:30Z: msg-next-hour in daily only; msg-far-future skipped.
        let t0 = try XCTUnwrap(iso.date(from: "2026-12-19T10:30:00Z"))
        let batch0 = try await collector(sessionDirectories: [sessions], stateDirectory: state, now: t0).collect()
        XCTAssertEqual(batch0.skippedRecords, 1)
        XCTAssertEqual(batch0.daily.first?.counts.total, 250)
        XCTAssertTrue(batch0.hourly.isEmpty)
        try commit(batch0)

        // 2. T1 = 11:05Z (file untouched): msg-next-hour enters hourly; msg-far-future still >1h ahead.
        let t1 = try XCTUnwrap(iso.date(from: "2026-12-19T11:05:00Z"))
        let batch1 = try await collector(sessionDirectories: [sessions], stateDirectory: state, now: t1).collect()
        XCTAssertTrue(batch1.unchangedSourceIDs.isEmpty)
        XCTAssertEqual(batch1.skippedRecords, 1)
        XCTAssertEqual(batch1.daily.first?.counts.total, 250)
        XCTAssertEqual(batch1.hourly.map(\.hourStart), [try XCTUnwrap(iso.date(from: "2026-12-19T11:00:00Z"))])
        XCTAssertEqual(batch1.hourly.first?.counts.total, 250)
        try commit(batch1)

        // 3. T2 = 11:35Z (file untouched): msg-far-future enters +1h daily window (hourly still pending).
        let t2 = try XCTUnwrap(iso.date(from: "2026-12-19T11:35:00Z"))
        let batch2 = try await collector(sessionDirectories: [sessions], stateDirectory: state, now: t2).collect()
        XCTAssertTrue(batch2.unchangedSourceIDs.isEmpty)
        XCTAssertEqual(batch2.skippedRecords, 0)
        XCTAssertEqual(batch2.daily.first?.counts.total, 620)
        XCTAssertEqual(batch2.hourly.count, 1)
        try commit(batch2)

        // 4. T3 = 12:05Z (file untouched): msg-far-future enters hourly bucket 12:00Z.
        let t3 = try XCTUnwrap(iso.date(from: "2026-12-19T12:05:00Z"))
        let batch3 = try await collector(sessionDirectories: [sessions], stateDirectory: state, now: t3).collect()
        XCTAssertTrue(batch3.unchangedSourceIDs.isEmpty)
        XCTAssertEqual(batch3.skippedRecords, 0)
        XCTAssertEqual(batch3.daily.first?.counts.total, 620)
        XCTAssertEqual(batch3.hourly.count, 2)
        XCTAssertEqual(batch3.hourly.last?.hourStart, try XCTUnwrap(iso.date(from: "2026-12-19T12:00:00Z")))
        XCTAssertEqual(batch3.hourly.last?.counts.total, 370)
        try commit(batch3)

        // 5. T4 = 12:15Z (file untouched): all events settled -> unchanged fast path resumes.
        let t4 = try XCTUnwrap(iso.date(from: "2026-12-19T12:15:00Z"))
        let batch4 = try await collector(sessionDirectories: [sessions], stateDirectory: state, now: t4).collect()
        XCTAssertEqual(batch4.unchangedSourceIDs, ["tivano-code"])
    }
}
