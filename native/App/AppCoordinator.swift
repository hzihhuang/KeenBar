import AppKit
import Combine
import ServiceManagement

extension AppDelegate {
    func runScreenshotCommand(_ command: ScreenshotCommand) {
        guard screenshotEnabled else { return }
        if (command != .capture || palette?.motion.closing == true), !pastePending { hideClipboard() }
        switch command {
        case .capture: screenshotTools.start()
        case .pin: screenshotTools.pinSelectionOrClipboard()
        case .color: screenshotTools.pickColor()
        case .previous, .next: break
        }
    }

    func setLoginItem(_ enabled: Bool) -> String? {
        guard !testing else { return L("登录项不可用。") }
        let service = SMAppService.mainApp
        do {
            if enabled {
                if service.status != .enabled && service.status != .requiresApproval { try service.register() }
            } else if service.status == .enabled || service.status == .requiresApproval {
                try service.unregister()
            }
        } catch {
            if enabled && service.status == .requiresApproval { return nil }
            let failure = error as NSError
            NSLog("Qilan could not update its login item: %@ (%ld)", failure.domain, failure.code)
            let operation = AppLanguage.current == .english ? (enabled ? "enable" : "disable") : (enabled ? "开启" : "关闭")
            return L("未能%@登录时启动（%@ %ld）。可在系统设置中查看登录项。", operation, failure.domain, failure.code)
        }
        return nil
    }

    func record(_ enabled: Bool) {
        history.setRecording(enabled)
        defaults.set(enabled, forKey: "recording")
        for key in ["#clipboard", "#sequence"] {
            if enabled, let shortcut = bindings[key] { _ = register(key, shortcut) }
            if !enabled { hotkeys?.remove(key) }
        }
        poller?.invalidate()
        poller = nil
        if enabled {
            let timer = Timer(timeInterval: 0.33, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.sampleClipboard() }
            }
            timer.tolerance = 0.08
            RunLoop.main.add(timer, forMode: .common)
            poller = timer
        }
    }

    func refreshApps() {
        guard !scanning else { return }
        scanning = true
        Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .utility) { discoverApps() }.value
            guard let self, !self.uninstalling else { return }
            self.scanning = false
            var discovered = result
            if let fixture = self.fixture { discovered.append(fixture) }
            if self.apps != discovered {
                self.apps = discovered
                self.iconCache.removeAllObjects()
                for (target, shortcut) in self.bindings {
                    if !self.known(target) {
                        self.hotkeys?.remove(target)
                    } else if self.hotkeys?.contains(target) != true {
                        _ = self.register(target, shortcut)
                    }
                }
                self.palette?.appsChanged()
            }
            self.lastRefresh = Date()
            self.objectWillChange.send()
        }
    }

    func known(_ target: String) -> Bool {
        target == "#launcher" || target == "#actions" || target == "#apps" || isClipboardKey(target)
            || ScreenshotCommand(rawValue: target) != nil || apps.contains(where: { $0.id == target })
    }

    func launch(_ target: String, toggle: Bool = false) {
        guard target != "#launcher" || launcherEnabled else { return }
        if palette?.motion.closing == true { hideClipboard() }
        if target == "#actions" {
            if actionsEnabled { actions.toggleSelection() }
            return
        }
        if actions.isPresented { actions.dismiss() }
        menuBar.closePanel()
        if let command = ScreenshotCommand(rawValue: target) {
            if screenshotEnabled, command == .capture || command == .color { recordLaunch(target) }
            runScreenshotCommand(command)
            return
        }
        if target == "#launcher" || target == "#clipboard" {
            let page = target == "#launcher" ? "launcher" : "clipboard"
            let pointerScreen = toggle ? screenUnderPointer() : nil
            let changingScreen =
                pointerScreen.map { screen in
                    clipboardWindow.map { $0.screen?.frame != screen.frame } ?? false
                } ?? false
            if toggle, !pastePending, clipboardWindow?.attachedSheet == nil, !changingScreen, palette?.page.rawValue == page,
                clipboardOpening || clipboardWindow?.isKeyWindow == true
            {
                dismissPalette()
            } else {
                if target == "#clipboard", !pastePending, clipboardWindow?.attachedSheet == nil { recordLaunch(target) }
                show(page, on: pointerScreen)
            }
            return
        }
        guard isClipboardKey(target) || appsEnabled else { return }
        if target == "#apps" {
            show("apps")
            return
        }
        if target == "#sequence" {
            pasteNext()
            return
        }
        guard let installed = apps.first(where: { $0.id == target }) else { return }
        performLaunch(installed, toggle: toggle)
    }

    func isMatch(_ running: NSRunningApplication?, for installed: InstalledApp) -> Bool {
        guard let running else { return false }
        if running.bundleIdentifier == installed.id { return true }
        return running.bundleURL?.resolvingSymlinksInPath().standardizedFileURL.path
            == installed.url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    var appLaunchCounts: [String: Int] {
        defaults.dictionary(forKey: "appLaunchCounts") as? [String: Int] ?? [:]
    }

    func performLaunch(_ installed: InstalledApp, toggle: Bool, fromPalette: Bool = false) {
        let workspace = NSWorkspace.shared
        guard !opening.contains(installed.id) else { return }
        // Only the global shortcut toggles visibility. A click or Return always opens the app.
        if toggle, let foreground = workspace.frontmostApplication,
            isMatch(foreground, for: installed), !foreground.isHidden
        {
            _ = foreground.hide()
            return
        }

        opening.insert(installed.id)
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        let sourceWindow = fromPalette ? nil : window
        workspace.openApplication(at: installed.url, configuration: configuration) {
            [weak self, weak sourceWindow] launched, error in
            DispatchQueue.main.async {
                guard let self else { return }
                self.opening.remove(installed.id)
                guard self.appsEnabled else { return }
                if let launched {
                    self.recordLaunch(installed.id)
                    // Some apps retain their hidden state when LaunchServices reuses the process.
                    if launched.isHidden { _ = launched.unhide() }
                    if !launched.isActive { _ = launched.activate(options: []) }
                    if let sourceWindow, self.window === sourceWindow { sourceWindow.close() }
                } else {
                    if self.testing {
                        NSLog("Test launch failed: %@", String(describing: error))
                        return
                    }
                    let alert = NSAlert()
                    alert.messageText = L("无法打开 ") + installed.title
                    alert.informativeText = error?.localizedDescription ?? L("应用可能已移动或卸载。")
                    NSApp.activate(ignoringOtherApps: true)
                    alert.runModal()
                }
            }
        }
    }

    func capacity(for kind: String) -> Int {
        let saved = defaults.integer(forKey: kind + "HistoryCapacityMB")
        guard saved > 0 else { return HistoryCapacity.defaultMB }
        return min(HistoryCapacity.maximumMB, max(HistoryCapacity.minimumMB, saved))
    }

}
