import AppKit

extension AppDelegate {
    var pinnedLaunches: [String] { defaults.stringArray(forKey: "pinnedLaunches") ?? [] }
    var recentLaunches: [String] { defaults.stringArray(forKey: "recentLaunches") ?? [] }

    // Only stable command / application IDs belong here. Never persist an argument or query.
    func recordLaunch(_ id: String) {
        var counts = appLaunchCounts
        counts[id] = min(1_000_000, (counts[id] ?? 0) + 1)
        defaults.set(counts, forKey: "appLaunchCounts")
        defaults.set([id] + recentLaunches.filter { $0 != id }.prefix(20), forKey: "recentLaunches")
    }
}

extension PaletteView.Row {
    var launchID: String? {
        switch self {
        case .command(let id, _, _): return id
        case .app(let app): return app.id
        default: return nil
        }
    }
}

extension PaletteView {
    private static let commands: [(id: String, title: String, symbol: String, index: SearchIndex)] = [
        ("#clipboard", "剪贴板历史", "doc.on.clipboard", "clipboard history jtb"),
        ("#favorites", "剪贴板收藏", "star", "收藏夹 favorites starred"),
        ("#actions", "剪贴板快捷操作", "wand.and.stars", "快捷操作 actions tools"),
        ("#screenshot", "区域截图", "viewfinder", "screenshot capture"),
        ("#shotHistory", "截图历史", "photo.stack", "截图列表 历史截图 screenshots gallery"),
        ("#pickColor", "屏幕吸色", "eyedropper", "取色 拾色 color picker eyedropper"),
        ("#colorHistory", "历史色板", "swatchpalette", "吸色历史 颜色 色板 palette colors hex rgb hsl"),
    ].map { id, title, symbol, aliases in
        // Treat 截屏 as a full title so the localized system app doesn't always outrank this command.
        let names = [title, AppLanguage.english.text(title)] + (id == "#screenshot" ? ["截屏"] : [])
        return (id, title, symbol, SearchIndex(names, aliases: aliases.split(separator: " ").map(String.init)))
    }

    private static let toolCommands = DeveloperTool.allCases.map { tool in
        (id: "#tool." + tool.rawValue, title: tool.titleKey, symbol: tool.symbol,
         index: SearchIndex([tool.titleKey, AppLanguage.english.text(tool.titleKey)] + (tool == .time ? ["时间戳"] : []),
                            aliases: tool == .color ? ["color", "hex", "rgb", "rgba", "hsl", "hsla"] : [tool.rawValue]))
    }

    func togglePinned(_ id: String) {
        var pins = app.pinnedLaunches
        if pins.contains(id) { pins.removeAll { $0 == id } }
        else { pins.insert(id, at: 0) }
        app.defaults.set(pins, forKey: "pinnedLaunches")
        launcher()
        if let index = rows.firstIndex(where: { $0.launchID == id }) {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            table.scrollRowToVisible(index)
        }
        focusSearch()
    }

    private func matchingLaunches(_ keyword: String) -> [Row] {
        let term = SearchIndex.Query(keyword)
        let pins = app.pinnedLaunches
        let recent = app.recentLaunches
        let uses = app.appLaunchCounts
        let prioritized = Set(pins + recent)
        var entries = [(id: String, row: Row, score: Int)]()
        func add(_ id: String, _ row: Row, _ index: SearchIndex, bundleMatch: Bool = false) {
            let count = uses[id] ?? 0
            if keyword.isEmpty {
                entries.append((id, row, count))
            } else if let score = index.score(term) ?? (bundleMatch ? 225 : nil) {
                let frequency = min(105, Int(log2(1 + Double(count)) * 18))
                let freshness = recent.firstIndex(of: id).map { max(0, 45 - 4 * $0) } ?? 0
                entries.append((id, row, score + frequency + freshness + (pins.contains(id) ? 40 : 0)))
            }
        }
        for item in Self.commands {
            if item.id == "#actions" && !app.actionsEnabled { continue }
            if !app.screenshotEnabled && ["#screenshot", "#shotHistory", "#pickColor", "#colorHistory"].contains(item.id) { continue }
            add(item.id, .command(item.id, L(item.title), item.symbol), item.index)
        }
        for item in Self.toolCommands where !keyword.isEmpty || prioritized.contains(item.id) || uses[item.id] != nil {
            add(item.id, .command(item.id, L(item.title), item.symbol), item.index)
        }
        if app.appsEnabled {
            for item in app.apps where !keyword.isEmpty || prioritized.contains(item.id) || uses[item.id] != nil {
                add(item.id, .app(item), item.search,
                    bundleMatch: !keyword.isEmpty && item.id.localizedCaseInsensitiveContains(keyword))
            }
        }
        entries.sort { $0.score > $1.score }
        if !keyword.isEmpty { return entries.prefix(24).map(\.row) }
        var listed = Set<String>()
        var home = [Row]()
        func group(_ title: String, _ ids: [String], limit: Int) {
            var items = [Row]()
            for id in ids where !listed.contains(id) {
                guard let entry = entries.first(where: { $0.id == id }) else { continue }
                listed.insert(id)
                items.append(entry.row)
                if items.count == limit { break }
            }
            if !items.isEmpty { home.append(.section(title)); home += items }
        }
        group(L("置顶"), pins, limit: pins.count)
        group(L("最近使用"), recent, limit: 4)
        group(L("常用"), entries.filter { $0.score > 0 }.map(\.id), limit: 5)
        group(L("功能"), Self.commands.map(\.id), limit: Self.commands.count)
        return home
    }

