import AppKit
import QuartzCore

extension PaletteView.Row {
    var motionID: String? {
        switch self {
        case .snippet(let snippet): return snippet.id.uuidString
        case .clip(let clip): return clip.id
        case .section(let title): return "section." + title
        default: return launchID
        }
    }
}

/// Only visible rows participate. The data source and the actual selection change synchronously.
@MainActor final class PaletteRowMotion {
    private static let key = "palette.row"
    private var positions = [String: CGFloat]()
    private var leaving = [PaletteDeparture]()
    private let fast: Bool

    init?(_ palette: PaletteView, replacing old: [PaletteView.Row]) {
        guard !old.isEmpty, !old.elementsEqual(palette.rows, by: { $0.motionID == $1.motionID }),
              PaletteMotion.enabled, palette.window?.isVisible == true,
              !palette.scroll.isHidden, !palette.motion.closing else { return nil }
        let now = CACurrentMediaTime()
        fast = now - palette.lastRowChange < 0.085
        palette.lastRowChange = now
        let ids = Set(palette.rows.compactMap(\.motionID))
        let viewport = palette.viewport
        for case let copy as PaletteDeparture in viewport.subviews where copy.frame.height <= 45 {
            copy.removeFromSuperview()
        }
        palette.table.enumerateAvailableRowViews { row, index in
            guard old.indices.contains(index), let id = old[index].motionID else { return }
            let box = row.convert(row.bounds, to: viewport)
            guard box.intersects(viewport.bounds) else { return }
            if ids.contains(id) {
                var y = box.minY
                if let layer = row.layer, layer.animation(forKey: Self.key) != nil,
                   let shown = layer.presentation() {
                    y += shown.position.y - layer.position.y
                }
                self.positions[id] = y
            } else if !self.fast, self.leaving.count < 12,
                      let copy = PaletteDeparture.capture(row, in: viewport) {
                self.leaving.append(copy)
            }
        }
    }

    func apply(_ palette: PaletteView) {
        palette.layoutSubtreeIfNeeded()
        palette.table.layoutSubtreeIfNeeded()
        let viewport = palette.viewport
        for copy in leaving { copy.fade(in: viewport, to: 0.985, duration: 0.11) }
        palette.table.enumerateAvailableRowViews { row, index in
            guard palette.rows.indices.contains(index), let id = palette.rows[index].motionID else { return }
            let frame = row.convert(row.bounds, to: viewport)
            guard frame.intersects(viewport.bounds), let layer = row.layer else { return }
            let delta = self.positions[id].map { $0 - frame.minY }
            let incoming = delta == nil || abs(delta ?? 0) > 165
            let offset: CGFloat = incoming ? 6 : (delta ?? 0)
            guard abs(offset) >= 0.5 else { return }
            let move = CABasicAnimation(keyPath: "position.y")
            move.isAdditive = true
            move.fromValue = offset
            move.toValue = 0
            let duration = self.fast ? 0.085 : 0.18
            move.duration = duration
            let group = CAAnimationGroup()
            group.animations = [move]
            if incoming {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = self.fast ? 0.65 : 0.18
                fade.toValue = 1
                fade.duration = duration
                group.animations?.append(fade)
            }
            group.timingFunction = CAMediaTimingFunction(controlPoints: 0.19, 0.76, 0.27, 1)
            group.duration = duration
            layer.add(group, forKey: Self.key)
        }
    }

    static func prepare(_ row: NSTableRowView) {
        row.wantsLayer = true
        row.layer?.removeAnimation(forKey: key)
    }
}
