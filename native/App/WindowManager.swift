import SwiftUI

final class ClipboardPaletteWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    private func handlePaletteKey(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, attachedSheet == nil, let palette = contentView as? PaletteView,
              palette.page != .actions else { return false }
        let editing = firstResponder as? NSTextView
        guard editing?.hasMarkedText() != true else { return false }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let grid = palette.librarySearch
        let inSearch = editing == nil || editing === palette.search.currentEditor()
        if flags == .command, inSearch, palette.clipboard, palette.query.isEmpty,
           event.charactersIgnoringModifiers?.lowercased() == "z", palette.app.history.canUndoDeletion {
            if !event.isARepeat { palette.undoRemoval() }
            return true
        }
        if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "c",
           (editing?.selectedRange().length ?? 0) == 0 {
            if palette.page.isLibrary {
                if !event.isARepeat { palette.useLibrarySelection(copy: true) }
            } else if palette.clipboard || palette.developer != nil || palette.result != nil {
                if !event.isARepeat { palette.copySelected() }
            } else { return false }
            return true
        }
        guard inSearch else { return false }
        if palette.page == .launcher, flags == .command, let key = event.charactersIgnoringModifiers,
           let n = Int(key), (1...9).contains(n) {
            if event.isARepeat { return true }
            return palette.activateNumber(n)
        }
        if palette.page == .launcher, flags.isEmpty, event.keyCode == 49, palette.appPreviewAvailable {
            if !event.isARepeat { palette.toggleAppPreview() }
            return true
        }
        if event.keyCode == 48, flags.isEmpty, palette.page == .launcher {
            if palette.result != nil { palette.continueCalculation(); return true }
            if palette.developer?.result?.usable == true, palette.app.actionsEnabled { palette.openActions(); return true }
        }
        if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "b", palette.canEncodeSearch {
            if !event.isARepeat { palette.encodeSearch() }
            return true
        }
        if event.keyCode == 48, palette.page == .colorHistory, flags.isEmpty || flags == .shift {
            palette.cycleFormat(flags.isEmpty ? 1 : -1)
            return true
        }
        guard flags.isEmpty else { return false }
        if let grid {
            switch event.keyCode {
            case 123, 124:
                guard palette.query.isEmpty || grid.navigating || grid.preview else { return false }
                grid.move(horizontal: event.keyCode == 123 ? -1 : 1, vertical: 0)
            case 125, 126: grid.move(horizontal: 0, vertical: event.keyCode == 125 ? 1 : -1)
            case 36, 76: if !event.isARepeat { palette.useLibrarySelection() }
            case 49:
                guard grid.selected != nil, palette.query.isEmpty || grid.navigating || grid.preview else { return false }
                if !event.isARepeat { grid.preview.toggle() }
            default: return false
            }
            return true
        }
        if event.keyCode == 49, palette.clipboard, palette.selection != nil,
           palette.query.isEmpty || palette.expandedClip || palette.navigatedClip {
            if !event.isARepeat { palette.togglePreview() }
            return true
        }
        return false
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if (contentView as? PaletteView)?.motion.closing == true { return true }
        if event.modifierFlags.contains(.command), handlePaletteKey(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, (contentView as? PaletteView)?.motion.closing == true { return }
        if handlePaletteKey(event) { return }
        if event.type == .keyDown, attachedSheet == nil, let palette = contentView as? PaletteView,
           palette.page == .actions, (firstResponder as? NSTextView)?.hasMarkedText() != true {
            let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
            switch (event.keyCode, flags) {
            case (53, []), (13, .command): if !event.isARepeat { palette.goBack() }
            case (48, []): if !event.isARepeat { palette.app.actions.advance() }
            case (8, .command) where (firstResponder as? NSTextView)?.selectedRange().length == 0:
                if !event.isARepeat { palette.app.actions.copy(keepOpen: true) }
            case (126, []): palette.move(-1)
            case (125, []): palette.move(1)
            case (36, []), (76, []): if !event.isARepeat { palette.activate() }
            case (36, .command), (76, .command): if !event.isARepeat { palette.app.actions.paste() }
            default: super.sendEvent(event)
            }
            return
        }
        if event.type == .keyDown, event.keyCode == 53, attachedSheet == nil,
           let palette = contentView as? PaletteView,
           (palette.search.currentEditor() as? NSTextView)?.hasMarkedText() != true,
           firstResponder === palette.search.currentEditor() || !(firstResponder is NSTextView) {
            if !event.isARepeat { palette.cancelOperation(nil) }
            return
        }
        // Shift-Return can be mapped to insertLineBreak or insertNewline by different input methods.
        if event.type == .keyDown, event.keyCode == 36 || event.keyCode == 76,
           event.modifierFlags.intersection([.command, .control, .option, .shift]) == .shift,
           let palette = contentView as? PaletteView, palette.clipboard,
           let editor = palette.search.currentEditor() as? NSTextView, !editor.hasMarkedText() {
            if !event.isARepeat { palette.activateSelection(plainText: true) }
            return
        }
        super.sendEvent(event)
    }
}

