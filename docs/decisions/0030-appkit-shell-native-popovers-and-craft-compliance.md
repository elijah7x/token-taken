# ADR-0030: AppKit shell lifecycle, native anchored popovers, bounded resources, and Oort macOS craft alignment

## Status

Accepted (amends [ADR-0001](0001-native-macos-app.md), [ADR-0013](0013-automatic-updates.md), and [ADR-0027](0027-flat-settings-trays-and-bilingual-changelog.md); amended 2026-12-15)

## Date

2026-12-09

## Context

An audit against the cross-project Oort macOS craft and performance contracts surfaced four architectural, visual, and resource-management gaps in the macOS app and `TokenTakenKit`:

1. **Resident window/menu-bar shell overhead and main-thread startup I/O:** Using SwiftUI `App`, `Window`, and `MenuBarExtra(.window)` kept the main-window SwiftUI `AttributeGraph` and hosting hierarchy resident after closing the window, exposed `MenuBarExtra(.window)` first-open stalls/flashes and anchor drift during long resident sessions, and opened `SQLiteUsageStore` synchronously on `@MainActor` during app initialization (alongside synchronous main-thread filesystem probes in `CLIInstaller` when viewing Settings).
2. **Popover re-anchoring drift and hidden-state timer wakeups:** SwiftUI `.popover` re-evaluated anchor geometry across state updates—causing open detail popovers to drift in long-running windows—and relative-time minute clocks continued firing while views, windows, or panels were hidden or occluded.
3. **Settings tray dividers, resting status/button hierarchy, and release metadata drift:** [ADR-0027](0027-flat-settings-trays-and-bilingual-changelog.md) kept internal hairline row dividers inside flat pale-gray Settings trays rather than relying on spacing and tray boundaries; normal healthy/sync status copy and resting destructive buttons needed calmer contrast; `update-kit.json` left `feed.allowed_download_hosts` set to `["*"]` instead of matching `TokenTakenUpdates.allowedDownloadHosts`; and several `0.6.0` / `0.6.1` `CHANGELOG.md` entries began with mechanical commit-log verbs or exposed raw `15pt` typography metrics.
4. **Unisolated subprocess trees and unbounded remote payload cache:** `TokscaleCollector` ran `tokscale` via `Foundation.Process` without an isolated process group or output-file byte limit (allowing grandchildren to outlive timeout/cancellation and oversized outputs to be read into memory at once), and `S3RemotePayloadCache` lacked hard entry/record caps and system memory-pressure eviction.

## Decision

### 1. Pure AppKit lifecycle, prewarmed `.nonactivatingPanel` menu bar, and main-window teardown (amending [ADR-0001](0001-native-macos-app.md))

- **Pure AppKit `@main` entry (`TokenTaken/TokenTakenApp.swift`):** Replace SwiftUI `App`, `Window`, and `MenuBarExtra(.window)` scenes with an explicit AppKit lifecycle (`NSApplication` + `AppDelegate`) that hosts SwiftUI feature views on demand.
- **Prewarmed non-activating menu bar panel (`TokenTaken/MenuBarController.swift`):** Drive the status-bar item with `NSStatusItem` (monochrome template glyph and tabular-numeral short today total) paired with a single prewarmed borderless `.nonactivatingPanel` `NSPanel` (`isReleasedWhenClosed = false`, `NSVisualEffectView` `.popover` material). Clicking toggles `orderFrontRegardless()` / `orderOut(nil)` without stealing focus from the active application, dismisses on Escape, outside click, or app deactivation, and unregisters transient event monitors immediately when hidden.
- **On-demand main window teardown and heap relief (`TokenTaken/MainWindowCoordinator.swift`):** Keep the app in `.accessory` activation policy while closed to the menu bar without instantiating the main-window SwiftUI tree. When opened, switch to `.regular` and create the single-instance `.hiddenTitleBar` `NSWindow`. On `windowWillClose`, clear `contentViewController` and `contentView` to release `NSHostingView` and SwiftUI's `AttributeGraph`, switch back to `.accessory` when no window remains open, and invoke `malloc_zone_pressure_relief(nil, 0)` shortly after close to return free heap pages to the kernel.

### 2. Non-blocking launch store opening and off-`@MainActor` Settings probes

- **Background SQLite bootstrap (`AppModel` / `RefreshCoordinator`):** Render the initial app shell without opening `SQLiteUsageStore` synchronously on `@MainActor`. Open the local SQLite store, run any schema checks, and read initial cached summaries and source health on a background executor before publishing the hydrated state and starting the refresh loop.
- **Asynchronous CLI status probes (`TokenTaken/CLIInstaller.swift` and `SettingsView.swift`):** Run symlink, `PATH`, and read-only disk-image filesystem checks off `@MainActor` rather than during SwiftUI view body evaluation or synchronous main-thread taps.

### 3. Native AppKit `NSPopover` anchoring and visibility-gated clocks

