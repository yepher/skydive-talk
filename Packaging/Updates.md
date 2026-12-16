# Optional Sparkle build

Skydive Talk has a local integration with [Sparkle 2.11.0](https://github.com/sparkle-project/Sparkle/releases/tag/2.11.0). The ordinary build omits the framework. Neither build currently has an update feed, release signing identity or Sparkle public key. There is no hosted release to install.

## Build and inspect locally

```sh
Packaging/build-app.sh --with-sparkle
```

This explicit build option downloads the [official Swift package archive](https://github.com/sparkle-project/Sparkle/releases/download/2.11.0/Sparkle-for-Swift-Package-Manager.zip) from GitHub if missing. It checks the cached archive every time against SHA-256 `f5328479d1cc4474e22ee872b4bba05f1db736490aedf9edfa50cf07f98a6c15` from [the pinned manifest](https://github.com/sparkle-project/Sparkle/blob/bef2743ccad93e1c04e70c44cd80252d90d2637f/Package.swift). Offline builds can use that exact archive at `.build/sparkle-2.11.0/Sparkle.zip`. A mismatch stops the build. Review the upstream manifest, release notes, signatures and license again when updating the pin.

The separate output is `.build/with-sparkle/Skydive Talk.app`. It includes the intact macOS framework and nested helpers, plus the [upstream license and third-party notices](https://github.com/sparkle-project/Sparkle/blob/2.11.0/LICENSE) in Contents/Resources/Licenses/Sparkle.txt. The build checks linkage, the relative framework search path and signatures. The outer app is ad-hoc signed for local work. The archive, framework and build products stay under the ignored .build directory.

With the pinned starter files already available as described in [the setup guide](../README.md), exercise the linked tests silently.

```sh
Packaging/build-app.sh --with-sparkle --with-starter
Packaging/check-app.sh --with-sparkle
```

The tests use synthetic configuration data and never check a real feed. They also verify the signed app before and after in-memory speech synthesis. The separate `--play` option exercises audio via a private pasteboard. The updater is disabled in that diagnostic even with valid release settings.

## Behavior after release configuration

- **Check for Updates…** is available in the application and waveform menus. It stays disabled if required bundle metadata is missing or unsafe. Sparkle's controller is created lazily on a manual check and shared by both commands. The app disallows scheduled checks, automatic installs and installer packages. The user can review, download and install a valid app update through Sparkle's standard UI.
- The feed must use HTTPS without user information, a query or fragment. Only the bundled URL is used. The app never provides clipboard data to the updater. A manual check can expose network metadata such as the IP address and request headers to the host and its CDN.
- The public key gate checks encoding and length. Sparkle verifies the actual signatures. Feed and release notes must be signed, the feed must identify this bundle, and the archive must verify before extraction. Signed-feed failures do not expire. This setting also disables Sparkle's key-rotation fallback. Losing the signing key can require manually distributing and reinstalling a new trusted build. See [Sparkle's security settings](https://sparkle-project.org/documentation/customization/).

## Before enabling distribution

1. Choose hosting for the HTTPS appcast, signed notes and archives. The simplest option is a public download host separate from private source control. Anyone with access to that host can obtain the binaries. [Private GitHub assets require authentication](https://docs.github.com/en/rest/releases/assets#get-a-release-asset). For restricted distribution, design a separate authenticated delivery service with revocable user access. This client does not support authenticated feeds. Never ship a repository token or a signing secret.
2. Arrange a protected Sparkle Ed25519 signing key and a tested backup outside the repository and hosting service. In the release pipeline, supply only the base64 public key as `SUPublicEDKey` and the HTTPS appcast address as `SUFeedURL` in the packaged Info.plist before signing. The local script deliberately supplies neither. Keep `com.yepher.SkydiveTalk` stable and increment the numeric `CFBundleVersion` for every release. Use `CFBundleShortVersionString` for the display version.
3. Establish an Apple Developer ID distribution process for the app and its nested Sparkle code. Preserve the helpers' entitlements and framework symlinks, sign from the inside out, enable the hardened runtime, notarize, staple and verify the deliverable. Local ad-hoc verification cannot establish distribution trust. See [Sparkle's distribution guidance](https://sparkle-project.org/documentation/) and [Apple's notarization guide](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution).
4. Produce a signed app archive, signed appcast with the channel's `sparkle:bundleIdentifier`, and signed external release notes using the matching [Sparkle publishing tools](https://sparkle-project.org/documentation/publishing/). Keep private signing material on the trusted signing system. Changing signed feed bytes invalidates their signature. Consider the smaller installer without Kokoro weights to avoid shipping roughly 218 MB with every full update.
5. Test a signed upgrade and relaunch on a separate staging channel, including rejection of a modified feed, incorrect bundle ID and modified archive. Verify permission behavior and cached voices across upgrades. Deliver the first configured release through a trusted installation channel. Existing unconfigured builds cannot acquire their first update automatically.

No private key, credentials, feed, publication, install, relaunch or end-to-end update transaction is part of the local integration.
