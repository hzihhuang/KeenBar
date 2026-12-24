import AppKit

final class HistoryFilters: NSView {
    private let source = NSPopUpButton()
    private let kind = NSPopUpButton()
    private let period = NSPopUpButton()
    private let day = NSDatePicker()
    private let resetButton = NSButton()
    private let kinds: [ClipboardHistory.Kind] = [.text, .link, .image, .video, .file]
    var onChange: (() -> Void)?
    var loadSources: (() -> [(id: String, name: String)])?

    override init(frame: NSRect) {
        super.init(frame: frame)
        source.addItem(withTitle: L("全部来源"))
        kind.addItems(withTitles: [L("全部类型")] + kinds.map(\.label))
        period.addItems(withTitles: [L("全部日期"), L("今天"), L("昨天"), L("近 7 天"), L("近 30 天"), L("指定日期")])
        day.locale = AppLanguage.current.locale
        day.datePickerElements = .yearMonthDay
        day.datePickerStyle = .textFieldAndStepper
        day.dateValue = Date()
        day.isHidden = true
        resetButton.title = L("重置")
        resetButton.bezelStyle = .rounded
        resetButton.isEnabled = false
        for (control, label) in [(source as NSControl, L("来源应用")), (kind, L("内容类型")), (period, L("复制日期")),
                                 (day, L("指定日期")), (resetButton, L("重置筛选"))] {
            control.controlSize = .small
            control.font = .systemFont(ofSize: 12)
            control.setAccessibilityLabel(label)
            control.target = self
            control.action = #selector(changed(_:))
            addSubview(control)
        }
        source.cell?.lineBreakMode = .byTruncatingTail
        NotificationCenter.default.addObserver(self, selector: #selector(updateSources),
            name: NSPopUpButton.willPopUpNotification, object: source)
    }

    required init?(coder: NSCoder) { nil }

    @objc private func updateSources() {
        let value = source.selectedItem?.representedObject as? String
        source.removeAllItems()
        source.addItem(withTitle: L("全部来源"))
        for (id, name) in loadSources?() ?? [] {
            let item = NSMenuItem(title: name, action: nil, keyEquivalent: "")
            item.representedObject = id
            item.toolTip = id
            source.menu?.addItem(item)
            if id == value { source.select(item) }
        }
        if value != nil, source.indexOfSelectedItem == 0 { changed(source) }
    }

    override func layout() {
        super.layout()
        let extra: CGFloat = day.isHidden ? 0 : 132
        let width = min(210, max(96, bounds.width - extra - 285))
        source.frame = NSRect(x: 0, y: 3, width: width, height: 25)
        kind.frame = NSRect(x: width + 6, y: 3, width: 100, height: 25)
        period.frame = NSRect(x: width + 112, y: 3, width: 104, height: 25)
        day.frame = NSRect(x: width + 222, y: 5, width: 126, height: 22)
        resetButton.frame = NSRect(x: width + 222 + extra, y: 3, width: 60, height: 25)
    }

    func reset() {
        source.selectItem(at: 0)
        kind.selectItem(at: 0)
        period.selectItem(at: 0)
        day.dateValue = Date()
        day.isHidden = true
        resetButton.isEnabled = false
        needsLayout = true
    }

    @objc private func changed(_ sender: NSControl) {
        if sender === resetButton { reset() }
        day.isHidden = period.indexOfSelectedItem != 5
        resetButton.isEnabled = !scope.isEmpty
        needsLayout = true
        onChange?()
    }

    var scope: ClipboardHistory.Filters {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let range: DateInterval?
        switch period.indexOfSelectedItem {
        case 1: range = calendar.dateInterval(of: .day, for: today)
        case 2: range = calendar.date(byAdding: .day, value: -1, to: today).flatMap { calendar.dateInterval(of: .day, for: $0) }
        case 3, 4:
            let days = period.indexOfSelectedItem == 3 ? 7 : 30
            if let start = calendar.date(byAdding: .day, value: 1 - days, to: today),
               let end = calendar.date(byAdding: .day, value: 1, to: today) {
                range = DateInterval(start: start, end: end)
            } else { range = nil }
        case 5: range = calendar.dateInterval(of: .day, for: day.dateValue)
        default: range = nil
        }
        let index = kind.indexOfSelectedItem - 1
        return .init(source: source.selectedItem?.representedObject as? String,
                     kind: kinds.indices.contains(index) ? kinds[index] : nil, dates: range)
    }
}
