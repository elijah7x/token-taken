import Foundation
import Observation
import SwiftUI
import TokenTakenKit

enum MobileReportRemovalFailure: Equatable, Sendable {
    case iCloudUnavailable
    case failed(String)
}

@Observable
@MainActor
final class AppModel {
    var period: Period {
        get { selectedPeriod }
        set {
            guard newValue != selectedPeriod else { return }
            selectedPeriod = newValue
            refresh()
        }
    }

    private(set) var summary: UsageSummary
    private(set) var todaySummary: UsageSummary
    private(set) var lensBuckets: [LensBucket] = []
    private var cachedLensBuckets: [Period: [LensBucket]] = [:]
    private(set) var storageError: String?
    /// Set when the last read failed; the previous numbers stay on screen instead of partial ones.
    private(set) var readError: String?
    /// Set when removing a retired or disabled iPhone report failed and awaits retry.
    private(set) var mobileReportRemovalFailure: MobileReportRemovalFailure?

    struct DataIssues {
        let failed: Int
        let unavailable: Int
        let stale: Int
        let skippedRecords: Int
        /// Other Macs whose synced data is partial or unavailable; `staleDevices` is retained for introspection only.
        let unavailableDevices: Int
        let partialDevices: Int
        let notablePartialDevices: Int
        let staleDevices: Int
        var devices: Int { unavailableDevices + partialDevices }
        let isPartial: Bool
        var count: Int { failed + unavailable + stale }
        var hasSevereIssue: Bool { failed + unavailable + unavailableDevices > 0 }

        var remoteIssueNote: LocalizedStringKey? {
            if unavailableDevices > 0 {
                return unavailableDevices == 1 ? "1 Mac unavailable" : "\(unavailableDevices) Macs unavailable"
            }
            if notablePartialDevices > 0 {
                return notablePartialDevices == 1 ? "1 Mac partially synced" : "\(notablePartialDevices) Macs partially synced"
            }
            return nil
        }
    }

    var remoteDevices: [RemoteDeviceStatus] {
        #if DEBUG
        if !syntheticRemoteDevices.isEmpty { return syntheticRemoteDevices }
        #endif
        guard settings?.syncEnabled == true else { return [] }
        return refreshCoordinator?.remoteSnapshots.map(\.status) ?? []
    }

    /// Other Macs only. Account devices (Grok Build desktop account usage) are an internal dedup unit:
    /// their usage counts in every total and harness row, but they are never listed as a device.
    var remoteMacs: [RemoteDeviceStatus] {
        remoteDevices.filter { deviceKind(for: $0.deviceID) == .mac }
    }

    /// `account` devices stand for one account across every Mac that published it, not for a Mac.
    func deviceKind(for deviceID: String) -> DeviceKind {
        if let device = refreshCoordinator?.remoteSnapshots.first(where: { $0.device.id == deviceID })?.device {
            return device.kind
        }
        if let device = summary.devices.first(where: { $0.id == deviceID }) {
            return device.kind
        }
        return .mac
    }

    var dataIssues: DataIssues {
        dataIssues(now: .now)
    }

    func dataIssues(now: Date) -> DataIssues {
        let health = refreshCoordinator?.health.map { $0.markingStale(now: now) } ?? []
        var failed = 0
        var unavailable = 0
        var stale = 0
        for entry in health {
            switch entry.state {
            case .failed: failed += 1
            case .unavailable: unavailable += 1
            case .stale: stale += 1
            case .ok, .notInstalled: break
            }
        }
        var unavailableDevices = 0
        var partialDevices = 0
        var notablePartialDevices = 0
        var staleDevices = 0
        for remote in remoteDevices where deviceKind(for: remote.deviceID) == .mac {
            switch remote.presentationState(now: now) {
            case .unavailable: unavailableDevices += 1
            case .partial:
                partialDevices += 1
                if !remote.hasOnlyMinorPartialGaps {
                    notablePartialDevices += 1
                }
            case .stale: staleDevices += 1
            case .ok: break
            }
        }
        let devices = unavailableDevices + partialDevices
        let skipped = health.reduce(0) { $0 + $1.skippedRecords }
        return DataIssues(
            failed: failed,
            unavailable: unavailable,
            stale: stale,
            skippedRecords: skipped,
            unavailableDevices: unavailableDevices,
            partialDevices: partialDevices,
            notablePartialDevices: notablePartialDevices,
            staleDevices: staleDevices,
            isPartial: failed + unavailable + stale + devices > 0 || skipped > 0 || storageError != nil || readError != nil
                || hasSyncBackendIssue
        )
    }

