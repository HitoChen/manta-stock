#!/bin/bash
set -eu
cd "$(dirname "$0")"
out=Chan.app/Contents
mkdir -p "$out/MacOS" "$out/Resources"
swiftc -swift-version 5 -target arm64-apple-macos14.0 -module-cache-path "${TMPDIR:-/tmp}/ChanModules" -O Sources/*.swift -o "$out/MacOS/Chan"
if [ -f Resources/AppIcon.icns ]; then
  cp Resources/AppIcon.icns "$out/Resources/AppIcon.icns"
fi
cat > "$out/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Chan</string>
<key>CFBundleIdentifier</key><string>local.xiyan.Chan</string>
<key>CFBundleName</key><string>MantaStock</string>
<key>CFBundleDisplayName</key><string>MantaStock</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSUIElement</key><true/>
<key>LSMinimumSystemVersion</key><string>14.0</string>
</dict></plist>
PLIST
SIGN_ID=$(security find-identity -v -p codesigning 2>/dev/null | grep "Developer ID Application" | head -n 1 | sed -E 's/.*"([^"]+)".*/\1/' || true)
if [ -n "$SIGN_ID" ]; then
  codesign --force --sign "$SIGN_ID" Chan.app
else
  codesign --force --sign - Chan.app
fi
