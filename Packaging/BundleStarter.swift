import CryptoKit
import Foundation

struct Manifest: Decodable {
    struct File: Decodable {
        let path: String
        let sha256: String
        let bytes: Int
    }
    let files: [File]
}

func digest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

let manifest = try Data(contentsOf: URL(fileURLWithPath: "Sources/SkydiveTalk/HostedManifest.json"))
guard digest(manifest) == "f3abd5811585b8c89f1c15e647409311731b4262da4315242c69f88675bced9d" else {
    throw CocoaError(.fileReadCorruptFile)
}
let root = URL(fileURLWithPath: ".build/KokoroStarter", isDirectory: true)
let destination = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
for file in try JSONDecoder().decode(Manifest.self, from: manifest).files {
    let data = try Data(contentsOf: root.appendingPathComponent(file.path), options: .mappedIfSafe)
    guard data.count == file.bytes, digest(data) == file.sha256 else {
        throw CocoaError(.fileReadCorruptFile)
    }
    let target = destination.appendingPathComponent(file.path)
    try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: target)
}
