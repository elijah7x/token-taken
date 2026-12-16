#!/usr/bin/env python3
"""Bump marketing version and build number in Token Taken via AppUpdateKit CLI.

Usage:
    python3 scripts/bump-version.py patch
    python3 scripts/bump-version.py minor --dry-run
    python3 scripts/bump-version.py 0.8.0 --build 50
    python3 scripts/bump-version.py build
    python3 scripts/bump-version.py patch --target ios
"""

import subprocess
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
UPDATE_KIT = REPO_ROOT / "Packages" / "AppUpdateKit" / "CLI" / "update_kit.py"
DEFAULT_CONFIG = REPO_ROOT / "update-kit.json"


def _has_flag(argv, flag):
    prefix = flag + "="
    return any(arg == flag or arg.startswith(prefix) for arg in argv)


def main(argv):
    if not UPDATE_KIT.is_file():
        print("error: AppUpdateKit CLI not found: %s" % UPDATE_KIT, file=sys.stderr)
        return 1

    args = list(argv)
    cmd = [sys.executable, str(UPDATE_KIT), "bump"]
    if not _has_flag(args, "--root"):
        cmd.extend(["--root", str(REPO_ROOT)])
    if not _has_flag(args, "--config") and DEFAULT_CONFIG.is_file():
        cmd.extend(["--config", str(DEFAULT_CONFIG)])
    cmd.extend(args)
    return subprocess.run(cmd).returncode


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
