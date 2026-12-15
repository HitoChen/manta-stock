#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

ARCH="${1:-arm64}"
APP_NAME="MantaStock"
VERSION="1.0.0"
BUNDLE_ID="local.xiyan.Chan"
DIST_DIR="dist"
APP_BUNDLE="$DIST_DIR/$APP_NAME-$ARCH.app"
DMG_PATH="$DIST_DIR/$APP_NAME-$VERSION-$ARCH.dmg"
VOL_NAME="$APP_NAME $VERSION"

SIGN_ID=$(security find-identity -v -p codesigning 2>/dev/null | grep "Developer ID Application" | head -n 1 | sed -E 's/.*"([^"]+)".*/\1/' || true)
if [ -z "$SIGN_ID" ]; then
  echo "ERROR: No 'Developer ID Application' signing identity found in keychain." >&2
  exit 1
fi

echo "==> Using signing identity: $SIGN_ID (arch: $ARCH)"
mkdir -p "$DIST_DIR"
rm -rf "$APP_BUNDLE" "$DMG_PATH"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

BIN_OUT="$APP_BUNDLE/Contents/MacOS/MantaStock"
compile_arch() {
  local target_arch="$1"
  local out_file="$2"
  echo "==> Compiling release binary ($target_arch, macOS 14+)..."
  swiftc -swift-version 5 \
    -target "${target_arch}-apple-macos14.0" \
    -module-cache-path "${TMPDIR:-/tmp}/ChanModules-${target_arch}" \
    -O \
    Sources/*.swift \
    -o "$out_file"
}

if [ "$ARCH" = "universal" ]; then
  TMP_BIN_DIR=$(mktemp -d)
  compile_arch "arm64" "$TMP_BIN_DIR/MantaStock-arm64"
  compile_arch "x86_64" "$TMP_BIN_DIR/MantaStock-x86_64"
  lipo -create "$TMP_BIN_DIR/MantaStock-arm64" "$TMP_BIN_DIR/MantaStock-x86_64" -output "$BIN_OUT"
  rm -rf "$TMP_BIN_DIR"
else
  compile_arch "$ARCH" "$BIN_OUT"
fi

file "$BIN_OUT"

if [ -f Resources/AppIcon.icns ]; then
  cp Resources/AppIcon.icns "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi

cat > "$APP_BUNDLE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>MantaStock</string>
<key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
<key>CFBundleName</key><string>$APP_NAME</string>
<key>CFBundleDisplayName</key><string>$APP_NAME</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSUIElement</key><true/>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST

echo "==> Signing $APP_BUNDLE (Hardened Runtime + Timestamp)..."
codesign --force --deep --options runtime --timestamp --sign "$SIGN_ID" "$APP_BUNDLE"

echo "==> Verifying app signature..."
codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"

echo "==> Creating visual DMG installer: $DMG_PATH ..."
STAGE_DIR=$(mktemp -d)
RW_DMG="$STAGE_DIR/rw.dmg"
MOUNT_DIR=""
cleanup() {
  if [ -n "$MOUNT_DIR" ] && [ -d "$MOUNT_DIR" ]; then
    hdiutil detach "$MOUNT_DIR" -force >/dev/null 2>&1 || true
  fi
  rm -rf "$STAGE_DIR"
}
trap cleanup EXIT

mkdir -p "$STAGE_DIR/src/.background"
cp -R "$APP_BUNDLE" "$STAGE_DIR/src/$APP_NAME.app"
ln -s /Applications "$STAGE_DIR/src/Applications"
if [ -f Resources/dmg_bg.png ]; then
  cp Resources/dmg_bg.png "$STAGE_DIR/src/.background/bg.png"
fi

hdiutil create \
  -volname "$VOL_NAME" \
  -srcfolder "$STAGE_DIR/src" \
  -ov -format UDRW \
  -size 30m \
  "$RW_DMG" >/dev/null

MOUNT_DIR=$(hdiutil attach -readwrite -noverify -noautoopen "$RW_DMG" | awk -F'\t' '/\/Volumes\//{print $NF; exit}')
if [ -n "$MOUNT_DIR" ] && [ -f "$MOUNT_DIR/.background/bg.png" ]; then
  echo "==> Applying Finder installer layout on $MOUNT_DIR ..."
  if osascript <<OSA 2>/dev/null
tell application "Finder"
  tell disk "$VOL_NAME"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {200, 160, 800, 540}
    set viewOptions to the icon view options of container window
    set arrangement of viewOptions to not arranged
    set icon size of viewOptions to 96
    set text size of viewOptions to 13
    set background picture of viewOptions to file ".background:bg.png"
    set position of item "MantaStock.app" of container window to {165, 185}
    set position of item "Applications" of container window to {435, 185}
    close
    open
    update without registering applications
    delay 1
    close
  end tell
end tell
OSA
  then
    echo "==> Finder visual layout applied."
  else
    echo "==> Note: Finder AppleScript skipped; DMG still valid."
  fi
  sync
fi

hdiutil detach "$MOUNT_DIR" >/dev/null
MOUNT_DIR=""

hdiutil convert "$RW_DMG" -format UDZO -imagekey zlib-level=9 -o "$DMG_PATH" >/dev/null

echo "==> Signing DMG..."
codesign --force --timestamp --sign "$SIGN_ID" "$DMG_PATH"
codesign --verify --verbose=2 "$DMG_PATH"

echo "==> Done!"
ls -lh "$DMG_PATH"
