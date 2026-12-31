#!/bin/zsh
# Builds build/UsageWidget.app (menu bar app + embedded WidgetKit extension) with SwiftPM only.
# Signing is ad-hoc ("-"): no certificate, keychain, or Apple account is used.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --product UsageWidgetApp
swift build -c release --product UsageWidgetExtension
BIN="$(swift build -c release --show-bin-path)"

APP="build/UsageWidget.app"
APPEX="$APP/Contents/PlugIns/UsageWidgetExtension.appex"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APPEX/Contents/MacOS"

cp "$BIN/UsageWidgetApp" "$APP/Contents/MacOS/"
cp Support/App-Info.plist "$APP/Contents/Info.plist"
cp "$BIN/UsageWidgetExtension" "$APPEX/Contents/MacOS/"
cp Support/Widget-Info.plist "$APPEX/Contents/Info.plist"

# macOS caches each extension's widget list per bundle version. A fresh build number on every
# build makes it re-read the list, so newly added widgets show up in the widget gallery.
BUILD_NUMBER="$(date +%Y%m%d%H%M%S)"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APPEX/Contents/Info.plist"

codesign --force --sign - --entitlements Support/Widget.entitlements "$APPEX"
codesign --force --sign - "$APP"
codesign --verify --deep --strict "$APP"
echo "Built $APP"
