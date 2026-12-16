#!/bin/sh
# Verify the exact signed bytes before and after reading an embedded starter.
set -eu
cd "$(dirname "$0")/.."
output="$PWD/.build"
play=no
sparkle=no
for option in "$@"; do
    case "$option" in
        --play) play=yes ;;
        --with-sparkle) output="$PWD/.build/with-sparkle"; sparkle=yes ;;
        *) echo "Usage: $0 [--with-sparkle] [--play]" >&2; exit 2 ;;
    esac
done
app="$output/Skydive Talk.app"
starter="$app/Contents/Resources/KokoroStarter"
test -f "$starter/KokoroRuntimeManifest.json" || {
    echo 'Build with --with-starter first.' >&2
    exit 1
}
report=$(mktemp -d "$PWD/.build/verification.XXXXXX")
snapshot() {
    codesign --verify --deep --strict --verbose=2 "$app"
    (cd "$app" && find . -type f -exec shasum -a 256 {} + | LC_ALL=C sort) > "$report/$1"
}
snapshot before
set --
if [ "$sparkle" = yes ]; then
    frameworks="$app/Contents/Frameworks"
    test -f "$frameworks/Sparkle.framework/Sparkle"
    set -- --scratch-path "$output/checks" \
        -Xswiftc -DSKYDIVE_SPARKLE -Xswiftc "-F$frameworks" \
        -Xlinker "-F$frameworks" -Xlinker -rpath -Xlinker "$frameworks"
fi
SKYDIVE_TEST_STARTER="$starter" swift test "$@"
snapshot after-tests
cmp "$report/before" "$report/after-tests"
if [ "$play" = yes ]; then
    "$app/Contents/MacOS/SkydiveTalk" --check-playback
    snapshot after-playback
    cmp "$report/before" "$report/after-playback"
fi
echo "Signature verified and app files unchanged. Hash lists in $report"
