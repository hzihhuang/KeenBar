import SwiftUI
import Combine

/// Selection is an identity shared by the grid, the keyboard and the action menu.
@MainActor final class LibrarySearch: ObservableObject {
    private weak var palette: PaletteView?
    private var changes: AnyCancellable?
    private var ids = [String]()
    private(set) var query = ""
    private(set) var shots = [ScreenshotHistory.Record]()
    private(set) var swatches = [SampledColors.Swatch]()
    @Published var selected: String? {
        didSet {
            if oldValue != selected { palette?.barNotice = ""; palette?.refreshBar() }
        }
    }
    @Published var columns = 4
    @Published var preview = false { didSet { palette?.refreshBar() } }
    var navigating = false
    var shot: UUID? { selected.flatMap(UUID.init(uuidString:)) }
    var color: SampledColors.Swatch? { swatches.first { $0.id == selected } }
    private let screenshots: Bool
    private static let dates: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss M月d日"
        return formatter
    }()

    init(palette: PaletteView) {
        self.palette = palette
        screenshots = palette.page == .shotHistory
        let publisher = screenshots ? palette.app.screenshotHistory.objectWillChange : palette.app.screenshotTools.colors.objectWillChange
        changes = publisher.receive(on: RunLoop.main).sink { [weak self] _ in
            guard let self, self.palette?.librarySearch === self else { return }
            self.update(self.query)
            self.palette?.refreshBar()
        }
    }

    func resize(width: CGFloat) {
        let count = max(1, Int((width - 16) / 202))
        if columns != count { columns = count }
    }

    func update(_ text: String) {
        guard let app = palette?.app else { return }
        if text != query { navigating = false; preview = false }
        query = text
        if screenshots {
            let tokens = text.split(whereSeparator: \.isWhitespace)
            let calendar = Calendar.current
            shots = app.screenshotHistory.records.reversed().filter { record in
                if tokens.isEmpty { return true }
                let day = calendar.isDateInToday(record.date) ? "今天 today" : calendar.isDateInYesterday(record.date) ? "昨天 yesterday" : ""
                let label = day + " " + Self.dates.string(from: record.date)
                return tokens.allSatisfy { label.localizedCaseInsensitiveContains(String($0)) }
            }
            ids = shots.map { $0.id.uuidString }
        } else {
            let keyword = text.lowercased().filter { !$0.isWhitespace }
            swatches = app.screenshotTools.colors.history.filter { swatch in
                keyword.isEmpty || SampledColors.Format.allCases.contains {
                    swatch.value($0).lowercased().filter { !$0.isWhitespace }.contains(keyword)
                }
            }
            ids = swatches.map(\.id)
        }
        selected = selected.flatMap { ids.contains($0) ? $0 : nil } ?? ids.first
        if selected == nil { preview = false }
    }

    func actions(for id: String) {
        guard let palette, palette.librarySearch === self, ids.contains(id) else { return }
        selected = id
        palette.focusSearch()
        palette.openActions()
    }

    func move(horizontal: Int, vertical: Int) {
        guard let selected, let index = ids.firstIndex(of: selected) else { return }
        navigating = true
        let next = index + horizontal + vertical * columns
        if ids.indices.contains(next) { self.selected = ids[next] }
        else if vertical > 0, (index / columns + 1) * columns < ids.count { self.selected = ids.last }
    }
}

struct LibrarySelection: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let selected: Bool
    let group: Namespace.ID

    init(_ selected: Bool, in group: Namespace.ID) {
        self.selected = selected
        self.group = group
    }

    func body(content: Content) -> some View {
        content.overlay {
            if selected {
                RoundedRectangle(cornerRadius: 11)
                    .strokeBorder(Color(nsColor: .violet), lineWidth: 2)
                    .matchedGeometryEffect(id: "selection", in: group)
                    .transition(.identity)
                    .allowsHitTesting(false)
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: selected)
    }
}

extension PaletteView {
    func cycleFormat(_ step: Int) {
        let colors = app.screenshotTools.colors
        let options = SampledColors.Format.allCases
        guard let index = options.firstIndex(of: colors.format) else { return }
        colors.format = options[(index + options.count + step) % options.count]
        refreshBar()
        focusSearch()
    }

    @discardableResult func copySwatch(_ value: String) -> Bool {
        let ok = app.screenshotTools.copyColor(value)
        showNotice(ok ? L("已复制  ") + value : L("无法写入剪贴板"))
        focusSearch()
        return ok
    }

    func useLibrarySelection(copy: Bool = false) {
        guard let state = librarySearch else { return }
        if let color = state.color {
            copySwatch(color.value(app.screenshotTools.colors.format))
        } else if let id = state.shot {
            Task { [weak self, weak state] in
                guard let self, let state, self.librarySearch === state, state.shot == id else { return }
                _ = await self.useScreenshot(id, copy: copy)
            }
        }
    }

    func useScreenshot(_ id: UUID, copy: Bool) async -> Bool {
        guard let state = librarySearch, page == .shotHistory, state.shot == id, libraryTask == nil else { return false }
        let task = Task { [weak self, weak state] () -> Bool in
            guard let self, let state else { return false }
            return await self.app.screenshotTools.useHistoryImage(id, copy: copy) {
                self.librarySearch === state && self.page == .shotHistory && self.window?.isVisible == true
                    && self.app.screenshotEnabled && state.shot == id && !Task.isCancelled
            }
        }
        libraryTask = task
        let ok = await task.value
        guard librarySearch === state else { return false }
        libraryTask = nil
        guard page == .shotHistory, state.shot == id else { return false }
        if !ok { showNotice(L("无法使用这张截图，请重试")) }
        else if copy { showNotice(L("已复制截图")) }
        else { app.hideClipboard() }
        return ok
    }
}
