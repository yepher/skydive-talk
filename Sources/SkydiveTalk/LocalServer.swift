import Foundation
import LocalAPI
import Network
import Observation

/// One small HTTP/1.1 request. Anything beyond the documented subset is refused.
struct LocalRequest: Equatable {
    let method: String
    let path: String
    let body: Data

    struct Rejection: Error, Equatable {
        let status: Int
        let reason: String
    }

    static let headerLimit = 8192

    /// Returns nil until the header and the declared body have arrived.
    static func parse(_ data: Data, port: UInt16) throws(Rejection) -> LocalRequest? {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else {
            guard data.count <= headerLimit else { throw Rejection(status: 431, reason: "Headers are too large.") }
            return nil
        }
        guard data.distance(from: data.startIndex, to: end.lowerBound) <= headerLimit else {
            throw Rejection(status: 431, reason: "Headers are too large.")
        }
        guard let head = String(data: data[..<end.lowerBound], encoding: .utf8) else {
            throw Rejection(status: 400, reason: "Malformed request.")
        }
        var lines = head.components(separatedBy: "\r\n")
        let start = lines.removeFirst().components(separatedBy: " ")
        guard start.count == 3, start[2].hasPrefix("HTTP/1.") else {
            throw Rejection(status: 400, reason: "Malformed request.")
        }
        var headers = [String: String]()
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else {
                throw Rejection(status: 400, reason: "Malformed header.")
            }
            let name = line[..<colon].lowercased()
            guard headers[name] == nil || !["host", "content-length"].contains(name) else {
                throw Rejection(status: 400, reason: "Duplicate header.")
            }
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }

        // Web pages can reach loopback. Browsers label cross-site POSTs with
        // Origin, and checking Host defeats DNS rebinding.
        guard headers["origin"] == nil, headers["sec-fetch-site"] == nil else {
            throw Rejection(status: 403, reason: "Requests from web pages are not allowed.")
        }
        guard let host = headers["host"]?.lowercased(),
              ["127.0.0.1:\(port)", "localhost:\(port)"].contains(host) else {
            throw Rejection(status: 403, reason: "Use 127.0.0.1 or localhost as the host.")
        }
        guard headers["transfer-encoding"] == nil else {
            throw Rejection(status: 411, reason: "Send a Content-Length instead of a chunked body.")
        }
        var length = 0
        if let declared = headers["content-length"] {
            guard !declared.isEmpty, declared.utf8.allSatisfy({ (48...57).contains($0) }) else {
                throw Rejection(status: 400, reason: "Invalid Content-Length.")
            }
            length = Int(declared) ?? .max
        }
        guard length <= SpeechRequest.byteLimit else {
            throw Rejection(status: 413, reason: "Text exceeds 16 KiB. Submit a shorter section.")
        }
        let body = data[end.upperBound...]
        guard body.count >= length else { return nil }
        return LocalRequest(method: start[0], path: start[1], body: Data(body.prefix(length)))
    }
}

/// Opt-in requests from programs on this Mac. The listener binds only to the
/// IPv4 loopback address, so other machines cannot connect.
@MainActor @Observable
final class LocalServer {
    enum State: Equatable { case off, starting, listening(UInt16), failed(String) }

    static let defaultPort = LocalAPI.port
    static let setting = LocalAPI.setting
    private static let connectionLimit = 16

    private(set) var state: State = .off
    private let model: TalkModel
    private let port: UInt16
    private let defaults: UserDefaults
    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var connections: [ObjectIdentifier: NWConnection] = [:]

    var isOn: Bool { state != .off }

    init(model: TalkModel, port: UInt16 = LocalServer.defaultPort, defaults: UserDefaults = .standard) {
        self.model = model
        self.port = port
        self.defaults = defaults
    }

    func startIfEnabled() {
        if defaults.bool(forKey: Self.setting) { start() }
    }

    func setEnabled(_ enabled: Bool) {
        defaults.set(enabled, forKey: Self.setting)
        if enabled { start() } else { stop() }
    }

