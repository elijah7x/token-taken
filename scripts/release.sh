#!/bin/bash
set -euo pipefail

usage() {
    echo "usage:" >&2
    echo "  TOKEN_TAKEN_TEAM_ID=<team> [NOTARY_PROFILE=Notarize] [TOKEN_TAKEN_RELEASE_VERSION=<ver>] $0 all [--no-wait]" >&2
    echo "  [TOKEN_TAKEN_RELEASE_VERSION=<ver>] $0 --check-only" >&2
    echo "  e.g. TOKEN_TAKEN_RELEASE_VERSION=0.6.0-preview.1 or 0.6.0-beta.1 (defaults to MARKETING_VERSION)" >&2
    exit 2
}

mode=""
wait_for_notarization=1
if [[ $# -eq 1 && "$1" == "--check-only" ]]; then
    mode="check-only"
elif [[ $# -ge 1 && $# -le 2 && "$1" == "all" ]]; then
    mode="all"
    if [[ ${2:-} == "--no-wait" ]]; then
        wait_for_notarization=0
    elif [[ $# -eq 2 ]]; then
        usage
    fi
else
    usage
fi

team_id="${TOKEN_TAKEN_TEAM_ID:-}"
profile="${NOTARY_PROFILE:-Notarize}"
if [[ "$mode" == "all" && ( -z "$team_id" || -z "$profile" ) ]]; then
    usage
fi
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"

required_tools=(git python3)
if [[ "$mode" == "all" ]]; then
    required_tools+=(xcodegen xcodebuild codesign security diskutil lipo xcrun shasum)
fi
for tool in "${required_tools[@]}"; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "$tool is required" >&2
        exit 1
    fi
done

if [[ "${TOKEN_TAKEN_ALLOW_DIRTY:-0}" != "1" ]]; then
    dirty_status="$(git -C "$root" status --porcelain)"
    if [[ -n "$dirty_status" ]]; then
        echo "Working tree is not clean; commit or stash changes before releasing (or set TOKEN_TAKEN_ALLOW_DIRTY=1 to override):" >&2
        printf '%s\n' "$dirty_status" >&2
        exit 1
    fi
fi

version="$(awk '$1 == "MARKETING_VERSION:" { gsub(/"/, "", $2); gsub(/'\''/, "", $2); print $2; exit }' "$root/project.yml")"
project_release_version="$(awk '$1 == "TOKEN_TAKEN_RELEASE_VERSION:" { gsub(/"/, "", $2); gsub(/'\''/, "", $2); print $2; exit }' "$root/project.yml")"
build_number="$(awk '$1 == "CURRENT_PROJECT_VERSION:" { gsub(/"/, "", $2); gsub(/'\''/, "", $2); print $2; exit }' "$root/project.yml")"
if [[ -z "$version" || -z "$build_number" ]]; then
    echo "Could not read the version from project.yml" >&2
    exit 1
fi
if [[ -n "${TOKEN_TAKEN_RELEASE_VERSION:-}" ]]; then
    release_version="$TOKEN_TAKEN_RELEASE_VERSION"
elif [[ -z "$project_release_version" || "$project_release_version" == '$(MARKETING_VERSION)' ]]; then
    release_version="$version"
else
    release_version="$project_release_version"
fi

channel="$(python3 - "$version" "$build_number" "$release_version" <<'PY'
import re
import sys

version, build_number, release_version = sys.argv[1], sys.argv[2], sys.argv[3]

if not re.fullmatch(r"\A(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\Z", version):
    sys.stderr.write(
        f"MARKETING_VERSION must be strict 3-part SemVer X.Y.Z without leading zeros: {version}\n"
    )
    sys.exit(1)

if not re.fullmatch(r"\A[1-9][0-9]*\Z", build_number):
    sys.stderr.write(
        f"CURRENT_PROJECT_VERSION must be a positive integer without leading zeros: {build_number}\n"
    )
    sys.exit(1)

if release_version == version:
    print("stable")
    sys.exit(0)

prerelease_match = re.fullmatch(
    r"\A" + re.escape(version) + r"-(preview|beta)\.([1-9][0-9]*)\Z",
    release_version,
)
if prerelease_match:
    print(prerelease_match.group(1))
    sys.exit(0)

