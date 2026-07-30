#!/usr/bin/env bash
# Orca per-worktree setup hook.
# Invoked by Orca when a worktree is created with --setup run:
#
#   orca worktree create --repo id:<code> --name <task> \
#       --agent claude --prompt "<task>" --setup run --json
#
# Must be registered in the Orca project config as the setup hook.
# Runs inside the new worktree root with the working directory set to it.
#
# Environment variables:
#   ORCA_SUBMODULES   Comma- or space-separated submodules to initialize
#                     (e.g. "Teleop,Lab,Utils/Apex"). Empty = docs-only task.
#   ORCA_FREE_MIN_GB  Minimum free space in GiB before aborting (default: 40).

set -euo pipefail

log() { echo "[orca_worktree_setup] $*" >&2; }

# --- 1. Free-space guard -------------------------------------------
# The chosen submodule strategy (separate object store per worktree, no
# alternates/hardlinks) costs several GiB per worktree; refuse early.
FREE_MIN_GB="${ORCA_FREE_MIN_GB:-40}"
FREE_KB=$(df --output=avail "$(pwd)" | tail -1)
FREE_GB=$(( FREE_KB / 1048576 ))
if (( FREE_GB < FREE_MIN_GB )); then
  log "ERROR: only ${FREE_GB}G free (need ${FREE_MIN_GB}G)."
  log "Run .devcontainer/orca_prune.sh to reclaim space from merged worktrees."
  exit 1
fi
log "Disk check: ${FREE_GB}G free (threshold ${FREE_MIN_GB}G) — OK"

# --- 2. Submodule initialization -----------------------------------
SUBMODULES="${ORCA_SUBMODULES:-}"
if [ -z "$SUBMODULES" ]; then
  log "ORCA_SUBMODULES not set — skipping submodule init (docs-only worktree)"
else
  SUBMODULES="${SUBMODULES//,/ }"
  for sub in $SUBMODULES; do
    log "Initializing submodule: $sub"
    git submodule update --init "$sub"
  done
fi

# --- 3. Per-submodule build bootstrap --------------------------------
bootstrap_Teleop() {
  log "Bootstrap: Teleop (cmake configure)"
  cmake -S Teleop -B Teleop/build -DCMAKE_BUILD_TYPE=Release 2>&1 | tail -5
}

bootstrap_Lab() {
  log "Bootstrap: Lab (uv venv + pip install -e)"
  uv venv Lab/.venv --python 3.10 2>&1 | tail -3
  uv pip install --python Lab/.venv/bin/python -e Lab 2>&1 | tail -5
}

bootstrap_Utils_Apex() {
  log "Bootstrap: Utils/Apex (npm ci + prisma generate)"
  ( cd Utils/Apex && npm ci && npx prisma generate ) 2>&1 | tail -10
}

for sub in ${SUBMODULES:-}; do
  case "$sub" in
    Teleop)      bootstrap_Teleop ;;
    Lab)         bootstrap_Lab ;;
    Utils/Apex)  bootstrap_Utils_Apex ;;
    *)           log "No bootstrap defined for '$sub' — skipping" ;;
  esac
done

# --- 4. Re-register /code repo (headless reconnects can clear it) ----
# `repo add` registers a project by filesystem path; there is no `project add`.
ORCA_BIN="$HOME/.local/opt/orca/resources/bin/orca-ide"
if [ -x "$ORCA_BIN" ]; then
  log "Re-registering /code repo with Orca..."
  "$ORCA_BIN" repo add /code 2>/dev/null \
    || log "NOTE: repo registration skipped (already registered, or server unreachable)"
fi

log "Worktree setup complete."
