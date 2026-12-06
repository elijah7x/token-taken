#!/usr/bin/env python3
"""Extract and validate bilingual release-note sections from CHANGELOG.md.

Usage:
    python3 scripts/build-changelog.py --section 0.6.0
    python3 scripts/build-changelog.py --section 0.7.0-preview.1
    python3 scripts/build-changelog.py --check 0.6.0
"""

import argparse
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_CHANGELOG = ROOT / "CHANGELOG.md"

SECTION_HEADER_RE = re.compile(r"^##\s+\[([^\]]+)\](?:\s*-\s*.*|\s*)$")
ANY_H2_RE = re.compile(r"^##(?:\s|$)")
PROMOTABLE_HEADING_RE = re.compile(r"^(#{3,})(\s+.*)$")
FENCE_RE = re.compile(r"^(`{3,}|~{3,})")

LANGUAGE_CATEGORIES = {
    "English": frozenset({"New features", "Refinements", "Bug fixes"}),
    "简体中文": frozenset({"新功能", "优化改进", "问题修复"}),
}


def parse_args(argv):
    parser = argparse.ArgumentParser(
        description="Extract or validate a release section from CHANGELOG.md."
    )
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument(
        "--section",
        metavar="VERSION",
        help="Extract ## [VERSION], promote ###+ headings one level, and print to stdout.",
    )
    mode.add_argument(
        "--check",
        metavar="VERSION",
        help="Validate that ## [VERSION] has non-empty English and 简体中文 sections.",
    )
    parser.add_argument(
        "--changelog",
        default=str(DEFAULT_CHANGELOG),
        help="Path to CHANGELOG.md (default: repository CHANGELOG.md).",
    )
    return parser.parse_args(argv)


def extract_raw_section(text, version):
    """Return the raw lines inside ## [<version>] or None if the section is missing."""
    lines = text.splitlines()
    collecting = False
    collected = []
    in_fence = False
    fence_char = ""
    fence_len = 0

    for line in lines:
        stripped = line.lstrip()
        fence_match = FENCE_RE.match(stripped)
        if fence_match:
            marker = fence_match.group(1)
            if not in_fence:
                in_fence = True
                fence_char = marker[0]
                fence_len = len(marker)
            elif marker[0] == fence_char and len(marker) >= fence_len:
                in_fence = False
                fence_char = ""
                fence_len = 0

        if not in_fence:
            if not collecting:
                match = SECTION_HEADER_RE.match(line)
                if match and match.group(1).strip() == version:
                    collecting = True
                continue
            if ANY_H2_RE.match(line):
                break

        if collecting:
            collected.append(line)

    if not collecting:
        return None
    return collected


def strip_outer_blank_lines(lines):
    start = 0
    end = len(lines)
    while start < end and lines[start].strip() == "":
        start += 1
    while end > start and lines[end - 1].strip() == "":
        end -= 1
    return lines[start:end]


def promote_headings(lines):
    """Promote ### and deeper ATX headings by one level outside fenced code blocks."""
    promoted = []
    in_fence = False
    fence_char = ""
    fence_len = 0

    for line in lines:
        stripped = line.lstrip()
        fence_match = FENCE_RE.match(stripped)
        if fence_match:
            marker = fence_match.group(1)
            if not in_fence:
                in_fence = True
                fence_char = marker[0]
                fence_len = len(marker)
            elif marker[0] == fence_char and len(marker) >= fence_len:
                in_fence = False
                fence_char = ""
                fence_len = 0
            promoted.append(line)
            continue

        if not in_fence:
            heading_match = PROMOTABLE_HEADING_RE.match(line)
            if heading_match:
                hashes, rest = heading_match.groups()
                promoted.append(hashes[1:] + rest)
                continue

        promoted.append(line)

    return promoted


