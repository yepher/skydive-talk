import SwiftUI

struct Controls: View {
    @Bindable var model: TalkModel
    let clipboard: MacClipboard
    let server: LocalServer
    @State private var confirmDownload = false
    @State private var includeVoice = false

    private var example: String {
        let voice = model.backend == .kokoro ? "af_heart" : model.voiceID
        return SpeechRequest.example(voice: includeVoice && !voice.isEmpty ? voice : nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 14) {
                AppMark().frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Skydive Talk").font(.system(size: 24, weight: .bold, design: .rounded))
                    Text(server.isOn ? "Speaks marked clipboard text and local requests." : "Only marked clipboard text is spoken.").foregroundStyle(.secondary)
                }
                Spacer()
                Label("On device", systemImage: "lock.fill")
                    .font(.callout).foregroundStyle(.secondary)
                ShowHelp()
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .font(.title3)
                    .help("How to Use Skydive Talk")
            }

            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Circle().fill(model.monitor.state == .active ? Color.green : .orange)
                        .frame(width: 9, height: 9)
                    Text(model.monitor.state.title).fontWeight(.semibold)
                    Spacer()
                    if model.activity != .idle {
                        Label(model.activity == .playing ? "Speaking" : "Generating audio", systemImage: "waveform")
                            .foregroundStyle(.tint)
                    }
                }
                if model.monitor.state == .denied || model.monitor.state == .needsPermission {
                    Text("In System Settings, open Privacy & Security → Paste from Other Apps and allow Skydive Talk. Monitoring resumes with the next copy.")
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 10) {
                    SpeechControls(model: model)
                    Spacer()
                    if model.queue.count > 1 {
                        Text("\(model.queue.count - 1) queued")
                            .monospacedDigit().foregroundStyle(.secondary)
                    }
                }.controlSize(.large)
                Divider()
                Toggle(isOn: Binding(get: { server.isOn }, set: server.setEnabled)) {
                    Text("Allow requests from apps on this Mac")
                }
                .toggleStyle(.checkbox)
                switch server.state {
                case .off, .starting:
                    EmptyView()
                case .listening(let port):
                    Text(verbatim: "Listening at http://127.0.0.1:\(port)")
                        .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                case .failed(let reason):
                    Label(reason, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(16)
            .background(.background, in: RoundedRectangle(cornerRadius: 14))

            VStack(alignment: .leading, spacing: 12) {
                Text("Speech engine").font(.headline)
                Picker("Speech engine", selection: Binding(get: { model.backend }, set: model.select)) {
                    Text("macOS").tag(Backend.macOS)
                    Text("Kokoro 82M").tag(Backend.kokoro).disabled(model.starter != .ready)
                }
                .labelsHidden().pickerStyle(.segmented)
                if model.backend == .macOS {
                    Picker("Voice", selection: $model.voiceID) {
                        ForEach(model.voices) { voice in
                            Text(voice.label).tag(voice.id)
                        }
                    }
                }
                starterControls
                if let warning = model.warning {
                    HStack {
                        Label(warning, systemImage: "exclamationmark.triangle").fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Dismiss", systemImage: "xmark") { model.warning = nil }
                            .labelStyle(.iconOnly).buttonStyle(.plain)
                    }
                    .foregroundStyle(.orange)
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Try a marked request").font(.headline)
                    Spacer()
                    Toggle("Include voice", isOn: $includeVoice).toggleStyle(.checkbox)
                }
                Text(verbatim: example).font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(12)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 9))
                HStack {
                    Text("Copy the entire block to hear it while monitoring.")
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("Copy example", systemImage: "doc.on.doc") {
                        clipboard.copy(example)
                    }
                    .help("Replace the clipboard with this marked request")
                }
            }
        }
        .padding(24)
        .frame(width: 530)
        .alert("Download Kokoro Starter?", isPresented: $confirmDownload) {
            Button("Cancel", role: .cancel) {}
            Button("Download") { model.downloadStarter() }
        } message: {
            Text("Fetch up to 218 MB from Hugging Face for the US English voice af_heart. The app checks each file and stores it in your Mac’s cache. Clipboard text stays on this Mac.")
        }
    }

    @ViewBuilder private var starterControls: some View {
        switch model.starter {
        case .checking:
            Text("Checking for Kokoro on this Mac…").foregroundStyle(.secondary)
        case .ready:
            Label(model.backend == .kokoro ? "Heart · US English · af_heart · 160 characters per segment" : "Kokoro Starter is ready on this Mac.",
                  systemImage: "checkmark.circle")
                .foregroundStyle(.secondary)
        case .absent, .failed:
            HStack {
                Text(model.starter == .failed ? "Kokoro setup failed. Check your connection or repair the files." : "Kokoro needs the US English starter model.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button(model.starter == .failed ? "Repair download" : "Download · 218 MB") {
                    confirmDownload = true
                }
            }
        case .downloading(let progress):
            HStack {
                ProgressView(value: progress)
                Text(progress.formatted(.percent)).monospacedDigit()
                Button("Cancel") { model.cancelDownload() }
            }
        }
    }
}

struct AppMark: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.17, green: 0.72, blue: 0.91),
                                               Color(red: 0.18, green: 0.30, blue: 0.83)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            Image(systemName: "waveform").font(.system(size: 29, weight: .bold)).foregroundStyle(.white)
        }
        .frame(width: 52, height: 52)
        .accessibilityHidden(true)
    }
}
