import CryptoKit
import Foundation
import os

/// Reads Tivano Code session transcripts across the app-support variants read-only under the single
/// `tivano-code` source, merging both legacy and Pi v3 storage lanes:
///
/// - Legacy sessions (`tivano-code/sessions/*.jsonl`): each JSONL line is a Swift `Codable` enum
///   record where billable replies encode as
///   `{"message":{"_0":{"id":"...","role":"assistant","timestamp":"...","origin":{...},"usage":{...}}}}`.
///   Other enum cases (such as `compaction`), non-assistant roles (`user`, `toolResult`, `steering`),
///   and assistant messages without `usage` are ignored without counting as skipped records.
///   In legacy `WireUsage`, `inputTokens` is always cache-inclusive
///   (`totalTokens == inputTokens + outputTokens`), so `cachedInputTokens` is clamped and subtracted
///   to match Token Taken's disjoint ADR-0005 categories. `WireUsage` does not report reasoning
///   tokens, so legacy hourly rows record `reasoningKnown: false`.
/// - Pi v3 sessions (`tivano-code/pi-sessions/*.jsonl`): scanned via `PiFormatScan` with its own
///   incremental state file (`tivano-code-pi.json`), including `cacheWrite1h` and reasoning splits.
///
/// When both lanes are present, their daily and hourly totals are merged deterministically; hourly
/// `reasoningKnown` is true only when every contributing lane in that hour reported known reasoning.
public struct TivanoCodeCollector: UsageCollector {
    public let sourceIDs = ["tivano-code"]

