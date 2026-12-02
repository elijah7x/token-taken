Status: Implemented v1 (2026-11-10); S3 transport and pairing added (2026-12-02, [ADR-0022](../decisions/0022-s3-sync-and-mobile-pairing.md)); real multi-Mac iCloud acceptance remains pending.

# Sync contract

## Scope and layout

- Sync is opt-in and disabled by default. Multi-Mac sync supports two mutually exclusive opt-in transports ([ADR-0022](../decisions/0022-s3-sync-and-mobile-pairing.md)):
  - **iCloud Drive**: the user-visible folder `iCloud Drive/Token Taken/` (`~/Library/Mobile Documents/com~apple~CloudDocs/Token Taken/`).
  - **User-supplied S3-compatible object storage**: Cloudflare R2, Aliyun OSS, Tencent COS, Backblaze B2, and custom S3-compatible endpoints accessed via AWS Signature Version 4 (SigV4) over HTTPS, rooted at the bucket root or an optional user-configured key prefix.
- Enabling either transport permits transfer of aggregate usage metadata only. Only one transport may be active at a time; switching transports immediately stops reading from and writing to the previous transport.
- Both transports share the exact same v1 single-writer layout (under `Token Taken/` in iCloud Drive, or `<optional-prefix>/` in the configured S3 bucket):

```text
<sync-root>/
  v1/
    devices/
      <deviceId>/
        device.json
        usage-YYYY-MM.json
        hourly.json
        account-<32hex>-usage-YYYY-MM.json
        account-<32hex>-hourly.json
```

- Every JSON envelope carries `schemaVersion: 1`. JSON object keys are sorted; daily rows are sorted by day/device/source/model, hourly rows by instant/device/source, and source health by source ID. Dates are ISO 8601 UTC strings with second precision.
- `device.json` contains `deviceId`, `displayName`, `appVersion`, `schemaVersion`, `lastWriteUTC`, a boolean `tombstone`, a `files` dictionary mapping record-kind filenames to SHA-256 hashes of their exact bytes, `sources`, and `accounts`.
- Each `sources` entry contains only `sourceID`, `lastSuccess`, `state`, and `skippedRecords`. Never serialize the local diagnostic/error message. This exposes source failures and partial reads independently of a recent device write.
- Monthly and hourly envelopes contain `schemaVersion` and a `records` array. The manifest is authoritative: unreferenced historical files and temporary files never contribute data. An empty daily manifest is an explicitly published empty daily history, not evidence inferred from missing files.
- Each monthly usage file contains daily records keyed by `(deviceID, sourceID, modelID, day)`, partitioned by the record's `YYYY-MM` date label, not UTC month. Records retain `day` (`YYYY-MM-DD`), `timeZoneID`, normalized `modelID`, `rawModelID`, counts (`input`, `cacheRead`, `cacheWrite`, `output`, `reasoning`, `uncategorized`), and `eventCount`.
- `hourly.json` is a separate rolling activity snapshot keyed by `(deviceID, sourceID, hourStart)`. `hourStart` is an absolute UTC instant; each row retains counts, `eventCount`, and `reasoningKnown`. It has no model field. Publication includes only the current collecting-device hour and 47 preceding absolute hourly intervals per source. Local storage may retain older rows after failure, but these aged-out rows are not published; sanitized source health and missing recent hourly coverage expose the failure. Local long-term hourly history (`hourly_history`, [ADR-0015](../decisions/0015-hourly-history.md)) is **not synced**.
- Daily files hold complete history. Hourly rows describe activity shape only and MUST NOT be added to daily totals or used to replace missing daily history. This replaces the earlier draft's UTC-hour-by-model layout under [ADR-0005](../decisions/0005-collection-granularity.md); no released sync format is being silently migrated.
- A monthly snapshot replaces that device/month's previous snapshot; an hourly snapshot replaces that device's previous rolling hourly snapshot. Readers MUST NOT add repeated or cumulative snapshots together.

## Account publications

