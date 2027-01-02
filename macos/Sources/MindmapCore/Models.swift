import Foundation

public let mindmapFormatVersion: Int = 1

/// Branch and node color identifiers matching FORMAT.md and DESIGN.md section 3.
public enum NodeColorId: String, Codable, CaseIterable, Hashable {
    case blue
    case teal
    case green
    case amber
    case orange
    case red
    case purple
    case slate

    /// German display name shown in tooltips, menus and accessibility labels.
    public var displayName: String {
        switch self {
        case .blue: return "Blau"
        case .teal: return "Petrol"
        case .green: return "Grün"
        case .amber: return "Ocker"
        case .orange: return "Kupfer"
        case .red: return "Ziegel"
        case .purple: return "Violett"
        case .slate: return "Schiefer"
        }
    }

    /// The color for a new main branch: the one that the fewest others have, in the order of the palette.
    /// Same as `pickNextBranchColor` of the web core.
    public static func nextBranchColor(usedColors: [NodeColorId]) -> NodeColorId {
        let counts = Dictionary(usedColors.map { ($0, 1) }, uniquingKeysWith: +)
        return NodeColorId.allCases.reduce(.blue) { best, color in
            counts[color, default: 0] < counts[best, default: 0] ? color : best
        }
    }
}

public enum LayoutDirection: String, Codable, Equatable {
    case balanced
    case right
}

public enum NodeSide: String, Codable, Equatable {
    case left
    case right
    case center
}

public enum NavigationDirection: Equatable {
    case up
    case down
    case left
    case right
}

public struct NodeTask: Codable, Equatable {
    public var checked: Bool

    public init(checked: Bool = false) {
        self.checked = checked
    }
}

public struct CanvasPoint: Codable, Equatable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public static let zero = CanvasPoint(x: 0, y: 0)
}

public struct CanvasSize: Codable, Equatable {
    public var width: Double
    public var height: Double

    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }
}

public struct CanvasRect: Equatable {
    public var left: Double
    public var top: Double
    public var right: Double
    public var bottom: Double

    public init(left: Double, top: Double, right: Double, bottom: Double) {
        self.left = left
        self.top = top
        self.right = right
        self.bottom = bottom
    }

    public var width: Double { max(0, right - left) }
    public var height: Double { max(0, bottom - top) }
    public var midX: Double { (left + right) / 2 }
    public var midY: Double { (top + bottom) / 2 }

    public func intersects(_ other: CanvasRect, tolerance: Double = 0) -> Bool {
        return left + tolerance < other.right
            && right - tolerance > other.left
            && top + tolerance < other.bottom
            && bottom - tolerance > other.top
    }
}

public enum AttachmentType: String, Codable, Equatable {
    case image
    case sketch
}

public struct NodeAttachment: Codable, Equatable {
    public var id: String
    public var type: AttachmentType
    public var filename: String
    public var mimeType: String
    public var width: Double?
    public var height: Double?
    public var alt: String?
    public var createdAt: String

    public init(
        id: String,
        type: AttachmentType,
        filename: String,
        mimeType: String,
        width: Double? = nil,
        height: Double? = nil,
        alt: String? = nil,
        createdAt: String
    ) {
        self.id = id
        self.type = type
        self.filename = filename
        self.mimeType = mimeType
        self.width = width
        self.height = height
        self.alt = alt
        self.createdAt = createdAt
    }
}

public struct PaperlessLink: Codable, Equatable {
    public var documentId: Int
    public var title: String
    public var correspondent: String?
    public var documentType: String?

    public init(
        documentId: Int,
        title: String,
        correspondent: String? = nil,
        documentType: String? = nil
    ) {
        self.documentId = documentId
        self.title = title
        self.correspondent = correspondent
        self.documentType = documentType
    }
}

public struct MindmapNode: Codable, Equatable {
    public var id: String
    public var parentId: String?
    public var childIds: [String]
    public var text: String
    public var color: NodeColorId?
    public var collapsed: Bool
    public var side: NodeSide?
    public var task: NodeTask?
    public var position: CanvasPoint
    public var manualPosition: Bool?
    public var size: CanvasSize
    public var attachments: [NodeAttachment]
    public var paperlessLinks: [PaperlessLink]
    public var note: String?
    public var createdAt: String
    public var updatedAt: String

