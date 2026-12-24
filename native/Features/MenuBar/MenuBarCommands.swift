import AppKit
import ApplicationServices

/// Read a standard attached menu on demand. Keep the original AX objects
/// only for this one tracking session. Never look up an action by its title.
enum MenuBarCommands {
    struct Command {
        let element: AXUIElement
        let title: String
        let enabled: Bool
        let mark: String
        let submenu: [Command]
    }

    private static func value(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &result) == .success else { return nil }
        return result
    }

    private static func offscreenFrame(_ opened: CGWindowID, owner: pid_t) -> CGRect? {
        let records = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        guard let info = records.first(where: { $0[kCGWindowNumber as String] as? CGWindowID == opened }),
              info[kCGWindowOwnerPID as String] as? pid_t == owner,
              info[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.popUpMenuWindow)),
              let bounds = info[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds), !StatusWindow.intersectsDisplay(frame)
        else { return nil }
        return frame
    }

    // Some apps create a menu only during mouse tracking and never attach
    // it to the AX status item. Restrict the hit test to that process.
    private static func trackingMenu(_ pid: pid_t, frame: CGRect) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.08)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(frame.midX), Float(frame.midY), &hit) == .success
        else { return nil }
        for _ in 0..<5 {
            var owner: pid_t = 0
            guard let item = hit, AXUIElementGetPid(item, &owner) == .success, owner == pid else { break }
            if value(item, kAXRoleAttribute) as? String == kAXMenuRole { return item }
            guard let parent = value(item, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID()
            else { break }
            hit = (parent as! AXUIElement)
        }
        return nil
    }

    static func takeMenu(_ entry: MenuBarEntry, window: StatusWindow, opened: CGWindowID) -> [Command]? {
        guard !entry.owner.system, let frame = offscreenFrame(opened, owner: window.pid),
              let root = MenuBarIndex.attachedMenu(entry, window: window) ?? trackingMenu(window.pid, frame: frame)
        else { return nil }
        let deadline = ProcessInfo.processInfo.systemUptime + 0.22
        var remaining = 250
        let keys = [kAXRoleAttribute, kAXTitleAttribute, kAXEnabledAttribute, kAXMenuItemMarkCharAttribute,
                    kAXChildrenAttribute] as CFArray
        func readMenu(_ menu: AXUIElement, depth: Int) -> [Command]? {
            AXUIElementSetMessagingTimeout(menu, 0.08)
            guard depth < 8, let items = value(menu, kAXChildrenAttribute) as? [AXUIElement],
                  !items.isEmpty, items.count <= remaining else { return nil }
            remaining -= items.count
            var result = [Command]()
            for item in items {
                guard !Task.isCancelled, ProcessInfo.processInfo.systemUptime < deadline else { return nil }
                AXUIElementSetMessagingTimeout(item, 0.08)
                var raw: CFArray?
                guard AXUIElementCopyMultipleAttributeValues(item, keys, [], &raw) == .success,
                      let attrs = raw as? [Any], attrs.count == 5,
                      attrs[0] as? String == kAXMenuItemRole, let enabled = attrs[2] as? Bool else { return nil }
                let title = attrs[1] as? String ?? ""
                let children = attrs[4] as? [AXUIElement] ?? []
                var submenu = [Command]()
                if let child = children.first {
                    guard children.count == 1, value(child, kAXRoleAttribute) as? String == kAXMenuRole,
                          let nested = readMenu(child, depth: depth + 1) else { return nil }
                    submenu = nested
                }
                guard !title.isEmpty || (!enabled && submenu.isEmpty) else { return nil }
                result.append(Command(element: item, title: title, enabled: enabled,
                                      mark: attrs[3] as? String ?? "", submenu: submenu))
            }
            return result.contains(where: { !$0.title.isEmpty }) ? result : nil
        }
        let commands = readMenu(root, depth: 0)
        // Release only the invisible native tracking session opened by this
        // click. Never dismiss an on-screen menu or send a global Escape.
        guard offscreenFrame(opened, owner: window.pid) != nil else { return nil }
        AXUIElementSetMessagingTimeout(root, 0.4)
        let cancel = AXUIElementPerformAction(root, kAXCancelAction as CFString)
        guard cancel == .success || offscreenFrame(opened, owner: window.pid) == nil else { return nil }
        return commands
    }

    static func perform(_ choice: Command, entry: MenuBarEntry) -> Bool {
        let pid = entry.owner.pid
        var owner: pid_t = 0
        guard choice.enabled, !choice.title.isEmpty, choice.submenu.isEmpty,
              NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == entry.owner.bundle,
              let id = entry.windowID, StatusWindow.read(id, owner: pid) != nil,
              AXUIElementGetPid(choice.element, &owner) == .success, owner == pid,
              value(choice.element, kAXTitleAttribute) as? String == choice.title,
              value(choice.element, kAXEnabledAttribute) as? Bool == true else { return false }
        AXUIElementSetMessagingTimeout(choice.element, 0.4)
        let result = AXUIElementPerformAction(choice.element, kAXPressAction as CFString)
        // A modal command can keep its caller waiting after it has run.
        // Never replay the selection on timeout.
        return result == .success || result == .cannotComplete
    }

    @MainActor
    final class Picker: NSObject {
        private var selected: Command?

        @objc private func testSelection(_ timer: Timer) {
            guard let menu = timer.userInfo as? NSMenu else { return }
            menu.performActionForItem(at: 0)
            menu.cancelTracking()
        }

        @objc private func choose(_ item: NSMenuItem) {
            selected = item.representedObject as? Command
        }

        private func makeMenu(_ commands: [Command]) -> NSMenu {
            let menu = NSMenu()
            menu.autoenablesItems = false
            for command in commands {
                if command.title.isEmpty { menu.addItem(.separator()); continue }
                let item = NSMenuItem(title: command.title, action: nil, keyEquivalent: "")
                item.isEnabled = command.enabled
                if !command.mark.isEmpty { item.state = command.mark == "–" ? .mixed : .on }
                if command.submenu.isEmpty {
                    item.representedObject = command
                    item.target = self
                    item.action = #selector(choose)
                } else {
                    item.submenu = makeMenu(command.submenu)
                }
                menu.addItem(item)
            }
            return menu
        }

        func present(_ commands: [Command], at point: NSPoint, probe: Bool) -> Command? {
            let menu = makeMenu(commands)
            if probe {
                // Only the temporary diagnostic menu, never another app's UI.
                let timer = Timer(timeInterval: 0.16, target: self, selector: #selector(testSelection),
                                  userInfo: menu, repeats: false)
                RunLoop.main.add(timer, forMode: .eventTracking)
                RunLoop.main.add(timer, forMode: .common)
            }
            menu.popUp(positioning: nil, at: point, in: nil)
            return selected
        }
    }
}