    func start() {
        guard listener == nil else { return }
        state = .starting
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port) ?? .any)
        // Allow a relaunch while old connections are in TIME_WAIT.
        parameters.allowLocalEndpointReuse = true
        do {
            let listener = try NWListener(using: parameters)
            self.listener = listener
            // Every callback is delivered on the main queue.
            listener.stateUpdateHandler = { [weak self, weak listener] update in
                MainActor.assumeIsolated {
                    guard let self, let listener, self.listener === listener else { return }
                    switch update {
                    case .ready: self.state = .listening(listener.port?.rawValue ?? self.port)
                    case .failed(let error), .waiting(let error): self.fail(error)
                    default: break
                    }
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                MainActor.assumeIsolated { self?.accept(connection) }
            }
            listener.start(queue: .main)
        } catch {
            fail(error)
        }
    }

    func stop() {
        close()
        state = .off
    }

    private func fail(_ error: any Error) {
        close()
        if case NWError.posix(.EADDRINUSE) = error {
            state = .failed("Port \(port) is in use by another app. Quit it, then turn this on again.")
        } else {
            state = .failed("Could not listen for local requests. Turn this off and on to retry.")
        }
    }

    private func close() {
        listener?.cancel()
        listener = nil
        connections.values.forEach { $0.cancel() }
        connections.removeAll()
    }

    private func accept(_ connection: NWConnection) {
        guard case .listening(let port) = state, connections.count < Self.connectionLimit else {
            connection.cancel()
            return
        }
        connections[ObjectIdentifier(connection)] = connection
        connection.start(queue: .main)
        receive(connection, buffer: Data(), port: port)
        // Bound slow or idle clients.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            self?.drop(connection)
        }
    }

    private func drop(_ connection: NWConnection) {
        connection.cancel()
        if connections[ObjectIdentifier(connection)] === connection {
            connections[ObjectIdentifier(connection)] = nil
        }
    }

    private func receive(_ connection: NWConnection, buffer: Data, port: UInt16) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 32_768) { [weak self] data, _, complete, error in
            MainActor.assumeIsolated {
                // Never act on a request that raced with turning the server off.
                guard let self, self.connections[ObjectIdentifier(connection)] === connection else { return }
                let buffer = buffer + (data ?? Data())
                do throws(LocalRequest.Rejection) {
                    if let request = try LocalRequest.parse(buffer, port: port) {
                        let (status, reply) = self.respond(to: request)
                        self.send(status, reply, on: connection)
                    } else if complete || error != nil {
                        self.drop(connection)
                    } else {
                        self.receive(connection, buffer: buffer, port: port)
                    }
                } catch {
                    self.send(error.status, self.reply(error: error.reason), on: connection)
                }
            }
        }
    }

    private func send(_ status: Int, _ reply: LocalReply, on connection: NWConnection) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let body = ((try? encoder.encode(reply)) ?? Data("{}".utf8)) + Data("\n".utf8)
        let reasons = [200: "OK", 202: "Accepted", 400: "Bad Request", 403: "Forbidden", 404: "Not Found",
                       405: "Method Not Allowed", 409: "Conflict", 411: "Length Required",
                       413: "Content Too Large", 431: "Request Header Fields Too Large"]
        let head = "HTTP/1.1 \(status) \(reasons[status] ?? "Error")\r\nContent-Type: application/json\r\n"
            + "Content-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + body, contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { [weak self] _ in
            MainActor.assumeIsolated { self?.drain(connection) }
        })
    }

    /// Closing with unread input resets TCP and can lose the reply. Discard
    /// input until the client closes or the connection's deadline passes.
    private func drain(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] _, _, complete, error in
            MainActor.assumeIsolated {
                if complete || error != nil { self?.drop(connection) } else { self?.drain(connection) }
            }
        }
    }

    func respond(to request: LocalRequest) -> (Int, LocalReply) {
        if request.path.hasPrefix("/requests/") {
            guard request.method == "GET" else { return (405, reply(error: "Use GET.")) }
            guard let id = UUID(uuidString: String(request.path.dropFirst("/requests/".count))),
                  let outcome = model.queue.outcome(of: id) else {
                return (404, reply(error: "Unknown request. Only recent ones are remembered."))
            }
            var reply = reply()
            reply.request = id.uuidString
            reply.state = outcome.rawValue
            return (200, reply)
        }
        let methods = ["/voices": "GET", "/speak": "POST", "/stop": "POST", "/status": "GET"]
        guard let expected = methods[request.path] else {
            return (404, reply(error: "Use POST /speak, POST /stop, GET /status or GET /voices."))
        }
        guard request.method == expected else {
            return (405, reply(error: "Use \(expected) \(request.path)."))
        }
        switch request.path {
        case "/speak":
            guard let text = String(data: request.body, encoding: .utf8) else {
                return (400, reply(error: "Send UTF-8 text."))
            }
            guard model.submit(text) else {
                // 400: this text can never be spoken. 409: the current voice,
                // engine or queue refused it.
                let status = SpeechRequest(submitted: text) == nil ? 400 : 409
                return (status, reply(error: model.warning ?? "Request refused."))
            }
            var reply = reply()
            reply.request = model.queue.lastRequest?.uuidString
            return (202, reply)
        case "/stop":
            model.stop()
            return (200, reply())
        case "/voices":
            var reply = reply()
            reply.voices = model.voices.map(describe)
            if model.starter == .ready { reply.voices?.append(Self.heart) }
            return (200, reply)
        default:
            return (200, reply())
        }
    }

    private static let heart = LocalVoice(id: "af_heart", name: "Heart", language: "en-US", engine: "kokoro")

    private func describe(_ voice: MacVoice) -> LocalVoice {
        LocalVoice(id: voice.id, name: voice.name, language: voice.language, engine: "macos")
    }

    private func reply(error: String? = nil) -> LocalReply {
        let activity = switch model.activity {
        case .idle: "idle"
        case .synthesizing: "generating"
        case .playing: "speaking"
        }
        let apple = model.backend == .macOS
        var reply = LocalReply(activity: activity, queued: max(0, model.queue.count - 1),
                               engine: apple ? "macos" : "kokoro", model: apple ? "macOS" : "Kokoro 82M",
                               voice: apple ? model.voices.first { $0.id == model.voiceID }.map(describe) : Self.heart)
        reply.ok = error == nil
        reply.error = error
        return reply
    }
}
