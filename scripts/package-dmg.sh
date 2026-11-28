#!/bin/bash
set -euo pipefail

cd -- "$(dirname -- "$0")/.."
app="$PWD/dist/M916 Control.app"
output="$PWD/dist/release"
stage=$(mktemp -d "${TMPDIR:-/tmp}/m916-dmg.XXXXXX")
trap 'rm -rf -- "$stage"' EXIT

if [[ ! -f "$app/Contents/Info.plist" || ! -x "$app/Contents/MacOS/M916Control" ]]; then
    echo 'No complete app bundle in dist. Building a temporary universal app for the DMG.'
    M916_APP_OUTPUT_DIR="$stage/build" ./scripts/build-app.sh
    app="$stage/build/M916 Control.app"
fi

plist="$app/Contents/Info.plist"
version=$(plutil -extract CFBundleShortVersionString raw -o - "$plist")
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo 'Expected an app version like 1.0.0.' >&2; exit 2; }

architectures=$(xcrun lipo -archs "$app/Contents/MacOS/M916Control")
case "$architectures" in
    'arm64 x86_64'|'x86_64 arm64') ;;
    *) echo 'Build the universal release app before creating a DMG.' >&2; exit 1 ;;
esac
codesign --verify --strict "$app"

mkdir -p "$stage/image" "$output"
staged_app="$stage/image/M916 Control.app"
ditto "$app" "$staged_app"
ln -s /Applications "$stage/image/Applications"

if [[ -n "${M916_SIGN_IDENTITY:-}" ]]; then
    sign_args=(--force --sign "$M916_SIGN_IDENTITY" --timestamp)
    if [[ -n "${M916_SIGN_KEYCHAIN:-}" ]]; then sign_args+=(--keychain "$M916_SIGN_KEYCHAIN"); fi
    codesign "${sign_args[@]}" --options runtime "$staged_app"
elif [[ -n "${M916_NOTARY_PROFILE:-}" ]]; then
    echo 'Set M916_SIGN_IDENTITY to a Developer ID Application identity before notarizing.' >&2
    exit 2
fi
codesign --verify --strict "$staged_app"

name="M916-Control-$version.dmg"
image="$stage/$name"
if diskutil_help=$(diskutil image create from --help 2>&1) && [[ "$diskutil_help" == *--volumeName* ]]; then
    diskutil image create from --volumeName 'M916 Control' --format UDZO "$stage/image" "$image"
else
    hdiutil create -volname 'M916 Control' -srcfolder "$stage/image" -format UDZO "$image"
fi
if [[ -n "${M916_SIGN_IDENTITY:-}" ]]; then
    codesign "${sign_args[@]}" --identifier local.m916.control.dmg "$image"
fi
if [[ -n "${M916_NOTARY_PROFILE:-}" ]]; then
    notary_args=(submit "$image" --keychain-profile "$M916_NOTARY_PROFILE" --wait)
    if [[ -n "${M916_SIGN_KEYCHAIN:-}" ]]; then notary_args+=(--keychain "$M916_SIGN_KEYCHAIN"); fi
    xcrun notarytool "${notary_args[@]}"
    xcrun stapler staple "$image"
    xcrun stapler validate "$image"
fi
hdiutil verify -quiet "$image"
mv -f "$image" "$output/$name"
(cd "$output" && shasum -a 256 "$name" > "$name.sha256")
printf '%s\n' "$output/$name"