sys.stderr.write(
    f"TOKEN_TAKEN_RELEASE_VERSION ({release_version}) must be '{version}', "
    f"'{version}-preview.<N>', or '{version}-beta.<N>' (N >= 1, no leading zero)\n"
)
sys.exit(1)
PY
)"
cli_version="$(python3 - "$root/TokenTakenCLI/main.swift" <<'PY'
import re
import sys

with open(sys.argv[1], encoding="utf-8") as handle:
    text = handle.read()
match = re.search(r'^\s*static\s+let\s+version\s*=\s*"([^"]+)"', text, re.MULTILINE)
if match:
    print(match.group(1))
PY
)"
if [[ -z "$cli_version" ]]; then
    echo "Could not read CLI version from TokenTakenCLI/main.swift" >&2
    exit 1
fi
if [[ "$cli_version" != "$version" ]]; then
    echo "TokenTakenCLI/main.swift version ($cli_version) differs from MARKETING_VERSION ($version)" >&2
    exit 1
fi

if [[ -n "${TOKEN_TAKEN_RELEASE_NOTES:-}" ]]; then
    if [[ ! -f "$TOKEN_TAKEN_RELEASE_NOTES" || ! -s "$TOKEN_TAKEN_RELEASE_NOTES" ]]; then
        echo "TOKEN_TAKEN_RELEASE_NOTES must point to an existing non-empty file: $TOKEN_TAKEN_RELEASE_NOTES" >&2
        exit 1
    fi
else
    python3 "$root/scripts/build-changelog.py" --check "$release_version"
fi

python3 - "$root" "$release_version" "$build_number" <<'PY'
import re
import subprocess
import sys

root, release_version, build_number_str = sys.argv[1], sys.argv[2], sys.argv[3]
build_number = int(build_number_str)

RELEASE_VERSION_RE = re.compile(
    r"\A((?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*))"
    r"(?:-(beta|preview)\.([1-9][0-9]*))?\Z"
)
RELEASE_TAG_RE = re.compile(
    r"\Av((?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*))"
    r"(?:-(beta|preview)\.([1-9][0-9]*))?\Z"
)
BUILD_LINE_RE = re.compile(
    r'^[ \t]*CURRENT_PROJECT_VERSION[ \t]*:[ \t]*["\']?([0-9]+)["\']?(?:[ \t]*(?:#.*))?$',
    re.MULTILINE,
)
CHANNEL_ORDER = {"beta": 0, "preview": 1, None: 2}


def version_key(core_str, channel, pre_str):
    parts = core_str.split(".")
    major, minor, patch = int(parts[0]), int(parts[1]), int(parts[2])
    pre_num = int(pre_str) if pre_str is not None else 0
    return (major, minor, patch, CHANNEL_ORDER[channel], pre_num)


rel_match = RELEASE_VERSION_RE.fullmatch(release_version)
if not rel_match:
    sys.stderr.write(f"Invalid release version: {release_version}\n")
    sys.exit(1)

release_key = version_key(rel_match.group(1), rel_match.group(2), rel_match.group(3))
current_tag = f"v{release_version}"

head_proc = subprocess.run(
    ["git", "-C", root, "rev-parse", "HEAD^{commit}"],
    capture_output=True,
    text=True,
)
if head_proc.returncode != 0:
    sys.stderr.write(f"Could not resolve HEAD commit: {head_proc.stderr.strip()}\n")
    sys.exit(1)
head_commit = head_proc.stdout.strip()

tags_proc = subprocess.run(
    ["git", "-C", root, "tag", "--list"],
    capture_output=True,
    text=True,
)
if tags_proc.returncode != 0:
    sys.stderr.write(f"Could not list Git tags: {tags_proc.stderr.strip()}\n")
    sys.exit(1)

highest_version_tag = None
highest_build_tag = None

