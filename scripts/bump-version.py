#!/usr/bin/env python3
"""Bump marketing version and build number in Token Taken.

Usage:
    python3 scripts/bump-version.py patch
    python3 scripts/bump-version.py minor --dry-run
    python3 scripts/bump-version.py 0.8.0 --build 50
    python3 scripts/bump-version.py build
    python3 scripts/bump-version.py patch --target ios
"""

import argparse
import re
import subprocess
import sys
from pathlib import Path

DEFAULT_ROOT = Path(__file__).resolve().parent.parent

SEMVER_CORE_RE = re.compile(
    r"\A(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\Z"
)
POSITIVE_INT_RE = re.compile(r"\A[1-9][0-9]*\Z")
RELEASE_TAG_RE = re.compile(
    r"\Av((?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*))"
    r"(?:-(beta|preview)\.([1-9][0-9]*))?\Z"
)
CLI_VERSION_LINE_RE = re.compile(
    r'\A(?P<prefix>[ \t]*static[ \t]+let[ \t]+version[ \t]*=[ \t]*")'
    r'(?P<value>[^"]*)'
    r'(?P<suffix>"[ \t]*(?://.*)?)\Z'
)
BUMP_ACTIONS = frozenset({"patch", "minor", "major", "build"})


def parse_args(argv):
    parser = argparse.ArgumentParser(
        description="Bump MARKETING_VERSION and CURRENT_PROJECT_VERSION in Token Taken."
    )
    parser.add_argument(
        "action",
        help="One of 'patch', 'minor', 'major', 'build', or an explicit X.Y.Z SemVer string.",
    )
    parser.add_argument(
        "--target",
        choices=("macos", "ios"),
        default="macos",
        help="Target project to update (default: macos).",
    )
    parser.add_argument(
        "--build",
        default=None,
        help="Optional explicit positive integer build number override.",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Print planned version and build changes without writing files.",
    )
    parser.add_argument(
        "--root",
        default=str(DEFAULT_ROOT),
        help="Repository root directory (default: parent of scripts/).",
    )
    parser.add_argument(
        "--skip-git-tag-check",
        action="store_true",
        help="Skip Git release-tag monotonicity checks.",
    )
    return parser.parse_args(argv)


def parse_semver_core(version):
    parts = version.split(".")
    return (int(parts[0]), int(parts[1]), int(parts[2]))


def split_line_ending(raw_line):
    if raw_line.endswith("\r\n"):
        return raw_line[:-2], "\r\n"
    if raw_line.endswith("\n"):
        return raw_line[:-1], "\n"
    return raw_line, ""


def yaml_setting_pattern(key):
    return re.compile(
        r"\A(?P<prefix>[ \t]*"
        + re.escape(key)
        + r"[ \t]*:[ \t]*)(?:"
        + r'"(?P<dval>[^"]*)"'
        + r"|'(?P<sval>[^']*)'"
        + r"|(?P<uval>[^#\"']*?)"
        + r")(?P<suffix>[ \t]*(?:#.*)?)\Z"
    )


def extract_yaml_setting(text, key, source_name):
    pattern = yaml_setting_pattern(key)
    matches = []
    for raw_line in text.splitlines():
        match = pattern.match(raw_line)
        if match:
            value = match.group("dval")
            if value is None:
                value = match.group("sval")
            if value is None:
                value = match.group("uval")
            matches.append(value)
    if len(matches) == 0:
        raise ValueError("Could not find %s in %s" % (key, source_name))
    if len(matches) > 1:
        raise ValueError("Found multiple %s entries in %s" % (key, source_name))
    return matches[0]


def replace_yaml_setting(text, key, new_value, source_name):
    pattern = yaml_setting_pattern(key)
    updated_lines = []
    count = 0
    for raw_line in text.splitlines(keepends=True):
        body, eol = split_line_ending(raw_line)
        match = pattern.match(body)
        if match:
            count += 1
            if match.group("dval") is not None:
                quote = '"'
            elif match.group("sval") is not None:
                quote = "'"
            else:
                quote = ""
            updated_lines.append(
                "%s%s%s%s%s%s"
                % (
                    match.group("prefix"),
                    quote,
                    new_value,
                    quote,
                    match.group("suffix"),
                    eol,
                )
            )
        else:
            updated_lines.append(raw_line)
    if count == 0:
        raise ValueError("Could not find %s in %s" % (key, source_name))
    if count > 1:
        raise ValueError("Found multiple %s entries in %s" % (key, source_name))
    return "".join(updated_lines)


