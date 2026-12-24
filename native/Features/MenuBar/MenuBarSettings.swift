import SwiftUI

private extension MenuBarZone {
    var title: String {
        switch self {
        case .shown: return L("展示区")
        case .folded: return L("折叠区")
        case .hidden: return L("始终隐藏")
        }
    }

    var detail: String {
        switch self {
        case .shown: return L("常驻系统菜单栏")
        case .folded: return L("点按 ••• 时显示")
        case .hidden: return L("仅在设置中显示")
        }
    }

    var symbol: String {
        switch self {
        case .shown: return "menubar.rectangle"
        case .folded: return "rectangle.compress.vertical"
        case .hidden: return "eye.slash"
        }
    }

    var action: String {
        switch self {
        case .shown: return L("移到展示区")
        case .folded: return L("移到折叠区")
        case .hidden: return L("移到始终隐藏")
        }
    }

    var emptyHint: String {
        switch self {
        case .shown: return L("把常用的图标拖到这里")
        case .folded: return L("把不常用的图标拖到这里")
        case .hidden: return L("拖到这里后，点按 ••• 也不会显示")
        }
    }
}

struct MenuBarSettings: View {
    @ObservedObject var app: AppDelegate
    private struct Drag {
        let item: MenuBarEntry
        let point: CGPoint
        var center: CGPoint
        let width: CGFloat
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var drag: Drag?
    @State private var landing: Drag?
    @State private var dropNumber = 0
    @State private var zones = [MenuBarZone: CGRect]()
    @State private var frames = [String: CGRect]()
    @State private var hovering: String?
    private var bar: MenuBarController { app.menuBar }

    private var entries: [MenuBarEntry] { bar.settingsIcons.showing(bar.editorRows) }

    private func destination(_ drag: Drag) -> MenuBarDestination? {
        guard let zone = zones.first(where: { $0.value.contains(drag.point) })?.key,
              drag.item.canMove(to: zone) else { return nil }
        return .drop(at: drag.point, in: zone, item: drag.item, entries: entries, frames: frames)
    }

