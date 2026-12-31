import AppKit
import MindmapCore

/// Images and sketches of one session. Another server or the demo mode gets another one, so that no image
/// ever shows up in a map of a different server. Use it from the main queue: reading, loading and decoding
/// happen in the background.
final class AttachmentImages {
    typealias Loaded = [String: NSImage]

    /// Some images have arrived, and whoever shows them should look again.
    var onChange: (() -> Void)?

    /// Large enough for the largest window on a Retina display.
    private static let maxPixels = 3200
    /// In an export, images are only as large as in the map.
    private static let maxExportPixels = 1152
    private static let queue = DispatchQueue(label: "de.cvl.mindmap-mac.images", qos: .userInitiated)

    private let client: MindmapAPIClient?
    private let disk: AssetCache?
    /// Files of demo maps, which exist only in memory.
    private let demoFile: (_ mapId: String, _ filename: String) -> Data?
    private let images: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = 100 * 1024 * 1024
        return cache
    }()
    private var loading: Set<String> = []
    /// Files that arrived but are no images. Asking again only helps after an interruption, see `forgetUnreadable`.
    private var unreadable: Set<String> = []
    /// Counts the calls of `forgetUnreadable`.
    private var recoveries = 0
    private var isChangePlanned = false

    init(client: MindmapAPIClient, disk: AssetCache?) {
        self.client = client
        self.disk = disk
        demoFile = { _, _ in nil }
    }

    init(demoFile: @escaping (_ mapId: String, _ filename: String) -> Data?) {
        client = nil
        disk = nil
        self.demoFile = demoFile
    }

    static func key(mapId: String, filename: String) -> String { "\(mapId)/\(filename)" }

    /// Images that are not sketches of this app but SVG files cannot be drawn. The browser shows them.
    private static func canDraw(_ attachment: NodeAttachment) -> Bool {
        attachment.type == .sketch || attachment.mimeType != "image/svg+xml"
    }

    /// Nil while the image is still on its way, `onChange` follows.
    func image(mapId: String, attachment: NodeAttachment) -> NSImage? {
        let key = Self.key(mapId: mapId, filename: attachment.filename)
        if let known = images.object(forKey: key as NSString) { return known }
        guard Self.canDraw(attachment), !unreadable.contains(key), loading.insert(key).inserted else { return nil }
        let recoveriesBefore = recoveries
        load(mapId: mapId, attachment: attachment, maxPixels: Self.maxPixels) { [weak self] image, isUnreadable in
            guard let self = self else { return }
            self.loading.remove(key)
            guard let image = image else {
                guard isUnreadable else { return }
                if self.recoveries == recoveriesBefore {
                    self.unreadable.insert(key)
                } else {
                    // Asked for while something else answered: whoever shows it may ask once more.
                    self.planChange()
                }
                return
            }
            self.images.setObject(image, forKey: key as NSString, cost: Self.cost(of: image))
            self.planChange()
        }
        return nil
    }

    /// The server answers again after an interruption. Until then, the page of a Wi-Fi may have come instead of
    /// an image. What is really damaged is loaded once more and then left alone again.
    func forgetUnreadable() {
        recoveries += 1
        unreadable.removeAll()
    }

    /// Images are read from the disk again once somebody shows them.
    func releaseMemory() { images.removeAllObjects() }

    /// All images of a map for printing and exporting. Holds them itself, the cache may drop any at any time.
    func loadAll(of document: MindmapDocument, completion: @escaping (_ images: Loaded, _ missing: Int) -> Void) {
        var loaded: Loaded = [:]
        var missing = 0
        var seen: Set<String> = []
        let group = DispatchGroup()
        for attachment in document.nodes.values.flatMap({ $0.attachments }) where seen.insert(attachment.filename).inserted {
            let key = Self.key(mapId: document.id, filename: attachment.filename)
            if let known = images.object(forKey: key as NSString) {
                loaded[key] = known
                continue
            }
            guard Self.canDraw(attachment) else {
                missing += 1
                continue
            }
            group.enter()
            load(mapId: document.id, attachment: attachment, maxPixels: Self.maxExportPixels) { image, _ in
                if let image = image { loaded[key] = image } else { missing += 1 }
                group.leave()
            }
        }
        group.notify(queue: .main) { completion(loaded, missing) }
    }

    /// The source of a sketch, for drawing on. `completion` runs on the main queue.
    func loadSketch(mapId: String, attachment: NodeAttachment, completion: @escaping (String?) -> Void) {
        let filename = attachment.filename
        let finish: (Data?) -> Void = { data in
            DispatchQueue.main.async { completion(data.flatMap(Self.sketchSource)) }
        }
        guard let client = client else { return finish(demoFile(mapId, filename)) }
        let disk = self.disk
        Self.readFromDisk(disk, mapId: mapId, filename: filename) { data in
            if let data = data, Self.sketchSource(data) != nil { return finish(data) }
            client.fetchAssetData(mapId: mapId, filename: filename) { result in
                let data = try? result.get()
                if let data = data, Self.sketchSource(data) != nil {
                    disk?.save(data, mapId: mapId, filename: filename)
                }
                finish(data)
            }
        }
    }

    /// A file that was just uploaded need not be loaded again.
    func remember(_ data: Data, mapId: String, filename: String) {
        disk?.save(data, mapId: mapId, filename: filename)
    }

    // MARK: - Loading

    /// Several images often arrive at once.
    private func planChange() {
        guard !isChangePlanned else { return }
        isChangePlanned = true
        DispatchQueue.main.async { [weak self] in
            self?.isChangePlanned = false
            self?.onChange?()
        }
    }

    /// Runs `completion` in the background.
    private static func readFromDisk(
        _ disk: AssetCache?, mapId: String, filename: String, completion: @escaping (Data?) -> Void
    ) {
        if let disk = disk {
            disk.load(mapId: mapId, filename: filename, completion: completion)
        } else {
            queue.async { completion(nil) }
        }
    }

    /// `completion` runs on the main queue, never before this returns.
    private func load(
        mapId: String,
        attachment: NodeAttachment,
        maxPixels: Int,
        completion: @escaping (_ image: NSImage?, _ isUnreadable: Bool) -> Void
    ) {
        let filename = attachment.filename
        let finish: (NSImage?, Bool) -> Void = { image, isUnreadable in
            DispatchQueue.main.async { completion(image, isUnreadable) }
        }
        guard let client = client else {
            let data = demoFile(mapId, filename)
            Self.queue.async {
                let image = data.flatMap { Self.decode($0, attachment, maxPixels: maxPixels) }
                finish(image, data != nil && image == nil)
            }
            return
        }
        let disk = self.disk
        Self.readFromDisk(disk, mapId: mapId, filename: filename) { data in
            Self.queue.async {
                // A damaged copy counts as none.
                if let data = data, let image = Self.decode(data, attachment, maxPixels: maxPixels) {
                    return finish(image, false)
                }
                client.fetchAssetData(mapId: mapId, filename: filename) { result in
                    guard case .success(let data) = result else { return finish(nil, false) }
                    Self.queue.async {
                        let image = Self.decode(data, attachment, maxPixels: maxPixels)
                        if image != nil { disk?.save(data, mapId: mapId, filename: filename) }
                        finish(image, image == nil)
                    }
                }
            }
        }
    }

    // MARK: - Decoding (in the background)

    private static func decode(_ data: Data, _ attachment: NodeAttachment, maxPixels: Int) -> NSImage? {
        assert(!Thread.isMainThread)
        return autoreleasepool {
            if attachment.type == .sketch { return sketchSource(data).flatMap { SketchSVGCodec.renderImage(svg: $0) } }
            guard let image = NSImage(data: data) else { return nil }
            // A single picture would no longer move.
            if attachment.mimeType == "image/gif" { return image }
            return decoded(image, maxPixels: maxPixels) ?? image
        }
    }

    /// In a hotel, the answer may be the page of its Wi-Fi. That must neither be kept nor open as an empty sketch.
    private static func sketchSource(_ data: Data) -> String? {
        guard let text = String(data: data, encoding: .utf8), text.contains("<svg"),
              text.range(of: "<html", options: .caseInsensitive) == nil else { return nil }
        return text
    }

    /// `NSImage(data:)` only reads the beginning of a file and would decode a photo while it is being drawn.
    private static func decoded(_ image: NSImage, maxPixels: Int) -> NSImage? {
        let source = image.representations.first
        let pixels = max(source?.pixelsWide ?? 0, source?.pixelsHigh ?? 0)
        let longSide = max(image.size.width, image.size.height)
        guard pixels > 0, longSide > 0 else { return nil }
        // By the size in points, because a photo can lie on its side in the file.
        let scale = CGFloat(min(pixels, maxPixels)) / longSide
        let rect = CGRect(
            x: 0, y: 0,
            width: max(1, (image.size.width * scale).rounded()), height: max(1, (image.size.height * scale).rounded())
        )
        func context(_ space: CGColorSpace?) -> CGContext? {
            space.flatMap {
                CGContext(
                    data: nil, width: Int(rect.width), height: Int(rect.height), bitsPerComponent: 8, bytesPerRow: 0,
                    space: $0,
                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
                )
            }
        }
        let own = (source as? NSBitmapImageRep)?.colorSpace.cgColorSpace.flatMap { $0.model == .rgb ? $0 : nil }
        guard let ctx = context(own) ?? context(CGColorSpace(name: CGColorSpace.sRGB)) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: rect, from: .zero, operation: .copy, fraction: 1.0)
        return ctx.makeImage().map { NSImage(cgImage: $0, size: image.size) }
    }

    /// At most half of the limit: the cache would drop a larger image at once, and it would load again and again.
    private static func cost(of image: NSImage) -> Int {
        min(50 * 1024 * 1024, image.representations.reduce(64 * 1024) {
            $0 + max(0, $1.pixelsWide) * max(0, $1.pixelsHigh) * 4
        })
    }
}

#if DEBUG
/// For `ImageSelfCheck`.
extension AttachmentImages {
    var checkIsLoading: Bool { !loading.isEmpty }
}
#endif

/// For `EfficiencyProbe`.
extension AttachmentImages {
    var isLoading: Bool { !loading.isEmpty }

    func cached(of document: MindmapDocument) -> (count: Int, bytes: Int) {
        let known = Set(document.nodes.values.flatMap { $0.attachments }.map { $0.filename }).compactMap {
            images.object(forKey: Self.key(mapId: document.id, filename: $0) as NSString)
        }
        return (known.count, known.flatMap { $0.representations }.reduce(0) { $0 + max(0, $1.pixelsWide) * max(0, $1.pixelsHigh) * 4 })
    }
}
