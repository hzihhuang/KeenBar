import SwiftUI

struct CalculationLine: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var expression = ""
    var value = ""

    var body: some View {
        HStack(spacing: 0) {
            Text(verbatim: expression).truncationMode(.middle).foregroundStyle(Color(nsColor: .ink))
            Text(verbatim: value).monospacedDigit().foregroundStyle(Color(nsColor: .violet))
                .contentTransition(.numericText())
                .animation(reduceMotion ? nil : .easeOut(duration: 0.17), value: value)
                .layoutPriority(1)
        }
        .font(.system(size: 27, weight: .semibold))
        .lineLimit(1).minimumScaleFactor(0.65).onDrag { NSItemProvider(object: value as NSString) }
    }
}

struct BarAction {
    let label: String
    let key: String?
    let enabled: Bool
    let run: () -> Void

    init(_ label: String, _ key: String? = nil, enabled: Bool = true, run: @escaping () -> Void) {
        self.label = label
        self.key = key
        self.enabled = enabled
        self.run = run
    }
}

/// The last action is the default action. Shortcut labels follow the actual bindings.
struct PaletteBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let status: String
    var icon: NSImage?
    var emphasized = false
    let actions: [BarAction]
    private var copied: Bool { emphasized && status.hasPrefix(L("已复制")) }

    var body: some View {
        VStack(spacing: 0) {
            Divider().opacity(0.55)
            HStack(spacing: 8) {
                if copied {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color(nsColor: .violet))
                        .transition(.scale(scale: 0.55).combined(with: .opacity))
                } else if emphasized && (status == L("已收藏") || status == L("已取消收藏")) {
                    Image(systemName: status == L("已收藏") ? "star.fill" : "star").foregroundStyle(.orange)
                        .transition(.scale(scale: 0.55).combined(with: .opacity))
                } else if let icon {
                    Image(nsImage: icon).resizable().frame(width: 18, height: 18)
                }
                Text(status).font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color(nsColor: emphasized ? .violet : .detailInk))
                    .lineLimit(1).truncationMode(.tail).help(status)
                Spacer(minLength: 0)
                ForEach(actions.indices, id: \.self) { index in
                    let item = actions[index]
                    let primary = index == actions.count - 1
                    Button(action: item.run) {
                        HStack(spacing: 6) {
                            if item.label.hasPrefix(L("复制")) {
                                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                                    .contentTransition(.symbolEffect(.replace))
                            }
                            Text(item.label).font(.system(size: 12, weight: primary ? .semibold : .medium))
                                .lineLimit(1).truncationMode(.middle)
                            if let key = item.key {
                                Text(key).font(.system(size: 11.5, weight: .semibold, design: .rounded))
                                    .padding(.horizontal, 5).frame(minWidth: 20, minHeight: 19)
                                    .background(.primary.opacity(0.075), in: RoundedRectangle(cornerRadius: 5))
                                    .fixedSize()
                            }
                        }
                        .padding(.horizontal, primary ? 9 : 4)
                        .frame(height: 29)
                        .foregroundStyle(Color(nsColor: primary ? .violet : .ink))
                        .background(Color(nsColor: .violet).opacity(primary ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).disabled(!item.enabled).opacity(item.enabled ? 1 : 0.45)
                    .layoutPriority(1).help(item.label)
                }
            }
            .padding(.horizontal, 14).frame(maxHeight: .infinity)
            .animation(reduceMotion ? nil : .spring(duration: 0.25, bounce: 0.32), value: emphasized)
        }
    }
}

