import SwiftUI

@main
struct SkydiveTalkApp: App {
    private let model: TalkModel
    private let clipboard: MacClipboard
    private let server: LocalServer
    private let draft = SpeechDraft()
    #if SKYDIVE_SPARKLE
    private let updates: AppUpdates
    #endif

    init() {
        let check = CommandLine.arguments.contains("--check-playback")
        #if SKYDIVE_SPARKLE
        updates = AppUpdates(diagnostic: check)
        #endif
        let clipboard = MacClipboard(board: check ? .withUniqueName() : .general)
        self.clipboard = clipboard
        let audio = MacAudio()
        let probe = check ? PlaybackCheck(audio: audio) : nil
        let store = StarterStore()
        let model = TalkModel(clipboard: clipboard, output: probe ?? (audio as any AudioOutput), store: store)
        self.model = model
        server = LocalServer(model: model)
        if !check { server.startIfEnabled() }
        model.checkForStarter()
        let timer = Timer(timeInterval: 0.35, repeats: true) { [weak model] _ in
            MainActor.assumeIsolated { model?.poll() }
        }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        if let probe {
            Task { await probe.run(model: model, clipboard: clipboard, store: store) }
        }
    }

    var body: some Scene {
        Window("Skydive Talk", id: "controls") {
            Controls(model: model, clipboard: clipboard, server: server)
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .commands {
            #if SKYDIVE_SPARKLE
            CommandGroup(after: .appInfo) {
                UpdateMenuItem(updates: updates)
            }
            #endif
            CommandMenu("Speech") {
                SpeechControls(model: model)
            }
            CommandGroup(replacing: .help) {
                ShowHelp()
                ShowClaudeSkill()
            }
        }

        Window("Skydive Talk Help", id: HowToUse.windowID) {
            HowToUse()
        }
        .defaultSize(width: 680, height: 650)
        .windowResizability(.contentMinSize)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)

        Window("Claude Skill", id: ClaudeSkillView.windowID) {
            ClaudeSkillView()
        }
        .defaultSize(width: 680, height: 620)
        .windowResizability(.contentMinSize)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)

        MenuBarExtra {
            VStack(alignment: .leading, spacing: 8) {
                SpeechEntry(draft: draft, submit: model.submit)
                if let warning = model.warning {
                    HStack(alignment: .top) {
                        Label(warning, systemImage: "exclamationmark.triangle")
                            .font(.callout).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button("Dismiss", systemImage: "xmark") { model.warning = nil }
                            .labelStyle(.iconOnly).buttonStyle(.plain)
                    }
                }
                HStack(spacing: 10) {
                    Text(model.backend == .macOS ? "macOS" : "Kokoro")
                        .fontWeight(.medium)
                    if model.activity == .idle {
                        Label("Return to speak", systemImage: "return")
                            .foregroundStyle(.secondary)
                    } else {
                        Text("\(model.activity == .playing ? "Speaking" : "Generating") · \(model.queue.count - 1) queued")
                            .monospacedDigit().foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    SpeechControls(model: model).labelStyle(.iconOnly)
                    Menu {
                        Text(model.monitor.state.title)
                        ShowControls()
                        ShowHelp()
                        #if SKYDIVE_SPARKLE
                        UpdateMenuItem(updates: updates)
                        #endif
                        Divider()
                        Button("Quit Skydive Talk") { NSApp.terminate(nil) }
                            .keyboardShortcut("q")
                    } label: {
                        Image(systemName: "ellipsis.circle").accessibilityLabel("More options")
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                }
                .font(.callout)
                .buttonStyle(.borderless)
            }
            .padding(10)
            .frame(width: 302)
        } label: {
            Image(systemName: model.monitor.state == .active ? "waveform" : "waveform.slash")
                .accessibilityLabel("Skydive Talk")
        }
        .menuBarExtraStyle(.window)
    }
}

/// Retain a draft across menu dismissals, in memory only. This timer has
/// no reference to the speech engine, the editor or the pasteboard.
@MainActor @Observable
final class SpeechDraft {
    private(set) var text = ""
    private(set) var focused = false
    private(set) var dimmed = false
    private let delay: Duration
    @ObservationIgnored private var timer: Task<Void, Never>?

    init(delay: Duration = .seconds(4)) { self.delay = delay }

    func focus(_ active: Bool) {
        focused = active
        reveal()
    }

    func edit(_ value: String) {
        text = value
        reveal()
    }

