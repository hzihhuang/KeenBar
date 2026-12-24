import AppKit
import ApplicationServices

/// The status window ID is stable during reordering. Accessibility positions
/// can lag behind the window server, especially while opening the divider.
struct StatusWindow {
    let id: CGWindowID
    let pid: pid_t
    let frame: CGRect
    let visible: Bool

    // After tracking an offscreen menu AppKit may leave IsOnscreen set
    // even though the status window is still thousands of points away.
    static func intersectsDisplay(_ rect: CGRect) -> Bool {
        var count: UInt32 = 0
        var display = CGDirectDisplayID()
        return CGGetDisplaysWithRect(rect, 1, &display, &count) == .success && count > 0
    }

    static func snapshot(owner: pid_t? = nil, ids: [CGWindowID] = []) -> [StatusWindow] {
        // .optionIncludingWindow can omit a status window behind the
        // separator. Ask for its description by number, including offscreen.
        // CoreGraphics expects raw window IDs in this array, not NSNumbers.
        var subset: [[String: Any]]?
        if !ids.isEmpty, !ids.contains(kCGNullWindowID) {
            var raw = ids.map { UnsafeRawPointer(bitPattern: UInt($0)) }
            if let list = CFArrayCreate(nil, &raw, ids.count, nil),
               let records = CGWindowListCreateDescriptionFromArray(list) as? [[String: Any]],
               records.count == ids.count { subset = records }
        }
        let windows = subset ?? (CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? [])
        let level = Int(CGWindowLevelForKey(.statusWindow))
        return windows.compactMap { info in
            guard info[kCGWindowLayer as String] as? Int == level,
                  let id = info[kCGWindowNumber as String] as? CGWindowID,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, owner == nil || pid == owner,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds),
                  frame.width > 0, frame.height > 0, frame.height <= 64 else { return nil }
            let visible = info[kCGWindowIsOnscreen as String] as? Bool == true && intersectsDisplay(frame)
            return Self(id: id, pid: pid, frame: frame, visible: visible)
        }
    }

    static func read(_ id: CGWindowID, owner: pid_t) -> StatusWindow? {
        snapshot(owner: owner, ids: [id]).first { $0.id == id }
    }

    @MainActor static func number(_ item: NSStatusItem?) -> CGWindowID? {
        guard let number = item?.button?.window?.windowNumber, number > 0 else { return nil }
        return CGWindowID(number)
    }

    static func match(_ entry: MenuBarEntry, in windows: [Self]) -> Self? {
        let owned = windows.filter { $0.pid == entry.owner.pid && $0.frame.width < 1500 }
        // Never click whatever happens to occupy a stale item's last frame.
        if let id = entry.windowID { return owned.first(where: { $0.id == id }) }
        if let rect = entry.frame {
            let center = CGPoint(x: rect.midX, y: rect.midY)
            if let hit = owned.first(where: { $0.frame.contains(center) }) { return hit }
        }
        if !entry.owner.system && owned.count == 1 && entry.single { return owned.first }
        return nil
    }
}

