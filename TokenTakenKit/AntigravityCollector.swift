import Foundation
import OSLog
import SQLite3

/// Antigravity CLI (`~/.gemini/antigravity-cli/conversations/*.db`) and IDE extension
/// (`~/.gemini/antigravity/conversations/*.db`) usage, read natively.
///
/// Each conversation is one SQLite database whose `gen_metadata` rows hold the IDE's `GeneratorMetadata`
/// protobuf. Field numbers were decoded from real databases and cross-checked in
/// `docs/decisions/0009-native-devin-antigravity.md`: `chatModel.#4` is the usage block (`#2` newly processed
/// input, `#5` cache read, `#9` output, `#10` reasoning, `#11` responseId, `#3` stored total output that equals
/// `#9 + #10`), and `chatModel.#19` / `#21` are the response model and display label.
///
/// `usage.#1` is deliberately not counted as input. It is a model-sized constant (nine distinct values over 93
/// conversations), it is mirrored verbatim at `chatModel.#3`, and the client's own per-step transcript sums to
/// `#2` alone, so it is prompt-template mass rather than billed input.
public struct AntigravityCollector: UsageCollector {
    public let sourceIDs = ["antigravity"]

    private static let sourceID = "antigravity"
    // Bump to 3 for per-file cached pre-dedup events keyed by client-relative filename.
    private static let stateFormatVersion = 3
    private static let logger = Logger(subsystem: "io.github.elijah7x.TokenTaken", category: "collection")

    private let roots: [Root]
    private let deviceID: String
    private let timeZone: TimeZone
    private let now: Date
    private let stateFile: CollectorStateFile<SavedState>?

    public init(deviceID: String, stateDirectory: URL? = nil) {
        self.init(
            home: FileManager.default.homeDirectoryForCurrentUser,
            environment: ProcessInfo.processInfo.environment,
            deviceID: deviceID,
            stateDirectory: stateDirectory
        )
    }

