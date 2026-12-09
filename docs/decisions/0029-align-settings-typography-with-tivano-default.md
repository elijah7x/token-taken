# ADR-0029: Align Settings typography with Tivano's default 14pt UI scale

## Status

Accepted (amends [ADR-0027](0027-flat-settings-trays-and-bilingual-changelog.md))

## Date

2026-12-09

## Context

[ADR-0027](0027-flat-settings-trays-and-bilingual-changelog.md) raised Settings navigation, section headers, and row titles to `15pt` (with `14pt` row values, `13pt` details, and `20pt` bold About header) on the assumption that `15pt` was Tivano's default Settings scale. In Tivano's type system, `15pt` is the default chat-prose scale (`defaultContent = 15`), whereas Tivano's default interface and Settings scale is `defaultUI = 14` (`+1pt` above macOS's `13pt` stock baseline). As a result, Token Taken's Settings felt oversized compared with both Tivano's default Settings and Token Taken's `13pt` main window.

## Decision

Amend [ADR-0027](0027-flat-settings-trays-and-bilingual-changelog.md) so Settings typography and sidebar row heights match Tivano's default `14pt` UI scale (`defaultUI = 14`):

- **Settings type ladder (`SettingsType`):**
  - Navigation items (`navRegular` / `navStrong`): `14pt` regular / `14pt` medium, with `28pt` navigation rows (`1pt` row gap) and a `30pt` swallowtail back row aligned horizontally with the `30pt` right-pane section caption.
  - Section headers (`sectionHeader`): `14pt` semibold in secondary ink, without subtitles.
  - Row titles (`rowTitle`): `14pt` regular.
  - Row values (`rowValue`): `13pt` regular with tabular numerals.
  - Pill action buttons and menu pickers (`control`): `13.5pt` medium inside `28pt`-tall controls, with an `8pt` bold menu chevron.
  - Release notes (`releaseHeading` / `releaseBody`): `13pt` semibold category headings and `13pt` regular bullets (`3.5pt` line spacing).
  - Supporting copy (`rowDetail`), visual picker tile captions, transparency percentage readout, and inline monospaced path/CLI feedback: `12pt` regular (`13pt` monospaced for S3 input fields).
  - Sidebar and status micro-captions (`caption`): `11pt` regular.
- **Settings › About app header:** Use `16pt` semibold for the product title (`Token Taken`) and `13pt` regular for the subtitle and version line next to the `56×56pt` app icon, matching Tivano's About card header scale.
- All other [ADR-0027](0027-flat-settings-trays-and-bilingual-changelog.md) spatial metrics (`36pt` section spacing, `12pt` header-to-tray spacing, `>= 48pt` minimum row height, `28pt` action pills, and `76×48pt` visual picker tiles) remain unchanged.

## Consequences

- Settings matches Tivano's default `14pt` UI scale across Liquid Glass and Field while keeping `28pt` pill controls and `>= 48pt` rows comfortable and proportioned relative to the `13pt` main window.
- Future Settings views continue consuming `SettingsType` and `SettingsVisualTile` rather than ad-hoc larger point sizes.
