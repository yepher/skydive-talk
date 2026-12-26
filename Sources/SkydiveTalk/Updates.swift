import Foundation

/// No addresses, keys or overrides are read from defaults or the clipboard.
/// Only distribution builds with a complete bundle configuration qualify.
enum UpdatePolicy {
    static let githubFeed = "https://github.com/yepher/skydive-talk/releases/latest/download/appcast.xml"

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
        let domain = host.lowercased()
        if domain == "github.com" || domain.hasSuffix(".github.com") {
            return raw == githubFeed
        }
        return true
    }
}

#if SKYDIVE_SPARKLE
import Sparkle
import SwiftUI

extension UpdatePolicy {
    static func allows(_ check: SPUUpdateCheck, configured: Bool, scheduled: Bool) -> Bool {
        configured && (check == .updates || (check == .updatesInBackground && scheduled))
    }
}

@MainActor
final class AppUpdates: NSObject, ObservableObject, SPUUpdaterDelegate {
    private var controller: SPUStandardUpdaterController?
    @Published private(set) var canCheck: Bool
    @Published private(set) var automaticChecks = false
    let configured: Bool
    let offersAutomaticChecks: Bool

    init(diagnostic: Bool) {
        let info = Bundle.main.infoDictionary ?? [:]
        configured = UpdatePolicy.permitsChecks(info: info, diagnostic: diagnostic)
        offersAutomaticChecks = configured && info["SUFeedURL"] as? String == UpdatePolicy.githubFeed
        canCheck = configured
        super.init()
        // Sparkle owns the schedule and restores the user's preference.
        if offersAutomaticChecks { start() }
    }

    private func start() {
        guard configured, controller == nil else { return }
        let new = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self,
                                               userDriverDelegate: nil)
        controller = new
        new.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: RunLoop.main)
            .assign(to: &$canCheck)
        new.updater.publisher(for: \.automaticallyChecksForUpdates)
            .receive(on: RunLoop.main)
            .assign(to: &$automaticChecks)
    }

    func setAutomaticChecks(_ enabled: Bool) {
        guard offersAutomaticChecks else { return }
        controller?.updater.automaticallyChecksForUpdates = enabled
    }

    func check() {
        guard configured, canCheck else { return }
        start()
        guard let controller, controller.updater.canCheckForUpdates else { return }
        controller.checkForUpdates(nil)
    }

    // Ignore any legacy feed override in user preferences.
    func feedURLString(for updater: SPUUpdater) -> String? {
        Bundle.main.infoDictionary?["SUFeedURL"] as? String
    }

    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        guard UpdatePolicy.allows(updateCheck, configured: configured,
                                  scheduled: offersAutomaticChecks && updater.automaticallyChecksForUpdates)
        else { throw CocoaError(.userCancelled) }
    }
}

struct UpdateMenuItem: View {
    @ObservedObject var updates: AppUpdates

    var body: some View {
        Button("Check for Updates…") { updates.check() }
            .disabled(!updates.canCheck)
            .help(updates.configured ? "Contact the update server" : "Updates are not configured in this build.")
        if updates.offersAutomaticChecks {
            Toggle("Automatically Check for Updates",
                   isOn: Binding(get: { updates.automaticChecks }, set: { updates.setAutomaticChecks($0) }))
                .help("Let Sparkle check GitHub periodically. You choose whether to install.")
        }
    }
}
#endif
