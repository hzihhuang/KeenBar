import AppKit

extension PaletteView {
    @objc func openManagement() { showManagement(favorites: false) }
    func showManagement(favorites: Bool) {
        transition(forward: true) {
            expandedClip = false
            previousQuery = search.stringValue
            managing = true
            filter.selectedSegment = favorites ? 1 : 0
            if favorites { search.stringValue = "" }
            update(newQuery: true)
            focusSearch()
        }
    }

    @objc func filterChanged() {
        transition(forward: filter.selectedSegment == 1) {
            update(newQuery: true)
            focusSearch()
        }
    }
    @objc func copyManagedItem(_ sender: NSButton) {
        guard managing, let id = sender.identifier?.rawValue,
            let index = clips.firstIndex(where: { $0.id == id })
        else { return }
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        copySelected()
    }
    @objc func toggleFavorite(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        let saved = !app.history.favorites.contains(id)
        guard app.history.setFavorite(id, enabled: saved) else { return }
        configureFavorite(sender, saved: saved)
        PaletteMotion.pop(sender, emphasizing: saved)
        if app.history.prune() || filter.selectedSegment == 1 { update() }
        showNotice(saved ? "已收藏" : "已取消收藏")
        focusSearch()
    }

    func configureFavorite(_ button: NSButton, saved: Bool) {
        button.toolTip = saved ? "取消收藏" : "收藏"
        button.image = NSImage(systemSymbolName: saved ? "star.fill" : "star", accessibilityDescription: button.toolTip)
        button.contentTintColor = saved ? .systemOrange : .detailInk
    }

    func showCopyCheck(_ id: String) async {
        guard managing, let cell = table.view(atColumn: 0, row: table.selectedRow, makeIfNecessary: false) as? PaletteCell,
              cell.copyItem.identifier?.rawValue == id else { return }
        let button = cell.copyItem
        button.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "已复制")
        button.contentTintColor = .violet
        PaletteMotion.pop(button, emphasizing: true)
        try? await Task.sleep(for: .seconds(1.15))
        guard button.identifier?.rawValue == id else { return }
        button.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: "复制")
        button.contentTintColor = .detailInk
    }
    @objc func removeItem(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue, let window else { return }
        app.confirmDestructiveAction(in: window, title: "删除这条记录？", detail: "记录和关联的历史数据将从本机移除。", button: "删除") {
            [weak self] ok in
            guard let self, ok else { return }
            do {
                try self.app.history.remove(id)
                self.app.refreshViews()
                self.showNotice(self.app.history.canUndoDeletion ? "已删除，15 秒内可撤销" : "已删除")
            } catch { self.showNotice("删除失败，请检查存储目录。") }
        }
    }

    @objc func scrolled() {
        syncSelection()
        guard !busy, !suppressSelection, clipboard, clips.count < total,
            scroll.contentView.bounds.maxY > table.bounds.height - 160
        else { return }
        loadHistory(refresh: false)
    }

    func loadHistory(refresh: Bool, newQuery: Bool = false) {
        let history = app.history
        queryTask?.cancel()
        history.cancelSearch("palette")
        let favorites = managing && filter.selectedSegment == 1
        let scope = historyFilters.scope
        let text = query.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let active = history.recording || managing
        let indexing = history.setImageSearchActive(active && !text.isEmpty)
        statusText = indexing ? "正在识别图片文字…" : page.title
        let offset = refresh ? 0 : clips.count
        let selectedID = newQuery ? nil : selection?.id
        let pageSize = ClipboardHistory.pageSize
        let limit = refresh && !newQuery ? max(pageSize, clips.count) : pageSize
        busy = true
        refreshBar()
        if !active {
            present([], count: 0, refresh: true, selectedID: nil)
            return
        }
        if scope.isEmpty, text.isEmpty, !favorites, let page = history.cachedPage(offset: offset, limit: limit) {
            present(page, count: history.count, refresh: refresh, selectedID: selectedID)
            return
        }
        if newQuery {
            clips = []
            rows = []
            total = 0
            empty.stringValue = "正在搜索…"
            reload()
        }
        let kinds = Set(
            [ClipboardHistory.Kind.text, .image, .video, .file, .link].filter { $0.label.contains(text) }.map(
                \.rawValue))
        queryTask = Task { [weak self] in
            if newQuery && !text.isEmpty { try? await Task.sleep(nanoseconds: 90_000_000) }
            guard !Task.isCancelled else { return }
            let (page, count) = await history.page(
                surface: "palette", query: text, kinds: kinds,
                favoritesOnly: favorites, scope: scope, offset: offset, limit: limit)
            guard !Task.isCancelled, let self else { return }
            self.present(page, count: count, refresh: refresh, selectedID: selectedID)
        }
    }

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy 年 M 月 d 日"
        return formatter
    }()

    func present(_ page: [ClipboardHistory.Entry], count: Int, refresh: Bool, selectedID: String?) {
        let removal = refresh && count < total
        let previous = removal ? rows : []
        var nextSelection = selectedID
        if removal, let selectedID, let index = clips.firstIndex(where: { $0.id == selectedID }),
           !page.isEmpty, !page.contains(where: { $0.id == selectedID }) {
            nextSelection = page[min(index, page.count - 1)].id
        }
        if refresh {
            rows = []
            clips = []
        }
        let calendar = Calendar.current
        var last = clips.last?.time
        for clip in page {
            if !managing && (last == nil || !calendar.isDate(last!, inSameDayAs: clip.time)) {
                let day =
                    calendar.isDateInToday(clip.time)
                    ? "今天" : calendar.isDateInYesterday(clip.time) ? "昨天" : Self.dayFormatter.string(from: clip.time)
                rows.append(.section(day))
            }
            rows.append(.clip(clip))
            last = clip.time
        }
        clips += page
        if !batchIDs.isEmpty {
            let available = Set(clips.map(\.id))
            batchIDs.removeAll { !available.contains($0) }
        }
        total = count
        caption.stringValue = "\(total) 条"
        empty.stringValue =
            !managing && !app.history.recording ? "剪贴板历史已暂停\n请在设置中开启记录。" : query.isEmpty && historyFilters.scope.isEmpty ? "暂无记录" : "没有匹配的历史记录"
        reload(selectedID: nextSelection, top: refresh && nextSelection == nil, replacing: previous)
        busy = false
    }
}