extension PaletteView {
    func showNotice(_ message: String) {
        noticeTask?.cancel()
        barNotice = message
        refreshBar()
        noticeTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            self?.barNotice = ""
            self?.refreshBar()
        }
    }

    func refreshBar() {
        guard page != .actions else { return }
        var title = statusText
        var icon: NSImage?
        var items = [BarAction]()
        if clipboard && !batchIDs.isEmpty {
            bar.rootView = PaletteBar(status: barNotice.isEmpty ? L("已选 %ld 条", batchIDs.count) : barNotice,
                                      emphasized: true, actions: batchActions(batch))
            return
        }
        let validResult = developer?.result?.usable == true || result != nil
        let hasItem = current?.selectable == true || validResult || librarySearch?.selected != nil
        if app.actionsEnabled && hasItem && (page != .launcher || validResult || current?.launchID != nil) {
            let key = app.hotkeys?.contains("#actions") == true ? app.bindings["#actions"]?.label : nil
            items.append(BarAction(developer != nil ? L("继续处理") : L("操作"), developer != nil ? "Tab" : key) { [weak self] in self?.openActions() })
        }
        switch page {
        case .launcher:
            if !validResult { title = menuHint() }
            if let developer {
                title = developer.tool.title + (developer.options.isEmpty ? "" : L("    ↑ ↓ 切换格式"))
            }
            if result != nil {
                items.append(BarAction(L("继续计算"), "Tab") { [weak self] in self?.continueCalculation() })
            }
            let noResult = rows.isEmpty && developer == nil && result == nil
            if canEncodeSearch {
                if developer == nil {
                    items.append(BarAction(L("文本转换")) { [weak self] in self?.convertSearchText() })
                }
                items.append(BarAction(L("Base64 编码"), noResult ? "↵" : "⌘B") { [weak self] in self?.encodeSearch() })
            }
            if !canEncodeSearch || !noResult {
                let copy = developer != nil || result != nil
                var label = copy ? (developer?.tool == .qr ? L("复制图片") : L("复制结果")) : L("打开")
                if case .snippet = current { label = L("复制片段") }
                items.append(BarAction(label, "↵", enabled: hasItem) { [weak self] in self?.activate() })
            }
        case .favorites, .clipboard:
            if managing, selection?.kind == .text || selection?.kind == .link {
                items.append(BarAction(L("存为片段")) { [weak self] in self?.saveSelectionAsSnippet() })
            }
            if app.history.canUndoDeletion {
                items.append(BarAction(L("撤销"), query.isEmpty ? "⌘Z" : nil) { [weak self] in self?.undoRemoval() })
            }
            let enabled = selection != nil && app.history.recording
            if let target = app.clipboardTarget, !target.isTerminated {
                icon = target.icon
                if statusText == page.title { title = L("粘贴到 ") + (target.localizedName ?? L("原应用")) }
            }
            items.append(BarAction(L("复制"), "⌘C", enabled: enabled) { [weak self] in self?.copySelected() })
            if !app.accessibility() {
                items.append(BarAction(L("授权粘贴")) { [weak self] in self?.openSettings() })
            } else if selection?.kind == .text || selection?.kind == .link {
                items.append(BarAction(L("纯文本"), "⇧↵", enabled: enabled) { [weak self] in
                    self?.activateSelection(plainText: true)
                })
            }
            items.append(BarAction(L("粘贴"), "↵", enabled: enabled) { [weak self] in self?.activate() })
        case .shotHistory:
            title = librarySearch?.preview == true ? L("Esc 退出预览") : L("截图历史   ·   空格预览")
            items.append(BarAction(L("复制"), "⌘C", enabled: hasItem) { [weak self] in self?.useLibrarySelection(copy: true) })
            items.append(BarAction(L("贴图"), "↵", enabled: hasItem) { [weak self] in self?.useLibrarySelection() })
        case .colorHistory:
            title = librarySearch?.preview == true ? L("Esc 退出预览") : L("历史色板   ·   空格预览")
            items.append(BarAction(L("切换格式"), "Tab") { [weak self] in self?.cycleFormat(1) })
            let format = app.screenshotTools.colors.format.rawValue
            items.append(BarAction(L("复制 ") + format, "↵", enabled: hasItem) { [weak self] in self?.useLibrarySelection() })
        case .actions: return
        }
        if !barNotice.isEmpty { title = barNotice; icon = nil }
        bar.rootView = PaletteBar(status: title, icon: icon, emphasized: !barNotice.isEmpty, actions: items)
    }
}
