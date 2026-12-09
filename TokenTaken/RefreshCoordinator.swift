import AppKit
import AppUpdateKit
import Darwin
import Foundation
import Observation
import OSLog
import TokenTakenKit

enum EngineStatus: Equatable, Sendable {
    case found(path: String)
    case missing
    case invalidOverride(path: String)
}

@Observable
@MainActor
final class RefreshCoordinator {
    /// Refresh is manual-first to keep background cost near zero (owner decision 2026-11-10);
    /// a 4-hour fallback only keeps long-running sessions from going stale.
    static let fallbackRefreshInterval: TimeInterval = 4 * 60 * 60
    static let fallbackRefreshTolerance: TimeInterval = 45 * 60
    /// A launch sooner than this after the last successful collection reuses the stored numbers;
    /// re-reading every log seconds after the previous read cannot find new data.
    static let launchRefreshFreshness: TimeInterval = 15 * 60
    /// Re-read remotes caught mid-write or awaiting iCloud download without waiting for the 4-hour fallback;
    /// the early retries pick up iCloud downloads requested by the first read.
    static let remoteRetryDelays: [TimeInterval] = [10, 30, 120, 600]
    static let remoteRetryTolerance: TimeInterval = 15
    /// Opt-in hourly republication keeps the iPhone report at most one refresh cycle old (ADR-0011);
    /// it is the only periodic work beyond the 4-hour fallback and stops when the setting is off.
    static let mobileReportInterval: TimeInterval = 60 * 60
    static let mobileReportTolerance: TimeInterval = 12 * 60

    private static let logger = Logger(subsystem: "io.github.elijah7x.TokenTaken", category: "refresh")

    private(set) var isRefreshing = false
    private(set) var lastRefresh: Date?
    /// Timestamp of the most recent full scan that finished, even when every harness was `.notInstalled`.
    private(set) var lastCompletedScan: Date?
    private(set) var health: [SourceHealth]
    private(set) var engineStatus: EngineStatus = .missing
    private(set) var remoteSnapshots: [RemoteDeviceSnapshot] = []
    private(set) var remoteRevision = 0
    private(set) var iCloudAvailable = ICloudSync.defaultRoot != nil
    private(set) var iCloudSignedIn = FileManager.default.ubiquityIdentityToken != nil
    /// Read and write failures are tracked separately so a later success of one clears only its own failure.
    private(set) var syncReadFailed = false
    private(set) var syncWriteFailed = false
    private(set) var syncErrorSummary: String? = nil
    var syncFailed: Bool { syncReadFailed || syncWriteFailed }
    var syncBackendAvailable: Bool {
        switch settings.syncMode {
        case .off:
            true
        case .iCloud:
            iCloudAvailable
        case .s3:
            settings.s3Config?.isComplete == true
        }
    }
    /// Last outcome of the "Sync to iPhone" publication, shown in Settings.
    private(set) var mobileReportStatus: MobileReportPublishStatus = .disabled

    @ObservationIgnored let store: SQLiteUsageStore
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let deviceID: String
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var readRemotesTask: Task<Void, Never>?
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var remoteRetryTask: Task<Void, Never>?
    @ObservationIgnored private var remoteRetryAttempt = 0
    @ObservationIgnored private var syncConfigGeneration: UInt64 = 0
    @ObservationIgnored private var syncReadErrorSummary: String?
    @ObservationIgnored private var syncWriteErrorSummary: String?
    @ObservationIgnored private var didObserveWake = false
    @ObservationIgnored private var isSystemSleeping = false
    @ObservationIgnored private var hadPendingRemoteRetryBeforeSleep = false
    @ObservationIgnored private var didObserveUbiquityIdentity = false
    @ObservationIgnored private var engineStatusGeneration: UInt64 = 0
    @ObservationIgnored private var engineStatusTask: Task<EngineStatus, Never>?
    @ObservationIgnored private let observerTokens = ObserverTokens()
    @ObservationIgnored private var lastUbiquityIdentityToken: (any NSCoding & NSCopying & NSObjectProtocol)?
    @ObservationIgnored private var lastAttempt: Date?
    @ObservationIgnored private let syncWorker = SyncWorker()
    @ObservationIgnored private var mobileReportTask: Task<Void, Never>?
    @ObservationIgnored private var mobileReportActionTask: Task<Void, Never>?
    @ObservationIgnored private let mobileReportWorker = MobileReportWorker()
    @ObservationIgnored private var activeMobileReportTarget: MobileReportTarget?
    /// Bumped by every real state change; `notifyIfChanged()` republishes once per phase of a refresh.
    @ObservationIgnored private var stateRevision = 0
    @ObservationIgnored private var notifiedRevision = 0

    init(settings: AppSettings, store: SQLiteUsageStore, initialHealth: [SourceHealth]) {
        self.settings = settings
        self.store = store
        deviceID = LocalDevice.current().id
        let token = FileManager.default.ubiquityIdentityToken
        lastUbiquityIdentityToken = token
        iCloudSignedIn = token != nil
        let resolvedHealth = initialHealth.map { $0.markingStale() }
        health = resolvedHealth
        lastRefresh = resolvedHealth.compactMap(\.lastSuccess).max()
        lastCompletedScan = lastRefresh ?? resolvedHealth.compactMap(\.lastAttempt).max()
        activeMobileReportTarget = settings.mobileReportEnabled
            ? Self.resolveMobileReportTarget(mode: settings.syncMode, s3Config: settings.s3Config)
            : nil
        configureSettingsCallbacks()
        updateEngineStatus()
    }

    convenience init(settings: AppSettings) throws {
        let store = try SQLiteUsageStore(url: AppPaths.databaseURL)
        let initialHealth = try store.health()
        self.init(settings: settings, store: store, initialHealth: initialHealth)
    }

