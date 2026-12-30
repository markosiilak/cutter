#!/usr/bin/env bash
# Builds and installs "Cutter Hotkey.app": ⌃⌥C in Final Cut Pro.
set -euo pipefail
cd "$(dirname "$0")"

app="$HOME/Applications/Cutter Hotkey.app"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
swiftc -O -swift-version 5 Sources/Shared/*.swift Sources/Hotkey/*.swift -o "$tmp/CutterHotkey"

pkill -x CutterHotkey || true
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp "$tmp/CutterHotkey" "$app/Contents/MacOS/CutterHotkey"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>CutterHotkey</string>
<key>CFBundleIdentifier</key><string>ee.cutter.hotkey</string>
<key>CFBundleName</key><string>Cutter Hotkey</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
codesign --force --sign "${SIGN_IDENTITY:--}" "$app"
open "$app"
echo "Installed and started $app"
