import SwiftUI

struct PermissionCard: View {
    @ObservedObject var app: AppDelegate
    let title: String
    let granted: Bool
    let hint: String
    var reveal = true
    let action: () -> Void
    var body: some View {
        SettingsCard("权限") {
            OptionRow(title + (granted ? "    已允许" : "    未允许"), hint, icon: "checkmark.shield") {
                Button(granted ? "打开系统设置" : "前往授权", action: action)
            }
            if !granted {
                Divider()
                OptionRow("已打开开关？", "授权后请重新检测，必要时重启启览。", icon: "exclamationmark.circle") {
                    if reveal {
                        Button("在访达显示") { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }
                    }
                    Button("重新检测") { app.changed() }
                }
            }
        }
    }
}

struct HistorySettings: View {
    @ObservedObject var app: AppDelegate
    let clipboard: Bool
    @State private var draft = ""
    @FocusState private var editing: Bool
    private var key: String { clipboard ? "clipboard" : "screenshots" }
    private func save() {
        guard let value = Int(draft), HistoryCapacity.isValid(value) else {
            app.changed("容量须为 50 至 2048 MB 的整数。")
            draft = String(app.capacity(for: key))
            return
        }
        if clipboard { app.history.setCapacity(value) } else { app.screenshotHistory.setCapacity(value) }
        app.set(value, key + "HistoryCapacityMB")
    }
    var body: some View {
        SettingsCard("数据与历史") {
            OptionRow("保留时长", clipboard ? "到期自动清理，收藏记录保留。" : "到期自动清理截图与贴图历史。", icon: "clock") {
                Picker(
                    "保留时长",
                    selection: Binding(
                        get: { clipboard ? app.history.retentionDays : app.screenshotRetentionDays },
                        set: { days in
                            if clipboard {
                                app.history.setRetention(days)
                            } else {
                                app.screenshotHistory.setRetention(days)
                            }
                            app.set(days, clipboard ? "retentionDays" : "screenshotRetentionDays")
                        })
                ) {
                    ForEach(ClipboardHistory.retentionChoices.sorted(), id: \.self) { day in Text("\(day) 天").tag(day) }
                }.labelsHidden().frame(width: 95)
            }
            Divider()
            OptionRow("容量上限", "50–2048 MB，超限时优先清理最旧的记录。", icon: "externaldrive") {
                TextField("500", text: $draft).frame(width: 72).focused($editing)
                    .onAppear { draft = String(app.capacity(for: key)) }
                    .onSubmit(save).onChange(of: editing) { if !editing { save() } }
                Text("MB")
            }
        }
    }
}

struct ClipboardSettings: View {
    @ObservedObject var app: AppDelegate
    @State private var picking = false
    var body: some View {
        PermissionCard(app: app, title: "辅助功能", granted: app.accessibility(), hint: "直接粘贴和顺序粘贴需要辅助功能权限。") {
            if !app.testing {
                _ = app.accessibility(true)
                if let url = URL(
                    string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
                {
                    NSWorkspace.shared.open(url)
                }
            }
        }
        SettingsCard("全局快捷键") {
            OptionRow("呼出剪贴板历史", icon: "doc.on.clipboard") {
                Button("打开历史") { app.show("clipboard") }
                app.hotkey("#clipboard")
            }
            Divider()
            OptionRow("顺序粘贴", "从最新一条开始，依次粘贴。", icon: "list.number") { app.hotkey("#sequence") }
        }.disabled(!app.history.recording)
        SnippetSettings(app: app)
        HistorySettings(app: app, clipboard: true)
        SettingsCard("隐私") {
            OptionRow("排除应用", "不记录这些应用后续复制的内容。", icon: "hand.raised") {
                Button("添加应用") { picking = true }
                .popover(isPresented: $picking) {
                    InstalledAppPicker(app: app, excluding: app.history.excludedApps) { item in
                        app.history.setExcludedApp(item.id, enabled: true)
                        app.sampleClipboard()
                        picking = false
                        app.changed()
                    }
                }
            }
            ForEach(app.history.excludedApps.sorted(), id: \.self) { id in
                Divider()
                OptionRow(app.apps.first { $0.id.lowercased() == id }?.title ?? id, id) {
                    Button("移除") {
                        app.history.setExcludedApp(id, enabled: false)
                        app.changed()
                    }
                }
            }
        }
    }
}

struct ScreenshotSettingsView: View {
    @ObservedObject var app: AppDelegate
    @State private var pattern = ""
    @State private var enteringDirectory = false
    @State private var directoryDraft = ""
    @FocusState private var editing: Bool
    private var settings: ScreenshotSaveSettings { ScreenshotSaveSettings(defaults: app.defaults) }