    /// Test seam: `home`, `environment` and the clock replace the values the production initializer reads.
    public init(
        home: URL,
        environment: [String: String],
        deviceID: String,
        timeZone: TimeZone = .current,
        now: Date = .now,
        stateDirectory: URL? = nil
    ) {
        let geminiHome = environment["GEMINI_CLI_HOME"].flatMap {
            $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true)
        } ?? home.appendingPathComponent(".gemini", isDirectory: true)
        // The CLI directory is read first so its row wins whenever both clients hold the same response ID.
        roots = [
            Root(client: "cli", directory: geminiHome.appendingPathComponent("antigravity-cli/conversations", isDirectory: true)),
            Root(client: "extension", directory: home.appendingPathComponent(".gemini/antigravity/conversations", isDirectory: true)),
        ]
        self.deviceID = deviceID
        self.timeZone = timeZone
        self.now = now
        self.stateFile = stateDirectory.map { CollectorStateFile(directory: $0, name: AntigravityCollector.sourceID) }
    }

    public func collect() async throws -> CollectionBatch {
        let started = Date.now
        let manager = FileManager.default

        var files: [DatabaseFile] = []
        var available = false
        var unreadableRoots = 0
        for root in roots {
            var isDirectory: ObjCBool = false
            guard manager.fileExists(atPath: root.directory.path, isDirectory: &isDirectory),
                  isDirectory.boolValue else { continue }
            available = true
            do {
                let names = try manager.contentsOfDirectory(atPath: root.directory.path)
                for name in names.sorted() where name.hasSuffix(".db") {
                    files.append(DatabaseFile(client: root.client, url: root.directory.appendingPathComponent(name)))
                }
            } catch {
                unreadableRoots += 1
                Self.logger.error("source=antigravity unreadable_root")
            }
        }
        guard available else { throw CollectorError.sourceUnavailable }

        let stamp = CollectionStamp(formatVersion: Self.stateFormatVersion, timeZone: timeZone, sourceIDs: sourceIDs)
        let saved = stateFile?.load()
        // Fingerprint before the read: a write that lands while reading must trigger a re-collect next time.
        let beforeFingerprints: [SnapshotFingerprint?] = stateFile != nil
            ? files.map { Self.fingerprint(for: $0) }
            : Array(repeating: nil, count: files.count)

        if stateFile != nil, unreadableRoots == 0, !files.isEmpty,
           let saved, saved.stamp == stamp, saved.files.count == files.count,
           zip(files, beforeFingerprints).allSatisfy({ file, fingerprint in
               guard let fingerprint, let cached = saved.files[file.cacheKey] else { return false }
               return cached.database == fingerprint.database && cached.wal == fingerprint.wal
           }) {
            log(mode: "unchanged", parsed: 0, cached: files.count, since: started)
            return CollectionBatch(unchangedSourceIDs: Set(sourceIDs))
        }

        let previousFiles = (saved?.stamp == stamp) ? (saved?.files ?? [:]) : [:]
        var nextFiles: [String: CachedFile] = [:]
        if stateFile != nil {
            nextFiles.reserveCapacity(files.count)
        }

        var temporaryDirectory: URL?
        defer {
            if let temporaryDirectory {
                try? manager.removeItem(at: temporaryDirectory)
            }
        }

        var aggregator = Aggregator(deviceID: deviceID, timeZone: timeZone, now: now)
        for _ in 0..<unreadableRoots {
            aggregator.skipUnreadableDatabase()
        }
        var unreadableDatabases = 0
        var parsedCount = 0
        var cachedCount = 0

        for (file, before) in zip(files, beforeFingerprints) {
            let key = file.cacheKey
            if let before, let cached = previousFiles[key],
               cached.database == before.database, cached.wal == before.wal {
                nextFiles[key] = cached
                cachedCount += 1
                aggregator.record(cached)
                continue
            }

            let tempDir: URL
            if let existing = temporaryDirectory {
                tempDir = existing
            } else {
                let created = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try manager.createDirectory(at: created, withIntermediateDirectories: true)
                temporaryDirectory = created
                tempDir = created
            }

            let parsed: ParsedDatabase
            do {
                parsed = try autoreleasepool {
                    try parseDatabase(file, temporaryDirectory: tempDir)
                }
            } catch {
                // A database that cannot be read is a partial read; count it so hourly coverage stays unknown.
                aggregator.skipUnreadableDatabase()
                unreadableDatabases += 1
                Self.logger.error("source=antigravity unreadable_database")
                continue
            }

            parsedCount += 1
            aggregator.record(models: parsed.models, events: parsed.events, parseSkipped: parsed.parseSkipped)

            // Only cache this file if its fingerprint did not change during the read; a mid-scan mutation omits
            // just this active file instead of discarding every other cached conversation.
            if stateFile != nil, let before, let after = Self.fingerprint(for: file), after == before {
                nextFiles[key] = CachedFile(
                    database: before.database,
                    wal: before.wal,
                    models: parsed.models,
                    events: parsed.events,
                    parseSkipped: parsed.parseSkipped
                )
            }
        }

        var batch = aggregator.batch()
        if let stateFile, unreadableRoots == 0,
           unreadableDatabases == 0 || (!nextFiles.isEmpty && nextFiles != previousFiles) {
            let updated = SavedState(stamp: stamp, files: nextFiles)
            batch.stateCommits = [{ try stateFile.save(updated) }]
        }

        let discoveredKeys = Set(files.map(\.cacheKey))
        let hadDeleted = previousFiles.keys.contains { !discoveredKeys.contains($0) }
        let mode = cachedCount > 0 && (parsedCount > 0 || hadDeleted) ? "incremental" : "full"
        log(mode: mode, parsed: parsedCount, cached: cachedCount, since: started)
        return batch
    }

    private func log(mode: String, parsed: Int, cached: Int, since started: Date) {
        let duration = Int((Date.now.timeIntervalSince(started) * 1_000).rounded())
        Self.logger.info(
            "source=antigravity mode=\(mode, privacy: .public) parsed=\(parsed, privacy: .public) cached=\(cached, privacy: .public) duration_ms=\(duration, privacy: .public)"
        )
    }

    // MARK: - Reading one conversation

    private func parseDatabase(_ file: DatabaseFile, temporaryDirectory: URL) throws -> ParsedDatabase {
        let stem = file.url.deletingPathExtension().lastPathComponent
        return try SQLiteSnapshotReader.withReadableDatabase(
            at: file.url, temporaryDirectory: temporaryDirectory
        ) { db -> ParsedDatabase in
            guard try SQLiteSnapshotReader.tableExists(db, "gen_metadata") else {
                // No `gen_metadata` table: not an Antigravity generation database.
                Self.logger.info("source=antigravity skipped_database")
                return ParsedDatabase(models: [], events: [], parseSkipped: 0)
            }

            let statement = try SQLiteSnapshotReader.prepare(db, "SELECT idx, data FROM gen_metadata ORDER BY idx;")
            defer { sqlite3_finalize(statement) }

            var sessionModels = SessionModels()
            var pendingRows: [PendingRow] = []
            var parseSkipped = 0
            var localAnonymous = 0

            while true {
                let result = sqlite3_step(statement)
                guard result != SQLITE_DONE else { break }
                guard result == SQLITE_ROW else { throw SQLiteSnapshotReader.lastError(db) }
                let index: Int64? = sqlite3_column_type(statement, 0) == SQLITE_NULL
                    ? nil
                    : sqlite3_column_int64(statement, 0)
                guard let dataBuffer = Self.blobBuffer(statement, 1) else { continue }

                guard let chat = ProtoMessage(dataBuffer).message(1) else {
                    parseSkipped += 1
                    continue
                }

                var usageSlice: UnsafeRawBufferPointer?
                var timingSlice: UnsafeRawBufferPointer?
                var modelSlice: UnsafeRawBufferPointer?
                var labelSlice: UnsafeRawBufferPointer?
                chat.forEachField { fieldNumber, value in
                    guard case .bytes(let slice) = value else { return true }
                    switch fieldNumber {
                    case 4 where usageSlice == nil: usageSlice = slice
                    case 9 where timingSlice == nil: timingSlice = slice
                    case 19 where modelSlice == nil: modelSlice = slice
                    case 21 where labelSlice == nil: labelSlice = slice
                    default: break
                    }
                    return usageSlice == nil || timingSlice == nil || modelSlice == nil || labelSlice == nil
                }

                let responseModel = modelSlice.flatMap(ProtoMessage.decodeText)
                let displayLabel = labelSlice.flatMap(ProtoMessage.decodeText)
                // Every decodable chat row participates in session model recovery, even with no or zero usage.
                sessionModels.observe(model: responseModel, label: displayLabel)

                // A generation without a usage block records no usage; it is not an undecodable row.
                guard let usageSlice else { continue }

                var inputRaw: UInt64?
                var cacheReadRaw: UInt64?
                var outputRaw: UInt64?
                var reasoningRaw: UInt64?
                var responseIDSlice: UnsafeRawBufferPointer?
                // `usage.#1` is deliberately never read here: see the type's documentation.
                ProtoMessage(usageSlice).forEachField { fieldNumber, value in
                    switch (fieldNumber, value) {
                    case (2, .varint(let v)) where inputRaw == nil: inputRaw = v
                    case (5, .varint(let v)) where cacheReadRaw == nil: cacheReadRaw = v
                    case (9, .varint(let v)) where outputRaw == nil: outputRaw = v
                    case (10, .varint(let v)) where reasoningRaw == nil: reasoningRaw = v
                    case (11, .bytes(let s)) where responseIDSlice == nil: responseIDSlice = s
                    default: break
                    }
                    return inputRaw == nil || cacheReadRaw == nil || outputRaw == nil
                        || reasoningRaw == nil || responseIDSlice == nil
                }

                let counts = TokenCounts(
                    input: Self.count(inputRaw),
                    cacheRead: Self.count(cacheReadRaw),
                    cacheWrite: 0,
                    output: Self.count(outputRaw),
                    reasoning: Self.count(reasoningRaw)
                )
                guard counts.input > 0 || counts.cacheRead > 0 || counts.cacheWrite > 0
                    || counts.output > 0 || counts.reasoning > 0 else { continue }

                let responseID = responseIDSlice.flatMap(ProtoMessage.decodeText)
                let identity: String
                if let responseID {
                    identity = responseID
                } else if let index {
                    identity = "\(stem):\(index)"
                } else {
                    localAnonymous += 1
                    identity = "\(file.client):\(stem):row-\(localAnonymous)"
                }

                // `chatModel.#9.#4` explicit Timestamp; `#9.#10` is not used (unconfirmed layout).
                let explicitTimestamp: Int64? = timingSlice
                    .flatMap { ProtoMessage($0).message(4) }
                    .flatMap(ProtoMessage.milliseconds)
                    .flatMap { $0 > 0 ? $0 : nil }

                pendingRows.append(PendingRow(
                    identity: identity,
                    responseID: responseID,
                    index: index,
                    explicitTimestamp: explicitTimestamp,
                    responseModel: responseModel,
                    displayLabel: displayLabel,
                    counts: counts
                ))
            }

            let needsSteps = pendingRows.contains { $0.explicitTimestamp == nil }
            let steps = needsSteps ? try stepTimestamps(db) : StepTimestamps()

            var resolvedTimestamps = [Int64?](repeating: nil, count: pendingRows.count)
            var needsSessionStamp = false
            for (i, row) in pendingRows.enumerated() {
                if let explicit = row.explicitTimestamp {
                    resolvedTimestamps[i] = explicit
                } else if let responseID = row.responseID, let stamp = steps.byResponse[responseID] {
                    resolvedTimestamps[i] = stamp
                } else if let index = row.index, let stamp = steps.byIndex[index] {
                    resolvedTimestamps[i] = stamp
                } else {
                    needsSessionStamp = true
                }
            }

            let sessionStamp: Int64
            if needsSessionStamp {
                // The session created-at dates the conversation as a whole; an unreadable mtime degrades to `now`,
                // which is the only stamp left when neither decodes.
                sessionStamp = sessionCreated(at: db) ?? Self.modifiedMilliseconds(file.url)
                    ?? Int64((now.timeIntervalSince1970 * 1_000).rounded())
            } else {
                sessionStamp = 0
            }

            let soleModel = sessionModels.sole
            var models: [String] = []
            var modelIndices: [String: Int32] = [:]
            var events: [CachedEvent] = []
            events.reserveCapacity(pendingRows.count)

            for (i, row) in pendingRows.enumerated() {
                let timestamp: Int64
                if let resolved = resolvedTimestamps[i] {
                    timestamp = resolved
                } else if sessionStamp > 0 {
                    timestamp = sessionStamp
                } else {
                    parseSkipped += 1
                    continue
                }

                let model = sessionModels.resolve(
                    responseModel: row.responseModel,
                    label: row.displayLabel,
                    sole: soleModel
                )
                let modelIndex: Int32
                if let existing = modelIndices[model] {
                    modelIndex = existing
                } else {
                    modelIndex = Int32(models.count)
                    models.append(model)
                    modelIndices[model] = modelIndex
                }
                events.append(CachedEvent(
                    identity: row.identity,
                    timestampMs: timestamp,
                    modelIndex: modelIndex,
                    counts: row.counts
                ))
            }

            return ParsedDatabase(models: models, events: events, parseSkipped: parseSkipped)
        }
    }

    /// `trajectory_metadata_blob` row `id='main'`, field `#2`, as epoch ms. Older databases have a single row and
    /// no `id` column, so an unfiltered read is the fallback.
    private func sessionCreated(at db: OpaquePointer) -> Int64? {
        let queries = [
            "SELECT data FROM trajectory_metadata_blob WHERE id = 'main' LIMIT 1;",
            "SELECT data FROM trajectory_metadata_blob LIMIT 1;",
        ]
        for query in queries {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK, let statement else { continue }
            defer { sqlite3_finalize(statement) }
            guard sqlite3_step(statement) == SQLITE_ROW,
                  let blob = Self.blobBuffer(statement, 0),
                  let created = ProtoMessage(blob).message(2).flatMap(ProtoMessage.milliseconds),
                  created > 0 else { continue }
            return created
        }
        return nil
    }

    /// Per-turn timestamps from `steps` (`step_type = 15`): `metadata.#1` is the Timestamp, `#9.#11` the
    /// responseId and `#20.#3` the generation index. The 24-character step id rarely equals the 20-character
    /// usage id on current builds, so the index join carries most rows; an exact-match-only id join can miss
    /// but never mis-date.
    private func stepTimestamps(_ db: OpaquePointer) throws -> StepTimestamps {
        var stamps = StepTimestamps()
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(
            db, "SELECT metadata FROM steps WHERE step_type = 15 AND metadata IS NOT NULL;", -1, &statement, nil
        ) == SQLITE_OK, let statement else { return stamps }
        defer { sqlite3_finalize(statement) }
        while true {
            let result = sqlite3_step(statement)
            guard result != SQLITE_DONE else { break }
            guard result == SQLITE_ROW else { throw SQLiteSnapshotReader.lastError(db) }
            guard let blob = Self.blobBuffer(statement, 0) else { continue }
            var timestampSlice: UnsafeRawBufferPointer?
            var responseSlice: UnsafeRawBufferPointer?
            var indexSlice: UnsafeRawBufferPointer?
            ProtoMessage(blob).forEachField { fieldNumber, value in
                guard case .bytes(let slice) = value else { return true }
                switch fieldNumber {
                case 1 where timestampSlice == nil: timestampSlice = slice
                case 9 where responseSlice == nil: responseSlice = slice
                case 20 where indexSlice == nil: indexSlice = slice
                default: break
                }
                return timestampSlice == nil || responseSlice == nil || indexSlice == nil
            }
            guard let timestampSlice,
                  let stamp = ProtoMessage.milliseconds(ProtoMessage(timestampSlice)),
                  stamp > 0 else { continue }
            if let responseSlice, let response = ProtoMessage(responseSlice).text(11) {
                stamps.byResponse[response] = stamp
            }
            if let indexSlice, let index = ProtoMessage(indexSlice).varint(3) {
                stamps.byIndex[Int64(bitPattern: index)] = stamp
            }
        }
        return stamps
    }

    /// Non-owning view into SQLite's current row blob; valid only until the next `sqlite3_step`/`finalize`.
    private static func blobBuffer(_ statement: OpaquePointer, _ index: Int32) -> UnsafeRawBufferPointer? {
        guard sqlite3_column_type(statement, index) != SQLITE_NULL,
              let bytes = sqlite3_column_blob(statement, index) else { return nil }
        let count = Int(sqlite3_column_bytes(statement, index))
        guard count > 0 else { return nil }
        return UnsafeRawBufferPointer(start: bytes, count: count)
    }

    private static func modifiedMilliseconds(_ url: URL) -> Int64? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let modified = attributes[.modificationDate] as? Date else { return nil }
        return Int64((modified.timeIntervalSince1970 * 1_000).rounded())
    }

    private static func count(_ value: UInt64?) -> Int64 {
        guard let value else { return 0 }
        return value >= UInt64(Int64.max) ? Int64.max : Int64(value)
    }

    private static func isRoutingLabel(_ model: String) -> Bool {
        model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "gemini-default"
    }

    // MARK: - State

    private struct SavedState: Codable, Hashable, Sendable {
        var stamp: CollectionStamp
        var files: [String: CachedFile]
    }

    /// Path-free per-file cache entry: `.db` and `-wal` fingerprints plus pre-dedup, pre-now-filter events.
    private struct CachedFile: Codable, Hashable, Sendable {
        var database: FileFingerprint
        var wal: FileFingerprint?
        var models: [String]
        var events: [CachedEvent]
        var parseSkipped: Int
    }

    private struct CachedEvent: Codable, Hashable, Sendable {
        var identity: String
        var timestampMs: Int64
        var modelIndex: Int32
        var counts: TokenCounts
    }

    private struct SnapshotFingerprint: Equatable {
        let database: FileFingerprint
        let wal: FileFingerprint?
    }

    private static func fingerprint(for file: DatabaseFile) -> SnapshotFingerprint? {
        guard let database = FileFingerprint(url: file.url) else { return nil }
        return SnapshotFingerprint(database: database, wal: FileFingerprint(url: file.walURL))
    }

    private struct Root {
        let client: String
        let directory: URL
    }

    private struct DatabaseFile {
        let client: String
        let url: URL

        var walURL: URL { URL(fileURLWithPath: url.path + "-wal") }
        var cacheKey: String { "\(client)/\(url.lastPathComponent)" }
    }

    private struct ParsedDatabase {
        let models: [String]
        let events: [CachedEvent]
        let parseSkipped: Int
    }

    private struct PendingRow {
        let identity: String
        let responseID: String?
        let index: Int64?
        let explicitTimestamp: Int64?
        let responseModel: String?
        let displayLabel: String?
        let counts: TokenCounts
    }

    private struct StepTimestamps {
        var byResponse: [String: Int64] = [:]
        var byIndex: [Int64: Int64] = [:]
    }

    /// Incremental model attribution recovered from the whole conversation, for rows whose own `#19` is missing or
    /// is the `gemini-default` routing label. The display label is only a join key inside one file; the value
    /// returned is always a `#19` seen in that same file.
    private struct SessionModels {
        private(set) var byDisplay: [String: String] = [:]
        private var ambiguous: Set<String> = []
        private var distinct: Set<String> = []
        private var unresolvedLabels: Set<String> = []

        mutating func observe(model: String?, label: String?) {
            guard let model, !AntigravityCollector.isRoutingLabel(model) else {
                if let label { unresolvedLabels.insert(label) }
                return
            }
            distinct.insert(model)
            guard let label, !ambiguous.contains(label) else { return }
            if let existing = byDisplay[label] {
                if existing != model, !Self.sameAlias(existing, model) {
                    byDisplay[label] = nil
                    ambiguous.insert(label)
                }
            } else {
                byDisplay[label] = model
            }
        }

        /// One model for the file also requires every unidentified label to be resolved by another row: a model
        /// switch the file never names must not inherit this id.
        var sole: String? {
            distinct.count == 1 && unresolvedLabels.allSatisfy { byDisplay[$0] != nil } ? distinct.first : nil
        }

        func resolve(responseModel: String?, label: String?, sole: String?) -> String {
            if let responseModel, !AntigravityCollector.isRoutingLabel(responseModel) {
                return Self.normalized(responseModel)
            }
            if let label, let sibling = byDisplay[label] {
                return Self.normalized(sibling)
            }
            if let sole {
                return Self.normalized(sole)
            }
            return "unknown"
        }

        /// Raw ids are kept lowercase and unaliased; the price table resolves aliases.
        private static func normalized(_ model: String) -> String {
            let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return trimmed.isEmpty ? "unknown" : trimmed
        }

        /// Antigravity writes `gemini-pro-default` and `gemini-pro-agent` under one display label for the same
        /// priced model, which is not a real ambiguity. Any other disagreement drops the label.
        private static func sameAlias(_ first: String, _ second: String) -> Bool {
            let lhs = first.lowercased()
            let rhs = second.lowercased()
            return (lhs == "gemini-pro-default" && rhs == "gemini-pro-agent")
                || (lhs == "gemini-pro-agent" && rhs == "gemini-pro-default")
        }
    }

    // MARK: - Aggregation

    private struct Aggregator {
        let deviceID: String
        let timeZone: TimeZone
        let calendar: Calendar
        let currentHour: Date
        let maxDate: Date

        var daily: [Key: UsageRecord] = [:]
        var hourly: [Date: HourlyUsage] = [:]
        var skipped = 0
        private var seen: Set<String> = []
        private var dayByHour: [Date: String] = [:]

        init(deviceID: String, timeZone: TimeZone, now: Date) {
            self.deviceID = deviceID
            self.timeZone = timeZone
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            self.calendar = calendar
            let currentHour = calendar.dateInterval(of: .hour, for: now)?.start ?? now
            self.currentHour = currentHour
            maxDate = now.addingTimeInterval(86_400)
        }

        mutating func skipUnreadableDatabase() {
            skipped += 1
        }

        mutating func record(_ cached: CachedFile) {
            record(models: cached.models, events: cached.events, parseSkipped: cached.parseSkipped)
        }

        mutating func record(models: [String], events: [CachedEvent], parseSkipped: Int) {
            skipped += parseSkipped
            for event in events {
                let date = Date(timeIntervalSince1970: Double(event.timestampMs) / 1_000)
                guard date <= maxDate,
                      let hour = calendar.dateInterval(of: .hour, for: date)?.start else {
                    skipped += 1
                    continue
                }
                // Deduplicate across every database of this run (CLI first): a conversation copied between the two
                // client stores must be counted once.
                guard seen.insert(event.identity).inserted else { continue }

                let modelIndex = Int(event.modelIndex)
                let model = models.indices.contains(modelIndex) ? models[modelIndex] : "unknown"
                let day: String
                if let cachedDay = dayByHour[hour] {
                    day = cachedDay
                } else {
                    let formatted = Self.dayString(from: date, calendar: calendar)
                    dayByHour[hour] = formatted
                    day = formatted
                }
                let key = Key(day: day, modelID: model)
                var record = daily[key] ?? UsageRecord(
                    day: day, timeZoneID: timeZone.identifier, deviceID: deviceID,
                    sourceID: AntigravityCollector.sourceID, modelID: model, rawModelID: model, counts: .zero
                )
                record.counts = Self.clampedAdd(record.counts, event.counts)
                record.eventCount += 1
                daily[key] = record

                guard hour <= currentHour else { continue }
                var hourlyRow = hourly[hour] ?? HourlyUsage(
                    hourStart: hour, deviceID: deviceID, sourceID: AntigravityCollector.sourceID,
                    counts: .zero, eventCount: 0, reasoningKnown: true
                )
                hourlyRow.counts = Self.clampedAdd(hourlyRow.counts, event.counts)
                hourlyRow.eventCount += 1
                hourly[hour] = hourlyRow
            }
        }

        private static func dayString(from date: Date, calendar: Calendar) -> String {
            let parts = calendar.dateComponents([.year, .month, .day], from: date)
            return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
        }

        private static func clampedAdd(_ lhs: Int64, _ rhs: Int64) -> Int64 {
            let (sum, overflow) = lhs.addingReportingOverflow(rhs)
            return overflow ? Int64.max : sum
        }

        private static func clampedAdd(_ lhs: TokenCounts, _ rhs: TokenCounts) -> TokenCounts {
            TokenCounts(
                input: clampedAdd(lhs.input, rhs.input),
                cacheRead: clampedAdd(lhs.cacheRead, rhs.cacheRead),
                cacheWrite: clampedAdd(lhs.cacheWrite, rhs.cacheWrite),
                output: clampedAdd(lhs.output, rhs.output),
                reasoning: clampedAdd(lhs.reasoning, rhs.reasoning),
                uncategorized: clampedAdd(lhs.uncategorized, rhs.uncategorized),
                cacheWrite1h: clampedAdd(lhs.cacheWrite1h, rhs.cacheWrite1h)
            )
        }

        func batch() -> CollectionBatch {
            CollectionBatch(
                daily: daily.values.sorted {
                    if $0.day != $1.day { return $0.day < $1.day }
                    return $0.modelID < $1.modelID
                },
                hourly: hourly.values.sorted { $0.hourStart < $1.hourStart },
                skippedRecords: skipped
            )
        }

        struct Key: Hashable {
            let day: String
            let modelID: String
        }
    }
}