    var hasSyncBackendIssue: Bool {
        settings?.syncEnabled == true && (refreshCoordinator?.syncFailed == true || refreshCoordinator?.syncBackendAvailable == false)
    }

    var hasEngineIssue: Bool {
        guard let refreshCoordinator else { return false }
        if case .found = refreshCoordinator.engineStatus { return false }
        return true
    }

    var hasSevereStatusIssue: Bool {
        hasEngineIssue
            || storageError != nil
            || readError != nil
            || dataIssues.hasSevereIssue
            || hasSyncBackendIssue
    }

    func aggregatedPartialReasons(now: Date = .now) -> Set<RemoteDeviceStatus.PartialReason> {
        var reasons: Set<RemoteDeviceStatus.PartialReason> = []
        for remote in remoteDevices where deviceKind(for: remote.deviceID) == .mac {
            switch remote.presentationState(now: now) {
            case .partial:
                if remote.partialReasons.isEmpty {
                    reasons.insert(.sourceStaleOrUnavailable)
                } else {
                    reasons.formUnion(remote.partialReasons)
                }
            case .ok, .stale, .unavailable:
                break
            }
        }
        let issues = dataIssues(now: now)
        if issues.skippedRecords > 0 {
            reasons.insert(.sourceSkipped)
        }
        if issues.stale > 0 {
            reasons.insert(.sourceStaleOrUnavailable)
        }
        return reasons
    }

    /// Computed when data loads, never from a view body: checking the store reads every record.
    private(set) var isEmpty = true

    /// Timestamp of the most recent completed scan or successful refresh, shared across status views.
    var lastUpdated: Date? {
        refreshCoordinator?.lastCompletedScan ?? refreshCoordinator?.lastRefresh
    }

    var statusText: LocalizedStringKey {
        if storageError != nil || readError != nil {
            return "Storage unavailable"
        }
        guard let refreshCoordinator else {
            return "Not updated yet"
        }
        if refreshCoordinator.isRefreshing {
            return "Updating…"
        }
        switch refreshCoordinator.engineStatus {
        case .found:
            break
        case .missing:
            return "Collection engine not found"
        case .invalidOverride:
            return "Invalid engine override"
        }
        if let lastScan = lastUpdated {
            // Collection finishes a moment after the view samples `.now`; never phrase it as future time.
            if Date.now.timeIntervalSince(lastScan) < 60 { return "Updated · just now" }
            let relative = Self.relativeFormatter.localizedString(for: lastScan, relativeTo: .now)
            return "Updated · \(relative)"
        }
        return "Not updated yet"
    }

    private var selectedPeriod: Period
    @ObservationIgnored private let settings: AppSettings?
    @ObservationIgnored private let fixedStore: (any UsageStore)?
    @ObservationIgnored private var realStore: SQLiteUsageStore?
    @ObservationIgnored private let emptyStore: EmptyUsageStore
    @ObservationIgnored private weak var refreshCoordinator: RefreshCoordinator?
    @ObservationIgnored private var refreshGeneration: UInt64 = 0
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    #if DEBUG
    @ObservationIgnored private var syntheticRemoteDevices: [RemoteDeviceStatus] = []
    #endif

    init(store: any UsageStore = SyntheticUsageStore(), period: Period = .month) {
        settings = nil
        fixedStore = store
        realStore = nil
        emptyStore = EmptyUsageStore()
        storageError = nil
        selectedPeriod = period
        let loaded = Self.load(store, period: period)
        (summary, todaySummary, readError) = (loaded.snapshot.summary, loaded.snapshot.today, loaded.error)
        lensBuckets = loaded.snapshot.lensBuckets
        cachedLensBuckets = loaded.snapshot.lensBucketsByPeriod
        isEmpty = loaded.snapshot.isEmpty
    }

    #if DEBUG
    convenience init(
        store: any UsageStore = SyntheticUsageStore(),
        period: Period = .month,
        syntheticRemoteDevices: [RemoteDeviceStatus]
    ) {
        self.init(store: store, period: period)
        self.syntheticRemoteDevices = syntheticRemoteDevices
    }
    #endif

    convenience init(settings: AppSettings, period: Period = .month) {
        self.init(settings: settings, store: nil, period: period, storageError: nil)
    }