    public static var defaultSessionDirectories: [URL] {
        let appSupport = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)
        return ["Tivano", "Tivano Preview", "Tivano Dev"].map { appName in
            appSupport
                .appendingPathComponent(appName, isDirectory: true)
                .appendingPathComponent("tivano-code", isDirectory: true)
                .appendingPathComponent("sessions", isDirectory: true)
        }
    }

    public static var defaultPiSessionDirectories: [URL] {
        let appSupport = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)
        return ["Tivano", "Tivano Preview", "Tivano Dev"].map { appName in
            appSupport
                .appendingPathComponent(appName, isDirectory: true)
                .appendingPathComponent("tivano-code", isDirectory: true)
                .appendingPathComponent("pi-sessions", isDirectory: true)
        }
    }

    /// Bumped whenever persisted incremental state layout or scan semantics change.
    static let stateFormatVersion = 2
    /// Reject pre-2020 placeholder timestamps (`2020-01-01T00:00:00Z`).
    static let minimumTimestamp = Date(timeIntervalSince1970: 1_577_836_800)
    /// Bounds the single buffered line; oversized records are discarded while streaming.
    static let maximumLineBytes = 64 << 20

    private static let logger = Logger(subsystem: "io.github.elijah7x.TokenTaken", category: "collection")

    private let deviceID: String
    private let sessionDirectories: [URL]
    private let piSessionDirectories: [URL]
    private let stateDirectory: URL?
    private let now: @Sendable () -> Date
    private let timeZone: TimeZone

    public init(
        deviceID: String,
        sessionDirectories: [URL]? = nil,
        piSessionDirectories: [URL]? = nil,
        stateDirectory: URL? = nil,
        now: @escaping @Sendable () -> Date = { .now },
        timeZone: TimeZone = .current
    ) {
        self.deviceID = deviceID
        if sessionDirectories == nil, piSessionDirectories == nil {
            self.sessionDirectories = Self.defaultSessionDirectories
            self.piSessionDirectories = Self.defaultPiSessionDirectories
        } else {
            self.sessionDirectories = sessionDirectories ?? []
            self.piSessionDirectories = piSessionDirectories ?? []
        }
        self.stateDirectory = stateDirectory
        self.now = now
        self.timeZone = timeZone
    }

    public func collect() async throws -> CollectionBatch {
        try await collect(forcedSourceIDs: [])
    }

    public func collect(forcedSourceIDs: Set<String>) async throws -> CollectionBatch {
        try autoreleasepool {
            try run(forceEmit: forcedSourceIDs.contains("tivano-code"))
        }
    }

    private enum LaneOutcome {
        case present(CollectionBatch)
        case absent
    }

    private func runLane(_ work: () throws -> CollectionBatch) throws -> LaneOutcome {
        do {
            return .present(try work())
        } catch CollectorError.sourceUnavailable {
            return .absent
        }
    }

    private func run(forceEmit: Bool) throws -> CollectionBatch {
        let currentTime = now()
        let legacyOutcome = try runLane { try runLegacy(currentTime: currentTime, forceEmit: forceEmit) }
        let piOutcome = try runLane { try runPi(currentTime: currentTime, forceEmit: forceEmit) }

        switch (legacyOutcome, piOutcome) {
        case (.absent, .absent):
            throw CollectorError.sourceUnavailable

        case (.present(var legacyBatch), .absent):
            let piStateFile = stateDirectory.map {
                CollectorStateFile<PiFormatScanState>(directory: $0, name: "tivano-code-pi")
            }
            let piStateExisted = piStateFile.map {
                FileManager.default.fileExists(atPath: $0.url.path)
            } ?? false
            if piStateExisted {
                if legacyBatch.unchangedSourceIDs.contains("tivano-code") {
                    legacyBatch = try runLegacy(currentTime: currentTime, forceEmit: true)
                }
                if let piStateFile {
                    legacyBatch.stateCommits.append { piStateFile.remove() }
                }
            }
            return legacyBatch

        case (.absent, .present(var piBatch)):
            let legacyStateFile = stateDirectory.map {
                CollectorStateFile<SavedState>(directory: $0, name: "tivano-code")
            }
            let legacyStateExisted = legacyStateFile.map {
                FileManager.default.fileExists(atPath: $0.url.path)
            } ?? false
            if legacyStateExisted {
                if piBatch.unchangedSourceIDs.contains("tivano-code") {
                    piBatch = try runPi(currentTime: currentTime, forceEmit: true)
                }
                if let legacyStateFile {
                    piBatch.stateCommits.append { legacyStateFile.remove() }
                }
            }
            return piBatch

        case (.present(var legacyBatch), .present(var piBatch)):
            let legacyUnchanged = legacyBatch.unchangedSourceIDs.contains("tivano-code")
            let piUnchanged = piBatch.unchangedSourceIDs.contains("tivano-code")
            if legacyUnchanged && piUnchanged {
                return CollectionBatch(unchangedSourceIDs: Set(sourceIDs))
            }
            if legacyUnchanged {
                legacyBatch = try runLegacy(currentTime: currentTime, forceEmit: true)
            }
            if piUnchanged {
                piBatch = try runPi(currentTime: currentTime, forceEmit: true)
            }
            return Self.merge(legacy: legacyBatch, pi: piBatch)
        }
    }

    private func runPi(currentTime: Date, forceEmit: Bool) throws -> CollectionBatch {
        try PiFormatScan(
            roots: piSessionDirectories,
            sourceID: "tivano-code",
            stateName: "tivano-code-pi",
            deviceID: deviceID,
            timeZone: timeZone,
            stateDirectory: stateDirectory,
            now: currentTime,
            forceEmit: forceEmit
        ).run()
    }

    private static func merge(legacy: CollectionBatch, pi: CollectionBatch) -> CollectionBatch {
        var dailyByKey: [DailyKey: UsageRecord] = [:]
        dailyByKey.reserveCapacity(legacy.daily.count + pi.daily.count)
        for record in legacy.daily {
            let key = DailyKey(day: record.day, modelID: record.modelID)
            if var existing = dailyByKey[key] {
                existing.counts += record.counts
                existing.eventCount += record.eventCount
                dailyByKey[key] = existing
            } else {
                dailyByKey[key] = record
            }
        }
        for record in pi.daily {
            let key = DailyKey(day: record.day, modelID: record.modelID)
            if var existing = dailyByKey[key] {
                existing.counts += record.counts
                existing.eventCount += record.eventCount
                dailyByKey[key] = existing
            } else {
                dailyByKey[key] = record
            }
        }
        let mergedDaily = dailyByKey.values.sorted {
            if $0.day != $1.day { return $0.day < $1.day }
            return $0.modelID < $1.modelID
        }

        var hourlyByStart: [Date: HourlyUsage] = [:]
        hourlyByStart.reserveCapacity(legacy.hourly.count + pi.hourly.count)
        for record in legacy.hourly {
            if var existing = hourlyByStart[record.hourStart] {
                existing.counts += record.counts
                existing.eventCount += record.eventCount
                existing.reasoningKnown = existing.reasoningKnown && record.reasoningKnown
                hourlyByStart[record.hourStart] = existing
            } else {
                hourlyByStart[record.hourStart] = record
            }
        }
        for record in pi.hourly {
            if var existing = hourlyByStart[record.hourStart] {
                existing.counts += record.counts
                existing.eventCount += record.eventCount
                existing.reasoningKnown = existing.reasoningKnown && record.reasoningKnown
                hourlyByStart[record.hourStart] = existing
            } else {
                hourlyByStart[record.hourStart] = record
            }
        }
        let mergedHourly = hourlyByStart.values.sorted { $0.hourStart < $1.hourStart }

        return CollectionBatch(
            daily: mergedDaily,
            hourly: mergedHourly,
            skippedRecords: legacy.skippedRecords + pi.skippedRecords,
            unchangedSourceIDs: [],
            stateCommits: legacy.stateCommits + pi.stateCommits
        )
    }

    private func runLegacy(currentTime: Date, forceEmit: Bool) throws -> CollectionBatch {
        let startedAt = DispatchTime.now().uptimeNanoseconds
        var mode = "full"
        var reparsedFiles = 0
        defer {
            let durationMs = (DispatchTime.now().uptimeNanoseconds - startedAt) / 1_000_000
            Self.logger.info(
                "source=tivano-code mode=\(mode, privacy: .public) durationMs=\(durationMs, privacy: .public) reparsedFiles=\(reparsedFiles, privacy: .public)"
            )
        }

        let files = try sessionFiles()
        let maximumTimestamp = currentTime.addingTimeInterval(3_600)

        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]

        guard let stateDirectory else {
            var totals = Totals(
                deviceID: deviceID,
                timeZone: timeZone,
                now: currentTime,
                maximumTimestamp: maximumTimestamp
            )
            for file in files {
                try autoreleasepool {
                    guard let scanned = try scanFile(
                        file,
                        fractional: fractional,
                        plain: plain
                    ) else { return }
                    reparsedFiles += 1
                    totals.replay(events: scanned.events, models: scanned.models, skipped: scanned.skipped)
                }
            }
            return totals.batch()
        }

        let stateFile = CollectorStateFile<SavedState>(directory: stateDirectory, name: "tivano-code")
        let stamp = CollectionStamp(
            formatVersion: Self.stateFormatVersion,
            timeZone: timeZone,
            sourceIDs: sourceIDs
        )
        let previous: SavedState? =
            if let loaded = stateFile.load(), loaded.stamp == stamp { loaded } else { nil }

        var totals = Totals(
            deviceID: deviceID,
            timeZone: timeZone,
            now: currentTime,
            maximumTimestamp: maximumTimestamp
        )
        var nextState = SavedState(stamp: stamp, evaluatedAt: currentTime, files: [:])
        var shouldSaveState = true

        if let previous {
            var changed = false
            let onDisk = Set(files.map { stateKey(for: $0) })
            for key in previous.files.keys where !onDisk.contains(key) {
                changed = true
            }

            var plans: [FilePlan] = []
            plans.reserveCapacity(files.count)
            for file in files {
                let key = stateKey(for: file)
                let fingerprint = FileFingerprint(url: file)
                if let entry = previous.files[key], let fingerprint, fingerprint == entry.fingerprint {
                    plans.append(FilePlan(file: file, key: key, fingerprint: fingerprint, cached: entry))
                } else {
                    plans.append(FilePlan(file: file, key: key, fingerprint: fingerprint, cached: nil))
                    changed = true
                }
            }

            let clockEligibilityChanged = Self.hasClockEligibilityChange(
                previous: previous,
                currentTime: currentTime,
                timeZone: timeZone
            )

            guard changed || clockEligibilityChanged || forceEmit else {
                mode = "unchanged"
                return CollectionBatch(unchangedSourceIDs: Set(sourceIDs))
            }
            mode = (changed || clockEligibilityChanged) ? "incremental" : "forced"
            shouldSaveState = changed || clockEligibilityChanged

            for plan in plans {
                try autoreleasepool {
                    if let cached = plan.cached {
                        totals.replay(events: cached.events, models: cached.models, skipped: cached.skipped)
                        nextState.files[plan.key] = cached
                        return
                    }
                    guard let scanned = try scanFile(
                        plan.file,
                        fractional: fractional,
                        plain: plain
                    ) else { return }
                    reparsedFiles += 1
                    totals.replay(events: scanned.events, models: scanned.models, skipped: scanned.skipped)
                    if let fingerprint = plan.fingerprint {
                        nextState.files[plan.key] = CachedFileState(
                            fingerprint: fingerprint,
                            models: scanned.models,
                            events: scanned.events,
                            skipped: scanned.skipped
                        )
                    }
                }
            }
        } else {
            for file in files {
                try autoreleasepool {
                    // Stat before reading so writes landing mid-scan are picked up on the next refresh.
                    let fingerprint = FileFingerprint(url: file)
                    guard let scanned = try scanFile(
                        file,
                        fractional: fractional,
                        plain: plain
                    ) else { return }
                    reparsedFiles += 1
                    totals.replay(events: scanned.events, models: scanned.models, skipped: scanned.skipped)
                    if let fingerprint {
                        nextState.files[stateKey(for: file)] = CachedFileState(
                            fingerprint: fingerprint,
                            models: scanned.models,
                            events: scanned.events,
                            skipped: scanned.skipped
                        )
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

    private func stateKey(for file: URL) -> String {
        let rawKey: String
        if let matched = sessionDirectories.enumerated().first(where: { _, root in
            let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
            return file.path.hasPrefix(prefix)
        }) {
            let prefix = matched.element.path.hasSuffix("/") ? matched.element.path : matched.element.path + "/"
            rawKey = "\(matched.offset):" + file.path.dropFirst(prefix.count)
        } else {
            rawKey = file.path
        }
        let digest = SHA256.hash(data: Data("token-taken/tivano-code-state/v2|\(rawKey)".utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Every `*.jsonl` regular file under any existing session directory, sorted by path for
    /// deterministic cross-file deduplication.
    private func sessionFiles() throws -> [URL] {
        let manager = FileManager.default
        var files: [URL] = []
        var foundRoot = false
        for root in sessionDirectories {
            var isDirectory: ObjCBool = false
            guard manager.fileExists(atPath: root.path, isDirectory: &isDirectory) else { continue }
            guard isDirectory.boolValue else {
                throw CollectorError.invalidOutput("tivano-code session root is not a directory")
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
                throw CollectorError.open("Could not enumerate Tivano Code sessions")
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

    private func scanFile(
        _ file: URL,
        fractional: ISO8601DateFormatter,
        plain: ISO8601DateFormatter
    ) throws -> ScannedFile? {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: file)
        } catch where Self.isFileNotFound(error) {
            return nil
        } catch {
            throw CollectorError.open("Could not read a Tivano Code session file")
        }
        defer { try? handle.close() }

        let decoder = JSONDecoder()
        var isFirstLine = true
        var result = ScannedFile()

        do {
            try Self.forEachLine(
                handle: handle,
                onLine: { rawLine in
                    autoreleasepool {
                        var line = rawLine
                        if isFirstLine {
                            isFirstLine = false
                            if line.starts(with: [0xEF, 0xBB, 0xBF]) {
                                line = line.dropFirst(3)
                            }
                        }
                        let trimmed = line.drop { $0 == 0x20 || $0 == 0x0D || $0 == 0x09 }
                        guard !trimmed.isEmpty else { return }
                        guard trimmed.first == 0x7B else {
                            result.skipped += 1
                            return
                        }
                        let record: Record
                        do {
                            record = try decoder.decode(Record.self, from: Data(trimmed))
                        } catch {
                            result.skipped += 1
                            return
                        }
                        guard case .message(let message) = record,
                              message.role == "assistant",
                              let usage = message.usage else {
                            return
                        }
                        guard let timestampString = message.timestamp,
                              let date = Self.parseTimestamp(
                                timestampString,
                                fractional: fractional,
                                plain: plain
                              ),
                              date >= Self.minimumTimestamp,
                              let epochMs = Self.safeEpochMs(date) else {
                            result.skipped += 1
                            return
                        }

                        let rawInput = max(0, usage.inputTokens)
                        let rawCached = max(0, usage.cachedInputTokens)
                        let cacheRead = min(rawCached, rawInput)
                        let uncachedInput = rawInput - cacheRead
                        let output = max(0, usage.outputTokens)
                        // Algebraically equivalent to uncachedInput + cacheRead + output == 0 without overflow.
                        guard rawInput > 0 || output > 0 else { return }

                        let trimmedModel = (message.origin?.modelID ?? "")
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        let rawModelID = trimmedModel.isEmpty ? "unknown" : trimmedModel
                        let trimmedID = (message.id ?? "")
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        let eventID = trimmedID.isEmpty ? nil : trimmedID

                        result.append(
                            id: eventID,
                            epochMs: epochMs,
                            rawModelID: rawModelID,
                            input: uncachedInput,
                            cacheRead: cacheRead,
                            output: output
                        )
                    }
                },
                onOverlongLine: {
                    result.skipped += 1
                }
            )
        } catch {
            throw CollectorError.open("Could not read a Tivano Code session file")
        }

        return result
    }

    private static func forEachLine(
        handle: FileHandle,
        onLine: (Data) -> Void,
        onOverlongLine: () -> Void
    ) throws {
        let newline = UInt8(ascii: "\n")
        var pending = Data()
        var discardingOverlongLine = false

        while true {
            let chunk = try autoreleasepool { try handle.read(upToCount: 1 << 20) }
            guard let chunk, !chunk.isEmpty else { break }
            var rest = chunk[...]
            while let index = rest.firstIndex(of: newline) {
                if discardingOverlongLine {
                    onOverlongLine()
                    discardingOverlongLine = false
                } else {
                    let segment = rest[rest.startIndex..<index]
                    if pending.count + segment.count > maximumLineBytes {
                        onOverlongLine()
                    } else {
                        pending.append(contentsOf: segment)
                        onLine(pending)
                    }
                }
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
            onOverlongLine()
        } else if !pending.isEmpty {
            onLine(pending)
        }
    }

    private static func parseTimestamp(
        _ value: String,
        fractional: ISO8601DateFormatter,
        plain: ISO8601DateFormatter
    ) -> Date? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let date = fractional.date(from: trimmed) { return date }
        if let date = plain.date(from: trimmed) { return date }
        guard let dot = trimmed.firstIndex(of: ".") else { return nil }
        let remainder = trimmed[trimmed.index(after: dot)...]
        guard let zone = remainder.firstIndex(where: { $0 == "Z" || $0 == "z" || $0 == "+" || $0 == "-" }) else {
            return nil
        }
        let fractionalDigits = remainder[..<zone]
        guard !fractionalDigits.isEmpty, fractionalDigits.allSatisfy({ $0 >= "0" && $0 <= "9" }) else {
            return nil
        }
        return plain.date(from: String(trimmed[..<dot]) + String(remainder[zone...]))
    }

    private static func safeEpochMs(_ date: Date) -> Int64? {
        let ms = (date.timeIntervalSince1970 * 1_000).rounded()
        guard ms.isFinite, ms >= Double(Int64.min), ms < 0x1p63 else { return nil }
        return Int64(ms)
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

    private struct FilePlan {
        let file: URL
        let key: String
        let fingerprint: FileFingerprint?
        let cached: CachedFileState?
    }

    private struct ScannedFile {
        var models: [String] = []
        private var modelIndexes: [String: Int32] = [:]
        var events: [CachedEvent] = []
        var skipped = 0

        mutating func append(
            id: String?,
            epochMs: Int64,
            rawModelID: String,
            input: Int64,
            cacheRead: Int64,
            output: Int64
        ) {
            let index: Int32
            if let existing = modelIndexes[rawModelID] {
                index = existing
            } else {
                index = Int32(models.count)
                models.append(rawModelID)
                modelIndexes[rawModelID] = index
            }
            events.append(CachedEvent(
                id: id,
                epochMs: epochMs,
                modelIndex: index,
                input: input,
                cacheRead: cacheRead,
                output: output
            ))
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
    }

    private static func hourStart(for date: Date, calendar: Calendar) -> Date {
        calendar.dateInterval(of: .hour, for: date)?.start
            ?? Date(timeIntervalSince1970: (date.timeIntervalSince1970 / 3_600).rounded(.down) * 3_600)
    }

    private static func hasClockEligibilityChange(
        previous: SavedState,
        currentTime: Date,
        timeZone: TimeZone
    ) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let previousHour = hourStart(for: previous.evaluatedAt, calendar: calendar)
        let currentHour = hourStart(for: currentTime, calendar: calendar)
        let previousMax = previous.evaluatedAt.addingTimeInterval(3_600)
        let currentMax = currentTime.addingTimeInterval(3_600)
        let earliestThreshold = min(previousHour, currentHour)

        for cached in previous.files.values {
            for event in cached.events {
                let date = Date(timeIntervalSince1970: Double(event.epochMs) / 1_000)
                if date <= earliestThreshold { continue }
                let wasDaily = date <= previousMax
                let isDaily = date <= currentMax
                if wasDaily != isDaily { return true }
                let eventHour = hourStart(for: date, calendar: calendar)
                let wasHourly = wasDaily && eventHour <= previousHour
                let isHourly = isDaily && eventHour <= currentHour
                if wasHourly != isHourly { return true }
            }
        }
        return false
    }

    private struct Totals {
        let deviceID: String
        let timeZone: TimeZone
        let calendar: Calendar
        let currentHour: Date
        let maximumTimestamp: Date

        var daily: [DailyKey: DailyTotals] = [:]
        var hourly: [Date: HourlyTotals] = [:]
        var skippedRecords = 0
        var seenIDs: Set<String> = []

        init(deviceID: String, timeZone: TimeZone, now: Date, maximumTimestamp: Date) {
            self.deviceID = deviceID
            self.timeZone = timeZone
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            self.calendar = calendar
            self.currentHour = TivanoCodeCollector.hourStart(for: now, calendar: calendar)
            self.maximumTimestamp = maximumTimestamp
        }

        mutating func replay(events: [CachedEvent], models: [String], skipped: Int) {
            skippedRecords += skipped
            for event in events {
                let date = Date(timeIntervalSince1970: Double(event.epochMs) / 1_000)
                guard date <= maximumTimestamp else {
                    skippedRecords += 1
                    continue
                }
                if let id = event.id {
                    guard seenIDs.insert(id).inserted else { continue }
                }
                let rawModelID = models.indices.contains(Int(event.modelIndex))
                    ? models[Int(event.modelIndex)] : "unknown"
                let counts = TokenCounts(
                    input: event.input,
                    cacheRead: event.cacheRead,
                    cacheWrite: 0,
                    output: event.output,
                    reasoning: 0
                )

                let day = UsageDay.string(from: date, in: timeZone)
                let dailyKey = DailyKey(day: day, modelID: rawModelID.lowercased())
                var dailyRow = daily[dailyKey] ?? DailyTotals(rawModelID: rawModelID)
                dailyRow.counts += counts
                dailyRow.eventCount += 1
                daily[dailyKey] = dailyRow

                guard let hourStart = calendar.dateInterval(of: .hour, for: date)?.start,
                      hourStart <= currentHour else { continue }
                var hourRow = hourly[hourStart] ?? HourlyTotals()
                hourRow.counts += counts
                hourRow.eventCount += 1
                hourly[hourStart] = hourRow
            }
        }

        func batch() -> CollectionBatch {
            let dailyRecords = daily.map { key, totals in
                UsageRecord(
                    day: key.day,
                    timeZoneID: timeZone.identifier,
                    deviceID: deviceID,
                    sourceID: "tivano-code",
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
                    sourceID: "tivano-code",
                    counts: totals.counts,
                    eventCount: totals.eventCount,
                    reasoningKnown: false
                )
            }.sorted { $0.hourStart < $1.hourStart }
            return CollectionBatch(
                daily: dailyRecords,
                hourly: hourlyRecords,
                skippedRecords: skippedRecords
            )
        }
    }

    private struct SavedState: Codable, Sendable {
        var stamp: CollectionStamp
        var evaluatedAt: Date
        var files: [String: CachedFileState]
    }

    /// Pre-dedupe per-file scan cache so deleting a file that shadowed a duplicate ID promotes the
    /// remaining file's copy without re-parsing unchanged transcripts.
    private struct CachedFileState: Codable, Sendable {
        var fingerprint: FileFingerprint
        var models: [String]
        var events: [CachedEvent]
        var skipped: Int
    }

    private struct CachedEvent: Codable, Sendable {
        var id: String?
        var epochMs: Int64
        var modelIndex: Int32
        var input: Int64
        var cacheRead: Int64
        var output: Int64
    }

    private enum Record: Decodable {
        case message(MessagePayload)
        case other

        enum CodingKeys: String, CodingKey {
            case message
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            guard container.contains(.message) else {
                self = .other
                return
            }
            let envelope = try container.decode(MessageEnvelope.self, forKey: .message)
            self = .message(envelope.payload)
        }
    }

    private struct MessageEnvelope: Decodable {
        let payload: MessagePayload

        enum CodingKeys: String, CodingKey {
            case payload = "_0"
        }
    }

    private struct MessagePayload: Decodable {
        let id: String?
        let role: String?
        let timestamp: String?
        let origin: Origin?
        let usage: WireUsage?

        enum CodingKeys: String, CodingKey {
            case id, role, timestamp, origin, usage
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let decodedRole = try container.decodeIfPresent(String.self, forKey: .role)
            role = decodedRole
            guard decodedRole == "assistant" else {
                id = nil
                timestamp = nil
                origin = nil
                usage = nil
                return
            }
            guard container.contains(.usage), !(try container.decodeNil(forKey: .usage)) else {
                id = nil
                timestamp = nil
                origin = nil
                usage = nil
                return
            }
            id = try? container.decodeIfPresent(String.self, forKey: .id)
            timestamp = try container.decodeIfPresent(String.self, forKey: .timestamp)
            origin = try? container.decodeIfPresent(Origin.self, forKey: .origin)
            usage = try container.decode(WireUsage.self, forKey: .usage)
        }
    }

    private struct Origin: Decodable {
        let modelID: String?

        enum CodingKeys: String, CodingKey {
            case modelID
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            modelID = try? container.decodeIfPresent(String.self, forKey: .modelID)
        }
    }

    private struct WireUsage: Decodable {
        let inputTokens: Int64
        let outputTokens: Int64
        let cachedInputTokens: Int64

        enum CodingKeys: String, CodingKey {
            case inputTokens, outputTokens, cachedInputTokens
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            inputTokens = try container.decode(Int64.self, forKey: .inputTokens)
            outputTokens = try container.decode(Int64.self, forKey: .outputTokens)
            cachedInputTokens = try container.decodeIfPresent(Int64.self, forKey: .cachedInputTokens) ?? 0
        }
    }
}