    public init(
        id: String,
        parentId: String?,
        childIds: [String] = [],
        text: String,
        color: NodeColorId? = nil,
        collapsed: Bool = false,
        side: NodeSide? = nil,
        task: NodeTask? = nil,
        position: CanvasPoint = .zero,
        manualPosition: Bool? = nil,
        size: CanvasSize = CanvasSize(width: 140, height: 42),
        attachments: [NodeAttachment] = [],
        paperlessLinks: [PaperlessLink] = [],
        note: String? = nil,
        createdAt: String,
        updatedAt: String
    ) {
        self.id = id
        self.parentId = parentId
        self.childIds = childIds
        self.text = text
        self.color = color
        self.collapsed = collapsed
        self.side = side
        self.task = task
        self.position = position
        self.manualPosition = manualPosition
        self.size = size
        self.attachments = attachments
        self.paperlessLinks = paperlessLinks
        self.note = note
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, parentId, childIds, text, color, collapsed, side, task
        case position, manualPosition, size, attachments, paperlessLinks, note, createdAt, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        parentId = try c.decodeIfPresent(String.self, forKey: .parentId)
        childIds = try c.decode([String].self, forKey: .childIds)
        text = try c.decode(String.self, forKey: .text)
        color = try c.decodeIfPresent(NodeColorId.self, forKey: .color)
        collapsed = try c.decode(Bool.self, forKey: .collapsed)
        side = try c.decodeIfPresent(NodeSide.self, forKey: .side)
        task = try c.decodeIfPresent(NodeTask.self, forKey: .task)
        position = try c.decode(CanvasPoint.self, forKey: .position)
        manualPosition = try c.decodeIfPresent(Bool.self, forKey: .manualPosition)
        size = try c.decode(CanvasSize.self, forKey: .size)
        attachments = try c.decodeIfPresent([NodeAttachment].self, forKey: .attachments) ?? []
        paperlessLinks = try c.decodeIfPresent([PaperlessLink].self, forKey: .paperlessLinks) ?? []
        note = try c.decodeIfPresent(String.self, forKey: .note)
        createdAt = try c.decode(String.self, forKey: .createdAt)
        updatedAt = try c.decode(String.self, forKey: .updatedAt)
    }

    /// Encodes `parentId`, `color` and `task` explicitly as JSON `null` when `nil` to satisfy map.json v1 validation.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(parentId, forKey: .parentId)
        try c.encode(childIds, forKey: .childIds)
        try c.encode(text, forKey: .text)
        try c.encode(color, forKey: .color)
        try c.encode(collapsed, forKey: .collapsed)
        try c.encodeIfPresent(side, forKey: .side)
        try c.encode(task, forKey: .task)
        try c.encode(position, forKey: .position)
        if manualPosition == true {
            try c.encode(true, forKey: .manualPosition)
        }
        try c.encode(size, forKey: .size)
        try c.encode(attachments, forKey: .attachments)
        try c.encode(paperlessLinks, forKey: .paperlessLinks)
        try c.encodeIfPresent(note, forKey: .note)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(updatedAt, forKey: .updatedAt)
    }
}

public struct CrossLink: Codable, Equatable {
    public var id: String
    public var fromId: String
    public var toId: String
    public var label: String
    public var color: NodeColorId?

    public init(id: String, fromId: String, toId: String, label: String = "", color: NodeColorId? = nil) {
        self.id = id
        self.fromId = fromId
        self.toId = toId
        self.label = label
        self.color = color
    }

    private enum CodingKeys: String, CodingKey {
        case id, fromId, toId, label, color
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        fromId = try c.decode(String.self, forKey: .fromId)
        toId = try c.decode(String.self, forKey: .toId)
        label = try c.decode(String.self, forKey: .label)
        color = try c.decodeIfPresent(NodeColorId.self, forKey: .color)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(fromId, forKey: .fromId)
        try c.encode(toId, forKey: .toId)
        try c.encode(label, forKey: .label)
        try c.encode(color, forKey: .color)
    }
}

public struct LayoutSettings: Codable, Equatable {
    public var direction: LayoutDirection
    public var horizontalGap: Double
    public var verticalGap: Double

    public init(direction: LayoutDirection = .balanced, horizontalGap: Double = 72, verticalGap: Double = 20) {
        self.direction = direction
        self.horizontalGap = horizontalGap
        self.verticalGap = verticalGap
    }

    public static let `default` = LayoutSettings(direction: .balanced, horizontalGap: 72, verticalGap: 20)
}

public struct MindmapDocument: Codable, Equatable {
    public var formatVersion: Int
    public var id: String
    public var title: String
    public var createdAt: String
    public var updatedAt: String
    public var revision: Int
    public var rootId: String
    public var layout: LayoutSettings
    public var nodes: [String: MindmapNode]
    public var crossLinks: [CrossLink]

