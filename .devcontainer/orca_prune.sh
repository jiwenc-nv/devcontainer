#!/usr/bin/env bash
# Disk hygiene: reap merged/abandoned Orca worktrees and prune dangling git
# admin records. Given the submodule strategy (full object store per worktree)
# this is load-bearing, not optional.
#
# Usage:
#   ./orca_prune.sh           # interactive — lists worktrees, asks to confirm
#   ./orca_prune.sh --force   # skip confirmation prompt

set -euo pipefail

log() { echo "[orca_prune] $*"; }

ORCA_BIN="$HOME/.local/opt/orca/resources/bin/orca-ide"
FORCE="${1:-}"
REPO_ROOT="${ORCA_REPO_ROOT:-/code}"

if [ ! -x "$ORCA_BIN" ]; then
  log "ERROR: Orca not installed. Run .devcontainer/orca_update.sh first."
  exit 1
fi

log "Listing Orca worktrees..."
WORKTREES_JSON=$("$ORCA_BIN" worktree list --json 2>/dev/null || echo "[]")

if [ "$WORKTREES_JSON" = "[]" ] || [ -z "$WORKTREES_JSON" ]; then
  log "No worktrees found."
  exit 0
fi

echo ""
echo "$WORKTREES_JSON" \
  | jq -r '.[] | "\(.name)\t\(.status // "unknown")\t\(.path // "")"' \
  | column -t -s $'\t'
echo ""

if [ "$FORCE" != "--force" ]; then
  read -rp "[orca_prune] Remove ALL listed worktrees? [y/N] " confirm
  [[ "${confirm,,}" == "y" ]] || { log "Aborted."; exit 0; }
fi

# Remove each worktree via Orca, then via git (belt-and-suspenders).
echo "$WORKTREES_JSON" | jq -r '.[].name' | while read -r name; do
  wt_path=$(echo "$WORKTREES_JSON" \
    | jq -r --arg n "$name" '.[] | select(.name==$n) | .path // empty')

  log "Removing worktree: $name (path: ${wt_path:-unknown})"
  # Subcommand is `worktree rm`, not `worktree remove`.
  "$ORCA_BIN" worktree rm "$name" 2>/dev/null || true

  if [ -n "$wt_path" ] && [ -d "$wt_path" ]; then
    git worktree remove --force "$wt_path" 2>/dev/null || true
  fi
done

# Prune dangling admin records left under .git/modules/<sub>/worktrees/.
# This is the teardown gotcha documented in orca.md: git worktree remove on
# the root worktree succeeds but leaves stale refs in each submodule.
if [ -f "$REPO_ROOT/.gitmodules" ]; then
  log "Pruning dangling worktree admin records in submodules..."
  git -C "$REPO_ROOT" submodule foreach --quiet \
    'git worktree prune 2>/dev/null && echo "  pruned $name"' || true
fi

FREE=$(df -h "$REPO_ROOT" 2>/dev/null | tail -1 | awk '{print $4}')
log "Done. Free space on ${REPO_ROOT}: ${FREE:-unknown}"
