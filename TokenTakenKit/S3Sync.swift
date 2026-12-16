import CryptoKit
import Foundation

public enum SyncMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case off = "off"
    case iCloud = "icloud"
    case s3 = "s3"

    public var id: String { rawValue }

    public static func parseStored(_ rawValue: String?) -> SyncMode? {
        guard let trimmed = rawValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty
        else {
            return nil
        }
        switch trimmed.lowercased() {
        case "off":
            return .off
        case "icloud":
            return .iCloud
        case "s3":
            return .s3
        default:
            return nil
        }
    }

    public var storedPreferenceValue: String {
        switch self {
        case .off: "off"
        case .iCloud: "iCloud"
        case .s3: "s3"
        }
    }
}

public enum S3CredentialStore {
    public static func load(url: URL = AppPaths.s3ConfigLocation) -> S3SyncConfig? {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(S3SyncConfig.self, from: data)
        else {
            return nil
        }
        return decoded.normalized()
    }

    public static func save(_ config: S3SyncConfig, url: URL = AppPaths.s3ConfigURL) throws {
        let normalized = config.normalized()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(normalized)

        let manager = FileManager.default
        let directory = url.deletingLastPathComponent()
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)

        let temporary = directory.appendingPathComponent(".s3-sync-\(UUID().uuidString).tmp")
        defer { try? manager.removeItem(at: temporary) }

        try data.write(to: temporary, options: [.withoutOverwriting])
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)

        if manager.fileExists(atPath: url.path) {
            _ = try manager.replaceItemAt(url, withItemAt: temporary)
        } else {
            try manager.moveItem(at: temporary, to: url)
        }
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    public static func remove(url: URL = AppPaths.s3ConfigLocation) throws {
        let manager = FileManager.default
        guard manager.fileExists(atPath: url.path) else { return }
        do {
            try manager.removeItem(at: url)
        } catch CocoaError.fileNoSuchFile {
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileNoSuchFileError {
        }
    }
}

public final class S3RemotePayloadCache: @unchecked Sendable {
    public static let defaultMaxEntries = 128
    public static let defaultMaxCachedRecords = 50_000

    struct Key: Hashable, Sendable {
        let deviceID: String
        let fileName: String
        let sha256: String
    }

    enum Value: Sendable {
        case daily([UsageRecord])
        case hourly([HourlyUsage])
        case accountDaily(accountDeviceID: String, records: [UsageRecord])
        case accountHourly(accountDeviceID: String, records: [HourlyUsage])

        var recordCount: Int {
            switch self {
            case .daily(let records), .accountDaily(_, let records):
                return records.count
            case .hourly(let records), .accountHourly(_, let records):
                return records.count
            }
        }
    }

    private struct Entry {
        var value: Value
        var recordCount: Int
        var lastAccessTick: UInt64
    }

    let maxEntries: Int
    let maxCachedRecords: Int

    private let lock = NSLock()
    private var storage: [Key: Entry] = [:]
    private var totalCachedRecords = 0
    private var accessCounter: UInt64 = 0
    private let memoryPressureSource: any DispatchSourceMemoryPressure

    public init(
        maxEntries: Int = S3RemotePayloadCache.defaultMaxEntries,
        maxCachedRecords: Int = S3RemotePayloadCache.defaultMaxCachedRecords
    ) {
        self.maxEntries = max(0, maxEntries)
        self.maxCachedRecords = max(0, maxCachedRecords)
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical],
            queue: .global(qos: .utility)
        )
        self.memoryPressureSource = source
        source.setEventHandler { [weak self] in
            self?.clear()
        }
        source.resume()
    }

    deinit {
        memoryPressureSource.cancel()
    }

    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        storage.removeAll()
        totalCachedRecords = 0
    }

    func value(for key: Key) -> Value? {
        lock.lock()
        defer { lock.unlock() }
        guard var entry = storage[key] else { return nil }
        accessCounter &+= 1
        entry.lastAccessTick = accessCounter
        storage[key] = entry
        return entry.value
    }

    func setValue(_ value: Value, for key: Key) {
        lock.lock()
        defer { lock.unlock() }
        guard maxEntries > 0, maxCachedRecords > 0 else {
            storage.removeAll()
            totalCachedRecords = 0
            return
        }
        if let existing = storage.removeValue(forKey: key) {
            totalCachedRecords -= existing.recordCount
        }
        let newRecordCount = value.recordCount
        guard newRecordCount <= maxCachedRecords else {
            return
        }
        while !storage.isEmpty,
              storage.count >= maxEntries || totalCachedRecords + newRecordCount > maxCachedRecords,
              let victimKey = storage.min(by: { $0.value.lastAccessTick < $1.value.lastAccessTick })?.key,
              let evicted = storage.removeValue(forKey: victimKey) {
            totalCachedRecords -= evicted.recordCount
        }
        accessCounter &+= 1
        storage[key] = Entry(value: value, recordCount: newRecordCount, lastAccessTick: accessCounter)
        totalCachedRecords += newRecordCount
    }

    func prune(listedDeviceIDs: Set<String>, manifestLiveKeys: [String: Set<Key>]) {
        lock.lock()
        defer { lock.unlock() }
        storage = storage.filter { key, _ in
            guard listedDeviceIDs.contains(key.deviceID) else { return false }
            guard let liveKeys = manifestLiveKeys[key.deviceID] else { return true }
            return liveKeys.contains(key)
        }
        totalCachedRecords = storage.values.reduce(0) { $0 + $1.recordCount }
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return storage.count
    }

    var cachedRecordCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return totalCachedRecords
    }

    var cachedKeys: Set<Key> {
        lock.lock()
        defer { lock.unlock() }
        return Set(storage.keys)
    }
}

