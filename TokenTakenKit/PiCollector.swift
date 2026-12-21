import CryptoKit
import Foundation
import os

/// Counts pi usage from its session JSONL (`~/.pi/agent/sessions/<encoded-cwd>/*.jsonl`) instead of
/// going through tokscale, which keys pi assistant usage on `message.responseId`. Short Ollama-style
/// response ids collide between different calls, so that key undercounts (ADR-0003). This collector
/// keys on the entry id plus the immutable event fields, so distinct calls that share a response id
/// are counted twice and a copied entry is counted once.
public struct PiCollector: UsageCollector {
    public let sourceIDs = ["pi"]

    private let root: URL
    private let deviceID: String
    private let timeZone: TimeZone
    /// When set, scan results are persisted here and later refreshes scan only what changed.
    private let stateDirectory: URL?
    /// Defines the upper bound (`currentHour`) for hourly buckets and future-date guards; injectable so tests can pin it.
    private let now: @Sendable () -> Date

    public init(
        root: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".pi/agent/sessions"),
        deviceID: String,
        timeZone: TimeZone = .current,
        stateDirectory: URL? = nil,
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.root = root
        self.deviceID = deviceID
        self.timeZone = timeZone
        self.stateDirectory = stateDirectory
        self.now = now
    }

    public func collect() async throws -> CollectionBatch {
        try await collect(forcedSourceIDs: [])
    }

    public func collect(forcedSourceIDs: Set<String>) async throws -> CollectionBatch {
        try autoreleasepool {
            try PiFormatScan(
                roots: [root], sourceID: "pi", deviceID: deviceID, timeZone: timeZone,
                stateDirectory: stateDirectory, now: now(),
                forceEmit: forcedSourceIDs.contains("pi")
            ).run()
        }
    }
}

/// Scans pi-format session JSONL. pi and oh-my-pi write the same record layout, so both collectors
/// share this scanner and differ only in their scan roots and source id.
///
/// Counted record types (tokscale's set, kept so pi totals stay comparable with the pinned engine,
/// plus oh-my-pi's `model_usage` spelling of `usage`):
/// - `message` with `message.role == "assistant"`: the billed reply.
/// - `message` with `message.role == "toolResult"` and a `message.usage`: the call behind a tool.
///   pi normally bills this under `tools/summaries`; a message that names its own model keeps it.
/// - `compaction`: the `/compact` summarization call, usage at the record root. A record without its
///   own model is attributed to the session's current model, like a model-less `usage` record.
/// - `branch_summary`: the branch summarization call, attributed the same way as `compaction`.
/// - `usage`: standalone accounting such as cache warming; it names its billed model at the root.
/// - `model_usage`: oh-my-pi writes its auxiliary calls this way; same rules as `usage`, and the
///   `purpose`/`role` fields it adds never take part in event identity.
///
/// `session`, `title`, `title_change`, `session_info`, `model_change`, `thinking_level_change`,
/// `custom` and other control records are skipped without counting as malformed. A `model_change`
/// record updates the session's current model so a later model-less `usage`, `model_usage`,
/// `compaction` or `branch_summary` record can be attributed; only a record that arrives before any
/// model is known falls back to `tools/summaries`.
///
/// Token categories follow `docs/contracts/statistics.md`: `input` already excludes cache tokens, and
/// both pi and oh-my-pi report reasoning inside `output`, since their `totalTokens` is
/// `input + cacheRead + cacheWrite + output`. Reasoning is therefore subtracted from output to keep
/// the five categories disjoint, and it must never be added to `output` again.
///
/// Divergences from tokscale's pi lane, all in the direction of losing no usage:
/// - Event identity never uses `message.responseId`; see `record` for the key.
/// - A usage record without a usable timestamp is placed at the file's modification time instead of
///   being dropped, and a reply that names no model falls back to the session's current model, then
///   `unknown`.
/// - A file without a `session` header is still read record by record instead of being discarded.
///
/// Daily totals and hourly buckets cover every event up to the current hour in the collector's time zone.
struct PiFormatScan: Sendable {
    /// pi groups model-less tool, compaction, and branch-summary usage in this bucket.
    static let toolsSummariesModel = "tools/summaries"
    /// Bounds the single buffered line; oversized records are discarded while streaming.
    static let maximumLineBytes = 64 << 20
    /// Placeholder epoch timestamps used to land usage in 1970; treated as missing.
    static let minimumTimestamp = Date(timeIntervalSince1970: 1_577_836_800)
    /// Bumped whenever the persisted incremental state layout or scan semantics change.
    static let stateFormatVersion = 7

    private static let logger = Logger(subsystem: "io.github.elijah7x.TokenTaken", category: "collection")

