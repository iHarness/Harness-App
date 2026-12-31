#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
build=$(mktemp -d)
trap 'rm -rf "$build"' EXIT
# Swift tests and Cargo use separate build directories. Require both before packaging.
swift_checks() {
    swiftc App/ConnectionPlan.swift Tests/ConnectionTests.swift -o "$build/connection-tests"
    "$build/connection-tests"
    swiftc Shared/L10n.swift Shared/DownloadPolicy.swift Shared/Library.swift Tests/LibraryTests.swift -o "$build/library-tests"
    "$build/library-tests"
    swiftc Shared/SetupPacket.swift Tests/SetupTests.swift -o "$build/setup-tests"
    "$build/setup-tests"
    bash Tests/storage-test.sh
    swiftc Shared/L10n.swift Shared/Library.swift Shared/DownloadPolicy.swift App/Backup.swift Tests/BackupTests.swift -target "$(uname -m)-apple-macosx14.0" -o "$build/backup-tests"
    "$build/backup-tests"
    swiftc Shared/L10n.swift Shared/Library.swift Shared/DownloadPolicy.swift App/LocalFiles.swift App/Spotify.swift App/Catalog.swift Tests/CatalogTests.swift -target "$(uname -m)-apple-macosx14.0" -o "$build/catalog-tests"
    "$build/catalog-tests"
}
swift_checks &
checks=$!
trap 'wait "$checks" 2>/dev/null || true; rm -rf "$build"' EXIT
export IPHONEOS_DEPLOYMENT_TARGET=17.4
cargo test --locked --manifest-path Probe/Cargo.toml
cargo build --locked --manifest-path Probe/Cargo.toml --release --target aarch64-apple-ios
wait "$checks"
xcodegen generate
xcodebuild -quiet -project Orbit.xcodeproj -scheme Orbit -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath "$build" CODE_SIGNING_ALLOWED=NO build
mkdir "$build/Payload"
mv "$build/Build/Products/Release-iphoneos/Orbit.app" "$build/Payload/"
test -f "$build/Payload/Orbit.app/PlugIns/OrbitWidget.appex/OrbitWidget"
test -f "$build/Payload/Orbit.app/Assets.car"
for variant in Winter Anime Dark Minimal Glass Midnight OLED; do
    /usr/libexec/PlistBuddy -c "Print :CFBundleIcons:CFBundleAlternateIcons:$variant" "$build/Payload/Orbit.app/Info.plist" >/dev/null
done
(cd "$build" && zip -qry Harness.zip Payload && mv Harness.zip Payload/Orbit.app/Harness.seed)
HARNESS_SEED="$build/Payload/Orbit.app/Harness.seed" cargo test --locked --manifest-path Probe/Cargo.toml embedded_seed -- --ignored
(cd "$build" && zip -qry -n .seed Orbit.ipa Payload)
cp "$build/Orbit.ipa" .
