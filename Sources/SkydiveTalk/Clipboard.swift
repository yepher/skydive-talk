import AppKit

enum ClipboardAccess { case available, ask, denied }
enum Monitoring { case active, paused, needsPermission, denied }

@MainActor
protocol Clipboard {
    var access: ClipboardAccess { get }
    var changeCount: Int { get }
    func plainText() -> String?
}

struct MacClipboard: Clipboard {
    let board: NSPasteboard

    var access: ClipboardAccess {
        if #available(macOS 15.4, *) {
            switch board.accessBehavior {
            case .alwaysDeny: return .denied
            case .ask: return .ask
            case .default, .alwaysAllow: return .available
            @unknown default: return .denied
            }
        }
        return .available
    }

    var changeCount: Int { board.changeCount }

    @discardableResult
    func copy(_ text: String) -> Bool {
        board.prepareForNewContents(with: .currentHostOnly)
        return board.setString(text, forType: .string)
    }

    func plainText() -> String? {
        // Never let AppKit concatenate unrelated items into a valid envelope.
        guard let items = board.pasteboardItems, items.count == 1,
              let item = items.first, item.types.contains(.string),
              !item.types.contains(NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        else { return nil }
        return item.string(forType: .string)
    }
}

/// changeCount identifies a write, even if the bytes are identical to the last one.
@MainActor @Observable
final class ClipboardMonitor {
    private let clipboard: any Clipboard
    private(set) var state: Monitoring = .paused
    @ObservationIgnored private var lastChange: Int?
    @ObservationIgnored private var generation = 0

    init(_ clipboard: any Clipboard) {
        self.clipboard = clipboard
        resume()
    }

    func pause() {
        generation &+= 1
        state = .paused
        lastChange = nil
    }

    func resume() {
        state = .active
        discardCurrentChange()
    }

    func discardCurrentChange() {
        generation &+= 1
        lastChange = nil
        if state != .paused { _ = checkAccess() }
    }

    // Never repeatedly trigger permission prompts. On recovery, establish a
    // fresh baseline just as we do at launch, ignoring copies made while blocked.
    private func checkAccess() -> Bool {
        let access = clipboard.access
        switch access {
        case .available:
            if lastChange == nil {
                lastChange = clipboard.changeCount
                state = .active
            }
            return true
        case .ask, .denied:
            let blocked: Monitoring = access == .ask ? .needsPermission : .denied
            if state != blocked { state = blocked }
            lastChange = nil
            return false
        }
    }

    func nextRequest() -> SpeechRequest? {
        guard state != .paused, checkAccess(), let previous = lastChange else { return nil }
        let current = clipboard.changeCount
        guard current != previous else { return nil }
        lastChange = current
        // A lazy provider or pasteboard alert may block and allow a newer copy.
        let beforeRead = generation
        let value = clipboard.plainText()
        guard generation == beforeRead, state == .active, checkAccess(), lastChange == current,
              clipboard.changeCount == current, let value else { return nil }
        return SpeechRequest(value)
    }
}
