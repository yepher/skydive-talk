# Optional Sparkle build

Skydive Talk has a local integration with [Sparkle 2.11.0](https://github.com/sparkle-project/Sparkle/releases/tag/2.11.0). The ordinary build omits the framework. Neither build currently has an update feed, release signing identity or Sparkle public key. There is no hosted release to install.

## Build and inspect locally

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

## Local release preparation

Develop on `develop`. Reserve `main` for reviewed releases. There is no Actions workflow. The local script uses macOS tools and the standard library in Xcode's Python 3.9 or newer. It cannot push, tag, publish or contact the update host.

### Offline preview

Have the pinned SDK archive in the cache described above. Missing or corrupt files stop the preview without a download. Run from the project root.

```sh
/usr/bin/python3 -I -B Packaging/test_release.py -v
/usr/bin/python3 -I -B Packaging/release.py --dry-run --version 0.1.0 --build 1
```

The preview works on `develop`. It copies tracked build inputs including local edits into a temporary directory. New untracked files are excluded. It stages the version in that copy, verifies the vendor and SDK hashes, builds with `--with-sparkle --offline`, runs linked Swift tests without a model, checks arm64 support and verifies the ad-hoc signature after unpacking the ZIP. The dry run does no Git fetch, Keychain lookup, timestamping, notarization, update check or upload. SwiftPM uses the local targets with automatic resolution disabled. The normal compiler caches are still used.

Look in `.build/releases/preview-SkydiveTalk-0.1.0-1-arm64/` for a preview ZIP, SHA256SUMS and an unsigned preview.xml with an invalid example host. The app has neither feed nor key. Never distribute this preview. Move an existing output aside before repeating a version and build. The Python tests use temporary inputs, mock signing, notarization and Git commands, and check the real offline cache guards.

### Future signed preparation

Only after separate approval, `--prepare-with-apple` uses existing credentials and sends the app to Apple. It requires all of the following on a clean local `main`. The script checks the exact local commit, without querying the remote.

| Option | Required decision |
| --- | --- |
| `--commit` | Full reviewed SHA on local main. Confirm remote alignment separately before a release. |
| `--version`, `--build` | Numeric major.minor.patch and a positive build from 1 to 9999. Both must meet the checked-in minimums and exceed the previous values. |
| `--previous-feed` or `--first-release` | Supply a trusted local copy of the last published XML. Its Sparkle signature and bundle ID are checked. Only the initial release may use the explicit first-release declaration. Offline tooling cannot establish whether a feed is the latest or whether a first-release declaration is true. |
| `--feed-url` | Dedicated HTTPS directory ending in /appcast.xml. Adjacent versioned ZIPs must be readable by the intended audience. No GitHub repository URLs, tokens, query strings or private path components. |
| `--public-key`, `--account` | Expected public Ed25519 key and the name of an existing, app-specific Sparkle Keychain account. The SDK's lookup-only `generate_keys -p` must return the same key. |
| `--developer-id`, `--notary-profile` | Exact Developer ID Application identity including team ID and an existing notarytool Keychain profile. Never pass passwords or private keys. |

The script signs the Sparkle XPC services, Autoupdate, Updater.app, framework, `skydive` command and app in order with timestamps and hardened runtime. It preserves Downloader entitlements. It submits a temporary ZIP to Apple, requires acceptance, staples the app and checks Gatekeeper. It then creates and reopens the final ZIP, validates the signature and ticket, and uses the pinned tools to sign and verify the ZIP and the complete XML feed. The feed identifies this app, its minimum OS and arm64 requirement. It omits release notes. Any future external notes must be signed.

Successful output stays under `.build/releases/signed-…/`. There is one ZIP for both installation and updates. No DMG, model, tags or automatic publication. After a separate authorization, verify SHA256SUMS and test a staged upgrade. Upload the immutable ZIP before replacing appcast.xml, preserving the signed bytes. Back up the last published XML for the next release.

## Behavior after release configuration

- **Check for Updates…** is available in the application and waveform menus. It stays disabled if required bundle metadata is missing or unsafe. Sparkle's controller is created lazily on a manual check and shared by both commands. The app disallows scheduled checks, automatic installs and installer packages. The user can review, download and install a valid app update through Sparkle's standard UI.
- The feed must use HTTPS without user information, a query or fragment. Only the bundled URL is used. The app never provides clipboard data to the updater. A manual check can expose network metadata such as the IP address and request headers to the host and its CDN.
- The public key gate checks encoding and length. Sparkle verifies the actual signatures. Feed and release notes must be signed, the feed must identify this bundle, and the archive must verify before extraction. Signed-feed failures do not expire. This setting also disables Sparkle's key-rotation fallback. Losing the signing key can require manually distributing and reinstalling a new trusted build. See [Sparkle's security settings](https://sparkle-project.org/documentation/customization/).

## Before enabling distribution

1. Choose hosting for the HTTPS appcast, signed notes and archives. The simplest option is a public download host separate from private source control. Anyone with access to that host can obtain the binaries. [Private GitHub assets require authentication](https://docs.github.com/en/rest/releases/assets#get-a-release-asset). For restricted distribution, design a separate authenticated delivery service with revocable user access. This client does not support authenticated feeds. Never ship a repository token or a signing secret.
2. Arrange a protected Sparkle Ed25519 signing key and a tested backup outside the repository and hosting service. Only the authorized distribution mode adds the base64 public key as `SUPublicEDKey` and HTTPS address as `SUFeedURL` before signing. Keep `com.yepher.SkydiveTalk` stable and increment the numeric `CFBundleVersion` for every release. Use `CFBundleShortVersionString` for the display version.
3. Establish an Apple Developer ID distribution process for the app and its nested Sparkle code. Preserve the helpers' entitlements and framework symlinks, sign from the inside out, enable the hardened runtime, notarize, staple and verify the deliverable. Local ad-hoc verification cannot establish distribution trust. See [Sparkle's distribution guidance](https://sparkle-project.org/documentation/) and [Apple's notarization guide](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution).
4. Produce a signed app archive, signed appcast with the channel's `sparkle:bundleIdentifier`, and signed external release notes using the matching [Sparkle publishing tools](https://sparkle-project.org/documentation/publishing/). Keep private signing material on the trusted signing system. Changing signed feed bytes invalidates their signature. Consider the smaller installer without Kokoro weights to avoid shipping roughly 218 MB with every full update.
5. Test a signed upgrade and relaunch on a separate staging channel, including rejection of a modified feed, incorrect bundle ID and modified archive. Verify permission behavior and cached voices across upgrades. Deliver the first configured release through a trusted installation channel. Existing unconfigured builds cannot acquire their first update automatically.

No private key, credentials, feed, publication, install, relaunch or end-to-end update transaction is part of the local integration.
