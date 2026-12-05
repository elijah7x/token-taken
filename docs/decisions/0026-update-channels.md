# ADR-0026: Update channels (Stable, Preview, Beta)

## Status

Accepted (amends [ADR-0013](0013-automatic-updates.md))

## Date

2026-12-05

## Context

- [ADR-0013](0013-automatic-updates.md) introduced Token Taken's custom automatic updater targeting a single release stream: `updates.json` (schema v1) with fallback to non-prerelease GitHub Releases (`per_page=10`), comparing strictly numeric `(version, build)` tuples.
- As Token Taken's feature cadence grows (new collectors, sync transports, UI updates), users need a way to opt into earlier builds for testing and feedback without forcing pre-release changes onto every installation.
- Publishing separate app bundles per channel (e.g. `Token Taken Beta.app` with a distinct bundle identifier) would split local SQLite databases, `UserDefaults`, Login Items, CLI symlinks, and iCloud/S3 device identities, creating unnecessary friction for users who simply want earlier updates in place.
- Meanwhile, Apple's `CFBundleShortVersionString` convention and `token-taken` CLI version checks expect a dotted-numeric marketing version (`X.Y.Z`), so carrying SemVer prerelease suffixes requires an explicit metadata contract alongside `CFBundleShortVersionString`.

## Decision

- **Three cumulative in-place channels on one bundle:**
  - Support three user-selectable update channels (`UpdateChannel`) on the single `io.github.elijah7x.TokenTaken` bundle identifier and shared local store (`~/Library/Application Support/Token Taken/`):
    - **Stable** (`stable`, default): receives Stable releases only (`X.Y.Z`).
    - **Preview** (`preview`): receives Preview and Stable releases (`X.Y.Z-preview.N`, `X.Y.Z`).
    - **Beta** (`beta`): receives Beta, Preview, and Stable releases (`X.Y.Z-beta.N`, `X.Y.Z-preview.N`, `X.Y.Z`).
  - Channel eligibility is cumulative so a user on **Beta** or **Preview** automatically converges onto the corresponding **Preview** or **Stable** release once it ships, without getting stranded on an older prerelease track.
- **SemVer prerelease versioning with `TokenTakenReleaseVersion`:**
  - Release versions follow three forms built from the numeric marketing version `X.Y.Z`:
    - Stable: `X.Y.Z`
    - Preview: `X.Y.Z-preview.N` (`N >= 1`, integer without leading zeros)
    - Beta: `X.Y.Z-beta.N` (`N >= 1`, integer without leading zeros)
  - `project.yml` defines `TOKEN_TAKEN_RELEASE_VERSION: "$(MARKETING_VERSION)"` and `TokenTaken/Info.plist` records `<key>TokenTakenReleaseVersion</key>` with `$(TOKEN_TAKEN_RELEASE_VERSION)` alongside numeric `CFBundleShortVersionString` (`$(MARKETING_VERSION)`) and `CFBundleVersion` (`$(CURRENT_PROJECT_VERSION)`). Older bundles without `TokenTakenReleaseVersion` fall back to `CFBundleShortVersionString` (treated as Stable).
  - `AppVersion` compares versions using SemVer prerelease precedence followed by numeric build number (`CFBundleVersion`): for the same numeric core `X.Y.Z`, `X.Y.Z-beta.N < X.Y.Z-preview.N < X.Y.Z`, with numeric comparison on `N` (`beta.2 < beta.10`).
- **Strict progression, no automatic downgrades, and inline Settings guidance:**
  - `UpdateFeedSelection` and `AppUpdater` enforce strictly newer `(version, build)` progression; automatic downgrades and rollbacks remain prohibited.
  - When a user running a prerelease build (for example, `0.6.0-beta.1` or `0.6.0-preview.1`) switches to a narrower channel (such as **Stable** or **Preview**), the app stays on the running build until a strictly newer build eligible for the chosen channel ships (for example, `0.6.0` on **Stable**, or `0.6.0-preview.1` on **Preview**).
  - **Settings › About** renders inline guidance whenever the running build is outside the selected channel so users know no downgrade will happen and that updates will resume when a newer build reaches their selected channel.