extension AppDelegate {
    func screenUnderPointer() -> NSScreen? {
        let pointer = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main
    }

    func centerPalette(_ panel: NSWindow, on screen: NSScreen, size: NSSize? = nil) {
        let bounds = screen.visibleFrame
        let size = size ?? panel.frame.size
        let width = min(max(size.width, panel.minSize.width), bounds.width)
        let height = min(max(size.height, PaletteWindowMotion.minimumFullHeight * interfaceSize.scale), bounds.height)
        palette?.motion.fullHeight = height
        panel.setFrame(
            NSRect(
                x: bounds.midX - width / 2, y: bounds.midY - height / 2,
                width: width, height: height), display: panel.isVisible)
    }

    func restoreFrame(of panel: NSWindow, key: String) -> Bool {
        guard let value = defaults.string(forKey: key) else { return false }
        let saved = NSRectFromString(value)
        guard saved.origin.x.isFinite, saved.origin.y.isFinite, saved.width.isFinite, saved.height.isFinite,
            saved.width > 0, saved.height > 0,
            let screen = NSScreen.screens.first(where: {
                $0.visibleFrame.contains(NSPoint(x: saved.midX, y: saved.midY))
            })
                ?? NSScreen.screens.first(where: { $0.visibleFrame.intersects(saved) })
        else { return false }
        let bounds = screen.visibleFrame
        let width = min(max(saved.width, panel.minSize.width), bounds.width)
        let height = min(max(saved.height, panel.minSize.height), bounds.height)
        let x = min(max(saved.minX, bounds.minX), bounds.maxX - width)
        let y = min(max(saved.minY, bounds.minY), bounds.maxY - height)
        panel.setFrame(NSRect(x: x, y: y, width: width, height: height), display: panel.isVisible)
        return true
    }

    func saveFrame(of panel: NSWindow) {
        if panel === window {
            defaults.set(NSStringFromRect(panel.frame), forKey: settingsFrameKey)
        } else if panel === clipboardWindow, !clipboardOpening {
            var frame = panel.frame
            frame.size.height = palette?.motion.fullHeight ?? frame.height
            frame.origin.y = panel.frame.maxY - frame.height
            defaults.set(NSStringFromRect(frame), forKey: paletteFrameKey)
        }
    }