    private func configureSettingsCallbacks() {
        settings.onSyncEnabledChange = { [weak self] in
            self?.handleSyncConfigurationChange()
        }
        settings.onSyncConfigChange = { [weak self] in
            self?.handleSyncConfigurationChange()
        }
        // Enabling account-wide collection is a user action worth a fresh read; disabling keeps the
        // account device's cached rows, which stay visible and stop being replaced.
        settings.onCursorAccountCollectionChange = { [weak self] in
            guard let self, self.settings.cursorAccountCollection else { return }
            Task { [weak self] in await self?.refresh(userInitiated: true) }
        }
        settings.onMobileReportEnabledChange = { [weak self] in
            guard let self else { return }
            if self.settings.mobileReportEnabled {
                self.startMobileReportLoop()
                self.runMobileReportAction { await $0.publishMobileReport() }
            } else {
                // Disabling deletes only this Mac's report; other Macs keep theirs.
                self.mobileReportTask?.cancel()
                self.mobileReportTask = nil
                self.runMobileReportAction { await $0.removeMobileReport() }
            }
        }
    }

    deinit {
        observerTokens.removeAll()
    }

    func start() {
        guard refreshTask == nil else { return }
        observeWakeIfNeeded()
        observeUbiquityIdentityIfNeeded()
        let refreshImmediately = needsLaunchRefresh
        scheduleLoop(refreshImmediately: refreshImmediately)
        // A skipped launch refresh still reads the other Macs: their rows are not this Mac's logs, and
        // leaving them unread would hide synced devices until the next collection.
        if !refreshImmediately {
            runReadRemotes { [weak self] in
                // Republish too, or Settings reports the iPhone report as unpublished until the hourly loop runs.
                if self?.settings.mobileReportEnabled == true { await self?.publishMobileReport() }
            }
        }
        if settings.mobileReportEnabled { startMobileReportLoop() }
    }

    /// Fresh data is reused at launch; a failed or stale source and an old success still collect. The
    /// loop in `scheduleLoop` picks the deferred run up from `lastCompletedScan`.
    private var needsLaunchRefresh: Bool {
        if health.contains(where: { $0.state == .failed || $0.state == .unavailable || $0.state == .stale }) {
            return true
        }
        guard let lastScan = lastCompletedScan ?? lastRefresh else { return true }
        return Date.now.timeIntervalSince(lastScan) >= Self.launchRefreshFreshness
    }

    nonisolated private static func resolveEngineStatus(override rawOverride: String?) -> EngineStatus {
        let override = rawOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let override, !override.isEmpty {
            let path = NSString(string: override).expandingTildeInPath
            let url = URL(fileURLWithPath: path)
            if let executable = TokscaleCollector.locateExecutable(override: url) {
                return .found(path: executable.path)
            } else {
                return .invalidOverride(path: path)
            }
        } else if let executable = TokscaleCollector.locateExecutable(override: nil) {
            return .found(path: executable.path)
        } else {
            return .missing
        }
    }

    func updateEngineStatus() {
        _ = beginEngineStatusCheck()
    }

    @discardableResult
    private func beginEngineStatusCheck() -> (generation: UInt64, task: Task<EngineStatus, Never>) {
        engineStatusGeneration &+= 1
        let generation = engineStatusGeneration
        let override = settings.tokscalePathOverride
        engineStatusTask?.cancel()
        let checkTask = Task.detached(priority: .userInitiated) {
            Self.resolveEngineStatus(override: override)
        }
        engineStatusTask = checkTask
        Task { @MainActor [weak self] in
            let resolved = await checkTask.value
            guard let self, self.engineStatusGeneration == generation else { return }
            self.applyEngineStatus(resolved, notify: true)
        }
        return (generation, checkTask)
    }

    private func refreshEngineStatusForCollection() async {
        _ = beginEngineStatusCheck()
        while !Task.isCancelled {
            let generation = engineStatusGeneration
            guard let activeTask = engineStatusTask else { return }
            let resolved = await activeTask.value
            if engineStatusGeneration == generation {
                applyEngineStatus(resolved, notify: false)
                return
            }
        }
    }

    private func applyEngineStatus(_ status: EngineStatus, notify: Bool) {
        guard engineStatus != status else { return }
        engineStatus = status
        markChanged()
        if notify && !isRefreshing {
            notifyIfChanged()
        }
    }

