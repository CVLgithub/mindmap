import AppKit
import MindmapCore
import QuartzCore

/// Short, interruptible Core Animation movements matching `paperless-mac/Sources/PaperlessMac/Theme/Motion.swift`.
/// The final layout is in place at once and can be used; only the way there is shown by the window server,
/// without another layout pass or redraw. Every movement can be turned around mid-flight from `presentation()`.
enum Motion {
    /// Changes of colour and shadow.
    static let duration: TimeInterval = 0.18
    /// Things that appear and leave.
    static let fadeDuration: TimeInterval = 0.14
    private static let poseKeyPath = "transform"

    #if DEBUG
    /// Test override for self-checks verifying Reduce Motion behaviour.
    static var forcedReduced: Bool?
    #endif

    /// "Bewegung reduzieren" in macOS System Preferences.
    static var isReduced: Bool {
        #if DEBUG
        if let forced = forcedReduced { return forced }
        #endif
        return GlassEnvironment.isMotionReduced
    }

    // MARK: - Springs

    private final class Run: NSObject {
        let run: SpringRun
        init(_ run: SpringRun) { self.run = run }
    }

    private static let runKey = "mindmapSpringRun"

    private static func key(_ keyPath: String) -> String { "motion.\(keyPath)" }

    private static func run(of layer: CALayer, _ keyPath: String) -> SpringRun? {
        (layer.animation(forKey: key(keyPath))?.value(forKey: runKey) as? Run)?.run
    }

    private static func add(
        _ run: SpringRun,
        to layer: CALayer,
        _ keyPath: String,
        from: Any,
        to: Any,
        stays: Bool,
        completion: (() -> Void)?
    ) {
        let animation = CASpringAnimation(keyPath: keyPath)
        animation.mass = 1
        animation.stiffness = CGFloat(run.spring.stiffness)
        animation.damping = CGFloat(run.spring.friction)
        animation.initialVelocity = CGFloat(run.speed)
        animation.duration = run.duration
        animation.fromValue = from
        animation.toValue = to
        if stays {
            animation.fillMode = .forwards
            animation.isRemovedOnCompletion = false
        }
        animation.setValue(Run(run), forKey: runKey)
        CATransaction.begin()
        CATransaction.setCompletionBlock(completion)
        layer.add(animation, forKey: key(keyPath))
        CATransaction.commit()
    }

    /// Currently visible numeric value of an animating property, if one is running.
    static func visibleValue(of layer: CALayer, _ keyPath: String) -> CGFloat? {
        guard run(of: layer, keyPath) != nil,
              let shown = layer.presentation()?.value(forKeyPath: keyPath) as? NSNumber else {
            return nil
        }
        return CGFloat(shown.doubleValue)
    }

    /// Springs a numeric layer property to the value it already has.
    static func spring(
        _ layer: CALayer,
        _ keyPath: String,
        from start: CGFloat,
        to end: CGFloat,
        with spring: Spring,
        completion: (() -> Void)? = nil
    ) {
        guard !isReduced else {
            layer.removeAnimation(forKey: key(keyPath))
            completion?()
            return
        }
        let former = run(of: layer, keyPath)
        var visible = Double(start)
        if former != nil, let shown = layer.presentation()?.value(forKeyPath: keyPath) as? NSNumber {
            visible = shown.doubleValue
        }
        guard abs(visible - Double(end)) > 0.01 else {
            layer.removeAnimation(forKey: key(keyPath))
            completion?()
            return
        }
        let next = SpringRun.next(
            after: former,
            visible: [visible],
            to: [Double(end)],
            at: CACurrentMediaTime(),
            spring: spring
        )
        add(next, to: layer, keyPath, from: visible, to: Double(end), stays: false, completion: completion)
    }

    /// Springs a layer from its old frame to the frame it already has.
    static func springFrame(_ layer: CALayer, from old: CGRect, with spring: Spring) {
        springFrame(layer, from: old, to: layer.frame, with: spring)
    }

    static func springFrame(_ layer: CALayer, from old: CGRect, to new: CGRect, with spring: Spring) {
        let anchor = layer.anchorPoint
        self.spring(layer, "bounds.size.width", from: old.width, to: new.width, with: spring)
        self.spring(layer, "bounds.size.height", from: old.height, to: new.height, with: spring)
        self.spring(
            layer,
            "position.x",
            from: old.minX + anchor.x * old.width,
            to: new.minX + anchor.x * new.width,
            with: spring
        )
        self.spring(
            layer,
            "position.y",
            from: old.minY + anchor.y * old.height,
            to: new.minY + anchor.y * new.height,
            with: spring
        )
    }

