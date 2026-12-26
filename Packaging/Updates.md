# Releases

## Publish a release

Maintainers publish from a clean `main` that matches `origin/main`.

```sh
Packaging/publish.sh --dry-run   # Build and package only; no Apple or GitHub upload
Packaging/publish.sh             # Release the next patch version after the latest tag
Packaging/publish.sh 0.3.0       # Release a specific version
```

The script builds, tests and signs the app with Heart and Sparkle, sends it to Apple, staples it, signs the update feed, tags the commit and publishes the GitHub release. It then downloads the live files and compares them. Publishing is what offers the update to users, through **Check for Updates…**. The build number is always one above the last release's.

Write notes in `Packaging/ReleaseNotes/vX.Y.Z.md` and commit them first. They appear in the update window and on GitHub. Without that file, the commit subjects since the last release are used.

Do not commit to `main` while it runs. If it stops partway, run it again with the same version from the same commit. It reuses the signed build and Apple's answer.

One-time setup needs a Developer ID Application certificate, `gh` signed in, the `skydive-talk` Sparkle key in the Keychain, the cached Sparkle SDK and starter described below, and a notary profile.

```sh
xcrun notarytool store-credentials skydive-talk-notary --apple-id YOUR_APPLE_ID --team-id YOUR_TEAM_ID
```

`SKYDIVE_NOTARY_PROFILE` and `SKYDIVE_SIGN_IDENTITY` override the profile and certificate.

## Local release preparation

`publish.sh` runs `release.py` for the steps below. Use them directly for a manual handoff. Develop on `develop`. Reserve `main` for reviewed releases. `release.py` uses macOS tools and Xcode's Python 3.9 or newer. It cannot submit for notarization, use a notary profile, push, tag, publish or contact an update feed. The three steps below apply to all distribution channels.

## GitHub Releases with Heart and Sparkle

Use `--github-releases --with-starter`. Supply the verified SDK cache and pinned starter described below. This offline preview builds a fresh ad-hoc app, tests synthesis against its embedded model and verifies the extracted ZIP.

```sh
/usr/bin/python3 -I -B Packaging/test_release.py -v
/usr/bin/python3 -I -B Packaging/release.py --dry-run --github-releases --with-starter --version 0.1.0 --build 1
```

The preview contains no feed or key. Its unsigned `preview.xml` points to a reserved invalid host. Never publish preview artifacts.

### Distribution after separate authorization

1. Use the existing dedicated Sparkle account `skydive-talk`. The SHA-256 of its decoded public key is pinned in `release.py`. Do not replace it casually. Keep protected backups outside Git. Key loss can require manual reinstallation.
2. The account owner keeps control of the Apple notary profile. Never put passwords, private keys or GitHub tokens in commands, Git, chat or the app.
3. After authorization, prepare a submission from a clean, reviewed local `main`. Only the initial release uses `--first-release`. Subsequently provide `--previous-feed <last-signed-local-xml>` instead and increase both numbers. No remote history is checked.

```sh
/usr/bin/python3 -I -B Packaging/release.py --prepare-submission \
  --github-releases --with-starter --version 0.1.0 --build 1 --first-release \
  --commit "<reviewed-main-sha>" --account skydive-talk --public-key "<public-ed25519-key>" \
  --developer-id "Developer ID Application: <name> (<team-id>)"
```

### Handoff and finalization

**Step 1 — Prepare.** The command above builds fresh tracked sources offline and runs Swift tests, including synthesis against embedded Heart. It signs the app and nested code with hardened runtime and trusted Apple timestamps. After re-extraction it checks team, certificate name, timestamp, runtime, bundle metadata and assets. The ignored `ReleaseArtifacts/submission-…/` folder contains the submission ZIP, `SHA256SUMS` and `submission.json`. Keep the folder intact and record the digest separately. Never distribute this ZIP.

**Step 2 — Account owner only.** In that submission folder verify the hash against your independent record. Only when ready to upload the entire app including the model to Apple, run the following manually. Keep the JSON beside the ZIP and retain the submission ID. Use a fresh result filename for a retry.

```sh
shasum -a 256 -c SHA256SUMS
xcrun notarytool submit "<exact-submission-zip>" --keychain-profile "<profile-name>" \
  --wait --output-format json > notary-result.json
```

**Step 3 — Only after Accepted and separate approval.** From the project root, repeat the original preparation command with identical inputs, replacing `--prepare-submission` with the following arguments.