    func refresh(userInitiated: Bool = false) async {
        if !userInitiated && isSystemSleeping {
            return
        }
        guard !isRefreshing else {
            updateEngineStatus()
            return
        }

        let start = ContinuousClock.now
        let trigger = userInitiated ? "manual" : "background"

        setRefreshing(true)
        defer {
            setRefreshing(false)
            notifyIfChanged()
        }
        cancelRemoteRetry()
        readRemotesTask?.cancel()
        readRemotesTask = nil
        await refreshEngineStatusForCollection()
        guard !Task.isCancelled else { return }

        let remotesDuration = ElapsedMilliseconds()
        let remotesTask: Task<Void, Never>?
        if settings.syncMode != .off {
            let task = Task { [weak self] in
                guard let self else { return }
                let remotesStart = ContinuousClock.now
                await self.readRemotes()
                remotesDuration.value = Self.elapsedMilliseconds(since: remotesStart)
            }
            readRemotesTask = task
            remotesTask = task
        } else {
            remotesTask = nil
        }

        let collectors = makeCollectors()
        let store = store
        let device = LocalDevice.device(withID: deviceID)
        let attemptedAt = Date.now
        lastAttempt = attemptedAt
        let runner = CollectionRunner(store: store, device: device, collectors: collectors)
        let priority: TaskPriority = userInitiated ? .userInitiated : .utility
        let localStart = ContinuousClock.now
        let collection = Task.detached(priority: priority) {
            let results = await runner.runAll(now: attemptedAt)
            // Return freed pages off the main actor so the menu bar app's resident memory drops
            // after collection without stalling the window.
            malloc_zone_pressure_relief(nil, 0)
            return results
        }
        // Detached and unstructured tasks ignore the caller's cancellation unless told, so cancel both
        // here and drop the commit below: a cancelled refresh must not publish state nobody is waiting for.
        let results = await withTaskCancellationHandler {
            await collection.value
        } onCancel: {
            collection.cancel()
            remotesTask?.cancel()
        }
        let localMs = Self.elapsedMilliseconds(since: localStart)
        guard !Task.isCancelled else {
            remotesTask?.cancel()
            if let remotesTask, readRemotesTask == remotesTask {
                readRemotesTask = nil
            }
            return
        }

        if lastCompletedScan != attemptedAt {
            lastCompletedScan = attemptedAt
            markChanged()
        }
        let nextHealth = results.map { $0.markingStale() }
        if nextHealth != health {
            health = nextHealth
            markChanged()
        }
        let localSucceeded = nextHealth.contains(where: {
            $0.state == .ok && ($0.lastSuccess.map({ $0 >= attemptedAt }) ?? false)
        })
        if localSucceeded {
            let latest = nextHealth.compactMap(\.lastSuccess).max()
            if latest != lastRefresh {
                lastRefresh = latest
                markChanged()
            }
        }
        // Publish local results immediately before awaiting any still-running remote reads.
        notifyIfChanged()

        if let remotesTask {
            await withTaskCancellationHandler {
                await remotesTask.value
            } onCancel: {
                remotesTask.cancel()
            }
            if readRemotesTask == remotesTask {
                readRemotesTask = nil
            }
        }
        guard !Task.isCancelled else { return }

        var syncSnapshotMs = 0
        if localSucceeded {
            let syncSnapshotStart = ContinuousClock.now
            await scheduleSyncWrite()
            syncSnapshotMs = Self.elapsedMilliseconds(since: syncSnapshotStart)
        }
        guard !Task.isCancelled else { return }

        // Do not block refresh completion on mobile report build or iCloud/S3 upload; a failed collection
        // still publishes whatever the store can read.
        if settings.mobileReportEnabled {
            runMobileReportAction { await $0.publishMobileReport() }
        } else {
            mobileReportStatus = .disabled
        }

        let totalMs = Self.elapsedMilliseconds(since: start)
        let remotesMs = remotesDuration.value
        let syncMode = settings.syncMode.rawValue
        Self.logger.info(
            "refresh trigger=\(trigger, privacy: .public) sync=\(syncMode, privacy: .public) local_ms=\(localMs, privacy: .public) remotes_ms=\(remotesMs, privacy: .public) sync_snapshot_ms=\(syncSnapshotMs, privacy: .public) total_ms=\(totalMs, privacy: .public)"
        )
    }

    private static func elapsedMilliseconds(since start: ContinuousClock.Instant) -> Int {
        let duration = start.duration(to: ContinuousClock.now)
        let (seconds, attoseconds) = duration.components
        return max(0, Int(seconds * 1_000 + attoseconds / 1_000_000_000_000_000))
    }

    private static func resolveMobileReportTarget(mode: SyncMode, s3Config: S3SyncConfig?) -> MobileReportTarget? {
        if mode == .s3 {
            guard let config = s3Config, config.isComplete else { return nil }
            return .s3(config)
        }
        return .iCloud
    }

    private func handleSyncConfigurationChange() {
        syncConfigGeneration &+= 1
        let generation = syncConfigGeneration
        readRemotesTask?.cancel()
        readRemotesTask = nil
        syncTask?.cancel()
        syncTask = nil
        cancelRemoteRetry()
        if settings.syncMode != .s3 {
            let syncWorker = syncWorker
            Task {
                await syncWorker.clearS3Cache(beforeGeneration: generation)
            }
        }
        if !remoteSnapshots.isEmpty {
            setRemoteSnapshots([])
        }
        setSyncReadFailed(false)
        setSyncWriteFailed(false)
        syncReadErrorSummary = nil
        syncWriteErrorSummary = nil
        updateSyncErrorSummary()
        notifyIfChanged()

        mobileReportActionTask?.cancel()
        mobileReportActionTask = nil
        let nextTarget = Self.resolveMobileReportTarget(mode: settings.syncMode, s3Config: settings.s3Config)
        let retiredTarget: MobileReportTarget?
        if let previous = activeMobileReportTarget, previous != nextTarget {
            retiredTarget = previous
        } else {
            retiredTarget = nil
        }
        activeMobileReportTarget = settings.mobileReportEnabled ? nextTarget : nil
        if settings.mobileReportEnabled && nextTarget == nil {
            mobileReportStatus = .unavailable
        }
        let deviceID = deviceID
        let worker = mobileReportWorker
        let shouldRetireTarget = settings.mobileReportEnabled ? retiredTarget : nil
        Task {
            await worker.invalidate(deviceId: deviceID, retiring: shouldRetireTarget)
        }

        switch settings.syncMode {
        case .off:
            if settings.mobileReportEnabled {
                runMobileReportAction { await $0.publishMobileReport() }
            }
        case .iCloud, .s3:
            runReadRemotes { [weak self] in
                guard let self else { return }
                if self.settings.mobileReportEnabled {
                    await self.publishMobileReport()
                }
            }
            Task { [weak self] in
                await self?.scheduleSyncWrite()
            }
        }
    }

    private func runReadRemotes(afterRead: (@MainActor @Sendable () async -> Void)? = nil) {
        readRemotesTask?.cancel()
        readRemotesTask = Task { [weak self] in
            guard let self else { return }
            await self.readRemotes()
            guard !Task.isCancelled else { return }
            await afterRead?()
        }
    }

