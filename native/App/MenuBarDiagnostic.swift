import AppKit

/// Explicit, local diagnostic. The only targets are two adjacent disposable
/// status windows created here, never a user's application or a saved divider.
@MainActor
enum MenuBarDiagnostic {
    static func check(report: URL) async {
        var log = [String]()
        func note(_ text: String) {
            log.append(text)
            try? log.joined(separator: "\n").write(to: report, atomically: true, encoding: .utf8)
        }
        guard MenuBarMover.canInteract else { note("Skipped. Requires unlocked session and Accessibility permission."); return }
        let detailed = CommandLine.arguments.contains("--check-menu-ui")
        let initial = CGEvent(source: nil)?.location
        func position() -> String {
            guard let initial, let current = CGEvent(source: nil)?.location else { return "unknown" }
            return hypot(current.x - initial.x, current.y - initial.y) <= 2 ? "unchanged" : "changed"
        }
        let bar = NSStatusBar.system
        let marks = [bar.statusItem(withLength: 14), bar.statusItem(withLength: 1)]
        marks[0].button?.title = "•"
        marks[1].button?.isEnabled = false
        defer {
            for mark in marks { bar.removeStatusItem(mark) }
            note("removed, pointer=\(position())")
        }
        try? await Task.sleep(for: .milliseconds(650))
        let numbers = marks.compactMap { StatusWindow.number($0) }
        func positions() -> [StatusWindow] {
            StatusWindow.snapshot(owner: getpid()).filter { numbers.contains($0.id) && $0.pid == getpid() && $0.visible }
                .sorted { $0.frame.midX < $1.frame.midX }
        }
        func adjacent(_ pair: [StatusWindow]) -> Bool {
            pair.count == 2 && abs(pair[0].frame.maxX - pair[1].frame.minX) < 3
        }
        let windows = positions()
        guard adjacent(windows) else { note("not adjacent"); return }
        let first = windows[0].id, second = windows[1].id
        for left in [true, false] {
            let before = positions()
            guard adjacent(before), (before[0].id == first) == left else { note("layout changed"); return }
            let result = await MenuBarMover.place(second, owner: getpid(), beside: first, left: left) { true }
            try? await Task.sleep(for: .milliseconds(280))
            let after = positions()
            let moved = adjacent(after) && (after[0].id == second) == left
            note("\(left ? "fold" : "show") \(result.rawValue) confirmed=\(moved), pointer=\(position())")
            if !moved { return }
            if detailed && left {
                guard let divider = marks.first(where: { StatusWindow.number($0) == first }),
                      let source = marks.first(where: { StatusWindow.number($0) == second }) else { return }
                divider.length = 10000
                try? await Task.sleep(for: .milliseconds(125))
                let pair = StatusWindow.snapshot(owner: getpid()).filter { numbers.contains($0.id) && $0.pid == getpid() }
                let hidden = pair.contains { $0.id == second && !$0.visible }
                note("folded window hidden=\(hidden)")
                let owner = MenuBarEntry.Owner(pid: getpid(), bundle: AppStorage.identifier, name: "启览", url: nil)
                for button in [CGMouseButton.left, .right] {
                    let restore = await MenuBarMover.place(second, owner: getpid(), beside: first, left: false) { true }
                    let side = button == .left ? "left" : "right"
                    note("\(side) reveal=\(restore.rawValue), pointer=\(position())")
                    guard restore == .placed, let live = positions().first(where: { $0.id == second }) else { return }
                    let probe = MenuProbe()
                    let menu = NSMenu()
                    menu.addItem(withTitle: "启览", action: nil, keyEquivalent: "")
                    menu.delegate = probe
                    let monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .leftMouseUp, .rightMouseUp]) { event in
                        if event.window === source.button?.window { probe.events.append(event.type.rawValue) }
                        return event
                    }
                    source.menu = menu
                    let entry = MenuBarEntry(id: "temporary", owner: owner, title: "启览", frame: live.frame,
                                             windowID: second, single: false, symbol: nil, folded: true)
                    let response = await MenuBarInteraction.open(entry, button: button) { source.menu === menu }
                    if let response { await response.waitForDismissal { true } }
                    if let monitor { NSEvent.removeMonitor(monitor) }
                    note("\(side) enabled=\(source.button?.isEnabled == true), received=\(probe.events), menu opened=\(probe.opened), detected=\(response != nil), pointer=\(position())")
                    menu.cancelTracking()
                    source.menu = nil
                    let back = await MenuBarMover.returnToShelf(second, owner: getpid(), divider: first) { true }
                    try? await Task.sleep(for: .milliseconds(160))
                    let returned = StatusWindow.snapshot(owner: getpid()).contains { $0.id == second && !$0.visible }
                    note("\(side) return=\(back.rawValue), folded=\(returned), pointer=\(position())")
                    guard returned else { return }
                }
                divider.length = 1
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
    }

