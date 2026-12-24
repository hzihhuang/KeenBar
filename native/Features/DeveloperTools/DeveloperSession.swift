import SwiftUI

/// One preview per search. Keep the original input stable when copying or switching formats.
@MainActor final class DeveloperSession: ObservableObject {
    let request: DeveloperTool.Request
    var tool: DeveloperTool { request.tool }
    private(set) var input: String
    private(set) var decodedBase64: String?
    private(set) var decodedURL: String?
    @Published private(set) var color: CSSColor?
    var link: URL? {
        guard tool == .qr || tool == .url, input.utf8.count <= 8192,
              let url = URL(string: input), ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              url.host?.isEmpty == false else { return nil }
        return url
    }
    func open(reveal: Bool = false) {
        guard let url = link ?? (tool == .path ? TextTools.path(input) : nil) else { return }
        if reveal && url.isFileURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        else if !NSWorkspace.shared.open(url) { palette?.showNotice(L("无法打开")); return }
        palette?.app.hideClipboard()
    }
    func changeAlpha(_ alpha: Double) {
        guard let original = CSSColor(input) else { return }
        color = original.withAlpha(alpha)
        refresh()
    }
    func copyGradient(to end: Color) {
        guard let palette, let color, let rgb = NSColor(end).usingColorSpace(.sRGB) else { return }
        let css = "linear-gradient(90deg, \(color.value(.hex)), \(SampledColors.Swatch(rgb).id))"
        let ok = history.writeActionResult(Data(css.utf8), type: .string, remember: true)
        if ok { palette.app.sampleClipboard() }
        palette.showNotice(ok ? L("已复制渐变 CSS") : L("复制失败"))
    }

    func parameters() {
        if tool == .url { setMode(2) }
        else { switchTool(.url); palette?.developer?.setMode(2) }
    }
    var options: [String] {
        if let color { return color.labels }
        if tool == .url && link != nil { return [L("编码"), L("解码"), L("参数")] }
        return decodedURL == nil ? tool.options : [L("编码"), L("仅 Base64"), L("再解 URL")]
    }
    @Published private(set) var oldText = ""
    @Published private(set) var newText = ""
    private let history: ClipboardHistory
    private weak var palette: PaletteView?
    private var worker: Task<Void, Never>?
    private var pendingCopy: Int?
    @Published private(set) var mode = 0
    @Published private(set) var result: QuickResult?
    @Published private(set) var candidates: [ClipboardHistory.Entry] = []
    @Published private(set) var left = 0
    @Published private(set) var right = 0
    @Published private(set) var date = Date()

    init(request: DeveloperTool.Request, palette: PaletteView) {
        self.request = request
        self.palette = palette
        history = palette.app.history
        input = request.argument
        color = request.tool == .color ? CSSColor(request.argument) : nil
        if request.usesClipboard { input = history.developerText() ?? "" }
        if request.tool == .json && (input.hasPrefix("\"") || input.hasPrefix("{\\\"")) { mode = 3 }
        if request.tool == .words, TextTools.variable(input) { mode = 2 }
        if request.tool == .uuid { input = UUID().uuidString }
        if color?.source == .hex { mode = 1 }
        if request.tool == .url, input.utf8.count <= 1_048_576, DeveloperTool.percentDecoded(input) != nil { mode = 1 }
        if request.tool == .base64 {
            decodedBase64 = request.decodedBase64 ?? DeveloperTool.detectBase64(input)
            decodedURL = decodedBase64.flatMap(DeveloperTool.percentDecoded)
            if decodedBase64 != nil { mode = decodedURL == nil ? 1 : 2 }
        }
        if request.tool == .diff {
            if !input.isEmpty {
                mode = 1
                let parts = input.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
                oldText = String(parts[0]).trimmingCharacters(in: .whitespaces)
                if parts.count == 2 { newText = String(parts[1]).trimmingCharacters(in: .whitespaces) }
            } else if !history.recording || history.count < 2 {
                mode = 1
            }
        }
    }

    func stop() {
        worker?.cancel()
        worker = nil
        pendingCopy = nil
        history.cancelSearch("developerDiff")
    }

    func setMode(_ value: Int) {
        guard options.indices.contains(value), mode != value else { return }
        mode = value
        refresh()
        palette?.focusSearch()
    }

    func move(_ step: Int) {
        let count = options.count
        guard count > 1 else { return }
        setMode((mode + count + step) % count)
    }

    func regenerate() {
        input = UUID().uuidString
        refresh()
        palette?.focusSearch()
    }

    func choose(_ index: Int, onLeft: Bool) {
        guard candidates.indices.contains(index) else { return }
        if onLeft {
            if right == index { right = left }
            left = index
        } else {
            if left == index { left = right }
            right = index
        }
        refresh()
        palette?.focusSearch()
    }

    func edit(_ value: String, old: Bool) {
        if old { oldText = value } else { newText = value }
        refresh()
    }

    func focusSearch() { palette?.focusSearch() }

    func tryExample() {
        palette?.fillSearch(tool.demo, selectAll: true)
    }

    func switchTool(_ next: DeveloperTool) {
        guard !input.isEmpty else { return }
        palette?.fillSearch(next.rawValue + " " + input)
    }

