import Foundation

/// Clipboard and explicit menu submissions share body and voice validation.
struct SpeechRequest: Equatable {
    let text: String
    let voice: String?

    static let byteLimit = 16_384
    private static let opening = "[[skydive]]"
    private static let withVoice = #"[[skydive voice=""#
    private static let closing = "[[/skydive]]"

    static let exampleText = "Hello from Skydive Talk."

    static func example(voice: String? = nil) -> String {
        let start = voice.map { withVoice + $0 + "\"]]" } ?? opening
        return start + exampleText + closing
    }

    /// Only Return in the menu editor opts into plain text. Never downgrade a
    /// malformed envelope to a plain request.
    init?(submitted input: String) {
        guard input.utf8.count <= Self.byteLimit else { return nil }
        if input.contains("[[") || input.contains("]]") {
            self.init(input)
        } else {
            self.init(body: input[...], voice: nil)
        }
    }

    /// The clipboard always requires one complete envelope.
    init?(_ input: String) {
        guard input.utf8.count <= Self.byteLimit else { return nil }
        let voice: String?
        var content = input[...]
        if content.last == "\n" || content.last == "\r\n" {
            content.removeLast()
        }
        guard content.hasSuffix(Self.closing) else { return nil }
        content.removeLast(Self.closing.count)

        if content.hasPrefix(Self.opening) {
            content.removeFirst(Self.opening.count)
            voice = nil
        } else if content.hasPrefix(Self.withVoice) {
            content.removeFirst(Self.withVoice.count)
            guard let end = content.firstIndex(of: "\""),
                  content[end...].hasPrefix("\"]]") else { return nil }
            let name = content[..<end]
            guard (1...128).contains(name.utf8.count),
                  name.first != " ", name.last != " ",
                  name.unicodeScalars.allSatisfy({
                      CharacterSet.alphanumerics.contains($0) || " ._-()".unicodeScalars.contains($0)
                  }) else { return nil }
            voice = String(name)
            content = content[end...].dropFirst(3)
        } else {
            return nil
        }

        self.init(body: content, voice: voice)
    }

    private init?(body content: Substring, voice: String?) {
        guard !content.contains("[["), !content.contains("]]"),
              content.unicodeScalars.allSatisfy({
                  $0 == "\n" || $0 == "\r" || $0 == "\t" || ($0.value >= 32 && $0.value != 127)
              }) else { return nil }
        text = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        self.voice = voice
    }
}
