import AppKit
import KokoroTTS

/// Opt-in packaged-app smoke check. Use a unique pasteboard and the app's
/// regular polling timer, model store, queue, audio engine and cache paths.
@MainActor
final class PlaybackCheck: AudioOutput {
    private let audio: MacAudio
    private var completions = 0
    var voices: [MacVoice] { audio.voices }

    init(audio: MacAudio) { self.audio = audio }

    func speak(_ text: String, voiceID: String, finished: @escaping PlaybackCompletion) throws {
        // This check must exercise Kokoro. Never substitute macOS synthesis.
        throw CocoaError(.featureUnsupported)
    }

    func play(_ buffer: KokoroAudio, finished: @escaping PlaybackCompletion) throws {
        guard buffer.samples.allSatisfy({ $0.isFinite }),
              buffer.samples.contains(where: { abs($0) > 0.01 }) else {
            throw KokoroError.invalidAudioOutput
        }
        let frames = buffer.samples.count
        let rate = buffer.sampleRate
        try audio.play(buffer) { [weak self] in
            print("Playback completed for a non-silent buffer of \(frames) PCM frames at \(rate) Hz.")
            self?.completions += 1
            finished()
        }
    }

    func stop() { audio.stop() }

    func run(model: TalkModel, clipboard: MacClipboard, store: StarterStore) async {
        let passed = await check(model: model, clipboard: clipboard, store: store)
        model.stop()
        clipboard.board.releaseGlobally()
        print(passed ? "Packaged playback check passed." : "Playback check failed. Check starter availability and audio output.")
        exit(passed ? EXIT_SUCCESS : EXIT_FAILURE)
    }

    private func check(model: TalkModel, clipboard: MacClipboard, store: StarterStore) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(90)
        while model.starter == .checking, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard model.starter == .ready else { return false }
        model.select(.kokoro)
        guard clipboard.copy("Ordinary synthetic clipboard text") else { return false }
        try? await Task.sleep(for: .seconds(1))
        guard completions == 0, model.activity == .idle, model.warning == nil,
              clipboard.copy(SpeechRequest.example(voice: "af_heart")) else { return false }
        while completions == 0, model.warning == nil, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        let directory = store.cache.appending(path: "compiled-v2")
        let files = try? FileManager.default.contentsOfDirectory(atPath: directory.path)
        let count = files?.filter { $0.hasSuffix(".mlmodelc") }.count ?? 0
        print("Found \(count) compiled models at \(directory.path).")
        return completions == 1 && model.activity == .idle && model.warning == nil && count > 0
    }
}