@MainActor
enum MenuBarMover {
    private static let eventTag: Int64 = 0x514C4D454E55
    static func isManaged(_ event: NSEvent) -> Bool {
        event.cgEvent?.getIntegerValueField(.eventSourceUserData) == eventTag
    }
    // WindowServer annotates session events with a window-local position.
    // Process-directed events need both coordinates at creation time.
    private typealias SetLocalPoint = @convention(c) (CGEvent, CGPoint) -> Void
    private static let setLocalPoint: SetLocalPoint? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventSetWindowLocation") else { return nil }
        return unsafeBitCast(symbol, to: SetLocalPoint.self)
    }()
    private static var needsSession = Set<CGWindowID>()
    static var supportsDirectClick: Bool { setLocalPoint != nil }
    static func usesSession(for id: CGWindowID) -> Bool {
        setLocalPoint == nil || needsSession.contains(id)
    }
    enum Result: String {
        case placed, unavailable, rejected, interrupted
    }

    static var canInteract: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              session[kCGSessionOnConsoleKey as String] as? Bool == true,
              session["CGSSessionScreenIsLocked"] as? Bool != true else { return false }
        return AXIsProcessTrusted()
    }

    private static func event(_ type: CGEventType, source: CGEventSource, at point: CGPoint,
                              target: StatusWindow, owner: pid_t) -> CGEvent? {
        let right = type == .rightMouseDown || type == .rightMouseUp
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point,
                                  mouseButton: right ? .right : .left) else { return nil }
        event.flags = []
        let window = target.id
        event.setIntegerValueField(.eventSourceUserData, value: eventTag)
        event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(owner))
        event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window))
        event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window))
        // AppKit's event window number is distinct from the two hit-test fields.
        if let number = CGEventField(rawValue: 0x33) { event.setIntegerValueField(number, value: Int64(window)) }
        setLocalPoint?(event, CGPoint(x: point.x - target.frame.minX, y: point.y - target.frame.minY))
        return event
    }

    // Core Graphics can clamp either half of an offscreen drag, and
    // AppKit can reposition the pointer again when the reorder finishes.
    // Always restore the saved position on completion of the event pair.
    // Reconcile a later system adjustment only if there was no mouse motion.
    private struct Pointer {
        let origin: CGPoint
        let started = ProcessInfo.processInfo.systemUptime
        init?() {
            guard let point = CGEvent(source: nil)?.location else { return nil }
            origin = point
        }

        var movedByUser: Bool {
            let elapsed = ProcessInfo.processInfo.systemUptime - started
            return CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .mouseMoved) < elapsed
        }

        func restore(after event: CGEvent) {
            guard let current = CGEvent(source: nil)?.location, current != origin else { return }
            let target = event.location
            // A session event aimed beyond the left edge gets clipped to
            // the top-left of a display. Correct that landing even if the
            // user was still moving when they released the settings tile.
            let injected = abs(current.y - target.y) <= 2 &&
                (abs(current.x - target.x) <= 2 || (target.x < 0 && abs(current.x) <= 2))
            guard injected || !movedByUser else { return }
            CGWarpMouseCursorPosition(origin)
        }

        func post(_ event: CGEvent) {
            // Keep these adjacent. A process post or a position read between
            // them leaves the pointer at the drag destination for a frame.
            event.post(tap: .cgSessionEventTap)
            CGWarpMouseCursorPosition(origin)
        }
    }

    private static func deliver(_ down: CGEvent, _ up: CGEvent, owner: pid_t, drag: Bool, session: Bool) async -> Bool {
        up.setIntegerValueField(.mouseEventNumber, value: down.getIntegerValueField(.mouseEventNumber))
        down.setDoubleValueField(.mouseEventPressure, value: 1)
        up.setDoubleValueField(.mouseEventPressure, value: 0)
        // Send mouse-up even if our own status button enters menu tracking.
        // Bound cursor shielding to the event pair, never the menu's lifetime.
        return await Task.detached(priority: .userInitiated) {
            var pointer = session ? Pointer() : nil
            if session && pointer == nil { return false }
            var display = CGMainDisplayID()
            if let pointer { CGGetDisplaysWithPoint(pointer.origin, 1, &display, nil) }
            if session && CGDisplayHideCursor(display) != .success { return false }
            defer {
                pointer?.restore(after: up)
                if session { CGDisplayShowCursor(display) }
            }
            func post(_ event: CGEvent) {
                pointer?.post(event)
                if !session || drag { event.postToPid(owner) }
                pointer?.restore(after: event)
            }
            post(down)
            if drag {
                if let before = pointer {
                    for delay in [400, 1100, 3000, 6000] {
                        try? await Task.sleep(for: .microseconds(delay))
                        before.restore(after: down)
                    }
                    // Never adopt the synthetic down coordinate as the up
                    // origin. Only physical motion establishes a new origin.
                    if before.movedByUser { pointer = Pointer() ?? before }
                } else {
                    try? await Task.sleep(for: .milliseconds(11))
                }
            }
            up.timestamp = DispatchTime.now().uptimeNanoseconds
            post(up)
            if let pointer {
                for delay in [400, 1100, 3000, 8000] {
                    try? await Task.sleep(for: .microseconds(delay))
                    pointer.restore(after: up)
                }
            }
            return true
        }.value
    }

    static func click(_ live: StatusWindow, button: CGMouseButton, option: Bool, directAt anchor: CGPoint? = nil) async -> Bool {
        let owner = live.pid, id = live.id
        guard canInteract, NSEvent.pressedMouseButtons == 0,
              anchor == nil ? live.visible : (!live.visible && setLocalPoint != nil && owner != getpid()),
              let source = CGEventSource(stateID: .hidSystemState),
              let main = NSScreen.screens.first else { return false }
        let center = anchor ?? CGPoint(x: live.frame.midX, y: live.frame.midY)
        guard NSScreen.screens.contains(where: { screen in
            if anchor != nil { return screen.frame.contains(CGPoint(x: center.x, y: main.frame.maxY - center.y)) }
            let offset = screen.frame.maxY - (main.frame.maxY - center.y)
            return offset > 0 && offset <= max(28, screen.safeAreaInsets.top) &&
                center.x > screen.frame.minX && center.x < screen.frame.maxX
        }) else { return false }
        source.localEventsSuppressionInterval = 0
        let right = button == .right
        guard let down = event(right ? .rightMouseDown : .leftMouseDown, source: source, at: center, target: live, owner: owner),
              let up = event(right ? .rightMouseUp : .leftMouseUp, source: source, at: center, target: live, owner: owner)
        else { return false }
        down.setIntegerValueField(.mouseEventClickState, value: 1)
        up.setIntegerValueField(.mouseEventClickState, value: 1)
        if option { down.flags = .maskAlternate; up.flags = .maskAlternate }
        if anchor != nil {
            // Global coordinates describe the user's click. Only the target
            // process receives the event, with its status button hit locally.
            let local = CGPoint(x: live.frame.width / 2, y: live.frame.height / 2)
            setLocalPoint?(down, local)
            setLocalPoint?(up, local)
        }
        guard let current = StatusWindow.read(id, owner: owner), current.visible == live.visible,
              current.frame == live.frame else { return false }
        return await deliver(down, up, owner: owner, drag: false, session: anchor == nil && setLocalPoint == nil)
    }

    static func returnToShelf(_ id: CGWindowID, owner: pid_t, divider: CGWindowID,
                              allowed: () -> Bool) async -> Result {
        // A menu can be dismissed by holding the mouse down. Do not drag
        // while the user is interacting or immediately after menu tracking.
        var attempts = 0
        for pass in 0..<30 {
            guard allowed() else { return .interrupted }
            if NSEvent.pressedMouseButtons == 0,
               CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .mouseMoved) >= 0.045 {
                let result = await place(id, owner: owner, beside: divider, left: true, activating: true, allowed: allowed)
                if result == .placed || result == .interrupted { return result }
                if result == .rejected {
                    attempts += 1
                    if attempts == 2 { return .rejected }
                }
            }
            // Check for mouse-up promptly while a second shelf click is
            // being handled. Back off if a physical drag is still in progress.
            try? await Task.sleep(for: .milliseconds(pass < 15 ? 12 : 95))
        }
        return .unavailable
    }

    static func place(_ id: CGWindowID, owner: pid_t, beside target: CGWindowID,
                      targetOwner: pid_t = getpid(), left: Bool, boundary: CGWindowID? = nil,
                      activating: Bool = false, allowed: () -> Bool) async -> Result {
        guard allowed(), canInteract, id != target else { return .interrupted }
        let markerID = boundary ?? target
        let ids = target == markerID ? [id, target] : [id, target, markerID]
        func positions() -> (StatusWindow, StatusWindow, StatusWindow)? {
            let windows = StatusWindow.snapshot(ids: ids)
            guard let source = windows.first(where: { $0.id == id && $0.pid == owner }),
                  let edge = windows.first(where: { $0.id == target && $0.pid == targetOwner }),
                  let divider = windows.first(where: { $0.id == markerID && $0.pid == getpid() }),
                  abs(source.frame.midY - edge.frame.midY) < 6, abs(edge.frame.midY - divider.frame.midY) < 6,
                  divider.visible || divider.frame.width >= 1000,
                  boundary == nil || (edge.visible && edge.frame.minX >= divider.frame.maxX - 1)
            else { return nil }
            return (source, edge, divider)
        }
        guard let (original, marker, divider) = positions() else { return .unavailable }
        let hiding = boundary == nil && left
        let folded = divider.frame.width >= 1000
        func placed(_ moved: StatusWindow, _ anchor: StatusWindow, _ separator: StatusWindow) -> Bool {
            guard moved.frame.width > 1, moved.visible || (folded && hiding) else { return false }
            if !hiding && moved.frame.minX < separator.frame.maxX - 1 { return false }
            return left ? moved.frame.maxX <= anchor.frame.minX + 1 : moved.frame.minX >= anchor.frame.maxX - 1
        }
        if placed(original, marker, divider) { return .placed }
        guard original.visible || (folded && !hiding && original.frame.maxX <= divider.frame.minX + 1)
        else { return .unavailable }

        let from = CGPoint(x: original.frame.midX, y: original.frame.midY)
        // The divider's trailing edge slides left by the width of the new
        // item as AppKit makes room. Stay inside the divider throughout the
        // animation, including the spacing added by the system menu bar.
        let revealing = folded && boundary == nil && !left && original.frame.maxX <= divider.frame.minX + 1
        let firstSlot = folded && left && boundary != nil && abs(marker.frame.minX - divider.frame.maxX) < 2
        let inset = min(marker.frame.width / 4, 1)
        let x = revealing || firstSlot ? divider.frame.maxX - min(divider.frame.width / 4, original.frame.width + 48)
            : (left ? marker.frame.minX + inset : marker.frame.maxX - inset)
        let to = CGPoint(x: x, y: marker.frame.midY)
        // Never send a session event into a different display occupying the
        // off-screen coordinates of an icon or the wide separator.
        let offscreen = folded && (hiding || original.frame.maxX <= divider.frame.minX + 1)
        let blocked: NSEvent.ModifierFlags = activating ? [.shift, .command] : [.control, .option, .shift, .command]
        let useSession = usesSession(for: id)
        for session in useSession ? [true] : [false, true] {
            if session && !activating {
                // Never start a session drag on top of physical pointer input.
                for _ in 0..<90 {
                    guard allowed() else { return .interrupted }
                    if NSEvent.pressedMouseButtons == 0,
                       CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .mouseMoved) >= 0.065 { break }
                    try? await Task.sleep(for: .milliseconds(15))
                }
                guard CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .mouseMoved) >= 0.065
                else { return .unavailable }
            }
            guard allowed(), canInteract, NSEvent.pressedMouseButtons == 0,
                  NSEvent.modifierFlags.intersection(blocked).isEmpty,
                  let (current, anchor, separator) = positions() else { return .unavailable }
            if placed(current, anchor, separator) { return .placed }
            guard current.frame == original.frame, anchor.frame == marker.frame, separator.frame == divider.frame,
                  let source = CGEventSource(stateID: .hidSystemState) else { return .unavailable }
            if session && offscreen {
                guard let main = NSScreen.screens.first else { return .unavailable }
                let outside = hiding ? to : from
                if NSScreen.screens.contains(where: {
                    $0.frame.contains(CGPoint(x: outside.x, y: main.frame.maxY - outside.y))
                }) { return .unavailable }
            }
            source.localEventsSuppressionInterval = 0
            guard let down = event(.leftMouseDown, source: source, at: from, target: current, owner: owner),
                  let up = event(.leftMouseUp, source: source, at: to, target: firstSlot ? separator : anchor, owner: owner) else {
                return .unavailable
            }
            down.flags = .maskCommand
            guard await deliver(down, up, owner: owner, drag: true, session: session) else { return .unavailable }
            var confirmed: CGRect?
            for attempt in 0..<(session ? 19 : 6) {
                guard allowed() else { return .interrupted }
                if let (moved, edge, separator) = positions(), placed(moved, edge, separator) {
                    if confirmed == moved.frame {
                        if session {
                            if needsSession.count >= 128 { needsSession.removeAll() }
                            needsSession.insert(id)
                        }
                        return .placed
                    }
                    confirmed = moved.frame
                } else { confirmed = nil }
                try? await Task.sleep(for: .milliseconds(attempt < 6 ? 9 : 28))
            }
        }
        return .rejected
    }
}
