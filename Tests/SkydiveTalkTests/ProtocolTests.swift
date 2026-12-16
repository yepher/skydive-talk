import Testing
@testable import SkydiveTalk

@Test func acceptedRequests() throws {
    let plain = try #require(SpeechRequest("[[skydive]]  Snow 🌨️\nline two \t[[/skydive]]\r\n"))
    #expect(plain.text == "Snow 🌨️\nline two")
    #expect(plain.voice == nil)
    let withVoice = try #require(SpeechRequest("[[skydive voice=\"af_heart\"]]Read this.[[/skydive]]\n"))
    #expect(withVoice.voice == "af_heart")
    #expect(withVoice.text == "Read this.")
    #expect(SpeechRequest(SpeechRequest.example())?.text == "Hello from Skydive Talk.")
    #expect(SpeechRequest(SpeechRequest.example(voice: "Lee (Enhanced)"))?.voice == "Lee (Enhanced)")
}

@Test(arguments: [
    "", "Notes for Tuesday", "https://example.invalid/", "[[skydive]]no end",
    "[[skydive]] \t\n[[/skydive]]", "[[Skydive]]no[[/skydive]]",
    "Prefix [[skydive]]no[[/skydive]]", "[[skydive]]no[[/skydive]] suffix",
    " [[skydive]]no[[/skydive]]", "[[skydive]]no[[/skydive]]\n\n",
    "[[skydive]]one[[/skydive]][[skydive]]two[[/skydive]]",
    "[[skydive]][[skydive]]nested[[/skydive]][[/skydive]]",
    "[[skydive]]unsafe\0more[[/skydive]]", "[[skydive]]open [[tag[[/skydive]]",
    "[[skydive voice=heart]]no[[/skydive]]", "[[skydive voice=\"\"]]no[[/skydive]]",
    "[[skydive voice=\"a\" voice=\"b\"]]no[[/skydive]]",
    "[[skydive voice=\" a\"]]no[[/skydive]]", "[[skydive voice=\"../x\"]]no[[/skydive]]",
    "[[skydive engine=\"mac\"]]no[[/skydive]]", "[[skydive]]no[[/skydive]]\r"
])
func ignoredInput(_ candidate: String) {
    #expect(SpeechRequest(candidate) == nil)
}

@Test func byteLimits() {
    let envelope = "[[skydive]][[/skydive]]"
    let body = String(repeating: "a", count: 16_384 - envelope.utf8.count)
    #expect(SpeechRequest("[[skydive]]\(body)[[/skydive]]") != nil)
    #expect(SpeechRequest("[[skydive]]\(body)é[[/skydive]]") == nil)
    #expect(SpeechRequest(SpeechRequest.example(voice: String(repeating: "a", count: 128))) != nil)
    #expect(SpeechRequest(SpeechRequest.example(voice: String(repeating: "a", count: 129))) == nil)
}

@Test func explicitSubmissionUsesTheSameBodyLimitsAndNeverSpeaksBrokenMarkup() {
    let limit = String(repeating: "é", count: 8192)
    #expect(SpeechRequest(submitted: limit)?.text == limit)
    #expect(SpeechRequest(submitted: limit + "a") == nil)
    #expect(SpeechRequest(submitted: "  First\nSecond \t")?.text == "First\nSecond")
    #expect(SpeechRequest("  First\nSecond \t") == nil)
    let marked = SpeechRequest.example(voice: "af_heart")
    #expect(SpeechRequest(submitted: marked) == SpeechRequest(marked))
    for bad in ["", " \t\n", "bad\u{0}text", "[[skydive]]Open", "End[[/skydive]]",
                "Around " + marked, marked + marked, "[[skydive voice=bad]]x[[/skydive]]"] {
        #expect(SpeechRequest(submitted: bad) == nil)
    }
}
