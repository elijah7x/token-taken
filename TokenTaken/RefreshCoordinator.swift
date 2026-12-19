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
    /// Short retry when an overdue fallback tick wakes during an in-flight refresh,
    /// avoiding a full 4-hour penalty if that refresh does not complete.
    static let inFlightRetryDelay: TimeInterval = 60
    static let inFlightRetryTolerance: TimeInterval = 15
    /// A launch sooner than this after the last successful collection reuses the stored numbers;
    /// re-reading every log seconds after the previous read cannot find new data.
    static let launchRefreshFreshness: TimeInterval = 15 * 60
    /// Re-read remotes caught mid-write or awaiting iCloud download without waiting for the 4-hour fallback;
    /// the early retries pick up iCloud downloads requested by the first read.
    static let remoteRetryDelays: [TimeInterval] = [10, 30, 120, 600]
    static let remoteRetryTolerance: TimeInterval = 15
    /// Throttle foreground remote-only refreshes (surface open, app activation, wake) so rapid focus
    /// switches do not hammer iCloud or S3 while still keeping cross-device totals fresh.
    static let foregroundRemoteRefreshCooldown: TimeInterval = 30
    static let foregroundRemoteRetryCooldown: TimeInterval = 10
    static let wakeRemoteRefreshDelay: TimeInterval = 2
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
    /// True once at least one read or write against the currently configured sync backend has succeeded.
    private(set) var hasConfirmedSyncConnection = false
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
    /// Set when removing a persisted retired/disabled iPhone report fails and awaits retry.
    private(set) var mobileReportRemovalFailure: MobileReportRemovalFailure?

    @ObservationIgnored let store: SQLiteUsageStore
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored var onMobileReportRemovalFailureChange: ((MobileReportRemovalFailure?) -> Void)?
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let deviceID: String
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var readRemotesTask: Task<Void, Never>?
    @ObservationIgnored private var readRemotesGeneration: UInt64 = 0
    @ObservationIgnored private var remoteReadSequence: UInt64 = 0
    @ObservationIgnored private var activeRemoteReadCount = 0
    @ObservationIgnored private var lastRemoteReadSuccessAt: Date?
    @ObservationIgnored private var lastRemoteReadAttemptAt: Date?
    @ObservationIgnored private var wakeRemoteRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var trailingRemoteRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var deferredRemoteRetryAfterRefresh = false
    @ObservationIgnored private var pendingForegroundRemoteRefresh = false
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var remoteRetryTask: Task<Void, Never>?
    @ObservationIgnored private var remoteRetryAttempt = 0
    @ObservationIgnored private var syncConfigGeneration: UInt64 = 0
    @ObservationIgnored private var syncReadErrorSummary: String?
    @ObservationIgnored private var syncWriteErrorSummary: String?
    @ObservationIgnored private var didObserveWake = false
    @ObservationIgnored private var isSystemSleeping = false
    @ObservationIgnored private var hadPendingRemoteRetryBeforeSleep = false
    @ObservationIgnored private var lastRemoteReadFailed = false
    @ObservationIgnored private var pendingRemoteReadFailureBeforeSleep = false
    @ObservationIgnored private var didObserveUbiquityIdentity = false
    @ObservationIgnored private var engineStatusGeneration: UInt64 = 0
    @ObservationIgnored private var engineStatusTask: Task<EngineStatus, Never>?
    @ObservationIgnored private let observerTokens = ObserverTokens()
    @ObservationIgnored private var lastUbiquityIdentityToken: (any NSCoding & NSCopying & NSObjectProtocol)?
    @ObservationIgnored private var lastAttempt: Date?
    @ObservationIgnored private let syncWorker = SyncWorker()
    @ObservationIgnored private var mobileReportTask: Task<Void, Never>?
    @ObservationIgnored private var mobileReportActionTask: Task<Void, Never>?
    @ObservationIgnored private var lastMobileReportInvalidationTask: Task<Void, Never>?
    @ObservationIgnored private let mobileReportWorker: MobileReportWorker
    @ObservationIgnored private var activeMobileReportTarget: MobileReportTarget?
    @ObservationIgnored private var persistedPendingMobileRemovals: [MobileReportTarget] = []
    @ObservationIgnored private var persistedMobileRemovalEnqueueToken: UInt64 = 0
    @ObservationIgnored private var persistedMobileRemovalTokens: [MobileReportDestination: UInt64] = [:]
    @ObservationIgnored private var persistedMobileRemovalTask: Task<Void, Never>?
    @ObservationIgnored private var persistedMobileRemovalNeedsAnotherPass = false
    @ObservationIgnored private var persistedMobileRemovalRetryTask: Task<Void, Never>?
    @ObservationIgnored private var persistedMobileRemovalRetryAttempt = 0
    @ObservationIgnored private var persistedMobileRemovalRevision: UInt64 = 0
    @ObservationIgnored private var hasLoadedPersistedMobileRemovals = false
    @ObservationIgnored private var pendingLegacyICloudCleanup = false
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
        let resolvedLastRefresh = resolvedHealth.compactMap(\.lastSuccess).max()
        lastRefresh = resolvedLastRefresh
        lastCompletedScan = resolvedLastRefresh ?? resolvedHealth.compactMap(\.lastAttempt).max()
        let initialTarget = Self.resolveMobileReportTarget(mode: settings.syncMode, s3Config: settings.s3Config)
        activeMobileReportTarget = initialTarget
        mobileReportWorker = MobileReportWorker(initialTarget: initialTarget)
        if settings.syncMode == .s3, initialTarget == nil {
            mobileReportStatus = .unavailable
        }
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
    }

    deinit {
        observerTokens.removeAll()
    }

    func start() {
        guard refreshTask == nil else { return }
        observeWakeIfNeeded()
        observeUbiquityIdentityIfNeeded()
        let currentTarget = Self.resolveMobileReportTarget(mode: settings.syncMode, s3Config: settings.s3Config)
        if settings.needsLegacyICloudMobileReportCleanup {
            if currentTarget == .iCloud || Self.isSyntheticLaunch {
                settings.clearLegacyICloudMobileReportCleanup()
            } else {
                _ = enqueuePersistedPendingMobileRemoval(.iCloud)
                pendingLegacyICloudCleanup = true
            }
        }
        let refreshImmediately = needsLaunchRefresh
        scheduleLoop(refreshImmediately: refreshImmediately)
        // A skipped launch refresh still reads the other Macs: their rows are not this Mac's logs, and
        // leaving them unread would hide synced devices until the next collection.
        if !refreshImmediately {
            runReadRemotes { [weak self] in
                // Republish too, or Settings reports the iPhone report as unpublished until the hourly loop runs.
                guard let self else { return }
                if Self.resolveMobileReportTarget(mode: self.settings.syncMode, s3Config: self.settings.s3Config) != nil {
                    await self.publishMobileReport()
                }
            }
        }
        if currentTarget != nil {
            startMobileReportLoop()
        } else {
            mobileReportStatus = settings.syncMode == .off ? .disabled : .unavailable
        }
        drainPersistedPendingMobileRemovals(resetBackoff: true)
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
        if userInitiated {
            isSystemSleeping = false
        } else if isSystemSleeping {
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
            resumePendingRemoteRetryIfNeeded()
            if deferredRemoteRetryAfterRefresh {
                let readFailed = syncReadFailed || lastRemoteReadFailed
                deferredRemoteRetryAfterRefresh = false
                if !isSystemSleeping, settings.syncEnabled, remoteRetryTask == nil {
                    updateRemoteRetry(isRetry: false, readFailed: readFailed)
                }
            }
            if pendingForegroundRemoteRefresh {
                pendingForegroundRemoteRefresh = false
                refreshRemotesIfNeeded()
            }
            notifyIfChanged()
        }
        cancelRemoteRetry()
        deferredRemoteRetryAfterRefresh = false
        pendingForegroundRemoteRefresh = false
        wakeRemoteRefreshTask?.cancel()
        wakeRemoteRefreshTask = nil
        trailingRemoteRefreshTask?.cancel()
        trailingRemoteRefreshTask = nil
        readRemotesGeneration &+= 1
        readRemotesTask?.cancel()
        readRemotesTask = nil
        await refreshEngineStatusForCollection()
        guard !Task.isCancelled else { return }

        let remotesDuration = ElapsedMilliseconds()
        let remotesTask: Task<Void, Never>?
        let remotesGeneration: UInt64?
        if settings.syncMode != .off {
            readRemotesGeneration &+= 1
            let generation = readRemotesGeneration
            let task = Task { [weak self] in
                guard let self else { return }
                let remotesStart = ContinuousClock.now
                await self.readRemotes()
                remotesDuration.value = Self.elapsedMilliseconds(since: remotesStart)
            }
            readRemotesTask = task
            remotesTask = task
            remotesGeneration = generation
        } else {
            remotesTask = nil
            remotesGeneration = nil
        }

        if userInitiated {
            CursorCollector.clearKeychainDecline(in: CollectorStateFile<CollectionStamp>.defaultDirectory)
        }
        let collectors = makeCollectors()
        let store = store
        let device = LocalDevice.device(withID: deviceID)
        let attemptedAt = Date.now
        lastAttempt = attemptedAt
        let runner = CollectionRunner(
            store: store,
            device: device,
            collectors: collectors,
            supplementalReader: TivanoOneShotUsageReader(
                stateDirectory: CollectorStateFile<CollectionStamp>.defaultDirectory
            )
        )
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
            if let remotesGeneration, readRemotesGeneration == remotesGeneration {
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
            if let remotesGeneration, readRemotesGeneration == remotesGeneration {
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
        if Self.resolveMobileReportTarget(mode: settings.syncMode, s3Config: settings.s3Config) != nil {
            runMobileReportAction { await $0.publishMobileReport() }
        } else {
            mobileReportStatus = settings.syncMode == .off ? .disabled : .unavailable
        }
        if userInitiated && !persistedPendingMobileRemovals.isEmpty {
            drainPersistedPendingMobileRemovals(resetBackoff: true)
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

    nonisolated static func resolveMobileReportTarget(mode: SyncMode, s3Config: S3SyncConfig?) -> MobileReportTarget? {
        switch mode {
        case .off:
            nil
        case .iCloud:
            .iCloud
        case .s3:
            if let config = s3Config, config.isComplete {
                .s3(config)
            } else {
                nil
            }
        }
    }

    private func handleSyncConfigurationChange() {
        syncConfigGeneration &+= 1
        let generation = syncConfigGeneration
        wakeRemoteRefreshTask?.cancel()
        wakeRemoteRefreshTask = nil
        trailingRemoteRefreshTask?.cancel()
        trailingRemoteRefreshTask = nil
        readRemotesGeneration &+= 1
        remoteReadSequence &+= 1
        readRemotesTask?.cancel()
        readRemotesTask = nil
        syncTask?.cancel()
        syncTask = nil
        cancelRemoteRetry()
        deferredRemoteRetryAfterRefresh = false
        pendingForegroundRemoteRefresh = false
        lastRemoteReadSuccessAt = nil
        lastRemoteReadAttemptAt = nil
        hasConfirmedSyncConnection = false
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
        if let previous = activeMobileReportTarget, !previous.matchesDestination(nextTarget) {
            retiredTarget = previous
        } else {
            retiredTarget = nil
        }
        activeMobileReportTarget = nextTarget
        if let retiredTarget {
            let didEnqueue = enqueuePersistedPendingMobileRemoval(retiredTarget)
            if didEnqueue && persistedMobileRemovalTask != nil {
                persistPendingMobileRemovals()
            }
        }
        if let nextTarget {
            removePersistedPendingMobileRemoval(nextTarget, deferPersistIfNonEmpty: true)
            if nextTarget == .iCloud && (pendingLegacyICloudCleanup || settings.needsLegacyICloudMobileReportCleanup) {
                pendingLegacyICloudCleanup = false
                settings.clearLegacyICloudMobileReportCleanup()
            }
            startMobileReportLoop()
        } else {
            stopMobileReportLoop()
            mobileReportStatus = settings.syncMode == .off ? .disabled : .unavailable
        }

        let worker = mobileReportWorker
        lastMobileReportInvalidationTask = Task {
            await worker.invalidate(
                configGeneration: generation,
                nextTarget: nextTarget
            )
        }
        if !persistedPendingMobileRemovals.isEmpty {
            drainPersistedPendingMobileRemovals(resetBackoff: true)
        }

        switch settings.syncMode {
        case .off:
            break
        case .iCloud, .s3:
            runReadRemotes { [weak self] in
                guard let self else { return }
                if Self.resolveMobileReportTarget(mode: self.settings.syncMode, s3Config: self.settings.s3Config) != nil {
                    await self.publishMobileReport()
                }
            }
            Task { [weak self] in
                await self?.scheduleSyncWrite()
            }
        }
    }

    private var canAttemptRemoteRead: Bool {
        switch settings.syncMode {
        case .off:
            false
        case .iCloud:
            true
        case .s3:
            settings.s3Config?.isComplete == true
        }
    }

    func refreshRemotesIfNeeded(now: Date = .now) {
        guard canAttemptRemoteRead, !isSystemSleeping else {
            return
        }
        if isRefreshing {
            pendingForegroundRemoteRefresh = true
            return
        }
        guard activeRemoteReadCount == 0,
              readRemotesTask == nil
        else {
            return
        }
        let useRetryCooldown = syncReadFailed || (settings.syncMode == .iCloud && !iCloudAvailable)
        if useRetryCooldown {
            if let lastAttempt = lastRemoteReadAttemptAt {
                let elapsed = now.timeIntervalSince(lastAttempt)
                if elapsed >= 0, elapsed < Self.foregroundRemoteRetryCooldown {
                    scheduleTrailingRemoteRefresh(after: Self.foregroundRemoteRetryCooldown - elapsed)
                    return
                }
            }
        } else if let lastSuccess = lastRemoteReadSuccessAt {
            let elapsed = now.timeIntervalSince(lastSuccess)
            if elapsed >= 0, elapsed < Self.foregroundRemoteRefreshCooldown {
                scheduleTrailingRemoteRefresh(after: Self.foregroundRemoteRefreshCooldown - elapsed)
                return
            }
        }
        trailingRemoteRefreshTask?.cancel()
        trailingRemoteRefreshTask = nil
        runReadRemotes()
    }

    private func scheduleTrailingRemoteRefresh(after delay: TimeInterval) {
        guard canAttemptRemoteRead,
              !isSystemSleeping,
              trailingRemoteRefreshTask == nil
        else {
            return
        }
        let clampedDelay = max(0.05, delay + 0.05)
        trailingRemoteRefreshTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(clampedDelay))
            } catch {
                return
            }
            guard let self else { return }
            if !Task.isCancelled {
                self.trailingRemoteRefreshTask = nil
            }
            guard !Task.isCancelled, !self.isSystemSleeping else { return }
            self.refreshRemotesIfNeeded()
        }
    }

    private func runReadRemotes(afterRead: (@MainActor @Sendable () async -> Void)? = nil) {
        trailingRemoteRefreshTask?.cancel()
        trailingRemoteRefreshTask = nil
        readRemotesTask?.cancel()
        readRemotesGeneration &+= 1
        let generation = readRemotesGeneration
        readRemotesTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.readRemotesGeneration == generation {
                    self.readRemotesTask = nil
                }
            }
            await self.readRemotes()
            guard !Task.isCancelled else { return }
            await afterRead?()
        }
    }

    private func readRemotes(isRetry: Bool = false) async {
        guard !Task.isCancelled else { return }
        guard settings.syncMode != .off else { return }
        deferredRemoteRetryAfterRefresh = false
        remoteReadSequence &+= 1
        let readSequence = remoteReadSequence
        activeRemoteReadCount += 1
        defer { activeRemoteReadCount -= 1 }
        lastRemoteReadAttemptAt = Date.now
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
            guard settings.syncMode == .iCloud,
                  syncConfigGeneration == generation,
                  remoteReadSequence == readSequence,
                  !Task.isCancelled
            else { return }
            guard let snapshots else {
                markRemotesUnavailable()
                setSyncReadFailed(true)
                syncReadErrorSummary = nil
                updateSyncErrorSummary()
                updateRemoteRetry(isRetry: isRetry, readFailed: true)
                notifyIfChanged()
                return
            }
            lastRemoteReadSuccessAt = Date.now
            hasConfirmedSyncConnection = true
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
            guard settings.syncMode == .s3,
                  syncConfigGeneration == generation,
                  remoteReadSequence == readSequence,
                  !Task.isCancelled
            else { return }
            switch result {
            case .success(let snapshots):
                lastRemoteReadSuccessAt = Date.now
                hasConfirmedSyncConnection = true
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
        lastRemoteReadFailed = readFailed
        let needsRetry = readFailed || remoteSnapshots.contains {
            $0.status.state == .unavailable || $0.status.state == .partial
        }
        guard needsRetry, settings.syncEnabled else {
            hadPendingRemoteRetryBeforeSleep = false
            pendingRemoteReadFailureBeforeSleep = false
            lastRemoteReadFailed = false
            remoteRetryAttempt = 0
            return
        }
        if isSystemSleeping {
            hadPendingRemoteRetryBeforeSleep = true
            if readFailed {
                pendingRemoteReadFailureBeforeSleep = true
            }
            return
        }
        hadPendingRemoteRetryBeforeSleep = false
        pendingRemoteReadFailureBeforeSleep = false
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
            self.remoteRetryTask = nil
            if self.isRefreshing {
                self.deferredRemoteRetryAfterRefresh = true
                return
            }
            guard self.activeRemoteReadCount == 0 else { return }
            await self.readRemotes(isRetry: true)
        }
    }

    private func cancelRemoteRetry(clearSleepResume: Bool = true) {
        remoteRetryTask?.cancel()
        remoteRetryTask = nil
        remoteRetryAttempt = 0
        deferredRemoteRetryAfterRefresh = false
        if clearSleepResume {
            hadPendingRemoteRetryBeforeSleep = false
            pendingRemoteReadFailureBeforeSleep = false
            lastRemoteReadFailed = false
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
                if succeeded {
                    self.hasConfirmedSyncConnection = true
                }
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
                    self.hasConfirmedSyncConnection = true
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
        guard remoteSnapshots != snapshots else { return }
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

    /// Publishes the merged view of every device this Mac can read to the active Sync backend.
    private func publishMobileReport() async {
        let mode = settings.syncMode
        let s3Config = settings.s3Config
        guard let target = Self.resolveMobileReportTarget(mode: mode, s3Config: s3Config) else {
            mobileReportStatus = mode == .off ? .disabled : .unavailable
            return
        }
        let configGeneration = syncConfigGeneration
        guard let generation = await mobileReportWorker.nextGeneration(
            for: configGeneration,
            target: target
        ) else {
            return
        }
        guard syncConfigGeneration == configGeneration,
              Self.resolveMobileReportTarget(mode: settings.syncMode, s3Config: settings.s3Config) == target
        else {
            return
        }
        let remotes = remoteSnapshots.map(\.status)
        let store: any UsageStore = MergedUsageStore(local: self.store, remote: remoteSnapshots)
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
        guard syncConfigGeneration == configGeneration,
              Self.resolveMobileReportTarget(mode: settings.syncMode, s3Config: settings.s3Config) == target
        else {
            return
        }
        guard let report else {
            mobileReportStatus = .failed("Could not read usage")
            return
        }
        let targetLabel: String = switch target {
        case .s3: "s3"
        case .iCloud: "icloud"
        }
        let publishStart = ContinuousClock.now
        activeMobileReportTarget = target
        removePersistedPendingMobileRemoval(target)
        let status = await mobileReportWorker.publish(report, target: target, generation: generation)
        let publishMs = Self.elapsedMilliseconds(since: publishStart)
        guard syncConfigGeneration == configGeneration,
              Self.resolveMobileReportTarget(mode: settings.syncMode, s3Config: settings.s3Config) == target
        else {
            return
        }
        if let status {
            mobileReportStatus = status
            Self.logger.info(
                "mobile_report target=\(targetLabel, privacy: .public) build_ms=\(buildMs, privacy: .public) publish_ms=\(publishMs, privacy: .public)"
            )
        }
    }

    private func setMobileReportRemovalFailure(_ failure: MobileReportRemovalFailure?) {
        if mobileReportRemovalFailure != failure {
            mobileReportRemovalFailure = failure
        }
        onMobileReportRemovalFailureChange?(failure)
    }

    @discardableResult
    private func enqueuePersistedPendingMobileRemoval(_ target: MobileReportTarget) -> Bool {
        guard !target.matchesDestination(activeMobileReportTarget) else { return false }
        persistedMobileRemovalEnqueueToken &+= 1
        persistedMobileRemovalTokens[target.destination] = persistedMobileRemovalEnqueueToken
        if let existingIndex = persistedPendingMobileRemovals.firstIndex(where: { $0.matchesDestination(target) }) {
            persistedPendingMobileRemovals[existingIndex] = target
        } else {
            persistedPendingMobileRemovals.append(target)
        }
        return true
    }

    private func removePersistedPendingEntry(matching target: MobileReportTarget) {
        persistedPendingMobileRemovals.removeAll { $0.matchesDestination(target) }
        persistedMobileRemovalTokens.removeValue(forKey: target.destination)
    }

    private func pruneActiveMobileReportTargetFromPendingRemovals() {
        guard let active = activeMobileReportTarget else { return }
        removePersistedPendingEntry(matching: active)
    }

    private func persistPendingMobileRemovals() {
        guard hasLoadedPersistedMobileRemovals, !Self.isSyntheticLaunch else { return }
        persistedMobileRemovalRevision &+= 1
        let revision = persistedMobileRemovalRevision
        let snapshot = persistedPendingMobileRemovals
        Task.detached(priority: .utility) {
            _ = await PendingMobileReportRemovalStore.shared.save(snapshot, revision: revision)
        }
    }

    @discardableResult
    private func persistPendingMobileRemovalsNow() async -> (saved: Bool, targets: [MobileReportTarget]) {
        guard hasLoadedPersistedMobileRemovals, !Self.isSyntheticLaunch else { return (false, []) }
        persistedMobileRemovalRevision &+= 1
        let revision = persistedMobileRemovalRevision
        let snapshot = persistedPendingMobileRemovals
        let saved = await PendingMobileReportRemovalStore.shared.save(snapshot, revision: revision)
        return (saved, snapshot)
    }

    private func removePersistedPendingMobileRemoval(
        _ target: MobileReportTarget,
        deferPersistIfNonEmpty: Bool = false
    ) {
        guard persistedPendingMobileRemovals.contains(where: { $0.matchesDestination(target) }) else { return }
        removePersistedPendingEntry(matching: target)
        if persistedPendingMobileRemovals.isEmpty {
            cancelPersistedMobileRemovalRetry()
            setMobileReportRemovalFailure(nil)
            persistPendingMobileRemovals()
        } else if !deferPersistIfNonEmpty || persistedMobileRemovalTask != nil {
            persistPendingMobileRemovals()
        }
    }

    private func drainPersistedPendingMobileRemovals(resetBackoff: Bool = false) {
        guard !Self.isSyntheticLaunch else { return }
        cancelPersistedMobileRemovalRetry()
        if resetBackoff {
            persistedMobileRemovalRetryAttempt = 0
        }
        if persistedMobileRemovalTask != nil {
            persistedMobileRemovalNeedsAnotherPass = true
            return
        }
        persistedMobileRemovalTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.persistedMobileRemovalTask = nil }

            if !self.hasLoadedPersistedMobileRemovals {
                let loaded = await PendingMobileReportRemovalStore.shared.load()
                self.hasLoadedPersistedMobileRemovals = true
                let active = self.activeMobileReportTarget
                for target in loaded
                    where !target.matchesDestination(active)
                    && !self.persistedPendingMobileRemovals.contains(where: { $0.matchesDestination(target) })
                {
                    self.persistedPendingMobileRemovals.append(target)
                    self.persistedMobileRemovalEnqueueToken &+= 1
                    self.persistedMobileRemovalTokens[target.destination] = self.persistedMobileRemovalEnqueueToken
                }
            }

            while !Task.isCancelled {
                self.persistedMobileRemovalNeedsAnotherPass = false
                self.pruneActiveMobileReportTargetFromPendingRemovals()
                guard !self.persistedPendingMobileRemovals.isEmpty else {
                    self.persistedMobileRemovalRetryAttempt = 0
                    self.setMobileReportRemovalFailure(nil)
                    _ = await self.persistPendingMobileRemovalsNow()
                    self.completePendingLegacyICloudCleanupIfNeeded(
                        iCloudStillPending: false,
                        durablySavedICloud: false
                    )
                    return
                }

                // Persist pending retirements durably before starting deletion so an exit
                // mid-flight never drops cleanup of a retired report.
                var preSaveTokens = Dictionary(
                    uniqueKeysWithValues: self.persistedPendingMobileRemovals.map {
                        ($0.destination, self.persistedMobileRemovalTokens[$0.destination])
                    }
                )
                var (didPersistBeforeDelete, _) = await self.persistPendingMobileRemovalsNow()
                if !didPersistBeforeDelete && !Task.isCancelled {
                    self.pruneActiveMobileReportTargetFromPendingRemovals()
                    guard !self.persistedPendingMobileRemovals.isEmpty else { continue }
                    preSaveTokens = Dictionary(
                        uniqueKeysWithValues: self.persistedPendingMobileRemovals.map {
                            ($0.destination, self.persistedMobileRemovalTokens[$0.destination])
                        }
                    )
                    (didPersistBeforeDelete, _) = await self.persistPendingMobileRemovalsNow()
                }
                guard !Task.isCancelled else { return }

                self.pruneActiveMobileReportTargetFromPendingRemovals()
                if self.persistedPendingMobileRemovals.isEmpty {
                    continue
                }
                guard didPersistBeforeDelete else {
                    self.setMobileReportRemovalFailure(
                        self.mobileReportRemovalFailure ?? .failed("Could not save pending cleanup")
                    )
                    self.schedulePersistedMobileRemovalRetry()
                    return
                }

                await self.lastMobileReportInvalidationTask?.value
                guard !Task.isCancelled else { return }

                self.pruneActiveMobileReportTargetFromPendingRemovals()
                let hasUnsavedEntries = self.persistedPendingMobileRemovals.contains {
                    preSaveTokens[$0.destination] != self.persistedMobileRemovalTokens[$0.destination]
                }
                if hasUnsavedEntries || self.persistedPendingMobileRemovals.isEmpty {
                    continue
                }

                let snapshot = self.persistedPendingMobileRemovals
                let snapshotTokens = Dictionary(
                    uniqueKeysWithValues: snapshot.map {
                        ($0.destination, self.persistedMobileRemovalTokens[$0.destination])
                    }
                )

                let outcomes = await self.mobileReportWorker.deleteReports(deviceId: self.deviceID, targets: snapshot)
                var latestFailure: MobileReportRemovalFailure?
                var hadReenqueuedTarget = false
                for (target, status) in outcomes {
                    if target.matchesDestination(self.activeMobileReportTarget) {
                        self.removePersistedPendingEntry(matching: target)
                    } else if status == .disabled {
                        if self.persistedMobileRemovalTokens[target.destination] == snapshotTokens[target.destination] {
                            self.removePersistedPendingEntry(matching: target)
                        } else if self.persistedPendingMobileRemovals.contains(where: { $0.matchesDestination(target) }) {
                            hadReenqueuedTarget = true
                        }
                    } else if self.persistedPendingMobileRemovals.contains(where: { $0.matchesDestination(target) }) {
                        latestFailure = Self.removalFailure(for: status)
                    }
                }
                let remaining = self.persistedPendingMobileRemovals
                if remaining.isEmpty {
                    self.persistedMobileRemovalRetryAttempt = 0
                    self.setMobileReportRemovalFailure(nil)
                } else {
                    self.setMobileReportRemovalFailure(latestFailure ?? self.mobileReportRemovalFailure)
                }
                let (didSave, savedTargets) = await self.persistPendingMobileRemovalsNow()
                let iCloudStillPending = self.persistedPendingMobileRemovals.contains {
                    $0.matchesDestination(.iCloud)
                }
                let durablySavedICloud = didSave && savedTargets.contains {
                    $0.matchesDestination(.iCloud)
                }
                self.completePendingLegacyICloudCleanupIfNeeded(
                    iCloudStillPending: iCloudStillPending,
                    durablySavedICloud: durablySavedICloud
                )

                if self.persistedPendingMobileRemovals.isEmpty {
                    return
                }
                if self.persistedMobileRemovalNeedsAnotherPass || hadReenqueuedTarget {
                    continue
                }
                self.schedulePersistedMobileRemovalRetry()
                return
            }
        }
    }

    private func completePendingLegacyICloudCleanupIfNeeded(
        iCloudStillPending: Bool,
        durablySavedICloud: Bool
    ) {
        guard pendingLegacyICloudCleanup else { return }
        guard !iCloudStillPending || durablySavedICloud else { return }
        pendingLegacyICloudCleanup = false
        settings.clearLegacyICloudMobileReportCleanup()
    }

    private func cancelPersistedMobileRemovalRetry() {
        persistedMobileRemovalRetryTask?.cancel()
        persistedMobileRemovalRetryTask = nil
    }

    private func schedulePersistedMobileRemovalRetry() {
        cancelPersistedMobileRemovalRetry()
        guard !persistedPendingMobileRemovals.isEmpty else { return }
        guard !isSystemSleeping else { return }
        guard persistedMobileRemovalRetryAttempt < StorelessMobileReportRemovalCoordinator.maxAutomaticRetries else {
            return
        }
        let delays = StorelessMobileReportRemovalCoordinator.retryDelays
        let index = min(persistedMobileRemovalRetryAttempt, delays.count - 1)
        let delay = delays[index]
        persistedMobileRemovalRetryAttempt += 1
        persistedMobileRemovalRetryTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(
                    for: .seconds(delay),
                    tolerance: .seconds(StorelessMobileReportRemovalCoordinator.retryTolerance)
                )
            } catch {
                return
            }
            guard let self, !Task.isCancelled, !self.isSystemSleeping, !self.persistedPendingMobileRemovals.isEmpty else {
                return
            }
            self.drainPersistedPendingMobileRemovals(resetBackoff: false)
        }
    }

    nonisolated static func removalFailure(for status: MobileReportPublishStatus) -> MobileReportRemovalFailure? {
        switch status {
        case .disabled, .published:
            nil
        case .unavailable:
            .iCloudUnavailable
        case .failed(let message):
            .failed(message)
        }
    }

    private nonisolated static var isSyntheticLaunch: Bool {
        #if DEBUG
        SyntheticLaunchOptions.current != nil
        #else
        false
        #endif
    }

    func reconcileStartupMobileReportState(
        observedConfigurations: [(mode: SyncMode, s3Config: S3SyncConfig?)]
    ) {
        var observedTargets: [MobileReportTarget] = []
        for item in observedConfigurations {
            if let target = Self.resolveMobileReportTarget(mode: item.mode, s3Config: item.s3Config) {
                if let existingIndex = observedTargets.firstIndex(where: { $0.matchesDestination(target) }) {
                    observedTargets[existingIndex] = target
                } else {
                    observedTargets.append(target)
                }
            }
        }
        let currentTarget = Self.resolveMobileReportTarget(mode: settings.syncMode, s3Config: settings.s3Config)
        let retiredTargets = observedTargets.filter { !$0.matchesDestination(currentTarget) }
        guard !retiredTargets.isEmpty else { return }
        for retired in retiredTargets {
            let didEnqueue = enqueuePersistedPendingMobileRemoval(retired)
            if didEnqueue && persistedMobileRemovalTask != nil {
                persistPendingMobileRemovals()
            }
        }
        if refreshTask != nil {
            drainPersistedPendingMobileRemovals(resetBackoff: true)
        }
    }

    private func stopMobileReportLoop() {
        mobileReportTask?.cancel()
        mobileReportTask = nil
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
                guard let self,
                      !Task.isCancelled,
                      Self.resolveMobileReportTarget(mode: self.settings.syncMode, s3Config: self.settings.s3Config) != nil
                else {
                    break
                }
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
        collectors.append(TivanoCodeCollector(deviceID: deviceID, stateDirectory: state))
        collectors.append(CursorCollector(deviceID: deviceID, stateDirectory: state))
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
        let screensWakeToken = center.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleScreensDidWake()
            }
        }
        observerTokens.add(screensWakeToken, center: center)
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
        if persistedPendingMobileRemovals.contains(where: { $0.matchesDestination(.iCloud) }) {
            drainPersistedPendingMobileRemovals(resetBackoff: true)
        }
        guard settings.syncMode == .iCloud else {
            return
        }
        // Switching Apple ID points iCloud Drive at another account, so cached remote Macs no longer belong to this user.
        if !remoteSnapshots.isEmpty {
            setRemoteSnapshots([])
        } else {
            markChanged()
        }
        notifyIfChanged()
        // Re-read first so the republished iPhone report includes the new account's Macs.
        runReadRemotes { [weak self] in
            if self?.settings.syncMode == .iCloud { await self?.publishMobileReport() }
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
            || lastRemoteReadFailed
            || remoteSnapshots.contains { $0.status.state == .unavailable || $0.status.state == .partial }
        if hasPendingRetry && settings.syncEnabled {
            hadPendingRemoteRetryBeforeSleep = true
            if syncReadFailed || lastRemoteReadFailed {
                pendingRemoteReadFailureBeforeSleep = true
            }
        }
        wakeRemoteRefreshTask?.cancel()
        wakeRemoteRefreshTask = nil
        trailingRemoteRefreshTask?.cancel()
        trailingRemoteRefreshTask = nil
        deferredRemoteRetryAfterRefresh = false
        pendingForegroundRemoteRefresh = false
        cancelRemoteRetry(clearSleepResume: false)
        cancelPersistedMobileRemovalRetry()
    }

    private func handleWake() {
        handleWakeRecovery()
    }

    private func handleScreensDidWake() {
        handleWakeRecovery()
    }

    /// Waking either the system or the display proves the Mac is awake (covering desktop Macs
    /// where only display sleep/wake occurs, and recovering from any missed `didWakeNotification`).
    private func handleWakeRecovery() {
        isSystemSleeping = false
        if !persistedPendingMobileRemovals.isEmpty {
            drainPersistedPendingMobileRemovals(resetBackoff: true)
        }
        guard !isRefreshing else { return }
        if let reference = lastCompletedScan ?? lastRefresh ?? lastAttempt,
           Date.now.timeIntervalSince(reference) > Self.fallbackRefreshInterval {
            hadPendingRemoteRetryBeforeSleep = false
            pendingRemoteReadFailureBeforeSleep = false
            wakeRemoteRefreshTask?.cancel()
            wakeRemoteRefreshTask = nil
            trailingRemoteRefreshTask?.cancel()
            trailingRemoteRefreshTask = nil
            scheduleLoop(refreshImmediately: true)
        } else {
            let hadPendingRetry = hadPendingRemoteRetryBeforeSleep
            resumePendingRemoteRetryIfNeeded()
            if !hadPendingRetry {
                scheduleWakeRemoteRefresh()
            }
        }
    }

    private func scheduleWakeRemoteRefresh() {
        guard canAttemptRemoteRead,
              wakeRemoteRefreshTask == nil
        else {
            return
        }
        wakeRemoteRefreshTask = Task { [weak self] in
            do {
                try await Task.sleep(
                    for: .seconds(Self.wakeRemoteRefreshDelay),
                    tolerance: .seconds(1)
                )
            } catch {
                return
            }
            guard let self else { return }
            if !Task.isCancelled {
                self.wakeRemoteRefreshTask = nil
            }
            guard !Task.isCancelled, !self.isSystemSleeping else { return }
            self.refreshRemotesIfNeeded()
        }
    }

    private func resumePendingRemoteRetryIfNeeded() {
        guard hadPendingRemoteRetryBeforeSleep, !isSystemSleeping, !isRefreshing else { return }
        let readFailed = pendingRemoteReadFailureBeforeSleep || syncReadFailed || lastRemoteReadFailed
        hadPendingRemoteRetryBeforeSleep = false
        pendingRemoteReadFailureBeforeSleep = false
        guard settings.syncEnabled, remoteRetryTask == nil else { return }
        updateRemoteRetry(isRetry: false, readFailed: readFailed)
    }

    private func scheduleLoop(refreshImmediately: Bool) {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            guard let self else { return }
            if refreshImmediately, !self.isSystemSleeping, !self.isRefreshing {
                await self.refresh()
            }
            var waitShortRetry = false
            while !Task.isCancelled {
                let delay: TimeInterval
                let tolerance: TimeInterval
                if waitShortRetry {
                    waitShortRetry = false
                    delay = Self.inFlightRetryDelay
                    tolerance = Self.inFlightRetryTolerance
                } else {
                    if let lastScan = self.lastCompletedScan ?? self.lastRefresh {
                        let remaining = Self.fallbackRefreshInterval - Date.now.timeIntervalSince(lastScan)
                        delay = remaining > 0 ? remaining : Self.fallbackRefreshInterval
                    } else {
                        delay = Self.fallbackRefreshInterval
                    }
                    tolerance = Self.fallbackRefreshTolerance
                }
                do {
                    try await Task.sleep(
                        for: .seconds(delay),
                        tolerance: .seconds(tolerance)
                    )
                } catch {
                    break
                }
                guard !Task.isCancelled else { break }
                guard !self.isSystemSleeping else { continue }
                if self.isRefreshing {
                    waitShortRetry = true
                    continue
                }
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

enum MobileReportDestination: Hashable, Sendable {
    case iCloud
    case s3(endpoint: String, bucket: String, prefix: String)
}

enum MobileReportTarget: Codable, Equatable, Sendable {
    case iCloud
    case s3(S3SyncConfig)

    /// Identifies the storage destination independently of credentials or signing metadata
    /// so credential rotation never retires or deletes the active report.
    var destination: MobileReportDestination {
        switch self {
        case .iCloud:
            return .iCloud
        case .s3(let config):
            let normalized = config.normalized()
            return .s3(
                endpoint: Self.canonicalS3Endpoint(normalized.endpoint),
                bucket: normalized.bucket,
                prefix: normalized.prefix
            )
        }
    }

    func matchesDestination(_ other: MobileReportTarget?) -> Bool {
        guard let other else { return false }
        return destination == other.destination
    }

    private static func canonicalS3Endpoint(_ endpoint: String) -> String {
        guard var components = URLComponents(string: endpoint),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(),
              !host.isEmpty
        else {
            return endpoint.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        components.scheme = scheme
        components.host = host
        if (scheme == "https" && components.port == 443) || (scheme == "http" && components.port == 80) {
            components.port = nil
        }
        let pathSegments = components.path.split(separator: "/").map(String.init)
        components.path = pathSegments.isEmpty ? "" : "/" + pathSegments.joined(separator: "/")
        components.query = nil
        components.fragment = nil
        return components.string ?? "\(scheme)://\(host)"
    }
}

/// Persists failed/retired mobile-report deletion targets so storeless sessions and restarts
/// never drop cleanup tasks. Written with 0600 permissions because S3 targets include credentials.
actor PendingMobileReportRemovalStore {
    static let shared = PendingMobileReportRemovalStore()

    private let url: URL
    private var lastRevision: UInt64 = 0

    init(url: URL = AppPaths.s3ConfigURL
        .deletingLastPathComponent()
        .appendingPathComponent("pending-mobile-report-removals.json"))
    {
        self.url = url
    }

    func load() -> [MobileReportTarget] {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([MobileReportTarget].self, from: data)
        else {
            return []
        }
        var unique: [MobileReportTarget] = []
        for target in decoded {
            if let existingIndex = unique.firstIndex(where: { $0.matchesDestination(target) }) {
                unique[existingIndex] = target
            } else {
                unique.append(target)
            }
        }
        return unique
    }

    @discardableResult
    func save(_ targets: [MobileReportTarget], revision: UInt64? = nil) -> Bool {
        if let revision {
            guard revision >= lastRevision else { return false }
            lastRevision = revision
        }
        let manager = FileManager.default
        if targets.isEmpty {
            guard manager.fileExists(atPath: url.path) else { return true }
            do {
                try manager.removeItem(at: url)
                return true
            } catch {
                return false
            }
        }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let data = try encoder.encode(targets)
            let directory = url.deletingLastPathComponent()
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)

            let temporary = directory.appendingPathComponent(".pending-mobile-removals-\(UUID().uuidString).tmp")
            defer { try? manager.removeItem(at: temporary) }

            try data.write(to: temporary, options: [.withoutOverwriting])
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
            if manager.fileExists(atPath: url.path) {
                _ = try manager.replaceItemAt(url, withItemAt: temporary)
            } else {
                try manager.moveItem(at: temporary, to: url)
            }
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return true
        } catch {
            // Keep targets in memory and retry on the next trigger.
            return false
        }
    }
}

/// Manages "Sync to iPhone" report retirement and deletion retries when the local usage store
/// cannot be opened: retires old targets immediately on sync-target switch, retains failed
/// targets on disk across restarts, retries on availability/wake/backoff, and reports failures.
@MainActor
final class StorelessMobileReportRemovalCoordinator {
    static let retryDelays: [TimeInterval] = [60, 300, 900]
    static let retryTolerance: TimeInterval = 15
    static let maxAutomaticRetries = 6

    private let settings: AppSettings
    private weak var model: AppModel?
    private let deviceID: String
    private let persistsToDisk: Bool
    private let store: PendingMobileReportRemovalStore

    private var activeTarget: MobileReportTarget?
    private var pendingTargets: [MobileReportTarget] = []
    private var pendingEnqueueToken: UInt64 = 0
    private var pendingTokens: [MobileReportDestination: UInt64] = [:]
    private var hasLoadedPersistedTargets = false
    private var pendingLegacyICloudCleanup = false
    private var isDraining = false
    private var needsAnotherPass = false
    private var retryAttempt = 0
    private var persistRevision: UInt64 = 0
    private var isSystemSleeping = false
    private var hasPendingRetryAfterSleep = false
    private var bootstrapTask: Task<Void, Never>?
    private var drainTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private let observerTokens = ObserverTokens()

    init(
        settings: AppSettings,
        model: AppModel,
        observedConfigurations: [(mode: SyncMode, s3Config: S3SyncConfig?)],
        persistsToDisk: Bool = true,
        store: PendingMobileReportRemovalStore = .shared
    ) {
        self.settings = settings
        self.model = model
        self.deviceID = LocalDevice.current().id
        self.persistsToDisk = persistsToDisk
        self.store = store

        let currentTarget = RefreshCoordinator.resolveMobileReportTarget(
            mode: settings.syncMode,
            s3Config: settings.s3Config
        )
        var observedTargets: [MobileReportTarget] = []
        for item in observedConfigurations {
            if let target = RefreshCoordinator.resolveMobileReportTarget(mode: item.mode, s3Config: item.s3Config) {
                if let existingIndex = observedTargets.firstIndex(where: { $0.matchesDestination(target) }) {
                    observedTargets[existingIndex] = target
                } else {
                    observedTargets.append(target)
                }
            }
        }

        self.activeTarget = currentTarget

        for target in observedTargets where !target.matchesDestination(currentTarget) {
            _ = enqueue(target)
        }

        if settings.needsLegacyICloudMobileReportCleanup {
            if currentTarget == .iCloud {
                settings.clearLegacyICloudMobileReportCleanup()
            } else {
                _ = enqueue(.iCloud)
                pendingLegacyICloudCleanup = true
            }
        }

        installCallbacks()
        installObservers()
        startBootstrap()
    }

    deinit {
        observerTokens.removeAll()
    }

    func stop() {
        bootstrapTask?.cancel()
        bootstrapTask = nil
        drainTask?.cancel()
        drainTask = nil
        retryTask?.cancel()
        retryTask = nil
        observerTokens.removeAll()
        settings.onSyncEnabledChange = nil
        settings.onSyncConfigChange = nil
    }

    private func installCallbacks() {
        settings.onSyncEnabledChange = { [weak self] in
            self?.handleSyncTargetChange()
        }
        settings.onSyncConfigChange = { [weak self] in
            self?.handleSyncTargetChange()
        }
    }

    private func installObservers() {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let sleepToken = workspaceCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleWillSleep()
            }
        }
        observerTokens.add(sleepToken, center: workspaceCenter)

        let wakeToken = workspaceCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleWake()
            }
        }
        observerTokens.add(wakeToken, center: workspaceCenter)

        let defaultCenter = NotificationCenter.default
        let ubiquityToken = defaultCenter.addObserver(
            forName: .NSUbiquityIdentityDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleUbiquityIdentityChange()
            }
        }
        observerTokens.add(ubiquityToken, center: defaultCenter)
    }

    private func startBootstrap() {
        bootstrapTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if self.persistsToDisk {
                let persisted = await self.store.load()
                guard !Task.isCancelled else { return }
                for target in persisted
                    where !target.matchesDestination(self.activeTarget)
                    && !self.pendingTargets.contains(where: { $0.matchesDestination(target) })
                {
                    _ = self.enqueue(target)
                }
            }
            self.hasLoadedPersistedTargets = true
            self.pruneActiveTargetFromPending()
            if !self.pendingTargets.isEmpty {
                self.scheduleDrain(resetBackoff: true)
            } else {
                _ = await self.persistPendingTargetsNow()
                self.completePendingLegacyICloudCleanupIfNeeded(
                    iCloudStillPending: false,
                    durablySavedICloud: false
                )
            }
        }
    }

    private func handleSyncTargetChange() {
        let nextTarget = RefreshCoordinator.resolveMobileReportTarget(
            mode: settings.syncMode,
            s3Config: settings.s3Config
        )
        let retiredTarget: MobileReportTarget?
        if let previous = activeTarget, !previous.matchesDestination(nextTarget) {
            retiredTarget = previous
        } else {
            retiredTarget = nil
        }
        activeTarget = nextTarget
        if let retiredTarget {
            _ = enqueue(retiredTarget)
        }
        if let nextTarget {
            _ = removePending(nextTarget)
            if nextTarget == .iCloud && (pendingLegacyICloudCleanup || settings.needsLegacyICloudMobileReportCleanup) {
                pendingLegacyICloudCleanup = false
                settings.clearLegacyICloudMobileReportCleanup()
            }
        }
        guard hasLoadedPersistedTargets else { return }
        if !pendingTargets.isEmpty {
            if isDraining {
                persistPendingTargets()
            }
            scheduleDrain(resetBackoff: true)
        } else {
            persistPendingTargets()
            cancelRetry()
            model?.setMobileReportRemovalFailure(nil)
        }
    }

    private func handleWillSleep() {
        isSystemSleeping = true
        if !pendingTargets.isEmpty {
            hasPendingRetryAfterSleep = true
        }
        cancelRetry()
    }

    private func handleWake() {
        isSystemSleeping = false
        let shouldRetry = hasPendingRetryAfterSleep || !pendingTargets.isEmpty
        hasPendingRetryAfterSleep = false
        if shouldRetry && !pendingTargets.isEmpty && hasLoadedPersistedTargets {
            scheduleDrain(resetBackoff: true)
        }
    }

    private func handleUbiquityIdentityChange() {
        guard hasLoadedPersistedTargets, pendingTargets.contains(where: { $0.matchesDestination(.iCloud) }) else {
            return
        }
        scheduleDrain(resetBackoff: true)
    }

    @discardableResult
    private func enqueue(_ target: MobileReportTarget) -> Bool {
        guard !target.matchesDestination(activeTarget) else { return false }
        pendingEnqueueToken &+= 1
        pendingTokens[target.destination] = pendingEnqueueToken
        if let existingIndex = pendingTargets.firstIndex(where: { $0.matchesDestination(target) }) {
            pendingTargets[existingIndex] = target
        } else {
            pendingTargets.append(target)
        }
        return true
    }

    @discardableResult
    private func removePending(_ target: MobileReportTarget) -> Bool {
        guard pendingTargets.contains(where: { $0.matchesDestination(target) }) else { return false }
        pendingTargets.removeAll { $0.matchesDestination(target) }
        pendingTokens.removeValue(forKey: target.destination)
        return true
    }

    private func pruneActiveTargetFromPending() {
        guard let activeTarget else { return }
        _ = removePending(activeTarget)
    }

    private func persistPendingTargets() {
        guard persistsToDisk, hasLoadedPersistedTargets else { return }
        persistRevision &+= 1
        let revision = persistRevision
        let snapshot = pendingTargets
        let store = store
        Task.detached(priority: .utility) {
            _ = await store.save(snapshot, revision: revision)
        }
    }

    @discardableResult
    private func persistPendingTargetsNow() async -> (saved: Bool, targets: [MobileReportTarget]) {
        guard persistsToDisk, hasLoadedPersistedTargets else { return (false, []) }
        persistRevision &+= 1
        let revision = persistRevision
        let snapshot = pendingTargets
        let saved = await store.save(snapshot, revision: revision)
        return (saved, snapshot)
    }

    private func completePendingLegacyICloudCleanupIfNeeded(
        iCloudStillPending: Bool,
        durablySavedICloud: Bool
    ) {
        guard pendingLegacyICloudCleanup else { return }
        guard !iCloudStillPending || durablySavedICloud else { return }
        pendingLegacyICloudCleanup = false
        settings.clearLegacyICloudMobileReportCleanup()
    }

    private func cancelRetry() {
        retryTask?.cancel()
        retryTask = nil
    }

    private func scheduleDrain(resetBackoff: Bool) {
        cancelRetry()
        if resetBackoff {
            retryAttempt = 0
        }
        if isDraining {
            needsAnotherPass = true
            return
        }
        drainTask = Task { @MainActor [weak self] in
            await self?.runDrainLoop()
        }
    }

    private func runDrainLoop() async {
        guard !isDraining else { return }
        isDraining = true
        defer {
            isDraining = false
            drainTask = nil
        }

        while !Task.isCancelled {
            needsAnotherPass = false
            pruneActiveTargetFromPending()
            guard !pendingTargets.isEmpty else {
                retryAttempt = 0
                model?.setMobileReportRemovalFailure(nil)
                _ = await persistPendingTargetsNow()
                completePendingLegacyICloudCleanupIfNeeded(
                    iCloudStillPending: false,
                    durablySavedICloud: false
                )
                return
            }

            // Persist pending retirements durably before starting deletion so an exit
            // mid-flight never drops cleanup of a retired report.
            var preSaveTokens = Dictionary(
                uniqueKeysWithValues: pendingTargets.map { ($0.destination, pendingTokens[$0.destination]) }
            )
            if persistsToDisk {
                var (didPersistBeforeDelete, _) = await persistPendingTargetsNow()
                if !didPersistBeforeDelete && !Task.isCancelled {
                    pruneActiveTargetFromPending()
                    guard !pendingTargets.isEmpty else { continue }
                    preSaveTokens = Dictionary(
                        uniqueKeysWithValues: pendingTargets.map { ($0.destination, pendingTokens[$0.destination]) }
                    )
                    (didPersistBeforeDelete, _) = await persistPendingTargetsNow()
                }
                guard !Task.isCancelled else { return }

                pruneActiveTargetFromPending()
                if pendingTargets.isEmpty {
                    continue
                }
                guard didPersistBeforeDelete else {
                    model?.setMobileReportRemovalFailure(
                        .failed("Could not save pending cleanup")
                    )
                    scheduleRetry()
                    return
                }
            }

            pruneActiveTargetFromPending()
            let hasUnsavedEntries = persistsToDisk && pendingTargets.contains {
                preSaveTokens[$0.destination] != pendingTokens[$0.destination]
            }
            if hasUnsavedEntries || pendingTargets.isEmpty {
                continue
            }

            let snapshot = pendingTargets
            let snapshotTokens = Dictionary(
                uniqueKeysWithValues: snapshot.map { ($0.destination, pendingTokens[$0.destination]) }
            )
            let deviceID = deviceID
            var outcomes: [(MobileReportTarget, MobileReportPublishStatus)] = []
            outcomes.reserveCapacity(snapshot.count)
            for target in snapshot {
                guard !Task.isCancelled else { return }
                if target.matchesDestination(activeTarget) {
                    outcomes.append((target, .disabled))
                    continue
                }
                let status = await Task.detached(priority: .utility) {
                    await MobileReportWorker.deleteReport(deviceId: deviceID, target: target)
                }.value
                outcomes.append((target, status))
            }

            guard !Task.isCancelled else { return }

            var latestFailure: MobileReportRemovalFailure?
            var hadReenqueuedTarget = false
            for (target, status) in outcomes {
                if target.matchesDestination(activeTarget) {
                    _ = removePending(target)
                } else if status == .disabled {
                    if pendingTokens[target.destination] == snapshotTokens[target.destination] {
                        _ = removePending(target)
                    } else if pendingTargets.contains(where: { $0.matchesDestination(target) }) {
                        hadReenqueuedTarget = true
                    }
                } else if pendingTargets.contains(where: { $0.matchesDestination(target) }) {
                    latestFailure = RefreshCoordinator.removalFailure(for: status)
                }
            }
            let (didSave, savedTargets) = await persistPendingTargetsNow()
            let iCloudStillPending = pendingTargets.contains { $0.matchesDestination(.iCloud) }
            let durablySavedICloud = didSave && savedTargets.contains { $0.matchesDestination(.iCloud) }
            completePendingLegacyICloudCleanupIfNeeded(
                iCloudStillPending: iCloudStillPending,
                durablySavedICloud: durablySavedICloud
            )

            if pendingTargets.isEmpty {
                retryAttempt = 0
                model?.setMobileReportRemovalFailure(nil)
                return
            }

            if let latestFailure {
                model?.setMobileReportRemovalFailure(latestFailure)
            }

            if needsAnotherPass || hadReenqueuedTarget {
                continue
            }

            scheduleRetry()
            return
        }
    }

    private func scheduleRetry() {
        cancelRetry()
        guard !pendingTargets.isEmpty else { return }
        if isSystemSleeping {
            hasPendingRetryAfterSleep = true
            return
        }
        guard retryAttempt < Self.maxAutomaticRetries else { return }
        let index = min(retryAttempt, Self.retryDelays.count - 1)
        let delay = Self.retryDelays[index]
        retryAttempt += 1
        retryTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(
                    for: .seconds(delay),
                    tolerance: .seconds(Self.retryTolerance)
                )
            } catch {
                return
            }
            guard let self, !Task.isCancelled, !self.isSystemSleeping, !self.pendingTargets.isEmpty else {
                return
            }
            self.scheduleDrain(resetBackoff: false)
        }
    }
}

