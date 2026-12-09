# Changelog

All notable changes to Token Taken will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

Starting with `0.6.0`, each release provides concise, restrained, user-facing notes in both `### English` and `### 简体中文` using the fixed categories `New features` / `Refinements` / `Bug fixes` (`新功能` / `优化改进` / `问题修复`). Empty categories and internal implementation details are omitted.

## [Unreleased]

## [0.6.2] - 2026-12-09

### English

#### Refinements

- Settings now adopts a calmer, more compact reading scale across the sidebar, section headers, rows, visual picker tiles, and the About header, with cleaner divider-free trays and quiet secondary ink for healthy harness and sync states.
- The menu bar popover now opens immediately without stealing focus from your active app, and closing the main window releases its interface resources so background menu-bar sessions stay quiet at idle.
- Detail popovers across the dashboard, breakdown list, and Settings stay anchored cleanly to their triggers and dismiss on Escape or clicking outside.
- Launching the app and browsing Settings stay responsive while local usage history, harness detection, command-line tool status, and release notes load in the background.
- Beta and Preview builds default to their own update channel on a fresh setup, update status messages in Settings › About are clearer while verification is still finalizing, and downloads try backup mirrors in order with stricter cross-source verification.

#### Bug fixes

- Turning off automatic updates in Settings › About immediately stops already-downloaded updates from installing on quit or during idle time.
- Timed-out or cancelled usage scans now stop their entire background worker process group and guard against unexpectedly large output files.
- Remote sync retries interrupted by Mac sleep now resume cleanly after waking up, and turning off Sync to iPhone right after launch reliably removes the published mobile report.

### 简体中文

#### 优化改进

- 设置界面现采用更克制、紧凑的阅读字号比例，覆盖侧栏、分组标题、设置行、视觉选择磁贴与「关于」页头；同时去掉托盘内多余横线，并将正常的工具健康与同步状态统一调整为平静的次要文字色。
- 菜单栏弹窗点击即开且不抢占当前应用焦点；关闭主窗口后会彻底释放界面资源，常驻菜单栏空闲时保持更低占用。
- 概览、明细列表与设置中的详情浮层改为稳定锚定到触发控件，不再随视图刷新漂移，按 Esc 或点击外部即可收起。
- 启动应用与浏览设置页时不再因读取本地记录、扫描工具目录、检查命令行状态或读取更新日志而阻塞界面响应。
- 全新安装测试版或预览版时更新通道会自动匹配当前版本，下载更新会在单一地址失败后按顺序尝试备用地址并在安装前执行更严格的一致性校验。

#### 问题修复

- 在「设置 › 关于」中关闭自动更新后，已下载完成的更新不会再于退出应用或空闲时自动安装。
- 采集引擎超时或取消时会一并清理其派生的后台子进程，并拦截异常超大的输出文件。
- 因 Mac 休眠而中止的远程同步重试会在唤醒后自动恢复；刚启动时关闭「同步至 iPhone」也能可靠清理已发布的手机端报告。

## [0.6.2-beta.1] - 2026-12-07

### English

#### Refinements

- Beta and Preview builds now default to their own update channel on a fresh setup, and update status messages in Settings › About are clearer while a new release is still finalizing its download verification.
- Updates now automatically try backup download mirrors in order when a download source fails, with stricter verification across sources before staging an install.

#### Bug fixes

- Turning off automatic updates in Settings › About now immediately stops already-downloaded updates from installing on quit or during idle time.

### 简体中文

#### 优化改进

- 全新安装测试版或预览版时，更新通道会自动匹配当前安装版本；新版本尚在生成下载校验信息时，「设置 › 关于」也会给出更清晰的状态提示。
- 下载更新在单一地址失败后会按顺序自动尝试备用地址，并在准备安装前对多来源信息执行更严格的一致性校验。

#### 问题修复

- 在「设置 › 关于」中关闭自动更新后，已下载完成的更新不会再于退出应用或空闲时自动安装。

## [0.6.1] - 2026-12-06

### English

#### Refinements