    private func readRemotes(isRetry: Bool = false) async {
        guard !Task.isCancelled else { return }
        let generation = syncConfigGeneration
        switch settings.syncMode {
        case .off:
            return
        case .iCloud:
            refreshICloudAvailability()
            guard settings.syncMode == .iCloud, syncConfigGeneration == generation else { return }
            guard let root = ICloudSync.defaultRoot else {
                markRemotesUnavailable()
                updateRemoteRetry(isRetry: isRetry, readFailed: true)
                notifyIfChanged()
                return
            }
            let snapshots = await syncWorker.readICloud(root: root, excludingDeviceID: deviceID)
            guard settings.syncMode == .iCloud, syncConfigGeneration == generation, !Task.isCancelled else { return }
            guard let snapshots else {
                markRemotesUnavailable()
                setSyncReadFailed(true)
                syncReadErrorSummary = nil
                updateSyncErrorSummary()
                updateRemoteRetry(isRetry: isRetry, readFailed: true)
                notifyIfChanged()
                return
            }
            setSyncReadFailed(false)
            syncReadErrorSummary = nil
            updateSyncErrorSummary()
            setRemoteSnapshots(RemoteDeviceSnapshot.mergingCache(snapshots, previous: remoteSnapshots))
            updateRemoteRetry(isRetry: isRetry)
            notifyIfChanged()
        case .s3:
            guard let config = settings.s3Config, config.isComplete else {
                markRemotesUnavailable()
                setSyncReadFailed(false)
                syncReadErrorSummary = nil
                updateSyncErrorSummary()
                notifyIfChanged()
                return
            }
            let result = await syncWorker.readS3(
                config: config,
                configGeneration: generation,
                excludingDeviceID: deviceID
            )
            guard settings.syncMode == .s3, syncConfigGeneration == generation, !Task.isCancelled else { return }
            switch result {
            case .success(let snapshots):
                setSyncReadFailed(false)
                syncReadErrorSummary = nil
                updateSyncErrorSummary()
                setRemoteSnapshots(RemoteDeviceSnapshot.mergingCache(snapshots, previous: remoteSnapshots))
                updateRemoteRetry(isRetry: isRetry)
                notifyIfChanged()
            case .failure(let error):
                markRemotesUnavailable()
                setSyncReadFailed(true)
                syncReadErrorSummary = (error as? S3ClientError)?.userFacingSummary
                    ?? String(localized: "Could not connect to S3 bucket")
                updateSyncErrorSummary()
                updateRemoteRetry(isRetry: isRetry, readFailed: true)
                notifyIfChanged()
            }
        }
    }

    private func updateRemoteRetry(isRetry: Bool, readFailed: Bool = false) {
        if isRetry {
            remoteRetryTask = nil
        } else {
            remoteRetryTask?.cancel()
            remoteRetryTask = nil
            remoteRetryAttempt = 0
        }
        // A failed root or folder read must retry even before any remote Mac has been cached.
        let needsRetry = readFailed || remoteSnapshots.contains {
            $0.status.state == .unavailable || $0.status.state == .partial
        }
        guard needsRetry, settings.syncEnabled else {
            hadPendingRemoteRetryBeforeSleep = false
            remoteRetryAttempt = 0
            return
        }
        if isSystemSleeping {
            hadPendingRemoteRetryBeforeSleep = true
            return
        }
        if isRetry {
            remoteRetryAttempt += 1
        }
        guard remoteRetryAttempt < Self.remoteRetryDelays.count else { return }
        let delay = Self.remoteRetryDelays[remoteRetryAttempt]
        remoteRetryTask = Task { [weak self] in
            do {
                try await Task.sleep(
                    for: .seconds(delay),
                    tolerance: .seconds(Self.remoteRetryTolerance)
                )
            } catch {
                return
            }
            guard let self, !Task.isCancelled, self.settings.syncEnabled else { return }
            await self.readRemotes(isRetry: true)
        }
    }

    private func cancelRemoteRetry(clearSleepResume: Bool = true) {
        remoteRetryTask?.cancel()
        remoteRetryTask = nil
        remoteRetryAttempt = 0
        if clearSleepResume {
            hadPendingRemoteRetryBeforeSleep = false
        }
    }

    private func markRemotesUnavailable() {
        if !remoteSnapshots.isEmpty {
            let unavailable = remoteSnapshots.map { snapshot in
                RemoteDeviceSnapshot(device: snapshot.device, daily: snapshot.daily, hourly: snapshot.hourly, status: RemoteDeviceStatus(
                    deviceID: snapshot.device.id, displayName: snapshot.device.name, lastWrite: snapshot.status.lastWrite, state: .unavailable), accounts: snapshot.accounts)
            }
            setRemoteSnapshots(unavailable)
        } else {
            markChanged()
        }
    }

