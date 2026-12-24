import AppKit
import ApplicationServices
import CoreImage
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

class ImageToolsPanel: NSPanel {
    var historyTask: Task<Void, Never>?
    var historyID: UUID?
    var onHistoryKey: ((NSEvent) -> Bool)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if onHistoryKey?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onHistoryKey?(event) == true { return }
        super.sendEvent(event)
    }
}

final class ScreenshotPanel: ImageToolsPanel {
    var historyOnly = false
    var canvas: ScreenshotCanvas? { initialFirstResponder as? ScreenshotCanvas }
    var onCancel: (() -> Void)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 53 {
            if canvas?.exitTextSelection() != true { onCancel?() }
            return
        }
        if event.type == .scrollWheel, canvas?.scrollSize(with: event) == true { return }
        super.sendEvent(event)
    }
}

final class PinnedImagePanel: ImageToolsPanel {
    var onClose: (() -> Void)?
    private var wheelZoom: (length: CGFloat, actual: CGSize)?

    func configureResize(for size: CGSize) {
        wheelZoom = nil
        let longEdge = max(size.width, size.height)
        let minScale = min(1, max(64 / longEdge, 1 / min(size.width, size.height)))
        let maxScale = max(1, 8192 / longEdge)
        contentAspectRatio = size
        contentMinSize = CGSize(width: size.width * minScale, height: size.height * minScale)
        contentMaxSize = CGSize(width: size.width * maxScale, height: size.height * maxScale)
    }

    override func scrollWheel(with event: NSEvent) {
        guard event.momentumPhase.isEmpty, event.scrollingDeltaY != 0 else { return }
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.009 : event.scrollingDeltaY * 0.12
        let anchor = convertPoint(toScreen: event.locationInWindow)
        let old = frame
        // Keep fractional wheel movement even when AppKit rounds a very small window to whole points.
        let previous = wheelZoom.flatMap { $0.actual == old.size ? $0.length : nil } ?? max(old.width, old.height)
        let length = min(max(contentMaxSize.width, contentMaxSize.height),
                         max(max(contentMinSize.width, contentMinSize.height), previous * exp(min(0.5, max(-0.5, delta)))))
        guard length != previous else { return }
        let aspect = contentAspectRatio
        let scale = length / max(aspect.width, aspect.height)
        let width = scale * aspect.width, height = scale * aspect.height
        setFrame(CGRect(x: anchor.x + (old.minX - anchor.x) * width / old.width,
                        y: anchor.y + (old.minY - anchor.y) * height / old.height,
                        width: width, height: height), display: true)
        wheelZoom = (length, frame.size)
    }

    override func close() {
        initialFirstResponder = nil
        contentView = nil
        super.close()
        onClose?()
    }
}

final class PinnedImageView: NSView {
    private var dragOffset: CGPoint?
    override init(frame: CGRect) {
        super.init(frame: frame)
        let imageLayer = CALayer()
        imageLayer.contentsGravity = .resizeAspect
        imageLayer.cornerRadius = 6
        imageLayer.masksToBounds = true
        layer = imageLayer
        wantsLayer = true
    }
    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    func displayImage(_ image: CGImage) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contents = image
        CATransaction.commit()
    }

    override func scrollWheel(with event: NSEvent) {
        window?.scrollWheel(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let window else { return nil }
        let menu = NSMenu()
        for percent in [100, 85, 65, 45, 25] {
            let item = menu.addItem(withTitle: L("不透明度 %ld%%", percent), action: #selector(setOpacity(_:)), keyEquivalent: "")
            item.tag = percent
            item.target = self
            item.state = Int((window.alphaValue * 100).rounded()) == percent ? .on : .off
        }
        menu.addItem(.separator())
        let close = menu.addItem(withTitle: L("关闭贴图"), action: #selector(closePin), keyEquivalent: "")
        close.target = self
        return menu
    }
    @objc private func setOpacity(_ sender: NSMenuItem) { window?.alphaValue = CGFloat(sender.tag) / 100 }
    @objc private func closePin() { window?.close() }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        if event.clickCount == 2 {
            window.close()
            return
        }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(self)
        let mouse = NSEvent.mouseLocation
        dragOffset = CGPoint(x: mouse.x - window.frame.minX, y: mouse.y - window.frame.minY)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let dragOffset else { return }
        let mouse = NSEvent.mouseLocation
        window?.setFrameOrigin(CGPoint(x: mouse.x - dragOffset.x, y: mouse.y - dragOffset.y))
    }

    override func mouseUp(with event: NSEvent) {
        dragOffset = nil
    }
}