- Account-scoped sources are fetched from an account, not from the local machine, so every Mac signed into the same account parses the same rows. Their rows belong to a synthetic account device (`account-<source>-<32 lowercase hex>`), never to the collecting Mac.
- The Mac that collects an account source publishes that account's full history as an additional record kind inside its own device folder: `account-<32hex>-usage-YYYY-MM.json` (the `DailySyncSnapshot` envelope) and `account-<32hex>-hourly.json` (the `HourlySyncSnapshot` envelope). The `<32hex>` suffix is the account device ID's trailing 32 hex characters and MUST match it.
- `device.json` lists those files in an `accounts` array, never in the top-level `files` dictionary. Each entry carries `deviceId`, `displayName`, `kind` (`"account"`), `sources`, `collectedAtUTC`, and its own `files` hash dictionary. The split keeps the top-level record-kind whitelist unchanged, so a reader that predates account publications ignores them instead of rejecting the whole device.
- `collectedAtUTC` is the latest successful collection time of that account's published sources, from the publishing Mac's local source health. A Mac with no successful account collection publishes nothing for that account; stale account files on disk stay unreferenced and never contribute.
- Account rows retain the daily and hourly row shapes, with `deviceID` set to the account device ID, daily `day` labelled in the collecting Mac's local calendar day with its `timeZoneID` (not UTC), and `hourStart` as an absolute UTC instant. Identical bytes are not rewritten, and withdrawing an account publication follows the ordinary rules: the manifest drops the files, previously written files remain on disk and are ignored.
- A publication is usable only if every listed file is readable, hash-valid, and internally valid: `kind` is `"account"`, each declared source is account-scoped, every row's `deviceID` equals the publication's `deviceId`, every row's `sourceID` is one of its declared sources, daily rows match their month file, and hourly `(sourceID, hourStart)` pairs are unique. Any unreadable, undownloaded, mismatched, or missing file makes that publication unusable — omitted entirely, never published as an empty or partial history — and never affects the Mac's own rows in the same folder.

## Ownership and identity

- Each device folder has exactly one writer: the device identified by its `deviceId`. Other devices MUST treat it as read-only.
- `deviceId` is a random UUID created at first launch. Hardware identifiers MUST NOT be used or derived for identity.
- Reinstalling the app creates a new device and folder. It MUST NOT silently adopt an old identity or folder.
- Daily labels and their zone come from collection; hourly instants come from source timestamps or conversion of engine-local hourly labels using that same zone. `lastWriteUTC` describes freshness only and MUST NOT affect usage-time attribution.
- Every daily row retains its collection zone. A full recollection after a device-zone change replaces its earlier daily bucketing; it does not infer the device's historical physical location.

## Write protocol

- After a collection pass with at least one successfully persisted source, capture immutable daily/hourly data off the main actor before admitting another refresh. Debounce publication by one second, not once per parsed event. A dedicated worker actor serializes app reads and writes off the main actor.
- Publish only rows belonging to the local device ID, plus account rows of the account devices this Mac collected (see *Account publications*); never write another device's folder/prefix. Read the previous identity first and refuse unreadable, unknown-version, or tombstoned identities rather than reviving them. On S3, only an explicit HTTP `404` (object not found) on `device.json` is treated as a first-time publication; any non-404 read failure (network, authentication, permission, server error, or corrupt payload) MUST abort the write rather than assuming the device has no tombstone.
- Encode every current month and the rolling hourly snapshot, plus any collected account snapshots, and skip unchanged writes:
  - On **iCloud Drive**, compare exact bytes with the existing file and write only changed payloads, preserving unchanged monthly modification times.
  - On **S3**, compare each newly encoded payload's SHA-256 hash against the hash recorded in the existing remote `device.json` manifest (both top-level `files` and `accounts[].files`) and verify the stored remote object still matches that hash before skipping upload, so a prior interrupted publication cannot leave stale object bytes behind an older manifest.
