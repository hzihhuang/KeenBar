import ServiceManagement
import SwiftUI

struct GeneralSettings: View {
    @ObservedObject var app: AppDelegate
    @State private var usage: AppStorage.Usage?
    @State private var loading = false
    @State private var clearing = false
    private func refresh() {
        guard !loading else { return }
        loading = true
        let db = app.database
        let testing = app.testing
        Task {
            let result = await Task.detached(priority: .utility) {
                Result { try AppStorage.usage(database: db, testing: testing) }
            }.value
            loading = false
            switch result {
            case .success(let value): usage = value
            case .failure(let error): app.changed(error.localizedDescription)
            }
        }
    }
    private func size(_ value: Int64) -> String { ByteCountFormatter.string(fromByteCount: value, countStyle: .file) }

    private func clear(_ name: String, _ key: String) -> some View {
        OptionRow(L("清除%@", name), icon: key == "clipboard" ? "doc.on.clipboard" : "viewfinder") {
            Button(L("清除")) {
                guard let window = app.window else { return }
                let detail = key == "clipboard" ? L("同时清除所有收藏记录。") : L("已保存到其他文件夹的截图将保留。")
                app.confirmDestructiveAction(in: window, title: L("清除%@？", name), detail: detail, button: L("清除")) { ok in
                    guard ok else { return }
                    clearing = true
                    app.clearStoredHistory(key) { _, error in
                        clearing = false
                        app.changed(error ?? "")
                        refresh()
                    }
                }
            }.disabled(clearing)
        }
    }

    private var storage: some View {
        SettingsCard(L("存储")) {
            OptionRow(L("总占用 ") + (usage.map { size($0.total) } ?? "—"), icon: "externaldrive") {
                Button(loading ? L("读取中…") : L("刷新"), action: refresh).disabled(loading)
            }
            Divider()
            if let usage {
                LazyVGrid(columns: [.init(.flexible()), .init(.flexible())], spacing: 10) {
                    ForEach(usage.items.indices, id: \.self) { i in
                        HStack {
                            Text(usage.items[i].0).foregroundStyle(.secondary)
                            Spacer()
                            Text(size(usage.items[i].1))
                        }.font(.caption)
                    }
                }.padding(12)
                Divider()
            }
            clear(L("剪贴板历史"), "clipboard")
            Divider()
            clear(L("截图与贴图历史"), "screenshots")
            Divider()
            OptionRow(L("卸载启览"), L("将当前应用和本机数据移到废纸篓。"), icon: "exclamationmark.circle") {
                Button(L("卸载"), role: .destructive) {
                    guard let window = app.window else { return }
                    app.confirmUninstall(from: window) { _, error in if let error { app.changed(error) } }
                }.disabled(clearing || app.testing)
            }
        }
        .task(id: app.settingsVisible) {
            guard app.settingsVisible else { return }
            while !Task.isCancelled {
                refresh()
                try? await Task.sleep(for: .seconds(20))
            }
        }
    }

    var body: some View {
        SettingsCard(L("启动")) {
            let login = app.loginStatus
            OptionRow(L("登录时启动"), login == "approval" ? L("请在系统设置中允许登录项。") : L("登录 Mac 后在菜单栏后台运行，不打开设置窗口。"), icon: "power") {
                if login == "approval" { Button(L("打开登录项")) { SMAppService.openSystemSettingsLoginItems() } }
                Toggle(
                    L("登录时启动"),
                    isOn: Binding(
                        get: { login == "on" || login == "approval" },
                        set: { app.changed(app.setLoginItem($0) ?? "") })
                ).labelsHidden().toggleStyle(.switch)
            }
        }
        SettingsCard(L("显示")) {
            OptionRow(L("外观"), L("设置和剪贴板历史使用同一套外观。"), icon: "sun.max") {
                Picker(
                    L("外观"),
                    selection: Binding(
                        get: { app.theme },
                        set: { value in
                            app.set(value.rawValue, "theme")
                            app.window?.appearance = value.appearance
                            app.clipboardWindow?.appearance = value.appearance
                        })
                ) {
                    Text(L("跟随系统")).tag(AppDelegate.Theme.system)
                    Text(L("浅色")).tag(AppDelegate.Theme.light)
                    Text(L("深色")).tag(AppDelegate.Theme.dark)
                }.labelsHidden().frame(width: 115)
            }
            Divider()
            InterfaceControls(app: app)
        }
        storage
    }
}

struct InstalledAppPicker: View {
    @ObservedObject var app: AppDelegate
    var excluding: Set<String> = []
    let select: (InstalledApp) -> Void
    @State private var query = ""

    var body: some View {
        let matches = app.apps.filter { item in
            !item.id.hasPrefix("/") && !excluding.contains(item.id.lowercased())
                && (query.isEmpty || [item.title, item.filename, item.id].contains {
                    $0.localizedCaseInsensitiveContains(query)
                })
        }
        VStack {
            TextField(L("搜索应用"), text: $query).autocorrectionDisabled()
            ScrollView {
                LazyVStack(alignment: .leading) {
                    if matches.isEmpty { Text(app.scanning ? L("正在读取应用…") : L("没有匹配的应用")).foregroundStyle(.secondary) }
                    ForEach(matches, id: \.id) { item in
                        Button { select(item) } label: {
                            HStack {
                                Image(nsImage: app.iconCache.icon(at: item.url))
                                Text(item.title).lineLimit(1)
                                Spacer()
                            }.contentShape(Rectangle()).settingsFocus(cornerRadius: 6)
                        }.buttonStyle(.plain).padding(4).help(item.url.path)
                    }
                }
            }
        }.padding().frame(width: 300, height: 320)
            .scaleEffect(app.interfaceSize.scale)
            .frame(width: 300 * app.interfaceSize.scale, height: 320 * app.interfaceSize.scale)
    }
}

