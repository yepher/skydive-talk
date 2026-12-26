import SwiftUI

/// Instructions that teach Claude Code to use the skydive command. Only an
/// explicit save writes a file.
enum ClaudeSkill {
    enum SaveResult { case saved, unchanged, differs }

    static func text() throws -> String {
        guard let url = Bundle.module.url(forResource: "ClaudeSkill", withExtension: "md") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    static func destination(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appending(path: ".claude/skills/skydive-talk/SKILL.md")
    }

    /// Never replaces a different file unless the user confirmed it.
    static func save(_ text: String, to url: URL, replace: Bool = false) throws -> SaveResult {
        let data = Data(text.utf8)
        if FileManager.default.fileExists(atPath: url.path) {
            if (try? Data(contentsOf: url)) == data { return .unchanged }
            guard replace else { return .differs }
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        return .saved
    }
}

struct ShowClaudeSkill: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Claude Skill", systemImage: "sparkles") {
            openWindow(id: ClaudeSkillView.windowID)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

struct ClaudeSkillView: View {
    static let windowID = "claude-skill"
    private let text = try? ClaudeSkill.text()
    @State private var status: String?
    @State private var confirmReplace = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Claude Skill")
                .font(.system(size: 24, weight: .bold, design: .rounded))
                .accessibilityAddTraits(.isHeader)
            Text("Save this file to teach Claude Code on this Mac to talk to you. Also turn on **Allow requests from apps on this Mac** in the main window. Then ask Claude to tell you something out loud.")
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                Text(verbatim: text ?? "The skill file is missing. Reinstall Skydive Talk.")
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 9))
            HStack {
                Text(status ?? "Saves to ~/.claude/skills/skydive-talk/SKILL.md")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Save As…", action: saveAs)
                Button("Save for Claude Code") { save(replace: false) }
                    .buttonStyle(.borderedProminent)
            }
            .disabled(text == nil)
        }
        .padding(24)
        .frame(minWidth: 560, minHeight: 420)
        .alert("Replace the existing skill?", isPresented: $confirmReplace) {
            Button("Cancel", role: .cancel) {}
            Button("Replace", role: .destructive) { save(replace: true) }
        } message: {
            Text("~/.claude/skills/skydive-talk/SKILL.md is different from this version. Any changes you made to it will be lost.")
        }
    }

    private func save(replace: Bool) {
        guard let text else { return }
        do {
            switch try ClaudeSkill.save(text, to: ClaudeSkill.destination(), replace: replace) {
            case .saved: status = "Saved. Start a new Claude Code session to use it."
            case .unchanged: status = "Already saved and up to date."
            case .differs: confirmReplace = true
            }
        } catch {
            status = "Could not save. \(error.localizedDescription)"
        }
    }

    private func saveAs() {
        guard let text else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "SKILL.md"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            // The save panel already confirmed replacing a file.
            _ = try ClaudeSkill.save(text, to: url, replace: true)
            status = "Saved \(url.lastPathComponent)."
        } catch {
            status = "Could not save. \(error.localizedDescription)"
        }
    }
}