    private func scheduleSyncWrite() async {
        let mode = settings.syncMode
        guard mode != .off else { return }
        if mode == .s3, settings.s3Config?.isComplete != true { return }
        let generation = syncConfigGeneration
        syncTask?.cancel()
        let store = store
        let publication = await Task.detached(priority: .utility) {
            Result { try SyncPublicationStore(store: store) }
        }.value
        guard settings.syncMode == mode, syncConfigGeneration == generation, !Task.isCancelled else { return }
        guard case .success(let snapshot) = publication else {
            setSyncWriteFailed(true)
            if mode == .s3 {
                syncWriteErrorSummary = String(localized: "Could not read local usage for sync")
                updateSyncErrorSummary()
            }
            notifyIfChanged()
            return
        }
        let health = health
        let deviceID = deviceID
        syncTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard let self, self.settings.syncMode == mode, self.syncConfigGeneration == generation, !Task.isCancelled else { return }
            let version = TokenTakenUpdates.bundleReleaseVersionString(.main)
            let device = LocalDevice.device(withID: deviceID)
            switch mode {
            case .off:
                return
            case .iCloud:
                self.refreshICloudAvailability()
                guard let root = ICloudSync.defaultRoot else {
                    self.setSyncWriteFailed(true)
                    self.syncWriteErrorSummary = nil
                    self.updateSyncErrorSummary()
                    self.notifyIfChanged()
                    return
                }
                let succeeded = await self.syncWorker.writeICloud(
                    store: snapshot,
                    device: device,
                    root: root,
                    appVersion: version,
                    health: health
                )
                guard self.settings.syncMode == .iCloud, self.syncConfigGeneration == generation, !Task.isCancelled else { return }
                self.setSyncWriteFailed(!succeeded)
                self.syncWriteErrorSummary = nil
                self.updateSyncErrorSummary()
                await self.readRemotes()
            case .s3:
                guard let config = self.settings.s3Config, config.isComplete else {
                    self.notifyIfChanged()
                    return
                }
                let result = await self.syncWorker.writeS3(
                    store: snapshot,
                    device: device,
                    config: config,
                    configGeneration: generation,
                    appVersion: version,
                    health: health
                )
                guard self.settings.syncMode == .s3, self.syncConfigGeneration == generation, !Task.isCancelled else { return }
                switch result {
                case .success:
                    self.setSyncWriteFailed(false)
                    self.syncWriteErrorSummary = nil
                    self.updateSyncErrorSummary()
                case .failure(let error):
                    self.setSyncWriteFailed(true)
                    self.syncWriteErrorSummary = (error as? S3ClientError)?.userFacingSummary
                        ?? String(localized: "Could not connect to S3 bucket")
                    self.updateSyncErrorSummary()
                }
                await self.readRemotes()
            }
        }
    }

    // MARK: - State publication

    /// Records a real state change. Every mutation goes through here or a guarded setter, so a refresh
    /// that changes nothing stays silent.
    private func markChanged() { stateRevision &+= 1 }

    private func setRemoteSnapshots(_ snapshots: [RemoteDeviceSnapshot]) {
        remoteSnapshots = snapshots
        remoteRevision &+= 1
        markChanged()
    }

    /// Publishes any pending change once. A refresh therefore notifies at most once after the remote
    /// reads and once after collection, instead of once per assignment.
    private func notifyIfChanged() {
        guard stateRevision != notifiedRevision else { return }
        notifiedRevision = stateRevision
        onChange?()
    }

    private func setRefreshing(_ value: Bool) {
        guard isRefreshing != value else { return }
        isRefreshing = value
        markChanged()
    }

    private func refreshICloudAvailability() {
        let available = ICloudSync.defaultRoot != nil
        if available != iCloudAvailable {
            iCloudAvailable = available
            markChanged()
        }
        let signedIn = FileManager.default.ubiquityIdentityToken != nil
        if signedIn != iCloudSignedIn {
            iCloudSignedIn = signedIn
            markChanged()
        }
    }

    private func setSyncReadFailed(_ value: Bool) {
        guard value != syncReadFailed else { return }
        syncReadFailed = value
        markChanged()
    }

    private func setSyncWriteFailed(_ value: Bool) {
        guard value != syncWriteFailed else { return }
        syncWriteFailed = value
        markChanged()
    }

    private func setSyncErrorSummary(_ value: String?) {
        guard value != syncErrorSummary else { return }
        syncErrorSummary = value
        markChanged()
    }

    private func updateSyncErrorSummary() {
        setSyncErrorSummary(syncReadErrorSummary ?? syncWriteErrorSummary)
    }

    // MARK: - Mobile report

    private func runMobileReportAction(_ action: @escaping @MainActor @Sendable (RefreshCoordinator) async -> Void) {
        mobileReportActionTask?.cancel()
        mobileReportActionTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            await action(self)
        }
    }

    /// Publishes the merged view of every device this Mac can read. Sync off means this Mac only.
    private func publishMobileReport() async {
        guard settings.mobileReportEnabled else {
            mobileReportStatus = .disabled
            return
        }
        let configGeneration = syncConfigGeneration
        let generation = await mobileReportWorker.nextGeneration()
        guard settings.mobileReportEnabled, syncConfigGeneration == configGeneration else { return }
        let mode = settings.syncMode
        let s3Config = settings.s3Config
        if mode == .s3, s3Config?.isComplete != true {
            mobileReportStatus = .unavailable
            return
        }
        let mergesRemotes = settings.syncEnabled
        let remotes = mergesRemotes ? remoteSnapshots.map(\.status) : []
        let store: any UsageStore = mergesRemotes
            ? MergedUsageStore(local: self.store, remote: remoteSnapshots)
            : self.store
        let device = LocalDevice.device(withID: deviceID)
        let localStatus = MobileReportBuilder.localStatus(health)
        let version = Self.appVersion
        let buildStart = ContinuousClock.now
        // Reading every record and building the report is CPU work; keep it off the main actor.
        let report = await Task.detached(priority: .utility) { () -> MobileReport? in
            guard let records = try? store.records() else { return nil }
            return MobileReportBuilder.build(
                records: records,
                device: device,
                appVersion: version,
                generatedAt: .now,
                timeZone: .current,
                localStatus: localStatus,
                remotes: remotes
            )
        }.value
        let buildMs = Self.elapsedMilliseconds(since: buildStart)
        guard settings.mobileReportEnabled, syncConfigGeneration == configGeneration else { return }
        guard let report else {
            mobileReportStatus = .failed("Could not read usage")
            return
        }
        let target = Self.resolveMobileReportTarget(mode: mode, s3Config: s3Config)
        let targetLabel: String = switch target {
        case .s3: "s3"
        case .iCloud: "icloud"
        case nil: mode == .s3 ? "s3" : "icloud"
        }
        let publishStart = ContinuousClock.now
        let status: MobileReportPublishStatus?
        if let target {
            activeMobileReportTarget = target
            status = await mobileReportWorker.publish(report, target: target, generation: generation)
        } else {
            status = .unavailable
        }
        let publishMs = Self.elapsedMilliseconds(since: publishStart)
        guard settings.mobileReportEnabled, syncConfigGeneration == configGeneration else { return }
        if let status {
            mobileReportStatus = status
            Self.logger.info(
                "mobile_report target=\(targetLabel, privacy: .public) build_ms=\(buildMs, privacy: .public) publish_ms=\(publishMs, privacy: .public)"
            )
        }
    }

    func reconcileStartupMobileReportState(
        hadMobileReportEnabled: Bool,
        observedConfigurations: [(mode: SyncMode, s3Config: S3SyncConfig?)]
    ) {
        guard hadMobileReportEnabled else { return }
        var observedTargets: [MobileReportTarget] = []
        for item in observedConfigurations {
            if let target = Self.resolveMobileReportTarget(mode: item.mode, s3Config: item.s3Config),
               !observedTargets.contains(target)
            {
                observedTargets.append(target)
            }
        }
        if !settings.mobileReportEnabled {
            runMobileReportAction { coordinator in
                await coordinator.removeMobileReport(additionalTargets: observedTargets)
            }
        } else {
            let currentTarget = Self.resolveMobileReportTarget(mode: settings.syncMode, s3Config: settings.s3Config)
            let retiredTargets = observedTargets.filter { $0 != currentTarget }
            guard !retiredTargets.isEmpty else { return }
            let deviceID = deviceID
            let worker = mobileReportWorker
            Task {
                for retired in retiredTargets {
                    await worker.invalidate(deviceId: deviceID, retiring: retired)
                }
            }
        }
    }

    private func removeMobileReport(additionalTargets: [MobileReportTarget] = []) async {
        guard !settings.mobileReportEnabled else { return }
        var targets: [MobileReportTarget] = []
        if let active = activeMobileReportTarget {
            targets.append(active)
        }
        for target in additionalTargets where !targets.contains(target) {
            targets.append(target)
        }
        if let resolved = Self.resolveMobileReportTarget(mode: settings.syncMode, s3Config: settings.s3Config),
           !targets.contains(resolved) {
            targets.append(resolved)
        }
        let status = await mobileReportWorker.stop(deviceId: deviceID, targets: targets)
        guard !settings.mobileReportEnabled else { return }
        if status == .disabled {
            activeMobileReportTarget = nil
        }
        if let status {
            mobileReportStatus = status
        }
    }

    /// Sleep-tolerant hourly timer: it refreshes, which publishes, so the report never lags one interval.
    private func startMobileReportLoop() {
        guard mobileReportTask == nil else { return }
        mobileReportTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(
                        for: .seconds(Self.mobileReportInterval),
                        tolerance: .seconds(Self.mobileReportTolerance)
                    )
                } catch {
                    break
                }
                guard let self, !Task.isCancelled, self.settings.mobileReportEnabled else { break }
                guard !self.isSystemSleeping else { continue }
                await self.refresh()
            }
        }
    }

    /// Release version and build, for example `0.1.0 (12)`.
    private static var appVersion: String {
        if let parsed = TokenTakenUpdates.bundleAppVersion(.main) {
            return parsed.description
        }
        let info = Bundle.main.infoDictionary
        let marketing = info?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        guard let build = info?["CFBundleVersion"] as? String, !build.isEmpty else { return marketing }
        return "\(marketing) (\(build))"
    }

    private func makeCollectors() -> [any UsageCollector] {
        var collectors: [any UsageCollector] = []
        let state = CollectorStateFile<CollectionStamp>.defaultDirectory
        if case .found(let path) = engineStatus {
            collectors.append(TokscaleCollector(
                executableURL: URL(fileURLWithPath: path),
                configDirectory: AppPaths.tokscaleConfigDirectory,
                clients: TokscaleCollector.defaultClients,
                deviceID: deviceID,
                stateDirectory: state
            ))
        } else {
            let message = switch engineStatus {
            case .found, .missing: "Collection engine not found"
            case .invalidOverride: "Invalid engine override"
            }
            collectors.append(UnavailableEngineCollector(message: message))
        }
        collectors.append(ZcodeCollector(deviceID: deviceID, stateDirectory: state))
        collectors.append(PiCollector(deviceID: deviceID, stateDirectory: state))
        collectors.append(OmpCollector(deviceID: deviceID, stateDirectory: state))
        // Native sources are collected whether or not the engine binary is installed.
        collectors.append(DevinCollector(deviceID: deviceID, stateDirectory: state))
        collectors.append(AntigravityCollector(deviceID: deviceID, stateDirectory: state))
        collectors.append(MiniMaxCodeCollector(deviceID: deviceID, stateDirectory: state))
        collectors.append(DeepSeekCollector(deviceID: deviceID, stateDirectory: state))
        collectors.append(GrokCollector(deviceID: deviceID, stateDirectory: state))
        collectors.append(GeminiCollector(deviceID: deviceID, stateDirectory: state))
        if settings.cursorAccountCollection {
            collectors.append(CursorCollector(deviceID: deviceID, stateDirectory: state))
        }
        return collectors
    }

    private struct UnavailableEngineCollector: UsageCollector {
        let sourceIDs = TokscaleCollector.defaultSourceIDs
        let message: String
        func collect() async throws -> CollectionBatch { throw CollectorError.engineUnavailable(message) }
    }

    private func observeWakeIfNeeded() {
        guard !didObserveWake else { return }
        didObserveWake = true
        let center = NSWorkspace.shared.notificationCenter
        let sleepToken = center.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleWillSleep()
            }
        }
        observerTokens.add(sleepToken, center: center)
        let wakeToken = center.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleWake()
            }
        }
        observerTokens.add(wakeToken, center: center)
    }

    private func observeUbiquityIdentityIfNeeded() {
        guard !didObserveUbiquityIdentity else { return }
        didObserveUbiquityIdentity = true
        let center = NotificationCenter.default
        let token = center.addObserver(
            forName: .NSUbiquityIdentityDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleUbiquityIdentityChange()
            }
        }
        observerTokens.add(token, center: center)
    }

    private func handleUbiquityIdentityChange() {
        refreshICloudAvailability()
        let currentToken = FileManager.default.ubiquityIdentityToken
        guard !Self.tokensEqual(currentToken, lastUbiquityIdentityToken) else {
            notifyIfChanged()
            return
        }
        lastUbiquityIdentityToken = currentToken
        let usesICloudSync = settings.syncMode == .iCloud
        let usesICloudMobileReport = settings.mobileReportEnabled && settings.syncMode != .s3
        guard usesICloudSync || usesICloudMobileReport else {
            return
        }
        if usesICloudSync {
            // Switching Apple ID points iCloud Drive at another account, so cached remote Macs no longer belong to this user.
            if !remoteSnapshots.isEmpty {
                setRemoteSnapshots([])
            } else {
                markChanged()
            }
            notifyIfChanged()
            // Re-read first so the republished iPhone report includes the new account's Macs.
            runReadRemotes { [weak self] in
                if self?.settings.mobileReportEnabled == true { await self?.publishMobileReport() }
            }
        } else if usesICloudMobileReport {
            notifyIfChanged()
            runMobileReportAction { await $0.publishMobileReport() }
        }
    }

    private static func tokensEqual(
        _ lhs: (any NSCoding & NSCopying & NSObjectProtocol)?,
        _ rhs: (any NSCoding & NSCopying & NSObjectProtocol)?
    ) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): true
        case let (a?, b?): a.isEqual(b)
        default: false
        }
    }

    private func handleWillSleep() {
        isSystemSleeping = true
        let hasPendingRetry = remoteRetryTask != nil
            || syncReadFailed
            || remoteSnapshots.contains { $0.status.state == .unavailable || $0.status.state == .partial }
        if hasPendingRetry && settings.syncEnabled {
            hadPendingRemoteRetryBeforeSleep = true
        }
        cancelRemoteRetry(clearSleepResume: false)
    }

    private func handleWake() {
        isSystemSleeping = false
        let shouldResumeRemoteRetry = hadPendingRemoteRetryBeforeSleep
        hadPendingRemoteRetryBeforeSleep = false
        guard !isRefreshing else { return }
        if let reference = lastCompletedScan ?? lastRefresh ?? lastAttempt,
           Date.now.timeIntervalSince(reference) > Self.fallbackRefreshInterval {
            scheduleLoop(refreshImmediately: true)
        } else if shouldResumeRemoteRetry, settings.syncEnabled {
            updateRemoteRetry(isRetry: false, readFailed: syncReadFailed)
        }
    }

    private func scheduleLoop(refreshImmediately: Bool) {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            guard let self else { return }
            if refreshImmediately, !self.isSystemSleeping, !self.isRefreshing {
                await self.refresh()
            }
            while !Task.isCancelled {
                let delay: TimeInterval
                if let lastScan = self.lastCompletedScan ?? self.lastRefresh {
                    let remaining = Self.fallbackRefreshInterval - Date.now.timeIntervalSince(lastScan)
                    delay = remaining > 0 ? remaining : Self.fallbackRefreshInterval
                } else {
                    delay = Self.fallbackRefreshInterval
                }
                do {
                    try await Task.sleep(
                        for: .seconds(delay),
                        tolerance: .seconds(Self.fallbackRefreshTolerance)
                    )
                } catch {
                    break
                }
                guard !Task.isCancelled else { break }
                guard !self.isSystemSleeping, !self.isRefreshing else { continue }
                if let lastScan = self.lastCompletedScan ?? self.lastRefresh,
                   Date.now.timeIntervalSince(lastScan) < Self.fallbackRefreshInterval {
                    continue
                }
                await self.refresh()
            }
        }
    }
}

