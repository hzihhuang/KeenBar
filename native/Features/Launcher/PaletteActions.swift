import AppKit

private final class PaletteMenuItem: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, symbol: String, action: @escaping () -> Void) {
        self.run = action
        super.init(title: title, action: #selector(performAction), keyEquivalent: "")
        target = self
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    }
    required init(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    @objc private func performAction() { run() }
}

extension PaletteView {
    @objc func openActions() {
        guard app.actionsEnabled, !app.pastePending, window?.attachedSheet == nil,
              !app.actions.isPresented, libraryTask == nil else { return }
        if clipboard {
            if let selection { app.actions.openHistory(selection) }
            return
        }
        if let id = librarySearch?.shot {
            app.actions.openScreenshot(id)
            return
        }
        if let developer {
            if let value = developer.result, value.usable {
                app.actions.openResult(value, origin: developer.tool.title)
            }
            return
        }
        if let result {
            app.actions.openResult(.text(result.value), origin: L("搜索工具"))
            return
        }
        let menu = NSMenu()
        if let swatch = librarySearch?.color {
            for format in SampledColors.Format.allCases {
                let value = swatch.value(format)
                menu.addItem(PaletteMenuItem(L("复制 %@   %@", format.rawValue, value), symbol: "doc.on.doc") { [weak self] in
                    self?.copySwatch(value)
                })
            }
            menu.addItem(.separator())
            menu.addItem(PaletteMenuItem(L("复制 CSS 变量"), symbol: "curlybraces") { [weak self] in
                self?.copySwatch("--color: \(swatch.id);")
            })
        } else if let row = current, let id = row.launchID {
            menu.addItem(PaletteMenuItem(L("打开"), symbol: "arrow.up.forward.app") { [weak self] in
                guard self?.current?.launchID == id else { return }
                self?.activate()
            })
            let pinned = app.pinnedLaunches.contains(id)
            menu.addItem(PaletteMenuItem(pinned ? L("取消置顶") : L("置顶到首页"), symbol: pinned ? "pin.slash" : "pin") { [weak self] in
                self?.togglePinned(id)
            })
            if case .app(let item) = row {
                menu.addItem(PaletteMenuItem(L("在访达中显示"), symbol: "folder") { [weak self] in
                    self?.app.hideClipboard()
                    NSWorkspace.shared.activateFileViewerSelecting([item.url])
                })
                menu.addItem(PaletteMenuItem(L("设置快捷键…"), symbol: "keyboard") { [weak self] in
                    guard let app = self?.app else { return }
                    app.hideClipboard()
                    app.pendingShortcutApp = item.id
                    app.show("apps")
                    app.setShortcutCapture(item.id)
                    app.changed()
                })
                if let running = NSWorkspace.shared.runningApplications.first(where: { app.isMatch($0, for: item) }),
                   running.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                    menu.addItem(.separator())
                    menu.addItem(PaletteMenuItem(L("退出 %@…", item.title), symbol: "power") { [weak self] in
                        guard let self, let window = self.window else { return }
                        self.app.confirmDestructiveAction(in: window, title: L("退出「%@」？", item.title),
                            detail: L("应用可能提示你保存未完成的工作。"), button: L("退出")) { [weak self] ok in
                            guard ok, !running.isTerminated else { return }
                            if running.terminate() { self?.app.hideClipboard() }
                            else { self?.showNotice(L("应用未接受退出请求")) }
                        }
                    })
                }
            }
        }
        guard menu.numberOfItems > 0 else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: bounds.width - 258, y: bounds.height - 46 - menu.size.height), in: self)
        if window?.isVisible == true, window?.attachedSheet == nil, page != .actions { focusSearch() }
    }
}
