#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
testdir=$(mktemp -d)
trap 'rm -rf "$testdir"' EXIT
for unit in LocalFiles Spotify; do
    sed 's/URL.applicationSupportDirectory/URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)/g' "App/$unit.swift" > "$testdir/$unit.swift"
done
swiftc -target "$(uname -m)-apple-macosx14.0" Shared/L10n.swift "$testdir/LocalFiles.swift" "$testdir/Spotify.swift" Tests/StorageTests.swift -o "$testdir/check"
"$testdir/check" "$testdir"
sed '/^struct ReleaseSettings:/,$d' App/Releases.swift > "$testdir/Releases.swift"
swiftc -target "$(uname -m)-apple-macosx14.0" "$testdir/Releases.swift" Tests/ReleaseTests.swift -o "$testdir/release-check"
"$testdir/release-check"
