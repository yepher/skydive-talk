# Skydive Talk guide

A native macOS speech app. Press Return to speak text from the menu bar, or copy a deliberately marked request for automatic playback. It starts with installed Apple voices, needs no credentials and can also run Kokoro 82M locally. Both engines work offline once their voices are installed.

## Run

On an Apple Silicon Mac with macOS 15 or newer, open **Skydive Talk.app**. To build from source, install Xcode 26 or newer with Swift 6.2 or newer and select its developer directory. Run these commands from the project root.

```sh
Packaging/build-app.sh
open ".build/Skydive Talk.app"
```

The script checks the vendored sources, builds a release executable, packages resources and signs the app locally with an ad-hoc signature. It does not need a signing account, a separate Metal compiler or a network connection. The result is for local use and is not notarized. For development, `swift run SkydiveTalk` also works. Prefer the app for a consistent pasteboard permission identity.

The default build excludes Sparkle. A [configured GitHub Releases build](../Packaging/Updates.md#github-releases-with-heart-and-sparkle) provides **Check for Updates…** and an optional **Automatically Check for Updates** toggle in the app and waveform menus. Scheduled checks start off. Sparkle remembers your choice. Checks contact GitHub and its download hosts without sending speech text. You choose whether to download and install. The local preview has no feed or public key, so update checks are disabled.

For built-in instructions, choose **Help → How to Use Skydive Talk**, click the question mark in the main window, or open the waveform panel’s ellipsis menu. Help is available offline.

## Speak from the menu bar

Click the waveform in the macOS menu bar. Type or paste text into the field and press **Return**. Plain text such as `What time is it?` goes to the selected local voice. A complete block such as `[[skydive voice="af_heart"]]Hello[[/skydive]]` uses the same voice rules as a marked clipboard request. Select Kokoro first for this example.

- The compact panel shows two lines and scrolls for longer text. After four seconds of inactivity, a focused, nonempty field fades to 68% opacity over 0.6 seconds. Its focus outline stays bright. Move the pointer over the field, click, scroll or use an arrow key to restore full visibility without speaking. Reduce Motion, Reduce Transparency and Increase Contrast each disable the fade.
- Pausing typing never submits or clears text. The unsubmitted draft stays in memory when you dismiss and reopen the panel or press Stop. Quitting discards it. Return still submits a dimmed draft. Use the ellipsis menu to open the main window, review monitoring status or quit.
- Typing, pasting multiple lines and leaving the field do not submit a draft. Return sends the entire field. A successful submission clears it. Rejected input stays editable and a warning appears in the panel. Later synthesis errors can still skip an accepted request.
- Each submission is limited to 16,384 UTF-8 bytes, with the same trimming and control character rules as the clipboard protocol. Double brackets (`[[` or `]]`) are reserved for markup. Malformed blocks are rejected.
- Typing and submitting never require a clipboard read or write. Explicit Paste uses the normal macOS editor. Direct entry works while monitoring is paused or clipboard access is denied.
- All inputs share one queue in order of acceptance. A copy is accepted when observed at a poll. A Return submission can arrive before an earlier unobserved copy. If you copy a marked request while monitoring and then explicitly submit it, both requests may play. Pause monitoring before copying a block you want to edit first.

## Speak from the clipboard

1. Leave **macOS** selected for immediate use. Choose an installed voice. The preferred Apple voice comes first. The list is refreshed at launch.
2. Copy the complete line below. **Copy example** in the app does the same thing and replaces the clipboard. A valid copy while monitoring counts as a new speech request.
3. If macOS prompts for clipboard access, allow it for Skydive Talk. On systems exposing **Paste from Other Apps** in System Settings, choose **Always Allow** for unattended monitoring. With Ask or Deny reported, the app suspends reads and displays a notice. After granting permission, copy again. On systems before 15.4 the app cannot inspect the access setting. A failed read is skipped.

```text
[[skydive]]Hello from Skydive Talk.[[/skydive]]
```

The waveform menu and the main window provide **Pause monitoring** (⇧⌘P) and **Stop speech** (⌘.). Pause stops reading the clipboard. Already accepted speech continues. Resume discards the current clipboard value. Stop ends playback, cancels synthesis, empties the queue for every input and skips any copy already on the clipboard. It leaves monitoring enabled unless already paused. Switching engines also stops and clears work. Quit from the waveform menu to exit.

## Speak from another program

In the main window, turn on **Allow requests from apps on this Mac**. It is off by default and the choice is remembered. The app then accepts HTTP requests at `http://127.0.0.1:7333`.

```sh
curl --data-binary 'Hello from Skydive Talk.' http://127.0.0.1:7333/speak
curl --data-binary '[[skydive voice="Samantha"]]Hello.[[/skydive]]' http://127.0.0.1:7333/speak
curl http://127.0.0.1:7333/status
curl -X POST http://127.0.0.1:7333/stop
```

| Request | Effect |
| --- | --- |
| `POST /speak` | Queue the UTF-8 body, up to 16,384 bytes. Plain text and marked blocks follow the same rules as the menu bar field. The Content-Type is ignored. |
| `GET /status` | Report playback without changing it. |
| `GET /voices` | List voices in `voices`, each with its `engine`. Kokoro’s voice appears once the starter is ready. |
| `GET /requests/ID` | Report a request’s `state`: `pending`, `finished`, `stopped` or `failed`. `ID` is the `request` value returned by `/speak`. The app remembers the last 256 results, without their text, until it quits. |
| `POST /stop` | Same as **Stop speech**. Clears requests from every input. |

Every reply is JSON, such as `{"activity":"speaking","engine":"macos","model":"macOS","ok":true,"queued":0}`, plus the current `voice`. `activity` is `idle`, `generating` or `speaking`. `queued` counts segments waiting behind the current one. A refusal has `"ok":false` and an `error` message.

| Status | Meaning |
| --- | --- |
| 202 | Accepted into the queue. Later synthesis errors can still skip it. |
| 400, 413 | The text or request is invalid or too long. Change it before retrying. |
| 409 | The voice or engine is unavailable, or the queue is full. The `error` says which. |
| 403 | The request came from a web page or used a different host name. |

- The listener binds only to the IPv4 loopback address. Other computers cannot connect. Requests with browser `Origin` or `Sec-Fetch-Site` headers, or an unexpected `Host`, are refused so a web page cannot make the app speak.
- There is no password. Like the clipboard, any program running on this Mac can use it, including those of other logged-in users. Requests cannot change the engine or start a download.
- Requests work while monitoring is paused or clipboard access is denied. Request text is not logged or saved.
- Each connection carries one request and closes after at most five seconds. Chunked bodies are not supported. If port 7333 is in use, the main window shows a warning.

## Use the skydive command

The app contains a command modeled on macOS `say`. Turn on **Allow requests from apps on this Mac**, then link the command into a directory on your `PATH`. With the app in Applications, run this once.

```sh
sudo ln -s "/Applications/Skydive Talk.app/Contents/Helpers/skydive" /usr/local/bin/skydive
```

```sh
skydive "Build finished"
skydive -v Samantha "Hello"
git log -1 --format=%s | skydive
skydive -f notes.txt
skydive --voices
skydive --status
skydive --stop
```

- It waits until its own text has been spoken and exits 0. If speech is stopped or fails it exits 1. Incorrect options exit 64. `--no-wait` returns once the text is queued. Ctrl-C stops waiting, not the speech.
- `--voices` shows the model in use and lists every voice, with `*` beside the current one. `-v '?'` does the same. `-v` takes a name in any case or an identifier, for the current model only.
- Speaking or listing voices opens the app in the background if needed. It starts with macOS speech, as on any launch. The command never turns on local requests, changes the model or falls back to `say`.
- The 16 KiB and queue limits apply. Split longer files.

## Let Claude Code talk to you

1. Turn on **Allow requests from apps on this Mac** in the main window.
2. Choose **Help → Claude Skill** and click **Save for Claude Code**. This writes `~/.claude/skills/skydive-talk/SKILL.md`. If a different version is there, the app asks before replacing it. **Save As…** saves a copy elsewhere, such as a project's `.claude/skills/skydive-talk/` folder.
3. Start a new Claude Code session and ask it to tell you something out loud.

The skill explains the `skydive` command, asks Claude to speak only when you want it to, and tells it to keep private details out of speech. It works with or without the command on your `PATH` if the app is in Applications. Claude Code may ask permission to run the command.

## Exact clipboard protocol

Copy a single plain-text item with one complete envelope, without the Markdown fences. Valid examples for an installed macOS voice and the Kokoro starter voice follow.

```text
[[skydive voice="Samantha"]]This uses an installed Apple voice.[[/skydive]]
```

```text
[[skydive voice="af_heart"]]
This is the first sentence.
This will play next.
[[/skydive]]
```

| Part | Rule |
| --- | --- |
| Whole item | At most 16,384 UTF-8 bytes, including markers and an optional single final LF or CRLF. No leading characters, trailing spaces or other surrounding text. Exactly one pasteboard item offering a plain string. Items marked org.nspasteboard.ConcealedType are skipped. |
| Opening | Exactly `[[skydive]]` or `[[skydive voice="NAME"]]`. Case-sensitive, one ASCII space before voice and straight double quotes. No other attributes or escaping. |
| NAME | 1–128 UTF-8 bytes. Foundation alphanumerics and the characters space, period, underscore, hyphen and parentheses are allowed. A space cannot be first or last. |
| Body | Plain text, including multiple lines. Trim leading and trailing Foundation whitespace and newlines. Reject empty text, `[[`, `]]`, DEL and ASCII controls other than tab, LF and CR. There is no nesting or concatenation. |
| Closing | Exactly `[[/skydive]]`. |

Omit the voice to use the selected voice at arrival. A voice applies only to the active engine. macOS accepts a listed Apple identifier or an exact, unique voice name. Use **Include voice** to see the identifier. Kokoro accepts only `af_heart`. Unsupported voices produce a warning and no speech. Clipboard data cannot change the engine, request a download or control the app.

## Delivery and playback

- Monitoring starts by recording the general pasteboard change count, without reading its contents. Every approximately 350 ms the app checks for a different count. Each observed generation is considered once, including two separate copies of the same text. A value that changes during a read is discarded. The next poll can observe the newer value.
- **Clipboard delivery is best effort.** The pasteboard holds only the current value. If a sender writes A, B and C between polls, the app may see only C. If C is unmarked, none are spoken. Permission prompts, sleep and system scheduling can extend this window. There is no acknowledgment, retained history, resend, deduplication by text or guarantee of delivery. Prefer a single complete block for a long answer. If sending several blocks, wait for each to appear in playback or the queue before copying the next. For acknowledged requests, [use the local HTTP interface](#speak-from-another-program).
- The app splits accepted blocks in order at sentence boundaries, then prefers clauses or whitespace around a 160-character limit. A longer uninterrupted token is cut at 160 Swift characters. New blocks join the tail, even during playback. Send only new text in each envelope. Recopying a growing response repeats its earlier text.
- The queue accepts at most **128 segments and 32 KiB of text** including the playing segment. Admission counts the whole incoming trimmed body. If either bound would be exceeded, the entire new request is rejected with a warning. Earlier requests stay in order. Split the block or wait, then retry. Malformed or oversized clipboard envelopes are ignored silently.
- Each segment starts as soon as it is ready. Kokoro renders at most one additional segment ahead of playback. Brief gaps are possible. Core ML may finish a running prediction after Stop. Cancelled results and stale playback callbacks cannot restart or advance speech. On a synthesis or playback-start error, the rest of that request is skipped and the next request can proceed.

## Kokoro setup and limits

Select **Kokoro 82M** after the app reports that the starter is ready. If absent, click **Download · 218 MB** and confirm. In the default app the only outgoing network operation is the user-initiated download or repair of pinned assets from Hugging Face and its download hosts. It sends no clipboard content. No cloud voice backend, credentials, voice cloning, microphone access or background model update is used. A cancelled transfer can leave partial files for a later retry. The app never downloads in response to a copy.

The starter contains 27 files totaling 218,081,866 bytes (about 208 MiB), including the US English **Heart** voice. The app verifies the SHA-256 of the hosted manifest and checks the lengths and hashes of the files before loading. It uses `~/Library/Caches/SkydiveTalk/Kokoro-starter-v2/` for downloaded files and compiled models. Cache eviction can require a new download. An optional bundled copy is used if the cache has no runtime manifest. To package an existing pinned starter folder offline, put its 27 files under `.build/KokoroStarter/` with their manifest-relative paths, then run `Packaging/build-app.sh --with-starter`. The script verifies and copies only those files. The regular build contains no starter model.

- Allow additional disk space for Core ML compilation. The first synthesis can take several seconds. An absent or invalid model leaves macOS speech available. The app starts on macOS speech each launch and never silently reroutes a failed request.
- The [SDK](https://github.com/mattmireles/kokoro-coreml/blob/a95785c274eb0de623166ce17edf7481b1637134/README/SDK.md) targets Apple Silicon and macOS 15+. Intel is unsupported for this build. Development checks used macOS 26.6.2 and Xcode 27.2. The [model publisher](https://huggingface.co/mattmireles/kokoro-coreml#license) reports a Core ML LSTM stability fix in macOS 26.2. Prefer a current OS.
- The starter has one 15-second acoustic bucket, a 128-token padded duration input and 24 kHz mono output. The app requests up to 100 characters per internal SDK chunk. The SDK can split again to fit its token budget. A complete request can exceed 15 seconds. Highly unusual text can still fail. Use macOS voices for other languages.
- The vendored US phonemizer uses dictionary lookup with spelling for unknown words. Names, abbreviations, numbers, symbols and unsupported scripts may be pronounced differently or skipped. The full MLX fallback needs extra build tooling and is omitted here.
- Markers do not authenticate the sender. Any app able to write to the general clipboard can produce a marked request. The monitor inspects new plain strings locally to classify them. Skydive Talk does not log clipboard text or save a history. The system clipboard and other apps, including clipboard managers and Universal Clipboard, operate independently.

## Verification

```sh
shasum -a 256 -c Vendor/SHA256SUMS --quiet
swift build -c release
swift test
```

The normal tests use synthetic inputs, mock speech, fake downloads and temporary files. The AppKit editor test inserts text, pastes from a unique private pasteboard and sends the Return command. An offscreen SwiftUI panel checks focus, selection, draft retention and keyboard interaction across the fade. Tests also cover accessibility settings, mixed arrivals, voice metadata, queue pressure, permission denial and late results after Stop. The local request tests use a temporary loopback port. No general clipboard, external network, speakers or starter model are needed. The opt-in integration test verifies a local starter directory, synthesizes synthetic text in memory and checks sample rate, duration, non-silence, finite samples and PCM conversion. It compiles models in a unique temporary directory that it removes afterward, even if the supplied model is inside a signed app. It does not download anything.

```sh
SKYDIVE_TEST_STARTER="$PWD/.build/KokoroStarter" swift test --filter offlineKokoroSynthesis
```

### Verify a signed app with an embedded starter

After `Packaging/build-app.sh --with-starter`, run `Packaging/check-app.sh` for a silent check. It verifies the signature, runs the tests against the embedded model, verifies again and compares SHA-256 lists for all app files.

Run `Packaging/check-app.sh --play` to also launch the packaged app and **play one short sentence through the current audio output**. This diagnostic uses a temporary, uniquely named pasteboard in place of the general clipboard. It supplies ordinary synthetic text, then a marked af_heart request via the real polling timer. It checks for non-silent samples, waits for the audio player's playback completion callback and checks the normal runtime compilation directory at `~/Library/Caches/SkydiveTalk/Kokoro-starter-v2/compiled-v2/`. It releases the private pasteboard and exits. The script then repeats the signature and file comparison. This exercises the local playback path without testing the general pasteboard permission prompt or measuring speaker volume.

See [source pins, changes and license evidence](../Vendor/README.md). The SDK, converted model, upstream Kokoro-82M repository and phonemizer sources publish Apache 2.0 terms. The original stock voice listing has no separate license notice for af_heart. Model and voice payloads are excluded from Git.
