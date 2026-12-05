# ADR-0024: Retire the Cosmos theme

## Status

Accepted

## Date

2026-12-05

## Context

- [ADR-0008](0008-cosmos-theme.md) shipped the Cosmos (`cosmos` / 宇宙, scheme A3 视界) theme, which visualized usage as a Metal ray-marched black hole with a five-category accretion disk, orbiting bodies, and dust.
- In practice, Cosmos's visual execution did not meet Token Taken's quality bar, and its dark sci-fi aesthetic conflicts with the calmer, native direction of the product's future design philosophy.
- Keeping Cosmos imposed disproportionate ongoing maintenance overhead across the app:
  - A dedicated Metal shader and `MTKView` rendering pipeline (`CosmosShaders.metal`, adaptive render scale, Reduce Motion still frames, and off-main-actor share-card snapshot rendering).
  - A dark-only appearance exception that forced `darkAqua` on every window and the menu bar extra, disabled the Settings appearance picker with custom explanatory copy, and had to preserve and restore the user's saved appearance preference across theme switches.
  - Per-theme overrides spread across shared tokens and feature views—square `0` radius overrides, monospaced numeric typography, flush tray inset, rule-separated rail sections, monochrome breakdown rows without series swatches, a separate menu bar glyph, share-card branches, and dedicated localization strings.

## Decision

- Retire and remove the Cosmos (`cosmos`) theme completely so Token Taken ships two themes: **Liquid Glass** (`liquid-glass`) and **Field** (`sketchbook`).
- Remove all Cosmos-specific code, shaders, assets, launch flags, and localizations:
  - Delete `TokenTaken/CosmosScene.swift`, `TokenTaken/CosmosRenderer.swift`, `TokenTaken/CosmosSceneView.swift`, `TokenTaken/CosmosShaders.metal`, and `TokenTaken/ThemeIcons/CosmosAppIcon.icns`.
  - Remove `CosmosMenuBarGlyph`, the `-synthetic-cosmos` debug launch option, and Cosmos-specific strings from `TokenTaken/Localizable.xcstrings`.
  - Remove `AppTheme.cosmos`, `AppIconChoice.cosmos`, `ThemeRuntime.isCosmos`, and all Cosmos-only branches across `ThemeSystem.swift`, `Palette.swift`, `FieldTheme.swift`, `FieldSurfaces.swift`, `FamilyIcons.swift`, `ConfluenceView.swift`, `TokenTakenApp.swift`, `MainWindowView.swift`, `MenuBarContent.swift`, `SettingsView.swift`, `SummaryPanel.swift`, `DataHoverCard.swift`, `ShareExport.swift`, `ShareCardLayout.swift`, and `ShareInscriptions.swift`.
  - Simplify shared theme tokens now that no theme needs Cosmos overrides: both shipped themes share one continuous-corner radius ladder (`RadiusRole`), always show series swatches, and separate rail sections with whitespace rather than full-width rules (`ThemeChrome` retains `trayInset` and `ruleWidth`).
  - Remove the dark-only theme exception from `AppSettings.applyAppearance()` and the theme contract so every shipped theme supports Follow System, Light, and Dark appearances.
- Handle existing installations gracefully on upgrade:
  - When `AppSettings` loads a stored `theme` value of `"cosmos"`, fall back to `liquid-glass` and normalize the persisted `UserDefaults` `theme` entry to `"liquid-glass"`.
  - When `AppSettings` loads a stored `appIconChoice` value of `"cosmos"`, fall back to `liquid-glass` and normalize the persisted `UserDefaults` `appIconChoice` entry to `"liquid-glass"`.
  - Because Cosmos never overwrote the saved `appearance` preference, dropping the forced-dark override automatically restores the user's saved Follow System, Light, or Dark appearance.
- Update one-time legacy Finder icon cleanup ([ADR-0019](0019-stable-application-icon.md)):
  - Because `CosmosAppIcon.icns` is removed from the app bundle, `ThemeAppIcon`'s pixel comparison now matches against `FieldAppIcon.icns` only, while continuing to leave unrelated user-installed custom Finder icons untouched.
- Record supersession relationships:
  - Supersedes [ADR-0008](0008-cosmos-theme.md) in full.
  - Supersedes Cosmos-specific provisions in [ADR-0019](0019-stable-application-icon.md) (Cosmos card artwork and Cosmos legacy Finder-icon matching), [ADR-0021](0021-settings-cards-app-icon-and-partial-data.md) (Cosmos option in the Settings › Appearance App Icon selector and Cosmos appearance references), and [ADR-0023](0023-azure-twin-default-icon.md) (the note leaving `CosmosAppIcon.icns` unchanged).

## Consequences

- Token Taken's presentation focuses on two cohesive, light-and-dark themes (**Liquid Glass** and **Field**) and three live runtime App Icon choices (**Liquid Glass**, **Field**, and **Match theme**).
- Removing the Metal ray marcher, shader compilation, dark-only exception, and Cosmos-only chrome branches reduces bundle assets, rendering complexity, and cross-surface maintenance cost for future UI work.
- Users upgrading from a release where Cosmos theme or Cosmos App Icon was active transition cleanly to Liquid Glass with their saved appearance preference restored and normalized `UserDefaults` entries.
- Pre-0.4.0 installations that never ran the 0.4.0–0.5.x migration and still carry a legacy Cosmos custom Finder icon on the bundle will no longer be auto-cleared once `CosmosAppIcon.icns` leaves the bundle; legacy Field custom Finder icon cleanup remains active, and any remaining custom Finder icon can still be cleared in Finder's Get Info window.
