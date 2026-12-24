import SwiftUI

struct DeveloperToolView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var colorSelection
    @State private var gradientEnd = Color.indigo
    @ObservedObject var model: DeveloperSession
    private let tint = Color(nsColor: .violet)
    private var tool: DeveloperTool { model.tool }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Badge(symbol: tool.symbol, color: .indigo, size: 28)
                Text(tool.title).font(.system(size: 14, weight: .semibold))
                if tool.acceptsText {
                    Text(model.request.automatic ? L("自动识别") : model.request.usesClipboard ? L("剪贴板") : L("直接输入"))
                        .font(.caption).foregroundStyle(tint).padding(.horizontal, 8).padding(.vertical, 3)
                        .background(tint.opacity(0.09), in: Capsule())
                }
                Spacer()
                if tool == .uuid {
                    Button { model.regenerate() } label: { Label(L("再生成"), systemImage: "arrow.clockwise") }
                        .buttonStyle(.borderless).foregroundStyle(tint)
                }
                if tool == .color {
                    if model.color != nil {
                        Text(L("点击色值复制，或用 ↑ ↓ 选择后按回车")).font(.callout).foregroundStyle(.secondary)
                    } else {
                        Button(L("试用示例")) { model.tryExample() }.controlSize(.small)
                    }
                } else if !model.options.isEmpty {
                    let options = model.options
                    Picker(L("结果格式"), selection: Binding(get: { model.mode }, set: { model.setMode($0) })) {
                        ForEach(options.indices, id: \.self) { i in Text(options[i]).tag(i) }
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
            }.padding(.horizontal, 16).frame(height: 54)
            Divider().opacity(0.6)
            if tool.acceptsText || tool == .diff { guidance }
            if tool == .diff && model.mode == 1 {
                HStack(spacing: 10) {
                    diffEditor(old: true)
                    diffEditor(old: false)
                }.padding(.horizontal, 14).padding(.vertical, 7)
                Divider().opacity(0.55)
            } else if tool == .diff && model.candidates.count >= 2 {
                HStack(spacing: 10) {
                    historyMenu(left: true)
                    Button { model.choose(model.right, onLeft: true) } label: {
                        Image(systemName: "arrow.left.arrow.right").foregroundStyle(tint)
                    }.buttonStyle(.plain).help(L("交换新旧文本"))
                    historyMenu(left: false)
                }.padding(.horizontal, 16).padding(.top, 12)
            }
            if tool == .base64, model.mode == 2, let decoded = model.decodedBase64 {
                VStack(alignment: .leading, spacing: 5) {
                    Text(L("1   Base64 解码")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Text(verbatim: String(decoded.prefix(220))).font(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled).lineLimit(2).truncationMode(.middle)
                    Text(L("2   URL 解码 · 回车复制下方结果")).font(.caption.weight(.semibold)).foregroundStyle(tint)
                        .padding(.top, 5)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.top, 12)
            }
            output.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .paper).opacity(0.88))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.primary.opacity(0.08)))
    }

    private var guidance: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text(tool.instruction).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if model.link != nil {
                    Button(L("打开网页")) { model.open() }
                    if tool != .url { Button(L("解析参数")) { model.parameters() } }
                }
                if tool == .path {
                    Button(L("打开")) { model.open() }
                    Button(L("访达中显示")) { model.open(reveal: true) }
                }
                if !model.input.isEmpty && (tool == .qr || tool == .url) {
                    Button(tool == .url ? L("生成二维码") : L("URL 编解码")) {
                        model.switchTool(tool == .url ? .qr : .url)
                    }
                }
                Button(L("试用示例")) { model.tryExample() }.help(tool.demo)
            }.controlSize(.small)
            if model.request.usesClipboard, !model.input.isEmpty {
                Text(verbatim: L("原文   ") + String(model.input.prefix(150)).replacingOccurrences(of: "\n", with: " "))
                    .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.tail)
            } else if !model.request.automatic {
                Text(verbatim: L("示例   ") + tool.demo).font(.system(.caption, design: .monospaced)).foregroundStyle(tint)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 9)
        .background(tint.opacity(0.045))
    }

    private func diffEditor(old: Bool) -> some View {
        let title = old ? L("旧文本") : L("新文本")
        return VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.medium)).foregroundStyle(old ? Color.red : Color.green)
            TextEditor(text: Binding(get: { old ? model.oldText : model.newText },
                                     set: { model.edit($0, old: old) }))
                .accessibilityLabel(title)
                .font(.system(size: 12, design: .monospaced)).autocorrectionDisabled()
                .scrollContentBackground(.hidden)
                .padding(5).frame(minHeight: 42, idealHeight: 74, maxHeight: 94)
                .background(.background, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(.primary.opacity(0.09)))
                .onExitCommand { model.focusSearch() }
        }.frame(maxWidth: .infinity)
    }

    private func historyMenu(left: Bool) -> some View {
        let index = left ? model.left : model.right
        return HStack(spacing: 6) {
            Text(left ? L("旧") : L("新")).font(.caption.bold()).foregroundStyle(left ? Color.red : Color.green)
            Menu {
                ForEach(model.candidates.indices, id: \.self) { i in
                    let entry = model.candidates[i]
                    Button {
                        model.choose(i, onLeft: left)
                    } label: {
                        Text(verbatim: entry.time.formatted(.dateTime.locale(AppLanguage.current.locale).year().month().day().hour().minute()) + "   " +
                             String(entry.title.prefix(44)).replacingOccurrences(of: "\n", with: " "))
                    }
                }
            } label: {
                Text(verbatim: String(model.candidates[index].title.prefix(44))).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.frame(minWidth: 0, maxWidth: .infinity)
        }.frame(minWidth: 0, maxWidth: .infinity)
    }

    private func colorPreview(_ color: CSSColor) -> some View {
        let swatch = Color(.sRGB, red: color.red, green: color.green, blue: color.blue, opacity: color.alpha ?? 1)
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return HStack(spacing: 18) {
            ZStack {
                if let alpha = color.alpha, alpha < 1 {
                    Canvas { context, size in
                        context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white))
                        var checks = Path()
                        for y in stride(from: 0, to: Int(size.height), by: 10) {
                            for x in stride(from: y % 20, to: Int(size.width), by: 20) {
                                checks.addRect(CGRect(x: x, y: y, width: 10, height: 10))
                            }
                        }
                        context.fill(checks, with: .color(.black.opacity(0.16)))
                    }
                }
                swatch
            }
            .frame(minWidth: 90, idealWidth: 160, maxWidth: 185)
            .clipShape(shape).overlay(shape.strokeBorder(.primary.opacity(0.1)))
            .shadow(color: swatch.opacity(0.15), radius: 10, y: 4)
            VStack(spacing: 8) {
                ForEach(CSSColor.Format.allCases.indices, id: \.self) { index in
                    let value = color.value(CSSColor.Format.allCases[index])
                    let selected = index == model.mode
                    Button {
                        model.setMode(index)
                        model.copy()
                    } label: {
                        HStack(spacing: 9) {
                            Text(color.labels[index]).font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(selected ? tint : .secondary).frame(width: 43, alignment: .leading)
                            Text(verbatim: value).font(.system(size: 15, weight: .medium, design: .monospaced))
                                .lineLimit(1).minimumScaleFactor(0.7)
                            Spacer(minLength: 0)
                            Image(systemName: "doc.on.doc").foregroundStyle(selected ? tint : .secondary)
                        }
                        .padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 46)
                        .background {
                            RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.035))
                            if selected {
                                RoundedRectangle(cornerRadius: 10).fill(tint.opacity(0.11))
                                    .matchedGeometryEffect(id: "color", in: colorSelection)
                                    .transition(.identity)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help(L("复制 ") + value)
                    .onDrag { NSItemProvider(object: value as NSString) }
                }
            }.layoutPriority(1)
                .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: model.mode)
        }.frame(maxWidth: 700, maxHeight: 154).padding(.horizontal, 20)
    }

    @ViewBuilder private var output: some View {
        switch model.result {
        case .none:
            ProgressView().controlSize(.small)
        case .problem(let reason):
            VStack(spacing: 12) {
                Image(systemName: "info.circle").font(.system(size: 23)).foregroundStyle(tint)
                Text(reason).multilineTextAlignment(.center).foregroundStyle(.secondary)
            }.padding(20)
        case .picture(let image):
            VStack(spacing: 9) {
                Image(decorative: image.pixels, scale: 1).resizable().interpolation(.none).scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onDrag { image.dragProvider }
                Text(verbatim: String(model.input.prefix(110))).lineLimit(1).truncationMode(.middle)
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(14)
        case .text(let text):
            if let color = model.color {
                VStack(spacing: 12) {
                    colorPreview(color)
                    HStack(spacing: 10) {
                        Text(L("不透明度"))
                        Slider(value: Binding(get: { color.alpha ?? 1 }, set: model.changeAlpha), in: 0...1, step: 0.01)
                            .frame(maxWidth: 140)
                        Text((color.alpha ?? 1).formatted(.percent.precision(.fractionLength(0)))).monospacedDigit()
                        Spacer()
                        let start = Color(.sRGB, red: color.red, green: color.green, blue: color.blue, opacity: color.alpha ?? 1)
                        LinearGradient(colors: [start, gradientEnd], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 72, height: 20).clipShape(Capsule())
                        ColorPicker(L("终点"), selection: $gradientEnd, supportsOpacity: false).labelsHidden()
                        Button(L("复制渐变 CSS")) { model.copyGradient(to: gradientEnd) }
                    }.controlSize(.small).padding(.horizontal, 20).frame(maxWidth: 740)
                }
            } else if tool == .time || tool == .timestamp || tool == .uuid {
                VStack(spacing: 16) {
                    Text(verbatim: text).font(.system(size: tool == .uuid ? 24 : 30, weight: .semibold, design: .monospaced))
                        .contentTransition(.opacity)
                        .animation(reduceMotion || tool != .uuid ? nil : .easeInOut(duration: 0.18), value: text)
                        .lineLimit(1).minimumScaleFactor(0.55).textSelection(.enabled)
                        .onDrag { NSItemProvider(object: text as NSString) }
                    if tool == .time {
                        Text(DeveloperTool.dateString(model.date, mode: 0, milliseconds: model.mode == 1)
                             + "   ·   " + TimeZone.current.identifier)
                            .monospacedDigit().foregroundStyle(.secondary)
                    } else if tool == .timestamp {
                        let unit = model.input.count == 13 ? L("毫秒") : L("秒")
                        Text(L("Unix 时间戳（%@）   ·   ", unit) + (model.mode == 0 ? TimeZone.current.identifier : "UTC"))
                            .foregroundStyle(.secondary)
                    }
                }.padding(.horizontal, 18)
            } else {
                ResultTextPreview(value: text, diff: tool == .diff, mono: true)
                    .id("\(model.mode)-\(model.left)-\(model.right)")
            }
        }
    }
}

struct DeveloperToolSettings: View {
    @ObservedObject var app: AppDelegate

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("点击示例即可试用。在搜索框输入文字后按 ⌘B 可编码为 Base64。直接粘贴 Base64、JSON、网页链接或颜色值可自动识别。"))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 173), spacing: 8)], spacing: 8) {
                ForEach(DeveloperTool.allCases, id: \.self) { tool in
                    Button {
                        app.show("launcher")
                        app.palette?.fillSearch(tool.demo, selectAll: true)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: tool.symbol).foregroundStyle(Color(nsColor: .violet)).frame(width: 18)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(tool.title).font(.system(size: 12, weight: .medium))
                                Text(tool.demo).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                                    .lineLimit(1).minimumScaleFactor(0.85)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(nsColor: .paper).opacity(0.85), in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                        .settingsFocus()
                    }
                    .buttonStyle(.plain).help(tool.instruction)
                }
            }
            Text(L("只输入 json、base64、url 或 qr 时会读取当前剪贴板。在指令后加空格再输入内容，可直接处理这段文字。diff 支持手动粘贴或从历史中选择两条文本。"))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.padding(12)
    }
}