    /// Every counted record has a literal `"usage"` key, while model changes and assistant replies
    /// must also be decoded when they only advance model state. Session headers retain their existing
    /// validation. The quoted markers are independent of whitespace around JSON colons; a marker in
    /// content merely causes a minimal decode, and `content` itself is never decoded.
    private static let decodeMarkers = [
        Data(#""usage""#.utf8),
        Data(#""model_change""#.utf8),
        Data(#""assistant""#.utf8),
        Data(#""session""#.utf8),
    ]

    /// Every tree this scan reads. One source can own several roots: oh-my-pi writes agent sessions
    /// and worker-MCP sessions to separate trees, and their entry ids share one dedupe set.
    let roots: [URL]
    let sourceID: String
    private let stateName: String
    let deviceID: String
    let timeZone: TimeZone
    /// When nil, every collection is a full scan and no state is read or written.
    let stateDirectory: URL?
    let now: Date
    var beforeScan: (@Sendable () -> Void)? = nil
    let forceEmit: Bool

    init(
        roots: [URL],
        sourceID: String,
        stateName: String? = nil,
        deviceID: String,
        timeZone: TimeZone,
        stateDirectory: URL?,
        now: Date,
        beforeScan: (@Sendable () -> Void)? = nil,
        forceEmit: Bool = false
    ) {
        self.roots = roots
        self.sourceID = sourceID
        self.stateName = stateName ?? sourceID
        self.deviceID = deviceID
        self.timeZone = timeZone
        self.stateDirectory = stateDirectory
        self.now = now
        self.beforeScan = beforeScan
        self.forceEmit = forceEmit
    }

    func run() throws -> CollectionBatch {
        let startedAt = DispatchTime.now().uptimeNanoseconds
        var mode = "full"
        var reparsedFiles = 0
        defer {
            let durationMs = (DispatchTime.now().uptimeNanoseconds - startedAt) / 1_000_000
            Self.logger.info(
                "source=\(sourceID, privacy: .public) mode=\(mode, privacy: .public) durationMs=\(durationMs, privacy: .public) reparsedFiles=\(reparsedFiles, privacy: .public)"
            )
        }

        let files = try sessionFiles()
        beforeScan?()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]

        guard let stateDirectory else {
            var totals = Totals(sourceID: sourceID, deviceID: deviceID, timeZone: timeZone, now: now)
            for file in files {
                try autoreleasepool {
                    let handle: FileHandle
                    do {
                        handle = try FileHandle(forReadingFrom: file)
                    } catch where Self.isFileNotFound(error) {
                        return
                    }
                    defer { try? handle.close() }
                    let modificationDate = Self.modificationDate(of: file) ?? now
                    var state = FileState()
                    _ = try Self.forEachLine(handle: handle, onLine: { line, terminated in
                        autoreleasepool {
                            totals.scan(
                                line: line,
                                state: &state,
                                fallbackDate: modificationDate,
                                fractional: fractional,
                                plain: plain,
                                terminated: terminated
                            )
                        }
                    }, onOverlongLine: { terminated in
                        totals.countSkipped(terminated: terminated)
                    })
                }
            }
            return totals.batch()
        }

        let stateFile = CollectorStateFile<PiFormatScanState>(directory: stateDirectory, name: stateName)
        let stamp = CollectionStamp(formatVersion: Self.stateFormatVersion, timeZone: timeZone, sourceIDs: [sourceID])
        // A missing, unreadable or stamp-mismatched state means a full scan that replaces it.
        let previous: PiFormatScanState? =
            if let loaded = stateFile.load(), loaded.stamp == stamp { loaded } else { nil }

        var totals = Totals(sourceID: sourceID, deviceID: deviceID, timeZone: timeZone, now: now)
        var nextState = PiFormatScanState(stamp: stamp, evaluatedAt: now, files: [:])
        var shouldSaveState = true

        if let previous {
            var plans: [FilePlan] = []
            var changed = false
            let maximumDate = now.addingTimeInterval(86_400)
            let onDisk = Set(files.map { stateKey(for: $0) })
            for key in previous.files.keys where !onDisk.contains(key) { changed = true }
            for file in files {
                let key = stateKey(for: file)
                let fingerprint = FileFingerprint(url: file)
                if let entry = previous.files[key], let fingerprint {
                    let futureEligible = Self.earliestFutureSkipped(in: entry).map { maximumDate >= $0 } ?? false
                    if !futureEligible {
                        if fingerprint == entry.fingerprint {
                            plans.append(FilePlan(file: file, key: key, fingerprint: fingerprint, entry: entry, kind: .unchanged))
                            continue
                        }
                        // A pure append keeps the inode, only grows, and its mtime did not move back.
                        // The bytes before the saved offset must be untouched: a truncate-and-rewrite on the same
                        // inode can grow past the old size. Mtime-dated records would be redated, so reparse those.
                        if fingerprint.inode == entry.fingerprint.inode,
                           fingerprint.size > entry.fingerprint.size,
                           fingerprint.modified >= entry.fingerprint.modified,
                           !entry.usedFallbackDate,
                           Self.prefixHash(of: file, endingAt: entry.offset) == entry.prefixHash {
                            plans.append(FilePlan(file: file, key: key, fingerprint: fingerprint, entry: entry, kind: .grow))
                            changed = true
                            continue
                        }
                    }
                }
                plans.append(FilePlan(file: file, key: key, fingerprint: fingerprint, entry: nil, kind: .reparse))
                changed = true
            }

            let clockEligibilityChanged = Self.hasClockEligibilityChange(
                previous: previous,
                currentTime: now,
                timeZone: timeZone
            )

            guard changed || clockEligibilityChanged || forceEmit else {
                mode = "unchanged"
                return CollectionBatch(unchangedSourceIDs: [sourceID])
            }
            mode = (changed || clockEligibilityChanged) ? "incremental" : "forced"
            shouldSaveState = changed || clockEligibilityChanged

            for plan in plans {
                try autoreleasepool {
                    switch plan.kind {
                    case .unchanged:
                        totals.replay(entry: plan.entry!)
                        nextState.files[plan.key] = plan.entry
                    case .grow:
                        let handle: FileHandle
                        do {
                            handle = try FileHandle(forReadingFrom: plan.file)
                        } catch where Self.isFileNotFound(error) {
                            return
                        }
                        defer { try? handle.close() }
                        var entry = plan.entry!
                        reparsedFiles += 1
                        // The previous tail is not replayed: the reread below covers its bytes again.
                        for event in entry.events { totals.replay(event, models: entry.models) }
                        totals.skippedRecords += entry.skipped
                        let scanned = try scanFile(
                            plan.file, handle: handle, totals: &totals, fractional: fractional, plain: plain,
                            startOffset: entry.offset, seedModel: entry.currentModel, seedModels: entry.models
                        )
                        entry.fingerprint = plan.fingerprint!
                        entry.offset = scanned.offset
                        entry.currentModel = scanned.committedModel
                        entry.models = scanned.models
                        entry.events += scanned.events
                        entry.tailEvents = scanned.tailEvents
                        entry.skipped += scanned.skipped
                        entry.tailSkipped = scanned.tailSkipped
                        entry.usedFallbackDate = scanned.usedFallbackDate
                        entry.prefixHash = scanned.prefixHash
                        entry.earliestFutureSkipped = Self.earlierDate(
                            entry.earliestFutureSkipped,
                            scanned.earliestFutureSkipped
                        )
                        entry.tailEarliestFutureSkipped = scanned.tailEarliestFutureSkipped
                        nextState.files[plan.key] = entry
                    case .reparse:
                        let handle: FileHandle
                        do {
                            handle = try FileHandle(forReadingFrom: plan.file)
                        } catch where Self.isFileNotFound(error) {
                            return
                        }
                        defer { try? handle.close() }
                        reparsedFiles += 1
                        let scanned = try scanFile(
                            plan.file, handle: handle, totals: &totals, fractional: fractional, plain: plain,
                            startOffset: 0, seedModel: nil, seedModels: []
                        )
                        if let fingerprint = plan.fingerprint {
                            nextState.files[plan.key] = scanned.state(fingerprint: fingerprint)
                        }
                    }
                }
            }
        } else {
            for file in files {
                try autoreleasepool {
                    let handle: FileHandle
                    do {
                        handle = try FileHandle(forReadingFrom: file)
                    } catch where Self.isFileNotFound(error) {
                        return
                    }
                    defer { try? handle.close() }
                    reparsedFiles += 1
                    // Stat before reading: bytes appended while the scan runs are picked up next time.
                    let fingerprint = FileFingerprint(url: file)
                    let scanned = try scanFile(
                        file, handle: handle, totals: &totals, fractional: fractional, plain: plain,
                        startOffset: 0, seedModel: nil, seedModels: []
                    )
                    if let fingerprint {
                        nextState.files[stateKey(for: file)] = scanned.state(fingerprint: fingerprint)
                    }
                }
            }
        }

        var batch = totals.batch()
        if shouldSaveState {
            let saved = nextState
            batch.stateCommits = [{ try stateFile.save(saved) }]
        }
        return batch
    }

    /// How one session file is handled in an incremental collection.
    private struct FilePlan {
        enum Kind {
            /// Fingerprint matches; the cached contribution replays as-is.
            case unchanged
            /// Same inode, grown, mtime not older: parse only from the saved offset.
            case grow
            /// New file, replaced inode, shrink or rewritten: parse the whole file.
            case reparse
        }

        let file: URL
        let key: String
        let fingerprint: FileFingerprint?
        let entry: PiFormatFileState?
        let kind: Kind
    }

    /// One file's freshly scanned contribution, kept for the next state.
    private struct ScannedFile {
        var offset: UInt64
        var committedModel: String?
        var models: [String]
        var events: [PiFormatScanEvent]
        var tailEvents: [PiFormatScanEvent]
        var skipped: Int
        var tailSkipped: Int
        var usedFallbackDate: Bool
        var prefixHash: UInt64
        var earliestFutureSkipped: Date?
        var tailEarliestFutureSkipped: Date?

        func state(fingerprint: FileFingerprint) -> PiFormatFileState {
            PiFormatFileState(
                fingerprint: fingerprint,
                offset: offset,
                currentModel: committedModel,
                models: models,
                events: events,
                tailEvents: tailEvents,
                skipped: skipped,
                tailSkipped: tailSkipped,
                usedFallbackDate: usedFallbackDate,
                prefixHash: prefixHash,
                earliestFutureSkipped: earliestFutureSkipped,
                tailEarliestFutureSkipped: tailEarliestFutureSkipped
            )
        }
    }

    /// Irreversible SHA-256 state key for one session file (root index plus root-relative path),
    /// so session paths and filenames never enter local collector state. The index comes first
    /// because two roots of one source can hold identically named files at the same relative path,
    /// and a shared key would make them shadow each other's cached contribution.
    private func stateKey(for file: URL) -> String {
        let rawKey: String
        if let matched = roots.enumerated().first(where: { _, root in
            let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
            return file.path.hasPrefix(prefix)
        }) {
            let prefix = matched.element.path.hasSuffix("/") ? matched.element.path : matched.element.path + "/"
            rawKey = "\(matched.offset):" + file.path.dropFirst(prefix.count)
        } else {
            rawKey = file.path
        }
        let digest = SHA256.hash(data: Data("token-taken/pi-format-state/v7|\(rawKey)".utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func earlierDate(_ lhs: Date?, _ rhs: Date?) -> Date? {
        switch (lhs, rhs) {
        case (let a?, let b?): min(a, b)
        case (let a?, nil): a
        case (nil, let b?): b
        case (nil, nil): nil
        }
    }

    private static func earliestFutureSkipped(in entry: PiFormatFileState) -> Date? {
        earlierDate(entry.earliestFutureSkipped, entry.tailEarliestFutureSkipped)
    }

    private static func hourStart(for date: Date, calendar: Calendar) -> Date {
        calendar.dateInterval(of: .hour, for: date)?.start
            ?? Date(timeIntervalSince1970: (date.timeIntervalSince1970 / 3_600).rounded(.down) * 3_600)
    }

    private static func hasClockEligibilityChange(
        previous: PiFormatScanState,
        currentTime: Date,
        timeZone: TimeZone
    ) -> Bool {
        guard let evaluatedAt = previous.evaluatedAt else { return true }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let previousHour = hourStart(for: evaluatedAt, calendar: calendar)
        let currentHour = hourStart(for: currentTime, calendar: calendar)
        let previousMax = evaluatedAt.addingTimeInterval(86_400)
        let currentMax = currentTime.addingTimeInterval(86_400)
        let earliestThreshold = min(previousHour, currentHour)

        func eventChanged(_ event: PiFormatScanEvent) -> Bool {
            let date = Date(timeIntervalSince1970: Double(event.epochMs) / 1_000)
            if date <= earliestThreshold { return false }
            let wasDaily = date <= previousMax
            let isDaily = date <= currentMax
            if wasDaily != isDaily { return true }
            let eventHour = hourStart(for: date, calendar: calendar)
            let wasHourly = wasDaily && eventHour <= previousHour
            let isHourly = isDaily && eventHour <= currentHour
            return wasHourly != isHourly
        }

        for entry in previous.files.values {
            if entry.events.contains(where: eventChanged) || entry.tailEvents.contains(where: eventChanged) {
                return true
            }
        }
        return false
    }

    /// Scans one file, fully or from `startOffset` after an append, aggregating inline and capturing
    /// the file's contribution for the next state. The session model seeded from a previous scan lets
    /// a model-less `usage`, `model_usage`, `compaction` or `branch_summary` record append correctly.
    /// `committedModel` is the model state at the returned offset, so the unterminated tail's own
    /// model changes are re-derived next time.
    private func scanFile(
        _ file: URL,
        handle: FileHandle,
        totals: inout Totals,
        fractional: ISO8601DateFormatter,
        plain: ISO8601DateFormatter,
        startOffset: UInt64,
        seedModel: String?,
        seedModels: [String]
    ) throws -> ScannedFile {
        let modificationDate = Self.modificationDate(of: file) ?? now
        var fileState = FileState(currentModel: seedModel, isFirstLine: startOffset == 0)
        var committedModel = seedModel
        totals.beginCapture(models: seedModels)
        defer { if totals.capturing { _ = totals.endCapture() } }
        let offset = try Self.forEachLine(
            handle: handle,
            startOffset: startOffset,
            onLine: { line, terminated in
                autoreleasepool {
                    totals.scan(
                        line: line,
                        state: &fileState,
                        fallbackDate: modificationDate,
                        fractional: fractional,
                        plain: plain,
                        terminated: terminated
                    )
                    if terminated { committedModel = fileState.currentModel }
                }
            },
            onOverlongLine: { terminated in
                totals.countSkipped(terminated: terminated)
            }
        )
        let capture = totals.endCapture()
        return ScannedFile(
            offset: offset,
            committedModel: committedModel,
            models: capture.models,
            events: capture.events,
            tailEvents: capture.tailEvents,
            skipped: capture.skipped,
            tailSkipped: capture.tailSkipped,
            usedFallbackDate: capture.usedFallbackDate,
            prefixHash: Self.prefixHash(of: file, endingAt: offset) ?? 0,
            earliestFutureSkipped: capture.earliestFutureSkipped,
            tailEarliestFutureSkipped: capture.tailEarliestFutureSkipped
        )
    }

    /// FNV-1a of up to 4 KB ending at `offset`; nil when the bytes cannot be read.
    static func prefixHash(of file: URL, endingAt offset: UInt64) -> UInt64? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        let start = offset > 4_096 ? offset - 4_096 : 0
        guard (try? handle.seek(toOffset: start)) != nil,
              let data = try? handle.read(upToCount: Int(offset - start)),
              data.count == Int(offset - start) else { return nil }
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in data { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
        return hash
    }

    /// Every `.jsonl` file under any existing root, recursively. A missing root is not a failure as
    /// long as another exists; a root that is not a directory or cannot be enumerated still throws.
    private func sessionFiles() throws -> [URL] {
        let manager = FileManager.default
        var files: [URL] = []
        var foundRoot = false
        for root in roots {
            var isDirectory: ObjCBool = false
            guard manager.fileExists(atPath: root.path, isDirectory: &isDirectory) else { continue }
            guard isDirectory.boolValue else {
                throw CollectorError.invalidOutput("\(sourceID) session root is not a directory")
            }
            foundRoot = true
            var enumerationError: Error?
            guard let enumerator = manager.enumerator(
                at: root,
                includingPropertiesForKeys: [.isRegularFileKey],
                errorHandler: { _, error in
                    if Self.isFileNotFound(error) { return true }
                    enumerationError = error
                    return false
                }
            ) else {
                throw CollectorError.open("Could not enumerate \(sourceID) sessions")
            }
            for case let url as URL in enumerator {
                autoreleasepool {
                    guard url.pathExtension == "jsonl" else { return }
                    guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return }
                    files.append(url)
                }
            }
            if let enumerationError {
                throw enumerationError
            }
        }
        guard foundRoot else { throw CollectorError.sourceUnavailable }
        return files.sorted { $0.path < $1.path }
    }

    private static func modificationDate(of url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    private static func isFileNotFound(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain,
           nsError.code == NSFileNoSuchFileError || nsError.code == NSFileReadNoSuchFileError {
            return true
        }
        if nsError.domain == NSPOSIXErrorDomain, nsError.code == ENOENT {
            return true
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
            return isFileNotFound(underlying)
        }
        return false
    }

    private struct FileState {
        var isFirstLine: Bool
        /// The session's currently selected model, used to attribute records that name no model
        /// (`usage`, `model_usage`, `compaction`, `branch_summary`).
        var currentModel: String?

        init(currentModel: String? = nil, isFirstLine: Bool = true) {
            self.isFirstLine = isFirstLine
            self.currentModel = currentModel
        }
    }

    private struct DailyKey: Hashable {
        let day: String
        let modelID: String
    }

    private struct DailyTotals {
        var rawModelID: String
        var counts = TokenCounts.zero
        var eventCount: Int64 = 0
    }

    private struct HourlyTotals {
        var counts = TokenCounts.zero
        var eventCount: Int64 = 0
        var reasoningKnown = true
    }

    private struct DedupKey: Hashable {
        var a: UInt64 = 0xcbf2_9ce4_8422_2325
        var b: UInt64 = 0x8422_2325_cbf2_9ce4

        mutating func combine(_ string: String) {
            for byte in string.utf8 {
                a = (a ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
                b = (b &* 0x0000_0100_0000_01b3) ^ UInt64(byte)
            }
            a = (a ^ 0x7c) &* 0x0000_0100_0000_01b3
            b = (b &* 0x0000_0100_0000_01b3) ^ 0x7c
        }

        mutating func combine(_ value: Int64) {
            var bits = UInt64(bitPattern: value)
            for _ in 0..<8 {
                let byte = UInt8(truncatingIfNeeded: bits)
                a = (a ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
                b = (b &* 0x0000_0100_0000_01b3) ^ UInt64(byte)
                bits >>= 8
            }
            a = (a ^ 0x7c) &* 0x0000_0100_0000_01b3
            b = (b &* 0x0000_0100_0000_01b3) ^ 0x7c
        }
    }

    private struct LenientString: Decodable {
        let value: String?

        init(from decoder: Decoder) throws {
            let values = try decoder.singleValueContainer()
            if values.decodeNil() {
                value = nil
            } else {
                value = try? values.decode(String.self)
            }
        }
    }

    private enum MessageTimestamp: Decodable {
        case integer(Int64)
        case invalidNumber
        case wrongType

        init(from decoder: Decoder) throws {
            let values = try decoder.singleValueContainer()
            if let exact = try? values.decode(Int64.self) {
                self = .integer(exact)
                return
            }
            if let number = try? values.decode(Double.self) {
                guard number.isFinite else {
                    self = .invalidNumber
                    return
                }
                let rounded = number.rounded(.towardZero)
                guard rounded > Double(Int64.min), rounded < 0x1p63 else {
                    self = .invalidNumber
                    return
                }
                self = .integer(Int64(rounded))
                return
            }
            self = .wrongType
        }
    }

    private enum RootTimestamp: Decodable {
        case string(String)
        case wrongType

        init(from decoder: Decoder) throws {
            let values = try decoder.singleValueContainer()
            if let text = try? values.decode(String.self) {
                self = .string(text)
            } else {
                self = .wrongType
            }
        }
    }

    private struct ScanRecord: Decodable {
        let type: String?
        let id: String?
        let timestamp: RootTimestamp?
        let model: String?
        let modelId: String?
        let responseId: String?
        let message: ScanMessage?
        let usage: ScanUsage?

        enum CodingKeys: String, CodingKey {
            case type, id, timestamp, model, modelId, responseId, message, usage
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            // Stage 1: decode only `type` and minimal discriminators leniently so non-counted
            // records (e.g. control/custom lines matching a marker) never fail on field types.
            let decodedType = try values.decodeIfPresent(LenientString.self, forKey: .type)?.value
            type = decodedType

            switch decodedType {
            case "model_change":
                id = nil
                timestamp = nil
                model = nil
                modelId = try values.decodeIfPresent(LenientString.self, forKey: .modelId)?.value
                responseId = nil
                message = nil
                usage = nil
            case "message":
                modelId = nil
                usage = nil
                guard let messageValues = try? values.nestedContainer(
                    keyedBy: ScanMessage.CodingKeys.self, forKey: .message
                ) else {
                    id = nil
                    timestamp = nil
                    model = nil
                    responseId = nil
                    message = nil
                    return
                }
                let role = try messageValues.decodeIfPresent(LenientString.self, forKey: .role)?.value
                let hasUsage = try messageValues.contains(.usage) && !messageValues.decodeNil(forKey: .usage)
                let isCountedMessage = hasUsage && (role == "assistant" || role == "toolResult")
                if isCountedMessage {
                    // Stage 2: strict decoding for billing-relevant fields on counted message records.
                    id = try values.decodeIfPresent(LenientString.self, forKey: .id)?.value
                    timestamp = try values.decodeIfPresent(RootTimestamp.self, forKey: .timestamp)
                    model = nil
                    responseId = try values.decodeIfPresent(LenientString.self, forKey: .responseId)?.value
                    message = try ScanMessage(from: messageValues, role: role, strictBillingFields: true)
                } else {
                    id = nil
                    timestamp = nil
                    model = nil
                    responseId = nil
                    message = try ScanMessage(from: messageValues, role: role, strictBillingFields: false)
                }
            case "compaction", "branch_summary", "usage", "model_usage":
                modelId = nil
                message = nil
                let hasUsage = try values.contains(.usage) && !values.decodeNil(forKey: .usage)
                if hasUsage {
                    // Stage 2: strict decoding for billing-relevant fields on counted root-usage records.
                    id = try values.decodeIfPresent(LenientString.self, forKey: .id)?.value
                    timestamp = try values.decodeIfPresent(RootTimestamp.self, forKey: .timestamp)
                    model = try values.decodeIfPresent(String.self, forKey: .model)
                    responseId = try values.decodeIfPresent(LenientString.self, forKey: .responseId)?.value
                    usage = try values.decodeIfPresent(ScanUsage.self, forKey: .usage)
                } else {
                    id = nil
                    timestamp = nil
                    model = nil
                    responseId = nil
                    usage = nil
                }
            default:
                id = nil
                timestamp = nil
                model = nil
                modelId = nil
                responseId = nil
                message = nil
                usage = nil
            }
        }
    }

    private struct ScanMessage {
        let role: String?
        let model: String?
        let responseId: String?
        let timestamp: MessageTimestamp?
        let usage: ScanUsage?

        enum CodingKeys: String, CodingKey {
            case role, model, responseId, timestamp, usage
        }

        init(
            from values: KeyedDecodingContainer<CodingKeys>,
            role: String?,
            strictBillingFields: Bool
        ) throws {
            self.role = role
            if strictBillingFields {
                model = try values.decodeIfPresent(String.self, forKey: .model)
                responseId = try values.decodeIfPresent(LenientString.self, forKey: .responseId)?.value
                timestamp = try values.decodeIfPresent(MessageTimestamp.self, forKey: .timestamp)
                usage = try values.decodeIfPresent(ScanUsage.self, forKey: .usage)
            } else {
                model = role == "assistant"
                    ? try values.decodeIfPresent(LenientString.self, forKey: .model)?.value
                    : nil
                responseId = nil
                timestamp = nil
                usage = nil
            }
        }
    }

    private struct ScanUsage: Decodable {
        let input: JSONInteger?
        let cacheRead: JSONInteger?
        let cacheWrite: JSONInteger?
        let cacheWrite1h: JSONInteger?
        let output: JSONInteger?
        let reasoningTokens: JSONInteger?
        let reasoning: JSONInteger?
        let totalTokens: JSONInteger?
        let total_tokens: JSONInteger?

        enum CodingKeys: String, CodingKey {
            case input, cacheRead, cacheWrite, cacheWrite1h, output, reasoningTokens, reasoning, totalTokens, total_tokens
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            input = try values.decodeIfPresent(JSONInteger.self, forKey: .input)
            cacheRead = try values.decodeIfPresent(JSONInteger.self, forKey: .cacheRead)
            cacheWrite = try values.decodeIfPresent(JSONInteger.self, forKey: .cacheWrite)
            cacheWrite1h = try values.decodeIfPresent(JSONInteger.self, forKey: .cacheWrite1h)
            output = try values.decodeIfPresent(JSONInteger.self, forKey: .output)
            reasoningTokens = try values.decodeIfPresent(JSONInteger.self, forKey: .reasoningTokens)
            reasoning = try values.decodeIfPresent(JSONInteger.self, forKey: .reasoning)
            totalTokens = try values.decodeIfPresent(JSONInteger.self, forKey: .totalTokens)
            total_tokens = try values.decodeIfPresent(JSONInteger.self, forKey: .total_tokens)
        }
    }

    private struct JSONInteger: Decodable {
        let value: Int64

        init(from decoder: Decoder) throws {
            let values = try decoder.singleValueContainer()
            if let exact = try? values.decode(Int64.self) {
                value = exact
                return
            }
            let number = try values.decode(Double.self)
            guard number.isFinite else {
                throw DecodingError.dataCorruptedError(
                    in: values, debugDescription: "Non-finite numeric value"
                )
            }
            let rounded = number.rounded(.towardZero)
            guard rounded > Double(Int64.min), rounded < 0x1p63 else {
                throw DecodingError.dataCorruptedError(
                    in: values, debugDescription: "Numeric value out of Int64 range"
                )
            }
            value = Int64(rounded)
        }
    }

    /// Projects large records onto the fields in ScanRecord, leaving bulky content out of JSONDecoder's
    /// input. The original line remains available for the id-less dedup fingerprint.
    private struct LargeLineProjector {
        private enum Mode {
            case record, message, usage
        }

        private enum Action {
            case string, number, object(Mode)
        }

        private enum Failure: Error {
            case invalid
        }

        private struct StringToken {
            let range: Range<Data.Index>
            let hasEscapes: Bool
        }

        let bytes: Data
        var index: Data.Index

        init(bytes: Data) {
            self.bytes = bytes
            index = bytes.startIndex
        }

        mutating func project() -> Data? {
            do {
                var output = Data()
                output.reserveCapacity(min(bytes.count, 64 << 10))
                skipWhitespace()
                guard peek == 0x7B else { return nil }
                try projectObject(mode: .record, into: &output)
                skipWhitespace()
                guard index == bytes.endIndex else { return nil }
                return output
            } catch {
                return nil
            }
        }

        private var peek: UInt8? {
            index < bytes.endIndex ? bytes[index] : nil
        }

        private mutating func consume(_ byte: UInt8) -> Bool {
            guard peek == byte else { return false }
            index += 1
            return true
        }

        private mutating func require(_ byte: UInt8) throws {
            guard consume(byte) else { throw Failure.invalid }
        }

        private mutating func skipWhitespace() {
            while let byte = peek, byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D {
                index += 1
            }
        }

        private mutating func projectObject(mode: Mode, into output: inout Data) throws {
            try require(0x7B)
            output.append(0x7B)
            skipWhitespace()
            if consume(0x7D) {
                output.append(0x7D)
                return
            }

            var emitted = false
            while true {
                let key = try parseString()
                // An escaped spelling could name a projected field; use the original line instead.
                guard !key.hasEscapes else { throw Failure.invalid }
                skipWhitespace()
                try require(0x3A)
                skipWhitespace()

                if let action = action(for: key, mode: mode) {
                    if emitted { output.append(0x2C) }
                    output.append(contentsOf: bytes[key.range])
                    output.append(0x3A)
                    switch action {
                    case .string:
                        if peek == 0x22 {
                            let value = try parseString()
                            output.append(contentsOf: bytes[value.range])
                        } else if peek == 0x6E {
                            try consumeLiteral("null")
                            output.append(contentsOf: "null".utf8)
                        } else {
                            try skipValue()
                            output.append(contentsOf: "false".utf8)
                        }
                    case .number:
                        if let byte = peek, byte == 0x2D || (0x30...0x39).contains(byte) {
                            let value = try parseNumber()
                            output.append(contentsOf: bytes[value])
                        } else if peek == 0x6E {
                            try consumeLiteral("null")
                            output.append(contentsOf: "null".utf8)
                        } else {
                            try skipValue()
                            output.append(contentsOf: "false".utf8)
                        }
                    case .object(let nestedMode):
                        if peek == 0x7B {
                            try projectObject(mode: nestedMode, into: &output)
                        } else if peek == 0x6E {
                            try consumeLiteral("null")
                            output.append(contentsOf: "null".utf8)
                        } else {
                            try skipValue()
                            output.append(contentsOf: "false".utf8)
                        }
                    }
                    emitted = true
                } else {
                    try skipValue()
                }

                skipWhitespace()
                if consume(0x2C) {
                    skipWhitespace()
                    continue
                }
                try require(0x7D)
                output.append(0x7D)
                return
            }
        }

        private func action(for key: StringToken, mode: Mode) -> Action? {
            switch mode {
            case .record:
                if keyEquals("message", key) { return .object(.message) }
                if keyEquals("usage", key) { return .object(.usage) }
                if keyEquals("type", key) || keyEquals("id", key) || keyEquals("timestamp", key)
                    || keyEquals("model", key) || keyEquals("modelId", key) || keyEquals("responseId", key) {
                    return .string
                }
            case .message:
                if keyEquals("usage", key) { return .object(.usage) }
                if keyEquals("timestamp", key) { return .number }
                if keyEquals("role", key) || keyEquals("model", key) || keyEquals("responseId", key) {
                    return .string
                }
            case .usage:
                if keyEquals("input", key) || keyEquals("cacheRead", key) || keyEquals("cacheWrite", key)
                    || keyEquals("cacheWrite1h", key) || keyEquals("output", key)
                    || keyEquals("reasoningTokens", key) || keyEquals("reasoning", key)
                    || keyEquals("totalTokens", key) || keyEquals("total_tokens", key) {
                    return .number
                }
            }
            return nil
        }

        private func keyEquals(_ literal: String, _ key: StringToken) -> Bool {
            guard key.range.count == literal.utf8.count + 2 else { return false }
            var position = key.range.lowerBound + 1
            for expected in literal.utf8 {
                guard bytes[position] == expected else { return false }
                position += 1
            }
            return true
        }

        private mutating func skipValue(depth: Int = 0) throws {
            guard depth < 512, let byte = peek else { throw Failure.invalid }
            switch byte {
            case 0x7B:
                try skipObject(depth: depth)
            case 0x5B:
                try skipArray(depth: depth)
            case 0x22:
                _ = try parseString()
            case 0x74:
                try consumeLiteral("true")
            case 0x66:
                try consumeLiteral("false")
            case 0x6E:
                try consumeLiteral("null")
            case 0x2D, 0x30...0x39:
                _ = try parseNumber()
            default:
                throw Failure.invalid
            }
        }

        private mutating func skipObject(depth: Int) throws {
            try require(0x7B)
            skipWhitespace()
            if consume(0x7D) { return }
            while true {
                _ = try parseString()
                skipWhitespace()
                try require(0x3A)
                skipWhitespace()
                try skipValue(depth: depth + 1)
                skipWhitespace()
                if consume(0x2C) {
                    skipWhitespace()
                    continue
                }
                try require(0x7D)
                return
            }
        }

        private mutating func skipArray(depth: Int) throws {
            try require(0x5B)
            skipWhitespace()
            if consume(0x5D) { return }
            while true {
                try skipValue(depth: depth + 1)
                skipWhitespace()
                if consume(0x2C) {
                    skipWhitespace()
                    continue
                }
                try require(0x5D)
                return
            }
        }

        private mutating func consumeLiteral(_ literal: String) throws {
            for expected in literal.utf8 {
                guard peek == expected else { throw Failure.invalid }
                index += 1
            }
        }

        private mutating func parseNumber() throws -> Range<Data.Index> {
            let start = index
            _ = consume(0x2D)
            guard let byte = peek else { throw Failure.invalid }
            if byte == 0x30 {
                index += 1
            } else if (0x31...0x39).contains(byte) {
                index += 1
                while let next = peek, (0x30...0x39).contains(next) { index += 1 }
            } else {
                throw Failure.invalid
            }
            if consume(0x2E) {
                guard let next = peek, (0x30...0x39).contains(next) else { throw Failure.invalid }
                index += 1
                while let next = peek, (0x30...0x39).contains(next) { index += 1 }
            }
            if let next = peek, next == 0x65 || next == 0x45 {
                index += 1
                if let sign = peek, sign == 0x2B || sign == 0x2D { index += 1 }
                guard let digit = peek, (0x30...0x39).contains(digit) else { throw Failure.invalid }
                index += 1
                while let digit = peek, (0x30...0x39).contains(digit) { index += 1 }
            }
            return start..<index
        }

        private mutating func parseString() throws -> StringToken {
            let start = index
            try require(0x22)
            var hasEscapes = false
            while let byte = peek {
                switch byte {
                case 0x22:
                    index += 1
                    return StringToken(range: start..<index, hasEscapes: hasEscapes)
                case 0x5C:
                    hasEscapes = true
                    index += 1
                    guard let escaped = peek else { throw Failure.invalid }
                    switch escaped {
                    case 0x22, 0x5C, 0x2F, 0x62, 0x66, 0x6E, 0x72, 0x74:
                        index += 1
                    case 0x75:
                        index += 1
                        let first = try readHexQuad()
                        if (0xD800...0xDBFF).contains(first) {
                            try require(0x5C)
                            try require(0x75)
                            let second = try readHexQuad()
                            guard (0xDC00...0xDFFF).contains(second) else { throw Failure.invalid }
                        } else {
                            guard !(0xDC00...0xDFFF).contains(first) else { throw Failure.invalid }
                        }
                    default:
                        throw Failure.invalid
                    }
                case 0x00...0x1F:
                    throw Failure.invalid
                case 0x20...0x7F:
                    index += 1
                default:
                    try consumeUTF8()
                }
            }
            throw Failure.invalid
        }

        private mutating func readHexQuad() throws -> UInt16 {
            var value: UInt16 = 0
            for _ in 0..<4 {
                guard let byte = peek, let digit = hexValue(byte) else { throw Failure.invalid }
                value = (value << 4) | UInt16(digit)
                index += 1
            }
            return value
        }

        private func hexValue(_ byte: UInt8) -> UInt8? {
            switch byte {
            case 0x30...0x39: return byte - 0x30
            case 0x41...0x46: return byte - 0x41 + 10
            case 0x61...0x66: return byte - 0x61 + 10
            default: return nil
            }
        }

        private mutating func consumeUTF8() throws {
            guard let first = peek else { throw Failure.invalid }
            let length: Int
            let secondRange: ClosedRange<UInt8>
            switch first {
            case 0xC2...0xDF: length = 2; secondRange = 0x80...0xBF
            case 0xE0: length = 3; secondRange = 0xA0...0xBF
            case 0xE1...0xEC: length = 3; secondRange = 0x80...0xBF
            case 0xED: length = 3; secondRange = 0x80...0x9F
            case 0xEE...0xEF: length = 3; secondRange = 0x80...0xBF
            case 0xF0: length = 4; secondRange = 0x90...0xBF
            case 0xF1...0xF3: length = 4; secondRange = 0x80...0xBF
            case 0xF4: length = 4; secondRange = 0x80...0x8F
            default: throw Failure.invalid
            }
            guard index + length <= bytes.endIndex, secondRange.contains(bytes[index + 1]) else {
                throw Failure.invalid
            }
            for offset in 2..<length {
                guard (0x80...0xBF).contains(bytes[index + offset]) else { throw Failure.invalid }
            }
            index += length
        }
    }

    /// One file's parsed contribution while scanning, before cross-file dedupe. Storing the
    /// duplicates too is what keeps incremental output equal to a full scan after another file
    /// that shadowed them is deleted.
    private struct FileCapture {
        /// Model names referenced by event model indexes; seeded from a file's previous state.
        private(set) var models: [String]
        private var modelIndexes: [String: Int] = [:]
        private(set) var events: [PiFormatScanEvent] = []
        private(set) var tailEvents: [PiFormatScanEvent] = []
        private(set) var skipped = 0
        private(set) var tailSkipped = 0
        /// A record was dated by the file's modification time, which moves on every append.
        var usedFallbackDate = false
        /// Earliest timestamp skipped solely because it exceeded `now + 24h`, for clock-driven reparse.
        private(set) var earliestFutureSkipped: Date?
        private(set) var tailEarliestFutureSkipped: Date?

        init(models: [String] = []) {
            self.models = models
            for (index, model) in models.enumerated() { modelIndexes[model] = index }
        }

        mutating func modelIndex(of rawModelID: String) -> Int32 {
            if let index = modelIndexes[rawModelID] { return Int32(index) }
            modelIndexes[rawModelID] = models.count
            models.append(rawModelID)
            return Int32(models.count - 1)
        }

        mutating func append(_ event: PiFormatScanEvent, terminated: Bool) {
            if terminated { events.append(event) } else { tailEvents.append(event) }
        }

        mutating func skip(terminated: Bool) {
            if terminated { skipped += 1 } else { tailSkipped += 1 }
        }

        mutating func recordFutureSkipped(_ date: Date, terminated: Bool) {
            if terminated {
                earliestFutureSkipped = PiFormatScan.earlierDate(earliestFutureSkipped, date)
            } else {
                tailEarliestFutureSkipped = PiFormatScan.earlierDate(tailEarliestFutureSkipped, date)
            }
        }
    }

    private struct Totals {
        let sourceID: String
        let deviceID: String
        let timeZone: TimeZone
        let calendar: Calendar
        let now: Date
        let currentHour: Date
        let maximumDate: Date

        var daily: [DailyKey: DailyTotals] = [:]
        var hourly: [Date: HourlyTotals] = [:]
        var skippedRecords = 0
        var seen: Set<DedupKey> = []
        /// While set, every parsed record is also captured for the incremental state file.
        var capturing = false
        var capture = FileCapture()

        init(sourceID: String, deviceID: String, timeZone: TimeZone, now: Date) {
            self.sourceID = sourceID
            self.deviceID = deviceID
            self.timeZone = timeZone
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            self.calendar = calendar
            self.now = now
            self.currentHour = PiFormatScan.hourStart(for: now, calendar: calendar)
            self.maximumDate = now.addingTimeInterval(86_400)
        }

        mutating func beginCapture(models: [String]) {
            capture = FileCapture(models: models)
            capturing = true
        }

        mutating func endCapture() -> FileCapture {
            capturing = false
            let result = capture
            capture = FileCapture()
            return result
        }

        mutating func countSkipped(terminated: Bool) {
            skippedRecords += 1
            if capturing { capture.skip(terminated: terminated) }
        }

        /// Rebuilds one file's cached contribution through the same dedupe and aggregation as a live scan.
        mutating func replay(entry: PiFormatFileState) {
            for event in entry.events { replay(event, models: entry.models) }
            for event in entry.tailEvents { replay(event, models: entry.models) }
            skippedRecords += entry.skipped + entry.tailSkipped
        }

        mutating func replay(_ event: PiFormatScanEvent, models: [String]) {
            let date = Date(timeIntervalSince1970: Double(event.epochMs) / 1_000)
            guard date <= maximumDate else {
                skippedRecords += 1
                return
            }
            let rawModelID = models.indices.contains(Int(event.modelIndex))
                ? models[Int(event.modelIndex)] : "unknown"
            count(
                key: DedupKey(a: event.keyA, b: event.keyB),
                date: date,
                rawModelID: rawModelID,
                counts: TokenCounts(
                    input: event.input,
                    cacheRead: event.cacheRead,
                    cacheWrite: event.cacheWrite,
                    output: event.output,
                    reasoning: event.reasoning,
                    cacheWrite1h: event.cacheWrite1h
                ),
                reasoningKnown: event.reasoningKnown
            )
        }

        mutating func count(
            key: DedupKey,
            date: Date,
            rawModelID: String,
            counts: TokenCounts,
            reasoningKnown: Bool
        ) {
            guard seen.insert(key).inserted else { return }

            let day = UsageDay.string(from: date, in: timeZone)
            let dailyKey = DailyKey(day: day, modelID: rawModelID.lowercased())
            var dailyTotals = daily[dailyKey] ?? DailyTotals(rawModelID: rawModelID)
            dailyTotals.counts += counts
            dailyTotals.eventCount += 1
            daily[dailyKey] = dailyTotals

            guard let hourStart = calendar.dateInterval(of: .hour, for: date)?.start,
                  hourStart <= currentHour else { return }
            var hourlyTotals = hourly[hourStart] ?? HourlyTotals()
            hourlyTotals.counts += counts
            hourlyTotals.eventCount += 1
            // A bucket is reasoning-known only when every event in it reported a valid reasoning split.
            hourlyTotals.reasoningKnown = hourlyTotals.reasoningKnown && reasoningKnown
            hourly[hourStart] = hourlyTotals
        }

        mutating func scan(
            line rawLine: Data,
            state: inout FileState,
            fallbackDate: Date,
            fractional: ISO8601DateFormatter,
            plain: ISO8601DateFormatter,
            terminated: Bool
        ) {
            var line = rawLine
            if state.isFirstLine {
                state.isFirstLine = false
                // A byte-order mark decodes cleanly but breaks the first record's parse.
                if line.starts(with: [0xEF, 0xBB, 0xBF]) { line = line.dropFirst(3) }
            }
            let trimmed = line.drop { $0 == 0x20 || $0 == 0x0D || $0 == 0x09 }
            guard !trimmed.isEmpty else { return }
            guard trimmed.first == 0x7B else {
                countSkipped(terminated: terminated)
                return
            }
            guard PiFormatScan.decodeMarkers.contains(where: { trimmed.range(of: $0) != nil }) else { return }

            let decodeLine: Data
            if trimmed.count > (64 << 10) {
                var projector = LargeLineProjector(bytes: trimmed)
                decodeLine = projector.project() ?? trimmed
            } else {
                decodeLine = trimmed
            }
            guard let object = try? JSONDecoder().decode(ScanRecord.self, from: decodeLine),
                  let type = object.type else {
                countSkipped(terminated: terminated)
                return
            }

            switch type {
            case "model_change":
                if let model = Self.text(object.modelId) { state.currentModel = model }
            case "message":
                guard let message = object.message else { return }
                let role = Self.text(message.role)
                let loggedModel = Self.text(message.model)
                if role == "assistant" {
                    // Only a reply (or a `model_change`) advances the session's selected model.
                    if let loggedModel { state.currentModel = loggedModel }
                }
                guard let usage = message.usage else { return }
                let model: String?
                switch role {
                case "assistant": model = loggedModel ?? state.currentModel
                case "toolResult": model = loggedModel ?? PiFormatScan.toolsSummariesModel
                default: return
                }
                record(
                    object: object, type: type, model: model, usage: usage, messageTimestamp: message.timestamp,
                    line: rawLine, fallbackDate: fallbackDate, fractional: fractional, plain: plain,
                    terminated: terminated
                )
            case "compaction", "branch_summary":
                guard let usage = object.usage else { return }
                // The summarization call bills the session's model even though the record omits it.
                record(
                    object: object, type: type,
                    model: Self.text(object.model) ?? state.currentModel ?? PiFormatScan.toolsSummariesModel,
                    usage: usage, messageTimestamp: nil, line: rawLine, fallbackDate: fallbackDate,
                    fractional: fractional, plain: plain, terminated: terminated
                )
            case "usage", "model_usage":
                guard let usage = object.usage else { return }
                record(
                    object: object, type: type, model: Self.text(object.model) ?? state.currentModel,
                    usage: usage, messageTimestamp: nil, line: rawLine, fallbackDate: fallbackDate,
                    fractional: fractional, plain: plain, terminated: terminated
                )
            default:
                // Every other record type carries no billable usage.
                return
            }
        }

        private mutating func record(
            object: ScanRecord,
            type: String,
            model: String?,
            usage: ScanUsage,
            messageTimestamp: MessageTimestamp?,
            line: Data,
            fallbackDate: Date,
            fractional: ISO8601DateFormatter,
            plain: ISO8601DateFormatter,
            terminated: Bool
        ) {
            guard let (counts, reasoningKnown) = Self.tokenCounts(from: usage) else {
                countSkipped(terminated: terminated)
                return
            }
            guard counts.total > 0 else { return }
            let date: Date
            let epochMs: Int64
            let timestampIdentity: String
            switch Self.sourceEventDate(
                messageTimestamp: messageTimestamp,
                recorded: object.timestamp,
                fractional: fractional,
                plain: plain,
                now: now
            ) {
            case .valid(let resolvedDate, let resolvedMs):
                date = resolvedDate
                epochMs = resolvedMs
                timestampIdentity = String(resolvedMs)
            case .missing:
                if capturing { capture.usedFallbackDate = true }
                guard let fallbackMs = Self.safeEpochMs(fallbackDate) else {
                    countSkipped(terminated: terminated)
                    return
                }
                let resolvedFallback = Date(timeIntervalSince1970: Double(fallbackMs) / 1_000)
                if resolvedFallback > maximumDate {
                    countSkipped(terminated: terminated)
                    if capturing { capture.recordFutureSkipped(resolvedFallback, terminated: terminated) }
                    return
                }
                date = resolvedFallback
                epochMs = fallbackMs
                timestampIdentity = "missing"
            case .future(let futureDate):
                countSkipped(terminated: terminated)
                if capturing { capture.recordFutureSkipped(futureDate, terminated: terminated) }
                return
            case .invalid:
                countSkipped(terminated: terminated)
                return
            }

            let rawModelID = model ?? "unknown"

            // Identity is session-independent and never the response id alone: fork/branch copies repeat
            // the entry id and the usage in a new file and must collapse, while two calls that share
            // a short response id differ in entry id, timestamp, or counts and must both count.
            let identifier = Self.text(object.id).map { "\(type):\($0)" }
                ?? "\(type):line:\(Self.fingerprint(line))"
            var key = DedupKey()
            key.combine(identifier)
            key.combine(timestampIdentity)
            key.combine(rawModelID)
            key.combine(counts.input)
            key.combine(counts.cacheRead)
            key.combine(counts.cacheWrite)
            key.combine(counts.cacheWrite1h)
            key.combine(counts.output)
            key.combine(counts.reasoning)
            if let responseID = Self.text(object.message?.responseId) ?? Self.text(object.responseId) {
                key.combine(responseID)
            }
            if capturing {
                // Cached before dedupe: another file may later delete the record that shadowed this one.
                capture.append(
                    PiFormatScanEvent(
                        keyA: key.a,
                        keyB: key.b,
                        epochMs: epochMs,
                        modelIndex: capture.modelIndex(of: rawModelID),
                        counts: counts,
                        reasoningKnown: reasoningKnown
                    ),
                    terminated: terminated
                )
            }
            count(key: key, date: date, rawModelID: rawModelID, counts: counts, reasoningKnown: reasoningKnown)
        }

        func batch() -> CollectionBatch {
            let dailyRecords = daily.map { key, totals in
                UsageRecord(
                    day: key.day,
                    timeZoneID: timeZone.identifier,
                    deviceID: deviceID,
                    sourceID: sourceID,
                    modelID: key.modelID,
                    rawModelID: totals.rawModelID,
                    counts: totals.counts,
                    eventCount: totals.eventCount
                )
            }.sorted {
                if $0.day != $1.day { return $0.day < $1.day }
                return $0.modelID < $1.modelID
            }
            let hourlyRecords = hourly.map { start, totals in
                HourlyUsage(
                    hourStart: start,
                    deviceID: deviceID,
                    sourceID: sourceID,
                    counts: totals.counts,
                    eventCount: totals.eventCount,
                    reasoningKnown: totals.reasoningKnown
                )
            }.sorted { $0.hourStart < $1.hourStart }
            return CollectionBatch(daily: dailyRecords, hourly: hourlyRecords, skippedRecords: skippedRecords)
        }

        /// Normalizes cache-inclusive input and reasoning/output split using `totalTokens` when present.
        /// pi and oh-my-pi normally report exclusive input and reasoning inside `output`, but some
        /// providers log cache-inclusive `input` or exclusive `reasoning`; `totalTokens` disambiguates
        /// both without double counting.
        static func tokenCounts(from usage: ScanUsage) -> (TokenCounts, Bool)? {
            let input = usage.input?.value ?? 0
            let cacheRead = usage.cacheRead?.value ?? 0
            let cacheWrite = usage.cacheWrite?.value ?? 0
            let rawCacheWrite1h = usage.cacheWrite1h?.value ?? 0
            let rawOutput = usage.output?.value ?? 0
            let reportedReasoning = usage.reasoningTokens?.value ?? usage.reasoning?.value
            let reportedTotal = (usage.totalTokens ?? usage.total_tokens)?.value
            if let total = reportedTotal, total < 0 {
                return nil
            }
            guard input >= 0, cacheRead >= 0, cacheWrite >= 0, rawCacheWrite1h >= 0, rawOutput >= 0,
                  (reportedReasoning ?? 0) >= 0 else {
                return nil
            }
            let cacheWrite1h = min(rawCacheWrite1h, cacheWrite)

            func checkedSum(_ terms: Int64...) -> Int64? {
                var sum: Int64 = 0
                for term in terms {
                    let (next, overflow) = sum.addingReportingOverflow(term)
                    if overflow { return nil }
                    sum = next
                }
                return sum
            }

            var effectiveInput = input
            if let total = reportedTotal, total > 0 {
                let r = reportedReasoning ?? 0
                let outSums: [Int64]
                if r > 0, let combined = checkedSum(rawOutput, r) {
                    outSums = [rawOutput, combined]
                } else {
                    outSums = [rawOutput]
                }
                let matchesExclusive = outSums.contains {
                    checkedSum(input, cacheRead, cacheWrite, $0) == total
                }
                if !matchesExclusive {
                    if cacheRead > 0, input >= cacheRead,
                       outSums.contains(where: { checkedSum(input, cacheWrite, $0) == total }) {
                        effectiveInput = input - cacheRead
                    } else if let cacheTotal = checkedSum(cacheRead, cacheWrite),
                              cacheTotal > 0, input >= cacheTotal,
                              outSums.contains(where: { checkedSum(input, $0) == total }) {
                        effectiveInput = input - cacheTotal
                    }
                }
            }

            let output: Int64
            let reasoning: Int64
            let reasoningKnown: Bool
            if let r = reportedReasoning {
                if r > 0, let total = reportedTotal,
                   checkedSum(effectiveInput, cacheRead, cacheWrite, rawOutput, r) == total,
                   checkedSum(effectiveInput, cacheRead, cacheWrite, rawOutput) != total {
                    output = rawOutput
                    reasoning = r
                    reasoningKnown = true
                } else if r <= rawOutput {
                    output = rawOutput - r
                    reasoning = r
                    reasoningKnown = true
                } else {
                    output = rawOutput
                    reasoning = 0
                    reasoningKnown = false
                }
            } else {
                output = rawOutput
                reasoning = 0
                reasoningKnown = false
            }

            let counts = TokenCounts(
                input: effectiveInput,
                cacheRead: cacheRead,
                cacheWrite: cacheWrite,
                output: output,
                reasoning: reasoning,
                cacheWrite1h: cacheWrite1h
            )
            return (counts, reasoningKnown)
        }

        enum SourceDateResult {
            case valid(Date, Int64)
            case missing
            case future(Date)
            case invalid
        }

        static func safeEpochMs(_ date: Date) -> Int64? {
            let ms = (date.timeIntervalSince1970 * 1_000).rounded()
            guard ms.isFinite, ms >= Double(Int64.min), ms < 0x1p63 else { return nil }
            return Int64(ms)
        }

        static func sourceEventDate(
            messageTimestamp: MessageTimestamp?,
            recorded: RootTimestamp?,
            fractional: ISO8601DateFormatter,
            plain: ISO8601DateFormatter,
            now: Date
        ) -> SourceDateResult {
            let maximumDate = now.addingTimeInterval(86_400)
            // An assistant message's own timestamp is the request start; the entry timestamp is
            // when the record was persisted, so the message timestamp wins when it is usable.
            var messageTimestampHadWrongType = false
            if let messageTimestamp {
                switch messageTimestamp {
                case .integer(let milliseconds):
                    if milliseconds > 0 {
                        let date = Date(timeIntervalSince1970: Double(milliseconds) / 1_000)
                        if date > maximumDate {
                            return safeEpochMs(date) != nil ? .future(date) : .invalid
                        }
                        if date >= PiFormatScan.minimumTimestamp {
                            guard let epochMs = safeEpochMs(date) else { return .invalid }
                            return .valid(date, epochMs)
                        }
                    }
                case .invalidNumber:
                    return .invalid
                case .wrongType:
                    messageTimestampHadWrongType = true
                }
            }
            if let recorded {
                switch recorded {
                case .string(let recordedString):
                    if let date = fractional.date(from: recordedString) ?? plain.date(from: recordedString) {
                        if date > maximumDate {
                            return safeEpochMs(date) != nil ? .future(date) : .invalid
                        }
                        if date >= PiFormatScan.minimumTimestamp {
                            guard let epochMs = safeEpochMs(date) else { return .invalid }
                            return .valid(date, epochMs)
                        }
                    }
                case .wrongType:
                    return .invalid
                }
            }
            return messageTimestampHadWrongType ? .invalid : .missing
        }

        private static func text(_ value: String?) -> String? {
            guard let value else { return nil }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            // Keep session state and returned model names independent of the decoder's line storage.
            return String(decoding: trimmed.utf8, as: UTF8.self)
        }

        /// Stable content fingerprint for a record that carries no entry id.
        private static func fingerprint(_ line: Data) -> String {
            var hash: UInt64 = 0xcbf2_9ce4_8422_2325
            for byte in line {
                hash ^= UInt64(byte)
                hash &*= 0x0000_0100_0000_01b3
            }
            return String(hash, radix: 16)
        }
    }

    /// Splits a JSONL file into lines without loading it whole, reusing one line buffer. Returns the
    /// byte offset just past the last complete newline consumed. Each line reports whether a newline
    /// terminated it; the final unterminated line is still delivered, matching a full scan, but the
    /// caller files it under the state's tail so a later append re-reads its bytes.
    private static func forEachLine(
        handle file: FileHandle,
        startOffset: UInt64 = 0,
        onLine: (Data, Bool) -> Void,
        onOverlongLine: (Bool) -> Void
    ) throws -> UInt64 {
        if startOffset > 0 { try file.seek(toFileOffset: startOffset) }

        let newline = UInt8(ascii: "\n")
        var pending = Data()
        var discardingOverlongLine = false
        var chunkStart = startOffset
        var offsetThroughLastNewline = startOffset

        while true {
            let chunk = try autoreleasepool { try file.read(upToCount: 1 << 20) }
            guard let chunk, !chunk.isEmpty else { break }
            defer { chunkStart += UInt64(chunk.count) }
            var rest = chunk[...]
            while let index = rest.firstIndex(of: newline) {
                if discardingOverlongLine {
                    onOverlongLine(true)
                    discardingOverlongLine = false
                } else {
                    let segment = rest[rest.startIndex..<index]
                    if pending.count + segment.count > maximumLineBytes {
                        onOverlongLine(true)
                    } else {
                        pending.append(contentsOf: segment)
                        onLine(pending, true)
                    }
                }
                offsetThroughLastNewline =
                    chunkStart + UInt64(chunk.distance(from: chunk.startIndex, to: index)) + 1
                pending.removeAll(keepingCapacity: pending.count <= (64 << 10))
                rest = rest[rest.index(after: index)...]
            }
            guard !discardingOverlongLine else { continue }
            if pending.count + rest.count > maximumLineBytes {
                pending.removeAll(keepingCapacity: false)
                discardingOverlongLine = true
            } else {
                pending.append(contentsOf: rest)
            }
        }
        if discardingOverlongLine {
            onOverlongLine(false)
        } else if !pending.isEmpty {
            onLine(pending, false)
        }
        return offsetThroughLastNewline
    }
}

/// Incremental scan state persisted between collections of one pi-format source (pi, omp, or
/// Pi-backed Tivano Code). Local only like every collector state; an unreadable or stamp-mismatched
/// value forces a full scan.
struct PiFormatScanState: Codable, Sendable {
    var stamp: CollectionStamp
    /// Clock value at which `files` eligibility was evaluated; used to replay or reparse when time advances.
    var evaluatedAt: Date?
    /// Hashed file key to that file's scanned contribution.
    var files: [String: PiFormatFileState]
}

/// One session file's contribution as of its last scan: the fingerprint and offset the next
/// collection diffs against, plus every parsed record needed to rebuild the full result.
struct PiFormatFileState: Codable, Sendable {
    var fingerprint: FileFingerprint
    /// Byte offset just past the last complete newline consumed.
    var offset: UInt64
    /// The session's selected model at `offset`; the unterminated tail may have moved past it.
    var currentModel: String?
    /// Model names referenced by `events`/`tailEvents` model indexes.
    var models: [String]
    /// Records parsed from complete lines, in line order, before cross-file dedupe.
    var events: [PiFormatScanEvent]
    /// Records parsed from the trailing line that still had no newline.
    var tailEvents: [PiFormatScanEvent]
    /// Malformed or overlong complete lines, and the same for the trailing line.
    var skipped: Int
    var tailSkipped: Int
    /// Some record was dated by the file's modification time; an append must reparse the whole file.
    var usedFallbackDate: Bool
    /// Hash of the bytes just before `offset`, so a rewrite of the same inode is not mistaken for an append.
    var prefixHash: UInt64
    /// Earliest timestamp skipped purely because it exceeded `now + 24h`, for clock-driven reparse.
    var earliestFutureSkipped: Date?
    var tailEarliestFutureSkipped: Date?
}

/// One counted record, encoded as a fixed-field array `[keyA, keyB, epochMs, modelIndex, input,
/// cacheRead, cacheWrite, output, reasoning, flags, cacheWrite1h]`: the 128-bit dedupe key as hex
/// strings, the bucketing date in epoch milliseconds, the model's index into the file's model
/// table, the five token categories, flag bit 0 for a known reasoning split, and the 1-hour cache
/// write subset of `cacheWrite`.
struct PiFormatScanEvent: Codable, Sendable {
    var keyA: UInt64
    var keyB: UInt64
    var epochMs: Int64
    var modelIndex: Int32
    var input: Int64
    var cacheRead: Int64
    var cacheWrite: Int64
    var output: Int64
    var reasoning: Int64
    var reasoningKnown: Bool
    var cacheWrite1h: Int64

    init(keyA: UInt64, keyB: UInt64, epochMs: Int64, modelIndex: Int32, counts: TokenCounts, reasoningKnown: Bool) {
        self.keyA = keyA
        self.keyB = keyB
        self.epochMs = epochMs
        self.modelIndex = modelIndex
        input = counts.input
        cacheRead = counts.cacheRead
        cacheWrite = counts.cacheWrite
        output = counts.output
        reasoning = counts.reasoning
        self.reasoningKnown = reasoningKnown
        cacheWrite1h = counts.cacheWrite1h
    }

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        keyA = try Self.parseHex(try container.decode(String.self))
        keyB = try Self.parseHex(try container.decode(String.self))
        epochMs = try container.decode(Int64.self)
        modelIndex = try container.decode(Int32.self)
        input = try container.decode(Int64.self)
        cacheRead = try container.decode(Int64.self)
        cacheWrite = try container.decode(Int64.self)
        output = try container.decode(Int64.self)
        reasoning = try container.decode(Int64.self)
        reasoningKnown = try container.decode(Int.self) & 0x1 != 0
        cacheWrite1h = try container.decodeIfPresent(Int64.self) ?? 0
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.unkeyedContainer()
        try container.encode(Self.formatHex(keyA))
        try container.encode(Self.formatHex(keyB))
        try container.encode(epochMs)
        try container.encode(modelIndex)
        try container.encode(input)
        try container.encode(cacheRead)
        try container.encode(cacheWrite)
        try container.encode(output)
        try container.encode(reasoning)
        try container.encode(reasoningKnown ? 1 : 0)
        try container.encode(cacheWrite1h)
    }

    private static func formatHex(_ value: UInt64) -> String {
        String(value, radix: 16)
    }

    private static func parseHex(_ string: String) throws -> UInt64 {
        guard let value = UInt64(string, radix: 16) else {
            throw DecodingError.dataCorrupted(DecodingError.Context(
                codingPath: [], debugDescription: "Invalid hex dedupe key"
            ))
        }
        return value
    }
}
