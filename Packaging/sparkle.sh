#!/bin/sh
# Called only by the explicit --with-sparkle build. Use the archive and
# SHA-256 from sparkle-project/Sparkle's tagged Package.swift.
set -eu
version=2.11.0
sha256=f5328479d1cc4474e22ee872b4bba05f1db736490aedf9edfa50cf07f98a6c15
cache=".build/sparkle-$version"
archive="$cache/Sparkle.zip"
stage=$1
mkdir -p "$cache"
if [ ! -f "$archive" ]; then
    echo "Fetching the official Sparkle $version SDK from GitHub."
    curl -qfsSL --proto '=https' \
        "https://github.com/sparkle-project/Sparkle/releases/download/$version/Sparkle-for-Swift-Package-Manager.zip" \
        -o "$stage/Sparkle.zip"
    printf '%s  %s\n' "$sha256" "$stage/Sparkle.zip" | shasum -a 256 -c -
    mv "$stage/Sparkle.zip" "$archive"
fi
printf '%s  %s\n' "$sha256" "$archive" | shasum -a 256 -c -
# Only the macOS runtime and its license. Keep all nested helpers and symlinks.
unzip -q "$archive" 'Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework/*' LICENSE -d "$stage"
mv "$stage/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework" "$stage/Sparkle.framework"
codesign --verify --deep --strict "$stage/Sparkle.framework"
