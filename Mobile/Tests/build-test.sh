#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
folder=$(mktemp -d)
trap 'rm -rf "$folder"' EXIT
app="$folder/Payload/OrbitTest.app"
mkdir -p "$app"
for entry in "120:Icon60@2x" "180:Icon60@3x"; do
    sips -z "${entry%%:*}" "${entry%%:*}" ../App/Assets.xcassets/Minimal.appiconset/Orbit.png --out "$app/${entry#*:}.png" >/dev/null
done
xcrun --sdk iphoneos swiftc -parse-as-library -target arm64-apple-ios17.4 -sdk "$(xcrun --sdk iphoneos --show-sdk-path)" -O LaunchTest.swift -o "$app/OrbitTest"
cat > "$app/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.smokedevv.launchtest</string>
<key>CFBundleIcons</key><dict><key>CFBundlePrimaryIcon</key><dict><key>CFBundleIconFiles</key><array><string>Icon60</string></array></dict></dict>
<key>CFBundleName</key><string>OrbitTest</string>
<key>CFBundleDisplayName</key><string>Harness Test</string>
<key>CFBundleExecutable</key><string>OrbitTest</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
<key>CFBundleShortVersionString</key><string>1.1</string>
<key>CFBundleVersion</key><string>3</string>
<key>CFBundleSupportedPlatforms</key><array><string>iPhoneOS</string></array>
<key>UIDeviceFamily</key><array><integer>1</integer></array>
<key>LSRequiresIPhoneOS</key><true/>
<key>UILaunchScreen</key><dict/>
<key>MinimumOSVersion</key><string>17.4</string>
</dict></plist>
PLIST
plutil -lint "$app/Info.plist"
(cd "$folder" && zip -qry OrbitTest.ipa Payload)
cp "$folder/OrbitTest.ipa" .
plutil -replace CFBundleShortVersionString -string 1.2 "$app/Info.plist"
plutil -replace CFBundleVersion -string 4 "$app/Info.plist"
(cd "$folder" && zip -qry HarnessTest.ipa Payload)
cp "$folder/HarnessTest.ipa" .
