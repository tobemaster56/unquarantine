#!/usr/bin/env bash
set -euo pipefail

APP_NAME="Unquarantine"
DEST_APP="/Applications/$APP_NAME.app"
PLIST="$HOME/Library/LaunchAgents/com.aios.unquarantine.plist"
UID_NUM="$(id -u)"

echo "==> Stopping $APP_NAME..."
pkill -x "$APP_NAME" 2>/dev/null || true
launchctl bootout "gui/$UID_NUM/com.aios.unquarantine" 2>/dev/null || true

if [[ -f "$PLIST" ]]; then
  echo "==> Removing LaunchAgent $PLIST..."
  rm -f "$PLIST"
fi

if [[ -d "$DEST_APP" ]]; then
  echo "==> Removing $DEST_APP..."
  rm -rf "$DEST_APP"
fi

echo "==> Uninstalled $APP_NAME."
