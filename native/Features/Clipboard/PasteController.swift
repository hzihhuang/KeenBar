import AppKit
import ApplicationServices
import Carbon

extension AppDelegate {
    func externalForeground() -> NSRunningApplication? {
        guard let app = NSWorkspace.shared.frontmostApplication,
            app.processIdentifier != ProcessInfo.processInfo.processIdentifier, !app.isTerminated
        else { return nil }
        return app
    }

    @objc func frontmostChanged(_ note: Notification) {
        guard let current = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let prior = previousForeground
        previousForeground = current
        if current.processIdentifier != ownPID { lastExternal = current }
        // Capture a copy made just before an App switch, before the next timer tick can misattribute it.
        if !actions.copyInFlight, poller != nil, prior?.processIdentifier != current.processIdentifier,
            history.poll(frontmost: prior?.processIdentifier == ownPID ? nil : prior)
        {
            refreshViews()
        }
    }

    func sampleClipboard() {
        if !actions.copyInFlight, poller != nil, history.poll(frontmost: externalForeground()) { refreshViews() }
    }

    func accessibility(_ prompt: Bool = false) -> Bool {
        if testing { return false }
        if !prompt { return AXIsProcessTrusted() }
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    func pasteNext() {
        guard history.recording, !pastePending, !actions.copyInFlight, let focus = externalForeground() else {
            NSSound.beep()
            return
        }
        sampleClipboard()
        guard let entry = history.next() else {
            NSSound.beep()
            return
        }
        let generation = history.generation
        schedulePaste(entry, destination: focus, sequence: generation, panel: nil) { [weak self] error in
            guard let self else { return }
            if error != nil { NSSound.beep() }
            self.refreshViews()
        }
    }

    func schedulePaste(
        _ entry: ClipboardHistory.Record, destination: NSRunningApplication?,
        sequence: Int?, panel: NSWindow?, plainText: Bool = false, remaining: [ClipboardHistory.Record] = [], completion: @escaping (String?) -> Void
    ) {
        guard history.recording else {
            completion(L("请先在设置中启用剪贴板。"))
            return
        }
        guard !pastePending else {
            completion(L("正在粘贴，请稍后再试。"))
            return
        }
        guard let destination, !destination.isTerminated,
            destination.processIdentifier != ProcessInfo.processInfo.processIdentifier
        else {
            completion(L("没有找到原来的输入窗口。请先切到要粘贴的 App，再呼出历史。"))
            return
        }
        guard accessibility() else {
            _ = accessibility(true)
            completion(L("需要在系统设置 → 隐私与安全性 → 辅助功能中允许「启览」，再试一次。"))
            return
        }
        pastePending = true
        panel?.orderOut(nil)
        if !destination.isActive {
            NSApp.yieldActivation(to: destination)
            _ = destination.activate(options: [])
        }
        let limit = Date().addingTimeInterval(0.85)
        let startingGeneration = history.generation
        func finish(_ error: String?) {
            pastePending = false
            if error == nil, let next = remaining.first, let panel {
                pastePending = true
                let change = localPasteboard.changeCount
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [self] in
                    pastePending = false
                    guard destination.isActive, history.recording, history.generation == startingGeneration,
                          localPasteboard.changeCount == change, clipboardWindow === panel else {
                        finish(L("粘贴目标或剪贴板已变化，已停止后续粘贴。"))
                        return
                    }
                    schedulePaste(next, destination: destination, sequence: nil, panel: panel,
                                  plainText: plainText, remaining: Array(remaining.dropFirst()), completion: completion)
                }
                return
            }
            completion(error)
            if let panel, clipboardWindow === panel {
                if error != nil {
                    panel.makeKeyAndOrderFront(nil)
                    palette?.focusSearch()
                } else {
                    hideClipboard()
                }
            }
        }
        func deliver(_ copy: ClipboardHistory.PreparedCopy) {
            guard history.recording, !destination.isTerminated,
                panel == nil || clipboardWindow === panel
            else {
                finish(L("目标窗口已关闭，未粘贴。"))
                return
            }
            sampleClipboard()
            guard history.generation == startingGeneration,
                sequence == nil || history.generation == sequence
            else {
                finish(L("检测到新的复制，顺序已重置。这次未粘贴。"))
                return
            }
            let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier
            let modifiers = CGEventSource.flagsState(.combinedSessionState)
            let held = modifiers.intersection([.maskControl, .maskAlternate, .maskShift, .maskCommand])
            guard foreground == destination.processIdentifier && held.isEmpty else {
                if Date() >= limit {
                    finish(L("未切回原 App，或组合键未松开。为避免误贴，已取消。"))
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.035) { deliver(copy) }
                }
                return
            }
            guard !IsSecureEventInputEnabled() else { finish(L("受保护的输入框，已停止粘贴。")); return }
            guard sendCommandKey(kVK_ANSI_V, to: destination, prepare: { history.put(copy) }) else {
                finish(L("无法写入系统剪贴板或目标已改变。"))
                return
            }
            if let sequence { history.advance(generation: sequence) }
            finish(nil)
        }
        Task { @MainActor in
            async let prepared = history.prepare(entry, plainText: plainText)
            try? await Task.sleep(for: .milliseconds(55))
            guard let copy = await prepared else {
                finish(L("无法读取剪贴板历史。"))
                return
            }
            deliver(copy)
        }
    }

}
