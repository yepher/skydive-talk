import Foundation
import KokoroTTS
import Observation

enum Activity { case idle, synthesizing, playing }

/// All transitions run on the main actor. The playing segment stays at the head
/// until the audio device finishes. At most its immediate successor is rendered
/// ahead, regardless of how fast text arrives or how slowly audio plays.
@MainActor @Observable
final class SpeechQueue {
    enum Voice {
        case apple(String)
        case heart(any KokoroVoice)
    }

    private struct Segment {
        let id = UUID()
        let requestID: UUID
        let text: String
        let voice: Voice
    }

    enum Outcome: String { case pending, finished, stopped, failed }

    static let capacity = 128
    static let byteLimit = 32_768
    private let output: any AudioOutput
    private var pending: [Segment] = []
    private var playing: UUID?
    @ObservationIgnored private var inference: Task<Void, Never>?
    @ObservationIgnored private var prepared: KokoroAudio?
    var warning: String?
    /// Identifiers and results only, never text, so callers can await a request.
    private(set) var lastRequest: UUID?
    @ObservationIgnored private var outcomes: [(id: UUID, outcome: Outcome)] = []

    var count: Int { pending.count }
    var activity: Activity { playing != nil ? .playing : pending.isEmpty ? .idle : .synthesizing }

    init(output: any AudioOutput) { self.output = output }

    func outcome(of id: UUID) -> Outcome? {
        if pending.contains(where: { $0.requestID == id }) { return .pending }
        return outcomes.last { $0.id == id }?.outcome
    }

    private func record(_ outcome: Outcome, _ id: UUID) {
        guard !outcomes.contains(where: { $0.id == id }) else { return }
        outcomes.append((id, outcome))
        if outcomes.count > 256 { outcomes.removeFirst() }
    }

    static func segments(_ text: String) -> [String] {
        let limit = 160
        var result: [String] = []
        for sentence in SpeechSegmentSplitter.split(text, maxChars: limit) {
            // The SDK deliberately leaves an indivisible token intact.
            var rest = sentence[...]
            while !rest.isEmpty {
                result.append(String(rest.prefix(limit)))
                rest = rest.dropFirst(limit)
            }
        }
        return result
    }

    func enqueue(_ request: SpeechRequest, voice: Voice) -> Bool {
        let parts = Self.segments(request.text)
        guard !parts.isEmpty else {
            warning = "No speakable text found."
            return false
        }
        let used = pending.reduce(0) { $0 + $1.text.utf8.count }
        guard parts.count + count <= Self.capacity, used + request.text.utf8.count <= Self.byteLimit else {
            warning = "Request skipped. The queue would exceed 128 segments or 32 KiB. Wait or split the text, then try again."
            return false
        }
        let requestID = UUID()
        pending.append(contentsOf: parts.map { Segment(requestID: requestID, text: $0, voice: voice) })
        lastRequest = requestID
        advance()
        // A synchronous playback error can already have removed this request.
        return pending.contains { $0.requestID == requestID }
    }

    func stop() {
        playing = nil
        pending.forEach { record(.stopped, $0.requestID) }
        pending.removeAll()
        inference?.cancel()
        inference = nil
        prepared = nil
        output.stop()
    }

    private func advance() {
        while let head = pending.first, playing == nil {
            let finished: PlaybackCompletion = { [weak self, id = head.id] in
                guard let self, self.playing == id else { return }
                self.playing = nil
                let done = self.pending.removeFirst().requestID
                if !self.pending.contains(where: { $0.requestID == done }) { self.record(.finished, done) }
                self.advance()
            }
            do {
                switch head.voice {
                case .apple(let id):
                    try output.speak(head.text, voiceID: id, finished: finished)
                case .heart:
                    guard let audio = prepared else {
                        render(head)
                        return
                    }
                    prepared = nil
                    try output.play(audio, finished: finished)
                }
                playing = head.id
            } catch {
                skipRemainder(of: head)
            }
        }

        if pending.isEmpty { output.stop() }
        if pending.count > 1 { render(pending[1]) }
    }

    private func render(_ segment: Segment) {
        guard case .heart(let voice) = segment.voice, inference == nil, prepared == nil else { return }
        inference = Task {
            do {
                try Task.checkCancellation()
                let result = try await voice.synthesize(segment.text)
                // Stop can return before a Core ML prediction finishes. A
                // cancelled task must never overwrite the new queue's state.
                try Task.checkCancellation()
                prepared = result
            } catch {
                guard !Task.isCancelled else { return }
                skipRemainder(of: segment)
            }
            inference = nil
            advance()
        }
    }

    private func skipRemainder(of segment: Segment) {
        record(.failed, segment.requestID)
        pending.removeAll { $0.requestID == segment.requestID && $0.id != playing }
        warning = "Speech failed. Skipped the rest of that request. Try shorter text or a different voice."
    }
}
