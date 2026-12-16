import SwiftUI

@main
struct SkydiveTalkApp: App {
    private let model: TalkModel
    private let clipboard: MacClipboard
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
            Controls(model: model, clipboard: clipboard)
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
        }

        MenuBarExtra {
            StatusMenu(model: model)
            #if SKYDIVE_SPARKLE
            UpdateMenuItem(updates: updates)
            #endif
            Button("Quit Skydive Talk") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        } label: {
            Image(systemName: model.monitor.state == .active ? "waveform" : "waveform.slash")
                .accessibilityLabel("Skydive Talk")
        }
    }
}

private struct StatusMenu: View {
    let model: TalkModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text("\(model.monitor.state.title) · \(model.backend == .macOS ? "macOS" : "Kokoro")")
        if model.queue.count > 0 {
            Text("\(model.activity == .playing ? "Speaking" : "Generating audio") · \(model.queue.count - 1) queued")
        }
        if model.warning != nil { Text("Open Skydive Talk to review a speech warning.") }
        Divider()
        SpeechControls(model: model)
        Divider()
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
        Button("Stop speech", systemImage: "stop.fill") { model.stop() }
            .keyboardShortcut(".", modifiers: .command)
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
