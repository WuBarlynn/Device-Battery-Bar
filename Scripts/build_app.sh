#!/usr/bin/env bash
# Build DeviceBatteryBar and assemble a distributable .app bundle.
# Usage: ./Scripts/build_app.sh [release|debug]
set -euo pipefail

cd "$(dirname "$0")/.."   # repo root

CONFIG="${1:-release}"
BIN_NAME="DeviceBatteryBar"
APP_DISPLAY_NAME="Device Battery Bar"

swift build -c "$CONFIG"

BIN_PATH=".build/${CONFIG}/${BIN_NAME}"
APP_DIR="build/${APP_DISPLAY_NAME}.app"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' Resources/Info.plist)"

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

cp "$BIN_PATH" "$APP_DIR/Contents/MacOS/${BIN_NAME}"
cp Resources/Info.plist "$APP_DIR/Contents/Info.plist"
if [ -f Resources/AppIcon.icns ]; then
  cp Resources/AppIcon.icns "$APP_DIR/Contents/Resources/AppIcon.icns"
fi

# Local packages use an ad-hoc signature. This is not a Developer ID / notarized
# distribution signature. Failure must stop the release.
if ! codesign --force --deep --sign - "$APP_DIR"; then
  echo "error: ad-hoc codesign failed" >&2
  exit 1
fi
if ! codesign --verify --deep --strict "$APP_DIR"; then
  echo "error: codesign verification failed" >&2
  exit 1
fi

echo "Built: $APP_DIR"
echo "Version: ${VERSION} (${BUILD})"
echo "Signature: ad-hoc (local). Not notarized for public distribution."
echo "Install: cp -R \"$(pwd)/$APP_DIR\" /Applications/"
