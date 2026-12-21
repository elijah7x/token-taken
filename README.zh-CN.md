<img src="docs/icon.png" width="96" alt="Token Taken icon">

# Token Taken

[English](README.md) · **简体中文**

**官网与下载：[elijah.ac.cn/tt](https://elijah.ac.cn/tt) · [GitHub Releases](https://github.com/elijah7x/token-taken/releases)**

风格化的 Token 看板，回顾和分享你的投入——原生 macOS 应用，基于 SwiftUI 与 Liquid Glass，配有菜单栏速览、命令行工具与仅用于展示的 iPhone 伴侣应用。

![Token Taken - 原生 macOS Token 用量统计看板，支持液态玻璃与田野双主题及内置分享卡片](docs/assets/token-taken-hero.png)

## 缘起

起初我也用过几款别的用量统计工具，但用下来总会遇到一些让人头疼的问题：数字总有些不准，界面呈现也差了点意思；真想把最近的用量发出来分享时，还得自己一张张手动截图、裁边。被这些琐事折腾久了，我就想干脆自己做一个小而美的 Token 统计软件。希望它平时静静待在桌面与菜单栏里，界面清爽耐看，想分享时也能随手生成一张像样的卡片。

## 主要功能

- **原生 macOS 面板、多视图与菜单栏** — 按日、周（周一起始）、月、年及累计查看用量，按工具、模型与设备细分。**液态玻璃**（Liquid Glass）主题提供两种交互视图——展示流向与分类构成的**汇流**（Confluence）丝带水库，以及带悬浮切片浮层的**透镜**（Lens）每日/分时放大镜；同时内置手绘风**田野**（Field）植物农场地块视图与极简菜单栏今日用量速览。

- **20 款编码工具覆盖** — 本地只读解析 19 款工具（Claude Code、Codex、Zcode、OpenCode、Kimi Code、Gemini CLI、pi、oh-my-pi、Factory Droid、Grok、Devin、Antigravity、MiniMax Code、DeepSeek Harness、CodeWhale、Command Code、Copilot、Tivano Code 与 fx），登录后自动采集 Grok Build 桌面端（原 Cursor）账号用量，并将 Tivano 在本机单次调用 Codex、Claude Code 与 pi 的辅助运行自动归入对应工具去重统计。

- **内置 3:4 与 4:3 分享卡片** — 支持按总览、单个工具或单个模型生成 `3:4` 竖版与 `4:3` 横版 PNG 分享卡片（复制、保存或系统分享），提供「前 3」「构成」「无」三种明细选项、可选用量参考排位与费用估算，并内置 180+ 条按用量形态自动匹配的精选双语附言。

- **统一多 Mac 同步与 iPhone 伴侣** — 按需开启同步后，可通过 iCloud Drive（同一 Apple ID）或 S3 兼容对象存储（Cloudflare R2、阿里云 OSS、腾讯云 COS、Backblaze B2 或自定义 S3，与 iCloud Drive 互斥二选一）合并多台 Mac 用量，并自动生成聚合报告供仅用于展示的 iOS 26 伴侣应用（`TokenTakenMobile`）读取，支持 iCloud 或 `ttsync1:` 同步密钥与二维码跨 Apple ID 配对。

- **`token-taken` 命令行工具** — 与桌面端共用同一份本地数据库与当前生效的 iCloud / S3 同步快照，无需启动界面即可输出机器可读的 JSON 摘要或导出 JSON/CSV。

- **签名公证与多通道内置更新** — 发行版经 Developer ID 签名与 Apple 公证，「设置 › 关于」内置支持**稳定版**、**预览版**与**测试版**（Stable / Preview / Beta）三通道的自动校验更新及内联中英双语更新说明。

## 隐私说明

- **本地只读** — 所有本地日志与数据库均以只读方式解析，不会改动你的任何工作文件；应用本身不含遥测统计。

- **主动开启、仅同步聚合结果** — 同步功能（iCloud Drive 或 S3 兼容对象存储，开启后自动发布 iPhone 伴侣报告）默认关闭。同步内容仅包含聚合后的用量元数据，绝不包含提示词、回复内容、文件路径、项目名称或任何凭据；S3 凭据仅保存在本机（macOS 上为 `0600` 权限的 `s3-sync.json`，iOS 上存于钥匙串），绝不同步。

- **费用仅为估算** — 界面中的金额由内置价格表估算得出，并非服务商实际账单。

完整隐私政策请参见 [PRIVACY.md](PRIVACY.md)。

## 下载安装

可前往官网 [elijah.ac.cn/tt](https://elijah.ac.cn/tt) 或 [GitHub Releases](https://github.com/elijah7x/token-taken/releases) 下载最新 macOS 安装镜像（DMG）。正式发行版经过 Developer ID 签名与 Apple 公证，需要搭载 Apple 芯片且运行 macOS 26 及以上的 Mac。

## 从源码构建

需要 macOS 26 及以上的 Apple 芯片 Mac、Xcode 与 [XcodeGen](https://github.com/yonaskolb/XcodeGen)。iPhone 伴侣应用位于 `ios/`，架构与设计文档见 [`docs/`](docs/)。

```bash
brew install xcodegen
./scripts/fetch-engine.sh
xcodegen generate
open TokenTaken.xcodeproj
```

## 许可协议

采用 [MITNC-1.0](LICENSE) 协议（[https://github.com/the-shop/mitnc](https://github.com/the-shop/mitnc)），第三方开源说明见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。Copyright (c) 2026 elijah7x。
