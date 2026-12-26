# Skydive Talk

Skydive Talk reads text aloud on your Mac using an installed Apple voice or local Kokoro 82M.

**Menu bar** — Click the waveform, type or paste text, then press **Return**.

**Clipboard** — With monitoring on, copy this entire line to hear it. Ordinary copies stay silent.

```text
[[skydive]]Hello from Skydive Talk.[[/skydive]]
```

**Local requests** — Turn on **Allow requests from apps on this Mac**, then send text from a script or coding agent.

```sh
curl --data-binary 'Hello from Skydive Talk.' http://127.0.0.1:7333/speak
```

**Terminal** — With local requests on, the bundled `skydive` command works like `say`. [Add it to your PATH](Docs/Guide.md#use-the-skydive-command) once.

```sh
skydive "Build finished"
```

**Claude Code** — Choose **Help → Claude Skill** and save the file. Claude can then talk to you when you ask it to.

**Pause monitoring** pauses clipboard reads. **Stop speech** clears playback and the queue. Open **Help → How to Use Skydive Talk** for voice options and examples.

<img src="Docs/SkydiveTalk.png" alt="Skydive Talk with clipboard monitoring on, macOS voice Samantha selected, and a marked speech example" width="530">

Requires Apple Silicon and macOS 15 or later. See the [setup and usage guide](Docs/Guide.md) for build instructions, voice markup and limits.
