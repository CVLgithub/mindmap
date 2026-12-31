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
}