- **Stable-only static `updates.json` + GitHub Releases (`per_page=50`) with non-stable fallback safety:**
  - `https://elijah.ac.cn/token-taken/updates.json` (schema v1) remains strictly **Stable-only**. `scripts/make-update-feed.py` keeps strict dotted-numeric validation rejecting prerelease suffixes on `--version`.
  - GitHub Releases (`https://api.github.com/repos/elijah7x/token-taken/releases?per_page=50`) serves both Stable releases (`prerelease == false`) and Preview/Beta releases published as GitHub Prereleases (`prerelease == true`), using DMG asset names `TokenTaken-<releaseVersion>-<build>.dmg` and requiring a valid 64-hex SHA-256 digest. Increasing `per_page` from `10` to `50` prevents frequent Beta and Preview builds from pushing the latest Stable or Preview release off the first page.
  - **Non-stable fallback safety:** Static `updates.json` entries with prerelease suffixes and GitHub Releases whose `prerelease` flag conflicts with the parsed version channel are ignored. When checking on **Preview** or **Beta**, if the GitHub Releases request fails while only Stable `updates.json` succeeds, the checker does not falsely declare the channel up to date without an answer from the prerelease source; conflicting SHA-256 checksums for the same version across sources continue to be rejected.
- **Channel-switch cancellation and immediate user-initiated check:**
  - Explicitly changing **Update channel** in **Settings › About** immediately cancels any in-progress update download/verification and clears any already-staged ready update whose version is not eligible for the newly selected channel, preventing an unwanted prerelease build from being silently installed on idle or quit.
  - Switching channels in **Settings › About** triggers an immediate update check as an explicit user action. When **Keep Token Taken up to date automatically** is off, that check reports availability without auto-downloading.
- **Privacy invariance:**
  - The chosen `UpdateChannel` is stored strictly locally in `UserDefaults` (defaulting to `stable`), is never synced across devices, and is never transmitted in `User-Agent`, query parameters, or any other HTTP header.
  - All channels query the same allowlisted endpoints (`elijah.ac.cn/token-taken/updates.json` and `api.github.com/repos/elijah7x/token-taken/releases?per_page=50`) and download DMGs only over `https` from the existing allowlisted hosts (`elijah.ac.cn`, `github.com`, `objects.githubusercontent.com`, `release-assets.githubusercontent.com`) using only standard HTTP headers plus `User-Agent: TokenTaken/<version>`.
- **Release packaging support (`scripts/release.sh`):**
  - `scripts/release.sh` accepts an optional `TOKEN_TAKEN_RELEASE_VERSION=<ver>` environment override (defaulting to `project.yml`'s `TOKEN_TAKEN_RELEASE_VERSION` or `MARKETING_VERSION`), validates `version` (dotted numeric), `build_number` (positive digits), and `release_version` (`<version>`, `<version>-preview.<N>`, or `<version>-beta.<N>` with `N >= 1` and no leading zero), keeps `TokenTakenCLI/main.swift`'s version aligned with numeric `MARKETING_VERSION`, names the release directory and DMG `<release_version>-<build_number>`, passes `TOKEN_TAKEN_RELEASE_VERSION` to `xcodebuild`, and verifies `CFBundleShortVersionString`, `TokenTakenReleaseVersion`, and `CFBundleVersion` in the built `Info.plist` via `/usr/libexec/PlistBuddy`.
  - After notarization and stapling, `scripts/release.sh` runs `scripts/make-update-feed.py` only when `channel == "stable"`. For `preview` and `beta`, it skips `updates.json` and prints a note that `updates.json` is Stable-only, the channel, the recommended GitHub prerelease tag `v<release_version>`, a reminder to publish with `--prerelease`, and the stapled DMG's SHA-256 (`shasum -a 256`).

## Consequences

- Users can opt into **Preview** or **Beta** releases in place from **Settings › About** while keeping their local database, preferences, CLI symlink, and sync identity intact, and switch back to **Stable** safely without destructive rollbacks or stranded builds.
- Stable-only `updates.json` (schema v1) remains backwards-compatible with existing shipped releases (v0.2.0–v0.5.0) that only understand dotted-numeric versions.
- [docs/contracts/privacy.md](../contracts/privacy.md) and [PRIVACY.md](../../PRIVACY.md) are updated to reflect `per_page=50`, the local-only `Update channel` preference, Preview/Beta GitHub Prereleases, and immediate user-initiated checks on explicit channel switches.
- Release maintainers publish Stable DMGs to both `updates.json` and GitHub Releases, and Preview/Beta DMGs exclusively as GitHub Prereleases tagged `v<release_version>` with `--prerelease`.

## Alternatives rejected

- **Separate bundle identifiers and side-by-side apps (`Token Taken Beta.app`):** Rejected because duplicating bundle IDs splits the local SQLite database, sync device UUID, Login Items, and `token-taken` CLI symlink, adding high operational complexity for a single-user desktop utility.
- **Multi-channel `updates.json` schema v2:** Rejected because Preview and Beta releases already ship naturally as GitHub Prereleases with automatic SHA-256 asset digests, keeping the static mirror simple and 100% backwards-compatible with existing v1 clients.
- **Automatic downgrade when switching to a narrower channel:** Rejected because rolling back across SQLite schema or preference migrations risks data loss and breaks the strict forward-progression security invariant established in [ADR-0013](0013-automatic-updates.md).
