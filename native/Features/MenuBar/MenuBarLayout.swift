import Foundation

/// The placeholder exists only in the layout editor. Anchor its position
/// to an icon ID instead of a running process or a volatile column number.
struct NewIconPlacement: Equatable {
    var zone: MenuBarZone = .shown
    var after: String?

    func index(in row: [String]) -> Int {
        guard let after, let anchor = row.firstIndex(of: after) else { return 0 }
        return anchor + 1
    }
}

/// One preferences record contains a complete layout, including inactive
/// items. App PIDs, captured images and transient window numbers stay local.
struct MenuBarProfile: Equatable {
    var layout: MenuBarLayout
    var compatibility: Set<String>
    var placement: NewIconPlacement

    init(layout: MenuBarLayout, compatibility: Set<String>, placement: NewIconPlacement = .init()) {
        self.layout = layout
        self.compatibility = compatibility
        self.placement = placement
    }

    init?(_ snapshot: [String: [String]]?) {
        guard let snapshot, let folded = snapshot["folded"], let shown = snapshot["shown"] else { return nil }
        let zone = snapshot["newZone"]?.first.flatMap(MenuBarZone.init(rawValue:)) ?? .shown
        self.init(layout: .init(folded: folded, shown: shown, hidden: Set(snapshot["hidden"] ?? [])),
                  compatibility: Set(snapshot["compatibility"] ?? []),
                  placement: .init(zone: zone, after: snapshot["newAfter"]?.first))
    }

    var snapshot: [String: [String]] {
        ["folded": layout.folded, "shown": layout.shown, "hidden": layout.hidden.sorted(),
         "compatibility": compatibility.sorted(), "newZone": [placement.zone.rawValue],
         "newAfter": placement.after.map { [$0] } ?? []]
    }
}

/// Stable preference IDs are separate from WindowServer's transient positions.
/// In particular, an item being used from the shelf is still a folded item.
struct MenuBarLayout: Equatable {
    private(set) var folded: [String]
    private(set) var shown: [String]
    // The system has only two physical positions. Keep panel membership
    // separately so changing between Folded and Always Hidden needs no drag.
    private(set) var hidden: Set<String>

    init(folded: [String], shown: [String], hidden: Set<String> = []) {
        var seen = Set<String>()
        self.folded = folded.filter {
            $0 != MenuBarEntry.shelfID && !MenuBarEntry.isFixedSystemItem($0) && seen.insert($0).inserted
        }
        self.shown = shown.filter { !MenuBarEntry.isFixedSystemItem($0) && seen.insert($0).inserted }
        self.hidden = hidden.intersection(self.folded)
    }

    var ids: [String] { folded + shown }

    func row(_ zone: MenuBarZone) -> [String] {
        switch zone {
        case .shown: return shown
        case .folded: return folded.filter { !hidden.contains($0) }
        case .hidden: return folded.filter(hidden.contains)
        }
    }

    /// Preserve every saved slot, including apps that are currently closed.
    /// A temporary AX entry without a real status window is not a new icon.
    mutating func register(_ items: [MenuBarEntry], at placement: NewIconPlacement) -> Set<String> {
        var known = Set(ids)
        let incoming = items.compactMap { item -> String? in
            guard item.windowID != nil, !item.isShelf, !item.isStar, !item.isNewItemMarker,
                  !MenuBarEntry.isFixedSystemItem(item.id), known.insert(item.id).inserted else { return nil }
            return item.id
        }
        guard !incoming.isEmpty else { return [] }
        var target = row(placement.zone)
        target.insert(contentsOf: incoming, at: placement.index(in: target))
        switch placement.zone {
        case .shown: shown = target
        case .folded: folded = target + row(.hidden)
        case .hidden:
            folded = row(.folded) + target
            hidden.formUnion(incoming)
        }
        return Set(incoming)
    }

    func returningIDs(from old: [String: MenuBarEntry], to fresh: [MenuBarEntry]) -> Set<String> {
        let saved = Set(ids)
        return Set(fresh.compactMap { item -> String? in
            guard saved.contains(item.id), let window = item.windowID else { return nil }
            let previous = old[item.id]
            return previous?.owner.pid != item.owner.pid || previous?.windowID != window ? item.id : nil
        })
    }

    init(items: [MenuBarEntry]) {
        self.init(folded: items.filter { $0.zone == .folded }.map(\.id) + items.filter { $0.zone == .hidden }.map(\.id),
                  shown: items.filter { !$0.folded }.map(\.id),
                  hidden: Set(items.filter { $0.zone == .hidden }.map(\.id)))
    }

