import FinderSync
import SwiftUI
import UniformTypeIdentifiers

struct FinderSettings: View {
    @ObservedObject var app: AppDelegate
    @Binding var options: FinderOptions
    @State private var draft = ""
    @State private var adding = false
    @State private var pickingTerminal = false

    private var order: [FinderOperation] { FinderOperation.ordered(options.menuOrder) }

    private func update(_ edit: (inout FinderOptions) -> Void) {
        var next = options
        edit(&next)
        do {
            try app.saveFinderOptions(next)
            options = next
            app.changed()
        } catch { app.changed(error.localizedDescription) }
    }

    private func toggle(_ key: WritableKeyPath<FinderOptions, Bool>) -> Binding<Bool> {
        Binding(get: { options[keyPath: key] }, set: { enabled in update { $0[keyPath: key] = enabled } })
    }

    private func selectTerminal(_ url: URL) {
        guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier, bundle.executableURL != nil else {
            app.changed("无法使用这个应用，请重新选择终端。")
            return
        }
        let title = url.deletingPathExtension().lastPathComponent
        update { $0.terminal = FinderTerminal(bundleID: id, title: title, path: url.path) }
    }

    private func chooseTerminal() {
        guard let window = app.window else { return }
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.applicationBundle]
        picker.directoryURL = URL(fileURLWithPath: "/Applications")
        picker.prompt = "选择终端"
        picker.beginSheetModal(for: window) { response in
            if response == .OK, let url = picker.url { selectTerminal(url) }
        }
    }

    private func add() {
        var value = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix(".") { value.removeFirst() }
        guard !value.isEmpty, value.count <= 80, !value.contains("."), !value.contains(where: \.isWhitespace),
            FinderActions.validName(value),
            !options.templates.contains(where: { $0.fileExtension.lowercased() == value.lowercased() })
        else {
            app.changed("请填写有效且未添加过的扩展名。")
            return
        }
        update { $0.templates.append(FinderTemplate(id: UUID().uuidString, fileExtension: value)) }
        if app.notice.isEmpty {
            adding = false
            draft = ""
        }
    }

    private func handle(_ name: String) -> some View {
        Image(systemName: "line.3.horizontal").foregroundStyle(.secondary).padding(8)
            .contentShape(Rectangle()).draggable(name).help("拖动以排序")
    }

    @ViewBuilder private func action(_ operation: FinderOperation) -> some View {
        HStack {
            handle("menu-" + operation.rawValue)
            switch operation {
            case .create:
                Text("新建文件")
                Spacer()
                Toggle("新建文件", isOn: toggle(\.create)).labelsHidden()
            case .copy:
                VStack(alignment: .leading) {
                    Text("拷贝文件位置")
                    Text("Git 项目内优先拷贝相对路径").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("拷贝文件位置", isOn: toggle(\.copyPath)).labelsHidden()
            case .terminal:
                Text("打开终端")
                Spacer()
                if options.terminal.bundleID != FinderTerminal.system.bundleID {
                    Button("恢复系统终端") { update { $0.terminal = .system } }
                }
                Button("搜索应用") { pickingTerminal = true }
                    .popover(isPresented: $pickingTerminal) {
                        InstalledAppPicker(app: app) { item in
                            pickingTerminal = false
                            selectTerminal(item.url)
                        }
                    }
                Button(action: chooseTerminal) {
                    HStack {
                        if let url = options.terminal.applicationURL {
                            Image(nsImage: app.iconCache.icon(at: url)).resizable().frame(width: 18, height: 18)
                        }
                        Text(
                            options.terminal.bundleID == FinderTerminal.system.bundleID
                                ? "系统终端" : options.terminal.title
                        )
                        .lineLimit(1)
                    }
                }.help("从文件夹选择其他应用")
                Toggle("打开终端", isOn: toggle(\.openTerminal)).labelsHidden()
            }
        }.frame(minHeight: 48).padding(.horizontal, 10).contentShape(Rectangle())
            .dropDestination(for: String.self) { payload, _ in
                guard let key = payload.first, let from = order.firstIndex(where: { "menu-" + $0.rawValue == key }),
                    let to = order.firstIndex(of: operation), from != to
                else { return false }
                var next = order
                next.insert(next.remove(at: from), at: to)
                update { $0.menuOrder = next }
                return true
            }
    }

    private func template(_ item: FinderTemplate) -> some View {
        HStack {
            handle(item.id)
            Text(item.title)
            Spacer()
            Button {
                guard let window = app.window else { return }
                app.confirmDestructiveAction(
                    in: window, title: "删除「\(item.title)」模板？",
                    detail: "将从「新建文件」菜单中移除这个模板。", button: "删除"
                ) { ok in
                    if ok { update { $0.templates.removeAll { $0.id == item.id } } }
                }
            } label: {
                Image(systemName: "trash")
            }.buttonStyle(.plain).help("删除模板")
        }.frame(minHeight: 44).padding(.horizontal, 10).contentShape(Rectangle())
            .dropDestination(for: String.self) { payload, _ in
                guard let key = payload.first, let from = options.templates.firstIndex(where: { $0.id == key }),
                    let to = options.templates.firstIndex(where: { $0.id == item.id }), from != to
                else { return false }
                update { options in
                    let value = options.templates.remove(at: from)
                    options.templates.insert(value, at: to)
                }
                return true
            }
    }

    var body: some View {
        PermissionCard(
            app: app, title: "Finder 扩展", granted: !app.testing && FIFinderSyncController.isExtensionEnabled,
            hint: "在管理扩展中启用「启览 · 右键工具」。", reveal: false
        ) { FinderActions.showExtensionSettings() }
        Group {
            SettingsCard("菜单项目") {
                ForEach(order, id: \.rawValue) { item in
                    if item != order.first { Divider() }
                    action(item)
                }
            }
            SettingsCard("文件模板") {
                ForEach(options.templates, id: \.id) { item in
                    template(item)
                    Divider()
                }
                HStack {
                    if adding {
                        TextField("文件扩展名，例如 .tsx", text: $draft).onSubmit(add)
                        Button("取消") {
                            adding = false
                            draft = ""
                            app.changed()
                        }
                        Button("添加模板", action: add)
                    } else {
                        Button("＋ 添加模板") { adding = true }
                    }
                }.padding(12)
            }
        }.disabled(!options.enabled).toggleStyle(.switch).controlSize(.small)
    }
}