public enum S3Sync {
    public static let cliMissingConfigWarningMessage =
        "S3 sync is enabled, but S3 configuration is missing or incomplete; showing local data only"

    public static func cliWarningMessage(for error: any Error) -> String {
        guard let clientError = error as? S3ClientError else {
            return "S3 sync is unavailable; showing local data only"
        }
        switch clientError {
        case .invalidConfig:
            return "S3 sync configuration is invalid; showing local data only"
        case .bucketNotFound:
            return "S3 sync bucket was not found; showing local data only"
        case .unauthorized:
            return "S3 sync authentication failed; showing local data only"
        case .httpStatus(let status, _):
            return "S3 sync request failed (HTTP \(status)); showing local data only"
        case .network:
            return "S3 sync network request failed; showing local data only"
        case .invalidResponse:
            return "S3 sync returned an invalid response; showing local data only"
        case .notFound:
            return "S3 sync object was not found; showing local data only"
        }
    }

    private static let hourlyClockSkewTolerance: TimeInterval = 300
    private static let maxConcurrentDeviceReads = 4
    private static let maxConcurrentFileOperations = 6

    public static func write(
        local: any UsageStore,
        device: Device,
        client: S3ObjectClient,
        appVersion: String,
        health: [SourceHealth] = [],
        now: Date = .now,
        supersededAccountDeviceIDs: Set<String> = []
    ) async throws {
        guard validDeviceID(device.id) else { throw SyncError.invalidSnapshot }

        let folder = "v1/devices/\(device.id)"
        let metadataPath = folder + "/device.json"

        var previousSnapshot: DeviceSyncSnapshot?
        do {
            let data = try await client.getObject(metadataPath)
            guard try schemaVersion(data) == 1 else { throw SyncError.unsupportedSchema }
            let previous = try SyncSnapshot.decode(DeviceSyncSnapshot.self, from: data)
            guard previous.deviceId == device.id else { throw SyncError.invalidSnapshot }
            guard !previous.tombstone else { throw SyncError.tombstoned }
            previousSnapshot = previous
        } catch S3ClientError.notFound {
            previousSnapshot = nil
        }

        let allDaily = try local.records()
        let allHourly = try local.hourly()
        let daily = allDaily.filter { $0.deviceID == device.id }
        guard daily.allSatisfy({ $0.dayInterval != nil }) else { throw SyncError.invalidSnapshot }
        let window = hourlyWindow(now: now)
        let hourly = allHourly.filter {
            $0.deviceID == device.id && window.contains($0.hourStart)
        }

        var payloads: [String: Data] = [:]
        for (month, records) in Dictionary(grouping: daily, by: { String($0.day.prefix(7)) }) {
            payloads["usage-\(month).json"] = try SyncSnapshot.encode(DailySyncSnapshot(records: records))
        }
        payloads["hourly.json"] = try SyncSnapshot.encode(HourlySyncSnapshot(records: hourly))

        let files = try await publish(
            payloads,
            previousHashes: previousSnapshot?.files ?? [:],
            folder: folder,
            client: client
        )

        let previousAccountHashes = Dictionary(
            (previousSnapshot?.accounts ?? []).map { ($0.deviceId, $0.files) },
            uniquingKeysWith: { first, _ in first }
        )
        let accounts = try await accountPublications(
            devices: local.devices,
            daily: allDaily,
            hourly: allHourly,
            window: window,
            health: health,
            previousAccountHashes: previousAccountHashes,
            folder: folder,
            client: client
        )

        let metadata = DeviceSyncSnapshot(
            device: device,
            appVersion: appVersion,
            lastWriteUTC: now,
            files: files,
            sources: health.map(SyncSourceHealth.init),
            accounts: accounts
        )

        // Clean up before replacing the manifest so a retry can clean up any retired account files on failure.
        try await removeSupersededAccountFiles(
            previous: previousSnapshot,
            currentAccounts: accounts,
            localDevices: local.devices,
            explicitSupersededIDs: supersededAccountDeviceIDs,
            folder: folder,
            client: client
        )

        try await client.putObject(SyncSnapshot.encode(metadata), to: metadataPath, contentType: "application/json")
    }