    func reveal() {
        timer?.cancel()
        timer = nil
        if dimmed { dimmed = false }
        guard focused, !text.isEmpty else { return }
        timer = Task { [weak self, delay] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard !Task.isCancelled else { return }
            self?.dimmed = true
        }
    }
}

struct SpeechEntry: View {
    let draft: SpeechDraft
    let submit: (String) -> Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    static func opacity(dimmed: Bool, reduceTransparency: Bool, reduceMotion: Bool,
                        contrast: ColorSchemeContrast) -> Double {
        dimmed && !reduceTransparency && !reduceMotion && contrast != .increased ? 0.68 : 1
    }

    var body: some View {
        let opacity = Self.opacity(dimmed: draft.dimmed, reduceTransparency: reduceTransparency,
                                   reduceMotion: reduceMotion, contrast: contrast)
        let border = RoundedRectangle(cornerRadius: 7)
        EditorHost(draft: draft, submit: submit)
            .frame(height: SpeechEditor.height)
            .overlay(alignment: .leading) {
                if draft.text.isEmpty {
                    Text("Type or paste text").foregroundStyle(.secondary)
                        .padding(.leading, 10).allowsHitTesting(false)
                }
            }
            .background(.background, in: border)
            .opacity(opacity)
            .animation(opacity < 1 ? .easeOut(duration: 0.6) : nil, value: opacity)
            .overlay {
                border.strokeBorder(draft.focused ? Color.accentColor : Color.secondary.opacity(0.35),
                                    lineWidth: draft.focused ? 2 : 1)
                    .allowsHitTesting(false)
            }
            .onContinuousHover { phase in
                if case .active = phase { draft.reveal() }
            }
            .onAppear { draft.reveal() }
            .help("Move the pointer or press an arrow key to brighten the draft. Return speaks it.")
    }
}

private final class DraftScrollView: NSScrollView {
    var draft: SpeechDraft?

    override func scrollWheel(with event: NSEvent) {
        draft?.reveal()
        super.scrollWheel(with: event)
    }
}

final class SpeechEditor: NSTextView {
    static let height: CGFloat = 46
    private var draft: SpeechDraft?
    var submit: ((String) -> Bool)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window {
            window.makeFirstResponder(self)
        } else {
            draft?.focus(false)
        }
    }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        draft?.focus(true)
        return true
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        draft?.focus(false)
        return true
    }

    override func didChangeText() {
        super.didChangeText()
        draft?.edit(string)
    }

    override func mouseDown(with event: NSEvent) {
        draft?.reveal()
        super.mouseDown(with: event)
    }

    override func doCommand(by selector: Selector) {
        draft?.reveal()
        super.doCommand(by: selector)
    }

    override func insertNewline(_ sender: Any?) {
        guard !hasMarkedText() else { return }
        if submit?(string) == true { string = "" }
        draft?.edit(string)
    }

    static func makeScrollView(draft: SpeechDraft) -> NSScrollView {
        let scroll = DraftScrollView(frame: NSRect(x: 0, y: 0, width: 282, height: height))
        scroll.draft = draft
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let editor = SpeechEditor(frame: scroll.contentView.bounds)
        editor.draft = draft
        editor.string = draft.text
        editor.setAccessibilityLabel("Text to speak. Press Return to submit.")
        editor.isRichText = false
        editor.importsGraphics = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.drawsBackground = false
        editor.font = .systemFont(ofSize: NSFont.systemFontSize)
        editor.textContainerInset = NSSize(width: 4, height: 7)
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.minSize = NSSize(width: 0, height: scroll.contentSize.height)
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        scroll.documentView = editor
        return scroll
    }
}

private struct EditorHost: NSViewRepresentable {
    let draft: SpeechDraft
    let submit: (String) -> Bool

    func makeNSView(context: Context) -> NSScrollView {
        SpeechEditor.makeScrollView(draft: draft)
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        (scroll.documentView as? SpeechEditor)?.submit = submit
    }
}

private struct ShowControls: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Show Skydive Talk") {
            openWindow(id: "controls")
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

struct SpeechControls: View {
    let model: TalkModel

    var body: some View {
        let paused = model.monitor.state == .paused
        Button(paused ? "Resume monitoring" : "Pause monitoring", systemImage: paused ? "play.fill" : "pause.fill") {
            model.toggleMonitoring()
        }
        .keyboardShortcut("p", modifiers: [.command, .shift])
        .help(paused ? "Resume clipboard monitoring" : "Pause clipboard monitoring")
        Button("Stop speech", systemImage: "stop.fill") { model.stop() }
            .keyboardShortcut(".", modifiers: .command)
            .help("Stop speech and clear the queue")
            .disabled(model.activity == .idle)
    }
}

extension Monitoring {
    var title: String {
        switch self {
        case .active: "Monitoring clipboard"
        case .paused: "Monitoring paused"
        case .needsPermission: "Clipboard permission needed"
        case .denied: "Clipboard access denied"
        }
    }
}
