import AppKit
import Sparkle

/// Sucht auf GitHub nach neuen Versionen und ersetzt diese App damit. Sparkle erledigt die Arbeit und zeigt eigene
/// Fenster; wo es sucht und welchem Schlüssel es traut, steht in der Info.plist (siehe scripts/package_app.sh).
final class AppUpdater: NSObject {
    static let shared = AppUpdater()
    static let didChange = Notification.Name("de.cvl.mindmap-mac.updaterDidChange")

    /// Es gibt keinen, wenn die App ohne ihr Bundle läuft (Tests, Demo-Bilder) oder der Schlüssel fehlt.
    private var controller: SPUStandardUpdaterController?

    var isAvailable: Bool { controller != nil }
    var lastCheck: Date? { controller?.updater.lastUpdateCheckDate }

    var checksByItself: Bool {
        get { controller?.updater.automaticallyChecksForUpdates ?? false }
        set {
            controller?.updater.automaticallyChecksForUpdates = newValue
            tellChange()
        }
    }

    var installsByItself: Bool {
        get { controller?.updater.automaticallyDownloadsUpdates ?? false }
        set {
            controller?.updater.automaticallyDownloadsUpdates = newValue
            tellChange()
        }
    }

    func start() {
        guard controller == nil, Self.hasFeedAndKey else { return }
        let new = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
        do {
            try new.updater.start()
            controller = new
        } catch {
            NSLog("Updates sind nicht verfügbar: %@", error.localizedDescription)
        }
        tellChange()
    }

    /// Bringt auch ein Fenster zu einem Update wieder nach vorn.
    func check() { controller?.updater.checkForUpdates() }

    /// Ohne gültigen öffentlichen Schlüssel (32 Byte, Base64) könnte Sparkle nichts prüfen; solange in
    /// scripts/package_app.sh noch der Platzhalter steht, bleiben Updates aus.
    private static var hasFeedAndKey: Bool {
        guard Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil,
              let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
              Data(base64Encoded: key)?.count == 32 else { return false }
        return true
    }

    private func tellChange() { NotificationCenter.default.post(name: Self.didChange, object: self) }
}

extension AppUpdater: SPUUpdaterDelegate {
    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        tellChange()
    }
}
