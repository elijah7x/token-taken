import XCTest
import SQLite3
@testable import TokenTakenKit

final class AntigravityCollectorTests: XCTestCase {
    /// Pinned so the 48-hour hourly window is deterministic.
    static let now = ISO8601DateFormatter().date(from: "2026-11-11T06:00:00Z")!
    private let utc = TimeZone(identifier: "UTC")!

    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private enum TestError: Error {
        case sqlite(String)
    }

    /// SQLite copies bound bytes immediately instead of keeping a pointer into a temporary buffer.
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    // MARK: - Protobuf encoding

    private func varint(_ value: UInt64) -> [UInt8] {
        var result: [UInt8] = []
        var remaining = value
        repeat {
            var byte = UInt8(remaining & 0x7F)
            remaining >>= 7
            if remaining != 0 { byte |= 0x80 }
            result.append(byte)
        } while remaining != 0
        return result
    }

    private func field(_ number: Int, varint value: UInt64) -> [UInt8] {
        varint(UInt64(number) << 3) + varint(value)
    }

    private func field(_ number: Int, bytes: [UInt8]) -> [UInt8] {
        varint((UInt64(number) << 3) | 2) + varint(UInt64(bytes.count)) + bytes
    }

    private func field(_ number: Int, text: String) -> [UInt8] {
        field(number, bytes: Array(text.utf8))
    }

    private func fixed64(_ number: Int, value: UInt64) -> [UInt8] {
        var little = value.littleEndian
        return varint((UInt64(number) << 3) | 1) + withUnsafeBytes(of: &little) { Array($0) }
    }

    private func fixed32(_ number: Int, value: UInt32) -> [UInt8] {
        var little = value.littleEndian
        return varint((UInt64(number) << 3) | 5) + withUnsafeBytes(of: &little) { Array($0) }
    }

    private func withProto(_ bytes: [UInt8], _ body: (ProtoMessage) -> Void) {
        bytes.withUnsafeBytes { body(ProtoMessage($0)) }
    }

    /// `{#1: seconds, #2: nanos}`.
    private func timestamp(milliseconds: Int64) -> [UInt8] {
        let seconds = milliseconds / 1_000
        let nanos = (milliseconds % 1_000) * 1_000_000
        return field(1, varint: UInt64(bitPattern: seconds)) + field(2, varint: UInt64(nanos))
    }

    // MARK: - Row encoding

    private struct Row {
        var responseID: String? = nil
        var model: String? = nil
        var label: String? = nil
        var fixedPrompt: UInt64 = 1_132
        var input: UInt64 = 0
        var cacheRead: UInt64 = 0
        /// `chatModel.#3`, the stored total output; never counted.
        var totalOutput: UInt64? = nil
        var output: UInt64 = 0
        var reasoning: UInt64 = 0
        /// `chatModel.#9.#4` explicit per-turn Timestamp in epoch ms.
        var explicit: Int64? = nil
    }

    private func blob(_ row: Row) -> [UInt8] {
        var usage: [UInt8] = []
        if row.fixedPrompt != 0 { usage += field(1, varint: row.fixedPrompt) }
        if row.input != 0 { usage += field(2, varint: row.input) }
        if let totalOutput = row.totalOutput, totalOutput != 0 { usage += field(3, varint: totalOutput) }
        if row.cacheRead != 0 { usage += field(5, varint: row.cacheRead) }
        if row.output != 0 { usage += field(9, varint: row.output) }
        if row.reasoning != 0 { usage += field(10, varint: row.reasoning) }
        if let responseID = row.responseID { usage += field(11, text: responseID) }

        var chat = field(4, bytes: usage)
        if let explicit = row.explicit { chat += field(9, bytes: field(4, bytes: timestamp(milliseconds: explicit))) }
        if let model = row.model { chat += field(19, text: model) }
        if let label = row.label { chat += field(21, text: label) }
        return field(1, bytes: chat)
    }

    private struct Step {
        var milliseconds: Int64
        var responseID: String? = nil
        var index: UInt64? = nil
    }

    // MARK: - Synthetic databases

    private func execute(_ db: OpaquePointer, _ sql: String) throws {
        var message: UnsafeMutablePointer<Int8>?
        guard sqlite3_exec(db, sql, nil, nil, &message) == SQLITE_OK else {
            let error = message.map { String(cString: $0) } ?? "SQLite error"
            sqlite3_free(message)
            throw TestError.sqlite(error)
        }
    }

    private func insertGenerationRows(_ db: OpaquePointer, rows: [[UInt8]], startingAt offset: Int64 = 0) throws {
        var insert: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT INTO gen_metadata VALUES (?1, ?2, 0);", -1, &insert, nil) == SQLITE_OK,
              let insert else { throw TestError.sqlite("Could not prepare insert") }
        defer { sqlite3_finalize(insert) }
        for (index, row) in rows.enumerated() {
            sqlite3_reset(insert)
            sqlite3_bind_int64(insert, 1, offset + Int64(index))
            _ = row.withUnsafeBytes { sqlite3_bind_blob(insert, 2, $0.baseAddress, Int32(row.count), transient) }
            guard sqlite3_step(insert) == SQLITE_DONE else { throw TestError.sqlite("Could not insert row") }
        }
    }

    private func writeDatabase(
        at url: URL,
        rows: [[UInt8]],
        anchor: Int64? = nil,
        steps: [Step] = [],
        includeMetadataTable: Bool = true,
        walMode: Bool = false
    ) throws {
        try? FileManager.default.removeItem(at: url)
        var handle: OpaquePointer?
        guard sqlite3_open(url.path, &handle) == SQLITE_OK, let db = handle else {
            throw TestError.sqlite("Could not create synthetic database")
        }
        defer { sqlite3_close(db) }
        if walMode {
            try execute(db, "PRAGMA journal_mode=WAL;")
        }
        try execute(db, "CREATE TABLE gen_metadata (idx INTEGER, data BLOB, size INTEGER);")
        if includeMetadataTable {
            try execute(db, "CREATE TABLE trajectory_metadata_blob (id TEXT, data BLOB);")
        }
        try execute(db, "CREATE TABLE steps (idx INTEGER, step_type INTEGER, metadata BLOB);")

        try insertGenerationRows(db, rows: rows)

        if let anchor {
            let data = field(2, bytes: timestamp(milliseconds: anchor))
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(
                db, "INSERT INTO trajectory_metadata_blob VALUES ('main', ?1);", -1, &statement, nil
            ) == SQLITE_OK, let statement else { throw TestError.sqlite("Could not prepare metadata insert") }
            defer { sqlite3_finalize(statement) }
            _ = data.withUnsafeBytes { sqlite3_bind_blob(statement, 1, $0.baseAddress, Int32(data.count), transient) }
            guard sqlite3_step(statement) == SQLITE_DONE else { throw TestError.sqlite("Could not insert metadata") }
        }

        for (offset, step) in steps.enumerated() {
            var metadata = field(1, bytes: timestamp(milliseconds: step.milliseconds))
            if let responseID = step.responseID { metadata += field(9, bytes: field(11, text: responseID)) }
            if let index = step.index { metadata += field(20, bytes: field(3, varint: index)) }
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(
                db, "INSERT INTO steps VALUES (?1, 15, ?2);", -1, &statement, nil
            ) == SQLITE_OK, let statement else { throw TestError.sqlite("Could not prepare step insert") }
            sqlite3_bind_int64(statement, 1, Int64(offset))
            _ = metadata.withUnsafeBytes { sqlite3_bind_blob(statement, 2, $0.baseAddress, Int32(metadata.count), transient) }
            guard sqlite3_step(statement) == SQLITE_DONE else { throw TestError.sqlite("Could not insert step") }
            sqlite3_finalize(statement)
        }
    }

