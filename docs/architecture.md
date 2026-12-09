# Token Taken architecture

Status: Active (updated 2026-12-09). The macOS app and CLI share a local SQLite collection and aggregation pipeline, and `TokenTakenKit` shares cross-platform report, rank, and S3 client code (`Shared/`) with the display-only iOS companion app (`TokenTakenMobile`). Both opt-in iCloud Drive and S3-compatible object storage sync are implemented; real multi-Mac iCloud Drive acceptance remains pending.

## Platform choices

- Native macOS app with a pure AppKit `@main` lifecycle (`NSApplication` + `AppDelegate`) hosting SwiftUI views on demand, plus a display-only iOS 26 companion app (`TokenTakenMobile` under `ios/`).
- Minimum macOS 26.0 on Apple silicon (`ARCHS: arm64`, [ADR-0012](decisions/0012-apple-silicon-only.md)); minimum iOS 26.0 for `TokenTakenMobile`. Native Liquid Glass uses SwiftUI `glassEffect` or `NSGlassEffectView`; web and CSS imitations are out of scope.
- XcodeGen generates the macOS Xcode project from `project.yml` and the iOS companion project from `ios/project.yml`.
- The macOS app is non-sandboxed and distributed outside the Mac App Store with Developer ID so it can read agent logs in the user's home folder and write to iCloud Drive without CloudKit entitlements. `TokenTakenMobile` (`ios/`) is a sandboxed iOS app that shares only `Shared/` with `TokenTakenKit`.
- Release artifacts use hardened-runtime signatures and secure timestamps on the framework, helpers, and app, signed inside out. Debug helpers remain ad-hoc without a secure timestamp.
- Distribution is a notarized, stapled DMG. Updates use a custom automatic background updater without Sparkle, verifying feed hashes, Developer ID team identity, and Gatekeeper assessment before silent install; notarization credentials come only from a keychain profile.
- A String Catalog provides English and Simplified Chinese across macOS and iOS.

See [ADR-0001](decisions/0001-native-macos-app.md), [ADR-0004](decisions/0004-distribution.md), [ADR-0011](decisions/0011-mobile-report.md), [ADR-0012](decisions/0012-apple-silicon-only.md), [ADR-0013](decisions/0013-automatic-updates.md), [ADR-0026](decisions/0026-update-channels.md), [ADR-0029](decisions/0029-align-settings-typography-with-tivano-default.md), and [ADR-0030](decisions/0030-appkit-shell-native-popovers-and-craft-compliance.md).

## Targets and layering

| Target / Module | Responsibility | Bundle identifier |
| --- | --- | --- |
| `TokenTaken` | macOS AppKit-hosted main window and prewarmed menu bar panel app (links `AppUpdateKit`) | `io.github.elijah7x.TokenTaken` |
| `TokenTakenKit` | Shared macOS models, collectors, local store, sync, statistics, pricing, and contracts (compiles `Shared/`) | `io.github.elijah7x.TokenTakenKit` |
| `Packages/AppUpdateKit` | Synced local Swift package providing update feed/channel/release-notes parsing, `UpdateChecker`, `AppUpdater`, and release CLI tooling (`Packages/AppUpdateKit/README.md`) | Local Swift package |
| `TokenTakenCLI` | Builds the `token-taken` command-line tool | `io.github.elijah7x.TokenTaken.CLI` |
| `Shared/` | Cross-platform Swift sources compiled by both `TokenTakenKit` and `TokenTakenMobile` (`MobileReport`, `UsageRank`, `S3SyncConfig`, `S3ObjectClient`) | Source module (no independent bundle ID) |
| `TokenTakenMobile` (`ios/`) | Display-only iOS 26 companion app reading mobile reports over iCloud Documents or S3 | `io.github.elijah7x.TokenTaken.iOS` |

```text
TokenTaken app ───────┐
                      ├──> TokenTakenKit ──┐
TokenTakenCLI ────────┘                    ├──> Shared/
TokenTakenMobile (ios/) ───────────────────┘
```

