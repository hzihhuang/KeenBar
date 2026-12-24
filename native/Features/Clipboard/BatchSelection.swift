import AppKit

/// Keep one keyboard focus row and a separate, ordered batch for Cmd/Shift clicks.
final class HistoryTable: NSTableView {
    weak var palette: PaletteView?
    override func mouseDown(with event: NSEvent) {
        let index = row(at: convert(event.locationInWindow, from: nil))
        if let palette, palette.clipboard, palette.rows.indices.contains(index),
           case .clip(let item) = palette.rows[index] {
            if !event.modifierFlags.intersection([.command, .shift]).isEmpty {
                palette.selectBatch(item, range: event.modifierFlags.contains(.shift))
                return
            }
            if !palette.batchIDs.isEmpty { palette.clearBatch() }
            palette.batchAnchor = item.id
        }
        super.mouseDown(with: event)
    }
}

extension PaletteView {
    var batch: [ClipboardHistory.Entry] {
        let available = Dictionary(clips.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return batchIDs.compactMap { available[$0] }
    }

    func clearBatch() {
        batchIDs = []
        batchAnchor = nil
        refreshBatch()
    }

    func selectBatch(_ item: ClipboardHistory.Entry, range: Bool) {
        let anchor = batchAnchor ?? selection?.id ?? item.id
        if range, let start = clips.firstIndex(where: { $0.id == anchor }),
           let end = clips.firstIndex(where: { $0.id == item.id }) {
            batchIDs = stride(from: start, through: end, by: start <= end ? 1 : -1).map { clips[$0].id }
        } else {
            if batchIDs.isEmpty, let initial = batchAnchor, initial != item.id { batchIDs.append(initial) }
            if let index = batchIDs.firstIndex(of: item.id) { batchIDs.remove(at: index) }
            else { batchIDs.append(item.id) }
            batchAnchor = batchIDs.last
        }
        if let index = rows.firstIndex(where: { $0.motionID == item.id }) {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        }
        refreshBatch()
        focusSearch()
    }

    func refreshBatch() {
        table.enumerateAvailableRowViews { view, index in
            guard self.rows.indices.contains(index), let cell = view.view(atColumn: 0) as? PaletteCell else { return }
            self.styleBatch(cell, row: self.rows[index])
        }
        barNotice = ""
        refreshBar()
    }

    func styleBatch(_ cell: PaletteCell, row: Row) {
        let order = row.motionID.flatMap { batchIDs.firstIndex(of: $0) }
        cell.order.stringValue = order.map { String($0 + 1) } ?? ""
        cell.order.isHidden = order == nil
        cell.icon.isHidden = cell.header || order != nil
        cell.layer?.backgroundColor = order == nil ? nil : NSColor.violet.withAlphaComponent(0.11).cgColor
    }

    func batchActions(_ entries: [ClipboardHistory.Entry]) -> [BarAction] {
        var actions = [BarAction(L("取消"), "Esc") { [weak self] in self?.clearBatch() }]
        let saved = entries.allSatisfy { app.history.favorites.contains($0.id) }
        actions.append(BarAction(saved ? L("取消收藏") : L("收藏")) { [weak self] in
            guard let self else { return }
            for item in entries { self.app.history.setFavorite(item.id, enabled: !saved) }
            self.clearBatch()
            self.update()
            self.showNotice(saved ? L("已取消收藏") : L("已收藏"))
        })
        actions.append(BarAction(L("删除")) { [weak self] in self?.deleteBatch(entries) })
        if app.history.recording {
            if entries.allSatisfy({ $0.kind == .text || $0.kind == .link }) || entries.allSatisfy({ $0.kind == .image }) {
                actions.append(BarAction(L("合并复制"), "⌘C") { [weak self] in self?.mergeMenu() })
            }
            actions.append(BarAction(L("依次粘贴"), "↵") { [weak self] in self?.pasteBatch() })
        }
        return actions
    }

    func deleteBatch(_ entries: [ClipboardHistory.Entry]) {
        guard let window else { return }
        app.confirmDestructiveAction(in: window, title: L("删除选中的 %ld 条记录？", entries.count),
            detail: L("记录和关联文件会从本机移除。"), button: L("删除")) { [weak self] ok in
            guard ok, let self else { return }
            do {
                try self.app.history.removeMany(Set(entries.map(\.id)))
                self.clearBatch()
                self.app.refreshViews()
                self.showNotice(self.app.history.canUndoDeletion ? L("已删除，可在 15 秒内撤销") : L("已删除"))
            } catch { self.showNotice(L("删除失败，请检查存储目录。")) }
        }
    }

    func undoRemoval() {
        guard app.history.canUndoDeletion else { return }
        let count = app.history.undoDeletion()
        app.refreshViews()
        showNotice(count > 0 ? L("已恢复 %ld 条记录", count) : L("记录已存在"))
    }

    func pasteBatch() {
        let entries = batch
        guard let first = entries.first, let window, !app.pastePending else { return }
        app.sampleClipboard()
        app.schedulePaste(first.record, destination: app.clipboardTarget, sequence: nil, panel: window,
                          remaining: entries.dropFirst().map(\.record)) { [weak self] error in
            if let error { self?.showNotice(error) }
        }
    }

    func mergeMenu() {
        let entries = batch
        let images = entries.allSatisfy { $0.kind == .image }
        guard images || entries.allSatisfy({ $0.kind == .text || $0.kind == .link }) else {
            showNotice(L("请单独选择文字或图片进行合并"))
            return
        }
        let menu = NSMenu()
        let labels = images ? [L("纵向拼接"), L("横向拼接")] : [L("换行"), L("逗号"), L("空格"), L("无分隔符"), L("自定义分隔符…")]
        for (index, label) in labels.enumerated() {
            let item = menu.addItem(withTitle: label, action: #selector(mergeChoice(_:)), keyEquivalent: "")
            item.tag = index
            item.target = self
        }
        menu.popUp(positioning: nil, at: NSPoint(x: bounds.width - 228, y: bounds.height - 46 - menu.size.height), in: self)
    }

    @objc private func mergeChoice(_ item: NSMenuItem) {
        let entries = batch
        guard !entries.isEmpty, let window else { return }
        if item.tag == 4 {
            let dialog = NSAlert()
            dialog.messageText = L("自定义分隔符")
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 285, height: 26))
            field.placeholderString = L("例如  |  或 \\n")
            dialog.accessoryView = field
            dialog.addButton(withTitle: L("合并复制"))
            dialog.addButton(withTitle: L("取消"))
            dialog.window.initialFirstResponder = field
            dialog.beginSheetModal(for: window) { [weak self] response in
                if response == .alertFirstButtonReturn {
                    self?.merge(entries, separator: field.stringValue.replacingOccurrences(of: "\\n", with: "\n"))
                }
            }
        } else {
            merge(entries, separator: ["\n", ",", " ", ""][item.tag], horizontal: item.tag == 1)
        }
    }

