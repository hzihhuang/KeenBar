import SwiftUI

private struct ApplicationPreview: View {
    let app: InstalledApp
    let icon: NSImage
    let close: () -> Void
    var body: some View {
        let info = Bundle(url: app.url)?.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String
        VStack(spacing: 12) {
            Image(nsImage: icon).resizable().aspectRatio(contentMode: .fit).frame(width: 76, height: 76)
            Text(app.title).font(.title2.bold())
            Text([version, app.id].compactMap { $0 }.joined(separator: "   ·   ")).foregroundStyle(.secondary)
            Text(app.url.path).textSelection(.enabled).font(.system(.callout, design: .monospaced))
                .multilineTextAlignment(.center).lineLimit(2).truncationMode(.middle)
            Button(L("在访达中显示")) { close(); NSWorkspace.shared.activateFileViewerSelecting([app.url]) }
        }.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .paper), in: RoundedRectangle(cornerRadius: 14))
    }
}

extension AppDelegate {
    func searchHint() -> String {
        let hints = [
            ("#calculator", L("试试 200*15% 或 今天+30天，按 Tab 继续计算")),
            ("#snippets", L("输入 ; 查看常用片段，⌘1 快速打开结果")),
            ("#tool.json", L("粘贴 JSON，转换为 TypeScript")),
            ("#tool.words", L("输入 words userProfile 转换变量名")),
            ("#tool.url", L("粘贴一条网址，查看查询参数")),
            ("#tool.color", L("试试 rgba(255, 87, 51, .5)，生成渐变 CSS")),
            ("#tool.base64", L("输入普通文本后按 ⌘B 编码为 Base64"))
        ]
        let counts = appLaunchCounts
        return hints.filter { counts[$0.0] == nil }.randomElement()?.1 ?? L("搜索应用、输入算式或粘贴内容…")
    }
}

extension PaletteView {
    func convertSearchText() {
        let value = search.stringValue
        toolParent = LauncherPosition(query: value, command: current?.launchID, offset: scroll.contentView.bounds.origin)
        transition(forward: true) { fillSearch("words " + value) }
    }

    var appPreviewAvailable: Bool {
        guard case .app(let item) = current else { return false }
        return query.isEmpty || navigatedClip || appPreview != nil || item.title.lowercased() == query.lowercased()
    }

    func toggleAppPreview() {
        if let appPreview {
            appPreview.removeFromSuperview()
            self.appPreview = nil
            motion.fit(self)
            refreshBar()
            needsLayout = true
            PaletteMotion.show(bodyView, .collapsing)
            return
        }
        guard case .app(let item) = current else { return }
        let view = NSHostingView(rootView: ApplicationPreview(app: item, icon: NSWorkspace.shared.icon(forFile: item.url.path)) { [weak self] in
            self?.app.hideClipboard()
        })
        view.sizingOptions = []
        view.wantsLayer = true
        appPreview = view
        bodyView.addSubview(view)
        motion.fit(self)
        needsLayout = true
        layoutSubtreeIfNeeded()
        refreshBar()
        PaletteMotion.show(view, .expanding)
    }

    func activateNumber(_ n: Int) -> Bool {
        let indices = rows.indices.filter { rows[$0].selectable }
        guard page == .launcher, indices.indices.contains(n - 1) else { return false }
        table.selectRowIndexes(IndexSet(integer: indices[n-1]), byExtendingSelection: false)
        activate()
        return true
    }

    var restorableSearch: String? {
        guard page == .launcher, !query.isEmpty, query.utf8.count <= 256,
              ![DeveloperTool.jwt, .base64, .json, .url, .qr, .diff].contains(where: { developer?.tool == $0 }),
              !query.contains("://"), !query.contains("@") else { return nil }
        return search.stringValue
    }

    func rememberSearch() {
        if let value = restorableSearch { app.lastSearch = value }
    }

    func menuHint() -> String {
        if appPreview != nil { return L("空格收起   ·   回车打开") }
        if query.isEmpty { return app.lastSearch.isEmpty ? L("全局搜索") : L("↑ 上次搜索") }
        if query.utf8.count < 12, let tool = DeveloperTool.allCases.first(where: { $0.rawValue.hasPrefix(query.lowercased()) }) {
            return L("试试  ") + tool.demo
        }
        if case .snippet = current { return L("常用片段") }
        if case .app = current { return appPreviewAvailable ? L("空格预览") : L("方向键选中后按空格预览") }
        return L("全局搜索")
    }

    func saveSelectionAsSnippet() {
        guard let selection, let window else { return }
        Task { @MainActor [weak self] in
            guard let self, let text = await app.history.fullText(selection), self.selection?.id == selection.id,
                  window.isVisible, window.attachedSheet == nil else { return }
            guard text.utf8.count <= 65536 else { showNotice(L("片段不能超过 64 KB")); return }
            let sheet = NSPanel(contentRect: NSRect(origin: .zero, size: app.interfaceSize.scaled(426, 375)), styleMask: [.titled],
                                backing: .buffered, defer: false)
            sheet.isReleasedWhenClosed = false
            let item = Snippet(name: String(selection.title.prefix(20)), trigger: ";", body: text)
            sheet.contentView = NSHostingView(rootView: SnippetEditor(app: app, item: item) { [weak sheet, weak window] in
                if let sheet { window?.endSheet(sheet) }
            })
            await window.beginSheet(sheet)
        }
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard rows.indices.contains(row) else { return nil }
        switch rows[row] {
        case .app(let item): return item.url as NSURL
        case .snippet(let snippet): return snippet.expanded as NSString
        case .clip(let entry): return app.history.dragItem(entry)
        default: return nil
        }
    }
}
