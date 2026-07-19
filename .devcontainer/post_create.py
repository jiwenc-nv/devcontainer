#!/usr/bin/env python3
"""Post-create configuration for the devcontainer (postCreateCommand).

The Claude Code CLI itself is installed in the Dockerfile; this script only
seeds user state:

- Ensures the named-volume mount points are owned by the container user.
- Marks Claude Code onboarding as complete, so the CLI goes straight to the
  login prompt on first run. Authenticate by running `claude` once; the login
  persists in the `claude-code-config` volume across rebuilds.
- Runs a non-fatal sandbox probe (see check_sandbox.sh).

Steps are isolated: one failure never aborts the rest. Each step is idempotent.
"""

import contextlib
import json
import os
import subprocess
import sys
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent


def log(msg: str) -> None:
    print(f"[post_create] {msg}", file=sys.stderr)


def fix_volume_ownership() -> None:
    """Chown the named-volume mount points if they came up root-owned.

    The Dockerfile pre-creates both directories with the right ownership, so
    Docker's first-mount copy should preserve it; this is a fallback guard.
    """
    uid, gid = os.getuid(), os.getgid()
    for path in (Path.home() / ".claude", Path("/commandhistory")):
        if not path.is_dir():
            log(f"{path} does not exist, skipping ownership check")
            continue
        stat = path.stat()
        if stat.st_uid == uid and stat.st_gid == gid:
            log(f"{path} ownership OK, skipping")
            continue
        log(f"{path} is owned by {stat.st_uid}:{stat.st_gid}, chowning to {uid}:{gid}")
        subprocess.run(["sudo", "chown", "-R", f"{uid}:{gid}", str(path)], check=True)


def setup_onboarding_bypass() -> None:
    """Set hasCompletedOnboarding to skip the interactive onboarding wizard.

    With CLAUDE_CONFIG_DIR set (see devcontainer.json), the CLI keeps its
    config JSON inside that directory, which sits on the persistent volume.
    """
    config_dir = Path(os.environ.get("CLAUDE_CONFIG_DIR", Path.home() / ".claude"))
    config_dir.mkdir(parents=True, exist_ok=True)
    claude_json = config_dir / ".claude.json"

    config: dict = {}
    if claude_json.exists():
        with contextlib.suppress(json.JSONDecodeError):
            config = json.loads(claude_json.read_text())

    if config.get("hasCompletedOnboarding") is True:
        log("Onboarding already bypassed, skipping")
        return

    config["hasCompletedOnboarding"] = True
    claude_json.write_text(json.dumps(config, indent=2) + "\n", encoding="utf-8")
    log(f"Onboarding bypass configured: {claude_json}")


def check_sandbox() -> None:
    """Probe bubblewrap sandbox support (warn-only, never fails the create)."""
    result = subprocess.run(["bash", str(SCRIPT_DIR / "check_sandbox.sh")])
    if result.returncode != 0:
        log("WARNING: sandbox probe failed (see above). Claude Code will run "
            "without OS-level sandboxing until this is fixed.")


def main() -> int:
    log("Starting post-create configuration...")

    failures = []
    for step in (fix_volume_ownership, setup_onboarding_bypass, check_sandbox):
        try:
            step()
        except Exception as exc:  # noqa: BLE001 - isolate steps, report at end
            log(f"ERROR in {step.__name__}: {exc}")
            failures.append(step.__name__)

    if failures:
        log(f"Configuration finished with errors in: {', '.join(failures)}")
        return 1
    log("Configuration complete!")
    return 0


if __name__ == "__main__":
    sys.exit(main())
