#!/usr/bin/env bash
# Install or update the Orca ADE headless runtime.
#
# The AppImage is extracted rather than mounted (FUSE is unavailable inside
# containers). The result lives in ~/.local/opt/orca on a named volume so it
# survives image rebuilds and can be re-pinned without one.
#
# Usage:
#   ./orca_update.sh           # latest release
#   ./orca_update.sh v1.4.200  # pinned to a specific tag

set -euo pipefail

VERSION="${1:-latest}"
ORCA_DIR="$HOME/.local/opt/orca"
APPIMAGE="/tmp/orca-install.AppImage"

ARCH="$(uname -m)"
case "$ARCH" in
  x86_64)  APPIMAGE_NAME="orca-linux.AppImage" ;;
  aarch64) APPIMAGE_NAME="orca-linux-arm64.AppImage" ;;
  *)       echo "[orca_update] ERROR: unsupported architecture: $ARCH"; exit 1 ;;
esac

if [ "$VERSION" = "latest" ]; then
  URL="https://github.com/stablyai/orca/releases/latest/download/${APPIMAGE_NAME}"
else
  URL="https://github.com/stablyai/orca/releases/download/${VERSION}/${APPIMAGE_NAME}"
fi

orca_port_open() {
  # Check if :6768 (0x1A80) is already listening without relying on ss.
  grep -qiE ':[[:space:]]*1A80[[:space:]]' /proc/net/tcp /proc/net/tcp6 2>/dev/null
}

echo "[orca_update] Downloading Orca ${VERSION}..."
curl -fsSL --progress-bar "$URL" -o "$APPIMAGE"
chmod +x "$APPIMAGE"

echo "[orca_update] Extracting AppImage..."
cd /tmp
"$APPIMAGE" --appimage-extract >/dev/null 2>&1
rm -f "$APPIMAGE"

echo "[orca_update] Installing to ${ORCA_DIR}..."
mkdir -p "$ORCA_DIR"
# Sync into the existing directory rather than replacing it; the directory
# itself is a named volume mount point and cannot be removed.
find "$ORCA_DIR" -mindepth 1 -delete 2>/dev/null || true
cp -a /tmp/squashfs-root/. "$ORCA_DIR/"
rm -rf /tmp/squashfs-root

# Symlink the CLI wrapper, NOT AppRun: AppRun launches the Electron desktop
# app and silently ignores subcommands like `serve`.
ORCA_CLI="$ORCA_DIR/resources/bin/orca-ide"
mkdir -p "$HOME/.local/bin"
ln -sf "$ORCA_CLI" "$HOME/.local/bin/orca"

if [ ! -x "$ORCA_CLI" ]; then
  echo "[orca_update] ERROR: CLI wrapper missing at $ORCA_CLI — layout changed upstream?"
  exit 1
fi

# Chromium refuses to run unless its setuid sandbox helper is root-owned mode
# 4755, and it aborts rather than silently dropping the sandbox. Extraction
# writes it as the current user, so re-apply after every update.
if [ -f "$ORCA_DIR/chrome-sandbox" ]; then
  echo "[orca_update] Fixing chrome-sandbox permissions (needs sudo)..."
  sudo chown root:root "$ORCA_DIR/chrome-sandbox"
  sudo chmod 4755 "$ORCA_DIR/chrome-sandbox"
fi

echo "[orca_update] Orca installed."
echo "[orca_update] CLI    : $ORCA_CLI"
echo "[orca_update] Symlink: $HOME/.local/bin/orca"

# Restart the server if it was already running so it picks up the new binary.
if orca_port_open; then
  echo "[orca_update] Stopping running Orca server (will restart on next post_start.sh run)..."
  pkill -f 'orca.*serve' 2>/dev/null || true
fi
