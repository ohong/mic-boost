#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="MicBoost.app"
BUILD_DIR="$REPO_DIR/build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME"
INSTALL_DIR="$HOME/Applications"
INSTALLED_APP="$INSTALL_DIR/$APP_NAME"
PLIST_LABEL="com.ohong.mic-boost"
LAUNCH_AGENT="$HOME/Library/LaunchAgents/${PLIST_LABEL}.plist"

echo "==> Checking prerequisites..."
if ! command -v swiftc >/dev/null 2>&1; then
  echo "Error: swiftc not found. Install Xcode Command Line Tools with: xcode-select --install" >&2
  exit 1
fi

if ! system_profiler SPAudioDataType 2>/dev/null | grep -qi "BlackHole 2ch"; then
  echo "BlackHole 2ch virtual audio driver not detected."
  if command -v brew >/dev/null 2>&1; then
    echo "==> Installing blackhole-2ch via Homebrew..."
    brew install blackhole-2ch
  else
    echo "Please install BlackHole 2ch first: https://existential.audio/blackhole/" >&2
    exit 1
  fi
fi

echo "==> Building $APP_NAME..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
cp "$REPO_DIR/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"

swiftc -O -parse-as-library \
  -framework AppKit \
  -framework SwiftUI \
  -framework CoreAudio \
  -framework AudioToolbox \
  "$REPO_DIR/Sources/MicBoostApp.swift" \
  -o "$APP_BUNDLE/Contents/MacOS/MicBoost"

codesign --force --sign - "$APP_BUNDLE" >/dev/null 2>&1 || true

echo "==> Installing to $INSTALLED_APP..."
mkdir -p "$INSTALL_DIR"
pkill -x MicBoost >/dev/null 2>&1 || true
rm -rf "$INSTALLED_APP"
cp -R "$APP_BUNDLE" "$INSTALLED_APP"

if [[ "${1:-}" != "--no-login-item" ]]; then
  echo "==> Registering LaunchAgent for login startup..."
  mkdir -p "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"
  sed \
    -e "s|__APP_EXECUTABLE__|$INSTALLED_APP/Contents/MacOS/MicBoost|g" \
    -e "s|__HOME__|$HOME|g" \
    "$REPO_DIR/Resources/com.ohong.mic-boost.plist.template" > "$LAUNCH_AGENT"
  launchctl bootout "gui/$(id -u)/$PLIST_LABEL" >/dev/null 2>&1 || true
  launchctl bootstrap "gui/$(id -u)" "$LAUNCH_AGENT"
else
  open "$INSTALLED_APP"
fi

echo ""
echo "Done! Mic Boost is running in your menu bar."
echo "Tip: Grant Microphone access when macOS prompts, and select 'BlackHole 2ch' as your mic input (or leave Auto-Switch enabled)."
