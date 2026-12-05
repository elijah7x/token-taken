# Privacy Policy

Effective date: 2026-12-05

This privacy policy applies to **Token Taken** for macOS (including the `token-taken` CLI) and **Token Taken** for iOS.

## Summary

- **No accounts:** Token Taken does not require registration or sign-in to any Token Taken service.
- **No analytics or telemetry:** Token Taken contains no analytics SDKs, usage tracking, advertising identifiers, or third-party crash reporting.
- **No developer-operated collection server:** We do not operate a server that collects, receives, or stores your token usage, prompts, responses, or personal data.

## Data processed locally on your Mac

On macOS, Token Taken reads coding-agent logs, local databases, and configuration files strictly read-only on your Mac. It never modifies or deletes your agent logs.

- **Local usage database:** Aggregated token counts (by day and model, by rolling 48-hour window, and in a sparse long-term per-source hourly history without model or content, plus local device) and source health status are stored locally in `~/Library/Application Support/Token Taken/` (`usage.sqlite`). Cost estimates are not stored in the database.
- **Bundled pricing:** Cost estimates are computed locally in memory from a price table bundled inside the app. No network request is made to fetch pricing.
- **Excluded content:** Conversation prompts, model responses, file paths, project or repository names, and credentials are never stored in Token Taken's usage database or exports. The only exception in local logs is that during macOS self-updates, the updater writes `install.sh` output to a local file (`~/Library/Application Support/Token Taken/Updates/<version>-<build>/install.log`), which can contain file paths on this Mac; this log stays local only, is never transmitted, and is deleted on the next app launch cleanup.

## Data processed locally on your iPhone

The iOS companion app (`TokenTakenMobile`) is display-only. It performs no local log collection, no aggregation, and no pricing.

- **Local cache & preference:** The iOS app caches the latest decoded mobile report locally in its Application Support directory (`mobile-report-v1.json`) for fast display on launch, and stores a single local boolean preference (`TokenTakenDemoMode` in `UserDefaults`) for the optional sample-data view.
- **Paired S3 credentials (optional):** If you pair the iOS app with a user-configured S3-compatible bucket via QR code or a `ttsync1:` Sync Key, those S3 connection settings and credentials are stored locally in the iOS Keychain and removed when you unpair.
- **Share cards:** When you choose to share a summary card on macOS or iOS, the image is rendered locally on your device and passed to the system share sheet or clipboard only at your action. The iOS app does not request Photo Library access permission.

## Optional multi-Mac sync: iCloud Drive or S3-compatible object storage (macOS, off by default)

Multi-Mac sync is opt-in and disabled by default. On macOS, you may enable one of two mutually exclusive transports: **iCloud Drive** or **user-configured S3-compatible object storage** (Cloudflare R2, Aliyun OSS, Tencent COS, Backblaze B2, or a custom S3-compatible endpoint). Only one transport can be active at a time.

- **Where synced data is stored:**
  - **iCloud Drive:** Token Taken writes aggregate-only metadata to your personal iCloud Drive folder (`iCloud Drive/Token Taken/`), organized by a randomly generated per-install UUID (`deviceId`) rather than hardware identifiers.
  - **S3-compatible object storage:** Token Taken connects directly to your configured S3 endpoint using AWS Signature Version 4 (HMAC-SHA256) request authentication and no custom payload encryption (`ITSAppUsesNonExemptEncryption` remains `false`), writing the same per-device layout under `v1/devices/<deviceId>/` at your bucket root or optional key prefix. Standard HTTPS/TLS is required for all public endpoints; plain HTTP is permitted only when you explicitly configure a loopback, private LAN (RFC 1918 / IPv6 ULA / link-local), Tailscale/CGNAT (`100.64.0.0/10`), or `.local`/`.lan`/`.internal` endpoint, in which case traffic to that local/private endpoint is not TLS-encrypted in transit.