- Transport-level atomic writes:
  - On **iCloud Drive**, write a complete hidden temporary file in the destination folder, then atomically replace (or initially move into) the destination inside an `NSFileCoordinator` write accessor. Propagate both accessor errors and coordination errors. Remove this operation's temporary file on exit. Apple's [synchronous coordination API](https://developer.apple.com/documentation/foundation/nsfilecoordinator/coordinate(writingitemat:options:error:byaccessor:)) requires using the accessor's URL and handling the case where the accessor never runs.
  - On **S3**, upload each changed object via HTTPS `PUT` signed with AWS SigV4. Each object replacement is atomic at the object-store level. If an S3 server rejects a signed request due to local clock skew (for example, `RequestTimeTooSkewed` / HTTP `403`), the client inspects the server's HTTP `Date` response header, computes the clock offset, and retries the request once with the adjusted timestamp.
- Publish `device.json` last, with the new SHA-256 hashes and `lastWriteUTC`, only after every payload write succeeds (payload-before-manifest ordering). A failed publication leaves the previous manifest in place. A later attempt compares/repairs the payloads and republishes the manifest.
- Readers validate every referenced payload's SHA-256 hash against the manifest. All referenced months must be available and valid before any daily history from that publication contributes; hourly is independently validated. Readers never mix daily months from different publications. On iCloud Drive, this protects against out-of-order multi-file arrival; on S3, it guards against partial updates or concurrent reads while a publication is in flight.
- Previously written months that no longer belong to the snapshot may remain on disk or in the bucket, but are removed from the manifest and ignored. This avoids reviving removed usage through old files.
- Turning sync off or switching transports immediately stops merging from the inactive transport and cancels queued publication. An in-flight write may finish. Disabling sync does not remove previously uploaded data.

## Read protocol and coverage

- **iCloud Drive reads**: Enumerate other device folders, excluding the local ID. Request download with [`FileManager.startDownloadingUbiquitousItem(at:)`](https://developer.apple.com/documentation/foundation/filemanager/startdownloadingubiquitousitem(at:)) for hidden `.icloud` placeholders or non-current ubiquitous items, and return unavailable immediately rather than waiting or polling; when a device's `device.json` is unavailable, the reader also requests downloads for every hidden `.icloud` placeholder in that device folder. When any remote Mac reads as `unavailable` or `partial` (not `stale`), the app schedules remote-only re-reads after 10 seconds, 30 seconds, 2 minutes and 10 minutes while any remote remains `unavailable` or `partial`, then waits for the normal refresh schedule; the backoff resets once no remote is `unavailable` or `partial`, on any non-retry read, or on a full refresh. Reads of available regular files use `NSFileCoordinator`.
- **S3 reads**: List device prefixes under `v1/devices/` (excluding the local ID) over HTTPS via AWS SigV4 (`ListObjectsV2` and `GET`, applying the same `Date`-header clock-skew retry). Fetch each remote device's `device.json` and every referenced payload object, verifying each payload's SHA-256 hash against the manifest. Because S3 provides strong read-after-write consistency without `.icloud` placeholder eviction, no ubiquitous download request is needed; missing, unreachable, or hash-mismatched objects are classified as `unavailable` or `partial` under the same rules below.
- Placeholder, eviction, missing download, missing S3 object, unreadable file, or absent record kind is unavailable data, never zero usage. Keep the affected device and period visibly partial.
- Only a successfully read snapshot contributes data. Missing monthly files MUST NOT be interpreted as confirmed empty months.
- Complete successful local reads publish explicit zero hourly rows to establish coverage in the last 48 hours. Missing hourly rows, partial reads with skipped records, or failure establish no new zero coverage. Preserve `reasoningKnown=false`; omitted reasoning is unknown, not measured zero.
- `RemoteDeviceStatus.State` is `ok`, `stale`, `partial`, or `unavailable`. Alongside `State`, `RemoteDeviceStatus` retains structured `PartialReason` flags (distinguishing missing daily or hourly record kinds, incomplete source health, and skipped records) so the UI can explain what is incomplete in on-demand popovers without exposing raw local error messages. A missing/unreadable identity is unavailable with an unknown last-write time. An unreadable daily or hourly record kind is partial if the other kind remains available, and unavailable if neither is available. Payload hash mismatches count as unreadable data. Unknown schema versions skip the device entirely.
- Readers drop hourly rows outside the writer's current-hour-and-preceding-47-hours window. Aged or future rows are not an availability failure and do not make the device partial. Writers validate an existing identity's minimal schema header before decoding its v1 fields and reject unknown identity schemas.
- A readable device is stale when `lastWriteUTC` is more than 24 hours old; available data remains included. Otherwise, failed/unavailable/stale source health, missing last-success timestamps, or skipped records make the device partial. Device freshness never establishes source-level coverage. Staleness is fixed at 24 hours in v1, not configurable.
- Failed/unavailable local collection keeps both cached record kinds. During the app session, a previously readable remote snapshot is retained when a subsequent read is not `ok`, and labelled using the new status. Only a cached snapshot that holds rows is retained, and it keeps the last-write time of the publication its rows came from; a placeholder for a Mac whose identity has not been read yet is never retained. The reader API itself is stateless; the app cache is in memory, not a durable offline replica. A missing iCloud Drive root or unreachable S3 bucket retains cached snapshots as unavailable. Unknown versions and readable tombstones are excluded, not cached back into the merge.

- The CLI reads synced devices without requesting iCloud downloads (`ICloudSync.readRemote(..., requestDownloads: false)`); files not yet downloaded count as unavailable, never zero. The app requests downloads.

## Merge and removal

- Device-local sources remain attributed to their device and MUST NOT be cross-device deduplicated. Summing two Macs' `claude` or `codex` rows is correct: each row came from that Mac's own logs.
- Account-scoped sources are the exception, and the exception is about data ownership rather than a guessed identity. Deduplication is whole-publication: for each account device ID, at most one publication contributes, chosen by latest `collectedAtUTC`, then the local store, then the lowest publisher device ID. The unchosen publications' daily and hourly rows — including the local store's own rows for that account when a peer wins — are excluded entirely.
- Whole-publication selection is required because an account history has exactly one authority. Rows in different publications describe the same CSV export at different collection times; mixing them picks rows from different exports and can double count or resurrect deleted rows. Selecting one publication keeps daily and hourly consistent with each other and with the export it came from.
- This is not the forbidden approximation. A `(source, day, model)` or `(source, hour)` key is still not a valid way to collapse rows from different Macs' local sources, and MUST NOT be used to infer account identity from machine-local history. Account rows are already attributed to an account device by the collector; a publication is the same export re-published, not a guess about which Mac produced it.
- `MergedUsageStore` therefore keeps three parts: local rows that are not account rows, one publication per account device ID as described above, and each remote Mac's rows filtered to its own `deviceID`. Its `devices` list holds local devices, remote Mac devices, and each account device exactly once.
- No prompts, responses, conversation content, or raw events may be added to recover account-scoped identity.
- A device whose readable identity has `tombstone: true` is excluded even if its old payload files remain or reappear. The writer refuses that identity. v1 has no removal, adoption, or re-enablement UI; rolling back the identity file itself cannot be detected by this stateless transport.
- Schema versioning uses the `v1/` folder. Once v1 ships, a breaking layout change requires a new version folder; readers MUST NOT interpret an unknown version as v1.

## Time and statistics limitations

- Viewer day/month/year boundaries use the viewer's calendar and time zone. Daily records are placed on their original calendar-date labels without shifting them. This is exact when the collecting and viewer zones match: each Mac's daily records use that Mac's local calendar day, so a merged day can mix zones. This limitation is documented in `README.md` and `README.zh-CN.md`, and CLI JSON output MUST report the viewer `timeZone`.
- Day totals, categories, breakdowns, and pricing use daily records. The Day chart uses absolute hourly rows converted into viewer-local hours and may differ: tokscale hourly output has no reasoning field, cross-zone daily labels can select a different interval, and coverage can be partial. Never spread daily counts across fabricated hours or force the chart to equal the daily total.
- DST charts have the actual day's hourly interval count. Offset-free tokscale local hour labels cannot distinguish repeated fall-back hours. Different fractional UTC offsets can put viewer boundaries inside a source hour; aggregates cannot split those buckets exactly.
- Unknown hourly points (`SeriesPoint.isKnown=false`) are gaps, not confirmed zero. Preserve source-level coverage and reasoning knowledge across sync.

## S3 credentials and pairing

- **Local credential file (macOS)**: S3 connection configuration and credentials (provider preset, HTTPS endpoint, region, bucket, optional key prefix, addressing style, access key ID, and secret access key) are stored locally in `~/Library/Application Support/Token Taken/s3-sync.json` (respecting `TOKEN_TAKEN_SUPPORT_DIR`) with POSIX file permissions `0600` (owner read/write only). This file MUST NEVER be synced to iCloud Drive or S3, exported, or logged.
- **Sync Key and QR pairing (`ttsync1:`)**: To pair another Mac or the companion iOS app (`TokenTakenMobile`) without manual field entry, Token Taken encodes the S3 configuration into a versioned `ttsync1:` Sync Key string (`ttsync1:` prefix followed by the encoded S3 connection configuration) that can be copied to the clipboard or rendered as a QR code.
- Decoding a `ttsync1:` Sync Key MUST validate the version prefix, encoded payload, HTTPS endpoint requirement, and required bucket/credential fields before persisting credentials locally (`0600` `s3-sync.json` on macOS, iOS Keychain on iOS).
- Because a `ttsync1:` Sync Key carries the bucket's access credentials, it is generated and revealed only on explicit user action, MUST NOT be logged or synced, and should be paired with bucket-scoped (and prefix-scoped, where supported) access keys.

## Privacy and portability

- Never sync prompts, responses, file paths, project or repository names, credentials, or cost. Sync is not a backup of raw logs. Model IDs and aggregate usage are allowed; diagnostic error strings MUST NOT be synced because they can contain private paths or content.
- `uncategorized` is a known total with an unknown split, participates in totals, and is never priced. Pricing remains local and versioned.
- `SyncBackend(root:)` exposes `list(_:)`, `read(_:)`, and `write(_:to:)` over an explicit root URL. Paths cannot escape the root, including through symlinks. Tests use temporary directories only. Both iCloud Drive (`ICloudSync`) and S3 (`S3Sync` / `S3ObjectClient`) implementations MUST preserve identical statistics, merge, coverage, and aggregate-only payload semantics.
- `ICloudSync.defaultRoot` resolves the user-visible `Token Taken` folder only when the parent iCloud Drive folder already exists; it returns `nil` otherwise and never creates the parent Drive folder.
- `ICloudSync.write(local:device:root:appVersion:health:now:)` publishes local snapshots to iCloud Drive, and `S3Sync` provides the equivalent S3 write/read operations over the same `v1` snapshot envelopes. `readRemote(...)` returns device metadata, daily/hourly rows, and status; deterministic freshness tests inject `now`.
- `MergedUsageStore(local:remote:)` implements `UsageStore`, adds local and remote Mac rows without cross-device deduplication, resolves account rows to one publication per account device ID, exposes remote display names through `devices`, and returns local rows only from `hourlyHistory()` because `hourly_history` is not synced. Duplicate remote IDs and IDs already present in the local device catalog are ignored. It never stores remote rows in the local collection database.
- Multi-Mac sync is disabled by default (with transport choices: Off, iCloud Drive, or S3). Enabling or switching a transport clears stale remote cache and reads remotes immediately; refresh reads remotes before collection and after publication. Disabling uses the plain local store. Settings lists other Macs, relative last-write times, stale/unavailable indicators, missing iCloud Drive, or S3 configuration/connection state. Partial devices are labelled partial (their readable rows stay counted) and presented as calm informational indicators rather than alarm warnings, with clickable on-demand popovers driven by `RemoteDeviceStatus`'s structured `PartialReason` flags to explain what is incomplete ([ADR-0021](../decisions/0021-settings-cards-app-icon-and-partial-data.md)). Unavailable is reserved for Macs with no readable data, stale stays stale, and issue counts are reported per state, falling back to a single incomplete count when states are mixed. `AppModel.remoteDevices` exposes statuses; remote problems also contribute to `dataIssues`.

## Open questions

- Durable remote offline caching of account publications, and account-scoped identity for sources whose export exposes no stable account ID.
- A durable remote offline cache, download-completion notifications, configurable staleness, and identity rollback protection are deferred. Current reads never wait for placeholder downloads; freshness is fixed at 24 hours.
- Real multi-Mac validation of coordination, eviction/download behavior, interrupted publication recovery, and opt-out during an in-flight write remains required.
- Explicit adoption of an old device folder after reinstall.
- Coordinating removal of an offline device without violating single-writer ownership.
