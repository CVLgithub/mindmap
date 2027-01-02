#if DEBUG
import AppKit
import ImageIO
import MindmapCore

/// Takes generated images and maps through every way in and out of the app in the CI screenshot run: reading,
/// converting, attaching, showing on the canvas, loading from a server that only exists here, importing and
/// exporting. Only part of debug builds.
final class ImageSelfCheck {
    private let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("image-check-\(UUID().uuidString)", isDirectory: true)
    private var checks = 0
    private var failures = 0

    static func run(savingTo directory: URL) -> Bool {
        let check = ImageSelfCheck()
        try? FileManager.default.createDirectory(at: check.folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: check.folder) }
        check.checkReading()
        check.checkServerImages()
        check.checkPhotoSizes(savingTo: directory)
        check.checkRecovery()
        check.checkRegularChecks()
        check.checkTrashAfterDeletingElsewhere()
        check.checkOpeningWithACopy()
        check.checkAttaching()
        check.checkLimits()
        check.checkFiles()
        check.checkVisualAndBehaviorInvariants()
        fputs("[image-check] \(check.checks) checks, \(check.failures) failures\n", stderr)
        return check.failures == 0
    }

    // MARK: - Generated images

    /// 80 x 40 upright: red, green, blue and, at the bottom right, nothing at all or white.
    private func picture(isTransparent: Bool) -> CGImage {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let ctx = CGContext(
            data: nil, width: 80, height: 40, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { fatalError("no bitmap") }
        let colors: [(CGFloat, CGFloat, CGFloat, CGFloat, CGRect)] = [
            (1, 0, 0, 1, CGRect(x: 0, y: 20, width: 40, height: 20)), (0, 1, 0, 1, CGRect(x: 40, y: 20, width: 40, height: 20)),
            (0, 0, 1, 1, CGRect(x: 0, y: 0, width: 40, height: 20)),
            (1, 1, 1, isTransparent ? 0 : 1, CGRect(x: 40, y: 0, width: 40, height: 20))
        ]
        for (red, green, blue, alpha, rect) in colors {
            ctx.setFillColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha))
            ctx.fill(rect)
        }
        guard let image = ctx.makeImage() else { fatalError("no image") }
        return image
    }

    private func encoded(_ image: CGImage, _ type: String, orientation: Int? = nil) -> Data? {
        let data = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(data, type as CFString, 1, nil) else { return nil }
        var info: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 1]
        if let orientation = orientation {
            info[kCGImagePropertyOrientation] = orientation
            info[kCGImagePropertyGPSDictionary] = [kCGImagePropertyGPSLatitude: 1.5, kCGImagePropertyGPSLatitudeRef: "N"] as [CFString: Any]
        }
        CGImageDestinationAddImage(target, image, info as CFDictionary)
        return CGImageDestinationFinalize(target) ? data as Data : nil
    }

    /// Colors in the middle of the four quarters, from the top left to the bottom right.
    private func quarters(of image: NSImage) -> [String] {
        let width = 80, height = 80
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return [] }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        image.draw(in: NSRect(x: 0, y: 0, width: width, height: height), from: .zero, operation: .copy, fraction: 1)
        ctx.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        return [(20, 20), (60, 20), (20, 60), (60, 60)].map { x, y in
            guard let color = rep.colorAt(x: x, y: y) else { return "?" }
            if color.alphaComponent < 0.1 { return "clear" }
            let parts = [color.redComponent, color.greenComponent, color.blueComponent].map { $0 > 0.5 }
            switch parts {
            case [true, false, false]: return "red"
            case [false, true, false]: return "green"
            case [false, false, true]: return "blue"
            case [true, true, true]: return "white"
            default: return "\(color)"
            }
        }
    }

    // MARK: - Checks

    private let upright = ["red", "green", "blue", "white"]
    /// Orientation 6 means: turn right to see it upright.
    private let turned = ["blue", "red", "white", "green"]

    private func inBackground<T>(_ work: @escaping () -> T) -> T? {
        var result: T?
        ImageImport.queue.async {
            let value = work()
            DispatchQueue.main.async { result = value }
        }
        wait { result != nil }
        return result
    }

    private func checkReading() {
        let opaque = picture(isTransparent: false), transparent = picture(isTransparent: true)

        func read(_ name: String, _ data: Data?) -> ImageImport.Prepared? {
            let url = folder.appendingPathComponent(name)
            try? data?.write(to: url)
            return inBackground { ImageImport.read(url) } ?? nil
        }
        func expect(_ image: ImageImport.Prepared?, _ what: String, name: String, type: String, size: NSSize, colors: [String]) {
            guard let image = image, let shown = NSImage(data: image.data) else { return fail("\(what): not read") }
            self.expect(image.filename == name && image.mimeType == type, "\(what): \(image.filename), \(image.mimeType)")
            self.expect(image.size == size, "\(what): size \(String(describing: image.size)) instead of \(size)")
            let found = quarters(of: shown)
            self.expect(found == colors, "\(what): shows \(found) instead of \(colors)")
        }
        let wide = NSSize(width: 80, height: 40), high = NSSize(width: 40, height: 80)

        let png = encoded(transparent, "public.png")
        expect(read("bild.png", png), "PNG", name: "bild.png", type: "image/png", size: wide, colors: ["red", "green", "blue", "clear"])
        let jpeg = encoded(opaque, "public.jpeg", orientation: 6)
        expect(read("foto.jpg", jpeg), "turned JPEG", name: "foto.jpg", type: "image/jpeg", size: high, colors: turned)

        if let heic = encoded(opaque, "public.heic", orientation: 6) {
            let image = read("foto.heic", heic)
            expect(image, "turned HEIC", name: "foto.jpg", type: "image/jpeg", size: high, colors: turned)
            let source = image.flatMap { CGImageSourceCreateWithData($0.data as CFData, nil) }
            let info = source.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }
            self.expect(info?[kCGImagePropertyGPSDictionary] == nil, "HEIC: the place is still in the file")
        } else {
            fputs("[image-check] this Mac cannot write HEIC, skipped\n", stderr)
        }

        if let tiff = encoded(transparent, "public.tiff") {
            let board = NSPasteboard(name: NSPasteboard.Name("image-check"))
            board.clearContents()
            board.setData(tiff, forType: .tiff)
            let clipboard = ImageImport.Clipboard(board)
            board.releaseGlobally()
            let image = clipboard.flatMap { clipboard in inBackground { ImageImport.read(clipboard) } ?? nil }
            expect(image, "TIFF", name: "zwischenablage.png", type: "image/png", size: wide, colors: ["red", "green", "blue", "clear"])
        } else {
            fail("no TIFF")
        }

        self.expect(read("kaputt.png", png?.prefix(20)) == nil, "a damaged PNG was taken")
        self.expect(read("kaputt.heic", Data("kein Bild".utf8)) == nil, "a damaged HEIC was taken")
        self.expect(read("fehlt.png", nil) == nil, "a missing file was taken")
    }

    private var sketch: Data {
        let line = SketchStroke(id: "s", colorHex: "#ff0000", width: 40, points: [CGPoint(x: 120, y: 78), CGPoint(x: 680, y: 442)])
        return Data(SketchSVGCodec.encodeSVG(strokes: [line]).utf8)
    }

    private func attachment(_ filename: String, _ type: AttachmentType = .image, _ mimeType: String = "image/png") -> NodeAttachment {
        NodeAttachment(id: filename, type: type, filename: filename, mimeType: mimeType, createdAt: "2026-12-01T10:00:00.000Z")
    }

    /// Loading from the server, decoding, the copy on the disk, and files that are no images.
    private func checkServerImages() {
        FakeAssetServer.files = [
            "turned.jpg": encoded(picture(isTransparent: false), "public.jpeg", orientation: 6) ?? Data(),
            "sketch.svg": sketch, "broken.png": Data("kaputt".utf8), "page.svg": Data("<html><svg></svg></html>".utf8)
        ]
        let address = "https://mindmap.invalid"
        guard let client = FakeAssetServer.client(address) else { return fail("no client") }
        func makeImages() -> AttachmentImages {
            AttachmentImages(client: client, disk: AssetCache(directoryURL: folder.appendingPathComponent("cache"), server: address))
        }
        let images = makeImages()
        var changes = 0
        images.onChange = { changes += 1 }

        let photo = attachment("turned.jpg", .image, "image/jpeg")
        expect(images.image(mapId: "m", attachment: photo) == nil, "an image was there at once")
        wait { images.image(mapId: "m", attachment: photo) != nil }
        let shown = images.image(mapId: "m", attachment: photo)
        expect(shown?.size == NSSize(width: 40, height: 80), "server JPEG: size \(String(describing: shown?.size))")
        expect(shown.map(quarters) == turned, "server JPEG shows \(shown.map(quarters) ?? [])")
        expect(shown?.representations.allSatisfy { !($0 is NSBitmapImageRep) || $0.pixelsWide > 0 } == true, "no pixels")
        wait { changes > 0 }
        expect(changes == 1, "\(changes) changes for one image")

        let drawing = attachment("sketch.svg", .sketch, "image/svg+xml")
        wait { images.image(mapId: "m", attachment: drawing) != nil }
        if let image = images.image(mapId: "m", attachment: drawing) {
            // From the top left to the bottom right
            let found = quarters(of: image)
            expect(found.count == 4 && found[1] == "white" && found[2] == "white" && found[0] == "red" && found[3] == "red", "sketch shows \(found)")
        } else {
            fail("no sketch")
        }
        for name in ["broken.png", "page.svg"] {
            let file = attachment(name, name == "page.svg" ? .sketch : .image)
            for round in 0..<3 {
                if round == 2 { expect(images.largeImage(mapId: "m", attachment: file) == nil, "\(name) is in the lightbox") }
                expect(images.image(mapId: "m", attachment: file) == nil, "\(name) is shown")
                expect(images.checkIsLoading == (round == 0), "\(name) is \(round == 0 ? "not loaded" : "loaded again")")
                wait { !images.checkIsLoading }
            }
            expect(FakeAssetServer.requests[name] == 1, "\(name) was loaded \(FakeAssetServer.requests[name] ?? 0) times")
        }

        // The next start reads from the disk
        let requests = FakeAssetServer.requests["turned.jpg"]
        let again = makeImages()
        wait { again.image(mapId: "m", attachment: photo) != nil }
        expect(again.image(mapId: "m", attachment: photo).map(quarters) == turned, "the copy on the disk is wrong")
        expect(FakeAssetServer.requests["turned.jpg"] == requests, "loaded again in spite of the copy")

        // Everything for an export, with one file missing
        var map = MindmapOperations.createMindmap(id: "m", title: "Bilder")
        for file in [photo, drawing, attachment("fehlt.png")] {
            map = MindmapOperations.addAttachment(in: map, nodeId: map.rootId, attachment: file)
        }
        var result: (count: Int, missing: Int)?
        makeImages().loadAll(of: map) { result = ($0.count, $1) }
        wait { result != nil }
        expect(result?.count == 2 && result?.missing == 1, "export gets \(String(describing: result))")
    }

    /// Lines and letters as on a photographed page, in the wide colors of a phone.
    private func page(_ width: Int, _ height: Int) -> CGImage {
        guard let space = CGColorSpace(name: CGColorSpace.displayP3), let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { fatalError("no bitmap") }
        ctx.setFillColor(CGColor(srgbRed: 0.96, green: 0.94, blue: 0.88, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        if let red = CGColor(colorSpace: space, components: [1, 0.1, 0.1, 1]) { ctx.setFillColor(red) }
        ctx.fill(CGRect(x: 0, y: height / 2, width: width / 3, height: height / 4))
        ctx.setStrokeColor(CGColor(gray: 0.1, alpha: 1))
        for index in 0..<40 {
            ctx.setLineWidth(CGFloat(2 + index % 8 * 3))
            ctx.move(to: CGPoint(x: width * index / 40, y: 0))
            ctx.addLine(to: CGPoint(x: width - width * index / 80, y: height))
            ctx.strokePath()
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        for row in 0..<12 {
            let size = CGFloat(height) / CGFloat(16 + row * 5)
            ("Erfundene Zeile \(row) auf einem Blatt" as NSString).draw(
                at: NSPoint(x: CGFloat(width) / 20, y: CGFloat(height * row / 12)),
                withAttributes: [.font: NSFont.boldSystemFont(ofSize: size), .foregroundColor: NSColor.black]
            )
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let image = ctx.makeImage() else { fatalError("no image") }
        return image
    }

    private func bitmap(_ image: CGImage) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return }
            CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            )?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return bytes
    }

    /// The map used to draw its small copies from a photo with 3200 pixels, now from one that is just large enough.
    /// Nobody may see that. The lightbox still gets all 3200.
    private func checkPhotoSizes(savingTo directory: URL) {
        let shapes: [(name: String, width: Int, height: Int, orientation: Int?, onMap: NSSize)] = [
            ("quer", 4032, 3024, nil, NSSize(width: 1152, height: 864)),
            // Lies on its side in the file, as phones do it
            ("hochkant", 4032, 3024, 6, NSSize(width: 864, height: 1152)),
            ("schmal", 2268, 4032, nil, NSSize(width: 864, height: 1536)),
            ("panorama", 8000, 2000, nil, NSSize(width: 1776, height: 444)),
            ("klein", 640, 480, nil, NSSize(width: 640, height: 480))
        ]
        var pairs: [(CGImage, CGImage)] = []
        for shape in shapes {
            autoreleasepool {
                let file = attachment("\(shape.name).jpg", .image, "image/jpeg")
                guard let data = encoded(page(shape.width, shape.height), "public.jpeg", orientation: shape.orientation),
                      let original = NSImage(data: data) else { return fail("no photo \(shape.name)") }
                let images = AttachmentImages { _, _ in data }
                func pixels(_ image: NSImage?) -> NSSize? {
                    image?.representations.first.map { NSSize(width: $0.pixelsWide, height: $0.pixelsHigh) }
                }

                wait { images.image(mapId: "m", attachment: file) != nil }
                guard let onMap = images.image(mapId: "m", attachment: file) else { return }
                expect(pixels(onMap) == shape.onMap, "\(shape.name) on the map: \(String(describing: pixels(onMap)))")
                expect(onMap.size == original.size, "\(shape.name): \(onMap.size) instead of \(original.size) points")

                // The lightbox begins with what is there
                expect(images.largeImage(mapId: "m", attachment: file) === onMap, "\(shape.name): the lightbox is empty at first")
                let isSmall = max(shape.width, shape.height) <= 1152
                expect(images.checkIsLoading != isSmall, "\(shape.name): the sharp image is \(isSmall ? "loaded although it is the same" : "not loaded")")
                wait { isSmall || images.largeImage(mapId: "m", attachment: file) !== onMap }
                guard let large = images.largeImage(mapId: "m", attachment: file), let size = pixels(large) else { return }
                expect(max(size.width, size.height) == CGFloat(min(3200, max(shape.width, shape.height))), "\(shape.name) in the lightbox: \(size)")
                expect(large.size == original.size, "\(shape.name) in the lightbox: \(large.size) instead of \(original.size) points")

                for thumbSize in [CanvasCaches.smallThumbnail, CanvasCaches.largeThumbnail] {
                    guard let before = CanvasCaches().thumbnail(key: "x", pixelSize: thumbSize, image: { large }).image,
                          let after = CanvasCaches().thumbnail(key: "x", pixelSize: thumbSize, image: { onMap }).image else {
                        return fail("no small copy of \(shape.name)")
                    }
                    let (old, new) = (bitmap(before), bitmap(after))
                    var difference = 0, oldEdges = 0, newEdges = 0
                    for index in stride(from: 4, to: old.count, by: 4) {
                        for channel in index..<index + 3 {
                            difference += abs(Int(old[channel]) - Int(new[channel]))
                            oldEdges += abs(Int(old[channel]) - Int(old[channel - 4]))
                            newEdges += abs(Int(new[channel]) - Int(new[channel - 4]))
                        }
                    }
                    let mean = Double(difference) / Double(old.count / 4 * 3), sharpness = Double(newEdges) / Double(max(1, oldEdges))
                    fputs(String(
                        format: "[image-check] %@ at %d px: mean difference %.2f of 255, edges %.3f of before\n",
                        shape.name, Int(thumbSize.width), mean, sharpness
                    ), stderr)
                    expect(mean < 3 && sharpness > 0.93, "\(shape.name) at \(Int(thumbSize.width)) px looks different on the map")
                    if thumbSize.width > CanvasCaches.smallThumbnail.width { pairs.append((before, after)) }
                }

                // An exported picture has at most 288 x 148 pixels for it
                let map = MindmapOperations.createMindmap(id: "export", title: "Export")
                var exported: NSSize?
                AttachmentImages { _, _ in data }.loadAll(
                    of: MindmapOperations.addAttachment(in: map, nodeId: map.rootId, attachment: file), size: .picture
                ) { loaded, _ in exported = pixels(loaded.values.first) }
                wait { exported != nil }
                expect(exported.map { $0.width >= 288 && $0.height >= 148 && $0.width * $0.height < 600_000 } == true,
                       "\(shape.name) in an export: \(String(describing: exported))")

                // Closed: the sharp one goes, also one that is still on its way
                images.releaseLarge()
                expect(images.largeImage(mapId: "m", attachment: file) === onMap, "\(shape.name): the sharp image stays")
                images.releaseLarge()
                wait { !images.checkIsLoading }
                expect(images.largeImage(mapId: "m", attachment: file) === onMap, "\(shape.name): the late image stays")
                wait { !images.checkIsLoading }
            }
        }
        savePairs(pairs, to: directory.appendingPathComponent("check-fotos-vorher-nachher.png"))
    }

    /// Before on the left, after on the right.
    private func savePairs(_ pairs: [(CGImage, CGImage)], to url: URL) {
        let size = CanvasCaches.largeThumbnail
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let ctx = CGContext(
            data: nil, width: Int(size.width) * 2 + 16, height: Int(size.height + 16) * pairs.count, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return }
        for (index, pair) in pairs.enumerated() {
            let y = CGFloat(pairs.count - 1 - index) * (size.height + 16)
            let leftRect = CGRect(PixelSize.aspectFit(
                imageWidth: Double(pair.0.width), imageHeight: Double(pair.0.height),
                in: CanvasRect(left: 0, top: Double(y), right: Double(size.width), bottom: Double(y + size.height))
            ))
            let rightRect = CGRect(PixelSize.aspectFit(
                imageWidth: Double(pair.1.width), imageHeight: Double(pair.1.height),
                in: CanvasRect(left: Double(size.width + 16), top: Double(y), right: Double(size.width * 2 + 16), bottom: Double(y + size.height))
            ))
            ctx.draw(pair.0, in: leftRect)
            ctx.draw(pair.1, in: rightRect)
        }
        guard let image = ctx.makeImage(), let target = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(target, image, nil)
        if !CGImageDestinationFinalize(target) { fail("the comparison was not saved") }
    }

    /// In a hotel, the page of its Wi-Fi comes instead of everything. Once the server is back, images have to appear
    /// without a restart, and what is really damaged must not be loaded for ever.
    private func checkRecovery() {
        let page = Data("<html>Anmeldung</html>".utf8), address = "https://mindmap.invalid"
        let good = attachment("hotel.png"), bad = attachment("immer-kaputt.png")
        let map = MindmapOperations.createMindmap(id: "m", title: "Hotel")
        guard let png = encoded(picture(isTransparent: false), "public.png"), let client = FakeAssetServer.client(address),
              let list = try? JSONEncoder().encode(["maps": [MapSummary(map)]]) else { return fail("nothing to recover") }
        let saver = MapSaver(
            transport: SilentTransport(), store: DraftCache(directoryURL: folder.appendingPathComponent("hotel-drafts"), server: address)
        )
        let state = AppState(benchmarkDocument: map, session: ServerSession(
            address: address, client: client, saver: saver,
            cache: MapCache(directoryURL: folder.appendingPathComponent("hotel-maps"), server: address)
        ))
        defer { state.teardownForBenchmark() }
        let images = state.images
        func ask() -> [NSImage?] { [good, bad].map { images.image(mapId: "m", attachment: $0) } }
        func requests() -> [Int] { [good, bad].map { FakeAssetServer.requests[$0.filename] ?? 0 } }

        for name in ["maps", good.filename, bad.filename] { FakeAssetServer.files[name] = page }
        state.retryLoading()
        wait { state.listProblem != nil }
        _ = ask()
        wait { !images.checkIsLoading }
        expect(ask().allSatisfy { $0 == nil } && !images.checkIsLoading, "the page of the Wi-Fi is no image, but is loaded again")
        expect(requests() == [1, 1], "loaded \(requests()) times without connection")

        FakeAssetServer.files["maps"] = list
        FakeAssetServer.files[good.filename] = png
        state.retryLoading()
        wait { state.listProblem == nil }
        wait { ask()[0] != nil && !images.checkIsLoading }
        expect(ask()[1] == nil && !images.checkIsLoading, "a damaged image is loaded again and again")
        expect(requests() == [2, 2], "loaded \(requests()) times after the connection was back")

        // Everything is fine: the next look at the list changes nothing
        let lists = FakeAssetServer.requests["maps"] ?? 0
        state.retryLoading()
        wait { FakeAssetServer.requests["maps"] == lists + 1 }
        var isAnswered = false
        client.listMaps { _ in DispatchQueue.main.async { isAnswered = true } }
        wait { isAnswered }
        _ = ask()
        expect(!images.checkIsLoading && requests() == [2, 2], "loaded again without an interruption")

        // Still on its way when the connection comes back
        let late = attachment("spaet.png")
        FakeAssetServer.files[late.filename] = page
        _ = images.image(mapId: "m", attachment: late)
        images.forgetUnreadable()
        wait { !images.checkIsLoading }
        FakeAssetServer.files[late.filename] = png
        wait { images.image(mapId: "m", attachment: late) != nil }
        expect(FakeAssetServer.requests[late.filename] == 2, "the late image was loaded \(FakeAssetServer.requests[late.filename] ?? 0) times")
    }

    /// The check once a minute: nothing new must not cost anything, and what was missing has to come back.
    private func checkRegularChecks() {
        let address = "https://mindmap.invalid"
        let map = MindmapOperations.createMindmap(id: "m", title: "Ruhe")
        guard let client = FakeAssetServer.client(address), let list = try? JSONEncoder().encode(["maps": [MapSummary(map)]]) else {
            return fail("nothing to check regularly")
        }
        let saver = MapSaver(
            transport: SilentTransport(), store: DraftCache(directoryURL: folder.appendingPathComponent("quiet-drafts"), server: address)
        )
        let state = AppState(benchmarkDocument: map, session: ServerSession(
            address: address, client: client, saver: saver,
            cache: MapCache(directoryURL: folder.appendingPathComponent("quiet-maps"), server: address)
        ))
        defer {
            state.teardownForBenchmark()
            FakeAssetServer.files["trash"] = nil
        }
        var changes = 0
        let observer = NotificationCenter.default.addObserver(forName: AppState.didChangeNotification, object: state, queue: nil) { _ in
            changes += 1
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        func requests(_ name: String) -> Int { FakeAssetServer.requests[name] ?? 0 }
        /// Returns once the app has seen the answer. Two checks are at least five seconds apart.
        func check(resending: Bool) {
            let before = requests("maps")
            state.checkServer(resending: resending)
            wait { requests("maps") > before }
            var isAnswered = false
            client.checkHealth { _ in DispatchQueue.main.async { isAnswered = true } }
            wait { isAnswered }
        }

        FakeAssetServer.files["maps"] = nil
        FakeAssetServer.files["trash"] = nil
        state.retryLoading()
        wait { state.listProblem != nil && state.trashProblem != nil }
        var trash = requests("trash")
        changes = 0
        check(resending: false)
        expect(changes == 0, "the same error updates the window \(changes) times")
        expect(requests("trash") == trash, "the check once a minute asks for the trash without connection")

        FakeAssetServer.files["maps"] = list
        FakeAssetServer.files["trash"] = Data(#"{"items":[]}"#.utf8)
        check(resending: false)
        wait { state.listProblem == nil && state.trashProblem == nil }
        expect(requests("trash") == trash + 1, "the trash was loaded \(requests("trash") - trash) times once the server was back")
        trash = requests("trash")
        changes = 0
        check(resending: false)
        expect(changes == 0 && requests("trash") == trash, "a check without news changes something")

        // Somebody comes back while the next check is already planned
        state.checkServer(resending: false)
        check(resending: true)
        wait { requests("trash") > trash }
        expect(requests("trash") == trash + 1, "coming back loads the trash \(requests("trash") - trash) times")
    }

    /// The app sends the user to the trash, so the map has to lie there.
    private func checkTrashAfterDeletingElsewhere() {
        let address = "https://mindmap.invalid", map = MindmapOperations.createMindmap(id: "weg", title: "Woanders gelöscht")
        let item = TrashItem(
            id: "weg-1", originalId: map.id, title: map.title, deletedAt: "2026-12-20T10:00:00.000Z", revision: 1, nodeCount: 1
        )
        guard let client = FakeAssetServer.client(address), let filled = try? JSONEncoder().encode(["items": [item]]) else {
            return fail("nothing to delete")
        }
        let saver = MapSaver(
            transport: SilentTransport(), store: DraftCache(directoryURL: folder.appendingPathComponent("gone-drafts"), server: address)
        )
        let state = AppState(benchmarkDocument: map, session: ServerSession(
            address: address, client: client, saver: saver,
            cache: MapCache(directoryURL: folder.appendingPathComponent("gone-maps"), server: address)
        ))
        let controller = MainWindowController(state: state)
        defer {
            controller.benchmarkTeardown()
            state.teardownForBenchmark()
            FakeAssetServer.files["maps"] = nil
            FakeAssetServer.files["trash"] = nil
            FakeAssetServer.gone = []
        }
        func requests() -> Int { FakeAssetServer.requests["trash"] ?? 0 }
        func isShown() -> Bool { controller.checkSidebarView.checkLabels.contains { $0.contains(map.title) } }
        FakeAssetServer.files["maps"] = Data(#"{"maps":[]}"#.utf8)
        FakeAssetServer.files["trash"] = filled
        FakeAssetServer.gone = [map.id]
        let before = requests()
        state.checkServer(resending: false)
        wait { state.placeholder == .gone }
        expect(requests() == before && state.trashItems.isEmpty, "the check once a minute loads the trash")

        controller.checkShowTrash()
        wait { isShown() }
        expect(requests() == before + 1, "opening the trash loads it \(requests() - before) times")

        // It is already on screen, and something else has happened since
        FakeAssetServer.files["trash"] = Data(#"{"items":[]}"#.utf8)
        controller.checkShowTrash()
        wait { !isShown() }
        expect(requests() == before + 2, "asking again loads the trash \(requests() - before - 1) times")
    }

    /// A map that is on this Mac already: the list says whether the server has something newer, and only then the map
    /// itself is loaded.
    private func checkOpeningWithACopy() {
        let address = "https://mindmap.invalid"
        func makeMap(_ id: String, _ title: String, revision: Int) -> MindmapDocument {
            var map = MindmapOperations.createMindmap(id: id, title: title)
            map.revision = revision
            return map
        }
        func list(_ maps: [MindmapDocument]) -> Data? { try? JSONEncoder().encode(["maps": maps.map { MapSummary($0) }]) }
        func answer(_ map: MindmapDocument) -> Data? { try? JSONEncoder().encode(["map": map]) }
        let start = makeMap("kopie-start", "Anfang", revision: 1)
        let first = makeMap("kopie-a", "Erste", revision: 3), second = makeMap("kopie-b", "Zweite", revision: 5)
        let newer = makeMap("kopie-a", "Erste, neuer", revision: 4)
        let all = [start, first, second]
        guard let client = FakeAssetServer.client(address), let same = list(all), let changed = list([start, newer, second]),
              let deleted = list([start, second]) else { return fail("nothing to open") }

        let cache = MapCache(directoryURL: folder.appendingPathComponent("copy-maps"), server: address)
        all.forEach { cache.save(EncodedMap($0)) }
        let saver = MapSaver(
            transport: SilentTransport(), store: DraftCache(directoryURL: folder.appendingPathComponent("copy-drafts"), server: address)
        )
        let state = AppState(benchmarkDocument: start, session: ServerSession(
            address: address, client: client, saver: saver, cache: cache
        ))
        defer {
            state.teardownForBenchmark()
            for name in ["maps", "trash"] + all.map({ $0.id }) { FakeAssetServer.files[name] = nil }
            FakeAssetServer.gone = []
            FakeAssetServer.delay = 0
            FakeAssetServer.isAway = false
        }
        func requests(_ name: String) -> Int { FakeAssetServer.requests[name] ?? 0 }
        /// Returns once the app has seen everything it has asked for, and what it has asked for because of that.
        func settle() {
            for _ in 1...2 {
                var isAnswered = false
                client.checkHealth { _ in DispatchQueue.main.async { isAnswered = true } }
                wait { isAnswered }
            }
        }
        func isSaved() -> Bool {
            if case .server(.saved, _, nil) = state.saveStatus { return true }
            return false
        }
        func open(_ map: MindmapDocument) {
            state.openMap(id: map.id)
            wait { state.currentDocument.id == map.id }
        }

        FakeAssetServer.files["maps"] = same
        FakeAssetServer.files["trash"] = Data(#"{"items":[]}"#.utf8)
        all.forEach { FakeAssetServer.files[$0.id] = answer($0) }
        state.retryLoading()
        wait { state.mapSummaries.count == all.count }
        settle()

        var lists = requests("maps"), maps = requests(first.id)
        open(first)
        wait { requests("maps") > lists }
        settle()
        expect(requests("maps") == lists + 1, "opening a map asks for the list \(requests("maps") - lists) times")
        expect(requests(first.id) == maps, "a map that has not changed is loaded again")
        expect(isSaved(), "a map that has not changed says \(state.saveStatus)")

        // Two maps in quick succession: the answers belong to the one that is open now
        open(second)
        settle()
        FakeAssetServer.delay = 0.3
        lists = requests("maps")
        open(first)
        open(second)
        wait { requests("maps") == lists + 2 }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.6))
        FakeAssetServer.delay = 0
        settle()
        expect(state.currentDocument.id == second.id, "the map from before is back")
        expect(requests(first.id) == maps && requests(second.id) == 0, "changing between maps loads them again")

        // Without connection the copy stays, but nobody knows whether it is the newest version
        FakeAssetServer.isAway = true
        open(first)
        wait { state.listProblem != nil }
        expect(state.currentDocument == first, "the copy is not shown without connection")
        expect(!isSaved(), "without connection the copy counts as saved")
        FakeAssetServer.isAway = false
        open(second)
        wait { state.listProblem == nil }
        settle()
        expect(isSaved(), "with the connection back it says \(state.saveStatus)")

        // Somebody else has changed the map, and this Mac has not noticed yet
        FakeAssetServer.files["maps"] = changed
        FakeAssetServer.files[first.id] = answer(newer)
        maps = requests(first.id)
        open(first)
        wait { state.currentDocument == newer }
        settle()
        expect(requests(first.id) == maps + 1, "the newer version was loaded \(requests(first.id) - maps) times")

        // Somebody else has deleted it
        open(second)
        settle()
        FakeAssetServer.files["maps"] = deleted
        FakeAssetServer.files[first.id] = nil
        FakeAssetServer.gone = [first.id]
        open(first)
        wait { state.placeholder == .gone }
        expect(!state.isMapOpen, "a deleted map is still open")
        var copy: MindmapDocument?
        var isRead = false
        cache.load(mapId: first.id) { copy = $0; isRead = true }
        wait { isRead }
        expect(copy == nil, "the copy of a deleted map is still there")
    }

    /// The way from "Bild anhängen" to the small picture on the canvas.
    private func checkAttaching() {
        let state = AppState()
        state.activateDemoModeForScreenshots()
        let controller = MainWindowController(state: state)
        defer { controller.benchmarkTeardown() }
        controller.window?.appearance = NSAppearance(named: .aqua)
        controller.window?.setContentSize(NSSize(width: 1000, height: 700))
        controller.window?.orderFrontRegardless()
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        let node = state.currentDocument.rootId
        let photo = folder.appendingPathComponent("foto.jpg"), broken = folder.appendingPathComponent("kaputt.png")
        controller.attachImages([photo, broken], to: node)
        expect(state.uploadingNodeCounts[node] == 1, "nothing says that an image is on its way")
        wait { state.uploadingNodeCounts[node] == nil }
        guard let attached = state.currentDocument.nodes[node]?.attachments, attached.count == 1 else { return fail("not attached once") }
        expect(attached[0].width == 40 && attached[0].height == 80, "attached with \(attached[0].width ?? 0) x \(attached[0].height ?? 0)")

        let canvas = controller.benchmarkCanvasView
        canvas.reveal(nodeId: node, insets: NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0), minZoom: 1, animated: false)
        func colors() -> Set<String> {
            guard let rep = canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds) else { return [] }
            canvas.cacheDisplay(in: canvas.bounds, to: rep)
            var found: Set<String> = []
            for y in stride(from: 0, to: rep.pixelsHigh, by: 3) {
                for x in stride(from: 0, to: rep.pixelsWide, by: 3) {
                    guard let color = rep.colorAt(x: x, y: y) else { continue }
                    let (red, green, blue) = (color.redComponent, color.greenComponent, color.blueComponent)
                    if red > 0.85, green < 0.3, blue < 0.3 { found.insert("red") }
                    if green > 0.85, red < 0.55, blue < 0.45 { found.insert("green") }
                    if blue > 0.85, red < 0.3, green < 0.3 { found.insert("blue") }
                }
            }
            return found
        }
        _ = colors()
        wait { state.images.image(mapId: state.currentDocument.id, attachment: attached[0]) != nil }
        var found: Set<String> = []
        wait {
            found = colors()
            return found == ["red", "green", "blue"]
        }
        expect(found == ["red", "green", "blue"], "the canvas shows \(found.sorted())")

        // The server is only asked regularly while the app is in front
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        expect(controller.benchmarkIsChecking, "nothing asks the server regularly")
        NotificationCenter.default.post(name: NSApplication.willResignActiveNotification, object: nil)
        expect(!controller.benchmarkIsChecking, "the timer goes on in the background")
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        expect(controller.benchmarkIsChecking, "the timer does not start again")

        // Memory is getting short: everything is dropped and comes back with the next drawing
        controller.releaseMemory()
        expect(MemoryRelief.shared.isPending, "nothing hands back the free pages")
        expect(state.images.cached(of: state.currentDocument).count == 0, "images stay in memory")
        expect(canvas.cacheContents.thumbnails == 0 && canvas.cacheContents.texts == 0, "the canvas keeps its texts and images")
        wait {
            found = colors()
            return found == ["red", "green", "blue"]
        }
        expect(found == ["red", "green", "blue"], "after giving back memory, the canvas shows \(found.sorted())")
        expect(canvas.cacheContents.texts > 0, "the texts do not come back")
        wait { !MemoryRelief.shared.isPending }

        // Closed in the meantime
        let before = state.currentDocument.nodes[node]?.attachments.count
        controller.attachImages([photo], to: node)
        state.importDocument(MindmapOperations.createMindmap(title: "Andere"))
        expect(state.currentDocument.title == "Andere" && state.uploadingNodeCounts[node] == 1, "the image was read before the map changed")
        // Counted down in the same step that attaches the image or drops it
        wait { state.uploadingNodeCounts[node] == nil }
        expect(state.currentDocument.nodes.values.allSatisfy { $0.attachments.isEmpty }, "the image went into another map")
        expect(before == 1, "attached twice")
    }

    /// Every image on its way is a whole file in memory, so only two of them go through the network at once.
    private func checkLimits() {
        let address = "https://mindmap.invalid", map = MindmapOperations.createMindmap(id: "viele", title: "Viele Bilder")
        guard let png = encoded(picture(isTransparent: false), "public.png"), let client = FakeAssetServer.client(address) else {
            return fail("nothing to upload")
        }
        let saver = MapSaver(
            transport: SilentTransport(), store: DraftCache(directoryURL: folder.appendingPathComponent("many-drafts"), server: address)
        )
        let state = AppState(benchmarkDocument: map, session: ServerSession(
            address: address, client: client, saver: saver,
            cache: MapCache(directoryURL: folder.appendingPathComponent("many-maps"), server: address)
        ))
        let controller = MainWindowController(state: state)
        defer {
            controller.benchmarkTeardown()
            state.teardownForBenchmark()
            FakeAssetServer.delay = 0
            FakeAssetServer.isAway = false
            FakeAssetServer.counted = ""
        }
        let uploaded = AssetUploadResult(attachment: attachment("oben.png"), url: "oben.png")
        FakeAssetServer.files["assets"] = try? JSONEncoder().encode(uploaded)
        FakeAssetServer.delay = 0.05
        FakeAssetServer.counted = "assets"
        FakeAssetServer.mostAtOnce = 0
        let urls = (0..<5).map { folder.appendingPathComponent("viele-\($0).png") }
        for url in urls { try? png.write(to: url) }
        let root = map.rootId
        controller.attachImages(urls, to: root)
        var wasIdleInBetween = false
        wait {
            let isUploading = state.uploadingNodeCounts[root] != nil, count = state.currentDocument.nodes[root]?.attachments.count ?? 0
            if !isUploading, count < urls.count { wasIdleInBetween = true }
            return count == urls.count && !isUploading
        }
        expect(!wasIdleInBetween, "the hint about the upload goes too early")
        expect(FakeAssetServer.requests["assets"] == 5, "\(FakeAssetServer.requests["assets"] ?? 0) uploads for 5 images")
        expect(FakeAssetServer.mostAtOnce == 2, "\(FakeAssetServer.mostAtOnce) uploads at once")

        // With an error, the hint goes away
        FakeAssetServer.files["assets"] = nil
        controller.attachImages(Array(urls.prefix(3)), to: root)
        wait { state.uploadingNodeCounts[root] == nil }
        expect(state.currentDocument.nodes[root]?.attachments.count == 5, "a failed upload was attached")

        // Without connection, two wait for their time limit and the others end with them
        func uploads() -> Int { FakeAssetServer.requests["assets"] ?? 0 }
        var toasts: [String] = []
        let observer = NotificationCenter.default.addObserver(forName: AppState.toastNotification, object: state, queue: nil) {
            toasts.append($0.userInfo?["message"] as? String ?? "")
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        var before = uploads()
        FakeAssetServer.isAway = true
        controller.attachImages(urls, to: root)
        wait { state.uploadingNodeCounts[root] == nil }
        expect(uploads() == before + 2, "\(uploads() - before) of 5 uploads have waited for a server that is away")
        expect(toasts == ["5 Bilder wurden nicht hochgeladen. Der Server ist nicht erreichbar. Bitte prüfe die Verbindung."], "away: \(toasts)")
        toasts = []
        controller.attachImages(Array(urls.prefix(1)), to: root)
        wait { state.uploadingNodeCounts[root] == nil }
        expect(toasts == ["Der Server ist nicht erreichbar. Bitte prüfe die Verbindung."], "one image: \(toasts)")

        // Trying again works as usual
        FakeAssetServer.isAway = false
        FakeAssetServer.files["assets"] = try? JSONEncoder().encode(uploaded)
        FakeAssetServer.mostAtOnce = 0
        toasts = []
        controller.attachImages(urls, to: root)
        wait { state.uploadingNodeCounts[root] == nil }
        expect(state.currentDocument.nodes[root]?.attachments.count == 10, "the second attempt has not attached everything")
        expect(FakeAssetServer.mostAtOnce == 2, "\(FakeAssetServer.mostAtOnce) uploads at once after a failure")
        expect(toasts == Array(repeating: "Bild hinzugefügt", count: 5), "second attempt: \(toasts)")

        let names = (0..<6).map { "netz-\($0).png" }
        for name in names { FakeAssetServer.files[name] = png }
        let images = AttachmentImages(client: client, disk: nil)
        FakeAssetServer.counted = "netz-"
        FakeAssetServer.mostAtOnce = 0
        var isExported = false
        var many = map
        for name in names { many = MindmapOperations.addAttachment(in: many, nodeId: root, attachment: attachment(name)) }
        for name in names { _ = images.image(mapId: many.id, attachment: attachment(name)) }
        // Joins what is already on its way
        images.loadAll(of: many) { loaded, missing in isExported = loaded.count == names.count && missing == 0 }
        wait { isExported && !images.checkIsLoading }
        expect(names.allSatisfy { images.image(mapId: many.id, attachment: attachment($0)) != nil }, "not every image has arrived")
        expect(names.allSatisfy { FakeAssetServer.requests[$0] == 1 }, "an image was loaded more than once")
        expect(FakeAssetServer.mostAtOnce == 2, "\(FakeAssetServer.mostAtOnce) images at once")

        // An export without connection: what is missing is missing, but not after minutes
        let lost = AttachmentImages(client: client, disk: nil)
        FakeAssetServer.requests = FakeAssetServer.requests.filter { !$0.key.hasPrefix("netz-") }
        func downloads() -> Int { names.reduce(0) { $0 + (FakeAssetServer.requests[$1] ?? 0) } }
        FakeAssetServer.isAway = true
        var found: (loaded: Int, missing: Int)?
        lost.loadAll(of: many) { found = ($0.count, $1) }
        wait { found != nil }
        expect(found?.loaded == 0 && found?.missing == names.count, "away: \(found.map { "\($0)" } ?? "no answer")")
        expect(downloads() == 2, "\(downloads()) downloads have waited for a server that is away")
        FakeAssetServer.isAway = false
        found = nil
        lost.loadAll(of: many) { found = ($0.count, $1) }
        wait { found != nil }
        expect(found?.loaded == names.count && found?.missing == 0, "back again: \(found.map { "\($0)" } ?? "no answer")")

        // Another map: the server gets no more files for the one that was left
        FakeAssetServer.delay = 2
        before = uploads()
        toasts = []
        controller.attachImages(urls, to: root)
        wait { uploads() == before + 2 && state.uploadingNodeCounts[root] == 5 }
        // The last one may still be read, and everything counts as on its way only after that.
        _ = inBackground { true }
        state.createNewMap(title: "Andere")
        wait { state.uploadingNodeCounts[root] == nil }
        expect(uploads() == before + 2, "\(uploads() - before) images were uploaded although their map was left")
        expect(
            toasts.filter { $0 == "Nicht angehängt: Die Mindmap wurde gewechselt." }.count == 3
                && toasts.filter { $0 == "Hochgeladen, aber nicht angehängt: Die Mindmap wurde gewechselt." }.count == 2,
            "another map: \(toasts)"
        )
        state.openMap(id: map.id)
        wait { state.currentDocument.id == map.id }

        // Another server: what waits ends at once, and only what is on its way reaches the old one
        before = uploads()
        toasts = []
        controller.attachImages(urls, to: root)
        wait { uploads() == before + 2 && state.uploadingNodeCounts[root] == 5 }
        _ = inBackground { true }
        state.activateDemoModeForScreenshots()
        let round = state.uploadRound
        wait(1.5) { state.uploadingNodeCounts[root] == 2 }
        expect(toasts == Array(repeating: "Nicht angehängt: Die Mindmap wurde gewechselt.", count: 3), "another server: \(toasts)")
        FakeAssetServer.isAway = true
        wait { state.uploadingNodeCounts.isEmpty }
        expect(uploads() == before + 2, "the old server gets \(uploads() - before) images after the change")
        expect(state.uploadRound == round, "the old server stops images for the new one")
    }

    /// Import and export through the background, there and back.
    private func checkFiles() {
        let state = AppState()
        state.activateDemoModeForScreenshots()
        let controller = MainWindowController(state: state)
        defer { controller.benchmarkTeardown() }
        let original = state.currentDocument
        func texts(_ map: MindmapDocument) -> [String] {
            var result: [String] = []
            func visit(_ id: String, _ depth: Int) {
                guard let node = map.nodes[id] else { return }
                result.append("\(depth) \(node.text)")
                node.childIds.forEach { visit($0, depth + 1) }
            }
            visit(map.rootId, 0)
            return result
        }
        for (ending, write, read) in [
            ("md", controller.exportMarkdown(_:to:), controller.importMarkdown(from:)),
            ("mm", controller.exportFreeplane(_:to:), controller.importFreeplane(from:))
        ] as [(String, (MindmapDocument, URL) -> Void, (URL) -> Void)] {
            let url = folder.appendingPathComponent("karte.\(ending)")
            write(original, url)
            wait { FileManager.default.fileExists(atPath: url.path) }
            let before = state.currentDocument.id
            read(url)
            wait { state.currentDocument.id != before }
            let expected = texts(original).sorted(), found = texts(state.currentDocument).sorted()
            expect(found == expected, ".\(ending): \(found.count) nodes instead of \(expected.count), first difference "
                + "\(zip(found, expected).first { $0 != $1 }.map { "\($0)" } ?? "at the end")")
        }

        // A file that cannot be read changes nothing
        let open = state.currentDocument.id
        controller.importFreeplane(from: folder.appendingPathComponent("kaputt.png"))
        expect(controller.benchmarkHasFileJobs, "the damaged file is not read")
        wait { !controller.benchmarkHasFileJobs }
        expect(state.currentDocument.id == open, "a damaged file replaced the map")

        for (ending, write) in [("png", { controller.exportPNG(of: $0, to: $1) }), ("pdf", controller.exportPDF(of:to:))] as [(String, (MindmapDocument, URL) -> Void)] {
            let url = folder.appendingPathComponent("karte.\(ending)")
            write(original, url)
            wait { FileManager.default.fileExists(atPath: url.path) }
            expect(NSImage(contentsOf: url).map { $0.size.width > 300 } == true, ".\(ending) shows nothing")
        }

        checkExportedPicture(original, controller)
        checkSeams(controller)
        checkQuittingDuringExport(original)

        // The backup comes from the server
        let address = "https://mindmap.invalid"
        let zip = Data([0x50, 0x4B, 5, 6] + [UInt8](repeating: 0, count: 18))
        FakeAssetServer.files["zip"] = zip
        guard let client = FakeAssetServer.client(address) else { return fail("no client") }
        let saver = MapSaver(transport: SilentTransport(), store: DraftCache(directoryURL: folder.appendingPathComponent("drafts"), server: address))
        let session = ServerSession(
            address: address, client: client, saver: saver, cache: MapCache(directoryURL: folder.appendingPathComponent("maps"), server: address)
        )
        let online = AppState(benchmarkDocument: original, session: session)
        let other = MainWindowController(state: online)
        defer { other.benchmarkTeardown(); online.teardownForBenchmark() }
        let url = folder.appendingPathComponent("sicherung.zip")
        other.exportZip(to: url)
        wait { FileManager.default.fileExists(atPath: url.path) }
        expect((try? Data(contentsOf: url)) == zip, "the backup is not what the server sent")

        // An error must not replace the backup that is already there
        for answer in [nil, Data("<html>Anmeldung</html>".utf8)] {
            FakeAssetServer.files["zip"] = answer
            var problem: MindmapAPIError?
            online.downloadAllMapsZip { result in
                if case .failure(let error) = result { problem = error }
            }
            wait { problem != nil }
            expect(problem == (answer == nil ? .server(404, "") : .decoding("keine ZIP-Datei")), "no backup, but \(String(describing: problem))")
            let requests = FakeAssetServer.requests["zip"] ?? 0
            other.exportZip(to: url)
            wait { FakeAssetServer.requests["zip"] == requests + 1 && other.benchmarkToast.hasPrefix("Sicherung hat nicht geklappt") }
            expect((try? Data(contentsOf: url)) == zip, "an error has replaced the backup")
        }
    }

    /// The picture of a small map has to look as `NSBitmapImageRep` draws it, that of a large one has a limit.
    private func checkExportedPicture(_ map: MindmapDocument, _ controller: MainWindowController) {
        func export(_ map: MindmapDocument, _ name: String) -> CGImage? {
            let url = folder.appendingPathComponent(name)
            controller.exportPNG(of: map, to: url)
            wait { FileManager.default.fileExists(atPath: url.path) && !controller.benchmarkHasFileJobs }
            defer { try? FileManager.default.removeItem(at: url) }
            return CGImageSourceCreateWithURL(url as CFURL, nil).flatMap {
                CGImageSourceCreateImageAtIndex($0, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
            }
        }
        autoreleasepool {
            let view = controller.benchmarkCanvasView.makeExportCanvasView(of: map, images: [:], forStrips: true)
            let size = view.bounds.size
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
            ) else { return fail("no bitmap") }
            rep.size = size
            guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return fail("no context") }
            NSGraphicsContext.saveGraphicsState()
            ctx.cgContext.translateBy(x: 0, y: size.height)
            ctx.cgContext.scaleBy(x: 1, y: -1)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx.cgContext, flipped: true)
            view.draw(view.bounds)
            ctx.flushGraphics()
            NSGraphicsContext.restoreGraphicsState()

            guard let picture = export(map, "klein.png"), let expected = rep.cgImage else { return fail("no exported picture") }
            expect(picture.width == rep.pixelsWide && picture.height == rep.pixelsHigh, "exported \(picture.width) x \(picture.height) pixels")
            guard picture.width == expected.width, picture.height == expected.height else { return }
            let (old, new) = (bitmap(expected), bitmap(picture))
            var most = 0, worst = 0, sum = 0, count = 0
            // Every channel in turn, and every row
            for index in stride(from: 0, to: old.count, by: 7) {
                count += 1
                let difference = abs(Int(old[index]) - Int(new[index]))
                if difference > most { (most, worst) = (difference, index) }
                sum += difference
            }
            let mean = Double(sum) / Double(max(1, count))
            let (row, column) = (worst / (old.count / picture.height), worst % (old.count / picture.height) / 4)
            fputs(String(
                format: "[image-check] exported picture: mean difference %.4f of 255, at most %d at %d, %d\n", mean, most, column, row
            ), stderr)
            expect(mean < 0.5 && most <= 24, "the exported picture looks different")
            expect(controller.benchmarkToast.hasPrefix("PNG-Bild exportiert"), "the toast says \(controller.benchmarkToast)")
        }
        let url = folder.appendingPathComponent("gross.png")
        controller.exportPNG(of: map, to: url, atMost: 1_000_000)
        wait { controller.benchmarkToast.contains("nur ein PDF bleibt ganz scharf") }
        let pixels = pictureSize(url).map { $0.width * $0.height } ?? 0
        expect(pixels <= 1_000_000 && pixels > 990_000, "the reduced picture has \(pixels) pixels")

        // Nothing is left behind if the file cannot be put in its place
        func unfinished() -> Int {
            let names = try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)
            return names?.filter { $0.hasSuffix(".png") }.count ?? -1
        }
        let before = unfinished()
        controller.exportPNG(of: map, to: folder.appendingPathComponent("gibt-es-nicht/karte.png"))
        wait { controller.benchmarkToast.hasPrefix("Export fehlgeschlagen") && !controller.benchmarkHasFileJobs }
        expect(unfinished() == before, "a failed export has left a file")
    }

    private func pictureSize(_ url: URL) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let values = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = values[kCGImagePropertyPixelWidth] as? Int, let height = values[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        return (width, height)
    }

    /// Compares every pixel of a picture made of many strips with what is drawn elsewhere, across the seams: text,
    /// photos, shadows, branches and links that go through several strips.
    private func checkSeams(_ controller: MainWindowController) {
        var map = SyntheticMindmapGenerator.generate(nodeCount: 25).document
        var images: [String: NSImage] = [:]
        guard let photo = encoded(page(576, 432), "public.png").flatMap(NSImage.init(data:)) else { return fail("no photo") }
        for (index, id) in map.nodes.keys.sorted().enumerated() where index % 3 == 0 {
            let attachment = self.attachment("naht-\(index).png")
            map = MindmapOperations.addAttachment(in: map, nodeId: id, attachment: attachment)
            images["\(map.id)/\(attachment.filename)"] = photo
        }
        expect(!map.crossLinks.isEmpty, "no links")
        let url = folder.appendingPathComponent("naht.png")
        let canvas = controller.benchmarkCanvasView
        guard let picture = ExportPicture(
            drawing: canvas.makeExportCanvasView(of: map, images: images, forStrips: true), pixelsPerStrip: 1_000_000
        ) else { return fail("no picture") }
        var problem: Error?, isDone = false
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try picture.writePNG(to: url) }
            DispatchQueue.main.async {
                if case .failure(let error) = result { problem = error }
                isDone = true
            }
        }
        // Without optimization, writing takes about 20 times as long
        wait(90) { isDone }
        expect(problem == nil, "the picture was not written: \(String(describing: problem))")

        let source = CGImageSourceCreateWithURL(url as CFURL, nil)
        let values = source.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) } as? [CFString: Any] ?? [:]
        let dpi = values[kCGImagePropertyDPIWidth] as? Double ?? 0
        expect(abs(dpi - 144) < 0.1 && values[kCGImagePropertyHasAlpha] as? Bool != true, "\(dpi) dpi, \(values)")
        guard let source = source, let image = CGImageSourceCreateImageAtIndex(
            source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        ) else { return fail("the picture cannot be read") }
        expect(image.colorSpace?.name == CGColorSpace.sRGB, "color space \(String(describing: image.colorSpace))")

        let view = canvas.makeExportCanvasView(of: map, images: images, forStrips: true)
        expect(image.width == Int(view.bounds.width * 2) && image.height == Int(view.bounds.height * 2), "\(image.width) x \(image.height)")
        let strip = 1_000_000 / image.width, block = strip * 2 / 3
        var rows = 0, most = 0, differing = 0
        for first in stride(from: 0, to: image.height, by: block) {
            autoreleasepool {
                let count = min(block, image.height - first)
                guard let context = CGContext(
                    data: nil, width: image.width, height: count, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ) else { return fail("no context") }
                context.translateBy(x: 0, y: CGFloat(count + first))
                context.scaleBy(x: 2, y: -2)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
                view.draw(CGRect(x: 0, y: CGFloat(first) / 2 - 1, width: view.bounds.width, height: CGFloat(count) / 2 + 2))
                NSGraphicsContext.restoreGraphicsState()
                guard let expected = context.makeImage(),
                      let part = image.cropping(to: CGRect(x: 0, y: first, width: image.width, height: count))
                else { return fail("no part") }
                let (old, new) = (bitmap(expected), bitmap(part)), length = image.width * 4
                old.withUnsafeBytes { old in
                    new.withUnsafeBytes { new in
                        for row in 0..<count where memcmp(old.baseAddress! + row * length, new.baseAddress! + row * length, length) != 0 {
                            differing += 1
                            for at in row * length..<(row + 1) * length { most = max(most, abs(Int(old[at]) - Int(new[at]))) }
                        }
                    }
                }
                rows += count
            }
        }
        fputs("[image-check] \(image.width) x \(image.height) in strips of \(strip) rows: \(differing) rows differ, at most by \(most)\n", stderr)
        expect(rows == image.height && image.height > strip * 5, "only \(image.height / strip) strips")
        expect(most <= 2, "strips do not fit together")
    }

    /// The app only quits once the picture is complete. It has to go on drawing for that.
    private func checkQuittingDuringExport(_ map: MindmapDocument) {
        let state = AppState()
        state.activateDemoModeForScreenshots()
        let controller = MainWindowController(state: state)
        defer { controller.benchmarkTeardown() }
        let url = folder.appendingPathComponent("beenden.png")
        controller.exportPNG(of: map, to: url)
        wait { controller.benchmarkHasFileJobs }
        var mayQuit: Bool?
        controller.prepareToQuit { mayQuit = $0 }
        expect(mayQuit == nil, "quits although a picture is being written")
        wait { mayQuit != nil }
        expect(mayQuit == true && (pictureSize(url)?.width ?? 0) > 600, "quit without a complete picture")
    }

    // MARK: - Steps

    /// Lets the app go on until something has happened, but not for ever. Never waits for a fixed time: on a slow
    /// computer, a check for something that must not happen would then pass without having seen anything.
    private func wait(_ seconds: TimeInterval = 20, line: Int = #line, until isDone: () -> Bool) {
        let end = Date(timeIntervalSinceNow: seconds)
        while !isDone() {
            guard Date() < end else { return fail("nothing happened, line \(line)") }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
    }

    /// Independent visual & behavioral invariants (F6-13: shadows downward, aspect-fit thumbnails,
    /// unclipped cross-link arches in export, demo duplicate assets, clipboard HTML/text priority).
    private func checkVisualAndBehaviorInvariants() {
        // 1. A-2 #6: Node shadows must fall downward (below box darker than above box) on screen and export.
        do {
            var doc = MindmapOperations.createMindmap(id: "shadow-check", title: "Zentrum")
            guard let child = MindmapOperations.addChild(in: doc, parentId: doc.rootId, text: "Ast") else {
                return fail("shadow child failed")
            }
            doc = child.document
            guard let sub = MindmapOperations.addChild(in: doc, parentId: child.newNodeId, text: "Schattenknoten") else {
                return fail("shadow sub failed")
            }
            doc = sub.document
            guard let subNode = doc.nodes[sub.newNodeId] else { return fail("shadow node missing") }

            func sampleExportShadow() -> (above: Double, below: Double)? {
                let view = MindmapCanvasView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
                    .makeExportCanvasView(of: doc, images: [:])
                let size = view.bounds.size
                guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
                view.cacheDisplay(in: view.bounds, to: rep)
                let scaleX = CGFloat(rep.pixelsWide) / max(1, size.width)
                let scaleY = CGFloat(rep.pixelsHigh) / max(1, size.height)
                let r = LayoutEngine.nodeRect(for: subNode)
                let box = LayoutEngine.boundingBoxIncludingCrossLinks(of: doc)
                let origin = CGPoint(x: size.width / 2 - CGFloat(box.midX), y: size.height / 2 - CGFloat(box.midY))
                let cx = Int((origin.x + CGFloat(r.midX)) * scaleX)
                let aboveY = Int((origin.y + CGFloat(r.top) - 3) * scaleY)
                let belowY = Int((origin.y + CGFloat(r.bottom) + 3) * scaleY)
                func avgLum(at y: Int) -> Double {
                    var sum = 0.0
                    var count = 0
                    for dx in -12...12 {
                        let px = max(0, min(rep.pixelsWide - 1, cx + dx))
                        let py = max(0, min(rep.pixelsHigh - 1, y))
                        if let c = rep.colorAt(x: px, y: py)?.usingColorSpace(.sRGB) {
                            sum += Double(c.redComponent * 0.2126 + c.greenComponent * 0.7152 + c.blueComponent * 0.0722)
                            count += 1
                        }
                    }
                    return count > 0 ? sum / Double(count) : 1.0
                }
                return (avgLum(at: aboveY), avgLum(at: belowY))
            }

            if let exportLum = sampleExportShadow() {
                expect(
                    exportLum.below < exportLum.above - 0.002,
                    "export shadow did not fall downward (above=\(exportLum.above), below=\(exportLum.below))"
                )
            } else {
                fail("could not sample export shadow")
            }

            // Also verify the real PNG ExportPicture path (unflipped CGContext with scaleBy y: -2).
            do {
                let pngURL = folder.appendingPathComponent("shadow-export.png")
                let exportView = MindmapCanvasView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
                    .makeExportCanvasView(of: doc, images: [:])
                if let pic = ExportPicture(drawing: exportView) {
                    var writeOk = false
                    let done = DispatchSemaphore(value: 0)
                    DispatchQueue.global(qos: .userInitiated).async {
                        writeOk = (try? pic.writePNG(to: pngURL)) != nil
                        done.signal()
                    }
                    wait { done.wait(timeout: .now()) == .success }
                    if writeOk,
                       let src = CGImageSourceCreateWithURL(pngURL as CFURL, nil),
                       let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) {
                        let rep = NSBitmapImageRep(cgImage: cg)
                        let size = exportView.bounds.size
                        let scaleX = CGFloat(rep.pixelsWide) / max(1, size.width)
                        let scaleY = CGFloat(rep.pixelsHigh) / max(1, size.height)
                        let r = LayoutEngine.nodeRect(for: subNode)
                        let box = LayoutEngine.boundingBoxIncludingCrossLinks(of: doc)
                        let origin = CGPoint(x: size.width / 2 - CGFloat(box.midX), y: size.height / 2 - CGFloat(box.midY))
                        let cx = Int((origin.x + CGFloat(r.midX)) * scaleX)
                        let aboveY = Int((origin.y + CGFloat(r.top) - 3) * scaleY)
                        let belowY = Int((origin.y + CGFloat(r.bottom) + 3) * scaleY)
                        func avgLum(_ y: Int) -> Double {
                            var s = 0.0, c = 0
                            for dx in -12...12 {
                                if let col = rep.colorAt(x: max(0, min(rep.pixelsWide - 1, cx + dx)), y: max(0, min(rep.pixelsHigh - 1, y)))?.usingColorSpace(.sRGB) {
                                    s += Double(col.redComponent * 0.2126 + col.greenComponent * 0.7152 + col.blueComponent * 0.0722)
                                    c += 1
                                }
                            }
                            return c > 0 ? s / Double(c) : 1.0
                        }
                        let aLum = avgLum(aboveY), bLum = avgLum(belowY)
                        expect(bLum < aLum - 0.002, "PNG export shadow did not fall downward (above=\(aLum), below=\(bLum))")
                    } else {
                        fail("could not render PNG export shadow")
                    }
                    try? FileManager.default.removeItem(at: pngURL)
                }
            }

            // Screen 9-slice ShadowImage directly onto white bitmap (flipped context matching canvas).
            let shadow = ShadowImage(theme: .light, radius: 10)
            let w = 240, h = 160
            if let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
            ), let gctx = NSGraphicsContext(bitmapImageRep: rep) {
                NSGraphicsContext.saveGraphicsState()
                let cg = gctx.cgContext
                cg.setFillColor(NSColor.white.cgColor)
                cg.fill(CGRect(x: 0, y: 0, width: w, height: h))
                cg.translateBy(x: 0, y: CGFloat(h))
                cg.scaleBy(x: 1, y: -1)
                let boxRect = CGRect(x: 40, y: 50, width: 160, height: 60)
                let drew = shadow.draw(around: boxRect, in: cg, alpha: 1.0)
                expect(drew, "9-slice shadow did not draw")
                cg.setFillColor(NSColor.white.cgColor)
                cg.fill(boxRect)
                NSGraphicsContext.restoreGraphicsState()
                // In NSBitmapImageRep.colorAt(x:y:), y=0 is top of image (matches flipped canvas Y!).
                let aboveC = rep.colorAt(x: 120, y: 47)?.usingColorSpace(.sRGB)
                let belowC = rep.colorAt(x: 120, y: 113)?.usingColorSpace(.sRGB)
                if let a = aboveC, let b = belowC {
                    let aLum = Double(a.redComponent)
                    let bLum = Double(b.redComponent)
                    expect(bLum < aLum - 0.003, "screen 9-slice shadow did not fall downward (above=\(aLum), below=\(bLum))")
                }
            }
        }

        // 2. F6-08: Tall solid-red portrait image must keep aspect ratio (letterbox sides stay non-red).
        do {
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let pctx = CGContext(
                    data: nil, width: 40, height: 160, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return fail("no portrait context") }
            pctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
            pctx.fill(CGRect(x: 0, y: 0, width: 40, height: 160))
            guard let cgImg = pctx.makeImage() else { return fail("no portrait image") }
            let portrait = NSImage(cgImage: cgImg, size: NSSize(width: 40, height: 160))

            var doc = MindmapOperations.createMindmap(id: "aspect-check", title: "Hochkant")
            let att = NodeAttachment(
                id: "att-p", type: .image, filename: "hochkant.png", mimeType: "image/png",
                width: 40, height: 160, alt: nil, createdAt: MindmapIdentifiers.isoTimestamp()
            )
            doc = MindmapOperations.addAttachment(in: doc, nodeId: doc.rootId, attachment: att)
            let exportView = MindmapCanvasView(frame: NSRect(x: 0, y: 0, width: 640, height: 420))
                .makeExportCanvasView(of: doc, images: ["aspect-check/hochkant.png": portrait])
            if let rep = exportView.bitmapImageRepForCachingDisplay(in: exportView.bounds),
               let root = doc.nodes[doc.rootId] {
                exportView.cacheDisplay(in: exportView.bounds, to: rep)
                let box = LayoutEngine.boundingBoxIncludingCrossLinks(of: doc)
                let origin = CGPoint(x: exportView.bounds.width / 2 - CGFloat(box.midX), y: exportView.bounds.height / 2 - CGFloat(box.midY))
                let rootRect = CGRect(LayoutEngine.nodeRect(for: root)).offsetBy(dx: origin.x, dy: origin.y)
                if let thumb = NodeGeometry(node: root, depth: 0, rect: rootRect).thumbnail {
                    let sx = CGFloat(rep.pixelsWide) / exportView.bounds.width
                    let sy = CGFloat(rep.pixelsHigh) / exportView.bounds.height
                    let midC = rep.colorAt(x: Int(thumb.midX * sx), y: Int(thumb.midY * sy))?.usingColorSpace(.sRGB)
                    let leftC = rep.colorAt(x: Int((thumb.minX + 8) * sx), y: Int(thumb.midY * sy))?.usingColorSpace(.sRGB)
                    let rightC = rep.colorAt(x: Int((thumb.maxX - 8) * sx), y: Int(thumb.midY * sy))?.usingColorSpace(.sRGB)
                    expect((midC?.redComponent ?? 0) > 0.8 && (midC?.greenComponent ?? 1) < 0.2, "portrait image center not red")
                    expect(abs((leftC?.redComponent ?? 1) - (leftC?.greenComponent ?? 0)) < 0.12, "portrait image stretched into left side")
                    expect(abs((rightC?.redComponent ?? 1) - (rightC?.greenComponent ?? 0)) < 0.12, "portrait image stretched into right side")
                }
            }
        }

        // 3. F6-11: Cross-link arch with label above nodes is not clipped at top of export.
        do {
            var doc = MindmapOperations.createMindmap(id: "arch-check", title: "Mitte")
            guard let right = MindmapOperations.addChild(in: doc, parentId: doc.rootId, text: "Rechts") else {
                return fail("arch right failed")
            }
            doc = right.document
            guard let left = MindmapOperations.addChild(in: doc, parentId: doc.rootId, text: "Links") else {
                return fail("arch left failed")
            }
            doc = left.document
            guard let linked = MindmapOperations.addCrossLink(
                in: doc, fromId: left.newNodeId, toId: right.newNodeId, label: "Beziehung"
            ) else {
                return fail("arch cross-link failed")
            }
            doc = linked.document
            let nodesOnly = LayoutEngine.boundingBox(of: doc)
            let withLinks = LayoutEngine.boundingBoxIncludingCrossLinks(of: doc)
            expect(withLinks.top < nodesOnly.top - 40, "cross-link arch bounds did not extend above nodes")
            let exportView = MindmapCanvasView(frame: NSRect(x: 0, y: 0, width: 640, height: 420))
                .makeExportCanvasView(of: doc, images: [:])
            expect(exportView.bounds.height >= CGFloat(withLinks.height) + 120, "export canvas too small for cross-link arch")
        }

        // 4. F6-01: Demo duplicate copies attached asset bytes to new map id.
        do {
            let store = DemoStore()
            if let first = store.listMaps().first, var doc = store.getMap(id: first.id) {
                let bytes = Data([0x89, 0x50, 0x4E, 0x47, 0x01, 0x02])
                let att = NodeAttachment(
                    id: "att-dup", type: .image, filename: "dup-check.png", mimeType: "image/png",
                    width: 40, height: 40, alt: nil, createdAt: MindmapIdentifiers.isoTimestamp()
                )
                doc = MindmapOperations.addAttachment(in: doc, nodeId: doc.rootId, attachment: att)
                _ = store.saveMap(doc)
                store.saveAssetData(mapId: first.id, filename: "dup-check.png", data: bytes)
                if let copy = store.duplicateMap(id: first.id) {
                    expect(store.loadAssetData(mapId: copy.id, filename: "dup-check.png") == bytes, "demo duplicate lost image bytes")
                } else {
                    fail("demo duplicate failed")
                }
            }
        }

        // 5. F6-09: Clipboard HTML image-only vs table/text priority.
        do {
            let pb = NSPasteboard.withUniqueName()
            pb.clearContents()
            pb.setString("https://example.com/bild.png", forType: .string)
            pb.setString("<html><body><img src=\"https://example.com/bild.png\"></body></html>", forType: .html)
            expect(ImageImport.prefersImageOverText(pb), "HTML-only img should prefer image over URL text")

            pb.clearContents()
            pb.setString("logo.png", forType: .string)
            pb.setString("<table><tr><td>logo.png</td></tr></table>", forType: .html)
            expect(!ImageImport.prefersImageOverText(pb), "HTML table cell should prefer text over preview image")
        }
    }

    private func expect(_ isTrue: Bool, _ message: String) {
        checks += 1
        if !isTrue { fail(message) }
    }

    private func fail(_ message: String) {
        failures += 1
        fputs("ERROR: [image-check] \(message)\n", stderr)
    }
}