    init(settings: AppSettings, store: SQLiteUsageStore?, period: Period = .month, storageError: String? = nil) {
        self.settings = settings
        fixedStore = nil
        realStore = store
        let emptyStore = EmptyUsageStore()
        self.emptyStore = emptyStore
        self.storageError = storageError
        selectedPeriod = period
        let initialStore: any UsageStore
        if let store {
            initialStore = store
        } else {
            initialStore = emptyStore
        }
        let loaded = Self.load(initialStore, period: period)
        (summary, todaySummary, readError) = (loaded.snapshot.summary, loaded.snapshot.today, loaded.error)
        lensBuckets = loaded.snapshot.lensBuckets
        cachedLensBuckets = loaded.snapshot.lensBucketsByPeriod
        isEmpty = loaded.snapshot.isEmpty
    }

    nonisolated static func openInitialState(
        databaseURL: URL,
        settingsSnapshotSyncEnabled: Bool,
        syncMode: SyncMode,
        s3Config: S3SyncConfig?,
        period: Period
    ) throws -> (store: SQLiteUsageStore, health: [SourceHealth], snapshot: LoadedSnapshot) {
        _ = s3Config
        let store = try SQLiteUsageStore(url: databaseURL)
        let health = try store.health().map { $0.markingStale() }
        let initialStore: any UsageStore = (settingsSnapshotSyncEnabled || syncMode != .off)
            ? MergedUsageStore(local: store, remote: [])
            : store
        let loaded = load(initialStore, period: period)
        let snapshot = LoadedSnapshot(
            summary: loaded.snapshot.summary,
            today: loaded.snapshot.today,
            lensBuckets: loaded.snapshot.lensBuckets,
            lensBucketsByPeriod: loaded.snapshot.lensBucketsByPeriod,
            isEmpty: loaded.snapshot.isEmpty,
            readError: loaded.error
        )
        return (store, health, snapshot)
    }

    @MainActor
    func applyInitialLoadedStore(
        _ store: SQLiteUsageStore,
        snapshot: LoadedSnapshot,
        coordinator: RefreshCoordinator
    ) {
        refreshGeneration &+= 1
        refreshTask?.cancel()
        refreshTask = nil
        realStore = store
        storageError = nil
        attach(to: coordinator)
        if selectedPeriod == snapshot.summary.period {
            summary = snapshot.summary
            todaySummary = snapshot.today
            lensBuckets = snapshot.lensBuckets
            cachedLensBuckets = snapshot.lensBucketsByPeriod
            isEmpty = snapshot.isEmpty
            readError = snapshot.readError
        } else {
            todaySummary = snapshot.today
            cachedLensBuckets = snapshot.lensBucketsByPeriod
            lensBuckets = snapshot.lensBucketsByPeriod[selectedPeriod] ?? []
            isEmpty = snapshot.isEmpty
            readError = snapshot.readError
            refresh()
        }
    }

    @MainActor
    func applyStorageError(_ message: String) {
        refreshGeneration &+= 1
        refreshTask?.cancel()
        refreshTask = nil
        realStore = nil
        storageError = message
    }

    @MainActor
    func setMobileReportRemovalFailure(_ failure: MobileReportRemovalFailure?) {
        mobileReportRemovalFailure = failure
    }

    /// The store is read once per refresh; emptiness is judged from those same rows.
    nonisolated private static func storeIsEmpty(records: [UsageRecord], summary: UsageSummary) -> Bool {
        guard summary.total.total == 0 else { return false }
        return records.isEmpty
    }

    func attach(to refreshCoordinator: RefreshCoordinator) {
        self.refreshCoordinator = refreshCoordinator
    }

    func lensBuckets(for period: Period) -> [LensBucket] {
        if period == selectedPeriod {
            return lensBuckets
        }
        return cachedLensBuckets[period] ?? []
    }

    func lensSlice(_ range: ClosedRange<Int>) -> LensSlice {
        UsageAggregator.lensSlice(
            lensBuckets,
            range: range,
            period: selectedPeriod,
            devices: summary.devices,
            sourceGrouping: .presentation
        )
    }