    func styleLaunch(_ cell: PaletteCell, id: String, kind: String) {
        let title = cell.title.stringValue
        let label = NSMutableAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.ink
        ])
        if !query.isEmpty {
            if let range = title.range(of: query, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) {
                label.addAttribute(.foregroundColor, value: NSColor.violet, range: NSRange(range, in: title))
            } else {
                var start = title.startIndex
                var ranges = [NSRange]()
                for letter in query where !letter.isWhitespace {
                    guard let range = title.range(of: String(letter), options: .caseInsensitive,
                                                  range: start..<title.endIndex) else { ranges = []; break }
                    ranges.append(NSRange(range, in: title))
                    start = range.upperBound
                }
                for range in ranges { label.addAttribute(.foregroundColor, value: NSColor.violet, range: range) }
            }
        }
        cell.title.attributedStringValue = label
        let key = app.hotkeys?.contains(id) == true ? app.bindings[id]?.label : nil
        cell.trailing.stringValue = [key, kind].compactMap { $0 }.joined(separator: "    ")
        cell.pin.isHidden = !app.pinnedLaunches.contains(id)
    }

    func continueCalculation() {
        if let result { app.recordLaunch("#calculator"); fillSearch(result.value) }
    }

    @objc func selectUnit() {
        launcher(target: unit.titleOfSelectedItem)
        focusSearch()
    }

    func launcher(target: String? = nil) {
        appPreview?.removeFromSuperview()
        appPreview = nil
        let previous = rows
        let priorTool = developer?.tool
        let wasCalculating = result != nil
        defer {
            // Animate a change of result type, never each keystroke in the same tool.
            if search.currentEditor() != nil, priorTool != developer?.tool || wasCalculating != (result != nil) {
                layoutSubtreeIfNeeded()
                PaletteMotion.show(animatedContent, .detail)
            }
        }
        rows = []
        let keyword = query
        // A complete expression such as 45%20 takes precedence over automatic URL decoding.
        result = Calculator.calculate(keyword, bases: app.calculatorBases,
                                      disabled: app.disabledCalculatorFeatures, target: target)
        if result == nil, let request = DeveloperTool.Request(search.stringValue) {
            showDeveloperTool(request)
            return
        }
        clearDeveloperTool()
        if toolParent != nil { toolParent = nil; updateHeader() }
        statusText = L("全局搜索")
        empty.stringValue = L("没有匹配的应用或功能")
        if let result {
            let expression = result.source + (result.unit == nil ? "   =   " : "   →   ")
            calculation.rootView = CalculationLine(expression: expression, value: result.value)
            calculation.toolTip = expression + result.value
            unit.removeAllItems()
            unit.addItems(withTitles: result.targets)
            if let selected = result.unit { unit.selectItem(withTitle: selected) }
            statusText = result.unit == nil ? L("计算结果") : L("单位换算")
        } else {
            if keyword.utf16.count > 160 {
                empty.stringValue = L("没有识别出内容类型。试试在内容前输入 json、base64、url 或 qr，再加一个空格。")
            } else {
                let term = keyword.lowercased()
                rows = matchingLaunches(term)
                if !term.isEmpty {
                    let snippets = app.snippets.filter { $0.trigger.lowercased().hasPrefix(term) || $0.name.localizedCaseInsensitiveContains(term) }
                    rows.insert(contentsOf: snippets.map { Row.snippet($0) }, at: 0)
                }
            }
            if rows.isEmpty, keyword.utf8.count <= 65536, !keyword.hasPrefix(";"),
               TextTools.chinese(keyword) || (TextTools.variable(keyword) && keyword.count >= 3) {
                showDeveloperTool(.init(words: search.stringValue))
                return
            }
            if rows.isEmpty && keyword.hasPrefix(";") {
                empty.stringValue = L("未找到片段，可前往设置 → 剪贴板历史 → 常用片段添加。")
            }
            if rows.isEmpty, canEncodeSearch {
                empty.stringValue += L("\n按 ⌘B 或回车，将当前文本编码为 Base64")
            }
        }
        reload(replacing: search.currentEditor() == nil ? [] : previous)
    }
}
