import AppKit
import ApplicationServices
import CoreImage
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

final class ScreenshotTextEditor: NSTextView {
    var onConfirm: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.shift, .command, .control, .option])
        if (event.keyCode == 36 || event.keyCode == 76), !hasMarkedText() {
            if modifiers == .shift {
                insertNewline(nil)
                return
            }
            if modifiers.isEmpty {
                onConfirm?()
                return
            }
        }
        super.keyDown(with: event)
    }
}

final class ScreenshotSizeSlider: NSSlider {
    private(set) var isTracking = false
    var onTrackingEnd: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        isTracking = true
        defer {
            isTracking = false
            onTrackingEnd?()
        }
        super.mouseDown(with: event)
    }
}

// Give Core Animation the original pixels. Only the annotations need AppKit drawing.
final class ScreenshotBackdrop: NSView {
    var showsLiveImage = true
    private let live = CALayer()
    private let history = CALayer()
    private let patch = CALayer()
    private let shade = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        let images = CALayer()
        let host = NSView(frame: bounds)
        host.layer = images
        host.wantsLayer = true
        host.autoresizingMask = [.width, .height]
        addSubview(host)
        images.masksToBounds = true
        for image in [live, history, patch] {
            image.magnificationFilter = .nearest
            images.addSublayer(image)
        }
        shade.fillRule = .evenOdd
        shade.fillColor = CGColor(gray: 0, alpha: 0.5)
        images.addSublayer(shade)
    }

    required init?(coder: NSCoder) { nil }

    func update(liveImage: CGImage, recall: ScreenshotRecall?, imageFrame: CGRect, patchFrame: CGRect) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        live.frame = bounds
        live.contents = showsLiveImage ? liveImage : nil
        live.backgroundColor = showsLiveImage ? nil : CGColor(gray: 0.18, alpha: 1)
        live.isHidden = recall != nil && imageFrame.contains(bounds)
        history.frame = imageFrame
        history.contents = recall?.source
        patch.frame = patchFrame
        patch.contents = recall?.patch
        CATransaction.commit()
    }

    func shadeOutside(_ selection: CGRect?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shade.frame = bounds
        let path = CGMutablePath()
        path.addRect(bounds)
        if let visible = selection?.intersection(bounds), !visible.isNull { path.addRect(visible) }
        shade.path = path
        CATransaction.commit()
    }
}

final class ScreenshotCanvas: NSView, NSTextFieldDelegate, NSTextViewDelegate {
    var onInteract: (() -> Void)?
    var onBrowse: (() -> Void)?
    var onOutput: ((ScreenshotOutput, CGImage, CGRect, CGSize, ScreenshotRecall?) -> Void)?
    var onCopyText: ((String) -> Bool)?

    private enum Tool: Int, CaseIterable {
        case select, rectangle, arrow, pen, text, mosaic

        var title: String {
            switch self {
            case .select: return L("调整选区")
            case .rectangle: return L("矩形")
            case .arrow: return L("箭头")
            case .pen: return L("画笔")
            case .text: return L("文字")
            case .mosaic: return L("马赛克")
            }
        }

        var symbol: String? {
            switch self {
            case .select: return "viewfinder"
            case .rectangle: return "rectangle"
            case .arrow: return "arrow.up.right"
            case .pen: return "pencil"
            case .text, .mosaic: return nil
            }
        }

        var sizeRange: ClosedRange<Int>? {
            switch self {
            case .rectangle, .arrow, .pen: return 1...20
            case .text: return 10...72
            case .select, .mosaic: return nil
            }
        }

        var styleKey: String { "screenshot.annotation." + String(describing: self) }
    }

    private struct Style {
        var hex: String
        var size: Int

        var color: NSColor {
            let rgb = UInt32(hex.dropFirst(), radix: 16) ?? 0xFF403B
            return NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }

        static func normalizedHex(_ value: String) -> String? {
            let cleaned = value.trimmingCharacters(in: .whitespacesAndNewlines)
            let digits = cleaned.hasPrefix("#") ? String(cleaned.dropFirst()) : cleaned
            guard digits.utf8.count == 6, digits.utf8.allSatisfy({
                (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
            }) else { return nil }
            return "#" + digits.uppercased()
        }
    }

    private static let swatches: [(name: String, hex: String)] = [
        ("红色", "#FF403B"), ("橙色", "#FF9335"), ("黄色", "#FFD642"), ("绿色", "#55D976"),
        ("蓝色", "#3C9AFF"), ("紫色", "#B178FF"), ("白色", "#FFFFFF"), ("黑色", "#000000"),
    ]

    private final class TextLayout {
        private let storage: NSTextStorage
        private let manager = NSLayoutManager()
        private let container: NSTextContainer
        let width: CGFloat
        let size: CGSize

        init(value: String, style: Style, width: CGFloat) {
            self.width = width
            storage = NSTextStorage(string: value, attributes: [
                .font: NSFont.systemFont(ofSize: CGFloat(style.size), weight: .semibold),
                .foregroundColor: style.color,
            ])
            container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            manager.addTextContainer(container)
            storage.addLayoutManager(manager)
            manager.ensureLayout(for: container)
            let used = manager.usedRect(for: container)
            size = CGSize(width: ceil(used.maxX), height: ceil(used.maxY))
        }

        var value: String { storage.string }

        func draw() {
            manager.drawGlyphs(forGlyphRange: manager.glyphRange(for: container), at: .zero)
        }
    }

    private struct TextMark {
        var layout: TextLayout
        var center: CGPoint
        let style: Style
        var rotation: CGFloat = 0
        var scale: CGFloat = 1

        var textBounds: CGRect {
            let width = layout.size.width
            let height = layout.size.height
            return CGRect(x: -width / 2, y: -height / 2, width: width, height: height)
        }

        var transform: CGAffineTransform {
            CGAffineTransform(translationX: center.x, y: center.y).rotated(by: rotation).scaledBy(x: scale, y: scale)
        }

        var box: CGRect { textBounds.insetBy(dx: -4 / scale, dy: -4 / scale) }
        var corners: [CGPoint] {
            [CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY),
             CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.minX, y: box.maxY)].map { $0.applying(transform) }
        }
        var topLeft: CGPoint { CGPoint(x: textBounds.minX, y: textBounds.maxY).applying(transform) }

        mutating func alignTopLeft(to target: CGPoint) {
            let origin = topLeft
            center.x += target.x - origin.x
            center.y += target.y - origin.y
        }

