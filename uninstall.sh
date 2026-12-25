#!/usr/bin/env bash
set -euo pipefail

PLIST_LABEL="com.ohong.mic-boost"
LAUNCH_AGENT="$HOME/Library/LaunchAgents/${PLIST_LABEL}.plist"
INSTALLED_APP="$HOME/Applications/MicBoost.app"

echo "==> Stopping Mic Boost..."
launchctl bootout "gui/$(id -u)/$PLIST_LABEL" >/dev/null 2>&1 || true
pkill -x MicBoost >/dev/null 2>&1 || true

echo "==> Removing LaunchAgent and app bundle..."
rm -f "$LAUNCH_AGENT"
rm -rf "$INSTALLED_APP"

echo "Done! Mic Boost has been uninstalled."