@MainActor
private final class ElapsedMilliseconds {
    var value = 0
}

private final class ObserverTokens: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(center: NotificationCenter, observer: NSObjectProtocol)] = []

    func add(_ observer: NSObjectProtocol, center: NotificationCenter) {
        lock.withLock {
            entries.append((center, observer))
        }
    }

    func removeAll() {
        let current = lock.withLock {
            let copy = entries
            entries.removeAll()
            return copy
        }
        for entry in current {
            entry.center.removeObserver(entry.observer)
        }
    }
}

private struct SyncPublicationStore: UsageStore {
    let devices: [Device]
    private let dailyRows: [UsageRecord]
    private let hourlyRows: [HourlyUsage]

    init(store: any UsageStore) throws {
        devices = store.devices
        dailyRows = try store.records()
        hourlyRows = try store.hourly()
    }

    func records() -> [UsageRecord] { dailyRows }
    func hourly() -> [HourlyUsage] { hourlyRows }
}

private actor SyncWorker {
    private var cachedS3Config: S3SyncConfig?
    private var cachedS3Generation: UInt64?
    private var cachedS3Client: S3ObjectClient?
    private let payloadCache = S3RemotePayloadCache()

    private func s3Client(for config: S3SyncConfig, generation: UInt64) -> S3ObjectClient {
        if let client = cachedS3Client,
           cachedS3Config == config,
           cachedS3Generation == generation {
            return client
        }
        payloadCache.clear()
        let client = S3ObjectClient(config: config)
        cachedS3Config = config
        cachedS3Generation = generation
        cachedS3Client = client
        return client
    }

    func clearS3Cache(beforeGeneration generation: UInt64) {
        if let cachedGeneration = cachedS3Generation, cachedGeneration >= generation {
            return
        }
        payloadCache.clear()
        cachedS3Config = nil
        cachedS3Generation = nil
        cachedS3Client = nil
    }

    func readICloud(root: URL, excludingDeviceID: String) -> [RemoteDeviceSnapshot]? {
        let devices = root.appendingPathComponent("v1/devices", isDirectory: true)
        if FileManager.default.fileExists(atPath: devices.path) {
            guard (try? SyncBackend(root: root).list("v1/devices")) != nil else { return nil }
        }
        return ICloudSync.readRemote(root: root, excludingDeviceID: excludingDeviceID, requestDownloads: true)
    }

    func writeICloud(store: any UsageStore, device: Device, root: URL, appVersion: String, health: [SourceHealth]) -> Bool {
        do {
            try ICloudSync.write(local: store, device: device, root: root, appVersion: appVersion, health: health)
            return true
        } catch {
            return false
        }
    }

    func readS3(
        config: S3SyncConfig,
        configGeneration: UInt64,
        excludingDeviceID: String
    ) async -> Result<[RemoteDeviceSnapshot], any Error> {
        do {
            let client = s3Client(for: config, generation: configGeneration)
            let snapshots = try await S3Sync.readRemote(
                client: client,
                excludingDeviceID: excludingDeviceID,
                now: .now,
                payloadCache: payloadCache
            )
            return .success(snapshots)
        } catch {
            return .failure(error)
        }
    }

    func writeS3(
        store: any UsageStore,
        device: Device,
        config: S3SyncConfig,
        configGeneration: UInt64,
        appVersion: String,
        health: [SourceHealth]
    ) async -> Result<Void, any Error> {
        do {
            let client = s3Client(for: config, generation: configGeneration)
            try await S3Sync.write(
                local: store,
                device: device,
                client: client,
                appVersion: appVersion,
                health: health,
                now: .now,
                supersededAccountDeviceIDs: []
            )
            return .success(())
        } catch {
            return .failure(error)
        }
    }
}