- `TokenTakenKit` depends on nothing app-side.
- The macOS app and CLI depend on `TokenTakenKit` and share its query and aggregation pipeline.
- The CLI never depends on app UI.
- `TokenTakenMobile` (`ios/`) is display-only and shares only `Shared/` with `TokenTakenKit`; it never links macOS collectors, SQLite storage, or pricing.

## Modules

### Collector

- Runs the pinned usage engine (`tokscale` 4.23.1 in `engine/engine.lock.json`) and adapts its output alongside native Swift collectors into Token Taken's canonical model.
- Returns `CollectionBatch` with complete-history local-day/model records, rolling 48-hour per-source records, and skipped-record counts. Daily records preserve collection-zone and raw-model identifiers; hourly instants are absolute and carry reasoning knowledge.
- `tokscale` handles Claude Code, Codex, Kimi Code, OpenCode, Factory Droid (`droid`), DeepSeek Harness (`dsh`), and fx (with Claude's change-detection fingerprint including OpenCode SQLite databases and `~/.claude/transcripts` per [ADR-0020](decisions/0020-native-gemini-and-engine-4-23-1.md)). Native Swift collectors handle Zcode, pi, oh-my-pi, Gemini CLI (`GeminiCollector`: `~/.gemini/tmp` and headless `gemini` directories, per-turn messages superseding `stats` summaries, cache-inclusive `input` normalization, and hourly reasoning, [ADR-0020](decisions/0020-native-gemini-and-engine-4-23-1.md)), Grok (`GrokCollector`: Grok Build 1.x `$GROK_HOME/sessions/**/updates.jsonl` and Grok Build 2.x `$GROK_HOME/agent-host/sessions/**/usage.json` with `turnId` dedup and `[...]` parameter-suffix stripping while ignoring `logs/unified.jsonl`, [ADR-0014](decisions/0014-native-grok.md)), Devin (`DevinCollector`: CLI SQLite + Desktop ACP NDJSON, [ADR-0009](decisions/0009-native-devin-antigravity.md)), Antigravity (`AntigravityCollector`: CLI + extension SQLite DBs, [ADR-0009](decisions/0009-native-devin-antigravity.md)), MiniMax Code (`MiniMaxCodeCollector`), and DeepSeek CLI (`DeepSeekCollector`, session-level `uncategorized` totals). None of these native sources are requested from `tokscale`. The opt-in Cursor collector (`CursorCollector`, [ADR-0010](decisions/0010-cursor-account-usage.md)) is native, account-level, and never requested from the engine.
- Explicitly sets the process `TZ` to the collecting device's current IANA zone, runs offline with an isolated config directory, and uses a 300-second timeout. `TokscaleCollector` launches `tokscale` via `Darwin.posix_spawn` in an isolated process group (`POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT`, `pgid == pid`) with `/dev/null` standard input and error, reaps exits via `EINTR`-safe `waitpid` loops without leaving zombie processes, signals the entire process group (`kill(-pid, ...)` with direct-PID fallback) on timeout or cancellation using `SIGTERM` followed by `SIGKILL` after a configurable grace period (`5s` default) so engine-spawned grandchildren cannot leak, and enforces a hard `64 MiB` output size cap (`maxOutputBytes`) before reading output into memory ([ADR-0030](decisions/0030-appkit-shell-native-popovers-and-craft-compliance.md)). Graph supplies daily/model totals; concurrent per-client hourly exports have merged models and omit reasoning.
- Retains device attribution and device kinds (`mac`, `account`). Account-level usage is collected only for Cursor, only when the user opts in, and only by its native collector; its publications from several Macs collapse to one whole publication per account. Device-local sources are never cross-device deduplicated.
- Reads agent logs read-only. Raw prompts, responses, paths, project names, and credentials do not enter sync output.
- Reads client SQLite databases (`AntigravityCollector`, `CursorCollector`, `ZcodeCollector`, `DevinCollector`) directly via `SQLiteSnapshotReader` with `SQLITE_OPEN_READONLY` and a `sqlite_master` probe. When direct open or probing fails, or when an orphaned `-wal` exists without `-shm`, the reader copies the database and any existing sidecars into a private temporary directory, opens the copy read-write, and cleans up afterwards so it never writes beside client files; read and schema failures surface as unreadable records or failed collection, never as "not applicable".
- Contains no upstream parser forks beyond separately reviewed patches. Engine upgrades pin a new version and rerun contract and reconciliation checks.

The engine interface and native collector boundaries are recorded in [ADR-0003](decisions/0003-usage-engine.md), [ADR-0005](decisions/0005-collection-granularity.md), [ADR-0009](decisions/0009-native-devin-antigravity.md), [ADR-0010](decisions/0010-cursor-account-usage.md), [ADR-0014](decisions/0014-native-grok.md), [ADR-0020](decisions/0020-native-gemini-and-engine-4-23-1.md), and `docs/contracts/upstream.md`.

### Store

- Owns the local database under `~/Library/Application Support/Token Taken/`.
- SQLite schema version 8 stores `daily_usage` keyed by `(device_id, source_id, model_id, day)`, rolling 48-hour `hourly_usage` keyed by `(device_id, source_id, hour_start)`, and sparse long-term `hourly_history` keyed by `(device_id, source_id, hour_start)` (no model column, no all-zero rows; [ADR-0015](decisions/0015-hourly-history.md)), plus devices (with their `mac` or `account` kind), history epochs (with last applied collection time zone), hourly history epochs (`hourly_history_epochs`, schema version 8), and health. Counts include unpriced `uncategorized` tokens; daily rows include time zone/raw model/event count; hourly rows include event count/reasoning knowledge.
- Rebuilds usage-cache tables when migrating an older version, retaining devices and health metadata and marking health stale. Rejects newer unknown schemas. The CLI opens read-only and asks the app to migrate an old cache.
- Merges one source/device's daily history and sparse long-term hourly history and replaces its 48-hour hourly snapshot in a single transaction, writing only changed `hourly_history` rows. A serial queue, WAL, and busy timeout coordinate local access; `UsageStore.records()`, `hourly()`, and `hourlyHistory()` throw on failed reads.
- Preserves cached rows and last success on failed/unavailable collection. Source health tracks skipped records and `ok`, `unavailable`, `failed`, `stale`, and `notInstalled` states; health read/write errors remain visible through throwing reads and runner results.

See ADR-0005 for the rebuild policy. Sync snapshots, device tombstones, and merge rules follow `docs/contracts/sync.md`.

### Pricing

- Uses `PriceTable.bundled` for real usage and `PriceTable.synthetic` for synthetic previews. Maps normalized model IDs to versioned rates; uncategorized tokens remain unpriced.
- The bundled table ships inside the app and has no runtime network path. `engine/price-snapshot-*.json` is the reviewed source of truth, and `scripts/update-prices.py` regenerates `TokenTakenKit/PriceSnapshot.swift` from its newest file; `scripts/release.sh` fails the release when the generated file is stale.
- Rates are exact keys from the engine's reported prices or a vendor's published first-party tariff. Reviewed spelling variants map through the alias table; exact match wins, and a `:free` id never resolves to a paid base model.
- The bundled version is `<snapshot version>+alias-<aliasTableVersion>`, so an alias change also changes the recorded version.
- Derives cost at read time and returns the price-table version with the estimate.
- Never syncs cost and never presents an estimate as a bill.
- Keeps pricing semantics aligned with `docs/contracts/statistics.md`.

### Sync

- Supports two mutually exclusive opt-in multi-Mac transports (off by default; [ADR-0022](decisions/0022-s3-sync-and-mobile-pairing.md)):
  - **iCloud Drive** (`TokenTakenKit/ICloudSync.swift`): uses `iCloud Drive/Token Taken/` (`~/Library/Mobile Documents/com~apple~CloudDocs/Token Taken/`), with `NSFileCoordinator` atomic replacement and ubiquitous placeholder download triggers.
  - **S3-compatible object storage** (`Shared/S3ObjectClient.swift`, `Shared/S3SyncConfig.swift`, `TokenTakenKit/S3Sync.swift`): connects directly over HTTPS via a zero-dependency native Swift AWS Signature Version 4 (HMAC-SHA256) client with provider presets for Cloudflare R2, Aliyun OSS, Tencent COS, Backblaze B2, and custom S3 endpoints, automatic HTTP `Date`-header clock-skew retry, and no custom payload encryption (`ITSAppUsesNonExemptEncryption` remains `false`). `S3RemotePayloadCache` bounds cached remote payloads in memory with hard entry and record caps (`128` entries / `50,000` records with least-recently-used eviction) and listens to `DispatchSource.makeMemoryPressureSource` (`.warning`, `.critical`) to clear cached payloads automatically under system memory pressure ([ADR-0030](decisions/0030-appkit-shell-native-popovers-and-craft-compliance.md)).
- Gives each Mac a random UUID `deviceId` created on first launch. Hardware identifiers are not used.
- Both transports share the exact same single-writer `v1/devices/<deviceId>/` layout: `device.json`, monthly daily-history `usage-YYYY-MM.json` snapshots, rolling per-source `hourly.json`, and account publications (`account-<32hex>-*`). Payload-before-manifest write ordering, SHA-256 verification, and tombstone safety (strict HTTP `404`-only first-write rule on S3) apply identically across both transports. Local long-term `hourly_history` is not synced ([ADR-0015](decisions/0015-hourly-history.md)).
- Reads and merges every device folder/prefix. A removed device leaves a tombstone and does not resurrect unless explicitly re-enabled.
- Preserves daily local-date labels and collection zones per model; preserves absolute hourly instants per source without model attribution. Both kinds include event counts and uncategorized tokens; hourly rows preserve reasoning knowledge and explicit zero coverage. Hourly activity is never added to daily totals.
- Never cross-deduplicates device-local sources. Account-level sources (today only Cursor) are folded to one whole publication per account before totals form, so a signed-in Mac never counts the account a second time; see [ADR-0010](decisions/0010-cursor-account-usage.md).
- Never syncs prompts, responses, file paths, project or repository names, credentials, diagnostic error strings, or cost. S3 credentials stay strictly local (`0600` `~/Library/Application Support/Token Taken/s3-sync.json` on macOS, iOS Keychain on iPhone) and pair across devices via user-initiated `ttsync1:` Sync Key copy or QR code scan.
- WebDAV, GitHub Gist/repository, and first-party hosted sync servers were explicitly rejected in [ADR-0022](decisions/0022-s3-sync-and-mobile-pairing.md).
- For testing and diagnostics, `TOKEN_TAKEN_SYNC_ROOT` points the app and CLI at an existing test sync folder, like `TOKEN_TAKEN_SUPPORT_DIR` overrides local support storage.

See [ADR-0002](decisions/0002-icloud-drive-sync.md), superseding granularity decision [ADR-0005](decisions/0005-collection-granularity.md), [ADR-0022](decisions/0022-s3-sync-and-mobile-pairing.md), and `docs/contracts/sync.md`. Daily cross-zone re-bucketing is inexact; fractional-offset boundaries and ambiguous fall-back hour labels also limit hourly attribution.

### Mobile report

- Builds one aggregate-only v1 report from the merged daily records the app already shows and publishes it only while the opt-in "Sync to iPhone" setting is on, following the active sync transport:
  - **iCloud Documents** (when using iCloud Drive sync or when multi-Mac sync is off): writes `Documents/mobile/v1/report-<deviceId>.json` in the shared iCloud Documents container (`iCloud.io.github.elijah7x.TokenTaken`, release macOS app only because the CLI and Debug builds lack the restricted entitlement).
  - **S3-compatible object storage** (when S3 sync is active): `PUT`s `mobile/v1/report-<deviceId>.json` (under the configured key prefix, if any) directly to the user's S3 bucket over HTTPS via AWS SigV4, enabling cross-Apple-ID delivery without an iCloud container ([ADR-0022](decisions/0022-s3-sync-and-mobile-pairing.md)).
- Republishes after every successful refresh and at least hourly through a sleep-tolerant timer; turning the setting off deletes only this Mac's own report from the active destination (coordinated write on iCloud Documents, `DELETE` on S3).
- Carries no cost, paths, project names, credentials, or diagnostic error strings. The companion iOS app (`TokenTakenMobile` under `ios/`, sharing `Shared/` with `TokenTakenKit`) is display-only: it never collects, merges, or prices, and reads reports from either iCloud Documents (same Apple ID) or a paired S3 bucket (paired via QR code or `ttsync1:` Sync Key with read-only `mobile/v1/` validation and credentials stored in the iOS Keychain).
- `TOKEN_TAKEN_MOBILE_REPORT_ROOT` points publication at an existing test folder, like `TOKEN_TAKEN_SYNC_ROOT` for sync.
- Follows `docs/contracts/mobile-report.md`, [ADR-0011](decisions/0011-mobile-report.md), and [ADR-0022](decisions/0022-s3-sync-and-mobile-pairing.md).

### Presentation and themes

- Uses a pure AppKit `@main` entry (`TokenTaken/TokenTakenApp.swift`) with `AppDelegate` and `MainWindowCoordinator` (`TokenTaken/MainWindowCoordinator.swift`). Launch renders without synchronously opening SQLite on `@MainActor`; `SQLiteUsageStore` and initial cached summaries open asynchronously in the background before starting `RefreshCoordinator`. `MainWindowCoordinator` instantiates the single-instance `.hiddenTitleBar` `NSWindow` and switches `NSApp` activation policy to `.regular` only when the main window is opened; on `windowWillClose`, it clears `contentViewController` / `contentView` to release `NSHostingView` and SwiftUI's `AttributeGraph`, returns to `.accessory` when no window remains open, and calls `malloc_zone_pressure_relief(nil, 0)` after close to return free heap pages to the kernel ([ADR-0030](decisions/0030-appkit-shell-native-popovers-and-craft-compliance.md)).
- Provides main-window view models and SwiftUI views for day, week (Monday start), month, year, and all-time periods, with model, source, and enabled device breakdowns.
- `MainWindowView` keeps the shared tray and one active hero visual above the shared breakdown. `SummaryRail` shows a short total and cost state, `TrayDevices` shows device notices, and `BreakdownCard` keeps one column with a hidden-row summary and Show all / Show less controls. Exact total and pricing details use `DataHoverPopover` instead of a persistent exact-count row. Relative-time minute clocks pause whenever their hosting window, panel, or view is hidden or occluded so idle hidden CPU remains `0.0%`.
- `DataHoverCard.swift` owns the common detail surfaces. `DataHoverCard` supplies the padding, width, and Reduce Transparency-aware tooltip surface for Lens slices and Confluence streams. `DataHoverPopover` and all in-window detail popovers wrap one-shot native AppKit `NSPopover` anchoring rather than SwiftUI `.popover`—preventing re-anchoring drift in long-running windows while adding hover presentation, click or keyboard pinning, non-focus-stealing display, and dismissal on Escape, outside click, or app deactivation ([ADR-0030](decisions/0030-appkit-shell-native-popovers-and-craft-compliance.md)).
- `LensView` renders a flat stacked time chart with axes and a bare whole-period composition strip. Its magnifier rests on the peak without creating a slice; hover creates a transient single-bucket overlay, while click, drag, or keyboard input pins a bucket or contiguous range. The overlay queries and displays only that slice's time, counts, period share or coverage state, cost availability, top three items, and composition. It does not filter the complete-period sidebar, strip, or breakdown.
- Lens releases a pin when the period changes, resolves pins against available non-future buckets, and updates stored endpoints when the bucket count changes. Day + Models uses total-only hourly bars with explicit missing model-detail and pricing notices. Missing hourly coverage remains unknown rather than zero. Per-bucket VoiceOver actions, keyboard selection/release, Reduce Motion, Reduce Transparency, and Increase Contrast preserve equivalent state and detail.
- Ships theme IDs `liquid-glass` and `sketchbook` (Field); the former Cosmos theme was retired in [ADR-0024](decisions/0024-retire-cosmos-theme.md) with automatic upgrade fallback to `liquid-glass`. `ThemeRuntime` mirrors the active theme for dynamic palette colors and glass helpers; changing theme rebuilds every scene. Both themes support Follow System, Light, and Dark appearances. Field rendering lives in `FieldTheme.swift`, `FieldLandscapeView.swift`, and `FieldSurfaces.swift`.
- **Settings, live App Icon, calm partial popovers, and complete harness icons ([ADR-0021](decisions/0021-settings-cards-app-icon-and-partial-data.md), [ADR-0024](decisions/0024-retire-cosmos-theme.md), [ADR-0027](decisions/0027-flat-settings-trays-and-bilingual-changelog.md), [ADR-0029](decisions/0029-align-settings-typography-with-tivano-default.md), [ADR-0030](decisions/0030-appkit-shell-native-popovers-and-craft-compliance.md)):** Settings uses a Tivano-aligned layout (icon-free sidebar navigation list, swallowtail back row aligned with subtitle-free `14pt` semibold right-pane section headers, Tivano-default `14pt` Settings typography ladder, flat shadowless gray-tinted trays without internal row dividers—borderless in standard Liquid Glass and hairline-framed in Field, Reduce Transparency, and Increase Contrast—calm secondary-ink healthy/sync status copy, hover-only red destructive buttons, native AppKit `NSPopover` detail popovers, off-`@MainActor` CLI symlink/disk status probes in `CLIInstaller`, and unified `76×48pt` visual picker tiles with flat monochrome Confluence/Lens schematics). Settings › Appearance includes a signature-safe **App Icon** picker (Liquid Glass, Field, Match theme) applied strictly at runtime via `NSApp.applicationIconImage` without modifying the signed app bundle. Partial collection and sync states render as calm informational clickable indicators across macOS and iOS with structured on-demand popovers driven by `RemoteDeviceStatus` `PartialReason` flags and local source health. `TokenTaken/FamilyIcons.swift` provides CoreSVG-safe vector or brand icons for all 17 built-in harnesses in `SourceCatalog.all` (including Gemini CLI, Factory Droid, and fx), keeping `SourceMonogramBadge` as a fallback for unknown IDs.
- Share-sheet usage aggregation, Lens data, and rank calculation (`Shared/UsageRank.swift`) run off the main actor. Share cards follow the achievement-poster layout (`4:3` landscape / `3:4` portrait, optional last-30-day estimated rank, Top 3 / Composition / None detail, optional cost, and Field inscription; [ADR-0018](decisions/0018-share-card-narrative.md)). Generation and identity checks prevent stale results from replacing the current preview, and copy, PNG export, and system sharing wait for the matching latest snapshot and image.
- Preserves loading, empty, stale, and error states rather than displaying missing data as zero.
- Follows `docs/contracts/themes.md`, [ADR-0016](decisions/0016-liquid-information-hierarchy.md), [ADR-0018](decisions/0018-share-card-narrative.md), [ADR-0021](decisions/0021-settings-cards-app-icon-and-partial-data.md), [ADR-0027](decisions/0027-flat-settings-trays-and-bilingual-changelog.md), [ADR-0029](decisions/0029-align-settings-typography-with-tivano-default.md), and [ADR-0030](decisions/0030-appkit-shell-native-popovers-and-craft-compliance.md) for theme, share-card, Settings, and information-hierarchy boundaries.

### Menu bar

- Uses `MenuBarController` (`TokenTaken/MenuBarController.swift`) with an AppKit `NSStatusItem` (monochrome template glyph and tabular-numeral short today total) and a prewarmed borderless `.nonactivatingPanel` `NSPanel` (`isReleasedWhenClosed = false`, `NSVisualEffectView` `.popover` material) hosting `MenuBarContent` instead of SwiftUI `MenuBarExtra(.window)` ([ADR-0030](decisions/0030-appkit-shell-native-popovers-and-craft-compliance.md)).
- Opens without stealing keyboard focus from the active application, orders out on Escape, outside click, or app deactivation, and stops transient event monitors and relative-time clocks immediately while hidden.
- Uses the same statistics pipeline as the main window and CLI.

### CLI

- Builds the `token-taken` executable in `TokenTakenCLI`.
- Exposes summaries and JSON/CSV data export through `TokenTakenKit`.
- Emits versioned JSON with documented errors and exit codes under `docs/contracts/cli.md`.
- Does not import or launch app UI.

### Updater

- Built on the synced local Swift package `Packages/AppUpdateKit` (linked only by `TokenTaken` and `TokenTakenKitTests`; see [Packages/AppUpdateKit/README.md](../Packages/AppUpdateKit/README.md)), wired in `TokenTaken/TokenTakenUpdates.swift` with Token Taken's `UpdateConfiguration` and localized UI error/state mapping.
- Supports three cumulative in-place update channels (`UpdateChannel`: **Stable**, **Preview**, and **Beta**; unset preference falls back to the installed bundle's channel or **Stable** in local-only `UserDefaults`, never transmitted in HTTP headers) on the single `io.github.elijah7x.TokenTaken` bundle ([ADR-0013](decisions/0013-automatic-updates.md), [ADR-0026](decisions/0026-update-channels.md)). Release bundles carry `TokenTakenReleaseVersion` (`X.Y.Z`, `X.Y.Z-preview.N`, or `X.Y.Z-beta.N`) alongside numeric `CFBundleShortVersionString` (`MARKETING_VERSION`).
- `AppUpdateKit` provides `UpdateChannel`, `UpdateFeed`, `AppVersion`, `GitHubReleasesFeedParser`, `UpdateFeedSelection`, `UpdateChecker`, and `AppUpdater` (checking 15 seconds after launch, every 6 hours, and on activation when stale while **Keep Token Taken up to date automatically** is on; downloading from the explicit HTTPS host allowlist `elijah.ac.cn`, `github.com`, `objects.githubusercontent.com`, and `release-assets.githubusercontent.com` shared between `TokenTakenUpdates.swift` and `update-kit.json`, with mirror fallback; verifying DMG size, SHA-256, `io.github.elijah7x.TokenTaken` Developer ID team signature `5WF7HRPLRX`, release-version/build match, and Gatekeeper assessment; staging under `~/Library/Application Support/Token Taken/Updates/`; and installing on 10-minute idle or on quit when automatic updates are enabled). Settings › About surfaces inline no-downgrade guidance when running a build outside a newly selected narrower channel. Debug and ad-hoc builds never update.
- **Bilingual release notes ([ADR-0027](decisions/0027-flat-settings-trays-and-bilingual-changelog.md)):** `CHANGELOG.md` is bundled in `TokenTaken` app resources; `AppUpdateKit`'s `ReleaseNotesDigest` parses and selects `English` or `简体中文` release notes for both bundled and feed/GitHub Release notes. `scripts/bump-version.py`, `scripts/build-changelog.py`, and `scripts/make-update-feed.py` wrap `Packages/AppUpdateKit/CLI/update_kit.py` using `update-kit.json`, and Settings › About separates dismissible post-update banners, incoming update notes, and an expandable **What's New** row for the installed version.

## Data flow

1. Collectors return daily and hourly batches with device attribution. Missing locations throw `sourceUnavailable`, never a successful empty snapshot.
2. The runner merges each successful source/device's daily history and sparse long-term hourly history and replaces its 48-hour hourly snapshot transactionally, then records source health. Complete reads establish 48 hours of explicit hourly coverage; partial reads do not invent missing zero rows. Failures preserve cached data.
3. Opt-in sync (off by default, via iCloud Drive or S3-compatible object storage) writes daily history and a separate rolling hourly snapshot to this Mac's device folder/prefix and reads other device folders/prefixes, preserving single-writer ownership and tombstones. An account-level source's rows are published inside that folder/prefix and collapse to one whole publication per account when read; device-local sources keep per-device attribution.
4. `TokenTakenKit` applies viewer-calendar period boundaries to original daily date labels for totals and breakdowns, without shifting them. The Day chart instead reads actual hourly rows in viewer-local hours, including DST and coverage gaps; it can differ from the daily total because hourly reasoning is unavailable or zones/coverage differ. Pricing adds versioned estimates at read time.
5. The main window, menu bar extra, and CLI query that shared pipeline. They do not implement separate aggregation rules. When "Sync to iPhone" is enabled, the macOS app publishes the precomputed v1 mobile report for `TokenTakenMobile` over iCloud Documents or S3.

Approximating an account-level source from device-local aggregates remains unsupported: account identity comes from the source itself (Cursor's own account device), not from `(source, day, model)` keys. ADR-0005 and the statistics/sync contracts record where that boundary sits.

## Refresh policy

- **On launch:** open `SQLiteUsageStore` and read cached summaries asynchronously off `@MainActor` so the initial shell renders without main-thread disk blocking, display cached data first, and then start a refresh when needed. Keep stale data labeled until the refresh succeeds.
- **On demand (manual-first):** let the user refresh from the main window (`Cmd-R`), menu bar extra, or Settings. There is no user-configurable refresh interval, keeping background work minimal (owner decision 2026-11-10).
- **Fallback:** run an automatic fallback refresh every 4 hours through a single sleep-tolerant timer (`>= 10` minute tolerance), skipping when a refresh is already running and refreshing on wake from sleep if more than 4 hours have passed since the last success. Collection is incremental per ADR-0006: unchanged sources keep their stored rows and only changed inputs are re-read. No other periodic background work runs, except the opt-in hourly iPhone-report timer in the Mobile report module, which stops when its setting is off, and the 6-hour automatic update check when **Keep Token Taken up to date automatically** is on. Sync reads happen with each refresh, except that a remote Mac read as `unavailable` or `partial` (not `stale`) triggers a remote-only re-read after 10 seconds, 30 seconds, 2 minutes and 10 minutes, then returns to the normal schedule. Independent source collectors run concurrently and expose last success and errors; `AppModel.dataIssues` summarizes failed/unavailable/stale sources and skipped records, and source health becomes stale by default after 24 hours.
- **Incremental:** use source cursors or incremental engine output when available and verified. Otherwise run a complete enough collection to prevent gaps. Never treat an unsupported incremental mode as complete.
- **Engine boundary:** ADR-0005 accepts complete daily history and rolling per-source hourly exports without a per-event export. Model-level hourly attribution and recovery of Codex total-only legacy records are not available.

## Open questions

| Question | Required decision point |
| --- | --- |
| Can a future privacy-preserving identity export enable exact account-scoped deduplication of device-local sources? | ADR-0005 and `docs/contracts/sync.md`; account-level sources already collapse per account ([ADR-0010](decisions/0010-cursor-account-usage.md)) |

Engine selection, collection granularity, and incremental refresh are resolved by [ADR-0003](decisions/0003-usage-engine.md), [ADR-0005](decisions/0005-collection-granularity.md), and [ADR-0006](decisions/0006-incremental-collection.md); sync publication and bundled pricing follow `docs/contracts/sync.md` and `docs/contracts/statistics.md`; Developer ID signing, notarization, and release mechanics are resolved by [ADR-0004](decisions/0004-distribution.md).
