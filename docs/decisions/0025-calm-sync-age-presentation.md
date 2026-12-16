# ADR-0025: Calm relative sync-age presentation and softened partial-sync indicators

## Status

Accepted (2026-12-05)

## Context

Even after [ADR-0021](0021-settings-cards-app-icon-and-partial-data.md) downgraded partial-data badges from warning banners to calm popovers, multi-Mac sync freshness and routine minor partial states still risked eroding user trust across macOS and iOS:

1. **Idle Macs are normal in multi-Mac workflows:** A secondary MacBook or desktop Mac routinely stays closed or unused for several days. Labelling a readable snapshot older than 24 hours with amber warning chrome and `"Stale"` / `"已过期"` wording—without making the underlying threshold self-evident—creates unnecessary anxiety and leaves users feeling that the machine's usage data is expired, corrupted, or unusable, even when its historical records are intact up to the last time it ran.
2. **Heavy `"Partial data"` framing undermines confidence:** Users understand that multi-harness, multi-device usage tools can have minor statistical gaps (such as a missing rolling hourly split, a skipped malformed log line, or a single source catching up). Prominent `"Partial data"` callouts in primary summary and menu bar surfaces suggest that only a small fraction of real usage was captured, discouraging trust in the entire app.
3. **Wire and CLI compatibility must stay stable:** `docs/contracts/sync.md`, `docs/contracts/mobile-report.md`, and `docs/contracts/cli.md` already define v1 schemas with `ok`, `stale`, `partial`, and `unavailable` states and a fixed 24-hour staleness threshold. Presentation improvements must not break synced device interoperability, companion iOS decoding, or CLI consumers.

## Decision

- **Keep v1 wire, reader, and CLI contracts unchanged:**
  - Retain `RemoteDeviceStatus.State` (`ok`, `stale`, `partial`, `unavailable`), the fixed 24-hour staleness rule on the wire and in CLI output, structured `PartialReason` flags, and the `v1` mobile report JSON schema (`generatedAt`, `coverage.devices[].lastWriteUTC`, and `coverage.devices[].status`) without modification (`docs/contracts/sync.md`, `docs/contracts/mobile-report.md`, `docs/contracts/cli.md`).
- **Present truthful relative sync ages calmly on macOS:**
  - Display readable `stale` remote Macs in neutral styling using their honest relative `lastWriteUTC` sync time (for example, how many hours or days ago that Mac last synced) rather than amber warning chrome or `"Stale"` / `"已过期"` labels.
  - Do not classify older readable remote Macs as status or sync issues in `dataIssues`, and keep their device shares visible and counted normally while surfacing sync-age context in on-demand popovers.
- **Soften minor partial-sync indicators in summary and menu bar surfaces:**
  - Extend [ADR-0021](0021-settings-cards-app-icon-and-partial-data.md) so routine minor partial gaps (such as missing hourly splits or skipped malformed lines) stay subdued in primary summary and menu bar surfaces rather than reading like a major measurement failure, while keeping clickable, keyboard- and VoiceOver-accessible on-demand popovers for structured `PartialReason` and sync-age details.
- **Apply the same calm freshness rules in `TokenTakenMobile` (iOS):**
  - Keep reports whose `generatedAt` is more than 24 hours old visibly dated through a calm neutral hint with their relative update time rather than warning chrome or an alarming `"Stale"` label.
  - Render per-device `stale` entries in report coverage using their honest relative `lastWriteUTC` sync time in neutral styling instead of an amber `"Stale"` warning, and label `partial` entries with calm neutral `"Partially synced"` wording.
- **Reserve warning chrome strictly for genuine failures:**
  - Use warning styling only for actual errors or unreadable data—specifically `.unavailable` remote Macs with no readable snapshot, local collector/backend failures, and sync transport or credential errors. Never hide unavailable states or coerce missing data to zero.

## Consequences

- Multi-Mac users see honest, self-explanatory sync recency instead of alarming `"Stale"` / `"已过期"` warnings, preserving confidence that combined totals remain trustworthy while staying transparent about when each Mac last reported.
- All v1 sync snapshots, `mobile/v1` reports, and CLI JSON outputs remain backward-compatible with no schema bump or migration required.
- Genuine failures (`.unavailable` devices, broken collectors, or unreachable sync storage) stand out clearly because warning chrome is no longer triggered by idle Macs or minor log skips.
- `TokenTakenKit` and CLI consumers continue to observe deterministic `stale` classification at `>24h`, while macOS and iOS UI layers intentionally decouple calm user-facing presentation from wire enum names.
