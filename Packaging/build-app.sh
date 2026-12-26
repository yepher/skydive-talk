#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
starter=no
sparkle=no
offline=no
for option in "$@"; do
    case "$option" in
        --with-starter) starter=yes ;;
        --with-sparkle) sparkle=yes ;;
        --offline) offline=yes ;;
        *) echo "Usage: $0 [--with-starter] [--with-sparkle] [--offline]" >&2; exit 2 ;;
    esac
done
shasum -a 256 -c Vendor/SHA256SUMS --quiet
mkdir -p .build
stage=$(mktemp -d "$PWD/.build/packaging.XXXXXX")
output=.build
set -- -c release --build-system swiftbuild
if [ "$offline" = yes ]; then
    set -- "$@" --disable-automatic-resolution
fi
if [ "$sparkle" = yes ]; then
    output=.build/with-sparkle
    mkdir -p "$output"
    if [ "$offline" = yes ]; then
        Packaging/sparkle.sh "$stage" --offline
    else
        Packaging/sparkle.sh "$stage" --allow-download
    fi
    set -- "$@" --scratch-path "$output/products" \
        -Xswiftc -DSKYDIVE_SPARKLE -Xswiftc "-F$stage" \
        -Xlinker "-F$stage" -Xlinker -rpath -Xlinker '@executable_path/../Frameworks'
fi
swift build "$@"
products=$(swift build "$@" --show-bin-path)
app="$stage/Skydive Talk.app"
resources="$app/Contents/Resources"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers" "$resources/Licenses" "$stage/App.iconset"
cp Packaging/Info.plist "$app/Contents/"
cp "$products/SkydiveTalk" "$app/Contents/MacOS/"
cp "$products/skydive" "$app/Contents/Helpers/"
for target in SkydiveTalk KokoroTTS MisakiSwift; do
    cp -R "$products/SkydiveTalk_$target.bundle" "$resources/"
done
for dependency in Kokoro MisakiSwift MLXUtilsLibrary; do
    cp "Vendor/$dependency/LICENSE" "$resources/Licenses/$dependency.txt"
done
cp Vendor/README.md "$resources/Licenses/Notices.md"
if [ "$sparkle" = yes ]; then
    mkdir -p "$app/Contents/Frameworks"
    mv "$stage/Sparkle.framework" "$app/Contents/Frameworks/"
    cp "$stage/LICENSE" "$resources/Licenses/Sparkle.txt"
    plist="$app/Contents/Info.plist"
    for key in SUEnableAutomaticChecks SUAutomaticallyUpdate SUAllowsAutomaticUpdates SUAllowsPackageUpdates; do
        plutil -insert "$key" -bool NO "$plist"
    done
    for key in SUVerifyUpdateBeforeExtraction SURequireSignedFeed SURequireFeedBundleIdentifier; do
        plutil -insert "$key" -bool YES "$plist"
    done
    plutil -insert SUSignedFeedFailureExpirationInterval -integer 0 "$plist"
    otool -L "$app/Contents/MacOS/SkydiveTalk" | grep -F '@rpath/Sparkle.framework/'
    otool -l "$app/Contents/MacOS/SkydiveTalk" | grep -F 'path @executable_path/../Frameworks '
fi
swift Packaging/Icon.swift "$stage/App.iconset"
iconutil -c icns "$stage/App.iconset" -o "$resources/SkydiveTalk.icns"
if [ "$starter" = yes ]; then
    # Only copy verified files named in the immutable SDK manifest. A local
    # cache can also contain compiled models and partial downloads.
    swift Packaging/BundleStarter.swift "$resources/KokoroStarter"
fi
codesign --force --sign - --timestamp=none --identifier com.yepher.SkydiveTalk.cli "$app/Contents/Helpers/skydive"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --deep --strict "$app"
if [ -e "$output/Skydive Talk.app" ]; then
    mv "$output/Skydive Talk.app" "$stage/Previous.app"
fi
mv "$app" "$output/"
echo "Built $PWD/$output/Skydive Talk.app"
