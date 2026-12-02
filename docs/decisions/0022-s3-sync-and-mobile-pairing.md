# ADR-0022: S3-compatible object storage sync and mobile QR / Sync Key pairing

## Status

Accepted (2026-12-02)

## Context

- Multi-Mac sync was introduced over iCloud Drive ([ADR-0002](0002-icloud-drive-sync.md)), and Mac-to-iPhone delivery was introduced via a shared iCloud Documents container ([ADR-0011](0011-mobile-report.md)).
- iCloud Drive delivers the simplest possible onboarding when all of a user's Macs and iPhone share one personal Apple ID: toggling a single switch requires no external accounts, keys, or server setup.
- In practice, however, relying on iCloud Drive alone creates recurring reliability and compatibility gaps:
  - **Opaque propagation and file eviction:** macOS `bird`/`cloudd` can silently evict remote device files to `.icloud` placeholders and schedule downloads unpredictably, forcing readers to trigger asynchronous downloads, retry with backoff, and tolerate intermittent partial/unavailable states.
  - **Same-Apple-ID and MDM lock-in:** Users with a corporate/MDM-managed Mac (where iCloud Drive is restricted or signed into a separate work Apple ID) cannot sync with a personal Mac or personal iPhone.
  - **Entitlement friction on Developer ID builds:** Reading and writing the shared iCloud Documents container (`iCloud.io.github.elijah7x.TokenTaken`) requires a restricted Developer ID provisioning profile on macOS and excludes Debug builds and CLI runs from container access.
- [ADR-0002](0002-icloud-drive-sync.md) anticipated adding an object-storage transport behind the same `v1/devices/<deviceId>/` single-writer layout.

## Decision

- **Keep iCloud Drive and add S3-compatible object storage as a mutually exclusive opt-in transport:**
  - Users choose **Off**, **iCloud Drive**, or **S3** in Settings. Only one transport is active at a time so devices never split writes across two backends.
  - Retain iCloud Drive unchanged for zero-setup, same-Apple-ID users.
- **Zero-dependency AWS SigV4 over HTTPS with provider presets:**
  - Implement a lightweight native Swift S3 client using standard HTTPS (`URLSession`) and AWS Signature Version 4 (HMAC-SHA256) with no third-party SDK dependencies.
  - Ship presets for **Cloudflare R2**, **Aliyun OSS**, **Tencent COS**, **Backblaze B2**, and **Custom S3** endpoints, supporting configurable endpoint, region, bucket, optional key prefix, and addressing style.
  - Handle local clock skew automatically by inspecting the server's HTTP `Date` response header on skew rejections and retrying with the computed offset.
- **Reuse the exact v1 single-writer layout and integrity invariants:**
  - S3 stores the same `v1/devices/<deviceId>/` layout (`device.json`, `usage-YYYY-MM.json`, `hourly.json`, `account-<32hex>-*`) and enforces identical aggregate-only payload rules, SHA-256 verification, payload-before-manifest write ordering, and merge/coverage semantics ([sync.md](../contracts/sync.md)).
  - Writers skip uploading payloads only when their SHA-256 hash matches both the existing remote `device.json` manifest and the stored remote object (`x-amz-meta-sha256` / `HEAD`, falling back to `GET`).
  - Writers enforce strict tombstone safety: only an explicit HTTP `404` on `device.json` is treated as a brand-new device; any non-404 read failure aborts publication rather than risking tombstone resurrection.
- **Direct Mac-to-iPhone report delivery over S3 and `ttsync1:` pairing:**
  - When S3 sync is active and "Sync to iPhone" is enabled, the Mac publishes `mobile/v1/report-<deviceId>.json` (under the configured prefix, if any) directly to the user's S3 bucket using the same v1 report schema and 512 KiB size limit ([mobile-report.md](../contracts/mobile-report.md)).
  - Encode the S3 connection settings into a versioned `ttsync1:` Sync Key string that macOS can copy to the clipboard or render as a QR code for pairing another Mac or `TokenTakenMobile`.
  - `TokenTakenMobile` pairs via QR scanner or pasted `ttsync1:` Sync Key, stores the credentials in the iOS Keychain, and lists/reads `mobile/v1/report-*.json` over HTTPS without requiring the same Apple ID or an iCloud container.
- **Local credential isolation and export compliance:**
  - On macOS, store S3 credentials locally in `~/Library/Application Support/Token Taken/s3-sync.json` with `0600` owner-only permissions; never sync, export, or log them.
  - On iOS, store paired S3 credentials in the iOS Keychain.
  - Standard HTTPS/TLS transport plus HMAC-SHA256 SigV4 authentication introduces no custom payload encryption, keeping `ITSAppUsesNonExemptEncryption` set to `false` ([privacy.md](../contracts/privacy.md)).

## Consequences

- **Higher theoretical and operational stability on S3:** Major S3-compatible object stores offer strong read-after-write consistency, explicit HTTP status codes, and no ubiquitous file eviction or `.icloud` placeholder churn.
- **Zero-setup path preserved:** Single-Apple-ID users who prefer not to configure a bucket continue using iCloud Drive with no behavior change.
- **Cross-Apple-ID and MDM support unlocked:** Work Macs, personal Macs, and personal iPhones can sync and share mobile reports across different Apple IDs and MDM-managed environments, and S3 mobile publishing works without restricted iCloud container entitlements.
- **Serverless and private:** Users bring their own bucket (including free-tier offerings) and own their credentials; Token Taken operates no sync backend, account system, or relay.
- **Credential trade-off:** Using a `0600` Application Support file on macOS avoids macOS Keychain ACL prompts across Developer ID updates, ad-hoc builds, and CLI access while keeping credentials owner-readable and off-sync; iOS uses Keychain natively where sandboxed access is prompt-free. Because a `ttsync1:` Sync Key carries bucket credentials, users should scope API keys to a single dedicated bucket (and prefix, where supported).

## Alternatives rejected

- **Removing iCloud Drive in favor of S3 only:** Rejected. Although S3 provides stronger consistency and eliminates eviction/Apple-ID friction, it requires creating an external bucket and API key. Keeping iCloud Drive alongside S3 preserves one-click onboarding for single-Apple-ID users while giving reliability-sensitive and cross-account users a deterministic alternative.
- **WebDAV (e.g. Nutstore, Nextcloud, NAS):** Rejected. WebDAV servers exhibit wide dialect differences in `PROPFIND` XML responses, inconsistent `PUT` atomicity and `MKCOL` directory creation behavior, strict request-rate throttling on popular consumer services, heterogeneous authentication schemes, and LAN/certificate friction for self-hosted servers accessed from iOS. S3's uniform object API (`ListObjectsV2`, `GET`, `PUT`, `DELETE` with SigV4) is far cleaner and better supported by global and regional cloud providers.
- **GitHub Gist / Private Repository:** Rejected. Gists lack nested path structure, are poorly suited to multi-device snapshots plus mobile reports, and carry accidental-public-gist risk. Private GitHub repositories require serializing commits across concurrent Macs (inviting push conflicts or branch workarounds), grow Git history with every monthly snapshot rewrite, suffer from Personal Access Token scope/expiry overhead, and experience higher latency or reachability issues in some regions compared to regional S3 providers (Aliyun OSS, Tencent COS, Cloudflare R2).
- **First-party hosted sync server:** Rejected for the same reasons recorded in [ADR-0011](0011-mobile-report.md): it introduces accounts, recurring hosting cost, operational liability, and a centralized privacy surface that conflicts with Token Taken's local-first design.
