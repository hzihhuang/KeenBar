import SwiftUI
import Carbon
import UniformTypeIdentifiers

@MainActor
final class QuickActionController: ObservableObject {
    unowned let app: AppDelegate
    // The palette window is reused. Async completions belong to a single invocation.
    private var session: UUID?
    private var panel: NSWindow? { session == nil ? nil : app.clipboardWindow }
    var canReturn: Bool { app.palette?.actionParent != nil }
    private struct Step {
        let source: QuickSource
        let operation: QuickOperation
        let result: QuickResult
        let origin: String
        let query: String
        let clip: String?
        let shot: UUID?
        let quality: Int
        let compare: String
        let candidates: [ClipboardHistory.Entry]
    }
    private var steps = [Step]()
    var canContinue: Bool { !waiting && result?.usable == true && operation.allowsPaste }
    var stepCount: Int { steps.count }

    func advance() {
        guard canContinue, let source, let result, let palette = app.palette else { return }
        guard steps.count < 12 else { message = L("已到 12 步，可按 Esc 返回"); return }
        if case .picture = result, steps.contains(where: { $0.source.image != nil }), source.image != nil {
            message = L("请先复制图片或将图片转为文字。")
            return
        }
        steps.append(Step(source: source, operation: operation, result: result, origin: origin,
                          query: palette.search.stringValue, clip: currentID, shot: screenshotID,
                          quality: quality, compare: compareID, candidates: candidates))
        preview?.cancel()
        currentID = nil
        screenshotID = nil
        compareID = ""
        candidates = []
        palette.search.stringValue = ""
        origin = L("第 %ld 步 · ", steps.count + 1) + operation.title
        self.result = nil
        self.source = nil
        waiting = true
        load = Task { [weak self] in
            guard let self else { return }
            self.waiting = false
            switch result {
            case .text(let value): await self.populate(.init(text: value))
            case .picture(let value): await self.populate(.init(isImage: true), image: value)
            case .problem: break
            }
            guard !Task.isCancelled else { return }
            self.load = nil
            self.suggestNext()
        }
        palette.focusSearch()
        PaletteMotion.show(palette.animatedContent, .detail)
    }

    private func suggestNext() {
        guard let source, app.palette?.query.isEmpty == true, source.image == nil else { return }
        if let next = source.actions.dropFirst().first, [.formatJSON, .unescapeJSON, .decode, .baseDecode, .jwt, .parameters].contains(next) {
            let formatted = steps.last?.operation == .formatJSON || origin == DeveloperTool.json.title
            choose(next == .formatJSON && formatted ? .typescript : next)
        }
    }

    private func restoreStep() {
        guard let step = steps.popLast(), let palette = app.palette else { return }
        load?.cancel()
        load = nil
        preview?.cancel()
        waiting = false
        source = step.source
        currentID = step.clip
        screenshotID = step.shot
        origin = step.origin
        quality = step.quality
        compareID = step.compare
        candidates = step.candidates
        message = ""
        palette.search.stringValue = step.query
        filter(step.query)
        preview?.cancel()
        operation = step.operation
        result = step.result
        palette.focusSearch()
        PaletteMotion.show(palette.animatedContent, .returning)
    }

    private var load: Task<Void, Never>?
    private var preview: Task<Void, Never>?
    private var currentID: String?
    private var screenshotID: UUID?
    var destinationIcon: NSImage? { target?.icon }
    private var target: NSRunningApplication?
    private var waiting = false
    var copyInFlight = false
    var isPresented: Bool { session != nil || load != nil }
    var destination: String? { target?.localizedName }
    @Published private(set) var matches: [QuickOperation] = []
    @Published private(set) var source: QuickSource?
    @Published private(set) var origin = ""
    @Published private(set) var operation: QuickOperation = .plain
    @Published private(set) var result: QuickResult?
    @Published private(set) var failure: SelectionReader.Failure?
    @Published private(set) var candidates: [ClipboardHistory.Entry] = []
    @Published private(set) var compareID = ""
    @Published var message = ""
    @Published var quality = 78

    init(app: AppDelegate) { self.app = app }