/// Answers requests inside the app, nothing goes to the network.
private final class FakeAssetServer: URLProtocol {
    static var files: [String: Data] = [:]
    static var requests: [String: Int] = [:]
    /// The server itself says that these do not exist any more.
    static var gone: Set<String> = []
    /// Seconds until an answer comes.
    static var delay = 0.0
    /// Nobody answers, and after `delay` the time is up.
    static var isAway = false
    /// Of the files whose names begin with `counted`.
    static var mostAtOnce = 0
    static var counted = ""
    private static var running = 0

    static func client(_ address: String) -> MindmapAPIClient? {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeAssetServer.self]
        return MindmapAPIClient(baseURLString: address, session: URLSession(configuration: configuration))
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        DispatchQueue.main.async {
            let name = url.lastPathComponent
            Self.requests[name, default: 0] += 1
            Self.running += name.hasPrefix(Self.counted) ? 1 : 0
            Self.mostAtOnce = max(Self.mostAtOnce, Self.running)
            if Self.delay > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.delay) { self.answer(url, name) }
            } else {
                self.answer(url, name)
            }
        }
    }

    private func answer(_ url: URL, _ name: String) {
        Self.running -= name.hasPrefix(Self.counted) ? 1 : 0
        guard !Self.isAway else {
            client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
            return
        }
        let data = Self.files[name]
        guard let response = HTTPURLResponse(
            url: url, statusCode: data == nil ? 404 : 200, httpVersion: nil, headerFields: nil
        ) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let missing = Self.gone.contains(name) ? #"{"error":"not_found","message":""}"# : "{}"
        client?.urlProtocol(self, didLoad: data ?? Data(missing.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class SilentTransport: MapTransport {
    func save(_ map: EncodedMap, basedOn base: SavedVersion, completion: @escaping Completion) {}
    func create(_ map: EncodedMap, copiedFrom sourceMapId: String?, completion: @escaping Completion) {}
    func load(mapId: String, completion: @escaping Completion) {}
}
#endif
