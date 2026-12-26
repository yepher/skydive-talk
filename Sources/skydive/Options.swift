import LocalAPI

struct Failure: Error, Equatable {
    let message: String
    var code: Int32 = 1
}

struct Options: Equatable {
    enum Action: Equatable { case speak, voices, status, stop, help }

    var action = Action.speak
    var voice: String?
    var file: String?
    var words = [String]()
    var wait = true

    static let usage = """
        Speak text with Skydive Talk.

        Usage: skydive [-v voice] [--no-wait] [-f file | text ...]
               skydive --voices | --status | --stop

          -v, --voice NAME       Use a voice name or identifier for this text
          -f, --input-file FILE  Read text from a file, or - for standard input
              --no-wait          Return once the text is queued
              --voices           List voices and the model in use (also -v '?')
              --status           Show the model, voice and playback state
              --stop             Stop speech and clear the whole queue
          -h, --help             Show this help

        Reads standard input when no text or file is given. Use -- before text
        that starts with a dash. Ctrl-C stops waiting but not the speech.
        """

    init(_ arguments: [String]) throws(Failure) {
        var rest = arguments[...]
        var actions = [Action]()
        func value(_ option: String, _ inline: String?) throws(Failure) -> String {
            guard let value = inline ?? rest.popFirst(), !value.isEmpty else {
                throw Failure(message: "\(option) needs a value.", code: 64)
            }
            return value
        }
        while let next = rest.first, next.hasPrefix("-"), next != "-" {
            rest.removeFirst()
            if next == "--" { break }
            let parts = next.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            let long = next.hasPrefix("--") && parts.count == 2
            let name = long ? parts[0] : next
            let inline = long ? parts[1] : nil
            switch name {
            case "-v", "--voice": voice = try value(name, inline)
            case "-f", "--input-file": file = try value(name, inline)
            case "--no-wait" where !long: wait = false
            case "--voices" where !long: actions.append(.voices)
            case "--status" where !long: actions.append(.status)
            case "--stop" where !long: actions.append(.stop)
            case "-h" where !long, "--help" where !long: actions.append(.help)
            default: throw Failure(message: "Unknown option \(next). Try skydive --help.", code: 64)
            }
        }
        words = Array(rest)
        if actions.contains(.help) {
            action = .help
            return
        }
        if voice == "?" {
            voice = nil
            actions.append(.voices)
        }
        guard actions.count <= 1, actions.isEmpty || (voice == nil && file == nil && words.isEmpty) else {
            throw Failure(message: "Use --voices, --status or --stop on its own.", code: 64)
        }
        guard file == nil || words.isEmpty else {
            throw Failure(message: "Give either text or a file, not both.", code: 64)
        }
        action = actions.first ?? .speak
    }
}

/// Find a voice by identifier, or by name ignoring case, in the active engine.
func resolve(_ name: String, in reply: LocalReply) throws(Failure) -> LocalVoice {
    let all = reply.voices ?? []
    let matches = all.filter { $0.id == name }.isEmpty
        ? all.filter { $0.name.lowercased() == name.lowercased() } : all.filter { $0.id == name }
    let usable = matches.filter { $0.engine == reply.engine }
    if usable.count == 1 { return usable[0] }
    if usable.count > 1 {
        throw Failure(message: "Several voices are named \(name). Use an identifier:\n"
            + usable.map { "  \($0.id)  \($0.language)" }.joined(separator: "\n"))
    }
    if !matches.isEmpty {
        throw Failure(message: "\(name) belongs to the other speech engine. Skydive Talk is using \(reply.model). Change it in the app first.")
    }
    throw Failure(message: "No voice named \(name). Run skydive --voices to see the choices.")
}

func describe(_ reply: LocalReply) -> String {
    let voice = reply.voice.map { "\($0.name) · \($0.language) · \($0.id)" } ?? "none"
    return "Model: \(reply.model)\nVoice: \(voice)"
}

func voiceList(_ reply: LocalReply) -> String {
    let voices = reply.voices ?? []
    let width = voices.map(\.name.count).max() ?? 0
    let rows = voices.map { voice in
        let mark = voice == reply.voice ? "*" : " "
        let name = voice.name + String(repeating: " ", count: width - voice.name.count)
        let language = voice.language + String(repeating: " ", count: max(0, 7 - voice.language.count))
        return "\(mark) \(name)  \(language)  \(voice.engine == "kokoro" ? "Kokoro" : "macOS ")  \(voice.id)"
    }
    return describe(reply) + "\n\n" + rows.joined(separator: "\n")
        + "\n\n* in use. -v accepts voices of the current model only."
}
