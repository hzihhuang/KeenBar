import FinderSync
import SwiftUI

extension View {
    /// Shape only the keyboard focus ring. Keep the full mouse hit area
    /// and the system's focus color, contrast settings and tab order.
    func settingsFocus(cornerRadius: CGFloat = 8) -> some View {
        contentShape(.focusEffect, RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

enum SettingsSection: String, CaseIterable {
    case general = "通用"
    case searchTools = "搜索工具"
    case apps = "应用"
    case clipboard = "剪贴板历史"
    case screenshot = "截图与贴图"
    case actions = "快捷操作"
    case menuBar = "菜单栏"
    case finder = "右键工具"
    var title: String { L(rawValue) }
    var symbol: String {
        switch self {
        case .general: return "slider.horizontal.3"
        case .apps: return "square.grid.2x2.fill"
        case .menuBar: return "menubar.rectangle"
        case .searchTools: return "text.magnifyingglass"
        case .actions: return "wand.and.stars"
        case .clipboard: return "doc.on.clipboard"
        case .screenshot: return "viewfinder"
        case .finder: return "cursorarrow"
        }
    }
    var color: Color {
        switch self {
        case .general: return .init(red: 0.29, green: 0.4, blue: 0.66)
        case .apps: return .indigo
        case .menuBar: return .init(nsColor: .violet)
        case .searchTools: return .teal
        case .actions: return .init(nsColor: .violet)
        case .clipboard: return .orange
        case .screenshot: return .purple
        case .finder: return .init(red: 0.1, green: 0.51, blue: 0.68)
        }
    }
    var subtitle: String {
        switch self {
        case .general: return L("设置启动方式、语言、大小、外观和本机存储。")
        case .apps: return L("为应用配置快捷键，一键打开、切换或隐藏。")
        case .menuBar: return L("拖动图标分区，点按菜单栏的 ••• 查看折叠区。")
        case .searchTools: return L("设置全局搜索快捷键，试用计算、换算和开发工具。")
        case .actions: return L("用同一个快捷键处理选中的文字、链接、图片和文件。")
        case .clipboard: return L("记录复制的内容，随时搜索和粘贴。")
        case .screenshot: return L("框选、标注、复制、贴图或保存截图。")
        case .finder: return L("在 Finder 中新建文件、打开终端和复制项目路径。")
        }
    }
}

struct Badge: View {
    let symbol: String
    let color: Color
    let size: CGFloat
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.46, weight: .medium)).foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(
                LinearGradient(
                    colors: [color.opacity(0.8), color, color.mix(with: .black, by: 0.28)],
                    startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: size * 0.25)
            )
            .shadow(color: color.opacity(0.21), radius: size * 0.1, y: 2)
    }
}

struct SettingsCard<Content: View>: View {
    let title: String
    let content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).padding(.leading, 3)
            VStack(alignment: .leading, spacing: 0) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    Color(nsColor: .qilan(0xeeeaf6, 0x33303d)).opacity(0.72), in: RoundedRectangle(cornerRadius: 11)
                )
                .overlay(RoundedRectangle(cornerRadius: 11).stroke(Color.primary.opacity(0.055)))
        }
    }
}

struct OptionRow<Controls: View>: View {
    let title: String
    let hint: String
    let icon: String
    let controls: Controls
    init(_ title: String, _ hint: String = "", icon: String = "", @ViewBuilder controls: () -> Controls) {
        self.title = title
        self.hint = hint
        self.icon = icon
        self.controls = controls()
    }
    var body: some View {
        HStack(spacing: 9) {
            if !icon.isEmpty { Badge(symbol: icon, color: SettingsSection.general.color, size: 29) }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13, weight: .semibold))
                if !hint.isEmpty {
                    Text(hint).font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(
                        horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            controls.controlSize(.small)
        }
        .padding(.horizontal, 11).padding(.vertical, 8).frame(minHeight: 51)
    }
}

extension AppDelegate {
    func changed(_ notice: String = "") {
        self.notice = notice
        refreshViews()
    }

    func select(_ page: SettingsSection) {
        setShortcutCapture(nil)
        section = page
        changed()
    }

    func set(_ value: Any, _ key: String) {
        defaults.set(value, forKey: key)
        changed()
    }

    func hotkey(_ target: String) -> some View {
        HStack(spacing: 6) {
            if let shortcut = bindings[target], shortcutFeatureEnabled(target),
                ScreenshotCommand(rawValue: target)?.historyStep == nil, hotkeys?.contains(target) != true
            {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    .help(L("快捷键 %@ 已被占用，请尝试其他组合键。", shortcut.label))
            }
            Button(shortcutCapture == target ? L("请按组合键…") : bindings[target]?.label ?? L("＋ 录入快捷键")) {
                self.setShortcutCapture(target)
                self.changed()
            }.help(L("按 Esc 取消，按退格键清除"))
            if bindings[target] != nil {
                Button {
                    self.clearShortcut(target)
                } label: {
                    Image(systemName: "xmark.circle.fill").contentShape(.focusEffect, Circle())
                }
                .buttonStyle(.plain).foregroundStyle(.secondary).help(L("清除快捷键"))
            }
        }.controlSize(.small).fixedSize()
    }
}

struct SettingsView: View {
    @ObservedObject var app: AppDelegate
    @State private var finder = FinderOptions()
    private var page: SettingsSection { app.section }
    private static let version: String = {
        let value = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let parts = value.split(separator: ".")
        return parts.count == 3 && parts.last == "0" ? parts.prefix(2).joined(separator: ".") : value
    }()