    private func change(_ key: String, _ value: Any) {
        var values = settings.json
        values[key] = value
        guard let next = ScreenshotSaveSettings(values: values) else {
            app.changed("保存设置无效。")
            return
        }
        next.save(to: app.defaults)
        app.changed()
    }
    private func savePattern() {
        guard let value = ScreenshotFilename.pattern(pattern) else {
            pattern = app.screenshotFilenamePattern
            app.changed("请检查文件名模板。可使用 {date}、{time}、{width} 和 {height}。")
            return
        }
        app.set(value, "screenshotFilenamePattern")
    }
    @discardableResult private func useDirectory(_ path: String) -> Bool {
        let expanded = (path as NSString).expandingTildeInPath
        var directory: ObjCBool = false
        guard expanded.hasPrefix("/"), !expanded.contains("\0"), expanded.utf8.count <= 4096,
            FileManager.default.fileExists(atPath: expanded, isDirectory: &directory), directory.boolValue
        else {
            app.changed("请选择已有的文件夹，或输入以 / 或 ~/ 开头的文件夹路径。")
            return false
        }
        change("directory", (expanded as NSString).abbreviatingWithTildeInPath)
        enteringDirectory = false
        return true
    }

    private func choose() {
        guard let window = app.window else { return }
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.canCreateDirectories = true
        picker.prompt = "选择"
        picker.directoryURL = URL(fileURLWithPath: settings.expandedDirectory, isDirectory: true)
        picker.beginSheetModal(for: window) { response in
            if response == .OK, let url = picker.url {
                enteringDirectory = false
                change("directory", (url.path as NSString).abbreviatingWithTildeInPath)
            }
        }
    }
    var body: some View {
        PermissionCard(
            app: app, title: "屏幕录制", granted: !app.testing && ScreenCapturePermission.isGranted(),
            hint: "区域截图需要允许启览读取屏幕画面。"
        ) {
            if !app.testing {
                if ScreenCapturePermission.isGranted() || !ScreenCapturePermission.isGranted(request: true) {
                    ScreenCapturePermission.openSettings()
                }
                app.changed()
            }
        }
        Group {
            SettingsCard("截图增强") {
                OptionRow("长截图与贴图", "框选后点「长截图」并缓慢向下滚动。右键点击贴图可调节不透明度或关闭贴图。", icon: "rectangle.stack") { EmptyView() }
            }
            SettingsCard("基础配置") {
                OptionRow("图片命名", "支持 {date}、{time}、{width}、{height}") {
                    TextField("文件名", text: $pattern).frame(maxWidth: 195).focused($editing)
                        .onAppear { pattern = app.screenshotFilenamePattern }
                        .onSubmit(savePattern).onChange(of: editing) { if !editing { savePattern() } }
                }
                Divider()
                OptionRow("保存位置", settings.directory) {
                    Menu("常用位置") {
                        Button("下载") { useDirectory("~/Downloads") }
                        Button("桌面") { useDirectory("~/Desktop") }
                        Button("图片") { useDirectory("~/Pictures") }
                        Divider()
                        Button("输入路径…") {
                            directoryDraft = settings.directory
                            enteringDirectory = true
                        }
                    }.fixedSize()
                    Button("选择文件夹", action: choose)
                }
                .contentShape(Rectangle())
                .help("也可以将文件夹拖到这里")
                .dropDestination(for: URL.self) { urls, _ in
                    guard urls.count == 1, let url = urls.first, url.isFileURL else { return false }
                    return useDirectory(url.path)
                }
                if enteringDirectory {
                    HStack {
                        TextField("~/Downloads", text: $directoryDraft).autocorrectionDisabled()
                            .onSubmit { useDirectory(directoryDraft) }
                        Button("取消") { enteringDirectory = false }
                        Button("保存") { useDirectory(directoryDraft) }
                    }.padding(.horizontal, 11).padding(.bottom, 8)
                }
                Divider()
                OptionRow("图片格式") {
                    Picker("图片格式", selection: Binding(get: { settings.format.rawValue }, set: { change("format", $0) }))
                    {
                        Text("PNG").tag("png")
                        Text("JPEG").tag("jpeg")
                    }.labelsHidden().frame(width: 105)
                }
                if settings.format == .jpeg {
                    Divider()
                    OptionRow("JPEG 质量") {
                        Slider(
                            value: Binding(get: { Double(settings.quality) }, set: { change("quality", Int($0)) }),
                            in: 1...100, step: 1
                        ).frame(width: 130)
                        Text("\(settings.quality)%").monospacedDigit()
                    }
                }
            }
            SettingsCard("全局快捷键") {
                ForEach(ScreenshotCommand.allCases, id: \.rawValue) { command in
                    if command != .capture { Divider() }
                    OptionRow(command.title, command.historyStep == nil ? "" : "截图或贴图窗口内使用") {
                        app.hotkey(command.rawValue)
                    }
                }
            }
            SettingsCard("历史与吸色") {
                OptionRow("截图历史", "截图时也可以按 ⌘Y 打开缩略图列表。", icon: "photo.stack") {
                    Button("查看截图") { app.show("shotHistory") }
                }
                Divider()
                OptionRow("吸色复制格式", "保留最近 30 个颜色。", icon: "eyedropper") {
                    ColorFormatSelector(colors: app.screenshotTools.colors)
                    Button("历史色板") { app.show("colorHistory") }
                }
            }
            HistorySettings(app: app, clipboard: false)
        }.disabled(!app.screenshotEnabled)
    }
}