- Settings uses a more comfortable reading scale and flat pale-gray trays, making labels, controls, and grouped rows easier to scan.
- Liquid Glass View pickers now use flat monochrome thumbnails matched to the App Icon tile size for a calmer appearance.
- Release notes in Settings › About now follow the app language in English or Simplified Chinese, separating incoming updates, dismissible post-update notices, and an expandable What's New section for the installed version.
- Refreshes finish faster as local numbers appear before remote sync completes and Sync to iPhone publishing runs in the background. Unchanged Antigravity conversations and S3 sync files are reused across refreshes instead of being re-read.

### 简体中文

#### 优化改进

- 设置界面采用更舒展的阅读比例与平铺浅灰托盘，标签、控件与分组行的层次更清晰。
- 液态玻璃的「视图」选项改用扁平单色缩略图，并与应用图标选项尺寸统一，界面更克制。
- 「设置 › 关于」中的更新日志现按应用语言显示中英文版本，并将新版本说明、可关闭的更新后提示以及当前版本的「更新内容」清晰分离。
- 刷新响应更快，本地数据会在远程同步完成前先行呈现，「同步至 iPhone」也在后台独立发布。未变动的 Antigravity 对话记录与 S3 同步文件会在刷新间直接复用，无需重复读取。

## [0.6.0] - 2026-12-06

### English

#### New features

- Stable, Preview, and Beta update channels in Settings › About let you try earlier releases in place while keeping your local history and sync setup. Switching back to a more stable channel stays on your current build until a newer eligible release arrives.

#### Refinements

- Calm relative sync times replace amber Stale warnings across the macOS sidebar, sync settings, and iPhone coverage list. Older synced Macs stay visible without raising alarms, and minor partial-sync gaps explain themselves on click.
- The default app icon wears a new azure glaze tuned separately for small and large sizes, while the in-app App Icon switcher and menu bar icon remain unchanged.
- The Cosmos theme has been retired, and existing Cosmos setups switch automatically to Liquid Glass with their saved Light or Dark appearance restored.

#### Bug fixes

- Manual update checks now bypass stale caches and wait briefly when a newly published release's checksum is still pending instead of reporting up to date too early.

### 简体中文

#### 新功能

- 「设置 › 关于」现提供稳定版、预览版与测试版更新通道，可在保留本地记录与同步配置的前提下原地体验早期版本。切回更稳定通道时不会降级，待该通道有更新版本发布后再平滑升级。

#### 优化改进

- macOS 侧栏、同步设置与 iPhone 覆盖列表改以平静的相对同步时间呈现设备状态，不再显示琥珀色「过期」警告。较久未同步的 Mac 仍会清晰保留，轻度不完整同步可在点击后查看原因。
- 默认应用图标焕新为晴空釉色，针对小尺寸与大尺寸分别调校，应用内图标切换与菜单栏图标保持不变。
- 宇宙主题现已下线，此前使用该主题的配置会自动切换至液态玻璃，并恢复原本保存的浅色或深色外观。

#### 问题修复

- 手动检查更新现会绕过过期缓存，并在新版本校验信息尚未就绪时短暂重试，避免过早提示已是最新。

## [0.5.0] - 2026-12-02

### Added

- Added opt-in S3-compatible object storage as a mutually exclusive alternative to iCloud Drive for multi-Mac sync and **Sync to iPhone** report publishing, reusing the `v1/devices/<deviceId>/` single-writer layout, SHA-256 verification, payload-before-manifest write ordering, unchanged-upload skipping only after verifying the remote object's SHA-256, tombstone refusal on non-404 read failures, and clock-skew `Date` header retry via AWS SigV4 over HTTPS ([ADR-0022](docs/decisions/0022-s3-sync-and-mobile-pairing.md)).
- Added S3 provider presets for Cloudflare R2, Aliyun OSS, Tencent COS, Backblaze B2, and custom S3 endpoints, with local `0600` credential storage in Application Support (`s3-sync.json`, never synced).
- Added `ttsync1:` Sync Key and QR code pairing on macOS, plus QR code scanning and **Paste Sync Key** pairing in `TokenTakenMobile` (storing credentials in the iOS Keychain and probing `mobile/v1/` strictly read-only during pairing) to read `mobile/v1/report-<deviceId>.json` directly from S3 over HTTPS without requiring the same Apple ID or an iCloud container.
- Added an **App icon** selector in **Settings › Appearance** (**Match theme**, **Liquid Glass**, **Field**, **Cosmos**) that updates the live Dock/application icon via `NSApp.applicationIconImage` without modifying the signed app bundle ([ADR-0021](docs/decisions/0021-settings-cards-app-icon-and-partial-data.md)).
- Added native Grok Build 2.x (`$GROK_HOME/agent-host/sessions/**/usage.json`) session collection in `GrokCollector` following the upstream Cursor CLI + Grok CLI unification, alongside `[...]` parameter stripping and reviewed Cursor/Grok aliases in `PriceTable` (`alias-v4`, [ADR-0014](docs/decisions/0014-native-grok.md)).
- Added dedicated vector icons for Gemini CLI (`gemini`), Factory Droid (`factory`), and `fx`, completing icon coverage across all 17 built-in harnesses.

