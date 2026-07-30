#!/usr/bin/env bash
# Runs at every container start (devcontainer postStartCommand).
# Idempotently starts the Orca ADE runtime server as the current user.

set -uo pipefail

ORCA_DIR="$HOME/.local/opt/orca"
# The CLI entrypoint, NOT AppRun. AppRun launches the Electron desktop app and
# silently ignores CLI subcommands; this wrapper runs the packaged CLI with
# ELECTRON_RUN_AS_NODE=1, which is what actually understands `serve`.
ORCA_BIN="$ORCA_DIR/resources/bin/orca-ide"
ORCA_DISPLAY=":99"
ORCA_PORT="${ORCA_PORT:-6768}"

orca_port_open() {
  # Is $ORCA_PORT in LISTEN state? Reads /proc/net directly to avoid depending
  # on ss/netstat, neither of which is in this image. /proc/net/tcp encodes the
  # port as uppercase hex and 0A is TCP_LISTEN. Derive the hex rather than
  # hardcoding it — 6768 is 0x1A70, and the literal here previously read 0x1A80
  # (6784), so the guard never matched and every start stacked another server.
  local hex
  hex=$(printf '%04X' "$ORCA_PORT")
  grep -qE ":${hex} [0-9A-F:]+ 0A " /proc/net/tcp /proc/net/tcp6 2>/dev/null
}

start_xvfb() {
  # Best-effort. `serve` itself runs headless as Node, but the bundled browser
  # automation / computer-use helpers are Chromium and want a display. Keep
  # this off the host's forwarded DISPLAY, which is reserved for GPU sim work.
  if [ -e "/tmp/.X11-unix/X${ORCA_DISPLAY#:}" ]; then
    return 0
  fi
  command -v Xvfb >/dev/null 2>&1 || { echo "[post_start] WARNING: Xvfb not installed."; return 1; }
  mkdir -p "$HOME/.config/orca"
  nohup Xvfb "$ORCA_DISPLAY" -screen 0 1920x1080x24 -nolisten tcp \
    >>"$HOME/.config/orca/xvfb.log" 2>&1 &
  disown || true
  for _ in $(seq 1 50); do
    [ -e "/tmp/.X11-unix/X${ORCA_DISPLAY#:}" ] && break
    sleep 0.1
  done
  [ -e "/tmp/.X11-unix/X${ORCA_DISPLAY#:}" ] || { echo "[post_start] WARNING: Xvfb failed to start."; return 1; }
  echo "[post_start] Xvfb started on ${ORCA_DISPLAY}"
}

# Keep ~/.local/bin/orca pointing at the CLI wrapper across rebuilds.
if [ -x "$ORCA_BIN" ]; then
  mkdir -p "$HOME/.local/bin"
  ln -sf "$ORCA_BIN" "$HOME/.local/bin/orca"
fi

# Advertised address for clients. Explicit override wins; otherwise prefer the
# tailnet, then fall back to the first LAN address.
#
# Note this only labels the pairing link — `serve` has no bind-address flag and
# always listens on every interface, so reachability is a firewall question,
# not a matter of what is set here.
ORCA_ADDR="${ORCA_PAIRING_ADDRESS:-}"
if [ -z "$ORCA_ADDR" ]; then
  ORCA_ADDR="$(tailscale ip -4 2>/dev/null | head -1)"
fi
# `hostname -I` rather than `ip`/`ifconfig`: iproute2 and net-tools are both
# absent from this image, so the interface-based probes below would never fire.
if [ -z "$ORCA_ADDR" ]; then
  ORCA_ADDR="$(hostname -I 2>/dev/null | tr ' ' '\n' | grep -E '^(10|192\.168|172\.(1[6-9]|2[0-9]|3[01]))\.' | head -1)"
fi

# --pairing-address sets only the client-advertised address, so an empty or
# 0.0.0.0 value is worse than omitting the flag.
PAIRING_ARGS=()
if [ -n "$ORCA_ADDR" ]; then
  PAIRING_ARGS=(--pairing-address "$ORCA_ADDR")
fi

# --mobile-pairing prints a mobile-scoped link *instead of* the default
# runtime-environment link, so it is opt-in: the macOS desktop app is the
# primary surface and needs the default one. Set ORCA_MOBILE_PAIRING=1 when
# pairing the phone.
if [ "${ORCA_MOBILE_PAIRING:-0}" = "1" ]; then
  PAIRING_ARGS+=(--mobile-pairing)
fi

if [ ! -x "$ORCA_BIN" ]; then
  echo "[post_start] Orca not installed — run .devcontainer/orca_update.sh once to install."
elif orca_port_open; then
  echo "[post_start] Orca server already running on :$ORCA_PORT, skipping."
else
  start_xvfb || echo "[post_start] Continuing without Xvfb; browser features may not work."
  mkdir -p "$HOME/.config/orca"
  # LIBGL_ALWAYS_SOFTWARE=1 keeps any Chromium the runtime spawns off the GPU
  # that Isaac needs.
  env DISPLAY="$ORCA_DISPLAY" LIBGL_ALWAYS_SOFTWARE=1 \
    nohup "$ORCA_BIN" serve \
      --port "$ORCA_PORT" \
      "${PAIRING_ARGS[@]}" \
    >>"$HOME/.config/orca/serve.log" 2>&1 &
  disown || true
  echo "[post_start] Orca server starting on ${ORCA_ADDR:-<no address detected>}:$ORCA_PORT"
  echo "[post_start] Logs: ~/.config/orca/serve.log"
  echo "[post_start] To get the pairing link: tail -30 ~/.config/orca/serve.log"
fi