- **Synced files (identical across both transports):**
  - `device.json`: `schemaVersion`, `deviceId`, your Mac's `displayName` (device display name), `appVersion`, `lastWriteUTC`, `tombstone`, `files` (filename-to-SHA-256 map), `sources` (sanitized per-source health: `sourceID`, `lastSuccess`, `state`, and `skippedRecords` — never diagnostic error messages), and `accounts` (`deviceId`, `displayName`, `kind`, `sources`, `collectedAtUTC`, `files`).
  - Monthly daily files (`usage-YYYY-MM.json`): `schemaVersion` and `records`, where each daily record encodes `day`, `timeZoneID`, `deviceID`, `sourceID`, `modelID`, `rawModelID`, `counts` (`input`, `cacheRead`, `cacheWrite`, `output`, `reasoning`, `uncategorized`, `cacheWrite1h`), and `eventCount`.
  - Rolling 48-hour file (`hourly.json`): `schemaVersion` and `records`, where each hourly record encodes `hourStart`, `deviceID`, `sourceID`, `counts` (`input`, `cacheRead`, `cacheWrite`, `output`, `reasoning`, `uncategorized`, `cacheWrite1h`), `eventCount`, and `reasoningKnown`.
  - Account publication files (`account-<shortID>-usage-YYYY-MM.json` and `account-<shortID>-hourly.json`): encode the same daily (`day`, `timeZoneID`, `deviceID`, `sourceID`, `modelID`, `rawModelID`, `counts` with `input`, `cacheRead`, `cacheWrite`, `output`, `reasoning`, `uncategorized`, `cacheWrite1h`, and `eventCount`) and hourly (`hourStart`, `deviceID`, `sourceID`, `counts` with `input`, `cacheRead`, `cacheWrite`, `output`, `reasoning`, `uncategorized`, `cacheWrite1h`, `eventCount`, and `reasoningKnown`) fields inside the publishing Mac's folder, keyed by the hashed `account-<source>-<hash32>` `deviceID`.
- **Exclusions:** Synced files never contain prompts, responses, file paths, project or repository names, credentials, diagnostic error strings, or cost figures. Long-term hourly history (`hourly_history`) stays local on your Mac and is not synced; only the rolling 48-hour `hourly.json` snapshot is synced.
- **Local-only S3 credentials and pairing:** On macOS, your S3 configuration and access credentials are stored strictly locally in `~/Library/Application Support/Token Taken/s3-sync.json` (respecting `TOKEN_TAKEN_SUPPORT_DIR`) with `0600` owner-only permissions. They never enter the local usage database, sync snapshots, mobile reports, logs, CLI output, or exports. S3 credentials leave a device only through explicit, user-initiated pairing by copying a `ttsync1:` Sync Key to the clipboard or displaying/scanning its QR code.
- **Turning sync off or switching transports:** Disabling multi-Mac sync or switching between iCloud Drive and S3 immediately stops reading from and writing to the inactive transport; previously uploaded `v1/devices/<deviceId>/` sync files remain in your iCloud Drive or S3 bucket under your control. However, if **Sync to iPhone** is enabled when switching sync transports (including turning S3 sync off) or S3 buckets, the Mac deletes its own `report-<deviceId>.json` from the previous mobile-report destination.

## Optional Sync to iPhone (macOS & iOS, off by default)

Publishing a report for the iPhone companion is opt-in and disabled by default on macOS, and follows the Mac's active sync transport:

