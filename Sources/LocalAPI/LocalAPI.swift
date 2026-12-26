/// JSON shared by the app's loopback server and the skydive command.
public enum LocalAPI {
    public static let port: UInt16 = 7333
    public static let bundleID = "com.yepher.SkydiveTalk"
    public static let setting = "LocalRequests"
}

public struct LocalVoice: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var language: String
    /// Matches LocalReply.engine. A request cannot switch engines.
    public var engine: String

    public init(id: String, name: String, language: String, engine: String) {
        self.id = id
        self.name = name
        self.language = language
        self.engine = engine
    }
}

public struct LocalReply: Codable, Equatable, Sendable {
    public var ok = true
    public var activity: String
    public var queued: Int
    public var engine: String
    public var model: String
    public var voice: LocalVoice?
    public var error: String?
    /// The accepted or queried speech request.
    public var request: String?
    /// pending, finished, stopped or failed. Only for GET /requests/ID.
    public var state: String?
    public var voices: [LocalVoice]?

    public init(activity: String, queued: Int, engine: String, model: String, voice: LocalVoice? = nil) {
        self.activity = activity
        self.queued = queued
        self.engine = engine
        self.model = model
        self.voice = voice
    }
}
