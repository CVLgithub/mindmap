import AppKit
import MindmapCore

/// Writes a map as a picture. It can have 600 million pixels, that would be 2.4 GB. So only a strip of it is ever in
/// memory: it is drawn, goes into the file, and the next one is drawn over it.
final class ExportPicture {
    /// The map is so large that it has fewer than two pixels per point.
    let isReduced: Bool
    private let width: Int
    private let height: Int
    /// Belongs to the main thread, as every view.
    private var view: MindmapCanvasView?
    private let size: CGSize
    private let context: CGContext

    /// `view` is as large as the map and is not shown anywhere.
    init?(drawing view: MindmapCanvasView, atMost limit: Double = PixelSize.exportLimit, pixelsPerStrip: Int = 20_000_000) {
        size = view.bounds.size
        guard size.width > 0, size.height > 0 else { return nil }
        (width, height, isReduced) = PixelSize.export(width: Double(size.width), height: Double(size.height), atMost: limit)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(
            data: nil, width: width, height: min(height, max(1, pixelsPerStrip / width)), bitsPerComponent: 8,
            bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        self.context = context
        view.isDrawnInStrips = true
        self.view = view
    }

    /// Takes a while and belongs in the background. The main thread only draws and is free between two strips.
    /// What lies at `target` stays until the new file is complete. Works once.
    func writePNG(to target: URL) throws {
        defer { DispatchQueue.main.sync { view = nil } }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png", isDirectory: false)
        try LocalStorage.create(file) { write in
            let writer = try PNGWriter(
                width: width, height: height, pixelsPerPoint: Double(width) / Double(size.width), output: write
            )
            for first in stride(from: 0, to: height, by: context.height) {
                DispatchQueue.main.sync { autoreleasepool { draw(from: first) } }
                guard let data = context.data else { throw CocoaError(.fileWriteUnknown) }
                try writer.append(data, bytesPerRow: context.bytesPerRow, rows: min(context.height, height - first))
            }
            try writer.finish()
        }
        try LocalStorage.place(file, at: target)
    }

    /// Fills the strip with the rows of the picture from `first` on.
    private func draw(from first: Int) {
        guard let view = view else { return }
        let before = NSAppearance.current
        NSAppearance.current = view.appearance
        NSGraphicsContext.saveGraphicsState()
        context.saveGState()
        // The canvas is flipped, a bitmap context is not. Moved by whole pixels, so that nothing changes at a seam.
        context.translateBy(x: 0, y: CGFloat(context.height + first))
        let scale = CGSize(width: CGFloat(width) / size.width, height: CGFloat(height) / size.height)
        context.scaleBy(x: scale.width, y: -scale.height)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        let rows = CGRect(x: 0, y: CGFloat(first) / scale.height, width: size.width, height: CGFloat(context.height) / scale.height)
        view.draw(rows.insetBy(dx: 0, dy: -1))
        context.restoreGState()
        context.flush()
        NSGraphicsContext.restoreGraphicsState()
        NSAppearance.current = before
    }
}
