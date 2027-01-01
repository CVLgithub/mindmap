import AppKit
import ImageIO
import MindmapCore

/// Reads image files and images from the clipboard and brings them into a format the server and all other
/// apps can show. A photo takes a noticeable time, so all of this belongs on `queue`.
enum ImageImport {
    static let queue = DispatchQueue(label: "de.cvl.mindmap-mac.image-import", qos: .userInitiated)

    struct Prepared {
        let data: Data
        let filename: String
        let mimeType: String
        /// Nil for SVG files.
        let size: NSSize?
    }

    static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "gif", "heic", "heif", "svg", "tiff", "tif", "bmp"
    ]

    /// Image files copied in Finder (F6-09). Only the main queue may read the clipboard.
    static func imageFileURLs(from pasteboard: NSPasteboard) -> [URL] {
        guard let urls = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] else { return [] }
        return urls.filter { $0.isFileURL && imageExtensions.contains($0.pathExtension.lowercased()) }
    }

    /// True when the clipboard HTML contains only an `<img>` tag (browser "Copy Image") without visible text (F6-09).
    static func prefersImageOverText(_ pasteboard: NSPasteboard) -> Bool {
        guard let html = pasteboard.string(forType: .html), !html.isEmpty else { return false }
        let lowered = html.lowercased()
        guard lowered.contains("<img") else { return false }
        var stripped = html.replacingOccurrences(of: "<!--[\\s\\S]*?-->", with: "", options: .regularExpression)
        stripped = stripped.replacingOccurrences(
            of: "<(style|script|title)\\b[\\s\\S]*?</\\1>",
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
        stripped = stripped.replacingOccurrences(of: "<[^>]*>|&nbsp;", with: "", options: [.regularExpression, .caseInsensitive])
        return stripped.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func read(_ url: URL) -> Prepared? {
        assert(!Thread.isMainThread)
        return autoreleasepool {
            guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
            let name = url.lastPathComponent
            let base = url.deletingPathExtension().lastPathComponent
            switch url.pathExtension.lowercased() {
            case "svg":
                return Prepared(data: data, filename: name, mimeType: "image/svg+xml", size: nil)
            case "heic", "heif":
                return converted(data, to: "public.jpeg").flatMap { prepared($0, "\(base).jpg", "image/jpeg") }
            case "tiff", "tif", "bmp":
                return converted(data, to: "public.png").flatMap { prepared($0, "\(base).png", "image/png") }
            case "jpg", "jpeg": return prepared(data, name, "image/jpeg")
            case "webp": return prepared(data, name, "image/webp")
            case "gif": return prepared(data, name, "image/gif")
            default: return prepared(data, name, "image/png")
            }
        }
    }

    enum Clipboard {
        case png(Data)
        case tiff(Data)

        /// Only the main queue may read the clipboard.
        init?(_ pasteboard: NSPasteboard) {
            if let png = pasteboard.data(forType: .png), !png.isEmpty {
                self = .png(png)
            } else if let tiff = pasteboard.data(forType: .tiff), !tiff.isEmpty {
                self = .tiff(tiff)
            } else {
                return nil
            }
        }
    }

    static func read(_ clipboard: Clipboard) -> Prepared? {
        assert(!Thread.isMainThread)
        return autoreleasepool {
            let png: Data?
            switch clipboard {
            case .png(let data): png = data
            case .tiff(let data): png = converted(data, to: "public.png")
            }
            return png.flatMap { prepared($0, "zwischenablage.png", "image/png") }
        }
    }

    private static func prepared(_ data: Data, _ filename: String, _ mimeType: String) -> Prepared? {
        guard let size = NSImage(data: data)?.size, size.width > 0, size.height > 0 else { return nil }
        return Prepared(data: data, filename: filename, mimeType: mimeType, size: size)
    }

    /// The picture alone, upright and without the rest of the file: a photo also knows where it was taken.
    private static func converted(_ data: Data, to type: String) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (info[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (info[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(width, height)
              ] as CFDictionary) else { return nil }
        let result = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(result, type as CFString, 1, nil) else { return nil }
        var properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.88]
        // Screenshots of a Retina display say here that they are only half as large.
        for key in [kCGImagePropertyDPIWidth, kCGImagePropertyDPIHeight] { properties[key] = info[key] }
        CGImageDestinationAddImage(target, image, properties as CFDictionary)
        return CGImageDestinationFinalize(target) ? result as Data : nil
    }
}
