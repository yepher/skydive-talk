import LocalAPI
import Testing
@testable import skydive

private func options(_ arguments: String...) throws -> Options { try Options(arguments) }

@Test func commandReadsOptionsBeforeText() throws {
    let spoken = try options("-v", "Samantha", "--no-wait", "Hello", "-v", "there")
    #expect(spoken.voice == "Samantha" && !spoken.wait)
    #expect(spoken.words == ["Hello", "-v", "there"])
    #expect(try options("--voice=Lee (Enhanced)", "Hi").voice == "Lee (Enhanced)")
    #expect(try options("--", "--status").words == ["--status"])
    #expect(try options("-f", "-").file == "-")
    #expect(try options().action == .speak)
    #expect(try options("-v", "?").action == .voices)
    #expect(try options("--voices").action == .voices)
    #expect(try options("--stop").action == .stop)
    #expect(try options("--help", "--stop").action == .help)
}

@Test(arguments: [["-v"], ["--voice="], ["-r", "200", "Hi"], ["--stop=now"], ["--stop", "--status"],
                  ["--stop", "Hello"], ["-f", "a.txt", "Hello"]])
func commandRejectsMistakes(_ arguments: [String]) {
    #expect { try Options(arguments) } throws: { ($0 as? Failure)?.code == 64 }
}

@Test func commandResolvesVoicesInTheCurrentEngine() throws {
    let one = LocalVoice(id: "mac.one", name: "Sam", language: "en-US", engine: "macos")
    let heart = LocalVoice(id: "af_heart", name: "Heart", language: "en-US", engine: "kokoro")
    var reply = LocalReply(activity: "idle", queued: 0, engine: "macos", model: "macOS", voice: one)
    reply.voices = [one, LocalVoice(id: "a", name: "Eddy", language: "en-US", engine: "macos"),
                    LocalVoice(id: "b", name: "Eddy", language: "fr-FR", engine: "macos"), heart]
    #expect(try resolve("sam", in: reply) == one)
    #expect(try resolve("b", in: reply).language == "fr-FR")
    #expect { try resolve("Eddy", in: reply) } throws: { ($0 as? Failure)?.message.contains("Several") == true }
    #expect { try resolve("af_heart", in: reply) } throws: { ($0 as? Failure)?.message.contains("other speech engine") == true }
    #expect { try resolve("Nobody", in: reply) } throws: { ($0 as? Failure)?.message.contains("No voice") == true }
    let list = voiceList(reply)
    #expect(list.hasPrefix("Model: macOS\nVoice: Sam"))
    #expect(list.contains("* Sam ") && list.contains("  Heart"))
}