    func show(_ page: String, on preferredScreen: NSScreen? = nil) {
        guard !uninstalling, page != "launcher" || launcherEnabled else { return }
        menuBar.closePanel()
        if palette?.motion.closing == true { hideClipboard() }
        if page != "actions", actions.isPresented { actions.dismiss() }
        if page != "clipboard", page != "actions", Date().timeIntervalSince(lastRefresh) > 45 { refreshApps() }
        guard let destination = PalettePage(rawValue: page) else {
            showSettingsWindow(page)
            return
        }
        guard !pastePending, clipboardWindow?.attachedSheet == nil, !destination.isLibrary || screenshotEnabled,
              destination != .actions || (actionsEnabled && actions.isPresented) else { return }
        idleCleanup?.cancel()
        idleCleanup = nil
        clipboardOpening = true
        defer { clipboardOpening = false }
        let visible = clipboardWindow?.isVisible == true
        if destination.isClipboard {
            if !visible || clipboardTarget == nil { clipboardTarget = externalForeground() ?? lastExternal }
            _ = history.prune()
            sampleClipboard()
        } else if destination != .actions {
            clipboardTarget = nil
        }
        let panel: NSWindow
        if let existing = clipboardWindow {
            panel = existing
        } else {
            let frame = NSRect(origin: .zero, size: interfaceSize.scaled(878, 510))
            panel = ClipboardPaletteWindow(
                contentRect: frame,
                styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel],
                backing: .buffered, defer: false)
            panel.hidesOnDeactivate = false
            panel.level = .floating
            panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            panel.animationBehavior = .none
            panel.titleVisibility = .hidden
            panel.titlebarAppearsTransparent = true
            panel.titlebarSeparatorStyle = .none
            panel.isReleasedWhenClosed = false
            panel.isMovableByWindowBackground = true
            panel.minSize = interfaceSize.scaled(570, 172)
            for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                panel.standardWindowButton(kind)?.isHidden = true
            }
            let view = PaletteView(frame: frame, app: self)
            panel.contentView = view
            panel.initialFirstResponder = view.search
            panel.delegate = self
            clipboardWindow = panel
            palette = view
        }
        if !visible || (preferredScreen != nil && preferredScreen != panel.screen) {
            palette?.motion.stopResize()
            if let screen = preferredScreen ?? screenUnderPointer() {
                let savedSize = defaults.string(forKey: paletteFrameKey).map { NSRectFromString($0).size }
                centerPalette(
                    panel, on: screen,
                    size: savedSize.flatMap {
                        $0.width.isFinite && $0.height.isFinite && $0.width > 0 && $0.height > 0 ? $0 : nil
                    })
            } else {
                panel.center()
            }
        }
        panel.appearance = theme.appearance
        panel.title = destination.title
        palette?.open(destination, visible: visible)
        let animateOpening = !visible && PaletteMotion.enabled
        if !visible { panel.alphaValue = animateOpening ? 0.25 : 1 }
        panel.makeKeyAndOrderFront(nil)
        palette?.focusSearch()
        if animateOpening {
            palette?.animateOpening()
            palette?.motion.reveal(panel)
        }
        installClipboardClickMonitors(panel)
    }

    func showSettingsWindow(_ page: String) {
        setShortcutCapture(nil)
        if page == "actionsSettings" {
            section = .actions
        } else if page == "searchSettings" || page == "developerSettings" {
            section = .searchTools
        } else if page == "clipboardSettings" {
            section = .clipboard
        } else if page == "screenshotSettings" {
            section = .screenshot
        } else if page == "menuSettings" {
            section = .menuBar
        } else if page == "apps" {
            section = .apps
        } else if window == nil {
            section = .general
        }
        if window == nil {
            let panel = NSWindow(
                contentRect: NSRect(origin: .zero, size: interfaceSize.scaled(878, 865)),
                styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                backing: .buffered, defer: false)
            panel.title = L("设置")
            panel.titleVisibility = .hidden
            panel.titlebarAppearsTransparent = true
            panel.titlebarSeparatorStyle = .none
            panel.toolbarStyle = .unified
            panel.toolbar = NSToolbar(identifier: "QilanSettingsTitlebar")
            panel.isReleasedWhenClosed = false
            panel.isMovableByWindowBackground = true
            panel.minSize = interfaceSize.scaled(660, 460)
            panel.appearance = theme.appearance
            if !restoreFrame(of: panel, key: settingsFrameKey) {
                panel.center()
                fitSettingsWindow(panel, size: panel.frame.size, center: CGPoint(x: panel.frame.midX, y: panel.frame.midY))
            }
            window = panel
            let view = NSHostingView(rootView: SettingsView(app: self))
            view.sizingOptions = []
            panel.contentView = view
            panel.delegate = self
            settingsMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) {
                [weak self] event in
                guard let self, self.shortcutCapture != nil else { return event }
                if event.type == .leftMouseDown {
                    self.setShortcutCapture(nil)
                    self.objectWillChange.send()
                    return event
                }
                return self.recordKey(event) ? nil : event
            }
        }
        objectWillChange.send()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        updateSettingsVisibility()
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let panel = notification.object as? NSWindow, panel === window else { return }
        updateSettingsVisibility()
    }

    private func updateSettingsVisibility() {
        let visible = window?.occlusionState.contains(.visible) == true && window?.isMiniaturized != true
        guard settingsVisible != visible else { return }
        settingsVisible = visible
        objectWillChange.send()
    }

    func installClipboardClickMonitors(_ panel: NSWindow) {
        removeClipboardClickMonitors()
        let mouse: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: mouse) { [weak self, weak panel] event in
            if let self, let panel, event.window !== panel, event.window?.sheetParent !== panel,
                event.window?.parent !== panel, event.window?.level != .popUpMenu,
                !(event.window is NSColorPanel && self.palette?.developer?.tool == .color),
                panel.attachedSheet == nil
            {
                self.deferDismissal(panel)
            }
            return event  // The destination of the click must still receive it.
        }
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: mouse) { [weak self, weak panel] _ in
            if let self, let panel { self.deferDismissal(panel) }
        }
    }

    func deferDismissal(_ panel: NSWindow) {
        DispatchQueue.main.async { [weak self, weak panel] in
            guard let self, let panel, self.clipboardWindow === panel,
                panel.isVisible, panel.attachedSheet == nil, !self.pastePending, !self.screenshotTools.isCapturing
            else { return }
            self.dismissPalette()
        }
    }

    /// Intentional dismissals can fade. Paste, launch and capture still release the window immediately.
    func dismissPalette() {
        guard let panel = clipboardWindow, panel.isVisible, let palette, PaletteMotion.enabled else {
            hideClipboard()
            return
        }
        guard !palette.motion.closing else { return }
        removeClipboardClickMonitors()
        palette.copyTask?.cancel()
        palette.libraryTask?.cancel()
        palette.developer?.stop()
        PaletteMotion.close(palette.animatedContent)
        palette.motion.dismiss(panel) { [weak self] in self?.hideClipboard() }
    }

    func hideClipboard() {
        if actions.isPresented { actions.resetSession() }
        guard let panel = clipboardWindow else { return }
        palette?.rememberSearch()
        saveFrame(of: panel)
        panel.orderOut(nil)
        palette?.motion.stopFade(panel)
        palette?.reset()
        clipboardTarget = nil
        removeClipboardClickMonitors()
        scheduleIdleCleanup()
    }

    func removeClipboardClickMonitors() {
        if let localClickMonitor { NSEvent.removeMonitor(localClickMonitor) }
        if let globalClickMonitor { NSEvent.removeMonitor(globalClickMonitor) }
        localClickMonitor = nil
        globalClickMonitor = nil
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard sender === clipboardWindow else { return true }
        if !pastePending {
            if palette?.page == .actions { actions.dismiss(returning: true) }
            else { dismissPalette() }
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        guard let panel = notification.object as? NSWindow else { return }
        if panel === clipboardWindow {
            hideClipboard()
            return
        }
        guard panel === window else { return }
        saveFrame(of: panel)
        setShortcutCapture(nil)
        notice = ""
        if let monitor = settingsMonitor {
            NSEvent.removeMonitor(monitor)
            settingsMonitor = nil
        }
        panel.contentView = nil
        window = nil
        settingsVisible = false
        if clipboardWindow == nil { iconCache.removeAllObjects() }
    }

    func windowDidResignKey(_ notification: Notification) {
        if let panel = notification.object as? NSWindow, panel === window {
            setShortcutCapture(nil)
            objectWillChange.send()
        }
    }

    func windowWillMove(_ notification: Notification) {
        if notification.object as? NSWindow === clipboardWindow, let palette,
           !palette.motion.applyingFrame, palette.motion.targetHeight != nil {
            palette.motion.stopResize()
            palette.needsLayout = true
        }
    }

    func windowWillStartLiveResize(_ notification: Notification) {
        guard let panel = notification.object as? NSWindow, panel === clipboardWindow else { return }
        palette?.motion.stopResize()
        palette?.motion.liveStartHeight = panel.frame.height
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        guard sender === clipboardWindow, sender.inLiveResize, palette?.preferredHeight == nil else { return frameSize }
        return NSSize(width: frameSize.width, height: max(PaletteWindowMotion.minimumFullHeight * interfaceSize.scale, frameSize.height))
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        guard let panel = notification.object as? NSWindow, panel === clipboardWindow, let palette else { return }
        if panel.frame.height != palette.motion.liveStartHeight {
            palette.motion.fullHeight = max(PaletteWindowMotion.minimumFullHeight * interfaceSize.scale, panel.frame.height)
        }
        palette.motion.liveStartHeight = nil
        saveFrame(of: panel)
    }

    func windowDidMove(_ notification: Notification) { rememberFrame(notification) }
    func windowDidResize(_ notification: Notification) { rememberFrame(notification) }

    func rememberFrame(_ notification: Notification) {
        guard let panel = notification.object as? NSWindow, panel.isVisible, !clipboardOpening else { return }
        if panel === clipboardWindow, palette?.motion.targetHeight != nil { return }
        savingFrame?.cancel()
        let task = DispatchWorkItem { [weak self, weak panel] in
            guard let self, let panel, !self.uninstalling else { return }
            self.saveFrame(of: panel)
        }
        savingFrame = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: task)
    }
}
