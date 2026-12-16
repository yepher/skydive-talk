import AppKit
import KokoroTTS
import SwiftUI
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
    var voices = [MacVoice(id: "mac.one", name: "One", language: "en-US"),
                  MacVoice(id: "mac.two", name: "Two", language: "en-GB")]
    var spoken = [String]()
    var played = [Float]()
    var stopped = 0
    var failSpeech = false
    var completion: PlaybackCompletion?

    func speak(_ text: String, voiceID: String, finished: @escaping PlaybackCompletion) throws {
        if failSpeech { throw CocoaError(.fileReadUnknown) }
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

    @Test func helpExamplesMatchBothInputPathsAndTheSelectedEngine() async throws {
        audio.voices.append(MacVoice(id: "mac.example", name: "Samantha", language: "en-US"))
        let voice = FakeVoice()
        let store = FakeStore(local: voice)
        let model = TalkModel(clipboard: board, output: audio, store: store)
        let plain = SpeechRequest.exampleText
        board.copy(plain)
        model.poll()
        #expect(audio.spoken.isEmpty)
        #expect(model.submit(plain))
        for example in [HowToUse.clipboardExample, HowToUse.appleExample, HowToUse.heartExample] {
            let parsed = try #require(SpeechRequest(example))
            #expect(parsed.text == plain)
            #expect(SpeechRequest(submitted: example) == parsed)
        }
        board.copy(HowToUse.clipboardExample)
        model.poll()
        #expect(model.submit(HowToUse.appleExample))
        for _ in 1...3 { audio.completion?() }
        #expect(audio.spoken == ["mac.one " + plain, "mac.one " + plain, "mac.example " + plain])
        #expect(!model.submit(HowToUse.heartExample))
        model.checkForStarter()
        try await eventually { model.starter == .ready }
        model.select(.kokoro)
        board.copy(HowToUse.heartExample)
        model.poll()
        try await eventually { await voice.inputs == [plain] }
        await voice.finish(1)
        try await eventually { audio.played == [1] }
        #expect(await store.downloads == 0)
        model.stop()
    }

    @Test func editorOnlySubmitsOnReturnAndRetainsRejectedDrafts() throws {
        let model = TalkModel(clipboard: board, output: audio, store: FakeStore())
        let scroll = SpeechEditor.makeScrollView(draft: SpeechDraft())
        let editor = try #require(scroll.documentView as? SpeechEditor)
        editor.submit = model.submit
        let pressReturn = { editor.doCommand(by: #selector(NSResponder.insertNewline(_:))) }
        editor.insertText("Typed text.", replacementRange: NSRange(location: 0, length: 0))
        model.poll()
        #expect(audio.spoken.isEmpty)
        pressReturn()
        #expect(editor.string.isEmpty)
        #expect(audio.spoken == ["mac.one Typed text."])
        audio.completion?()

        let paste = NSPasteboard.withUniqueName()
        defer { paste.releaseGlobally() }
        let block = "[[skydive voice=\"Two\"]]\nPasted text.\n[[/skydive]]"
        #expect(paste.setString(block, forType: .string))
        #expect(editor.readSelection(from: paste, type: .string))
        #expect(editor.string == block)
        #expect(model.queue.count == 0)
        pressReturn()
        #expect(audio.spoken.last == "mac.two Pasted text.")
        #expect(editor.string.isEmpty)
        audio.completion?()
        editor.string = "[[skydive]]Incomplete"
        pressReturn()
        #expect(model.warning != nil)
        #expect(editor.string == "[[skydive]]Incomplete")
        editor.string = "Retry"
        audio.failSpeech = true
        pressReturn()
        #expect(editor.string == "Retry")
        #expect(model.warning != nil)
        #expect(audio.spoken.count == 2)
        #expect(board.reads == 0)
    }

    @Test func draftOpacityRespectsAccessibility() {
        for dim in [false, true] {
            for transparency in [false, true] {
                for motion in [false, true] {
                    for contrast: ColorSchemeContrast in [.standard, .increased] {
                        let value = SpeechEntry.opacity(dimmed: dim, reduceTransparency: transparency,
                                                        reduceMotion: motion, contrast: contrast)
                        if !dim || transparency || motion || contrast == .increased {
                            #expect(value == 1)
                        } else {
                            #expect(value >= 0.65 && value < 1)
                        }
                    }
                }
            }
        }
    }

    @Test func fadeKeepsFocusAndDraftUntilReturn() async throws {
        let model = TalkModel(clipboard: board, output: audio, store: FakeStore())
        let draft = SpeechDraft(delay: .milliseconds(70))
        let entry = SpeechEntry(draft: draft, submit: model.submit)
        // Host the real SwiftUI/AppKit bridge without showing a window or taking key focus.
        let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 282, height: SpeechEditor.height),
                             styleMask: [.titled], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: entry)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        func findEditor(_ view: NSView) -> SpeechEditor? {
            if let editor = view as? SpeechEditor { return editor }
            for child in view.subviews {
                if let editor = findEditor(child) { return editor }
            }
            return nil
        }
        try await eventually { findEditor(host) != nil }
        let editor = try #require(findEditor(host))
        #expect(window.firstResponder === editor)
        editor.insertText("Quiet draft.", replacementRange: NSRange(location: 0, length: 0))
        let selection = editor.selectedRange()
        try await eventually { draft.dimmed }
        try await Task.sleep(for: .milliseconds(750))
        host.layoutSubtreeIfNeeded()
        #expect(findEditor(host) === editor)
        #expect(draft.dimmed)
        #expect(window.firstResponder === editor)
        #expect(draft.focused)
        #expect(editor.selectedRange() == selection)
        #expect(editor.string == "Quiet draft.")
        #expect(draft.text == editor.string)
        #expect(audio.spoken.isEmpty)
        editor.doCommand(by: #selector(NSResponder.moveLeft(_:)))
        #expect(!draft.dimmed)
        #expect(audio.spoken.isEmpty)
        try await eventually { draft.dimmed }
        draft.reveal() // same non-editing action as pointer movement
        #expect(!draft.dimmed)
        #expect(window.firstResponder === editor)
        try await eventually { draft.dimmed }
        editor.insertText(" again", replacementRange: editor.selectedRange())
        #expect(!draft.dimmed)
        #expect(draft.text == "Quiet draft again.")
        #expect(window.makeFirstResponder(nil))
        try await Task.sleep(for: .milliseconds(120))
        #expect(!draft.focused && !draft.dimmed)
        #expect(audio.spoken.isEmpty)
        #expect(board.reads == 0)

        // A fresh view of the same in-memory draft models closing and reopening the panel.
        window.contentView = nil
        let reopened = SpeechEditor.makeScrollView(draft: draft)
        let restored = try #require(reopened.documentView as? SpeechEditor)
        restored.submit = model.submit
        #expect(restored.string == "Quiet draft again.")
        restored.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(audio.spoken == ["mac.one Quiet draft again."])
        #expect(draft.text.isEmpty)
        #expect(restored.string.isEmpty)
    }

    @Test func idleDoesNotSubmitEvenAfterStopOrRejection() async throws {
        let model = TalkModel(clipboard: board, output: audio, store: FakeStore())
        let draft = SpeechDraft(delay: .milliseconds(15))
        let scroll = SpeechEditor.makeScrollView(draft: draft)
        let editor = try #require(scroll.documentView as? SpeechEditor)
        editor.submit = model.submit
        draft.focus(true)
        editor.insertText("[[skydive]]Fix", replacementRange: NSRange(location: 0, length: 0))
        try await eventually { draft.dimmed }
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(model.warning != nil)
        #expect(draft.text == "[[skydive]]Fix")
        model.stop()
        editor.insertText("[[/skydive]]", replacementRange: editor.selectedRange())
        try await eventually { draft.dimmed }
        #expect(audio.spoken.isEmpty)
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await Task.sleep(for: .milliseconds(60))
        #expect(!draft.dimmed)
        #expect(draft.text.isEmpty)
        #expect(audio.spoken == ["mac.one Fix"])
    }

    @Test func menuAndClipboardUseOneFIFOAndFreezeVoiceOnAcceptance() {
        let model = TalkModel(clipboard: board, output: audio, store: FakeStore())
        board.copy("Plain menu text.")
        model.poll()
        #expect(audio.spoken.isEmpty)
        #expect(model.submit("  Plain menu text.  "))
        board.copy("[[skydive voice=\"Two\"]]Clipboard.[[/skydive]]")
        model.poll()
        model.poll()
        model.voiceID = "mac.two"
        #expect(model.submit("Third. Fourth!"))
        #expect(model.submit("[[skydive voice=\"mac.one\"]]Fifth.[[/skydive]]"))
        model.voiceID = "mac.one"
        #expect(model.queue.count == 5)
        for _ in 1...5 { audio.completion?() }
        #expect(audio.spoken == ["mac.one Plain menu text.", "mac.two Clipboard.", "mac.two Third.",
                                 "mac.two Fourth!", "mac.one Fifth."])
        #expect(board.reads == 2)
        #expect(model.activity == .idle)
    }

    @Test func menuIsIndependentOfClipboardAccessAndRespectsLimits() {
        board.access = .denied
        let model = TalkModel(clipboard: board, output: audio, store: FakeStore())
        #expect(model.submit("Speak."))
        model.toggleMonitoring()
        board.copy(marked)
        model.poll()
        #expect(model.submit("Speak."))
        #expect(!model.submit(SpeechRequest.example(voice: "Unknown")))
        #expect(model.warning != nil)
        #expect(!model.submit(String(repeating: "Wide. ", count: SpeechQueue.capacity)))
        #expect(model.warning?.contains("queue") == true)
        #expect(model.queue.count == 2)
        model.stop()
        #expect(model.submit("Again."))
        #expect(model.warning == nil)
        #expect(audio.spoken == ["mac.one Speak.", "mac.one Again."])
        #expect(board.reads == 0)
        #expect(board.value == marked)
    }

    @Test func menuKokoroStopDiscardsLateResultsAcrossInputs() async throws {
        let voice = FakeVoice()
        let model = TalkModel(clipboard: board, output: audio, store: FakeStore(local: voice))
        model.checkForStarter()
        try await eventually { model.starter == .ready }
        model.select(.kokoro)
        #expect(!model.submit(SpeechRequest.example(voice: "Two")))
        #expect(model.warning != nil)
        #expect(model.submit("[[skydive voice=\"af_heart\"]]First.[[/skydive]]"))
        try await eventually { await voice.inputs == ["First."] }
        await voice.finish(1)
        try await eventually { audio.played == [1] }
        let latePlayback = audio.completion
        #expect(model.submit("Next."))
        try await eventually { await voice.inputs.count == 2 }
        board.copy(marked)
        model.poll()
        #expect(model.queue.count == 3)
        model.stop()
        #expect(model.submit("Fresh."))
        try await eventually { await voice.inputs.count == 3 }
        await voice.finish(2)
        await voice.finish(3)
        try await eventually { audio.played == [1, 3] }
        latePlayback?()
        #expect(model.queue.count == 1)
        #expect(await voice.inputs == ["First.", "Next.", "Fresh."])
        model.stop()
    }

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
