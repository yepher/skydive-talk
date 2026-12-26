---
name: skydive-talk
description: Speak to the user out loud on their Mac with Skydive Talk. Use when the user asks you to talk, speak, say or read something aloud, or to tell them by voice when a task is finished or needs their attention.
---

# Talk to the user with Skydive Talk

Skydive Talk is a Mac app that reads text aloud on the device. Send it text with its `skydive` command. This works only when your shell runs on the user's own Mac.

## Speak

Pass the text on standard input with a quoted heredoc, so the shell cannot expand anything in it.

```sh
skydive --no-wait <<'SPEECH'
The tests pass. I need your decision on the database change.
SPEECH
```

If `skydive` is not found, use its full path in the same way:
`"/Applications/Skydive Talk.app/Contents/Helpers/skydive"`

- `--no-wait` returns once the text is queued. Leave it out to wait until the speech ends. Exit status 0 then means it finished playing.
- `skydive --status` shows the model, voice and playback state.
- `skydive --voices` lists voices. Add `-v NAME` only if the user asks for a particular voice.
- `skydive --stop` silences speech and clears the whole queue, including text from other programs. Use it only when the user asks for quiet.

## What to say

- Speak when the user asked for it, for that request or for the session. Otherwise stay silent.
- Keep it to one to three short sentences. Lead with the result or the question.
- Write for the ear. Leave out Markdown, code, long paths, URLs and hashes, and say what they mean instead.
- Never speak passwords, keys or other private details. Other people may be in the room.
- Put everything important in your written reply too. The user may have missed the audio.
- Do not use double square brackets. They are reserved for markup. The limit is 16 KiB per request.

## If it fails

Read the error message and tell the user what it says.

- **Not accepting requests, or local requests are off:** ask the user to open Skydive Talk and turn on **Allow requests from apps on this Mac**. Do not change that setting yourself.
- **Unknown voice, or a voice from the other engine:** speak without `-v`. Only the user can change the engine, in the app.
- **Queue full:** wait for speech to finish, then try once more.

Do not switch to the macOS `say` command or the clipboard unless the user agrees. Copying text replaces what they have on the clipboard.
