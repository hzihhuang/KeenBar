import AppKit
import Carbon
import Combine

extension AppDelegate {
    func isClipboardKey(_ target: String) -> Bool { target == "#clipboard" || target == "#sequence" }

    func shortcutFeatureEnabled(_ target: String) -> Bool {
        if target == "#launcher" { return launcherEnabled }
        if target == "#actions" { return actionsEnabled }
        if ScreenshotCommand(rawValue: target) != nil { return screenshotEnabled }
        return isClipboardKey(target) ? history.recording : appsEnabled
    }

    func setLauncherEnabled(_ enabled: Bool) {
        defaults.set(enabled, forKey: "launcherEnabled")
        if enabled {
            if let shortcut = bindings["#launcher"] { _ = register("#launcher", shortcut) }
        } else {
            hotkeys?.remove("#launcher")
            if palette?.page == .launcher || palette?.actionParent?.page == .launcher {
                hideClipboard()
            }
            palette?.launcherPosition = nil
        }
        palette?.updateHeader()
    }

    func setAppsEnabled(_ enabled: Bool) {
        defaults.set(enabled, forKey: "appsEnabled")
        if enabled { refreshApps() }
        for (target, shortcut) in bindings
        where target != "#launcher" && target != "#actions" && !isClipboardKey(target) && ScreenshotCommand(rawValue: target) == nil {
            if enabled && known(target) { _ = register(target, shortcut) } else { hotkeys?.remove(target) }
        }
    }

    func setActionsEnabled(_ enabled: Bool) {
        defaults.set(enabled, forKey: "actionsEnabled")
        if !enabled {
            actions.dismiss()
            hotkeys?.remove("#actions")
        } else if let shortcut = bindings["#actions"] {
            _ = register("#actions", shortcut)
        }
        palette?.appsChanged()
    }

    func setScreenshotEnabled(_ enabled: Bool) {
        defaults.set(enabled, forKey: "screenshotEnabled")
        if !enabled {
            if let shortcutCapture, ScreenshotCommand(rawValue: shortcutCapture) != nil { setShortcutCapture(nil) }
            if palette?.page.isLibrary == true { hideClipboard() }
            screenshotTools.disable()
        }
        for command in ScreenshotCommand.allCases where command.historyStep == nil {
            let target = command.rawValue
            if enabled, let shortcut = bindings[target] { _ = register(target, shortcut) }
            if !enabled { hotkeys?.remove(target) }
        }
    }

    func register(_ target: String, _ shortcut: Shortcut, force: Bool = false) -> Bool {
        if ScreenshotCommand(rawValue: target)?.historyStep != nil { return true }
        if !shortcutFeatureEnabled(target) && !force { return true }
        return hotkeys?.set(target, shortcut: shortcut) { [weak self] in
            self?.handleHotkey(target, shortcut)
        } ?? false
    }

    func shortcutTitle(_ target: String) -> String {
        if let command = ScreenshotCommand(rawValue: target) { return command.title }
        switch target {
        case "#launcher": return L("全局搜索")
        case "#actions": return L("快捷操作")
        case "#clipboard": return L("呼出剪贴板历史")
        case "#sequence": return L("顺序粘贴")
        default: return apps.first(where: { $0.id == target })?.title ?? L("已保存的应用快捷键")
        }
    }

    func shortcutConflict(_ shortcut: Shortcut, owner: String) -> String {
        L("「%@」已分配给「%@」。请选择其他组合键。", shortcut.label, shortcutTitle(owner))
    }

    func setShortcutCapture(_ target: String?) {
        if target != nil && shortcutCapture == nil {
            // Let the shortcut recorder receive these keys instead of performing the app menu commands.
            let items = NSApp.mainMenu?.items.flatMap { $0.submenu?.items ?? [] } ?? []
            for item in items where !item.keyEquivalent.isEmpty {
                suspendedMenuKeys.append((item, item.keyEquivalent))
                item.keyEquivalent = ""
            }
        } else if target == nil {
            for (item, key) in suspendedMenuKeys { item.keyEquivalent = key }
            suspendedMenuKeys.removeAll()
        }
        shortcutCapture = target
    }

    func handleHotkey(_ target: String, _ shortcut: Shortcut) {
        guard let editing = shortcutCapture, window?.isKeyWindow == true, NSApp.isActive else {
            launch(target, toggle: true)
            return
        }
        if editing == target {
            setShortcutCapture(nil)
            notice = ""
        } else {
            notice = shortcutConflict(shortcut, owner: target)
        }
        objectWillChange.send()
    }

    func recordKey(_ event: NSEvent) -> Bool {
        guard let target = shortcutCapture, event.window === window else { return false }
        defer { objectWillChange.send() }
        if event.keyCode == 53 {
            setShortcutCapture(nil)
            return true
        }
        if event.keyCode == 51 || event.keyCode == 117 {
            clearShortcut(target)
            return true
        }
        let navigation = ScreenshotCommand(rawValue: target)?.historyStep != nil
        guard let shortcut = Shortcut(event: event, allowUnmodified: navigation) else {
            notice = navigation ? L("请选择字母、数字、方向键或常见符号。") : L("请使用 ⌃、⌥ 或 ⌘ 搭配字母、数字、方向键或常见符号。")
            return true
        }
        if let owner = bindings.first(where: { $0.key != target && $0.value == shortcut }) {
            notice = shortcutConflict(shortcut, owner: owner.key)
            return true
        }
        let reserved = navigation ? ["W", "Q", ",", "A", "C", "S", "V", "X", "Z"] : ["W", "Q", ","]
        if shortcut.modifiers == UInt32(cmdKey), reserved.contains(shortcut.key) {
            notice = L("「%@」与菜单快捷键冲突。", shortcut.label)
            return true
        }
        guard register(target, shortcut, force: true) else {
            notice = L("无法使用「%@」，它可能已被其他应用占用。", shortcut.label)
            return true
        }
        bindings[target] = shortcut
        save()
        notice = ""
        setShortcutCapture(nil)
        return true
    }

    func clearShortcut(_ target: String) {
        hotkeys?.remove(target)
        if target == "#launcher" { defaults.set(true, forKey: "launcherShortcutCleared") }
        if target == "#actions" || ScreenshotCommand(rawValue: target) != nil {
            defaults.set(true, forKey: "shortcutCleared." + target)
        }
        bindings.removeValue(forKey: target)
        setShortcutCapture(nil)
        save()
        notice = ""
        objectWillChange.send()
    }

    func save() {
        if let data = try? JSONEncoder().encode(bindings) { defaults.set(data, forKey: "bindings") }
    }

}
