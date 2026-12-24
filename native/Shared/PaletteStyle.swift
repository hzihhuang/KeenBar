import AppKit

extension NSColor {
    static func qilan(_ light: Int, _ dark: Int) -> NSColor {
        NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(
                srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: 1)
        }
    }
    static let paper = qilan(0xfbfaff, 0x292730)
    static let violet = qilan(0x7857bd, 0xbdabff)
    static let selectedWash = qilan(0xe6e1f3, 0x464055)
    static let ink = qilan(0x252232, 0xf7f6fc)
    static let detailInk = qilan(0x676272, 0xc9c5d5)
}

class PaletteBackground: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let colors = [NSColor.qilan(0xf7eef9, 0x26202e), .qilan(0xf5f4fa, 0x25252e), .qilan(0xe7e2f4, 0x312c40)]
        NSGradient(colors: colors)?.draw(in: bounds, angle: 42)
    }
}

final class PaletteRow: NSTableRowView {
    // PaletteSelectionTrack paints one continuous highlight beneath the rows.
    override func drawSelection(in dirtyRect: NSRect) {}
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
}

final class PaletteCell: NSTableCellView {
    let order = NSTextField(labelWithString: "")
    let icon = NSImageView()
    let pin = NSImageView()
    let title = NSTextField(labelWithString: "")
    let trailing = NSTextField(labelWithString: "")
    let copyItem = NSButton()
    let favorite = NSButton()
    let remove = NSButton()
    var manage = false
    var header = false
    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 8
        order.font = .monospacedDigitSystemFont(ofSize: 12, weight: .bold)
        order.textColor = .violet
        order.alignment = .center
        addSubview(order)
        for button in [copyItem, favorite, remove] { button.isBordered = false }
        title.lineBreakMode = .byTruncatingTail
        title.maximumNumberOfLines = 1
        trailing.font = .systemFont(ofSize: 12)
        trailing.textColor = .detailInk
        icon.contentTintColor = .detailInk
        copyItem.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: L("复制"))
        copyItem.toolTip = L("复制")
        remove.toolTip = L("删除")
        remove.image = NSImage(systemSymbolName: "trash", accessibilityDescription: L("删除"))
        remove.contentTintColor = .systemRed
        pin.image = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: L("已置顶"))
        pin.contentTintColor = .violet
        pin.isHidden = true
        [icon, title, trailing, pin, copyItem, favorite, remove].forEach(addSubview)
    }
    required init?(coder: NSCoder) { nil }
    override func layout() {
        super.layout()
        let y = bounds.midY
        copyItem.isHidden = !manage
        favorite.isHidden = !manage
        remove.isHidden = !manage
        order.frame = NSRect(x: 7, y: y - 9, width: 34, height: 18)
        icon.isHidden = header || !order.isHidden
        icon.frame = NSRect(x: 13, y: y - 11, width: 22, height: 22)
        let right = bounds.width - (manage ? 108 : 14)
        let time = trailing.stringValue.isEmpty ? 0 : trailing.intrinsicContentSize.width + 12
        trailing.frame = NSRect(x: right - time, y: y - 9, width: time, height: 18)
        pin.frame = NSRect(x: right - time - 19, y: y - 7, width: 14, height: 14)
        trailing.alignment = .right
        let x: CGFloat = header ? 10 : 45
        title.frame = NSRect(x: x, y: y - 9, width: max(1, right - time - x - (pin.isHidden ? 0 : 22)), height: 18)
        copyItem.frame = NSRect(x: bounds.width - 100, y: y - 14, width: 28, height: 28)
        favorite.frame = NSRect(x: bounds.width - 68, y: y - 14, width: 28, height: 28)
        remove.frame = NSRect(x: bounds.width - 36, y: y - 14, width: 28, height: 28)
    }
}