### Changed

- Aligned Settings with the Tivano family layout: replaced sidebar row icons and the redundant sidebar heading with a sculpted swallowtail back row aligned with the right pane, removed section subtitles in favor of 15pt semibold section headers, and grouped Settings rows into subtly shadowed cards with hairline dividers ([ADR-0021](docs/decisions/0021-settings-cards-app-icon-and-partial-data.md)).
- Softened **Partial** indicators from warning badges to calm informational labels across the tray, menu bar, Settings › Sync, Lens, and iOS companion app, with clickable `DataHoverPopover` explanations backed by structured `RemoteDeviceStatus.PartialReason` flags.
- Expanded the dashboard breakdown downward inside a single page scroll with a pinned dimension bar so expanding **Show all** keeps the hero visualization at a stable height, and extended the clickable cache detail popover to harness rows (showing harness-level cache hit rate and input split alongside model cache details).

## [0.4.0] - 2026-11-28

### Changed

- Reworked share cards into achievement-led posters with safer theme framing, explicit public-reference rank context, token-story footnotes and two-line share evidence.
- Moved share-sheet aggregation and Cosmos snapshot rendering off the main actor, with generation checks preventing stale previews or exports.
- All themes now use 4:3 landscape and 3:4 portrait share cards, and the square share option has been removed.
- Simplified the main window around a short total, cost and device notices, with exact values in on-demand popovers and a single-column breakdown with Show all / Show less controls.
- Replaced Lens's persistent three-column card with a flat time chart and whole-period composition strip. Hover or pin a slice for details without filtering the full-period summary; Confluence and Lens now share the same exact-value data cards.
- Improved chart readability with clearer axes, small-segment rendering and explicit missing-coverage and hourly model-limit states.
- Simplified Settings into flat sections with consistent 28pt controls and no nested cards, and removed duplicate source, sync, version and release-note presentation.
- Refined Field with an unframed landscape, single-line wooden plot signs, quieter scenery, a flat composition strip and appearance-specific paper palettes.
- Added Claude, Codex, Zcode, Pi, Kimi (light and dark), Devin, Antigravity, Cursor, MiniMax Code, DeepSeek, oh-my-pi, Grok and OpenCode family icons to harness rows. Gemini, Factory, FX and other sources without a mapped asset keep their monogram badges.
- Upgraded the bundled `tokscale` collection engine from 4.21.0 to 4.23.1 and moved Gemini CLI to a native Swift collector (`GeminiCollector`) with hourly reasoning support ([ADR-0020](docs/decisions/0020-native-gemini-and-engine-4-23-1.md)).

### Fixed

