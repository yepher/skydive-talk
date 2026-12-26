import SwiftUI

struct ShowHelp: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("How to Use Skydive Talk", systemImage: "questionmark.circle") {
            openWindow(id: HowToUse.windowID)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

/// Local, read-only instructions. Selecting examples never submits them.
struct HowToUse: View {
    static let windowID = "how-to-use"
    static let clipboardExample = SpeechRequest.example()
    static let appleExample = SpeechRequest.example(voice: "Samantha")
    static let heartExample = SpeechRequest.example(voice: "af_heart")
    static let localExample = "curl --data-binary '\(SpeechRequest.exampleText)' http://127.0.0.1:\(LocalServer.defaultPort)/speak"

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(spacing: 14) {
                    AppMark()
                    VStack(alignment: .leading, spacing: 4) {
                        Text("How to Use Skydive Talk")
                            .font(.system(size: 24, weight: .bold, design: .rounded))
                            .accessibilityAddTraits(.isHeader)
                        Text("Start with the built-in macOS voice. No account is needed.")
                            .foregroundStyle(.secondary)
                    }
                }
                section("Speak from the menu bar", symbol: "waveform") {
                    Text("Click the waveform in the Mac menu bar. Type or paste text into the field, then press **Return**. Try this sentence.")
                    example(SpeechRequest.exampleText)
                    Text("Only Return submits the field. A draft dims after a pause. Move the pointer over it or press an arrow key to brighten it. Closing the panel keeps the draft until you submit it or quit.")
                }
                Divider()
                section("Speak a clipboard request", symbol: "doc.on.clipboard") {
                    Text("With monitoring on, copy this whole line as one plain-text item. You can also click **Copy example** in the main window. That button replaces the clipboard.")
                    example(Self.clipboardExample)
                    Text("Ordinary copies and the clipboard value at launch stay silent. Use one complete block with no surrounding text. If access is blocked, allow Skydive Talk under **Privacy & Security → Paste from Other Apps** when available, then copy again. You can still type in the menu bar.")
                    Text("A marked copy can speak before you paste it. Pause monitoring first if you want to edit a block before pressing Return.")
                        .foregroundStyle(.secondary)
                }
                Divider()
                section("Choose a voice", symbol: "speaker.wave.2") {
                    Text("In the waveform panel, open **… → Show Skydive Talk** to choose the speech engine. Both engines run locally. Leave out the voice attribute to use the current voice.")
                    Text("**macOS** accepts an installed Apple voice identifier or an exact, unique name. Select **Include voice** to see the identifier. This example needs an installed voice named Samantha.")
                    example(Self.appleExample)
                    Text("**Kokoro 82M** uses Heart, a US English voice. Select Kokoro when the starter is ready. If missing, confirm the 218 MB download from Hugging Face. Copying text never starts a download.")
                    example(Self.heartExample)
                    Text("These blocks work in either input. Keep the spelling, single space and straight quotes exactly as shown. Only voice is supported. It applies to one request and cannot switch engines. An unavailable voice produces a warning.")
                }
                Divider()
                section("Speak from another program", symbol: "terminal") {
                    Text("In the main window, turn on **Allow requests from apps on this Mac**. It is off by default. Then a script or coding agent can send plain text or a marked block without using the clipboard.")
                    example(Self.localExample)
                    Text("Each reply says whether the text was accepted. **GET /status** reports playback and **POST /stop** clears the queue. The bundled **skydive** command wraps this for Terminal. The project guide explains how to install it. To let Claude Code talk to you, choose **Help → Claude Skill**. Any program on this Mac can use it. Other computers and web pages cannot. It works while clipboard monitoring is paused.")
                }
                Divider()
                section("Pause, stop and queue", symbol: "text.line.first.and.arrowtriangle.forward") {
                    Text("**Pause monitoring** (⇧⌘P) stops clipboard reads. Queued speech continues and the menu field still works. Resume skips the current clipboard value.")
                    Text("**Stop speech** (⌘.) stops playback, cancels pending speech from every input and skips any current copy. Switching engines also clears the queue.")
                    Text("Requests play in the order accepted, in segments up to 160 characters. The shared queue holds 128 segments or 32 KiB, whichever comes first. If full, wait or split the new request and try again.")
                    Text("Each input allows 16 KiB of UTF-8 text including markup. Double brackets are reserved. Avoid empty, nested or combined blocks. Malformed clipboard items are skipped silently. A rejected menu submission stays editable.")
                    Text("Only the latest copy is available at each poll, about every 350 ms. Rapid copies can be missed. Wait until one request is queued before copying the next.")
                }
            }
            .font(.system(size: 15))
            .lineSpacing(3)
            .textSelection(.enabled)
            .frame(maxWidth: 720, alignment: .leading)
            .padding(26)
            .frame(maxWidth: .infinity)
        }
        .frame(minWidth: 510, minHeight: 380)
    }

    private func section(_ title: String, symbol: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: symbol)
                .font(.title2.weight(.semibold))
                .foregroundStyle(.primary, Color.accentColor)
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func example(_ value: String) -> some View {
        Text(verbatim: value)
            .font(.system(size: 14, design: .monospaced))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
    }
}