        func contains(_ point: CGPoint) -> Bool { box.contains(point.applying(transform.inverted())) }
    }

    private enum Mark {
        case rectangle(CGRect, Style)
        case arrow(CGPoint, CGPoint, Style)
        case pen([CGPoint], Style)
        case text(TextMark)
        case mosaic(CGRect)

        var style: Style? {
            switch self {
            case .rectangle(_, let style), .arrow(_, _, let style), .pen(_, let style):
                return style
            case .text, .mosaic:
                return nil
            }
        }

        var strokeTool: Tool? {
            switch self {
            case .rectangle: return .rectangle
            case .arrow: return .arrow
            default: return nil
            }
        }

        var strokePoints: [CGPoint] {
            switch self {
            case .rectangle(let rect, _):
                return [rect.origin, CGPoint(x: rect.maxX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.maxY),
                        CGPoint(x: rect.minX, y: rect.maxY)]
            case .arrow(let start, let end, _): return [start, end]
            default: return []
            }
        }

        func styled(_ style: Style) -> Mark {
            switch self {
            case .rectangle(let rect, _): return .rectangle(rect, style)
            case .arrow(let start, let end, _): return .arrow(start, end, style)
            default: return self
            }
        }
    }

    private struct Edges: OptionSet {
        let rawValue: Int
        static let left = Edges(rawValue: 1 << 0)
        static let right = Edges(rawValue: 1 << 1)
        static let bottom = Edges(rawValue: 1 << 2)
        static let top = Edges(rawValue: 1 << 3)
    }

    private enum Drag {
        case select(CGPoint), move(CGPoint, CGRect), resize(Edges, CGRect), draw(CGPoint)
        case text(index: Int, start: CGPoint, original: TextMark, mode: TextDrag, previous: [Mark])
        case stroke(index: Int, start: CGPoint, original: Mark, mode: StrokeDrag, previous: [Mark])
    }

    private enum TextDrag { case move, scale, rotate }
    private enum StrokeDrag { case move, start, end, corner(Int) }

    private struct LiveSelection {
        let selection: CGRect?
        let tool: Tool
        let marks: [Mark]
        let undoMarks: [[Mark]]
        let redoMarks: [[Mark]]
        let recognition: ScreenshotRecognition
    }

    private let liveImage: CGImage
    private let defaults: SettingsStore
    private var liveSelection: LiveSelection?
    private var recalled: ScreenshotRecall?
    private var recalledFrame: CGRect?
    private var image: CGImage { recalled?.source ?? liveImage }
    private var imageBounds: CGRect { recalledFrame ?? bounds }
    private var mosaic: CGImage?
    private static let mosaicContext = CIContext(options: [.cacheIntermediates: false])
    private func makeMosaic() -> CGImage? {
        let source = CIImage(cgImage: image)
        let filtered = source.clampedToExtent().applyingFilter("CIPixellate", parameters: [
            kCIInputScaleKey: 12 * scaleX,
        ]).cropped(to: source.extent)
        return Self.mosaicContext.createCGImage(filtered, from: source.extent)
    }
    private var scaleX: CGFloat { CGFloat(image.width) / imageBounds.width }
    private var scaleY: CGFloat { CGFloat(image.height) / imageBounds.height }
    private var selection: CGRect?
    private var drag: Drag?
    private var tool = Tool.select
    private var marks: [Mark] = []
    private var undoMarks: [[Mark]] = []
    private var redoMarks: [[Mark]] = []
    private var draft: Mark?
    private var penPoints: [CGPoint] = []
    private var textEditor: ScreenshotTextEditor?
    private var textLocation: CGPoint?
    private var selectedAnnotation: Int? {
        didSet {
            if selectedAnnotation != oldValue { updateStyleRow() }
        }
    }
    private var editingText: Int?
    private let toolbar = NSVisualEffectView()
    private let toolbarStack = NSStackView()
    private let styleRow = NSStackView()
    private let tools = NSSegmentedControl()
    private let colors = NSSegmentedControl()
    private let hexField = NSTextField()
    private let sizeSlider = ScreenshotSizeSlider()
    private let sizeLabel = NSTextField(labelWithString: "")
    private let undo = NSButton()
    private let redo = NSButton()
    private var recognition = ScreenshotRecognition()
    private let recognitionRow = NSStackView()
    private let recognitionLabel = NSTextField(labelWithString: "")
    private lazy var redact = NSButton(title: L("智能打码"), target: self, action: #selector(toggleRedaction))
    private lazy var recognize = NSButton(title: L("提取文字"), target: self, action: #selector(recognizeText))
    private lazy var copyText = NSButton(title: L("复制全部"), target: self, action: #selector(copyRecognizedText))
    private lazy var scroll = NSButton(title: L("长截图"), target: self, action: #selector(startScrolling))
    private lazy var save = NSButton(title: L("保存"), target: self, action: #selector(saveImage))
    private lazy var copyButton = NSButton(title: L("复制"), target: self, action: #selector(copyImage))
    private lazy var pin = NSButton(title: L("贴图"), target: self, action: #selector(pinImage))
    private var toolbarSize: CGSize = .zero
    private var style = Style(hex: "#FF403B", size: 3)
    private var recordedSliderChange = false
    private var sizeScrollRemainder: CGFloat = 0
    private var selectedStroke: Mark? {
        guard let index = selectedAnnotation, marks.indices.contains(index),
              marks[index].strokeTool != nil else { return nil }
        return marks[index]
    }
    private var styleTool: Tool { selectedStroke?.strokeTool ?? tool }
    private var shownStyle: Style { selectedStroke?.style ?? style }
    var canBrowseHistory: Bool {
        textEditor == nil && hexField.currentEditor() == nil && drag == nil && !recognition.dragging
    }
    var isUnmodifiedHistoryImage: Bool {
        guard let recalled, let selection else { return false }
        return !recognition.redacting && marks.isEmpty && selection == viewRect(recalled.pixels)
    }

    init(frame: CGRect, image: CGImage, defaults: SettingsStore) {
        liveImage = image
        self.defaults = defaults
        super.init(frame: frame)
        configureToolbar()
        redraw()
    }

    func showHistory(image: CGImage, size: CGSize, recall: ScreenshotRecall?) {
        let history = recall ?? ScreenshotRecall(source: image, logicalSize: size,
                                                 pixels: CGRect(x: 0, y: 0, width: image.width, height: image.height),
                                                 patch: nil, fillsScreen: false)
        if liveSelection == nil {
            liveSelection = LiveSelection(selection: selection, tool: tool, marks: marks,
                                          undoMarks: undoMarks, redoMarks: redoMarks, recognition: recognition)
        }
        clearSelection()
        recalled = history
        let actualScale = window?.backingScaleFactor ?? 1
        let backingScale = recall == nil ? max(actualScale, CGFloat(image.height) / max(1, bounds.height - 108),
                                                 CGFloat(image.width) / max(1, bounds.width - 32)) : actualScale
        let native = CGSize(width: CGFloat(history.source.width) / backingScale,
                            height: CGFloat(history.source.height) / backingScale)
        // Keep a source pixel on a display pixel, including when recalling a different monitor.
        // On a smaller screen, keep the saved selection in view.
        func origin(length: CGFloat, available: CGFloat, selectedCenter: CGFloat) -> CGFloat {
            let offset = length <= available ? (available - length) / 2
                : max(available - length, min(0, available / 2 - selectedCenter))
            return (offset * backingScale).rounded() / backingScale
        }
        let x = origin(length: native.width, available: bounds.width, selectedCenter: history.pixels.midX / backingScale)
        let y = origin(length: native.height, available: bounds.height, selectedCenter: native.height - history.pixels.midY / backingScale)
        recalledFrame = CGRect(origin: CGPoint(x: x, y: y), size: native)
        selection = viewRect(history.pixels)
        updateBackdrop()
        mosaic = nil
        redraw()
    }

    func restoreLive() {
        guard let liveSelection else { return }
        clearSelection()
        self.liveSelection = nil
        recalled = nil
        recalledFrame = nil
        updateBackdrop()
        mosaic = nil
        selection = liveSelection.selection
        selectTool(liveSelection.tool)
        marks = liveSelection.marks
        undoMarks = liveSelection.undoMarks
        redoMarks = liveSelection.redoMarks
        recognition = liveSelection.recognition
        redraw()
    }

    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func configureToolbar() {
        tools.segmentCount = Tool.allCases.count
        tools.trackingMode = .selectOne
        tools.segmentStyle = .rounded
        tools.target = self
        tools.action = #selector(changeTool)
        tools.selectedSegment = Tool.select.rawValue
        for item in Tool.allCases {
            let index = item.rawValue
            if item == .text {
                let icon = NSImage(size: CGSize(width: 17, height: 18), flipped: false) { bounds in
                    let letter = "T" as NSString
                    let attributes: [NSAttributedString.Key: Any] = [
                        .font: NSFont.systemFont(ofSize: 15, weight: .bold), .foregroundColor: NSColor.black,
                    ]
                    let size = letter.size(withAttributes: attributes)
                    letter.draw(at: CGPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2),
                                withAttributes: attributes)
                    return true
                }
                icon.isTemplate = true
                icon.accessibilityDescription = item.title
                tools.setImage(icon, forSegment: index)
            } else if let symbol = item.symbol,
                      let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: item.title) {
                tools.setImage(icon.withSymbolConfiguration(.init(pointSize: 14, weight: .semibold)) ?? icon,
                               forSegment: index)
            } else {
                tools.setLabel(item.title, forSegment: index)
            }
            tools.setToolTip(item.title, forSegment: index)
            tools.setWidth(item == .mosaic ? 60 : 32, forSegment: index)
        }
        configureHistoryButton(undo, title: L("撤销"), symbol: "arrow.uturn.backward", shortcut: "⌘Z", action: #selector(undoMark))
        configureHistoryButton(redo, title: L("重做"), symbol: "arrow.uturn.forward", shortcut: "⌘⇧Z", action: #selector(redoMark))
        save.toolTip = L("按截图设置中的位置和格式保存（⌘S）")
        redact.toolTip = L("在本机识别邮箱与电话号码，点 × 移除单处遮盖。分享前请核对。")
        recognize.toolTip = L("在原图上拖选并复制文字（⌘⇧C）")
        for button in [redact, recognize] {
            button.setButtonType(.pushOnPushOff)
        }
        let close = NSButton(title: L("取消"), target: self, action: #selector(cancelSelection))
        close.toolTip = L("取消（Esc）")
        let history = NSButton()
        configureHistoryButton(history, title: L("截图历史"), symbol: "photo.stack", shortcut: "⌘Y",
                               action: #selector(openHistory))
        scroll.toolTip = L("在未标注的选区内向下滚动，自动拼接")
        let actions = NSStackView(views: [tools, undo, redo, history, scroll, redact, recognize, save, copyButton, pin, close])
        actions.spacing = 5
        if actions.fittingSize.width * defaults.interfaceSize.scale + 32 > bounds.width {
            actions.spacing = 2
            for case let button as NSButton in actions.arrangedSubviews { button.controlSize = .small }
        }
        configureStyleRow()
        recognitionRow.spacing = 9
        recognitionRow.edgeInsets = NSEdgeInsets(top: 0, left: 5, bottom: 2, right: 5)
        recognitionLabel.font = .systemFont(ofSize: 12, weight: .medium)
        recognitionLabel.textColor = .secondaryLabelColor
        copyText.controlSize = .small
        copyText.toolTip = L("复制识别文字（⌘C）")
        recognitionRow.addArrangedSubview(recognitionLabel)
        recognitionRow.addArrangedSubview(copyText)
        recognitionRow.isHidden = true
        toolbarStack.orientation = .vertical
        toolbarStack.alignment = .leading
        toolbarStack.spacing = 6
        toolbarStack.edgeInsets = NSEdgeInsets(top: 6, left: 8, bottom: 6, right: 8)
        toolbarStack.addArrangedSubview(actions)
        toolbarStack.addArrangedSubview(styleRow)
        toolbarStack.addArrangedSubview(recognitionRow)
        toolbar.material = .hudWindow
        toolbar.appearance = NSAppearance(named: .darkAqua)
        toolbar.state = .active
        toolbar.wantsLayer = true
        toolbar.layer?.cornerRadius = 9
        toolbar.layer?.masksToBounds = true
        toolbar.addSubview(toolbarStack)
        selectTool(.select)
        toolbar.isHidden = true
        addSubview(toolbar)
    }

    @objc private func openHistory() {
        commitText()
        window?.makeFirstResponder(self)
        if canBrowseHistory { onBrowse?() }
    }

    private func configureHistoryButton(_ button: NSButton, title: String, symbol: String, shortcut: String, action: Selector) {
        if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: title) {
            button.image = image.withSymbolConfiguration(.init(pointSize: 13, weight: .semibold)) ?? image
            button.imagePosition = .imageOnly
        } else {
            button.title = title
        }
        button.setAccessibilityLabel(title)
        button.target = self
        button.action = action
        button.bezelStyle = .rounded
        button.toolTip = "\(title)（\(shortcut)）"
    }

    private func configureStyleRow() {
        colors.segmentCount = Self.swatches.count
        colors.segmentStyle = .rounded
        colors.trackingMode = .selectOne
        colors.target = self
        colors.action = #selector(chooseSwatch)
        colors.setAccessibilityLabel(L("标注颜色"))
        for (index, swatch) in Self.swatches.enumerated() {
            let color = Style(hex: swatch.hex, size: 0).color
            let image = NSImage(size: CGSize(width: 16, height: 16), flipped: false) { bounds in
                let circle = NSBezierPath(ovalIn: bounds.insetBy(dx: 2, dy: 2))
                color.setFill()
                circle.fill()
                NSColor.white.withAlphaComponent(0.55).setStroke()
                circle.lineWidth = 1
                circle.stroke()
                return true
            }
            image.accessibilityDescription = L(swatch.name)
            colors.setImage(image, forSegment: index)
            colors.setToolTip(L(swatch.name), forSegment: index)
            colors.setWidth(22, forSegment: index)
        }
        hexField.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        hexField.placeholderString = "#RRGGBB"
        hexField.toolTip = L("输入十六进制颜色，如 #FF403B")
        hexField.setAccessibilityLabel(L("自定义颜色"))
        hexField.target = self
        hexField.action = #selector(applyHexColor)
        hexField.delegate = self
        hexField.widthAnchor.constraint(equalToConstant: 70).isActive = true
        sizeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        sizeLabel.widthAnchor.constraint(equalToConstant: 50).isActive = true
        sizeSlider.target = self
        sizeSlider.action = #selector(changeSize)
        sizeSlider.isContinuous = true
        sizeSlider.onTrackingEnd = { [weak self] in self?.recordedSliderChange = false }
        sizeSlider.widthAnchor.constraint(equalToConstant: 94).isActive = true
        for view in [NSTextField(labelWithString: L("颜色")), colors, hexField, sizeLabel, sizeSlider] {
            styleRow.addArrangedSubview(view)
        }
        styleRow.spacing = 7
    }

    private func selectTool(_ next: Tool) {
        tool = next
        sizeScrollRemainder = 0
        tools.selectedSegment = next.rawValue
        if let range = next.sizeRange {
            let key = next.styleKey
            let hex = defaults.string(forKey: key + ".color").flatMap(Style.normalizedHex) ?? Self.swatches[0].hex
            let saved = defaults.integer(forKey: key + ".size")
            style = Style(hex: hex, size: range.contains(saved) ? saved : (next == .text ? 18 : 3))
        }
        updateStyleRow()
    }

    private func updateStyleRow() {
        let editingTool = styleTool
        styleRow.isHidden = editingTool.sizeRange == nil
        if let range = editingTool.sizeRange {
            sizeSlider.minValue = Double(range.lowerBound)
            sizeSlider.maxValue = Double(range.upperBound)
            sizeSlider.setAccessibilityLabel(editingTool == .text ? L("字号") : L("线宽"))
            updateStyleControls()
        }
        sizeToolbar()
    }

    private func sizeToolbar() {
        // Scale the controls only. The selection and annotations stay in screen coordinates.
        let content = toolbarStack.fittingSize
        let scale = min(defaults.interfaceSize.scale, max(1, bounds.width - 16) / max(1, content.width))
        toolbarSize = CGSize(width: content.width * scale, height: content.height * scale)
        toolbarStack.frame = CGRect(origin: .zero, size: content)
    }

    private func updateRecognition(for selection: CGRect) {
        if recognition.active {
            let pixels = pixelRect(selection)
            recognition.prepare(pixels: pixels, render: {
                renderSelection(pixels: pixels, includeMasks: false)
            }, completion: { [weak self, weak recognition] in
                guard let self, self.recognition === recognition else { return }
                self.redraw()
            })
        }
        let reading = recognition.reading
        let redacting = recognition.redacting
        redact.state = redacting ? .on : .off
        recognize.state = reading ? .on : .off
        redact.bezelColor = redacting ? .controlAccentColor : nil
        recognize.bezelColor = reading ? .controlAccentColor : nil
        recognitionRow.isHidden = !recognition.active
        recognitionLabel.stringValue = recognition.status
        copyText.isHidden = !reading
        copyText.isEnabled = recognition.canCopy
        copyText.title = recognition.hasSelection ? L("复制所选") : L("复制全部")
        copyButton.title = reading ? L("复制图片") : L("复制")
        copyButton.toolTip = reading ? L("复制截图，保留打码") : L("复制（↵ / ⌘C）")
        for button in [save, copyButton, pin] { button.isEnabled = recognition.canExport }
        scroll.isEnabled = recalled == nil && marks.isEmpty && !recognition.active
        sizeToolbar()
    }

    private func updateStyleControls() {
        let hex = shownStyle.hex
        hexField.stringValue = hex
        colors.selectedSegment = Self.swatches.firstIndex { $0.hex == hex } ?? -1
        updateSizeControls()
    }

    private func updateSizeControls() {
        let size = shownStyle.size
        sizeSlider.integerValue = size
        sizeLabel.stringValue = (styleTool == .text ? L("字号 ") : L("线宽 ")) + String(size)
        if let textEditor, let textLocation { layoutTextEditor(textEditor, near: textLocation) }
    }

    @objc private func chooseSwatch() {
        guard Self.swatches.indices.contains(colors.selectedSegment) else { return }
        setColor(Self.swatches[colors.selectedSegment].hex)
    }

    @objc private func applyHexColor() {
        setColor(Style.normalizedHex(hexField.stringValue) ?? shownStyle.hex)
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        if notification.object as? NSTextField === hexField { applyHexColor() }
    }

    private func setColor(_ hex: String) {
        guard styleTool.sizeRange != nil else { return }
        var next = shownStyle
        next.hex = hex
        applyStyle(next, preference: ".color", value: hex)
    }

    @objc private func changeSize() {
        setSize(Int(sizeSlider.doubleValue.rounded()))
    }

    private func setSize(_ value: Int) {
        guard let range = styleTool.sizeRange else { return }
        let size = min(range.upperBound, max(range.lowerBound, value))
        guard size != shownStyle.size else { return }
        var next = shownStyle
        next.size = size
        applyStyle(next, preference: ".size", value: size)
    }

    private func applyStyle(_ next: Style, preference: String, value: Any) {
        if let index = selectedAnnotation, let stroke = selectedStroke, let previous = stroke.style {
            if next.hex != previous.hex || next.size != previous.size {
                let trackingSize = preference == ".size" && sizeSlider.isTracking
                if !trackingSize || !recordedSliderChange { rememberChange(from: marks) }
                if trackingSize { recordedSliderChange = true }
                marks[index] = stroke.styled(next)
            }
        } else {
            style = next
            defaults.set(value, forKey: tool.styleKey + preference)
        }
        updateStyleControls()
        redraw()
    }

    func scrollSize(with event: NSEvent) -> Bool {
        guard !toolbar.isHidden, drag == nil, styleTool.sizeRange != nil else { return false }
        guard event.momentumPhase.isEmpty else { return true }
        let delta = event.scrollingDeltaY
        let increment = styleTool == .text ? 2 : 1
        if event.hasPreciseScrollingDeltas {
            if event.phase.contains(.began) || event.phase.contains(.cancelled) { sizeScrollRemainder = 0 }
            guard !event.phase.contains(.cancelled) else { return true }
            let threshold: CGFloat = 14
            sizeScrollRemainder += delta
            let steps = Int(sizeScrollRemainder / threshold)
            sizeScrollRemainder -= CGFloat(steps) * threshold
            if event.phase.contains(.ended) { sizeScrollRemainder = 0 }
            setSize(shownStyle.size + steps * increment)
        } else if delta != 0 {
            setSize(shownStyle.size + (delta > 0 ? increment : -increment))
        }
        return true
    }

    override func scrollWheel(with event: NSEvent) {
        guard var frame = recalledFrame, drag == nil, textEditor == nil,
              frame.width > bounds.width || frame.height > bounds.height else {
            super.scrollWheel(with: event)
            return
        }
        let backing = window?.backingScaleFactor ?? 1
        let speed: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 16
        func shift(_ start: CGFloat, length: CGFloat, visible: CGFloat, delta: CGFloat) -> CGFloat {
            guard length > visible else { return 0 }
            let position = min(0, max(visible - length, start + delta * speed))
            return (position * backing).rounded() / backing - start
        }
        let sideways = event.modifierFlags.contains(.shift) && event.scrollingDeltaX == 0
        let dx = shift(frame.minX, length: frame.width, visible: bounds.width,
                       delta: sideways ? event.scrollingDeltaY : event.scrollingDeltaX)
        let dy = shift(frame.minY, length: frame.height, visible: bounds.height,
                       delta: sideways ? 0 : -event.scrollingDeltaY)
        guard dx != 0 || dy != 0 else { return }
        frame = frame.offsetBy(dx: dx, dy: dy)
        recalledFrame = frame
        updateBackdrop()
        selection = selection?.offsetBy(dx: dx, dy: dy)
        translateMarks(by: CGPoint(x: dx, y: dy))
        redraw()
    }

    @objc private func changeTool() {
        commitText()
        if recognition.reading { recognition.toggleReading() }
        selectedAnnotation = nil
        selectTool(Tool(rawValue: tools.selectedSegment) ?? .select)
        redraw()
    }

    @objc private func undoMark() {
        commitText()
        if let previous = undoMarks.popLast() {
            recognition.invalidateText()
            redoMarks.append(marks)
            marks = previous
            selectedAnnotation = nil
        }
        redraw()
    }

    @objc private func redoMark() {
        commitText()
        if let next = redoMarks.popLast() {
            recognition.invalidateText()
            undoMarks.append(marks)
            marks = next
            selectedAnnotation = nil
        }
        redraw()
    }

    private func appendMark(_ mark: Mark) {
        rememberChange(from: marks)
        marks.append(mark)
    }

    private func rememberChange(from previous: [Mark]) {
        recognition.invalidateText()
        undoMarks.append(previous)
        redoMarks.removeAll()
    }

    @objc private func copyImage() { finish(.copy) }
    @objc private func startScrolling() {
        commitText()
        guard recalled == nil, marks.isEmpty, !recognition.active else { NSSound.beep(); return }
        finish(.scroll)
    }

    @objc private func toggleRedaction() {
        commitText()
        window?.makeFirstResponder(self)
        selectedAnnotation = nil
        recognition.toggleRedaction()
        redraw()
    }

    @objc private func recognizeText() {
        commitText()
        window?.makeFirstResponder(self)
        selectedAnnotation = nil
        selectTool(.select)
        recognition.toggleReading()
        redraw()
    }

    func exitTextSelection() -> Bool {
        guard recognition.reading else { return false }
        recognizeText()
        return true
    }

    @objc private func copyRecognizedText() {
        guard let onCopyText else { return }
        recognition.copy(using: onCopyText)
        redraw()
    }

    private func copyCurrent() {
        if recognition.reading { copyRecognizedText() } else { copyImage() }
    }

    @objc private func pinImage() { pinSelectedImage() }
    func pinSelectedImage() {
        guard drag == nil else { return }
        finish(.pin)
    }
    @objc private func saveImage() { finish(.save) }

    @objc private func cancelSelection() {
        (window as? ScreenshotPanel)?.onCancel?()
    }

    func clearSelection() {
        commitText()
        recognition = ScreenshotRecognition()
        selection = nil
        marks.removeAll()
        undoMarks.removeAll()
        redoMarks.removeAll()
        penPoints.removeAll()
        draft = nil
        drag = nil
        selectedAnnotation = nil
        selectTool(.select)
        redraw()
    }

    func updateBackdrop() {
        guard let backdrop = superview as? ScreenshotBackdrop else { return }
        backdrop.update(liveImage: liveImage, recall: recalled, imageFrame: imageBounds,
                        patchFrame: recalled.map { viewRect($0.pixels) } ?? .zero)
        backdrop.shadeOutside(selection)
    }

    private func redraw() {
        (superview as? ScreenshotBackdrop)?.shadeOutside(selection)
        if let selection, valid(selection), drag == nil {
            updateRecognition(for: selection)
            let size = toolbarSize
            let x = max(8, min(selection.minX, bounds.maxX - size.width - 8))
            let below = selection.minY - size.height - 8
            let above = selection.maxY + 8
            let y = below >= 8 ? below : above + size.height <= bounds.maxY - 8
                ? above : max(8, selection.minY + 8)
            toolbar.frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
            toolbar.setBoundsSize(toolbarStack.frame.size)
            toolbar.isHidden = false
            undo.isEnabled = !undoMarks.isEmpty
            redo.isEnabled = !redoMarks.isEmpty
        } else {
            toolbar.isHidden = true
        }
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard !toolbar.isHidden else {
            addCursorRect(bounds, cursor: .crosshair)
            return
        }
        let bar = toolbar.frame.intersection(bounds)
        let areas = [
            CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: bar.minY - bounds.minY),
            CGRect(x: bounds.minX, y: bar.maxY, width: bounds.width, height: bounds.maxY - bar.maxY),
            CGRect(x: bounds.minX, y: bar.minY, width: bar.minX - bounds.minX, height: bar.height),
            CGRect(x: bar.maxX, y: bar.minY, width: bounds.maxX - bar.maxX, height: bar.height),
        ]
        for area in areas where !area.isEmpty {
            addCursorRect(area, cursor: .crosshair)
            guard let selection, recognition.active else { continue }
            let crop = viewRect(pixelRect(selection))
            if recognition.reading && area.intersects(crop) {
                addCursorRect(area.intersection(crop), cursor: .iBeam)
            }
            for button in recognition.removeButtons(in: crop) where area.intersects(button) {
                addCursorRect(area.intersection(button), cursor: .pointingHand)
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.interpolationQuality = .none
        guard let selection, !selection.isEmpty else { return }
        context.saveGState()
        context.clip(to: selection)
        drawMarks(in: context, includeDraft: true)
        recognition.draw(in: context, crop: viewRect(pixelRect(selection)), preview: true)
        context.restoreGState()

        let outline = NSColor(srgbRed: 0.28, green: 0.73, blue: 1, alpha: 1).cgColor
        context.setStrokeColor(outline)
        context.setLineWidth(1)
        context.stroke(selection)
        if textEditor == nil, let box = textMark(at: selectedAnnotation) {
            drawTextBox(box, in: context, color: outline)
        }
        if let stroke = selectedStroke { drawStrokeHandles(stroke, in: context, color: outline) }
        if tool == .select, drag == nil, !recognition.reading {
            context.setFillColor(outline)
            for x in [selection.minX, selection.midX, selection.maxX] {
                for y in [selection.minY, selection.midY, selection.maxY] where x != selection.midX || y != selection.midY {
                    context.fill(CGRect(x: x - 2, y: y - 2, width: 4, height: 4))
                }
            }
        }
        let pixels = pixelRect(selection)
        let prefix = recalled == nil ? "" : L("历史 · ")
        let label = "\(prefix)\(Int(pixels.width)) × \(Int(pixels.height)) px" as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11 * defaults.interfaceSize.scale, weight: .medium), .foregroundColor: NSColor.white,
        ]
        let size = label.size(withAttributes: attributes)
        let above = selection.maxY + 6
        let besideToolbar = !toolbar.isHidden && abs(toolbar.frame.minY - above) < 8
        let y = above + size.height + 6 <= bounds.maxY && !besideToolbar ? above : max(0, selection.maxY - size.height - 8)
        let x = max(2, min(selection.minX, bounds.maxX - size.width - 12))
        let badge = CGRect(x: x, y: y, width: size.width + 10, height: size.height + 4)
        NSColor.black.withAlphaComponent(0.8).setFill()
        NSBezierPath(roundedRect: badge, xRadius: 4, yRadius: 4).fill()
        label.draw(at: CGPoint(x: x + 5, y: y + 2), withAttributes: attributes)
    }

    private func drawMarks(in context: CGContext, includeDraft: Bool = false) {
        for (index, mark) in marks.enumerated() where index != editingText { draw(mark, in: context) }
        if includeDraft, let draft { draw(draft, in: context) }
    }

    private func textMark(at index: Int?) -> TextMark? {
        guard let index, marks.indices.contains(index), case .text(let text) = marks[index] else { return nil }
        return text
    }

    private func drawStrokeHandles(_ mark: Mark, in context: CGContext, color: CGColor) {
        context.saveGState()
        context.setStrokeColor(color)
        context.setFillColor(NSColor.white.cgColor)
        context.setLineWidth(1.5)
        for (index, point) in mark.strokePoints.enumerated() {
            let handle = CGRect(x: point.x - 4.5, y: point.y - 4.5, width: 9, height: 9)
            if mark.strokeTool == .arrow, index == 1 {
                context.fillEllipse(in: handle)
                context.strokeEllipse(in: handle)
            } else {
                context.fill(handle)
                context.stroke(handle)
            }
        }
        context.restoreGState()
    }

    private func drawTextBox(_ text: TextMark, in context: CGContext, color: CGColor) {
        let corners = text.corners
        let rotation = rotationControl(for: text)
        context.setStrokeColor(color)
        context.setLineWidth(1.5)
        context.beginPath()
        context.addLines(between: corners)
        context.closePath()
        context.move(to: rotation.stem)
        context.addLine(to: rotation.handle)
        context.strokePath()
        context.setFillColor(NSColor.white.cgColor)
        for point in corners {
            let handle = CGRect(x: point.x - 3.5, y: point.y - 3.5, width: 7, height: 7)
            context.fill(handle)
            context.stroke(handle)
        }
        let handle = CGRect(x: rotation.handle.x - 8, y: rotation.handle.y - 8, width: 16, height: 16)
        context.fillEllipse(in: handle)
        context.strokeEllipse(in: handle)
        let glyph = "↻" as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .bold),
            .foregroundColor: NSColor.black,
        ]
        let size = glyph.size(withAttributes: attributes)
        glyph.draw(at: CGPoint(x: handle.midX - size.width / 2, y: handle.midY - size.height / 2), withAttributes: attributes)
    }

    private func rotationControl(for text: TextMark) -> (stem: CGPoint, handle: CGPoint) {
        let box = text.box
        let distance = 22 / text.scale
        let controls = [
            (CGPoint(x: box.maxX, y: 0), CGPoint(x: box.maxX + distance, y: 0)),
            (CGPoint(x: box.minX, y: 0), CGPoint(x: box.minX - distance, y: 0)),
            (CGPoint(x: 0, y: box.maxY), CGPoint(x: 0, y: box.maxY + distance)),
            (CGPoint(x: 0, y: box.minY), CGPoint(x: 0, y: box.minY - distance)),
        ].map { (stem: $0.0.applying(text.transform), handle: $0.1.applying(text.transform)) }
        let reachable = bounds.insetBy(dx: 12, dy: 12)
        let toolbarArea = toolbar.frame.insetBy(dx: -12, dy: -12)
        if let control = controls.first(where: { reachable.contains($0.handle) && !toolbarArea.contains($0.handle) }) {
            return control
        }
        if let control = controls.first(where: { reachable.contains($0.handle) }) { return control }
        let fallback = controls[0]
        return (fallback.stem, CGPoint(x: min(reachable.maxX, max(reachable.minX, fallback.handle.x)),
                                      y: min(reachable.maxY, max(reachable.minY, fallback.handle.y))))
    }

    private func draw(_ mark: Mark, in context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        if let style = mark.style {
            let color = style.color.cgColor
            context.setStrokeColor(color)
            context.setFillColor(color)
            context.setLineWidth(CGFloat(style.size))
            context.setLineCap(.round)
            context.setLineJoin(.round)
        }
        switch mark {
        case .rectangle(let rect, _):
            context.stroke(rect)
        case .arrow(let start, let end, let style):
            guard let heads = arrowHead(from: start, to: end, width: style.size) else { return }
            context.move(to: start)
            context.addLine(to: end)
            context.strokePath()
            context.move(to: heads.0)
            context.addLine(to: end)
            context.addLine(to: heads.1)
            context.strokePath()
        case .pen(let points, let style):
            guard let first = points.first else { return }
            if points.count == 1 {
                let width = CGFloat(style.size)
                context.fillEllipse(in: CGRect(x: first.x - width / 2, y: first.y - width / 2, width: width, height: width))
            } else {
                context.addLines(between: points)
                context.strokePath()
            }
        case .text(let text):
            context.concatenate(text.transform)
            let bounds = text.textBounds
            context.translateBy(x: bounds.minX, y: bounds.maxY)
            context.scaleBy(x: 1, y: -1)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            text.layout.draw()
            NSGraphicsContext.restoreGraphicsState()
        case .mosaic(let rect):
            if mosaic == nil { mosaic = makeMosaic() }
            guard let mosaic else { return }
            context.clip(to: rect)
            context.interpolationQuality = .none
            context.draw(mosaic, in: imageBounds)
        }
    }

    private func pixelRect(_ rect: CGRect) -> CGRect {
        // A recalled pixel edge can round-trip through fractional screen points.
        func pixelEdge(_ value: CGFloat) -> CGFloat {
            let rounded = value.rounded()
            return abs(value - rounded) < 0.000001 ? rounded : value
        }
        let left = pixelEdge((rect.minX - imageBounds.minX) * scaleX)
        let right = pixelEdge((rect.maxX - imageBounds.minX) * scaleX)
        let top = pixelEdge((imageBounds.maxY - rect.maxY) * scaleY)
        let bottom = pixelEdge((imageBounds.maxY - rect.minY) * scaleY)
        return CGRect(x: left, y: top, width: right - left, height: bottom - top).integral
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }

    private func viewRect(_ pixels: CGRect) -> CGRect {
        CGRect(x: imageBounds.minX + pixels.minX / scaleX, y: imageBounds.maxY - pixels.maxY / scaleY,
               width: pixels.width / scaleX, height: pixels.height / scaleY)
    }

    private func drawRecalledPatch(in context: CGContext) {
        guard let recalled, let patch = recalled.patch else { return }
        context.draw(patch, in: viewRect(recalled.pixels))
    }

    private var minimumSelection: CGSize {
        if recalled != nil {
            return CGSize(width: min(imageBounds.width, 1 / scaleX), height: min(imageBounds.height, 1 / scaleY))
        }
        return CGSize(width: min(3, imageBounds.width), height: min(3, imageBounds.height))
    }

    private func valid(_ rect: CGRect) -> Bool {
        rect.width >= minimumSelection.width && rect.height >= minimumSelection.height
    }

    private func finish(_ output: ScreenshotOutput) {
        guard drag == nil else { return }
        commitText()
        guard let selection, valid(selection), let window else { return }
        guard recognition.canExport else { NSSound.beep(); return }
        let pixels = pixelRect(selection)
        guard let final = renderSelection(pixels: pixels, includeMasks: true) else { NSSound.beep(); return }
        let frame = window.convertToScreen(convert(viewRect(pixels), to: nil))
        let logical = recalled?.logicalSize ?? bounds.size
        let size = CGSize(width: logical.width * pixels.width / CGFloat(image.width),
                          height: logical.height * pixels.height / CGFloat(image.height))
        // A protected export must never retain the original screen as an editable history source.
        let source = recognition.redacting ? nil : ScreenshotRecall(
            source: image, logicalSize: logical, pixels: pixels,
            patch: marks.isEmpty && recalled?.patch == nil ? nil : final, fillsScreen: recalled?.fillsScreen ?? true)
        onOutput?(output, final, frame, size, source)
    }

    private func renderSelection(pixels: CGRect, includeMasks: Bool) -> CGImage? {
        guard let selection, let cropped = image.cropping(to: pixels) else { return nil }
        if marks.isEmpty, recalled?.patch == nil, !includeMasks || !recognition.redacting { return cropped }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: nil, width: cropped.width, height: cropped.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .none
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: cropped.width, height: cropped.height))
        context.scaleBy(x: scaleX, y: scaleY)
        context.translateBy(x: -imageBounds.minX - pixels.minX / scaleX,
                            y: -imageBounds.maxY + pixels.maxY / scaleY)
        context.saveGState()
        context.setBlendMode(.copy)
        drawRecalledPatch(in: context)
        context.restoreGState()
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        context.saveGState()
        context.clip(to: selection)
        drawMarks(in: context)
        context.restoreGState()
        if includeMasks { recognition.draw(in: context, crop: viewRect(pixels), preview: false) }
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }

    private func rect(from start: CGPoint, to end: CGPoint) -> CGRect {
        CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
               width: abs(end.x - start.x), height: abs(end.y - start.y))
    }

    private func point(for event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        switch drag {
        case .text, .stroke: return point
        default: break
        }
        return CGPoint(x: min(imageBounds.maxX, max(imageBounds.minX, point.x)),
                       y: min(imageBounds.maxY, max(imageBounds.minY, point.y)))
    }

    private func edges(at point: CGPoint, of rect: CGRect) -> Edges {
        let margin: CGFloat = 7
        guard rect.insetBy(dx: -margin, dy: -margin).contains(point) else { return [] }
        var edges: Edges = []
        if abs(point.x - rect.minX) <= margin && point.x <= rect.midX { edges.insert(.left) }
        else if abs(point.x - rect.maxX) <= margin { edges.insert(.right) }
        if abs(point.y - rect.minY) <= margin && point.y <= rect.midY { edges.insert(.bottom) }
        else if abs(point.y - rect.maxY) <= margin { edges.insert(.top) }
        return edges
    }

    override func mouseDown(with event: NSEvent) {
        onInteract?()
        commitText()
        window?.makeFirstResponder(self)
        let click = convert(event.locationInWindow, from: nil)
        if let selection, recognition.active {
            if selection.contains(click), recognition.mouseDown(at: click, in: viewRect(pixelRect(selection))) {
                redraw()
                return
            }
            if exitTextSelection() { return }
        }
        if (tool == .select || tool == .text), beginTextDrag(at: click, clickCount: event.clickCount) {
            redraw()
            return
        }
        if beginStrokeDrag(at: click) {
            redraw()
            return
        }
        let point = point(for: event)
        selectedAnnotation = nil
        if let selection, tool == .select {
            let edges = edges(at: point, of: selection)
            if !edges.isEmpty { drag = .resize(edges, selection); return }
            if selection.contains(point) { drag = .move(point, selection); return }
        }
        if let selection, selection.contains(point), tool != .select {
            if tool == .text {
                beginText(at: point, in: selection)
            } else {
                drag = .draw(point)
                penPoints = [point]
                if tool == .pen { draft = .pen(penPoints, style) }
            }
            return
        }
        clearSelection()
        drag = .select(point)
        selection = rect(from: point, to: point)
        redraw()
    }

    override func mouseDragged(with event: NSEvent) {
        if let selection, recognition.dragging {
            recognition.drag(to: point(for: event), in: viewRect(pixelRect(selection)))
            needsDisplay = true
            return
        }
        updateDrag(to: point(for: event))
    }

    override func mouseUp(with event: NSEvent) {
        if recognition.dragging {
            recognition.endDrag()
            redraw()
            return
        }
        guard drag != nil else { return }
        updateDrag(to: point(for: event))
        if case .text(let index, _, let original, _, let previous) = drag,
           let text = textMark(at: index),
           text.center != original.center || text.scale != original.scale || text.rotation != original.rotation {
            rememberChange(from: previous)
        }
        if case .stroke(let index, _, let original, _, let previous) = drag,
           marks[index].strokePoints != original.strokePoints {
            rememberChange(from: previous)
        }
        drag = nil
        if let draft {
            appendMark(draft)
            if draft.strokeTool != nil { selectedAnnotation = marks.indices.last }
        }
        draft = nil
        penPoints.removeAll()
        if let selection, !valid(selection) { self.selection = nil }
        redraw()
    }

    private func updateDrag(to point: CGPoint) {
        switch drag {
        case .stroke(let index, let start, let original, let mode, _):
            marks[index] = transformStroke(original, mode: mode, dx: point.x - start.x, dy: point.y - start.y)
        case .text(let index, let start, let original, let mode, _):
            var text = original
            switch mode {
            case .move:
                text.center.x += point.x - start.x
                text.center.y += point.y - start.y
            case .scale:
                let initialDistance = max(1, hypot(start.x - original.center.x, start.y - original.center.y))
                let distance = hypot(point.x - original.center.x, point.y - original.center.y)
                text.scale = min(8, max(0.25, original.scale * distance / initialDistance))
            case .rotate:
                let initialAngle = atan2(start.y - original.center.y, start.x - original.center.x)
                let angle = atan2(point.y - original.center.y, point.x - original.center.x)
                text.rotation += angle - initialAngle
            }
            marks[index] = .text(text)
        case .select(let start):
            selection = rect(from: start, to: point)
        case .move(let start, let previous):
            let x = max(imageBounds.minX, min(previous.minX + point.x - start.x, imageBounds.maxX - previous.width))
            let y = max(imageBounds.minY, min(previous.minY + point.y - start.y, imageBounds.maxY - previous.height))
            let offset = CGPoint(x: x - (selection?.minX ?? x), y: y - (selection?.minY ?? y))
            selection = CGRect(origin: CGPoint(x: x, y: y), size: previous.size)
            translateMarks(by: offset)
        case .resize(let edges, let previous):
            let minimum = minimumSelection
            let left = edges.contains(.left) ? min(point.x, previous.maxX - minimum.width) : previous.minX
            let right = edges.contains(.right) ? max(point.x, previous.minX + minimum.width) : previous.maxX
            let bottom = edges.contains(.bottom) ? min(point.y, previous.maxY - minimum.height) : previous.minY
            let top = edges.contains(.top) ? max(point.y, previous.minY + minimum.height) : previous.maxY
            selection = CGRect(x: left, y: bottom, width: right - left, height: top - bottom)
        case .draw(let start):
            guard let selection else { return }
            let end = CGPoint(x: min(selection.maxX, max(selection.minX, point.x)),
                              y: min(selection.maxY, max(selection.minY, point.y)))
            let rect = rect(from: start, to: end)
            switch tool {
            case .rectangle: draft = rect.isEmpty ? nil : .rectangle(rect, style)
            case .arrow: draft = start == end ? nil : .arrow(start, end, style)
            case .pen:
                if penPoints.last != end { penPoints.append(end) }
                draft = .pen(penPoints, style)
            case .mosaic: draft = rect.isEmpty ? nil : .mosaic(rect)
            case .select, .text: break
            }
            setNeedsDisplay(selection.insetBy(dx: -10, dy: -10))
            return
        case nil:
            return
        }
        redraw()
    }

    private func beginStrokeDrag(at point: CGPoint) -> Bool {
        guard tool == .select || tool == .arrow || tool == .rectangle else { return false }
        if let index = selectedAnnotation, let mark = selectedStroke,
           let handle = mark.strokePoints.enumerated().map({ (index: $0.offset, distance: hypot(point.x - $0.element.x, point.y - $0.element.y)) })
            .min(by: { $0.distance < $1.distance }), handle.distance <= 9 {
            let mode: StrokeDrag = mark.strokeTool == .arrow ? (handle.index == 0 ? .start : .end) : .corner(handle.index)
            drag = .stroke(index: index, start: point, original: mark, mode: mode, previous: marks)
            return true
        }
        guard let selection, selection.contains(point) else { return false }
        let hit = marks.indices.reversed().first {
            guard let kind = marks[$0].strokeTool, tool == .select || tool == kind else { return false }
            return hitsStroke(marks[$0], at: point)
        }
        let index: Int
        if let hit {
            index = hit
        } else if let current = selectedAnnotation, case .rectangle(let rect, _) = selectedStroke, rect.contains(point) {
            index = current
        } else {
            return false
        }
        selectedAnnotation = index
        drag = .stroke(index: index, start: point, original: marks[index], mode: .move, previous: marks)
        return true
    }

    private func hitsStroke(_ mark: Mark, at point: CGPoint) -> Bool {
        guard let style = mark.style else { return false }
        let tolerance = max(6, CGFloat(style.size) / 2 + 3)
        switch mark {
        case .rectangle(let rect, _):
            return rect.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
                && !rect.insetBy(dx: tolerance, dy: tolerance).contains(point)
        case .arrow(let start, let end, _):
            if isNearSegment(point, from: start, to: end, tolerance: tolerance) { return true }
            guard let heads = arrowHead(from: start, to: end, width: style.size) else { return false }
            return isNearSegment(point, from: heads.0, to: end, tolerance: tolerance)
                || isNearSegment(point, from: heads.1, to: end, tolerance: tolerance)
        default:
            return false
        }
    }

    private func arrowHead(from start: CGPoint, to end: CGPoint, width: Int) -> (CGPoint, CGPoint)? {
        let length = hypot(end.x - start.x, end.y - start.y)
        guard length > 0 else { return nil }
        let angle = atan2(end.y - start.y, end.x - start.x)
        let head = min(max(14, CGFloat(width) * 2.8), length * 0.45)
        func wing(_ bearing: CGFloat) -> CGPoint {
            CGPoint(x: end.x - head * cos(bearing), y: end.y - head * sin(bearing))
        }
        return (wing(angle - .pi / 6), wing(angle + .pi / 6))
    }

    private func isNearSegment(_ point: CGPoint, from start: CGPoint, to end: CGPoint, tolerance: CGFloat) -> Bool {
        let x = end.x - start.x, y = end.y - start.y
        let lengthSquared = x * x + y * y
        guard lengthSquared > 0 else { return hypot(point.x - start.x, point.y - start.y) <= tolerance }
        let projection = ((point.x - start.x) * x + (point.y - start.y) * y) / lengthSquared
        let t = max(0, min(1, projection))
        return hypot(point.x - start.x - t * x, point.y - start.y - t * y) <= tolerance
    }

    private func transformStroke(_ mark: Mark, mode: StrokeDrag, dx: CGFloat, dy: CGFloat) -> Mark {
        func shift(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x + dx, y: point.y + dy) }
        switch (mark, mode) {
        case (.arrow(let start, let end, let style), .start):
            return shift(start) == end ? mark : .arrow(shift(start), end, style)
        case (.arrow(let start, let end, let style), .end):
            return shift(end) == start ? mark : .arrow(start, shift(end), style)
        case (.arrow(let start, let end, let style), .move):
            return .arrow(shift(start), shift(end), style)
        case (.rectangle(let box, let style), .move):
            return .rectangle(box.offsetBy(dx: dx, dy: dy), style)
        case (.rectangle(_, let style), .corner(let index)):
            let corners = mark.strokePoints
            let box = rect(from: shift(corners[index]), to: corners[(index + 2) % corners.count])
            return box.isEmpty ? mark : .rectangle(box, style)
        default:
            return mark
        }
    }

    private func translateMarks(by offset: CGPoint) {
        guard offset != .zero else { return }
        func shift(_ point: CGPoint) -> CGPoint {
            CGPoint(x: point.x + offset.x, y: point.y + offset.y)
        }
        func shiftMark(_ mark: Mark) -> Mark {
            switch mark {
            case .rectangle(let rect, let style): return .rectangle(rect.offsetBy(dx: offset.x, dy: offset.y), style)
            case .arrow(let start, let end, let style): return .arrow(shift(start), shift(end), style)
            case .pen(let points, let style): return .pen(points.map(shift), style)
            case .text(var text):
                text.center = shift(text.center)
                return .text(text)
            case .mosaic(let rect): return .mosaic(rect.offsetBy(dx: offset.x, dy: offset.y))
            }
        }
        marks = marks.map(shiftMark)
        undoMarks = undoMarks.map { $0.map(shiftMark) }
        redoMarks = redoMarks.map { $0.map(shiftMark) }
    }

    private func beginTextDrag(at point: CGPoint, clickCount: Int) -> Bool {
        if let index = selectedAnnotation, let text = textMark(at: index) {
            let handle = rotationControl(for: text).handle
            if hypot(point.x - handle.x, point.y - handle.y) <= 11 {
                drag = .text(index: index, start: point, original: text, mode: .rotate, previous: marks)
                return true
            }
            if text.corners.contains(where: { hypot(point.x - $0.x, point.y - $0.y) <= 8 }) {
                drag = .text(index: index, start: point, original: text, mode: .scale, previous: marks)
                return true
            }
        }
        guard let selection, selection.contains(point) else { return false }
        for index in marks.indices.reversed() {
            guard let text = textMark(at: index), text.contains(point) else { continue }
            selectedAnnotation = index
            if clickCount == 2 {
                beginText(at: text.topLeft, in: selection, editing: index)
            } else {
                drag = .text(index: index, start: point, original: text, mode: .move, previous: marks)
            }
            return true
        }
        return false
    }

    private func beginText(at point: CGPoint, in selection: CGRect, editing index: Int? = nil) {
        let original = textMark(at: index)
        let width = min(bounds.width, original.map { $0.layout.width + 10 } ?? max(70, min(selection.width, 260)))
        let x = max(bounds.minX, min(point.x - 5, bounds.maxX - width))
        let scroll = NSScrollView(frame: CGRect(x: x, y: point.y, width: width, height: 30))
        scroll.borderType = .lineBorder
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        let editor = ScreenshotTextEditor(frame: CGRect(origin: .zero, size: scroll.contentSize))
        editor.isRichText = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isVerticallyResizable = true
        editor.textContainer?.widthTracksTextView = false
        editor.textContainer?.lineFragmentPadding = 0
        editor.textContainerInset = NSSize(width: 4, height: 4)
        editor.autoresizingMask = [.width]
        editor.string = original?.layout.value ?? ""
        editor.setAccessibilityLabel(L("截图文字"))
        editor.toolTip = L("Shift＋回车换行，回车确认")
        editor.onConfirm = { [weak self] in self?.commitText() }
        scroll.documentView = editor
        editingText = index
        textEditor = editor
        textLocation = point
        addSubview(scroll, positioned: .above, relativeTo: toolbar)
        layoutTextEditor(editor, near: point)
        editor.delegate = self
        window?.makeFirstResponder(editor)
        editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
        needsDisplay = true
    }

    func textDidChange(_ notification: Notification) {
        guard let editor = textEditor, notification.object as? NSTextView === editor,
              let textLocation else { return }
        layoutTextEditor(editor, near: textLocation)
        editor.scrollRangeToVisible(editor.selectedRange())
    }

    private func layoutTextEditor(_ editor: ScreenshotTextEditor, near point: CGPoint) {
        guard let scroll = editor.enclosingScrollView else { return }
        let style = textMark(at: editingText)?.style ?? self.style
        let color = style.color
        let brightness = 0.299 * color.redComponent + 0.587 * color.greenComponent + 0.114 * color.blueComponent
        let font = NSFont.systemFont(ofSize: CGFloat(style.size), weight: .semibold)
        if editor.font != font { editor.font = font }
        if editor.textColor != color { editor.textColor = color }
        editor.insertionPointColor = color
        editor.backgroundColor = brightness < 0.55 ? .white : NSColor(white: 0.12, alpha: 1)
        guard let container = editor.textContainer, let manager = editor.layoutManager else { return }
        let width = textMark(at: editingText)?.layout.width ?? max(1, scroll.contentSize.width - 8)
        container.size = NSSize(width: width, height: .greatestFiniteMagnitude)
        manager.ensureLayout(for: container)
        let documentHeight = max(26, ceil(max(manager.usedRect(for: container).maxY, manager.extraLineFragmentRect.maxY)) + 8)
        let height = min(bounds.height, documentHeight + 2)
        let top = min(bounds.maxY, max(bounds.minY + height, point.y + 5))
        scroll.frame = CGRect(x: scroll.frame.minX, y: top - height,
                              width: scroll.frame.width, height: height)
        editor.setFrameSize(CGSize(width: scroll.contentSize.width, height: documentHeight))
    }

    @objc private func commitText() {
        guard let editor = textEditor, let scroll = editor.enclosingScrollView,
              let container = editor.textContainer else { return }
        let value = editor.string
        let hasText = !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let clip = scroll.contentView
        let clipTop = CGPoint(x: clip.bounds.minX, y: clip.isFlipped ? clip.bounds.minY : clip.bounds.maxY)
        let top = clip.convert(clipTop, to: self)
        let origin = CGPoint(x: top.x + editor.textContainerOrigin.x, y: top.y - editor.textContainerOrigin.y)
        let width = container.size.width
        let index = editingText
        textEditor = nil
        textLocation = nil
        editingText = nil
        window?.makeFirstResponder(self)
        scroll.removeFromSuperview()
        if let index, var original = textMark(at: index) {
            if hasText, value != original.layout.value {
                rememberChange(from: marks)
                let top = original.topLeft
                original.layout = TextLayout(value: value, style: original.style, width: width)
                original.alignTopLeft(to: top)
                marks[index] = .text(original)
            }
        } else if hasText {
            let layout = TextLayout(value: value, style: style, width: width)
            var text = TextMark(layout: layout, center: .zero, style: style)
            text.alignTopLeft(to: origin)
            appendMark(.text(text))
            selectedAnnotation = marks.indices.last
        }
        redraw()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 {
            copyCurrent()
        } else if let selectedAnnotation, event.keyCode == 51 || event.keyCode == 117 {
            rememberChange(from: marks)
            marks.remove(at: selectedAnnotation)
            self.selectedAnnotation = nil
            redraw()
        } else if selection != nil, canBrowseHistory, event.charactersIgnoringModifiers?.lowercased() == "t",
                  event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
            if recognition.reading { recognition.toggleReading() }
            selectedAnnotation = nil
            selectTool(.text)
            redraw()
        } else {
            super.keyDown(with: event)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .control, .option])
        if canBrowseHistory, event.charactersIgnoringModifiers?.lowercased() == "y", modifiers == .command {
            openHistory()
            return true
        }
        guard canBrowseHistory, selection != nil else { return super.performKeyEquivalent(with: event) }
        switch (event.charactersIgnoringModifiers?.lowercased(), modifiers) {
        case ("a", .command) where recognition.reading:
            recognition.selectAll()
            redraw()
        case ("c", .command): copyCurrent()
        case ("c", [.command, .shift]): recognizeText()
        case ("s", .command): saveImage()
        case ("z", .command): undoMark()
        case ("z", [.command, .shift]): redoMark()
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }
}
