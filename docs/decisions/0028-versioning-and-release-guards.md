# ADR-0028: Versioning policy and release guards

## Status

Partially superseded by [Packages/AppUpdateKit/README.md](../../Packages/AppUpdateKit/README.md) (Accepted 2026-12-07; generic versioning, channel, and release-guard rules superseded 2026-12-07)

## Date

2026-12-07

## Context

- [ADR-0013](0013-automatic-updates.md), [ADR-0026](0026-update-channels.md), and [ADR-0027](0027-flat-settings-trays-and-bilingual-changelog.md) defined the update feed schema, cumulative channel ordering (`Beta` / `Preview` / `Stable`), and the bilingual `CHANGELOG.md` format.
- Generic versioning, channel semantics, feed schemas, and release-guard CLI rules are now shared across apps in [Packages/AppUpdateKit/README.md](../../Packages/AppUpdateKit/README.md) (`Packages/AppUpdateKit/CLI/update_kit.py`, configured via `update-kit.json`).
- This ADR remains the repository-specific record for Token Taken's prerelease usage, synchronized macOS/CLI targets, `scripts/release.sh` release preflight checks, and independent iOS companion versioning (`TokenTakenMobile` in `ios/project.yml`).

## Decision

- **Superseded generic rules ([Packages/AppUpdateKit/README.md](../../Packages/AppUpdateKit/README.md)):**
  - Strict 3-part SemVer core (`X.Y.Z`) and `-preview.N` / `-beta.N` release formatting, monotonic positive integer `CURRENT_PROJECT_VERSION` progression across branches/tags, `<APP>_RELEASE_VERSION == $(MARKETING_VERSION)` preservation, single-bundle-ID cumulative channels, symmetric GitHub `prerelease` flag enforcement, `flat-v1` Stable `updates.json` generation, and bilingual `CHANGELOG.md` validation are now governed by [Packages/AppUpdateKit/README.md](../../Packages/AppUpdateKit/README.md).
  - `scripts/bump-version.py`, `scripts/build-changelog.py`, and `scripts/make-update-feed.py` are thin wrappers delegating to `Packages/AppUpdateKit/CLI/update_kit.py` using `update-kit.json`.
- **Version stepping and prerelease usage:**
  - Superseded 2026-12-22: the Major/Minor/Patch criteria are now the same for every Hushwood product and live in [Packages/AppUpdateKit/README.md](../../Packages/AppUpdateKit/README.md) section 2.5. In short, every merge of code into `main` steps the patch number, the maintainer decides minor and major steps, and a release never raises only the build.
  - **Prereleases (`X.Y.Z-beta.N` and `X.Y.Z-preview.N`, `N >= 1` without leading zeros):** Use before promoting to Stable `X.Y.Z` when changes touch collector rewrites, database schema migrations, sync protocol, or the in-app updater. Prereleases publish exclusively via GitHub Releases with `--prerelease` and never generate `updates.json`.
- **Synchronized Token Taken targets (`update-kit.json` and `scripts/bump-version.py`):**
  - Default target (`macos`) updates `project.yml` (`MARKETING_VERSION`, `CURRENT_PROJECT_VERSION`, enforcing `TOKEN_TAKEN_RELEASE_VERSION == "$(MARKETING_VERSION)"`) and `TokenTakenCLI/main.swift` (`CLI.version`) together.
  - `--target ios` updates `ios/project.yml` without macOS CLI synchronization or `v*` Git tag checks.
- **Repository release gates (`scripts/release.sh`):**
  - `scripts/release.sh` (including `scripts/release.sh --check-only` and upfront validation for `all` / `all --no-wait`) enforces clean Git working tree (`TOKEN_TAKEN_ALLOW_DIRTY=1` override), CLI version match, bilingual changelog check (`TOKEN_TAKEN_RELEASE_NOTES` override), `v*` Git tag monotonicity (excluding same-version tags on `HEAD`), and bundled price-snapshot freshness (`scripts/update-prices.py --check`) before building or submitting.
- **Independent iOS companion versioning (`ios/project.yml`):**
  - Version `TokenTakenMobile` in `ios/project.yml` independently from macOS using the same stepping rules (starting at `0.1.0` pre-App-Store) rather than coupling iOS versions to macOS release numbers.
  - Increment `CURRENT_PROJECT_VERSION` in `ios/project.yml` on each TestFlight or App Store upload using `scripts/bump-version.py --target ios`.

## Consequences

- Generic versioning, channel, feed, and changelog rules have one canonical specification and implementation in `Packages/AppUpdateKit` rather than duplicated project-local copies.
- Token Taken retains its prerelease criteria, synchronized `project.yml` + `TokenTakenCLI/main.swift` target mapping, `scripts/release.sh --check-only` preflight checks, and independent iOS companion versioning (`ios/project.yml`).
