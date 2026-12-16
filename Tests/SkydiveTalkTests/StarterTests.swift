import Foundation
import KokoroTTS
import Testing
@testable import SkydiveTalk

@Test func starterPin() throws {
    #expect(KokoroHostedModels.revision == "034f7741bf938fd6b4b9c75c22bc72cd795f908a")
    #expect(KokoroHostedModels.manifestSHA256 == "f3abd5811585b8c89f1c15e647409311731b4262da4315242c69f88675bced9d")
    let manifest = try StarterStore.manifest()
    #expect(manifest.files.count == 27)
    #expect(manifest.files.reduce(0) { $0 + $1.bytes } == 218_081_866)
    #expect(manifest.files.filter { $0.path.hasPrefix("voices/") }.map(\.path) == ["voices/af_heart.bin"])
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SKYDIVE_TEST_STARTER"] != nil))
func offlineKokoroSynthesis() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["SKYDIVE_TEST_STARTER"])
    let root = URL(filePath: path, directoryHint: .isDirectory)
    let cache = root.deletingLastPathComponent().appending(path: "TestCompiled")
    let store = StarterStore(cache: cache, bundled: root)
    let voice = try #require(try await store.loadLocal())
    let audio = try await voice.synthesize("Hello from Skydive Talk. This is an offline test.")
    #expect(audio.sampleRate == 24000)
    #expect(audio.durationSeconds > 1)
    #expect(audio.samples.allSatisfy { $0.isFinite })
    #expect(audio.samples.contains { abs($0) > 0.01 })
    #expect(try audio.makePCMBuffer().frameLength == audio.samples.count)
}

@Test func missingOrCorruptStarterDoesNotLoad() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = StarterStore(cache: root, bundled: nil)
    let missing = try await store.loadLocal()
    #expect(missing == nil)
    let bytes = try #require(try StarterStore.manifest().files.first?.bytes)
    try Data(repeating: 0, count: bytes).write(to: root.appending(path: "KokoroRuntimeManifest.json"))
    await #expect(throws: CocoaError.self) { _ = try await store.loadLocal() }
}