/// Zero-copy protobuf wire reader over `UnsafeRawBufferPointer`: varint and length-delimited values are scanned
/// in place without copying sub-messages, fixed32/fixed64 fields are skipped, and a malformed buffer ends the scan
/// cleanly while preserving earlier fields.
struct ProtoMessage {
    let buffer: UnsafeRawBufferPointer

    enum WireValue {
        case varint(UInt64)
        case bytes(UnsafeRawBufferPointer)
    }

    init(_ buffer: UnsafeRawBufferPointer) {
        self.buffer = buffer
    }

    /// Scans wire fields in order and invokes `body(fieldNumber, value)` for varint (0) and length-delimited (2)
    /// fields. Returning `false` stops scanning early; malformed data stops cleanly without discarding earlier fields.
    @inline(__always)
    func forEachField(_ body: (Int, WireValue) -> Bool) {
        let count = buffer.count
        guard count > 0, let base = buffer.baseAddress else { return }
        var position = 0
        while position < count {
            guard let tag = Self.readVarint(base: base, count: count, position: &position) else { return }
            let rawNumber = tag >> 3
            // Protobuf's field numbers stop at 2^29 - 1; anything above is a malformed tag, not a field.
            guard rawNumber > 0, rawNumber <= 536_870_911 else { return }
            let number = Int(rawNumber)
            let wire = Int(tag & 0x07)
            switch wire {
            case 0:
                guard let value = Self.readVarint(base: base, count: count, position: &position) else { return }
                if !body(number, .varint(value)) { return }
            case 2:
                guard let length = Self.readVarint(base: base, count: count, position: &position),
                      length <= UInt64(count - position) else {
                    return
                }
                let byteLength = Int(length)
                let slice = UnsafeRawBufferPointer(start: base.advanced(by: position), count: byteLength)
                position += byteLength
                if !body(number, .bytes(slice)) { return }
            case 1:
                guard count - position >= 8 else { return }
                position += 8
            case 5:
                guard count - position >= 4 else { return }
                position += 4
            default:
                return
            }
        }
    }

