import Foundation

/// The only way into either speech engine is through this whole-item parser.
struct SpeechRequest: Equatable {
    let text: String
    let voice: String?

    private static let opening = "[[skydive]]"
    private static let withVoice = #"[[skydive voice=""#
    private static let closing = "[[/skydive]]"

    static func example(voice: String? = nil) -> String {
        let start = voice.map { withVoice + $0 + "\"]]" } ?? opening
        return start + "Hello from Skydive Talk." + closing
    }

    init?(_ input: String) {
        guard input.utf8.count <= 16_384 else { return nil }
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

        guard !content.contains("[["), !content.contains("]]"),
              content.unicodeScalars.allSatisfy({
                  $0 == "\n" || $0 == "\r" || $0 == "\t" || ($0.value >= 32 && $0.value != 127)
              }) else { return nil }
        text = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
    }
}
