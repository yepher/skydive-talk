#!/bin/bash
# Builds, signs, notarizes and publishes Skydive Talk to GitHub Releases.
#
#   Packaging/publish.sh             Release the next patch version after the latest tag
#   Packaging/publish.sh 0.3.0       Release a specific version
#   Packaging/publish.sh --dry-run   Build and package only; no Apple or GitHub upload
#
# If a run stops partway, run it again from the same commit to continue.
# Setup and environment overrides are in Packaging/Updates.md.
set -euo pipefail
cd "$(dirname "$0")/.."

repo="yepher/skydive-talk"
notary_profile="${SKYDIVE_NOTARY_PROFILE:-skydive-talk-notary}"
account="skydive-talk"

fail() { printf 'publish: %s\n' "$1" >&2; exit 1; }
step() { printf '\n==> %s\n' "$1"; }
release() { /usr/bin/python3 -I -B Packaging/release.py "$@"; }

dry_run=false
version=""
for arg in "$@"; do
    case "$arg" in
        --dry-run) dry_run=true ;;
        -*) fail "unknown option $arg" ;;
        *) [[ -z "$version" ]] || fail "only one version may be given"; version="$arg" ;;
    esac
done

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

step "Checking prerequisites"
git fetch --quiet origin --tags || fail "couldn't read tags from origin"
last_tag="$(git tag --list 'v*' | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | sort -V | tail -1)"
[[ -n "$last_tag" ]] || fail "no previous release tag found"
last="${last_tag#v}"
[[ -n "$version" ]] || version="${last%.*}.$((${last##*.} + 1))"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "version must look like 0.2.0, got '$version'"
tag="v$version"
# Sparkle compares build numbers. The signed feed of the last release is the record.
gh release download "$last_tag" --repo "$repo" --pattern appcast.xml --dir "$work" || fail "couldn't download the $last_tag feed"
last_build="$(sed -n 's/.*<sparkle:version>\([0-9]*\)<.*/\1/p' "$work/appcast.xml" | sort -n | tail -1)"
[[ -n "$last_build" ]] || fail "no build number in the $last_tag feed"
build=$((last_build + 1))
name="SkydiveTalk-$version-$build-arm64-heart"

# One notes file is shown in the update window and on GitHub.
notes="Packaging/ReleaseNotes/$tag.md"
if [[ ! -f "$notes" ]]; then
    notes="$work/notes.md"
    git log --no-merges --format='- %s' "$last_tag..HEAD" >"$notes"
    [[ -s "$notes" ]] || fail "nothing has changed since $last_tag"
fi
settings=(--github-releases --with-starter --version "$version" --build "$build")

if $dry_run; then
    step "Building a preview of $version (build $build)"
    # This exact folder holds only this script's own reproducible preview.
    rm -rf ".build/releases/preview-$name"
    release --dry-run "${settings[@]}" --notes "$notes"
    exit 0
fi

