#!/bin/bash
# Release Mac only. The verification key in the app must match this Keychain entry.
set -euo pipefail
out="${1:?Usage: ./script/sign-update.sh path/to/packaged-release}"
sign="${SPARKLE_BIN:?Set SPARKLE_BIN to the verified Sparkle 2 bin directory}/sign_update"
build=$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$out/Capyko.app/Contents/Info.plist")
[[ "$build" =~ ^[1-9][0-9]*$ && -x "$sign" ]] || exit 1
[[ ! -e "$out/mac-beta.json" ]] || { echo 'A manifest already exists.' >&2; exit 1; }
(cd "$out" && shasum -a 256 -c SHA256SUMS)
codesign --verify --deep --strict "$out/Capyko.app"
digest=$(shasum -a 256 "$out/Capyko.zip" | awk '{print $1}')
printf 'solutions.tired.Capyko.mac-zip.v1\n%s\n%s\n' "$build" "$digest" > "$out/message.txt"
signature=$("$sign" --account solutions.tired.Capyko.source-releases -p "$out/message.txt")
[[ "$signature" =~ ^[A-Za-z0-9+/]{86}==$ ]] || exit 1
printf '{"build":%s,"sha256":"%s","signature":"%s"}\n' "$build" "$digest" "$signature" > "$out/mac-beta.json"
