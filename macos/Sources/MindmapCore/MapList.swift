import Foundation

public struct MapSections: Equatable {
    /// "Schnellnotizen" first, then alphabetical.
    public let pinned: [MapSummary]
    /// Up to 5 most recently opened maps on this device that are not pinned. Only shown from 6 maps onwards.
    public let recent: [MapSummary]
    /// Every map, sorted alphabetically with numeric German comparison ("Kapitel 2" before "Kapitel 10").
    public let all: [MapSummary]

    public init(pinned: [MapSummary], recent: [MapSummary], all: [MapSummary]) {
        self.pinned = pinned
        self.recent = recent
        self.all = all
    }
}

public struct ClosedMapResult: Equatable {
    public let document: MindmapDocument
    /// True if the server could not be reached and a local read-only copy was used instead.
    public let isLastKnownCopy: Bool

    public init(document: MindmapDocument, isLastKnownCopy: Bool = false) {
        self.document = document
        self.isLastKnownCopy = isLastKnownCopy
    }
}

/// The list of maps as the user should see it, matching `apps/web/src/state/mapList.ts` (S3-06 & S6-09).
public enum MapList {
    public static let quickNotesId = "schnellnotizen"
    public static let quickNotesTitle = "Schnellnotizen"
    public static let minMapsForRecent = 6
    public static let maxRecentMaps = 5

    public static func isQuickNotes(id: String, title: String) -> Bool {
        id == quickNotesId || title.lowercased() == quickNotesTitle.lowercased()
    }

    public static func isQuickNotes(_ map: MapSummary) -> Bool {
        isQuickNotes(id: map.id, title: map.title)
    }

    /// A server can name one map twice, for instance if somebody has copied its folder. Only the first one counts then.
    public static func unique(_ maps: [MapSummary]) -> [MapSummary] {
        var seen: Set<String> = []
        return maps.filter { seen.insert($0.id).inserted }
    }

    /// Deterministic color from map ID: sum of Unicode scalar values modulo 8.
    /// Never uses Swift's `hashValue` (which is randomized per process launch).
    public static func stableColor(forMapId id: String) -> NodeColorId {
        let sum = id.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
        let all = NodeColorId.allCases
        return all[abs(sum) % all.count]
    }

    /// The list of the server with everything that is newer on this Mac, newest first.
    /// Preserves `pinned` status from the server list.
    public static func merged(_ maps: [MapSummary], waiting: [WaitingMap]) -> [MapSummary] {
        guard !waiting.isEmpty else { return maps }
        let pinnedIds = Set(maps.filter { $0.pinned }.map { $0.id })
        let local = waiting.map { MapSummary($0.document, pinned: pinnedIds.contains($0.document.id)) }
        let localIds = Set(local.map { $0.id })
        return sortedByUpdated(maps.filter { !localIds.contains($0.id) } + local)
    }

    /// Whether the server has exactly this version, according to its list. Then there is no need to load the map.
    /// A lower revision is a different version, too: somebody may have restored the data of the server. And a map that was
    /// deleted and created again can have the same id and revision, but not the same time.
    public static func isCurrent(mapId: String, version: SavedVersion, in maps: [MapSummary]) -> Bool {
        maps.contains { $0.id == mapId && $0.revision == version.revision && $0.updatedAt == version.updatedAt }
    }