    func varint(_ number: Int) -> UInt64? {
        var found: UInt64?
        forEachField { fieldNumber, value in
            if fieldNumber == number, case .varint(let v) = value {
                found = v
                return false
            }
            return true
        }
        return found
    }

    func message(_ number: Int) -> ProtoMessage? {
        var found: ProtoMessage?
        forEachField { fieldNumber, value in
            if fieldNumber == number, case .bytes(let slice) = value {
                found = ProtoMessage(slice)
                return false
            }
            return true
        }
        return found
    }

    /// Length-delimited field as trimmed UTF-8; empty or invalid values are absent (first occurrence wins).
    func text(_ number: Int) -> String? {
        var firstSlice: UnsafeRawBufferPointer?
        forEachField { fieldNumber, value in
            if fieldNumber == number, case .bytes(let slice) = value {
                firstSlice = slice
                return false
            }
            return true
        }
        return firstSlice.flatMap(Self.decodeText)
    }

    static func decodeText(_ slice: UnsafeRawBufferPointer) -> String? {
        guard !slice.isEmpty,
              let value = String(bytes: slice, encoding: .utf8) else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// `{#1: seconds, #2: nanos}` as epoch milliseconds.
    static func milliseconds(_ message: ProtoMessage) -> Int64? {
        var seconds: UInt64?
        var nanos: UInt64?
        message.forEachField { fieldNumber, value in
            guard case .varint(let v) = value else { return true }
            if fieldNumber == 1, seconds == nil {
                seconds = v
            } else if fieldNumber == 2, nanos == nil {
                nanos = v
            }
            return seconds == nil || nanos == nil
        }
        guard let seconds else { return nil }
        let nanoValue = nanos ?? 0
        guard nanoValue <= 999_999_999 else { return nil }
        let (scaled, scaledOverflow) = Int64(bitPattern: seconds).multipliedReportingOverflow(by: 1_000)
        guard !scaledOverflow else { return nil }
        let (result, addedOverflow) = scaled.addingReportingOverflow(Int64(nanoValue / 1_000_000))
        return addedOverflow ? nil : result
    }

    @inline(__always)
    private static func readVarint(base: UnsafeRawPointer, count: Int, position: inout Int) -> UInt64? {
        var value: UInt64 = 0
        var shift: UInt64 = 0
        while position < count {
            let byte = base.load(fromByteOffset: position, as: UInt8.self)
            position += 1
            value |= UInt64(byte & 0x7F) << shift
            if byte & 0x80 == 0 { return value }
            shift += 7
            guard shift < 64 else { return nil }
        }
        return nil
    }
}
