import Foundation

/// Pure geometry helpers for canvas camera, zoom steps, panning bounds, reveal and toolbar placement.
/// Matches DESIGN.md §4.1, D-02, S5-09, S6-02 and S6-11.
public enum CameraMath {
    public static let fitMinZoom: Double = 0.10
    public static let manualMinZoom: Double = 0.25
    public static let manualMaxZoom: Double = 3.0
    public static let initialMinZoom: Double = 0.60
    public static let jumpMinZoom: Double = 0.75
    public static let zoomSteps: [Double] = [0.25, 0.50, 0.75, 1.0, 1.25, 1.50, 2.0, 3.0]

    public struct Camera: Equatable {
        public var origin: CanvasPoint
        public var zoom: Double

        public init(origin: CanvasPoint, zoom: Double) {
            self.origin = origin
            self.zoom = zoom
        }
    }

    public struct Insets: Equatable {
        public var top: Double
        public var left: Double
        public var bottom: Double
        public var right: Double

        public init(top: Double, left: Double, bottom: Double, right: Double) {
            self.top = top
            self.left = left
            self.bottom = bottom
            self.right = right
        }
    }

    /// Manual zoom-in step: from below 25% steps up to 25% (the next defined step), then climbs through `zoomSteps`.
    public static func stepZoomIn(from current: Double) -> Double {
        return zoomSteps.first(where: { $0 > current + 0.005 }) ?? manualMaxZoom
    }

    /// Manual zoom-out step: from at or below 25% does nothing (keeps current zoom, matching D-02).
    public static func stepZoomOut(from current: Double) -> Double {
        if current <= manualMinZoom + 0.005 { return current }
        return zoomSteps.reversed().first(where: { $0 < current - 0.005 }) ?? manualMinZoom
    }

    /// Smooth clamped factor for trackpad pinch/⌘+scroll, or 10% step per discrete mouse wheel notch.
    public static func wheelZoomFactor(deltaY: Double, hasPreciseDeltas: Bool) -> Double {
        guard deltaY != 0 else { return 1.0 }
        if hasPreciseDeltas {
            let factor = exp(deltaY * 0.01)
            return max(0.8, min(1.25, factor))
        }
        return deltaY > 0 ? 1.1 : (1.0 / 1.1)
    }

    /// "Einpassen" (⇧1): fits the whole map, allowed down to 10% so large maps are completely visible.
    public static func fitCamera(
        bounds box: CanvasRect,
        viewport: CanvasSize,
        insets: Insets,
        padding: Double = 36,
        maxScale: Double = 1.25
    ) -> Camera {
        let availW = max(120, viewport.width - insets.left - insets.right - padding * 2)
        let availH = max(120, viewport.height - insets.top - insets.bottom - padding * 2)
        let boxW = max(120, box.width)
        let boxH = max(80, box.height)
        let rawScale = min(availW / boxW, availH / boxH)
        let zoom = max(fitMinZoom, min(maxScale, rawScale))

        let centerX = insets.left + (viewport.width - insets.left - insets.right) / 2
        let centerY = insets.top + (viewport.height - insets.top - insets.bottom) / 2
        let origin = CanvasPoint(
            x: centerX - box.midX * zoom,
            y: centerY - box.midY * zoom
        )
        return Camera(origin: origin, zoom: zoom)
    }

    /// First view when opening a map (D-02 / S6-11):
    /// fits the whole map if that is at least 60%, otherwise opens at 60% centered on the root node.
    /// - Parameter docBounds: `LayoutEngine.boundingBox(of: doc)` if already known.
    public static func initialCamera(
        for doc: MindmapDocument,
        docBounds: CanvasRect? = nil,
        viewport: CanvasSize,
        insets: Insets,
        padding: Double = 36
    ) -> Camera {
        let box = docBounds ?? LayoutEngine.boundingBox(of: doc)
        let fit = fitCamera(bounds: box, viewport: viewport, insets: insets, padding: padding, maxScale: 1.0)
        if fit.zoom >= initialMinZoom {
            return fit
        }
        let zoom = initialMinZoom
        let rootPos = doc.nodes[doc.rootId]?.position ?? .zero
        let centerX = insets.left + (viewport.width - insets.left - insets.right) / 2
        let centerY = insets.top + (viewport.height - insets.top - insets.bottom) / 2
        return Camera(
            origin: CanvasPoint(x: centerX - rootPos.x * zoom, y: centerY - rootPos.y * zoom),
            zoom: zoom
        )
    }

