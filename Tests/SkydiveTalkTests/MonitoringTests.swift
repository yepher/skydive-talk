import Foundation
import KokoroTTS
import Testing
@testable import SkydiveTalk

@MainActor
private final class FakeClipboard: Clipboard {
    var changeCount = 40
    var access: ClipboardAccess = .available
    var value: String? = "[[skydive]]Already copied[[/skydive]]"
    var duringRead: (() -> Void)?
    var reads = 0

    func copy(_ next: String?) {
        value = next
        changeCount += 1
    }

    func plainText() -> String? {
        reads += 1
        duringRead?()
        return value
    }
}

@MainActor
private final class FakeAudio: AudioOutput {
    let voices = [MacVoice(id: "mac.one", name: "One", language: "en-US"),
                  MacVoice(id: "mac.two", name: "Two", language: "en-GB")]
    var spoken = [String]()
    var played = [Float]()
    var stopped = 0
    var completion: PlaybackCompletion?

    func speak(_ text: String, voiceID: String, finished: @escaping PlaybackCompletion) {
        spoken.append(voiceID + " " + text)
        completion = finished
    }
    func play(_ audio: KokoroAudio, finished: @escaping PlaybackCompletion) {
        played.append(contentsOf: audio.samples)
        completion = finished
    }
    func stop() { stopped += 1 }
}

private actor FakeVoice: KokoroVoice {
    var inputs = [String]()
    var outstanding = [CheckedContinuation<KokoroAudio, Never>]()
    var cancellations = 0

    func synthesize(_ text: String) async throws -> KokoroAudio {
        inputs.append(text)
        let result = await withCheckedContinuation { outstanding.append($0) }
        if Task.isCancelled { cancellations += 1 }
        return result // deliberately returns audio even after cancellation
    }

    func finish(_ sample: Float) {
        outstanding.removeFirst().resume(returning: KokoroAudio(samples: [sample]))
    }
}

private actor FakeStore: ModelStore {
    let local: FakeVoice?
    var downloads = 0

    init(local: FakeVoice? = nil) { self.local = local }
    func loadLocal() async throws -> (any KokoroVoice)? { local }
    func download(progress: @escaping ProgressHandler) async throws -> any KokoroVoice {
        downloads += 1
        progress(0.5)
        try await Task.sleep(for: .seconds(30))
        return FakeVoice()
    }
}

@MainActor
private func eventually(_ condition: () async -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(3)
    while !(await condition()) {
        guard ContinuousClock.now < deadline else { throw CocoaError(.userCancelled) }
        try await Task.sleep(for: .milliseconds(5))
    }
}

@MainActor
struct MonitoringTests {
    private let board = FakeClipboard()
    private let audio = FakeAudio()
    private let marked = SpeechRequest.example()

    @Test func ignoresHistoryOrdinaryAndNonTextAndProcessesEachGenerationOnce() {
        let model = TalkModel(clipboard: board, output: audio, store: FakeStore())
        model.poll()
        #expect(board.reads == 0)
        for value in ["ordinary", nil, "an example " + marked, "unmarked again"] {
            board.copy(value)
            model.poll()
            model.poll()
        }
        #expect(board.reads == 4)
        #expect(audio.spoken.isEmpty)
        for _ in 1...2 {
            board.copy(marked)
            model.poll()
            model.poll()
        }
        #expect(audio.spoken.count == 1)
        audio.completion?()
        #expect(audio.spoken == Array(repeating: "mac.one Hello from Skydive Talk.", count: 2))
        #expect(board.reads == 6)
        #expect(audio.stopped == 0)
        model.stop()
        model.poll()
        #expect(audio.stopped == 1)
        #expect(model.activity == .idle)
    }

    @Test func voiceMetadataAndLatePlaybackEvents() {
        let model = TalkModel(clipboard: board, output: audio, store: FakeStore())
        board.copy(SpeechRequest.example(voice: "Two"))
        model.poll()
        let stale = audio.completion
        board.copy(SpeechRequest.example(voice: "mac.one"))
        model.poll()
        #expect(audio.spoken.count == 1)
        stale?()
        stale?()
        board.copy(SpeechRequest.example(voice: "not_installed"))
        model.poll()
        #expect(audio.spoken == ["mac.two Hello from Skydive Talk.", "mac.one Hello from Skydive Talk."])
        #expect(model.activity == .playing)
        audio.completion?()
        #expect(model.activity == .idle)
    }

