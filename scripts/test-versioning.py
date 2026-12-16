#!/usr/bin/env python3
"""Unit tests for Token Taken versioning and release guard scripts.

Run:
    python3 scripts/test-versioning.py
"""

import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
SCRIPTS_DIR = REPO_ROOT / "scripts"
BUMP_SCRIPT = SCRIPTS_DIR / "bump-version.py"
FEED_SCRIPT = SCRIPTS_DIR / "make-update-feed.py"
RELEASE_SCRIPT = SCRIPTS_DIR / "release.sh"
CHANGELOG_SCRIPT = SCRIPTS_DIR / "build-changelog.py"
PRICES_SCRIPT = SCRIPTS_DIR / "update-prices.py"

RELEASE_ENV_KEYS = (
    "TOKEN_TAKEN_TEAM_ID",
    "NOTARY_PROFILE",
    "TOKEN_TAKEN_RELEASE_VERSION",
    "TOKEN_TAKEN_RELEASE_NOTES",
    "TOKEN_TAKEN_ALLOW_DIRTY",
    "TOKEN_TAKEN_SIGNING_IDENTITY",
    "TOKEN_TAKEN_ARTIFACTS_ROOT",
)


def run_cmd(args, cwd=None, env=None):
    return subprocess.run(
        args,
        cwd=str(cwd) if cwd is not None else None,
        env=env,
        capture_output=True,
        text=True,
    )


def init_git_repo(repo_dir):
    for cmd in (
        ["git", "init"],
        ["git", "config", "user.name", "Token Taken Test"],
        ["git", "config", "user.email", "test@example.com"],
        ["git", "config", "commit.gpgsign", "false"],
        ["git", "config", "tag.gpgsign", "false"],
    ):
        proc = run_cmd(cmd, cwd=repo_dir)
        if proc.returncode != 0:
            raise AssertionError("git setup failed (%s): %s" % (cmd, proc.stderr))


def git_commit_all(repo_dir, message):
    add_proc = run_cmd(["git", "add", "-A"], cwd=repo_dir)
    if add_proc.returncode != 0:
        raise AssertionError("git add failed: %s" % add_proc.stderr)
    commit_proc = run_cmd(
        ["git", "commit", "--allow-empty", "-m", message], cwd=repo_dir
    )
    if commit_proc.returncode != 0:
        raise AssertionError("git commit failed: %s" % commit_proc.stderr)


def git_tag(repo_dir, tag_name, annotated=False, force=False):
    cmd = ["git", "tag"]
    if force:
        cmd.append("-f")
    if annotated:
        cmd.extend(["-a", tag_name, "-m", "Release %s" % tag_name])
    else:
        cmd.append(tag_name)
    proc = run_cmd(cmd, cwd=repo_dir)
    if proc.returncode != 0:
        raise AssertionError("git tag failed (%s): %s" % (tag_name, proc.stderr))


def render_macos_project_yml(version, build, with_comments=False):
    v_comment = "  # marketing version" if with_comments else ""
    b_comment = "  # build number" if with_comments else ""
    return (
        "name: TokenTaken\n"
        "settings:\n"
        "  base:\n"
        '    SWIFT_VERSION: "6.0"\n'
        '    MARKETING_VERSION: "%s"%s\n'
        '    TOKEN_TAKEN_RELEASE_VERSION: "$(MARKETING_VERSION)"\n'
        '    CURRENT_PROJECT_VERSION: "%s"%s\n'
        % (version, v_comment, build, b_comment)
    )


def render_ios_project_yml(version, build):
    return (
        "name: TokenTakenMobile\n"
        "settings:\n"
        "  base:\n"
        '    SWIFT_VERSION: "6.0"\n'
        '    MARKETING_VERSION: "%s"\n'
        '    CURRENT_PROJECT_VERSION: "%s"\n'
        % (version, build)
    )


def render_cli_main_swift(version, with_comment=False):
    comment = " // synced" if with_comment else ""
    return (
        "import Foundation\n\n"
        "enum CLI {\n"
        "    // Keep in step with MARKETING_VERSION in project.yml.\n"
        '    static let version = "%s"%s\n'
        "    static let schemaVersion = 1\n"
        "}\n"
        % (version, comment)
    )