    public init(
        formatVersion: Int = mindmapFormatVersion,
        id: String,
        title: String,
        createdAt: String,
        updatedAt: String,
        revision: Int = 1,
        rootId: String,
        layout: LayoutSettings = .default,
        nodes: [String: MindmapNode],
        crossLinks: [CrossLink] = []
    ) {
        self.formatVersion = formatVersion
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.revision = revision
        self.rootId = rootId
        self.layout = layout
        self.nodes = nodes
        self.crossLinks = crossLinks
    }
}

public struct TaskProgress: Equatable {
    public let done: Int
    public let total: Int

    public init(done: Int, total: Int) {
        self.done = done
        self.total = total
    }

    public var isAllDone: Bool { total > 0 && done == total }
    public var label: String { "\(done)/\(total)" }
}

// MARK: - API Summary & Trash DTOs

public struct HealthResponse: Codable, Equatable {
    public let status: String
    public let formatVersion: Int

    public init(status: String, formatVersion: Int) {
        self.status = status
        self.formatVersion = formatVersion
    }
}

public struct MapSummary: Codable, Equatable {
    public let id: String
    public let title: String
    public let createdAt: String
    public let updatedAt: String
    public let revision: Int
    public let nodeCount: Int
    public var pinned: Bool
    public let branchColors: [NodeColorId]
    public let taskDone: Int
    public let taskTotal: Int

    public init(
        id: String,
        title: String,
        createdAt: String,
        updatedAt: String,
        revision: Int,
        nodeCount: Int,
        pinned: Bool = false,
        branchColors: [NodeColorId] = [],
        taskDone: Int = 0,
        taskTotal: Int = 0
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.revision = revision
        self.nodeCount = nodeCount
        self.pinned = pinned
        self.branchColors = branchColors
        self.taskDone = taskDone
        self.taskTotal = taskTotal
    }

    public init(_ document: MindmapDocument, pinned: Bool = false) {
        var colors: [NodeColorId] = []
        if let root = document.nodes[document.rootId] {
            for cid in root.childIds {
                guard let child = document.nodes[cid] else { continue }
                if let c = child.color ?? root.color, !colors.contains(c) {
                    colors.append(c)
                    if colors.count >= 3 { break }
                }
            }
        }
        var done = 0
        var total = 0
        for node in document.nodes.values {
            if let task = node.task {
                total += 1
                if task.checked { done += 1 }
            }
        }
        self.init(
            id: document.id,
            title: document.title,
            createdAt: document.createdAt,
            updatedAt: document.updatedAt,
            revision: document.revision,
            nodeCount: document.nodes.count,
            pinned: pinned,
            branchColors: colors,
            taskDone: done,
            taskTotal: total
        )
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, createdAt, updatedAt, revision, nodeCount, pinned, branchColors, taskDone, taskTotal
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        createdAt = try c.decode(String.self, forKey: .createdAt)
        updatedAt = try c.decode(String.self, forKey: .updatedAt)
        revision = try c.decode(Int.self, forKey: .revision)
        nodeCount = try c.decode(Int.self, forKey: .nodeCount)
        pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        branchColors = try c.decodeIfPresent([NodeColorId].self, forKey: .branchColors) ?? []
        taskDone = try c.decodeIfPresent(Int.self, forKey: .taskDone) ?? 0
        taskTotal = try c.decodeIfPresent(Int.self, forKey: .taskTotal) ?? 0
    }

    /// First main branch color from `GET /api/maps`, or deterministic color derived from the map ID
    /// (sum of Unicode scalar values mod 8 — never `hashValue` which changes per launch).
    public var dotColor: NodeColorId {
        if let first = branchColors.first {
            return first
        }
        return MapList.stableColor(forMapId: id)
    }
}

public struct TrashItem: Codable, Equatable {
    public let id: String
    public let originalId: String
    public let title: String
    public let deletedAt: String
    public let revision: Int
    public let nodeCount: Int

    public init(id: String, originalId: String, title: String, deletedAt: String, revision: Int, nodeCount: Int) {
        self.id = id
        self.originalId = originalId
        self.title = title
        self.deletedAt = deletedAt
        self.revision = revision
        self.nodeCount = nodeCount
    }
}

public struct RestoreTrashResult: Codable, Equatable {
    public let map: MindmapDocument
    public let restoredFrom: String
    public let renamed: Bool

    public init(map: MindmapDocument, restoredFrom: String, renamed: Bool) {
        self.map = map
        self.restoredFrom = restoredFrom
        self.renamed = renamed
    }
}

