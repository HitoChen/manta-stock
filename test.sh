#!/bin/bash
set -eu
cd "$(dirname "$0")"
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
swiftc -module-cache-path "${TMPDIR:-/tmp}/ChanModules" Sources/Core.swift Sources/Feed.swift Tests/main.swift -o "$dir/tests"
"$dir/tests"
