import Foundation
import Observation
import SwiftUI

@Observable
@MainActor
final class AppModel {
    private(set) var report: MobileReport?
    private(set) var state: ReportState = .noReport
    private(set) var isLoading = false
    private(set) var demoMode: Bool
    private(set) var syncMode: MobileSyncSourceMode
    private(set) var s3Config: S3SyncConfig?
    private(set) var comparison: ComparisonLine?
    private(set) var lastLoadedAt: Date?

    @ObservationIgnored private let cache = ReportCache()
    @ObservationIgnored private let iCloudSource = ICloudReportSource()
    @ObservationIgnored private let demoSource = DemoReportSource()
    @ObservationIgnored private let comparisons = ComparisonCatalog.load()
    @ObservationIgnored private var identityTask: Task<Void, Never>?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var loadGeneration: UInt64 = 0
    @ObservationIgnored private var hasStarted = false

    private static let demoModeKey = "TokenTakenDemoMode"
    private static let syncModeKey = "TokenTakenSyncMode"

    init() {
        let storedDemo = UserDefaults.standard.bool(forKey: Self.demoModeKey)
        demoMode = storedDemo

        let storedS3 = S3KeychainStore.load()
        s3Config = storedS3

        if let rawMode = UserDefaults.standard.string(forKey: Self.syncModeKey),
           let savedMode = MobileSyncSourceMode(rawValue: rawMode) {
            syncMode = savedMode
        } else {
            syncMode = storedS3 != nil ? .s3 : .iCloud
        }

        if !storedDemo, let cached = cache.read() {
            // Show the last good numbers immediately; the source load replaces them when it lands.
            report = cached.report
            state = cached.state
        } else if !storedDemo, syncMode == .s3, storedS3?.isComplete != true {
            state = .s3NotConfigured
        }
    }

    func start() async {
        guard !hasStarted else { return }
        hasStarted = true
        observeUbiquityIdentity()
        await reload()
    }

    func reload() async {
        loadTask?.cancel()
        loadGeneration &+= 1
        let generation = loadGeneration
        let usingDemo = demoMode
        let source: any ReportSource
        if usingDemo {
            source = demoSource
        } else if syncMode == .s3 {
            source = S3ReportSource(config: s3Config)
        } else {
            source = iCloudSource
        }
        isLoading = true

        let task = Task { @MainActor [weak self] in
            let load = await source.load()
            guard let self, self.loadGeneration == generation else { return }
            self.isLoading = false
            self.loadTask = nil
            guard !Task.isCancelled else { return }
            self.apply(load, usingDemo: usingDemo)
        }
        loadTask = task
        await task.value
    }

    func setDemoMode(_ enabled: Bool) async {
        guard enabled != demoMode else { return }
        demoMode = enabled
        UserDefaults.standard.set(enabled, forKey: Self.demoModeKey)
        if !enabled {
            // Leaving demo mode drops synthetic numbers instead of showing them as real ones.
            if let cached = cache.read() {
                report = cached.report
                state = cached.state
            } else {
                report = nil
                state = (syncMode == .s3 && s3Config?.isComplete != true) ? .s3NotConfigured : .noReport
            }
            comparison = makeComparison()
        }
        await reload()
    }

    func setSyncMode(_ mode: MobileSyncSourceMode) async {
        guard mode != syncMode else { return }
        syncMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: Self.syncModeKey)
        cache.clear()
        if !demoMode {
            report = nil
            comparison = nil
            state = (mode == .s3 && s3Config?.isComplete != true) ? .s3NotConfigured : .noReport
        }
        await reload()
    }

    func pairS3(syncKey: String) async throws {
        let trimmed = syncKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let config = try S3SyncConfig.decodeSyncKey(trimmed)
        let client = S3ObjectClient(config: config)
        try await client.probeReadOnlyMobileAccess()
        try S3KeychainStore.save(config)

        s3Config = config
        syncMode = .s3
        UserDefaults.standard.set(MobileSyncSourceMode.s3.rawValue, forKey: Self.syncModeKey)
        cache.clear()
        report = nil
        comparison = nil
        if demoMode {
            demoMode = false
            UserDefaults.standard.set(false, forKey: Self.demoModeKey)
        }
        await reload()
    }

    func disconnectS3() async {
        S3KeychainStore.remove()
        s3Config = nil
        cache.clear()
        report = nil
        comparison = nil
        state = .noReport
        syncMode = .iCloud
        UserDefaults.standard.set(MobileSyncSourceMode.iCloud.rawValue, forKey: Self.syncModeKey)
        await reload()
    }

    private func apply(_ load: ReportLoad, usingDemo: Bool) {
        if let loaded = load.report {
            report = loaded
            state = load.state
            if !usingDemo { cache.write(loaded) }
        } else if !usingDemo, load.state == .noReport || load.state == .s3NotConfigured {
            // Source is reachable and holds no report files (or S3 is not configured yet).
            cache.clear()
            report = nil
            state = load.state
        } else {
            // Keep the last good copy on screen; the state tells the UI why it may be old.
            state = load.state
        }
        comparison = makeComparison()
        lastLoadedAt = .now
    }

    private func makeComparison() -> ComparisonLine? {
        guard let comparisons, let total = report?.totals.last30Days.total else { return nil }
        return comparisons.pick(tokens: total, locale: .current)
    }

    /// iCloud sign-out or container change: the cached copy belongs to the old account.
    private func observeUbiquityIdentity() {
        guard identityTask == nil else { return }
        identityTask = Task { [weak self] in
            for await _ in ICloudReportSource.identityChangeStream() {
                guard let self else { continue }
                guard self.syncMode != .s3 else { continue }
                self.cache.clear()
                guard !self.demoMode else { continue }
                self.report = nil
                self.comparison = nil
                self.state = .iCloudUnavailable
                await self.reload()
            }
        }
    }
}