public struct HistoryChanges: Codable, Equatable {
    public let removed: Int
    public let added: Int
    public let changed: Int

    public init(removed: Int, added: Int, changed: Int) {
        self.removed = removed
        self.added = added
        self.changed = changed
    }
}

public struct HistoryVersionInfo: Codable, Equatable {
    public let versionId: String
    public let revision: Int
    public let savedAt: String
    public let title: String
    public let nodeCount: Int
    public let changesAfter: HistoryChanges?

    public init(
        versionId: String,
        revision: Int,
        savedAt: String,
        title: String,
        nodeCount: Int,
        changesAfter: HistoryChanges? = nil
    ) {
        self.versionId = versionId
        self.revision = revision
        self.savedAt = savedAt
        self.title = title
        self.nodeCount = nodeCount
        self.changesAfter = changesAfter
    }
}

public struct AssetUploadResult: Codable, Equatable {
    public let attachment: NodeAttachment
    public let url: String

    public init(attachment: NodeAttachment, url: String) {
        self.attachment = attachment
        self.url = url
    }
}

public struct PaperlessStatusResponse: Codable, Equatable {
    public let configured: Bool
    public let reachable: Bool
    public let baseUrl: String
    public let error: String?

    public init(configured: Bool, reachable: Bool, baseUrl: String, error: String? = nil) {
        self.configured = configured
        self.reachable = reachable
        self.baseUrl = baseUrl
        self.error = error
    }
}

public struct PaperlessSearchItem: Codable, Equatable {
    public let documentId: Int
    public let title: String
    public let correspondent: String?
    public let documentType: String?
    public let created: String?
    public let detailsUrl: String

    public init(
        documentId: Int,
        title: String,
        correspondent: String? = nil,
        documentType: String? = nil,
        created: String? = nil,
        detailsUrl: String
    ) {
        self.documentId = documentId
        self.title = title
        self.correspondent = correspondent
        self.documentType = documentType
        self.created = created
        self.detailsUrl = detailsUrl
    }
}

public struct PaperlessSearchResponse: Codable, Equatable {
    public let configured: Bool
    public let reachable: Bool
    public let baseUrl: String
    public let results: [PaperlessSearchItem]
    public let error: String?

    public init(
        configured: Bool,
        reachable: Bool,
        baseUrl: String,
        results: [PaperlessSearchItem],
        error: String? = nil
    ) {
        self.configured = configured
        self.reachable = reachable
        self.baseUrl = baseUrl
        self.results = results
        self.error = error
    }
}

public struct SearchResultItem: Codable, Equatable {
    public let mapId: String
    public let mapTitle: String
    public let nodeId: String
    public let nodeText: String
    public let matchType: String
    public let breadcrumb: [String]
    public let snippet: String

    public init(
        mapId: String,
        mapTitle: String,
        nodeId: String,
        nodeText: String,
        matchType: String,
        breadcrumb: [String],
        snippet: String
    ) {
        self.mapId = mapId
        self.mapTitle = mapTitle
        self.nodeId = nodeId
        self.nodeText = nodeText
        self.matchType = matchType
        self.breadcrumb = breadcrumb
        self.snippet = snippet
    }
}

// MARK: - ID & Timestamp Helpers

public enum MindmapIdentifiers {
    /// Matches FORMAT.md: `^[a-zA-Z0-9][a-zA-Z0-9_-]{0,127}$`
    public static func isValidId(_ value: String) -> Bool {
        let scalars = Array(value.unicodeScalars)
        guard !scalars.isEmpty, scalars.count <= 128 else { return false }
        func isAlphaNum(_ s: UnicodeScalar) -> Bool {
            (s.value >= 48 && s.value <= 57)
                || (s.value >= 65 && s.value <= 90)
                || (s.value >= 97 && s.value <= 122)
        }
        guard isAlphaNum(scalars[0]) else { return false }
        for scalar in scalars.dropFirst() {
            if !isAlphaNum(scalar) && scalar.value != 45 && scalar.value != 95 {
                return false
            }
        }
        return true
    }

    public static func generateId(prefix: String = "n") -> String {
        let uuid = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let short = String(uuid.prefix(12))
        let candidate = "\(prefix)_\(short)"
        return isValidId(candidate) ? candidate : "n_\(short)"
    }

    // MARK: - Dates

    public static let germanLocale = Locale(identifier: "de_DE")