- Lens hover cards now track every bucket during continuous sweeps without the transient overlay capturing the pointer; pin a slice to interact with its composition details.
- Dock, Finder, and Launchpad now keep the bundled default app icon in every theme. A one-time migration removes only recognized legacy theme icons while preserving other custom Finder icons, preventing icon flipping and signature pollution.
- Hover previews open immediately on entry, close shortly after leaving, and remain open when the pointer returns to their trigger. Escape releases a pinned Lens selection without dismissing the main window.
- The breakdown's remaining-item summary follows the selected app language, including list separators and ellipsis.
- A usage cache created by an early schema-7 build lacked the `hourly_history_epochs` table, so every collection on that Mac failed with "no such table" and its usage stopped syncing. The cache schema is now version 8, which creates the missing table in place and keeps existing usage.
- Eliminated OpenCode `claude-agent` double counting via `tokscale` 4.23.1 (`#1597`) and included OpenCode databases in Claude's change-detection fingerprint.
- Fixed Gemini CLI headless 2× double counting and cache-inclusive input inflation by preferring per-turn messages over `stats` summaries and normalizing cached input in `GeminiCollector`.
- Normalized `totalTokens`-aware inclusive input and inclusive/exclusive reasoning splits in the native Grok, `pi`, and `oh-my-pi` collectors.
- Stopped fabricating 48 zero-count hourly coverage rows for daily-only sources (`deepseek-cli`), so days containing their usage report unknown hourly coverage rather than zero.
- Isolated runs using an overridden `TOKEN_TAKEN_SUPPORT_DIR` from production `UserDefaults` device IDs and iCloud Drive sync unless `TOKEN_TAKEN_SYNC_ROOT` is also explicitly set.

## [0.3.1] - 2026-11-23

### Changed

- Introduced a role-based theme system: feature views ask for text, radius and surface roles, and each theme answers them once, so new features adapt to Liquid Glass, Field and Cosmos without per-theme layouts (see `docs/contracts/themes.md`, "Theme system").
- The sidebar summary has one hierarchy in every theme: period, total tokens as the dominant figure, the exact count below it, then the estimated cost and notices. Cosmos no longer shows the cost larger than the total.
- Share cards use one shared layout in every theme with three levels: the total (and optional cost), one context line with optional rank, and one detail block chosen by a new Detail control (Top 3, Composition or None) that replaces "Show composition". No text on the card is smaller than 24pt at the 1080pt short side; long lines wrap instead of shrinking.
- Field uses the shared breakdown list (with crop names and colors) and the shared period picker; Settings, the menu bar panel, tray footer and share button use the same type and controls in every theme.

### Fixed

- Share card hero visuals fill their area, the Field inscription field no longer opens with its text selected, the share preview uses the full preview column, and Lens cards show the selected peak's time again.

## [0.3.0] - 2026-11-22

### Added

- Retained local long-term hourly usage history (`hourly_history`, schema 7) as the base for weekly, monthly, and yearly recaps: sparse per-source hours with floor semantics, never synced, about 2–3 MB per year for a heavy user; collectors now emit hourly rows for their whole readable history and the first collection after upgrading backfills it once ([ADR-0015](docs/decisions/0015-hourly-history.md)).

### Changed

- Brought the three themes to parity: Field now shows the five-category token composition, the model cache detail popover, "Mainly from" lines and a no-usage notice in the main window, and uses paper surfaces and serif type (with Songti SC) in the dimension switch, status cards, menu bar, Settings and share sheet instead of Liquid Glass or system chrome; Cosmos breakdown rows highlight together with the scene, and Cosmos status colors now distinguish healthy, stale and failed states.
- Share cards offer 2:3, 1:1 and 3:2 in every theme, Field and Confluence cards follow the harness/model switch, "Show composition" means the five-category composition everywhere, and the Field inscription can be edited (up to 40 characters) or rerolled.
- Cosmos draws uncategorized tokens as a neutral sixth disk band with its own legend row instead of folding them into the outermost band.
- Field and Cosmos honor Increase Contrast; primary buttons and secondary text meet WCAG AA in every theme and appearance.

### Fixed

- Fixed overlapping Cosmos overlays at the minimum window height, Lens axis labels missing 万亿 and dropping tiny non-zero bar segments, a Confluence portrait share card overlap with cost and rank enabled, and menu-bar-only launches not forcing Cosmos dark appearance.
- Share export no longer reports zero usage when a period's data cannot be loaded; it explains the problem and disables export instead.
- Reduced hover and animation work in Confluence, Lens, Field and Cosmos (cached layouts, a single planet surface evaluation per pixel).

## [0.2.0] - 2026-11-20

### Added

