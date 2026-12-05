# ADR-0021: Settings cards, user-selectable App Icon, calm partial-data popovers, and complete harness icons

## Status

Accepted (2026-12-02); superseded in part by [ADR-0024](0024-retire-cosmos-theme.md) (Cosmos removed from the App Icon selector and theme appearances)

## Context

Four visual and interaction gaps remained across Token Taken's macOS (and companion iOS) presentation after [ADR-0017](0017-flat-settings-and-field.md) and [ADR-0019](0019-stable-application-icon.md):

1. **Settings hierarchy and Tivano-family consistency:** Removing every container around Settings in ADR-0017 left the right-hand pane overly flat, while the sidebar carried per-item icons and a plain back button whose vertical alignment drifted from the right pane's first section header. Section headers also carried small titles paired with explanatory subtitles that added noise instead of hierarchy.
2. **User-selectable App Icon without mutating the bundle:** ADR-0019 rightly stopped writing Finder `Icon\r` files into the signed app bundle and stopped themes from hijacking the Dock icon unexpectedly. However, users still wanted an explicit opt-in way to pick among the bundled application icon variants (Default, Field, Cosmos, or Match theme) from Settings without compromising code signatures.
3. **High-anxiety "Partial data" presentation:** Surfacing partial collection or sync states as warning-styled banners and badges created unnecessary alarm, making routine partial states (such as a single harness skipping one malformed line, a missing hourly snapshot while daily totals are intact, or a single remote source still catching up) feel like major measurement errors without telling the user what was actually incomplete.
4. **Incomplete harness icon coverage:** Three harnesses in `SourceCatalog.all` — Gemini CLI (`gemini`), Factory Droid (`factory`), and `fx` (`fx`) — still fell back to letter monogram badges, breaking visual parity in breakdown rows and Settings › Sources.

## Decision

- **Tivano-aligned Settings sidebar, headers, and grouped cards** (superseding the flat Settings layout portion of [ADR-0017](0017-flat-settings-and-field.md); Field and pointer-inspection decisions in ADR-0017 remain unchanged):
  - Remove icons from Settings sidebar navigation rows so the sidebar reads cleanly as a compact text list.
  - Adopt the Tivano-family swallowtail back row aligned horizontally with the first right-pane section header.
  - Use subtitle-free `15pt` semibold section headers in the right pane so section hierarchy carries itself without repetitive explanatory copy.
  - Group Settings rows into themed cards with hairline row dividers and a subtle elevation shadow, preserving each theme's surface, radius, and contrast tokens, minimum `48pt` row height, `28pt` action controls, and non-repeated labels.
- **Signature-safe user-selectable App Icon switcher** (superseding the `NSApp.applicationIconImage` ban in [ADR-0019](0019-stable-application-icon.md); bundle immutability and one-time legacy Finder-icon cleanup remain in force):
  - Add an **App Icon** selector in **Settings › Appearance** offering Default, Field, Cosmos, and Match theme choices.
  - Apply the chosen icon exclusively at runtime via `NSApp.applicationIconImage` so the live Dock/application icon updates immediately while Finder and Launchpad keep the default brand icon compiled into the signed bundle.
  - Never write custom Finder icons (`Icon\r` or Finder metadata) to the app bundle, preserving strict code-signature integrity and retaining ADR-0019's one-time cleanup of legacy custom bundle icons.
  - Automatic theme switches update `NSApp.applicationIconImage` only when **Match theme** is explicitly selected; explicit fixed choices stay stable across theme switches.
- **Softened clickable partial-data indicators and structured popovers:**
  - Downgrade partial-data chrome from alarm/warning styling to calm informational indicators across macOS (main window, summary panel, lens, menu bar) and iOS views while preserving every honesty invariant in `docs/contracts/themes.md`, `docs/contracts/statistics.md`, and `docs/contracts/sync.md` (partial data is never hidden or coerced to zero).
  - Retain structured `PartialReason` flags on `RemoteDeviceStatus` (alongside local source-health and coverage signals) without serializing raw diagnostic error strings or paths across sync.
  - Make partial-data indicators clickable (and keyboard/VoiceOver accessible) to present a reassuring on-demand popover explaining what is incomplete — matching the existing clickable cost-estimate disclosure pattern.
- **Complete 17-harness vector icon coverage** (updating the harness-icon fallback note in [ADR-0017](0017-flat-settings-and-field.md)):
  - Add CoreSVG-compatible vector imagesets (explicit numeric `width`/`height`, no `1em`, no `currentColor`, no `<feGaussianBlur>`) for `provider-gemini` (original three-stop gradient), `provider-factory` (adaptive template), and `provider-fx` (adaptive template).
  - Map `"gemini"` / `"gemini-cli"` → `"provider-gemini"`, `"factory"` / `"droid"` → `"provider-factory"`, and `"fx"` → `"provider-fx"` in `TokenTaken/FamilyIcons.swift`, adding `"provider-factory"` and `"provider-fx"` to `usesAdaptiveTemplate` so all 17 harnesses in `SourceCatalog.all` have dedicated icons while `SourceMonogramBadge` stays as a fallback for unknown or future IDs.
  - Record provenance and license notices for all three added imagesets in `THIRD_PARTY_NOTICES.md`.

## Consequences

- Settings gains visual structure and clear family alignment with Tivano without reintroducing nested trays, duplicate labels, or per-theme layout forks.
- Users can customize the running Dock icon freely from Settings › Appearance without risking bundle-signature invalidation; Finder and Launchpad icons remain static until macOS or bundle assets change.
- Partial states remain fully transparent and auditable on demand while reducing visual anxiety during normal multi-device or multi-harness use.
- Every built-in harness renders a crisp, CoreSVG-safe vector or brand mark in light, dark, Liquid Glass, Field, and Cosmos appearances.
