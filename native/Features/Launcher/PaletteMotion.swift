import AppKit
import QuartzCore

/// Animate presentation layers only. Layout, focus and hit testing are ready immediately.
@MainActor enum PaletteMotion {
    enum Effect { case opening, entering, returning, detail, expanding, collapsing }
    private static let key = "palette.appearance"
    static var enabled: Bool { !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    static func cancel(_ view: NSView) {
        view.layer?.removeAnimation(forKey: key)
    }

    static func show(_ view: NSView, _ effect: Effect) {
        cancel(view)
        guard enabled, view.window?.isVisible == true, !view.isHiddenOrHasHiddenAncestor,
              let layer = view.layer, !layer.bounds.isEmpty else { return }

        let scale: CGFloat, offset: CGFloat, duration: Double, initialOpacity: Float
        switch effect {
        case .opening:    (scale, offset, duration, initialOpacity) = (0.95,  14, 0.24, 0.18)
        case .entering:   (scale, offset, duration, initialOpacity) = (1.04,  6, 0.23, 0)
        case .returning:  (scale, offset, duration, initialOpacity) = (0.955, -4, 0.22, 0)
        case .detail:     (scale, offset, duration, initialOpacity) = (0.98,   8, 0.19, 0.40)
        case .expanding:  (scale, offset, duration, initialOpacity) = (0.89,   0, 0.28, 0.17)
        case .collapsing: (scale, offset, duration, initialOpacity) = (1.06,   0, 0.24, 0.22)
        }

        // AppKit uses different layer anchors for flipped views and hosting views.
        // Scale around the visual center without mutating those anchors or the view's frame.
        var start = CATransform3DMakeScale(scale, scale, 1)
        start.m41 = (0.5 - layer.anchorPoint.x) * layer.bounds.width * (1 - scale)
        start.m42 = (0.5 - layer.anchorPoint.y) * layer.bounds.height * (1 - scale) + offset
        let transform = CABasicAnimation(keyPath: "transform")
        transform.fromValue = NSValue(caTransform3D: start)
        transform.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        transform.isAdditive = true
        transform.duration = duration
        transform.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 0.68, 0.26, 1)

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = initialOpacity
        fade.toValue = 1
        fade.duration = duration * 0.68
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)

        let group = CAAnimationGroup()
        group.duration = duration
        group.animations = [transform, fade]
        layer.add(group, forKey: key)
    }

    static func close(_ view: NSView) {
        guard enabled, let layer = view.layer else { return }
        let shrink = CABasicAnimation(keyPath: "transform.scale")
        shrink.fromValue = layer.presentation()?.value(forKeyPath: "transform.scale") ?? 1
        shrink.toValue = 0.957
        shrink.duration = 0.14
        shrink.fillMode = .forwards
        shrink.isRemovedOnCompletion = false
        shrink.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(shrink, forKey: key)
    }

    static func pop(_ view: NSView, emphasizing: Bool) {
        guard enabled, view.window?.isVisible == true else { return }
        view.wantsLayer = true
        guard let layer = view.layer else { return }
        let pulse = CAKeyframeAnimation(keyPath: "transform")
        let scales: [CGFloat] = emphasizing ? [0.72, 1.25, 0.97, 1] : [1, 0.67, 1.04, 1]
        pulse.values = scales.map { scale in
            var transform = CATransform3DMakeScale(scale, scale, 1)
            transform.m41 = (0.5 - layer.anchorPoint.x) * layer.bounds.width * (1 - scale)
            transform.m42 = (0.5 - layer.anchorPoint.y) * layer.bounds.height * (1 - scale)
            return NSValue(caTransform3D: transform)
        }
        pulse.duration = 0.25
        pulse.isAdditive = true
        pulse.calculationMode = .cubic
        layer.add(pulse, forKey: "palette.pop")
    }
}

/// A short-lived local rendering of the outgoing content. Never takes focus or captures
/// another window. The live controls are available underneath from the first frame.
final class PaletteDeparture: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    static func capture(_ view: NSView, in parent: NSView) -> PaletteDeparture? {
        guard PaletteMotion.enabled, view.window?.isVisible == true, !view.isHiddenOrHasHiddenAncestor,
              !view.bounds.isEmpty, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(bitmap)
        let copy = PaletteDeparture(frame: view.convert(view.bounds, to: parent))
        copy.wantsLayer = true
        copy.image = image
        copy.imageScaling = .scaleAxesIndependently
        return copy
    }

    func fade(in parent: NSView, to scale: CGFloat, duration: Double) {
        parent.addSubview(self)
        guard let layer else { removeFromSuperview(); return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = duration
        let zoom = CABasicAnimation(keyPath: "transform")
        zoom.duration = duration
        var end = CATransform3DMakeScale(scale, scale, 1)
        end.m41 = (0.5 - layer.anchorPoint.x) * layer.bounds.width * (1 - scale)
        end.m42 = (0.5 - layer.anchorPoint.y) * layer.bounds.height * (1 - scale)
        zoom.fromValue = NSValue(caTransform3D: CATransform3DIdentity)
        zoom.toValue = NSValue(caTransform3D: end)
        zoom.isAdditive = true
        let group = CAAnimationGroup()
        group.animations = [zoom, fade]
        group.duration = duration
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        group.isRemovedOnCompletion = false
        group.fillMode = .forwards
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in self?.removeFromSuperview() }
        layer.add(group, forKey: "palette.departure")
        CATransaction.commit()
    }
}

/// A single highlight behind the transparent scroll view can travel across row boundaries.
/// Repeated arrow presses continue from the current on-screen position.
final class PaletteSelectionTrack: NSView {
    private let highlight = NSView()
    private let key = "palette.selection"
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        highlight.wantsLayer = true
        highlight.layer?.cornerRadius = 8
        highlight.layer?.cornerCurve = .continuous
        addSubview(highlight)
        isHidden = true
        updateColor()
    }
    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColor()
    }

    private func updateColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            highlight.layer?.backgroundColor = NSColor.selectedWash.cgColor
        }
    }

    func clear() {
        highlight.layer?.removeAnimation(forKey: key)
        isHidden = true
    }

    func follow(_ table: NSTableView, animate: Bool) {
        let row = table.selectedRow
        guard row >= 0, row < table.numberOfRows, !bounds.isEmpty, let layer = highlight.layer else {
            clear()
            return
        }
        let rect = table.convert(table.rect(ofRow: row), to: self).insetBy(dx: 2, dy: 1)
        guard !rect.isEmpty, rect.intersects(bounds) else { clear(); return }
        let moving = !isHidden && animate && PaletteMotion.enabled && window?.isVisible == true
        isHidden = false
        guard highlight.frame != rect else { return }
        let start = layer.presentation()?.position.y ?? layer.position.y
        layer.removeAnimation(forKey: key)
        highlight.frame = rect
        guard moving else { return }
        let travel = CABasicAnimation(keyPath: "position.y")
        travel.fromValue = start
        travel.toValue = layer.position.y
        travel.duration = 0.18
        travel.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.78, 0.28, 1)
        layer.add(travel, forKey: key)
    }
}