- Added a per-model cache detail popover when clicking rows in the Models breakdown list, showing cache hit rate, input split, and estimated cache savings.
- Added `--help` / `-h` usage output (globally and per subcommand) to the `token-taken` CLI, and added CLI installation status and an **Uninstall** action in Settings.
- Bundled third-party notices (`THIRD_PARTY_NOTICES.md`) inside the macOS app and added a button to open them from Settings → About.
- Added the Liquid Glass `Lens` share card graphic (`LensShareGraphic`): when **View** is set to `Lens`, share cards render a pure-`Canvas` stacked time-bar chart with a hand-drawn glass lens capsule frozen on the peak bucket, a single peak-value pill above the lens, `Peak · {time}` in the card header, portrait (`2:3`), square (`1:1`), and landscape (`3:2`) layouts, and a Tide vessel fallback for single-model day cards where hourly buckets have no model breakdown.
- Added a **View** setting (`Confluence` or `Lens`) under the Liquid Glass theme with schematic thumbnail cards, an interactive `Lens` stacked time-bar chart and three-column glass readout card for single-bucket and contiguous-range slicing, and the theme's app icon logo on share card headers.
- 为 Liquid Glass 主题新增「视图」设置（「汇流」与「透镜」缩略图切换，默认「汇流」），提供支持单桶与区间切片探查的「透镜」时间条与三栏玻璃读数卡，并将所有主题分享卡页头的品牌小图标替换为对应主题的产品 App 图标。
- Added automatic background update checks and silent installation (`UpdateFeed`, `AppVersion`, `UpdateFeedSelection`, `UpdateChecker`, `AppUpdater`): checks the static `updates.json` feed with GitHub Releases API fallback 15 seconds after launch, every 6 hours, and on activation when stale while **Keep Token Taken up to date automatically** is enabled; verifies size, SHA-256, Developer ID team signature, version/build, and Gatekeeper assessment; installs in place after 10 minutes of idle (relaunching in the background) or on quit; shows a one-time menu bar notice after updating; and adds `scripts/make-update-feed.py` to `scripts/release.sh` ([ADR-0013](docs/decisions/0013-automatic-updates.md)).
- Added report coverage on iPhone showing which Macs the published report includes and noting that the iPhone and Macs must share the same Apple ID.
- Added opt-in Cursor account collection: a native collector reads Cursor's own sign-in on this Mac, downloads the account's usage export once per refresh, and writes it to an `account` device so several signed-in Macs count the account once (ADR-0010). Device kinds (`mac`, `account`) follow into the store, the synced-device views, the summary breakdowns, and `token-taken devices` (`kind`, with `local` never true for an account).

- Initialized the project specification, architecture, decision records, and contracts.
- Added a Developer ID release pipeline with hardened-runtime signing, DMG packaging, and notarization; v0.1 updates are manual.
- Added the app icon (a staggered stack of blue glass coins on a pale plate, with dedicated 16 and 32 pt renders) and a matching menu bar template glyph.
- Added usage collectors combining the pinned `tokscale` 4.21.0 subprocess (`claude`, `codex`, `grok`, `kimi`, `opencode`, `gemini`, `droid`) with native Swift collectors for Zcode (online SQLite backup, native `model_usage`, and pre-boundary legacy assistant messages), `pi`, and `oh-my-pi` (entry-ID deduplication, reasoning split from output, and operation records).
- Added the local SQLite usage store at schema version 2 with `daily_usage` and `hourly_usage` tables, transactional per-source snapshot replacement, and source health tracking (`ok`, `notInstalled`, `unavailable`, `failed`, `stale`, and skipped-record counts).
- Added `TokenTakenKit` statistics and read-time cost estimation across disjoint token categories (`input`, `cacheRead`, `cacheWrite`, `output`, `reasoning`) plus unpriced `uncategorized` totals, using bundled price table `tokscale-4.21.0-2026-11-10+alias-v3` and model alias table `v3`.
- Added opt-in iCloud Drive sync (`v1` snapshot layout) with single-writer per-device folders, SHA-256-verified `device.json` manifests, monthly local-day usage files, rolling 48-hour hourly activity files, tombstones, and `MergedUsageStore` multi-device aggregation.
- Added the `token-taken` CLI (`summary`, `sources`, `models`, `devices`, `export`) with `--period day|week|month|year|all`, custom date ranges, viewer time zone selection, source/model/device filters, `--local-only`, `--synthetic`, schema-versioned JSON output (`schemaVersion: 1`), and RFC 4180 CSV export.
- Added the native Liquid Glass macOS app with the Confluence hero, Condensation activity view, Monday-start week period, menu bar extra, in-window Settings (sources, synced Macs, appearance, launch at login, and CLI symlink installation), and English and Simplified Chinese localization via a String Catalog.
- Added manual-first refresh with launch collection and a fixed 4-hour sleep-tolerant fallback timer.
- Added `scripts/update-prices.py`, which regenerates `TokenTakenKit/PriceSnapshot.swift` offline from the newest `engine/price-snapshot-*.json` (stdlib only, runs on the macOS system Python 3.9). `--check` reports drift, and `scripts/release.sh` now fails a release when the generated table is stale.