    func refresh() {
        refreshGeneration &+= 1
        let generation = refreshGeneration
        refreshTask?.cancel()
        let store = store
        let period = selectedPeriod
        refreshTask = Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                Result { try Self.computeSnapshot(store, period: period) }
            }.value
            guard let self, self.refreshGeneration == generation else { return }
            switch result {
            case .success(let loaded):
                (self.summary, self.todaySummary, self.lensBuckets, self.cachedLensBuckets) = (
                    loaded.summary,
                    loaded.today,
                    loaded.lensBuckets,
                    loaded.lensBucketsByPeriod
                )
                if loaded.isEmpty != self.isEmpty { self.isEmpty = loaded.isEmpty }
                if self.readError != nil { self.readError = nil }
            case .failure(let error):
                // Keep the last good buckets alongside the retained summary; the read error is surfaced.
                self.readError = error.localizedDescription
            }
        }
    }

    struct LoadedSnapshot: Sendable {
        let summary: UsageSummary
        let today: UsageSummary
        let lensBuckets: [LensBucket]
        let lensBucketsByPeriod: [Period: [LensBucket]]
        let isEmpty: Bool
        var readError: String? = nil
    }

    nonisolated private static func computeSnapshot(
        _ store: any UsageStore, period: Period
    ) throws -> LoadedSnapshot {
        // One read of the store serves both summaries and lens buckets, instead of one scan per query.
        let rows = try UsageAggregator.preload(store)
        let aggregator = makeAggregator(store, rows: rows)
        let summary = try aggregator.summary(for: period)
        let today = try aggregator.summary(for: .day)
        let empty = storeIsEmpty(records: rows.records, summary: summary)
        var lensBucketsByPeriod: [Period: [LensBucket]] = [:]
        if !(rows.records.isEmpty && rows.hourly.isEmpty) {
            for target in Period.allCases {
                lensBucketsByPeriod[target] = (try? aggregator.lensBuckets(for: target)) ?? []
            }
        }
        let lensBuckets = empty ? [] : (lensBucketsByPeriod[period] ?? [])
        return LoadedSnapshot(
            summary: summary,
            today: today,
            lensBuckets: lensBuckets,
            lensBucketsByPeriod: lensBucketsByPeriod,
            isEmpty: empty
        )
    }

    nonisolated private static func load(
        _ store: any UsageStore, period: Period
    ) -> (snapshot: LoadedSnapshot, error: String?) {
        do {
            return (try computeSnapshot(store, period: period), nil)
        } catch {
            // The empty store cannot fail, so the window starts blank with the error shown.
            let empty = makeAggregator(EmptyUsageStore())
            let snapshot = LoadedSnapshot(
                summary: try! empty.summary(for: period),
                today: try! empty.summary(for: .day),
                lensBuckets: [],
                lensBucketsByPeriod: [:],
                isEmpty: true
            )
            return (snapshot, error.localizedDescription)
        }
    }

    private var store: any UsageStore {
        if settings != nil {
            let local: any UsageStore
            if let realStore { local = realStore } else { local = emptyStore }
            if settings?.syncEnabled == true {
                return MergedUsageStore(local: local, remote: refreshCoordinator?.remoteSnapshots ?? [])
            }
            return local
        }
        if let fixedStore { return fixedStore }
        return emptyStore
    }

    nonisolated private static func makeAggregator(_ store: any UsageStore, rows: UsageAggregator.Rows? = nil) -> UsageAggregator {
        UsageAggregator(
            store: store,
            rows: rows,
            now: store is SyntheticUsageStore ? SyntheticUsageStore.defaultToday : .now,
            sourceGrouping: .presentation
        )
    }

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter
    }()
}

private struct EmptyUsageStore: UsageStore {
    let devices: [Device] = []
    func records() -> [UsageRecord] { [] }
    func hourly() -> [HourlyUsage] { [] }
}

extension RemoteDeviceStatus {
    static let staleInterval: TimeInterval = 24 * 60 * 60

    var hasOnlyMinorPartialGaps: Bool {
        !partialReasons.isEmpty && partialReasons.subtracting([.hourlyUnavailable, .sourceSkipped]).isEmpty
    }

    func effectiveState(now: Date = .now) -> State {
        if state == .ok, lastWrite.map({ now.timeIntervalSince($0) > Self.staleInterval }) == true {
            return .stale
        }
        return state
    }

    /// Effective UI state: a >24h snapshot with missing files or source gaps surfaces as `.partial` so unreadable history is never treated as completely synced.
    func presentationState(now: Date = .now) -> State {
        let current = effectiveState(now: now)
        if current == .stale, !partialReasons.isEmpty {
            return .partial
        }
        return current
    }

    func isIncomplete(now: Date = .now) -> Bool {
        let current = presentationState(now: now)
        return current == .partial || current == .unavailable
    }
}
