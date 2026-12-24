import SwiftUI

final class SampledColors: ObservableObject {
    typealias Format = CSSColor.Format

    struct Swatch: Identifiable {
        let red: Int
        let green: Int
        let blue: Int
        var id: String { String(format: "#%02X%02X%02X", red, green, blue) }

        init(_ color: NSColor) {
            func channel(_ value: CGFloat) -> Int { Int((min(1, max(0, value)) * 255).rounded()) }
            red = channel(color.redComponent)
            green = channel(color.greenComponent)
            blue = channel(color.blueComponent)
        }

        init?(hex: String) {
            guard hex.count == 7, hex.hasPrefix("#"), let value = Int(hex.dropFirst(), radix: 16),
                  (0...0xffffff).contains(value) else { return nil }
            red = value >> 16
            green = (value >> 8) & 255
            blue = value & 255
        }

        var color: Color {
            Color(.sRGB, red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255)
        }

        func value(_ format: Format) -> String {
            switch format {
            case .hex: return id
            case .rgb: return "rgb(\(red), \(green), \(blue))"
            case .hsl:
                let (h, s, l) = CSSColor.hsl(red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255)
                return "hsl(\(Int(h.rounded()) % 360), \(Int(s.rounded()))%, \(Int(l.rounded()))%)"
            }
        }
    }

    private let defaults: SettingsStore
    @Published var format: Format {
        didSet { defaults.set(format.rawValue, forKey: "colorPickerFormat") }
    }
    @Published private(set) var history: [Swatch]
    static let limit = 30

    init(defaults: SettingsStore) {
        self.defaults = defaults
        format = Format(rawValue: defaults.string(forKey: "colorPickerFormat") ?? "") ?? .hex
        history = (defaults.stringArray(forKey: "colorHistory") ?? []).compactMap(Swatch.init(hex:))
    }

    func record(_ color: Swatch) {
        history = [color] + history.filter { $0.id != color.id }.prefix(Self.limit - 1)
        defaults.set(history.map(\.id), forKey: "colorHistory")
    }

    func clear() {
        history = []
        defaults.set([String](), forKey: "colorHistory")
    }
}

struct ColorFormatSelector: View {
    @ObservedObject var colors: SampledColors
    var body: some View {
        Picker(L("复制格式"), selection: $colors.format) {
            ForEach(SampledColors.Format.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.pickerStyle(.segmented).labelsHidden().frame(width: 175)
    }
}

struct ColorHistoryView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var selectionGroup
    @ObservedObject var colors: SampledColors
    @ObservedObject var navigation: LibrarySearch
    let actionsEnabled: Bool
    let sample: () -> Void
    let copy: (String) -> Bool
    @State private var clearAlert = false

    var body: some View {
        let items = navigation.swatches
        VStack(spacing: 0) {
            HStack {
                ColorFormatSelector(colors: colors)
                Spacer()
                Button(action: sample) { Label(L("屏幕吸色"), systemImage: "eyedropper") }
                Button(L("清空")) { clearAlert = true }.disabled(colors.history.isEmpty)
            }.padding(14)
            Divider()
            if items.isEmpty {
                ContentUnavailableView(navigation.query.isEmpty ? L("暂无颜色") : L("没有匹配的色值"), systemImage: "swatchpalette",
                    description: Text(navigation.query.isEmpty ? L("屏幕吸色后，最近的 %ld 个颜色会保存在这里。", SampledColors.limit) : L("支持搜索 HEX、RGB 和 HSL。")))
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: navigation.columns), spacing: 12) {
                            ForEach(items) { swatch in
                                let value = swatch.value(colors.format)
                                Button {
                                    navigation.selected = swatch.id
                                    _ = copy(value)
                                } label: {
                                    VStack(spacing: 8) {
                                        RoundedRectangle(cornerRadius: 7).fill(swatch.color).frame(height: 62)
                                            .overlay(RoundedRectangle(cornerRadius: 7).stroke(.primary.opacity(0.1)))
                                            .anchorPreference(key: LibraryOrigin.self, value: .bounds) { bounds in
                                                navigation.selected == swatch.id ? LibraryOrigin.Source(bounds: bounds, thumbnail: nil) : nil
                                            }
                                        HStack {
                                            Text(value).font(.system(size: 12, weight: .medium, design: .monospaced))
                                                .lineLimit(1).minimumScaleFactor(0.75)
                                                .contentTransition(.opacity)
                                                .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: value)
                                            Spacer(minLength: actionsEnabled ? 22 : 3)
                                            if !actionsEnabled { Image(systemName: "doc.on.doc").foregroundStyle(.secondary) }
                                        }.padding(.horizontal, 3)
                                    }
                                    .padding(7)
                                    .background(.background, in: RoundedRectangle(cornerRadius: 11))
                                    .modifier(LibrarySelection(navigation.selected == swatch.id, in: selectionGroup))
                                    .contentShape(Rectangle())
                                }.buttonStyle(.plain).help(L("复制 ") + value)
                                .overlay(alignment: .bottomTrailing) {
                                    if actionsEnabled {
                                        Button { navigation.actions(for: swatch.id) } label: {
                                            Image(systemName: "ellipsis").frame(width: 28, height: 24)
                                        }.buttonStyle(.borderless).padding(3).help(L("这个颜色的快捷操作"))
                                    }
                                }
                                .id(swatch.id)
                            }
                        }.padding(14)
                    }
                    .onChange(of: navigation.selected) { if let id = navigation.selected { proxy.scrollTo(id) } }
                    .onChange(of: navigation.columns) { if let id = navigation.selected { proxy.scrollTo(id) } }
                }
            }
        }
        .background(Color(nsColor: .paper))
        .confirmationDialog(L("清空历史色板？"), isPresented: $clearAlert) {
            Button(L("清空色板"), role: .destructive) { colors.clear() }
            Button(L("取消"), role: .cancel) {}
        } message: { Text(L("剪贴板历史中的色值会保留。")) }
    }
}
