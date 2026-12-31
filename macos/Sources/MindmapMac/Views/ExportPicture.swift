import AppKit
import ImageIO
import MindmapCore

/// The pixels of an exported map. There can be 400 MB of them, so they are never copied: `NSBitmapImageRep` would
/// do that before it writes a file.
final class ExportPicture {
    /// The map is so large that it has fewer than two pixels per point.
    let isReduced: Bool
    /// One unit is one point of the map.
    let context: CGContext
    private let pixelsPerPoint: Double

    init?(size: CGSize) {
        let pixels = PixelSize.export(width: Double(size.width), height: Double(size.height))
        guard size.width > 0, size.height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(
            data: nil, width: pixels.width, height: pixels.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.scaleBy(x: CGFloat(pixels.width) / size.width, y: CGFloat(pixels.height) / size.height)
        self.context = context
        isReduced = pixels.isReduced
        pixelsPerPoint = Double(pixels.width) / Double(size.width)
    }

    /// Parts of `bounds` one below the other, each a whole number of pixels high. With more of them, long lines are
    /// calculated more often. With fewer, Core Graphics needs more memory next to the picture while it draws.
    func strips(of bounds: CGRect) -> [CGRect] {
        let count = 4
        let rows = (0...count).map { CGFloat(context.height * $0 / count) * bounds.height / CGFloat(context.height) }
        return zip(rows, rows.dropFirst()).map {
            CGRect(x: bounds.minX, y: bounds.minY + $0, width: bounds.width, height: $1 - $0)
        }
    }

    /// What lies at `target` stays until the new file is complete.
    func writePNG(to target: URL) throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png", isDirectory: false)
        let isWritten: Bool = autoreleasepool {
            guard let data = context.data, let space = context.colorSpace, let provider = CGDataProvider(
                dataInfo: nil, data: data, size: context.bytesPerRow * context.height, releaseData: { _, _, _ in }
            ), let image = CGImage(
                width: context.width, height: context.height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: context.bytesPerRow, space: space, bitmapInfo: context.bitmapInfo, provider: provider,
                decode: nil, shouldInterpolate: false, intent: .defaultIntent
            ), let output = CGImageDestinationCreateWithURL(file as CFURL, "public.png" as CFString, 1, nil) else { return false }
            // Other programs show the picture as large as the map.
            let dpi = 72 * pixelsPerPoint
            CGImageDestinationAddImage(output, image, [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary)
            return CGImageDestinationFinalize(output)
        }
        // The image only borrows the pixels of the context.
        try withExtendedLifetime(context) {
            guard isWritten else {
                try? FileManager.default.removeItem(at: file)
                throw CocoaError(.fileWriteUnknown)
            }
            try LocalStorage.place(file, at: target)
        }
    }
}
