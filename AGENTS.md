# AGENTS.md: Token Taken agent workflow

## Source and public safety

- Treat the repository as public. Keep personal absolute paths, machine details, credentials, private reports, and raw usage data out of Git.
- Write repository documentation in English, except `README.zh-CN.md`. Localize app strings in English and Simplified Chinese with a String Catalog.
- Keep maintained source, release assets, contracts, and durable decisions in Git. Keep process artifacts outside the source tree; `.gitignore` is not an artifact filing system.
- `docs/product.md`, `docs/architecture.md`, `docs/decisions/`, and `docs/contracts/` record the engineering source of truth. Update the relevant contract when behavior changes and record consequential choices in an ADR.

## Worktrees

- Keep one long-lived checkout on `main`. Do not code in that checkout after the initial bootstrap; every coding task needs its own worktree.
- Create each task worktree under `token-taken-worktrees/<task>` in the artifact root, based on `main` or an explicitly agreed base.
- Keep unfinished work. Do not delete or reset another task's worktree. Ask before discarding a completed worktree.
- Generate the Xcode project from `project.yml` with XcodeGen. Do not hand-edit generated project files.

## Artifact root

- Resolve the physical Git common-dir to find the long-lived checkout. The checkout's parent is the default artifact root. Never derive shared storage from a task worktree's parent.
- `TOKEN_TAKEN_ARTIFACTS_ROOT` may override the artifact root with an absolute path outside the source tree.
- Use these folders in the artifact root:
  - `design-archive/`: design explorations, rejected candidates, and selection evidence.
  - `promo/`: promotional media and its source projects.
  - `private-artifacts/`: private reports, captures, reconciliation evidence, and release evidence. Keep raw usage samples in `private-artifacts/samples/`.
  - `local-packages/`: locally built packages.
  - `fork/`: read-only upstream reference clones. Do not modify, build, install dependencies for, or push them.
  - `token-taken-worktrees/`: task worktrees.
- Raw samples stay outside Git. Commit only synthetic or sanitized fixtures that contain no personal data or machine details.

## Project boundaries

- `TokenTakenKit` contains shared models, store, sync, and contracts. It depends on nothing in the app target.
- `TokenTaken` contains the main window and menu bar extra. `TokenTakenCLI` builds the `token-taken` tool. Both depend on `TokenTakenKit`; the CLI never depends on app UI.
- `Packages/AppUpdateKit` is a synced local Swift package providing macOS update checking, feed/release-notes parsing, bundle installation, and release CLI tooling (linked only by `TokenTaken` and `TokenTakenKitTests`, never `TokenTakenKit` or `TokenTakenCLI`). Do not edit files inside `Packages/AppUpdateKit/` in place; see `Packages/AppUpdateKit/README.md`.
- `ios/` holds the TokenTakenMobile iOS app, generated from `ios/project.yml`. It is display-only, reads the mobile report, and shares only `Shared/` with `TokenTakenKit`.
- Use native SwiftUI Liquid Glass APIs on macOS 26 and later. Do not substitute web or CSS imitations.
- Pin the `tokscale` usage engine in `engine/engine.lock.json` (single source of truth for version and checksum), keep its adapter thin, and use native Swift collectors where required by `docs/decisions/0003-usage-engine.md` and `docs/decisions/0005-collection-granularity.md`; do not claim accuracy or coverage beyond what reconciliation has verified.
- Read agent logs read-only. Sync is opt-in, aggregate-only, and contains no prompts, responses, paths, project names, credentials, or cost. Costs are estimates from a versioned price table.

## Build and test

- Prepare and generate the Xcode project: `./scripts/fetch-engine.sh && xcodegen generate` (see `README.md`).
- Run unit tests and CLI smoke checks: `xcodebuild test -project TokenTaken.xcodeproj -scheme TokenTaken` (`TokenTakenKitTests`), and `./scripts/cli-smoke.sh <path-to-token-taken>`.
- Manage version/build bumps with `scripts/bump-version.py` (configured by `update-kit.json`) and run release preflight checks with `scripts/release.sh --check-only`; generic versioning, channel, feed, and updater rules live in `Packages/AppUpdateKit/README.md` (with iOS versioning and synchronized targets in `docs/decisions/0028-versioning-and-release-guards.md`).
- **Version stepping (shared by all Hushwood products)**:
  - Last number (`patch`): the default. Step it once each time code changes land on `main` (`python3 scripts/bump-version.py patch`), including fixes, small features and polish. Docs, CI and script-only changes do not step it.
  - Middle number (`minor`): enough changes have accumulated, or there is a clearly visible feature or large change. First number (`major`): the framework or look is substantially reworked, or a flagship feature lands. The maintainer decides both; agents may suggest them but never step them on their own.
  - A release ships the version already on `main`, and a released version is never reused. **Never release with only a higher build**: the build rises with each version step, and a build-only bump is reserved for repackaging the same unreleased version with unchanged code after packaging or notarization failed, or for the next prerelease of the same target version.
