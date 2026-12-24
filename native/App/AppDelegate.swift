import AppKit
import Combine
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, ObservableObject {
    let startTime = Date()
    nonisolated(unsafe) let objectWillChange = ObservableObjectPublisher()
    var section: SettingsSection = .general
    var notice = ""
    var settingsMonitor: Any?
    var snippetMonitor: Any?
    var lastSearch = ""
    var palette: PaletteView?
    lazy var actions = QuickActionController(app: self)
    var actionsEnabled: Bool { defaults.object(forKey: "actionsEnabled") as? Bool ?? true }
    var selectionCopyEnabled: Bool { defaults.object(forKey: "selectionCopyEnabled") as? Bool ?? true }
    var scanning = false
    var savingFrame: DispatchWorkItem?
    let database: DatabaseManager
    let defaults: SettingsStore
    let history: ClipboardHistory
    let screenshotHistory: ScreenshotHistory
    let iconCache = AppIconCache()
    init(root: URL) throws {
        let db = try DatabaseManager(root: root)
        database = db
        let settings = try SettingsStore(db)
        defaults = settings
        AppLanguage.current = AppLanguage(rawValue: settings.string(forKey: "language") ?? "") ?? .chinese
        func limit(_ key: String) -> Int {
            let value = settings.integer(forKey: key + "HistoryCapacityMB")
            return HistoryCapacity.isValid(value) ? value : HistoryCapacity.defaultMB
        }
        history = try ClipboardHistory(
            localPasteboard, storage: db, retentionDays: settings.integer(forKey: "retentionDays"),
            limitMB: limit("clipboard"))
        let days = settings.integer(forKey: "screenshotRetentionDays")
        screenshotHistory = try ScreenshotHistory(
            database: db, retentionDays: ClipboardHistory.retentionChoices.contains(days) ? days : 7,
            limitMB: limit("screenshots"))
        super.init()
        history.onArchivePrune = { [weak self] in self?.refreshViews() }
        history.onImageIndexChange = { [weak self] in self?.palette?.historyChanged() }
    }

    var finderInbox: DispatchSourceFileSystemObject?
    let testing = CommandLine.arguments.contains("--ui-test")
    let localPasteboard = CommandLine.arguments.contains("--ui-test") ? NSPasteboard.withUniqueName() : .general
    lazy var screenshotTools = ScreenshotTools(
        pasteboard: localPasteboard, history: screenshotHistory, defaults: defaults,
        historyStep: { [weak self] event in
            guard let self else { return nil }
            let candidates: [ScreenshotCommand] = [.previous, .next]
            return candidates.first { self.bindings[$0.rawValue]?.matches(event) == true }?.historyStep
        },
        filenamePattern: { [weak self] in
            self?.screenshotFilenamePattern ?? ScreenshotFilename.defaultPattern
        },
        onCopy: { [weak self] in
            self?.sampleClipboard()
        })
    var idleCleanup: DispatchWorkItem?
    private var memoryPressure: DispatchSourceMemoryPressure?
    var settingsVisible = false
    enum Theme: String {
        case system, light, dark

        var appearance: NSAppearance? {
            switch self {
            case .system: return nil
            case .light: return NSAppearance(named: .aqua)
            case .dark: return NSAppearance(named: .darkAqua)
            }
        }
    }

    var theme: Theme { Theme(rawValue: defaults.string(forKey: "theme") ?? "") ?? .system }
    var loginStatus: String {
        guard !testing else { return "off" }
        switch SMAppService.mainApp.status {
        case .enabled: return "on"
        case .requiresApproval: return "approval"
        case .notRegistered: return "off"
        case .notFound: return "unavailable"
        @unknown default: return "unavailable"
        }
    }

    var pendingShortcutApp: String?
    var shortcutCapture: String?
    var suspendedMenuKeys: [(item: NSMenuItem, key: String)] = []
    var launcherEnabled: Bool { defaults.object(forKey: "launcherEnabled") as? Bool ?? true }
    var appsEnabled: Bool { defaults.object(forKey: "appsEnabled") as? Bool ?? true }
    var hotkeys: Hotkeys?
    var bindings = [String: Shortcut]()
    var apps = [InstalledApp]()
    var opening = Set<String>()
    var status: NSStatusItem!
    lazy var menuBar = MenuBarController(app: self)
    var window: NSWindow?
    var poller: Timer?
    var expirationTimer: Timer?
    var localClickMonitor: Any?
    var globalClickMonitor: Any?
    var clipboardWindow: NSWindow?
    var settingsFrameKey: String { interfaceSize.frameKey("settingsWindowFrame") }
    var paletteFrameKey: String { interfaceSize.frameKey("clipboardWindowFrame") }
    var clipboardOpening = false
    var screenshotEnabled: Bool { defaults.object(forKey: "screenshotEnabled") as? Bool ?? true }
    var screenshotRetentionDays: Int {
        let days = defaults.integer(forKey: "screenshotRetentionDays")
        return ClipboardHistory.retentionChoices.contains(days) ? days : 7
    }
    var screenshotFilenamePattern: String {
        defaults.string(forKey: "screenshotFilenamePattern").flatMap(ScreenshotFilename.pattern)
            ?? ScreenshotFilename.defaultPattern
    }
    let calculatorFeatures: Set<String> = ["arithmetic", "units"]
    let calculatorBasisDefaults: [String: Double] = [
        "rem": 16, "em": 16, "viewportWidth": 1440, "viewportHeight": 900,
    ]
    var calculatorBases: [String: Double] {
        var bases = calculatorBasisDefaults
        for key in calculatorBasisDefaults.keys {
            let value = defaults.double(forKey: "calculatorBasis." + key)
            if value.isFinite, value > 0 { bases[key] = value }
        }
        return bases
    }
    var disabledCalculatorFeatures: Set<String> {
        Set(defaults.stringArray(forKey: "disabledCalculatorFeatures") ?? [])
    }

    var lastExternal: NSRunningApplication?
    var previousForeground: NSRunningApplication?
    var clipboardTarget: NSRunningApplication?
    var pastePending = false
    var uninstalling = false
    var fixture: InstalledApp?
    var testFixtureProcess: NSRunningApplication?
    var lastRefresh = Date.distantPast

    func refreshViews() {
        objectWillChange.send()
        if clipboardWindow?.isVisible == true { palette?.historyChanged() }
    }

    @objc func storageFailed() {
        notice = L("部分数据未能写入，请检查磁盘空间与目录权限。")
        status?.button?.toolTip = notice
        refreshViews()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        pressure.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.releaseDismissedPalette()
                self.history.releasePreviewCaches()
                self.iconCache.removeAllObjects()
            }
        }
        memoryPressure = pressure
        pressure.resume()
        NotificationCenter.default.addObserver(
            self, selector: #selector(storageFailed), name: .storageFailure, object: nil)
        if testing {
            if let path = CommandLine.arguments.last, path.hasSuffix(".app") {
                let url = URL(fileURLWithPath: path)
                if let id = Bundle(url: url)?.bundleIdentifier {
                    fixture = InstalledApp(id: id, title: "测试窗口", filename: "ToggleTarget", url: url)
                }
            }
        }
        hotkeys = Hotkeys()
        if let data = defaults.data(forKey: "bindings"),
            let saved = try? JSONDecoder().decode([String: Shortcut].self, from: data)
        {
            // Older v1.1 builds saved status-item bindings alongside application shortcuts.
            bindings = saved.filter { !MenuBarController.retiredCommand($0.key) }
            if bindings.count != saved.count { save() }
        }
        if !testing, bindings["#launcher"] == nil, !defaults.bool(forKey: "launcherShortcutCleared"),
            let shortcut = Shortcut(["code": "Space", "command": true]), !bindings.values.contains(shortcut)
        {
            bindings["#launcher"] = shortcut
        }
        if !testing {
            if bindings["#actions"] == nil, !defaults.bool(forKey: "shortcutCleared.#actions"),
               let shortcut = Shortcut(["code": "KeyK", "control": true, "option": true]),
               !bindings.values.contains(shortcut) {
                bindings["#actions"] = shortcut
            }
            for command in ScreenshotCommand.allCases {
                let target = command.rawValue
                let global = command.historyStep == nil
                if bindings[target] == nil, !defaults.bool(forKey: "shortcutCleared." + target),
                    let shortcut = Shortcut(
                        ["code": command.defaultKey, "control": global, "option": global],
                        allowUnmodified: !global),
                    !bindings.values.contains(shortcut)
                {
                    bindings[target] = shortcut
                }
            }
        }
        for (target, shortcut) in bindings where known(target) {
            _ = register(target, shortcut)
        }
        refreshApps()
        previousForeground = NSWorkspace.shared.frontmostApplication
        lastExternal = externalForeground()
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(frontmostChanged(_:)),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
        buildMainMenu()
        buildMenu()
        configureExpansion()
        if defaults.bool(forKey: "recording") { record(true) }
        screenshotHistory.prune()
        history.onExpirationChange = { [weak self] in self?.scheduleExpiration() }
        screenshotHistory.onExpirationChange = { [weak self] in self?.scheduleExpiration() }
        scheduleExpiration()
        if !testing {
            do {
                // Project just the menu into the extension's sandbox. It has no access to the database.
                try FinderActions.publish(try finderOptions())
                finderInbox = FinderActions.observeRequests()
            } catch {
                notice = L("右键工具初始化失败。") + error.localizedDescription
            }
        }
        if testing { runUITests() }
        else if CommandLine.arguments.contains("--check-menu-movement") {
            Task { @MainActor in
                let report = AppStorage.applicationSupport.appendingPathComponent("menu-move-diagnostic.txt")
                if CommandLine.arguments.contains("--check-menu-peer") {
                    await menuBar.withTemporaryShelf { session in
                        await MenuBarDiagnostic.checkPeer(controller: session, report: report)
                    }
                } else {
                    await MenuBarDiagnostic.check(report: report)
                }
                menuBar.finishMovementCheck()
                if CommandLine.arguments.contains("--show-menu-settings") { show("menuSettings") }
            }
        }
        else if CommandLine.arguments.contains("--show-menu-settings") { show("menuSettings") }
        else if CommandLine.arguments.contains("--show-settings") { show("settings") }
    }

    private func scheduleExpiration() {
        guard let due = [history.nextExpiration, screenshotHistory.nextExpiration].compactMap({ $0 }).min() else {
            expirationTimer?.invalidate()
            expirationTimer = nil
            return
        }
        // Batch nearby expirations to the same minute without a periodic timer when idle.
        let fire = Date(timeIntervalSince1970: ceil(due.timeIntervalSince1970 / 60) * 60)
        if expirationTimer?.fireDate == fire, expirationTimer?.isValid == true { return }
        expirationTimer?.invalidate()
        let timer = Timer(fire: fire, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.expirationTimer = nil
                self.screenshotHistory.prune()
                if self.history.prune() { self.refreshViews() }
                self.scheduleExpiration()
            }
        }
        timer.tolerance = 10
        expirationTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func finderOptions() throws -> FinderOptions {
        guard let data = defaults.data(forKey: "finderOptions") else { return FinderOptions() }
        return try PropertyListDecoder().decode(FinderOptions.self, from: data)
    }

    func saveFinderOptions(_ options: FinderOptions) throws {
        let data = try PropertyListEncoder().encode(options)
        if !testing {
            try FinderActions.publish(options)
            if finderInbox == nil { finderInbox = FinderActions.observeRequests() }
        }
        defaults.set(data, forKey: "finderOptions")
    }

    func scheduleIdleCleanup() {
        guard idleCleanup == nil else { return }
        let cleanup = DispatchWorkItem { [weak self] in
            self?.releaseDismissedPalette()
        }
        idleCleanup = cleanup
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: cleanup)
    }

    private func releaseDismissedPalette() {
        // Only a user dismissal schedules cleanup. Pasting and screen capture can also hide a panel temporarily.
        guard idleCleanup != nil, !clipboardOpening, clipboardWindow?.isVisible != true else { return }
        idleCleanup?.cancel()
        idleCleanup = nil
        clipboardWindow?.contentView = nil
        clipboardWindow = nil
        palette = nil
        history.releasePreviewCaches()
        if !settingsVisible { iconCache.removeAllObjects() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        menuBar.stop(terminating: true)
        actions.dismiss()
        if let snippetMonitor { NSEvent.removeMonitor(snippetMonitor) }
        screenshotTools.disable()
        expirationTimer?.invalidate()
        memoryPressure?.cancel()
        idleCleanup?.cancel()
        removeClipboardClickMonitors()
        history.flush()
        screenshotHistory.flush()
        database.flush()
        database.close()
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        screenshotTools.cancel()
        menuBar.screenChanged()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if section == .menuBar { menuBar.refreshIfNeeded() }
        objectWillChange.send()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show("settings")
        return true
    }

}
@main struct Qilan {
    static func main() {
        let app = NSApplication.shared
        if CommandLine.arguments.contains("--menu-probe-child") {
            MenuBarDiagnostic.runPeer(app)
            return
        }
        let testing = CommandLine.arguments.contains("--ui-test")
        let root =
            testing
            ? FileManager.default.temporaryDirectory.appendingPathComponent("qilan-test-" + UUID().uuidString)
            : AppStorage.applicationSupport
        do {
            let delegate = try AppDelegate(root: root)
            app.delegate = delegate
            app.setActivationPolicy(.accessory)
            withExtendedLifetime(delegate) { app.run() }
        } catch {
            if testing {
                NSLog("FAIL: %@", error.localizedDescription)
                exit(1)
            }
            let alert = NSAlert(error: error)
            alert.messageText = L("无法打开启览")
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }
}
