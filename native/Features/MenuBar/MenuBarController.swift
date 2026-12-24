import AppKit
import Combine

@MainActor
final class MenuBarController: NSObject {
    unowned let app: AppDelegate
    var enabled: Bool { !app.testing && (app.defaults.object(forKey: "menuEnabled") as? Bool ?? true) }
    var canFold: Bool { ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27 }
    private(set) var items = [MenuBarEntry]()
    var foldedItems: [MenuBarEntry] { items.filter(\.folded) }
    var panelItems: [MenuBarEntry] { items.filter { $0.zone == .folded } }
    private(set) var scanning = false
    private(set) var movingID: String?
    private(set) var message = ""
    private var draft: MenuBarLayout?
    private var editedIDs = Set<String>()
    private var draftCompatibility: Set<String>?
    private var placement: NewIconPlacement
    private var draftPlacement: NewIconPlacement?
    private var registeredCurrentIcons: Bool
    var newIconPlacement: NewIconPlacement { draftPlacement ?? placement }
    private struct Edit {
        let layout: MenuBarLayout?
        let ids: Set<String>
        let compatibility: Set<String>?
        let placement: NewIconPlacement?
    }
    private var undoStack = [Edit]()
    private var previous: MenuBarProfile?
    private var beforeSave: MenuBarProfile?
    private(set) var failedIDs = Set<String>()
    var canUndo: Bool { !undoStack.isEmpty && !savingDraft }
    var canRestore: Bool {
        guard let previous, !savingDraft, movingID == nil, activatingID == nil, !items.isEmpty else { return false }
        return previous.placement != newIconPlacement || previous.compatibility != (draftCompatibility ?? compatibility) ||
            MenuBarLayout(items: previous.layout.preview(in: items)) != MenuBarLayout(items: editingItems)
    }
    private(set) var savingDraft = false
    var editingItems: [MenuBarEntry] { draft?.preview(in: items) ?? items }
    var editorRows: [MenuBarEntry] {
        let position = newIconPlacement
        let live = editingItems
        let row = live.filter { $0.zone == position.zone }.map(\.id)
        var slot = position.index(in: row)
        if let after = position.after, !row.contains(after) {
            // Keep the same gap when its left neighbor has quit.
            let saved = layout.row(position.zone)
            slot = saved.prefix(position.index(in: saved)).filter(row.contains).count
        }
        let owner = MenuBarEntry.Owner(pid: 0, bundle: "", name: "", url: nil)
        let marker = MenuBarEntry(id: MenuBarEntry.newItemID, owner: owner, title: L("新图标"),
                                  single: false, symbol: "plus.circle.dashed")
        return MenuBarDestination(zone: position.zone, index: slot).applying(marker, to: live)
    }
    var hasDraft: Bool { draft != nil }
    var canSave: Bool { hasDraft && active && movingID == nil && activatingID == nil && !savingDraft }

    private var divider: NSStatusItem?
    private(set) var shelf: NSStatusItem?
    private struct Move {
        let entry: MenuBarEntry
        let from: MenuBarDestination
        let to: MenuBarDestination
        let neighbor: MenuBarEntry?
        let before: Bool
    }
    private var pendingMoves = [Move]()
    private var layout: MenuBarLayout
    private var awaitingLayout = Set<String>()
    private var restoringLayout = false
    private var restoredMoves = Set<String>()
    private var failedRestores = Set<String>()
    private var repairedShelf = false
    private(set) var activatingID: String?
    private var panelVersion = 0
    private var activationPanel: Int?
    private var nextPress: (() -> Void)?
    private var shelfMonitor: Any?
    private var lastShelfPress: TimeInterval = -1
    var deliveringToPanel: Bool { activationPanel == panelVersion }
    private var compatibility: Set<String>
    private var status: NSStatusItem { app.status }
    private var active = false
    private var checkingMovement = CommandLine.arguments.contains("--check-menu-movement")
    private var probePlacement = [String]()
    private var revision = 0
    private var lastScan = Date.distantPast
    private var lastMarkerEdge: CGFloat?
    private var committed = [String: Bool]()
    private var refreshTask: DispatchWorkItem?
    private var launchFollowup: Task<Void, Never>?
    private var launchingBundles = Set<String>()
    private var previewsTask: Task<Void, Never>?
    private var previewDates = [MenuBarPreviews.Key: Date]()
    let settingsIcons = MenuBarIconSession()
    var preparingSettingsIcons: Bool { active && (!editing || settingsIcons.preparing) }
    private var editing = false
    private var nextScan = false
    private var dragMonitor: Any?
    private lazy var panel = MenuBarPanel(controller: self)
    private static let markerWidth: CGFloat = 1
    private var collapsed: Bool { (divider?.length ?? 0) > Self.markerWidth }

    init(app: AppDelegate) {
        self.app = app
        let saved = app.defaults.dictionary(forKey: "menuLayouts") as? [String: [String: [String]]]
        let current = MenuBarProfile(saved?["current"])
        placement = current?.placement ?? .init()
        registeredCurrentIcons = saved?["current"]?["newZone"] != nil && current != nil
        previous = MenuBarProfile(saved?["previous"])
        compatibility = current?.compatibility ?? []
        layout = current?.layout ?? MenuBarLayout(
            folded: app.defaults.stringArray(forKey: "menuFoldedOrder") ?? [],
            shown: app.defaults.stringArray(forKey: "menuShownOrder")
                ?? app.defaults.stringArray(forKey: "menuInactiveIDs") ?? [],
            hidden: Set(app.defaults.stringArray(forKey: "menuAlwaysHiddenIDs") ?? []))
        super.init()
    }

    private var hasSavedOrder: Bool {
        app.defaults.object(forKey: "menuLayouts") != nil || app.defaults.stringArray(forKey: "menuShownOrder") != nil
    }

    static func retiredCommand(_ id: String) -> Bool {
        ["#menuToggle", "#menuSettings", "#menuShelf"].contains(id) || id.hasPrefix("#menuItem.")
    }

    func setEnabled(_ value: Bool) {
        guard enabled != value, !savingDraft else { return }
        if !value, active, movingID == nil, !items.isEmpty, !checkingMovement {
            saveLayout()
        }
        if value { awaitingLayout = Set(layout.ids) }
        app.defaults.set(value, forKey: "menuEnabled")
        configure()
    }

