# Token Taken product specification

Status: Active (updated 2026-12-19). This document defines the product specification and acceptance targets. The contracts under `docs/contracts/` and ADRs under `docs/decisions/` define the corresponding data, interface, and architecture rules.

## Problem

AI coding agents record token usage in different formats and locations. Using several agents or Macs makes a complete total difficult to obtain, and repeated records within an agent log can inflate that total. Existing workflows also lack a common, machine-readable view that another tool can query.

Token Taken presents a lightweight native macOS dashboard with shareable summary cards, combines usage across Macs (and optionally publishes to a display-only iPhone companion), and exposes the same statistics through a CLI. Cost remains an estimate based on a versioned price table, never a bill.

## Target users

Token Taken is for anyone who uses one or more AI coding agents on a Mac, including people who do not use a terminal. A first-time user with supported local logs should be able to open the app and read a daily total without editing configuration files.

Developers and other tools can use the `token-taken` CLI for the same totals and data export.

## Acceptance criteria

### P1: Several Macs produce one reconcilable total

- Two or more Macs can opt in to multi-Mac sync via either **iCloud Drive** (same Apple ID) or **user-configured S3-compatible object storage** (Cloudflare R2, Aliyun OSS, Tencent COS, Backblaze B2, or custom S3 over HTTPS via AWS SigV4, supporting cross-Apple-ID and MDM-managed Macs with `ttsync1:` Sync Key / QR code pairing; [ADR-0022](decisions/0022-s3-sync-and-mobile-pairing.md)). Sync is off by default, and the two transports are mutually exclusive.
- With sync on, the main window shows a combined total and surfaces an on-demand per-device breakdown from the bottom-left sync/device dock. The attribution rules in `docs/contracts/statistics.md` must make the breakdown sum to the combined total.
- On the vetted multi-device fixture, the combined total equals the sum of device-local usage across synced devices. Every input event within a source must be counted once, identified as a within-source duplicate, or reported as rejected with a reason.
- Device-local sources remain attributed to their originating device without cross-device deduplication under `docs/contracts/sync.md`. Account-scoped sources (**Cursor**, presented under **Grok Build** per [ADR-0031](decisions/0031-grok-build-presentation-grouping.md)) are collected automatically, attributed to a hashed account device (`account-cursor-<hash32>`), and deduplicated across Macs by selecting one whole publication per account ([ADR-0010](decisions/0010-cursor-account-usage.md)). Approximating account identity from device-local `(source, day, model)` rows remains unsupported ([ADR-0005](decisions/0005-collection-granularity.md)).
- Readers and writers honor a device manifest with `tombstone: true` by excluding that device and refusing further writes to its identity (`docs/contracts/sync.md`); v1 has no UI to remove, adopt, or re-enable a device.

### P2: The app is beautiful and lightweight

