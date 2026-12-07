# ADR-0028: Versioning policy and release guards

## Status

Accepted (2026-12-07)

## Date

2026-12-07

## Context

- [ADR-0013](0013-automatic-updates.md), [ADR-0026](0026-update-channels.md), and [ADR-0027](0027-flat-settings-trays-and-bilingual-changelog.md) defined the update feed schema, cumulative channel ordering (`Beta` / `Preview` / `Stable`), and the bilingual `CHANGELOG.md` format.
- However, key operational rules remained undocumented and unenforced:
  - What qualifies as a major, minor, or patch bump—and when to ship `-beta.N` / `-preview.N` prereleases before cutting Stable.
  - Strict 3-part SemVer validation and monotonic `CURRENT_PROJECT_VERSION` build progression across branches and tags.
  - Keeping `MARKETING_VERSION` in `project.yml` and `CLI.version` in `TokenTakenCLI/main.swift` synchronized via a single tool rather than manual edits.
  - Enforcing bilingual changelog completeness, Git tag monotonicity, and a clean working tree at release packaging time.
  - Enforcing the [ADR-0026](0026-update-channels.md) GitHub `prerelease` flag check symmetrically in `UpdateFeed.swift`.
  - How the companion iOS app (`TokenTakenMobile` in `ios/project.yml`) is versioned relative to macOS.

## Decision

- **Strict 3-part SemVer core (`X.Y.Z`):**
  - `MARKETING_VERSION` in `project.yml` and `CLI.version` in `TokenTakenCLI/main.swift` must use a strict 3-part SemVer core `X.Y.Z`, where `X`, `Y`, and `Z` are non-negative integers without leading zeros (for example `0.6.1` or `1.0.0`; two-part versions, four-part versions, and leading zeros are rejected).
  - `CLI.version` in `TokenTakenCLI/main.swift` must always match macOS `MARKETING_VERSION`.
- **Version bump criteria and prerelease usage:**
  - **Major (`X.0.0`):** Cut `1.0.0` when the product reaches long-term stability. After `1.0.0`, reserve major bumps for cross-generation architecture or UI overhauls, or breaking data or configuration changes.
  - **Minor (`+0.1.0`):** Use for new user-visible capabilities (new collectors, sync backends, views/themes, update channels, major Settings or navigation reworks) or removal/replacement of existing user-visible features.
  - **Patch (`+0.0.1`):** Use for bug fixes, performance/memory improvements, and localized copy or visual refinements that do not add core capabilities or restructure navigation.
  - **Prereleases (`X.Y.Z-beta.N` and `X.Y.Z-preview.N`, `N >= 1` without leading zeros):** Use before promoting to Stable `X.Y.Z` when changes touch collector rewrites, database schema migrations, sync protocol, or the in-app updater. Prereleases publish exclusively via GitHub Releases with `--prerelease` and never generate `updates.json`.
- **Monotonic positive integer build numbers (`CURRENT_PROJECT_VERSION`):**
  - `CURRENT_PROJECT_VERSION` is a positive integer without leading zeros that increments by `+1` for every release or prerelease build, managed via `scripts/bump-version.py`.
  - When prerelease builds advance `CURRENT_PROJECT_VERSION` on a branch, `main` aligns past the highest prerelease build number before cutting Stable so strict `(version, build)` monotonicity holds across channels.
- **Single bump tool (`scripts/bump-version.py`):**
  - Perform all version and build bumps with `scripts/bump-version.py`:
    - Default target (`macOS`) updates `project.yml` and `TokenTakenCLI/main.swift` together.
    - `--target ios` updates `ios/project.yml`.
    - Supports actions `patch`, `minor`, `major`, `build`, or an explicit `X.Y.Z`, plus `--build` and `--dry-run`.
- **Hard release gates (`scripts/release.sh` and `scripts/make-update-feed.py`):**
  - `scripts/release.sh` (including preflight validation via `scripts/release.sh --check-only`, and upfront validation for both `all` and `all --no-wait`) enforces repository release gates before building or submitting:
    - Strict 3-part `X.Y.Z` (plus `X.Y.Z-preview.N` and `X.Y.Z-beta.N` prereleases) and positive non-leading-zero build validation.
    - Mandatory `scripts/build-changelog.py --check <releaseVersion>` unless `TOKEN_TAKEN_RELEASE_NOTES` is explicitly supplied.
    - Strict SemVer and build monotonicity against existing `v*` Git tags, excluding tags on `HEAD` for the same `releaseVersion` so re-packaging an already-tagged commit remains possible.
    - Clean Git working tree check, overridable with `TOKEN_TAKEN_ALLOW_DIRTY=1`.
  - `scripts/make-update-feed.py` remains a stateless DMG-to-JSON generator (so `--no-wait` feed generation still works after notarization even if the local checkout has moved on) and enforces strict Stable `X.Y.Z`, positive non-leading-zero build, HTTPS base URL, and minimum macOS version formatting.
- **Symmetric GitHub prerelease flag enforcement (`TokenTakenKit/UpdateFeed.swift`):**
  - Enforce [ADR-0026](0026-update-channels.md)'s channel/prerelease invariant symmetrically in `UpdateFeed.swift`: ignore both Stable versions (`X.Y.Z`) marked as GitHub prereleases (`prerelease == true`) and Preview/Beta versions (`X.Y.Z-preview.N`, `X.Y.Z-beta.N`) not marked as GitHub prereleases (`prerelease == false`).
- **Independent iOS companion versioning (`ios/project.yml`):**
  - Version `TokenTakenMobile` in `ios/project.yml` independently from macOS using the same Minor/Patch criteria (starting at `0.1.0` pre-App-Store) rather than coupling iOS versions to macOS release numbers.
  - Increment `CURRENT_PROJECT_VERSION` in `ios/project.yml` on each TestFlight or App Store upload using `scripts/bump-version.py --target ios`.

## Consequences

- Version and build updates flow through one deterministic tool (`scripts/bump-version.py`), preventing drift between `project.yml` and `TokenTakenCLI/main.swift` and keeping build numbers monotonic across Stable and prerelease tracks.
- `scripts/release.sh --check-only` catches malformed versions, missing bilingual changelog sections, tag regressions, and uncommitted changes before code signing and notarization, while keeping escape hatches (`TOKEN_TAKEN_RELEASE_NOTES`, `TOKEN_TAKEN_ALLOW_DIRTY=1`) explicit.
- Symmetric GitHub `prerelease` filtering prevents mis-tagged GitHub Releases from leaking into Stable or disappearing inconsistently across Preview/Beta clients.
- Independent iOS versioning lets macOS and iOS ship on their own schedules while staying decoupled behind the versioned `mobile/v1` report contract.
- Release packaging now requires an up-to-date `CHANGELOG.md` entry and a clean tree by default, adding minor upfront discipline in exchange for fewer broken releases.
