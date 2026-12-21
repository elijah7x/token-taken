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
        sessionDirectories: [URL]? = nil,
        piSessionDirectories: [URL]? = nil,
        stateDirectory: URL? = nil,
        now: Date? = nil,
        timeZone: TimeZone? = nil
    ) -> TivanoCodeCollector {
        let pinnedNow = now ?? fixedNow
        return TivanoCodeCollector(
            deviceID: "device-a",
            sessionDirectories: sessionDirectories,
            piSessionDirectories: piSessionDirectories,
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

    private func piUsage(
        input: Int,
        cacheRead: Int = 0,
        cacheWrite: Int = 0,
        cacheWrite1h: Int? = nil,
        output: Int,
        reasoning: Int? = nil,
        totalTokens: Int? = nil
    ) -> [String: Any] {
        var usage: [String: Any] = [
            "input": input,
            "cacheRead": cacheRead,
            "cacheWrite": cacheWrite,
            "output": output,
        ]
        if let cacheWrite1h { usage["cacheWrite1h"] = cacheWrite1h }
        if let reasoning { usage["reasoning"] = reasoning }
        if let totalTokens { usage["totalTokens"] = totalTokens }
        return usage
    }

    private func piSessionLine(id: String = "pi-session-1", timestamp: String) -> [String: Any] {
        [
            "type": "session",
            "version": 3,
            "id": id,
            "timestamp": timestamp,
            "cwd": "/tmp/tivano-code-project",
        ]
    }

    private func piModelChangeLine(
        id: String,
        timestamp: String,
        modelID: String,
        provider: String = "tivano-ep1"
    ) -> [String: Any] {
        [
            "type": "model_change",
            "id": id,
            "parentId": NSNull(),
            "timestamp": timestamp,
            "provider": provider,
            "modelId": modelID,
        ]
    }

    private func piAssistantLine(
        id: String,
        timestamp: String,
        model: String? = "claude-sonnet-4",
        provider: String = "tivano-ep1",
        usage: [String: Any]
    ) -> [String: Any] {
        var message: [String: Any] = [
            "role": "assistant",
            "provider": provider,
            "api": "anthropic-messages",
            "stopReason": "stop",
            "usage": usage,
        ]
        if let model { message["model"] = model }
        return [
            "type": "message",
            "id": id,
            "parentId": NSNull(),
            "timestamp": timestamp,
            "message": message,
        ]
    }

    private func piCompactionLine(
        id: String,
        timestamp: String,
        usage: [String: Any],
        provider: String = "tivano-ep1"
    ) -> [String: Any] {
        [
            "type": "compaction",
            "id": id,
            "parentId": NSNull(),
            "timestamp": timestamp,
            "provider": provider,
            "summary": "condensed transcript",
            "firstKeptEntryId": "pi-msg-1",
            "tokensBefore": 2400,
            "usage": usage,
        ]
    }

    private func appendJSONLLine(_ line: Any, to url: URL) throws {
        var data = Data()
        if let text = line as? String {
            data.append(contentsOf: text.utf8)
        } else {
            data.append(try JSONSerialization.data(withJSONObject: line))
        }
        data.append(0x0A)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        if FileManager.default.fileExists(atPath: url.path) {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } else {
            try data.write(to: url)
        }
    }

    private func record(
        _ batch: CollectionBatch,
        day: String,
        modelID: String
    ) throws -> UsageRecord {
        try XCTUnwrap(batch.daily.first { $0.day == day && $0.modelID == modelID }, modelID)
    }

    private func hour(_ batch: CollectionBatch, _ iso: String) throws -> HourlyUsage {
        let start = try XCTUnwrap(ISO8601DateFormatter().date(from: iso), iso)
        return try XCTUnwrap(batch.hourly.first { $0.hourStart == start }, iso)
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

    // MARK: - Pi lane and dual-lane collection

    func testPiOnlySessionsAttributedToTivanoCodeWithReasoningAndCacheWrite1h() async throws {
        let piSessions = directory.appendingPathComponent("Tivano/tivano-code/pi-sessions", isDirectory: true)
        try writeJSONL([
            piSessionLine(timestamp: "2026-12-19T08:00:00.000Z"),
            piModelChangeLine(
                id: "mc-1",
                timestamp: "2026-12-19T08:00:01.000Z",
                modelID: "claude-sonnet-4"
            ),
            piAssistantLine(
                id: "pi-seed",
                timestamp: "2026-12-19T08:00:02.000Z",
                usage: piUsage(
                    input: 0, cacheRead: 0, cacheWrite: 0, cacheWrite1h: 0,
                    output: 0, reasoning: 0, totalTokens: 0
                )
            ),
            piAssistantLine(
                id: "pi-msg-1",
                timestamp: "2026-12-19T08:27:48.000Z",
                usage: piUsage(
                    input: 1200, cacheRead: 800, cacheWrite: 100, cacheWrite1h: 60,
                    output: 300, reasoning: 120, totalTokens: 2400
                )
            ),
            piAssistantLine(
                id: "pi-msg-2",
                timestamp: "2026-12-19T08:45:12.345Z",
                usage: piUsage(
                    input: 200, cacheRead: 50, cacheWrite: 40, cacheWrite1h: 90,
                    output: 80, reasoning: 20, totalTokens: 370
                )
            ),
            piCompactionLine(
                id: "pi-cmp-1",
                timestamp: "2026-12-19T09:05:00.000Z",
                usage: piUsage(
                    input: 400, cacheRead: 200, cacheWrite: 40, cacheWrite1h: 30,
                    output: 90, reasoning: 20, totalTokens: 730
                )
            ),
            piAssistantLine(
                id: "pi-seed-2",
                timestamp: "2026-12-19T09:10:00.000Z",
                model: nil,
                usage: piUsage(
                    input: 0, cacheRead: 0, cacheWrite: 0, cacheWrite1h: 0,
                    output: 0, reasoning: 0, totalTokens: 0
                )
            ),
        ], to: piSessions.appendingPathComponent("session.jsonl"))

        let batch = try await collector(piSessionDirectories: [piSessions]).collect()

        XCTAssertEqual(batch.skippedRecords, 0)
        XCTAssertEqual(batch.daily.count, 1)

        let claude = batch.daily[0]
        XCTAssertEqual(claude.sourceID, "tivano-code")
        XCTAssertEqual(claude.deviceID, "device-a")
        XCTAssertEqual(claude.day, "2026-12-19")
        XCTAssertEqual(claude.timeZoneID, utc.identifier)
        XCTAssertEqual(claude.modelID, "claude-sonnet-4")
        XCTAssertEqual(claude.rawModelID, "claude-sonnet-4")
        XCTAssertEqual(
            claude.counts,
            TokenCounts(
                input: 1800, cacheRead: 1050, cacheWrite: 180,
                output: 310, reasoning: 160, cacheWrite1h: 130
            )
        )
        XCTAssertEqual(claude.eventCount, 3)

        XCTAssertEqual(batch.hourly.count, 2)
        XCTAssertTrue(batch.hourly.allSatisfy {
            $0.sourceID == "tivano-code" && $0.deviceID == "device-a"
        })
        XCTAssertTrue(batch.hourly.allSatisfy(\.reasoningKnown))

        let morning = try hour(batch, "2026-12-19T08:00:00Z")
        XCTAssertEqual(
            morning.counts,
            TokenCounts(
                input: 1400, cacheRead: 850, cacheWrite: 140,
                output: 240, reasoning: 140, cacheWrite1h: 100
            )
        )
        XCTAssertEqual(morning.eventCount, 2)

        let compactionHour = try hour(batch, "2026-12-19T09:00:00Z")
        XCTAssertEqual(
            compactionHour.counts,
            TokenCounts(
                input: 400, cacheRead: 200, cacheWrite: 40,
                output: 70, reasoning: 20, cacheWrite1h: 30
            )
        )
        XCTAssertEqual(compactionHour.eventCount, 1)
    }

    func testDualLaneMergeCombinesDailyHourlyReasoningAndSkippedCounts() async throws {
        let sessions = directory.appendingPathComponent("Tivano/tivano-code/sessions", isDirectory: true)
        let piSessions = directory.appendingPathComponent("Tivano/tivano-code/pi-sessions", isDirectory: true)

        try writeJSONL([
            messageLine(
                id: "legacy-1",
                timestamp: "2026-12-19T08:15:00Z",
                origin: ["endpointID": "ep-1", "modelID": "claude-sonnet-4", "wireProtocol": "anthropic"],
                usage: ["inputTokens": 100, "outputTokens": 30, "cachedInputTokens": 20]
            ),
            "{broken-json",
            messageLine(
                id: "legacy-2",
                timestamp: "2026-12-19T10:05:00Z",
                origin: ["endpointID": "ep-1", "modelID": "claude-sonnet-4", "wireProtocol": "anthropic"],
                usage: ["inputTokens": 50, "outputTokens": 10, "cachedInputTokens": 10]
            ),
        ], to: sessions.appendingPathComponent("legacy.jsonl"))

        try writeJSONL([
            piSessionLine(timestamp: "2026-12-19T08:00:00.000Z"),
            piModelChangeLine(id: "mc-1", timestamp: "2026-12-19T08:01:00.000Z", modelID: "claude-sonnet-4"),
            piAssistantLine(
                id: "pi-1",
                timestamp: "2026-12-19T08:45:00.000Z",
                usage: piUsage(
                    input: 300, cacheRead: 100, cacheWrite: 40, cacheWrite1h: 25,
                    output: 50, reasoning: 10, totalTokens: 490
                )
            ),
            #"{"type":"message","id":"pi-bad-1","timestamp":"2026-12-19T08:50:00Z","message":{"role":"assistant","model":"claude-sonnet-4","usage":{"input":"oops","output":5}}}"#,
            #"{"type":"usage","id":"pi-bad-2","timestamp":"2026-12-19T08:51:00Z","usage":"oops"}"#,
            piAssistantLine(
                id: "pi-2",
                timestamp: "2026-12-19T11:10:00.000Z",
                usage: piUsage(
                    input: 60, cacheRead: 0, cacheWrite: 10, cacheWrite1h: 5,
                    output: 20, reasoning: 5, totalTokens: 90
                )
            ),
        ], to: piSessions.appendingPathComponent("session.jsonl"))

        let batch = try await collector(
            sessionDirectories: [sessions],
            piSessionDirectories: [piSessions]
        ).collect()

        XCTAssertEqual(batch.skippedRecords, 3)
        XCTAssertEqual(batch.daily.count, 1)

        let merged = batch.daily[0]
        XCTAssertEqual(merged.sourceID, "tivano-code")
        XCTAssertEqual(merged.deviceID, "device-a")
        XCTAssertEqual(merged.day, "2026-12-19")
        XCTAssertEqual(merged.modelID, "claude-sonnet-4")
        XCTAssertEqual(merged.rawModelID, "claude-sonnet-4")
        XCTAssertEqual(
            merged.counts,
            TokenCounts(
                input: 480, cacheRead: 130, cacheWrite: 50,
                output: 95, reasoning: 15, cacheWrite1h: 30
            )
        )
        XCTAssertEqual(merged.eventCount, 4)

        XCTAssertEqual(batch.hourly.count, 3)
        XCTAssertTrue(batch.hourly.allSatisfy {
            $0.sourceID == "tivano-code" && $0.deviceID == "device-a"
        })

        let mixed = try hour(batch, "2026-12-19T08:00:00Z")
        XCTAssertEqual(
            mixed.counts,
            TokenCounts(
                input: 380, cacheRead: 120, cacheWrite: 40,
                output: 70, reasoning: 10, cacheWrite1h: 25
            )
        )
        XCTAssertEqual(mixed.eventCount, 2)
        XCTAssertFalse(mixed.reasoningKnown)

        let legacyOnly = try hour(batch, "2026-12-19T10:00:00Z")
        XCTAssertEqual(
            legacyOnly.counts,
            TokenCounts(input: 40, cacheRead: 10, output: 10)
        )
        XCTAssertEqual(legacyOnly.eventCount, 1)
        XCTAssertFalse(legacyOnly.reasoningKnown)

        let piOnly = try hour(batch, "2026-12-19T11:00:00Z")
        XCTAssertEqual(
            piOnly.counts,
            TokenCounts(input: 60, cacheWrite: 10, output: 15, reasoning: 5, cacheWrite1h: 5)
        )
        XCTAssertEqual(piOnly.eventCount, 1)
        XCTAssertTrue(piOnly.reasoningKnown)
    }

    func testDualLaneIncrementalCachePreservesOtherLaneAndClearsStalePiState() async throws {
        let sessions = directory.appendingPathComponent("Tivano/tivano-code/sessions", isDirectory: true)
        let piSessions = directory.appendingPathComponent("Tivano/tivano-code/pi-sessions", isDirectory: true)
        let state = stateDirectory()
        let legacyFile = sessions.appendingPathComponent("legacy.jsonl")
        let piFile = piSessions.appendingPathComponent("session.jsonl")

        try writeJSONL([
            messageLine(
                id: "legacy-1",
                timestamp: "2026-12-19T08:15:00Z",
                origin: ["endpointID": "ep-1", "modelID": "legacy-model", "wireProtocol": "anthropic"],
                usage: ["inputTokens": 100, "outputTokens": 30, "cachedInputTokens": 20]
            ),
        ], to: legacyFile)
        try writeJSONL([
            piSessionLine(timestamp: "2026-12-19T08:00:00.000Z"),
            piModelChangeLine(id: "mc-1", timestamp: "2026-12-19T08:01:00.000Z", modelID: "pi-model"),
            piAssistantLine(
                id: "pi-1",
                timestamp: "2026-12-19T09:30:00.000Z",
                model: "pi-model",
                usage: piUsage(
                    input: 200, cacheRead: 50, cacheWrite: 40, cacheWrite1h: 20,
                    output: 30, reasoning: 10, totalTokens: 320
                )
            ),
        ], to: piFile)

        let subject = collector(
            sessionDirectories: [sessions],
            piSessionDirectories: [piSessions],
            stateDirectory: state
        )
        let legacyStateURL = state.appendingPathComponent("tivano-code.json")
        let piStateURL = state.appendingPathComponent("tivano-code-pi.json")

        // 1. Initial full scan persists one state file per lane.
        let first = try await subject.collect()
        XCTAssertTrue(first.unchangedSourceIDs.isEmpty)
        XCTAssertEqual(first.daily.map(\.modelID), ["legacy-model", "pi-model"])
        XCTAssertEqual(
            try record(first, day: "2026-12-19", modelID: "legacy-model").counts,
            TokenCounts(input: 80, cacheRead: 20, output: 30)
        )
        XCTAssertEqual(
            try record(first, day: "2026-12-19", modelID: "pi-model").counts,
            TokenCounts(
                input: 200, cacheRead: 50, cacheWrite: 40,
                output: 20, reasoning: 10, cacheWrite1h: 20
            )
        )
        try commit(first)
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacyStateURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: piStateURL.path))

        // 2. Unchanged inputs short-circuit without commits.
        let second = try await subject.collect()
        XCTAssertEqual(second.unchangedSourceIDs, ["tivano-code"])
        XCTAssertTrue(second.daily.isEmpty)
        XCTAssertTrue(second.hourly.isEmpty)
        XCTAssertTrue(second.stateCommits.isEmpty)

        // 3. Appending a Pi reply emits both lanes' full merged totals.
        try appendJSONLLine(piAssistantLine(
            id: "pi-2",
            timestamp: "2026-12-19T10:15:00.000Z",
            model: "pi-model",
            usage: piUsage(
                input: 300, cacheRead: 100, cacheWrite: 60, cacheWrite1h: 40,
                output: 50, reasoning: 20, totalTokens: 510
            )
        ), to: piFile)

        let afterPiAppend = try await subject.collect()
        XCTAssertTrue(afterPiAppend.unchangedSourceIDs.isEmpty)
        XCTAssertEqual(afterPiAppend.daily.map(\.modelID), ["legacy-model", "pi-model"])
        XCTAssertEqual(
            try record(afterPiAppend, day: "2026-12-19", modelID: "legacy-model").counts,
            TokenCounts(input: 80, cacheRead: 20, output: 30)
        )
        let piAfterAppend = try record(afterPiAppend, day: "2026-12-19", modelID: "pi-model")
        XCTAssertEqual(
            piAfterAppend.counts,
            TokenCounts(
                input: 500, cacheRead: 150, cacheWrite: 100,
                output: 50, reasoning: 30, cacheWrite1h: 60
            )
        )
        XCTAssertEqual(piAfterAppend.eventCount, 2)
        XCTAssertEqual(afterPiAppend.hourly.count, 3)
        XCTAssertEqual(
            try hour(afterPiAppend, "2026-12-19T08:00:00Z").counts,
            TokenCounts(input: 80, cacheRead: 20, output: 30)
        )
        XCTAssertEqual(try hour(afterPiAppend, "2026-12-19T09:00:00Z").counts.cacheWrite1h, 20)
        XCTAssertEqual(try hour(afterPiAppend, "2026-12-19T10:00:00Z").counts.cacheWrite1h, 40)
        try commit(afterPiAppend)

        // 4. Editing the legacy lane emits all merged totals including cached Pi rows.
        try appendJSONLLine(messageLine(
            id: "legacy-2",
            timestamp: "2026-12-19T11:10:00Z",
            origin: ["endpointID": "ep-1", "modelID": "legacy-model", "wireProtocol": "anthropic"],
            usage: ["inputTokens": 60, "outputTokens": 20, "cachedInputTokens": 10]
        ), to: legacyFile)

        let afterLegacyEdit = try await subject.collect()
        XCTAssertTrue(afterLegacyEdit.unchangedSourceIDs.isEmpty)
        XCTAssertEqual(afterLegacyEdit.daily.map(\.modelID), ["legacy-model", "pi-model"])
        let legacyAfterEdit = try record(afterLegacyEdit, day: "2026-12-19", modelID: "legacy-model")
        XCTAssertEqual(
            legacyAfterEdit.counts,
            TokenCounts(input: 130, cacheRead: 30, output: 50)
        )
        XCTAssertEqual(legacyAfterEdit.eventCount, 2)
        let piAfterLegacyEdit = try record(afterLegacyEdit, day: "2026-12-19", modelID: "pi-model")
        XCTAssertEqual(
            piAfterLegacyEdit.counts,
            TokenCounts(
                input: 500, cacheRead: 150, cacheWrite: 100,
                output: 50, reasoning: 30, cacheWrite1h: 60
            )
        )
        XCTAssertEqual(piAfterLegacyEdit.eventCount, 2)
        XCTAssertEqual(afterLegacyEdit.hourly.count, 4)
        let legacyHour = try hour(afterLegacyEdit, "2026-12-19T11:00:00Z")
        XCTAssertEqual(legacyHour.counts, TokenCounts(input: 50, cacheRead: 10, output: 20))
        XCTAssertFalse(legacyHour.reasoningKnown)
        XCTAssertTrue(try hour(afterLegacyEdit, "2026-12-19T09:00:00Z").reasoningKnown)
        try commit(afterLegacyEdit)

        // 5. Removing pi-sessions/ is not "unchanged": legacy totals emit and stale Pi state clears.
        try FileManager.default.removeItem(at: piSessions)
        let afterPiDeletion = try await subject.collect()
        XCTAssertTrue(afterPiDeletion.unchangedSourceIDs.isEmpty)
        XCTAssertEqual(afterPiDeletion.daily.map(\.modelID), ["legacy-model"])
        let legacyAfterDeletion = try record(afterPiDeletion, day: "2026-12-19", modelID: "legacy-model")
        XCTAssertEqual(
            legacyAfterDeletion.counts,
            TokenCounts(input: 130, cacheRead: 30, output: 50)
        )
        XCTAssertEqual(legacyAfterDeletion.eventCount, 2)
        XCTAssertEqual(afterPiDeletion.hourly.map(\.hourStart), [
            try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-19T08:00:00Z")),
            try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-19T11:00:00Z")),
        ])
        XCTAssertFalse(afterPiDeletion.stateCommits.isEmpty)
        try commit(afterPiDeletion)
        XCTAssertFalse(FileManager.default.fileExists(atPath: piStateURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacyStateURL.path))

        // 6. After the commit the missing lane settles into the unchanged fast path.
        let settled = try await subject.collect()
        XCTAssertEqual(settled.unchangedSourceIDs, ["tivano-code"])
        XCTAssertTrue(settled.daily.isEmpty)
        XCTAssertTrue(settled.hourly.isEmpty)
        XCTAssertTrue(settled.stateCommits.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: piStateURL.path))
    }

    func testDualLaneRemovingLegacyDirectoryEmitsPiOnlyAndClearsStaleLegacyState() async throws {
        let sessions = directory.appendingPathComponent("Tivano/tivano-code/sessions", isDirectory: true)
        let piSessions = directory.appendingPathComponent("Tivano/tivano-code/pi-sessions", isDirectory: true)
        let state = stateDirectory()

        try writeJSONL([
            messageLine(
                id: "legacy-1",
                timestamp: "2026-12-19T08:15:00Z",
                origin: ["endpointID": "ep-1", "modelID": "legacy-model", "wireProtocol": "anthropic"],
                usage: ["inputTokens": 100, "outputTokens": 30, "cachedInputTokens": 20]
            ),
        ], to: sessions.appendingPathComponent("legacy.jsonl"))
        try writeJSONL([
            piSessionLine(timestamp: "2026-12-19T08:00:00.000Z"),
            piModelChangeLine(id: "mc-1", timestamp: "2026-12-19T08:01:00.000Z", modelID: "pi-model"),
            piAssistantLine(
                id: "pi-1",
                timestamp: "2026-12-19T09:30:00.000Z",
                model: "pi-model",
                usage: piUsage(
                    input: 200, cacheRead: 50, cacheWrite: 40, cacheWrite1h: 20,
                    output: 30, reasoning: 10, totalTokens: 320
                )
            ),
        ], to: piSessions.appendingPathComponent("session.jsonl"))

        let subject = collector(
            sessionDirectories: [sessions],
            piSessionDirectories: [piSessions],
            stateDirectory: state
        )
        let legacyStateURL = state.appendingPathComponent("tivano-code.json")
        let piStateURL = state.appendingPathComponent("tivano-code-pi.json")

        let first = try await subject.collect()
        XCTAssertEqual(first.daily.map(\.modelID), ["legacy-model", "pi-model"])
        try commit(first)
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacyStateURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: piStateURL.path))

        try FileManager.default.removeItem(at: sessions)
        let afterDeletion = try await subject.collect()
        XCTAssertTrue(afterDeletion.unchangedSourceIDs.isEmpty)
        XCTAssertEqual(afterDeletion.daily.map(\.modelID), ["pi-model"])
        let piOnly = try record(afterDeletion, day: "2026-12-19", modelID: "pi-model")
        XCTAssertEqual(
            piOnly.counts,
            TokenCounts(
                input: 200, cacheRead: 50, cacheWrite: 40,
                output: 20, reasoning: 10, cacheWrite1h: 20
            )
        )
        XCTAssertEqual(piOnly.eventCount, 1)
        XCTAssertEqual(afterDeletion.hourly.map(\.hourStart), [
            try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-19T09:00:00Z")),
        ])
        let piHour = try hour(afterDeletion, "2026-12-19T09:00:00Z")
        XCTAssertEqual(piHour.counts.cacheWrite1h, 20)
        XCTAssertTrue(piHour.reasoningKnown)
        XCTAssertFalse(afterDeletion.stateCommits.isEmpty)
        try commit(afterDeletion)
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyStateURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: piStateURL.path))

        let settled = try await subject.collect()
        XCTAssertEqual(settled.unchangedSourceIDs, ["tivano-code"])
        XCTAssertTrue(settled.daily.isEmpty)
        XCTAssertTrue(settled.hourly.isEmpty)
        XCTAssertTrue(settled.stateCommits.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyStateURL.path))
    }

    func testPiRootAsRegularFileThrowsInvalidOutputAlongsideValidLegacyRoot() async throws {
        let sessions = directory.appendingPathComponent("Tivano/tivano-code/sessions", isDirectory: true)
        try writeJSONL([
            messageLine(
                id: "legacy-1",
                timestamp: "2026-12-19T08:15:00Z",
                origin: ["modelID": "legacy-model"],
                usage: ["inputTokens": 100, "outputTokens": 30, "cachedInputTokens": 20]
            ),
        ], to: sessions.appendingPathComponent("legacy.jsonl"))

        let piRoot = directory.appendingPathComponent("pi-sessions-not-a-directory", isDirectory: false)
        try Data("not a directory".utf8).write(to: piRoot)

        let subject = collector(
            sessionDirectories: [sessions],
            piSessionDirectories: [piRoot]
        )
        do {
            _ = try await subject.collect()
            XCTFail("Expected CollectorError.invalidOutput when a Pi session root is not a directory")
        } catch CollectorError.invalidOutput {
        } catch {
            XCTFail("Expected CollectorError.invalidOutput, got \(error)")
        }
    }

    func testDefaultPiSessionDirectoriesCoverAllAppVariants() {
        let appSupport = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)
        let expected = ["Tivano", "Tivano Preview", "Tivano Dev"].map { appName in
            appSupport
                .appendingPathComponent(appName, isDirectory: true)
                .appendingPathComponent("tivano-code", isDirectory: true)
                .appendingPathComponent("pi-sessions", isDirectory: true)
        }

        let actual = TivanoCodeCollector.defaultPiSessionDirectories
        XCTAssertEqual(actual.count, 3)
        XCTAssertEqual(
            actual.map(\.standardizedFileURL.path),
            expected.map(\.standardizedFileURL.path)
        )
        for (directory, appName) in zip(actual, ["Tivano", "Tivano Preview", "Tivano Dev"]) {
            XCTAssertEqual(directory.lastPathComponent, "pi-sessions")
            XCTAssertTrue(
                directory.path.hasSuffix("\(appName)/tivano-code/pi-sessions"),
                directory.path
            )
        }
    }

    func testPiStateFileHashesSessionPathsAndReevaluatesFutureRecordsAsClockAdvances() async throws {
        let piSessions = directory.appendingPathComponent("Tivano/tivano-code/pi-sessions", isDirectory: true)
        let state = stateDirectory()
        let file = piSessions.appendingPathComponent("nested-secret/pi-clock-check.jsonl")
        let iso = ISO8601DateFormatter()

        // At T0 = 2026-12-19T10:30:00Z:
        // - pi-next-hour (11:15Z) is within +24h -> daily eligible, hourly pending until 11:00Z
        // - pi-far-future (2026-12-20T12:30:00Z) is >24h ahead -> skipped initially, eligible from 12:30Z on Dec 19
        try writeJSONL([
            piSessionLine(timestamp: "2026-12-19T10:00:00.000Z"),
            piModelChangeLine(id: "mc-1", timestamp: "2026-12-19T10:00:01.000Z", modelID: "claude-sonnet-4"),
            piAssistantLine(
                id: "pi-next-hour",
                timestamp: "2026-12-19T11:15:00.000Z",
                usage: piUsage(
                    input: 200, cacheRead: 20, cacheWrite: 30, cacheWrite1h: 10,
                    output: 50, reasoning: 10, totalTokens: 300
                )
            ),
            piAssistantLine(
                id: "pi-far-future",
                timestamp: "2026-12-20T12:30:00.000Z",
                usage: piUsage(
                    input: 300, cacheRead: 0, cacheWrite: 0,
                    output: 70, reasoning: 20, totalTokens: 370
                )
            ),
        ], to: file)

        // 1. T0 = 10:30Z: pi-next-hour in daily only; pi-far-future skipped; state keys are hashed.
        let t0 = try XCTUnwrap(iso.date(from: "2026-12-19T10:30:00Z"))
        let batch0 = try await collector(piSessionDirectories: [piSessions], stateDirectory: state, now: t0).collect()
        XCTAssertEqual(batch0.skippedRecords, 1)
        XCTAssertEqual(batch0.daily.count, 1)
        XCTAssertEqual(batch0.daily[0].counts.total, 300)
        XCTAssertTrue(batch0.hourly.isEmpty)
        try commit(batch0)

        let stateURL = state.appendingPathComponent("tivano-code-pi.json")
        let stateText = String(decoding: try Data(contentsOf: stateURL), as: UTF8.self)
        XCTAssertFalse(stateText.contains("pi-clock-check.jsonl"))
        XCTAssertFalse(stateText.contains("nested-secret"))

        // 2. T1 = 11:05Z (file untouched): pi-next-hour enters hourly bucket 11:00Z via cached replay.
        let t1 = try XCTUnwrap(iso.date(from: "2026-12-19T11:05:00Z"))
        let batch1 = try await collector(piSessionDirectories: [piSessions], stateDirectory: state, now: t1).collect()
        XCTAssertTrue(batch1.unchangedSourceIDs.isEmpty)
        XCTAssertEqual(batch1.skippedRecords, 1)
        XCTAssertEqual(batch1.daily.count, 1)
        XCTAssertEqual(batch1.hourly.map(\.hourStart), [try XCTUnwrap(iso.date(from: "2026-12-19T11:00:00Z"))])
        XCTAssertEqual(batch1.hourly[0].counts.total, 300)
        XCTAssertTrue(batch1.hourly[0].reasoningKnown)
        try commit(batch1)

        // 3. T2 = 12:35Z on Dec 19 (file untouched): pi-far-future enters +24h daily window via reparse.
        let t2 = try XCTUnwrap(iso.date(from: "2026-12-19T12:35:00Z"))
        let batch2 = try await collector(piSessionDirectories: [piSessions], stateDirectory: state, now: t2).collect()
        XCTAssertTrue(batch2.unchangedSourceIDs.isEmpty)
        XCTAssertEqual(batch2.skippedRecords, 0)
        XCTAssertEqual(batch2.daily.map(\.day), ["2026-12-19", "2026-12-20"])
        XCTAssertEqual(try record(batch2, day: "2026-12-20", modelID: "claude-sonnet-4").counts.total, 370)
        XCTAssertEqual(batch2.hourly.count, 1)
        try commit(batch2)

        // 4. T3 = 2026-12-20T12:05Z (file untouched): pi-far-future enters hourly bucket 12:00Z.
        let t3 = try XCTUnwrap(iso.date(from: "2026-12-20T12:05:00Z"))
        let batch3 = try await collector(piSessionDirectories: [piSessions], stateDirectory: state, now: t3).collect()
        XCTAssertTrue(batch3.unchangedSourceIDs.isEmpty)
        XCTAssertEqual(batch3.skippedRecords, 0)
        XCTAssertEqual(batch3.hourly.count, 2)
        XCTAssertEqual(batch3.hourly.last?.hourStart, try XCTUnwrap(iso.date(from: "2026-12-20T12:00:00Z")))
        XCTAssertEqual(batch3.hourly.last?.counts.total, 370)
        try commit(batch3)

        // 5. T4 = 2026-12-20T12:15Z (file untouched): all events settled -> unchanged fast path resumes.
        let t4 = try XCTUnwrap(iso.date(from: "2026-12-20T12:15:00Z"))
        let batch4 = try await collector(piSessionDirectories: [piSessions], stateDirectory: state, now: t4).collect()
        XCTAssertEqual(batch4.unchangedSourceIDs, ["tivano-code"])
    }
}
