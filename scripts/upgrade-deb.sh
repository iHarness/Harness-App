#!/usr/bin/env bash
# Keep the installed Debian identity across the Harness rename. Otherwise
# the new package would collide with Orbit's /usr/bin/orbit and icon files.
set -euo pipefail
package=$(realpath "$1")
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
dpkg-deb -R "$package" "$dir/root"
test -x "$dir/root/usr/bin/orbit"
test "$(dpkg-deb -f "$package" Package)" = harness
sed -i 's/^Package: harness$/Package: orbit/;s/^Description: .*/Description: Harness - iPhone app installer/' "$dir/root/DEBIAN/control"
mv "$dir/root/usr/share/applications/Harness.desktop" "$dir/root/usr/share/applications/com.smokedevv.orbit.desktop.desktop"
if [[ -f "$dir/root/DEBIAN/md5sums" ]]; then
    (cd "$dir/root" && find usr -type f -print0 | sort -z | xargs -0 md5sum > DEBIAN/md5sums)
fi
dpkg-deb -Zxz -z4 --root-owner-group -b "$dir/root" "$dir/result.deb"
test "$(dpkg-deb -f "$dir/result.deb" Package)" = orbit
mv "$dir/result.deb" "$package"