/// Keeps container resolution and report writes off the main actor, serialized in FIFO order so an
/// in-flight S3 PUT cannot finish after a later stop/retire DELETE.
private actor MobileReportWorker {
    private var generation = 0
    private var latestConfigGeneration: UInt64 = 0
    private var activeTarget: MobileReportTarget?
    private var tail: Task<Void, Never>?
    private var cachedS3Config: S3SyncConfig?
    private var cachedS3Client: S3ObjectClient?

    init(initialTarget: MobileReportTarget? = nil) {
        activeTarget = initialTarget
    }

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

    func nextGeneration(for configGeneration: UInt64, target: MobileReportTarget) -> Int? {
        guard configGeneration >= latestConfigGeneration else { return nil }
        latestConfigGeneration = configGeneration
        activeTarget = target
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

    /// Invalidates any in-flight mobile report publication from an older sync configuration and updates
    /// the active target before subsequent serialized deletions run.
    func invalidate(
        configGeneration: UInt64,
        nextTarget: MobileReportTarget?
    ) {
        if configGeneration > latestConfigGeneration {
            latestConfigGeneration = configGeneration
            activeTarget = nextTarget
            generation += 1
            clearCachedS3Client()
        } else if configGeneration == latestConfigGeneration {
            activeTarget = nextTarget
        }
    }

    func deleteReports(
        deviceId: String,
        targets: [MobileReportTarget]
    ) async -> [(MobileReportTarget, MobileReportPublishStatus)] {
        guard !targets.isEmpty else { return [] }
        return await serialized { worker in
            var outcomes: [(MobileReportTarget, MobileReportPublishStatus)] = []
            outcomes.reserveCapacity(targets.count)
            for target in targets {
                guard !target.matchesDestination(worker.activeTarget) else {
                    outcomes.append((target, .disabled))
                    continue
                }
                let status = await Self.deleteReport(deviceId: deviceId, target: target)
                outcomes.append((target, status))
            }
            return outcomes
        }
    }

    static func deleteReport(deviceId: String, target: MobileReportTarget) async -> MobileReportPublishStatus {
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
                case .writeFailed: return .failed("Could not remove the report")
                }
            } catch {
                return .failed("Could not remove the report")
            }
        case .s3(let config):
            let client = S3ObjectClient(config: config)
            return await MobileReportPublisher.stopOnS3(deviceId: deviceId, client: client)
        }
    }
}