- Added the Field theme (theme ID `sketchbook`): a hand-drawn farm where each source or model is a plot whose area and plant count follow tokens, with ten crops, seasonal scenery, day and night skies, serif type, paper surfaces in place of Liquid Glass, a Field share card, and a 田 Dock icon.
- Added a Follow System, Light, or Dark setting that applies to every window and the menu bar extra, including sessions that only open the menu bar extra.
- Field: a turning water wheel, drifting chimney smoke, and night fireflies (still under Reduce Motion), today's field in the menu bar extra, crop flags on plots too small for a sign, fixed crops per source across views, and an inscription and signature on the share card.
- Added the Cosmos theme (宇宙, theme ID `cosmos`): a Metal ray-marched black hole with a five-category accretion disk, orbiting sources or models, and dust; opaque dark surfaces, a compact menu-bar scene, a share card with the usual scope, aspect, cost and composition options, and a still frame under Reduce Motion. Cosmos forces dark appearance while selected without overwriting the saved appearance preference.
- Added native Swift collectors for Devin (request-level metrics in `~/.local/share/devin/cli/sessions.db` plus Desktop ACP events), Antigravity (per-conversation databases under `~/.gemini`), MiniMax Code (`message.usage` in `~/.minimax/v2/sessions`, deduplicated by `message_id`), and DeepSeek CLI (session-level totals only, stored as unpriced `uncategorized` tokens). Settings lists their data locations and the source catalogue carries `mcode` and `deepseek-cli`.
- Added "Sync to iPhone" (off by default): the Mac app publishes a precomputed, usage-only report (`token-taken.mobile-report` v1, no cost) to the shared iCloud Documents container `iCloud.io.github.elijah7x.TokenTaken` after each refresh and at least hourly, per the accepted mobile report contract and ADR-0011. Release builds embed a Developer ID provisioning profile for the container; Debug builds stay credential-free and cannot publish.
- Added the display-only iOS companion app in `ios/` (iOS 26), which reads the report, ranks the last 30 days against a fixed estimate table, and shares a liquid glass card with a sourced token comparison; the report model lives in `Shared/` and compiles into both apps.

### Changed

