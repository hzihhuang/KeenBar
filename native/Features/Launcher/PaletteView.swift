import SwiftUI

final class PaletteBody: NSView {
    override var isFlipped: Bool { true }
}

final class PaletteView: PaletteBackground, NSTableViewDelegate, NSTableViewDataSource, NSTextFieldDelegate {
    unowned let app: AppDelegate
    let interfaceScale: CGFloat
    let viewport = PaletteBody()
    let motion = PaletteWindowMotion()
    var animatedContent: NSView { actionView ?? bodyView }
    let bodyView = PaletteBody()
    let selectionTrack = PaletteSelectionTrack()
    let magnifier = NSImageView()
    let separator = NSBox()
    let search = NSTextField()
    let table = HistoryTable()
    var batchIDs = [String]()
    var batchAnchor: String?
    let scroll = NSScrollView()
    private var preview: ClipPreview?
    let back = NSButton()
    let settings = NSButton()
    let manage = NSButton()
    let filter = NSSegmentedControl(labels: [L("全部"), L("收藏")], trackingMode: .selectOne, target: nil, action: nil)
    let historyFilters = HistoryFilters()
    let bar = NSHostingView(rootView: PaletteBar(status: "", actions: []))
    var statusText = ""
    var barNotice = ""
    var noticeTask: Task<Void, Never>?
    var libraryTask: Task<Bool, Never>?
    var navigatedClip = false
    var expandedClip = false
    var toolParent: LauncherPosition?
    let caption = NSTextField(labelWithString: "")
    let empty = NSTextField(wrappingLabelWithString: "")
    let calculation = NSHostingView(rootView: CalculationLine())
    let unit = NSPopUpButton()
    var result: Calculation?
    var developer: DeveloperSession?
    var developerView: NSView?
    var appPreview: NSView?
    var lastTypedSearch: String?
    var hint = L("搜索应用、输入算式，或粘贴 JSON、Base64…")
    var page: PalettePage = .launcher
    var clipboard: Bool { page.isClipboard }
    var launcherPosition: LauncherPosition?
    var librarySearch: LibrarySearch?
    var libraryView: NSView?
    let libraryTitle = NSTextField(labelWithString: "")
    var actionView: NSView?
    var actionParent: (page: PalettePage, query: String)?
    var managing = false
    var clips = [ClipboardHistory.Entry]()
    var copyTask: Task<Void, Never>?
    var queryTask: Task<Void, Never>?
    var total = 0
    var busy = false
    var rows = [Row]()
    var lastRowChange: TimeInterval = 0
    var suppressSelection = false
    var previousQuery = ""
    enum Row {
        case command(String, String, String)
        case app(InstalledApp)
        case snippet(Snippet)
        case section(String)
        case clip(ClipboardHistory.Entry)
        var selectable: Bool {
            if case .section = self { return false }
            return true
        }
    }
    var current: Row? { rows.indices.contains(table.selectedRow) ? rows[table.selectedRow] : nil }
    var selection: ClipboardHistory.Entry? {
        if case .clip(let e) = current { return e }
        return nil
    }
    var query: String { search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }

