import AppKit
import CoreText

/// Selection-local OCR. Vision and the unflipped screenshot canvas both use a lower-left origin.
@MainActor final class ScreenshotRecognition {
    private var pixels = CGRect.null
    private var task: Task<Void, Never>?
    private var blocks: [RecognizedTextBlock]?
    private var masks: [CGRect]?
    private var lines: [Line] = []
    private var characters: [Character] = []
    private var anchor: Int?
    private var selected: Range<Int>?
    private var feedback: String?
    private var failed = false
    private(set) var reading = false
    private(set) var redacting = false

    var active: Bool { reading || redacting }
    var canExport: Bool { !redacting || masks != nil }
    var canCopy: Bool { reading && !characters.isEmpty }
    var hasSelection: Bool { selected != nil }
    var dragging: Bool { anchor != nil }
    var status: String {
        if failed { return L("识别失败，请关闭后重试") + (canExport ? "" : L(" · 打码完成前暂停输出")) }
        if task != nil { return L("正在本机识别选区…") }
        if let feedback { return feedback }
        var parts: [String] = []
        if let masks {
            if masks.isEmpty {
                parts.append(L("未遮盖任何区域，请核对"))
            } else {
                parts.append(L("已遮盖 %ld 处 · 点 × 移除", masks.count))
            }
        }
        if reading {
            if !canCopy {
                parts.append(L("没有可选取的文字"))
            } else if let selected {
                parts.append(L("已选 %ld 个字符 · ⌘C 复制", selected.count))
            } else {
                parts.append(L("点按选行，拖动选字 · ⌘A 全选 · Esc 退出选字"))
            }
        } else if redacting {
            parts.append(L("再次点击智能打码可关闭"))
        }
        return parts.joined(separator: "    ")
    }

    deinit { task?.cancel() }

    func toggleRedaction() {
        redacting.toggle()
        masks = nil
        failed = false
        updateText()
    }

    func toggleReading() {
        reading.toggle()
        failed = false
        updateText()
    }

    /// An annotation edit invalidates the recognized text, but preserves the user's current masks.
    func invalidateText() {
        task?.cancel()
        task = nil
        blocks = nil
        failed = false
        updateText()
    }