    // MARK: - Helpers

    private func milliseconds(_ value: String) -> Int64 {
        Int64(ISO8601DateFormatter().date(from: value)!.timeIntervalSince1970 * 1_000)
    }

    private func makeDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    private func makeHome() throws -> URL {
        let home = directory.appendingPathComponent("home", isDirectory: true)
        try makeDirectory(home)
        return home
    }

    private func cliRoot(_ home: URL) -> URL {
        home.appendingPathComponent(".gemini/antigravity-cli/conversations", isDirectory: true)
    }

    private func extensionRoot(_ home: URL) -> URL {
        home.appendingPathComponent(".gemini/antigravity/conversations", isDirectory: true)
    }

    private func collector(
        home: URL,
        environment: [String: String] = [:],
        timeZone: TimeZone? = nil,
        stateDirectory: URL? = nil
    ) -> AntigravityCollector {
        AntigravityCollector(
            home: home,
            environment: environment,
            deviceID: "device-a",
            timeZone: timeZone ?? utc,
            now: Self.now,
            stateDirectory: stateDirectory
        )
    }

    // MARK: - Tests

    func testCountsNewInputOnlyAndKeepsReasoningSeparate() async throws {
        let home = try makeHome()
        try makeDirectory(cliRoot(home))
        let start = milliseconds("2026-11-10T10:00:00Z")
        try writeDatabase(at: cliRoot(home).appendingPathComponent("conv-a.db"), rows: [
            blob(Row(
                responseID: "resp-1", model: "gemini-4-argon", label: "Gemini 4 Argon",
                fixedPrompt: 1_417, input: 500, cacheRead: 40, totalOutput: 340,
                output: 300, reasoning: 40, explicit: start
            )),
        ])

        let batch = try await collector(home: home).collect()

        XCTAssertEqual(batch.skippedRecords, 0)
        XCTAssertEqual(batch.daily.count, 1)
        let record = try XCTUnwrap(batch.daily.first)
        XCTAssertEqual(record.day, "2026-11-10")
        XCTAssertEqual(record.timeZoneID, utc.identifier)
        XCTAssertEqual(record.sourceID, "antigravity")
        XCTAssertEqual(record.modelID, "gemini-4-argon")
        XCTAssertEqual(record.rawModelID, "gemini-4-argon")
        XCTAssertEqual(record.eventCount, 1)
        XCTAssertEqual(record.counts.input, 500, "usage #1 must not be counted as input, and #2 is already uncached")
        XCTAssertEqual(record.counts.cacheRead, 40)
        XCTAssertEqual(record.counts.cacheWrite, 0)
        XCTAssertEqual(record.counts.output, 300)
        XCTAssertEqual(record.counts.reasoning, 40)
        XCTAssertEqual(record.counts.total, 880)

        XCTAssertEqual(batch.hourly.count, 1)
        let hourly = try XCTUnwrap(batch.hourly.first)
        XCTAssertEqual(hourly.hourStart, Date(timeIntervalSince1970: Double(start) / 1_000))
        XCTAssertEqual(hourly.eventCount, 1)
        XCTAssertEqual(hourly.counts.input, 500)
        XCTAssertTrue(hourly.reasoningKnown)
    }

    func testDeduplicatesResponseIdAcrossClientRoots() async throws {
        let home = try makeHome()
        try makeDirectory(cliRoot(home))
        try makeDirectory(extensionRoot(home))
        let stamp = milliseconds("2026-11-10T10:00:00Z")
        // The CLI database deliberately sorts last by name: the root order decides the winner, not the file name.
        try writeDatabase(at: cliRoot(home).appendingPathComponent("z-conv.db"), rows: [
            blob(Row(responseID: "shared", model: "gemini-4-carbon", input: 100, output: 10, explicit: stamp)),
        ])
        try writeDatabase(at: extensionRoot(home).appendingPathComponent("a-conv.db"), rows: [
            blob(Row(responseID: "shared", model: "gemini-4-carbon", input: 900, output: 90, explicit: stamp)),
            blob(Row(responseID: "ext-only", model: "gemini-4-carbon", input: 50, explicit: stamp)),
        ])

        let batch = try await collector(home: home).collect()

        let record = try XCTUnwrap(batch.daily.first)
        XCTAssertEqual(batch.daily.count, 1)
        XCTAssertEqual(record.counts.input, 150)
        XCTAssertEqual(record.counts.output, 10)
        XCTAssertEqual(record.eventCount, 2)
    }

    func testCountsRowWithoutResponseIdOnce() async throws {
        let home = try makeHome()
        try makeDirectory(cliRoot(home))
        let stamp = milliseconds("2026-11-10T10:00:00Z")
        try writeDatabase(at: cliRoot(home).appendingPathComponent("conv.db"), rows: [
            blob(Row(responseID: nil, model: "gemini-4-argon", input: 70, explicit: stamp)),
            blob(Row(responseID: "  ", model: "gemini-4-argon", input: 30, explicit: stamp)),
        ])

        let batch = try await collector(home: home).collect()

        let record = try XCTUnwrap(batch.daily.first)
        XCTAssertEqual(record.counts.input, 100)
        XCTAssertEqual(record.eventCount, 2)
        XCTAssertEqual(batch.skippedRecords, 0)
    }

    func testModelRecoveredFromSiblingDisplayLabel() async throws {
        let home = try makeHome()
        try makeDirectory(cliRoot(home))
        try writeDatabase(at: cliRoot(home).appendingPathComponent("conv.db"), rows: [
            blob(Row(
                responseID: "resp-1", model: "gemini-4-argon", label: "Gemini 4 Argon",
                input: 10, explicit: milliseconds("2026-11-09T10:00:00Z")
            )),
            blob(Row(
                responseID: "resp-2", model: "gemini-default", label: "Gemini 4 Argon",
                input: 20, explicit: milliseconds("2026-11-10T10:00:00Z")
            )),
        ])

        let batch = try await collector(home: home).collect()

        XCTAssertEqual(batch.daily.map(\.modelID), ["gemini-4-argon", "gemini-4-argon"])
        XCTAssertEqual(batch.daily.map(\.day), ["2026-11-09", "2026-11-10"])
    }