    init(frame: NSRect, app: AppDelegate) {
        self.app = app
        interfaceScale = app.interfaceSize.scale
        super.init(frame: frame)
        // Keep the AppKit controls, embedded SwiftUI views and hit testing in one coordinate space.
        if interfaceScale != 1 {
            setBoundsSize(NSSize(width: frame.width / interfaceScale, height: frame.height / interfaceScale))
        }
        motion.fullHeight = frame.height
        autoresizingMask = [.width, .height]
        wantsLayer = true
        viewport.wantsLayer = true
        viewport.layer?.masksToBounds = true
        addSubview(viewport)
        bodyView.wantsLayer = true
        viewport.addSubview(bodyView)
        bodyView.addSubview(selectionTrack)
        separator.boxType = .separator
        separator.alphaValue = 0.55
        addSubview(separator)
        magnifier.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: L("搜索"))
        magnifier.wantsLayer = true
        back.wantsLayer = true
        magnifier.symbolConfiguration = .init(pointSize: 17, weight: .medium)
        magnifier.contentTintColor = .detailInk
        addSubview(magnifier)
        libraryTitle.font = .systemFont(ofSize: 13, weight: .semibold)
        libraryTitle.textColor = .violet
        libraryTitle.alignment = .right
        libraryTitle.isHidden = true
        addSubview(libraryTitle)
        search.delegate = self
        search.font = .systemFont(ofSize: 20, weight: .medium)
        search.textColor = .ink
        search.isBordered = false
        search.drawsBackground = false
        search.focusRingType = .none
        search.cell?.isScrollable = true
        search.usesSingleLineMode = true
        search.isAutomaticTextCompletionEnabled = false
        let column = NSTableColumn(identifier: .init("results"))
        column.resizingMask = .autoresizingMask
        table.palette = self
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.addTableColumn(column)
        table.headerView = nil
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.focusRingType = .none
        table.style = .plain
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.rowSizeStyle = .custom
        table.floatsGroupRows = false
        table.target = self
        table.action = #selector(clicked)
        table.doubleAction = #selector(activate)
        table.delegate = self
        table.dataSource = self
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.contentView.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        for (button, title, symbol, selector) in [
            (back, "", "chevron.left", #selector(goBack)),
            (settings, "", "slider.horizontal.3", #selector(openSettings)),
            (manage, L("收藏与管理"), "", #selector(openManagement)),
        ] {
            button.title = title
            button.font = .systemFont(ofSize: 12, weight: .medium)
            button.target = self
            button.action = selector
            button.bezelStyle = .rounded
            button.isBordered = button == manage
            button.contentTintColor = .detailInk
            if !symbol.isEmpty {
                button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
                button.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
            }
            addSubview(button)
        }
        back.toolTip = L("返回")
        settings.toolTip = L("打开启览设置")
        historyFilters.loadSources = { [weak app] in app?.history.sources ?? [] }
        historyFilters.onChange = { [weak self] in
            self?.update(newQuery: true)
            if !(self?.window?.firstResponder is NSTextView) { self?.focusSearch() }
        }
        bodyView.addSubview(historyFilters)
        bar.sizingOptions = []
        addSubview(bar)
        filter.target = self
        filter.action = #selector(filterChanged)
        unit.target = self
        unit.action = #selector(selectUnit)
        caption.font = .systemFont(ofSize: 12, weight: .medium)
        caption.alignment = .right
        empty.alignment = .center
        empty.textColor = .detailInk
        caption.textColor = .detailInk
        calculation.sizingOptions = []
        [search, caption, filter].forEach(addSubview)
        [scroll, empty, calculation, unit].forEach(bodyView.addSubview)
    }
    required init?(coder: NSCoder) { nil }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        guard interfaceScale != 1, size.width > 0, size.height > 0 else { return }
        let logical = NSSize(width: size.width / interfaceScale, height: size.height / interfaceScale)
        if bounds.size != logical { setBoundsSize(logical) }
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        let bodyHeight = max(h, (motion.targetHeight ?? 0) / interfaceScale)
        // Clip animated content between the fixed search field and the bottom bar.
        let header: CGFloat = 52
        let footer: CGFloat = actionView == nil ? 45 : 0
        viewport.frame = NSRect(x: 0, y: header, width: w, height: h - header - footer)
        bodyView.frame = NSRect(x: 0, y: -header, width: w, height: bodyHeight)
        magnifier.frame = NSRect(x: 16, y: 16, width: 22, height: 22)
        separator.frame = NSRect(x: 14, y: 51, width: w - 28, height: 1)
        let trailing: CGFloat = page.isLibrary || page == .actions ? 206 : managing ? 182 : clipboard ? 246 : 56
        search.frame = NSRect(x: 48, y: 15, width: max(50, w - 48 - trailing), height: 32)
        libraryTitle.frame = NSRect(x: w - 198, y: 20, width: 146, height: 20)
        back.frame = NSRect(x: 10, y: 12, width: 32, height: 32)
        settings.frame = NSRect(x: w - 44, y: 12, width: 32, height: 32)
        bar.frame = NSRect(x: 0, y: h - 45, width: w, height: 45)
        if let actionView {
            actionView.frame = NSRect(x: 0, y: 58 - header, width: w, height: bodyHeight - 58)
            return
        }
        let split = clipboard && (!managing || expandedClip) && !clips.isEmpty
        librarySearch?.resize(width: w - 24)
        libraryView?.frame = NSRect(x: 12, y: 58, width: w - 24, height: bodyHeight - 112)
        manage.frame = NSRect(x: w - 154, y: 11, width: 108, height: 34)
        filter.frame = NSRect(x: w - 175, y: 12, width: 120, height: 32)
        caption.frame = NSRect(x: w - 243, y: 20, width: 84, height: 20)
        let divider = split ? floor(w * 0.43) : w
        let top: CGFloat = clipboard ? 92 : 59
        historyFilters.frame = NSRect(x: 16, y: 53, width: w - 32, height: 32)
        scroll.frame = NSRect(x: 9, y: top, width: divider - 18, height: bodyHeight - top - 50)
        selectionTrack.frame = scroll.frame
        table.tableColumns.first?.width = max(10, scroll.contentSize.width)
        appPreview?.frame = NSRect(x: 15, y: top, width: w - 30, height: bodyHeight - top - 52)
        developerView?.frame = NSRect(x: 15, y: top, width: w - 30, height: bodyHeight - top - 52)
        if split {
            let x = expandedClip ? 0 : divider
            preview?.frame = NSRect(x: x, y: top, width: w - x, height: bodyHeight - top - 50)
            scroll.isHidden = expandedClip
        }
        syncSelection()
        empty.frame = NSRect(x: 40, y: h / 2 - 20, width: w - 80, height: 55)
        calculation.frame = NSRect(x: 16, y: h / 2 - 32, width: w - 32, height: 50)
        unit.frame = NSRect(x: w * 0.5 - 55, y: h / 2 + 26, width: 110, height: 32)
    }

    func reset() {
        appPreview?.removeFromSuperview()
        appPreview = nil
        lastTypedSearch = nil
        hint = app.searchHint()
        motion.stopResize()
        clearDepartures()
        PaletteMotion.cancel(animatedContent)
        if let preview { PaletteMotion.cancel(preview) }
        selectionTrack.clear()
        removeActions()
        noticeTask?.cancel()
        libraryTask?.cancel()
        libraryTask = nil
        barNotice = ""
        navigatedClip = false
        expandedClip = false
        toolParent = nil
        launcherPosition = nil
        page = .launcher
        librarySearch = nil
        libraryView?.removeFromSuperview()
        libraryView = nil
        clearDeveloperTool()
        copyTask?.cancel()
        copyTask = nil
        queryTask?.cancel()
        queryTask = nil
        busy = false
        app.history.cancelSearch("palette")
        app.history.setImageSearchActive(false)
        managing = false
        historyFilters.reset()
        previousQuery = ""
        rows.removeAll()
        batchIDs = []
        batchAnchor = nil
        clips.removeAll()
        total = 0
        result = nil
        calculation.rootView = CalculationLine()
        calculation.toolTip = nil
        preview?.clear()
        search.stringValue = ""
        table.reloadData()
    }

    func focusSearch() { window?.makeFirstResponder(search) }
    func historyChanged() { if clipboard, window?.isVisible == true { update() } }
    func appsChanged() { if page == .launcher, window?.isVisible == true { update() } }

    func controlTextDidBeginEditing(_ obj: Notification) {
        guard let editor = search.currentEditor() as? NSTextView else { return }
        editor.inlinePredictionType = .no
        editor.isAutomaticSpellingCorrectionEnabled = false
    }

    func controlTextDidChange(_ obj: Notification) {
        guard (search.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        if page == .actions {
            app.actions.filter(query)
            return
        }
        navigatedClip = false
        expandedClip = false
        update(newQuery: true)
        if page == .launcher {
            if query.isEmpty, let lastTypedSearch { app.lastSearch = lastTypedSearch }
            lastTypedSearch = restorableSearch
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        switch selector {
        case #selector(NSResponder.moveDown(_:)): move(1)
        case #selector(NSResponder.moveUp(_:)): move(-1)
        case #selector(NSResponder.insertNewline(_:)): activate()
        case #selector(NSResponder.cancelOperation(_:)): cancelOperation(nil)
        default: return false
        }
        return true
    }

    override func cancelOperation(_ sender: Any?) {
        if page == .actions { goBack(); return }
        if appPreview != nil { toggleAppPreview(); return }
        if !batchIDs.isEmpty { clearBatch(); return }
        if expandedClip { togglePreview(); return }
        if librarySearch?.preview == true { librarySearch?.preview = false; return }
        if toolParent != nil || managing || launcherPosition != nil || page.isLibrary { goBack() } else { app.dismissPalette() }
    }

    func togglePreview() {
        expandedClip.toggle()
        if managing {
            reload(selectedID: selection?.id, top: false)
        }
        needsLayout = true
        layoutSubtreeIfNeeded()
        PaletteMotion.show(animatedContent, expandedClip ? .expanding : .collapsing)
    }

    func move(_ step: Int) {
        if page == .actions { app.actions.move(step); return }
        if let librarySearch { librarySearch.move(horizontal: 0, vertical: step); return }
        if let developer { developer.move(step); return }
        if clipboard || page == .launcher { navigatedClip = true }
        if page == .launcher, step < 0, query.isEmpty, !app.lastSearch.isEmpty,
           table.selectedRow == rows.firstIndex(where: \.selectable) {
            fillSearch(app.lastSearch)
            return
        }
        if appPreview != nil { toggleAppPreview() }
        var index = table.selectedRow + step
        while rows.indices.contains(index), !rows[index].selectable { index += step }
        if rows.indices.contains(index) {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            table.scrollRowToVisible(index)
            scrolled()
        }
    }

    func updateHeader() {
        magnifier.isHidden = page != .launcher || toolParent != nil
        back.isHidden = page == .launcher && toolParent == nil
        let close = page == .actions ? actionParent == nil :
            !app.launcherEnabled && !(managing && page == .clipboard)
        back.image = NSImage(systemSymbolName: close ? "xmark" : "chevron.left", accessibilityDescription: nil)
        let parentTitle = managing && page == .clipboard ? L("剪贴板历史") : L("全局搜索")
        back.toolTip = close ? L("关闭") : L("返回%@", actionParent?.page.title ?? parentTitle)
        libraryTitle.isHidden = !page.isLibrary && page != .actions
        libraryTitle.stringValue = page.title
        manage.isHidden = !clipboard || managing
        filter.isHidden = !clipboard || !managing
        caption.isHidden = !clipboard || managing
        switch page {
        case .actions: search.placeholderString = L("搜索快捷操作…")
        case .shotHistory: search.placeholderString = L("按日期或时间搜索截图…")
        case .colorHistory: search.placeholderString = L("搜索 HEX、RGB 或 HSL 色值…")
        case .clipboard, .favorites: search.placeholderString = managing ? L("搜索历史、收藏或图片文字") : L("搜索剪贴板历史…")
        case .launcher: search.placeholderString = hint
        }
        needsLayout = true
    }

    func update(newQuery: Bool = false) {
        guard page != .actions else { return }
        if newQuery { batchAnchor = nil; batchIDs = [] }
        barNotice = ""
        updateHeader()
        historyFilters.isHidden = !clipboard
        if page.isLibrary {
            librarySearch?.update(query)
            reload()
            return
        }
        if clipboard { loadHistory(refresh: true, newQuery: newQuery) } else { launcher() }
    }

    func reload(selectedID: String? = nil, top: Bool = true, replacing old: [Row] = []) {
        let rowMotion = PaletteRowMotion(self, replacing: old)
        motion.fit(self, delay: page == .launcher && search.currentEditor() != nil)
        suppressSelection = true
        table.reloadData()
        let match = rows.firstIndex { row in
            if case .clip(let item) = row { return item.id == selectedID }
            return false
        }
        if let index = match ?? rows.firstIndex(where: \.selectable) {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        }
        if top { scroll.contentView.scroll(to: .zero) }
        suppressSelection = false
        scroll.isHidden = developer != nil || page.isLibrary
        empty.isHidden = !rows.isEmpty || result != nil || developer != nil || page.isLibrary
        let showPreview = clipboard && (!managing || expandedClip) && !clips.isEmpty
        if showPreview, preview == nil {
            let view = ClipPreview()
            view.wantsLayer = true
            bodyView.addSubview(view)
            preview = view
        }
        preview?.isHidden = !showPreview
        if !showPreview { expandedClip = false }
        calculation.isHidden = result == nil
        unit.isHidden = result?.unit == nil
        needsLayout = true
        syncSelection(animate: rowMotion != nil)
        updatePreview()
        rowMotion?.apply(self)
    }

    func syncSelection(animate: Bool = false) {
        guard !suppressSelection else { return }
        guard !scroll.isHidden, current?.selectable == true else {
            selectionTrack.clear()
            return
        }
        selectionTrack.follow(table, animate: animate)
    }

    func updatePreview() {
        if clipboard {
            if let entry = selection, !managing || expandedClip { preview?.display(entry, app: app) } else { preview?.clear() }
        }
        refreshBar()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        rows.indices.contains(row) && !rows[row].selectable ? 24 : 41
    }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { rows[row].selectable }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let id = NSUserInterfaceItemIdentifier("row")
        let view = tableView.makeView(withIdentifier: id, owner: nil) as? PaletteRow ?? PaletteRow()
        PaletteRowMotion.prepare(view)
        view.identifier = id
        return view
    }
    func tableViewSelectionDidChange(_ notification: Notification) {
        if !suppressSelection {
            barNotice = ""
            syncSelection(animate: true)
            updatePreview()
            if clipboard, let preview, selection != nil { PaletteMotion.show(preview, .detail) }
        }
    }
    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row index: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("entry")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? PaletteCell ?? PaletteCell()
        cell.identifier = id
        cell.manage = managing
        cell.header = false
        cell.title.font = .systemFont(ofSize: 13, weight: .semibold)
        cell.title.textColor = .ink
        cell.trailing.stringValue = ""
        cell.icon.image = nil
        cell.pin.isHidden = true
        cell.favorite.layer?.removeAnimation(forKey: "palette.pop")
        cell.copyItem.layer?.removeAnimation(forKey: "palette.pop")
        cell.copyItem.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: L("复制"))
        cell.copyItem.contentTintColor = .detailInk
        cell.toolTip = nil
        switch rows[index] {
        case .command(let id, let name, let symbol):
            cell.title.stringValue = name
            cell.icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: name)
            styleLaunch(cell, id: id, kind: id.hasPrefix("#tool.") ? L("搜索工具") : L("功能"))
        case .snippet(let snippet):
            cell.title.stringValue = snippet.name
            cell.icon.image = NSImage(systemSymbolName: "text.bubble", accessibilityDescription: L("常用片段"))
            cell.trailing.stringValue = snippet.trigger + L("    复制片段")
        case .app(let item):
            cell.title.stringValue = item.title
            cell.icon.image = app.iconCache.icon(at: item.url)
            cell.toolTip = item.url.path
            styleLaunch(cell, id: item.id, kind: L("应用"))
        case .section(let title):
            cell.header = true
            cell.title.stringValue = title
            cell.title.font = .boldSystemFont(ofSize: 11)
            cell.title.textColor = .detailInk
        case .clip(let item):
            cell.title.stringValue = item.displayTitle
            cell.icon.image = NSImage(systemSymbolName: item.kind.symbol, accessibilityDescription: item.kind.label)
            cell.trailing.stringValue =
                managing ? item.time.formatted(.dateTime.locale(AppLanguage.current.locale).year().month(.twoDigits).day().hour().minute()) : Self.clock.string(from: item.time)
            if managing {
                let saved = app.history.favorites.contains(item.id)
                configureFavorite(cell.favorite, saved: saved)
                for button in [cell.copyItem, cell.remove, cell.favorite] {
                    button.target = self
                    button.identifier = .init(item.id)
                }
                cell.toolTip = item.displayTitle
                cell.copyItem.isEnabled = app.history.recording
                cell.copyItem.action = #selector(copyManagedItem(_:))
                cell.favorite.action = #selector(toggleFavorite(_:))
                cell.remove.action = #selector(removeItem(_:))
            }
        }
        if page == .launcher, rows[index].selectable, index < 16 {
            let number = rows.prefix(index + 1).filter(\.selectable).count
            if number <= 9 { cell.trailing.stringValue += "    ⌘\(number)" }
        }
        styleBatch(cell, row: rows[index])
        cell.needsLayout = true
        return cell
    }

    @objc func clicked() {
        focusSearch()
        if clipboard { navigatedClip = true }
        if !clipboard, rows.indices.contains(table.clickedRow), rows[table.clickedRow].selectable { activate() }
    }
    @objc func goBack() {
        if page == .actions {
            app.actions.dismiss(returning: true)
        } else if expandedClip || librarySearch?.preview == true {
            cancelOperation(nil)
        } else if let saved = toolParent {
            toolParent = nil
            transition(forward: false) {
                window?.makeFirstResponder(nil)
                search.stringValue = saved.query
                update()
                restoreLauncher(saved)
                focusSearch()
            }
        } else if managing && page == .clipboard {
            transition(forward: false) {
                managing = false
                search.stringValue = previousQuery
                update(newQuery: true)
                focusSearch()
            }
        } else if app.launcherEnabled {
            app.show("launcher")
        } else {
            app.dismissPalette()
        }
    }
    @objc func openSettings() {
        let section: String
        switch page {
        case .actions: section = "actionsSettings"
        case .shotHistory, .colorHistory: section = "screenshotSettings"
        case .clipboard, .favorites: section = "clipboardSettings"
        case .launcher: section = "searchSettings"
        }
        app.hideClipboard()
        app.show(section)
    }
    @objc func activate() { activateSelection(plainText: false) }

    func activateSelection(plainText: Bool) {
        if page == .actions { app.actions.run(); return }
        if page.isLibrary { useLibrarySelection(); return }
        if clipboard && !batchIDs.isEmpty { pasteBatch(); return }
        if developer != nil || result != nil {
            copySelected()
            return
        }
        if rows.isEmpty, canEncodeSearch { encodeSearch(); return }
        guard let current, !app.pastePending else { return }
        switch current {
        case .command(let id, _, _):
            app.recordLaunch(id)
            if let tool = DeveloperTool(command: id) {
                toolParent = LauncherPosition(query: search.stringValue, command: id, offset: scroll.contentView.bounds.origin)
                transition(forward: true) {
                    fillSearch(tool.example, selectAll: tool == .timestamp || tool == .color)
                }
            } else if id == "#actions" {
                app.actions.openClipboard()
            } else if let destination = PalettePage(rawValue: String(id.dropFirst())) {
                app.show(destination.rawValue)
            } else if let command = ScreenshotCommand(rawValue: id) {
                app.hideClipboard()
                DispatchQueue.main.async { [weak app] in app?.runScreenshotCommand(command) }
            }
        case .snippet(let snippet):
            app.recordLaunch("#snippets")
            let ok = app.history.writeActionResult(Data(snippet.expanded.utf8), type: .string, remember: true)
            if ok { app.sampleClipboard() }
            showNotice(ok ? L("已复制片段") : L("复制失败"))
        case .app(let item):
            app.hideClipboard()
            app.performLaunch(item, toggle: false, fromPalette: true)
        case .clip(let entry):
            if plainText && entry.kind != .text && entry.kind != .link {
                showNotice(L("仅文本和链接支持纯文本粘贴"))
                return
            }
            app.sampleClipboard()
            app.schedulePaste(entry.record, destination: app.clipboardTarget, sequence: nil, panel: window, plainText: plainText) {
                [weak self] error in
                if let error { self?.showNotice(error) }
            }
        case .section: break
        }
    }

    @objc func copySelected() {
        if clipboard && !batchIDs.isEmpty { mergeMenu(); return }
        if let developer { developer.copy(); return }
        if let result {
            app.recordLaunch("#calculator")
            app.localPasteboard.clearContents()
            showNotice(app.localPasteboard.setString(result.value, forType: .string) ? L("已复制") : L("复制失败"))
        } else if let entry = selection, app.history.recording {
            app.sampleClipboard()
            copyTask?.cancel()
            copyTask = Task { [weak self, history = app.history] in
                let copy = await history.prepare(entry.record)
                guard !Task.isCancelled, let self, history.recording, self.selection?.id == entry.id,
                    !self.app.pastePending
                else { return }
                if history.put(copy) {
                    self.showNotice(L("已复制"))
                    await self.showCopyCheck(entry.id)
                } else {
                    self.showNotice(L("复制失败，剪贴板或记录已发生变化。"))
                }
            }
        }
        focusSearch()
    }
}