    public static func readRemote(
        client: S3ObjectClient,
        excludingDeviceID: String,
        now: Date = .now,
        payloadCache: S3RemotePayloadCache? = nil
    ) async throws -> [RemoteDeviceSnapshot] {
        let basePrefix = "v1/devices/"
        let listed = try await client.listKeys(prefix: basePrefix, delimiter: "/")
        let deviceIDs = Array(Set(listed.commonPrefixes.compactMap { prefix -> String? in
            guard prefix.hasPrefix(basePrefix) else { return nil }
            let remainder = prefix.dropFirst(basePrefix.count)
            let trimmed = remainder.hasSuffix("/") ? String(remainder.dropLast()) : String(remainder)
            guard validDeviceID(trimmed), trimmed != excludingDeviceID else { return nil }
            return trimmed
        })).sorted()

        let results = try await runBounded(
            deviceIDs,
            maxConcurrency: maxConcurrentDeviceReads
        ) { id in
            try await readDevice(
                id: id,
                client: client,
                now: now,
                payloadCache: payloadCache
            )
        }

        try Task.checkCancellation()

        var snapshots: [RemoteDeviceSnapshot] = []
        var manifestLiveKeys: [String: Set<S3RemotePayloadCache.Key>] = [:]
        snapshots.reserveCapacity(results.count)
        for result in results {
            if let snapshot = result.snapshot {
                snapshots.append(snapshot)
            }
            if let liveKeys = result.liveKeys {
                manifestLiveKeys[result.deviceID] = liveKeys
            }
        }

        payloadCache?.prune(
            listedDeviceIDs: Set(deviceIDs),
            manifestLiveKeys: manifestLiveKeys
        )
        return snapshots.sorted { $0.device.id < $1.device.id }
    }

    // MARK: - Private Write Helpers

    private static func accountPublications(
        devices: [Device],
        daily: [UsageRecord],
        hourly: [HourlyUsage],
        window: ClosedRange<Date>,
        health: [SourceHealth],
        previousAccountHashes: [String: [String: String]],
        folder: String,
        client: S3ObjectClient
    ) async throws -> [AccountPublication] {
        var accounts: [AccountPublication] = []
        for account in devices where account.kind == .account {
            guard let shortID = AccountDeviceID.shortID(account.id) else { continue }
            let rows = daily.filter {
                $0.deviceID == account.id && SourceCatalog.accountSourceIDs.contains($0.sourceID)
            }
            let hours = hourly.filter {
                $0.deviceID == account.id && SourceCatalog.accountSourceIDs.contains($0.sourceID)
                    && window.contains($0.hourStart)
            }
            guard !rows.isEmpty || !hours.isEmpty else { continue }
            guard rows.allSatisfy({ $0.dayInterval != nil }) else { throw SyncError.invalidSnapshot }
            let sources = Set(rows.map(\.sourceID)).union(hours.map(\.sourceID)).sorted()
            guard let collectedAt = sources
                .compactMap({ id in health.first { $0.sourceID == id }?.lastSuccess })
                .max()
            else { continue }

            var payloads: [String: Data] = [:]
            for (month, records) in Dictionary(grouping: rows, by: { String($0.day.prefix(7)) }) {
                payloads["account-\(shortID)-usage-\(month).json"] = try SyncSnapshot.encode(
                    DailySyncSnapshot(records: records)
                )
            }
            payloads["account-\(shortID)-hourly.json"] = try SyncSnapshot.encode(HourlySyncSnapshot(records: hours))

            let files = try await publish(
                payloads,
                previousHashes: previousAccountHashes[account.id] ?? [:],
                folder: folder,
                client: client
            )
            accounts.append(AccountPublication(
                deviceId: account.id,
                displayName: account.name,
                sources: sources,
                collectedAtUTC: collectedAt,
                files: files
            ))
        }
        return accounts
    }

    private struct PublishPayloadEntry: Sendable {
        let name: String
        let data: Data
        let hash: String
        let previousHash: String?
    }

    private static func publish(
        _ payloads: [String: Data],
        previousHashes: [String: String],
        folder: String,
        client: S3ObjectClient
    ) async throws -> [String: String] {
        var files: [String: String] = [:]
        files.reserveCapacity(payloads.count)
        var entries: [PublishPayloadEntry] = []
        entries.reserveCapacity(payloads.count)

        for name in payloads.keys.sorted() {
            let data = payloads[name]!
            let hash = digest(data)
            files[name] = hash
            entries.append(PublishPayloadEntry(
                name: name,
                data: data,
                hash: hash,
                previousHash: previousHashes[name]
            ))
        }

        try await forEachBounded(entries, maxConcurrency: maxConcurrentFileOperations) { entry in
            let relativePath = folder + "/" + entry.name
            let remoteMatches: Bool
            if entry.previousHash == entry.hash {
                remoteMatches = await client.verifyObjectSHA256(entry.hash, at: relativePath)
                try Task.checkCancellation()
            } else {
                remoteMatches = false
            }
            if !remoteMatches {
                try await client.putObject(
                    entry.data,
                    to: relativePath,
                    contentType: "application/json",
                    metadata: ["sha256": entry.hash]
                )
            }
        }

        return files
    }