```sh
--finalize --accepted-sha256 "<independently-recorded-zip-digest>" \
  --notary-result "<path-to-notary-result.json>"
```

Finalization requires an Accepted response with a submission UUID, rejects responses older than the ZIP and checks the original hash, metadata, inputs and commit. The JSON is an operator handoff and cannot cryptographically bind a ticket to the archive. Finalization works on a verified copy, requires a valid Apple staple for that app, checks Gatekeeper, repackages it and repeats verification. Sparkle signing of the final ZIP and XML occurs only here. Failures leave the submission available for retry. Existing output directories are never replaced. The final `ReleaseArtifacts/signed-…/` is the only distribution source.

The fixed `SUFeedURL` is `https://github.com/yepher/skydive-talk/releases/latest/download/appcast.xml`. No override or credentials are accepted. The signed XML pins the ZIP to its own tag, for example `https://github.com/yepher/skydive-talk/releases/download/v0.1.0/SkydiveTalk-0.1.0-1-arm64-heart.zip`. Never store a redirected CDN URL.

After separate publication approval, attach the final ZIP, exact signed `appcast.xml` and `SHA256SUMS` to the matching `vX.Y.Z` draft. Verify the names and hashes before publishing as the latest stable release. Every latest release must carry both assets. GitHub's [latest asset link](https://docs.github.com/en/repositories/releasing-projects-on-github/linking-to-releases) requires anonymous access for this client. Verify live redirects, downloaded bytes, a signed upgrade and relaunch when releases exist.

## Standalone GitHub distribution

Use `--github-only` for manual installation without Sparkle. The script rejects Sparkle options in this mode. Existing standalone installations need a manual replacement to acquire the updater.

### Choose the voice payload

| GitHub-only build | First use on a fresh Mac |
| --- | --- |
| Default | Installed macOS voices work immediately. Heart requires a confirmed download from Hugging Face or an offline copy of the starter. |
| `--with-starter` | Includes the US English Heart voice and model. The app verifies and loads them locally. Wait for the starter to become ready, then select **Kokoro 82M**. The app starts with macOS speech selected. |

Both target Apple Silicon and macOS 15 or later. The starter is 27 pinned files totaling 218,081,866 bytes. For signed preparation, put the manifest-relative files in `.build/KokoroStarter/` on the build Mac. The script stages only verified entries. The builder verifies them again before embedding them. The release checks the pinned manifest, exact payload, Kokoro license and notices both before signing and after extraction. Never modify a signed app to add models.

For a separate offline transfer, provide the same 27 files with paths intact, a checksum, the license and notices. With the app closed, place the files directly in `~/Library/Caches/SkydiveTalk/Kokoro-starter-v2/` on the receiving account. The runtime manifest must be at the top level. There is no asset installer or separate archive generator. Do not transfer compiled models. macOS can evict this cache. A cached runtime manifest takes precedence over the bundled starter, so a corrupt cache can require repair. Initial Core ML compilation needs time and writable cache space outside the app.

