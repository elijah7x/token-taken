# ADR-0031: Grok Build presentation grouping

## Status

Accepted (2026-12-17; amended 2026-12-19)

## Context

- Following Cursor's 2026-11-30 rebrand into **Grok Build**, usage from one user-facing product enters Token Taken through two distinct collectors with incompatible ownership rules:
  - **Desktop account usage (`cursor`):** `CursorCollector` ([ADR-0010](0010-cursor-account-usage.md)) reads the whole-history CSV export from `cursor.com` using the local desktop sign-in and attributes rows to a synthetic account device (`account-cursor-<hash32>`, `DeviceKind.account`), collapsing publications across Macs to one whole snapshot per account.
  - **Local CLI/TUI usage (`grok`):** `GrokCollector` ([ADR-0014](0014-native-grok.md)) reads device-local session trees under `~/.grok` (honoring `GROK_HOME`) and attributes rows to the collecting Mac (`DeviceKind.mac`), summing across synced Macs without cross-device deduplication.
- Showing `"Grok"` and `"Cursor"` as separate rows in macOS and iOS UI breakdowns splits one rebranded tool across two labels and leaves legacy `"Cursor"` naming on `account-cursor-*` account device rows.
- Conversely, SQLite storage, retained-history epochs ([ADR-0008](0008-retained-history.md)), `v1` multi-Mac sync (`docs/contracts/sync.md`), `mobile/v1` report payloads (`docs/contracts/mobile-report.md`), and the `token-taken` CLI (`docs/contracts/cli.md`) depend on distinct raw source IDs and strict separation between `DeviceKind.account` and `DeviceKind.mac`.

## Decision

1. **Keep collection, storage, sync, CLI, and `mobile/v1` wire formats strictly independent.**
   - Desktop account usage remains collected automatically by `CursorCollector` under raw source ID `"cursor"` on account device `account-cursor-<hash32>` (`DeviceKind.account`) from the `cursor.com` export (no longer gated by an opt-in setting), preserving whole-publication cross-Mac deduplication and authoritative export merge ([ADR-0010](0010-cursor-account-usage.md)).
   - Grok Build CLI/TUI usage remains collected locally by `GrokCollector` under raw source ID `"grok"` from `~/.grok` (`DeviceKind.mac`), preserving per-Mac attribution and retained-history floor semantics ([ADR-0014](0014-native-grok.md)).
   - Local SQLite tables and source health, `v1` sync manifests and account publications, `token-taken` CLI commands, filters, and exports, and the `mobile/v1` JSON wire format (`sources` and `months[].sources`) retain raw `"cursor"` and `"grok"` source IDs unchanged.
2. **Merge `"cursor"` into `"grok"` as `"Grok Build"` in macOS and iOS UI presentation.**
   - Centralize presentation mapping in `Shared/SourcePresentation.swift` (compiled into both `TokenTakenKit` and `TokenTakenMobile`): fold raw source `"cursor"` into presentation source `"grok"`, display `"grok"` as `"Grok Build"`, and present `account-cursor-*` account device rows as `"Grok Build"`.
   - Add `UsageAggregator.SourceGrouping.presentation` alongside raw aggregation in `TokenTakenKit/UsageAggregator.swift`. macOS UI surfaces (main-window summaries and breakdowns, Lens buckets and slices, Confluence series, menu bar panel, and share cards) aggregate with `.presentation`, summing `"cursor"` and `"grok"` token counts under `"grok"` (`"Grok Build"`) while CLI and report writers keep raw grouping.
   - Fold rebranded sources on display in `TokenTakenMobile` via `Shared/SourcePresentation.swift` so iOS monthly harness breakdowns and share cards show one merged `"Grok Build"` entry without altering the underlying `mobile/v1` payload.
   - Fold `"cursor"` into the `"grok"` (**Grok Build**) row in Settings › Sources (amended 2026-12-19; see Amendments), combining both collectors' non-`notInstalled` health states into one row with an explanatory note rather than exposing a separate opt-in account-sources toggle.

## Consequences

- macOS and iOS UI surfaces present one unified **Grok Build** harness and label `account-cursor-*` account device rows as **Grok Build**, matching the rebranded product without losing historical data.
- Period totals, token categories, model breakdowns, device totals, usage rank, and cost estimates do not change; presentation grouping only sums `"cursor"` and `"grok"` within harness breakdowns and chart series (recomputing harness cache hit rate from the combined counts).
- No SQLite migration, `HistoryEpochs` bump, `v1` sync layout change, or `mobile/v1` schema bump is needed, preserving mixed-version sync compatibility and keeping CLI output and `--source` filters stable for scripts (`UI "Grok Build" == CLI "grok" + "cursor"`).

## Alternatives rejected

- **Merging `"cursor"` and `"grok"` at the collector, storage, or sync layer.** `"cursor"` rows belong to `DeviceKind.account` (whole-publication cross-Mac deduplication and authoritative export replacement), whereas `"grok"` rows belong to `DeviceKind.mac` (summed across Macs under the retained-history floor). Writing both to one stored `sourceID` breaks `DeviceKind.account` versus `DeviceKind.mac` deduplication, violates `v1` sync account-publication validation (`docs/contracts/sync.md`), mixes incompatible history-merge rules, and breaks `v1` CLI and mobile-report contracts.
- **Removing `CursorCollector`.** `~/.grok` records local CLI/TUI sessions only; desktop account usage has no local token ledger and is available only through the `cursor.com` export, so removing `CursorCollector` drops desktop usage.
- **Keeping `"Cursor"` and `"Grok"` separate in UI breakdowns.** Forces users to add two harness rows for a single rebranded product and leaves outdated brand labels across dashboards, share cards, and account device rows.

## Amendments

- **2026-12-19 (Automatic Cursor account collection and unified Settings row):** Cursor account collection is no longer opt-in (`AppSettings.cursorAccountCollection` and the **Account sources** section in Settings › Sources are removed, and stale `cursorAccountCollection` defaults are cleared on launch). `CursorCollector` runs automatically alongside local collectors—reporting `.notInstalled` without warnings when Cursor desktop is absent or signed out with no stored history—and Settings › Sources shows a single **Grok Build** row combining `"grok"` and `"cursor"` collection health (worst active state across `failed > unavailable > stale > ok`, latest `lastSuccess`, and the worse source's error message) with a note in the tile's hover details explaining that Grok Build includes usage formerly shown as Cursor, read from this Mac's sign-in and deduplicated across Macs. Storage, `v1` sync, `token-taken` CLI, and `mobile/v1` raw `"grok"` and `"cursor"` source IDs remain unchanged.
- **2026-12-19 (Account devices are not listed as devices):** The `account-cursor-*` account device is an internal cross-Mac deduplication unit, not a Mac. Its usage stays in every total and in the Grok Build harness row, but it is no longer listed in the main window's Devices tray, in Settings › Sync's device list, or in the `mobile/v1` `coverage.devices` array (so the iPhone never shows it as a Mac). The `token-taken` CLI keeps raw account devices for scripts.
