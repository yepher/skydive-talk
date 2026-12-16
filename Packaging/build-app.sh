#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
shasum -a 256 -c Vendor/SHA256SUMS --quiet
swift build -c release --build-system swiftbuild
products=$(swift build -c release --build-system swiftbuild --show-bin-path)
stage=$(mktemp -d "$PWD/.build/packaging.XXXXXX")
app="$stage/Skydive Talk.app"
resources="$app/Contents/Resources"
mkdir -p "$app/Contents/MacOS" "$resources/Licenses" "$stage/App.iconset"
cp Packaging/Info.plist "$app/Contents/"
cp "$products/SkydiveTalk" "$app/Contents/MacOS/"
for target in SkydiveTalk KokoroTTS MisakiSwift; do
    cp -R "$products/SkydiveTalk_$target.bundle" "$resources/"
done
for dependency in Kokoro MisakiSwift MLXUtilsLibrary; do
    cp "Vendor/$dependency/LICENSE" "$resources/Licenses/$dependency.txt"
done
cp Vendor/README.md "$resources/Licenses/Notices.md"
swift Packaging/Icon.swift "$stage/App.iconset"
iconutil -c icns "$stage/App.iconset" -o "$resources/SkydiveTalk.icns"
if [ "${1:-}" = "--with-starter" ]; then
    # Only copy verified files named in the immutable SDK manifest. A local
    # cache can also contain compiled models and partial downloads.
    swift Packaging/BundleStarter.swift "$resources/KokoroStarter"
fi
codesign --force --sign - --timestamp=none "$app"
codesign --verify --deep --strict "$app"
if [ -e ".build/Skydive Talk.app" ]; then
    mv ".build/Skydive Talk.app" "$stage/Previous.app"
fi
mv "$app" .build/
echo "Built $PWD/.build/Skydive Talk.app"
