import AppKit

extension ClipboardHistory.Kind {
    var label: String {
        switch self {
        case .text: return L("文本")
        case .link: return L("链接")
        case .image: return L("图片")
        case .video: return L("视频")
        case .file: return L("文件")
        }
    }
    var symbol: String {
        switch self {
        case .text: return "text.alignleft"
        case .link: return "link"
        case .image: return "photo"
        case .video: return "film"
        case .file: return "doc"
        }
    }
}

final class ClipPreview: NSView {
    private let scroll = NSScrollView()
    private let text = NSTextView()
    private let cover = NSImageView()
    private let source = NSImageView()
    private let heading = NSTextField(labelWithString: L("详细信息"))
    private let labels = [L("来源"), L("类型"), L("复制时间")].map { NSTextField(labelWithString: $0) }
    private let values = (0..<3).map { _ in NSTextField(labelWithString: "") }
    private let stats = (0..<3).map { _ in NSTextField(labelWithString: "") }
    private var task: Task<Void, Never>?
    private var representedID: String?
    private var representedDate: Date?
    override var isFlipped: Bool { true }

    override init(frame: CGRect) {
        super.init(frame: frame)
        text.isEditable = false
        text.isSelectable = true
        text.drawsBackground = false
        text.textContainerInset = .init(width: 12, height: 16)
        text.font = .systemFont(ofSize: 14)
        text.textColor = .ink
        text.autoresizingMask = [.width]
        text.isVerticallyResizable = true
        text.textContainer?.widthTracksTextView = true
        scroll.documentView = text
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        cover.imageScaling = .scaleProportionallyUpOrDown
        [scroll, cover, source, heading].forEach(addSubview)
        for view in labels + values + stats {
            view.font = .systemFont(ofSize: 12, weight: .medium)
            view.lineBreakMode = .byTruncatingTail
            view.maximumNumberOfLines = 1
            addSubview(view)
        }
        labels.forEach { $0.textColor = .detailInk }
        values.forEach { $0.alignment = .right }
        heading.font = .boldSystemFont(ofSize: 12)
        heading.textColor = .detailInk
        stats.forEach { $0.maximumNumberOfLines = 2 }
    }
    required init?(coder: NSCoder) { nil }

    private var box: NSRect {
        .init(x: 12, y: 0, width: max(5, bounds.width - 24), height: max(48, bounds.height - 148))
    }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: 0, width: 1, height: bounds.height).fill()
        NSColor.paper.withAlphaComponent(0.8).setFill()
        NSBezierPath(roundedRect: box, xRadius: 10, yRadius: 10).fill()
        for stat in stats where !stat.stringValue.isEmpty {
            NSBezierPath(roundedRect: stat.frame.insetBy(dx: -6, dy: -4), xRadius: 6, yRadius: 6).fill()
        }
    }
    override func layout() {
        super.layout()
        // The first layout can run before the palette assigns the preview its frame.
        guard bounds.width > 36, bounds.height > 0 else { return }
        scroll.frame = box.insetBy(dx: 1, dy: 2)
        text.setFrameSize(
            NSSize(width: scroll.contentSize.width, height: max(scroll.contentSize.height, text.frame.height)))
        cover.frame = box.insetBy(dx: 6, dy: 6)
        let y = box.maxY + 9
        heading.frame = NSRect(x: 15, y: y, width: 100, height: 18)
        let width = (bounds.width - 24) / 3
        for i in 0..<3 {
            let top = y + 24 + CGFloat(i) * 23
            labels[i].frame = NSRect(x: 15, y: top, width: 68, height: 17)
            values[i].frame = NSRect(x: 105, y: top, width: max(1, bounds.width - 121), height: 17)
            stats[i].frame = NSRect(x: 20 + CGFloat(i) * width, y: y + 96, width: max(1, width - 20), height: 34)
        }
        source.frame = NSRect(
            x: max(84, values[0].frame.maxX - values[0].intrinsicContentSize.width - 23),
            y: y + 22, width: 18, height: 18)
    }

    func clear() {
        task?.cancel()
        representedID = nil
        text.string = ""
        cover.image = nil
        source.image = nil
        values.forEach {
            $0.stringValue = ""
            $0.toolTip = nil
        }
        stats.forEach { $0.stringValue = "" }
    }

    private func metrics(_ items: [(String, String)]) {
        for (field, pair) in zip(stats, items) {
            let label = NSMutableAttributedString(
                string: pair.0 + "\n",
                attributes: [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.detailInk])
            label.append(
                NSAttributedString(
                    string: pair.1,
                    attributes: [.font: NSFont.boldSystemFont(ofSize: 13), .foregroundColor: NSColor.ink]))
            field.attributedStringValue = label
        }
        needsDisplay = true
    }

    func display(_ entry: ClipboardHistory.Entry, app: AppDelegate) {
        guard entry.id != representedID || entry.time != representedDate else { return }
        clear()
        representedID = entry.id
        representedDate = entry.time
        cover.isHidden = true
        scroll.isHidden = false
        text.string = entry.text
        text.scrollToBeginningOfDocument(nil)
        values[0].stringValue = entry.displaySource ?? L("未知")
        values[0].toolTip = entry.displaySource.map { entry.sourceApprox ? L("复制时的前台 App：") + $0 : $0 }
        values[1].stringValue = entry.kind.label
        values[2].stringValue = entry.time.formatted(.dateTime.locale(AppLanguage.current.locale).month().day().hour().minute())
        if let id = entry.sourceBundleID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            source.image = app.iconCache.icon(at: url)
        }
        needsLayout = true
        needsDisplay = true
        task = Task { [weak self, history = app.history] in
            try? await Task.sleep(nanoseconds: 60_000_000)
            guard !Task.isCancelled, let self else { return }
            if entry.kind == .text {
                guard let body = await history.fullText(entry), !Task.isCancelled else { return }
                self.text.string = body
                let counts = await Task.detached(priority: .utility) {
                    var words = 0
                    body.enumerateSubstrings(in: body.startIndex..., options: [.byWords, .substringNotRequired]) {
                        _, _, _, _ in words += 1
                    }
                    let breaks = body.lazy.filter(\.isNewline).count
                    return [
                        (L("字符数"), body.count.formatted()), (L("词数"), words.formatted()), (L("行数"), (breaks + 1).formatted()),
                    ]
                }.value
                if !Task.isCancelled { self.metrics(counts) }
                return
            }
            if entry.kind == .link { return }
            guard let details = await history.preview(entry), !Task.isCancelled, self.representedID == entry.id
            else { return }
            if let frame = details.thumbnail {
                self.cover.image = NSImage(cgImage: frame, size: .zero)
                self.cover.isHidden = false
                self.scroll.isHidden = true
            }
            var info = [(String, String)]()
            if let w = details.width, let h = details.height { info.append((L("分辨率"), "\(w) × \(h)")) }
            if let bytes = details.bytes {
                info.append((L("大小"), ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)))
            }
            if let duration = details.duration {
                info.append((L("时长"), String(format: "%d:%02d", Int(duration) / 60, Int(duration) % 60)))
            }
            self.metrics(info)
        }
    }
}
