import AppKit
import ApplicationServices

enum MenuBarZone: String, CaseIterable {
    case shown, folded, hidden
}

struct MenuBarEntry: Identifiable {
    static let starID = "KeenBarMain"
    static let shelfID = "KeenBarShelf"
    static let newItemID = "KeenBarNewItemPosition"
    var isNewItemMarker: Bool { id == Self.newItemID }
    var isShelf: Bool { id == Self.shelfID }
    var isStar: Bool { id == Self.starID }

    func canMove(to zone: MenuBarZone) -> Bool {
        !isShelf || zone == .shown
    }

    // Control Center also hosts Wi-Fi, Sound and other movable extras.
    // Match the individual system button, never the whole host process.
    static func isFixedSystemItem(_ id: String, label: String? = nil) -> Bool {
        let parts = id.lowercased().split(separator: "/", maxSplits: 2)
        guard let bundle = parts.first else { return false }
        if bundle == "com.apple.menuextra.clock" { return true }
        guard bundle == "com.apple.controlcenter" || bundle == "com.apple.systemuiserver" else { return false }
        let key = parts.count > 1 ? String(parts[1]) : ""
        if key.contains("clock") || key.hasSuffix(".datetime") { return true }
        if let token = key.split(separator: ".").last, token == "controlcenter" || token == "controlcentre" { return true }
        guard key.hasPrefix("slot-"), let label else { return false }
        return ["clock", "date & time", "时钟", "時鐘", "日期与时间", "日期與時間",
                "control center", "control centre", "controlcenter", "控制中心"].contains(label.lowercased())
    }

    let id: String
    let owner: Owner
    let title: String
    var frame: CGRect?
    var windowID: CGWindowID?
    let single: Bool
    let symbol: String?
    var folded = false
    var preview: NSImage?
    // Both non-visible zones share a single physical divider.
    var alwaysHidden = false
    var zone: MenuBarZone { folded ? (alwaysHidden ? .hidden : .folded) : .shown }

    struct Owner {
        let pid: pid_t
        let bundle: String
        let name: String
        let url: URL?

        var system: Bool {
            bundle == "com.apple.controlcenter" || bundle == "com.apple.systemuiserver"
        }

        @MainActor static func running() -> [Self] {
            let ownPID = ProcessInfo.processInfo.processIdentifier
            return NSWorkspace.shared.runningApplications.compactMap { app in
                guard !app.isTerminated, app.processIdentifier > 0, app.processIdentifier != ownPID,
                      let bundle = app.bundleIdentifier, let name = app.localizedName,
                      app.activationPolicy != .prohibited || app.bundleURL?.pathExtension == "app"
                else { return nil }
                return Self(pid: app.processIdentifier, bundle: bundle, name: name, url: app.bundleURL)
            }
        }
    }

    @MainActor func image(_ cache: AppIconCache) -> NSImage? {
        if let preview { return preview }
        if let symbol, let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: title) { return icon }
        if let url = owner.url { return cache.icon(at: url) }
        return NSImage(systemSymbolName: "menubar.rectangle", accessibilityDescription: title)
    }
}

/// A destination is indexed within one row, after removing the source.
/// Both the live preview and the committed move use this same convention.
struct MenuBarDestination: Equatable {
    let zone: MenuBarZone
    let index: Int
    var folded: Bool { zone != .shown }

    init(zone: MenuBarZone, index: Int) {
        self.zone = zone
        self.index = index
    }

    init(folded: Bool, index: Int) {
        self.init(zone: folded ? .folded : .shown, index: index)
    }

    func applying(_ item: MenuBarEntry, to entries: [MenuBarEntry]) -> [MenuBarEntry] {
        guard item.canMove(to: zone) else { return entries }
        let others = entries.filter { $0.id != item.id }
        var moved = item
        moved.folded = folded
        moved.alwaysHidden = zone == .hidden
        return [MenuBarZone.folded, .hidden, .shown].flatMap { section -> [MenuBarEntry] in
            var row = others.filter { $0.zone == section }
            if zone == section { row.insert(moved, at: min(max(0, index), row.count)) }
            return row
        }
    }