- **iCloud Documents** (when using iCloud Drive sync or when multi-Mac sync is off): Token Taken writes a precomputed, aggregate-only JSON summary (`Documents/mobile/v1/report-<deviceId>.json`) to your personal Apple iCloud Documents container (`iCloud.io.github.elijah7x.TokenTaken`). The iPhone app reads this report directly from your own iCloud container when signed into the same Apple ID.
- **S3-compatible object storage** (when S3 sync is active): Token Taken writes the same precomputed JSON summary to `mobile/v1/report-<deviceId>.json` (under your optional key prefix, if configured) in your S3 bucket with AWS SigV4 (no custom payload encryption), enabling delivery across different Apple IDs without an iCloud container. Standard HTTPS/TLS is required for all public endpoints; plain HTTP is permitted only when you explicitly configure a loopback, private LAN (RFC 1918 / IPv6 ULA / link-local), Tailscale/CGNAT (`100.64.0.0/10`), or `.local`/`.lan`/`.internal` endpoint, in which case traffic to that local/private endpoint is not TLS-encrypted in transit.
- **User-initiated iOS S3 pairing & read-only validation:** To view S3 reports on iPhone, you explicitly pair `TokenTakenMobile` by scanning the Mac's QR code or pasting a `ttsync1:` Sync Key. During pairing, the iOS app validates read-only access against `mobile/v1/` (`ListObjectsV2`, plus `GET` when a report is present — iOS never writes or deletes objects in your bucket) and saves the decoded credentials locally in the iOS Keychain. Unpairing deletes the credentials from the iOS Keychain without deleting reports from your bucket.
- **Report contents:** The mobile report contains aggregate token totals, active day/month totals, source/model names, and device coverage names/statuses. It contains no cost figures, prompts, responses, file paths, project names, credentials, or error strings.
- **Turning Sync to iPhone off or switching destinations:** Disabling **Sync to iPhone** on your Mac deletes that Mac's `report-<deviceId>.json` file from the active destination (iCloud Documents container or S3 bucket). Likewise, if **Sync to iPhone** is enabled when switching sync transports (including turning S3 sync off so mobile reports return to iCloud Documents) or S3 buckets, the Mac deletes its own `report-<deviceId>.json` from the previous mobile-report destination, while leaving previously uploaded multi-Mac `v1/devices/<deviceId>/` sync files in place.
- **Storage providers:** Data stored in iCloud Drive and your iCloud Documents container is handled by Apple under your Apple ID and Apple's iCloud privacy and security protections; data stored in your own S3 bucket is governed by your chosen storage provider and your bucket permissions. Neither is ever accessible to us.

## Optional Cursor account collection (macOS, off by default)

Cursor account collection is opt-in and disabled by default on macOS.

- When enabled, Token Taken reads your existing Cursor session token and local account identifier in memory only from Cursor's local files on your Mac. Credentials are never written to Token Taken's store, logs, or sync output, and Keychain decryption is not attempted.
- Your Cursor session credential is sent exclusively to `https://cursor.com/api/dashboard/export-usage-events-csv?strategy=tokens` over HTTPS (allowing at most one HTTPS redirect, and only to `cursor.com` or `www.cursor.com`) to retrieve your Cursor token usage export.
- To prevent double counting the same Cursor account across multiple Macs without exposing your email or token, synced account rows are keyed by a one-way domain-separated hash of your local account identifier (`account-cursor-<hash32>`). Your email address, token, and host name are never included in sync output.

## Automatic and manual update checks (macOS release builds only)

Release builds of Token Taken for macOS include an updater controlled by the **Keep Token Taken up to date automatically** setting (enabled by default) and the **Update channel** setting (**Stable**, **Preview**, or **Beta**; defaults to **Stable**). When automatic updates are disabled, no automatic or background update requests are made; manual **Check for Updates** in Settings > About remains available at your request. Explicitly switching **Update channel** in Settings > About triggers an immediate update check as a user action (without auto-downloading when automatic updates are disabled) and cancels any in-progress or staged update that is no longer eligible for the newly selected channel. Debug/ad-hoc builds and the iOS app do not check for updates.

- Each update check sends HTTPS `GET` requests in parallel to both the Stable-only static feed (`https://elijah.ac.cn/token-taken/updates.json`) and the GitHub Releases API (`https://api.github.com/repos/elijah7x/token-taken/releases?per_page=50` on `api.github.com`), which serves Stable releases plus Preview and Beta GitHub Prereleases. Verified update package downloads (and any download redirects) are fetched over HTTPS only from `elijah.ac.cn`, `github.com`, `objects.githubusercontent.com`, and `release-assets.githubusercontent.com`.
- Your **Update channel** preference is stored strictly locally in `UserDefaults` on your Mac, is never synced, and is never transmitted in HTTP headers or query parameters. Update requests send only standard HTTP request headers and `User-Agent: TokenTaken/<version>`. They do not send your update channel, device identifiers, hardware identifiers, user identifiers, usage data, or account data. Standard transport metadata inherent to HTTPS (such as your IP address) is processed by the hosting server or CDN to serve the request.

## Contact

If you have questions or requests regarding this privacy policy, please open an issue in the project repository:

- <https://github.com/elijah7x/token-taken/issues>