    func toggleSelection() {
        guard !app.pastePending, app.clipboardWindow?.attachedSheet == nil else { return }
        if isPresented { dismiss(returning: true); return }
        guard !copyInFlight, !app.screenshotTools.isCapturing else { return }
        if app.clipboardWindow?.isKeyWindow == true, let palette = app.palette {
            palette.openActions()
            return
        }
        target = app.externalForeground()
        origin = (target?.localizedName ?? L("当前应用")) + L(" · 选区")
        load = Task { [weak self] in
            guard let self else { return }
            do {
                guard let target = self.target else { throw SelectionReader.Failure.empty }
                let item = try await SelectionReader.read(from: target, app: self.app)
                guard !Task.isCancelled, self.app.externalForeground()?.processIdentifier == target.processIdentifier else {
                    throw SelectionReader.Failure.changed
                }
                guard self.present() else { return }
                self.app.recordLaunch("#actions")
                await self.populate(item)
            } catch {
                guard !Task.isCancelled else { return }
                self.failure = error as? SelectionReader.Failure ?? .unavailable
                _ = self.present()
            }
            if !Task.isCancelled { self.load = nil }
        }
    }

    func openHistory(_ entry: ClipboardHistory.Entry) {
        guard app.actionsEnabled, !isPresented, !copyInFlight, app.clipboardWindow?.attachedSheet == nil else { return }
        target = app.clipboardTarget
        origin = entry.displaySource.map { L("剪贴板历史 · ") + $0 } ?? L("剪贴板历史")
        currentID = entry.id
        guard present() else { return }
        load = Task { [weak self] in
            guard let self else { return }
            let content = await self.app.history.actionContent(for: entry)
            if !Task.isCancelled { await self.populate(content) }
            if !Task.isCancelled { self.load = nil }
        }
    }

    func openScreenshot(_ id: UUID) {
        guard !isPresented, !copyInFlight, app.screenshotEnabled else { return }
        origin = L("截图历史")
        target = app.externalForeground()
        screenshotID = id
        guard present() else { return }
        load = Task { [weak self] in
            guard let self else { return }
            let entry = await self.app.screenshotHistory.entry(id: id, includeRecall: false)
            guard !Task.isCancelled else { return }
            let pixels = entry?.image
            let image = await Task.detached(priority: .userInitiated) { () -> QuickImage? in
                guard let pixels, let png = encodeScreenshot(pixels, type: .png) else { return nil }
                return QuickImage(pixels: pixels, bytes: png)
            }.value
            guard !Task.isCancelled else { return }
            if let image, self.app.screenshotHistory.contains(id) {
                await self.populate(.init(isImage: true), image: image)
            } else { self.failure = .unavailable }
            if !Task.isCancelled { self.load = nil }
        }
    }

    func openResult(_ result: QuickResult, origin: String) {
        guard !isPresented, !copyInFlight, result.usable else { return }
        self.origin = origin
        target = app.externalForeground()
        guard present() else { return }
        load = Task { [weak self] in
            switch result {
            case .text(let value): await self?.populate(.init(text: value))
            case .picture(let image): await self?.populate(.init(isImage: true), image: image)
            case .problem: break
            }
            if !Task.isCancelled { self?.load = nil; self?.suggestNext() }
        }
    }

    func openClipboard() {
        guard app.actionsEnabled, !app.pastePending, !copyInFlight, app.clipboardWindow?.attachedSheet == nil else { return }
        let destination = target ?? app.externalForeground()
        let reuse = session != nil
        if isPresented { resetSession() }
        target = destination
        origin = L("系统剪贴板")
        let content = app.history.currentActionContent(frontmost: nil)
        if reuse {
            // Retry with the clipboard after an unavailable selection, without changing the parent.
            session = UUID()
            app.palette?.focusSearch()
        } else {
            guard present() else { return }
        }
        load = Task { [weak self] in
            await self?.populate(content)
            if !Task.isCancelled { self?.load = nil }
        }
    }

    private func populate(_ content: ClipboardHistory.ActionContent?, image: QuickImage? = nil) async {
        guard !Task.isCancelled else { return }
        guard let content else { failure = .unavailable; return }
        let allowPin = app.screenshotEnabled
        let allowCompare = app.history.recording && app.history.count > 0
        let edit = screenshotID != nil
        let saved = currentID.map { app.history.favorites.contains($0) }
        let source = await Task.detached(priority: .userInitiated) {
            QuickSource(content, allowPin: allowPin, allowCompare: allowCompare, prepared: image, editable: edit, saved: saved)
        }.value
        guard !Task.isCancelled, panel != nil else { return }
        guard !source.actions.isEmpty else { failure = .unavailable; return }
        self.source = source
        filter(app.palette?.query ?? "")
    }