    /// Loads a map that is not open on screen: unsent local changes first, otherwise a local read-only copy only if the
    /// fresh server list matches its revision and `updatedAt`, otherwise from the server.
    /// When `allowStaleCopy` is true (duplicate or export) and the server is unreachable, falls back to the local copy
    /// with `isLastKnownCopy == true` (immediately if `isServerKnownDown` is already true).
    public static func loadClosedMap(
        id: String,
        allowStaleCopy: Bool,
        isServerKnownDown: Bool,
        serverMaps: [MapSummary],
        unsent: @escaping (String) -> MindmapDocument?,
        loadCopy: @escaping (String, @escaping (MindmapDocument?) -> Void) -> Void,
        saveCopy: @escaping (EncodedMap) -> Void,
        loadFromServer: @escaping (String, @escaping (Result<EncodedMap, MindmapAPIError>) -> Void) -> Void,
        completion: @escaping (Result<ClosedMapResult, MindmapAPIError>) -> Void
    ) {
        if let local = unsent(id) {
            return completion(.success(ClosedMapResult(document: local, isLastKnownCopy: false)))
        }
        loadCopy(id) { copy in
            if let local = unsent(id) {
                return completion(.success(ClosedMapResult(document: local, isLastKnownCopy: false)))
            }
            if let copy = copy {
                if !isServerKnownDown, isCurrent(mapId: id, version: SavedVersion(copy), in: serverMaps) {
                    return completion(.success(ClosedMapResult(document: copy, isLastKnownCopy: false)))
                }
                if isServerKnownDown, allowStaleCopy {
                    return completion(.success(ClosedMapResult(document: copy, isLastKnownCopy: true)))
                }
            }
            loadFromServer(id) { result in
                if let local = unsent(id) {
                    return completion(.success(ClosedMapResult(document: local, isLastKnownCopy: false)))
                }
                switch result {
                case .success(let serverMap):
                    saveCopy(serverMap)
                    completion(.success(ClosedMapResult(document: serverMap.document, isLastKnownCopy: false)))
                case .failure(let error):
                    if allowStaleCopy, MapSaver.problem(of: error) != .deleted, let copy = copy {
                        completion(.success(ClosedMapResult(document: copy, isLastKnownCopy: true)))
                    } else {
                        completion(.failure(error))
                    }
                }
            }
        }
    }

    /// Takes over a version that has just arrived on the server, preserving its `pinned` flag.
    public static func updating(_ maps: [MapSummary], with saved: MindmapDocument) -> [MapSummary] {
        let wasPinned = maps.first(where: { $0.id == saved.id })?.pinned ?? false
        return sortedByUpdated(maps.filter { $0.id != saved.id } + [MapSummary(saved, pinned: wasPinned)])
    }

    /// Builds "Angepinnt", "Zuletzt" and "Alle" sections (DESIGN.md §5.1, §6.1).
    /// Nothing in them depends on when a map was last edited, so lists never jump while working.
    public static func sections(maps: [MapSummary], openedIds: [String]) -> MapSections {
        let all = maps.sorted(by: alphabetical)
        let isPinned: (MapSummary) -> Bool = { $0.pinned || isQuickNotes($0) }
        let byId = Dictionary(maps.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        let pinned = all.filter(isPinned).sorted { a, b in
            let aq = isQuickNotes(a)
            let bq = isQuickNotes(b)
            if aq != bq { return aq }
            return alphabetical(a, b)
        }

        let recent: [MapSummary]
        if maps.count < minMapsForRecent {
            recent = []
        } else {
            var seen: Set<String> = []
            var list: [MapSummary] = []
            for id in openedIds {
                guard !seen.contains(id), let m = byId[id], !isPinned(m) else { continue }
                seen.insert(id)
                list.append(m)
                if list.count >= maxRecentMaps { break }
            }
            recent = list
        }

        return MapSections(pinned: pinned, recent: recent, all: all)
    }

    /// Maps whose title contains `query`: first those that begin with it, then with a word that does.
    public static func mapsByTitle(_ maps: [MapSummary], query: String) -> [MapSummary] {
        let wanted = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(with: germanLocale)
        guard !wanted.isEmpty else { return [] }
        // The rank of each map is needed for many comparisons, so it is worked out once
        let ranked = maps.compactMap { map -> (map: MapSummary, rank: Int)? in
            let title = map.title.lowercased(with: germanLocale)
            guard title.contains(wanted) else { return nil }
            if title.hasPrefix(wanted) { return (map, 0) }
            let words = title.components(separatedBy: CharacterSet.alphanumerics.inverted)
            return (map, words.contains { $0.hasPrefix(wanted) } ? 1 : 2)
        }
        return ranked
            .sorted { $0.rank == $1.rank ? alphabetical($0.map, $1.map) : $0.rank < $1.rank }
            .map { $0.map }
    }

    private static let germanLocale = MindmapIdentifiers.germanLocale

    public static func alphabetical(_ a: MapSummary, _ b: MapSummary) -> Bool {
        let cmp = a.title.compare(b.title, options: [.caseInsensitive, .diacriticInsensitive, .numeric], locale: germanLocale)
        if cmp != .orderedSame { return cmp == .orderedAscending }
        return a.id < b.id
    }

    private static func sortedByUpdated(_ maps: [MapSummary]) -> [MapSummary] {
        return maps.sorted { $0.updatedAt == $1.updatedAt ? $0.id < $1.id : $0.updatedAt > $1.updatedAt }
    }
}