    static func drop(at point: CGPoint, in zone: MenuBarZone, item: MenuBarEntry,
                     entries: [MenuBarEntry], frames: [String: CGRect]) -> Self {
        let row = entries.filter { $0.zone == zone }
        let cells = row.enumerated().compactMap { index, cell in
            frames[cell.id].map { (index, $0) }
        }
        guard let last = cells.last,
              let nearest = cells.min(by: { abs($0.1.midY - point.y) < abs($1.1.midY - point.y) }) else {
            return Self(zone: zone, index: row.count)
        }
        let line = cells.filter { abs($0.1.midY - nearest.1.midY) < 2 }
        if item.zone == zone {
            // A row's measured slots never move during the drag. The nearest
            // slot wins in either direction, including the gaps between tiles.
            let cell = line.min { abs($0.1.midX - point.x) < abs($1.1.midX - point.x) }
            return Self(zone: zone, index: point.y > last.1.maxY + 4 ? last.0 : cell?.0 ?? nearest.0)
        }
        var slot = line.first(where: { point.x < $0.1.midX })?.0 ?? ((line.last?.0 ?? nearest.0) + 1)
        if point.y > last.1.maxY + 4 { slot = row.count }
        return Self(zone: zone, index: slot)
    }
}

/// Accessibility requests may block in another process. Use a background queue and
/// rediscover the target at invocation time instead of keeping stale AX handles.
enum MenuBarIndex {
    private static func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else { return nil }
        return result
    }

    private static func frame(_ item: AXUIElement) -> CGRect? {
        var point = CGPoint.zero, size = CGSize.zero
        guard let p = value(item, kAXPositionAttribute), CFGetTypeID(p) == AXValueGetTypeID(),
              let s = value(item, kAXSizeAttribute), CFGetTypeID(s) == AXValueGetTypeID(),
              AXValueGetValue(p as! AXValue, .cgPoint, &point),
              AXValueGetValue(s as! AXValue, .cgSize, &size),
              point.x.isFinite, point.y.isFinite, size.width > 0, size.height > 0 else { return nil }
        return CGRect(origin: point, size: size)
    }

    private static let symbols: [(String, String)] = [
        ("wifi", "wifi"),
        ("bluetooth", "antenna.radiowaves.left.and.right"),
        ("battery", "battery.75percent"),
        ("sound", "speaker.wave.2"),
        ("focus", "moon"),
        ("display", "display"),
        ("nowplaying", "play.circle"),
        ("airdrop", "antenna.radiowaves.left.and.right"),
        ("spotlight", "magnifyingglass"),
        ("screenmirroring", "rectangle.on.rectangle"),
        ("inputmethod", "keyboard"),
    ]

    // The app name of several independent status items is "Control Center".
    // Use the extra's own name even in a disabled preview with no AX data.
    static func systemExtra(_ id: String) -> (title: String, symbol: String)? {
        let parts = id.lowercased().split(separator: "/", maxSplits: 2)
        if parts.first == "com.apple.textinputmenuagent" { return (L("输入法"), "keyboard") }
        guard parts.count > 1, parts[0] == "com.apple.controlcenter" || parts[0] == "com.apple.systemuiserver",
              let token = parts[1].split(separator: ".").last.map(String.init),
              let pair = symbols.first(where: { token.contains($0.0) }) else { return nil }
        switch pair.0 {
        case "wifi": return ("Wi-Fi", pair.1)
        case "sound": return (L("声音"), pair.1)
        case "bluetooth": return (L("蓝牙"), pair.1)
        case "battery": return (L("电池"), pair.1)
        case "focus": return (L("专注模式"), pair.1)
        case "display": return (L("显示器"), pair.1)
        case "nowplaying": return (L("正在播放"), pair.1)
        case "airdrop": return (L("隔空投送"), pair.1)
        case "spotlight": return (L("聚焦"), pair.1)
        case "screenmirroring": return (L("屏幕镜像"), pair.1)
        case "inputmethod": return (L("输入法"), pair.1)
        default: return nil
        }
    }

    private static func entries(_ owner: MenuBarEntry.Owner) -> [(MenuBarEntry, AXUIElement)] {
        let app = AXUIElementCreateApplication(owner.pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        guard let extra = value(app, kAXExtrasMenuBarAttribute),
              CFGetTypeID(extra) == AXUIElementGetTypeID() else { return [] }
        let bar = extra as! AXUIElement
        AXUIElementSetMessagingTimeout(bar, 0.12)
        guard let elements = value(bar, kAXChildrenAttribute) as? [AXUIElement] else { return [] }
        var results = [(MenuBarEntry, AXUIElement)]()
        var used = [String: Int]()
        for (slot, item) in elements.prefix(80).enumerated() {
            AXUIElementSetMessagingTimeout(item, 0.12)
            guard value(item, kAXRoleAttribute) as? String == kAXMenuBarItemRole else { continue }
            let identifier = value(item, kAXIdentifierAttribute) as? String ?? ""
            let key = identifier.isEmpty || identifier.count > 120 ? "slot-\(slot)" : identifier
            let ordinal = used[key, default: 0]
            used[key] = ordinal + 1
            let id = owner.bundle + "/" + key + "/\(ordinal)"
            let label = [kAXDescriptionAttribute, kAXTitleAttribute, kAXHelpAttribute].lazy
                .compactMap { value(item, $0) as? String }
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty && $0 != owner.name }.map { String($0.prefix(64)) }
            if MenuBarEntry.isFixedSystemItem(id, label: label) { continue }
            let token = identifier.lowercased().split(separator: ".").last.map(String.init) ?? ""
            let extra = systemExtra(id)
            let title: String
            if let extra {
                title = extra.title
            } else if owner.system {
                title = label ?? (token.isEmpty ? "\(owner.name) \(slot + 1)" : token)
            } else if elements.count > 1 {
                title = owner.name + " · " + (label ?? String(slot + 1))
            } else {
                title = owner.name
            }
            let entry = MenuBarEntry(id: id, owner: owner, title: title,
                                     frame: frame(item), single: elements.count == 1, symbol: extra?.symbol)
            results.append((entry, item))
        }
        return results
    }

    static func discover(_ owners: [MenuBarEntry.Owner]) async -> [MenuBarEntry] {
        guard AXIsProcessTrusted() else { return [] }
        // Keep a slow AX owner from blocking discovery of unrelated items.
        // Preserve the original order when resolving duplicate identifiers.
        let results = await withTaskGroup(of: (Int, [MenuBarEntry]).self) { group in
            var results = Array(repeating: [MenuBarEntry](), count: owners.count)
            for (index, owner) in owners.enumerated() {
                if index >= 4, let (slot, items) = await group.next() { results[slot] = items }
                group.addTask { (index, entries(owner).map { $0.0 }) }
            }
            for await (slot, items) in group { results[slot] = items }
            return results
        }
        var seen = Set<String>()
        return results.joined().filter { seen.insert($0.id).inserted }
    }

    private static func resolve(_ target: MenuBarEntry) -> AXUIElement? {
        guard AXIsProcessTrusted(),
              NSRunningApplication(processIdentifier: target.owner.pid)?.bundleIdentifier == target.owner.bundle
        else { return nil }
        return entries(target.owner).first { $0.0.id == target.id }?.1
    }

    // NSStatusItem.menu follows the offscreen button even when the event's
    // screen position is visible. Its AXMenu is available before tracking.
    static func attachedMenu(_ target: MenuBarEntry, window: StatusWindow) -> AXUIElement? {
        let items = entries(target.owner)
        let match = items.first { $0.0.id == target.id } ??
            (target.single && items.count == 1 ? items.first : nil)
        guard let (entry, item) = match,
              entry.frame.map({ window.frame.contains(CGPoint(x: $0.midX, y: $0.midY)) }) ?? entry.single,
              let children = value(item, kAXChildrenAttribute) as? [AXUIElement] else { return nil }
        return children.first { value($0, kAXRoleAttribute) as? String == kAXMenuRole }
    }

    static func location(_ target: MenuBarEntry) -> CGRect? {
        resolve(target).flatMap(frame)
    }
}
