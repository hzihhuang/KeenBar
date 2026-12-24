import SwiftUI

enum PalettePage: String {
    case launcher, clipboard, favorites, shotHistory, colorHistory, actions

    var title: String {
        switch self {
        case .launcher: return L("全局搜索")
        case .clipboard: return L("剪贴板历史")
        case .favorites: return L("剪贴板收藏")
        case .shotHistory: return L("截图历史")
        case .colorHistory: return L("历史色板")
        case .actions: return L("快捷操作")
        }
    }

    var isLibrary: Bool { self == .shotHistory || self == .colorHistory }
    var isClipboard: Bool { self == .clipboard || self == .favorites }
}

struct LauncherPosition {
    let query: String
    let command: String?
    let offset: NSPoint
}

private struct LibraryContent: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var search: LibrarySearch
    let page: PalettePage
    let history: ScreenshotHistory
    @ObservedObject var colors: SampledColors
    let actionsEnabled: Bool
    let useImage: @MainActor (UUID, Bool) async -> Bool
    let sample: () -> Void
    let copy: (String) -> Bool

    private var screenshotActions: ((String) -> Void)? {
        guard actionsEnabled else { return nil }
        return { id in search.actions(for: id) }
    }

    var body: some View {
        Group {
            if page == .shotHistory {
                ScreenshotGallery(history: history, inCapture: false, records: search.shots,
                                  selected: search.selected, columns: search.columns,
                                  openActions: screenshotActions, select: useImage)
            } else {
                ColorHistoryView(colors: colors, navigation: search, actionsEnabled: actionsEnabled, sample: sample, copy: copy)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(!search.preview)
        .blur(radius: search.preview && !reduceMotion ? 6 : 0)
        .overlayPreferenceValue(LibraryOrigin.self) { source in
            GeometryReader { proxy in
                if let selected = search.selected {
                    let rect = source.map { proxy[$0.bounds] }
                    LibraryPreview(id: selected, history: history, color: search.color, format: colors.format,
                                   thumbnail: source?.thumbnail, origin: rect, size: proxy.size, shown: search.preview)
                        .allowsHitTesting(search.preview)
                        .accessibilityHidden(!search.preview)
                        .onTapGesture { search.preview = false }
                }
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.30), value: search.preview)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.primary.opacity(0.07)))
    }
}

extension PaletteView {
    func transition(forward: Bool, _ change: () -> Void) {
        clearDepartures()
        let old = PaletteDeparture.capture(viewport, in: viewport)
        let wasSearch = !magnifier.isHidden
        let symbol = PaletteDeparture.capture(wasSearch ? magnifier : back, in: self)
        PaletteMotion.cancel(animatedContent)
        change()
        motion.fit(self)
        layoutSubtreeIfNeeded()
        if wasSearch != !magnifier.isHidden {
            symbol?.fade(in: self, to: 0.65, duration: 0.13)
            PaletteMotion.pop(wasSearch ? back : magnifier, emphasizing: true)
        }
        old?.fade(in: viewport, to: forward ? 0.95 : 1.04, duration: 0.17)
        PaletteMotion.show(animatedContent, forward ? .entering : .returning)
    }

    func clearDepartures() {
        for case let copy as PaletteDeparture in viewport.subviews + subviews { copy.removeFromSuperview() }
    }

    func animateOpening() {
        layoutSubtreeIfNeeded()
        PaletteMotion.show(animatedContent, .opening)
    }

    func open(_ next: PalettePage, visible: Bool) {
        if next == .actions {
            transition(forward: true) { embedActions(visible: visible) }
            return
        }
        let prior = page
        var saved = launcherPosition
        if visible, prior == .launcher, next != .launcher {
            var id: String?
            if case .command(let command, _, _) = current { id = command }
            saved = LauncherPosition(query: search.stringValue, command: id, offset: scroll.contentView.bounds.origin)
        }
        func presentPage() {
            window?.makeFirstResponder(nil)
            reset()
            page = next
            filter.selectedSegment = next == .favorites ? 1 : 0
            managing = next == .favorites
            if next == .launcher {
                search.stringValue = saved?.query ?? ""
            } else {
                launcherPosition = saved
            }
            if next.isLibrary { embedLibrary() }
            update(newQuery: next == .favorites)
            if next == .launcher, let saved { restoreLauncher(saved) }
        }
        if visible && prior != next {
            transition(forward: next != .launcher, presentPage)
        } else {
            presentPage()
            motion.fit(self)
        }
    }

    func restoreLauncher(_ saved: LauncherPosition) {
        if let id = saved.command, let index = rows.firstIndex(where: { $0.launchID == id }) {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        }
        layoutSubtreeIfNeeded()
        scroll.contentView.scroll(to: saved.offset)
        if table.selectedRow >= 0 { table.scrollRowToVisible(table.selectedRow) }
    }

    private func embedActions(visible: Bool) {
        window?.makeFirstResponder(nil)
        // Keep the parent list, selection, filters and scroll position intact while working.
        if visible { actionParent = (page, search.stringValue) }
        queryTask?.cancel()
        app.history.cancelSearch("palette")
        copyTask?.cancel()
        busy = false
        page = .actions
        search.stringValue = ""
        updateHeader()
        bodyView.isHidden = true
        bar.isHidden = true
        let host = NSHostingView(rootView: QuickActionView(model: app.actions))
        host.sizingOptions = []
        host.wantsLayer = true
        actionView = host
        viewport.addSubview(host)
        motion.fit(self)
    }

    func removeActions() {
        actionView?.removeFromSuperview()
        actionView = nil
        actionParent = nil
        bodyView.isHidden = false
        bar.isHidden = false
    }

    func returnFromActions() {
        guard let parent = actionParent else { app.hideClipboard(); return }
        transition(forward: false) {
            window?.makeFirstResponder(nil)
            removeActions()
            page = parent.page
            window?.title = page.title
            search.stringValue = parent.query
            if clipboard { update() } else { updateHeader(); refreshBar() }
            focusSearch()
        }
    }

    func embedLibrary() {
        let state = LibrarySearch(palette: self)
        librarySearch = state
        if page == .shotHistory { app.screenshotHistory.prune() }
        let content = LibraryContent(search: state, page: page, history: app.screenshotHistory,
                                     colors: app.screenshotTools.colors, actionsEnabled: app.actionsEnabled, useImage: { [weak self, weak state] id, copy in
            guard let self, let state, self.librarySearch === state, self.libraryTask == nil else { return false }
            state.selected = id.uuidString
            self.focusSearch()
            return await self.useScreenshot(id, copy: copy)
        }, sample: { [weak self] in self?.sampleLibraryColor() },
           copy: { [weak self] in self?.copySwatch($0) ?? false })
        let host = NSHostingView(rootView: content.environment(\.locale, AppLanguage.current.locale))
        host.sizingOptions = []
        libraryView = host
        bodyView.addSubview(host)
    }

    private func sampleLibraryColor() {
        guard let panel = window, let state = librarySearch, app.screenshotEnabled else { return }
        app.removeClipboardClickMonitors()
        panel.orderOut(nil)
        app.screenshotTools.pickColor { [weak self, weak panel, weak state] in
            guard let self, let state, self.librarySearch === state, let panel, self.app.clipboardWindow === panel else { return }
            panel.makeKeyAndOrderFront(nil)
            self.focusSearch()
            self.app.installClipboardClickMonitors(panel)
        }
    }
}
