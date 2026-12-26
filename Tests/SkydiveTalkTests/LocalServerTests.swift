import Foundation
import KokoroTTS
import LocalAPI
import Testing
@testable import SkydiveTalk

@MainActor
private final class DeniedClipboard: Clipboard {
    let access: ClipboardAccess = .denied
    let changeCount = 0
    func plainText() -> String? { nil }
}

@MainActor
private final class RecordingAudio: AudioOutput {
    let voices = [MacVoice(id: "mac.one", name: "One", language: "en-US"),
                  MacVoice(id: "mac.two", name: "Two", language: "en-GB")]
    var spoken = [String]()
    var completion: PlaybackCompletion?
    func speak(_ text: String, voiceID: String, finished: @escaping PlaybackCompletion) throws {
        spoken.append(voiceID + " " + text)
        completion = finished
    }
    func play(_ audio: KokoroAudio, finished: @escaping PlaybackCompletion) {}
    func stop() {}
}

private struct EmptyStore: ModelStore {
    func loadLocal() async throws -> (any KokoroVoice)? { nil }
    func download(progress: @escaping ProgressHandler) async throws -> any KokoroVoice {
        throw CocoaError(.featureUnsupported)
    }
}

private func parse(_ text: String) throws(LocalRequest.Rejection) -> LocalRequest? {
    try LocalRequest.parse(Data(text.utf8), port: 7333)
}

private func status(_ text: String) -> Int? {
    do throws(LocalRequest.Rejection) { _ = try parse(text); return nil } catch { return error.status }
}

@Test func parsesOnlyCompleteLocalRequests() throws {
    let head = "POST /speak HTTP/1.1\r\nHost: 127.0.0.1:7333\r\nContent-Length: 5\r\n\r\n"
    #expect(try parse("POST /speak HTTP/1.1\r\nHost:") == nil)
    #expect(try parse(head + "Hell") == nil)
    #expect(try parse(head + "Hello") == LocalRequest(method: "POST", path: "/speak", body: Data("Hello".utf8)))
    #expect(try parse("GET /status HTTP/1.1\r\nhost: LOCALHOST:7333\r\n\r\n")?.path == "/status")
}

@Test func refusesWebPagesAndUnsupportedFraming() {
    let start = "POST /speak HTTP/1.1\r\n"
    let host = "Host: 127.0.0.1:7333\r\n"
    #expect(status(start + host + "Origin: https://example.invalid\r\n\r\n") == 403)
    #expect(status(start + host + "Origin: null\r\n\r\n") == 403)
    #expect(status(start + host + "Sec-Fetch-Site: cross-site\r\n\r\n") == 403)
    #expect(status(start + "Host: rebound.example:7333\r\n\r\n") == 403)
    #expect(status(start + "\r\n") == 403)
    #expect(status(start + host + host + "\r\n") == 400)
    #expect(status(start + host + "Transfer-Encoding: chunked\r\n\r\n") == 411)
    #expect(status(start + host + "Content-Length: -1\r\n\r\n") == 400)
    #expect(status(start + host + "Content-Length: 16385\r\n\r\n") == 413)
    #expect(status(start + host + "Content-Length: 99999999999999999999999\r\n\r\n") == 413)
    #expect(status("nonsense\r\n\r\n") == 400)
    #expect(status(String(repeating: "a", count: LocalRequest.headerLimit + 1)) == 431)
}

@MainActor
struct LocalServerTests {
    private let audio = RecordingAudio()
    private let model: TalkModel

    init() { model = TalkModel(clipboard: DeniedClipboard(), output: audio, store: EmptyStore()) }