    func testModelFallsBackToSoleModelThenUnknown() async throws {
        let home = try makeHome()
        try makeDirectory(cliRoot(home))
        try writeDatabase(at: cliRoot(home).appendingPathComponent("sole.db"), rows: [
            blob(Row(
                responseID: "resp-1", model: "gemini-4-carbon", label: "Gemini 4 Carbon",
                input: 10, explicit: milliseconds("2026-11-10T10:00:00Z")
            )),
            blob(Row(
                responseID: "resp-2", model: nil, label: nil,
                input: 20, explicit: milliseconds("2026-11-10T10:00:00Z")
            )),
        ])
        try writeDatabase(at: cliRoot(home).appendingPathComponent("routing.db"), rows: [
            blob(Row(
                responseID: "resp-3", model: "gemini-default", label: "Gemini 9.9 Mystery",
                input: 30, explicit: milliseconds("2026-11-08T10:00:00Z")
            )),
        ])

        let batch = try await collector(home: home).collect()

        let carbon = try XCTUnwrap(batch.daily.first { $0.day == "2026-11-10" })
        XCTAssertEqual(carbon.modelID, "gemini-4-carbon")
        XCTAssertEqual(carbon.eventCount, 2)
        let unknown = try XCTUnwrap(batch.daily.first { $0.day == "2026-11-08" })
        XCTAssertEqual(unknown.modelID, "unknown")
    }

