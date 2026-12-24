import AppKit
import ApplicationServices
import CoreImage
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

@MainActor final class ScreenshotTools {
    private typealias DisplayCapture = (CGDirectDisplayID, Int, Int) async throws -> CGImage?
    private typealias HistoryImage = ScreenshotHistory.Entry

    private let pasteboard: NSPasteboard
    private let history: ScreenshotHistory
    private let defaults: SettingsStore
    private let historyStep: (NSEvent) -> Int?
    private let filenamePattern: () -> String
    private let onCopy: () -> Void
    private var scrolling: ScrollingCapture?
    private var overlays: [ScreenshotPanel] = []
    private weak var selectedOverlay: ScreenshotPanel?
    private var request: UUID?
    private var pins: [PinnedImagePanel] = []
    private var sampler: NSColorSampler?
    private var acceptsSample = false
    private var colorPreview: NSPanel?
    private var gallery: HistoryPanel?
    lazy var colors = SampledColors(defaults: defaults)


    init(pasteboard: NSPasteboard, history: ScreenshotHistory, defaults: SettingsStore, historyStep: @escaping (NSEvent) -> Int?,
         filenamePattern: @escaping () -> String, onCopy: @escaping () -> Void) {
        self.pasteboard = pasteboard
        self.history = history
        self.defaults = defaults
        self.historyStep = historyStep
        self.filenamePattern = filenamePattern
        self.onCopy = onCopy
    }

    var isCapturing: Bool { request != nil || !overlays.isEmpty || scrolling != nil }

    func start() {
        guard sampler == nil else { return }
        if isCapturing {
            cancel()
            return
        }
        guard ScreenCapturePermission.isGranted(request: true) else { return }
        gallery?.close()
        colorPreview?.close()
        colorPreview = nil
        let token = UUID()
        request = token
        Task { @MainActor in
            do {
                let displays = NSScreen.screens.compactMap { screen -> (NSScreen, CGDirectDisplayID)? in
                    guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
                    return (screen, id.uint32Value)
                }
                let capture = try await Self.displayCapture()
                var captures: [(NSScreen, CGImage)] = []
                // Keep display order stable and limit simultaneous full-resolution captures.
                // Only immutable display IDs and pixel sizes cross the main-actor boundary.
                for start in stride(from: 0, to: displays.count, by: 2) {
                    guard self.request == token else { return }
                    let end = min(start + 2, displays.count)
                    let batch = try await withThrowingTaskGroup(of: (Int, CGImage?).self) { group in
                        for index in start..<end {
                            let (screen, id) = displays[index]
                            let width = Int((screen.frame.width * screen.backingScaleFactor).rounded())
                            let height = Int((screen.frame.height * screen.backingScaleFactor).rounded())
                            group.addTask { (index, try await capture(id, width, height)) }
                        }
                        var images = [(Int, CGImage)]()
                        for try await (index, image) in group {
                            if let image { images.append((index, image)) }
                        }
                        return images.sorted { $0.0 < $1.0 }
                    }
                    captures += batch.map { (displays[$0.0].0, $0.1) }
                }
                guard self.request == token else { return }
                self.request = nil
                guard !captures.isEmpty else {
                    self.report(L("无法截图"), detail: L("找不到可截图的显示器。"))
                    return
                }
                self.show(captures)
            } catch {
                guard self.request == token else { return }
                self.request = nil
                self.report(L("无法截图"), detail: error.localizedDescription)
            }
        }
    }

    nonisolated private static func displayCapture() async throws -> DisplayCapture {
        #if QILAN_HAS_MACOS26_CAPTURE_API
        if #available(macOS 26.0, *) { return captureWithModernAPI }
        #endif
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        return { id, width, height in
            guard let display = content.displays.first(where: { $0.displayID == id }) else { return nil }
            let configuration = SCStreamConfiguration()
            configuration.width = width
            configuration.height = height
            configuration.showsCursor = false
            configuration.ignoreShadowsDisplay = false
            let filter = SCContentFilter(display: display, excludingWindows: [])
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        }
    }

