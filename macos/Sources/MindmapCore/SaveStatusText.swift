import Foundation

/// Texts of DESIGN.md §8.1, the same as in the web app (`apps/web/src/state/saveStatusText.ts`).
extension MapSaveStatus {
    public var label: String {
        switch self {
        case .saved: return "Gespeichert"
        case .saving: return "Speichert…"
        case .disconnected: return "Offline"
        case .offline: return "Offline gespeichert"
        case .retrying: return "Server-Fehler"
        case .unsecured: return "Nicht gesichert"
        case .failed: return "Nicht gespeichert"
        case .deleted: return "Gelöscht"
        case .conflict: return "Konflikt"
        }
    }

    /// One sentence for the tooltip. `error` is the reason of the last failed attempt.
    public func hint(savedAt: Date?, error: MindmapAPIError? = nil) -> String {
        switch self {
        case .saved:
            guard let savedAt = savedAt else { return "Alle Änderungen gespeichert" }
            return "Zuletzt gespeichert um \(MindmapIdentifiers.formatGermanTime(savedAt))"
        case .saving:
            return "Änderungen werden gespeichert"
        case .disconnected:
            return "\(Self.reason(error) ?? "Server nicht erreichbar.") Du siehst den zuletzt geladenen Stand."
        case .offline:
            return "Auf diesem Gerät gesichert. Wird übertragen, sobald du online bist."
        case .retrying:
            return "\(Self.reason(error) ?? "Server-Fehler, neuer Versuch läuft.") Auf diesem Gerät gesichert."
        case .unsecured:
            return "Nicht gesichert. Speicher voll."
        case .failed:
            return "Der Server nimmt deine Änderungen nicht an."
        case .deleted:
            return "Diese Mindmap wurde gelöscht."
        case .conflict:
            return "Diese Mindmap wurde woanders geändert."
        }
    }

    /// Only for causes that waiting does not solve.
    private static func reason(_ error: MindmapAPIError?) -> String? {
        switch error {
        case .tlsCertificate?: return MindmapAPIError.untrustedCertificate
        case .insecureHTTP?, .authRequired?: return error?.userText("")
        default: return nil
        }
    }
}