- Under `liquid-glass`, the main window and menu bar extra use native Liquid Glass through SwiftUI or AppKit APIs. Web or CSS imitations do not satisfy this criterion.
- The `liquid-glass` and Field (`sketchbook`) themes pass design review at supported window sizes using real screenshots of the built app following `docs/contracts/themes.md`, including both languages, light and dark appearances, representative data states, and accessibility variants. Primary actions are keyboard accessible and meaningful controls have accessibility labels.
- Settings follows the Tivano-aligned layout (268pt icon-free sidebar tray with 7pt nav pills/ticks and swallowtail back row across **General** including CLI install, **Data Sources**, **Sync** with a collapsible parent-child Sync card, and **About**, plus a standalone bottom-left **hushwood** studio mark opening the family colophon page, aligned with subtitle-free `16pt` semibold right-pane headers on a `44pt`/`14pt` rhythm, Tivano-default `14pt` Settings typography, flat shadowless `labelColor @ 0.03` trays with subtle leading-inset row dividers—hairline-framed in Field, Reduce Transparency, and Increase Contrast—Tivano's piecewise Liquid Glass transparency scrim curve with `0.85` stock opacity default, compact 3-column `40pt` Installed data sources status grid with hover/click detail popovers, and unified `76×48pt` monochrome View picker tiles), keeps the single compiled default application icon across all themes and system surfaces without mutating `NSApp.applicationIconImage` or the signed bundle ([ADR-0019](decisions/0019-stable-application-icon.md)), adopts the Hushwood Colophon layout for Settings › About (frameless hover-colorizing totem, unified live update status and action pill, and three frameless mist disclosure trays for filterable bilingual release notes, update preferences & channel switching, and license & privacy), presents older synced Macs calmly by their honest relative sync time and softens partial collection/sync indicators with structured clickable popovers, and renders dedicated CoreSVG-safe vector or brand icons for all 20 built-in harnesses ([ADR-0021](decisions/0021-settings-cards-app-icon-and-partial-data.md), [ADR-0024](decisions/0024-retire-cosmos-theme.md), [ADR-0025](decisions/0025-calm-sync-age-presentation.md), [ADR-0027](decisions/0027-flat-settings-trays-and-bilingual-changelog.md), [ADR-0029](decisions/0029-align-settings-typography-with-tivano-default.md), [ADR-0030](decisions/0030-appkit-shell-native-popovers-and-craft-compliance.md)).
- The main window supports day, week (Monday start), month, year, and all-time views, per-model and per-source breakdowns, and an on-demand per-device breakdown from the bottom-left sync/device dock when sync is on. The menu bar extra shows today's token total and a quick glance.
- Built-in shareable PNG summary cards (`4:3` landscape and `3:4` portrait achievement posters scoped to overall usage, a single harness, or a single model, with optional last-30-day estimated rank, Top 3 / Composition / None detail, and optional cost estimate) can be copied, saved, or shared ([ADR-0018](decisions/0018-share-card-narrative.md)).
- The display-only iOS 26 companion app (`TokenTakenMobile` under `ios/`, sharing `Shared/` with `TokenTakenKit`) displays precomputed mobile reports over iCloud Documents or S3 `ttsync1:` Sync Key / QR code pairing, with its own shareable Liquid Glass card ([ADR-0011](decisions/0011-mobile-report.md), [ADR-0022](decisions/0022-s3-sync-and-mobile-pairing.md)).
- The shared tray keeps the period control, short total, cost or unpriced notice, and a light, divider-free bottom utility dock (integrating sync status, multi-device presence, refresh, and Settings) in a compact hierarchy. Exact totals, pricing caveats, and per-Mac device details appear on demand through `DataHoverPopover` rather than a persistent device stack. The shared breakdown displays all items by default in a dual-column proportional color-wash bar grid with unified Confluence colors and hover cross-highlighting.
- `DataHoverCard` and `DataHoverPopover` provide the common detail surfaces. The default dashboard presents one complete-period summary and one active hero visual. Lens uses a flat stacked time chart, a bare complete-period composition strip, and hover or pinned slice details; Confluence presents stream details on hover or keyboard focus. Neither inspection surface filters the complete-period sidebar, composition, or breakdown ([ADR-0016](decisions/0016-liquid-information-hierarchy.md)).
- Lens acceptance covers a resting peak without a slice overlay, transient hover and pinned ranges, a compact callout floating beside the lens capsule on the side with less bar occlusion (top-aligned in upper headroom with calm side hysteresis, avoiding the capsule and Day + Models banner, and showing time range, short total with exact count in VoiceOver, non-zero period share or partial-hourly-coverage state, top three active-dimension items or state notice, and pinned Release—without a visible exact-token row, per-slice cost block, or per-slice composition strip), keyboard and VoiceOver operation, release on period change, clamping to non-future buckets, Day + Models total-only hourly bars with an explicit missing-model-breakdown notice, and missing hourly coverage distinct from measured zero. Reduce Motion and Reduce Transparency preserve these states and controls.
- English and Simplified Chinese interfaces ship through a String Catalog.
- Idle CPU stays near 0% when collection and sync are inactive (target, to confirm by measurement).
- Memory use after launch with cached data stays at or below 150 MB (target, to confirm by measurement).
- The complete app bundle, including the selected engine, stays at or below 100 MB (target, to confirm by measurement).
- Cached data appears within 1.0 second after launch on the documented reference Mac and fixture (target, to confirm by measurement).

The release check must record the reference hardware, dataset size, build configuration, and measurement method for the four numeric targets.

### P3: Numbers are accurate and reconcilable

- Before engine selection, ADR-0003's spike compares candidates against the same sanitized local samples and a manually vetted expected event ledger. Raw samples remain outside the repository.
- The fixture set covers shipped local collectors—including old and native Zcode data, native Gemini CLI ([ADR-0020](decisions/0020-native-gemini-and-engine-4-23-1.md)), Grok Build 1.x and 2.x ([ADR-0014](decisions/0014-native-grok.md)), Devin and Antigravity ([ADR-0009](decisions/0009-native-devin-antigravity.md)), MiniMax Code, CodeWhale (source ID `deepseek-cli`, formerly DeepSeek CLI), Command Code, Copilot, Tivano Code, pi, and oh-my-pi—as well as Cursor account collection ([ADR-0010](decisions/0010-cursor-account-usage.md)). Qoder remains unsupported (credits only, no token counts).
- For those fixtures, daily `input`, `cacheRead`, `cacheWrite`, `output`, `reasoning`, and `uncategorized` token counts and event counts match the expected ledger by source, model, local day, and device after documented deduplication, and 48-hour hourly activity rows match by source, hour, and device ([ADR-0005](decisions/0005-collection-granularity.md)).
- Every total equals the sum of its displayed components. Time-period totals use the viewer's time zone and the rules in `docs/contracts/statistics.md`.
- Collection reports malformed or unsupported records instead of silently treating them as zero. A failed refresh leaves cached data identifiable as stale.
- Cost is calculated at read time from a versioned price table and labeled as an estimate. The same usage and price-table version must reproduce the same estimate.

### P4: Other tools can read the same numbers

- The `token-taken` CLI reads the same local store and uses the same `TokenTakenKit` statistics pipeline as the app. It does not depend on or launch app UI.
- For the same store, period, time zone, filters, and price-table version, CLI token counts match the app exactly. Cost estimates match under the same conditions.
- JSON output follows `docs/contracts/cli.md`, is machine-parseable, and has a documented schema version. JSON and CSV export cover CLI data export.
- Errors use documented exit codes and do not present partial output as a complete result.

Example:

```sh
token-taken models --period month --json
```

## Current scope

### Collection and statistics

- Reuse the pinned `tokscale` 4.26.1 usage engine (`engine/engine.lock.json`) through a thin adapter for Claude Code, Codex, Kimi Code, OpenCode, Factory Droid, DeepSeek Harness, fx, Command Code, and Copilot, combined with native Swift collectors where required by [ADR-0003](decisions/0003-usage-engine.md), [ADR-0005](decisions/0005-collection-granularity.md), [ADR-0009](decisions/0009-native-devin-antigravity.md), [ADR-0014](decisions/0014-native-grok.md), and [ADR-0020](decisions/0020-native-gemini-and-engine-4-23-1.md).
- Native Swift device-local collectors cover Zcode, pi, oh-my-pi, Gemini CLI (`GeminiCollector`, per-turn messages superseding headless `stats` summaries with cache-inclusive `input` normalization and hourly reasoning, [ADR-0020](decisions/0020-native-gemini-and-engine-4-23-1.md)), Grok (`GrokCollector`, Grok Build 1.x `sessions/**/updates.jsonl` and Grok Build 2.x `agent-host/sessions/**/usage.json` while ignoring `logs/unified.jsonl`, [ADR-0014](decisions/0014-native-grok.md)), Devin (CLI and Desktop, [ADR-0009](decisions/0009-native-devin-antigravity.md)), Antigravity (CLI and IDE extension, [ADR-0009](decisions/0009-native-devin-antigravity.md)), MiniMax Code (`mcode`), CodeWhale (`deepseek-cli`, formerly DeepSeek CLI, session-level `uncategorized` totals), and Tivano Code (`tivano-code`, reading legacy `~/Library/Application Support/{Tivano,Tivano Preview,Tivano Dev}/tivano-code/sessions/*.jsonl` and Pi-based `~/Library/Application Support/{Tivano,Tivano Preview,Tivano Dev}/tivano-code/pi-sessions/*.jsonl` read-only).
- Native account-level collection automatically covers **Cursor** (`CursorCollector`, presented under **Grok Build** in UI surfaces per [ADR-0031](decisions/0031-grok-build-presentation-grouping.md)), reading Cursor's existing local session read-only in memory, fetching the usage CSV from `cursor.com`, attributing rows to a hashed account device (`account-cursor-<hash32>`), and collapsing multi-Mac publications to one whole snapshot per account ([ADR-0010](decisions/0010-cursor-account-usage.md)). Qoder (credits only, no token counts) remains out of scope.
- Report uncached input as `input`, plus `cacheRead`, `cacheWrite`, `output`, and `reasoning` categories, with `uncategorized` for known totals whose category split is unavailable ([ADR-0005](decisions/0005-collection-granularity.md)), and retain sparse long-term per-source `hourly_history` locally ([ADR-0015](decisions/0015-hourly-history.md)).
- Refresh on launch, on demand, and with a fixed 4-hour fallback while running, with no user-configurable interval, to keep background cost minimal (owner decision 2026-11-10); use incremental collection where supported.

### Presentation and distribution

- Ship the `liquid-glass` and Field (`sketchbook`) themes, both supporting Follow System, Light, or Dark appearances ([ADR-0007](decisions/0007-field-theme.md), [ADR-0024](decisions/0024-retire-cosmos-theme.md)).
- Ship Tivano-aligned Settings (General, Data Sources, Sync, About, plus the standalone bottom-left `hushwood` studio footer) with flat shadowless gray-tinted trays, unified `76×48pt` monochrome View picker tiles, an icon-free sidebar, a single stable default application icon across all themes ([ADR-0019](decisions/0019-stable-application-icon.md)), calm relative sync-age presentation for older synced Macs with softened clickable partial-sync popovers, and dedicated vector or brand icons for all 20 harnesses ([ADR-0021](decisions/0021-settings-cards-app-icon-and-partial-data.md), [ADR-0024](decisions/0024-retire-cosmos-theme.md), [ADR-0025](decisions/0025-calm-sync-age-presentation.md), [ADR-0027](decisions/0027-flat-settings-trays-and-bilingual-changelog.md)).
- Provide the main window, per-model and per-source breakdowns, a compact bottom-left sync/device dock with an on-demand per-device popover, a minimal menu bar extra, built-in PNG share cards ([ADR-0018](decisions/0018-share-card-narrative.md)), and the display-only iOS 26 companion app `TokenTakenMobile` (`ios/`, sharing `Shared/` with `TokenTakenKit`, [ADR-0011](decisions/0011-mobile-report.md)).
- Allow hiding the menu bar extra in Settings › General (**Show in menu bar**, default on); when off, Token Taken keeps its Dock icon when the main window closes.
- Distribute a non-sandboxed Apple silicon (`arm64`, macOS 26+) macOS app outside the Mac App Store with Developer ID signing, Apple notarization, DMG packaging, an automatic background updater across Stable/Preview/Beta channels, and bundled bilingual release notes surfaced in Settings › About ([ADR-0004](decisions/0004-distribution.md), [ADR-0012](decisions/0012-apple-silicon-only.md), [ADR-0013](decisions/0013-automatic-updates.md), [ADR-0026](decisions/0026-update-channels.md), [ADR-0027](decisions/0027-flat-settings-trays-and-bilingual-changelog.md)).
- Keep local data under `~/Library/Application Support/Token Taken/`.

### Synchronization and interfaces

- Ship mutually exclusive opt-in multi-Mac sync via **iCloud Drive** (same Apple ID) or **S3-compatible object storage** (Cloudflare R2, Aliyun OSS, Tencent COS, Backblaze B2, custom S3 over HTTPS via AWS SigV4) with local-only S3 credentials (`0600` `s3-sync.json` on macOS, iOS Keychain on iPhone) and `ttsync1:` Sync Key / QR code pairing ([ADR-0002](decisions/0002-icloud-drive-sync.md), [ADR-0022](decisions/0022-s3-sync-and-mobile-pairing.md)). Sync is off by default.
- Ship opt-in **Sync to iPhone** publishing aggregate-only `mobile/v1/report-<deviceId>.json` via iCloud Documents or the active S3 bucket for `TokenTakenMobile` (`docs/contracts/mobile-report.md`, [ADR-0011](decisions/0011-mobile-report.md), [ADR-0022](decisions/0022-s3-sync-and-mobile-pairing.md)).
- Sync aggregate usage metadata only: monthly files of daily records per collecting-device local calendar day, time zone, source, and model, plus a rolling snapshot of the last 48 hours of per-source hourly rows, account publications, and sanitized device/source health metadata (`docs/contracts/sync.md`). Never sync prompts, responses, file paths, project or repository names, credentials, diagnostic error messages, or cost.
- Provide the `token-taken` CLI with JSON output and JSON/CSV export.
- Localize the app in English and Simplified Chinese.

## Non-goals

- Quota or limit tracking.
- Windows or Linux support.
- Mac App Store distribution for macOS.
- WebDAV, GitHub Gist/repository, and first-party hosted sync servers (WebDAV, Gist/Git, and hosted sync servers were rejected in [ADR-0022](decisions/0022-s3-sync-and-mobile-pairing.md)).
- Team or multi-user features.
- Telemetry.

## Later roadmap

These items are not release commitments:

- Device removal and reinstall-adoption UI for synced devices (`docs/contracts/sync.md`).
- Durable offline caching of remote sync snapshots (`docs/contracts/sync.md`).
- Local-folder sync backend if needed behind the existing sync layout.

## Open decisions

- Engine upgrade verification and recovery of legacy total-only Codex records: [ADR-0003](decisions/0003-usage-engine.md), [ADR-0005](decisions/0005-collection-granularity.md), and `docs/contracts/upstream.md`.
- Price-table delivery (resolved 2026-11-11): prices ship bundled with no runtime network access, refreshed by `scripts/update-prices.py` before each release with the version and alias rules in `docs/contracts/statistics.md`.
- Privacy-preserving cross-device deduplication for device-local sources (Cursor account-level deduplication shipped in [ADR-0010](decisions/0010-cursor-account-usage.md)), device removal/adoption UI, and real multi-Mac iCloud Drive acceptance: [ADR-0005](decisions/0005-collection-granularity.md), `docs/contracts/sync.md`, and `docs/contracts/mobile-report.md`.