    #if QILAN_HAS_MACOS26_CAPTURE_API
    @available(macOS 26.0, *)
    nonisolated private static func captureWithModernAPI(id: CGDirectDisplayID, width: Int, height: Int) async throws -> CGImage? {
        let configuration = SCScreenshotConfiguration()
        configuration.width = width
        configuration.height = height
        configuration.showsCursor = false
        configuration.ignoreShadows = false
        configuration.ignoreClipping = false
        configuration.displayIntent = .local
        configuration.dynamicRange = .sdr
        let output = try await SCScreenshotManager.captureScreenshot(rect: CGDisplayBounds(id), configuration: configuration)
        return output.sdrImage
    }
    #endif

    func cancel() {
        scrolling?.stop()
        scrolling = nil
        if !overlays.isEmpty { gallery?.close() }
        request = nil
        exporting = false
        exportID = nil
        for panel in overlays {
            panel.historyTask?.cancel()
            panel.initialFirstResponder = nil
            panel.contentView = nil
            panel.close()
        }
        overlays.removeAll()
        selectedOverlay = nil
    }

    func disable() {
        cancel()
        for pin in pins { pin.close() }
        acceptsSample = false
        gallery?.close()
        colorPreview?.close()
        colorPreview = nil
    }

    func editHistory(_ entry: ScreenshotHistory.Entry, on screen: NSScreen) {
        guard !isCapturing, sampler == nil else { return }
        let panel = makeOverlay(screen: screen, image: entry.image)
        panel.historyOnly = true
        (panel.contentView as? ScreenshotBackdrop)?.showsLiveImage = false
        overlays = [panel]
        selectedOverlay = panel
        panel.historyID = entry.id
        panel.canvas?.showHistory(image: entry.image, size: entry.size, recall: entry.recall)
        restoreOverlays()
    }

    private func show(_ captures: [(NSScreen, CGImage)]) {
        overlays = captures.map { makeOverlay(screen: $0.0, image: $0.1) }
        restoreOverlays()
    }