    func testTimestampPrecedence() async throws {
        let home = try makeHome()
        try makeDirectory(cliRoot(home))
        let explicit = milliseconds("2026-11-10T03:00:00Z")
        let byResponse = milliseconds("2026-11-09T03:00:00Z")
        let byIndex = milliseconds("2026-11-08T03:00:00Z")
        let anchor = milliseconds("2026-11-07T03:00:00Z")
        let modified = milliseconds("2026-11-06T12:00:00Z")

        try writeDatabase(
            at: cliRoot(home).appendingPathComponent("precedence.db"),
            rows: [
                blob(Row(responseID: "resp-1", model: "gemini-4-argon", input: 10, explicit: explicit)),
                blob(Row(responseID: "resp-2", model: "gemini-4-argon", input: 20)),
                blob(Row(responseID: "resp-3", model: "gemini-4-argon", input: 30)),
                blob(Row(responseID: "resp-4", model: "gemini-4-argon", input: 40)),
            ],
            anchor: anchor,
            steps: [
                Step(milliseconds: byResponse, responseID: "resp-2", index: 99),
                Step(milliseconds: byIndex, responseID: "step-id-3", index: 2),
            ]
        )

        let mtimeURL = cliRoot(home).appendingPathComponent("mtime.db")
        try writeDatabase(at: mtimeURL, rows: [
            blob(Row(responseID: "resp-m", model: "gemini-4-argon", input: 50)),
        ], anchor: nil)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: Double(modified) / 1_000)],
            ofItemAtPath: mtimeURL.path
        )

        let batch = try await collector(home: home).collect()

        XCTAssertEqual(batch.daily.map(\.day), [
            "2026-11-06", "2026-11-07", "2026-11-08", "2026-11-09", "2026-11-10",
        ])
        XCTAssertEqual(batch.daily.map(\.modelID), Array(repeating: "gemini-4-argon", count: 5))
    }

    func testSkipsZeroUsageAndUndecodableRows() async throws {
        let home = try makeHome()
        try makeDirectory(cliRoot(home))
        let stamp = milliseconds("2026-11-10T10:00:00Z")
        try writeDatabase(at: cliRoot(home).appendingPathComponent("conv.db"), rows: [
            // Only the fixed prompt (#1) and a responseId: nothing counted.
            blob(Row(responseID: "zero", model: "gemini-4-argon", input: 0, output: 0, explicit: stamp)),
            // Not a protobuf message at all.
            [0xFF, 0xFF, 0xFF, 0xFF],
            blob(Row(responseID: "resp-1", model: "gemini-4-argon", input: 10, explicit: stamp)),
        ])

        let batch = try await collector(home: home).collect()

        let record = try XCTUnwrap(batch.daily.first)
        XCTAssertEqual(record.eventCount, 1)
        XCTAssertEqual(record.counts.input, 10)
        XCTAssertEqual(batch.skippedRecords, 1)
    }

    func testZeroUsageAloneLeavesNoPartialRead() async throws {
        let home = try makeHome()
        try makeDirectory(cliRoot(home))
        try writeDatabase(at: cliRoot(home).appendingPathComponent("conv.db"), rows: [
            blob(Row(responseID: "zero", model: "gemini-4-argon", explicit: milliseconds("2026-11-10T10:00:00Z"))),
        ])

        let batch = try await collector(home: home).collect()

        XCTAssertTrue(batch.daily.isEmpty)
        XCTAssertTrue(batch.hourly.isEmpty)
        XCTAssertEqual(batch.skippedRecords, 0)
    }

    func testSkipsDatabaseWithoutGenerationTable() async throws {
        let home = try makeHome()
        try makeDirectory(cliRoot(home))
        let url = cliRoot(home).appendingPathComponent("other.db")
        var handle: OpaquePointer?
        guard sqlite3_open(url.path, &handle) == SQLITE_OK, let db = handle else {
            return XCTFail("Could not create synthetic database")
        }
        defer { sqlite3_close(db) }
        try execute(db, "CREATE TABLE unrelated (value TEXT);")

        let batch = try await collector(home: home).collect()

        XCTAssertTrue(batch.daily.isEmpty)
        XCTAssertEqual(batch.skippedRecords, 0)
    }

    func testUnchangedFingerprintSkipsRecollection() async throws {
        let home = try makeHome()
        try makeDirectory(cliRoot(home))
        let stateDirectory = directory.appendingPathComponent("state", isDirectory: true)
        let url = cliRoot(home).appendingPathComponent("conv.db")
        try writeDatabase(at: url, rows: [
            blob(Row(responseID: "resp-1", model: "gemini-4-argon", input: 10, explicit: milliseconds("2026-11-10T10:00:00Z"))),
        ])

        let first = try await collector(home: home, stateDirectory: stateDirectory).collect()
        XCTAssertEqual(first.daily.count, 1)
        XCTAssertFalse(first.stateCommits.isEmpty)
        for commit in first.stateCommits { try commit() }

        let second = try await collector(home: home, stateDirectory: stateDirectory).collect()
        XCTAssertEqual(second.unchangedSourceIDs, ["antigravity"])
        XCTAssertTrue(second.daily.isEmpty)
        XCTAssertTrue(second.hourly.isEmpty)

        // A changed time zone invalidates the state like a rewritten database does.
        let shifted = TimeZone(secondsFromGMT: 8 * 3_600)!
        let third = try await collector(home: home, timeZone: shifted, stateDirectory: stateDirectory).collect()
        XCTAssertTrue(third.unchangedSourceIDs.isEmpty)
        XCTAssertEqual(third.daily.count, 1)

        for commit in third.stateCommits { try commit() }
        try writeDatabase(at: url, rows: [
            blob(Row(responseID: "resp-1", model: "gemini-4-argon", input: 10, explicit: milliseconds("2026-11-10T10:00:00Z"))),
            blob(Row(responseID: "resp-2", model: "gemini-4-argon", input: 20, explicit: milliseconds("2026-11-10T10:00:00Z"))),
        ])
        let fourth = try await collector(home: home, timeZone: shifted, stateDirectory: stateDirectory).collect()
        XCTAssertTrue(fourth.unchangedSourceIDs.isEmpty)
        let record = try XCTUnwrap(fourth.daily.first)
        XCTAssertEqual(record.eventCount, 2)
    }

    func testUnavailableWhenNeitherRootExists() async throws {
        let home = try makeHome()

        do {
            _ = try await collector(home: home).collect()
            XCTFail("Expected sourceUnavailable")
        } catch CollectorError.sourceUnavailable {
            // Expected.
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testHonoursGeminiCliHome() async throws {
        let home = try makeHome()
        let alternate = directory.appendingPathComponent("gemini-home", isDirectory: true)
        let root = alternate.appendingPathComponent("antigravity-cli/conversations", isDirectory: true)
        try makeDirectory(root)
        try writeDatabase(at: root.appendingPathComponent("conv.db"), rows: [
            blob(Row(responseID: "resp-1", model: "gemini-4-argon", input: 10, explicit: milliseconds("2026-11-10T10:00:00Z"))),
        ])

        let batch = try await collector(home: home, environment: ["GEMINI_CLI_HOME": alternate.path]).collect()

        XCTAssertEqual(batch.daily.count, 1)
        XCTAssertEqual(batch.daily.first?.counts.input, 10)
    }

    func testReadsClosedWalDatabaseWithoutSidecars() async throws {
        let home = try makeHome()
        try makeDirectory(cliRoot(home))
        let url = cliRoot(home).appendingPathComponent("closed-wal.db")
        let stamp = milliseconds("2026-11-10T10:00:00Z")
        try writeDatabase(
            at: url,
            rows: [
                blob(Row(
                    responseID: "resp-wal-1", model: "gemini-4-argon",
                    input: 120, cacheRead: 30, output: 80, reasoning: 20, explicit: stamp
                )),
            ],
            walMode: true
        )
        // Apple's SQLite keeps WAL sidecars after close; the client removes them, so the fixture does too.
        for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }

        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path + "-wal"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path + "-shm"))
        let header = try Data(contentsOf: url)
        XCTAssertGreaterThanOrEqual(header.count, 20)
        XCTAssertEqual(header[18], 2)
        XCTAssertEqual(header[19], 2)

        let batch = try await collector(home: home).collect()

        XCTAssertEqual(batch.skippedRecords, 0)
        XCTAssertEqual(batch.daily.count, 1)
        let record = try XCTUnwrap(batch.daily.first)
        XCTAssertEqual(record.eventCount, 1)
        XCTAssertEqual(record.counts.input, 120)
        XCTAssertEqual(record.counts.cacheRead, 30)
        XCTAssertEqual(record.counts.output, 80)
        XCTAssertEqual(record.counts.reasoning, 20)
        XCTAssertEqual(record.counts.total, 250)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path + "-wal"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path + "-shm"))
    }

    func testReadsWalDatabaseWithUncheckpointedWal() async throws {
        let home = try makeHome()
        try makeDirectory(cliRoot(home))
        let staging = directory.appendingPathComponent("staging.db")
        let destination = cliRoot(home).appendingPathComponent("uncheckpointed.db")
        let stamp = milliseconds("2026-11-10T10:00:00Z")

        do {
            var handle: OpaquePointer?
            guard sqlite3_open(staging.path, &handle) == SQLITE_OK, let db = handle else {
                throw TestError.sqlite("Could not create staging WAL database")
            }
            defer { sqlite3_close(db) }
            try execute(db, "PRAGMA journal_mode=WAL;")
            try execute(db, "PRAGMA wal_autocheckpoint=0;")
            try execute(db, "CREATE TABLE gen_metadata (idx INTEGER, data BLOB, size INTEGER);")
            try execute(db, "CREATE TABLE trajectory_metadata_blob (id TEXT, data BLOB);")
            try execute(db, "CREATE TABLE steps (idx INTEGER, step_type INTEGER, metadata BLOB);")
            try insertGenerationRows(db, rows: [
                blob(Row(responseID: "resp-main", model: "gemini-4-argon", input: 100, output: 10, explicit: stamp)),
            ])
            try execute(db, "PRAGMA wal_checkpoint(TRUNCATE);")
            // With autocheckpoint disabled, this row lives only in -wal until checkpointed.
            try insertGenerationRows(db, rows: [
                blob(Row(responseID: "resp-wal", model: "gemini-4-argon", input: 250, output: 40, explicit: stamp)),
            ], startingAt: 1)

            try FileManager.default.copyItem(at: staging, to: destination)
            try FileManager.default.copyItem(
                at: URL(fileURLWithPath: staging.path + "-wal"),
                to: URL(fileURLWithPath: destination.path + "-wal")
            )
        }

        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path + "-wal"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path + "-shm"))

        let batch = try await collector(home: home).collect()

        XCTAssertEqual(batch.skippedRecords, 0)
        XCTAssertEqual(batch.daily.count, 1)
        let record = try XCTUnwrap(batch.daily.first)
        XCTAssertEqual(record.eventCount, 2)
        XCTAssertEqual(record.counts.input, 350)
        XCTAssertEqual(record.counts.output, 50)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path + "-shm"))
    }

    func testUnreadableDatabaseIsPartialReadNotSkipped() async throws {
        let home = try makeHome()
        try makeDirectory(cliRoot(home))
        let corruptURL = cliRoot(home).appendingPathComponent("corrupt.db")
        try Data("not a sqlite database".utf8).write(to: corruptURL)
        let stateDirectory = directory.appendingPathComponent("state", isDirectory: true)

        let batch = try await collector(home: home, stateDirectory: stateDirectory).collect()

        XCTAssertTrue(batch.daily.isEmpty)
        XCTAssertEqual(batch.skippedRecords, 1)
        // No fingerprint is saved, so the next refresh retries the unreadable database.
        XCTAssertTrue(batch.stateCommits.isEmpty)
    }

    func testStateFromBeforeFixIsIgnored() async throws {
        struct LegacyFile: Codable, Sendable {
            var client: String
            var database: FileFingerprint
            var wal: FileFingerprint?
        }
        struct LegacyState: Codable, Sendable {
            var stamp: CollectionStamp
            var files: [LegacyFile]
        }

        let home = try makeHome()
        try makeDirectory(cliRoot(home))
        let stateDirectory = directory.appendingPathComponent("state", isDirectory: true)
        let url = cliRoot(home).appendingPathComponent("conv.db")
        try writeDatabase(
            at: url,
            rows: [
                blob(Row(responseID: "resp-1", model: "gemini-4-argon", input: 42, explicit: milliseconds("2026-11-10T10:00:00Z"))),
            ],
            walMode: true
        )

        let fingerprint = try XCTUnwrap(FileFingerprint(url: url))
        let legacyState = LegacyState(
            stamp: CollectionStamp(formatVersion: 1, timeZone: utc),
            files: [LegacyFile(client: "cli", database: fingerprint, wal: nil)]
        )
        try CollectorStateFile<LegacyState>(directory: stateDirectory, name: "antigravity").save(legacyState)

        let first = try await collector(home: home, stateDirectory: stateDirectory).collect()
        XCTAssertTrue(first.unchangedSourceIDs.isEmpty)
        XCTAssertEqual(first.daily.count, 1)
        XCTAssertEqual(first.daily.first?.counts.input, 42)
        for commit in first.stateCommits { try commit() }

        let second = try await collector(home: home, stateDirectory: stateDirectory).collect()
        XCTAssertEqual(second.unchangedSourceIDs, ["antigravity"])
    }

    func testUnreadableRootBlocksStateCommitAndCountsSkipped() async throws {
        let home = try makeHome()
        let root = cliRoot(home)
        try makeDirectory(root)
        let stateDirectory = directory.appendingPathComponent("state", isDirectory: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: root.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path) }

        let batch = try await collector(home: home, stateDirectory: stateDirectory).collect()

        XCTAssertTrue(batch.daily.isEmpty)
        XCTAssertEqual(batch.skippedRecords, 1)
        XCTAssertTrue(batch.stateCommits.isEmpty)
    }

    func testTokenAdditionClampsAtInt64Max() async throws {
        let home = try makeHome()
        try makeDirectory(cliRoot(home))
        let stamp = milliseconds("2026-11-10T10:00:00Z")
        try writeDatabase(at: cliRoot(home).appendingPathComponent("overflow.db"), rows: [
            blob(Row(responseID: "resp-1", model: "gemini-4-argon", input: UInt64(Int64.max), explicit: stamp)),
            blob(Row(responseID: "resp-2", model: "gemini-4-argon", input: 100, explicit: stamp)),
        ])

        let batch = try await collector(home: home).collect()

        XCTAssertEqual(batch.daily.count, 1)
        XCTAssertEqual(batch.daily.first?.counts.input, Int64.max)
        XCTAssertEqual(batch.hourly.first?.counts.input, Int64.max)
    }

    func testFutureTimestampIsSkipped() async throws {
        let home = try makeHome()
        try makeDirectory(cliRoot(home))
        let future = milliseconds("2026-11-13T00:00:00Z")
        try writeDatabase(at: cliRoot(home).appendingPathComponent("future.db"), rows: [
            blob(Row(responseID: "resp-future", model: "gemini-4-argon", input: 50, explicit: future)),
        ])

        let batch = try await collector(home: home).collect()

        XCTAssertTrue(batch.daily.isEmpty)
        XCTAssertEqual(batch.skippedRecords, 1)
    }

    func testHourlyEmitsHistoryOlderThan48HoursAndExcludesFutureHour() async throws {
        let home = try makeHome()
        try makeDirectory(cliRoot(home))
        // `Self.now` is 2026-11-11T06:00:00Z.
        let oldStamp = milliseconds("2026-11-01T04:15:00Z")
        let currentStamp = milliseconds("2026-11-11T06:00:00Z")
        let futureStamp = milliseconds("2026-11-11T08:00:00Z")
        try writeDatabase(at: cliRoot(home).appendingPathComponent("history.db"), rows: [
            blob(Row(responseID: "resp-old", model: "gemini-4-argon", input: 100, output: 20, explicit: oldStamp)),
            blob(Row(responseID: "resp-curr", model: "gemini-4-argon", input: 200, output: 40, explicit: currentStamp)),
            blob(Row(responseID: "resp-future", model: "gemini-4-argon", input: 300, output: 60, explicit: futureStamp)),
        ])

        let batch = try await collector(home: home).collect()
        let formatter = ISO8601DateFormatter()

        XCTAssertEqual(batch.hourly.map { formatter.string(from: $0.hourStart) }, [
            "2026-11-01T04:00:00Z",
            "2026-11-11T06:00:00Z",
        ])
        XCTAssertEqual(batch.hourly[0].counts, TokenCounts(input: 100, output: 20))
        XCTAssertEqual(batch.hourly[0].eventCount, 1)
        XCTAssertEqual(batch.hourly[1].counts, TokenCounts(input: 200, output: 40))
    }

    func testIncrementalCacheHitAvoidsReopeningUnchangedDatabases() async throws {
        let home = try makeHome()
        let root = cliRoot(home)
        try makeDirectory(root)
        let stateDirectory = directory.appendingPathComponent("state", isDirectory: true)
        let stamp = milliseconds("2026-11-10T10:00:00Z")

        let dbA = root.appendingPathComponent("a.db")
        try writeDatabase(at: dbA, rows: [
            blob(Row(responseID: "resp-a", model: "gemini-4-argon", input: 100, output: 10, explicit: stamp)),
        ])

        // Non-generation database (no `gen_metadata` table) should also be cached as empty.
        let otherDB = root.appendingPathComponent("other.db")
        do {
            var handle: OpaquePointer?
            guard sqlite3_open(otherDB.path, &handle) == SQLITE_OK, let db = handle else {
                return XCTFail("Could not create non-generation database")
            }
            defer { sqlite3_close(db) }
            try execute(db, "CREATE TABLE unrelated (value TEXT);")
        }

        let first = try await collector(home: home, stateDirectory: stateDirectory).collect()
        XCTAssertEqual(first.skippedRecords, 0)
        XCTAssertEqual(first.daily.count, 1)
        XCTAssertEqual(first.daily.first?.counts.input, 100)
        for commit in first.stateCommits { try commit() }

        let fpA = try XCTUnwrap(FileFingerprint(url: dbA))
        let fpOther = try XCTUnwrap(FileFingerprint(url: otherDB))
        // Remove read permission without altering inode/size/mtime: re-opening either file would fail as unreadable.
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: dbA.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: otherDB.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: dbA.path)
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: otherDB.path)
        }
        XCTAssertEqual(FileFingerprint(url: dbA), fpA)
        XCTAssertEqual(FileFingerprint(url: otherDB), fpOther)

        // Add a second database: `a.db` and `other.db` must hit cache without being opened.
        let dbB = root.appendingPathComponent("b.db")
        try writeDatabase(at: dbB, rows: [
            blob(Row(responseID: "resp-b1", model: "gemini-4-argon", input: 200, output: 20, explicit: stamp)),
        ])

        let second = try await collector(home: home, stateDirectory: stateDirectory).collect()
        XCTAssertTrue(second.unchangedSourceIDs.isEmpty)
        XCTAssertEqual(second.skippedRecords, 0)
        XCTAssertEqual(second.daily.count, 1)
        XCTAssertEqual(second.daily.first?.eventCount, 2)
        XCTAssertEqual(second.daily.first?.counts.input, 300)
        XCTAssertEqual(second.daily.first?.counts.output, 30)
        for commit in second.stateCommits { try commit() }

        // Modify `b.db` while `a.db` and `other.db` remain unreadable: cache hit preserves `a.db` data.
        try writeDatabase(at: dbB, rows: [
            blob(Row(responseID: "resp-b1", model: "gemini-4-argon", input: 200, output: 20, explicit: stamp)),
            blob(Row(responseID: "resp-b2", model: "gemini-4-argon", input: 50, output: 5, explicit: stamp)),
        ])
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(60)],
            ofItemAtPath: dbB.path
        )

        let third = try await collector(home: home, stateDirectory: stateDirectory).collect()
        XCTAssertTrue(third.unchangedSourceIDs.isEmpty)
        XCTAssertEqual(third.skippedRecords, 0)
        XCTAssertEqual(third.daily.first?.eventCount, 3)
        XCTAssertEqual(third.daily.first?.counts.input, 350)
        XCTAssertEqual(third.daily.first?.counts.output, 35)
    }

    func testIncrementalAddModifyDeleteMatchesFullScanIncludingCrossRootUnmasking() async throws {
        let home = try makeHome()
        try makeDirectory(cliRoot(home))
        try makeDirectory(extensionRoot(home))
        let stateDirectory = directory.appendingPathComponent("state", isDirectory: true)
        let stamp = milliseconds("2026-11-10T10:00:00Z")

        let cliShadow = cliRoot(home).appendingPathComponent("z-conv.db")
        let extShadowed = extensionRoot(home).appendingPathComponent("a-conv.db")
        try writeDatabase(at: cliShadow, rows: [
            blob(Row(responseID: "shared", model: "gemini-4-carbon", input: 100, output: 10, explicit: stamp)),
            blob(Row(responseID: "cli-only", model: "gemini-4-carbon", input: 50, output: 5, explicit: stamp)),
        ])
        try writeDatabase(at: extShadowed, rows: [
            blob(Row(responseID: "shared", model: "gemini-4-carbon", input: 900, output: 90, explicit: stamp)),
            blob(Row(responseID: "ext-only", model: "gemini-4-carbon", input: 25, output: 2, explicit: stamp)),
        ])

        func assertParity(expectedInput: Int64, file: StaticString = #filePath, line: UInt = #line) async throws {
            let incremental = try await collector(home: home, stateDirectory: stateDirectory).collect()
            XCTAssertTrue(incremental.unchangedSourceIDs.isEmpty, file: file, line: line)
            for commit in incremental.stateCommits { try commit() }
            let full = try await collector(home: home, stateDirectory: nil).collect()
            XCTAssertEqual(incremental.daily, full.daily, file: file, line: line)
            XCTAssertEqual(incremental.hourly, full.hourly, file: file, line: line)
            XCTAssertEqual(incremental.skippedRecords, full.skippedRecords, file: file, line: line)
            XCTAssertEqual(incremental.daily.first?.counts.input, expectedInput, file: file, line: line)
        }

        // Initial cold scan: CLI wins `shared` (100 + 50 + 25 = 175).
        try await assertParity(expectedInput: 175)

        // Add a new CLI database (175 + 40 = 215).
        let cliAdded = cliRoot(home).appendingPathComponent("new-conv.db")
        try writeDatabase(at: cliAdded, rows: [
            blob(Row(responseID: "cli-new", model: "gemini-4-carbon", input: 40, output: 4, explicit: stamp)),
        ])
        try await assertParity(expectedInput: 215)

        // Modify extension database (215 + 35 = 250).
        try writeDatabase(at: extShadowed, rows: [
            blob(Row(responseID: "shared", model: "gemini-4-carbon", input: 900, output: 90, explicit: stamp)),
            blob(Row(responseID: "ext-only", model: "gemini-4-carbon", input: 25, output: 2, explicit: stamp)),
            blob(Row(responseID: "ext-added", model: "gemini-4-carbon", input: 35, output: 3, explicit: stamp)),
        ])
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(60)],
            ofItemAtPath: extShadowed.path
        )
        try await assertParity(expectedInput: 250)

        // Delete CLI shadowing DB: extension's `shared` row (900) is unmasked (900 + 25 + 35 + 40 = 1000).
        try FileManager.default.removeItem(at: cliShadow)
        try await assertParity(expectedInput: 1_000)

        // Subsequent unchanged run takes the fast path.
        let unchanged = try await collector(home: home, stateDirectory: stateDirectory).collect()
        XCTAssertEqual(unchanged.unchangedSourceIDs, ["antigravity"])
    }

    func testAnonymousNullIndexRowsDoNotCollideAcrossClientRoots() async throws {
        let home = try makeHome()
        try makeDirectory(cliRoot(home))
        try makeDirectory(extensionRoot(home))
        let stateDirectory = directory.appendingPathComponent("state", isDirectory: true)
        let stamp = milliseconds("2026-11-10T10:00:00Z")

        func writeNullIndexDB(at url: URL, input: UInt64) throws {
            var handle: OpaquePointer?
            guard sqlite3_open(url.path, &handle) == SQLITE_OK, let db = handle else {
                throw TestError.sqlite("Could not create null-index database")
            }
            defer { sqlite3_close(db) }
            try execute(db, "CREATE TABLE gen_metadata (idx INTEGER, data BLOB, size INTEGER);")
            var insert: OpaquePointer?
            guard sqlite3_prepare_v2(db, "INSERT INTO gen_metadata VALUES (NULL, ?1, 0);", -1, &insert, nil) == SQLITE_OK,
                  let insert else { throw TestError.sqlite("Could not prepare insert") }
            defer { sqlite3_finalize(insert) }
            let row = blob(Row(responseID: nil, model: "gemini-4-argon", input: input, explicit: stamp))
            _ = row.withUnsafeBytes { sqlite3_bind_blob(insert, 1, $0.baseAddress, Int32(row.count), transient) }
            guard sqlite3_step(insert) == SQLITE_DONE else { throw TestError.sqlite("Could not insert null-index row") }
        }

        try writeNullIndexDB(at: cliRoot(home).appendingPathComponent("same.db"), input: 10)
        try writeNullIndexDB(at: extensionRoot(home).appendingPathComponent("same.db"), input: 20)

        let first = try await collector(home: home, stateDirectory: stateDirectory).collect()
        XCTAssertEqual(first.skippedRecords, 0)
        XCTAssertEqual(first.daily.first?.eventCount, 2)
        XCTAssertEqual(first.daily.first?.counts.input, 30)
        for commit in first.stateCommits { try commit() }

        // Add an extra DB to trigger incremental replay of both cached anonymous rows.
        try writeDatabase(at: cliRoot(home).appendingPathComponent("extra.db"), rows: [
            blob(Row(responseID: "extra", model: "gemini-4-argon", input: 5, explicit: stamp)),
        ])
        let second = try await collector(home: home, stateDirectory: stateDirectory).collect()
        XCTAssertEqual(second.daily.first?.eventCount, 3)
        XCTAssertEqual(second.daily.first?.counts.input, 35)
    }

    func testPartialUnreadableDatabaseCommitsHealthyCacheAndRetriesUnreadable() async throws {
        let home = try makeHome()
        let root = cliRoot(home)
        try makeDirectory(root)
        let stateDirectory = directory.appendingPathComponent("state", isDirectory: true)
        let stamp = milliseconds("2026-11-10T10:00:00Z")

        let goodURL = root.appendingPathComponent("good.db")
        let corruptURL = root.appendingPathComponent("corrupt.db")
        try writeDatabase(at: goodURL, rows: [
            blob(Row(responseID: "resp-good", model: "gemini-4-argon", input: 100, explicit: stamp)),
        ])
        try Data("not a sqlite database".utf8).write(to: corruptURL)

        // First run commits the healthy file's cache while skipping the corrupt file.
        let first = try await collector(home: home, stateDirectory: stateDirectory).collect()
        XCTAssertEqual(first.skippedRecords, 1)
        XCTAssertEqual(first.daily.first?.counts.input, 100)
        XCTAssertFalse(first.stateCommits.isEmpty)
        for commit in first.stateCommits { try commit() }

        // Lock `good.db` against opening: subsequent runs must serve it from cache.
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: goodURL.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: goodURL.path) }

        // Second run still retries `corrupt.db` (not unchanged), reuses cached `good.db`, and avoids redundant commit.
        let second = try await collector(home: home, stateDirectory: stateDirectory).collect()
        XCTAssertTrue(second.unchangedSourceIDs.isEmpty)
        XCTAssertEqual(second.skippedRecords, 1)
        XCTAssertEqual(second.daily.first?.counts.input, 100)
        XCTAssertTrue(second.stateCommits.isEmpty)

        // Repair `corrupt.db`: third run reads only the repaired DB and merges with cached `good.db`.
        try writeDatabase(at: corruptURL, rows: [
            blob(Row(responseID: "resp-fixed", model: "gemini-4-argon", input: 200, explicit: stamp)),
        ])
        let third = try await collector(home: home, stateDirectory: stateDirectory).collect()
        XCTAssertTrue(third.unchangedSourceIDs.isEmpty)
        XCTAssertEqual(third.skippedRecords, 0)
        XCTAssertEqual(third.daily.first?.counts.input, 300)
        XCTAssertFalse(third.stateCommits.isEmpty)
        for commit in third.stateCommits { try commit() }

        // Fourth run sees all files cached and returns unchanged.
        let fourth = try await collector(home: home, stateDirectory: stateDirectory).collect()
        XCTAssertEqual(fourth.unchangedSourceIDs, ["antigravity"])
    }

    func testLegacyV2StateIsIgnoredAndUpgradedToV3() async throws {
        struct LegacyFile: Codable, Sendable {
            var client: String
            var database: FileFingerprint
            var wal: FileFingerprint?
        }
        struct LegacyV2State: Codable, Sendable {
            var stamp: CollectionStamp
            var files: [LegacyFile]
        }

        let home = try makeHome()
        try makeDirectory(cliRoot(home))
        let stateDirectory = directory.appendingPathComponent("state", isDirectory: true)
        let url = cliRoot(home).appendingPathComponent("conv.db")
        try writeDatabase(at: url, rows: [
            blob(Row(responseID: "resp-v2", model: "gemini-4-argon", input: 55, explicit: milliseconds("2026-11-10T10:00:00Z"))),
        ])

        let fingerprint = try XCTUnwrap(FileFingerprint(url: url))
        let legacyV2 = LegacyV2State(
            stamp: CollectionStamp(formatVersion: 2, timeZone: utc, sourceIDs: ["antigravity"]),
            files: [LegacyFile(client: "cli", database: fingerprint, wal: nil)]
        )
        try CollectorStateFile<LegacyV2State>(directory: stateDirectory, name: "antigravity").save(legacyV2)

        let first = try await collector(home: home, stateDirectory: stateDirectory).collect()
        XCTAssertTrue(first.unchangedSourceIDs.isEmpty)
        XCTAssertEqual(first.daily.count, 1)
        XCTAssertEqual(first.daily.first?.counts.input, 55)
        XCTAssertFalse(first.stateCommits.isEmpty)
        for commit in first.stateCommits { try commit() }

        let stateURL = stateDirectory.appendingPathComponent("antigravity.json")
        let raw = try Data(contentsOf: stateURL)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: raw) as? [String: Any])
        let savedStamp = try XCTUnwrap(json["stamp"] as? [String: Any])
        XCTAssertEqual(savedStamp["formatVersion"] as? Int, 3)
        let savedFiles = try XCTUnwrap(json["files"] as? [String: Any])
        XCTAssertNotNil(savedFiles["cli/conv.db"])

        let second = try await collector(home: home, stateDirectory: stateDirectory).collect()
        XCTAssertEqual(second.unchangedSourceIDs, ["antigravity"])
    }

    func testExplicitTimestampsSucceedWithoutStepsTable() async throws {
        let home = try makeHome()
        try makeDirectory(cliRoot(home))
        let url = cliRoot(home).appendingPathComponent("no-steps.db")
        let stamp = milliseconds("2026-11-10T10:00:00Z")

        do {
            var handle: OpaquePointer?
            guard sqlite3_open(url.path, &handle) == SQLITE_OK, let db = handle else {
                throw TestError.sqlite("Could not create database without steps table")
            }
            defer { sqlite3_close(db) }
            try execute(db, "CREATE TABLE gen_metadata (idx INTEGER, data BLOB, size INTEGER);")
            try insertGenerationRows(db, rows: [
                blob(Row(responseID: "resp-1", model: "gemini-4-argon", input: 120, output: 30, explicit: stamp)),
                blob(Row(responseID: "resp-2", model: "gemini-4-argon", input: 80, output: 20, explicit: stamp)),
            ])
        }

        let batch = try await collector(home: home).collect()
        XCTAssertEqual(batch.skippedRecords, 0)
        XCTAssertEqual(batch.daily.count, 1)
        XCTAssertEqual(batch.daily.first?.day, "2026-11-10")
        XCTAssertEqual(batch.daily.first?.eventCount, 2)
        XCTAssertEqual(batch.daily.first?.counts.input, 200)
        XCTAssertEqual(batch.daily.first?.counts.output, 50)
        XCTAssertEqual(batch.hourly.count, 1)
        XCTAssertEqual(batch.hourly.first?.counts.input, 200)
    }

    func testNoUsageRowParticipatesInSinglePassSessionModelRecovery() async throws {
        let home = try makeHome()
        try makeDirectory(cliRoot(home))
        let stamp = milliseconds("2026-11-10T10:00:00Z")
        // Chat row with `#19` + `#21` but no `#4` usage block.
        let modelOnlyRow = field(1, bytes: field(19, text: "gemini-4-argon") + field(21, text: "Gemini 4 Argon"))
        try writeDatabase(at: cliRoot(home).appendingPathComponent("conv.db"), rows: [
            modelOnlyRow,
            blob(Row(responseID: "resp-1", model: "gemini-default", label: "Gemini 4 Argon", input: 80, explicit: stamp)),
        ])

        let batch = try await collector(home: home).collect()
        XCTAssertEqual(batch.skippedRecords, 0)
        XCTAssertEqual(batch.daily.count, 1)
        XCTAssertEqual(batch.daily.first?.modelID, "gemini-4-argon")
        XCTAssertEqual(batch.daily.first?.counts.input, 80)
    }

    func testZeroCopyProtobufEdgeCases() async throws {
        // 1. First-occurrence wins for varint, text, and sub-message.
        let duplicateFields = field(2, varint: 100)
            + field(2, varint: 999)
            + field(19, text: "gemini-4-argon")
            + field(19, text: "gemini-4-carbon")
            + field(4, bytes: field(2, varint: 42))
            + field(4, bytes: field(2, varint: 99))
        withProto(duplicateFields) { msg in
            XCTAssertEqual(msg.varint(2), 100)
            XCTAssertEqual(msg.text(19), "gemini-4-argon")
            XCTAssertEqual(msg.message(4)?.varint(2), 42)
        }

        // 2. Invalid UTF-8, whitespace-only, or empty first text field returns nil instead of falling through.
        let invalidFirstText = field(19, bytes: [0xFF, 0xFE]) + field(19, text: "gemini-4-argon")
        withProto(invalidFirstText) { msg in
            XCTAssertNil(msg.text(19))
        }
        let blankFirstText = field(19, text: "   \n\t ") + field(19, text: "gemini-4-argon")
        withProto(blankFirstText) { msg in
            XCTAssertNil(msg.text(19))
        }
        let emptyFirstText = field(19, bytes: []) + field(19, text: "gemini-4-argon")
        withProto(emptyFirstText) { msg in
            XCTAssertNil(msg.text(19))
        }

        // 3. fixed64 (wire 1, +8) and fixed32 (wire 5, +4) are skipped so following fields still decode.
        let withFixed = fixed64(1, value: 0x0102_0304_0506_0708)
            + fixed32(2, value: 0x1122_3344)
            + field(3, varint: 777)
            + field(4, text: "  trimmed-ok  ")
        withProto(withFixed) { msg in
            XCTAssertEqual(msg.varint(3), 777)
            XCTAssertEqual(msg.text(4), "trimmed-ok")
        }

        // 4. Truncated trailing fields preserve earlier fields without crashing.
        let truncatedBytes = field(1, varint: 55) + varint((2 << 3) | 2) + varint(10) + [0x61, 0x62, 0x63]
        withProto(truncatedBytes) { msg in
            XCTAssertEqual(msg.varint(1), 55)
            XCTAssertNil(msg.text(2))
        }
        let truncatedVarint = field(1, text: "kept") + varint(2 << 3) + [0x80, 0x80]
        withProto(truncatedVarint) { msg in
            XCTAssertEqual(msg.text(1), "kept")
            XCTAssertNil(msg.varint(2))
        }
        let truncatedFixed64 = field(1, varint: 88) + varint((2 << 3) | 1) + [1, 2, 3]
        withProto(truncatedFixed64) { msg in
            XCTAssertEqual(msg.varint(1), 88)
        }
        let unsupportedWire = field(1, varint: 99) + varint((2 << 3) | 3) + field(3, varint: 123)
        withProto(unsupportedWire) { msg in
            XCTAssertEqual(msg.varint(1), 99)
            XCTAssertNil(msg.varint(3))
        }

        // 5. Milliseconds decoding checks nanos bounds and overflow.
        let validTs = field(1, varint: 1_700_000_000) + field(2, varint: 500_000_000)
        withProto(validTs) { msg in
            XCTAssertEqual(ProtoMessage.milliseconds(msg), 1_700_000_000_500)
        }
        let badNanos = field(1, varint: 1_700_000_000) + field(2, varint: 1_000_000_000)
        withProto(badNanos) { msg in
            XCTAssertNil(ProtoMessage.milliseconds(msg))
        }
        let overflowSeconds = field(1, varint: UInt64(Int64.max))
        withProto(overflowSeconds) { msg in
            XCTAssertNil(ProtoMessage.milliseconds(msg))
        }

        // 6. End-to-end collector scan with fixed64/fixed32, duplicate usage, invalid-UTF-8 first model,
        // and truncated trailing field.
        let home = try makeHome()
        try makeDirectory(cliRoot(home))
        let stamp = milliseconds("2026-11-10T10:00:00Z")
        let craftedUsage: [UInt8] = fixed64(7, value: 0xDEAD_BEEF)
            + field(2, varint: 123)
            + field(2, varint: 999)
            + fixed32(8, value: 0xCAFE)
            + field(9, varint: 45)
            + field(11, text: "resp-edge")
            + varint((12 << 3) | 2) + varint(50) + [0x01, 0x02] // truncated trailing field in usage
        let craftedChat: [UInt8] = fixed32(3, value: 1)
            + field(4, bytes: craftedUsage)
            + field(9, bytes: field(4, bytes: timestamp(milliseconds: stamp)))
            + field(19, bytes: [0xFF, 0xFE]) // invalid UTF-8 first model wins -> nil -> "unknown"
            + field(19, text: "gemini-4-argon")
            + fixed64(22, value: 2)
            + varint((30 << 3) | 2) + varint(99) + [0x00] // truncated trailing field in chat
        let craftedRow = field(1, bytes: craftedChat)

        try writeDatabase(at: cliRoot(home).appendingPathComponent("edge.db"), rows: [craftedRow])

        let batch = try await collector(home: home).collect()
        XCTAssertEqual(batch.skippedRecords, 0)
        XCTAssertEqual(batch.daily.count, 1)
        let record = try XCTUnwrap(batch.daily.first)
        XCTAssertEqual(record.modelID, "unknown")
        XCTAssertEqual(record.counts.input, 123)
        XCTAssertEqual(record.counts.output, 45)
    }
}
