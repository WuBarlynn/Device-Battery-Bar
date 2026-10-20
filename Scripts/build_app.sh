#!/usr/bin/env bash
# Build DeviceBatteryBar and assemble a distributable .app bundle.
# Usage: ./Scripts/build_app.sh [release|debug]
set -euo pipefail

cd "$(dirname "$0")/.."   # DeviceBatteryBar/

CONFIG="${1:-release}"
BIN_NAME="DeviceBatteryBar"
APP_DISPLAY_NAME="Device Battery Bar"

swift build -c "$CONFIG"

BIN_PATH=".build/${CONFIG}/${BIN_NAME}"
APP_DIR="build/${APP_DISPLAY_NAME}.app"

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

cp "$BIN_PATH" "$APP_DIR/Contents/MacOS/${BIN_NAME}"
cp Resources/Info.plist "$APP_DIR/Contents/Info.plist"
if [ -f Resources/AppIcon.icns ]; then
  cp Resources/AppIcon.icns "$APP_DIR/Contents/Resources/AppIcon.icns"
fi

# Ad-hoc signature so SMAppService (launch-at-login) and notifications work.
codesign --force --deep --sign - "$APP_DIR" >/dev/null 2>&1 || true

echo "Built: $APP_DIR"
echo "Install: cp -R \"$(pwd)/$APP_DIR\" /Applications/"