    func prepare(pixels: CGRect, render: () -> CGImage?, completion: @escaping () -> Void) {
        if self.pixels != pixels {
            self.pixels = pixels
            masks = nil
            invalidateText()
        }
        guard active, !failed, task == nil, blocks == nil, reading || masks == nil else { return }
        guard let input = render() else { failed = true; return }
        task = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let results = await Task.detached(priority: .userInitiated) {
                try? RecognizedTextBlock.recognize(in: input, locateSensitiveText: true)
            }.value
            guard !Task.isCancelled, let self else { return }
            self.task = nil
            self.blocks = results
            self.failed = results == nil
            self.updateText()
            completion()
        }
    }

    private func updateText() {
        anchor = nil
        selected = nil
        feedback = nil
        lines.removeAll()
        characters.removeAll()
        if !active {
            task?.cancel()
            task = nil
        }
        guard let blocks else { return }
        if redacting, masks == nil {
            masks = blocks.flatMap { $0.sensitiveBounds ?? [] }.map {
                $0.insetBy(dx: -6 / pixels.width, dy: -4 / pixels.height)
                    .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            }.filter { !$0.isEmpty }
        }
        guard reading else { return }
        for block in blocks where !block.bounds.isEmpty {
            // Never include a masked line in the selectable text or in Copy All.
            if masks?.contains(where: { $0.intersects(block.bounds) }) == true { continue }
            if !characters.isEmpty { characters.append("\n") }
            let start = characters.count
            characters.append(contentsOf: block.text)
            lines.append(Line(block, range: start..<characters.count))
        }
    }

    private struct Line {
        let bounds: CGRect
        let range: Range<Int>
        let stops: [CGFloat]

        init(_ block: RecognizedTextBlock, range: Range<Int>) {
            bounds = block.bounds
            self.range = range
            // Use typographic advances for mixed CJK and Latin text. Keep graphemes intact.
            let text = block.text
            let attributed = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 16)])
            let line = CTLineCreateWithAttributedString(attributed)
            let width = max(1, CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
            stops = text.indices.map {
                CTLineGetOffsetForStringIndex(line, $0.utf16Offset(in: text), nil) / width
            } + [1]
        }

        func index(at x: CGFloat, in frame: CGRect) -> Int {
            let position = (x - frame.minX) / frame.width
            let nearest = stops.indices.min { abs(stops[$0] - position) < abs(stops[$1] - position) } ?? 0
            return range.lowerBound + nearest
        }
    }

    private func frame(_ rect: CGRect, in crop: CGRect) -> CGRect {
        CGRect(x: crop.minX + rect.minX * crop.width, y: crop.minY + rect.minY * crop.height,
               width: rect.width * crop.width, height: rect.height * crop.height)
    }

    private func closestLine(to point: CGPoint, in crop: CGRect) -> (Line, CGRect)? {
        var best: (Line, CGRect)?
        var distance = CGFloat.infinity
        for line in lines {
            let box = frame(line.bounds, in: crop)
            let dx = max(0, box.minX - point.x, point.x - box.maxX)
            let dy = max(0, box.minY - point.y, point.y - box.maxY)
            let score = dy * dy * 9 + dx * dx
            if score < distance {
                best = (line, box)
                distance = score
            }
        }
        return best
    }

    func mouseDown(at point: CGPoint, in crop: CGRect) -> Bool {
        if let index = masks?.lastIndex(where: { closeBox(frame($0, in: crop)).contains(point) }) {
            masks?.remove(at: index)
            updateText()
            return true
        }
        guard reading else { return false }
        feedback = nil
        selected = nil
        if let (line, box) = closestLine(to: point, in: crop) {
            anchor = line.index(at: point.x, in: box)
            if box.insetBy(dx: -3, dy: -3).contains(point) { selected = line.range }
        }
        return true
    }

    func drag(to point: CGPoint, in crop: CGRect) {
        guard let anchor, let (line, box) = closestLine(to: point, in: crop) else { return }
        let end = line.index(at: point.x, in: box)
        selected = anchor == end ? nil : min(anchor, end)..<max(anchor, end)
    }

    func endDrag() { anchor = nil }

    func selectAll() {
        guard canCopy else { return }
        feedback = nil
        selected = characters.indices
    }

    func copy(using write: (String) -> Bool) {
        guard canCopy else { return }
        let range = selected ?? characters.indices
        let value = String(characters[range])
        feedback = write(value) ? L("已复制 %ld 个字符 · 可继续选字，Esc 退出选字", range.count) : L("无法写入剪贴板，请重试")
    }

    private func closeBox(_ rect: CGRect) -> CGRect {
        let size = min(rect.width, max(14, min(20, rect.height)))
        return CGRect(x: rect.maxX - size, y: rect.midY - size / 2, width: size, height: size)
    }

    func removeButtons(in crop: CGRect) -> [CGRect] {
        (masks ?? []).map { closeBox(frame($0, in: crop)) }
    }

    func draw(in context: CGContext, crop: CGRect, preview: Bool) {
        guard active, !crop.isEmpty else { return }
        context.saveGState()
        defer { context.restoreGState() }
        if preview && reading {
            context.setLineWidth(1)
            context.setStrokeColor(NSColor.systemTeal.withAlphaComponent(0.8).cgColor)
            for line in lines {
                let box = frame(line.bounds, in: crop)
                context.setFillColor(NSColor.systemTeal.withAlphaComponent(0.10).cgColor)
                context.fill(box)
                context.stroke(box)
                guard let selected, line.range.overlaps(selected) else { continue }
                let part = selected.clamped(to: line.range)
                let left = line.stops[part.lowerBound - line.range.lowerBound]
                let right = line.stops[part.upperBound - line.range.lowerBound]
                context.setFillColor(NSColor.systemBlue.withAlphaComponent(0.46).cgColor)
                context.fill(CGRect(x: box.minX + left * box.width, y: box.minY,
                                    width: (right - left) * box.width, height: box.height))
            }
        }
        guard let masks else { return }
        for mask in masks {
            let box = frame(mask, in: crop)
            context.setShouldAntialias(false)
            context.setFillColor(red: 0.10, green: 0.11, blue: 0.15, alpha: 1)
            context.fill(box)
            guard preview else { continue }
            context.setShouldAntialias(true)
            context.setLineWidth(1)
            context.setStrokeColor(NSColor.systemTeal.cgColor)
            context.stroke(box)
            let button = closeBox(box)
            let center = CGPoint(x: button.midX, y: button.midY)
            context.setFillColor(NSColor.white.withAlphaComponent(0.16).cgColor)
            context.fillEllipse(in: button.insetBy(dx: 1, dy: 1))
            context.setStrokeColor(NSColor.white.cgColor)
            context.setLineCap(.round)
            context.setLineWidth(1.4)
            for sign: CGFloat in [-1, 1] {
                context.move(to: CGPoint(x: center.x - 2.5, y: center.y - 2.5 * sign))
                context.addLine(to: CGPoint(x: center.x + 2.5, y: center.y + 2.5 * sign))
            }
            context.strokePath()
        }
    }
}
