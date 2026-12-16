import CryptoKit
import Foundation

/// Reads Tivano's aggregate-only one-shot JSONL usage ledgers read-only so one-shot calls routed
/// through Codex, Claude Code, or Pi are merged into those existing sources without double counting.
public struct TivanoOneShotUsageReader: Sendable {
    public static let supportedSourceIDs: Set<String> = ["codex", "claude", "pi"]

    public static var defaultLedgerURLs: [URL] {
        let appSupport = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)
        return ["Tivano", "Tivano Preview", "Tivano Dev"].map { appName in
            appSupport
                .appendingPathComponent(appName, isDirectory: true)
                .appendingPathComponent("token-usage", isDirectory: true)
                .appendingPathComponent("one-shot-usage.jsonl", isDirectory: false)
        }
    }

    private static let stateFormatVersion = 1
    /// Reject pre-2020 placeholder timestamps (`2020-01-01T00:00:00Z`).
    private static let minimumTimestamp = Date(timeIntervalSince1970: 1_577_836_800)

    // `ISO8601DateFormatter` is documented as thread-safe, so concurrent reads may share it.
    private nonisolated(unsafe) static let fractionalFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private nonisolated(unsafe) static let plainFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    public struct SourceContribution: Codable, Equatable, Sendable {
        public let daily: [UsageRecord]
        public let hourly: [HourlyUsage]

        public init(daily: [UsageRecord] = [], hourly: [HourlyUsage] = []) {
            self.daily = daily
            self.hourly = hourly
        }

        public var isEmpty: Bool {
            daily.isEmpty && hourly.isEmpty
        }
    }

    public struct Snapshot: Sendable {
        public let dailyBySource: [String: [UsageRecord]]
        public let hourlyBySource: [String: [HourlyUsage]]
        public let skippedRecordsBySource: [String: Int]
        public let changedSourceIDs: Set<String>
        public let sourceIDsWithData: Set<String>
        public let isIncomplete: Bool
        public let unreadableLedgerCount: Int
        public let cachedPrimaryBySource: [String: SourceContribution]
        public let cachedSupplementalBySource: [String: SourceContribution]
        public let previouslyMergedSourceIDs: Set<String>
        public let unknownProvenanceSourceIDs: Set<String>
        public let hasPersistentState: Bool
        public let hasValidState: Bool

        private let commitAction: @Sendable (
            Set<String>,
            [String: SourceContribution],
            Set<String>,
            Set<String>,
            Set<String>
        ) -> Void

        init(
            dailyBySource: [String: [UsageRecord]],
            hourlyBySource: [String: [HourlyUsage]],
            skippedRecordsBySource: [String: Int],
            changedSourceIDs: Set<String>,
            sourceIDsWithData: Set<String>,
            isIncomplete: Bool,
            unreadableLedgerCount: Int,
            cachedPrimaryBySource: [String: SourceContribution],
            cachedSupplementalBySource: [String: SourceContribution],
            previouslyMergedSourceIDs: Set<String>,
            unknownProvenanceSourceIDs: Set<String>,
            hasPersistentState: Bool,
            hasValidState: Bool,
            commitAction: @escaping @Sendable (
                Set<String>,
                [String: SourceContribution],
                Set<String>,
                Set<String>,
                Set<String>
            ) -> Void
        ) {
            self.dailyBySource = dailyBySource
            self.hourlyBySource = hourlyBySource
            self.skippedRecordsBySource = skippedRecordsBySource
            self.changedSourceIDs = changedSourceIDs
            self.sourceIDsWithData = sourceIDsWithData
            self.isIncomplete = isIncomplete
            self.unreadableLedgerCount = unreadableLedgerCount
            self.cachedPrimaryBySource = cachedPrimaryBySource
            self.cachedSupplementalBySource = cachedSupplementalBySource
            self.previouslyMergedSourceIDs = previouslyMergedSourceIDs
            self.unknownProvenanceSourceIDs = unknownProvenanceSourceIDs
            self.hasPersistentState = hasPersistentState
            self.hasValidState = hasValidState
            self.commitAction = commitAction
        }

        public func commit(
            succeededSourceIDs: Set<String>,
            primaryContributionsBySource: [String: SourceContribution] = [:],
            preservedSupplementalSourceIDs: Set<String> = [],
            unknownProvenanceSourceIDs: Set<String> = [],
            verifiedPrimarySourceIDs: Set<String> = []
        ) {
            commitAction(
                succeededSourceIDs,
                primaryContributionsBySource,
                preservedSupplementalSourceIDs,
                unknownProvenanceSourceIDs,
                verifiedPrimarySourceIDs
            )
        }
    }

    private let ledgerURLs: [URL]
    private let stateDirectory: URL?
    private let timeZone: TimeZone

    public init(
        ledgerURLs: [URL] = TivanoOneShotUsageReader.defaultLedgerURLs,
        stateDirectory: URL? = nil,
        timeZone: TimeZone = .current
    ) {
        self.ledgerURLs = ledgerURLs
        self.stateDirectory = stateDirectory
        self.timeZone = timeZone
    }

    public func read(deviceID: String, now: Date = .now) -> Snapshot {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let currentHour = calendar.dateInterval(of: .hour, for: now)!.start
        let maximumTimestamp = currentHour.addingTimeInterval(3_600)

        var seenIDs = Set<String>()
        var dailyTotals: [DailyKey: DailyAccumulator] = [:]
        var hourlyTotals: [HourlyKey: HourlyAccumulator] = [:]
        var unattributedSkipped = 0
        var unreadableLedgerCount = 0
        let decoder = JSONDecoder()

        for url in ledgerURLs {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
               isDirectory.boolValue {
                continue
            }
            let data: Data
            do {
                data = try Data(contentsOf: url)
            } catch let error as NSError where Self.isAbsentFileError(error) {
                continue
            } catch {
                unreadableLedgerCount += 1
                continue
            }
            for line in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
                guard !Self.isBlank(line) else { continue }
                let decoded: DecodedLine
                do {
                    decoded = try decoder.decode(DecodedLine.self, from: Data(line))
                } catch {
                    unattributedSkipped += 1
                    continue
                }
                guard case .v1(let entry) = decoded else {
                    continue
                }
                let id = entry.id.trimmingCharacters(in: .whitespacesAndNewlines)
                let source = entry.source.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let rawModelID = entry.model.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !id.isEmpty,
                      !source.isEmpty,
                      !rawModelID.isEmpty,
                      entry.input >= 0,
                      entry.cacheRead >= 0,
                      entry.cacheWrite >= 0,
                      entry.output >= 0,
                      entry.reasoning >= 0,
                      let date = Self.parseTimestamp(entry.timestamp) else {
                    unattributedSkipped += 1
                    continue
                }
                guard Self.supportedSourceIDs.contains(source) else {
                    continue
                }
                guard seenIDs.insert(id).inserted else {
                    continue
                }
                guard date >= Self.minimumTimestamp, date <= maximumTimestamp else {
                    continue
                }
                let clampedCacheWrite1h = min(entry.cacheWrite, max(0, entry.cacheWrite1h))
                let counts = TokenCounts(
                    input: entry.input,
                    cacheRead: entry.cacheRead,
                    cacheWrite: entry.cacheWrite,
                    output: entry.output,
                    reasoning: entry.reasoning,
                    uncategorized: 0,
                    cacheWrite1h: clampedCacheWrite1h
                )
                guard counts.total > 0 else {
                    continue
                }

                let modelID = rawModelID.lowercased()
                let day = UsageDay.string(from: date, in: timeZone)
                let dailyKey = DailyKey(sourceID: source, modelID: modelID, day: day)
                if var existing = dailyTotals[dailyKey] {
                    existing.counts += counts
                    existing.eventCount += 1
                    dailyTotals[dailyKey] = existing
                } else {
                    dailyTotals[dailyKey] = DailyAccumulator(rawModelID: rawModelID, counts: counts, eventCount: 1)
                }

                let hourStart = calendar.dateInterval(of: .hour, for: date)!.start
                let hourlyKey = HourlyKey(sourceID: source, hourStart: hourStart)
                if var existing = hourlyTotals[hourlyKey] {
                    existing.counts += counts
                    existing.eventCount += 1
                    existing.reasoningKnown = existing.reasoningKnown && entry.reasoningKnown
                    hourlyTotals[hourlyKey] = existing
                } else {
                    hourlyTotals[hourlyKey] = HourlyAccumulator(
                        counts: counts,
                        eventCount: 1,
                        reasoningKnown: entry.reasoningKnown
                    )
                }
            }
        }

        var dailyBySource: [String: [UsageRecord]] = [:]
        for (key, accumulator) in dailyTotals {
            let record = UsageRecord(
                day: key.day,
                timeZoneID: timeZone.identifier,
                deviceID: deviceID,
                sourceID: key.sourceID,
                modelID: key.modelID,
                rawModelID: accumulator.rawModelID,
                counts: accumulator.counts,
                eventCount: accumulator.eventCount
            )
            dailyBySource[key.sourceID, default: []].append(record)
        }
        for sourceID in dailyBySource.keys {
            dailyBySource[sourceID]?.sort {
                if $0.day != $1.day { return $0.day < $1.day }
                return $0.modelID < $1.modelID
            }
        }

        var hourlyBySource: [String: [HourlyUsage]] = [:]
        for (key, accumulator) in hourlyTotals {
            let row = HourlyUsage(
                hourStart: key.hourStart,
                deviceID: deviceID,
                sourceID: key.sourceID,
                counts: accumulator.counts,
                eventCount: accumulator.eventCount,
                reasoningKnown: accumulator.reasoningKnown
            )
            hourlyBySource[key.sourceID, default: []].append(row)
        }
        for sourceID in hourlyBySource.keys {
            hourlyBySource[sourceID]?.sort { $0.hourStart < $1.hourStart }
        }

        let isIncomplete = unreadableLedgerCount > 0
        let sourceIDsWithData = Set(dailyBySource.keys).union(hourlyBySource.keys)
        var skippedRecordsBySource: [String: Int] = [:]
        if unattributedSkipped > 0 {
            for sourceID in sourceIDsWithData {
                skippedRecordsBySource[sourceID] = unattributedSkipped
            }
        }

        let currentDigests: [String: String] = Dictionary(uniqueKeysWithValues: sourceIDsWithData.map { sourceID in
            (
                sourceID,
                Self.digest(
                    daily: dailyBySource[sourceID] ?? [],
                    hourly: hourlyBySource[sourceID] ?? [],
                    skippedRecords: skippedRecordsBySource[sourceID] ?? 0
                )
            )
        })

        let stateFile = stateDirectory.map { CollectorStateFile<LedgerState>(directory: $0, name: "tivano-one-shot") }
        let stateFileExisted = stateFile.map { FileManager.default.fileExists(atPath: $0.url.path) } ?? false
        let loadedState = stateFile?.load()
        let matchingState: LedgerState? = if let loadedState,
            loadedState.formatVersion == Self.stateFormatVersion,
            loadedState.timeZoneID == timeZone.identifier,
            loadedState.deviceID == nil || loadedState.deviceID == deviceID {
            loadedState
        } else {
            nil
        }
        let previousDigests = matchingState?.sourceDigests ?? [:]
        let previousCachedSupplemental = matchingState?.cachedSupplementalBySource ?? [:]
        let previousCachedPrimary = matchingState?.cachedPrimaryBySource ?? [:]
        let previousUnknownProvenance = matchingState?.unknownProvenanceSourceIDs ?? []

        let effectiveDailyBySource: [String: [UsageRecord]]
        let effectiveHourlyBySource: [String: [HourlyUsage]]
        let effectiveSkippedRecordsBySource: [String: Int]
        let effectiveSourceIDsWithData: Set<String>
        let changedSourceIDs: Set<String>
        if isIncomplete {
            var preservedDaily: [String: [UsageRecord]] = [:]
            var preservedHourly: [String: [HourlyUsage]] = [:]
            for (sourceID, contribution) in previousCachedSupplemental {
                if !contribution.daily.isEmpty {
                    preservedDaily[sourceID] = contribution.daily
                }
                if !contribution.hourly.isEmpty {
                    preservedHourly[sourceID] = contribution.hourly
                }
            }
            effectiveDailyBySource = preservedDaily
            effectiveHourlyBySource = preservedHourly
            effectiveSkippedRecordsBySource = [:]
            effectiveSourceIDsWithData = Set(preservedDaily.keys).union(preservedHourly.keys)
            changedSourceIDs = []
        } else {
            effectiveDailyBySource = dailyBySource
            effectiveHourlyBySource = hourlyBySource
            effectiveSkippedRecordsBySource = skippedRecordsBySource
            effectiveSourceIDsWithData = sourceIDsWithData
            var changed = Set<String>()
            for sourceID in Self.supportedSourceIDs.union(previousDigests.keys) {
                if currentDigests[sourceID] != previousDigests[sourceID] {
                    changed.insert(sourceID)
                }
            }
            changedSourceIDs = changed
        }

        let currentSupplementalBySource: [String: SourceContribution] = Dictionary(
            uniqueKeysWithValues: sourceIDsWithData.map { sourceID in
                (
                    sourceID,
                    SourceContribution(
                        daily: dailyBySource[sourceID] ?? [],
                        hourly: hourlyBySource[sourceID] ?? []
                    )
                )
            }
        )

        let timeZoneID = timeZone.identifier
        let commitAction: @Sendable (
            Set<String>,
            [String: SourceContribution],
            Set<String>,
            Set<String>,
            Set<String>
        ) -> Void = { succeededSourceIDs, primaryContributionsBySource, preservedSupplementalSourceIDs, unknownProvenanceSourceIDs, verifiedPrimarySourceIDs in
            guard let stateFile else { return }
            var nextDigests = previousDigests
            var nextCachedSupplemental = previousCachedSupplemental
            var nextCachedPrimary = previousCachedPrimary
            var nextUnknownProvenance = previousUnknownProvenance

            if !isIncomplete {
                for sourceID in succeededSourceIDs
                    where Self.supportedSourceIDs.contains(sourceID) || nextDigests[sourceID] != nil {
                    nextDigests[sourceID] = currentDigests[sourceID]
                    if let contribution = currentSupplementalBySource[sourceID], !contribution.isEmpty {
                        nextCachedSupplemental[sourceID] = contribution
                    } else {
                        nextCachedSupplemental.removeValue(forKey: sourceID)
                    }
                }
                for sourceID in preservedSupplementalSourceIDs
                    where Self.supportedSourceIDs.contains(sourceID) {
                    if let contribution = currentSupplementalBySource[sourceID], !contribution.isEmpty {
                        nextCachedSupplemental[sourceID] = contribution
                    }
                }
            }

            nextUnknownProvenance.formUnion(unknownProvenanceSourceIDs.intersection(Self.supportedSourceIDs))
            nextUnknownProvenance.subtract(verifiedPrimarySourceIDs)

            let willPersistState = !nextDigests.isEmpty
                || !nextCachedSupplemental.isEmpty
                || !nextCachedPrimary.isEmpty
                || stateFileExisted
            for (sourceID, contribution) in primaryContributionsBySource
                where Self.supportedSourceIDs.contains(sourceID) {
                let hasSupplementalTracking = nextDigests[sourceID] != nil
                    || nextCachedSupplemental[sourceID] != nil
                    || nextCachedPrimary[sourceID] != nil
                    || willPersistState
                if hasSupplementalTracking {
                    nextCachedPrimary[sourceID] = contribution
                }
            }

            let nextState = LedgerState(
                formatVersion: Self.stateFormatVersion,
                timeZoneID: timeZoneID,
                deviceID: deviceID,
                sourceDigests: nextDigests,
                cachedSupplementalBySource: nextCachedSupplemental,
                cachedPrimaryBySource: nextCachedPrimary,
                unknownProvenanceSourceIDs: nextUnknownProvenance
            )
            if let matchingState, matchingState == nextState {
                return
            }
            guard !nextDigests.isEmpty
                || !nextCachedSupplemental.isEmpty
                || !nextCachedPrimary.isEmpty
                || stateFileExisted else {
                return
            }
            try? stateFile.save(nextState)
        }

        return Snapshot(
            dailyBySource: effectiveDailyBySource,
            hourlyBySource: effectiveHourlyBySource,
            skippedRecordsBySource: effectiveSkippedRecordsBySource,
            changedSourceIDs: changedSourceIDs,
            sourceIDsWithData: effectiveSourceIDsWithData,
            isIncomplete: isIncomplete,
            unreadableLedgerCount: unreadableLedgerCount,
            cachedPrimaryBySource: previousCachedPrimary,
            cachedSupplementalBySource: previousCachedSupplemental,
            previouslyMergedSourceIDs: Set(previousDigests.keys).union(previousCachedSupplemental.keys),
            unknownProvenanceSourceIDs: previousUnknownProvenance,
            hasPersistentState: stateFile != nil,
            hasValidState: matchingState != nil,
            commitAction: commitAction
        )
    }

    private struct LedgerState: Codable, Equatable, Sendable {
        var formatVersion: Int
        var timeZoneID: String
        var deviceID: String?
        var sourceDigests: [String: String]
        var cachedSupplementalBySource: [String: SourceContribution]
        var cachedPrimaryBySource: [String: SourceContribution]
        var unknownProvenanceSourceIDs: Set<String>

        init(
            formatVersion: Int,
            timeZoneID: String,
            deviceID: String?,
            sourceDigests: [String: String],
            cachedSupplementalBySource: [String: SourceContribution] = [:],
            cachedPrimaryBySource: [String: SourceContribution] = [:],
            unknownProvenanceSourceIDs: Set<String> = []
        ) {
            self.formatVersion = formatVersion
            self.timeZoneID = timeZoneID
            self.deviceID = deviceID
            self.sourceDigests = sourceDigests
            self.cachedSupplementalBySource = cachedSupplementalBySource
            self.cachedPrimaryBySource = cachedPrimaryBySource
            self.unknownProvenanceSourceIDs = unknownProvenanceSourceIDs
        }

        private enum CodingKeys: String, CodingKey {
            case formatVersion, timeZoneID, deviceID, sourceDigests
            case cachedSupplementalBySource, cachedPrimaryBySource, unknownProvenanceSourceIDs
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            formatVersion = try container.decode(Int.self, forKey: .formatVersion)
            timeZoneID = try container.decode(String.self, forKey: .timeZoneID)
            deviceID = try container.decodeIfPresent(String.self, forKey: .deviceID)
            sourceDigests = try container.decodeIfPresent([String: String].self, forKey: .sourceDigests) ?? [:]
            cachedSupplementalBySource = try container.decodeIfPresent(
                [String: SourceContribution].self,
                forKey: .cachedSupplementalBySource
            ) ?? [:]
            cachedPrimaryBySource = try container.decodeIfPresent(
                [String: SourceContribution].self,
                forKey: .cachedPrimaryBySource
            ) ?? [:]
            unknownProvenanceSourceIDs = try container.decodeIfPresent(
                Set<String>.self,
                forKey: .unknownProvenanceSourceIDs
            ) ?? []
        }
    }

    private enum DecodedLine: Decodable {
        case unsupportedVersion
        case v1(V1Entry)

        private enum CodingKeys: String, CodingKey {
            case schemaVersion
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
            guard schemaVersion == 1 else {
                self = .unsupportedVersion
                return
            }
            self = .v1(try V1Entry(from: decoder))
        }
    }

    private struct V1Entry: Decodable {
        let id: String
        let timestamp: String
        let source: String
        let model: String
        let input: Int64
        let cacheRead: Int64
        let cacheWrite: Int64
        let output: Int64
        let reasoning: Int64
        let cacheWrite1h: Int64
        let reasoningKnown: Bool

        private enum CodingKeys: String, CodingKey {
            case id, timestamp, source, model
            case input, cacheRead, cacheWrite, output, reasoning
            case cacheWrite1h, reasoningKnown
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(String.self, forKey: .id)
            timestamp = try container.decode(String.self, forKey: .timestamp)
            source = try container.decode(String.self, forKey: .source)
            model = try container.decode(String.self, forKey: .model)
            input = try container.decode(Int64.self, forKey: .input)
            cacheRead = try container.decode(Int64.self, forKey: .cacheRead)
            cacheWrite = try container.decode(Int64.self, forKey: .cacheWrite)
            output = try container.decode(Int64.self, forKey: .output)
            reasoning = try container.decode(Int64.self, forKey: .reasoning)
            cacheWrite1h = try container.decodeIfPresent(Int64.self, forKey: .cacheWrite1h) ?? 0
            reasoningKnown = try container.decodeIfPresent(Bool.self, forKey: .reasoningKnown) ?? false
        }
    }

    private struct DailyKey: Hashable {
        let sourceID: String
        let modelID: String
        let day: String
    }

    private struct DailyAccumulator {
        var rawModelID: String
        var counts: TokenCounts
        var eventCount: Int64
    }

    private struct HourlyKey: Hashable {
        let sourceID: String
        let hourStart: Date
    }

    private struct HourlyAccumulator {
        var counts: TokenCounts
        var eventCount: Int64
        var reasoningKnown: Bool
    }

    private static func isAbsentFileError(_ error: NSError) -> Bool {
        if error.domain == NSCocoaErrorDomain,
           error.code == NSFileReadNoSuchFileError || error.code == NSFileNoSuchFileError {
            return true
        }
        if error.domain == NSPOSIXErrorDomain,
           error.code == Int(ENOENT) || error.code == Int(ENOTDIR) {
            return true
        }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isAbsentFileError(underlying)
        }
        return false
    }

    private static func isBlank(_ line: Data.SubSequence) -> Bool {
        line.allSatisfy { $0 == 0x20 || $0 == 0x09 || $0 == 0x0D || $0 == 0x0B || $0 == 0x0C }
    }

    private static func parseTimestamp(_ string: String) -> Date? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let date = fractionalFormatter.date(from: trimmed) { return date }
        if let date = plainFormatter.date(from: trimmed) { return date }
        guard let dot = trimmed.firstIndex(of: ".") else { return nil }
        let remainder = trimmed[trimmed.index(after: dot)...]
        guard let zone = remainder.firstIndex(where: { $0 == "Z" || $0 == "z" || $0 == "+" || $0 == "-" }) else {
            return nil
        }
        let fractionalDigits = remainder[..<zone]
        guard !fractionalDigits.isEmpty, fractionalDigits.allSatisfy({ $0 >= "0" && $0 <= "9" }) else {
            return nil
        }
        return plainFormatter.date(from: String(trimmed[..<dot]) + String(remainder[zone...]))
    }

    private static func digest(
        daily: [UsageRecord],
        hourly: [HourlyUsage],
        skippedRecords: Int
    ) -> String {
        var hasher = SHA256()
        func feed(_ text: String) {
            let bytes = Data(text.utf8)
            var length = UInt64(bytes.count).littleEndian
            withUnsafeBytes(of: &length) { hasher.update(bufferPointer: $0) }
            hasher.update(data: bytes)
        }
        func feed(_ value: Int64) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { hasher.update(bufferPointer: $0) }
        }
        func feed(_ value: Bool) {
            var byte: UInt8 = value ? 1 : 0
            withUnsafeBytes(of: &byte) { hasher.update(bufferPointer: $0) }
        }

        feed("tivano-one-shot-digest/v1")
        feed(Int64(skippedRecords))
        feed(Int64(daily.count))
        for record in daily {
            feed(record.day)
            feed(record.timeZoneID)
            feed(record.deviceID)
            feed(record.sourceID)
            feed(record.modelID)
            feed(record.rawModelID)
            feed(record.counts.input)
            feed(record.counts.cacheRead)
            feed(record.counts.cacheWrite)
            feed(record.counts.output)
            feed(record.counts.reasoning)
            feed(record.counts.uncategorized)
            feed(record.counts.cacheWrite1h)
            feed(record.eventCount)
        }
        feed(Int64(hourly.count))
        for row in hourly {
            feed(Int64(row.hourStart.timeIntervalSince1970.rounded()))
            feed(row.deviceID)
            feed(row.sourceID)
            feed(row.counts.input)
            feed(row.counts.cacheRead)
            feed(row.counts.cacheWrite)
            feed(row.counts.output)
            feed(row.counts.reasoning)
            feed(row.counts.uncategorized)
            feed(row.counts.cacheWrite1h)
            feed(row.eventCount)
            feed(row.reasoningKnown)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
