Status: Implemented v1 (2026-11-14); S3 sync network boundary added (2026-12-02, [ADR-0022](../decisions/0022-s3-sync-and-mobile-pairing.md)); update channels added (2026-12-05, [ADR-0026](../decisions/0026-update-channels.md))

# Privacy contract

## Local-first collection

- Usage data is collected and stored locally first in `~/Library/Application Support/Token Taken/`; a network connection is not required for local statistics. Local storage includes sparse long-term per-source hourly aggregates (`hourly_history`, hour granularity only, no model or content), which stay local and are not synced ([ADR-0015](../decisions/0015-hourly-history.md), [sync.md](sync.md)).
- Agent logs, databases, configuration, and credentials are read-only inputs. The app, engine adapter, and CLI MUST NOT modify, move, or delete them.
- Collection MUST be limited to the locations and APIs required for enabled sources. Enabling sync does not enable additional source collection.
- Supplemental Tivano one-shot usage ledgers (`~/Library/Application Support/{Tivano,Tivano Preview,Tivano Dev}/token-usage/one-shot-usage.jsonl`) are read strictly read-only (never created or modified) and carry aggregate-only usage records (event ID, timestamp, source, model, and token counts) with zero prompt, response, credential, or file path storage.
- Tivano Code session logs (`~/Library/Application Support/{Tivano,Tivano Preview,Tivano Dev}/tivano-code/sessions/*.jsonl` and `~/Library/Application Support/{Tivano,Tivano Preview,Tivano Dev}/tivano-code/pi-sessions/*.jsonl`) are read strictly read-only (never created or modified); prompts, responses, credentials, and file paths do not enter local storage, sync snapshots, or exports.

## Network boundaries

- The price table is bundled with the app. v1 makes no network request to fetch or refresh prices; a new table ships with a new release ([statistics.md](statistics.md)).
- v1 network access is allowed only for:
  - account-scoped source APIs using the user's existing local sign-in for that source (Cursor / Grok Build desktop);
  - iCloud Drive and the iCloud Documents mobile-report container through system services after explicit iCloud sync opt-in;
  - optional user-configured S3-compatible object storage (AWS SigV4) over HTTPS for all public endpoints—with plain HTTP permitted only when the user explicitly configures a loopback, private LAN (RFC 1918 / IPv6 ULA / link-local), Tailscale/CGNAT (`100.64.0.0/10`), or `.local`/`.lan`/`.internal` endpoint—after explicit S3 sync opt-in (on macOS) or QR / `ttsync1:` Sync Key pairing (on iOS), sending and reading only the existing aggregate usage snapshots ([sync.md](sync.md)) and mobile report ([mobile-report.md](mobile-report.md)) to and from the user's own bucket; and
  - update checks and verified DMG downloads as bounded below.
- Optional S3 sync and S3 mobile report delivery require standard system HTTPS/TLS transport for all public endpoints, using HMAC-SHA256 request authentication (AWS Signature Version 4) and no custom payload encryption, keeping Apple's export-compliance flag `ITSAppUsesNonExemptEncryption` set to `false`. Plain HTTP is permitted only when the user explicitly configures a loopback, private LAN (RFC 1918 / IPv6 ULA / link-local), Tailscale/CGNAT (`100.64.0.0/10`), or `.local`/`.lan`/`.internal` endpoint, in which case traffic to that local/private endpoint is not TLS-encrypted in transit.
- Automatic updates are controlled by the **Keep Token Taken up to date automatically** setting (enabled by default) and the **Update channel** setting (**Stable**, **Preview**, or **Beta**; defaults to **Stable**; [ADR-0026](../decisions/0026-update-channels.md)):
  - **Update channel** is stored strictly locally in `UserDefaults`, is never synced, and MUST NOT be transmitted in HTTP headers or query parameters.
  - When automatic updates are on, the app checks for updates 15 seconds after launch, every 6 hours, and on app activation when the last check is more than 6 hours old.
  - When automatic updates are off, the app MUST NOT make automatic or background update requests; manual **Check for Updates** in Settings > About remains available on user action.
  - Explicitly switching **Update channel** in Settings > About triggers an immediate update check as a user action (without auto-downloading when **Keep Token Taken up to date automatically** is off) and cancels any in-progress or staged update that is no longer eligible for the newly selected channel.
  - Debug and ad-hoc builds MUST NOT perform automatic update checks or install updates.
