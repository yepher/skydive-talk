import Foundation
import KokoroTTS
import Observation

enum Backend { case macOS, kokoro }
enum StarterStatus: Equatable { case checking, absent, downloading(Double), ready, failed }

@MainActor @Observable
final class TalkModel {
    let monitor: ClipboardMonitor
    let voices: [MacVoice]
    var voiceID: String
    private(set) var backend: Backend = .macOS
    let queue: SpeechQueue
    var activity: Activity { queue.activity }
    private(set) var starter: StarterStatus = .checking
    var warning: String? {
        get { queue.warning }
        set { queue.warning = newValue }
    }

    private let store: any ModelStore
    @ObservationIgnored private var voice: (any KokoroVoice)?
    @ObservationIgnored private var preparation: Task<Void, Never>?

    init(clipboard: any Clipboard, output: any AudioOutput, store: any ModelStore) {
        monitor = ClipboardMonitor(clipboard)
        queue = SpeechQueue(output: output)
        voices = output.voices
        voiceID = voices.first?.id ?? ""
        self.store = store
    }

    func checkForStarter() {
        guard starter == .checking, preparation == nil else { return }
        preparation = Task {
            do {
                voice = try await store.loadLocal()
                starter = voice == nil ? .absent : .ready
            } catch {
                starter = .failed
            }
            preparation = nil
        }
    }

    func downloadStarter() {
        guard starter == .absent || starter == .failed, preparation == nil else { return }
        starter = .downloading(0)
        preparation = Task { [self] in
            do {
                let loaded = try await store.download { [weak self] value in
                    Task { @MainActor in
                        guard let self, case .downloading(let prior) = self.starter, value > prior else { return }
                        self.starter = .downloading(value)
                    }
                }
                try Task.checkCancellation()
                voice = loaded
                starter = .ready
            } catch {
                starter = Task.isCancelled ? .absent : .failed
            }
            preparation = nil
        }
    }

    func cancelDownload() {
        if case .downloading = starter { preparation?.cancel() }
    }

    func select(_ newBackend: Backend) {
        guard newBackend != backend, newBackend == .macOS || starter == .ready else { return }
        stop()
        warning = nil
        backend = newBackend
    }

    func toggleMonitoring() {
        if monitor.state == .paused { monitor.resume() } else { monitor.pause() }
    }

    func poll() {
        guard let request = monitor.nextRequest() else { return }
        _ = enqueue(request)
    }

    /// Explicit submissions work independently of clipboard permission and polling.
    func submit(_ input: String) -> Bool {
        guard let request = SpeechRequest(submitted: input) else {
            if input.utf8.count > SpeechRequest.byteLimit {
                warning = "Text exceeds 16 KiB. Submit a shorter section."
            } else if input.contains("[[") || input.contains("]]") {
                warning = "Invalid markup. Use one complete Skydive block or remove the double brackets."
            } else {
                warning = "Enter nonempty text without control characters."
            }
            return false
        }
        warning = nil
        return enqueue(request)
    }

    private func enqueue(_ request: SpeechRequest) -> Bool {
        switch backend {
        case .macOS:
            guard let id = resolve(request.voice) else {
                warning = "Voice unavailable. Choose an installed macOS voice or omit the voice attribute."
                return false
            }
            return queue.enqueue(request, voice: .apple(id))
        case .kokoro:
            guard request.voice == nil || request.voice == "af_heart" else {
                warning = "Kokoro Starter supports only af_heart. Omit the voice or use macOS."
                return false
            }
            guard let voice else {
                warning = "Kokoro is unavailable. Choose macOS or load the starter."
                return false
            }
            return queue.enqueue(request, voice: .heart(voice))
        }
    }

    // A unique identifier disambiguates installed voices that share a name.
    private func resolve(_ name: String?) -> String? {
        guard let name else { return voiceID.isEmpty ? nil : voiceID }
        if let exact = voices.first(where: { $0.id == name }) { return exact.id }
        let matches = voices.filter { $0.name == name }
        return matches.count == 1 ? matches.first?.id : nil
    }

    func stop() {
        queue.stop()
        monitor.discardCurrentChange()
    }
}