def render_changelog_section(version):
    return (
        "## [%s] - 2026-12-07\n\n"
        "### English\n\n"
        "#### Refinements\n\n"
        "- Verified versioning and release checks for %s.\n\n"
        "### 简体中文\n\n"
        "#### 优化改进\n\n"
        "- 验证 %s 的版本与发布守卫流程。\n"
        % (version, version, version)
    )


def render_changelog(versions):
    sections = "\n".join(render_changelog_section(v) for v in versions)
    return "# Changelog\n\n## [Unreleased]\n\n" + sections


class BumpVersionTests(unittest.TestCase):
    def make_repo(
        self,
        macos_version="0.6.1",
        macos_build="41",
        cli_version=None,
        ios_version="0.1.0",
        ios_build="1",
        with_git=True,
        with_comments=False,
    ):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        (root / "TokenTakenCLI").mkdir(parents=True)
        (root / "ios").mkdir(parents=True)
        (root / "project.yml").write_text(
            render_macos_project_yml(macos_version, macos_build, with_comments),
            encoding="utf-8",
        )
        (root / "TokenTakenCLI" / "main.swift").write_text(
            render_cli_main_swift(
                macos_version if cli_version is None else cli_version,
                with_comments,
            ),
            encoding="utf-8",
        )
        (root / "ios" / "project.yml").write_text(
            render_ios_project_yml(ios_version, ios_build),
            encoding="utf-8",
        )
        if with_git:
            init_git_repo(root)
            git_commit_all(root, "Initial fixture")
        return root

    def run_bump(self, root, *args):
        return run_cmd(
            [sys.executable, str(BUMP_SCRIPT), *args, "--root", str(root)]
        )

    def test_patch_bump_preserves_formatting_and_updates_cli(self):
        root = self.make_repo(with_comments=True)
        ios_before = (root / "ios" / "project.yml").read_text(encoding="utf-8")

        proc = self.run_bump(root, "patch")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(proc.stdout.strip(), "macos: 0.6.1 (41) -> 0.6.2 (42)")

        project_text = (root / "project.yml").read_text(encoding="utf-8")
        self.assertIn('    MARKETING_VERSION: "0.6.2"  # marketing version\n', project_text)
        self.assertIn('    CURRENT_PROJECT_VERSION: "42"  # build number\n', project_text)
        self.assertIn('    TOKEN_TAKEN_RELEASE_VERSION: "$(MARKETING_VERSION)"\n', project_text)

        cli_text = (root / "TokenTakenCLI" / "main.swift").read_text(encoding="utf-8")
        self.assertIn('    static let version = "0.6.2" // synced\n', cli_text)
        self.assertEqual(
            (root / "ios" / "project.yml").read_text(encoding="utf-8"), ios_before
        )

    def test_minor_and_major_bumps(self):
        root = self.make_repo("0.6.1", "41")

        minor = self.run_bump(root, "minor")
        self.assertEqual(minor.returncode, 0, minor.stderr)
        self.assertEqual(minor.stdout.strip(), "macos: 0.6.1 (41) -> 0.7.0 (42)")
        self.assertIn(
            'MARKETING_VERSION: "0.7.0"',
            (root / "project.yml").read_text(encoding="utf-8"),
        )
        self.assertIn(
            'static let version = "0.7.0"',
            (root / "TokenTakenCLI" / "main.swift").read_text(encoding="utf-8"),
        )

        major = self.run_bump(root, "major")
        self.assertEqual(major.returncode, 0, major.stderr)
        self.assertEqual(major.stdout.strip(), "macos: 0.7.0 (42) -> 1.0.0 (43)")
        self.assertIn(
            'MARKETING_VERSION: "1.0.0"',
            (root / "project.yml").read_text(encoding="utf-8"),
        )
        self.assertIn(
            'CURRENT_PROJECT_VERSION: "43"',
            (root / "project.yml").read_text(encoding="utf-8"),
        )

    def test_build_only_bump_keeps_version(self):
        root = self.make_repo("0.6.1", "41")
        cli_before = (root / "TokenTakenCLI" / "main.swift").read_text(encoding="utf-8")

        proc = self.run_bump(root, "build")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(proc.stdout.strip(), "macos: 0.6.1 (41) -> 0.6.1 (42)")
        project_text = (root / "project.yml").read_text(encoding="utf-8")
        self.assertIn('MARKETING_VERSION: "0.6.1"', project_text)
        self.assertIn('CURRENT_PROJECT_VERSION: "42"', project_text)
        self.assertEqual(
            (root / "TokenTakenCLI" / "main.swift").read_text(encoding="utf-8"),
            cli_before,
        )

    def test_explicit_version_and_build_override(self):
        root = self.make_repo("0.6.1", "41")

        proc = self.run_bump(root, "0.8.0", "--build", "50")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(proc.stdout.strip(), "macos: 0.6.1 (41) -> 0.8.0 (50)")
        project_text = (root / "project.yml").read_text(encoding="utf-8")
        self.assertIn('MARKETING_VERSION: "0.8.0"', project_text)
        self.assertIn('CURRENT_PROJECT_VERSION: "50"', project_text)
        self.assertIn(
            'static let version = "0.8.0"',
            (root / "TokenTakenCLI" / "main.swift").read_text(encoding="utf-8"),
        )

    def test_dry_run_leaves_files_unchanged(self):
        root = self.make_repo("0.6.1", "41")
        project_before = (root / "project.yml").read_text(encoding="utf-8")
        cli_before = (root / "TokenTakenCLI" / "main.swift").read_text(encoding="utf-8")

        proc = self.run_bump(root, "patch", "--dry-run")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(
            proc.stdout.strip(), "[dry-run] macos: 0.6.1 (41) -> 0.6.2 (42)"
        )
        self.assertEqual(
            (root / "project.yml").read_text(encoding="utf-8"), project_before
        )
        self.assertEqual(
            (root / "TokenTakenCLI" / "main.swift").read_text(encoding="utf-8"),
            cli_before,
        )

    def test_ios_target_ignores_cli_and_macos_tags(self):
        root = self.make_repo(
            macos_version="9.0.0",
            macos_build="999",
            cli_version="0.1.0",  # intentional macOS CLI drift
            ios_version="0.1.0",
            ios_build="1",
        )
        git_tag(root, "v9.0.0")
        macos_before = (root / "project.yml").read_text(encoding="utf-8")
        cli_before = (root / "TokenTakenCLI" / "main.swift").read_text(encoding="utf-8")

        proc = self.run_bump(root, "patch", "--target", "ios")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(proc.stdout.strip(), "ios: 0.1.0 (1) -> 0.1.1 (2)")
        ios_text = (root / "ios" / "project.yml").read_text(encoding="utf-8")
        self.assertIn('MARKETING_VERSION: "0.1.1"', ios_text)
        self.assertIn('CURRENT_PROJECT_VERSION: "2"', ios_text)
        self.assertEqual(
            (root / "project.yml").read_text(encoding="utf-8"), macos_before
        )
        self.assertEqual(
            (root / "TokenTakenCLI" / "main.swift").read_text(encoding="utf-8"),
            cli_before,
        )

        # Reject downgrade on iOS target
        downgrade = self.run_bump(root, "0.1.0", "--target", "ios")
        self.assertNotEqual(downgrade.returncode, 0)

    def test_rejects_invalid_actions_downgrades_and_builds(self):
        root = self.make_repo("0.6.1", "41")
        project_before = (root / "project.yml").read_text(encoding="utf-8")

        for bad_action in (
            "0.7",
            "1",
            "0.7.0.1",
            "01.0.0",
            "0.07.0",
            "0.6.2-beta.1",
            "0.6.1",
            "0.6.0",
            "0.5.9",
        ):
            with self.subTest(action=bad_action):
                proc = self.run_bump(root, bad_action)
                self.assertNotEqual(proc.returncode, 0)

        for bad_build in ("0", "01", "1.2", "41", "40", "abc"):
            with self.subTest(build=bad_build):
                proc = self.run_bump(root, "patch", "--build", bad_build)
                self.assertNotEqual(proc.returncode, 0)

        self.assertEqual(
            (root / "project.yml").read_text(encoding="utf-8"), project_before
        )

    def test_rejects_cli_version_drift(self):
        root = self.make_repo("0.6.1", "41", cli_version="0.6.0")

        for action in ("patch", "build"):
            with self.subTest(action=action):
                proc = self.run_bump(root, action)
                self.assertNotEqual(proc.returncode, 0)
                self.assertIn("differs from MARKETING_VERSION", proc.stderr)

    def test_git_tag_monotonicity_and_legacy_tag_handling(self):
        root = self.make_repo("9.9.9", "999")
        # Legacy ad-hoc tag with huge version and build must be ignored.
        git_tag(root, "v0.1.0-b10-core")
        git_tag(root, "v9.9.9-b10-core")

        # Tag a valid stable release v0.6.2 (build 40) and prerelease v0.7.0-beta.1 (build 42).
        (root / "project.yml").write_text(
            render_macos_project_yml("0.6.2", "40"), encoding="utf-8"
        )
        (root / "TokenTakenCLI" / "main.swift").write_text(
            render_cli_main_swift("0.6.2"), encoding="utf-8"
        )
        git_commit_all(root, "0.6.2")
        git_tag(root, "v0.6.2")

        (root / "project.yml").write_text(
            render_macos_project_yml("0.7.0", "42"), encoding="utf-8"
        )
        (root / "TokenTakenCLI" / "main.swift").write_text(
            render_cli_main_swift("0.7.0"), encoding="utf-8"
        )
        git_commit_all(root, "0.7.0-beta.1")
        git_tag(root, "v0.7.0-beta.1")

        # Move working tree back to 0.6.1 (build 41).
        (root / "project.yml").write_text(
            render_macos_project_yml("0.6.1", "41"), encoding="utf-8"
        )
        (root / "TokenTakenCLI" / "main.swift").write_text(
            render_cli_main_swift("0.6.1"), encoding="utf-8"
        )
        git_commit_all(root, "0.6.1")

        # patch -> 0.6.2 (42) fails on stale stable tag v0.6.2.
        stale_ver = self.run_bump(root, "patch", "--build", "43")
        self.assertNotEqual(stale_ver.returncode, 0)
        self.assertIn("v0.6.2", stale_ver.stderr)

        # minor -> 0.7.0 (42) fails on stale tag build 42 from v0.7.0-beta.1.
        stale_build = self.run_bump(root, "minor")
        self.assertNotEqual(stale_build.returncode, 0)
        self.assertIn("v0.7.0-beta.1", stale_build.stderr)

        # minor --build 43 -> 0.7.0 (43) exceeds both v0.6.2 and build 42, ignoring legacy tags!
        ok = self.run_bump(root, "minor", "--build", "43")
        self.assertEqual(ok.returncode, 0, ok.stderr)
        self.assertEqual(ok.stdout.strip(), "macos: 0.6.1 (41) -> 0.7.0 (43)")

    def test_skip_git_tag_check_and_non_git_dir(self):
        git_repo = self.make_repo("0.6.2", "42")
        git_tag(git_repo, "v0.6.2")
        (git_repo / "project.yml").write_text(
            render_macos_project_yml("0.6.1", "41"), encoding="utf-8"
        )
        (git_repo / "TokenTakenCLI" / "main.swift").write_text(
            render_cli_main_swift("0.6.1"), encoding="utf-8"
        )
        git_commit_all(git_repo, "revert to 0.6.1")

        skipped = self.run_bump(git_repo, "patch", "--skip-git-tag-check")
        self.assertEqual(skipped.returncode, 0, skipped.stderr)
        self.assertEqual(skipped.stdout.strip(), "macos: 0.6.1 (41) -> 0.6.2 (42)")

        non_git = self.make_repo("0.6.1", "41", with_git=False)
        ok = self.run_bump(non_git, "patch")
        self.assertEqual(ok.returncode, 0, ok.stderr)
        self.assertEqual(ok.stdout.strip(), "macos: 0.6.1 (41) -> 0.6.2 (42)")