- Update requests are restricted to:
  - HTTPS `GET` requests to the Stable-only static update feed `https://elijah.ac.cn/token-taken/updates.json` and the GitHub Releases API (`https://api.github.com/repos/elijah7x/token-taken/releases?per_page=50`), which serves Stable releases plus Preview and Beta GitHub Prereleases; and
  - an HTTPS `GET` to download the release DMG from the feed's `download_url`, restricted to `https` URLs on the allowed hosts `elijah.ac.cn`, `github.com`, `objects.githubusercontent.com`, and `release-assets.githubusercontent.com`.
- Data leaving the machine on update requests is limited strictly to standard HTTPS request headers plus `User-Agent: TokenTaken/<version>` (and standard transport metadata inherent to HTTPS). Update requests MUST NOT send the user's update channel preference, device identifiers, hardware identifiers, user identifiers, usage data, or account data.
- Downloaded updates MUST pass byte-size and SHA-256 verification against the feed, strict SemVer `(version, build)` progression (`-beta.N < -preview.N < stable`, then build number) with no rollbacks, code-signature validation for `io.github.elijah7x.TokenTaken` signed by the running app's Developer ID team, version/build matching against the feed, and Gatekeeper assessment before installation.
- No other outbound product traffic is permitted in v1. Engine behavior MUST NOT bypass these boundaries.
- There MUST be no telemetry, analytics, or third-party crash reporting.
- Account API access and sync (iCloud Drive or S3) are independent choices; enabling one MUST NOT implicitly enable the other.

## Credentials and output

- Any credential required by a source MUST be stored in Keychain. Credentials MUST NOT enter the local usage store, sync files, logs, CLI output, exports, or fixtures.
- User-configured S3 sync credentials stay strictly local and MUST NOT enter the local usage store, sync snapshots, mobile reports, logs, CLI output, exports, or fixtures:
  - On macOS, S3 credentials live in `~/Library/Application Support/Token Taken/s3-sync.json` (respecting `TOKEN_TAKEN_SUPPORT_DIR`) with `0600` owner-only permissions and are never synced.
  - On iOS (`TokenTakenMobile`), paired S3 credentials live in the iOS Keychain.
  - Credentials leave a device only through explicit, user-initiated pairing via copying a `ttsync1:` Sync Key to the clipboard or displaying/scanning its QR code ([sync.md](sync.md), [ADR-0022](../decisions/0022-s3-sync-and-mobile-pairing.md)).
- Where an account source reads a supported client's existing session (such as Cursor), Token Taken reads it read-only in memory only and MUST NOT store, sync, or log it (see [ADR-0010](../decisions/0010-cursor-account-usage.md)).
- App logs, CLI output, and exports MUST NOT contain prompts, responses, or file paths.
- Errors shown to users should identify the affected source and operation without echoing sensitive record contents.
- Source-reported cost may be stored locally where supported, but MUST NOT be synced; sync restrictions are defined in [sync.md](sync.md).

## Fixture policy

- Repository fixtures MUST be synthetic or sanitized. Sanitization MUST remove conversation content, credentials, personal identifiers, file paths, and project or repository names while preserving the fields needed for reconciliation.
- Raw usage samples live only in the artifact root's `private-artifacts/samples/`, outside the repository.
- Raw samples MUST NOT be committed, packaged, exported, or synced. Public-repository fixtures MUST be traceable to their synthetic source or sanitization procedure.

## Open questions

- None.
