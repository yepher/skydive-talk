import Foundation
import Testing
@testable import SkydiveTalk

@Test func bundledClaudeSkillHasValidMetadata() throws {
    let text = try ClaudeSkill.text()
    let lines = text.components(separatedBy: "\n")
    #expect(lines[0] == "---" && lines[3] == "---")
    #expect(lines[1] == "name: skydive-talk")
    #expect(lines[2].hasPrefix("description: ") && lines[2].utf8.count < 1024)
    // A colon followed by a space would break the unquoted YAML value.
    #expect(!lines[2].dropFirst("description: ".count).contains(": "))
    // Copying the document must never trigger speech.
    #expect(!text.contains("[[") && SpeechRequest(text) == nil)
    #expect(ClaudeSkill.destination().path.hasSuffix("/.claude/skills/skydive-talk/SKILL.md"))
}

@Test func savingClaudeSkillNeverReplacesEditsWithoutConsent() throws {
    let home = FileManager.default.temporaryDirectory.appending(path: "SkydiveSkill-\(UUID())")
    defer { try? FileManager.default.removeItem(at: home) }
    let url = ClaudeSkill.destination(home: home)
    #expect(try ClaudeSkill.save("One", to: url) == .saved)
    #expect(try ClaudeSkill.save("One", to: url) == .unchanged)
    #expect(try ClaudeSkill.save("Two", to: url) == .differs)
    #expect(try String(contentsOf: url, encoding: .utf8) == "One")
    #expect(try ClaudeSkill.save("Two", to: url, replace: true) == .saved)
    #expect(try String(contentsOf: url, encoding: .utf8) == "Two")
}