    /// Minimal camera adjustment so `nodeRect` (in world coordinates) sits inside the free viewport area
    /// with `margin` points clearance. Returns `nil` if already fully visible and zoom >= `minZoom`.
    public static func revealCamera(
        current: Camera,
        nodeRect: CanvasRect,
        viewport: CanvasSize,
        insets: Insets,
        margin: Double = 24,
        minZoom: Double = 0
    ) -> Camera? {
        let targetZoom = max(current.zoom, minZoom)
        let areaLeft = insets.left + margin
        let areaRight = max(areaLeft + 40, viewport.width - insets.right - margin)
        let areaTop = insets.top + margin
        let areaBottom = max(areaTop + 40, viewport.height - insets.bottom - margin)

        // Screen center of the node at current camera
        let screenCenterX = nodeRect.midX * current.zoom + current.origin.x
        let screenCenterY = nodeRect.midY * current.zoom + current.origin.y
        let halfW = (nodeRect.width * targetZoom) / 2
        let halfH = (nodeRect.height * targetZoom) / 2

        let dx = shiftInto(from: screenCenterX - halfW, to: screenCenterX + halfW, min: areaLeft, max: areaRight)
        let dy = shiftInto(from: screenCenterY - halfH, to: screenCenterY + halfH, min: areaTop, max: areaBottom)

        if abs(targetZoom - current.zoom) < 0.0001 && abs(dx) < 0.5 && abs(dy) < 0.5 {
            return nil
        }

        let newOriginX = screenCenterX + dx - nodeRect.midX * targetZoom
        let newOriginY = screenCenterY + dy - nodeRect.midY * targetZoom
        return Camera(origin: CanvasPoint(x: newOriginX, y: newOriginY), zoom: targetZoom)
    }

    private static func shiftInto(from: Double, to: Double, min: Double, max: Double) -> Double {
        if to - from > max - min {
            return min - from
        }
        if from < min { return min - from }
        if to > max { return max - to }
        return 0
    }

    /// Keeps at least `minVisible` points of the map bounding box inside the viewport so panning never loses the map.
    public static func clampOrigin(
        _ origin: CanvasPoint,
        zoom: Double,
        docBounds: CanvasRect,
        viewport: CanvasSize,
        minVisible: Double = 80
    ) -> CanvasPoint {
        let mapLeft = docBounds.left * zoom
        let mapRight = docBounds.right * zoom
        let mapTop = docBounds.top * zoom
        let mapBottom = docBounds.bottom * zoom
        let keepX = min(minVisible, max(24, (mapRight - mapLeft) * 0.5))
        let keepY = min(minVisible, max(24, (mapBottom - mapTop) * 0.5))

        // Require origin.x + mapRight >= keepX AND origin.x + mapLeft <= viewport.width - keepX
        let minOriginX = keepX - mapRight
        let maxOriginX = viewport.width - keepX - mapLeft
        let clampedX = minOriginX <= maxOriginX
            ? max(minOriginX, min(maxOriginX, origin.x))
            : (minOriginX + maxOriginX) / 2

        let minOriginY = keepY - mapBottom
        let maxOriginY = viewport.height - keepY - mapTop
        let clampedY = minOriginY <= maxOriginY
            ? max(minOriginY, min(maxOriginY, origin.y))
            : (minOriginY + maxOriginY) / 2

        return CanvasPoint(x: clampedX, y: clampedY)
    }

    /// Fixed horizontal center of the bottom floating toolbar (S6-02):
    /// `max(windowWidth / 2, sidebarRightEdge + 10 + toolbarWidth / 2)`, independent of sidebar state.
    public static func toolbarCenterX(
        windowWidth: Double,
        toolbarWidth: Double,
        sidebarOccupiedWidth: Double = 250,
        clearance: Double = 10
    ) -> Double {
        let minCenter = sidebarOccupiedWidth + clearance + toolbarWidth / 2
        return max(windowWidth / 2, minCenter)
    }
}
