import CryptoKit
import Foundation
import KokoroTTS

protocol KokoroVoice: Sendable {
    func synthesize(_ text: String) async throws -> KokoroAudio
}

struct HeartVoice: KokoroVoice {
    let sdk: KokoroTTS

    func synthesize(_ text: String) async throws -> KokoroAudio {
        try await sdk.synthesize(text, voice: .afHeart, options: .init(maxCharacters: 100))
    }
}

typealias ProgressHandler = @Sendable (Double) -> Void

protocol ModelStore: Sendable {
    func loadLocal() async throws -> (any KokoroVoice)?
    func download(progress: @escaping ProgressHandler) async throws -> any KokoroVoice
}

/// Downloading and loading are separate capabilities. The SDK's hosted
/// provider would contact Hugging Face even if every file were cached.
struct StarterStore: ModelStore {
    let cache: URL
    let bundled: URL?

    init(cache: URL = URL.cachesDirectory.appending(path: "SkydiveTalk/Kokoro-starter-v2"),
         bundled: URL? = Bundle.main.url(forResource: "KokoroStarter", withExtension: nil)) {
        self.cache = cache
        self.bundled = bundled
    }

    func loadLocal() async throws -> (any KokoroVoice)? {
        let fm = FileManager.default
        let cached = fm.fileExists(atPath: cache.appending(path: "KokoroRuntimeManifest.json").path)
        guard let root = cached ? cache : bundled else { return nil }
        return try await loadVerified(root)
    }

    func download(progress: @escaping ProgressHandler) async throws -> any KokoroVoice {
        try Self.validateCache(cache)
        // The only outgoing network operation in the app. No request text, URLs from
        // the clipboard, or user identifiers are arguments to the downloader.
        _ = try await KokoroResourceProvider.huggingFace(cacheDirectory: cache) {
            progress($0.fraction)
        }
        try Task.checkCancellation()
        return try await loadVerified(cache)
    }

    private func loadVerified(_ root: URL) async throws -> HeartVoice {
        try Self.validateCache(cache)
        try Self.verify(root)
        let resources = KokoroResourceProvider.directory(
            root, compiledModelsDirectory: cache.appending(path: "compiled-v2")
        )
        return HeartVoice(sdk: try await KokoroTTS.load(resources: resources))
    }

    /// Keep both the download destination and the SDK's writable compilation
    /// cache out of app bundles, including when the cache is redirected.
    static func validateCache(_ url: URL) throws {
        guard url.isFileURL else { throw CocoaError(.fileWriteNoPermission) }
        // Foundation can leave a path unresolved when its last component does
        // not exist yet. Check each ancestor as well as the final destination.
        var directory = url.appending(path: "compiled-v2").absoluteURL.standardized
        while directory.pathComponents.count > 1 {
            let resolved = directory.resolvingSymlinksInPath()
            guard directory.pathExtension.lowercased() != "app",
                  !resolved.pathComponents.contains(where: { $0.lowercased().hasSuffix(".app") })
            else { throw CocoaError(.fileWriteNoPermission) }
            directory.deleteLastPathComponent()
        }
    }

    struct Manifest: Decodable {
        struct File: Decodable {
            let path: String
            let bytes: Int
            let sha256: String
        }
        let files: [File]
    }

    static func manifest() throws -> Manifest {
        guard let url = Bundle.module.url(forResource: "HostedManifest", withExtension: "json")
        else { throw CocoaError(.fileNoSuchFile) }
        let bytes = try Data(contentsOf: url)
        guard digest(bytes) == KokoroHostedModels.manifestSHA256 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try JSONDecoder().decode(Manifest.self, from: bytes)
    }

    // Anchor even an offline cache to the SDK's immutable hosted manifest,
    // rather than trusting the runtime manifest in a writable folder.
    static func verify(_ root: URL) throws {
        for file in try manifest().files {
            try Task.checkCancellation()
            let url = root.appending(path: file.path)
            guard url.resolvingSymlinksInPath().path == root.resolvingSymlinksInPath().appending(path: file.path).path,
                  try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
                  try url.resourceValues(forKeys: [.fileSizeKey]).fileSize == file.bytes,
                  try digest(Data(contentsOf: url, options: .mappedIfSafe)) == file.sha256
            else { throw CocoaError(.fileReadCorruptFile) }
        }
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
