#!/bin/bash
# Local macOS builds need a stable signing requirement across updates.
set -euo pipefail
cd "$(dirname "$0")"
identity=${MANTA_SIGN_ID:-$(security find-identity -v -p codesigning |
  awk '/"Developer ID Application:/ && !found { print $2; found=1 }')}
if [[ -z "$identity" ]]; then
  echo '需要 Developer ID Application 证书，或用 MANTA_SIGN_ID 指定固定的本地代码签名证书。' >&2
  exit 1
fi
npm run tauri build -- --debug --bundles app
app=src-tauri/target/debug/bundle/macos/MantaStock.app
codesign --force --options runtime --sign "$identity" "$app"
codesign --verify --deep --strict "$app"
mkdir -p ../dist
ditto "$app" "../dist/MantaStock V2.app"
codesign --verify --deep --strict "../dist/MantaStock V2.app"
