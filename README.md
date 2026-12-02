English | [简体中文](README.zh-CN.md)

# Token Taken

A small, calm macOS app for tracking AI coding-agent token usage—with native Liquid Glass, a menu bar extra, a CLI, and a display-only iPhone companion.

## Why

Before building Token Taken, I tried several other usage trackers, only to run into the same small frustrations: numbers that never quite felt right, interfaces that got in the way, and no clean way to share a summary without taking and cropping screenshots by hand. After enough of that friction, I decided to build the small, well-crafted macOS app I actually wanted to open each day. Something quiet to glance at, faithful to native macOS, with shareable summary cards built right in.

## What it does

- **Native macOS dashboard & menu bar** — Day, week (Monday start), month, year, and all-time totals broken down by harness and model across Liquid Glass, Field, and Cosmos themes with selectable live App Icons (Liquid Glass, Field, Cosmos, or Match theme), plus a minimal menu bar extra for today's total.
- **Broad agent coverage** — Collects locally from Claude Code, Codex, Zcode, OpenCode, Kimi Code, Gemini CLI, pi, oh-my-pi, Factory Droid, Grok, Devin, Antigravity, MiniMax Code, DeepSeek Harness, DeepSeek CLI, and fx, with opt-in Cursor account collection.
- **Built-in share cards** — Renders PNG cards (copy, save, or share) scoped to your overall usage, a single harness, or a single model, with optional composition, rank, and cost estimates.
- **Multi-Mac & iPhone companion** — Opt-in sync merges usage across Macs via either iCloud Drive (same Apple ID) or S3-compatible object storage (Cloudflare R2, Aliyun OSS, Tencent COS, Backblaze B2, or custom S3—mutually exclusive with iCloud Drive) and feeds the display-only iOS 26 companion app (`TokenTakenMobile`, with its own shareable Liquid Glass card) via iCloud or `ttsync1:` Sync Key / QR code pairing across different Apple IDs.
- **`token-taken` CLI** — Reads the same local store and synced snapshots for machine-readable JSON summaries and JSON/CSV exports.

## Privacy

- **Local and read-only** — Agent logs and local databases are read locally without modification. Token Taken collects no telemetry.
- **Opt-in, aggregate-only sync** — Multi-Mac sync (iCloud Drive or S3-compatible object storage) and the iPhone companion report are off by default. Synced data contains only aggregate usage metadata—no prompts, responses, file paths, project names, or credentials. S3 credentials stay local (`0600` `s3-sync.json` on macOS, Keychain on iOS) and are never synced.
- **Estimated costs** — Cost figures are read-time estimates from a bundled price table, never provider bills.

See [PRIVACY.md](PRIVACY.md) for the full privacy policy.

## Download

Download the latest macOS DMG from [GitHub Releases](https://github.com/elijah7x/token-taken/releases). Releases are Developer ID signed and Apple notarized, and require an Apple silicon Mac running macOS 26 or later.

## Building from source

Requires an Apple silicon Mac on macOS 26 or later, Xcode, and [XcodeGen](https://github.com/yonaskolb/XcodeGen). The iPhone companion lives in `ios/`. Architecture and design notes are in [`docs/`](docs/).

```bash
brew install xcodegen
./scripts/fetch-engine.sh
xcodegen generate
open TokenTaken.xcodeproj
```

## License

[MIT](LICENSE). Copyright (c) 2026 elijah7x.