    var body: some View {
        ScaledInterface(size: app.interfaceSize) {
            settingsLayout
                .textFieldStyle(.roundedBorder)
        }
        .id(app.language)
        .ignoresSafeArea()
        .onAppear {
            do { finder = try app.finderOptions() } catch { app.changed(error.localizedDescription) }
        }
    }

    private var settingsLayout: some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                sidebar.frame(width: max(app.language == .english ? 196 : 164, min(250, geometry.size.width * 0.285)))
                VStack(spacing: 12) {
                    hero
                    if !app.notice.isEmpty {
                        HStack {
                            Text(app.notice).font(.callout).foregroundStyle(.red)
                            Spacer()
                            Button {
                                app.changed()
                            } label: {
                                Image(systemName: "xmark").settingsFocus(cornerRadius: 4)
                            }.buttonStyle(.plain)
                        }.padding(.horizontal, 20)
                    }
                    ScrollView {
                        VStack(spacing: 13) {
                            switch page {
                            case .general: GeneralSettings(app: app)
                            case .apps: ApplicationSettings(app: app)
                            case .menuBar: MenuBarSettings(app: app)
                            case .searchTools: SearchToolsSettings(app: app)
                            case .actions: QuickActionSettings(app: app)
                            case .clipboard: ClipboardSettings(app: app)
                            case .screenshot: ScreenshotSettingsView(app: app)
                            case .finder: FinderSettings(app: app, options: $finder)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, max(16, min(32, geometry.size.width * 0.032))).padding(.bottom, 24)
                    }.settingsFocus(cornerRadius: 12).id(page)
                }
            }.padding(9)
        }
        .background(
            LinearGradient(
                colors: [
                    Color(nsColor: .qilan(0xdff3ff, 0x242c39)), Color(nsColor: .paper),
                    Color(nsColor: .qilan(0xf0ebfa, 0x282331)),
                ],
                startPoint: .topLeading, endPoint: .bottomTrailing)
        )
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView {
                navigationItems
            }.settingsFocus(cornerRadius: 10).scrollBounceBehavior(.basedOnSize)
            HStack(spacing: 6) {
                Image(nsImage: NSApp.applicationIconImage).resizable().scaledToFit()
                    .frame(width: 22, height: 22).accessibilityHidden(true)
                Text(L("启览")).fontWeight(.medium)
                Text(verbatim: "v" + Self.version).monospacedDigit()
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .padding(.leading, 10).padding(.bottom, 12)
        }
        .padding(.top, 56).padding(.horizontal, 14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 19))
        .overlay(RoundedRectangle(cornerRadius: 19).stroke(.white.opacity(0.45)))
        .shadow(color: .black.opacity(0.10), radius: 10, y: 3)
    }

    private var navigationItems: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(SettingsSection.allCases, id: \.self) { section in
                if section == .searchTools {
                    Text(L("功能")).font(.caption.bold()).foregroundStyle(.secondary).padding(.leading, 10).padding(.top, 20)
                        .padding(.bottom, 4)
                }
                Button {
                    app.select(section)
                } label: {
                    HStack(spacing: 10) {
                        Badge(symbol: section.symbol, color: section.color, size: 23)
                        Text(section.title).fontWeight(page == section ? .bold : .medium).lineLimit(1).minimumScaleFactor(0.86)
                        Spacer()
                    }
                    .padding(.horizontal, 10).frame(height: 43).contentShape(Rectangle())
                    .background(
                        page == section ? Color(nsColor: .selectedWash) : .clear, in: RoundedRectangle(cornerRadius: 9))
                    .settingsFocus(cornerRadius: 9)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var hero: some View {
        VStack(spacing: 6) {
            Badge(symbol: page.symbol, color: page.color, size: 46)
            Text(page.title).font(.system(size: 23, weight: .bold)).padding(.top, 3)
            Text(page.subtitle).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).padding(.horizontal, 18)
        }.frame(maxWidth: .infinity)
            .overlay(alignment: .topTrailing) {
                if page != .general {
                    Toggle(page == .searchTools ? L("启用全局搜索") : L("启用") + page.title, isOn: enabled).labelsHidden().toggleStyle(.switch).padding(
                        .trailing, 28)
                        .disabled(page == .menuBar && app.menuBar.savingDraft)
                }
            }
            .padding(.top, 55).padding(.bottom, 20)
    }

    private var enabled: Binding<Bool> {
        Binding(
            get: {
                switch page {
                case .general: return true
                case .searchTools: return app.launcherEnabled
                case .apps: return app.appsEnabled
                case .menuBar: return app.menuBar.enabled
                case .actions: return app.actionsEnabled
                case .clipboard: return app.history.recording
                case .screenshot: return app.screenshotEnabled
                case .finder: return finder.enabled
                }
            },
            set: { on in
                app.setShortcutCapture(nil)
                switch page {
                case .apps: app.setAppsEnabled(on)
                case .menuBar: app.menuBar.setEnabled(on)
                case .actions: app.setActionsEnabled(on)
                case .clipboard: app.record(on)
                case .screenshot: app.setScreenshotEnabled(on)
                case .finder:
                    var options = finder
                    options.enabled = on
                    do {
                        try app.saveFinderOptions(options)
                        finder = options
                    } catch {
                        app.changed(error.localizedDescription)
                        return
                    }
                case .searchTools: app.setLauncherEnabled(on)
                case .general: return
                }
                app.changed()
            })
    }
}
