import AppKit
import ImageIO
import MindmapCore

/// Images and sketches of one session. Another server or the demo mode gets another one, so that no image
/// ever shows up in a map of a different server. Use it from the main queue: reading, loading and decoding
/// happen in the background.
final class AttachmentImages {
    typealias Loaded = [String: NSImage]

    /// Some images have arrived, and whoever shows them should look again.
    var onChange: (() -> Void)?

    /// How large a photo is decoded.
    enum Size: String {
        /// For an exported picture with two pixels per point. An export holds all images of a map at once.
        case picture
        /// Sharp on the map at the highest zoom on a Retina display, see `CanvasCaches`.
        case map
        /// Sharp in the largest window on a Retina display. Only for the lightbox.
        case large

        func longSide(width: CGFloat, height: CGFloat) -> Int {
            let area = self == .picture ? CanvasCaches.smallThumbnail : CanvasCaches.largeThumbnail
            let atLeast: Int
            switch self {
            case .picture: atLeast = 576
            case .map: atLeast = 1152
            case .large: atLeast = 3200
            }
            return PixelSize.longSide(
                width: Double(width), height: Double(height), covering: (Double(area.width), Double(area.height)),
                atLeast: atLeast, atMost: 3200
            )
        }
    }

    private final class Picture {
        let image: NSImage
        /// Nothing sharper can be made of the file.
        let isWhole: Bool

        init(_ image: NSImage, isWhole: Bool) {
            self.image = image
            self.isWhole = isWhole
        }
    }

    /// The map only needs them until it has made its small copies.
    private static let mapLimit = 32 * 1024 * 1024
    /// Two photos, for going back and forth.
    private static let largeLimit = 64 * 1024 * 1024
    private static let queue = DispatchQueue(label: "de.cvl.mindmap-mac.images", qos: .userInitiated, attributes: .concurrent)

    private let client: MindmapAPIClient?
    private let disk: AssetCache?
    /// Files of demo maps, which exist only in memory.
    private let demoFile: (_ mapId: String, _ filename: String) -> Data?
    private let pictures = AttachmentImages.cache(limit: AttachmentImages.mapLimit)
    private let largePictures = AttachmentImages.cache(limit: AttachmentImages.largeLimit)
    /// While the lightbox is open.
    private var keepsLarge = false
    private var loading: Set<String> = []
    /// Files that arrived but are no images. Asking again only helps after an interruption, see `forgetUnreadable`.
    private var unreadable: Set<String> = []
    /// Counts the calls of `forgetUnreadable`.
    private var recoveries = 0
    private var isChangePlanned = false

    /// Two photos at a time, each read and decoded in one go. Files from the server have a queue of their own, so
    /// that they do not hold up what is on the disk.
    private let reads = LimitedQueue(limit: 2)
    private let downloads = LimitedQueue(limit: 2)
    /// Who waits for which file in which size.
    private var waiting: [String: [(Picture?, _ isUnreadable: Bool) -> Void]] = [:]
    /// Grows with every pass of the event loop in which images are asked for. What is on the screen now goes before
    /// what was scrolled past or belongs to the last map.
    private var round = 0
    private var isRoundPlanned = false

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

    private static func cache(limit: Int) -> NSCache<NSString, Picture> {
        let cache = NSCache<NSString, Picture>()
        cache.totalCostLimit = limit
        return cache
    }

    static func key(mapId: String, filename: String) -> String { "\(mapId)/\(filename)" }

    /// Images that are not sketches of this app but SVG files cannot be drawn. The browser shows them.
    private static func canDraw(_ attachment: NodeAttachment) -> Bool {
        attachment.type == .sketch || attachment.mimeType != "image/svg+xml"
    }

    /// Nil while the image is still on its way, `onChange` follows.
    func image(mapId: String, attachment: NodeAttachment) -> NSImage? {
        picture(.map, mapId: mapId, attachment: attachment)?.image
    }

    /// For the lightbox: the image of the map until the sharp one is there, `onChange` follows. Call `releaseLarge`
    /// at the end.
    func largeImage(mapId: String, attachment: NodeAttachment) -> NSImage? {
        keepsLarge = true
        let key = Self.key(mapId: mapId, filename: attachment.filename)
        if let large = largePictures.object(forKey: key as NSString) { return large.image }
        guard let small = picture(.map, mapId: mapId, attachment: attachment) else { return nil }
        if small.isWhole { return small.image }
        return picture(.large, mapId: mapId, attachment: attachment)?.image ?? small.image
    }

    func isUnreadable(mapId: String, attachment: NodeAttachment) -> Bool {
        let name = Self.key(mapId: mapId, filename: attachment.filename)
        return unreadable.contains("\(Size.map.rawValue) \(name)")
            || unreadable.contains("\(Size.large.rawValue) \(name)")
    }

    func releaseLarge() {
        keepsLarge = false
        largePictures.removeAllObjects()
    }