    // Keep the draft independent of AX scans and the lifetime of status
    // windows. Resolve images, owners and window numbers from the live list.
    func preview(in items: [MenuBarEntry]) -> [MenuBarEntry] {
        let live = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        let known = Set(ids)
        func row(_ ids: [String], folded: Bool) -> [MenuBarEntry] {
            var result = ids.compactMap { id -> MenuBarEntry? in
                guard var item = live[id] else { return nil }
                item.folded = folded
                item.alwaysHidden = hidden.contains(id)
                return item
            }
            for (index, item) in items.filter({ $0.folded == folded }).enumerated() where !known.contains(item.id) {
                result.insert(item, at: min(index, result.count))
            }
            return result
        }
        return row(folded, folded: true) + row(shown, folded: false)
    }

    mutating func record(_ items: [MenuBarEntry], preserving missing: Set<String> = []) {
        // Assign only the slots belonging to running, resolved apps. A quit
        // or a partial accessibility scan must not erase the other slots.
        let live = items.filter { !missing.contains($0.id) && !MenuBarEntry.isFixedSystemItem($0.id) }
        let present = Set(live.map(\.id))
        func merge(_ order: [String], folded: Bool) -> [String] {
            var remaining = live.filter { $0.folded == folded }.map(\.id).makeIterator()
            var result = order.compactMap { present.contains($0) ? remaining.next() : $0 }
            result.append(contentsOf: remaining)
            return result
        }
        folded = merge(folded, folded: true)
        shown = merge(shown, folded: false)
        hidden.subtract(present)
        hidden.formUnion(live.filter { $0.zone == .hidden }.map(\.id))
    }

    func ordered(_ items: [MenuBarEntry]) -> [MenuBarEntry] {
        let rank = Dictionary(uniqueKeysWithValues: folded.enumerated().map { ($1, $0) })
        let entries = items.map { item -> MenuBarEntry in
            var entry = item
            if !item.folded || rank[item.id] != nil { entry.alwaysHidden = item.folded && hidden.contains(item.id) }
            return entry
        }
        return entries.sorted {
            if $0.folded != $1.folded { return $0.folded }
            if $0.folded {
                let lhs = rank[$0.id] ?? Int.max, rhs = rank[$1.id] ?? Int.max
                if lhs != rhs { return lhs < rhs }
            }
            let lhs = $0.frame?.midX ?? .greatestFiniteMagnitude
            let rhs = $1.frame?.midX ?? .greatestFiniteMagnitude
            return lhs == rhs ? $0.id < $1.id : lhs < rhs
        }
    }

    // Work outwards from a visible anchor. When the ellipsis itself was
    // dragged, anchor to a stationary icon so only the ellipsis has to move.
    func restoration(in items: [MenuBarEntry], pending: Set<String>) -> [(String, MenuBarDestination)] {
        let known = Set(items.compactMap { $0.windowID == nil ? nil : $0.id })
        var row = items.filter { !$0.folded }.map(\.id)
        var moves = [(String, MenuBarDestination)]()
        var counts = [MenuBarZone: Int]()
        for id in folded where known.contains(id) {
            let zone: MenuBarZone = hidden.contains(id) ? .hidden : .folded
            let index = counts[zone, default: 0]
            counts[zone] = index + 1
            guard pending.contains(id) else { continue }
            guard let old = row.firstIndex(of: id) else { continue }
            row.remove(at: old)
            moves.append((id, .init(zone: zone, index: index)))
        }
        let order = shown.filter(known.contains)
        let shelf = MenuBarEntry.shelfID
        guard let shelfIndex = order.firstIndex(of: shelf) else { return moves }
        let managed = Set(order)
        func place(_ id: String, beside anchor: String, before: Bool) {
            guard pending.contains(id), let edge = row.firstIndex(of: anchor) else { return }
            let current = row.firstIndex(of: id)
            if let current, (current < edge) == before,
               !row[(min(current, edge) + 1)..<max(current, edge)].contains(where: managed.contains) { return }
            if let current { row.remove(at: current) }
            guard let position = row.firstIndex(of: anchor) else { return }
            let slot = position + (before ? 0 : 1)
            row.insert(id, at: slot)
            moves.append((id, .init(folded: false, index: slot)))
        }
        var pivot = shelfIndex
        if pending.contains(shelf) {
            // On relaunch every ID is pending. If just the entrance differs,
            // move it directly instead of shifting all the icons it crossed.
            if order.count > 1, row.filter({ managed.contains($0) && $0 != shelf }) == order.filter({ $0 != shelf }) {
                let anchor = shelfIndex == 0 ? order[1] : order[shelfIndex - 1]
                place(shelf, beside: anchor, before: shelfIndex == 0)
                return moves
            }
            let visible = Set(row)
            pivot = order.firstIndex { visible.contains($0) && !pending.contains($0) } ?? shelfIndex
        }
        for i in order.indices.prefix(pivot).reversed() { place(order[i], beside: order[i + 1], before: true) }
        for i in order.indices.dropFirst(pivot + 1) { place(order[i], beside: order[i - 1], before: false) }
        return moves
    }
}
