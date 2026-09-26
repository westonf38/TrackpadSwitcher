#!/bin/bash
# Builds TrackpadSwitcher.app next to this script.
# Requires Xcode Command Line Tools:  xcode-select --install
set -euo pipefail
cd "$(dirname "$0")"

APP="TrackpadSwitcher.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"

swiftc -O -swift-version 5 \
  -target "$(uname -m)-apple-macos14.0" \
  main.swift \
  -o "$APP/Contents/MacOS/TrackpadSwitcher" \
  -framework Cocoa -framework ApplicationServices -framework ServiceManagement -framework ScreenCaptureKit

cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>TrackpadSwitcher</string>
  <key>CFBundleDisplayName</key><string>Trackpad Switcher</string>
  <key>CFBundleIdentifier</key><string>com.weston.trackpadswitcher</string>
  <key>CFBundleExecutable</key><string>TrackpadSwitcher</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
EOF

codesign --force --sign - "$APP"
echo "Built $APP. Move it to /Applications and open it."
