import Foundation

/// Normalizes and validates server URLs entered in Settings (S6-04).
public enum ServerURLNormalizer {
    public enum ValidationError: Error, Equatable {
        case empty
        case invalidScheme
        case invalidHost

        public var germanMessage: String {
            switch self {
            case .empty:
                return "Bitte gib eine Server-Adresse ein (z. B. https://mindmap.example)."
            case .invalidScheme:
                return "Nur http:// oder https:// wird unterstützt."
            case .invalidHost:
                return "Ungültige Server-Adresse. Beispiel: https://mindmap.example"
            }
        }
    }

    /// Trims whitespace and trailing slashes, prepends `https://` when the scheme is missing,
    /// and rejects obviously invalid inputs like `"abc"` or spaces inside the address.
    public static func normalize(_ raw: String) -> Result<String, ValidationError> {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(.empty) }
        guard !trimmed.contains(where: { $0.isWhitespace }) else { return .failure(.invalidHost) }

        // Strip browser fragments (#/map/...) and query parameters (?...) copied from the address bar (F6-12).
        if let hash = trimmed.firstIndex(of: "#") { trimmed = String(trimmed[..<hash]) }
        if let query = trimmed.firstIndex(of: "?") { trimmed = String(trimmed[..<query]) }

        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard !trimmed.isEmpty else { return .failure(.empty) }

        let hadScheme = trimmed.contains("://")
        let candidate = hadScheme ? trimmed : "https://\(trimmed)"

        guard var components = URLComponents(string: candidate),
              let scheme = components.scheme?.lowercased() else {
            return .failure(.invalidHost)
        }
        guard scheme == "https" || scheme == "http" else {
            return .failure(.invalidScheme)
        }
        guard let host = components.host, !host.isEmpty else {
            return .failure(.invalidHost)
        }

        // Reject bare single-label words like "abc" unless it is localhost or has an explicit port/dot/IPv6.
        let lowerHost = host.lowercased()
        let hasDot = lowerHost.contains(".")
        let hasColon = lowerHost.contains(":")
        let isLocalhost = lowerHost == "localhost"
        let hasPort = components.port != nil
        if !hasDot && !isLocalhost && !hasColon && !hasPort {
            return .failure(.invalidHost)
        }
        if host.hasPrefix(".") || host.hasSuffix(".") || host.contains("..") {
            return .failure(.invalidHost)
        }

        // Strip a trailing `/api` path segment if copied from an API URL (F6-12).
        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        if path.lowercased().hasSuffix("/api") {
            path = String(path.dropLast(4))
            while path.hasSuffix("/") { path.removeLast() }
            components.path = path
        }
        components.query = nil
        components.fragment = nil

        var normalized = components.string ?? candidate
        while normalized.hasSuffix("/") {
            normalized.removeLast()
        }
        return .success(normalized)
    }
}
