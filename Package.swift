// swift-tools-version: 6.2
import PackageDescription

// Source pins and local phonemizer changes are documented in Vendor/README.md.
// The SDK is built in its upstream Swift 5 language mode.
let package = Package(
    name: "SkydiveTalk",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "MLXUtilsLibrary", path: "Vendor/MLXUtilsLibrary", exclude: ["LICENSE"]),
        .target(name: "MisakiSwift", dependencies: ["MLXUtilsLibrary"],
                path: "Vendor/MisakiSwift", exclude: ["LICENSE"], resources: [.copy("MisakiData")]),
        .target(name: "KokoroPipeline", path: "Vendor/Kokoro/KokoroPipeline",
                swiftSettings: [.swiftLanguageMode(.v5)]),
        .target(name: "KokoroTTS", dependencies: ["KokoroPipeline", "MisakiSwift"],
                path: "Vendor/Kokoro/KokoroTTS", resources: [.process("Resources")],
                swiftSettings: [.swiftLanguageMode(.v5)]),
        .target(name: "LocalAPI"),
        .executableTarget(name: "skydive", dependencies: ["LocalAPI"]),
        .executableTarget(name: "SkydiveTalk", dependencies: ["KokoroTTS", "LocalAPI"],
                          resources: [.copy("HostedManifest.json"), .copy("ClaudeSkill.md")]),
        .testTarget(name: "SkydiveTalkTests", dependencies: ["SkydiveTalk", "skydive", "LocalAPI"])
    ]
)