    @MainActor
    private final class MenuProbe: NSObject, NSMenuDelegate {
        var events = [UInt]()
        var opened = false
        weak var tracked: NSMenu?
        @objc private func dismiss() { tracked?.cancelTracking() }

        func menuWillOpen(_ menu: NSMenu) {
            opened = true
            tracked = menu
            let timer = Timer(timeInterval: 0.45, target: self, selector: #selector(dismiss), userInfo: nil, repeats: false)
            RunLoop.main.add(timer, forMode: .common)
            RunLoop.main.add(timer, forMode: .eventTracking)
        }
    }
}

extension MenuBarDiagnostic {
    static func samplePointer() -> Task<Int, Never> {
        let origin = CGEvent(source: nil)?.location
        return Task.detached(priority: .userInitiated) {
            guard let origin else { return -1 }
            var peak: CGFloat = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(3))
                if let point = CGEvent(source: nil)?.location {
                    peak = max(peak, hypot(point.x - origin.x, point.y - origin.y))
                }
            }
            return Int(peak.rounded())
        }
    }

    static func checkPeer(controller: MenuBarController, report: URL) async {
        var log = [String]()
        func note(_ text: String) {
            log.append(text)
            try? log.joined(separator: "\n").write(to: report, atomically: true, encoding: .utf8)
        }
        guard MenuBarMover.canInteract, let executable = Bundle.main.executableURL else { note("unavailable"); return }
        let child = Process()
        let pipe = Pipe()
        child.standardOutput = pipe
        child.executableURL = executable
        child.arguments = ["--menu-probe-child"]
        do { try child.run() } catch { note("could not start peer"); return }
        note("started temporary peer")
        defer {
            if child.isRunning { child.terminate() }
            child.waitUntilExit()
            let result = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            note(result.split(separator: "\n").filter { $0.hasPrefix("probe ") }.joined(separator: "\n"))
            note("removed peer")
        }
        let pid = child.processIdentifier
        for _ in 0..<40 {
            try? await Task.sleep(for: .milliseconds(50))
            if StatusWindow.snapshot(owner: pid).contains(where: \.visible) { break }
        }
        for _ in 0..<12 {
            if !child.isRunning || NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == AppStorage.identifier { break }
            try? await Task.sleep(for: .milliseconds(40))
        }
        guard child.isRunning, NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == AppStorage.identifier else {
            note("peer identity unavailable")
            return
        }
        let marker = NSStatusBar.system.statusItem(withLength: 1)
        marker.button?.isEnabled = false
        defer { NSStatusBar.system.removeStatusItem(marker) }
        try? await Task.sleep(for: .milliseconds(500))
        guard child.isRunning, let initial = StatusWindow.snapshot(owner: pid).first(where: \.visible),
              let boundary = StatusWindow.snapshot(owner: getpid()).first(where: { $0.id == StatusWindow.number(marker) && $0.visible })
        else { note("temporary windows unavailable"); return }
        // macOS may restore a previous slot for an unnamed item in the peer.
        // Move only the disposable peer to the left of the new local marker.
        // Never expand this marker until the pair is actually adjacent.
        if initial.frame.minX > boundary.frame.maxX + 2 {
            let result = await MenuBarMover.place(initial.id, owner: pid, beside: boundary.id, left: true) {
                child.isRunning && NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == AppStorage.identifier
            }
            note("position temporary peer=\(result.rawValue)")
            try? await Task.sleep(for: .milliseconds(180))
        }
        guard child.isRunning, let peer = StatusWindow.snapshot(owner: pid).first(where: { $0.id == initial.id && $0.visible }),
              let mark = StatusWindow.snapshot(owner: getpid()).first(where: { $0.id == boundary.id && $0.visible }),
              min(abs(mark.frame.maxX - peer.frame.minX), abs(peer.frame.maxX - mark.frame.minX)) <= 2
        else { note("peer not adjacent"); return }
        let owner = MenuBarEntry.Owner(pid: pid, bundle: AppStorage.identifier, name: "启览", url: nil)
        let entry = MenuBarEntry(id: "temporary", owner: owner, title: "启览", frame: peer.frame,
                                 windowID: peer.id, single: true, symbol: "star")
        await controller.exercisePeer(entry, marker: marker, note: note)
    }

    // The probe has no database, shortcuts, history, network or global event
    // monitors. It can only answer clicks on its own short-lived status item.
    static func runPeer(_ app: NSApplication) {
        // Launch Services may still be registering the freshly replaced app.
        let parent = getppid()
        for _ in 0..<20 {
            if NSRunningApplication(processIdentifier: parent)?.bundleIdentifier == AppStorage.identifier { break }
            Thread.sleep(forTimeInterval: 0.03)
        }
        guard getppid() == parent, NSRunningApplication(processIdentifier: parent)?.bundleIdentifier == AppStorage.identifier else { return }
        app.setActivationPolicy(.accessory)
        let peer = Peer()
        DispatchQueue.main.asyncAfter(deadline: .now() + 35) { NSApp.terminate(nil) }
        withExtendedLifetime(peer) { app.run() }
    }

    @MainActor
    private final class Peer: NSObject, NSMenuDelegate {
        let status = NSStatusBar.system.statusItem(withLength: 16)
        private let menu = NSMenu()
        private var initialSilentClicks = 2
        override init() {
            super.init()
            status.button?.title = "☆"
            status.button?.action = #selector(clicked)
            status.button?.target = self
            status.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
            menu.addItem(withTitle: "启览", action: #selector(picked), keyEquivalent: "").target = self
            menu.addItem(.separator())
            let group = menu.addItem(withTitle: "子菜单", action: nil, keyEquivalent: "")
            let nested = NSMenu()
            nested.addItem(withTitle: "已选中", action: #selector(picked), keyEquivalent: "").target = self
            nested.items[0].state = .on
            nested.addItem(withTitle: "不可用", action: nil, keyEquivalent: "")
            group.submenu = nested
            menu.delegate = self
        }

        @objc private func picked() {
            FileHandle.standardOutput.write(Data("probe menu action executed\n".utf8))
        }

        @objc private func clicked() {
            guard let button = status.button else { return }
            let side = NSApp.currentEvent?.type == .rightMouseUp ? "right" :
                (NSApp.currentEvent?.modifierFlags.contains(.option) == true ? "option" : "left")
            FileHandle.standardOutput.write(Data("probe received \(side)\n".utf8))
            if initialSilentClicks > 0 {
                initialSilentClicks -= 1
                return
            }
            menu.popUp(positioning: nil, at: CGPoint(x: 0, y: button.isFlipped ? button.bounds.maxY : 0), in: button)
            if side == "option" { status.menu = menu }
        }

        func menuWillOpen(_ menu: NSMenu) {
            let milliseconds = DispatchTime.now().uptimeNanoseconds / 1_000_000
            FileHandle.standardOutput.write(Data("probe opened at=\(milliseconds)\n".utf8))
            let timer = Timer(timeInterval: 0.18, target: self, selector: #selector(dismiss), userInfo: nil, repeats: false)
            RunLoop.main.add(timer, forMode: .common)
            RunLoop.main.add(timer, forMode: .eventTracking)
        }
        @objc private func dismiss() {
            FileHandle.standardOutput.write(Data("probe dismiss at=\(DispatchTime.now().uptimeNanoseconds / 1_000_000)\n".utf8))
            menu.cancelTracking()
        }
        func menuDidClose(_ menu: NSMenu) {
            FileHandle.standardOutput.write(Data("probe closed at=\(DispatchTime.now().uptimeNanoseconds / 1_000_000)\n".utf8))
        }
    }
}