    private static func removeSupersededAccountFiles(
        previous: DeviceSyncSnapshot?,
        currentAccounts: [AccountPublication],
        localDevices: [Device],
        explicitSupersededIDs: Set<String>,
        folder: String,
        client: S3ObjectClient
    ) async throws {
        let activeAccountIDs = Set(currentAccounts.map(\.deviceId))
        let localAccountIDs = Set(localDevices.filter { $0.kind == .account }.map(\.id))
        let activeAccountSources = Set(currentAccounts.flatMap(\.sources))

        var filesToRemove = Set<String>()
        for oldPub in previous?.accounts ?? [] {
            guard !activeAccountIDs.contains(oldPub.deviceId),
                  let shortID = AccountDeviceID.shortID(oldPub.deviceId) else { continue }
            let isSuperseded = explicitSupersededIDs.contains(oldPub.deviceId)
                || (!localAccountIDs.contains(oldPub.deviceId)
                    && !oldPub.sources.isEmpty
                    && oldPub.sources.allSatisfy { activeAccountSources.contains($0) })
            guard isSuperseded else { continue }
            for name in oldPub.files.keys where isAccountFile(name, shortID: shortID) {
                filesToRemove.insert(name)
            }
        }

        let explicitShortIDs = explicitSupersededIDs
            .filter { !activeAccountIDs.contains($0) && !localAccountIDs.contains($0) }
            .compactMap(AccountDeviceID.shortID)
        if !explicitShortIDs.isEmpty,
           let listed = try? await client.listKeys(prefix: folder + "/", delimiter: "/") {
            for key in listed.keys {
                let name = key.split(separator: "/").last.map(String.init) ?? key
                if explicitShortIDs.contains(where: { isAccountFile(name, shortID: $0) }) {
                    filesToRemove.insert(name)
                }
            }
        }

        try await forEachBounded(filesToRemove.sorted(), maxConcurrency: maxConcurrentFileOperations) { name in
            try await client.deleteObject(folder + "/" + name)
        }
    }

    // MARK: - Private Read Helpers

    private struct DeviceReadResult: Sendable {
        let deviceID: String
        let snapshot: RemoteDeviceSnapshot?
        /// Non-nil when `device.json` was decoded (empty for tombstoned or unsupported devices);
        /// nil when `device.json` transiently failed to read so cached entries are retained.
        let liveKeys: Set<S3RemotePayloadCache.Key>?
    }

    private struct FileManifestEntry: Sendable {
        let name: String
        let hash: String
    }

    private enum DeviceFileReadOutcome: Sendable {
        case hourly([HourlyUsage])
        case daily(fileName: String, records: [UsageRecord])
        case unsupported
        case failed(isHourly: Bool)
    }