    private func listen(_ server: LocalServer) async throws -> UInt16 {
        server.start()
        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline {
            if case .listening(let port) = server.state { return port }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw CocoaError(.userCancelled)
    }

    private func call(_ method: String, _ path: String, port: UInt16, body: Data? = nil,
                      origin: String? = nil) async throws -> (Int, LocalReply) {
        var request = URLRequest(url: try #require(URL(string: "http://127.0.0.1:\(port)\(path)")))
        request.httpMethod = method
        request.httpBody = body
        request.timeoutInterval = 4
        if let origin { request.setValue(origin, forHTTPHeaderField: "Origin") }
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        return (try #require(response as? HTTPURLResponse).statusCode, try JSONDecoder().decode(LocalReply.self, from: data))
    }

    @Test func speaksQueuesReportsAndStopsOverLoopback() async throws {
        let server = LocalServer(model: model, port: 0)
        defer { server.stop() }
        let port = try await listen(server)

        var (code, reply) = try await call("POST", "/speak", port: port, body: Data("Plain text.".utf8))
        #expect(code == 202)
        #expect(reply.ok && reply.activity == "speaking" && reply.queued == 0 && reply.engine == "macos")
        (code, reply) = try await call("POST", "/speak", port: port,
                                       body: Data(SpeechRequest.example(voice: "Two").utf8))
        #expect(code == 202 && reply.queued == 1)
        (code, reply) = try await call("GET", "/status", port: port)
        #expect(code == 200 && reply.activity == "speaking" && reply.queued == 1)
        (code, reply) = try await call("POST", "/stop", port: port)
        #expect(code == 200 && reply.activity == "idle")
        (code, _) = try await call("POST", "/speak", port: port,
                                   body: Data(SpeechRequest.example(voice: "Two").utf8))
        #expect(code == 202)
        #expect(audio.spoken == ["mac.one Plain text.", "mac.two Hello from Skydive Talk."])
    }

    @Test func tracksEachRequestAndListsVoices() async throws {
        let server = LocalServer(model: model, port: 0)
        defer { server.stop() }
        let port = try await listen(server)
        func speak(_ text: String) async throws -> String {
            try #require(try await call("POST", "/speak", port: port, body: Data(text.utf8)).1.request)
        }
        func state(_ id: String) async throws -> String? {
            try await call("GET", "/requests/\(id)", port: port).1.state
        }
        let first = try await speak("One. Two.")
        let second = try await speak("Three.")
        audio.completion?()
        #expect(try await state(first) == "pending")
        audio.completion?()
        #expect(try await state(first) == "finished")
        #expect(try await state(second) == "pending")
        _ = try await call("POST", "/stop", port: port)
        #expect(try await state(second) == "stopped")
        #expect(try await state(first) == "finished")
        #expect(try await call("GET", "/requests/\(UUID())", port: port).0 == 404)

        let (code, reply) = try await call("GET", "/voices", port: port)
        #expect(code == 200 && reply.model == "macOS")
        #expect(reply.voice?.id == "mac.one")
        #expect(reply.voices?.map(\.id) == ["mac.one", "mac.two"])
    }

    @Test func refusalsExplainThemselvesAndStaySilent() async throws {
        let server = LocalServer(model: model, port: 0)
        defer { server.stop() }
        let port = try await listen(server)
        let hello = Data("Hello.".utf8)

        #expect(try await call("POST", "/speak", port: port, body: hello, origin: "https://example.invalid").0 == 403)
        #expect(try await call("GET", "/speak", port: port).0 == 405)
        #expect(try await call("POST", "/other", port: port, body: hello).0 == 404)
        #expect(try await call("POST", "/speak", port: port, body: Data([0xff, 0xfe])).0 == 400)
        #expect(try await call("POST", "/speak", port: port, body: Data("[[skydive]]Open".utf8)).0 == 400)
        #expect(try await call("POST", "/speak", port: port, body: Data(count: 200_000)).0 == 413)
        let (code, reply) = try await call("POST", "/speak", port: port,
                                           body: Data(SpeechRequest.example(voice: "Unknown").utf8))
        #expect(code == 409)
        #expect(!reply.ok && reply.error?.contains("Voice unavailable") == true)
        #expect(audio.spoken.isEmpty)
    }

    @Test func staysOffUntilEnabledAndRemembersTheChoice() throws {
        let suite = "SkydiveTalkTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let server = LocalServer(model: model, port: 0, defaults: defaults)
        server.startIfEnabled()
        #expect(!server.isOn)
        server.setEnabled(true)
        #expect(server.isOn)
        let relaunched = LocalServer(model: model, port: 0, defaults: defaults)
        relaunched.startIfEnabled()
        #expect(relaunched.isOn)
        relaunched.stop()
        server.setEnabled(false)
        #expect(!server.isOn)
        let last = LocalServer(model: model, port: 0, defaults: defaults)
        last.startIfEnabled()
        #expect(!last.isOn)
    }

    @Test func reportsAPortConflict() async throws {
        let first = LocalServer(model: model, port: 0)
        defer { first.stop() }
        let port = try await listen(first)
        let second = LocalServer(model: model, port: port)
        defer { second.stop() }
        second.start()
        let deadline = ContinuousClock.now + .seconds(3)
        while second.state == .starting, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        guard case .failed(let reason) = second.state else {
            Issue.record("Expected a conflict, got \(second.state)")
            return
        }
        #expect(reason.contains("in use"))
    }
}