    @Test func pauseAndResumeDiscardChanges() {
        let model = TalkModel(clipboard: board, output: audio, store: FakeStore())
        model.toggleMonitoring()
        board.copy(marked)
        model.poll()
        model.toggleMonitoring()
        model.poll()
        #expect(board.reads == 0)
        board.copy(marked)
        model.poll()
        model.toggleMonitoring()
        #expect(model.activity == .playing)
        model.stop()
        #expect(audio.stopped == 1)
    }

    @Test func accessDenialAndRecoveryNeverReplay() {
        board.access = .denied
        let monitor = ClipboardMonitor(board)
        #expect(monitor.state == .denied)
        board.copy(marked)
        #expect(monitor.nextRequest() == nil)
        board.access = .ask
        #expect(monitor.nextRequest() == nil)
        #expect(monitor.state == .needsPermission)
        board.access = .available
        #expect(monitor.nextRequest() == nil)
        #expect(board.reads == 0)
        board.copy(marked)
        board.duringRead = { [board] in board.access = .denied }
        #expect(monitor.nextRequest() == nil)
        #expect(monitor.state == .denied)
        board.duringRead = nil
        board.access = .available
        #expect(monitor.nextRequest() == nil)
        board.copy(marked)
        #expect(monitor.nextRequest() != nil)
    }

    @Test func pasteboardChangedDuringRead() {
        let monitor = ClipboardMonitor(board)
        board.copy("ordinary")
        board.duringRead = { [board, marked] in board.copy(marked) }
        #expect(monitor.nextRequest() == nil)
        board.duringRead = nil
        #expect(monitor.nextRequest()?.text == "Hello from Skydive Talk.")
        #expect(monitor.nextRequest() == nil)
    }

    @Test func stopDuringReadDiscardsUnacceptedRequest() {
        let model = TalkModel(clipboard: board, output: audio, store: FakeStore())
        board.copy(marked)
        board.duringRead = { [weak model] in model?.stop() }
        model.poll()
        board.duringRead = nil
        model.poll()
        #expect(model.queue.count == 0)
        #expect(audio.spoken.isEmpty)
    }

    @Test func absentModelNeedsDeliberateDownloadAndCanCancel() async throws {
        let store = FakeStore()
        let model = TalkModel(clipboard: board, output: audio, store: store)
        model.checkForStarter()
        try await eventually { model.starter == .absent }
        model.select(.kokoro)
        board.copy(SpeechRequest.example(voice: "af_heart"))
        model.poll()
        #expect(model.backend == .macOS)
        #expect(audio.spoken.isEmpty)
        #expect(await store.downloads == 0)
        model.downloadStarter()
        try await eventually { model.starter == .downloading(0.5) }
        model.cancelDownload()
        try await eventually { model.starter == .absent }
        #expect(await store.downloads == 1)
    }

    @Test func rapidWritesExposeOnlyLastValueEvenWhenCountJumps() {
        let model = TalkModel(clipboard: board, output: audio, store: FakeStore())
        board.copy("[[skydive]]Missed one[[/skydive]]")
        board.copy("[[skydive]]Missed two[[/skydive]]")
        board.copy("ordinary")
        model.poll()
        #expect(audio.spoken.isEmpty)
        board.copy(marked)
        board.copy("[[skydive]]Only this[[/skydive]]")
        model.poll()
        model.poll()
        #expect(audio.spoken == ["mac.one Only this"])
        #expect(board.reads == 2)
    }