def extract_cli_version(text, source_name):
    matches = []
    for raw_line in text.splitlines():
        match = CLI_VERSION_LINE_RE.match(raw_line)
        if match:
            matches.append(match.group("value"))
    if len(matches) == 0:
        raise ValueError("Could not find CLI version in %s" % source_name)
    if len(matches) > 1:
        raise ValueError("Found multiple CLI version entries in %s" % source_name)
    return matches[0]


def replace_cli_version(text, new_version, source_name):
    updated_lines = []
    count = 0
    for raw_line in text.splitlines(keepends=True):
        body, eol = split_line_ending(raw_line)
        match = CLI_VERSION_LINE_RE.match(body)
        if match:
            count += 1
            updated_lines.append(
                "%s%s%s%s"
                % (match.group("prefix"), new_version, match.group("suffix"), eol)
            )
        else:
            updated_lines.append(raw_line)
    if count == 0:
        raise ValueError("Could not find CLI version in %s" % source_name)
    if count > 1:
        raise ValueError("Found multiple CLI version entries in %s" % source_name)
    return "".join(updated_lines)


def inspect_git_release_tags(root):
    """Return (highest_stable, highest_build) across valid macOS release tags.

    highest_stable is (semver_tuple, tag_name) or None.
    highest_build is (build_int, tag_name) or None.
    """
    tag_proc = subprocess.run(
        ["git", "-C", str(root), "tag", "--list"],
        capture_output=True,
        text=True,
    )
    if tag_proc.returncode != 0:
        detail = tag_proc.stderr.strip() or "unknown git error"
        raise RuntimeError("git tag --list failed: %s" % detail)

    highest_stable = None
    highest_build = None

    for raw_tag in tag_proc.stdout.splitlines():
        tag = raw_tag.strip()
        if not tag:
            continue
        match = RELEASE_TAG_RE.fullmatch(tag)
        if not match:
            continue

        core_tuple = parse_semver_core(match.group(1))
        channel = match.group(2)
        if channel is None:
            if highest_stable is None or core_tuple > highest_stable[0]:
                highest_stable = (core_tuple, tag)

        show_proc = subprocess.run(
            ["git", "-C", str(root), "show", "%s:project.yml" % tag],
            capture_output=True,
            text=True,
        )
        if show_proc.returncode != 0:
            stderr = show_proc.stderr.strip()
            if (
                "does not exist" in stderr
                or "exists on disk, but not in" in stderr
            ):
                continue
            raise RuntimeError(
                "git show %s:project.yml failed: %s"
                % (tag, stderr or "unknown git error")
            )

        try:
            tag_build_str = extract_yaml_setting(
                show_proc.stdout, "CURRENT_PROJECT_VERSION", "%s:project.yml" % tag
            )
        except ValueError:
            continue

        if re.fullmatch(r"\A[0-9]+\Z", tag_build_str):
            tag_build = int(tag_build_str)
            if highest_build is None or tag_build > highest_build[0]:
                highest_build = (tag_build, tag)

    return highest_stable, highest_build


