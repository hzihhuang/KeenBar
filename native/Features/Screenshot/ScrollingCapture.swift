import AppKit
import ScreenCaptureKit

/// Retain only the newly revealed strips and one trailing edge, bounded by the output pixel count.
private actor ScrollStitcher {
    private var strips = [CGImage]()
    private var last: [UInt8] = []
    private var tail: CGImage?
    private var width = 0, height = 0, total = 0
    private static let samples = 64

    private func signature(_ image: CGImage) -> [UInt8]? {
        let cols = Self.samples
        var bytes = [UInt8](repeating: 0, count: cols * image.height)
        let success = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: cols, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: cols, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: cols, height: image.height))
            return true
        }
        return success ? bytes : nil
    }

    // Compare the middle of the overlapping region at native vertical resolution.
    // Ignore fixed navigation bars and scroll indicators near the four edges.
    private func offset(_ next: [UInt8]) -> Int? {
        let cols = Self.samples, pad = height / 10
        var best = Double.infinity, shift = 0
        for delta in 0...(height * 2 / 3) {
            let step = max(1, (height - 2 * pad - delta) / 42)
            var error = 0, count = 0
            for row in stride(from: pad, to: height - pad - delta, by: step) {
                let a = (row + delta) * cols, b = row * cols
                for col in stride(from: 3, to: cols - 3, by: 2) {
                    error += min(48, abs(Int(last[a + col]) - Int(next[b + col])))
                    count += 1
                }
            }
            let score = Double(error) / Double(max(1, count))
            if delta == 0 && score < 0.28 { return 0 }
            if score < best { best = score; shift = delta }
        }
        return best < 2.5 ? shift : nil
    }

    private func strip(_ image: CGImage, y: Int, rows: Int) -> CGImage? {
        // Cropping alone retains the original display surface. Copy only the useful pixels.
        guard let crop = image.cropping(to: CGRect(x: 0, y: y, width: width, height: rows)),
              let ctx = CGContext(data: nil, width: width, height: rows, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: rows))
        return ctx.makeImage()
    }

    func add(_ image: CGImage) -> String {
        if last.isEmpty { width = image.width; height = image.height }
        guard image.width == width, image.height == height, height > 90, let next = signature(image) else { return "画面尺寸已变化，请重新框选" }
        let pad = height / 10
        let rows: Int
        if last.isEmpty { rows = height - pad }
        else {
            guard let shift = offset(next) else { return "未对齐，请往回滚一点再慢慢向下滚动" }
            if shift < 3 { return "已截取 \(total + pad) px · 缓慢向下滚动" }
            rows = shift
        }
        guard total + rows + pad <= min(32000, 48_000_000 / width), strips.count < 300 else { return "已达拼接上限，请点完成" }
        guard let piece = strip(image, y: height - pad - rows, rows: rows),
              let end = strip(image, y: height - pad, rows: pad) else { return "无法拼接，请缩小区域" }
        last = next
        strips.append(piece)
        total += rows
        tail = end
        return "已截取 \(total + pad) px · 缓慢向下滚动"
    }

    func finish() -> CGImage? {
        guard let tail else { return nil }
        let rows = total + tail.height
        guard let ctx = CGContext(data: nil, width: width, height: rows, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        var y = rows
        for image in strips + [tail] {
            y -= image.height
            ctx.draw(image, in: CGRect(x: 0, y: y, width: width, height: image.height))
        }
        return ctx.makeImage()
    }
}

@MainActor final class ScrollingCapture: NSObject {
    private let screen: NSScreen
    private let rect: CGRect
    private let stitcher = ScrollStitcher()
    private var task: Task<Void, Never>?
    private var complete: ((CGImage?) -> Void)?
    private let hud = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 435, height: 50),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    private let label = NSTextField(labelWithString: "正在准备滚动截图…")
    private let done = NSButton(title: "完成", target: nil, action: nil)

    init(screen: NSScreen, rect: CGRect) { self.screen = screen; self.rect = rect }

    func start(_ complete: @escaping (CGImage?) -> Void) {
        self.complete = complete
        hud.isReleasedWhenClosed = false
        hud.level = .floating
        hud.isMovableByWindowBackground = true
        hud.hidesOnDeactivate = false
        hud.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let bounds = screen.visibleFrame
        let y = rect.minY - 58 >= bounds.minY ? rect.minY - 58 : min(rect.maxY + 8, bounds.maxY - 54)
        hud.setFrameOrigin(NSPoint(x: max(bounds.minX, min(rect.midX - 217, bounds.maxX - 435)), y: y))
        label.frame = NSRect(x: 14, y: 11, width: 278, height: 25)
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        done.frame = NSRect(x: 360, y: 10, width: 68, height: 30)
        done.target = self
        done.action = #selector(finish)
        done.isEnabled = false
        let cancel = NSButton(title: "取消", target: self, action: #selector(abort))
        cancel.frame = NSRect(x: 292, y: 10, width: 68, height: 30)
        [label, done, cancel].forEach { hud.contentView?.addSubview($0) }
        hud.orderFrontRegardless()
        task = Task { [weak self] in
            guard let self else { return }
            do {
                try await Task.sleep(for: .milliseconds(160))
                let share = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                      let display = share.displays.first(where: { $0.displayID == id.uint32Value }) else { throw CocoaError(.fileReadUnknown) }
                try Task.checkCancellation()
                guard hud.windowNumber > 0 else { throw CocoaError(.fileReadUnknown) }
                let excluded = share.windows.filter { $0.windowID == CGWindowID(self.hud.windowNumber) }
                guard !excluded.isEmpty || !hud.frame.intersects(rect) else { throw CocoaError(.fileReadUnknown) }
                let filter = SCContentFilter(display: display, excludingWindows: excluded)
                let config = SCStreamConfiguration()
                config.sourceRect = CGRect(x: rect.minX - screen.frame.minX, y: screen.frame.maxY - rect.maxY,
                                           width: rect.width, height: rect.height)
                config.width = Int((rect.width * screen.backingScaleFactor).rounded())
                config.height = Int((rect.height * screen.backingScaleFactor).rounded())
                config.showsCursor = false
                while !Task.isCancelled {
                    let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                    try Task.checkCancellation()
                    label.stringValue = await stitcher.add(image)
                    done.isEnabled = true
                    try await Task.sleep(for: .milliseconds(290))
                }
            } catch {
                if !Task.isCancelled { label.stringValue = "无法继续捕获，请检查屏幕录制权限或重新框选" }
            }
        }
    }

    @objc private func finish() {
        done.isEnabled = false
        task?.cancel()
        task = Task {
            let image = await stitcher.finish()
            guard !Task.isCancelled else { return }
            guard let image else { label.stringValue = "拼接失败，请取消后重试"; return }
            let callback = complete
            stop()
            callback?(image)
        }
    }

    @objc private func abort() {
        let callback = complete
        stop()
        callback?(nil)
    }

    func stop() {
        task?.cancel()
        task = nil
        complete = nil
        hud.orderOut(nil)
        hud.close()
    }
}