class MakeUpdateFeedTests(unittest.TestCase):
    def make_feed_inputs(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        work = Path(tmp.name)
        dmg = work / "TokenTaken-0.6.1-41.dmg"
        dmg.write_bytes(b"fake-dmg-content")
        out = work / "updates.json"
        return dmg, out

    def run_feed(
        self,
        dmg,
        out,
        version="0.6.1",
        build="41",
        min_os="26.0",
        base_url="https://elijah.ac.cn/token-taken/releases/v0.6.1-41",
    ):
        return run_cmd(
            [
                sys.executable,
                str(FEED_SCRIPT),
                "--dmg",
                str(dmg),
                "--version",
                version,
                "--build",
                build,
                "--minimum-system-version",
                min_os,
                "--base-url",
                base_url,
                "--output",
                str(out),
            ]
        )

    def test_accepts_valid_stable_version_build_and_min_os(self):
        dmg, out = self.make_feed_inputs()
        proc = self.run_feed(dmg, out, version="0.6.1", build="41", min_os="26.0")
        self.assertEqual(proc.returncode, 0, proc.stderr)

        payload = json.loads(out.read_text(encoding="utf-8"))
        self.assertEqual(payload["schema_version"], 1)
        self.assertEqual(payload["version"], "0.6.1")
        self.assertEqual(payload["build"], "41")
        self.assertEqual(payload["minimum_system_version"], "26.0")
        self.assertEqual(
            payload["sha256"], hashlib.sha256(b"fake-dmg-content").hexdigest()
        )
        self.assertEqual(payload["size"], len(b"fake-dmg-content"))

        proc3 = self.run_feed(dmg, out, version="0.6.1", build="41", min_os="26.0.1")
        self.assertEqual(proc3.returncode, 0, proc3.stderr)
        self.assertEqual(
            json.loads(out.read_text(encoding="utf-8"))["minimum_system_version"],
            "26.0.1",
        )

    def test_rejects_unlisted_download_host(self):
        dmg, out = self.make_feed_inputs()
        proc = self.run_feed(
            dmg,
            out,
            base_url="https://example.com/releases/v0.6.1-41",
        )
        self.assertEqual(proc.returncode, 2)
        self.assertIn("allowed download hosts", proc.stderr)

    def test_rejects_invalid_versions(self):
        dmg, out = self.make_feed_inputs()
        for bad_version in ("0.6", "01.0.0", "0.06.1", "0.6.1-beta.1", "0.6.1-preview.1"):
            with self.subTest(version=bad_version):
                proc = self.run_feed(dmg, out, version=bad_version)
                self.assertEqual(proc.returncode, 2)
                self.assertIn("--version", proc.stderr)

    def test_rejects_invalid_builds(self):
        dmg, out = self.make_feed_inputs()
        for bad_build in ("0", "01", "1.2", "abc"):
            with self.subTest(build=bad_build):
                proc = self.run_feed(dmg, out, build=bad_build)
                self.assertEqual(proc.returncode, 2)
                self.assertIn("--build", proc.stderr)

    def test_rejects_invalid_minimum_system_version(self):
        dmg, out = self.make_feed_inputs()
        for bad_min_os in ("026.0", "26", "26.0.1.2"):
            with self.subTest(min_os=bad_min_os):
                proc = self.run_feed(dmg, out, min_os=bad_min_os)
                self.assertEqual(proc.returncode, 2)
                self.assertIn("--minimum-system-version", proc.stderr)


class ReleaseCheckOnlyTests(unittest.TestCase):
    def make_release_repo(
        self,
        version="0.6.1",
        build="41",
        cli_version=None,
        changelog_versions=None,
    ):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)

        scripts = root / "scripts"
        scripts.mkdir(parents=True)
        for src in (RELEASE_SCRIPT, CHANGELOG_SCRIPT, PRICES_SCRIPT):
            shutil.copy2(src, scripts / src.name)
        kit_cli = REPO_ROOT / "Packages" / "AppUpdateKit" / "CLI" / "update_kit.py"
        dest_kit_cli = root / "Packages" / "AppUpdateKit" / "CLI" / "update_kit.py"
        dest_kit_cli.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(kit_cli, dest_kit_cli)

        (root / "TokenTakenCLI").mkdir(parents=True)
        (root / "TokenTakenKit").mkdir(parents=True)
        (root / "engine").mkdir(parents=True)

        (root / "engine" / "price-snapshot-2026-01-01.json").write_text(
            json.dumps(
                {
                    "version": "test-2026-01-01",
                    "rates": {
                        "gpt-5": {
                            "input": 1.0,
                            "cacheRead": 0.1,
                            "cacheWrite": None,
                            "output": 2.0,
                        }
                    },
                },
                indent=2,
            )
            + "\n",
            encoding="utf-8",
        )
        gen = run_cmd([sys.executable, str(scripts / "update-prices.py")])
        self.assertEqual(gen.returncode, 0, gen.stderr)

        self.write_release_files(
            root,
            version=version,
            build=build,
            cli_version=cli_version,
            changelog_versions=(
                [version] if changelog_versions is None else changelog_versions
            ),
        )
        init_git_repo(root)
        git_commit_all(root, "Initial release %s (%s)" % (version, build))
        return root

    def write_release_files(
        self, root, version, build, cli_version=None, changelog_versions=None
    ):
        (root / "project.yml").write_text(
            render_macos_project_yml(version, build), encoding="utf-8"
        )
        (root / "TokenTakenCLI" / "main.swift").write_text(
            render_cli_main_swift(version if cli_version is None else cli_version),
            encoding="utf-8",
        )
        if changelog_versions is not None:
            (root / "CHANGELOG.md").write_text(
                render_changelog(changelog_versions), encoding="utf-8"
            )

    def run_check_only(self, root, env_overrides=None):
        env = os.environ.copy()
        for key in RELEASE_ENV_KEYS:
            env.pop(key, None)
        if env_overrides:
            env.update(env_overrides)
        return run_cmd(
            ["/bin/bash", str(root / "scripts" / "release.sh"), "--check-only"],
            cwd=root,
            env=env,
        )

    def test_passes_on_bumped_commit_and_already_tagged_head(self):
        # Start with legacy non-conforming tag having high build number, then 0.6.0, then 0.6.1.
        root = self.make_release_repo(version="9.9.9", build="999", changelog_versions=["0.6.0"])
        git_tag(root, "v0.1.0-b10-core")

        self.write_release_files(root, "0.6.0", "40", changelog_versions=["0.6.0"])
        git_commit_all(root, "Release 0.6.0")
        git_tag(root, "v0.6.0")

        self.write_release_files(
            root, "0.6.1", "41", changelog_versions=["0.6.1", "0.6.0"]
        )
        git_commit_all(root, "Release 0.6.1")

        # Passes on valid bumped commit without TEAM_ID / NOTARY_PROFILE.
        proc = self.run_check_only(root)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("PASS:", proc.stdout)

        # Passes when re-running on HEAD tagged with lightweight v0.6.1.
        git_tag(root, "v0.6.1", annotated=False)
        proc_light = self.run_check_only(root)
        self.assertEqual(proc_light.returncode, 0, proc_light.stderr)

        # Passes when re-running on HEAD tagged with annotated v0.6.1.
        git_tag(root, "v0.6.1", annotated=True, force=True)
        proc_annotated = self.run_check_only(root)
        self.assertEqual(proc_annotated.returncode, 0, proc_annotated.stderr)

    def test_dirty_tree_fails_and_allow_dirty_overrides(self):
        root = self.make_release_repo("0.6.1", "41")
        (root / "untracked.txt").write_text("dirty\n", encoding="utf-8")

        dirty = self.run_check_only(root)
        self.assertNotEqual(dirty.returncode, 0)
        self.assertIn("not clean", dirty.stderr)

        allowed = self.run_check_only(root, {"TOKEN_TAKEN_ALLOW_DIRTY": "1"})
        self.assertEqual(allowed.returncode, 0, allowed.stderr)

    def test_changelog_gate_and_release_notes_override(self):
        root = self.make_release_repo("0.6.1", "41", changelog_versions=["0.6.0"])

        # Missing section fails.
        missing = self.run_check_only(root)
        self.assertNotEqual(missing.returncode, 0)
        self.assertIn("0.6.1", missing.stderr)

        # Invalid section (missing 简体中文) fails.
        (root / "CHANGELOG.md").write_text(
            "# Changelog\n\n## [0.6.1]\n\n### English\n\n#### Refinements\n\n- Only English.\n",
            encoding="utf-8",
        )
        git_commit_all(root, "English-only changelog")
        invalid = self.run_check_only(root)
        self.assertNotEqual(invalid.returncode, 0)
        self.assertIn("简体中文", invalid.stderr)

        # Explicit TOKEN_TAKEN_RELEASE_NOTES pointing to non-empty file passes.
        with tempfile.TemporaryDirectory() as notes_dir:
            notes_file = Path(notes_dir) / "notes.md"
            notes_file.write_text("- Custom release notes.\n", encoding="utf-8")
            override_ok = self.run_check_only(
                root, {"TOKEN_TAKEN_RELEASE_NOTES": str(notes_file)}
            )
            self.assertEqual(override_ok.returncode, 0, override_ok.stderr)

            empty_file = Path(notes_dir) / "empty.md"
            empty_file.write_text("", encoding="utf-8")
            override_empty = self.run_check_only(
                root, {"TOKEN_TAKEN_RELEASE_NOTES": str(empty_file)}
            )
            self.assertNotEqual(override_empty.returncode, 0)

            override_missing = self.run_check_only(
                root,
                {"TOKEN_TAKEN_RELEASE_NOTES": str(Path(notes_dir) / "missing.md")},
            )
            self.assertNotEqual(override_missing.returncode, 0)

    def test_cli_version_mismatch_fails(self):
        root = self.make_release_repo("0.6.1", "41", cli_version="0.6.0")
        proc = self.run_check_only(root)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("differs from MARKETING_VERSION", proc.stderr)

    def test_invalid_version_or_build_format_fails(self):
        for version, build in (
            ("0.6", "41"),
            ("01.0.0", "41"),
            ("0.06.1", "41"),
            ("0.6.1", "0"),
            ("0.6.1", "041"),
            ("0.6.1", "1.2"),
        ):
            with self.subTest(version=version, build=build):
                root = self.make_release_repo(version, build)
                proc = self.run_check_only(root)
                self.assertNotEqual(proc.returncode, 0)

    def test_stale_version_or_build_against_previous_tag_fails(self):
        root = self.make_release_repo("0.6.1", "41")
        git_tag(root, "v0.6.1")

        # Same version 0.6.1 on a new commit (non-HEAD tag) fails even with bumped build.
        self.write_release_files(root, "0.6.1", "42", changelog_versions=["0.6.1"])
        git_commit_all(root, "Forgot version bump")
        stale_ver = self.run_check_only(root)
        self.assertNotEqual(stale_ver.returncode, 0)
        self.assertIn("v0.6.1", stale_ver.stderr)

        # Bumped version 0.6.2 with stale build 41 fails.
        self.write_release_files(
            root, "0.6.2", "41", changelog_versions=["0.6.2", "0.6.1"]
        )
        git_commit_all(root, "Forgot build bump")
        stale_build = self.run_check_only(root)
        self.assertNotEqual(stale_build.returncode, 0)
        self.assertIn("build 41", stale_build.stderr)

        # Bumped version 0.6.2 and bumped build 42 passes.
        self.write_release_files(
            root, "0.6.2", "42", changelog_versions=["0.6.2", "0.6.1"]
        )
        git_commit_all(root, "Release 0.6.2")
        ok = self.run_check_only(root)
        self.assertEqual(ok.returncode, 0, ok.stderr)

    def test_prerelease_progression_and_downgrade_rejection(self):
        all_notes = [
            "0.7.0",
            "0.7.0-preview.2",
            "0.7.0-preview.1",
            "0.7.0-beta.3",
            "0.7.0-beta.2",
            "0.7.0-beta.1",
            "0.6.1-beta.1",
            "0.6.1",
        ]
        root = self.make_release_repo("0.6.1", "41", changelog_versions=all_notes)
        self.assertEqual(self.run_check_only(root).returncode, 0)
        git_tag(root, "v0.6.1")

        # Reject 0.6.1-beta.1 after stable v0.6.1 already exists.
        self.write_release_files(root, "0.6.1", "42")
        git_commit_all(root, "Attempt 0.6.1-beta.1 after stable")
        rejected_beta = self.run_check_only(
            root, {"TOKEN_TAKEN_RELEASE_VERSION": "0.6.1-beta.1"}
        )
        self.assertNotEqual(rejected_beta.returncode, 0)
        self.assertIn("v0.6.1", rejected_beta.stderr)

        # 0.6.1 -> 0.7.0-beta.1
        self.write_release_files(root, "0.7.0", "42")
        git_commit_all(root, "0.7.0-beta.1")
        beta1 = self.run_check_only(
            root, {"TOKEN_TAKEN_RELEASE_VERSION": "0.7.0-beta.1"}
        )
        self.assertEqual(beta1.returncode, 0, beta1.stderr)
        git_tag(root, "v0.7.0-beta.1")

        # 0.7.0-beta.1 -> 0.7.0-beta.2
        self.write_release_files(root, "0.7.0", "43")
        git_commit_all(root, "0.7.0-beta.2")
        beta2 = self.run_check_only(
            root, {"TOKEN_TAKEN_RELEASE_VERSION": "0.7.0-beta.2"}
        )
        self.assertEqual(beta2.returncode, 0, beta2.stderr)
        git_tag(root, "v0.7.0-beta.2")

        # Reject going backward from 0.7.0-beta.2 to 0.7.0-beta.1.
        self.write_release_files(root, "0.7.0", "44")
        git_commit_all(root, "0.7.0-preview.1")
        beta1_again = self.run_check_only(
            root, {"TOKEN_TAKEN_RELEASE_VERSION": "0.7.0-beta.1"}
        )
        self.assertNotEqual(beta1_again.returncode, 0)

        # 0.7.0-beta.2 -> 0.7.0-preview.1
        preview1 = self.run_check_only(
            root, {"TOKEN_TAKEN_RELEASE_VERSION": "0.7.0-preview.1"}
        )
        self.assertEqual(preview1.returncode, 0, preview1.stderr)
        git_tag(root, "v0.7.0-preview.1")

        # Reject 0.7.0-beta.3 after 0.7.0-preview.1 (beta < preview).
        self.write_release_files(root, "0.7.0", "45")
        git_commit_all(root, "0.7.0")
        beta3_after_preview = self.run_check_only(
            root, {"TOKEN_TAKEN_RELEASE_VERSION": "0.7.0-beta.3"}
        )
        self.assertNotEqual(beta3_after_preview.returncode, 0)
        self.assertIn("v0.7.0-preview.1", beta3_after_preview.stderr)

        # 0.7.0-preview.1 -> 0.7.0 stable
        stable = self.run_check_only(root)
        self.assertEqual(stable.returncode, 0, stable.stderr)
        git_tag(root, "v0.7.0")

        # Re-running stable 0.7.0 on already-tagged HEAD succeeds.
        rerun = self.run_check_only(root)
        self.assertEqual(rerun.returncode, 0, rerun.stderr)

        # Reject 0.7.0-preview.2 after stable v0.7.0 (preview < stable).
        self.write_release_files(root, "0.7.0", "46")
        git_commit_all(root, "Attempt preview after stable")
        preview_after_stable = self.run_check_only(
            root, {"TOKEN_TAKEN_RELEASE_VERSION": "0.7.0-preview.2"}
        )
        self.assertNotEqual(preview_after_stable.returncode, 0)
        self.assertIn("v0.7.0", preview_after_stable.stderr)

    def test_stale_price_snapshot_fails(self):
        root = self.make_release_repo("0.6.1", "41")
        (root / "TokenTakenKit" / "PriceSnapshot.swift").write_text(
            "// stale\n", encoding="utf-8"
        )
        git_commit_all(root, "Stale price snapshot")
        proc = self.run_check_only(root)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("stale", proc.stderr)


if __name__ == "__main__":
    unittest.main()