    private func makeOverlay(screen: NSScreen, image: CGImage) -> ScreenshotPanel {
        let panel = ScreenshotPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                                    backing: .buffered, defer: false, screen: screen)
        panel.animationBehavior = .none
        panel.setFrame(screen.frame, display: false, animate: false)
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isReleasedWhenClosed = false
        panel.acceptsMouseMovedEvents = true
        panel.hidesOnDeactivate = false
        panel.hasShadow = false
        panel.isOpaque = true
        let canvas = ScreenshotCanvas(frame: CGRect(origin: .zero, size: screen.frame.size), image: image, defaults: defaults)
        let backdrop = ScreenshotBackdrop(frame: canvas.frame)
        backdrop.addSubview(canvas)
        canvas.autoresizingMask = [.width, .height]
        panel.contentView = backdrop
        canvas.updateBackdrop()
        panel.initialFirstResponder = canvas
        panel.onCancel = { [weak self] in self?.cancel() }
        panel.onHistoryKey = { [weak self, weak panel, weak canvas] event in
            guard let self, let panel, canvas?.canBrowseHistory == true,
                  let step = self.historyStep(event) else { return false }
            self.browseScreenshotHistory(from: panel, step: step)
            return true
        }
        canvas.onInteract = { [weak self, weak panel] in
            guard let self, let panel else { return }
            self.selectOverlay(panel)
            if !panel.isKeyWindow { panel.makeKey() }
        }
        canvas.onBrowse = { [weak self, weak panel] in
            guard let panel else { return }
            self?.showHistory(from: panel)
        }
        canvas.onCopyText = { [weak self] value in
            self?.copyRecognizedText(value) ?? false
        }
        canvas.onOutput = { [weak self, weak panel, weak canvas] action, image, frame, size, recall in
            guard let self, let panel, let canvas else { return }
            let original = canvas.isUnmodifiedHistoryImage ? panel.historyID : nil
            self.output(action, image: image, frame: frame, size: size, recall: recall, recalledID: original)
        }
        return panel
    }

    private func restoreOverlays() {
        for panel in overlays { panel.orderFrontRegardless() }
        let key = selectedOverlay ?? overlays.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? overlays.first
        key?.makeKey()
        key?.makeFirstResponder(key?.canvas)
    }

    private func selectOverlay(_ panel: ScreenshotPanel) {
        guard selectedOverlay !== panel else { return }
        if let previous = selectedOverlay, let canvas = previous.canvas {
            canvas.restoreLive()
            canvas.clearSelection()
            previous.historyID = nil
        }
        selectedOverlay = panel
    }

    private func browseScreenshotHistory(from panel: ScreenshotPanel, step: Int) {
        let previous = panel.historyTask
        panel.historyTask = Task { @MainActor [weak self, weak panel] in
            await previous?.value
            guard let self, let panel, let canvas = panel.canvas, canvas.canBrowseHistory,
                  self.overlays.contains(panel), !Task.isCancelled else { return }
            let entry = await self.history.neighbor(of: panel.historyID, step: step, fromNewestWhenMissing: true)
            guard !Task.isCancelled, self.overlays.contains(panel), canvas.canBrowseHistory else { return }
            if let entry {
                self.selectOverlay(panel)
                panel.historyID = entry.id
                canvas.showHistory(image: entry.image, size: entry.size, recall: entry.recall)
            } else if step > 0, panel.historyID != nil, !panel.historyOnly {
                panel.historyID = nil
                canvas.restoreLive()
            }
        }
    }

    // Only an active capture needs a separate panel above the full-screen canvas.
    private func showHistory(from overlay: ScreenshotPanel) {
        guard !exporting, overlays.contains(overlay) else { return }
        if let gallery { gallery.makeKeyAndOrderFront(nil); return }
        history.prune()
        let view = ScreenshotGallery(history: history, inCapture: true) { [weak self, weak overlay] id, _ in
            guard let self, let overlay, let current = self.gallery,
                  let entry = await self.history.entry(id: id, includeRecall: true),
                  self.gallery === current, self.overlays.contains(overlay),
                  let canvas = overlay.canvas, canvas.canBrowseHistory else { return false }
            self.selectOverlay(overlay)
            overlay.historyID = entry.id
            canvas.showHistory(image: entry.image, size: entry.size, recall: entry.recall)
            current.close()
            return true
        }
        let panel = HistoryPanel(title: L("截图历史"), interfaceSize: defaults.interfaceSize, screen: overlay.screen, content: view)
        gallery = panel
        overlay.historyTask?.cancel()
        panel.level = NSWindow.Level(rawValue: overlay.level.rawValue + 1)
        panel.onDismiss = { [weak self, weak overlay] in
            self?.gallery = nil
            if let overlay, self?.overlays.contains(overlay) == true {
                overlay.makeKey()
                overlay.makeFirstResponder(overlay.canvas)
            }
        }
        panel.makeKeyAndOrderFront(nil)
    }

    @MainActor func useHistoryImage(_ id: UUID, copy: Bool, isCurrent: () -> Bool) async -> Bool {
        let change = pasteboard.changeCount
        guard let entry = await history.entry(id: id, includeRecall: false), isCurrent() else { return false }
        if !copy {
            pinClipboardImage(entry, near: NSEvent.mouseLocation)
            return true
        }
        let name = ScreenshotFilename.baseName(filenamePattern(), image: entry.image) + ".png"
        let data = await Task.detached(priority: .userInitiated) {
            encodeScreenshot(entry.image, type: .png, title: name)
        }.value
        guard let data, isCurrent(), history.contains(id), pasteboard.changeCount == change else { return false }
        return writeScreenshot(data, name: name)
    }

    private func writeScreenshot(_ png: Data, name: String) -> Bool {
        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        item.setString(name, forType: ScreenshotFilename.pasteboardType)
        if let bundleID = Bundle.main.bundleIdentifier {
            item.setString(bundleID, forType: .init("org.nspasteboard.source"))
        }
        pasteboard.clearContents()
        guard pasteboard.writeObjects([item]) else { return false }
        onCopy()
        return true
    }

    private var exporting = false
    private var exportID: UUID?
    private func output(_ action: ScreenshotOutput, image: CGImage, frame: CGRect, size: CGSize,
                        recall: ScreenshotRecall?, recalledID: UUID?) {
        guard !exporting else { return }
        if action == .scroll {
            guard let screen = selectedOverlay?.screen ?? overlays.first?.screen,
                  frame.width > 48, frame.height > 96 else { report(L("请框选更大的滚动区域")); return }
            cancel()
            let capture = ScrollingCapture(screen: screen, rect: frame, selection: image, interfaceSize: defaults.interfaceSize)
            scrolling = capture
            capture.start { [weak self, weak capture] image in
                guard let self, let capture, self.scrolling === capture else { return }
                self.scrolling = nil
                if let image {
                    let scale = screen.backingScaleFactor
                    let size = CGSize(width: CGFloat(image.width)/scale, height: CGFloat(image.height)/scale)
                    self.editHistory(HistoryImage(image: image, size: size, recall: nil), on: screen)
                }
            }
            return
        }
        let original = recalledID.flatMap { history.contains($0) ? $0 : nil }
        let entry = HistoryImage(id: original ?? UUID(), image: image, size: size, recall: recall)
        switch action {
        case .scroll: return
        case .copy, .save:
            exporting = true
            let token = UUID()
            exportID = token
            let name = ScreenshotFilename.baseName(filenamePattern(), image: image)
            let settings = ScreenshotSaveSettings(defaults: defaults)
            let change = pasteboard.changeCount
            Task { @MainActor [weak self] in
                let result = await Task.detached(priority: .userInitiated) { () -> Result<Data?, Error> in
                    Result {
                        if action == .save {
                            try Self.saveScreenshot(image, settings: settings, name: name)
                            return nil
                        }
                        guard let data = encodeScreenshot(image, type: .png, title: name + ".png") else {
                            throw CocoaError(.fileWriteUnknown)
                        }
                        return data
                    }
                }.value
                guard let self, self.exportID == token else { return }
                self.exporting = false
                do {
                    if let png = try result.get() {
                        guard self.pasteboard.changeCount == change else {
                            self.report(L("剪贴板内容已更改"), detail: L("已取消本次复制。")); return
                        }
                        guard self.writeScreenshot(png, name: name + ".png") else {
                            self.report(L("无法写入剪贴板")); return
                        }
                    }
                    if original == nil { self.history.remember(entry) }
                    self.cancel()
                } catch { self.report(L("无法输出截图"), detail: error.localizedDescription) }
            }
        case .pin:
            if original == nil { history.remember(entry) }
            cancel()
            pin(entry, frame: frame)
        }
    }

    private func copyRecognizedText(_ value: String) -> Bool {
        let item = NSPasteboardItem()
        item.setString(value, forType: .string)
        if let id = Bundle.main.bundleIdentifier {
            item.setString(id, forType: .init("org.nspasteboard.source"))
        }
        pasteboard.clearContents()
        guard pasteboard.writeObjects([item]) else { return false }
        onCopy()
        return true
    }

    nonisolated private static func saveScreenshot(_ image: CGImage, settings: ScreenshotSaveSettings, name: String) throws {
        let files = FileManager.default
        let folder = URL(fileURLWithPath: settings.expandedDirectory, isDirectory: true)
        let fileExtension = settings.format.rawValue
        guard let data = encodeScreenshot(image, type: settings.format.type, quality: Double(settings.quality) / 100,
                                          title: name + "." + fileExtension) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let temporary = folder.appendingPathComponent(".qilan-" + UUID().uuidString)
        defer { try? files.removeItem(at: temporary) }
        try data.write(to: temporary, options: .atomic)

        // Publish the complete image without replacing an existing screenshot.
        var number = 1
        while true {
            let filename = number == 1 ? name : "\(name) \(number)"
            let destination = folder.appendingPathComponent(filename).appendingPathExtension(fileExtension)
            do {
                try files.moveItem(at: temporary, to: destination)
                return
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                number += 1
            }
        }
    }

    func pinSelectionOrClipboard() {
        guard request == nil, sampler == nil else { return }
        if !overlays.isEmpty {
            selectedOverlay?.canvas?.pinSelectedImage()
            return
        }
        let image = NSImage(pasteboard: pasteboard)
            ?? (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?
                .lazy.compactMap { NSImage(contentsOf: $0) }.first
        guard let image, image.isValid else {
            report(L("剪贴板里没有可贴的图片"), detail: L("复制一张图片，或从 Finder 复制一个图片文件。"))
            return
        }
        let bitmap = image.representations.compactMap { $0 as? NSBitmapImageRep }
            .max { CGFloat($0.pixelsWide) * CGFloat($0.pixelsHigh) < CGFloat($1.pixelsWide) * CGFloat($1.pixelsHigh) }
        guard let pixels = bitmap?.cgImage ?? image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            report(L("无法读取剪贴板图片"))
            return
        }
        let entry = HistoryImage(image: pixels, size: image.size, recall: nil)
        history.remember(entry)
        pinClipboardImage(entry, near: NSEvent.mouseLocation)
    }

    func pinQuickImage(_ image: CGImage) {
        let scale = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }?.backingScaleFactor ?? 1
        let size = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        let entry = HistoryImage(image: image, size: size, recall: nil)
        history.remember(entry)
        pinClipboardImage(entry, near: NSEvent.mouseLocation)
    }

    private func pinClipboardImage(_ image: HistoryImage, near point: CGPoint) {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main,
              image.size.width > 0, image.size.height > 0 else { return }
        let visible = screen.visibleFrame
        let fit = min(1, visible.width * 0.7 / image.size.width, visible.height * 0.7 / image.size.height)
        let size = NSSize(width: max(1, image.size.width * fit), height: max(1, image.size.height * fit))
        let x = max(visible.minX, min(point.x, visible.maxX - size.width))
        let y = max(visible.minY, min(point.y - size.height, visible.maxY - size.height))
        pin(image, frame: CGRect(origin: CGPoint(x: x, y: y), size: size))
    }

    private func pin(_ entry: HistoryImage, frame: CGRect) {
        let panel = PinnedImagePanel(contentRect: frame,
                                     styleMask: [.borderless, .resizable, .nonactivatingPanel],
                                     backing: .buffered, defer: false)
        panel.animationBehavior = .none
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.becomesKeyOnlyIfNeeded = true
        panel.historyID = entry.id
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let view = PinnedImageView(frame: CGRect(origin: .zero, size: frame.size))
        view.setAccessibilityRole(.image)
        panel.contentView = view
        panel.initialFirstResponder = view
        panel.configureResize(for: frame.size)
        view.displayImage(entry.image)
        panel.setFrame(frame, display: false)
        panel.onHistoryKey = { [weak self, weak panel] event in
            guard let self, let panel, let step = self.historyStep(event) else { return false }
            self.browsePinHistory(in: panel, step: step)
            return true
        }
        panel.onClose = { [weak self, weak panel] in self?.pins.removeAll { $0 === panel } }
        pins.append(panel)
        panel.orderFrontRegardless()
        panel.makeKey()
        panel.makeFirstResponder(view)
    }

    private func browsePinHistory(in panel: PinnedImagePanel, step: Int) {
        let previous = panel.historyTask
        panel.historyTask = Task { @MainActor [weak self, weak panel] in
            await previous?.value
            guard let self, let panel, let view = panel.contentView as? PinnedImageView,
                  self.pins.contains(panel), !Task.isCancelled,
                  let entry = await self.history.neighbor(of: panel.historyID, step: step, fromNewestWhenMissing: false, includeRecall: false),
                  self.pins.contains(panel), !Task.isCancelled else { return }
            panel.historyID = entry.id
            let frame = panel.frame
            let factor = max(frame.width, frame.height) / max(entry.size.width, entry.size.height)
            let size = CGSize(width: entry.size.width * factor, height: entry.size.height * factor)
            panel.configureResize(for: size)
            panel.setFrame(CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2,
                                  width: size.width, height: size.height), display: true)
            view.displayImage(entry.image)
        }
    }

    func copyColor(_ value: String) -> Bool {
        pasteboard.clearContents()
        guard pasteboard.setString(value, forType: .string) else { return false }
        onCopy()
        return true
    }

    func pickColor(onFinish: (() -> Void)? = nil) {
        guard request == nil, overlays.isEmpty, sampler == nil else { onFinish?(); return }
        colorPreview?.close()
        colorPreview = nil
        let sampler = NSColorSampler()
        self.sampler = sampler
        acceptsSample = true
        sampler.show { [weak self] color in
            DispatchQueue.main.async {
                guard let self else { return }
                self.sampler = nil
                guard self.acceptsSample else { return }
                onFinish?()
                guard let color = color?.usingColorSpace(.sRGB) else { return }
                let sample = SampledColors.Swatch(color)
                self.colors.record(sample)
                let format = self.colors.format
                let value = sample.value(format)
                let copied = self.copyColor(value)
                let extra = format == .hex ? sample.value(.rgb) : sample.id
                self.showColor(color, label: value + "   " + extra,
                               status: copied ? L("已复制 ") + format.rawValue : L("无法写入剪贴板"))
            }
        }
    }

    private func showColor(_ color: NSColor, label: String, status: String) {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }
        let frame = screen.visibleFrame
        let swatch = NSView(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
        swatch.wantsLayer = true
        swatch.layer?.backgroundColor = color.cgColor
        swatch.layer?.cornerRadius = 5
        swatch.layer?.borderWidth = 1
        swatch.layer?.borderColor = NSColor.separatorColor.cgColor
        let value = NSTextField(labelWithString: label)
        value.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
        let message = NSTextField(labelWithString: status)
        message.textColor = .secondaryLabelColor
        message.font = .systemFont(ofSize: 11)
        let text = NSStackView(views: [value, message])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 3
        let stack = NSStackView(views: [swatch, text])
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        swatch.widthAnchor.constraint(equalToConstant: 28).isActive = true
        swatch.heightAnchor.constraint(equalToConstant: 28).isActive = true
        let content = stack.fittingSize
        let size = defaults.interfaceSize.scaled(content.width, content.height)
        let origin = CGPoint(x: max(frame.minX, min(mouse.x + 12, frame.maxX - size.width)),
                             y: max(frame.minY, min(mouse.y + 12, frame.maxY - size.height)))
        let panel = NSPanel(contentRect: CGRect(origin: origin, size: size), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        let background = NSVisualEffectView(frame: CGRect(origin: .zero, size: size))
        background.material = .hudWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 10
        background.layer?.masksToBounds = true
        background.setBoundsSize(content)
        stack.frame = background.bounds
        background.addSubview(stack)
        panel.contentView = background
        colorPreview = panel
        panel.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self, weak panel] in
            guard let self, let panel, self.colorPreview === panel else { return }
            panel.close()
            self.colorPreview = nil
        }
    }

    private func report(_ title: String, detail: String = "") {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        // Keep errors visible over a selection and return to editing on dismissal.
        let visible = overlays.filter(\.isVisible)
        for panel in visible { panel.orderOut(nil) }
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
        if !visible.isEmpty { restoreOverlays() }
    }
}

enum ScreenshotOutput { case copy, pin, save, scroll }

func encodeScreenshot(_ image: CGImage, type: UTType, quality: Double = 0.8, title: String? = nil) -> Data? {
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
    var options: [CFString: Any] = [:]
    if type == .jpeg { options[kCGImageDestinationLossyCompressionQuality] = quality }
    if let title, type == .png { options[kCGImagePropertyPNGDictionary] = [kCGImagePropertyPNGTitle: title] }
    CGImageDestinationAddImage(destination, image, options as CFDictionary)
    return CGImageDestinationFinalize(destination) ? data as Data : nil
}