    private static func readDevice(
        id: String,
        client: S3ObjectClient,
        now: Date,
        payloadCache: S3RemotePayloadCache?
    ) async throws -> DeviceReadResult {
        let path = "v1/devices/\(id)"
        let metadata: DeviceSyncSnapshot
        do {
            let data = try await client.getObject(path + "/device.json")
            guard try schemaVersion(data) == 1 else {
                return DeviceReadResult(deviceID: id, snapshot: nil, liveKeys: [])
            }
            metadata = try SyncSnapshot.decode(DeviceSyncSnapshot.self, from: data)
            guard metadata.deviceId == id else { throw SyncError.invalidSnapshot }
            guard !metadata.tombstone else {
                return DeviceReadResult(deviceID: id, snapshot: nil, liveKeys: [])
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if Task.isCancelled {
                throw CancellationError()
            }
            return DeviceReadResult(
                deviceID: id,
                snapshot: unavailable(device: Device(id: id, name: id)),
                liveKeys: nil
            )
        }

        var manifestKeys = Set<S3RemotePayloadCache.Key>()
        for (name, hash) in metadata.files {
            manifestKeys.insert(S3RemotePayloadCache.Key(deviceID: id, fileName: name, sha256: hash))
        }
        for account in metadata.accounts {
            for (name, hash) in account.files {
                manifestKeys.insert(S3RemotePayloadCache.Key(deviceID: id, fileName: name, sha256: hash))
            }
        }

        let device = Device(id: id, name: metadata.displayName)
        let sortedFiles = metadata.files.sorted(by: { $0.key < $1.key })
        guard sortedFiles.allSatisfy({ $0.key == "hourly.json" || validMonthFile($0.key) }) else {
            return DeviceReadResult(
                deviceID: id,
                snapshot: unavailable(device: device, lastWrite: metadata.lastWriteUTC),
                liveKeys: manifestKeys
            )
        }

        let oldest = now.addingTimeInterval(-48 * 3_600)
        let newest = now.addingTimeInterval(hourlyClockSkewTolerance)
        var dailyByFileName: [String: [UsageRecord]] = [:]
        var hourly: [HourlyUsage] = []
        var dailyAvailable = true
        var hourlyAvailable = false
        var unsupported = false

        var filesToFetch: [FileManifestEntry] = []
        for (name, hash) in sortedFiles {
            let key = S3RemotePayloadCache.Key(deviceID: id, fileName: name, sha256: hash)
            if let cached = payloadCache?.value(for: key) {
                if name == "hourly.json", case .hourly(let records) = cached {
                    hourly = records.filter { $0.hourStart > oldest && $0.hourStart <= newest }
                    hourlyAvailable = true
                    continue
                }
                if name != "hourly.json", case .daily(let records) = cached {
                    dailyByFileName[name] = records
                    continue
                }
            }
            filesToFetch.append(FileManifestEntry(name: name, hash: hash))
        }

        let outcomes = try await runBounded(
            filesToFetch,
            maxConcurrency: maxConcurrentFileOperations
        ) { entry -> DeviceFileReadOutcome in
            do {
                let data = try await client.getObject(path + "/" + entry.name)
                guard try schemaVersion(data) == 1 else {
                    return .unsupported
                }
                guard digest(data) == entry.hash else {
                    throw SyncError.invalidSnapshot
                }
                let key = S3RemotePayloadCache.Key(deviceID: id, fileName: entry.name, sha256: entry.hash)
                if entry.name == "hourly.json" {
                    let snapshot = try SyncSnapshot.decode(HourlySyncSnapshot.self, from: data)
                    guard snapshot.records.allSatisfy({ $0.deviceID == id }),
                          Set(snapshot.records.map { "\($0.sourceID)\u{0}\($0.hourStart.timeIntervalSince1970)" }).count
                            == snapshot.records.count
                    else {
                        throw SyncError.invalidSnapshot
                    }
                    payloadCache?.setValue(.hourly(snapshot.records), for: key)
                    let filtered = snapshot.records.filter { $0.hourStart > oldest && $0.hourStart <= newest }
                    return .hourly(filtered)
                } else {
                    let snapshot = try SyncSnapshot.decode(DailySyncSnapshot.self, from: data)
                    let month = String(entry.name.dropFirst(6).prefix(7))
                    guard snapshot.records.allSatisfy({
                        $0.deviceID == id && $0.dayInterval != nil && $0.day.hasPrefix(month + "-")
                    }),
                          Set(snapshot.records.map { SyncSnapshot.dailyKey($0) }).count == snapshot.records.count
                    else {
                        throw SyncError.invalidSnapshot
                    }
                    payloadCache?.setValue(.daily(snapshot.records), for: key)
                    return .daily(fileName: entry.name, records: snapshot.records)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if Task.isCancelled {
                    throw CancellationError()
                }
                return .failed(isHourly: entry.name == "hourly.json")
            }
        }

        for outcome in outcomes {
            switch outcome {
            case .hourly(let records):
                hourly = records
                hourlyAvailable = true
            case .daily(let fileName, let records):
                dailyByFileName[fileName] = records
            case .unsupported:
                unsupported = true
            case .failed(let isHourly):
                if isHourly {
                    hourlyAvailable = false
                } else {
                    dailyAvailable = false
                }
            }
        }

        guard !unsupported else {
            return DeviceReadResult(deviceID: id, snapshot: nil, liveKeys: [])
        }

        var daily: [UsageRecord] = []
        if dailyAvailable {
            for (name, _) in sortedFiles where name != "hourly.json" {
                if let records = dailyByFileName[name] {
                    daily.append(contentsOf: records)
                }
            }
        }

        let (accounts, pendingAccountFiles) = try await readAccountPublications(
            metadata.accounts,
            publisherID: id,
            path: path,
            client: client,
            now: now,
            payloadCache: payloadCache
        )

        let stale = now.timeIntervalSince(metadata.lastWriteUTC) > 86_400
        let installedSources = metadata.sources.filter { $0.state != .notInstalled }
        let hasSourceSkipped = installedSources.contains { $0.skippedRecords > 0 }
        let hasSourceStaleOrUnavailable = installedSources.contains {
            $0.state != .ok || ($0.lastSuccess.map { now.timeIntervalSince($0) > 86_400 } ?? true)
        }
        let sourcePartial = hasSourceSkipped || hasSourceStaleOrUnavailable

        let state: RemoteDeviceStatus.State
        if !dailyAvailable && !hourlyAvailable {
            state = .unavailable
        } else if stale {
            state = .stale
        } else if !dailyAvailable || !hourlyAvailable || sourcePartial || pendingAccountFiles {
            state = .partial
        } else {
            state = .ok
        }

        var partialReasons: Set<RemoteDeviceStatus.PartialReason> = []
        if state == .partial || state == .stale {
            if !dailyAvailable { partialReasons.insert(.dailyUnavailable) }
            if !hourlyAvailable { partialReasons.insert(.hourlyUnavailable) }
            if pendingAccountFiles { partialReasons.insert(.accountPending) }
            if hasSourceSkipped { partialReasons.insert(.sourceSkipped) }
            let staleSourceIssue = state == .stale
                ? installedSources.contains {
                    $0.state != .ok || ($0.lastSuccess.map { metadata.lastWriteUTC.timeIntervalSince($0) > 86_400 } ?? true)
                }
                : hasSourceStaleOrUnavailable
            if staleSourceIssue { partialReasons.insert(.sourceStaleOrUnavailable) }
        }

        let snapshot = RemoteDeviceSnapshot(
            device: device,
            daily: daily,
            hourly: hourly,
            status: RemoteDeviceStatus(
                deviceID: id,
                displayName: device.name,
                lastWrite: metadata.lastWriteUTC,
                state: state,
                partialReasons: partialReasons
            ),
            accounts: accounts
        )
        return DeviceReadResult(deviceID: id, snapshot: snapshot, liveKeys: manifestKeys)
    }

    private struct AccountFileFetchTask: Sendable {
        let publicationIndex: Int
        let publicationDeviceID: String
        let sources: Set<String>
        let fileName: String
        let month: String?
        let hash: String
    }

    private enum AccountFileReadOutcome: Sendable {
        case daily(publicationIndex: Int, fileName: String, records: [UsageRecord])
        case hourly(publicationIndex: Int, records: [HourlyUsage])
        case fetchFailed(publicationIndex: Int)
        case invalid(publicationIndex: Int)
    }

    private static func readAccountPublications(
        _ published: [AccountPublication],
        publisherID: String,
        path: String,
        client: S3ObjectClient,
        now: Date,
        payloadCache: S3RemotePayloadCache?
    ) async throws -> (publications: [RemoteAccountPublication], hasPendingDownload: Bool) {
        let oldest = now.addingTimeInterval(-48 * 3_600)
        let newest = now.addingTimeInterval(hourlyClockSkewTolerance)

        struct PreparedPublication {
            let publication: AccountPublication
            let sortedFileNames: [String]
            var dailyByFileName: [String: [UsageRecord]] = [:]
            var hourly: [HourlyUsage] = []
            var valid = true
        }

        var preparedPublications: [PreparedPublication] = []
        var fetchTasks: [AccountFileFetchTask] = []

        for publication in published {
            guard publication.kind == "account",
                  let shortID = AccountDeviceID.shortID(publication.deviceId),
                  !publication.files.isEmpty,
                  !publication.sources.isEmpty,
                  publication.sources.allSatisfy({ SourceCatalog.accountSourceIDs.contains($0) })
            else { continue }

            let sortedFiles = publication.files.sorted(by: { $0.key < $1.key })
            var parsedFiles: [(name: String, month: String?, hash: String)] = []
            parsedFiles.reserveCapacity(sortedFiles.count)
            var whitelistValid = true
            for (name, hash) in sortedFiles {
                let month = accountMonth(name, shortID: shortID)
                guard month != nil || name == "account-\(shortID)-hourly.json" else {
                    whitelistValid = false
                    break
                }
                parsedFiles.append((name: name, month: month, hash: hash))
            }
            guard whitelistValid else { continue }

            let sources = Set(publication.sources)
            var prepared = PreparedPublication(
                publication: publication,
                sortedFileNames: parsedFiles.map(\.name)
            )
            let publicationIndex = preparedPublications.count
            var tasksForPublication: [AccountFileFetchTask] = []

            for file in parsedFiles {
                let key = S3RemotePayloadCache.Key(deviceID: publisherID, fileName: file.name, sha256: file.hash)
                if let cached = payloadCache?.value(for: key) {
                    if file.month != nil, case .accountDaily(let cachedDeviceID, let records) = cached {
                        guard cachedDeviceID == publication.deviceId,
                              records.allSatisfy({ sources.contains($0.sourceID) })
                        else {
                            prepared.valid = false
                            break
                        }
                        prepared.dailyByFileName[file.name] = records
                        continue
                    }
                    if file.month == nil, case .accountHourly(let cachedDeviceID, let records) = cached {
                        guard cachedDeviceID == publication.deviceId,
                              records.allSatisfy({ sources.contains($0.sourceID) })
                        else {
                            prepared.valid = false
                            break
                        }
                        prepared.hourly = records.filter { $0.hourStart > oldest && $0.hourStart <= newest }
                        continue
                    }
                }
                tasksForPublication.append(AccountFileFetchTask(
                    publicationIndex: publicationIndex,
                    publicationDeviceID: publication.deviceId,
                    sources: sources,
                    fileName: file.name,
                    month: file.month,
                    hash: file.hash
                ))
            }

            guard prepared.valid else { continue }
            preparedPublications.append(prepared)
            fetchTasks.append(contentsOf: tasksForPublication)
        }

        var hasPendingDownload = false
        let outcomes = try await runBounded(
            fetchTasks,
            maxConcurrency: maxConcurrentFileOperations
        ) { task -> AccountFileReadOutcome in
            let data: Data
            do {
                data = try await client.getObject(path + "/" + task.fileName)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if Task.isCancelled {
                    throw CancellationError()
                }
                return .fetchFailed(publicationIndex: task.publicationIndex)
            }

            do {
                guard try schemaVersion(data) == 1, digest(data) == task.hash else {
                    return .invalid(publicationIndex: task.publicationIndex)
                }
                let key = S3RemotePayloadCache.Key(
                    deviceID: publisherID,
                    fileName: task.fileName,
                    sha256: task.hash
                )
                if let month = task.month {
                    let snapshot = try SyncSnapshot.decode(DailySyncSnapshot.self, from: data)
                    guard snapshot.records.allSatisfy({
                        $0.deviceID == task.publicationDeviceID && task.sources.contains($0.sourceID)
                            && $0.dayInterval != nil && $0.day.hasPrefix(month + "-")
                    }),
                          Set(snapshot.records.map { SyncSnapshot.dailyKey($0) }).count == snapshot.records.count
                    else {
                        return .invalid(publicationIndex: task.publicationIndex)
                    }
                    payloadCache?.setValue(
                        .accountDaily(accountDeviceID: task.publicationDeviceID, records: snapshot.records),
                        for: key
                    )
                    return .daily(publicationIndex: task.publicationIndex, fileName: task.fileName, records: snapshot.records)
                } else {
                    let snapshot = try SyncSnapshot.decode(HourlySyncSnapshot.self, from: data)
                    guard snapshot.records.allSatisfy({
                        $0.deviceID == task.publicationDeviceID && task.sources.contains($0.sourceID)
                    }),
                          Set(snapshot.records.map { "\($0.sourceID)\u{0}\($0.hourStart.timeIntervalSince1970)" }).count
                            == snapshot.records.count
                    else {
                        return .invalid(publicationIndex: task.publicationIndex)
                    }
                    payloadCache?.setValue(
                        .accountHourly(accountDeviceID: task.publicationDeviceID, records: snapshot.records),
                        for: key
                    )
                    let filtered = snapshot.records.filter { $0.hourStart > oldest && $0.hourStart <= newest }
                    return .hourly(publicationIndex: task.publicationIndex, records: filtered)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if Task.isCancelled {
                    throw CancellationError()
                }
                return .invalid(publicationIndex: task.publicationIndex)
            }
        }

        for outcome in outcomes {
            switch outcome {
            case .daily(let pubIndex, let fileName, let records):
                preparedPublications[pubIndex].dailyByFileName[fileName] = records
            case .hourly(let pubIndex, let records):
                preparedPublications[pubIndex].hourly = records
            case .fetchFailed(let pubIndex):
                hasPendingDownload = true
                preparedPublications[pubIndex].valid = false
            case .invalid(let pubIndex):
                preparedPublications[pubIndex].valid = false
            }
        }

        var publications: [RemoteAccountPublication] = []
        for prepared in preparedPublications where prepared.valid {
            var daily: [UsageRecord] = []
            for name in prepared.sortedFileNames {
                if let records = prepared.dailyByFileName[name] {
                    daily.append(contentsOf: records)
                }
            }
            publications.append(RemoteAccountPublication(
                device: Device(
                    id: prepared.publication.deviceId,
                    name: prepared.publication.displayName,
                    kind: .account
                ),
                publisherID: publisherID,
                collectedAt: prepared.publication.collectedAtUTC,
                daily: daily,
                hourly: prepared.hourly
            ))
        }

        return (publications, hasPendingDownload)
    }

    // MARK: - Concurrency Helpers

    private static func runBounded<Item: Sendable, Result: Sendable>(
        _ items: [Item],
        maxConcurrency: Int,
        operation: @escaping @Sendable (Item) async throws -> Result
    ) async throws -> [Result] {
        try Task.checkCancellation()
        guard !items.isEmpty else { return [] }
        let limit = max(1, min(maxConcurrency, items.count))
        return try await withThrowingTaskGroup(of: Result.self) { group in
            var iterator = items.makeIterator()
            for _ in 0..<limit {
                try Task.checkCancellation()
                if let item = iterator.next() {
                    group.addTask {
                        try Task.checkCancellation()
                        return try await operation(item)
                    }
                }
            }
            var results: [Result] = []
            results.reserveCapacity(items.count)
            while let result = try await group.next() {
                results.append(result)
                if let item = iterator.next() {
                    try Task.checkCancellation()
                    group.addTask {
                        try Task.checkCancellation()
                        return try await operation(item)
                    }
                }
            }
            return results
        }
    }

    private static func forEachBounded<Item: Sendable>(
        _ items: [Item],
        maxConcurrency: Int,
        operation: @escaping @Sendable (Item) async throws -> Void
    ) async throws {
        try Task.checkCancellation()
        guard !items.isEmpty else { return }
        let limit = max(1, min(maxConcurrency, items.count))
        try await withThrowingTaskGroup(of: Void.self) { group in
            var iterator = items.makeIterator()
            for _ in 0..<limit {
                try Task.checkCancellation()
                if let item = iterator.next() {
                    group.addTask {
                        try Task.checkCancellation()
                        try await operation(item)
                    }
                }
            }
            while let _ = try await group.next() {
                if let item = iterator.next() {
                    try Task.checkCancellation()
                    group.addTask {
                        try Task.checkCancellation()
                        try await operation(item)
                    }
                }
            }
        }
    }

    // MARK: - Shared Validation Helpers

    private static func isAccountFile(_ name: String, shortID: String) -> Bool {
        name == "account-\(shortID)-hourly.json" || accountMonth(name, shortID: shortID) != nil
    }

    private static func accountMonth(_ name: String, shortID: String) -> String? {
        let prefix = "account-\(shortID)-usage-"
        guard name.hasPrefix(prefix), name.hasSuffix(".json") else { return nil }
        let month = String(name.dropFirst(prefix.count).dropLast(".json".count))
        guard month.range(of: #"^[0-9]{4}-(0[1-9]|1[0-2])$"#, options: .regularExpression) != nil else { return nil }
        return month
    }

    private static func unavailable(device: Device, lastWrite: Date? = nil) -> RemoteDeviceSnapshot {
        RemoteDeviceSnapshot(
            device: device,
            daily: [],
            hourly: [],
            status: RemoteDeviceStatus(
                deviceID: device.id,
                displayName: device.name,
                lastWrite: lastWrite,
                state: .unavailable
            )
        )
    }

    private static func validDeviceID(_ id: String) -> Bool {
        !id.isEmpty && id != "." && id != ".." && !id.contains("/") && !id.contains("\\") && !id.hasPrefix(".")
    }

    private static func validMonthFile(_ name: String) -> Bool {
        name.range(of: #"^usage-[0-9]{4}-(0[1-9]|1[0-2])\.json$"#, options: .regularExpression) != nil
    }

    private static func hourlyWindow(now: Date) -> ClosedRange<Date> {
        let currentHour = Calendar.current.dateInterval(of: .hour, for: now)!.start
        let cutoff = currentHour.addingTimeInterval(-47 * 3_600)
        return cutoff...currentHour
    }

    private static func schemaVersion(_ data: Data) throws -> Int {
        struct Header: Decodable { let schemaVersion: Int }
        return try JSONDecoder().decode(Header.self, from: data).schemaVersion
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

public enum SyncTransportSelection: Equatable, Sendable {
    case off
    case iCloud(root: URL?)
    case s3(config: S3SyncConfig?)
}

public struct RemoteLoadResult: Sendable {
    public let snapshots: [RemoteDeviceSnapshot]
    public let merged: Bool
    public let syncUnavailableMessage: String?

    public init(
        snapshots: [RemoteDeviceSnapshot],
        merged: Bool,
        syncUnavailableMessage: String? = nil
    ) {
        self.snapshots = snapshots
        self.merged = merged
        self.syncUnavailableMessage = syncUnavailableMessage
    }
}

public enum SyncConfiguration {
    public static let appDefaultsSuiteName = "io.github.elijah7x.TokenTaken"

    public static func resolveTransport(
        supportDirectory: URL = AppPaths.supportDirectoryLocation,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        defaults: UserDefaults? = UserDefaults(suiteName: appDefaultsSuiteName),
        iCloudRoot: () -> URL? = { ICloudSync.defaultRoot },
        loadS3Config: (URL) -> S3SyncConfig? = { S3CredentialStore.load(url: $0) }
    ) -> SyncTransportSelection {
        if let syncRootOverride = environment["TOKEN_TAKEN_SYNC_ROOT"], !syncRootOverride.isEmpty {
            return .iCloud(root: ICloudSync.root(environment: environment, fileManager: .default))
        }

        let effectiveSupportDirectory: URL
        if let supportOverride = environment["TOKEN_TAKEN_SUPPORT_DIR"], !supportOverride.isEmpty {
            effectiveSupportDirectory = URL(fileURLWithPath: supportOverride, isDirectory: true)
        } else {
            effectiveSupportDirectory = supportDirectory
        }
        let s3URL = effectiveSupportDirectory.appendingPathComponent("s3-sync.json")
        if !LocalDevice.isDefaultProductionSupportDirectory(effectiveSupportDirectory, environment: environment) {
            if FileManager.default.fileExists(atPath: s3URL.path) {
                return .s3(config: loadS3Config(s3URL))
            }
            return .off
        }

        let mode: SyncMode
        if let parsed = SyncMode.parseStored(defaults?.string(forKey: "syncMode")) {
            mode = parsed
        } else if let defaults, defaults.object(forKey: "syncEnabled") != nil {
            mode = defaults.bool(forKey: "syncEnabled") ? .iCloud : .off
        } else {
            mode = .off
        }

        switch mode {
        case .off:
            return .off
        case .iCloud:
            return .iCloud(root: iCloudRoot())
        case .s3:
            return .s3(config: loadS3Config(s3URL))
        }
    }

    public static func loadRemote(
        selection: SyncTransportSelection,
        excludingDeviceID: String,
        now: Date = .now,
        s3Transport: S3ObjectClient.HTTPTransport? = nil
    ) async -> RemoteLoadResult {
        switch selection {
        case .off:
            return RemoteLoadResult(snapshots: [], merged: false)
        case .iCloud(let root):
            guard let root,
                  FileManager.default.fileExists(
                    atPath: root.appendingPathComponent("v1/devices", isDirectory: true).path
                  )
            else {
                return RemoteLoadResult(snapshots: [], merged: false)
            }
            let snapshots = ICloudSync.readRemote(
                root: root,
                excludingDeviceID: excludingDeviceID,
                now: now,
                requestDownloads: false
            )
            return RemoteLoadResult(snapshots: snapshots, merged: true)
        case .s3(let config):
            guard let config, config.isComplete else {
                return RemoteLoadResult(
                    snapshots: [],
                    merged: false,
                    syncUnavailableMessage: S3Sync.cliMissingConfigWarningMessage
                )
            }
            let client = S3ObjectClient(config: config, transport: s3Transport)
            do {
                let snapshots = try await S3Sync.readRemote(
                    client: client,
                    excludingDeviceID: excludingDeviceID,
                    now: now
                )
                return RemoteLoadResult(snapshots: snapshots, merged: true)
            } catch {
                return RemoteLoadResult(
                    snapshots: [],
                    merged: false,
                    syncUnavailableMessage: S3Sync.cliWarningMessage(for: error)
                )
            }
        }
    }
}