    private func picture(_ size: Size, mapId: String, attachment: NodeAttachment) -> Picture? {
        let (cache, limit) = size == .map ? (pictures, Self.mapLimit) : (largePictures, Self.largeLimit)
        let name = Self.key(mapId: mapId, filename: attachment.filename)
        if let known = cache.object(forKey: name as NSString) { return known }
        let key = "\(size.rawValue) \(name)"
        guard Self.canDraw(attachment), !unreadable.contains(key) else { return nil }
        beginRound()
        guard loading.insert(key).inserted else {
            for queue in [reads, downloads] { queue.raise(key, to: round) }
            return nil
        }
        let recoveriesBefore = recoveries
        load(mapId: mapId, attachment: attachment, size: size) { [weak self] picture, isUnreadable in
            guard let self = self else { return }
            self.loading.remove(key)
            guard let picture = picture else {
                guard isUnreadable else { return }
                if self.recoveries == recoveriesBefore {
                    self.unreadable.insert(key)
                }
                self.planChange()
                return
            }
            // The lightbox was closed in the meantime
            if size == .large, !self.keepsLarge { return }
            // At most half of the limit: the cache would drop a larger image at once, and it would load again and again.
            cache.setObject(picture, forKey: name as NSString, cost: min(limit / 2, Self.bytes(of: picture.image) + 64 * 1024))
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
    func releaseMemory() {
        pictures.removeAllObjects()
        largePictures.removeAllObjects()
    }

    /// All images of a map for printing and exporting. Holds them itself, the cache may drop any at any time.
    /// `timeout` makes sure a hanging image download never stalls an export or quitting forever (A-2).
    func loadAll(
        of document: MindmapDocument, size: Size = .map, timeout: TimeInterval = 15,
        completion: @escaping (_ images: Loaded, _ missing: Int) -> Void
    ) {
        var loaded: Loaded = [:]
        var missing = 0
        var seen: Set<String> = []
        var pending = 0
        var isFinished = false
        var timeoutItem: DispatchWorkItem?
        let finish = {
            guard !isFinished else { return }
            isFinished = true
            timeoutItem?.cancel()
            timeoutItem = nil
            completion(loaded, missing + pending)
        }
        for attachment in document.nodes.values.flatMap({ $0.attachments }) where seen.insert(attachment.filename).inserted {
            let key = Self.key(mapId: document.id, filename: attachment.filename)
            if let known = pictures.object(forKey: key as NSString) {
                loaded[key] = known.image
                continue
            }
            guard Self.canDraw(attachment) else {
                missing += 1
                continue
            }
            pending += 1
            load(mapId: document.id, attachment: attachment, size: size) { picture, _ in
                guard !isFinished else { return }
                pending -= 1
                if let picture = picture { loaded[key] = picture.image } else { missing += 1 }
                if pending == 0 { finish() }
            }
        }
        if pending == 0 {
            DispatchQueue.main.async(execute: finish)
            return
        }
        let work = DispatchWorkItem(block: finish)
        timeoutItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: work)
    }

    /// The source of a sketch, for drawing on. `completion` runs on the main queue.
    func loadSketch(mapId: String, attachment: NodeAttachment, completion: @escaping (String?) -> Void) {
        let filename = attachment.filename
        let finish: (Data?) -> Void = { data in
            DispatchQueue.main.async { completion(data.flatMap(Self.sketchSource)) }
        }
        guard let client = client else { return finish(demoFile(mapId, filename)) }
        let disk = self.disk
        Self.queue.async {
            if let data = disk?.load(mapId: mapId, filename: filename), Self.sketchSource(data) != nil { return finish(data) }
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

    private func beginRound() {
        guard !isRoundPlanned else { return }
        isRoundPlanned = true
        round += 1
        DispatchQueue.main.async { [weak self] in self?.isRoundPlanned = false }
    }

    /// `completion` runs on the main queue, never before this returns.
    private func load(
        mapId: String,
        attachment: NodeAttachment,
        size: Size,
        completion: @escaping (_ picture: Picture?, _ isUnreadable: Bool) -> Void
    ) {
        let key = "\(size.rawValue) \(Self.key(mapId: mapId, filename: attachment.filename))"
        guard waiting[key] == nil else {
            waiting[key]?.append(completion)
            return
        }
        waiting[key] = [completion]
        // Holds on to `self`: an export has to get its answer even if the server was changed meanwhile.
        let finish: (Picture?, Bool) -> Void = { picture, isUnreadable in
            for completion in self.waiting.removeValue(forKey: key) ?? [] { completion(picture, isUnreadable) }
        }
        reads.add(key, priority: round) { done in
            self.read(mapId: mapId, attachment: attachment, size: size) { picture, isUnreadable in
                done(.answered)
                // A damaged copy counts as none.
                guard picture == nil, let client = self.client else { return finish(picture, isUnreadable) }
                // Without connection, the others end at once. An export then says how many are missing.
                self.downloads.add(key, priority: self.round, giveUp: { finish(nil, false) }, { done in
                    self.download(client, mapId: mapId, attachment: attachment, size: size) { picture, isUnreadable, end in
                        done(end)
                        finish(picture, isUnreadable)
                    }
                })
            }
        }
    }

    /// From the disk, or from the memory of the demo mode.
    private func read(
        mapId: String, attachment: NodeAttachment, size: Size, completion: @escaping (Picture?, _ isUnreadable: Bool) -> Void
    ) {
        let demoData = client == nil ? demoFile(mapId, attachment.filename) : nil
        let disk = self.disk
        Self.queue.async {
            let (picture, isUnreadable) = autoreleasepool { () -> (Picture?, Bool) in
                let data = demoData ?? disk?.load(mapId: mapId, filename: attachment.filename)
                let picture = data.flatMap { Self.decode($0, attachment, size: size) }
                return (picture, data != nil && picture == nil)
            }
            DispatchQueue.main.async { completion(picture, isUnreadable) }
        }
    }

    private func download(
        _ client: MindmapAPIClient, mapId: String, attachment: NodeAttachment, size: Size,
        completion: @escaping (Picture?, _ isUnreadable: Bool, LimitedQueue.End) -> Void
    ) {
        let disk = self.disk
        client.fetchAssetData(mapId: mapId, filename: attachment.filename) { result in
            Self.queue.async {
                let data = try? result.get()
                let picture = data.flatMap { Self.decode($0, attachment, size: size) }
                if let data = data, picture != nil { disk?.save(data, mapId: mapId, filename: attachment.filename) }
                let end = LimitedQueue.End(result)
                DispatchQueue.main.async { completion(picture, data != nil && picture == nil, end) }
            }
        }
    }

    // MARK: - Decoding (in the background)

    private static func decode(_ data: Data, _ attachment: NodeAttachment, size: Size) -> Picture? {
        assert(!Thread.isMainThread)
        return autoreleasepool {
            if attachment.type == .sketch {
                return sketchSource(data).flatMap { SketchSVGCodec.renderImage(svg: $0) }.map { Picture($0, isWhole: true) }
            }
            guard let original = NSImage(data: data) else { return nil }
            // A single picture would no longer move.
            if attachment.mimeType == "image/gif" { return Picture(original, isWhole: true) }
            let source = original.representations.first
            let pixels = max(source?.pixelsWide ?? 0, source?.pixelsHigh ?? 0)
            let points = max(original.size.width, original.size.height)
            guard pixels > 0, points > 0 else { return Picture(original, isWhole: true) }
            // By the size in points, because a photo can lie on its side in the file.
            let scale = CGFloat(pixels) / points
            let longSide = size.longSide(width: original.size.width * scale, height: original.size.height * scale)
            let image = reduced(data, longSide: longSide, size: original.size)
                ?? drawn(original, scale: CGFloat(longSide) / points) ?? original
            return Picture(image, isWhole: longSide >= pixels)
        }
    }

    /// In a hotel, the answer may be the page of its Wi-Fi. That must neither be kept nor open as an empty sketch.
    private static func sketchSource(_ data: Data) -> String? {
        guard let text = String(data: data, encoding: .utf8), text.contains("<svg"),
              text.range(of: "<html", options: .caseInsensitive) == nil else { return nil }
        return text
    }

    /// Decodes a photo directly in the size it is needed in, upright and in its own color space.
    private static func reduced(_ data: Data, longSide: Int, size: NSSize) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: longSide
              ] as CFDictionary),
              image.bitsPerComponent == 8, image.colorSpace?.model == .rgb else { return nil }
        // Both have to agree on which way is up.
        let height = CGFloat(image.width) * size.height / size.width
        guard abs(height - CGFloat(image.height)) <= max(2, height / 100) else { return nil }
        return NSImage(pixels: image, size: size)
    }

