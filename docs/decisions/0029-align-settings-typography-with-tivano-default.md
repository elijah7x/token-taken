# ADR-0029: Align Settings typography with Tivano's default 14pt UI scale

## Status

Accepted (amends [ADR-0027](0027-flat-settings-trays-and-bilingual-changelog.md); updated 2026-12-15)

## Date

2026-12-09

## Context

[ADR-0027](0027-flat-settings-trays-and-bilingual-changelog.md) raised Settings navigation, section headers, and row titles to `15pt` (with `14pt` row values, `13pt` details, and `20pt` bold About header) on the assumption that `15pt` was Tivano's default Settings scale. In Tivano's type system, `15pt` is the default chat-prose scale (`defaultContent = 15`), whereas Tivano's default interface and Settings scale is `defaultUI = 14` (`+1pt` above macOS's `13pt` stock baseline). As a result, Token Taken's Settings felt oversized compared with both Tivano's default Settings and Token Taken's `13pt` main window.

## Decision

Amend [ADR-0027](0027-flat-settings-trays-and-bilingual-changelog.md) so Settings typography, section rhythm, card surfaces, and Liquid Glass backdrop transparency match Tivano's default `14pt` UI scale (`defaultUI = 14`):

- **Settings type ladder (`SettingsType`):**
  - Navigation items (`navRegular` / `navStrong`): `14pt` regular / `14pt` medium, with `28pt` navigation rows (`1pt` row gap, `7pt`-radius pills and leading hover/selection ticks inside the `268pt` tray) and a `30pt` swallowtail back row aligned horizontally with the `30pt` right-pane section caption.
  - Section headers (`sectionHeader`): `16pt` semibold (`defaultUI + 2`) in secondary ink, without subtitles.
  - Row titles (`rowTitle`): `14pt` regular.
  - Row values (`rowValue`): `13pt` regular with tabular numerals.
  - Pill action buttons and menu pickers (`control`): `13.5pt` medium inside `28pt`-tall controls, with an `8pt` bold menu chevron.
  - Release notes (`releaseHeading` / `releaseBody`): `13pt` semibold category headings and `13pt` regular bullets (`3.5pt` line spacing).
  - Supporting copy (`rowDetail`), visual picker tile captions, transparency percentage readout, and inline monospaced path/CLI feedback: `12pt` regular (`13pt` monospaced for S3 input fields).
  - Sidebar and status micro-captions (`caption`): `11pt` regular.
- **Settings › About app header:** Use `16pt` semibold for the product title (`Token Taken`) and `13pt` regular for the subtitle and version line next to the `56×56pt` app icon inside the Version information card, matching Tivano's About card header scale.
- **Section rhythm, neutral cards, and backdrop transparency:**
  - Use `44pt` vertical spacing between sections and `14pt` spacing between each `16pt` section header and its card, with Tivano-matched `ChromeRow` padding (without an artificial `48pt` minimum row height) while preserving `28pt` action pills and `76×48pt` visual picker tiles.
  - Render Settings cards with neutral `NSColor.labelColor` @ `0.03` fills and subtle leading-inset hairline row dividers inside multi-row cards (borderless in standard Liquid Glass and hairline-framed in Field, Reduce Transparency, and Increase Contrast; see [ADR-0030](0030-appkit-shell-native-popovers-and-craft-compliance.md)).
  - Align `WindowBackdrop` with Tivano's piecewise Liquid Glass transparency scrim curve and `0.85` stock default window opacity (`interfaceTransparency = 0.15`, preserving `0` solid to `1` transparent).

## Consequences

- Settings matches Tivano's default `14pt` UI scale, `16pt` section headers (`44pt` / `14pt` rhythm), neutral `labelColor` @ `0.03` cards, and `0.85` default backdrop transparency across Liquid Glass and Field while keeping `28pt` pill controls and `ChromeRow` spacing proportioned relative to the `13pt` main window.
- Future Settings views continue consuming `SettingsType` and `SettingsVisualTile` rather than ad-hoc larger point sizes.
