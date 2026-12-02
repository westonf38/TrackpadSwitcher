#!/bin/bash
# Builds TrackpadSwitcher.app next to this script.
# Requires Xcode Command Line Tools:  xcode-select --install
set -euo pipefail
cd "$(dirname "$0")"

APP="TrackpadSwitcher.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

# Build for Apple Silicon and Intel, then combine into one universal binary.
BUILD="$(mktemp -d)"
for arch in arm64 x86_64; do
  swiftc -O -swift-version 5 \
    -target "$arch-apple-macos14.0" \
    *.swift \
    -o "$BUILD/TrackpadSwitcher-$arch" \
    -framework Cocoa -framework ApplicationServices -framework ServiceManagement \
    -framework ScreenCaptureKit -framework SwiftUI
done
lipo -create "$BUILD"/TrackpadSwitcher-* -output "$APP/Contents/MacOS/TrackpadSwitcher"
rm -rf "$BUILD"

# App icon: the app draws it, then sips/iconutil turn it into an .icns.
ICONDIR="$(mktemp -d)"
ICONSET="$ICONDIR/AppIcon.iconset"
mkdir -p "$ICONSET"
"$APP/Contents/MacOS/TrackpadSwitcher" --render-icon "$ICONSET/icon_512x512@2x.png"
for size in 16 32 128 256 512; do
  sips -z $size $size "$ICONSET/icon_512x512@2x.png" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
  if [ $size -ne 512 ]; then
    double=$((size * 2))
    sips -z $double $double "$ICONSET/icon_512x512@2x.png" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
  fi
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$ICONDIR"

cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>TrackpadSwitcher</string>
  <key>CFBundleDisplayName</key><string>Trackpad Switcher</string>
  <key>CFBundleIdentifier</key><string>com.weston.trackpadswitcher</string>
  <key>CFBundleExecutable</key><string>TrackpadSwitcher</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>2.1</string>
  <key>CFBundleVersion</key><string>3</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
EOF

# Sign with a local certificate if there is one, so macOS keeps the
# Accessibility and Screen Recording permissions across rebuilds. Without it
# the app is signed ad hoc, and each rebuild needs the permissions again.
IDENTITY="TrackpadSwitcher Local Signing"
if security find-certificate -c "$IDENTITY" >/dev/null 2>&1; then
  codesign --force --sign "$IDENTITY" "$APP"
else
  codesign --force --sign - "$APP"
fi
echo "Built $APP. Move it to /Applications and open it."
