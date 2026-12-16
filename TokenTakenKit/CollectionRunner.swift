import Foundation

public actor CollectionRunner {
    private let store: SQLiteUsageStore
    private let device: Device
    private let collectors: [any UsageCollector]
    private let supplementalReader: TivanoOneShotUsageReader?

    public init(
        store: SQLiteUsageStore,
        device: Device,
        collectors: [any UsageCollector],
        supplementalReader: TivanoOneShotUsageReader? = nil
    ) {
        self.store = store
        self.device = device
        self.collectors = collectors
        self.supplementalReader = supplementalReader
    }

    public func runAll(now: Date = .now) async -> [SourceHealth] {
        guard !Task.isCancelled else { return [] }
        let previous: [String: SourceHealth]
        // Every device's rows, so an account-scoped source can read back the rows it stored under the account id.
        let cachedDaily: [UsageRecord]
        let cachedHourly: [HourlyUsage]
        let accountDeviceIDs: Set<String>
        do {
            previous = Dictionary(try store.health().map { ($0.sourceID, $0) }, uniquingKeysWith: { first, _ in first })
            cachedDaily = try store.records()
            cachedHourly = try store.hourly()
            accountDeviceIDs = Set(store.devices.filter { $0.kind == .account }.map(\.id))
        } catch {
            let message = Self.sanitizeErrorMessage(Self.message(for: error))
            return collectors.flatMap(\.sourceIDs).map {
                SourceHealth(sourceID: $0, lastAttempt: now, errorMessage: message, state: .failed)
            }
        }
        let supplemental = supplementalReader?.read(deviceID: device.id, now: now)
        var outcomes = await collectAll()
        guard !Task.isCancelled, !outcomes.contains(where: \.cancelled) else { return [] }
        if let changedSupplemental = supplemental?.changedSourceIDs, !changedSupplemental.isEmpty {
            for (index, collector) in collectors.enumerated() {
                guard let batch = outcomes[index].batch else { continue }
                let forced = batch.unchangedSourceIDs.intersection(changedSupplemental)
                guard !forced.isEmpty else { continue }
                let recollected = await Self.collectOne(collector, index: index, forcedSourceIDs: forced)
                if recollected.cancelled || Task.isCancelled { return [] }
                outcomes[index] = recollected
            }
        }
        do {
            try store.upsert(device: device)
        } catch {
            let message = Self.sanitizeErrorMessage(Self.message(for: error))
            return collectors.flatMap(\.sourceIDs).map {
                SourceHealth(sourceID: $0, lastAttempt: now, errorMessage: message, state: .failed)
            }
        }
        // An account-scoped collector reports the device its rows belong to: the account, not this Mac (ADR-0010).
        var accountDevices: [String: Device] = [:]
        var accountUpsertErrors: [String: String] = [:]
        for (collector, outcome) in zip(collectors, outcomes) {
            guard let accountDevice = outcome.batch?.accountDevice else { continue }
            let message: String?
            do {
                try store.upsert(device: accountDevice)
                message = nil
            } catch {
                message = Self.message(for: error)
            }
            for sourceID in collector.sourceIDs {
                accountDevices[sourceID] = accountDevice
                if let message { accountUpsertErrors[sourceID] = message }
            }
        }
        var results: [SourceHealth] = []
        var supplementalSucceededSourceIDs = Set<String>()
        var preservedSupplementalSourceIDs = Set<String>()
        var primaryContributionsBySource: [String: TivanoOneShotUsageReader.SourceContribution] = [:]
        var unknownProvenanceSourceIDs = Set<String>()
        var verifiedPrimarySourceIDs = Set<String>()
        var processedSupportedSourceIDs = Set<String>()
        for (collector, outcome) in zip(collectors, outcomes) {
            var allStored = outcome.batch != nil
            for sourceID in collector.sourceIDs {
                let existing = previous[sourceID]
                let targetDeviceID = accountDevices[sourceID]?.id ?? device.id
                let isSupplementalSupported = supplemental != nil
                    && TivanoOneShotUsageReader.supportedSourceIDs.contains(sourceID)
                if isSupplementalSupported {
                    processedSupportedSourceIDs.insert(sourceID)
                }
                let supplementalIncomplete = isSupplementalSupported && (supplemental?.isIncomplete == true)
                let suppDaily = supplemental?.dailyBySource[sourceID] ?? []
                let suppHourly = supplemental?.hourlyBySource[sourceID] ?? []
                let suppSkipped = supplemental?.skippedRecordsBySource[sourceID] ?? 0
                let cached: [UsageRecord]
                let cachedHourlyRows: [HourlyUsage]
                if let accountDeviceID = accountDevices[sourceID]?.id {
                    cached = cachedDaily.filter { $0.deviceID == accountDeviceID && $0.sourceID == sourceID }
                    cachedHourlyRows = cachedHourly.filter { $0.deviceID == accountDeviceID && $0.sourceID == sourceID }
                } else if SourceCatalog.accountSourceIDs.contains(sourceID) {
                    cached = cachedDaily.filter { accountDeviceIDs.contains($0.deviceID) && $0.sourceID == sourceID }
                    cachedHourlyRows = cachedHourly.filter { accountDeviceIDs.contains($0.deviceID) && $0.sourceID == sourceID }
                } else {
                    cached = cachedDaily.filter { $0.deviceID == device.id && $0.sourceID == sourceID }
                    cachedHourlyRows = cachedHourly.filter { $0.deviceID == device.id && $0.sourceID == sourceID }
                }
                let cachedCount = cached.count
                let cachedNonZeroHourly = cachedHourlyRows.filter { $0.counts.total > 0 || $0.eventCount > 0 }
                // "Unavailable" protects cached data; a missing source with nothing cached is simply not installed,
                // even if an older build recorded a successful empty collection for it. Zero-coverage hourly rows
                // carry no tokens and no events, so they do not count as history on their own.
                let hasHistory = cachedCount > 0 || !cachedNonZeroHourly.isEmpty
                let hadUnknownProvenance = isSupplementalSupported
                    && hasHistory
                    && supplemental?.cachedPrimaryBySource[sourceID] == nil
                    && (supplemental?.hasValidState != true
                        || supplemental?.unknownProvenanceSourceIDs.contains(sourceID) == true)
                var health: SourceHealth
                if let message = accountUpsertErrors[sourceID] {
                    health = failedHealth(sourceID: sourceID, existing: existing, cachedRecordCount: cachedCount,
                        now: now, message: message, state: .failed)
                } else if let batch = outcome.batch {
                    if batch.unchangedSourceIDs.contains(sourceID) {
                        // Unchanged inputs: daily_usage already holds the cached rows, so avoid rewriting them;
                        // only update hourly_usage when the 48h window or zero-coverage rows actually change.
                        let skipped = existing?.skippedRecords ?? 0
                        let cachedBatch = CollectionBatch(
                            daily: [],
                            hourly: cachedHourlyRows,
                            skippedRecords: skipped
                        )
                        do {
                            let scoped = sourceBatch(
                                cachedBatch,
                                sourceID: sourceID,
                                deviceID: targetDeviceID,
                                now: now,
                                padZeroCoverage: !supplementalIncomplete
                            )
                            let hourlyUnchanged = cachedHourlyRows.allSatisfy { $0.deviceID == targetDeviceID }
                                && cachedHourlyRows.sorted { $0.hourStart < $1.hourStart } == scoped.batch.hourly
                            if !hourlyUnchanged {
                                // Cached re-store advances the 48h window without touching daily_usage or hourly_history (ADR-0015).
                                try store.replace(batch: scoped.batch, sourceID: sourceID, deviceID: targetDeviceID,
                                    appliesEpoch: false)
                            }
                            health = SourceHealth(sourceID: sourceID, lastAttempt: now, lastSuccess: now,
                                recordCount: cachedCount, skippedRecords: skipped)
                        } catch {
                            health = failedHealth(sourceID: sourceID, existing: existing, cachedRecordCount: cachedCount,
                                now: now, message: Self.message(for: error), state: .failed)
                        }
                    } else if batch.unavailableSourceIDs.contains(sourceID) {
                        let unavailableMessage = CollectorError.sourceUnavailable.errorDescription ?? "Source data is unavailable"
                        health = storeUnavailablePrimaryWithSupplemental(
                            sourceID: sourceID,
                            targetDeviceID: targetDeviceID,
                            existing: existing,
                            cached: cached,
                            cachedNonZeroHourly: cachedNonZeroHourly,
                            hasHistory: hasHistory,
                            supplemental: supplemental,
                            supplementalIncomplete: supplementalIncomplete,
                            suppDaily: suppDaily,
                            suppHourly: suppHourly,
                            suppSkipped: suppSkipped,
                            now: now,
                            unavailableMessage: unavailableMessage,
                            primaryContributionsBySource: &primaryContributionsBySource,
                            preservedSupplementalSourceIDs: &preservedSupplementalSourceIDs
                        )
                    } else if let message = batch.failedSourceIDs[sourceID] {
                        health = failedHealth(sourceID: sourceID, existing: existing, cachedRecordCount: cachedCount,
                            now: now, message: message, state: .failed)
                    } else {
                        let primaryDaily = batch.daily.filter { $0.sourceID == sourceID }
                        let primaryHourly = batch.hourly.filter { $0.sourceID == sourceID }
                        let hasCachedSupplemental = supplemental?.cachedSupplementalBySource[sourceID] != nil
                        let hadPreviouslyMergedSupplemental = supplemental?.previouslyMergedSourceIDs.contains(sourceID) == true
                        let hasUnknownProvenance = supplemental?.hasValidState != true
                            || supplemental?.unknownProvenanceSourceIDs.contains(sourceID) == true
                        let lacksPreservedSupplementalOnReadError = supplementalIncomplete
                            && !hasCachedSupplemental
                            && (hadPreviouslyMergedSupplemental
                                || (hasUnknownProvenance && hasHistory))
                        if lacksPreservedSupplementalOnReadError {
                            health = failedHealth(
                                sourceID: sourceID,
                                existing: existing,
                                cachedRecordCount: cachedCount,
                                now: now,
                                message: "Could not read Tivano one-shot usage ledger",
                                state: .failed
                            )
                        } else {
                            let mergedDaily = suppDaily.isEmpty ? primaryDaily : Self.mergeDaily(primaryDaily + suppDaily)
                            let mergedHourly = suppHourly.isEmpty ? primaryHourly : primaryHourly + suppHourly
                            let mergedSkipped = batch.skippedRecords + suppSkipped
                            if mergedDaily.isEmpty && mergedHourly.isEmpty {
                                // An installed source with no usage yet is healthy. Once it has history, an empty
                                // result is treated as a failure so a parser regression cannot erase stored usage.
                                health = hasHistory
                                    ? failedHealth(sourceID: sourceID, existing: existing, cachedRecordCount: cachedCount,
                                        now: now, message: "Collection produced no source data", state: .failed)
                                    : SourceHealth(sourceID: sourceID, lastAttempt: now, lastSuccess: now,
                                        recordCount: 0, skippedRecords: 0)
                                if health.state == .ok && isSupplementalSupported {
                                    primaryContributionsBySource[sourceID] = TivanoOneShotUsageReader.SourceContribution()
                                    verifiedPrimarySourceIDs.insert(sourceID)
                                }
                            } else {
                                do {
                                    // Move legacy account rows under the new ID first, so the batch is then merged
                                    // against them with the normal floor and authoritative rules.
                                    if accountDevices[sourceID] != nil {
                                        for supersededID in batch.supersededAccountDeviceIDs where supersededID != targetDeviceID {
                                            try store.migrateAccountDevice(from: supersededID, to: targetDeviceID, sourceID: sourceID)
                                        }
                                    }
                                    let effectiveBatch = CollectionBatch(
                                        daily: mergedDaily,
                                        hourly: mergedHourly,
                                        skippedRecords: mergedSkipped
                                    )
                                    let scoped = sourceBatch(
                                        effectiveBatch,
                                        sourceID: sourceID,
                                        deviceID: targetDeviceID,
                                        now: now,
                                        padZeroCoverage: !supplementalIncomplete
                                    )
                                    try store.replace(batch: scoped.batch, sourceID: sourceID, deviceID: targetDeviceID,
                                        authoritative: batch.authoritativeSourceIDs.contains(sourceID) && !supplementalIncomplete,
                                        hourlyHistory: scoped.hourlyHistory)
                                    if isSupplementalSupported {
                                        let normalizedPrimaryHourly = Self.mergeHours(
                                            primaryHourly.filter { $0.counts.total > 0 || $0.eventCount > 0 }
                                        ).values.sorted { $0.hourStart < $1.hourStart }
                                        let observedPrimary = TivanoOneShotUsageReader.SourceContribution(
                                            daily: Self.mergeDaily(primaryDaily),
                                            hourly: normalizedPrimaryHourly
                                        )
                                        if batch.skippedRecords == 0 {
                                            primaryContributionsBySource[sourceID] = observedPrimary
                                            verifiedPrimarySourceIDs.insert(sourceID)
                                        } else if let baselinePrimary = knownPrimaryBaseline(
                                            sourceID: sourceID,
                                            cached: cached,
                                            cachedNonZeroHourly: cachedNonZeroHourly,
                                            hasHistory: hasHistory,
                                            supplemental: supplemental
                                        ) {
                                            primaryContributionsBySource[sourceID] = Self.mergePrimaryContributionFloor(
                                                previous: baselinePrimary,
                                                incoming: observedPrimary
                                            )
                                        }
                                    }
                                    health = SourceHealth(sourceID: sourceID, lastAttempt: now, lastSuccess: now,
                                        recordCount: scoped.batch.daily.count, skippedRecords: mergedSkipped)
                                } catch {
                                    health = failedHealth(sourceID: sourceID, existing: existing, cachedRecordCount: cachedCount,
                                        now: now, message: Self.message(for: error), state: .failed)
                                }
                            }
                        }
                    }
                } else if outcome.unavailable {
                    health = storeUnavailablePrimaryWithSupplemental(
                        sourceID: sourceID,
                        targetDeviceID: targetDeviceID,
                        existing: existing,
                        cached: cached,
                        cachedNonZeroHourly: cachedNonZeroHourly,
                        hasHistory: hasHistory,
                        supplemental: supplemental,
                        supplementalIncomplete: supplementalIncomplete,
                        suppDaily: suppDaily,
                        suppHourly: suppHourly,
                        suppSkipped: suppSkipped,
                        now: now,
                        unavailableMessage: outcome.errorMessage ?? "Source data is unavailable",
                        primaryContributionsBySource: &primaryContributionsBySource,
                        preservedSupplementalSourceIDs: &preservedSupplementalSourceIDs
                    )
                } else {
                    health = failedHealth(sourceID: sourceID, existing: existing, cachedRecordCount: cachedCount,
                        now: now, message: outcome.errorMessage ?? "Collection failed", state: .failed)
                }
                if let errorMessage = health.errorMessage {
                    health.errorMessage = Self.sanitizeErrorMessage(errorMessage)
                }
                // Unavailable sources keep their cache and are left out of collector state, so they do not block it.
                if health.state == .failed { allStored = false }
                do {
                    try store.record(health: health)
                } catch {
                    let prior = health.errorMessage.map { $0 + "; " } ?? ""
                    health.errorMessage = Self.sanitizeErrorMessage(
                        prior + "Could not persist source health: " + Self.message(for: error)
                    )
                    health.state = .failed
                }
                results.append(health)
                if health.state == .ok || health.state == .notInstalled {
                    supplementalSucceededSourceIDs.insert(sourceID)
                }
                if isSupplementalSupported {
                    if !hasHistory && (health.state == .ok || health.state == .notInstalled) {
                        verifiedPrimarySourceIDs.insert(sourceID)
                    }
                    if hadUnknownProvenance && !verifiedPrimarySourceIDs.contains(sourceID) {
                        unknownProvenanceSourceIDs.insert(sourceID)
                    }
                }
            }
            if allStored, let commits = outcome.batch?.stateCommits {
                // A failed commit only costs a full collection next time.
                for commit in commits { try? commit() }
            }
        }
        if let supplemental, !supplemental.hasValidState {
            for sourceID in TivanoOneShotUsageReader.supportedSourceIDs.subtracting(processedSupportedSourceIDs) {
                let hasStoredDaily = cachedDaily.contains { $0.deviceID == device.id && $0.sourceID == sourceID }
                let hasStoredHourly = cachedHourly.contains {
                    $0.deviceID == device.id && $0.sourceID == sourceID && ($0.counts.total > 0 || $0.eventCount > 0)
                }
                if hasStoredDaily || hasStoredHourly {
                    unknownProvenanceSourceIDs.insert(sourceID)
                }
            }
        }
        supplemental?.commit(
            succeededSourceIDs: supplementalSucceededSourceIDs,
            primaryContributionsBySource: primaryContributionsBySource,
            preservedSupplementalSourceIDs: preservedSupplementalSourceIDs,
            unknownProvenanceSourceIDs: unknownProvenanceSourceIDs,
            verifiedPrimarySourceIDs: verifiedPrimarySourceIDs
        )
        return results
    }

    private func storeUnavailablePrimaryWithSupplemental(
        sourceID: String,
        targetDeviceID: String,
        existing: SourceHealth?,
        cached: [UsageRecord],
        cachedNonZeroHourly: [HourlyUsage],
        hasHistory: Bool,
        supplemental: TivanoOneShotUsageReader.Snapshot?,
        supplementalIncomplete: Bool,
        suppDaily: [UsageRecord],
        suppHourly: [HourlyUsage],
        suppSkipped: Int,
        now: Date,
        unavailableMessage: String,
        primaryContributionsBySource: inout [String: TivanoOneShotUsageReader.SourceContribution],
        preservedSupplementalSourceIDs: inout Set<String>
    ) -> SourceHealth {
        let cachedCount = cached.count
        let hasSupp = !suppDaily.isEmpty || !suppHourly.isEmpty
        guard hasSupp, !supplementalIncomplete else {
            return unavailableHealth(
                sourceID: sourceID,
                existing: existing,
                cachedRecordCount: cachedCount,
                hasHistory: hasHistory,
                now: now,
                message: unavailableMessage
            )
        }

        guard let preservedPrimary = knownPrimaryBaseline(
            sourceID: sourceID,
            cached: cached,
            cachedNonZeroHourly: cachedNonZeroHourly,
            hasHistory: hasHistory,
            supplemental: supplemental
        ) else {
            // Without valid state proving the cache is primary-only, existing rows may already
            // include supplemental usage; preserve cached history untouched until primary recovers.
            return unavailableHealth(
                sourceID: sourceID,
                existing: existing,
                cachedRecordCount: cachedCount,
                hasHistory: true,
                now: now,
                message: unavailableMessage
            )
        }

        let mergedDaily = preservedPrimary.daily.isEmpty
            ? suppDaily
            : Self.mergeDaily(preservedPrimary.daily + suppDaily)
        let mergedHourly = preservedPrimary.hourly.isEmpty
            ? suppHourly
            : preservedPrimary.hourly + suppHourly
        let supplementalBatch = CollectionBatch(
            daily: mergedDaily,
            hourly: mergedHourly,
            skippedRecords: suppSkipped
        )
        let hasPrimaryHistory = !preservedPrimary.isEmpty
        do {
            let scoped = sourceBatch(
                supplementalBatch,
                sourceID: sourceID,
                deviceID: targetDeviceID,
                now: now,
                padZeroCoverage: !hasPrimaryHistory
            )
            try store.replace(
                batch: scoped.batch,
                sourceID: sourceID,
                deviceID: targetDeviceID,
                authoritative: false,
                hourlyHistory: scoped.hourlyHistory
            )
            primaryContributionsBySource[sourceID] = preservedPrimary
            if hasPrimaryHistory {
                preservedSupplementalSourceIDs.insert(sourceID)
                return unavailableHealth(
                    sourceID: sourceID,
                    existing: existing,
                    cachedRecordCount: max(cachedCount, scoped.batch.daily.count),
                    hasHistory: true,
                    now: now,
                    message: unavailableMessage
                )
            }
            return SourceHealth(
                sourceID: sourceID,
                lastAttempt: now,
                lastSuccess: now,
                recordCount: scoped.batch.daily.count,
                skippedRecords: suppSkipped
            )
        } catch {
            return failedHealth(
                sourceID: sourceID,
                existing: existing,
                cachedRecordCount: cachedCount,
                now: now,
                message: Self.message(for: error),
                state: .failed
            )
        }
    }

    private func knownPrimaryBaseline(
        sourceID: String,
        cached: [UsageRecord],
        cachedNonZeroHourly: [HourlyUsage],
        hasHistory: Bool,
        supplemental: TivanoOneShotUsageReader.Snapshot?
    ) -> TivanoOneShotUsageReader.SourceContribution? {
        if let persisted = supplemental?.cachedPrimaryBySource[sourceID] {
            return persisted
        }
        if !hasHistory {
            return TivanoOneShotUsageReader.SourceContribution()
        }
        if supplemental?.hasValidState == true,
           supplemental?.previouslyMergedSourceIDs.contains(sourceID) != true,
           supplemental?.unknownProvenanceSourceIDs.contains(sourceID) != true {
            // A valid state file with no prior supplemental merge or unknown-provenance flag
            // proves existing SQLite history came purely from the primary collector.
            return TivanoOneShotUsageReader.SourceContribution(
                daily: Self.mergeDaily(cached),
                hourly: Self.mergeHours(cachedNonZeroHourly).values.sorted { $0.hourStart < $1.hourStart }
            )
        }
        return nil
    }

    private static func mergePrimaryContributionFloor(
        previous: TivanoOneShotUsageReader.SourceContribution,
        incoming: TivanoOneShotUsageReader.SourceContribution
    ) -> TivanoOneShotUsageReader.SourceContribution {
        let previousDays = Dictionary(grouping: previous.daily, by: \.day)
        let incomingDays = Dictionary(grouping: incoming.daily, by: \.day)
        var mergedDaily: [UsageRecord] = []
        for day in Set(previousDays.keys).union(incomingDays.keys).sorted() {
            switch (previousDays[day], incomingDays[day]) {
            case (let prev?, nil):
                mergedDaily.append(contentsOf: prev)
            case (nil, let next?):
                mergedDaily.append(contentsOf: next)
            case (let prev?, let next?):
                let prevTotal = prev.reduce(Int64(0)) { $0 + $1.counts.total }
                let nextTotal = next.reduce(Int64(0)) { $0 + $1.counts.total }
                let prevEvents = prev.reduce(Int64(0)) { $0 + $1.eventCount }
                let nextEvents = next.reduce(Int64(0)) { $0 + $1.eventCount }
                if nextTotal > prevTotal || (nextTotal == prevTotal && nextEvents > prevEvents) {
                    mergedDaily.append(contentsOf: next)
                } else {
                    mergedDaily.append(contentsOf: prev)
                }
            case (nil, nil):
                break
            }
        }

        let previousHours = Self.mergeHours(previous.hourly.filter { $0.counts.total > 0 || $0.eventCount > 0 })
        let incomingHours = Self.mergeHours(incoming.hourly.filter { $0.counts.total > 0 || $0.eventCount > 0 })
        var mergedHourly: [HourlyUsage] = []
        for hourStart in Set(previousHours.keys).union(incomingHours.keys).sorted() {
            switch (previousHours[hourStart], incomingHours[hourStart]) {
            case (let prev?, nil):
                mergedHourly.append(prev)
            case (nil, let next?):
                mergedHourly.append(next)
            case (let prev?, let next?):
                if next.counts.total > prev.counts.total
                    || (next.counts.total == prev.counts.total && next.eventCount > prev.eventCount) {
                    mergedHourly.append(next)
                } else {
                    mergedHourly.append(prev)
                }
            case (nil, nil):
                break
            }
        }

        return TivanoOneShotUsageReader.SourceContribution(
            daily: Self.mergeDaily(mergedDaily),
            hourly: mergedHourly
        )
    }

    private static let dailyOnlySourceIDs: Set<String> = ["deepseek-cli"]

    private struct ScopedBatch {
        let batch: CollectionBatch
        let hourlyHistory: [HourlyUsage]
    }

    private func sourceBatch(
        _ batch: CollectionBatch,
        sourceID: String,
        deviceID: String,
        now: Date,
        padZeroCoverage: Bool = true
    ) -> ScopedBatch {
        let calendar = Calendar.current
        let currentHour = calendar.dateInterval(of: .hour, for: now)!.start
        let cutoff = currentHour.addingTimeInterval(-47 * 3_600)
        let mergedAll = Self.mergeHours(batch.hourly.filter {
            $0.sourceID == sourceID && $0.hourStart <= currentHour
        })
        var hours = mergedAll.filter { $0.key >= cutoff }
        // Persist coverage as zero rows only after a complete successful read for sources that emit hourly data,
        // never after a failure or for daily-only sources.
        if padZeroCoverage && batch.skippedRecords == 0 && !Self.dailyOnlySourceIDs.contains(sourceID) {
            for offset in 0..<48 {
                let start = currentHour.addingTimeInterval(Double(-offset) * 3_600)
                if hours[start] == nil {
                    hours[start] = HourlyUsage(hourStart: start, deviceID: deviceID, sourceID: sourceID,
                        counts: .zero, eventCount: 0,
                        reasoningKnown: ["zcode", "pi", "omp", "antigravity", "mcode", "cursor", "grok", "gemini"].contains(sourceID))
                }
            }
        }
        let hourlyHistory = mergedAll.values
            .filter { $0.counts.total > 0 || $0.eventCount > 0 }
            .sorted { $0.hourStart < $1.hourStart }
        let scoped = CollectionBatch(
            daily: batch.daily.filter { $0.sourceID == sourceID },
            hourly: hours.values.sorted { $0.hourStart < $1.hourStart },
            skippedRecords: batch.skippedRecords
        )
        return ScopedBatch(batch: scoped, hourlyHistory: hourlyHistory)
    }

    private struct DailyMergeKey: Hashable {
        let deviceID: String
        let sourceID: String
        let modelID: String
        let day: String
    }

    private static func mergeDaily(_ rows: [UsageRecord]) -> [UsageRecord] {
        var merged: [DailyMergeKey: UsageRecord] = [:]
        var order: [DailyMergeKey] = []
        for row in rows {
            let key = DailyMergeKey(
                deviceID: row.deviceID,
                sourceID: row.sourceID,
                modelID: row.modelID,
                day: row.day
            )
            if var existing = merged[key] {
                existing.counts += row.counts
                existing.eventCount += row.eventCount
                merged[key] = existing
            } else {
                order.append(key)
                merged[key] = row
            }
        }
        return order.compactMap { merged[$0] }.sorted {
            if $0.day != $1.day { return $0.day < $1.day }
            if $0.sourceID != $1.sourceID { return $0.sourceID < $1.sourceID }
            if $0.modelID != $1.modelID { return $0.modelID < $1.modelID }
            return $0.deviceID < $1.deviceID
        }
    }

    private static func mergeHours(_ rows: [HourlyUsage]) -> [Date: HourlyUsage] {
        Dictionary(grouping: rows, by: \.hourStart).mapValues { group in
            var row = group[0]
            for other in group.dropFirst() {
                row.counts += other.counts
                row.eventCount += other.eventCount
                row.reasoningKnown = row.reasoningKnown && other.reasoningKnown
            }
            return row
        }
    }

    private static func collectOne(
        _ collector: any UsageCollector,
        index: Int,
        forcedSourceIDs: Set<String>
    ) async -> Outcome {
        do {
            try Task.checkCancellation()
            let batch = forcedSourceIDs.isEmpty
                ? try await collector.collect()
                : try await collector.collect(forcedSourceIDs: forcedSourceIDs)
            try Task.checkCancellation()
            return Outcome(index: index, batch: batch, errorMessage: nil, unavailable: false, cancelled: false)
        } catch is CancellationError {
            return Outcome(index: index, batch: nil, errorMessage: nil, unavailable: false, cancelled: true)
        } catch {
            if Task.isCancelled {
                return Outcome(index: index, batch: nil, errorMessage: nil, unavailable: false, cancelled: true)
            }
            let unavailable: Bool
            if let error = error as? CollectorError, case .sourceUnavailable = error { unavailable = true }
            else { unavailable = false }
            return Outcome(
                index: index, batch: nil, errorMessage: Self.message(for: error),
                unavailable: unavailable, cancelled: false
            )
        }
    }

    private func collectAll() async -> [Outcome] {
        let collectors = collectors
        return await withTaskGroup(of: Outcome.self) { group in
            for (index, collector) in collectors.enumerated() {
                group.addTask {
                    await Self.collectOne(collector, index: index, forcedSourceIDs: [])
                }
            }
            var indexed: [Int: Outcome] = [:]
            for await outcome in group {
                if outcome.cancelled {
                    group.cancelAll()
                }
                indexed[outcome.index] = outcome
            }
            return collectors.indices.compactMap { indexed[$0] }
        }
    }

    private func unavailableHealth(
        sourceID: String,
        existing: SourceHealth?,
        cachedRecordCount: Int,
        hasHistory: Bool,
        now: Date,
        message: String
    ) -> SourceHealth {
        guard hasHistory else {
            return SourceHealth(sourceID: sourceID, lastAttempt: now, state: .notInstalled)
        }
        return failedHealth(
            sourceID: sourceID, existing: existing, cachedRecordCount: cachedRecordCount,
            now: now, message: message, state: .unavailable
        )
    }

    private func failedHealth(
        sourceID: String,
        existing: SourceHealth?,
        cachedRecordCount: Int,
        now: Date,
        message: String,
        state: SourceHealth.State
    ) -> SourceHealth {
        SourceHealth(sourceID: sourceID, lastAttempt: now, lastSuccess: existing?.lastSuccess,
            recordCount: existing?.recordCount ?? cachedRecordCount, errorMessage: Self.sanitizeErrorMessage(message),
            skippedRecords: existing?.skippedRecords ?? 0, state: state)
    }

    public static func sanitizeErrorMessage(_ message: String) -> String {
        let trimSet = CharacterSet(charactersIn: "\"'“”‘’()[]{},;:")
        var kept: [String] = []
        var inPath = false
        for rawToken in message.split(whereSeparator: \.isWhitespace) {
            let token = String(rawToken)
            let core = token.trimmingCharacters(in: trimSet)
            let isPath = core.contains("/Users/")
                || core.hasPrefix("/")
                || core.hasPrefix("~")
                || core.hasPrefix("file://")
                || (inPath && core.contains("/"))
            if isPath {
                inPath = true
            } else {
                inPath = false
                kept.append(token)
            }
        }
        var sanitized = kept.joined(separator: " ")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ":-;")))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while sanitized.contains("  ") {
            sanitized = sanitized.replacingOccurrences(of: "  ", with: " ")
        }
        return sanitized.isEmpty ? "Collection failed" : sanitized
    }

    private static func message(for error: Error) -> String {
        if let localized = error as? LocalizedError, let description = localized.errorDescription { return description }
        return String(describing: error)
    }

    private struct Outcome: Sendable {
        let index: Int
        let batch: CollectionBatch?
        let errorMessage: String?
        let unavailable: Bool
        let cancelled: Bool
    }
}
