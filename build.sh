#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
app="dist/MantaStock 本地版.app"
out="$app/Contents"
# Fresh checkouts can build without modifying the login keychain. Reuse
# the optional local identity across builds to keep Accessibility stable.
identity=""
if [[ "${MANTASTOCK_ADHOC:-0}" != 1 ]]; then
  keychain="$HOME/Library/Keychains/login.keychain-db"
  if [[ -f "$keychain" ]]; then
    identity=$(/usr/bin/security find-identity -p codesigning "$keychain" |
      awk -F'"' '$2 == "MantaStock Local Code Signing" {split($1, fields, " "); print fields[2]}' | sort -u)
    if [[ -z "$identity" ]] && /usr/bin/security find-certificate -c "MantaStock Local Code Signing" "$keychain" >/dev/null 2>&1; then
      echo "Local certificate found without a usable private key. Check Keychain Access." >&2
      exit 1
    fi
  fi
fi
if [[ -z "$identity" ]]; then
  identity="-"
  echo "Using ad hoc signing. Rebuilds may require Accessibility permission again." >&2
elif [[ ! "$identity" =~ ^[a-fA-F0-9]{40}$ ]]; then
  echo "Expected exactly one MantaStock Local Code Signing identity. See README.md." >&2
  exit 1
fi
mkdir -p "$out/MacOS" "$out/Resources"
swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" -module-cache-path "${TMPDIR:-/tmp}/ChanModules" -O Sources/*.swift -o "$out/MacOS/MantaStockLocal"
if [ -f Resources/AppIcon.icns ]; then
  cp Resources/AppIcon.icns "$out/Resources/AppIcon.icns"
fi
cat > "$out/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>MantaStockLocal</string>
<key>CFBundleIdentifier</key><string>local.superstock.MantaStock</string>
<key>CFBundleName</key><string>MantaStock 本地版</string>
<key>CFBundleDisplayName</key><string>MantaStock 本地版</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0.5</string>
<key>CFBundleVersion</key><string>6</string>
<key>NSHighResolutionCapable</key><true/>
<key>LSMinimumSystemVersion</key><string>14.0</string>
</dict></plist>
PLIST
codesign --force --timestamp=none --sign "$identity" "$app"
if [[ "$identity" == "-" ]]; then
  codesign --verify --strict "$app"
else
  codesign --verify --strict -R="identifier \"local.superstock.MantaStock\" and certificate leaf = H\"$identity\"" "$app"
fi
