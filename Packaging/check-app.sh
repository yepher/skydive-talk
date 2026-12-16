#!/bin/sh
# Verify the exact signed bytes before and after reading an embedded starter.
set -eu
cd "$(dirname "$0")/.."
app="$PWD/.build/Skydive Talk.app"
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
SKYDIVE_TEST_STARTER="$starter" swift test
snapshot after-tests
cmp "$report/before" "$report/after-tests"
if [ "${1:-}" = "--play" ]; then
    "$app/Contents/MacOS/SkydiveTalk" --check-playback
    snapshot after-playback
    cmp "$report/before" "$report/after-playback"
fi
echo "Signature verified and app files unchanged. Hash lists in $report"
