import SwiftUI

enum InterfaceSize: String, CaseIterable {
    case small, standard, large

    var scale: CGFloat {
        switch self {
        case .small: return 0.9
        case .standard: return 1
        case .large: return 1.15
        }
    }

    var title: String {
        switch self {
        case .small: return L("小")
        case .standard: return L("默认")
        case .large: return L("大")
        }
    }

    var sampleSize: CGFloat {
        switch self {
        case .small: return 12
        case .standard: return 16
        case .large: return 20
        }
    }

    func scaled(_ width: CGFloat, _ height: CGFloat) -> CGSize {
        CGSize(width: (width * scale).rounded(), height: (height * scale).rounded())
    }

    // Keep the original window frames for the default size, including on upgrade.
    func frameKey(_ base: String) -> String {
        self == .standard ? base : base + "." + rawValue
    }
}

extension SettingsStore {
    var interfaceSize: InterfaceSize {
        InterfaceSize(rawValue: string(forKey: "interfaceSize") ?? "") ?? .standard
    }
}

extension AppDelegate {
    var language: AppLanguage {
        get { AppLanguage.current }
        set {
            guard newValue != language else { return }
            discardCachedPalette()
            AppLanguage.current = newValue
            defaults.set(newValue.rawValue, forKey: "language")
            window?.title = L("设置")
            buildMainMenu()
            buildMenu()
            do {
                if !testing { try FinderActions.publish(try finderOptions()) }
                changed()
            } catch {
                changed(L("右键工具初始化失败。") + error.localizedDescription)
            }
        }
    }

    var interfaceSize: InterfaceSize {
        get { defaults.interfaceSize }
        set {
            let old = interfaceSize
            guard newValue != old else { return }
            discardCachedPalette()
            if let window { saveFrame(of: window) }
            defaults.set(newValue.rawValue, forKey: "interfaceSize")
            if let window {
                let frame = window.frame
                window.minSize = newValue.scaled(660, 460)
                let previous = defaults.string(forKey: settingsFrameKey).map { NSRectFromString($0).size }
                let size = previous ?? newValue.scaled(frame.width / old.scale, frame.height / old.scale)
                fitSettingsWindow(window, size: size, center: CGPoint(x: frame.midX, y: frame.midY))
                saveFrame(of: window)
            }
            changed()
        }
    }

    func fitSettingsWindow(_ panel: NSWindow, size: CGSize, center: CGPoint) {
        guard let screen = panel.screen ?? NSScreen.main else { return }
        let bounds = screen.visibleFrame
        let width = min(bounds.width, max(panel.minSize.width, size.width))
        let height = min(bounds.height, max(panel.minSize.height, size.height))
        let x = min(max(center.x - width / 2, bounds.minX), bounds.maxX - width)
        let y = min(max(center.y - height / 2, bounds.minY), bounds.maxY - height)
        panel.setFrame(CGRect(x: x, y: y, width: width, height: height), display: panel.isVisible)
    }

    // The palette caches native controls and their labels between presentations.
    private func discardCachedPalette() {
        guard let panel = clipboardWindow else { return }
        if panel.isVisible { hideClipboard() }
        idleCleanup?.cancel()
        idleCleanup = nil
        panel.delegate = nil
        panel.contentView = nil
        clipboardWindow = nil
        palette = nil
    }
}

/// Keep SwiftUI's proposed layout size and its rendered size in sync, including scroll areas.
struct ScaledInterface<Content: View>: View {
    let size: InterfaceSize
    @ViewBuilder var content: () -> Content

    var body: some View {
        GeometryReader { proxy in
            content()
                .frame(width: proxy.size.width / size.scale, height: proxy.size.height / size.scale)
                .scaleEffect(size.scale, anchor: .topLeading)
        }
        .environment(\.locale, AppLanguage.current.locale)
    }
}

struct InterfaceControls: View {
    @ObservedObject var app: AppDelegate

    var body: some View {
        OptionRow(L("语言"), icon: "globe") {
            Picker(L("语言"), selection: $app.language) {
                Text(verbatim: "中文").tag(AppLanguage.chinese)
                Text(verbatim: "English").tag(AppLanguage.english)
            }.labelsHidden().frame(width: 115)
        }
        Divider()
        OptionRow(L("大小"), L("调整面板、文字和控件的大小。"), icon: "textformat.size") {
            HStack(spacing: 4) {
                ForEach(InterfaceSize.allCases, id: \.self) { size in
                    let selected = app.interfaceSize == size
                    Button {
                        app.interfaceSize = size
                    } label: {
                        VStack(spacing: 2) {
                            Text(verbatim: "Aa").font(.system(size: size.sampleSize, weight: .medium)).frame(height: 24)
                            Text(size.title).font(.system(size: 11, weight: selected ? .semibold : .regular))
                        }
                        .frame(width: 56, height: 48)
                        .foregroundStyle(selected ? Color.accentColor : Color.primary)
                        .background(selected ? Color.accentColor.opacity(0.11) : Color.primary.opacity(0.035),
                                    in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(selected ? Color.accentColor : .clear))
                        .contentShape(Rectangle())
                        .settingsFocus()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(size.title)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }
}
