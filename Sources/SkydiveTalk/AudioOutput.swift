import AVFoundation
import KokoroTTS

struct MacVoice: Identifiable, Equatable {
    let id: String
    let name: String
    let language: String
    var label: String { "\(name) · \(language)" }
}

typealias PlaybackCompletion = @MainActor @Sendable () -> Void

@MainActor
protocol AudioOutput {
    var voices: [MacVoice] { get }
    func speak(_ text: String, voiceID: String, finished: @escaping PlaybackCompletion) throws
    func play(_ audio: KokoroAudio, finished: @escaping PlaybackCompletion) throws
    func stop()
}

private final class SpeechDelegate: NSObject, AVSpeechSynthesizerDelegate {
    let finished: PlaybackCompletion
    let utteranceID: ObjectIdentifier

    init(_ utterance: AVSpeechUtterance, _ finished: @escaping PlaybackCompletion) {
        utteranceID = ObjectIdentifier(utterance)
        self.finished = finished
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        if ObjectIdentifier(utterance) == utteranceID { Task { @MainActor in finished() } }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        if ObjectIdentifier(utterance) == utteranceID { Task { @MainActor in finished() } }
    }
}

@MainActor
final class MacAudio: AudioOutput {
    let voices: [MacVoice]
    private let synth = AVSpeechSynthesizer()
    private var speechDelegate: SpeechDelegate?
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?

    init() {
        let preferred = AVSpeechSynthesisVoice(language: nil)?.identifier
        voices = AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.identifier.hasPrefix("com.apple.") && !$0.voiceTraits.contains(.isPersonalVoice) }
            .map { MacVoice(id: $0.identifier, name: $0.name, language: $0.language) }
            .sorted { ($0.id == preferred ? 0 : 1, $0.label, $0.id) < ($1.id == preferred ? 0 : 1, $1.label, $1.id) }
    }

    func speak(_ text: String, voiceID: String, finished: @escaping PlaybackCompletion) throws {
        guard let voice = AVSpeechSynthesisVoice(identifier: voiceID) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        speechDelegate = SpeechDelegate(utterance, finished)
        synth.delegate = speechDelegate
        synth.speak(utterance)
    }

    func play(_ audio: KokoroAudio, finished: @escaping PlaybackCompletion) throws {
        let buffer = try audio.makePCMBuffer()
        if engine?.isRunning != true {
            let engine = AVAudioEngine()
            let player = AVAudioPlayerNode()
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: buffer.format)
            try engine.start()
            self.engine = engine
            self.player = player
        }
        guard let player else { throw KokoroError.invalidAudioOutput }
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { _ in
            Task { @MainActor in finished() }
        }
        if !player.isPlaying { player.play() }
    }

    func stop() {
        synth.delegate = nil
        speechDelegate = nil
        synth.stopSpeaking(at: .immediate)
        player?.stop()
        engine?.stop()
        player = nil
        engine = nil
    }
}
