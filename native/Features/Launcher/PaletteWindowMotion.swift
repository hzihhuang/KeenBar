import AppKit
import QuartzCore

/// The user's full window size and the transient result height have different lifetimes.
@MainActor final class PaletteWindowMotion {
    static let minimumFullHeight: CGFloat = 390
    var fullHeight: CGFloat = 510
    var liveStartHeight: CGFloat?
    private(set) var targetHeight: CGFloat?
    private(set) var applyingFrame = false
    private var resize: Task<Void, Never>?
    private var fade: Task<Void, Never>?
    private(set) var closing = false

    func stopResize() {
        resize?.cancel()
        resize = nil
        targetHeight = nil
    }

    func stopFade(_ panel: NSWindow) {
        fade?.cancel()
        fade = nil
        closing = false
        panel.ignoresMouseEvents = false
        panel.alphaValue = 1
    }

    func reveal(_ panel: NSWindow) {
        fade?.cancel()
        fade = Self.animate(panel, duration: 0.21) { [weak panel] progress in
            panel?.alphaValue = 0.25 + 0.75 * progress
        }
    }

    func dismiss(_ panel: NSWindow, finish: @escaping () -> Void) {
        guard !closing else { return }
        fade?.cancel()
        stopResize()
        closing = true
        panel.ignoresMouseEvents = true
        let start = panel.alphaValue
        fade = Self.animate(panel, duration: 0.14) { [weak panel] progress in
            panel?.alphaValue = start * (1 - progress * progress)
            if progress == 1 { finish() }
        }
    }

    func fit(_ palette: PaletteView, delay: Bool = false) {
        guard let panel = palette.window, !panel.inLiveResize, !closing else { return }
        let visible = panel.screen?.visibleFrame
        let height = min(fullHeight, palette.preferredHeight ?? fullHeight, visible?.height ?? fullHeight)
        guard targetHeight != height else { return }
        stopResize()
        let frame = panel.frame
        guard abs(frame.height - height) >= 0.5 else { return }
        // Anchor the search field. Move it only if expansion would leave the screen.
        let top = max(frame.maxY, (visible?.minY ?? frame.minY - height) + height)
        let destination = NSRect(x: frame.minX, y: top - height, width: frame.width, height: height)
        guard panel.isVisible, PaletteMotion.enabled else {
            panel.setFrame(destination, display: panel.isVisible)
            return
        }
        targetHeight = height
        let step = 1 / max(1, panel.backingScaleFactor)
        resize = Self.animate(panel, duration: 0.21, delay: delay ? 0.045 : 0) { [weak self, weak panel] progress in
            guard let self, let panel, self.targetHeight == height else { return }
            guard panel.isVisible, !panel.inLiveResize else { self.stopResize(); return }
            let h = frame.height + ((height - frame.height) * progress / step).rounded() * step
            let y = frame.maxY + (top - frame.maxY) * progress - h
            let next = NSRect(x: frame.minX, y: y, width: frame.width, height: h)
            if panel.frame != next {
                self.applyingFrame = true
                panel.setFrame(next, display: true)
                self.applyingFrame = false
            }
            if progress == 1 { self.stopResize() }
        }
    }

    // Interruption leaves the actual frame at its current size, so the next move starts there.
    private static func animate(_ panel: NSWindow, duration: Double, delay: Double = 0,
                                update: @escaping (CGFloat) -> Void) -> Task<Void, Never> {
        let rate = min(120, max(60, panel.screen?.maximumFramesPerSecond ?? 60))
        return Task { @MainActor in
            if delay > 0 {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            }
            let start = CACurrentMediaTime()
            while !Task.isCancelled {
                let tick = CACurrentMediaTime()
                let time = min(1, (tick - start) / duration)
                update(1 - pow(1 - time, 3))
                if time >= 1 || Task.isCancelled { return }
                let remaining = 1 / Double(rate) - (CACurrentMediaTime() - tick)
                do { try await Task.sleep(for: .seconds(max(0.001, remaining))) } catch { return }
            }
        }
    }
}

extension PaletteView {
    var preferredHeight: CGFloat? {
        contentHeight.map { ($0 * interfaceScale).rounded() }
    }

    private var contentHeight: CGFloat? {
        if appPreview != nil { return 405 }
        guard page == .launcher, !query.isEmpty else { return nil }
        if let result { return result.unit == nil ? 202 : 246 }
        if let developer {
            switch developer.tool {
            case .time, .timestamp: return 300
            case .uuid: return 264
            case .color: return 404
            case .path: return 310
            case .base64, .url, .json, .diff, .qr, .jwt, .words: return nil
            }
        }
        return rows.isEmpty ? 208 : max(172, 111 + CGFloat(rows.count) * 41)
    }
}