    /// One formatter per thread and key, because creating one is slow and they are not thread-safe on 10.15.
    private static func threadCached<T: AnyObject>(_ key: String, create: () -> T) -> T {
        let storage = Thread.current.threadDictionary
        if let existing = storage[key] as? T { return existing }
        let created = create()
        storage[key] = created
        return created
    }

    /// Cached `DateFormatter` for a fixed format. It follows the system time zone: a formatter keeps the
    /// zone it was created with, so the zone is compared on every use.
    public static func dateFormatter(_ format: String, locale: Locale = germanLocale) -> DateFormatter {
        let formatter = threadCached("mindmap.date.\(locale.identifier).\(format)") { () -> DateFormatter in
            let created = DateFormatter()
            created.locale = locale
            created.dateFormat = format
            return created
        }
        let zone = NSTimeZone.default
        if formatter.timeZone != zone { formatter.timeZone = zone }
        return formatter
    }

    private static func isoFormatter(fractional: Bool) -> ISO8601DateFormatter {
        threadCached(fractional ? "mindmap.iso.fractional" : "mindmap.iso.plain") {
            let created = ISO8601DateFormatter()
            created.formatOptions = fractional ? [.withInternetDateTime, .withFractionalSeconds] : [.withInternetDateTime]
            created.timeZone = TimeZone(secondsFromGMT: 0)
            return created
        }
    }

    /// `2026-12-31T12:00:00.000Z`. Same result as `ISO8601DateFormatter` with fractional seconds, which
    /// rounds to the nearest millisecond, but without a formatter.
    public static func isoTimestamp(from date: Date = Date()) -> String {
        let milliseconds = (date.timeIntervalSince1970 * 1000.0 + 0.5).rounded(.down)
        // From 1970 to 9999, everything else is left to the formatter
        guard milliseconds >= 0, milliseconds < 253_402_300_800_000 else {
            return isoFormatter(fractional: true).string(from: date)
        }
        let total = Int(milliseconds)
        let secondsOfDay = (total / 1000) % 86_400

        // Days since 1970 to year, month and day in the Gregorian calendar, counting years from March
        let days = total / 86_400_000 + 719_468
        let era = days / 146_097
        let dayOfEra = days % 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let shiftedMonth = (5 * dayOfYear + 2) / 153
        let day = dayOfYear - (153 * shiftedMonth + 2) / 5 + 1
        let month = shiftedMonth < 10 ? shiftedMonth + 3 : shiftedMonth - 9
        let year = yearOfEra + era * 400 + (month <= 2 ? 1 : 0)

        var text: [UInt8] = []
        text.reserveCapacity(24)
        func append(_ value: Int, digits: Int, then separator: Character) {
            var divisor = 1
            for _ in 1..<digits { divisor *= 10 }
            while divisor > 0 {
                text.append(UInt8(48 + (value / divisor) % 10))
                divisor /= 10
            }
            text.append(separator.asciiValue ?? 0)
        }
        append(year, digits: 4, then: "-")
        append(month, digits: 2, then: "-")
        append(day, digits: 2, then: "T")
        append(secondsOfDay / 3600, digits: 2, then: ":")
        append(secondsOfDay / 60 % 60, digits: 2, then: ":")
        append(secondsOfDay % 60, digits: 2, then: ".")
        append(total % 1000, digits: 3, then: "Z")
        return String(decoding: text, as: UTF8.self)
    }

    public static func parseISOTimestamp(_ string: String) -> Date? {
        isoFormatter(fractional: true).date(from: string) ?? isoFormatter(fractional: false).date(from: string)
    }

    public static func formatGermanDateTime(_ isoString: String) -> String {
        guard let date = parseISOTimestamp(isoString) else { return isoString }
        return formatGermanDateTime(date)
    }

    private static func formatGermanDateTime(_ date: Date) -> String {
        dateFormatter("dd.MM.yyyy, HH:mm").string(from: date)
    }

    public static func formatGermanTime(_ date: Date) -> String {
        dateFormatter("HH:mm").string(from: date)
    }

    /// "heute, 14:32", "gestern, 14:32" or "27.12.2026, 14:32", as `formatDateTime` in the web app.
    public static func formatGermanMoment(_ isoString: String, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard let date = parseISOTimestamp(isoString) else { return "" }
        if calendar.isDate(date, inSameDayAs: now) { return "heute, \(formatGermanTime(date))" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "gestern, \(formatGermanTime(date))"
        }
        return formatGermanDateTime(date)
    }

    public static func formatGermanShortDate(_ date: Date = Date()) -> String {
        dateFormatter("dd.MM.").string(from: date)
    }
}