identity="${SKYDIVE_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | grep -o '"Developer ID Application: [^"]*"' | head -1 | tr -d '"' || true)}"
[[ -n "$identity" ]] || fail "no valid Developer ID Application certificate in the Keychain"
xcrun notarytool history --keychain-profile "$notary_profile" >/dev/null 2>&1 || fail "notary profile '$notary_profile' is missing or rejected (see Packaging/Updates.md)"
gh auth status >/dev/null 2>&1 || fail "gh is not logged in"
[[ -z "$(git status --porcelain)" ]] || fail "working tree has uncommitted changes"
[[ "$(git branch --show-current)" == "main" ]] || fail "releases are cut from main"
commit="$(git rev-parse HEAD)"
[[ "$commit" == "$(git rev-parse origin/main)" ]] || fail "main is not in sync with origin/main"
! gh release view "$tag" --repo "$repo" >/dev/null 2>&1 || fail "$tag is already on GitHub"
if git rev-parse -q --verify "refs/tags/$tag" >/dev/null; then
    [[ "$(git rev-parse "$tag^{commit}")" == "$commit" ]] || fail "tag $tag already names another commit"
fi
Packaging/sparkle.sh "$work" --release-tools >/dev/null
public_key="$("$work/bin/generate_keys" --account "$account" -p)" || fail "no Sparkle signing key '$account' in the Keychain"

submission="ReleaseArtifacts/submission-$name"
signed="ReleaseArtifacts/signed-$name"
receipt="$submission/notary-result.json"
inputs=("${settings[@]}" --previous-feed "$work/appcast.xml" --commit "$commit" --account "$account"
        --public-key "$public_key" --developer-id "$identity")

if [[ -d "$submission" ]]; then
    [[ "$(plutil -extract commit raw "$submission/submission.json")" == "$commit" ]] || fail "$submission was built from another commit; move it aside first"
    step "Continuing with the signed $version (build $build)"
else
    step "Building, testing and signing $version (build $build)"
    release --prepare-submission "${inputs[@]}"
fi

accepted() { [[ -f "$receipt" && "$(plutil -extract status raw "$receipt" 2>/dev/null)" == "Accepted" ]]; }
zip="$submission/$name-submission.zip"
if ! accepted; then
    step "Notarizing with Apple (uploads about 200 MB)"
    xcrun notarytool submit "$zip" --keychain-profile "$notary_profile" --wait --output-format json >"$receipt" || true
    if ! accepted; then
        id="$(plutil -extract id raw "$receipt" 2>/dev/null || true)"
        [[ -z "$id" ]] || xcrun notarytool log "$id" --keychain-profile "$notary_profile" >&2 || true
        fail "Apple did not accept the app (see $receipt)"
    fi
fi

if [[ ! -d "$signed" ]]; then
    step "Stapling, verifying and signing the update feed"
    release --finalize "${inputs[@]}" --notes "$notes" --notary-result "$receipt" \
        --accepted-sha256 "$(shasum -a 256 "$zip" | cut -d ' ' -f 1)"
fi
(cd "$signed" && shasum -a 256 -c SHA256SUMS)
"$work/bin/sign_update" --account "$account" --verify "$signed/appcast.xml" || fail "the feed signature didn't verify"

step "Publishing $tag to $repo"
git fetch --quiet origin main
[[ "$(git rev-parse HEAD)" == "$commit" && "$(git rev-parse origin/main)" == "$commit" ]] || fail "main changed during this run"
git rev-parse -q --verify "refs/tags/$tag" >/dev/null || git tag -a "$tag" -m "Skydive Talk $version"
git push --quiet origin "refs/tags/$tag"
cat "$notes" - >"$work/body.md" <<BODY

**Install** — Unzip and drag Skydive Talk to Applications. From an earlier version, choose **Check for Updates…** in the app.

SHA-256 of $name.zip: \`$(shasum -a 256 "$signed/$name.zip" | cut -d ' ' -f 1)\`
BODY
# gh uploads to a draft and publishes last, so the live feed never points at a missing file.
gh release create "$tag" "$signed/$name.zip" "$signed/appcast.xml" "$signed/SHA256SUMS" --repo "$repo" \
    --verify-tag --latest --title "Skydive Talk $tag" --notes-file "$work/body.md" \
    || fail "$tag was pushed but the release failed; delete any draft on GitHub and run this again"

step "Checking what users will download"
base="https://github.com/$repo/releases"
for attempt in 1 2 3 4 5 6; do
    curl -fsSL "$base/latest/download/appcast.xml" -o "$work/live.xml" && cmp -s "$work/live.xml" "$signed/appcast.xml" && break
    [[ "$attempt" != 6 ]] || fail "the live update feed doesn't match yet; check $base"
    sleep 5
done
curl -fsSL "$base/download/$tag/$name.zip" -o "$work/live.zip"
cmp "$work/live.zip" "$signed/$name.zip" || fail "the published ZIP differs from the signed one"
printf '\nPublished %s\n' "$base/tag/$tag"