for raw_tag in tags_proc.stdout.splitlines():
    tag = raw_tag.strip()
    if not tag:
        continue
    match = RELEASE_TAG_RE.fullmatch(tag)
    if not match:
        continue

    if tag == current_tag:
        tag_commit_proc = subprocess.run(
            ["git", "-C", root, "rev-parse", f"{tag}^{{commit}}"],
            capture_output=True,
            text=True,
        )
        if tag_commit_proc.returncode != 0:
            sys.stderr.write(
                f"Could not resolve tag {tag}: {tag_commit_proc.stderr.strip()}\n"
            )
            sys.exit(1)
        if tag_commit_proc.stdout.strip() == head_commit:
            continue

    tag_key = version_key(match.group(1), match.group(2), match.group(3))
    if highest_version_tag is None or tag_key > highest_version_tag[0]:
        highest_version_tag = (tag_key, tag)

    show_proc = subprocess.run(
        ["git", "-C", root, "show", f"{tag}:project.yml"],
        capture_output=True,
        text=True,
    )
    if show_proc.returncode != 0:
        stderr = show_proc.stderr.strip()
        if "does not exist" in stderr or "exists on disk, but not in" in stderr:
            continue
        sys.stderr.write(f"Could not read {tag}:project.yml: {stderr}\n")
        sys.exit(1)

    build_match = BUILD_LINE_RE.search(show_proc.stdout)
    if build_match:
        tag_build = int(build_match.group(1))
        if highest_build_tag is None or tag_build > highest_build_tag[0]:
            highest_build_tag = (tag_build, tag)

errors = []
if highest_version_tag is not None and release_key <= highest_version_tag[0]:
    errors.append(
        f"Release version {release_version} must be strictly greater than "
        f"existing release tag {highest_version_tag[1]}"
    )
if highest_build_tag is not None and build_number <= highest_build_tag[0]:
    errors.append(
        f"Build number {build_number} must be strictly greater than "
        f"existing release tag {highest_build_tag[1]} (build {highest_build_tag[0]})"
    )

if errors:
    for error in errors:
        sys.stderr.write(error + "\n")
    sys.exit(1)
PY

python3 "$root/scripts/update-prices.py" --check

if [[ "$mode" == "check-only" ]]; then
    echo "PASS: release checks succeeded for $release_version (build $build_number, channel $channel)"
    exit 0
fi

if [[ -n "${TOKEN_TAKEN_SIGNING_IDENTITY:-}" ]]; then
    identity="$TOKEN_TAKEN_SIGNING_IDENTITY"
else
    identities_output="$(security find-identity -v -p codesigning)"
    identity="$(python3 - "$team_id" "$identities_output" <<'PY'
import re
import sys

team_id = sys.argv[1]
output = sys.argv[2]
pattern = re.compile(
    r'^\s*\d+\)\s+([0-9A-Fa-f]{40})\s+"Developer ID Application:.*\('
    + re.escape(team_id)
    + r'\)"\s*$'
)
matches = []
for line in output.splitlines():
    match = pattern.match(line)
    if match:
        matches.append((match.group(1).upper(), line.strip()))

if len(matches) == 0:
    sys.stderr.write(f"No valid 'Developer ID Application' identity found for team {team_id}\n")
    sys.exit(1)
if len(matches) > 1:
    sys.stderr.write(
        f"Multiple 'Developer ID Application' identities found for team {team_id}; "
        "set TOKEN_TAKEN_SIGNING_IDENTITY explicitly:\n"
    )
    for _, line in matches:
        sys.stderr.write(f"  {line}\n")
    sys.exit(1)

print(matches[0][0])
PY
)"
fi