    private func present() -> Bool {
        session = UUID()
        app.show("actions")
        guard app.palette?.page == .actions else { resetSession(); return false }
        return true
    }

    func dismiss(returning: Bool = false) {
        guard isPresented else { return }
        if returning && !steps.isEmpty { restoreStep(); return }
        let wasVisible = session != nil
        guard wasVisible else { resetSession(); return }
        if returning && canReturn {
            app.palette?.returnFromActions()
            resetSession()
        } else if returning {
            app.dismissPalette()
        } else {
            app.hideClipboard()
        }
    }

    func resetSession() {
        steps = []
        session = nil
        load?.cancel()
        load = nil
        preview?.cancel()
        preview = nil
        app.history.cancelSearch("quickCompare")
        matches = []
        origin = ""
        currentID = nil
        screenshotID = nil
        target = nil
        result = nil
        failure = nil
        candidates = []
        compareID = ""
        source = nil
        message = ""
        waiting = false
    }

    func filter(_ text: String) {
        guard let source, !waiting else { return }
        let query = SearchIndex.Query(String(text.prefix(160)))
        matches = text.isEmpty ? source.actions : source.actions.compactMap { action in
            action.score(query).map { (action, $0) }
        }.sorted { $0.1 > $1.1 }.map { $0.0 }
        guard let first = matches.first else {
            preview?.cancel()
            app.history.cancelSearch("quickCompare")
            result = nil
            message = ""
            return
        }
        if first != operation || result == nil { choose(first) }
    }

    func move(_ offset: Int) {
        guard let index = matches.firstIndex(of: operation) else { return }
        choose(matches[(index + matches.count + offset) % matches.count])
    }

    func compareWith(_ id: String) {
        compareID = id
        choose(.compare)
    }

    func choose(_ action: QuickOperation) {
        guard let source, matches.contains(action), !waiting else { return }
        operation = action
        preview?.cancel()
        app.history.cancelSearch("quickCompare")
        message = ""
        result = nil
        let quality = quality
        preview = Task { [weak self] in
            guard let self else { return }
            var other: String?
            if action == .compare {
                if self.candidates.isEmpty {
                    let (entries, _) = await self.app.history.page(surface: "quickCompare", query: "",
                        scope: .init(kind: .text), offset: 0, limit: 101)
                    guard !Task.isCancelled else { return }
                    self.candidates = Array(entries.lazy.filter { $0.id != self.currentID }.prefix(100))
                    self.compareID = self.candidates.first?.id ?? ""
                }
                if let entry = self.candidates.first(where: { $0.id == self.compareID }) {
                    other = await self.app.history.fullText(entry)
                }
            }
            if action == .compress || action == .ocr { try? await Task.sleep(for: .milliseconds(160)) }
            guard !Task.isCancelled else { return }
            let comparison = other
            let output = await Task.detached(priority: .userInitiated) {
                source.transform(action, comparison: comparison, quality: quality)
            }.value
            guard !Task.isCancelled else { return }
            self.result = output
        }
    }

