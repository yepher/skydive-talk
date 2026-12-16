# Third-party notices and source pins

Skydive Talk is a local integration. The following upstream licenses apply to the included components. No license for the application's own code is implied. The app bundle carries these notices and copies of the three Apache 2.0 licenses under Contents/Resources/Licenses.

| Included component | Immutable source | License |
| --- | --- | --- |
| KokoroTTS and KokoroPipeline | [mattmireles/kokoro-coreml at a95785c274eb0de623166ce17edf7481b1637134](https://github.com/mattmireles/kokoro-coreml/tree/a95785c274eb0de623166ce17edf7481b1637134) | [Apache 2.0](https://github.com/mattmireles/kokoro-coreml/blob/a95785c274eb0de623166ce17edf7481b1637134/LICENSE), copied into Kokoro/LICENSE |
| MisakiSwift US English phonemizer and its two text dictionaries | [mattmireles/MisakiSwift at 3a27756a780fc138e328a96e533fb440a3419d5b](https://github.com/mattmireles/MisakiSwift/tree/3a27756a780fc138e328a96e533fb440a3419d5b) | [Apache 2.0](https://github.com/mattmireles/MisakiSwift/blob/3a27756a780fc138e328a96e533fb440a3419d5b/LICENSE), copied into MisakiSwift/LICENSE. This is a port of [hexgrad/misaki](https://github.com/hexgrad/misaki). |
| MLXUtilsLibrary token types only | [mlalma/MLXUtilsLibrary at 41f6cfd5d68b65aa3c65a34efe3b71c371ed915b](https://github.com/mlalma/MLXUtilsLibrary/tree/41f6cfd5d68b65aa3c65a34efe3b71c371ed915b) | [Apache 2.0](https://github.com/mlalma/MLXUtilsLibrary/blob/41f6cfd5d68b65aa3c65a34efe3b71c371ed915b/LICENSE), copied into MLXUtilsLibrary/LICENSE |

## Build scope and changes

The root Swift package builds only local source targets. The dependency revisions match the [SDK lockfile](https://github.com/mattmireles/kokoro-coreml/blob/a95785c274eb0de623166ce17edf7481b1637134/Package.resolved). Verify vendored source, license texts, dictionaries and hosted metadata with `shasum -a 256 -c Vendor/SHA256SUMS` from the project root. The list records the exact local bytes including the following adaptations.

- The SDK files are unmodified selections of swift-tts/Sources/KokoroTTS and swift/Sources/KokoroPipeline. Their Git blob IDs were checked against the pinned GitHub tree. The app omits the SDK CLI, benchmark-only private runtime, alternate G2P target, NeMo binary, unused player and diagnostic policy, and model payloads. It uses the verified starter directory for vocabulary and weights. The standalone SDK initializer that requires a packaged vocabulary is unused.
- MisakiSwift contains the English lexicon, tokenizer, number normalizer, three string/tag/range extensions and US pronunciation dictionaries. EnglishG2P.swift substitutes the lexicon's spelling routine for the MLX fallback and defaults inline pronunciation overrides off. Lexicon.swift exposes that routine internally. Both changed files have a notice. This avoids a build-time Metal compiler requirement. There is no BART model, British dictionary, MLX runtime or ZIP library in the app.
- MLXUtilsLibrary contains the unmodified Sources/MLXUtilsLibrary/DataStructures/MToken.swift.

## Optional starter model and stock voice

The [converted Core ML model card](https://huggingface.co/mattmireles/kokoro-coreml#license) declares Apache 2.0 inherited from [hexgrad/Kokoro-82M](https://huggingface.co/hexgrad/Kokoro-82M). The starter contains the US English af_heart embedding. It is listed in the [original voice table](https://huggingface.co/hexgrad/Kokoro-82M/blob/main/VOICES.md) under the same repository license. Neither the original entry nor the conversion specifies separate terms for af_heart. This is the published repository-level license evidence. There is no independent voice-rights attestation or verification of the training data here. Review the original model card's [training-data credits](https://huggingface.co/hexgrad/Kokoro-82M#creative-commons-attribution) for Koniwa (CC BY 3.0) and SIWIS (CC BY 4.0).

The app uses [the starter manifest at 034f7741bf938fd6b4b9c75c22bc72cd795f908a](https://huggingface.co/mattmireles/kokoro-coreml/blob/034f7741bf938fd6b4b9c75c22bc72cd795f908a/HostedManifest.json). The Core ML and voice files are separate from this source distribution. The manifest SHA-256 is `f3abd5811585b8c89f1c15e647409311731b4262da4315242c69f88675bced9d`. The converted af_heart.bin SHA-256 is `d583ccff3cdca2f7fae535cb998ac07e9fcb90f09737b9a41fa2734ec44a8f0b`. Binary formats differ from the original PyTorch assets.
