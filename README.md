<img src="docs/icon.png" width="96" alt="Token Taken icon">

# Token Taken

**English** · [简体中文](README.zh-CN.md)

**Website and download: [elijah.ac.cn/tt](https://elijah.ac.cn/tt) · [GitHub Releases](https://github.com/elijah7x/token-taken/releases)**

A styled Token dashboard to review and share your spend—a native macOS app with Liquid Glass, a menu bar extra, a CLI, and a display-only iPhone companion.

![Token Taken - Native macOS token usage dashboard with Liquid Glass, Field theme, and built-in share cards](docs/assets/token-taken-hero.png)

## Why

Before building Token Taken, I tried several other usage trackers, only to run into the same small frustrations: numbers that never quite felt right, interfaces that got in the way, and no clean way to share a summary without taking and cropping screenshots by hand. After enough of that friction, I decided to build the small, well-crafted macOS app I actually wanted to open each day. Something quiet to glance at, faithful to native macOS, with shareable summary cards built right in.

## What it does

- **Native macOS dashboard, views & menu bar** — Day, week (Monday start), month, year, and all-time totals broken down by harness, model, and device. **Liquid Glass** pairs two interactive views—the **Confluence** ribbon reservoir and the **Lens** daily/hourly magnifier with a floating slice callout—alongside the hand-drawn **Field** botanical farm treemap and a minimal menu bar extra for today's total.

- **20 supported harnesses** — Collects locally from 19 coding tools (Claude Code, Codex, Zcode, OpenCode, Kimi Code, Gemini CLI, pi, oh-my-pi, Factory Droid, Grok, Devin, Antigravity, MiniMax Code, DeepSeek Harness, CodeWhale, Command Code, Copilot, Tivano Code, and fx) plus Grok Build desktop account usage (formerly Cursor), collected automatically when signed in, while folding Tivano's one-shot local helper runs (Codex, Claude Code, and pi) into their respective harnesses without double counting.

- **Built-in 3:4 & 4:3 share cards** — Renders portrait (`3:4`) and landscape (`4:3`) PNG summary cards (copy, save, or share) scoped to overall usage, a single harness, or a single model, with `Top 3`, `Composition`, or `None` detail options, optional rank and cost estimates, and 180+ curated bilingual notes matched to your usage shape.

- **Unified multi-Mac sync & iPhone companion** — Opt-in sync merges usage across Macs via either iCloud Drive (same Apple ID) or S3-compatible object storage (Cloudflare R2, Aliyun OSS, Tencent COS, Backblaze B2, or custom S3—mutually exclusive with iCloud Drive) and automatically publishes aggregate reports for the display-only iOS 26 companion (`TokenTakenMobile`), supporting iCloud or cross-Apple-ID `ttsync1:` Sync Key and QR code pairing.

- **`token-taken` CLI** — Reads the same local store and active iCloud/S3 synced snapshots for machine-readable JSON summaries and JSON/CSV exports without launching the app UI.

- **Signed & notarized built-in updates** — Developer ID–signed and Apple-notarized background updates across **Stable**, **Preview**, and **Beta** channels, with verified downloads and inline bilingual What's New notes in Settings › About.

## Privacy

- **Local and read-only** — Agent logs and local databases are read locally without modification. Token Taken collects no telemetry.

- **Opt-in, aggregate-only sync** — Sync (iCloud Drive or S3-compatible object storage, with automatic iPhone companion report publishing while active) is off by default. Synced data contains only aggregate usage metadata—no prompts, responses, file paths, project names, or credentials. S3 credentials stay local (`0600` `s3-sync.json` on macOS, Keychain on iOS) and are never synced.

- **Estimated costs** — Cost figures are read-time estimates from a bundled price table, never provider bills.

See [PRIVACY.md](PRIVACY.md) for the full privacy policy.

## Download

Download the latest macOS DMG from [elijah.ac.cn/tt](https://elijah.ac.cn/tt) or [GitHub Releases](https://github.com/elijah7x/token-taken/releases). Releases are Developer ID signed and Apple notarized, and require an Apple silicon Mac running macOS 26 or later.

## Building from source

Requires an Apple silicon Mac on macOS 26 or later, Xcode, and [XcodeGen](https://github.com/yonaskolb/XcodeGen). The iPhone companion lives in `ios/`. Architecture and design notes are in [`docs/`](docs/).

```bash
brew install xcodegen
./scripts/fetch-engine.sh
xcodegen generate
open TokenTaken.xcodeproj
```

## License

[MITNC-1.0](LICENSE) ([https://github.com/the-shop/mitnc](https://github.com/the-shop/mitnc)). Third-party notices are in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). Copyright (c) 2026 elijah7x.
