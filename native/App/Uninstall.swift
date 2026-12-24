import AppKit

extension AppDelegate {
    func confirmUninstall(from window: NSWindow, reply: @escaping (Any?, String?) -> Void) {
        guard !testing, !uninstalling, window.attachedSheet == nil else {
            reply(nil, L("当前无法卸载启览。"))
            return
        }
        confirmDestructiveAction(
            in: window, title: L("卸载启览？"),
            detail: L("当前应用、设置、剪贴板历史、截图历史、缓存和临时文件将移到废纸篓。"),
            button: L("卸载")
        ) { [weak self] confirmed in
            guard confirmed else {
                reply(false, nil)
                return
            }
            guard let self else {
                reply(nil, L("启览已关闭。"))
                return
            }
            if let error = self.uninstall() {
                reply(nil, error)
            } else {
                reply(true, nil)
                NSApp.terminate(nil)
            }
        }
    }

    func confirmDestructiveAction(
        in window: NSWindow, title: String, detail: String, button: String,
        completion: @escaping (Bool) -> Void
    ) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = detail
        let confirm = alert.addButton(withTitle: button)
        confirm.hasDestructiveAction = true
        confirm.keyEquivalent = ""
        let cancel = alert.addButton(withTitle: L("取消"))
        cancel.keyEquivalent = "\r"
        alert.window.defaultButtonCell = cancel.cell as? NSButtonCell
        alert.beginSheetModal(for: window) { completion($0 == .alertFirstButtonReturn) }
    }

    func uninstall() -> String? {
        let bundle = Bundle.main.bundleURL.standardizedFileURL
        guard Bundle.main.bundleIdentifier == AppStorage.identifier, bundle.pathExtension == "app",
            !bundle.pathComponents.contains("AppTranslocation"),
            (try? bundle.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) != true
        else {
            return L("请将启览移动到可写入的文件夹，从那里打开后再卸载。")
        }
        let current = ProcessInfo.processInfo.processIdentifier
        guard
            !NSRunningApplication.runningApplications(withBundleIdentifier: AppStorage.identifier).contains(where: {
                $0.processIdentifier != current && !$0.isTerminated
            })
        else { return L("请先退出正在运行的其他启览副本，再卸载。") }

        let loginRegistered = loginStatus == "on" || loginStatus == "approval"
        if loginRegistered, let error = setLoginItem(false) { return error }
        uninstalling = true
        let wasRecording = history.recording
        history.setRecording(false)
        screenshotTools.disable()
        AppStorage.setTemporaryWrites(false)
        history.flush()
        screenshotHistory.flush()
        finderInbox?.cancel()
        database.close()
        if let error = AppStorage.trashApplicationAndData(at: bundle) {
            do { try database.reopen() } catch { return L("无法恢复数据连接，请重新启动应用。") }
            finderInbox = FinderActions.observeRequests()
            AppStorage.setTemporaryWrites(true)
            history.setRecording(wasRecording)
            uninstalling = false
            if loginRegistered, let restoreError = setLoginItem(true) { return error + " " + restoreError }
            return error
        }
        UserDefaults.standard.removePersistentDomain(forName: AppStorage.identifier)
        CFPreferencesAppSynchronize(AppStorage.identifier as CFString)
        return nil
    }

    func clearStoredHistory(_ kind: String, reply: @escaping (Any?, String?) -> Void) {
        let done: (String?) -> Void = { [weak self] error in
            guard let self else {
                reply(nil, L("启览已关闭。"))
                return
            }
            self.refreshViews()
            if error != nil { reply(nil, L("清除未完成。请检查存储目录的权限后重试。")) } else { reply(true, nil) }
        }
        switch kind {
        case "clipboard": history.clear(completion: done)
        case "screenshots": screenshotHistory.clear(completion: done)
        default: reply(nil, L("未知的历史类型。"))
        }
    }

}
