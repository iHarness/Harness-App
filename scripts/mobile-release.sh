#!/usr/bin/env bash
# Stage a new mobile release locally. Never publish or rebuild desktop here.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
out=$(realpath "$1")
test -s "$out/Harness.ipa"
repo=iHarness/Harness-Website
tag=$(gh release view -R "$repo" --json tagName -q .tagName)
gh release download "$tag" -R "$repo" -D "$out" -p 'Harness-Linux-amd64.deb*' -p 'Harness-Windows-x64.exe*' -p latest.json -p ios.json
python3 -B - "$out" <<'PY'
import base64,json,pathlib,plistlib,sys,zipfile
root=pathlib.Path(sys.argv[1])
previous=json.loads(base64.b64decode(json.loads((root/'ios.json').read_text())['message']))
with zipfile.ZipFile(root/'Harness.ipa') as z:
    info=plistlib.loads(z.read('Payload/Orbit.app/Info.plist'))
assert int(info['CFBundleVersion'])>previous['build']
assert info['CFBundleShortVersionString']!=previous['version']
assert json.loads((root/'latest.json').read_text())['version']==json.loads(pathlib.Path('Desktop/src-tauri/tauri.conf.json').read_text())['version']
PY
# Verify the existing desktop signatures without re-signing downloaded binaries.
python3 -B scripts/sign_release.py "$out" --reuse-desktop
(cd "$out"; sha256sum -c SHA256SUMS.txt)
