import Foundation
import Sparkle

/// Thin wrapper around Sparkle's SPUStandardUpdaterController.
/// Provides a shared instance for menu items and Settings UI.
///
/// Updates are off unless the bundle's Info.plist names a feed (`SUFeedURL`). This fork
/// ships without one so it never offers or installs upstream releases. To turn updates
/// on, add `SUFeedURL` (a feed you control) and `SUPublicEDKey` (the EdDSA public key
/// that signs it) to `MaQuake/Resources/Info.plist`.
@MainActor
final class SparkleUpdater: ObservableObject {
    /// The updater, or nil when no feed is configured. Creating it starts Sparkle.
    static let shared: SparkleUpdater? = isConfigured(Bundle.main.infoDictionary) ? SparkleUpdater() : nil

    /// True when `info` names a non-empty `SUFeedURL`.
    nonisolated static func isConfigured(_ info: [String: Any]?) -> Bool {
        guard let feed = info?["SUFeedURL"] as? String else { return false }
        return !feed.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private let controller: SPUStandardUpdaterController

    @Published var canCheckForUpdates = false

    private init() {
        controller = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )
        // Observe canCheckForUpdates from SPUUpdater
        controller.updater.publisher(for: \.canCheckForUpdates)
            .assign(to: &$canCheckForUpdates)
    }

    var automaticallyChecksForUpdates: Bool {
        get { controller.updater.automaticallyChecksForUpdates }
        set { controller.updater.automaticallyChecksForUpdates = newValue }
    }

    func checkForUpdates() {
        controller.checkForUpdates(nil)
    }
}
