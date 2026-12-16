import Foundation

/// No addresses, keys or overrides are read from defaults or the clipboard.
/// Only distribution builds with a complete bundle configuration qualify.
enum UpdatePolicy {
    static func permitsChecks(info: [String: Any], diagnostic: Bool) -> Bool {
        guard !diagnostic,
              info["CFBundleIdentifier"] as? String == "com.yepher.SkydiveTalk",
              info["SUEnableAutomaticChecks"] as? Bool == false,
              info["SUAutomaticallyUpdate"] as? Bool == false,
              info["SUAllowsAutomaticUpdates"] as? Bool == false,
              info["SUAllowsPackageUpdates"] as? Bool == false,
              info["SUVerifyUpdateBeforeExtraction"] as? Bool == true,
              info["SURequireSignedFeed"] as? Bool == true,
              info["SURequireFeedBundleIdentifier"] as? Bool == true,
              info["SUSignedFeedFailureExpirationInterval"] as? Int == 0,
              let raw = info["SUFeedURL"] as? String,
              let feed = URLComponents(string: raw, encodingInvalidCharacters: false),
              feed.scheme == "https", let host = feed.host, !host.isEmpty,
              feed.user == nil, feed.password == nil, feed.query == nil, feed.fragment == nil,
              let key = info["SUPublicEDKey"] as? String,
              let bytes = Data(base64Encoded: key), bytes.count == 32,
              bytes.contains(where: { $0 != 0 }) else { return false }
        return true
    }
}

#if SKYDIVE_SPARKLE
import Sparkle
import SwiftUI

@MainActor
final class AppUpdates: NSObject, ObservableObject, SPUUpdaterDelegate {
    private var controller: SPUStandardUpdaterController?
    @Published private(set) var canCheck: Bool
    let configured: Bool

    init(diagnostic: Bool) {
        configured = UpdatePolicy.permitsChecks(info: Bundle.main.infoDictionary ?? [:], diagnostic: diagnostic)
        canCheck = configured
        super.init()
    }

    func check() {
        guard configured, canCheck else { return }
        // Even an eligible release waits for an explicit user action to start.
        if controller == nil {
            let new = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self,
                                                   userDriverDelegate: nil)
            controller = new
            new.updater.publisher(for: \.canCheckForUpdates)
                .receive(on: RunLoop.main)
                .assign(to: &$canCheck)
        }
        guard let controller, controller.updater.canCheckForUpdates else { return }
        controller.checkForUpdates(nil)
    }

    // Ignore any legacy feed override in user preferences.
    func feedURLString(for updater: SPUUpdater) -> String? {
        Bundle.main.infoDictionary?["SUFeedURL"] as? String
    }

    // Reject scheduled checks even if a previous installation left preferences.
    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        guard configured, updateCheck == .updates else { throw CocoaError(.userCancelled) }
    }
}

struct UpdateMenuItem: View {
    @ObservedObject var updates: AppUpdates

    var body: some View {
        Button("Check for Updates…") { updates.check() }
            .disabled(!updates.canCheck)
            .help(updates.configured ? "Contact the update server" : "Updates are not configured in this build.")
    }
}
#endif