    /// Springs a layer's transform relative to its resting frame.
    static func spring(
        _ layer: CALayer,
        from start: SpringPose,
        isSeen: Bool = false,
        to end: SpringPose = .atRest,
        shift: CGPoint = .zero,
        stays: Bool = false,
        with spring: Spring,
        completion: (() -> Void)? = nil
    ) {
        guard !isReduced else {
            layer.removeAnimation(forKey: key(poseKeyPath))
            completion?()
            return
        }
        let former = run(of: layer, poseKeyPath)
        var visible = start
        if former != nil, !isSeen, let shown = layer.presentation()?.transform {
            visible = SpringPose(scale: Double(shown.m11), x: Double(shown.m41), y: Double(shown.m42))
        }
        visible = SpringPose(scale: visible.scale, x: visible.x + Double(shift.x), y: visible.y + Double(shift.y))
        guard visible != end || stays else {
            layer.removeAnimation(forKey: key(poseKeyPath))
            completion?()
            return
        }
        let next = SpringRun.next(
            after: former,
            visible: visible.numbers,
            to: end.numbers,
            at: CACurrentMediaTime(),
            spring: spring
        )
        add(
            next,
            to: layer,
            poseKeyPath,
            from: NSValue(caTransform3D: visible.transform),
            to: NSValue(caTransform3D: end.transform),
            stays: stays,
            completion: completion
        )
    }

    /// True if any `motion.*` animation is currently running on `layer`.
    static func isMoving(_ layer: CALayer?) -> Bool {
        guard let keys = layer?.animationKeys() else { return false }
        return keys.contains { $0.hasPrefix("motion.") }
    }

    /// True if `layer` or any sublayer has a running `motion.*` animation.
    static func isAnyMoving(in layer: CALayer?) -> Bool {
        guard let layer = layer else { return false }
        if isMoving(layer) { return true }
        return (layer.sublayers ?? []).contains { isAnyMoving(in: $0) }
    }

    static func stop(_ layer: CALayer?) {
        guard let layer = layer, let keys = layer.animationKeys() else { return }
        for k in keys where k.hasPrefix("motion.") {
            layer.removeAnimation(forKey: k)
        }
    }

    // MARK: - Fades

    static func fade(
        _ layer: CALayer,
        from start: CGFloat,
        to end: CGFloat,
        delay: TimeInterval = 0,
        duration: TimeInterval = fadeDuration,
        completion: (() -> Void)? = nil
    ) {
        let k = self.key("opacity")
        let visible = layer.animation(forKey: k) == nil ? start : CGFloat(layer.presentation()?.opacity ?? Float(start))
        guard !isReduced, visible != end else {
            layer.removeAnimation(forKey: k)
            completion?()
            return
        }
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = visible
        animation.toValue = end
        animation.duration = duration * TimeInterval(max(0.3, min(1, abs(end - visible))))
        if delay > 0 {
            animation.beginTime = CACurrentMediaTime() + delay
            animation.fillMode = .backwards
        }
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        CATransaction.begin()
        CATransaction.setCompletionBlock(completion)
        layer.add(animation, forKey: k)
        CATransaction.commit()
    }

    static func stopFade(_ layer: CALayer?) {
        layer?.removeAnimation(forKey: key("opacity"))
    }

    static func fadeIn(_ view: NSView, from start: CGFloat = 0) {
        guard view.window != nil, let layer = view.layer else { return }
        fade(layer, from: start, to: 1)
    }

    // MARK: - Views

    /// The place of a view has just changed horizontally by `-x`; it glides there from where it is seen.
    static func glide(_ view: NSView, fromX x: CGFloat, with spring: Spring) {
        guard view.window != nil, let layer = view.layer else { return }
        self.spring(layer, from: .atRest, shift: CGPoint(x: x, y: 0), with: spring)
    }

    static func upwards(_ points: CGFloat, for view: NSView) -> CGFloat {
        view.superview?.isFlipped == true ? -points : points
    }

    static func pose(of view: NSView, scale: Double, offset: CGPoint = .zero) -> SpringPose {
        .centered(
            scale: scale,
            x: Double(offset.x),
            y: Double(upwards(offset.y, for: view)),
            size: view.bounds.size,
            anchor: view.layer?.anchorPoint ?? .zero
        )
    }
}

private extension SpringPose {
    var numbers: [Double] { [scale, x, y] }
    var transform: CATransform3D {
        var matrix = CATransform3DMakeScale(CGFloat(scale), CGFloat(scale), 1)
        matrix.m41 = CGFloat(x)
        matrix.m42 = CGFloat(y)
        return matrix
    }
}
