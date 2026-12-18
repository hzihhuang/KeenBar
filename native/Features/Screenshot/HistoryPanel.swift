import SwiftUI
import UniformTypeIdentifiers

final class HistoryPanel: NSPanel {
    var onDismiss: (() -> Void)?
    override var canBecomeKey: Bool { true }

    init<Content: View>(title: String, size: CGSize, screen: NSScreen?, content: Content) {
        super.init(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable],
                   backing: .buffered, defer: false)
        self.title = title
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        level = .floating
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        let host = NSHostingView(rootView: content)
        host.sizingOptions = []
        contentView = host
        minSize = CGSize(width: 460, height: 330)
        if let frame = (screen ?? NSScreen.main)?.visibleFrame {
            setFrameOrigin(CGPoint(x: frame.midX - self.frame.width / 2, y: frame.midY - self.frame.height / 2))
        }
    }

    override func cancelOperation(_ sender: Any?) { close() }
    override func close() {
        super.close()
        contentView = nil
        onDismiss?()
        onDismiss = nil
    }
}

struct ScreenshotGallery: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var selectionGroup
    @ObservedObject var history: ScreenshotHistory
    let inCapture: Bool
    var records: [ScreenshotHistory.Record]? = nil
    var selected: String? = nil
    var columns: Int? = nil
    var openActions: ((String) -> Void)? = nil
    let select: @MainActor (UUID, Bool) async -> Bool
    @State private var loading: UUID?
    @State private var failed = false
    @State private var copied: UUID?
    var body: some View {
        let items = records ?? Array(history.records.reversed())
        VStack(spacing: 0) {
            HStack {
                Text("\(items.count) 张").font(.headline).monospacedDigit()
                Spacer()
                if failed {
                    Text("未能读取或复制截图，请重试").foregroundStyle(.red)
                } else if copied != nil {
                    Text("已复制截图").foregroundStyle(Color(nsColor: .violet))
                } else {
                    Text(inCapture ? "点击缩略图回到截图编辑" : "点击缩略图贴到屏幕，或点击复制按钮")
                        .foregroundStyle(.secondary)
                }
            }.padding(.horizontal, 18).frame(height: 46)
            Divider()
            if items.isEmpty {
                ContentUnavailableView(history.records.isEmpty ? "暂无截图" : "没有匹配的截图", systemImage: "photo.on.rectangle",
                    description: Text(history.records.isEmpty ? "复制、保存或贴出的图片会显示在这里。" : "试试今天、昨天、日期或时间。"))
            } else {
                ScrollViewReader { proxy in
                    let grid = columns.map { Array(repeating: GridItem(.flexible(), spacing: 12), count: $0) }
                        ?? [GridItem(.adaptive(minimum: 188, maximum: 320), spacing: 12)]
                    ScrollView {
                        LazyVGrid(columns: grid, spacing: 12) {
                            ForEach(items) { item in
                                VStack(spacing: 6) {
                                    Button { choose(item.id) } label: {
                                        ScreenshotTile(history: history, id: item.id, selected: selected == item.id.uuidString)
                                            .overlay { if loading == item.id { ProgressView().controlSize(.small) } }
                                    }.buttonStyle(.plain)
                                        .help(inCapture ? "回看并编辑" : "贴图")
                                        .onDrag { dragScreenshot(item.id) }
                                    HStack {
                                        Text(item.date, format: .dateTime.month().day().hour().minute()).lineLimit(1)
                                            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                                        Spacer()
                                        if let openActions {
                                            Button { openActions(item.id.uuidString) } label: {
                                                Image(systemName: "ellipsis").frame(width: 20, height: 20)
                                            }.buttonStyle(.borderless).help("这张截图的快捷操作")
                                        }
                                        if !inCapture {
                                            Button { choose(item.id, copy: true) } label: {
                                                Image(systemName: copied == item.id ? "checkmark" : "doc.on.doc").frame(width: 24, height: 20)
                                                    .contentTransition(.symbolEffect(.replace))
                                                    .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: copied == item.id)
                                            }.buttonStyle(.borderless).help("复制截图")
                                        }
                                    }.padding(.horizontal, 4)
                                }
                                .padding(7)
                                .background(.background, in: RoundedRectangle(cornerRadius: 11))
                                .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(.primary.opacity(0.07)))
                                .modifier(LibrarySelection(selected == item.id.uuidString, in: selectionGroup))
                                .id(item.id.uuidString)
                            }
                        }.padding(14).disabled(loading != nil)
                    }
                    .onChange(of: selected) { if let selected { proxy.scrollTo(selected) } }
                    .onChange(of: columns) { if let selected { proxy.scrollTo(selected) } }
                }
            }
        }.background(Color(nsColor: .paper))
    }

    private func dragScreenshot(_ id: UUID) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.suggestedName = "截图.png"
        provider.registerDataRepresentation(forTypeIdentifier: UTType.png.identifier, visibility: .all) { done in
            Task {
                guard let entry = await history.entry(id: id, includeRecall: false) else {
                    done(nil, CocoaError(.fileNoSuchFile)); return
                }
                let data = await Task.detached { encodeScreenshot(entry.image, type: .png) }.value
                done(data, data == nil ? CocoaError(.fileReadUnknown) : nil)
            }
            return nil
        }
        return provider
    }

    private func choose(_ id: UUID, copy: Bool = false) {
        guard loading == nil else { return }
        loading = id
        copied = nil
        failed = false
        Task {
            failed = !(await select(id, copy))
            loading = nil
            if copy && !failed {
                copied = id
                try? await Task.sleep(for: .seconds(1.2))
                if copied == id { copied = nil }
            }
        }
    }
}

private struct ScreenshotTile: View {
    let history: ScreenshotHistory
    let id: UUID
    let selected: Bool
    @State private var image: CGImage?
    @State private var unavailable = false

    var body: some View {
        ZStack {
            Color.primary.opacity(0.045)
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
            } else if unavailable {
                Image(systemName: "photo.badge.exclamationmark").foregroundStyle(.secondary)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity).frame(height: 125)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .anchorPreference(key: LibraryOrigin.self, value: .bounds) { bounds in
            selected ? LibraryOrigin.Source(bounds: bounds, thumbnail: image) : nil
        }
        .contentShape(Rectangle())
        .task(id: id) {
            guard image == nil else { return }
            let value = await history.thumbnail(id: id)
            guard !Task.isCancelled else { return }
            image = value
            unavailable = value == nil
        }
        .onDisappear { image = nil }
    }
}
