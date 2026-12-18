import AppKit
import ApplicationServices
import Carbon

/// Only runs in response to the configured hotkey. Prefer AX so normal text selection never touches the pasteboard.
@MainActor
enum SelectionReader {
    enum Failure: String, Error {
        case permission = "允许辅助功能后，即可在其他应用里读取选中内容。"
        case empty = "请先选中文字、图片或文件，再按快捷键。"
        case protected = "当前应用或输入框已受到隐私保护。"
        case changed = "目标应用或剪贴板已变化，请重新选择。"
        case unavailable = "无法直接读取选区。可以先复制，再使用剪贴板内容。"
    }

    private static func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &result) == .success else { return nil }
        return result
    }

    static func read(from target: NSRunningApplication, app: AppDelegate) async throws -> ClipboardHistory.ActionContent {
        guard app.accessibility() else { throw Failure.permission }
        guard !app.history.excludedApps.contains(target.bundleIdentifier?.lowercased() ?? ""),
              !IsSecureEventInputEnabled() else { throw Failure.protected }
        let pid = target.processIdentifier
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.18)
        if let value = attribute(application, kAXFocusedUIElementAttribute),
           CFGetTypeID(value) == AXUIElementGetTypeID() {
            let focused = value as! AXUIElement
            AXUIElementSetMessagingTimeout(focused, 0.18)
            if attribute(focused, kAXSubroleAttribute) as? String == kAXSecureTextFieldSubrole {
                throw Failure.protected
            }
            if let selected = attribute(focused, kAXSelectedTextAttribute) as? String,
               !selected.isEmpty {
                guard selected.utf8.count <= 1_048_576 else { throw Failure.unavailable }
                return .init(text: selected)
            }
        }
        guard app.selectionCopyEnabled else { throw Failure.unavailable }
        guard !app.testing, !app.pastePending else { throw Failure.changed }
        for _ in 0..<35 {
            if CGEventSource.flagsState(.combinedSessionState)
                .intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift]).isEmpty { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard !Task.isCancelled, app.externalForeground()?.processIdentifier == pid,
              CGEventSource.flagsState(.combinedSessionState)
                .intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift]).isEmpty,
              !IsSecureEventInputEnabled() else { throw Failure.changed }
        let board = app.localPasteboard
        app.sampleClipboard()
        let original = board.changeCount
        guard let backup = app.history.temporaryCopyBackup(), board.changeCount == original else { throw Failure.unavailable }
        app.actions.copyInFlight = true
        defer { app.actions.copyInFlight = false }
        guard app.sendCommandKey(kVK_ANSI_C, to: target) else { throw Failure.changed }
        // Once the keystroke has been dispatched, finish the restore even if the panel was cancelled.
        for _ in 0..<35 {
            await withCheckedContinuation { resume in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.018) { resume.resume() }
            }
            guard board.changeCount != original, board.pasteboardItems?.isEmpty == false else { continue }
            guard app.externalForeground()?.processIdentifier == pid else { throw Failure.changed }
            if let bundle = board.string(forType: .init("org.nspasteboard.source")),
               let targetID = target.bundleIdentifier, bundle.lowercased() != targetID.lowercased() {
                throw Failure.changed
            }
            let copied = board.changeCount
            let content = app.history.currentActionContent(frontmost: target)
            guard board.changeCount == copied else { throw Failure.changed }
            app.history.restoreTemporaryCopy(backup, change: copied)
            guard let content else { throw Failure.unavailable }
            return content
        }
        throw Failure.empty
    }
}

extension AppDelegate {
    func sendCommandKey(_ key: Int, to destination: NSRunningApplication, prepare: () -> Bool = { true }) -> Bool {
        let pid = destination.processIdentifier
        let source = CGEventSource(stateID: .privateState)
        guard !destination.isTerminated, externalForeground()?.processIdentifier == pid,
              let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(key), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(key), keyDown: false),
              prepare() else { return false }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.postToPid(pid)
        up.postToPid(pid)
        return true
    }
}
