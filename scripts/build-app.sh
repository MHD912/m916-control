#!/bin/bash
set -euo pipefail

cd -- "$(dirname -- "$0")/.."
project="$PWD"
cache="$project/.build"
mkdir -p "$cache/module-cache"
export CLANG_MODULE_CACHE_PATH="$cache/module-cache"

configuration="${1:-release}"
if [[ "$configuration" != "debug" && "$configuration" != "release" ]]; then
    echo "Usage: $0 [debug|release] [Swift build options]" >&2
    exit 2
fi
if [[ "$#" -gt 0 ]]; then shift; fi

bin=()
if [[ "$configuration" == "release" ]]; then
    for arch in arm64 x86_64; do
        # SwiftPM build systems can reuse the same output path across target triples.
        swift_args=("$@" --scratch-path "$cache/app-$arch" -c release --triple "$arch-apple-macosx")
        swift build "${swift_args[@]}"
        output=$(swift build "${swift_args[@]}" --show-bin-path)
        bin+=("$output/M916Control")
    done
else
    swift_args=("$@" --scratch-path "$cache/app-debug" -c debug)
    swift build "${swift_args[@]}"
    output=$(swift build "${swift_args[@]}" --show-bin-path)
    bin+=("$output/M916Control")
fi

app="${M916_APP_OUTPUT_DIR:-$project/dist}/M916 Control.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
plist="$app/Contents/Info.plist"
cp Packaging/Info.plist "$plist"
if [[ -n "${M916_APP_VERSION:-}" ]]; then
    [[ "$M916_APP_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo 'Expected an app version like 1.0.0.' >&2; exit 2; }
    plutil -replace CFBundleShortVersionString -string "$M916_APP_VERSION" "$plist"
fi
if [[ -n "${M916_BUILD_NUMBER:-}" ]]; then
    [[ "$M916_BUILD_NUMBER" =~ ^[1-9][0-9]*$ ]] || { echo 'Expected a positive build number.' >&2; exit 2; }
    plutil -replace CFBundleVersion -string "$M916_BUILD_NUMBER" "$plist"
fi
cp LICENSE "$app/Contents/Resources/LICENSE"
if [[ "${#bin[@]}" -eq 2 ]]; then
    xcrun lipo -create "${bin[@]}" -output "$app/Contents/MacOS/M916Control"
else
    cp "${bin[0]}" "$app/Contents/MacOS/M916Control"
fi
for localization in Packaging/Localizations/*.lproj; do
    if [[ -d "$localization" ]]; then cp -R "$localization" "$app/Contents/Resources/"; fi
done
swift -module-cache-path "$cache/module-cache" Packaging/MakeIcon.swift "$app/Contents/Resources"
codesign --force --sign - --identifier local.m916.control "$app"
codesign --verify --strict "$app"
echo "$app"
