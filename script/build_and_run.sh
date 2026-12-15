#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mode="${1:-run}"
app="$PWD/dist/MantaStock 本地版.app"
binary="$app/Contents/MacOS/MantaStockLocal"
case "$mode" in
    run|--debug|--logs|--telemetry|--verify) ;;
    *) echo "usage: $0 [run|--debug|--logs|--telemetry|--verify]" >&2; exit 2 ;;
esac
# Only stop a development instance running from this checkout.
pkill -f "^$binary( |$)" 2>/dev/null || true
./build.sh
/usr/bin/open -n "$app"
case "$mode" in
    --debug) lldb -n MantaStockLocal ;;
    --logs) /usr/bin/log stream --info --predicate 'process == "MantaStockLocal"' ;;
    --telemetry) tail -F "$HOME/Library/Logs/Chan.log" ;;
    --verify) sleep 2; pgrep -f "^$binary( |$)" ;;
esac
