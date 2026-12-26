import AppKit
import LocalAPI

@main
struct Skydive {
    static func main() async {
        do {
            try await run(Options(Array(CommandLine.arguments.dropFirst())))
        } catch {
            let failure = error as? Failure ?? Failure(message: error.localizedDescription)
            FileHandle.standardError.write(Data("skydive: \(failure.message)\n".utf8))
            exit(failure.code)
        }
    }

    private static func run(_ options: Options) async throws {
        let client = Client()
        switch options.action {
        case .help:
            print(Options.usage)
        case .voices:
            try await client.connect()
            print(voiceList(try await client.call("GET", "/voices")))
        case .status:
            // Reporting and stopping never launch the app.
            let reply = try await client.call("GET", "/status")
            print(describe(reply) + "\nState: \(reply.activity), \(reply.queued) queued")
        case .stop:
            _ = try await client.call("POST", "/stop")
        case .speak:
            var text = try input(options)
            try await client.connect()
            if let name = options.voice {
                let voice = try resolve(name, in: try await client.call("GET", "/voices"))
                guard !text.contains("[["), !text.contains("]]") else {
                    throw Failure(message: "Double brackets are reserved for markup. Remove them or omit -v.")
                }
                text = "[[skydive voice=\"\(voice.id)\"]]\(text)[[/skydive]]"
            }
            let reply = try await client.call("POST", "/speak", body: Data(text.utf8))
            if options.wait, let id = reply.request { try await client.wait(for: id) }
        }
    }

    private static func input(_ options: Options) throws -> String {
        if !options.words.isEmpty, options.words != ["-"] { return options.words.joined(separator: " ") }
        let data: Data
        if let file = options.file, file != "-" {
            do { data = try Data(contentsOf: URL(fileURLWithPath: file)) } catch {
                throw Failure(message: "Cannot read \(file).")
            }
        } else {
            guard options.file == "-" || options.words == ["-"] || isatty(STDIN_FILENO) == 0 else {
                throw Failure(message: "Nothing to say.\n\n" + Options.usage, code: 64)
            }
            data = try FileHandle.standardInput.readToEnd() ?? Data()
        }
        guard let text = String(data: data, encoding: .utf8) else { throw Failure(message: "Text must be UTF-8.") }
        return text
    }
}

struct Client {
    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:] // Loopback must never use a proxy.
        configuration.timeoutIntervalForRequest = 5
        session = URLSession(configuration: configuration)
    }

    private static let turnOn = "Open Skydive Talk and turn on “Allow requests from apps on this Mac”."

    private func fetch(_ method: String, _ path: String, body: Data? = nil) async throws -> LocalReply {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(LocalAPI.port)\(path)")!)
        request.httpMethod = method
        request.httpBody = body
        let (data, _) = try await session.data(for: request)
        guard let reply = try? JSONDecoder().decode(LocalReply.self, from: data) else {
            throw Failure(message: "Unexpected answer on port \(LocalAPI.port). Skydive Talk may need an update, or another app may be using the port.")
        }
        return reply
    }

    func call(_ method: String, _ path: String, body: Data? = nil) async throws -> LocalReply {
        let reply: LocalReply
        do { reply = try await fetch(method, path, body: body) } catch let error as URLError {
            throw Failure(message: error.code == .cannotConnectToHost
                ? "Skydive Talk is not accepting requests. \(Self.turnOn)"
                : "Lost contact with Skydive Talk.")
        }
        guard reply.ok else { throw Failure(message: reply.error ?? "Request refused.") }
        return reply
    }

    /// Launch the app if needed, but never change its permission setting.
    func connect() async throws {
        do {
            _ = try await fetch("GET", "/status")
            return
        } catch let error as URLError where error.code == .cannotConnectToHost {}

        let allowed = CFPreferencesCopyAppValue(LocalAPI.setting as CFString, LocalAPI.bundleID as CFString) as? Bool
        guard allowed == true else { throw Failure(message: "Local requests are off. \(Self.turnOn)") }
        if NSRunningApplication.runningApplications(withBundleIdentifier: LocalAPI.bundleID).isEmpty {
            try launch()
        }
        for _ in 0..<50 {
            try await Task.sleep(for: .milliseconds(200))
            if (try? await fetch("GET", "/status")) != nil { return }
        }
        throw Failure(message: "Skydive Talk is not answering. Check its main window for a warning, or quit an older version.")
    }

    private func launch() throws {
        // Prefer the app containing this command, even through a symlink.
        var app = Bundle.main.executableURL?.resolvingSymlinksInPath()
        for _ in 0..<3 { app?.deleteLastPathComponent() }
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = if let app, app.pathExtension == "app" { ["-g", app.path] } else { ["-g", "-b", LocalAPI.bundleID] }
        open.standardError = FileHandle.nullDevice
        try open.run()
        open.waitUntilExit()
        guard open.terminationStatus == 0 else { throw Failure(message: "Could not open Skydive Talk. Is it installed?") }
    }

    func wait(for id: String) async throws {
        while true {
            switch try await call("GET", "/requests/\(id)").state {
            case "pending": try await Task.sleep(for: .milliseconds(200))
            case "finished": return
            case "stopped": throw Failure(message: "Speech was stopped.")
            default: throw Failure(message: "Speech failed. Try shorter text or a different voice.")
            }
        }
    }
}
