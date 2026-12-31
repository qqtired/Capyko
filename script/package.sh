#!/bin/bash
# Local, ad-hoc signed build for both supported Mac architectures.
set -euo pipefail
cd "$(dirname "$0")/.."
if command -v xcodegen >/dev/null; then xcodegen generate; fi
mkdir -p dist build
xcodebuild -quiet -project Capyko.xcodeproj -scheme Capyko -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath "$PWD/build" \
    'ARCHS=arm64 x86_64' ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO build
source_app="$PWD/build/Build/Products/Release/Capyko.app"
stage="$(mktemp -d "$PWD/build/Package-XXXXXX")"
ditto "$source_app" "$stage/Capyko.app"
app="$stage/Capyko.app"
# Strip object-file paths before signing the distributable copy.
xcrun strip -S "$app/Contents/MacOS/Capyko"
codesign --force --sign - --options runtime --timestamp=none "$app"
codesign --verify --deep --strict --verbose=2 "$app"
architectures="$(lipo -archs "$app/Contents/MacOS/Capyko")"
for cpu in arm64 x86_64; do
    case " $architectures " in
        *" $cpu "*) ;;
        *) echo "Missing architecture: $cpu" >&2; exit 1 ;;
    esac
done
plutil -lint "$app/Contents/Info.plist"
for file in LICENSE CapykoMono.icns Assets.car Metadata.appintents/extract.actionsdata {en,ru}.lproj/{Localizable,AppShortcuts}.strings; do
    test -s "$app/Contents/Resources/$file"
done
ln -s /Applications "$stage/Applications"
# Keep any previously built artifacts as separate snapshots.
out="$PWD/dist"
if [[ -e "$out/Capyko.app" || -e "$out/Capyko.dmg" ]]; then
    out="$(mktemp -d "$out/Capyko-XXXXXX")"
fi
ditto "$app" "$out/Capyko.app"
hdiutil create -quiet -fs HFS+ -format UDZO -volname Capyko -srcfolder "$stage" "$out/Capyko.dmg"
hdiutil verify "$out/Capyko.dmg" >/dev/null
# Only the application belongs in the signed automatic update payload.
ditto -c -k --keepParent "$app" "$out/Capyko.zip"
(cd "$out" && shasum -a 256 Capyko.dmg Capyko.zip > SHA256SUMS && shasum -a 256 -c SHA256SUMS)
printf 'Local ad-hoc build in %s\n' "$out"
