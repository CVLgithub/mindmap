import Foundation

/// How many pixels a picture needs.
public enum PixelSize {
    /// Long side for decoding a photo of `width` x `height` pixels that is shown on `area`. The map stretches every
    /// photo onto the same wide area, so a narrow one needs a longer long side to have enough pixels across.
    /// Never more than the photo has, and never more than `atMost`.
    public static func longSide(
        width: Double, height: Double, covering area: (width: Double, height: Double), atLeast: Int, atMost: Int
    ) -> Int {
        guard width >= 1, height >= 1 else { return 1 }
        let long = max(width, height)
        let needed = (max(area.width / width, area.height / height) * long).rounded(.up)
        return max(1, Int(min(long.rounded(), Double(atMost), max(Double(atLeast), needed))))
    }

    /// Hardly any program opens larger pictures.
    public static let exportLimit: Double = 600_000_000

    /// An exported picture has twice as many pixels as points, which a map with 1000 nodes can still have. A larger one
    /// gets fewer.
    public static func export(
        width: Double, height: Double, atMost limit: Double = exportLimit
    ) -> (width: Int, height: Int, isReduced: Bool) {
        let factor = (limit / max(1, width * height)).squareRoot()
        guard factor < 2 else {
            return (max(1, Int((width * 2).rounded())), max(1, Int((height * 2).rounded())), false)
        }
        return (max(1, Int(width * factor)), max(1, Int(height * factor)), true)
    }

    /// Fits an image of `imageWidth` x `imageHeight` centered inside `box` while preserving its aspect ratio (`object-fit: contain`).
    public static func aspectFit(imageWidth: Double, imageHeight: Double, in box: CanvasRect) -> CanvasRect {
        guard imageWidth > 0, imageHeight > 0, box.width > 0, box.height > 0 else { return box }
        let scale = min(box.width / imageWidth, box.height / imageHeight)
        let w = imageWidth * scale
        let h = imageHeight * scale
        let x = box.left + (box.width - w) / 2
        let y = box.top + (box.height - h) / 2
        return CanvasRect(left: x, top: y, right: x + w, bottom: y + h)
    }
}
