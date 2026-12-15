#!/bin/bash
set -eu
cd "$(dirname "$0")"
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
common=(-swift-version 5 -module-cache-path "${TMPDIR:-/tmp}/ChanModules" Sources/CandleDetails.swift Sources/ChartViewport.swift Sources/Core.swift Sources/Feed.swift Sources/Selection.swift Sources/Tracking.swift)
swiftc "${common[@]}" Tests/main.swift -o "$dir/tests"
"$dir/tests" "$@"
swiftc "${common[@]}" Tests/LoaderTests.swift -o "$dir/loader-tests"
"$dir/loader-tests"