    func run() {
        guard !waiting, let source, let result, result.usable else { return }
        switch operation {
        case .open:
            guard let link = source.link, NSWorkspace.shared.open(link) else { message = L("无法打开链接"); return }
            dismiss()
        case .reveal:
            NSWorkspace.shared.activateFileViewerSelecting(source.content.files)
            dismiss()
        case .star, .unstar:
            guard let id = currentID, app.history.contains(id) else { message = L("这条记录已过期"); return }
            let saved = operation == .star
            app.history.setFavorite(id, enabled: saved)
            _ = app.history.prune()
            dismiss(returning: true)
            app.palette?.showNotice(saved ? L("已收藏") : L("已取消收藏"))
        case .remove:
            guard let id = currentID, let panel, let session else { return }
            app.confirmDestructiveAction(in: panel, title: L("删除这条记录？"), detail: L("记录和关联的历史数据将从本机移除。"), button: L("删除")) {
                [weak self] ok in
                guard let self, self.session == session, ok else { return }
                do {
                    try self.app.history.remove(id)
                    self.dismiss(returning: true)
                    // Returning already refreshes the parent list. A second reload cancels the row animation.
                    self.app.objectWillChange.send()
                } catch { self.message = L("删除失败，请检查存储目录。") }
            }
        case .edit:
            guard let id = screenshotID, let session, let screen = panel?.screen else { return }
            waiting = true
            load = Task { [weak self] in
                guard let self else { return }
                let entry = await self.app.screenshotHistory.entry(id: id, includeRecall: true)
                guard !Task.isCancelled, self.session == session else { return }
                self.waiting = false
                self.load = nil
                guard let entry, self.app.screenshotEnabled, !self.app.screenshotTools.isCapturing else {
                    self.message = L("这张截图暂时无法编辑")
                    return
                }
                self.dismiss()
                self.app.screenshotTools.editHistory(entry, on: screen)
            }
        case .pin:
            if let id = screenshotID, app.palette?.librarySearch?.shot == id {
                dismiss(returning: true)
                app.palette?.useLibrarySelection()
                return
            }
            guard case .picture(let image) = result, app.screenshotEnabled else { return }
            dismiss()
            app.screenshotTools.pinQuickImage(image.pixels)
        case .save, .compress: save()
        default: copy()
        }
    }

    func copy(keepOpen: Bool = false) {
        guard let session, !waiting, let result, result.usable, let (bytes, type) = result.payload else { return }
        app.sampleClipboard()
        guard app.history.writeActionResult(bytes, type: type, remember: true) else {
            message = L("无法写入剪贴板")
            return
        }
        app.sampleClipboard()
        message = L("已复制")
        if keepOpen { return }
        waiting = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.38) { [weak self] in
            if self?.session == session { self?.app.dismissPalette() }
        }
    }

    func save() {
        guard let session, !waiting, let panel, panel.attachedSheet == nil, case .picture(let image) = result else { return }
        let picker = NSSavePanel()
        picker.allowedContentTypes = [image.jpeg ? .jpeg : .png]
        picker.nameFieldStringValue = (operation == .qr ? L("二维码") : L("图片")) + (image.jpeg ? ".jpg" : ".png")
        picker.canCreateDirectories = true
        picker.beginSheetModal(for: panel) { [weak self] response in
            guard let self, self.session == session, response == .OK, let url = picker.url else { return }
            do {
                try image.bytes.write(to: url, options: .atomic)
                self.dismiss()
            } catch { self.message = L("无法保存，请换一个位置") }
        }
    }

    func paste() {
        guard operation.allowsPaste, let session, let panel, !waiting, !app.pastePending, let target, !target.isTerminated,
              let result, result.usable, let (bytes, type) = result.payload else { return }
        guard app.accessibility() else {
            message = L("请先允许辅助功能")
            _ = app.accessibility(true)
            return
        }
        waiting = true
        app.pastePending = true
        let change = app.localPasteboard.changeCount
        panel.orderOut(nil)
        if !target.isActive {
            NSApp.yieldActivation(to: target)
            _ = target.activate(options: [])
        }
        Task { [weak self, weak panel] in
            guard let self else { return }
            defer { self.app.pastePending = false }
            for _ in 0..<28 {
                try? await Task.sleep(for: .milliseconds(30))
                guard self.session == session else { return }
                if target.isTerminated || self.app.localPasteboard.changeCount != change { break }
                let held = CGEventSource.flagsState(.combinedSessionState)
                    .intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift])
                guard target.isActive, held.isEmpty else { continue }
                if !IsSecureEventInputEnabled(), self.app.sendCommandKey(kVK_ANSI_V, to: target, prepare: {
                    self.app.history.writeActionResult(bytes, type: type, remember: false)
                }) {
                    self.dismiss()
                    return
                }
                break
            }
            guard let panel, self.session == session else { return }
            self.waiting = false
            self.message = L("未能安全切回原应用，已取消粘贴")
            panel.makeKeyAndOrderFront(nil)
            self.app.palette?.focusSearch()
        }
    }
}
