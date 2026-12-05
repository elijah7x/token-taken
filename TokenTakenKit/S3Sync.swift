import CryptoKit
import Foundation

public enum SyncMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case off = "off"
    case iCloud = "icloud"
    case s3 = "s3"

    public var id: String { rawValue }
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

public enum S3Sync {
    private static let hourlyClockSkewTolerance: TimeInterval = 300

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
        now: Date = .now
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

        var snapshots: [RemoteDeviceSnapshot] = []
        for id in deviceIDs {
            if let snapshot = try await readDevice(id: id, client: client, now: now) {
                snapshots.append(snapshot)
            }
        }
        return snapshots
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

    private static func publish(
        _ payloads: [String: Data],
        previousHashes: [String: String],
        folder: String,
        client: S3ObjectClient
    ) async throws -> [String: String] {
        var files: [String: String] = [:]
        for name in payloads.keys.sorted() {
            let data = payloads[name]!
            let hash = digest(data)
            files[name] = hash
            let relativePath = folder + "/" + name
            let remoteMatches: Bool
            if previousHashes[name] == hash {
                remoteMatches = await client.verifyObjectSHA256(hash, at: relativePath)
            } else {
                remoteMatches = false
            }
            if !remoteMatches {
                try await client.putObject(
                    data,
                    to: relativePath,
                    contentType: "application/json",
                    metadata: ["sha256": hash]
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

        for name in filesToRemove.sorted() {
            try await client.deleteObject(folder + "/" + name)
        }
    }

    // MARK: - Private Read Helpers

    private static func readDevice(
        id: String,
        client: S3ObjectClient,
        now: Date
    ) async throws -> RemoteDeviceSnapshot? {
        let path = "v1/devices/\(id)"
        let metadata: DeviceSyncSnapshot
        do {
            let data = try await client.getObject(path + "/device.json")
            guard try schemaVersion(data) == 1 else { return nil }
            metadata = try SyncSnapshot.decode(DeviceSyncSnapshot.self, from: data)
            guard metadata.deviceId == id else { throw SyncError.invalidSnapshot }
            guard !metadata.tombstone else { return nil }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return unavailable(device: Device(id: id, name: id))
        }

        let device = Device(id: id, name: metadata.displayName)
        var daily: [UsageRecord] = []
        var hourly: [HourlyUsage] = []
        var dailyAvailable = true
        var hourlyAvailable = false
        var unsupported = false

        for (name, hash) in metadata.files.sorted(by: { $0.key < $1.key }) {
            guard name == "hourly.json" || validMonthFile(name) else {
                return unavailable(device: device, lastWrite: metadata.lastWriteUTC)
            }
            do {
                let data = try await client.getObject(path + "/" + name)
                guard try schemaVersion(data) == 1 else { unsupported = true; continue }
                guard digest(data) == hash else { throw SyncError.invalidSnapshot }
                if name == "hourly.json" {
                    let snapshot = try SyncSnapshot.decode(HourlySyncSnapshot.self, from: data)
                    guard snapshot.records.allSatisfy({ $0.deviceID == id }),
                          Set(snapshot.records.map { "\($0.sourceID)\u{0}\($0.hourStart.timeIntervalSince1970)" }).count
                            == snapshot.records.count
                    else {
                        throw SyncError.invalidSnapshot
                    }
                    let oldest = now.addingTimeInterval(-48 * 3_600)
                    let newest = now.addingTimeInterval(hourlyClockSkewTolerance)
                    hourly = snapshot.records.filter { $0.hourStart > oldest && $0.hourStart <= newest }
                    hourlyAvailable = true
                } else {
                    let snapshot = try SyncSnapshot.decode(DailySyncSnapshot.self, from: data)
                    let month = String(name.dropFirst(6).prefix(7))
                    guard snapshot.records.allSatisfy({
                        $0.deviceID == id && $0.dayInterval != nil && $0.day.hasPrefix(month + "-")
                    }),
                          Set(snapshot.records.map { SyncSnapshot.dailyKey($0) }).count == snapshot.records.count
                    else {
                        throw SyncError.invalidSnapshot
                    }
                    daily.append(contentsOf: snapshot.records)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if name == "hourly.json" {
                    hourlyAvailable = false
                } else {
                    dailyAvailable = false
                }
            }
        }

        guard !unsupported else { return nil }
        if !dailyAvailable { daily = [] }

        let (accounts, pendingAccountFiles) = try await readAccountPublications(
            metadata.accounts,
            publisherID: id,
            path: path,
            client: client,
            now: now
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

        return RemoteDeviceSnapshot(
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
    }

    private static func readAccountPublications(
        _ published: [AccountPublication],
        publisherID: String,
        path: String,
        client: S3ObjectClient,
        now: Date
    ) async throws -> (publications: [RemoteAccountPublication], hasPendingDownload: Bool) {
        let oldest = now.addingTimeInterval(-48 * 3_600)
        let newest = now.addingTimeInterval(hourlyClockSkewTolerance)
        var hasPendingDownload = false
        var publications: [RemoteAccountPublication] = []

        for publication in published {
            guard publication.kind == "account",
                  let shortID = AccountDeviceID.shortID(publication.deviceId),
                  !publication.files.isEmpty,
                  !publication.sources.isEmpty,
                  publication.sources.allSatisfy({ SourceCatalog.accountSourceIDs.contains($0) })
            else { continue }

            let sources = Set(publication.sources)
            var daily: [UsageRecord] = []
            var hourly: [HourlyUsage] = []
            var valid = true

            for (name, hash) in publication.files.sorted(by: { $0.key < $1.key }) {
                let month = accountMonth(name, shortID: shortID)
                guard month != nil || name == "account-\(shortID)-hourly.json" else {
                    valid = false
                    break
                }

                let data: Data
                do {
                    data = try await client.getObject(path + "/" + name)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    hasPendingDownload = true
                    valid = false
                    break
                }

                do {
                    guard try schemaVersion(data) == 1, digest(data) == hash else {
                        valid = false
                        break
                    }
                    if let month {
                        let snapshot = try SyncSnapshot.decode(DailySyncSnapshot.self, from: data)
                        guard snapshot.records.allSatisfy({
                            $0.deviceID == publication.deviceId && sources.contains($0.sourceID)
                                && $0.dayInterval != nil && $0.day.hasPrefix(month + "-")
                        }),
                              Set(snapshot.records.map { SyncSnapshot.dailyKey($0) }).count == snapshot.records.count
                        else {
                            valid = false
                            break
                        }
                        daily.append(contentsOf: snapshot.records)
                    } else {
                        let snapshot = try SyncSnapshot.decode(HourlySyncSnapshot.self, from: data)
                        guard snapshot.records.allSatisfy({
                            $0.deviceID == publication.deviceId && sources.contains($0.sourceID)
                        }),
                              Set(snapshot.records.map { "\($0.sourceID)\u{0}\($0.hourStart.timeIntervalSince1970)" }).count
                                == snapshot.records.count
                        else {
                            valid = false
                            break
                        }
                        hourly = snapshot.records.filter { $0.hourStart > oldest && $0.hourStart <= newest }
                    }
                } catch {
                    valid = false
                    break
                }
            }

            if valid {
                publications.append(RemoteAccountPublication(
                    device: Device(id: publication.deviceId, name: publication.displayName, kind: .account),
                    publisherID: publisherID,
                    collectedAt: publication.collectedAtUTC,
                    daily: daily,
                    hourly: hourly
                ))
            }
        }

        return (publications, hasPendingDownload)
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
