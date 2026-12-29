import Foundation

/// The list of maps as the user should see it, the same rules as in the web app
/// (`apps/web/src/state/mapList.ts`).
public enum MapList {
    /// The list of the server with everything that is newer on this Mac, newest first.
    public static func merged(_ maps: [MapSummary], waiting: [WaitingMap]) -> [MapSummary] {
        guard !waiting.isEmpty else { return maps }
        let local = waiting.map { MapSummary($0.document) }
        let localIds = Set(local.map { $0.id })
        return sorted(maps.filter { !localIds.contains($0.id) } + local)
    }

    /// Takes over a version that has just arrived on the server.
    public static func updating(_ maps: [MapSummary], with saved: MindmapDocument) -> [MapSummary] {
        return sorted(maps.filter { $0.id != saved.id } + [MapSummary(saved)])
    }

    private static func sorted(_ maps: [MapSummary]) -> [MapSummary] {
        return maps.sorted { $0.updatedAt == $1.updatedAt ? $0.id < $1.id : $0.updatedAt > $1.updatedAt }
    }
}