def validate_section(lines, version):
    """Return a list of validation errors for the raw lines of ## [<version>]."""
    errors = []
    trimmed = strip_outer_blank_lines(lines)
    if not trimmed:
        return ["section [%s] is empty" % version]

    current_lang = None
    current_category = None
    seen_langs = set()
    lang_categories = {}
    lang_bullets = {}
    category_bullets = {}

    for line in trimmed:
        stripped = line.strip()
        if not stripped:
            continue

        if line.startswith("### ") and not line.startswith("####"):
            lang = line[4:].strip()
            if lang not in LANGUAGE_CATEGORIES:
                errors.append(
                    "section [%s]: unexpected language heading '### %s'" % (version, lang)
                )
                current_lang = None
                current_category = None
                continue
            if lang in seen_langs:
                errors.append(
                    "section [%s]: duplicate language heading '### %s'" % (version, lang)
                )
            seen_langs.add(lang)
            current_lang = lang
            current_category = None
            lang_categories.setdefault(lang, [])
            lang_bullets.setdefault(lang, 0)
            continue

        if line.startswith("#### ") and not line.startswith("#####"):
            category = line[5:].strip()
            if current_lang is None:
                errors.append(
                    "section [%s]: category heading '#### %s' appears outside a language section"
                    % (version, category)
                )
                continue
            allowed = LANGUAGE_CATEGORIES[current_lang]
            if category not in allowed:
                errors.append(
                    "section [%s]: invalid category '#### %s' under %s (expected one of: %s)"
                    % (version, category, current_lang, ", ".join(sorted(allowed)))
                )
                current_category = None
                continue
            if category in lang_categories[current_lang]:
                errors.append(
                    "section [%s]: duplicate category '#### %s' under %s"
                    % (version, category, current_lang)
                )
            else:
                lang_categories[current_lang].append(category)
            current_category = category
            category_bullets.setdefault((current_lang, category), 0)
            continue

        if re.match(r"^-\s+\S", stripped):
            if current_lang is None:
                errors.append(
                    "section [%s]: bullet appears outside a language section" % version
                )
            elif current_category is None:
                errors.append(
                    "section [%s]: bullet appears under %s without a category heading"
                    % (version, current_lang)
                )
            else:
                lang_bullets[current_lang] += 1
                category_bullets[(current_lang, current_category)] += 1

    for lang in ("English", "简体中文"):
        if lang not in seen_langs:
            errors.append("section [%s]: missing '### %s' section" % (version, lang))
            continue
        categories = lang_categories.get(lang, [])
        if not categories:
            errors.append(
                "section [%s]: '### %s' must contain at least one valid category heading"
                % (version, lang)
            )
        if lang_bullets.get(lang, 0) == 0:
            errors.append(
                "section [%s]: '### %s' must contain at least one bullet item"
                % (version, lang)
            )
        for category in categories:
            if category_bullets.get((lang, category), 0) == 0:
                errors.append(
                    "section [%s]: category '#### %s' under %s has no bullet items"
                    % (version, category, lang)
                )

    return errors


def main(argv):
    args = parse_args(argv)
    changelog_path = Path(args.changelog)
    if not changelog_path.is_file():
        print("error: changelog not found: %s" % changelog_path, file=sys.stderr)
        return 1

    text = changelog_path.read_text(encoding="utf-8")

    if args.section is not None:
        version = args.section.strip()
        raw = extract_raw_section(text, version)
        if raw is None:
            print(
                "error: section [%s] not found in %s" % (version, changelog_path.name),
                file=sys.stderr,
            )
            return 1
        trimmed = strip_outer_blank_lines(raw)
        if not trimmed:
            print(
                "error: section [%s] is empty in %s" % (version, changelog_path.name),
                file=sys.stderr,
            )
            return 1
        promoted = promote_headings(trimmed)
        print("\n".join(promoted))
        return 0

    version = args.check.strip()
    raw = extract_raw_section(text, version)
    if raw is None:
        print(
            "error: section [%s] not found in %s" % (version, changelog_path.name),
            file=sys.stderr,
        )
        return 1

    errors = validate_section(raw, version)
    if errors:
        for err in errors:
            print("error: %s" % err, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