Review [the source and model notices](../Vendor/README.md#optional-starter-model-and-stock-voice) before redistributing either form. The Apache 2.0 evidence for `af_heart` is repository-level. Separate voice rights and training data have not been independently cleared. Preserve the license, applicable notices, attribution and change disclosures. See [setup and testing](../Docs/Guide.md#kokoro-setup-and-limits).

### Offline packaging preview

Supply a trusted, already built ordinary `.build/Skydive Talk.app` with the requested version, build and payload. Choose the matching preview command.

```sh
/usr/bin/python3 -I -B Packaging/test_release.py -v
/usr/bin/python3 -I -B Packaging/release.py --github-only --dry-run --version 0.1.0 --build 1
/usr/bin/python3 -I -B Packaging/release.py --github-only --dry-run --version 0.1.0 --build 1 --with-starter
```

This preview checks the existing signature, arm64 support, dependencies and metadata. It creates a ZIP, extracts it and rechecks the app. It never builds, signs, runs Swift tests, launches the app or accesses a signing profile. Missing or mismatched input stops the preview. The existing bundle alone cannot establish source provenance. Never distribute preview files.

### Signed preparation after approval

Confirm the release history and the full reviewed local `main` SHA separately. Start from a clean tree. Use an authorized Developer ID Application identity and an existing `notarytool` Keychain profile for that team. If necessary, the account owner can provision a profile privately using [Apple's notarization procedure](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow). Keep passwords and private keys out of commands, files in this project and logs.

```sh
/usr/bin/python3 -I -B Packaging/release.py --github-only --with-starter \
  --prepare-submission --version 0.1.0 --build 1 --first-release \
  --commit "<full-reviewed-main-sha>" \
  --developer-id "Developer ID Application: <name> (<team-id>)"

```

Omit `--with-starter` for the smaller app. Use `--first-release` only for the first release. Subsequently provide `--previous-version X.Y.Z --previous-build N` from trusted release records. Both new values must increase. The script cannot confirm release history or remote refs offline.

Use the same three-step handoff above. The standalone path signs just the app and skips Sparkle keys, feed and archive signatures.

Outputs are a ZIP and `SHA256SUMS` in `ReleaseArtifacts/signed-SkydiveTalk-<version>-<build>-arm64-github-only[-heart]/`. Verify the checksum, then test the extracted app on a clean Mac offline, including first-run model loading and actual Heart playback. Recheck signature integrity after use. Publication and future replacements are manual, separately authorized steps.

## Optional Sparkle build

Skydive Talk has a local integration with [Sparkle 2.11.0](https://github.com/sparkle-project/Sparkle/releases/tag/2.11.0). The ordinary build omits the framework. Neither build currently has an update feed, release signing identity or Sparkle public key. There is no hosted release to install.

### Build and inspect locally

```sh
Packaging/build-app.sh --with-sparkle
```

This explicit build option downloads the [official Swift package archive](https://github.com/sparkle-project/Sparkle/releases/download/2.11.0/Sparkle-for-Swift-Package-Manager.zip) from GitHub if missing. It checks the cached archive every time against SHA-256 `f5328479d1cc4474e22ee872b4bba05f1db736490aedf9edfa50cf07f98a6c15` from [the pinned manifest](https://github.com/sparkle-project/Sparkle/blob/bef2743ccad93e1c04e70c44cd80252d90d2637f/Package.swift). Offline builds can use that exact archive at `.build/sparkle-2.11.0/Sparkle.zip`. A mismatch stops the build. Review the upstream manifest, release notes, signatures and license again when updating the pin.

The separate output is `.build/with-sparkle/Skydive Talk.app`. It includes the intact macOS framework and nested helpers, plus the [upstream license and third-party notices](https://github.com/sparkle-project/Sparkle/blob/2.11.0/LICENSE) in Contents/Resources/Licenses/Sparkle.txt. The build checks linkage, the relative framework search path and signatures. The outer app is ad-hoc signed for local work. The archive, framework and build products stay under the ignored .build directory.

With the pinned starter files already available as described in [the setup guide](../Docs/Guide.md#kokoro-setup-and-limits), exercise the linked tests silently.

```sh
Packaging/build-app.sh --with-sparkle --with-starter
Packaging/check-app.sh --with-sparkle
```

The tests use synthetic configuration data and never check a real feed. They also verify the signed app before and after in-memory speech synthesis. The separate `--play` option exercises audio via a private pasteboard. The updater is disabled in that diagnostic even with valid release settings.

## Sparkle on a separate static host

### Offline preview

Have the pinned SDK archive in the cache described above. Missing or corrupt files stop the preview without a download. Run from the project root.

```sh
/usr/bin/python3 -I -B Packaging/test_release.py -v
/usr/bin/python3 -I -B Packaging/release.py --dry-run --version 0.1.0 --build 1
```

The preview works on `develop`. It copies tracked build inputs including local edits into a temporary directory. New untracked files are excluded. It stages the version in that copy, verifies the vendor and SDK hashes, builds with `--with-sparkle --offline`, runs linked Swift tests without a model, checks arm64 support and verifies the ad-hoc signature after unpacking the ZIP. The dry run does no Git fetch, Keychain lookup, timestamping, notarization, update check or upload. SwiftPM uses the local targets with automatic resolution disabled. The normal compiler caches are still used.

Look in `.build/releases/preview-SkydiveTalk-0.1.0-1-arm64/` for a preview ZIP, SHA256SUMS and an unsigned preview.xml with an invalid example host. The app has neither feed nor key. Never distribute this preview. Move an existing output aside before repeating a version and build. The Python tests use temporary inputs, mock signing, notarization and Git commands, and check the real offline cache guards.

### Future signed preparation

Use the same three-step workflow with the following options on clean local `main`. The script checks the exact local commit without querying the remote.

| Option | Required decision |
| --- | --- |
| `--commit` | Full reviewed SHA on local main. Confirm remote alignment separately before a release. |
| `--version`, `--build` | Numeric major.minor.patch and a positive build from 1 to 9999. Both must meet the checked-in minimums and exceed the previous values. |
| `--previous-feed` or `--first-release` | Supply a trusted local copy of the last published XML. Its Sparkle signature and bundle ID are checked. Only the initial release may use the explicit first-release declaration. Offline tooling cannot establish whether a feed is the latest or whether a first-release declaration is true. |
| `--feed-url` | Dedicated HTTPS directory ending in /appcast.xml. Adjacent versioned ZIPs must be readable by the intended audience. No GitHub repository URLs, tokens, query strings or private path components. |
| `--public-key`, `--account` | Expected public Ed25519 key and the name of an existing, app-specific Sparkle Keychain account. The SDK's lookup-only `generate_keys -p` must return the same key. |
| `--developer-id` | Exact Developer ID Application identity including team ID. The account owner submits separately. |

The script signs Sparkle's XPC services, Autoupdate, Updater.app, framework, `sdtalk` command and app in order. It preserves Downloader entitlements. The final signed feed identifies this app, minimum OS and arm64 requirement. External release notes would also need signing.

Successful output stays under `ReleaseArtifacts/signed-…/`. There is one ZIP for both installation and updates. No DMG, model, tags or automatic publication. After a separate authorization, verify SHA256SUMS and test a staged upgrade. Upload the immutable ZIP before replacing appcast.xml, preserving the signed bytes. Back up the last published XML for the next release.

### Behavior after Sparkle release configuration

- **Check for Updates…** appears in the app and waveform menus. Missing or unsafe settings and playback diagnostics disable the updater. In a configured GitHub Releases build, **Automatically Check for Updates** is off by default. Sparkle remembers the user's choice and schedules checks when enabled. The separate static-host mode remains manual. Automatic downloads, installs and installer packages are disabled.
- Sparkle handles checks and redirects directly. There is no extra network preflight. Standard background failures are quiet. A manual check can display an error if a feed is private, absent or invalid. Valid updates use Sparkle's normal review and install UI. Checks expose network metadata to GitHub or the chosen host and its CDN. No clipboard or draft content is sent.
- The public key gate checks encoding and length. Sparkle verifies the actual signatures. Feed and release notes must be signed, the feed must identify this bundle, and the archive must verify before extraction. Signed-feed failures do not expire. This setting also disables Sparkle's key-rotation fallback. Losing the signing key can require manually distributing and reinstalling a new trusted build. See [Sparkle's security settings](https://sparkle-project.org/documentation/customization/).

### Before enabling Sparkle distribution

1. Choose hosting for the HTTPS appcast, signed notes and archives. The simplest option is a public download host separate from private source control. Anyone with access to that host can obtain the binaries. [Private GitHub assets require authentication](https://docs.github.com/en/rest/releases/assets#get-a-release-asset). For restricted distribution, design a separate authenticated delivery service with revocable user access. This client does not support authenticated feeds. Never ship a repository token or a signing secret.
2. Arrange a protected Sparkle Ed25519 signing key and a tested backup outside the repository and hosting service. Only the authorized distribution mode adds the base64 public key as `SUPublicEDKey` and HTTPS address as `SUFeedURL` before signing. Keep `com.yepher.SkydiveTalk` stable and increment the numeric `CFBundleVersion` for every release. Use `CFBundleShortVersionString` for the display version.
3. Establish an Apple Developer ID distribution process for the app and its nested Sparkle code. Preserve the helpers' entitlements and framework symlinks, sign from the inside out, enable the hardened runtime, notarize, staple and verify the deliverable. Local ad-hoc verification cannot establish distribution trust. See [Sparkle's distribution guidance](https://sparkle-project.org/documentation/) and [Apple's notarization guide](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution).
4. Produce a signed app archive, signed appcast with the channel's `sparkle:bundleIdentifier`, and signed external release notes using the matching [Sparkle publishing tools](https://sparkle-project.org/documentation/publishing/). Keep private signing material on the trusted signing system. Changing signed feed bytes invalidates their signature. Consider the smaller installer without Kokoro weights to avoid shipping roughly 218 MB with every full update.
5. Test a signed upgrade and relaunch on a separate staging channel, including rejection of a modified feed, incorrect bundle ID and modified archive. Verify permission behavior and cached voices across upgrades. Deliver the first configured release through a trusted installation channel. Existing unconfigured builds cannot acquire their first update automatically.

No private key, credentials, feed, publication, install, relaunch or end-to-end update transaction is part of the local integration.