if [[ -n "${TOKEN_TAKEN_ARTIFACTS_ROOT:-}" ]]; then
    case "$TOKEN_TAKEN_ARTIFACTS_ROOT" in
        /*) artifacts="$TOKEN_TAKEN_ARTIFACTS_ROOT" ;;
        *) echo "TOKEN_TAKEN_ARTIFACTS_ROOT must be an absolute path" >&2; exit 1 ;;
    esac
else
    common_dir="$(git -C "$root" rev-parse --path-format=absolute --git-common-dir)"
    common_dir="$(cd "$common_dir" && pwd -P)"
    checkout="$(dirname "$common_dir")"
    artifacts="$(dirname "$checkout")"
fi
mkdir -p "$artifacts"
artifacts="$(cd "$artifacts" && pwd -P)"
case "$artifacts/" in
    "$root/"*) echo "Release artifacts must be outside the source tree" >&2; exit 1 ;;
esac

release_dir="$artifacts/local-packages/token-taken/$release_version-$build_number"
derived_data="$release_dir/DerivedData"
stage="$release_dir/DMG"
dmg="$artifacts/local-packages/TokenTaken-$release_version-$build_number.dmg"
mkdir -p "$release_dir"

"$root/scripts/fetch-engine.sh"
(cd "$root" && xcodegen generate)
xcodebuild \
    -project "$root/TokenTaken.xcodeproj" \
    -scheme TokenTaken \
    -configuration Release \
    -derivedDataPath "$derived_data" \
    ARCHS="arm64" \
    ONLY_ACTIVE_ARCH=NO \
    DEVELOPMENT_TEAM="$team_id" \
    CODE_SIGN_IDENTITY="$identity" \
    CODE_SIGN_STYLE=Manual \
    CODE_SIGNING_ALLOWED=YES \
    CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
    ENABLE_HARDENED_RUNTIME=YES \
    TOKEN_TAKEN_RELEASE_VERSION="$release_version" \
    build

app="$derived_data/Build/Products/Release/Token Taken.app"
framework="$app/Contents/Frameworks/TokenTakenKit.framework"
cli="$app/Contents/Helpers/token-taken"
tokscale="$app/Contents/Helpers/tokscale"
for product in "$app" "$framework" "$cli" "$tokscale"; do
    if [[ ! -e "$product" ]]; then
        echo "Missing release product: $product" >&2
        exit 1
    fi
done

info_plist="$app/Contents/Info.plist"
actual_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$info_plist")"
actual_release_version="$(/usr/libexec/PlistBuddy -c 'Print :TokenTakenReleaseVersion' "$info_plist")"
actual_build="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$info_plist")"
if [[ "$actual_version" != "$version" ]]; then
    echo "$info_plist CFBundleShortVersionString ($actual_version) differs from expected ($version)" >&2
    exit 1
fi
if [[ "$actual_release_version" != "$release_version" ]]; then
    echo "$info_plist TokenTakenReleaseVersion ($actual_release_version) differs from expected ($release_version)" >&2
    exit 1
fi
if [[ "$actual_build" != "$build_number" ]]; then
    echo "$info_plist CFBundleVersion ($actual_build) differs from expected ($build_number)" >&2
    exit 1
fi

# The app ships for Apple silicon only (ADR-0012); a stray Intel slice doubles the download.
for binary in "$app/Contents/MacOS/Token Taken" "$framework/Versions/A/TokenTakenKit" "$cli" "$tokscale"; do
    archs="$(lipo -archs "$binary")"
    if [[ "$archs" != "arm64" ]]; then
        echo "$binary reports '$archs'; the release must be arm64 only" >&2
        exit 1
    fi
done

# Release binaries are stripped (project.yml); a stripped executable keeps no local
# symbol table, so a large `nm -a` dump means stripping did not run.
main_executable="$app/Contents/MacOS/Token Taken"
# Count defined symbols only (nm -U); imported symbols stay after stripping (about 1,700 today).
symbol_lines="$(nm -a -U "$main_executable" 2>/dev/null | wc -l | tr -d ' ')"
if [[ "$symbol_lines" -ge 200 ]]; then
    echo "$main_executable still defines $symbol_lines symbols; release binaries must be stripped" >&2
    exit 1
fi

# dSYMs stay beside the package so crash reports remain symbolicated after stripping.
products="$derived_data/Build/Products/Release"
mkdir -p "$release_dir/dSYMs"
dsym_count=0
for dsym in "$products"/*.dSYM; do
    if [[ -d "$dsym" ]]; then
        ditto "$dsym" "$release_dir/dSYMs/$(basename "$dsym")"
        dsym_count=$((dsym_count + 1))
    fi
done
if [[ "$dsym_count" -eq 0 ]]; then
    echo "No dSYMs found in $products; stripped release binaries need them for symbolication" >&2
    exit 1
fi

codesign --force --options runtime --timestamp --sign "$identity" "$framework"
codesign --force --options runtime --timestamp \
    --entitlements "$root/TokenTakenCLI/TokenTakenCLI.entitlements" \
    --sign "$identity" "$cli"
codesign --force --options runtime --timestamp --sign "$identity" "$tokscale"
codesign --force --options runtime --timestamp \
    --entitlements "$root/TokenTaken/TokenTaken.entitlements" \
    --sign "$identity" "$app"
codesign --verify --deep --strict "$app"

# The iCloud container entitlement is only valid together with this profile.
embedded_profile="$app/Contents/embedded.provisionprofile"
if [[ ! -f "$embedded_profile" ]]; then
    echo "Missing embedded Developer ID provisioning profile: $embedded_profile" >&2
    exit 1
fi
# A command-line PROVISIONING_PROFILE_SPECIFIER would apply to every target, so the
# profile name lives only on the app target in project.yml.
container="iCloud.io.github.elijah7x.TokenTaken"
entitlements_output="$(codesign -d --entitlements - "$app" 2>/dev/null)"
if [[ "$entitlements_output" != *"$container"* ]]; then
    echo "Signed app is missing the iCloud container entitlement: $container" >&2
    exit 1
fi
profile_output="$(security cms -D -i "$embedded_profile" 2>/dev/null)"
if [[ "$profile_output" != *"$container"* ]]; then
    echo "Embedded profile does not grant the iCloud container: $container" >&2
    exit 1
fi

app_kb="$(du -sk "$app" | awk '{print $1}')"
if [[ "$app_kb" -gt 102400 ]]; then
    echo "App bundle exceeds 100 MB limit (${app_kb} KB): $app" >&2
    exit 1
fi

rm -rf "$stage"
mkdir -p "$stage"
ditto "$app" "$stage/Token Taken.app"
cp "$root/LICENSE" "$stage/LICENSE"
cp "$root/THIRD_PARTY_NOTICES.md" "$stage/THIRD_PARTY_NOTICES.md"
ln -s /Applications "$stage/Applications"
rm -f "$dmg"
diskutil image create from --format ULMO --volumeName "Token Taken" "$stage" "$dmg"

feed="$release_dir/updates.json"
update_base_url="${TOKEN_TAKEN_UPDATE_BASE_URL:-https://elijah.ac.cn/token-taken/releases/v$version-$build_number}"
feed_args=(
    --dmg "$dmg"
    --version "$version"
    --build "$build_number"
    --base-url "$update_base_url"
    --output "$feed"
)
extracted_notes=""
if [[ -n "${TOKEN_TAKEN_RELEASE_NOTES:-}" ]]; then
    feed_args+=(--notes-file "$TOKEN_TAKEN_RELEASE_NOTES")
else
    candidate_notes="$release_dir/release-notes-$release_version.md"
    python3 "$root/scripts/build-changelog.py" --section "$release_version" >"$candidate_notes"
    if [[ ! -s "$candidate_notes" ]]; then
        rm -f "$candidate_notes"
        echo "Extracted CHANGELOG.md section for $release_version is empty" >&2
        exit 1
    fi
    extracted_notes="$candidate_notes"
    feed_args+=(--notes-file "$extracted_notes")
fi

if [[ $wait_for_notarization -eq 1 ]]; then
    xcrun notarytool submit "$dmg" --keychain-profile "$profile" --wait
    xcrun stapler staple "$dmg"
    xcrun stapler validate "$dmg"

    if [[ "$channel" == "stable" ]]; then
        feed_path="$(python3 "$root/scripts/make-update-feed.py" "${feed_args[@]}")"
        echo "Update feed: $feed_path"
    else
        dmg_sha256="$(shasum -a 256 "$dmg" | awk '{print $1}')"
        echo "Note: updates.json is Stable-only and was not generated for this $channel release."
        echo "Update channel: $channel"
        echo "Recommended GitHub prerelease tag: v$release_version"
        echo "Reminder: publish this release on GitHub Releases with --prerelease."
        echo "DMG SHA-256: $dmg_sha256"
    fi
else
    xcrun notarytool submit "$dmg" --keychain-profile "$profile" --no-wait
    echo "Notarization was submitted without waiting. After acceptance, run:"
    echo "  xcrun stapler staple \"$dmg\""
    echo "  xcrun stapler validate \"$dmg\""
    if [[ "$channel" == "stable" ]]; then
        printf '  python3 %q' "$root/scripts/make-update-feed.py"
        printf ' %q' "${feed_args[@]}"
        printf '\n'
    else
        echo "  shasum -a 256 \"$dmg\""
        echo "Note: updates.json is Stable-only and is not generated for $channel releases."
        echo "Update channel: $channel"
        echo "Recommended GitHub prerelease tag: v$release_version"
        echo "Reminder: after stapling, publish this release on GitHub Releases with --prerelease."
    fi
fi

if [[ -n "$extracted_notes" ]]; then
    echo "Release notes: $extracted_notes"
fi

echo "Release artifact: $dmg"