    @Test func appleQueuesBySentenceAndFreezesVoiceOnArrival() {
        let model = TalkModel(clipboard: board, output: audio, store: FakeStore())
        board.copy("[[skydive]]First. Second sentence![[/skydive]]")
        model.poll()
        model.voiceID = "mac.two"
        board.copy("[[skydive]]Third.[[/skydive]]")
        model.poll()
        model.voiceID = "mac.one"
        board.copy("[[skydive]]Fourth.[[/skydive]]")
        model.poll()
        board.copy("ordinary")
        model.poll()
        #expect(audio.spoken == ["mac.one First."])
        #expect(model.queue.count == 4)
        model.toggleMonitoring()
        for _ in 1...4 { audio.completion?() }
        #expect(audio.spoken == ["mac.one First.", "mac.one Second sentence!",
                                 "mac.two Third.", "mac.one Fourth."])
        #expect(model.activity == .idle)
    }

    @Test func queuePressureRejectsWholeNewestRequestThenRecovers() {
        let model = TalkModel(clipboard: board, output: audio, store: FakeStore())
        let body = String(repeating: "Next. ", count: SpeechQueue.capacity - 1)
        board.copy("[[skydive]]\(body)[[/skydive]]")
        model.poll()
        board.copy("[[skydive]]Rejected. Also rejected.[[/skydive]]")
        model.poll()
        #expect(model.queue.count == SpeechQueue.capacity - 1)
        #expect(model.warning != nil)
        board.copy(marked)
        model.poll()
        #expect(model.queue.count == SpeechQueue.capacity)
        let stale = audio.completion
        board.copy("[[skydive]]Waiting on clipboard.[[/skydive]]")
        model.stop()
        model.poll()
        #expect(model.queue.count == 0)
        board.copy("[[skydive]]Fresh.[[/skydive]]")
        model.poll()
        stale?()
        #expect(model.queue.count == 1)
        #expect(audio.spoken == ["mac.one Next.", "mac.one Fresh."])
    }

    @Test func unbrokenTokensAndByteBudgetAreBounded() {
        let model = TalkModel(clipboard: board, output: audio, store: FakeStore())
        let text = String(repeating: "🚀", count: 4000)
        let segments = SpeechQueue.segments(text)
        #expect(segments.joined() == text)
        #expect(segments.map(\.count).max() == 160)
        for _ in 1...3 {
            board.copy("[[skydive]]\(text)[[/skydive]]")
            model.poll()
        }
        #expect(model.queue.count == 2 * segments.count)
        #expect(model.warning != nil)
    }

    @Test func kokoroStartsEarlyAndOnlyRendersOneAhead() async throws {
        let voice = FakeVoice()
        let store = FakeStore(local: voice)
        let model = TalkModel(clipboard: board, output: audio, store: store)
        model.checkForStarter()
        try await eventually { model.starter == .ready }
        model.select(.kokoro)
        for value in ["ordinary", SpeechRequest.example(voice: "Two")] {
            board.copy(value)
            model.poll()
        }
        #expect(await voice.inputs.isEmpty)
        board.copy("[[skydive voice=\"af_heart\"]]First. Second.[[/skydive]]")
        model.poll()
        try await eventually { await voice.inputs.count == 1 }
        await voice.finish(1)
        try await eventually { await voice.inputs.count == 2 }
        #expect(audio.played == [1])
        for _ in 1...2 {
            board.copy(marked)
            model.poll()
            model.poll()
        }
        await voice.finish(2)
        try await Task.sleep(for: .milliseconds(20))
        #expect(await voice.inputs == ["First.", "Second."])
        #expect(audio.played == [1])
        for index in 3...4 {
            audio.completion?()
            try await eventually { await voice.inputs.count == index }
            await voice.finish(Float(index))
        }
        audio.completion?()
        try await eventually { audio.played == [1, 2, 3, 4] }
        audio.completion?()
        #expect(model.activity == .idle)
        #expect(await voice.inputs == ["First.", "Second.", "Hello from Skydive Talk.", "Hello from Skydive Talk."])
        #expect(await store.downloads == 0)
    }

    @Test func stopAndBackendSwitchDiscardLateInferenceAndPlayback() async throws {
        let voice = FakeVoice()
        let model = TalkModel(clipboard: board, output: audio, store: FakeStore(local: voice))
        model.checkForStarter()
        try await eventually { model.starter == .ready }
        model.select(.kokoro)
        board.copy("[[skydive]]First. Second. Third.[[/skydive]]")
        model.poll()
        try await eventually { await voice.inputs.count == 1 }
        await voice.finish(1)
        try await eventually { await voice.inputs.count == 2 }
        let late = audio.completion
        model.stop()
        #expect(model.queue.count == 0)
        board.copy(marked)
        model.poll()
        try await eventually { await voice.inputs.count == 3 }
        await voice.finish(2)
        await voice.finish(3)
        try await eventually { audio.played == [1, 3] }
        late?()
        #expect(model.queue.count == 1)
        board.copy(marked)
        model.poll()
        try await eventually { await voice.inputs.count == 4 }
        model.select(.macOS)
        await voice.finish(4)
        try await eventually { await voice.cancellations == 2 }
        #expect(model.activity == .idle)
        #expect(audio.played == [1, 3])
        #expect(audio.spoken.isEmpty)
        #expect(!(await voice.inputs).contains("Third."))
    }
}