struct ApplicationSettings: View {
    @ObservedObject var app: AppDelegate
    @State private var query = ""
    @State private var index = 0
    @FocusState private var focused: Bool
    var body: some View {
        let apps = app.apps.filter { item in
            query.isEmpty
                || [item.title, item.filename, item.id].contains { $0.localizedCaseInsensitiveContains(query) }
        }
        ScrollViewReader { proxy in
            SettingsCard(L("应用快捷键  %ld", apps.count)) {
                HStack {
                    Image(systemName: "magnifyingglass")
                    TextField(L("搜索应用…"), text: $query).autocorrectionDisabled().focused($focused)
                        .onSubmit { if apps.indices.contains(index) { app.launch(apps[index].id) } }
                        .onChange(of: query) { index = 0 }
                        .onKeyPress(keys: [.upArrow, .downArrow]) { key in
                            guard !apps.isEmpty else { return .ignored }
                            index = min(apps.count - 1, max(0, index + (key.key == .upArrow ? -1 : 1)))
                            proxy.scrollTo(apps[index].id)
                            return .handled
                        }
                    Button {
                        app.refreshApps()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }.disabled(app.scanning)
                }.padding(12)
                Divider()
                OptionRow(L("呼出应用列表"), icon: "keyboard") { app.hotkey("#apps") }
            }
            LazyVStack(spacing: 2) {
                ForEach(apps.indices, id: \.self) { i in
                    let item = apps[i]
                    HStack {
                        Button {
                            app.launch(item.id)
                        } label: {
                            HStack {
                                Image(nsImage: app.iconCache.icon(at: item.url)).resizable().frame(
                                    width: 24, height: 24)
                                VStack(alignment: .leading) {
                                    Text(item.title).fontWeight(.medium)
                                    if item.filename != item.title {
                                        Text(item.filename).foregroundStyle(.secondary).font(.caption)
                                    }
                                }
                                Spacer()
                            }.contentShape(Rectangle()).settingsFocus()
                        }.buttonStyle(.plain).help(item.url.path)
                        app.hotkey(item.id)
                    }.padding(.horizontal, 12).frame(height: 46)
                        .background(
                            i == index ? Color(nsColor: .selectedWash) : .clear, in: RoundedRectangle(cornerRadius: 8)
                        )
                        .id(item.id)
                }
                if apps.isEmpty { Text(app.scanning ? L("正在查找应用…") : L("没有匹配的应用")).padding() }
            }
        }.disabled(!app.appsEnabled)
        .onAppear { focused = app.shortcutCapture == nil }
        .onChange(of: app.pendingShortcutApp, initial: true) {
            guard let target = app.pendingShortcutApp else { return }
            app.pendingShortcutApp = nil
            focused = false
            query = target
        }
    }
}

struct SearchToolsSettings: View {
    @ObservedObject var app: AppDelegate
    var body: some View {
        Group {
            SettingsCard(L("全局搜索")) {
                OptionRow(L("呼出全局搜索"), L("搜索应用和功能，默认 ⌘ 空格。"), icon: "magnifyingglass") {
                    Button(L("打开搜索")) { app.show("launcher") }
                    app.hotkey("#launcher")
                }
                Divider()
                OptionRow(L("系统聚焦快捷键"), L("要把 ⌘ 空格留给启览，请在「聚焦」中关闭「显示聚焦搜索」。"), icon: "keyboard") {
                    Button(L("打开键盘快捷键")) {
                        let links = [
                            "x-apple.systempreferences:com.apple.Keyboard-Settings.extension?Shortcuts",
                            "x-apple.systempreferences:com.apple.preference.keyboard",
                        ]
                        if !links.compactMap(URL.init(string:)).contains(where: { NSWorkspace.shared.open($0) }) {
                            app.changed(L("无法打开系统键盘设置。"))
                        }
                    }
                }
            }
            SettingsCard(L("在全局搜索中试用")) {
                DeveloperToolSettings(app: app)
            }
            SettingsCard(L("计算功能")) {
                feature("arithmetic", L("算式与日期"), L("2^10、sqrt(144)、7%3、200*15%、200打8折、0xFF、今天+30天"))
                Divider()
                feature("units", L("单位换算"), L("32px、2rem、2em、10vw、10vh、1024MB、2h30m"))
            }
            SettingsCard(L("单位换算基准")) {
                ForEach(["rem", "em", "viewportWidth", "viewportHeight"], id: \.self) { key in
                    let title = ["rem": "1 rem", "em": "1 em", "viewportWidth": L("视口宽度"), "viewportHeight": L("视口高度")][key]!
                    OptionRow(title) {
                        TextField(
                            title,
                            value: Binding(
                                get: { app.calculatorBases[key] ?? 0 },
                                set: { value in
                                    if value.isFinite && value > 0 {
                                        app.set(value, "calculatorBasis." + key)
                                    } else {
                                        app.changed(L("请输入大于 0 的数值。"))
                                    }
                                }), format: .number.grouping(.never)
                        ).frame(width: 92)
                        Text("px")
                    }
                }
            }
        }.disabled(!app.launcherEnabled)
    }
    private func feature(_ id: String, _ title: String, _ hint: String) -> some View {
        OptionRow(title, hint, icon: "function") {
            Toggle(
                title,
                isOn: Binding(
                    get: { !app.disabledCalculatorFeatures.contains(id) },
                    set: { enabled in
                        var disabled = app.disabledCalculatorFeatures
                        if enabled { disabled.remove(id) } else { disabled.insert(id) }
                        app.set(disabled.sorted(), "disabledCalculatorFeatures")
                    })
            ).labelsHidden().toggleStyle(.switch)
        }
    }
}