    /// For rare files such as gray or CMYK pictures. `NSImage(data:)` only reads the beginning of a file and would
    /// decode it while it is being drawn.
    private static func drawn(_ image: NSImage, scale: CGFloat) -> NSImage? {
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
        let own = (image.representations.first as? NSBitmapImageRep)?.colorSpace.cgColorSpace
            .flatMap { $0.model == .rgb ? $0 : nil }
        guard let ctx = context(own) ?? context(CGColorSpace(name: CGColorSpace.sRGB)) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: rect, from: .zero, operation: .copy, fraction: 1.0)
        return ctx.makeImage().map { NSImage(pixels: $0, size: image.size) }
    }

    private static func bytes(of image: NSImage) -> Int {
        image.representations.reduce(0) { $0 + max(0, $1.pixelsWide) * max(0, $1.pixelsHigh) * 4 }
    }
}

extension NSImage {
    /// Knows how many pixels it has. `NSImage(cgImage:size:)` only tells its size in points.
    convenience init(pixels: CGImage, size: NSSize) {
        self.init(size: size)
        let rep = NSBitmapImageRep(cgImage: pixels)
        rep.size = size
        addRepresentation(rep)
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
        let known = Set(document.nodes.values.flatMap { $0.attachments }.map { $0.filename }).flatMap { filename in
            [pictures, largePictures].compactMap {
                $0.object(forKey: Self.key(mapId: document.id, filename: filename) as NSString)
            }
        }
        return (known.count, known.reduce(0) { $0 + Self.bytes(of: $1.image) })
    }
}