- Updated `token-taken` CLI cost rounding to match the macOS app, and prevented the CLI from creating data directories or database files before the app's first launch.
- Restricted Cursor account usage export to HTTPS-only redirects on `cursor.com` / `www.cursor.com`, and migrated legacy device-local Cursor rows to the account device so historical totals remain intact without double counting.
- Tightened macOS update feed and package checks (HTTPS-only feed and download hosts, version/build validation, Developer ID team signature, and Gatekeeper assessment).
- Refreshed `Today` automatically when crossing midnight so day rollovers update without waiting for the next scheduled collection.
- Replaced the legacy double-T menu bar template glyph (`MenuBarGlyph`) with a solid coin and cut-out T glyph matching the coin app icon.
- 将菜单栏默认模板图标（`MenuBarGlyph`）由早期“双 T”字形替换为与主图标一致的实心圆币镂空 T 图形。
- Replaced the iOS discrete rank-band table with the shared `UsageRank` log-log interpolation curve (`rank-curve-2026-11`) over last-30-day tokens across all harnesses, adding extrapolated anchors below 350M down to 100k (top 99%), unified `top X%` formatting, and updated estimate footnote wording.
- Renamed user-facing "Source" / "Sources" (`来源`) UI labels to "Harness" / "Harnesses" (`工具`) while preserving `source` identifiers in the data model, CLI, and report schemas.
- Updated the [privacy contract](docs/contracts/privacy.md) to allow automatic update checks and verified DMG downloads from allowlisted `https` hosts with only standard request headers and `User-Agent: TokenTaken/<version>`, and amended [ADR-0004](docs/decisions/0004-distribution.md) via [ADR-0013](docs/decisions/0013-automatic-updates.md).
- Remote Macs with partial data now show "Partial" instead of "Unavailable", and issue counts in the status note and sidebar banner are split by state (`unavailable`, `partial`, `stale`), falling back to an `incomplete` count when states are mixed.
- Sync settings now explain that all Macs and the iPhone must share the same Apple ID, and switching Apple ID clears cached remote Mac data and re-reads from the new account.
- Token Taken now runs on Apple silicon Macs only: the app, `TokenTakenKit`, `token-taken`, and the bundled `tokscale` engine are built and checked as arm64 alone (ADR-0012), which makes the download smaller.
- Date Devin turns by the request stamp (`metadata.started_generation_at`) instead of the row write time, and count Antigravity input as new input only: 302M Devin tokens move to the local day they were requested on, and Antigravity no longer bills its fixed per-model preamble (3.18M tokens). Both history epochs are now `2`, so recent days rebaseline (ADR-0009).
- Devin is no longer requested from the pinned `tokscale` engine (`devin-cli` and `devin-desktop` leave its client list); Antigravity also leaves it now that its native collector counts it.
- Keep counted daily usage when an agent prunes or rotates its own logs: a collection now replaces a day only when its total is not smaller, keeps stored days the batch no longer reports, and rebaselines days after the earliest reported day when a source's history epoch or the collection time zone changes (`history_epochs`, schema version 3).
- Ship the price table inside the app: the bundled version is now `<snapshot>+alias-<n>` (currently `tokscale-4.21.0-2026-11-10+alias-v3`), so alias-table changes also change the version recorded with every cost estimate.
- Price Claude Sonnet 4.5 from Anthropic's first-party tariff ($3.00/$15.00 per 1M, $0.30 cache read, $3.75 cache write) instead of the reseller row tokscale matched, and keep `claude-4-5-sonnet` as an alias with the same tariff.
- Keep a `:free` model suffix out of alias lookup: a free variant stays unpriced unless the snapshot carries an exact reviewed key for it.
- Streamed `pi` and `oh-my-pi` session JSONL scanning with minimal decoding and bounded retention to reduce collector peak memory use.
- Split Confluence into static and Core Animation particle layers, hid particles while ribbons spring to new data, and paused hero animation when the window is inactive to keep idle app CPU near zero.
- Release builds strip their binaries and the DMG is now LZMA-compressed, so the download is smaller; the matching dSYMs are kept beside the package.
- Much lower idle CPU with the main window open: animations pause while the window is covered or in the background.
- Switching between Sources and Models settles noticeably faster.
- Launching skips a fresh collection when the last one is under 15 minutes old, so the first numbers appear sooner.

### Fixed

- Grok is now collected natively from session update logs and no longer double counts an inference that appears in both Grok Build logs ([ADR-0014](docs/decisions/0014-native-grok.md)).
- Preserved historical daily usage across system time-zone changes instead of shrinking stored days (schema v6 collection-zone tracking).
- Cancelled refreshes no longer mark sources as failed, and missing or invalid collection-engine status is now surfaced in the UI.
- Improved Cosmos menu bar readability on light macOS menu bars.
- Included uncategorized tokens (such as DeepSeek CLI) in dashboard charts and share cards, stopped displaying unpriced tokens as `$0` on share cards, and surfaced share export errors instead of failing silently.
- Fixed iPhone companion dates west of UTC, sped up iCloud report loading with local caching and faster discovery, and clarified downloading, unsupported-version, and error states.
- Fresh installs now recover synced Macs within seconds instead of after a relaunch.
- A refresh can no longer hang forever when the `tokscale` engine stops responding.