private enum MobileReportTarget: Equatable, Sendable {
    case iCloud
    case s3(S3SyncConfig)
}

/// Keeps container resolution and report writes off the main actor, serialized in FIFO order so an
/// in-flight S3 PUT cannot finish after a later stop/retire DELETE.
private actor MobileReportWorker {
    private var generation = 0
    private var tail: Task<Void, Never>?
    private var cachedS3Config: S3SyncConfig?
    private var cachedS3Client: S3ObjectClient?

    private func s3Client(for config: S3SyncConfig) -> S3ObjectClient {
        if let client = cachedS3Client, cachedS3Config == config {
            return client
        }
        let client = S3ObjectClient(config: config)
        cachedS3Config = config
        cachedS3Client = client
        return client
    }

    private func clearCachedS3Client() {
        cachedS3Config = nil
        cachedS3Client = nil
    }

    func nextGeneration() -> Int {
        generation += 1
        return generation
    }

    private func serialized<T: Sendable>(
        _ operation: @escaping @Sendable (isolated MobileReportWorker) async -> T
    ) async -> T {
        let previous = tail
        let (stream, continuation) = AsyncStream<T>.makeStream()
        let next = Task { [self] in
            await previous?.value
            let value = await operation(self)
            continuation.yield(value)
            continuation.finish()
        }
        tail = next
        var iterator = stream.makeAsyncIterator()
        return await iterator.next()!
    }

    func publish(
        _ report: MobileReport,
        target: MobileReportTarget,
        generation expected: Int
    ) async -> MobileReportPublishStatus? {
        await serialized { worker in
            guard expected == worker.generation else { return nil }
            switch target {
            case .iCloud:
                worker.clearCachedS3Client()
                guard let container = await MobileReportPublisher.containerURL() else {
                    return expected == worker.generation ? .unavailable : nil
                }
                guard expected == worker.generation else { return nil }
                return MobileReportPublisher.publish(report, into: container)
            case .s3(let config):
                let client = worker.s3Client(for: config)
                let status = await MobileReportPublisher.publishToS3(report, client: client, now: .now)
                guard expected == worker.generation else { return nil }
                return status
            }
        }
    }

    func stop(deviceId: String, targets: [MobileReportTarget]) async -> MobileReportPublishStatus? {
        generation += 1
        clearCachedS3Client()
        guard !targets.isEmpty else { return .disabled }
        let started = generation
        return await serialized { worker in
            worker.clearCachedS3Client()
            guard started == worker.generation else { return nil }
            var lastStatus: MobileReportPublishStatus = .disabled
            for target in targets {
                lastStatus = await Self.deleteReport(deviceId: deviceId, target: target)
            }
            guard started == worker.generation else { return nil }
            return lastStatus
        }
    }

    /// Invalidates any in-flight mobile report publication from an older sync configuration and, when needed,
    /// deletes this Mac's report from the retired backend or bucket in FIFO order.
    func invalidate(deviceId: String, retiring target: MobileReportTarget?) async {
        generation += 1
        clearCachedS3Client()
        guard let target else { return }
        await serialized { worker in
            worker.clearCachedS3Client()
            _ = await Self.deleteReport(deviceId: deviceId, target: target)
        }
    }

    private static func deleteReport(deviceId: String, target: MobileReportTarget) async -> MobileReportPublishStatus {
        switch target {
        case .iCloud:
            guard let container = await MobileReportPublisher.containerURL() else {
                return .unavailable
            }
            do {
                try MobileReportPublisher.remove(deviceId: deviceId, from: container)
                return .disabled
            } catch let error as MobileReportPublishError {
                switch error {
                case .invalidDeviceId: return .failed("Invalid device ID")
                case .reportTooLarge: return .failed("Report exceeds the 512 KB limit")
                case .writeFailed: return .failed("Could not write the report")
                }
            } catch {
                return .failed("Could not write the report")
            }
        case .s3(let config):
            let client = S3ObjectClient(config: config)
            return await MobileReportPublisher.stopOnS3(deviceId: deviceId, client: client)
        }
    }
}
