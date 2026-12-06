# ADR-0027: Flat Settings trays, 15pt typography, monochrome visual pickers, and bilingual changelog

## Status

Accepted (amends [ADR-0013](0013-automatic-updates.md), [ADR-0021](0021-settings-cards-app-icon-and-partial-data.md), and [ADR-0026](0026-update-channels.md))

## Date

2026-12-06

## Context

Two visual and editorial gaps remained across macOS Settings and release notes after [ADR-0013](0013-automatic-updates.md), [ADR-0021](0021-settings-cards-app-icon-and-partial-data.md), and [ADR-0026](0026-update-channels.md):

1. **Settings readability, tray weight, and picker consistency:** ADR-0021 aligned Settings' sidebar and section headers with the Tivano family, but body labels and controls stayed smaller than Tivano's `15pt` reading scale. Grouped Settings cards also used opaque tinted surfaces with drop shadows that felt heavier than Tivano's flat pale-gray trays, while Liquid Glass **View** thumbnails (Confluence and Lens) used colorful miniatures with different tile dimensions from the **App Icon** picker.
2. **Release-note language, tone, and Settings › About separation:** `CHANGELOG.md` held dense, implementation-heavy English-only bullets (bundle identifiers, code symbols, HTTP headers, and ADR links), was not bundled in the app, and had no automated extraction script for `scripts/release.sh`. Inside **Settings › About**, incoming update notes and dismissible post-update notes were stacked inside the Version row with an isolated dismiss button (`✕`) floating at the top right, leaving no clean separation between post-update confirmation, incoming release previews, and an always-accessible changelog for the installed version.

## Decision

### 1. Flat Settings trays, 15pt typography, and unified monochrome picker tiles (amending [ADR-0021](0021-settings-cards-app-icon-and-partial-data.md))

- **15pt Settings typography:** Adopt Tivano-aligned `15pt` Settings typography across Settings labels and controls while preserving ADR-0021's icon-free sidebar, swallowtail back row, subtitle-free `15pt` semibold section headers, minimum `48pt` row height, `28pt` action controls, and non-repeated labels.
- **Flat, shadowless gray-tinted Settings trays:** Replace elevated, drop-shadowed opaque Settings cards with flat, shadowless pale-gray tinted trays with hairline row dividers. Trays are borderless in standard **Liquid Glass** and retain a crisp hairline border in **Field** (`sketchbook`), **Reduce Transparency**, and **Increase Contrast** so surface boundaries stay legible under every theme and accessibility setting.
- **Unified `76×48pt` visual picker tiles and monochrome View schematics:** Unify visual picker tiles in **Settings › Appearance** (**App Icon** and Liquid Glass **View**) to a shared `76×48pt` tile geometry. Render the **Confluence** and **Lens** View thumbnails as flat monochrome schematics rather than colorful miniatures so visual pickers sit calmly inside the flat gray trays.
- All other ADR-0021 decisions—the signature-safe runtime **App Icon** switcher via `NSApp.applicationIconImage`, calm clickable partial-data popovers, and dedicated CoreSVG-safe icons for all 17 harnesses—remain unchanged.

### 2. Bilingual restrained changelog, bundled What's New, and separated About surfaces (amending [ADR-0013](0013-automatic-updates.md) and [ADR-0026](0026-update-channels.md))

- **Concise, restrained bilingual `CHANGELOG.md` format:** Starting with `0.6.0`, every release section carries concise, outcome-first user-facing notes (1–2 short sentences per bullet; no bundle IDs, code symbols, HTTP headers, or ADR references) in both `### English` and `### 简体中文` subsections using the fixed categories `New features` / `Refinements` / `Bug fixes` (`新功能` / `优化改进` / `问题修复`), omitting empty categories. Historical entries for `0.5.0` and earlier stay intact.
- **Bundled `CHANGELOG.md` and `TokenTakenKit`'s `ReleaseNotesDigest`:** Bundle `CHANGELOG.md` into `TokenTaken` app resources in `project.yml` (right after `THIRD_PARTY_NOTICES.md`). `TokenTakenKit` provides `ReleaseNotesDigest` to parse bundled `CHANGELOG.md` sections as well as extracted feed or GitHub Release notes, selecting the `English` or `简体中文` subsection matching the app's active language with fallback for legacy single-language notes.
- **Extraction and validation tooling (`scripts/build-changelog.py` and `scripts/release.sh`):** Add stdlib-only `scripts/build-changelog.py`:
  - `--section <version>` extracts `## [<version>]` (matching stable `X.Y.Z` and prerelease `X.Y.Z-preview.N` / `X.Y.Z-beta.N`), promotes `###` and deeper headings by one level, strips outer blank lines, and prints to stdout (exiting `1` if missing).
  - `--check <version>` verifies that `## [<version>]` exists and contains non-empty `English` and `简体中文` sections with at least one valid category heading and bullet in each language.
  - When `TOKEN_TAKEN_RELEASE_NOTES` is unset, `scripts/release.sh` attempts to extract `$release_version` into `$release_dir/release-notes-$release_version.md`, passes `--notes-file` to `scripts/make-update-feed.py` for Stable builds when present, and prints the extracted path for GitHub Releases while preserving explicit `TOKEN_TAKEN_RELEASE_NOTES` overrides unchanged.
- **Separated release-note surfaces in Settings › About:** Separate release-note presentation into three distinct surfaces rather than overlaying a floating dismiss button inside the Version row:
  1. A dedicated, dismissible post-update banner shown after an in-place update completes (opened directly from the menu bar's post-update notice).
  2. Incoming update notes scoped to an available or ready-to-install update.
  3. An expandable **What's New** row in **Settings › About** backed by the bundled `CHANGELOG.md` through `ReleaseNotesDigest` so users can read release notes for the currently installed version in English or Simplified Chinese at any time.

## Consequences

- Settings achieves direct visual alignment with Tivano—larger `15pt` legibility, calmer flat pale-gray trays, and cohesive `76×48pt` picker tiles—while preserving Field paper aesthetics, Reduce Transparency, and Increase Contrast separation.
- Users receive concise, readable release notes in English or Simplified Chinese across in-app **What's New**, post-update banners, `updates.json`, and GitHub Releases from a single maintained `CHANGELOG.md` source with no extra runtime network requests.
- Release packaging automatically populates `updates.json` notes for Stable builds and surfaces the ready-to-upload notes file for GitHub Releases and Prereleases.

## Alternatives rejected

- **Retaining drop-shadowed opaque cards and colorful View thumbnails:** Rejected because elevated cards clashed with Tivano's flat pale-gray tray language and mismatched tile sizes broke alignment across Settings › Appearance.
- **Fetching release notes over the network for the installed version:** Rejected because bundling `CHANGELOG.md` works offline, adds negligible bundle size, and keeps runtime network behavior strictly within `docs/contracts/privacy.md`.
- **Maintaining a separate release-notes file alongside `CHANGELOG.md`:** Rejected to avoid drift; `scripts/build-changelog.py` derives feed and GitHub Release notes directly from `CHANGELOG.md`.
