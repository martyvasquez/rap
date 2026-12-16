import AppKit
import Sparkle

/// Updates, through Sparkle, as in Toasty.
///
/// The feed is the newest GitHub release's `appcast.xml` (Info.plist:
/// `SUFeedURL`), which `scripts/release.sh --publish` writes and signs with
/// the "rap" EdDSA key in the login keychain. Rap checks hourly. An update
/// downloads quietly and installs when Rap quits, so nothing running is
/// interrupted; Rap ▸ Check for Updates… installs one right away.
///
/// Only the released app updates itself. Rap Debug is a separate app that a
/// release must never replace, so there the updater stays off unless a test
/// feed is named:
///
///     defaults write com.martyvasquez.rap.debug RapUpdateFeedURL http://localhost:8000/appcast.xml
final class Updater: NSObject, SPUUpdaterDelegate {
    static let shared = Updater()

    /// A feed to use instead of the released one (testing).
    nonisolated private static var feedOverride: String? {
        UserDefaults.standard.string(forKey: "RapUpdateFeedURL").flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Whether this copy of Rap updates itself (see above).
    static let isAvailable: Bool = {
        #if DEBUG
        return feedOverride != nil
        #else
        return true
        #endif
    }()

    private var controller: SPUStandardUpdaterController?

    /// Starts the hourly checks. Called once, at launch.
    func start() {
        guard Self.isAvailable, controller == nil else { return }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
    }

    @objc func checkForUpdates(_ sender: Any?) {
        controller?.checkForUpdates(sender)
    }

    nonisolated func feedURLString(for updater: SPUUpdater) -> String? {
        Self.feedOverride
    }
}

extension Updater: NSMenuItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        controller?.updater.canCheckForUpdates ?? false
    }
}
