import AppKit
import ScreenCaptureKit
import VideoToolbox

/// Keep the stream open only during a scroll capture. Process complete
/// frames in order, with bounded buffering if matching falls behind.
private final class ScrollFrames: NSObject, SCStreamOutput, SCStreamDelegate {
    let (images, continuation) = AsyncThrowingStream<CGImage, Error>.makeStream(bufferingPolicy: .bufferingNewest(2))

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid,
              let info = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let status = info.first?[.status] as? Int, status == SCFrameStatus.complete.rawValue,
              let pixels = sample.imageBuffer else { return }
        var image: CGImage?
        guard VTCreateCGImageFromCVPixelBuffer(pixels, options: nil, imageOut: &image) == noErr, let image else {
            continuation.finish(throwing: CocoaError(.fileReadUnknown))
            return
        }
        continuation.yield(image)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        continuation.finish(throwing: error)
    }
}

@MainActor final class ScrollingCapture: NSObject {
    private let screen: NSScreen
    private let rect: CGRect
    private let stitcher = ScrollStitcher()
    private let frames = ScrollFrames()
    private var firstSelection: CGImage?
    private var task: Task<Void, Never>?
    private var warning: Task<Void, Never>?
    private var finishing = false
    private var complete: ((CGImage?) -> Void)?
    private let hud = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 435, height: 50),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    private let label = NSTextField(labelWithString: L("正在准备滚动截图…"))
    private let done = NSButton(title: L("完成"), target: nil, action: nil)

    init(screen: NSScreen, rect: CGRect, selection: CGImage, interfaceSize: InterfaceSize) {
        self.screen = screen
        self.rect = rect
        self.firstSelection = selection
        super.init()
        hud.setContentSize(interfaceSize.scaled(435, 50))
        hud.contentView?.setBoundsSize(CGSize(width: 435, height: 50))
    }

    func start(_ complete: @escaping (CGImage?) -> Void) {
        self.complete = complete
        hud.isReleasedWhenClosed = false
        hud.animationBehavior = .none
        hud.level = .floating
        hud.isMovableByWindowBackground = true
        hud.hidesOnDeactivate = false
        hud.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let bounds = screen.visibleFrame
        let size = hud.frame.size
        let below = rect.minY - size.height - 8
        let y = below >= bounds.minY ? below : min(rect.maxY + 8, bounds.maxY - size.height - 4)
        hud.setFrameOrigin(NSPoint(x: max(bounds.minX, min(rect.midX - size.width / 2, bounds.maxX - size.width)), y: y))
        label.frame = NSRect(x: 14, y: 11, width: 278, height: 25)
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        done.frame = NSRect(x: 360, y: 10, width: 68, height: 30)
        done.target = self
        done.action = #selector(finish)
        done.isEnabled = false
        let cancel = NSButton(title: L("取消"), target: self, action: #selector(abort))
        cancel.frame = NSRect(x: 292, y: 10, width: 68, height: 30)
        [label, done, cancel].forEach { hud.contentView?.addSubview($0) }
        hud.orderFrontRegardless()
        task = Task { [weak self] in
            guard let self else { return }
            do {
                // Give WindowServer a chance to register the HUD before
                // excluding it. The selection already anchors the first row.
                try await Task.sleep(for: .milliseconds(50))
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
                config.pixelFormat = kCVPixelFormatType_32BGRA
                config.minimumFrameInterval = CMTime(value: 1, timescale: 24)
                config.queueDepth = 5
                config.capturesAudio = false
                config.showsCursor = false
                let stream = SCStream(filter: filter, configuration: config, delegate: frames)
                let queue = DispatchQueue(label: "local.study.qilan.scrollFrames", qos: .userInitiated)
                try stream.addStreamOutput(frames, type: .screen, sampleHandlerQueue: queue)
                try await stream.startCapture()
                defer { stream.stopCapture(completionHandler: nil) }
                for try await image in frames.images {
                    try Task.checkCancellation()
                    // Anchor at the original selection even if scrolling
                    // started while the system was setting up the stream.
                    if let selection = firstSelection {
                        firstSelection = nil
                        if image.width == selection.width && image.height == selection.height {
                            guard update(await stitcher.add(selection)) else { break }
                        }
                    }
                    guard update(await stitcher.add(image)) else { break }
                }
            } catch {
                warning?.cancel()
                if !Task.isCancelled && !finishing { label.stringValue = L("无法继续捕获，请检查屏幕录制权限或重新框选") }
            }
            firstSelection = nil
            frames.continuation.finish()
        }
    }

    private func update(_ progress: ScrollStitcher.Progress) -> Bool {
        guard !Task.isCancelled else { return false }
        if case let .missingOverlap(height) = progress {
            // A single transient frame can be blurry during momentum
            // scrolling. Warn only if a later frame hasn't bridged it.
            if warning == nil && !finishing {
                warning = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(280))
                    guard !Task.isCancelled else { return }
                    self?.label.stringValue = L("已保留 %ld px · 请往上回滚一点", height)
                }
            }
            return true
        }
        warning?.cancel()
        warning = nil
        switch progress {
        case .captured(let height):
            let text = L("已截取 %ld px · 缓慢向下滚动", height)
            if label.stringValue != text { label.stringValue = text }
            done.isEnabled = !finishing
            return true
        case .sizeChanged: label.stringValue = L("画面尺寸已变化，请重新框选")
        case .limit: label.stringValue = L("已达拼接上限，请点完成")
        case .failed: label.stringValue = L("无法拼接，请缩小区域")
        case .missingOverlap: break
        }
        return false
    }

    @objc private func finish() {
        guard !finishing else { return }
        finishing = true
        done.isEnabled = false
        warning?.cancel()
        // Drain already delivered frames so the last flick isn't cut off.
        frames.continuation.finish()
        let capture = task
        task = Task {
            await capture?.value
            guard !Task.isCancelled else { return }
            let image = await stitcher.finish()
            guard !Task.isCancelled else { return }
            guard let image else { label.stringValue = L("拼接失败，请取消后重试"); return }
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
        warning?.cancel()
        frames.continuation.finish()
        task?.cancel()
        task = nil
        complete = nil
        hud.orderOut(nil)
        hud.close()
    }
}