    func refresh() {
        stop()
        result = nil
        palette?.refreshBar()
        if let color {
            publish(.text(color.value(CSSColor.Format.allCases[mode])))
            return
        }
        if tool == .diff {
            if mode == 0 { loadDiff() }
            else { compareInput() }
            return
        }
        if tool == .base64, mode == 1, let decodedBase64 {
            publish(.text(decodedBase64))
            return
        }
        if tool == .base64, mode == 2, let decodedURL {
            publish(.text(decodedURL))
            return
        }
        if tool == .time {
            tick()
            worker = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    self?.tick()
                }
            }
            return
        }
        guard tool.acceptsText else {
            publish(tool.output(for: input, mode: mode))
            return
        }
        guard !input.isEmpty else {
            publish(.problem(L("没有可读取的剪贴板文本。请先复制内容，或在 %@ 后加空格输入。", tool.rawValue)))
            return
        }
        guard input.utf8.count <= 1_048_576 else {
            publish(.problem(L("文本超过 1 MB，请缩短内容后重试。")))
            return
        }
        worker = Task { [weak self, tool, input, mode] in
            do { try await Task.sleep(for: .milliseconds(75)) } catch { return }
            let value = await Task.detached(priority: .userInitiated) {
                tool.output(for: input, mode: mode)
            }.value
            if !Task.isCancelled { self?.publish(value) }
        }
    }

    private func tick() {
        date = Date()
        publish(.text(DeveloperTool.timestamp(date, milliseconds: mode == 1)))
    }

    private func compareInput() {
        guard !oldText.isEmpty || !newText.isEmpty else {
            publish(.problem(L("在上方粘贴两段文字，或点击「试用示例」查看差异。")))
            return
        }
        guard oldText.utf8.count + newText.utf8.count <= 1_048_576 else {
            publish(.problem(L("对比内容超过 1 MB，请缩短文本。")))
            return
        }
        worker = Task { [weak self, oldText, newText] in
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            let result = await Task.detached(priority: .userInitiated) {
                DeveloperTool.diff.output(for: newText, mode: 0, previous: oldText)
            }.value
            if !Task.isCancelled { self?.publish(result) }
        }
    }

    private func loadDiff() {
        guard history.recording else {
            publish(.problem(L("剪贴板历史已关闭。切换到「手动输入」即可直接对比。")))
            return
        }
        palette?.app.sampleClipboard()
        worker = Task { [weak self] in
            guard let self else { return }
            if self.candidates.isEmpty {
                let (page, _) = await self.history.page(surface: "developerDiff", query: "",
                    scope: .init(kind: .text), offset: 0, limit: 100)
                guard !Task.isCancelled else { return }
                guard page.count >= 2 else {
                    self.publish(.problem(L("历史里还没有两条不同的文本，请切换到「手动输入」。")))
                    return
                }
                self.candidates = page
                self.left = 1
                self.right = 0
            }
            let old = self.candidates[self.left], new = self.candidates[self.right]
            guard let before = await self.history.fullText(old), let after = await self.history.fullText(new) else {
                if !Task.isCancelled { self.publish(.problem(L("记录已过期，请重新选择。"))) }
                return
            }
            guard !Task.isCancelled else { return }
            let value = await Task.detached(priority: .userInitiated) {
                DeveloperTool.diff.output(for: after, mode: 0, previous: before)
            }.value
            if !Task.isCancelled { self.publish(value) }
        }
    }

    private func publish(_ value: QuickResult) {
        result = value
        palette?.refreshBar()
        if let change = pendingCopy {
            pendingCopy = nil
            if palette?.app.localPasteboard.changeCount == change, value.usable { copy() }
        }
    }

    func copy() {
        guard let palette else { return }
        if result == nil {
            pendingCopy = palette.app.localPasteboard.changeCount
            return
        }
        guard let result, result.usable, let (data, type) = result.payload else { return }
        palette.app.sampleClipboard()
        let copied = history.writeActionResult(data, type: type, remember: true)
        if copied { palette.app.sampleClipboard() }
        if copied, palette.toolParent == nil { palette.app.recordLaunch("#tool." + tool.rawValue) }
        palette.showNotice(copied ? L("已复制") : L("复制失败"))
        palette.focusSearch()
    }
}

extension PaletteView {
    var canEncodeSearch: Bool {
        page == .launcher && (developer == nil || developer?.request.implicitWords == true) && result == nil && !query.isEmpty && !query.hasPrefix(";")
    }

    func encodeSearch() {
        guard canEncodeSearch else { return }
        let text = search.stringValue
        toolParent = LauncherPosition(query: text, command: current?.launchID, offset: scroll.contentView.bounds.origin)
        transition(forward: true) {
            fillSearch("base64 " + text)
            developer?.setMode(0)
        }
    }

    func fillSearch(_ value: String, selectAll: Bool = false) {
        guard page == .launcher else { return }
        window?.makeFirstResponder(nil)
        search.stringValue = value
        update(newQuery: true)
        focusSearch()
        if selectAll { search.selectText(nil) }
        else { search.currentEditor()?.selectedRange = NSRange(location: value.utf16.count, length: 0) }
    }

    func showDeveloperTool(_ request: DeveloperTool.Request) {
        if developer?.request != request {
            clearDeveloperTool()
            let model = DeveloperSession(request: request, palette: self)
            developer = model
            let host = NSHostingView(rootView: DeveloperToolView(model: model))
            host.sizingOptions = []
            developerView = host
            bodyView.addSubview(host)
            model.refresh()
        }
        reload()
    }

    func clearDeveloperTool() {
        developer?.stop()
        developer = nil
        developerView?.removeFromSuperview()
        developerView = nil
    }
}
