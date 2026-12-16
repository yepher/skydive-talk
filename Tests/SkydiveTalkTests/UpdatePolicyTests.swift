import Foundation
import Testing
@testable import SkydiveTalk

// Only exercise the gate with synthetic bytes. Never pass the fixture to Sparkle.
private func releaseInfo() -> [String: Any] {
    [
        "CFBundleIdentifier": "com.yepher.SkydiveTalk",
        "SUFeedURL": "https://updates.example.invalid/skydive.xml",
        "SUPublicEDKey": Data(repeating: 0x41, count: 32).base64EncodedString(),
        "SUEnableAutomaticChecks": false,
        "SUAutomaticallyUpdate": false,
        "SUAllowsAutomaticUpdates": false,
        "SUAllowsPackageUpdates": false,
        "SUVerifyUpdateBeforeExtraction": true,
        "SURequireSignedFeed": true,
        "SURequireFeedBundleIdentifier": true,
        "SUSignedFeedFailureExpirationInterval": 0
    ]
}

@Test func updateChecksRequireCompleteConfigurationAndNormalLaunch() {
    let info = releaseInfo()
    #expect(UpdatePolicy.permitsChecks(info: info, diagnostic: false))
    #expect(!UpdatePolicy.permitsChecks(info: info, diagnostic: true))
    #expect(!UpdatePolicy.permitsChecks(info: [:], diagnostic: false))
    for name in info.keys {
        var incomplete = info
        incomplete.removeValue(forKey: name)
        #expect(!UpdatePolicy.permitsChecks(info: incomplete, diagnostic: false))
    }
}

@Test(arguments: [
    "http://updates.example.invalid/feed", "file:///tmp/feed", "https:///missing-host",
    "https://user@updates.example.invalid/feed", "https://updates.example.invalid/feed?param=value",
    "https://updates.example.invalid/feed#fragment", "malformed"
])
func rejectsUnsafeUpdateAddress(_ address: String) {
    var info = releaseInfo()
    info["SUFeedURL"] = address
    #expect(!UpdatePolicy.permitsChecks(info: info, diagnostic: false))
}

@Test func rejectsBadKeyAndWeakUpdateSettings() {
    let invalid: [String: Any] = [
        "SUPublicEDKey": "bad data",
        "SURequireSignedFeed": false, "SURequireFeedBundleIdentifier": false,
        "SUAllowsPackageUpdates": true, "SUVerifyUpdateBeforeExtraction": false,
        "SUSignedFeedFailureExpirationInterval": 60, "SUAllowsAutomaticUpdates": true,
        "SUEnableAutomaticChecks": true, "SUAutomaticallyUpdate": true,
        "CFBundleIdentifier": "invalid.example"
    ]
    for (name, value) in invalid {
        var info = releaseInfo()
        info[name] = value
        #expect(!UpdatePolicy.permitsChecks(info: info, diagnostic: false))
    }
    for invalidData in [Data(count: 32), Data(repeating: 1, count: 31)] {
        var info = releaseInfo()
        info["SUPublicEDKey"] = invalidData.base64EncodedString()
        #expect(!UpdatePolicy.permitsChecks(info: info, diagnostic: false))
    }
}

@Test func githubReleasesUsesOnlyTheCanonicalFeed() {
    var info = releaseInfo()
    let feed = "https://github.com/yepher/skydive-talk/releases/latest/download/appcast.xml"
    #expect(UpdatePolicy.githubFeed == feed)
    info["SUFeedURL"] = feed
    #expect(UpdatePolicy.permitsChecks(info: info, diagnostic: false))
    #expect(!UpdatePolicy.permitsChecks(info: info, diagnostic: true))
    for bad in [feed + "?q=1", feed + "#fragment", feed + "/", feed.replacingOccurrences(of: "yepher", with: "other"),
                feed.replacingOccurrences(of: "github.com", with: "user@github.com"),
                feed.replacingOccurrences(of: "github.com", with: "api.github.com"),
                feed.replacingOccurrences(of: "latest/download", with: "download/v0.1.0")] {
        info["SUFeedURL"] = bad
        #expect(!UpdatePolicy.permitsChecks(info: info, diagnostic: false))
    }
}

#if SKYDIVE_SPARKLE
import Sparkle

@Test func schedulingRequiresAnEnabledPreferenceAndAConfiguredRelease() {
    for scheduled in [false, true] {
        #expect(UpdatePolicy.allows(.updates, configured: true, scheduled: scheduled))
        #expect(UpdatePolicy.allows(.updatesInBackground, configured: true, scheduled: scheduled) == scheduled)
        #expect(!UpdatePolicy.allows(.updates, configured: false, scheduled: scheduled))
        #expect(!UpdatePolicy.allows(.updatesInBackground, configured: false, scheduled: scheduled))
    }
}

@MainActor @Test func linkedUpdaterStaysInactiveWithoutReleaseMetadata() {
    for diagnostic in [false, true] {
        let updates = AppUpdates(diagnostic: diagnostic)
        #expect(!updates.configured)
        #expect(!updates.canCheck)
        #expect(!updates.offersAutomaticChecks)
        #expect(!updates.automaticChecks)
        #expect(updates.responds(to: #selector(SPUUpdaterDelegate.updater(_:mayPerform:))))
        #expect(updates.responds(to: #selector(SPUUpdaterDelegate.feedURLString(for:))))
    }
}
#endif
