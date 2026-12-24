import AppKit

extension AppDelegate {
    func buildMainMenu() {
        let bar = NSMenu()
        let appItem = NSMenuItem()
        bar.addItem(appItem)
        let appMenu = NSMenu(title: L("启览"))
        appMenu.addItem(withTitle: L("关闭窗口"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        appMenu.addItem(withTitle: L("退出启览"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        let editItem = NSMenuItem()
        bar.addItem(editItem)
        let edit = NSMenu(title: L("编辑"))
        for (title, action, key) in [
            (L("剪切"), "cut:", "x"), (L("拷贝"), "copy:", "c"),
            (L("粘贴"), "paste:", "v"), (L("全选"), "selectAll:", "a"),
        ] {
            edit.addItem(withTitle: title, action: Selector(action), keyEquivalent: key)
        }
        editItem.submenu = edit
        NSApp.mainMenu = bar
    }

    func buildMenu() {
        if status == nil {
            status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            status.autosaveName = "KeenBarMain"
        }
        if let url = Bundle.main.url(forResource: "StatusIcon", withExtension: "png"),
            let icon = NSImage(contentsOf: url)
        {
            icon.size = NSSize(width: 18, height: 18)
            icon.isTemplate = true
            icon.accessibilityDescription = L("启览")
            status.button?.image = icon
        }
        status.button?.toolTip = L("启览")
        menuBar.configure()
        status.button?.target = nil
        status.button?.action = nil
        status.menu = makeStatusMenu()
    }

    func makeStatusMenu() -> NSMenu {
        let menu = NSMenu()
        let settings = NSMenuItem(title: L("设置"), action: #selector(showSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        let quit = NSMenuItem(title: L("退出启览"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        menu.addItem(quit)
        return menu
    }

    @objc func showSettings() { show("settings") }

}