def main(argv):
    args = parse_args(argv)
    action = args.action

    if action not in BUMP_ACTIONS and not SEMVER_CORE_RE.fullmatch(action):
        print(
            "error: action must be patch, minor, major, build, or strict 3-part "
            "SemVer X.Y.Z without leading zeros: %s" % action,
            file=sys.stderr,
        )
        return 2

    if args.build is not None and not POSITIVE_INT_RE.fullmatch(args.build):
        print(
            "error: --build must be a positive integer without leading zeros: %s"
            % args.build,
            file=sys.stderr,
        )
        return 2

    root = Path(args.root).resolve()
    if args.target == "macos":
        project_rel = "project.yml"
        project_path = root / "project.yml"
        cli_rel = "TokenTakenCLI/main.swift"
        cli_path = root / "TokenTakenCLI" / "main.swift"
        if not project_path.is_file():
            print("error: %s not found at %s" % (project_rel, project_path), file=sys.stderr)
            return 1
        if not cli_path.is_file():
            print("error: %s not found at %s" % (cli_rel, cli_path), file=sys.stderr)
            return 1
    else:
        project_rel = "ios/project.yml"
        project_path = root / "ios" / "project.yml"
        cli_rel = None
        cli_path = None
        if not project_path.is_file():
            print("error: %s not found at %s" % (project_rel, project_path), file=sys.stderr)
            return 1

    project_text = project_path.read_text(encoding="utf-8")
    try:
        current_version = extract_yaml_setting(
            project_text, "MARKETING_VERSION", project_rel
        )
        current_build_str = extract_yaml_setting(
            project_text, "CURRENT_PROJECT_VERSION", project_rel
        )
    except ValueError as exc:
        print("error: %s" % exc, file=sys.stderr)
        return 1

    if not SEMVER_CORE_RE.fullmatch(current_version):
        print(
            "error: MARKETING_VERSION in %s must be strict 3-part SemVer X.Y.Z "
            "without leading zeros: %s" % (project_rel, current_version),
            file=sys.stderr,
        )
        return 1

    if not POSITIVE_INT_RE.fullmatch(current_build_str):
        print(
            "error: CURRENT_PROJECT_VERSION in %s must be a positive integer "
            "without leading zeros: %s" % (project_rel, current_build_str),
            file=sys.stderr,
        )
        return 1

    cli_text = None
    if args.target == "macos":
        cli_text = cli_path.read_text(encoding="utf-8")
        try:
            cli_version = extract_cli_version(cli_text, cli_rel)
        except ValueError as exc:
            print("error: %s" % exc, file=sys.stderr)
            return 1
        if cli_version != current_version:
            print(
                "error: %s version (%s) differs from MARKETING_VERSION (%s)"
                % (cli_rel, cli_version, current_version),
                file=sys.stderr,
            )
            return 1

    cur_tuple = parse_semver_core(current_version)
    cur_build = int(current_build_str)

    if action == "patch":
        next_tuple = (cur_tuple[0], cur_tuple[1], cur_tuple[2] + 1)
    elif action == "minor":
        next_tuple = (cur_tuple[0], cur_tuple[1] + 1, 0)
    elif action == "major":
        next_tuple = (cur_tuple[0] + 1, 0, 0)
    elif action == "build":
        next_tuple = cur_tuple
    else:
        next_tuple = parse_semver_core(action)
        if next_tuple <= cur_tuple:
            print(
                "error: explicit version %s must be strictly greater than "
                "current version %s" % (action, current_version),
                file=sys.stderr,
            )
            return 1

    next_version = "%d.%d.%d" % next_tuple

    if args.build is not None:
        next_build = int(args.build)
        if next_build <= cur_build:
            print(
                "error: --build (%d) must be strictly greater than current build (%d)"
                % (next_build, cur_build),
                file=sys.stderr,
            )
            return 1
    else:
        next_build = cur_build + 1

    if args.target == "macos" and not args.skip_git_tag_check and (root / ".git").exists():
        try:
            highest_stable, highest_build = inspect_git_release_tags(root)
        except RuntimeError as exc:
            print("error: %s" % exc, file=sys.stderr)
            return 1

        if action != "build" and highest_stable is not None and next_tuple <= highest_stable[0]:
            print(
                "error: next version %s must be strictly greater than highest "
                "existing stable tag %s" % (next_version, highest_stable[1]),
                file=sys.stderr,
            )
            return 1

        if highest_build is not None and next_build <= highest_build[0]:
            print(
                "error: next build %d must be strictly greater than highest "
                "existing release tag build %d (%s)"
                % (next_build, highest_build[0], highest_build[1]),
                file=sys.stderr,
            )
            return 1

    try:
        updated_project = replace_yaml_setting(
            project_text, "MARKETING_VERSION", next_version, project_rel
        )
        updated_project = replace_yaml_setting(
            updated_project, "CURRENT_PROJECT_VERSION", str(next_build), project_rel
        )
        updated_cli = None
        if args.target == "macos":
            updated_cli = replace_cli_version(cli_text, next_version, cli_rel)
    except ValueError as exc:
        print("error: %s" % exc, file=sys.stderr)
        return 1

    if not args.dry_run:
        project_path.write_text(updated_project, encoding="utf-8")
        if args.target == "macos" and updated_cli != cli_text:
            cli_path.write_text(updated_cli, encoding="utf-8")

    prefix = "[dry-run] " if args.dry_run else ""
    print(
        "%s%s: %s (%d) -> %s (%d)"
        % (prefix, args.target, current_version, cur_build, next_version, next_build)
    )
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