    private func merge(_ entries: [ClipboardHistory.Entry], separator: String, horizontal: Bool = false) {
        copyTask?.cancel()
        let change = app.localPasteboard.changeCount
        showNotice(L("正在合并 %ld 条记录…", entries.count))
        copyTask = Task { [weak self, history = app.history] in
            let pictures = entries.first?.kind == .image
            var text = [String]()
            var images = [CGImage]()
            var pixels = 0, bytes = 0
            for entry in entries {
                guard !Task.isCancelled else { return }
                if pictures {
                    guard let source = await history.actionContent(for: entry),
                          let image = await Task.detached(operation: { QuickImage.load(source)?.pixels }).value else {
                        self?.showNotice(L("图片读取失败，未复制")); return
                    }
                    pixels += image.width * image.height
                    guard pixels <= 48_000_000 else { self?.showNotice(L("图片总尺寸过大")); return }
                    images.append(image)
                } else {
                    guard let value = await history.fullText(entry) else { self?.showNotice(L("记录已过期")); return }
                    bytes += value.utf8.count + separator.utf8.count
                    guard bytes < 16_777_216 else { self?.showNotice(L("合并内容过长")); return }
                    text.append(value)
                }
            }
            let data = await Task.detached { [images, text] in
                pictures ? Self.join(images, horizontal: horizontal) : Data(text.joined(separator: separator).utf8)
            }.value
            guard let self, !Task.isCancelled, self.app.history.recording else { return }
            guard self.app.localPasteboard.changeCount == change, let data,
                  history.writeActionResult(data, type: pictures ? .png : .string, remember: true) else {
                self.showNotice(L("图片过大或剪贴板已变化，未复制")); return
            }
            self.clearBatch()
            self.app.sampleClipboard()
            self.showNotice(L("已复制合并结果"))
        }
    }

    nonisolated private static func join(_ images: [CGImage], horizontal: Bool) -> Data? {
        let w = images.reduce(0) { horizontal ? $0 + $1.width : max($0, $1.width) }
        let h = images.reduce(0) { horizontal ? max($0, $1.height) : $0 + $1.height }
        guard h > 0, w <= 48_000_000 / h,
              let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        var x = 0, y = h
        for image in images {
            context.draw(image, in: CGRect(x: x, y: y - image.height, width: image.width, height: image.height))
            if horizontal { x += image.width } else { y -= image.height }
        }
        return context.makeImage().flatMap { encodeScreenshot($0, type: .png) }
    }
}