- **One-shot native `NSPopover` (`TokenTaken/DataHoverCard.swift` and `SettingsView.swift`):** Replace SwiftUI `.popover` across `DataHoverPopover`, breakdown cache details, partial-sync explanations, and Settings detail popovers with an AppKit `NSPopover` presenter that anchors once to the trigger view, avoids focus theft, and dismisses cleanly on Escape, outside click, or app deactivation.
- **Zero hidden timer wakeups:** Gate relative-time minute clocks on actual window/panel visibility and active occlusion state so hidden or closed surfaces schedule zero timer wakeups (`0.0%` idle CPU).

### 4. Divider-free Settings trays, calm status chrome, feed allowlist parity, and editorial release notes (amending [ADR-0013](0013-automatic-updates.md) and [ADR-0027](0027-flat-settings-trays-and-bilingual-changelog.md))

- **Divider-free flat Settings trays:** Amend [ADR-0027](0027-flat-settings-trays-and-bilingual-changelog.md) to remove internal hairline row dividers inside flat shadowless gray-tinted Settings trays, separating rows through vertical rhythm (`>= 48pt` row height) and `36pt` section spacing while retaining outer hairline borders in Field (`sketchbook`), Reduce Transparency, and Increase Contrast.
- **Calm status ink and hover-only destructive red:** Render normal healthy collection, sync, and relative-time status text in regular-weight secondary ink rather than saturated accent colors or bold text, and keep destructive buttons in neutral resting chrome that turns red only on pointer hover.
- **Explicit feed download-host allowlist (`update-kit.json`):** Replace `["*"]` in `update-kit.json` `feed.allowed_download_hosts` with the exact host list enforced by `TokenTakenUpdates.allowedDownloadHosts`: `elijah.ac.cn`, `github.com`, `objects.githubusercontent.com`, and `release-assets.githubusercontent.com`.
- **Outcome-first bilingual release notes (`CHANGELOG.md`):** Keep `0.6.0` and later release notes free of mechanical commit-log leading verbs (`Added`, `Replaced`, `Updated`, `Retired`, and their Chinese equivalents) and raw `pt`/`px` sizing literals while preserving `AppUpdateKit` `changelog --check` compatibility.

### 5. Isolated `tokscale` process groups, output byte cap, and bounded `S3RemotePayloadCache`

- **Process-group isolation and bounded output (`TokenTakenKit/TokscaleCollector.swift`):** Replace `Foundation.Process` in `TokscaleCollector` with `Darwin.posix_spawn` configured with `POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT` and `pgroup = 0` so each `tokscale` invocation atomically becomes its own process-group leader (`pgid == pid`) before `exec`, with `/dev/null` bound to standard input and standard error (and standard output when `--output` is used, otherwise `dup2` to the isolated output file). Reap children with `EINTR`-safe `waitpid` loops so zombie processes cannot accumulate, send `SIGTERM` to `-pid` (with `pid` fallback) on timeout or task cancellation followed by `SIGKILL` to `-pid` after `killGraceSeconds` (`5s` default) so any grandchildren are deterministically reaped, and verify output size with a bounded `maxOutputBytes + 1` read (`maxOutputBytes = 64 MiB` default) before loading output into memory.
- **Bounded memory-pressure-aware S3 payload cache (`TokenTakenKit/S3Sync.swift`):** Enforce hard limits on `S3RemotePayloadCache` (`maxEntries = 128`, `maxCachedRecords = 50_000`) with least-recently-used eviction and attach a `DispatchSource.makeMemoryPressureSource` listener (`.warning`, `.critical`, cancelled in `deinit`) that automatically calls `clear()` under system memory pressure.

## Consequences

- Resident menu-bar sessions keep low steady-state memory and `0.0%` idle CPU after closing the main window, open the prewarmed menu bar panel without `MenuBarExtra(.window)` stalls or focus theft, and never block first-frame launch on SQLite I/O.
- In-window popovers remain anchored without SwiftUI `.popover` drift, and Settings trays, status labels, destructive controls, and bilingual release notes match the shared Oort macOS craft contract.
- Hung or cancelled `tokscale` runs cannot leak orphaned grandchildren or read unbounded output files into memory, `S3RemotePayloadCache` stays strictly bounded and sheds memory on system pressure, and `update-kit.json` enforces the same HTTPS download hosts as runtime update checks.

## Amendments

- **2026-12-15 (Tivano Settings card dividers):** Subtle leading-inset hairline row dividers were restored between rows inside multi-row Settings cards (paired with neutral `labelColor` @ `0.03` card fills and Tivano-matched `ChromeRow` padding without an artificial `48pt` minimum row height) to match Tivano's Version and Settings card chrome ([themes.md](../contracts/themes.md), [ADR-0029](0029-align-settings-typography-with-tivano-default.md)). Outer card borders remain absent in standard Liquid Glass and enabled in Field (`sketchbook`), Reduce Transparency, and Increase Contrast.
