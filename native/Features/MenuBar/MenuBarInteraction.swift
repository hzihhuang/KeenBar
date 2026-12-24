import AppKit

/// A delivered event need not produce an interface. Verify the owner's
/// on-display windows instead of treating a successful post as a menu.
@MainActor
enum MenuBarInteraction {
    struct Interface {
        let pid: pid_t
        let prior: Set<CGWindowID>
        let barY: CGFloat
        let isControlCenter: Bool
        let hiddenMenu: CGWindowID?

        private var popupVisible: Bool {
            // Control Center can change the panel's window level and frame
            // during dismissal. Follow its new windows through that change.
            let current = MenuBarInteraction.observe(pid, near: isControlCenter ? nil : barY).visible
            return !current.isSubset(of: prior)
        }

        func waitForDismissal(reopening: () -> Bool = { false }, directStrip: () -> CGRect? = { nil },
                              allowed: () -> Bool) async {
            // A normal application window can stay open indefinitely. Only
            // transient interfaces need their status button to remain visible.
            // Some menus swap their initial window for a submenu or a popover.
            // Debounce disappearance and follow the owner's new popup windows.
            var absent = 0
            while allowed(), !Task.isCancelled {
                if reopening() {
                    // With no icon to return, a distant menu can finish
                    // fading without blocking a new click on the shelf.
                    if !isControlCenter, let strip = directStrip(),
                       MenuBarInteraction.observe(pid, intersecting: strip).visible.isSubset(of: prior) { return }
                    // AppKit rejects a drag during native menu tracking. Wait
                    // for the window to leave the screen before returning the
                    // icon. Bound the wait for apps with persistent panels.
                    await waitForExit(limit: 0.7, allowed: allowed)
                    return
                }
                absent = popupVisible ? 0 : absent + 1
                if absent == 2 { break }
                try? await Task.sleep(for: .milliseconds(absent > 0 ? 36 : 48))
            }
        }

        func waitForExit(limit: TimeInterval, allowed: () -> Bool) async {
            let deadline = ProcessInfo.processInfo.systemUptime + limit
            var missing = false
            while allowed(), !Task.isCancelled, ProcessInfo.processInfo.systemUptime < deadline {
                let visible = popupVisible
                if missing && !visible { return }
                missing = !visible
                try? await Task.sleep(for: .milliseconds(14))
            }
        }

        func finishReturn(allowed: () -> Bool) async {
            // Some popovers start fading only when their anchor disappears.
            if allowed() && popupVisible { await waitForExit(limit: 0.32, allowed: allowed) }
        }
    }

    private struct Observation {
        var visible = Set<CGWindowID>()
        var hiddenMenus = Set<CGWindowID>()
    }

    nonisolated private static func observe(_ pid: pid_t, anchor: CGRect? = nil, near barY: CGFloat? = nil,
                                            intersecting strip: CGRect? = nil) -> Observation {
        let records = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let statusLevel = Int(CGWindowLevelForKey(.statusWindow))
        let menuLevel = Int(CGWindowLevelForKey(.popUpMenuWindow))
        var result = Observation()
        for info in records {
            guard info[kCGWindowOwnerPID as String] as? pid_t == pid,
                  let id = info[kCGWindowNumber as String] as? CGWindowID,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds),
                  let layer = info[kCGWindowLayer as String] as? Int, layer >= 0,
                  frame.height >= 16, frame.width >= 20,
                  layer != statusLevel || frame.height > 64,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.03 else { continue }
            // IsOnscreen can remain set on a native menu anchored to a
            // hidden status item. Only an adjacent pop-up can belong to it.
            guard StatusWindow.intersectsDisplay(frame) else {
                if let anchor, layer == menuLevel, abs(frame.minY - anchor.maxY) < 40,
                   frame.minX <= anchor.maxX + 8, frame.maxX >= anchor.minX - 8 {
                    result.hiddenMenus.insert(id)
                }
                continue
            }
            if let strip, !frame.intersects(strip) { continue }
            if let barY, layer < menuLevel, layer == 0 || abs(frame.minY - barY) > 80 { continue }
            result.visible.insert(id)
        }
        return result
    }

    /// Dispatch the actual mouse button once. A focus change or a status
    /// toggle without an interface must leave the strip open.
    static func open(_ entry: MenuBarEntry, button: CGMouseButton, option: Bool = false, directAt: CGPoint? = nil,
                     allowed: @escaping @MainActor () -> Bool) async -> Interface? {
        let pid = entry.owner.pid
        guard let id = entry.windowID, let live = StatusWindow.read(id, owner: pid), live.visible || directAt != nil, allowed(),
              NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == entry.owner.bundle else { return nil }
        let anchor = directAt != nil && !entry.owner.system ? live.frame : nil
        let prior = observe(pid, anchor: anchor)
        // The peer may start a nested AppKit tracking loop on mouse-down.
        let observer = Task.detached(priority: .userInitiated) { () -> Observation? in
            var last = Set<CGWindowID>()
            for pass in 0..<15 {
                try? await Task.sleep(for: .milliseconds(pass < 6 ? 12 : 32))
                guard !Task.isCancelled else { return nil }
                if pid != getpid(), !(await allowed()) { return nil }
                var now = observe(pid, anchor: anchor)
                now.visible.subtract(prior.visible)
                now.hiddenMenus.subtract(prior.hiddenMenus)
                // Wait for a second sample to filter short-lived helper
                // windows, but catch an offscreen menu while it is tracking.
                if !now.visible.isDisjoint(with: last) {
                    now.hiddenMenus.removeAll()
                    return now
                }
                if now.visible.isEmpty && now.hiddenMenus.count == 1 { return now }
                last = now.visible
            }
            return nil
        }
        guard await MenuBarMover.click(live, button: button, option: option, directAt: directAt) else {
            observer.cancel()
            return nil
        }
        guard let response = await observer.value else { return nil }
        return Interface(pid: pid, prior: prior.visible, barY: live.frame.maxY,
                         isControlCenter: entry.owner.bundle == "com.apple.controlcenter",
                         hiddenMenu: response.hiddenMenus.first)
    }
}