    private var previewItems: [MenuBarEntry] {
        guard let drag, let target = destination(drag) else { return bar.settingsIcons.showing(bar.editingItems) }
        return target.applying(drag.item, to: entries).filter { !$0.isNewItemMarker || drag.item.isNewItemMarker }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !bar.canFold {
                Text(L("此系统版本由 macOS 管理溢出图标，暂不支持分区。")).foregroundStyle(.secondary)
            } else if bar.enabled && !app.accessibility() {
                PermissionCard(app: app, title: L("辅助功能"), granted: false,
                               hint: L("允许启览读取和移动菜单栏图标，并打开它们的菜单。")) {
                    app.authorizeActions()
                }
            } else {
                HStack(spacing: 8) {
                    Text(L("布局预览")).font(.system(size: 13, weight: .semibold))
                    if let item = drag?.item ?? entries.first(where: { $0.id == hovering }) {
                        Text(verbatim: item.title).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 2)
                    if bar.enabled && bar.scanning && bar.items.isEmpty { ProgressView().controlSize(.small) }
                    Button { bar.reloadLayout() } label: {
                        Image(systemName: "arrow.clockwise").contentShape(.focusEffect, Circle())
                    }.buttonStyle(.plain).help(L("刷新")).accessibilityLabel(L("刷新"))
                        .disabled(bar.scanning || bar.movingID != nil || bar.activatingID != nil)
                    Button(L("恢复上次布局")) { bar.restorePrevious() }
                        .help(L("先预览上次保存前的布局，点「保存」后生效。"))
                        .disabled(!bar.canRestore)
                    Button { bar.undoEdit() } label: {
                        Label(L("撤销"), systemImage: "arrow.uturn.backward")
                    }.labelStyle(.iconOnly).keyboardShortcut("z", modifiers: .command)
                        .help(L("撤销")).disabled(!bar.canUndo)
                    Button(L("取消")) { bar.cancelDraft() }
                        .disabled(!bar.hasDraft || bar.savingDraft)
                    Button(bar.savingDraft ? L("保存中…") : bar.failedIDs.isEmpty ? L("保存") : L("重试保存")) { bar.saveDraft() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut("s", modifiers: .command)
                        .disabled(!bar.canSave)
                }.padding(.horizontal, 3)
                MenuBarPreview(app: app, entries: previewItems, moving: drag?.item.id)
                Text(L("拖动图标排序或换区，也可右键选择分区。点「保存」后生效。"))
                    .font(.callout).foregroundStyle(.secondary)
                if !bar.message.isEmpty {
                    Label(bar.message, systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                VStack(spacing: 14) {
                    zone(.shown)
                    zone(.folded)
                    zone(.hidden)
                }
                .disabled(bar.savingDraft)
                .coordinateSpace(name: "menuLayout")
                .overlay(alignment: .topLeading) {
                    if let lift = drag ?? landing {
                        tile(lift.item)
                            .frame(width: lift.width)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 11))
                            .shadow(color: .black.opacity(0.18), radius: 5, y: 2)
                            .position(lift.center).allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .task(id: dropNumber) {
                    guard let id = landing?.item.id else { return }
                    // Wait for the destination grid to report the final slot.
                    try? await Task.sleep(for: .milliseconds(18))
                    guard !Task.isCancelled else { return }
                    if let rect = frames[id], drag == nil {
                        withAnimation(.easeOut(duration: 0.13)) {
                            landing?.center = CGPoint(x: rect.midX, y: rect.midY)
                        }
                        try? await Task.sleep(for: .milliseconds(140))
                    }
                    if !Task.isCancelled { landing = nil }
                }
            }
        }
        .disabled(!bar.enabled)
        .allowsHitTesting(bar.enabled)
        .opacity(bar.enabled ? 1 : 0.45)
        .onChange(of: bar.enabled) { _, enabled in
            hovering = nil
            if !enabled { bar.setEditing(true) }
        }
        .onAppear {
            // Leave title-bar dragging enabled, but let the grid own the
            // entire mouse sequence when a user drags an icon or its label.
            app.window?.isMovableByWindowBackground = false
            bar.setEditing(true)
        }
        .onDisappear {
            bar.setEditing(false)
            app.window?.isMovableByWindowBackground = true
        }
        .onChange(of: app.accessibility()) { _, _ in bar.refresh() }
    }

    private func zone(_ zone: MenuBarZone) -> some View {
        let entries = self.entries.filter { $0.zone == zone }
        let target = drag.flatMap(destination)
        let targeted = target?.zone == zone
        let sameRow = targeted && drag?.item.zone == zone
        let source = entries.firstIndex { $0.id == drag?.item.id }
        let insertion = targeted && !sameRow ? target?.index : nil
        let extra = insertion == nil ? nil : trailingSlot(in: zone, entries: entries)
        let columns = [GridItem(.adaptive(minimum: 66, maximum: 88), spacing: 4)]
        let accent = Color(nsColor: .violet)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: zone.symbol)
                    .foregroundStyle(accent)
                Text(zone.title).font(.system(size: 13, weight: .semibold))
                Text(verbatim: String(entries.filter { !$0.isNewItemMarker }.count)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                Text(zone.detail)
                    .font(.caption).foregroundStyle(.secondary)
            }
            Group {
                if entries.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "plus.circle")
                        Text(zone.emptyHint)
                    }.font(.callout).foregroundStyle(targeted ? accent : .secondary)
                        .frame(maxWidth: .infinity, minHeight: 72)
                } else {
                    // Hit areas and the dragged tile stay in fixed slots.
                    // Only the neighbors between the source and the gap slide.
                    LazyVGrid(columns: columns, spacing: 6) {
                        ForEach(entries) { item in
                            let index = entries.firstIndex { $0.id == item.id } ?? 0
                            let offset = slide(index, entries: entries, source: source,
                                               target: sameRow ? target?.index : insertion, extra: extra)
                            ZStack {
                                if (sameRow || extra != nil) && target?.index == index {
                                    RoundedRectangle(cornerRadius: 9)
                                        .fill(accent.opacity(0.08))
                                        .strokeBorder(accent.opacity(0.72), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                                }
                                tile(item)
                                    .opacity((drag ?? landing)?.item.id == item.id ? 0 : 1)
                                    .offset(offset)
                                    .animation(reduceMotion || drag == nil ? nil : .easeOut(duration: 0.14), value: offset)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                                hitTarget(item)
                            }
                            .overlay(alignment: insertion == index ? .leading : .trailing) {
                                if (extra == nil && insertion == index) || (index == entries.count - 1 && insertion == entries.count) {
                                    Capsule().fill(accent).frame(width: 3, height: 48)
                                        .allowsHitTesting(false)
                                }
                            }
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("menuLayout")) }
                                action: { frames[item.id] = $0 }
                        }
                    }
                    .padding(8)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 78)
            .background(targeted ? accent.opacity(0.12) : Color(nsColor: .qilan(0xeeeaf6, 0x33303d)).opacity(0.75),
                        in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(targeted ? accent : Color.primary.opacity(entries.isEmpty ? 0.2 : 0.065),
                                  style: StrokeStyle(lineWidth: targeted ? 1.5 : 1, dash: entries.isEmpty ? [5, 4] : []))
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("menuLayout")) } action: {
            zones[zone] = $0
        }
    }

    // Only reserve a vacant slot when it fits. Adding a grid row under the
    // pointer would move the other drop targets and cause oscillation.
    private func trailingSlot(in zone: MenuBarZone, entries: [MenuBarEntry]) -> CGRect? {
        guard let last = entries.last, let frame = frames[last.id], let bounds = zones[zone] else { return nil }
        let next = frame.offsetBy(dx: frame.width + 4, dy: 0)
        return next.maxX <= bounds.maxX - 6 ? next : nil
    }

    private func slide(_ index: Int, entries: [MenuBarEntry], source: Int?, target: Int?, extra: CGRect?) -> CGSize {
        guard let target, let from = frames[entries[index].id] else { return .zero }
        if let extra, index >= target {
            let to = index + 1 == entries.count ? extra : frames[entries[index + 1].id] ?? from
            return CGSize(width: to.midX - from.midX, height: to.midY - from.midY)
        }
        guard let source, index != source,
              (min(source, target)...max(source, target)).contains(index) else { return .zero }
        let next = index + (source < target ? -1 : 1)
        guard entries.indices.contains(next), let to = frames[entries[next].id] else { return .zero }
        return CGSize(width: to.midX - from.midX, height: to.midY - from.midY)
    }

    @ViewBuilder
    private func moveActions(_ item: MenuBarEntry) -> some View {
        if !item.isShelf {
            ForEach(MenuBarZone.allCases.filter { $0 != item.zone }, id: \.self) { section in
                Button { bar.stage(item, in: section) } label: {
                    Label(section.action, systemImage: section.symbol)
                }
            }
            if item.zone == .folded && !item.isStar && !item.isNewItemMarker {
                Divider()
                Toggle(L("打开时临时显示原图标"), isOn: Binding(
                    get: { bar.usesCompatibility(item.id) },
                    set: { bar.setCompatibility($0, for: item.id) }))
            }
        }
    }

    private func lift(_ item: MenuBarEntry, _ value: DragGesture.Value) -> Drag {
        let frame = frames[item.id]
        let center = CGPoint(x: (frame?.midX ?? value.startLocation.x) + value.translation.width,
                             y: (frame?.midY ?? value.startLocation.y) + value.translation.height)
        return Drag(item: item, point: value.location, center: center, width: frame?.width ?? 66)
    }

    private func hitTarget(_ item: MenuBarEntry) -> some View {
        let hint = item.isNewItemMarker ? L("只影响首次识别的图标。拖动「新图标」标记可调整插入位置。") :
            item.isShelf ? L("可在展示区内拖动折叠入口调整位置") : L("拖动排序或换区，右键选择分区")
        let gesture = DragGesture(minimumDistance: 5, coordinateSpace: .named("menuLayout"))
            .updating($drag) { value, state, transaction in
                guard bar.enabled else { return }
                transaction.animation = nil
                state = lift(item, value)
            }
            .onEnded { value in
                guard bar.enabled else { return }
                hovering = nil
                let released = lift(item, value)
                landing = reduceMotion ? nil : released
                dropNumber += 1
                if let target = destination(released) { bar.stageInEditor(item.id, to: target) }
            }
        return Color.clear.frame(height: 62)
        .contentShape(Rectangle())
        .highPriorityGesture(gesture)
        .onHover { inside in hovering = inside ? item.id : nil }
        .contextMenu { moveActions(item) }
        .help(item.title + " · " + hint)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.title)
        .accessibilityHint(bar.failedIDs.contains(item.id) ? L("未能保存此图标的位置") : hint)
        .accessibilityActions { moveActions(item) }
        .accessibilityAdjustableAction { direction in
            let row = entries.filter { $0.zone == item.zone }
            guard let index = row.firstIndex(where: { $0.id == item.id }) else { return }
            bar.stageInEditor(item.id, to: .init(zone: item.zone, index: index + (direction == .increment ? 1 : -1)))
        }
    }

    private func tile(_ item: MenuBarEntry) -> some View {
        VStack(spacing: 5) {
            if item.isNewItemMarker {
                Image(systemName: "plus.circle.dashed").font(.system(size: 21)).frame(height: 25)
            } else {
                MenuBarGlyph(entry: item, cache: app.iconCache, size: 25, preparing: bar.preparingSettingsIcons)
            }
            Text(verbatim: item.title).font(.system(size: 11, weight: .medium)).lineLimit(1)
                .truncationMode(.tail).frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 3).frame(height: 62)
        .foregroundStyle(item.isNewItemMarker ? Color(nsColor: .violet) : Color.primary)
        .overlay {
            if item.isNewItemMarker {
                RoundedRectangle(cornerRadius: 9)
                    .strokeBorder(Color(nsColor: .violet).opacity(0.65), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
        }
        .overlay(alignment: .topTrailing) {
            if bar.failedIDs.contains(item.id) {
                RoundedRectangle(cornerRadius: 9).strokeBorder(.orange, lineWidth: 1.5)
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                    .background(.background, in: Circle()).offset(x: 3, y: -3)
            }
        }
        .background {
            if drag == nil && hovering == item.id {
                RoundedRectangle(cornerRadius: 9).fill(Color(nsColor: .selectedWash))
            }
        }
    }
}
