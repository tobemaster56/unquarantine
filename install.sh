#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="Unquarantine"
SRC_APP="$ROOT_DIR/build/$APP_NAME.app"
DEST_APP="/Applications/$APP_NAME.app"

if [[ ! -d "$SRC_APP" ]]; then
  "$ROOT_DIR/build.sh"
fi

# Quit existing instance if running
pkill -x "$APP_NAME" 2>/dev/null || true
sleep 0.3

echo "==> Installing to $DEST_APP..."
rm -rf "$DEST_APP"
cp -R "$SRC_APP" "$DEST_APP"
xattr -r -d com.apple.quarantine "$DEST_APP" 2>/dev/null || true

echo "==> Launching $DEST_APP..."
open "$DEST_APP"
echo "==> Installed and launched! Look for the shield icon in your menu bar."
echo "    Tip: Click the menu bar icon -> 勾选「开机自动启动」to start automatically at login."
