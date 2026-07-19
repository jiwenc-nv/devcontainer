#!/usr/bin/env bash
# Probe whether Claude Code's bubblewrap sandbox can work in this container.
#
# Standalone and re-runnable:
#   bash .devcontainer/check_sandbox.sh
#
# Exits 0 if the sandbox primitives work, non-zero otherwise (post_create.py
# invokes it non-fatally: Claude Code degrades gracefully to running without
# OS-level sandboxing).
#
# Failure signatures below were verified empirically against Docker 29 on an
# Ubuntu 24.04 host (each maps to exactly one missing knob).

set -u

fail() {
  echo "[check_sandbox] FAIL: $1" >&2
  shift
  for line in "$@"; do echo "[check_sandbox]   $line" >&2; done
  exit 1
}

if ! command -v bwrap >/dev/null 2>&1; then
  fail "bubblewrap (bwrap) is not installed." \
    "Install it in the Dockerfile: apt-get install bubblewrap socat"
fi

# Probe 1: user/pid/mount namespace creation, the core bwrap primitive.
if ! out=$(bwrap --ro-bind / / --unshare-user --unshare-pid --die-with-parent true 2>&1); then
  case "$out" in
    *"No permissions to create new namespace"*)
      fail "namespace creation blocked (${out})" \
        "Docker's default seccomp profile blocks unprivileged user-namespace" \
        "clones. Fix: add to devcontainer.json runArgs:" \
        "  --security-opt seccomp=unconfined" ;;
    *"uid map"*|*"gid map"*)
      fail "user namespace created but capability-stripped (${out})" \
        "The HOST restricts unprivileged user namespaces (Ubuntu 23.10+" \
        "default). Fix on the host, then restart the container:" \
        "  sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0" \
        "  (persist via /etc/sysctl.d/, e.g. 60-userns.conf)" ;;
    *"Failed to make / "*)
      fail "namespaces work but mount setup is denied (${out})" \
        "The docker-default AppArmor profile denies mount. Fix: add to" \
        "devcontainer.json runArgs:" \
        "  --security-opt apparmor=unconfined" ;;
    *)
      fail "cannot set up namespaces (${out})" \
        "Expected container config: runArgs --security-opt seccomp=unconfined" \
        "--security-opt apparmor=unconfined, and on Ubuntu 23.10+ hosts" \
        "kernel.apparmor_restrict_unprivileged_userns=0." ;;
  esac
fi

# Probe 2: full unshare including the network namespace + loopback setup
# (RTM_NEWADDR needs CAP_NET_ADMIN inside the new netns; some configs pass
# probe 1 but fail here).
out=$(bwrap --ro-bind / / --unshare-all --die-with-parent true 2>&1) \
  || fail "namespaces work, but network-namespace/loopback setup failed (${out})" \
    "This is the 'bwrap: loopback: Failed RTM_NEWADDR' class of failure:" \
    "an extra seccomp/AppArmor/LSM layer is stripping capabilities inside" \
    "new user namespaces. On Ubuntu 23.10+ hosts check:" \
    "  sysctl kernel.apparmor_restrict_unprivileged_userns  (want 0)"

echo "[check_sandbox] OK: bubblewrap namespace + network sandboxing works."