    // Reconstruct an inert preview after relaunch without starting discovery,
    // capturing images, or creating status items when the feature is off.
    private func restoreDisabledPreview() {
        guard items.isEmpty, canFold, !enabled else { return }
        let folded = Set(layout.folded)
        var ids = layout.ids
        if !ids.contains(MenuBarEntry.starID) { ids.append(MenuBarEntry.starID) }
        if !ids.contains(MenuBarEntry.shelfID) { ids.append(MenuBarEntry.shelfID) }
        var seen = Set<String>()
        items = ids.compactMap { id in
            guard seen.insert(id).inserted else { return nil }
            let star = id == MenuBarEntry.starID, dots = id == MenuBarEntry.shelfID
            let bundle = star || dots ? AppStorage.identifier : String(id.prefix { $0 != "/" })
            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle)
            let systemExtra = MenuBarIndex.systemExtra(id)
            let name = star ? L("启览") : dots ? L("折叠入口") :
                (systemExtra?.title ?? url?.deletingPathExtension().lastPathComponent ?? bundle)
            let owner = MenuBarEntry.Owner(pid: 0, bundle: bundle, name: name, url: url)
            return MenuBarEntry(id: id, owner: owner, title: name, single: false, symbol: dots ? "ellipsis" : systemExtra?.symbol,
                                folded: !dots && folded.contains(id), preview: star ? status.button?.image : nil,
                                alwaysHidden: layout.hidden.contains(id))
        }
    }

    func configure() {
        guard enabled else { stop(); return }
        shelf?.button?.toolTip = L("点按查看折叠区")
        closePanel()
        if active { return }
        active = true
        // New builds persist both rows. The old inactive preview is imported
        // only on an explicit re-enable, never over an active native layout.
        if hasSavedOrder { awaitingLayout = Set(layout.ids) }
        if canFold {
            // Seed only the first position for the new, independent ellipsis.
            // Existing autosaved positions (including the group boundary) win.
            let defaults = UserDefaults.standard
            let position = defaults.double(forKey: "NSStatusItem Preferred Position KeenBarMain")
            if position > 1 {
                defaults.register(defaults: ["NSStatusItem Preferred Position KeenBarShelf": position - 1])
            }
            let dots = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            dots.autosaveName = MenuBarEntry.shelfID
            dots.button?.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: L("折叠区"))
            dots.button?.toolTip = L("点按查看折叠区")
            dots.button?.target = self
            dots.button?.action = #selector(clicked)
            dots.button?.sendAction(on: [.leftMouseDown, .rightMouseUp])
            shelf = dots
            let separator = NSStatusBar.system.statusItem(withLength: Self.markerWidth)
            separator.autosaveName = "KeenBarDivider"
            separator.button?.title = ""
            separator.button?.isEnabled = false
            separator.button?.setAccessibilityElement(false)
            divider = separator
        }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.didWakeNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            center.addObserver(self, selector: #selector(environmentChanged), name: name, object: nil)
        }
        dragMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
            if event.modifierFlags.contains(.command), !MenuBarMover.isManaged(event),
               self?.movingID == nil, self?.activatingID == nil {
                self?.committed.removeAll()
                self?.scheduleRefresh()
            }
        }
        if !checkingMovement, !items.isEmpty, app.accessibility() {
            // AppKit restores the two autosaved status windows on the next
            // run loop. Reuse known windows instead of waiting for every AX
            // owner to respond just to collapse an unchanged layout.
            let generation = revision
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.055) { [weak self] in
                guard let self, self.active, self.revision == generation,
                      self.movingID == nil, self.activatingID == nil else { return }
                self.resumeKnownLayout()
            }
        }
        scheduleRefresh(after: editing ? 0.12 : 0.35)
    }

    private func resumeKnownLayout() {
        guard app.accessibility(), let marker = StatusWindow.number(divider),
              let dots = StatusWindow.number(shelf), let star = StatusWindow.number(status) else { return }
        let windows = StatusWindow.snapshot()
        guard let edge = windows.first(where: { $0.id == marker && $0.visible }),
              windows.contains(where: { $0.id == dots && $0.visible && $0.frame.minX >= edge.frame.maxX - 1 }),
              let main = windows.first(where: { $0.id == star && $0.pid == getpid() }) else { return }
        let others = items.filter { !$0.isStar && !$0.isShelf }
        var known = Set<CGWindowID>([main.id])
        for item in others {
            // Unresolved visible extras need not delay an otherwise known
            // hidden group. A full scan follows this fast path.
            if !item.folded && item.windowID == nil { continue }
            guard item.owner.pid > 0, let id = item.windowID,
                  windows.contains(where: { $0.id == id && $0.pid == item.owner.pid }),
                  NSRunningApplication(processIdentifier: item.owner.pid)?.bundleIdentifier == item.owner.bundle
            else { return }
            known.insert(id)
        }
        guard !windows.contains(where: {
            $0.visible && $0.frame.midX < edge.frame.minX && abs($0.frame.midY - edge.frame.midY) < 5 &&
                !known.contains($0.id)
        }) else { return }
        if !items.contains(where: { $0.owner.pid == 0 }) {
            updateItems(others, owners: others.map(\.owner))
        }
    }

    // Keep the probe's pending moves, layout, and lifetime independent of
    // the user's menu-bar toggle and their saved status items.
    func withTemporaryShelf(_ run: (MenuBarController) async -> Void) async {
        guard checkingMovement, CommandLine.arguments.contains("--check-menu-peer"), canFold else { return }
        let session = MenuBarController(app: app)
        let dots = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        dots.button?.title = "···"
        dots.button?.target = session
        dots.button?.action = #selector(clicked)
        dots.button?.sendAction(on: [.leftMouseDown, .rightMouseUp])
        session.active = true
        session.shelf = dots
        defer { session.stop() }
        await run(session)
    }

    func exercisePeer(_ entry: MenuBarEntry, marker: NSStatusItem, note: (String) -> Void) async {
        guard checkingMovement, active, items.isEmpty, entry.owner.bundle == AppStorage.identifier,
              entry.owner.pid != getpid(), let button = shelf?.button, let id = entry.windowID else {
            note("not available active=\(active), empty=\(items.isEmpty), shelf=\(shelf?.button != nil)")
            return
        }
        let saved = divider
        divider = marker
        items = [entry]
        defer {
            closePanel()
            divider = saved
            marker.length = Self.markerWidth
            items.removeAll()
            pendingMoves.removeAll()
            committed.removeAll()
            lastMarkerEdge = nil
            message = ""
        }
        func visible() -> Bool? {
            StatusWindow.snapshot(owner: entry.owner.pid).first { $0.id == id }?.visible
        }
        func settle() async {
            for _ in 0..<140 {
                try? await Task.sleep(for: .milliseconds(45))
                if movingID == nil && activatingID == nil { break }
            }
            try? await Task.sleep(for: .milliseconds(160))
        }
        var prior = CGEvent(source: nil)?.location
        var started = ProcessInfo.processInfo.systemUptime
        func pointer() -> String {
            guard let initial = prior, let current = CGEvent(source: nil)?.location else { return "unknown" }
            let motion = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .mouseMoved)
            prior = current
            let elapsed = ProcessInfo.processInfo.systemUptime - started
            started = ProcessInfo.processInfo.systemUptime
            if hypot(current.x - initial.x, current.y - initial.y) <= 2 { return "unchanged" }
            return "delta=\(Int(current.x - initial.x)),\(Int(current.y - initial.y)), motion=\(motion < elapsed)"
        }
        func traceMove(_ item: String, fold: Bool) async {
            let trace = MenuBarDiagnostic.samplePointer()
            move(item, fold: fold)
            await settle()
            trace.cancel()
            let peak = await trace.value
            note("transfer fold=\(fold) peak=\(peak) session=\(MenuBarMover.usesSession(for: id))")
        }
        await traceMove(entry.id, fold: true)
        note("fold hidden=\(visible() == false) pointer=\(pointer())")
        panel.show(below: button)
        try? await Task.sleep(for: .milliseconds(180))
        let renders = panel.renderCount
        for side in [CGMouseButton.left, .right] {
            let hit = panel.pressTemporaryItem(side)
            await settle()
            note("silent side=\(side.rawValue) hit=\(hit) retained=\(panel.isVisible) unchanged=\(renders == panel.renderCount)")
        }
        closePanel()
        let clicks: [(String, CGMouseButton, NSEvent.ModifierFlags)] = [
            ("left", .left, []), ("right", .right, []), ("control", .left, .control), ("option", .left, .option),
            ("attached", .left, []), ("attachedRight", .right, []), ("compatibility", .left, [])
        ]
        for (name, mouse, modifiers) in clicks {
            guard visible() == false, MenuBarMover.canInteract, active else { return }
            compatibility = name == "compatibility" ? [entry.id] : []
            let initialFrame = StatusWindow.read(id, owner: entry.owner.pid)?.frame
            panel.show(below: button)
            try? await Task.sleep(for: .milliseconds(200))
            let trace = MenuBarDiagnostic.samplePointer()
            let pressedAt = DispatchTime.now().uptimeNanoseconds / 1_000_000
            let hit = panel.pressTemporaryItem(mouse, modifiers: modifiers)
            let dispatched = activatingID == entry.id
            // Request another strip before the peer finishes tracking.
            let checkReopen = name != "control"
            var firstMenu = false
            var reopenedCount: Int?
            if checkReopen {
                for _ in 0..<50 {
                    try? await Task.sleep(for: .milliseconds(12))
                    if !panel.isVisible || activatingID == nil { break }
                }
                firstMenu = hit && dispatched && !panel.isVisible
                if firstMenu {
                    try? await Task.sleep(for: .milliseconds(60))
                    if let live = StatusWindow.read(id, owner: entry.owner.pid), let dots = statusFrame(shelf) {
                        note("stationary=\(!live.visible && live.frame == initialFrame) left of ellipsis=\(live.visible && live.frame.maxX <= dots.minX + 1)")
                    }
                    let wasBusy = activatingID != nil
                    let point = button.convert(CGPoint(x: button.bounds.midX - 5, y: button.bounds.midY), to: nil)
                    let requested = ProcessInfo.processInfo.systemUptime
                    if let host = button.window, let press = NSEvent.mouseEvent(with: .leftMouseDown,
                        location: point,
                        modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: host.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                        shelfPressed(press, button: button)
                    }
                    reopenedCount = panel.renderCount
                    note("during activation=\(wasBusy) queued=\(panel.isWaiting) visible=\(panel.isVisible)")
                    var firstOffscreen: Int?
                    var firstHidden: Int?
                    let boundaryID = StatusWindow.number(marker)
                    for _ in 0..<160 {
                        if let boundaryID {
                            let windows = StatusWindow.snapshot(ids: [id, boundaryID])
                            if let live = windows.first(where: { $0.id == id }),
                               let edge = windows.first(where: { $0.id == boundaryID }) {
                                let elapsed = Int((ProcessInfo.processInfo.systemUptime - requested) * 1000)
                                if live.frame.maxX <= edge.frame.minX + 1, firstOffscreen == nil { firstOffscreen = elapsed }
                                if !live.visible && firstHidden == nil { firstHidden = elapsed }
                            }
                        }
                        if panel.isVisible || !panel.isWaiting { break }
                        try? await Task.sleep(for: .milliseconds(8))
                    }
                    let delay = Int((ProcessInfo.processInfo.systemUptime - requested) * 1000)
                    let center = button.window?.convertPoint(toScreen: point).x ?? -1
                    note("returnedBeforeDisplay=\(panel.isVisible && firstOffscreen != nil) delayMs=\(delay) offscreenMs=\(firstOffscreen ?? -1) hiddenMs=\(firstHidden ?? -1) centered=\(abs((panel.centerX ?? -10) - center) <= 1)")
                }
            }
            await settle()
            trace.cancel()
            let peak = await trace.value
            let didOpen = checkReopen ? firstMenu : hit && dispatched && !panel.isVisible
            if !probePlacement.isEmpty {
                note(probePlacement.joined(separator: " "))
                probePlacement.removeAll()
            }
            note("\(name) at=\(pressedAt) hit=\(hit) dispatched=\(dispatched) menu=\(didOpen) hidden=\(visible() == false) pointer=\(pointer()) peak=\(peak)")
            if checkReopen {
                try? await Task.sleep(for: .milliseconds(500))
                note("reopened=\(firstMenu && panel.isVisible) stable=\(reopenedCount == panel.renderCount)")
            }
            closePanel()
            guard activatingID == nil else { return }
        }
        await traceMove(entry.id, fold: false)
        note("show visible=\(visible() == true) pointer=\(pointer())")
        // Exercise the actual settings drop onto an already collapsed section.
        // The initial fold may only have needed to expand the separator.
        guard visible() == true else { return }
        await traceMove(entry.id, fold: true)
        note("drop hidden=\(visible() == false) pointer=\(pointer())")
        guard visible() == false else { return }
        await traceMove(entry.id, fold: false)
        guard visible() == true, let adjacent = StatusWindow.number(marker) else { return }
        // Reuse the old temporary divider as our local icon. Introduce a new
        // boundary only after the single-icon activation checks have finished.
        marker.length = 16
        marker.button?.title = "◇"
        marker.button?.isEnabled = true
        try? await Task.sleep(for: .milliseconds(250))
        let edge = NSStatusBar.system.statusItem(withLength: 1)
        edge.button?.isEnabled = false
        defer { NSStatusBar.system.removeStatusItem(edge) }
        try? await Task.sleep(for: .milliseconds(500))
        let local = StatusWindow.snapshot(owner: getpid())
        guard let mark = local.first(where: { $0.id == StatusWindow.number(edge) }),
              let other = local.first(where: { $0.id == adjacent }),
              let peer = StatusWindow.snapshot(owner: entry.owner.pid).first(where: { $0.id == id && $0.visible })
        else { note("temporary neighbor unavailable"); return }
        let gap = other.frame.minX - mark.frame.maxX
        let secondGap = peer.frame.minX - other.frame.maxX
        guard abs(gap) <= 2, abs(secondGap) <= 2 else {
            note("temporary neighbor not adjacent, gaps=\(gap),\(secondGap)")
            return
        }
        divider = edge
        let own = MenuBarEntry.Owner(pid: getpid(), bundle: AppStorage.identifier, name: "启览", url: nil)
        let neighbor = MenuBarEntry(id: "neighbor", owner: own, title: "◇", frame: other.frame,
                                    windowID: other.id, single: false, symbol: "diamond")
        items = [neighbor, entry]
        for slot in [0, 1] {
            guard visible() == true, movingID == nil else { return }
            move(entry.id, to: .init(folded: false, index: slot))
            await settle()
            guard let first = StatusWindow.snapshot(owner: entry.owner.pid).first(where: { $0.id == id }),
                  let second = StatusWindow.snapshot(owner: getpid()).first(where: { $0.id == adjacent }) else { return }
            let placed = first.visible && second.visible && (first.frame.midX < second.frame.midX) == (slot == 0)
            note("visible slot=\(slot) placed=\(placed) pointer=\(pointer())")
            guard placed else { return }
        }
        // Simulate a fresh scan after re-enabling. The peer is shown by
        // macOS, whereas our isolated saved layout puts it in the shelf.
        guard let dotsID = StatusWindow.number(shelf) else { return }
        let dots = MenuBarEntry(id: MenuBarEntry.shelfID, owner: own, title: "···",
                                frame: statusFrame(shelf), windowID: dotsID, single: false, symbol: "ellipsis")
        var savedLayout = MenuBarLayout(folded: [], shown: [])
        savedLayout.record(MenuBarDestination(folded: true, index: 0).applying(entry, to: items) + [dots])
        layout = MenuBarLayout(folded: savedLayout.folded, shown: savedLayout.shown)
        items.append(dots)
        // Drag only the temporary entrance, past the two disposable icons.
        for zone in [MenuBarZone.folded, .hidden] { stage(dots.id, to: .init(zone: zone, index: 0)) }
        note("entrance stays visible=\(!hasDraft)")
        for slot in [0, 1, 2] {
            stage(dots.id, to: .init(zone: .shown, index: slot))
            let expected = editingItems.compactMap(\.windowID)
            saveDraft()
            let onlyEntrance = pendingMoves.map(\.entry.id) == [dots.id]
            await settle()
            let actual = StatusWindow.snapshot(ids: expected)
                .filter { $0.visible && expected.contains($0.id) }
                .sorted { $0.frame.midX < $1.frame.midX }.map(\.id)
            let placed = expected.count == 3 && expected[slot] == dotsID && actual == expected
            note("entrance slot=\(slot) placed=\(placed) onlyEntrance=\(onlyEntrance) clean=\(!hasDraft) closed=\(!panel.isVisible) pointer=\(pointer())")
            guard placed, onlyEntrance, !hasDraft, !panel.isVisible else { return }
        }
        awaitingLayout = Set(layout.ids)
        restoreLayoutIfNeeded()
        await settle()
        note("restored hidden=\(visible() == false) folded=\(foldedItems.map(\.id) == [entry.id]) shown=\(items.filter { !$0.folded }.map(\.id) == [neighbor.id, dots.id])")
        guard visible() == false else { return }
        stage(entry.id, to: .init(folded: false, index: 0))
        let firstEdit = MenuBarLayout(items: editingItems)
        stage(entry.id, to: .init(zone: .hidden, index: 0))
        undoEdit()
        let firstRestored = firstEdit == MenuBarLayout(items: editingItems)
        undoEdit()
        note("undo=\(firstRestored && !hasDraft && !canUndo && visible() == false)")
        stage(entry.id, to: .init(folded: false, index: 0))
        cancelDraft()
        note("cancel unchanged=\(!hasDraft && movingID == nil && visible() == false)")
        for index in [0, 1, 0, 1] {
            stage(entry.id, to: .init(folded: false, index: index))
        }
        note("staged hidden=\(visible() == false) noMoves=\(movingID == nil && pendingMoves.isEmpty) preview=\(editingItems.map(\.id) == [neighbor.id, entry.id, dots.id])")
        saveDraft()
        note("queued=\(pendingMoves.count)")
        await settle()
        note("saved visible=\(visible() == true) clean=\(!hasDraft) pointer=\(pointer())")
        guard visible() == true, !hasDraft else { return }
        stage(entry.id, to: .init(folded: true, index: 0))
        saveDraft()
        await settle()
        note("saved hidden=\(visible() == false) clean=\(!hasDraft) pointer=\(pointer())")
        if hasDraft { note("observed=\(MenuBarLayout(items: items)) target=\(String(describing: draft))") }
        guard visible() == false, !hasDraft else { return }
        move(neighbor.id, fold: true)
        await settle()
        guard foldedItems.count == 2, visible() == false else { note("fold pair unavailable"); return }
        let savedProfile = MenuBarProfile(layout: MenuBarLayout(items: items), compatibility: [])
        stage(neighbor.id, to: .init(folded: true, index: 0))
        saveDraft()
        note("folded reordered=\(foldedItems.map(\.id) == [neighbor.id, entry.id]) pointer=\(pointer())")
        previous = savedProfile
        restorePrevious()
        note("restore preview=\(hasDraft && MenuBarLayout(items: editingItems) == savedProfile.layout && movingID == nil)")
        saveDraft()
        note("restore saved=\(!hasDraft && MenuBarLayout(items: items) == savedProfile.layout && !usesCompatibility(entry.id))")
        // Moving the editor-only placeholder must never move any live icon.
        let original = MenuBarLayout(items: items)
        let markerID = MenuBarEntry.newItemID
        let desired = NewIconPlacement(zone: .folded, after: entry.id)
        stageInEditor(markerID, to: .init(zone: .folded, index: 1))
        stageInEditor(markerID, to: .init(zone: .hidden, index: 0))
        undoEdit()
        let undoOK = newIconPlacement == desired && editorRows.filter({ $0.zone == .folded }).map(\.id) ==
            [entry.id, markerID, neighbor.id]
        saveDraft()
        let config = MenuBarProfile(layout: original, compatibility: [], placement: placement)
        let roundTrip = MenuBarProfile(config.snapshot) == config
        note("new position undo=\(undoOK) saved=\(placement == desired && !hasDraft) roundTrip=\(roundTrip) stationary=\(movingID == nil && pendingMoves.isEmpty && original == MenuBarLayout(items: items))")
    }

    func finishMovementCheck() {
        checkingMovement = false
        refresh()
    }

    func stop(terminating: Bool = false) {
        active = false
        launchFollowup?.cancel()
        launchFollowup = nil
        launchingBundles.removeAll()
        previewsTask?.cancel()
        previewsTask = nil
        settingsIcons.reset()
        pendingMoves.removeAll()
        restoredMoves.removeAll()
        failedRestores.removeAll()
        repairedShelf = false
        awaitingLayout.removeAll()
        activatingID = nil
        activationPanel = nil
        removeShelfMonitor()
        savingDraft = false
        revision += 1
        nextScan = false
        refreshTask?.cancel()
        closePanel()
        if let dragMonitor { NSEvent.removeMonitor(dragMonitor); self.dragMonitor = nil }
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        if terminating {
            divider?.length = Self.markerWidth
        } else {
            // Removing a status item can clear its autosaved position.
            // Preserve both slots before either one is removed so reenabling
            // normally needs just one width change and no simulated drags.
            let defaults = UserDefaults.standard
            let keys = ["NSStatusItem Preferred Position KeenBarShelf", "NSStatusItem Preferred Position KeenBarDivider"]
            let positions: [(String, Any)] = checkingMovement || divider == nil ? [] : keys.compactMap { key in
                defaults.object(forKey: key).map { (key, $0) }
            }
            if let divider { NSStatusBar.system.removeStatusItem(divider) }
            if let shelf { NSStatusBar.system.removeStatusItem(shelf) }
            divider = nil
            shelf = nil
            for (key, position) in positions { defaults.set(position, forKey: key) }
        }
        if terminating || checkingMovement { items.removeAll() }
        committed.removeAll()
        message = ""
        movingID = nil
        lastMarkerEdge = nil
        lastScan = .distantPast
    }

    @objc private func environmentChanged(_ notification: Notification) {
        if notification.name == NSWorkspace.didWakeNotification, hasSavedOrder {
            awaitingLayout.formUnion(layout.ids)
        }
        if notification.name == NSWorkspace.didLaunchApplicationNotification, active, !checkingMovement,
           hasSavedOrder,
           let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
           let bundle = app.bundleIdentifier, bundle != AppStorage.identifier {
            // A login item may not have created its button at didLaunch.
            // Coalesce a burst of launches, then stop looking after two
            // bounded retries. A resolved item is never moved twice.
            launchingBundles.insert(bundle)
            launchFollowup?.cancel()
            launchFollowup = Task { [weak self] in
                for delay in [2, 5] {
                    try? await Task.sleep(for: .seconds(delay))
                    guard let self, !Task.isCancelled, self.active else { return }
                    let resolved = Set(self.items.compactMap { $0.windowID == nil ? nil : $0.id })
                    self.launchingBundles = self.launchingBundles.filter { bundle in
                        let saved = self.layout.ids.filter { $0.hasPrefix(bundle + "/") }
                        return saved.isEmpty || saved.contains { !resolved.contains($0) }
                    }
                    if self.launchingBundles.isEmpty { return }
                    self.scheduleRefresh(after: 0.1)
                }
                self?.launchingBundles.removeAll()
            }
        }
        scheduleRefresh(after: 0.6)
    }

    func screenChanged() {
        guard active else { return }
        closePanel()
        lastMarkerEdge = nil
        scheduleRefresh(after: 0.6)
    }

    private func scheduleRefresh(after seconds: Double = 0.35) {
        guard active, !checkingMovement, !app.uninstalling else { return }
        refreshTask?.cancel()
        let task = DispatchWorkItem { [weak self] in self?.refresh() }
        refreshTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: task)
    }

    func setEditing(_ value: Bool) {
        editing = value
        settingsIcons.reset()
        if !value && !panel.isOpen { previewsTask?.cancel(); previewsTask = nil }
        guard value else { return }
        if !enabled {
            restoreDisabledPreview()
            app.objectWillChange.send()
            return
        }
        refreshIfNeeded()
        prepareSettingsIcons()
        app.objectWillChange.send()
    }

    private func prepareSettingsIcons() {
        loadPreviews()
        settingsIcons.begin(wait: needsFirstPreview(items)) { [weak self] in
            guard let self, self.editing else { return }
            self.settingsIcons.pin(self.items)
            self.app.objectWillChange.send()
        }
        if !settingsIcons.preparing { settingsIcons.pin(items) }
    }

    func needsFirstPreview(_ entries: [MenuBarEntry]) -> Bool {
        previewsTask != nil && entries.contains { item in
            guard item.preview == nil, let key = MenuBarPreviews.Key(item) else { return false }
            return previewDates[key] == nil
        }
    }

    func loadPreviews() {
        let settings = editing && app.section == .menuBar
        guard active, !checkingMovement, settings || panel.isOpen,
              !items.isEmpty, previewsTask == nil else { return }
        // Keep the last good rendering until a replacement actually arrives.
        // Do not request always-hidden windows just to open the shelf.
        let requested = Set(items.compactMap { item -> MenuBarPreviews.Key? in
            guard settings || item.zone == .folded, let key = MenuBarPreviews.Key(item) else { return nil }
            let age = Date().timeIntervalSince(previewDates[key] ?? .distantPast)
            return age > (item.preview == nil ? 15 : 120) ? key : nil
        })
        guard !requested.isEmpty, MenuBarMover.canInteract else { return }
        previewsTask = Task { [weak self] in
            // Fill the cache silently. Only present the row once, even if
            // an individual window finishes after the first-frame budget.
            await MenuBarPreviews.images(requested) { [weak self] key, icon in
                guard !Task.isCancelled, let self, self.active,
                      let index = self.items.firstIndex(where: { MenuBarPreviews.Key($0) == key }) else { return }
                let raw = icon.image
                let image = NSImage(cgImage: raw, size: NSSize(width: raw.width / 2, height: raw.height / 2))
                image.isTemplate = icon.template
                self.items[index].preview = image
            }
            guard !Task.isCancelled, let self, self.active else { return }
            self.previewsTask = nil
            let now = Date()
            for key in self.items.compactMap(MenuBarPreviews.Key.init) where requested.contains(key) {
                self.previewDates[key] = now
            }
            // Opening settings while the shelf is loading may add windows.
            // Finish that batch without restarting the first-show deadline.
            self.loadPreviews()
            if self.editing && !self.needsFirstPreview(self.items) && self.settingsIcons.pin(self.items) {
                self.app.objectWillChange.send()
            }
            self.panel.finishPreparingIcons()
        }
    }

    func reloadLayout() {
        previewsTask?.cancel()
        previewsTask = nil
        previewDates.removeAll()
        settingsIcons.reset()
        refresh()
    }

    func refreshIfNeeded() {
        guard active, !scanning else { return }
        if Date().timeIntervalSince(lastScan) > 15 || items.isEmpty || !app.accessibility() { refresh() }
    }

    func refresh() {
        guard active, !checkingMovement, !app.uninstalling else { return }
        guard !scanning, movingID == nil, activatingID == nil else { nextScan = true; return }
        refreshTask?.cancel()
        nextScan = false
        guard app.accessibility() else {
            // Never leave apps hidden behind a panel we can no longer populate.
            revealForLayout()
            items.removeAll()
            publish()
            return
        }
        let owners = MenuBarEntry.Owner.running()
        let generation = revision
        scanning = true
        if items.isEmpty { publish() }
        Task { [weak self] in
            let result = await MenuBarIndex.discover(owners)
            guard let self else { return }
            self.scanning = false
            guard self.active, !self.app.uninstalling else { return }
            if !self.app.accessibility() {
                self.revealForLayout()
                self.items.removeAll()
                self.publish()
                return
            }
            if generation == self.revision {
                self.lastScan = Date()
                self.updateItems(result, owners: owners)
            } else { self.nextScan = true }
            if self.nextScan { self.scheduleRefresh(after: 0.1) }
        }
    }

    private func updateItems(_ result: [MenuBarEntry], owners: [MenuBarEntry.Owner]) {
        let snapshot = StatusWindow.snapshot()
        let marker = snapshot.first { $0.id == StatusWindow.number(divider) }?.frame ?? markerFrame
        // Right-side status items can change width while the left group is hidden.
        if !collapsed || (marker?.width ?? 0) >= 1000 { lastMarkerEdge = marker?.maxX }
        let boundary = lastMarkerEdge ?? marker?.maxX
        let old = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        let own = MenuBarEntry.Owner(pid: getpid(), bundle: AppStorage.identifier, name: L("启览"), url: nil)
        var entries = result
        for (id, item, title) in [(MenuBarEntry.starID, status as NSStatusItem?, L("启览")),
                                  (MenuBarEntry.shelfID, shelf, L("折叠入口"))] {
            guard let item, let number = StatusWindow.number(item) else { continue }
            entries.append(MenuBarEntry(id: id, owner: own, title: title, frame: statusFrame(item),
                                        windowID: number, single: false, symbol: nil, preview: item.button?.image))
        }
        var fresh = entries.map { entry in
            var item = entry
            if item.owner.pid != getpid(), let known = old[item.id], known.owner.pid == item.owner.pid {
                if snapshot.contains(where: { $0.id == known.windowID && $0.pid == known.owner.pid }) {
                    item.windowID = known.windowID
                    item.preview = known.preview
                }
            }
            if let live = StatusWindow.match(item, in: snapshot) {
                if item.windowID != live.id { item.preview = nil }
                item.windowID = live.id
                item.frame = live.frame
            } else {
                item.windowID = nil
            }
            if item.isShelf {
                item.folded = false
            } else if item.windowID == nil, let saved = committed[item.id] {
                item.folded = saved
            } else if let boundary, let frame = item.frame {
                item.folded = frame.midX < boundary
            } else {
                item.folded = committed[item.id] ?? old[entry.id]?.folded ?? false
            }
            return item
        }
        if collapsed {
            // Some apps omit off-screen items from their accessibility trees.
            let found = Set(fresh.map(\.id))
            let running = Set(owners.map(\.pid))
            fresh += items.filter { item in
                item.folded && !found.contains(item.id) && running.contains(item.owner.pid) &&
                    snapshot.contains { $0.pid == item.owner.pid && $0.id == item.windowID }
            }
        }
        let canRegister = canFold && !checkingMovement && boundary != nil &&
            fresh.contains { $0.isShelf && $0.windowID != nil }
        if registeredCurrentIcons && canRegister {
            let incoming = layout.register(layout.ordered(fresh), at: placement)
            if !incoming.isEmpty {
                awaitingLayout.formUnion(incoming)
                persistLayout()
            }
        }
        if hasSavedOrder {
            let returned = layout.returningIDs(from: old, to: fresh)
            awaitingLayout.formUnion(returned)
            failedRestores.subtract(returned)
        }
        let firstScan = items.isEmpty
        items = layout.ordered(fresh)
        let currentKeys = Set(items.compactMap(MenuBarPreviews.Key.init))
        previewDates = previewDates.filter { currentKeys.contains($0.key) }
        let currentIDs = Set(items.map(\.id))
        committed = committed.filter { currentIDs.contains($0.key) }
        restoreLayoutIfNeeded()
        if movingID == nil { applyLayout() }
        if canRegister && !registeredCurrentIcons && movingID == nil {
            // On upgrade, first remember the current arrangement exactly.
            // Future discoveries use the saved new-icon position.
            saveLayout()
        }
        if firstScan && editing { prepareSettingsIcons() } else { loadPreviews() }
        publish()
    }

    private func restoreLayoutIfNeeded() {
        guard !awaitingLayout.isEmpty, let edge = markerFrame, let dots = statusFrame(shelf),
              items.contains(where: \.isShelf) else { return }
        if edge.maxX > dots.midX {
            // The two positions can be restored by AppKit in reverse order.
            // Repair our own entrance before hiding anything, at most once.
            guard !repairedShelf, !collapsed, let id = StatusWindow.number(shelf),
                  let marker = StatusWindow.number(divider) else { return }
            repairedShelf = true
            movingID = MenuBarEntry.shelfID
            revision += 1
            let generation = revision
            Task { [weak self] in
                guard let self else { return }
                let result = await MenuBarMover.place(id, owner: getpid(), beside: marker, left: false) {
                    self.active && self.revision == generation && !self.app.uninstalling
                }
                guard self.revision == generation else { return }
                self.movingID = nil
                if result != .placed {
                    self.message = L("请按住 ⌘ 将三个点拖到菜单栏右侧。")
                }
                self.scheduleRefresh(after: 0.18)
                self.publish()
            }
            return
        }
        let matched = Set(items.compactMap { $0.windowID == nil ? nil : $0.id }).intersection(awaitingLayout)
        guard !matched.isEmpty else { return }
        let moves = layout.restoration(in: items, pending: matched)
        awaitingLayout.subtract(matched)
        guard !moves.isEmpty else { return }
        restoringLayout = true
        for (id, destination) in moves {
            restoredMoves.insert(id)
            move(id, to: destination)
        }
        restoringLayout = false
        let hidden = layout.ordered(foldedItems)
        items = hidden + items.filter { !$0.folded }
    }

    private var currentProfile: MenuBarProfile {
        var current = layout
        let unresolved = items.compactMap { item -> String? in
            // Reordering two folded groups is local and remains valid even
            // when an app does not publish a status window while hidden.
            guard item.windowID == nil, !(item.folded && layout.folded.contains(item.id)) else { return nil }
            return item.id
        }
        current.record(items, preserving: awaitingLayout.union(failedRestores).union(unresolved))
        return MenuBarProfile(layout: current, compatibility: compatibility, placement: placement)
    }

    private func saveLayout(replacing prior: MenuBarProfile? = nil) {
        guard !checkingMovement else { return }
        let current = currentProfile
        if let prior, current != prior { previous = prior }
        layout = current.layout
        persistLayout()
    }

    private func persistLayout() {
        guard !checkingMovement else { return }
        registeredCurrentIcons = true
        let current = MenuBarProfile(layout: layout, compatibility: compatibility, placement: placement)
        var snapshots = ["current": current.snapshot]
        snapshots["previous"] = previous?.snapshot
        app.defaults.set(snapshots, forKey: "menuLayouts")
    }

    private func publish() {
        app.objectWillChange.send()
        if panel.isVisible && activatingID == nil { panel.render() }
    }

    private func statusFrame(_ item: NSStatusItem?) -> CGRect? {
        guard let frame = item?.button?.window?.frame, let first = NSScreen.screens.first else { return nil }
        return CGRect(x: frame.minX, y: first.frame.maxY - frame.maxY, width: frame.width, height: frame.height)
    }
    private var markerFrame: CGRect? { statusFrame(divider) }

    // Resizing the separator is exclusively a layout operation. Opening or
    // dismissing the popover must never move the user's status icons.
    private func revealForLayout() {
        guard let divider, collapsed else { return }
        divider.length = Self.markerWidth
    }

    private func applyLayout() {
        // Keep the boundary the same width across the first and last move.
        // Never hide a group that has no accessible representation.
        guard active, let divider, app.accessibility() else { return }
        // The ellipsis is the escape hatch even when the star is folded.
        guard let marker = markerFrame, let dots = statusFrame(shelf), marker.maxX <= dots.midX else {
            revealForLayout()
            message = L("请按住 ⌘ 将三个点拖到菜单栏右侧。")
            return
        }
        if foldedItems.isEmpty {
            if StatusWindow.snapshot().contains(where: {
                $0.pid != getpid() && $0.frame.maxX <= marker.minX + 1 &&
                    abs($0.frame.midY - marker.midY) < 5
            }) {
                revealForLayout()
                return
            }
        }
        guard !collapsed else { return }
        lastMarkerEdge = marker.maxX
        divider.length = 10000
    }

    @objc private func clicked() {
        guard active, let button = shelf?.button else { return }
        if NSApp.currentEvent?.type == .rightMouseUp || NSApp.currentEvent?.modifierFlags.contains(.control) == true {
            closePanel()
            app.makeStatusMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: button.isFlipped ? button.bounds.maxY : button.bounds.minY), in: button)
            return
        }
        if let event = NSApp.currentEvent { shelfPressed(event, button: button) }
        else { togglePanel(below: button, at: NSEvent.mouseLocation) }
    }

    private func shelfPressed(_ event: NSEvent, button: NSStatusBarButton) {
        guard !event.modifierFlags.contains(.command), !MenuBarMover.isManaged(event),
              event.timestamp != lastShelfPress else { return }
        lastShelfPress = event.timestamp
        let point: CGPoint
        if let window = event.window {
            point = window.convertPoint(toScreen: event.locationInWindow)
        } else if let position = event.cgEvent?.location, let primary = NSScreen.screens.first {
            point = CGPoint(x: position.x, y: primary.frame.maxY - position.y)
        } else {
            point = NSEvent.mouseLocation
        }
        togglePanel(below: button, at: point)
    }

    // While another process tracks a native menu, macOS may route the first
    // down on our ellipsis to that menu for dismissal. Observe only that hit.
    private func watchShelfWhileTracking() {
        removeShelfMonitor()
        shelfMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self, self.active, self.activatingID != nil,
                  !event.modifierFlags.contains(.control), let mouse = event.cgEvent,
                  mouse.getIntegerValueField(.eventSourceUnixProcessID) != Int64(getpid()),
                  let button = self.shelf?.button, let frame = self.statusFrame(self.shelf),
                  frame.contains(mouse.location) else { return }
            self.shelfPressed(event, button: button)
        }
    }

    private func removeShelfMonitor() {
        if let shelfMonitor { NSEvent.removeMonitor(shelfMonitor); self.shelfMonitor = nil }
    }

    private func togglePanel(below button: NSStatusBarButton, at point: CGPoint) {
        if panel.isOpen { closePanel(); return }
        // Accept the first click that dismisses a native menu. Prepare the
        // new strip immediately, then present it once the old icon is back.
        panelVersion += 1
        nextPress = nil
        if app.clipboardWindow?.isVisible == true { app.hideClipboard() }
        if activatingID == nil || foldedItems.isEmpty { refreshIfNeeded() }
        panel.show(below: button, at: point, waitForReturn: activatingID != nil)
    }

    func closePanel() {
        panelVersion += 1
        nextPress = nil
        panel.close()
    }

    func activate(_ entry: MenuBarEntry, button: CGMouseButton, option: Bool, anchor: NSView) {
        guard active, movingID == nil, app.accessibility(),
              let live = panelItems.first(where: { $0.id == entry.id && $0.owner.pid == entry.owner.pid })
        else { return }
        if activatingID != nil {
            guard nextPress == nil else { return }
            let version = panelVersion
            panel.showActivation(in: anchor)
            nextPress = { [weak self, weak anchor] in
                guard let self, let anchor, self.panelVersion == version, self.panel.isVisible else { return }
                self.activate(live, button: button, option: option, anchor: anchor)
            }
            return
        }
        activatingID = live.id
        activationPanel = panelVersion
        panel.showActivation(in: anchor)
        if live.isStar {
            let point = NSPoint(x: 0, y: anchor.isFlipped ? anchor.bounds.maxY : anchor.bounds.minY)
            app.makeStatusMenu().popUp(positioning: nil, at: point, in: anchor)
            closePanel()
            activatingID = nil
            activationPanel = nil
            if nextScan { scheduleRefresh() }
            return
        }
        var clickPoint: CGPoint?
        if !compatibility.contains(live.id), MenuBarMover.supportsDirectClick,
           let window = anchor.window, let main = NSScreen.screens.first {
            let rect = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
            clickPoint = CGPoint(x: rect.midX, y: main.frame.maxY - rect.midY)
        }
        if editing { app.objectWillChange.send() }
        watchShelfWhileTracking()
        revision += 1
        let generation = revision
        refreshTask?.cancel()
        // Wait until the originating button has finished handling mouse-up.
        Task { [weak self] in
            await Task.yield()
            await self?.openItem(live, button: button, option: option, clickPoint: clickPoint, generation: generation)
        }
    }

    private func openItem(_ entry: MenuBarEntry, button: CGMouseButton, option: Bool,
                          clickPoint: CGPoint?, generation: Int) async {
        let owner = entry.owner
        let allowed = {
            self.active && self.revision == generation && !self.app.uninstalling &&
                NSRunningApplication(processIdentifier: owner.pid)?.bundleIdentifier == owner.bundle
        }
        defer {
            if revision == generation {
                let originalPanel = deliveringToPanel
                if originalPanel { panel.clearActivation() }
                removeShelfMonitor()
                activatingID = nil
                activationPanel = nil
                panel.presentAfterReturn()
                let queued = nextPress
                nextPress = nil
                queued?()
                if activatingID == nil {
                    // Returning an icon from the last click must leave an
                    // already reopened shelf and its hover state untouched.
                    if originalPanel { publish() }
                    else if editing { app.objectWillChange.send() }
                    if nextScan { scheduleRefresh(after: 0.35) }
                }
            }
        }
        guard allowed(), deliveringToPanel, panel.isVisible, let marker = StatusWindow.number(divider),
              let dots = StatusWindow.number(shelf) else { return }
        var target = entry
        var source = StatusWindow.match(target, in: StatusWindow.snapshot(owner: owner.pid, ids: entry.windowID.map { [$0] } ?? []))
        if source == nil, owner.pid != getpid() {
            target.windowID = nil
            target.frame = await Task.detached(priority: .userInitiated) { MenuBarIndex.location(entry) }.value
            source = StatusWindow.match(target, in: StatusWindow.snapshot(owner: owner.pid))
        }
        guard allowed(), deliveringToPanel else { return }
        guard let source else {
            nextScan = true
            return
        }
        target.windowID = source.id
        // Anchor the real icon on the left side of the ellipsis even when
        // there are other visible icons between the divider and the button.
        let direct = collapsed && !source.visible && owner.pid != getpid() &&
            !StatusWindow.intersectsDisplay(source.frame) ? clickPoint : nil
        let borrowed = collapsed && direct == nil
        if borrowed {
            if !layout.folded.contains(entry.id) { saveLayout() }
            // When dragging out of the hidden group, landing *inside* the
            // ellipsis can swap it to the other side. Use the trailing edge
            // of the divider first, then verify the side before clicking.
            func logPosition(_ phase: String) {
                guard checkingMovement, entry.id == "temporary" else { return }
                let snapshot = StatusWindow.snapshot(ids: [source.id, dots, marker])
                guard let icon = snapshot.first(where: { $0.id == source.id }),
                      let dot = snapshot.first(where: { $0.id == dots }),
                      let edge = snapshot.first(where: { $0.id == marker }) else { return }
                probePlacement.append("\(phase) icon=\(icon.frame.minX - edge.frame.maxX):\(icon.frame.width) dots=\(dot.frame.minX - edge.frame.maxX):\(dot.frame.width) visible=\(dot.visible)")
            }
            logPosition("before")
            var result = await MenuBarMover.place(source.id, owner: owner.pid, beside: marker, left: false,
                                                  activating: true, allowed: allowed)
            logPosition(result.rawValue)
            func onLeft() -> Bool {
                let snapshot = StatusWindow.snapshot(ids: [source.id, dots])
                guard let item = snapshot.first(where: { $0.id == source.id && $0.pid == owner.pid && $0.visible }),
                      let entrance = snapshot.first(where: { $0.id == dots && $0.pid == getpid() && $0.visible })
                else { return false }
                return item.frame.maxX <= entrance.frame.minX + 1
            }
            if allowed(), !onLeft(), StatusWindow.read(source.id, owner: owner.pid)?.visible == true {
                try? await Task.sleep(for: .milliseconds(65))
                result = await MenuBarMover.place(source.id, owner: owner.pid, beside: dots, left: true,
                                                  boundary: marker, activating: true, allowed: allowed)
                logPosition("corrected-\(result.rawValue)")
            }
            guard result == .placed, onLeft() else {
                if allowed(), StatusWindow.read(source.id, owner: owner.pid)?.visible == true {
                    let returned = await MenuBarMover.returnToShelf(source.id, owner: owner.pid, divider: marker, allowed: allowed)
                    if returned != .placed { nextScan = true }
                }
                nextScan = true
                return
            }
        }
        var interface: MenuBarInteraction.Interface?
        if allowed() && deliveringToPanel && panel.isVisible {
            let response = await MenuBarInteraction.open(target, button: button, option: option, directAt: direct) {
                allowed() && self.deliveringToPanel && self.panel.isVisible
            }
            if let response, allowed(), deliveringToPanel {
                if let hiddenMenu = response.hiddenMenu, let direct, let main = NSScreen.screens.first {
                    // Only mirror a menu the original button actually opened
                    // and macOS placed entirely outside the visible displays.
                    let choices = await Task.detached(priority: .userInitiated) { [target] in
                        MenuBarCommands.takeMenu(target, window: source, opened: hiddenMenu)
                    }.value
                    guard let choices, allowed(), deliveringToPanel, panel.isVisible,
                          StatusWindow.read(source.id, owner: owner.pid) != nil else { return }
                    panel.close()
                    let point = CGPoint(x: direct.x - 12, y: main.frame.maxY - direct.y - 16)
                    let probe = checkingMovement && entry.id == "temporary" && owner.bundle == AppStorage.identifier
                    if probe {
                        let children = choices.last?.submenu ?? []
                        let nested = children.count == 2 && !children[0].mark.isEmpty && !children[1].enabled
                        probePlacement.append("attached submenu states=\(nested) separator=\(choices.contains { $0.title.isEmpty })")
                    }
                    if let choice = MenuBarCommands.Picker().present(choices, at: point, probe: probe),
                       allowed(), MenuBarMover.canInteract {
                        let sent = await Task.detached(priority: .userInitiated) { [target] in
                            MenuBarCommands.perform(choice, entry: target)
                        }.value
                        if probe { probePlacement.append("attached menu selection sent=\(sent)") }
                        if !sent { nextScan = true }
                    }
                    return
                }
                interface = response
                panel.close()
                await response.waitForDismissal(reopening: { self.panel.isWaiting },
                                                directStrip: { borrowed ? nil : self.panel.pendingBounds }) {
                    allowed() && (self.deliveringToPanel || self.panel.isWaiting)
                }
            }
        }
        if borrowed, allowed() {
            if checkingMovement { probePlacement.append("returning at=\(DispatchTime.now().uptimeNanoseconds / 1_000_000)") }
            let result = await MenuBarMover.returnToShelf(source.id, owner: owner.pid, divider: marker, allowed: allowed)
            if checkingMovement { probePlacement.append("\(result.rawValue) at=\(DispatchTime.now().uptimeNanoseconds / 1_000_000)") }
            if result != .placed {
                committed.removeValue(forKey: entry.id)
                message = L("图标未能自动归位，请在展示区检查。")
                nextScan = true
            }
        }
        if borrowed, let interface, panel.isWaiting {
            await interface.finishReturn { allowed() && self.panel.isWaiting }
        }
    }

    // Settings edits are local to the controller until Save. Navigating away
    // or temporarily turning the feature off leaves the draft intact.
    func stage(_ entry: MenuBarEntry, in zone: MenuBarZone) {
        guard entry.zone != zone else { return }
        let index = zone == .shown || entry.isNewItemMarker ? 0 : editorRows.filter { $0.zone == zone }.count
        stageInEditor(entry.id, to: .init(zone: zone, index: index))
    }

    func stageInEditor(_ id: String, to destination: MenuBarDestination) {
        let current = editorRows
        guard active, !savingDraft, let entry = current.first(where: { $0.id == id }),
              entry.canMove(to: destination.zone) else { return }
        let result = destination.applying(entry, to: current)
        guard let marker = result.first(where: \.isNewItemMarker) else { return }
        let row = result.filter { $0.zone == marker.zone }
        let predecessor = row.prefix { !$0.isNewItemMarker }.last?.id
        var position = newIconPlacement
        if entry.isNewItemMarker || entry.id == position.after ||
            (destination.zone == marker.zone && position.after.map { id in row.contains { $0.id == id } } ?? true) {
            position = NewIconPlacement(zone: marker.zone, after: predecessor)
        }
        let next = MenuBarLayout(items: result.filter { !$0.isNewItemMarker })
        guard next != MenuBarLayout(items: editingItems) || position != newIconPlacement else { return }
        let ids = entry.isNewItemMarker ? editedIDs : editedIDs.union([id])
        edit(next, ids: ids, modes: draftCompatibility ?? compatibility, position: position)
    }

    func stage(_ id: String, to destination: MenuBarDestination) {
        let current = editingItems
        guard active, !savingDraft, let entry = current.first(where: { $0.id == id }),
              entry.canMove(to: destination.zone) else { return }
        let next = MenuBarLayout(items: destination.applying(entry, to: current))
        guard next != MenuBarLayout(items: current) else { return }
        edit(next, ids: editedIDs.union([id]), modes: draftCompatibility ?? compatibility)
    }

    func usesCompatibility(_ id: String) -> Bool {
        (draftCompatibility ?? compatibility).contains(id)
    }

    func setCompatibility(_ value: Bool, for id: String) {
        guard active, !savingDraft, usesCompatibility(id) != value else { return }
        var modes = draftCompatibility ?? compatibility
        if value { modes.insert(id) } else { modes.remove(id) }
        edit(MenuBarLayout(items: editingItems), ids: editedIDs, modes: modes)
    }

    private func edit(_ layout: MenuBarLayout, ids: Set<String>, modes: Set<String>, position: NewIconPlacement? = nil) {
        undoStack.append(Edit(layout: draft, ids: editedIDs, compatibility: draftCompatibility, placement: draftPlacement))
        if undoStack.count > 60 { undoStack.removeFirst() }
        if let position { draftPlacement = position == placement ? nil : position }
        draftCompatibility = modes == compatibility ? nil : modes
        let sameLayout = layout == MenuBarLayout(items: items)
        draft = sameLayout && draftCompatibility == nil && draftPlacement == nil ? nil : layout
        editedIDs = sameLayout ? [] : ids
        clearWarning()
    }

    func undoEdit() {
        guard canUndo, let edit = undoStack.popLast() else { return }
        draft = edit.layout
        editedIDs = edit.ids
        draftCompatibility = edit.compatibility
        draftPlacement = edit.placement
        clearWarning()
    }

    func restorePrevious() {
        guard active, canRestore, let previous else { return }
        let target = MenuBarLayout(items: previous.layout.preview(in: items))
        let changed = target.restoration(in: items, pending: Set(previous.layout.ids)).map { $0.0 }
        let zones = items.filter { $0.folded != target.folded.contains($0.id) }.map(\.id)
        edit(target, ids: Set(changed + zones), modes: previous.compatibility, position: previous.placement)
    }

    private func clearWarning() {
        failedIDs.removeAll()
        message = ""
        app.objectWillChange.send()
    }

    func cancelDraft() {
        guard !savingDraft else { return }
        draft = nil
        beforeSave = nil
        draftCompatibility = nil
        draftPlacement = nil
        undoStack.removeAll()
        editedIDs.removeAll()
        clearWarning()
    }

    func saveDraft() {
        guard canSave, app.accessibility(), let draft else { return }
        let target = MenuBarLayout(items: draft.preview(in: items))
        let resolved = Set(items.compactMap { $0.windowID == nil ? nil : $0.id })
        let changed = editedIDs.intersection(draft.ids)
        let localOnly = Set(items.filter(\.folded).map(\.id)).intersection(target.folded)
        let missing = changed.subtracting(localOnly).subtracting(resolved)
        guard resolved.contains(MenuBarEntry.shelfID), missing.isEmpty,
              let edge = markerFrame, let dots = statusFrame(shelf), edge.maxX <= dots.midX else {
            failedIDs = missing.isEmpty ? [MenuBarEntry.shelfID] : missing
            if let unavailable = items.first(where: { missing.contains($0.id) }) {
                message = L("暂时无法定位「%@」。已保留布局，请刷新后再保存。", unavailable.title)
            } else {
                message = L("暂时无法定位图标，已保留布局。请刷新后再保存。")
            }
            publish()
            return
        }
        // Only move icons edited by the user, never all the neighbors that
        // slid past them in the preview. Folded-only ordering is local.
        let moves = target.restoration(in: items, pending: changed)
        if beforeSave == nil { beforeSave = currentProfile }
        failedIDs.removeAll()
        savingDraft = true
        message = ""
        awaitingLayout.subtract(changed)
        failedRestores.subtract(changed)
        for (id, destination) in moves { move(id, to: destination) }
        if movingID == nil { finishDraft() }
        publish()
    }

    // A hidden window reaches the boundary before its visible neighbors
    // finish sliding. Wait for the final order, sampling only known windows.
    private func verifyDraft(_ generation: Int) async {
        guard let draft, let marker = StatusWindow.number(divider) else { return }
        let target = MenuBarLayout(items: draft.preview(in: items))
        let ids = items.compactMap(\.windowID) + [marker]
        var matched = false
        for pass in 0..<8 {
            if pass > 0 { try? await Task.sleep(for: .milliseconds(matched ? 18 : 36)) }
            guard active, revision == generation, savingDraft else { return }
            let windows = StatusWindow.snapshot(ids: ids)
            guard let edge = windows.first(where: { $0.id == marker && $0.pid == getpid() }) else { continue }
            let observed = target.ordered(items.map { item -> MenuBarEntry in
                guard let id = item.windowID,
                      let live = windows.first(where: { $0.id == id && $0.pid == item.owner.pid }) else { return item }
                var updated = item
                updated.frame = live.frame
                updated.folded = !item.isShelf && live.frame.midX < edge.frame.maxX
                return updated
            })
            let matches = MenuBarLayout(items: observed) == target
            if (matches && matched) || pass == 7 {
                items = observed
                for item in observed { committed[item.id] = item.folded }
                break
            }
            matched = matches
        }
    }

    private func finishDraft() {
        guard let draft else { savingDraft = false; return }
        let target = MenuBarLayout(items: draft.preview(in: items))
        items = target.ordered(foldedItems) + items.filter { !$0.folded }
        savingDraft = false
        // A different app can appear or change its native position while a
        // draft is open. Only require the user's own edits to have landed.
        let remaining = Set(target.restoration(in: items, pending: editedIDs).map { $0.0 })
        let pending = items.filter { item in
            editedIDs.contains(item.id) && (remaining.contains(item.id) || item.folded != target.folded.contains(item.id))
        }
        if let draftCompatibility { compatibility = draftCompatibility }
        if let draftPlacement { placement = draftPlacement }
        draftPlacement = nil
        draftCompatibility = nil
        undoStack.removeAll()
        failedIDs = Set(pending.map(\.id))
        if pending.isEmpty {
            self.draft = nil
            editedIDs.removeAll()
            message = ""
        } else {
            editedIDs = failedIDs
            let names = pending.map(\.title).joined(separator: L("、"))
            message = L("「%@」未能移到指定位置。已保留布局，请再次保存，或点「取消」查看实际位置。", names)
        }
        saveLayout(replacing: beforeSave)
        if pending.isEmpty { beforeSave = nil }
    }

    func move(_ id: String, fold: Bool) {
        move(id, to: MenuBarDestination(folded: fold, index: fold ? foldedItems.count : 0))
    }

    func move(_ id: String, to destination: MenuBarDestination) {
        guard active, canFold, activatingID == nil, movingID == nil || savingDraft || restoringLayout,
              let entry = items.first(where: { $0.id == id }), entry.canMove(to: destination.zone),
              let origin = items.filter({ $0.zone == entry.zone }).firstIndex(where: { $0.id == id })
        else { return }
        guard app.accessibility() else { refresh(); return }
        let from = MenuBarDestination(zone: entry.zone, index: origin)
        let row = items.filter { $0.zone == destination.zone && $0.id != id }
        let slot = min(row.count, max(0, destination.index))
        let to = MenuBarDestination(zone: destination.zone, index: slot)
        guard from != to else { return }
        if !restoringLayout {
            awaitingLayout.remove(id)
            failedRestores.remove(id)
            restoredMoves.remove(id)
        }
        message = ""
        let prior = !restoringLayout && !savingDraft ? currentProfile : nil
        items = to.applying(entry, to: items)
        if entry.folded && to.folded {
            if movingID == nil && !savingDraft && !restoringLayout { saveLayout(replacing: prior) }
            publish()
            return
        }

        closePanel()
        // Choose the neighbor we actually cross, so a move of several slots
        // can't be mistaken for an already-satisfied "left of" relation.
        let before = !entry.folded && slot < origin
        let neighbor: MenuBarEntry?
        if to.folded { neighbor = nil }
        else if before { neighbor = row[slot] }
        else { neighbor = slot > 0 ? row[slot - 1] : nil }
        pendingMoves.append(Move(entry: entry, from: from, to: to, neighbor: neighbor, before: before))
        if movingID == nil {
            revision += 1
            refreshTask?.cancel()
            movingID = id
            let generation = revision
            Task { [weak self] in await self?.drainMoves(generation) }
        }
        if !restoringLayout && !savingDraft { publish() }
    }

    private func drainMoves(_ generation: Int) async {
        while let job = pendingMoves.first {
            movingID = job.entry.id
            // The event that invoked Save may still have Command held.
            // Let the user release it before attempting a system drag.
            for _ in 0..<(savingDraft ? 90 : 25) {
                if NSEvent.pressedMouseButtons == 0,
                   NSEvent.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                   CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .mouseMoved) >= 0.045 { break }
                try? await Task.sleep(for: .milliseconds(12))
                guard active, revision == generation else { return }
            }
            var result = await transfer(job, generation: generation)
            if result == .unavailable || result == .rejected {
                // WindowServer may still be settling the preceding move.
                // Re-resolve both windows once, including the case in which
                // the first move succeeded after the last sampled frame.
                try? await Task.sleep(for: .milliseconds(110))
                guard active, revision == generation else { return }
                result = await transfer(job, generation: generation)
            }
            guard active, revision == generation else { return }
            pendingMoves.removeFirst()
            if restoredMoves.remove(job.entry.id) != nil, result != .placed {
                failedRestores.insert(job.entry.id)
            }
            if result == .placed {
                committed[job.entry.id] = job.to.folded
            } else {
                if !pendingMoves.contains(where: { $0.entry.id == job.entry.id }) {
                    items = job.from.applying(job.entry, to: items)
                }
                if result != .interrupted {
                    message = L("系统未移动此图标。部分系统图标无法移动。")
                }
            }
        }
        if savingDraft {
            await verifyDraft(generation)
            guard active, revision == generation else { return }
            finishDraft()
        } else { saveLayout() }
        movingID = nil
        applyLayout()
        publish()
        scheduleRefresh(after: 0.65)
    }

    private func transfer(_ job: Move, generation: Int) async -> MenuBarMover.Result {
        let entry = job.entry
        let allowed = {
            self.active && self.revision == generation && !self.app.uninstalling &&
                NSRunningApplication(processIdentifier: entry.owner.pid)?.bundleIdentifier == entry.owner.bundle
        }
        guard allowed(), let marker = StatusWindow.number(divider) else { return .interrupted }
        var fresh = entry
        if entry.owner.pid != getpid(), StatusWindow.match(entry, in: StatusWindow.snapshot(owner: entry.owner.pid)) == nil {
            fresh.windowID = nil
            fresh.frame = await Task.detached(priority: .userInitiated) { MenuBarIndex.location(entry) }.value
        }
        guard allowed(), let edge = markerFrame, let dots = statusFrame(shelf),
              edge.maxX <= dots.midX else { return .unavailable }
        let windows = StatusWindow.snapshot()
        guard let source = StatusWindow.match(fresh, in: windows) else { return .unavailable }
        if let neighbor = job.neighbor {
            guard let anchor = StatusWindow.match(neighbor, in: windows), anchor.visible,
                  anchor.frame.midX > edge.maxX, anchor.id != source.id,
                  NSRunningApplication(processIdentifier: anchor.pid)?.bundleIdentifier == neighbor.owner.bundle
            else { return .unavailable }
            return await MenuBarMover.place(source.id, owner: source.pid, beside: anchor.id,
                                            targetOwner: anchor.pid, left: job.before, boundary: marker, allowed: allowed)
        }
        return await MenuBarMover.place(source.id, owner: source.pid, beside: marker,
                                        left: job.to.folded, allowed: allowed)
    }
}
