import SwiftUI

private let violet = Color(nsColor: .violet)

struct QuickActionView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var selectionGroup
    @ObservedObject var model: QuickActionController
    @State private var hovered: QuickOperation?
    @State private var original = false

    var body: some View {
        VStack(spacing: 0) {
            if let source = model.source {
                if model.matches.isEmpty {
                    ContentUnavailableView(L("没有匹配的操作"), systemImage: "magnifyingglass",
                        description: Text(L("试试其他关键词，或清空搜索框查看可用操作。")))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 6) {
                            sourceLabel(source)
                            actions
                        }.frame(width: 196)
                        preview(source)
                    }.padding(.horizontal, 12).padding(.top, 3).padding(.bottom, 6)
                    footer
                }
            } else if let failure = model.failure {
                unavailable(failure)
            } else {
                ProgressView(L("正在读取内容…")).controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .foregroundStyle(Color(nsColor: .ink))
        .onChange(of: model.operation) { original = false }
        .onChange(of: model.matches) { original = false }
    }

    private func sourceLabel(_ source: QuickSource) -> some View {
        HStack(spacing: 9) {
            Image(systemName: source.symbol)
                .font(.system(size: 15, weight: .medium)).foregroundStyle(violet)
                .frame(width: 34, height: 34)
                .background(violet.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(source.title).font(.system(size: 12.5, weight: .semibold)).fixedSize()
                    Text(source.detail).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
                Text(model.origin).font(.caption).foregroundStyle(.secondary).help(model.origin)
            }.lineLimit(1).truncationMode(.middle)
        }.padding(.horizontal, 7).frame(height: 48)
    }

    private var actions: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 3) {
                    ForEach(model.matches) { action in
                        let selected = model.operation == action
                        Button { model.choose(action) } label: {
                            HStack(spacing: 10) {
                                Image(systemName: action.icon).font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(selected ? violet : Color(nsColor: .detailInk)).frame(width: 20)
                                Text(action.title).font(.system(size: 13, weight: selected ? .semibold : .medium))
                                    .lineLimit(1).minimumScaleFactor(0.85)
                                Spacer()
                                if selected {
                                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(violet)
                                }
                            }
                            .padding(.horizontal, 11).frame(height: 34)
                            .background {
                                if selected {
                                    RoundedRectangle(cornerRadius: 9).fill(violet.opacity(0.16))
                                        .matchedGeometryEffect(id: "highlight", in: selectionGroup)
                                        .transition(.identity)
                                } else if hovered == action {
                                    RoundedRectangle(cornerRadius: 9).fill(violet.opacity(0.07))
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .onHover { inside in
                            if inside { hovered = action } else if hovered == action { hovered = nil }
                        }
                        .id(action)
                    }
                }
                .animation(reduceMotion ? nil : .snappy(duration: 0.19), value: model.operation)
            }
            .scrollIndicators(.hidden)
            .onChange(of: model.operation) { proxy.scrollTo(model.operation) }
            .onChange(of: model.matches) { proxy.scrollTo(model.operation, anchor: .top) }
        }
    }

    private func preview(_ source: QuickSource) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(original ? L("原始内容") : model.operation.title).font(.system(size: 13.5, weight: .semibold))
                Spacer()
                if !original, model.result?.usable == true, model.operation.allowsPaste {
                    Button { model.copy(keepOpen: true) } label: {
                        Label(L("复制"), systemImage: "doc.on.doc").font(.caption).foregroundStyle(violet)
                    }.buttonStyle(.plain).help(L("复制当前结果并继续处理"))
                }
                if model.operation.allowsPaste && ![.plain, .image].contains(model.operation) {
                    Button { original.toggle() } label: {
                        Label(original ? L("查看结果") : L("查看原文"), systemImage: "arrow.left.arrow.right")
                            .font(.system(size: 11.5, weight: .medium)).foregroundStyle(violet)
                    }.buttonStyle(.plain)
                }
            }.lineLimit(1).padding(.horizontal, 16).frame(height: 41)
            Divider().opacity(0.55)
            if !original && model.operation == .compare {
                HStack {
                    Text(L("对比")).font(.caption).foregroundStyle(.secondary)
                    if model.candidates.isEmpty {
                        Text(L("暂无其他文本")).font(.caption).foregroundStyle(.secondary)
                    } else {
                        Menu {
                            ForEach(model.candidates, id: \.id) { item in
                                Button(String(item.title.prefix(48))) { model.compareWith(item.id) }
                            }
                        } label: {
                            Text(model.candidates.first(where: { $0.id == model.compareID })?.title ?? L("选择文本"))
                                .lineLimit(1).truncationMode(.tail)
                        }.fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }.padding(.horizontal, 14).padding(.top, 9)
            }
            Group {
                if original {
                    if let image = source.image { picture(image) }
                    else { text(source.text, diff: false) }
                } else if let result = model.result {
                    switch result {
                    case .picture(let image):
                        if model.operation == .compress, let input = source.image {
                            HStack(spacing: 0) {
                                VStack { Text(L("原图")).font(.caption); picture(input) }
                                Divider()
                                VStack { Text(L("压缩后")).font(.caption); picture(image) }
                            }.padding(.top, 8)
                        } else { picture(image) }
                    case .text(let value):
                        if value.isEmpty { notice(L("处理结果为空")) }
                        else { text(value, diff: model.operation == .compare) }
                    case .problem(let reason): notice(reason)
                    }
                } else { ProgressView().controlSize(.small) }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: original)
            if !original, model.operation == .compress {
                HStack {
                    Text(L("JPEG 质量"))
                    Slider(value: Binding(get: { Double(model.quality) }, set: {
                        model.quality = Int($0)
                        model.choose(.compress)
                    }), in: 10...100, step: 1)
                    Text("\(model.quality)%").monospacedDigit().frame(width: 38)
                }.controlSize(.small).font(.caption).padding(.horizontal, 15).padding(.bottom, 10)
            }
        }
        .background(Color(nsColor: .qilan(0xffffff, 0x302f3b)).opacity(0.83),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.primary.opacity(0.065)))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func picture(_ image: QuickImage) -> some View {
        VStack(spacing: 9) {
            Image(decorative: image.pixels, scale: 1)
                .resizable().interpolation(model.operation == .qr ? .none : .high).scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onDrag { image.dragProvider }
            let size = ByteCountFormatter.string(fromByteCount: Int64(image.sourceSize ?? image.bytes.count), countStyle: .file)
            Text((image.sourceType ?? (image.jpeg ? "JPEG" : "PNG")) + "   ·   " + size)
                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
        }.padding(14)
    }

    private func text(_ value: String, diff: Bool) -> some View {
        ResultTextPreview(value: value, diff: diff, mono: diff || model.operation == .formatJSON || model.operation == .encode)
            .id(model.operation.rawValue + model.compareID + String(original))
    }

    private func notice(_ reason: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "info.circle").font(.system(size: 23))
            Text(reason).font(.callout).multilineTextAlignment(.center)
        }.foregroundStyle(.secondary).padding(22)
    }

    private var footer: some View {
        var items = [BarAction]()
        let enabled = model.result?.usable == true
        if model.canContinue {
            items.append(BarAction(L("继续处理"), "Tab") { model.advance() })
        }
        if case .picture = model.result, model.operation.allowsPaste {
            if model.operation == .qr || model.operation == .image {
                items.append(BarAction(L("另存为…"), enabled: enabled) { model.save() })
            } else {
                items.append(BarAction(L("复制图片"), enabled: enabled) { model.copy() })
            }
        }
        if let name = model.destination, model.operation.allowsPaste {
            items.append(BarAction(L("粘贴到 ") + name, "⌘↵", enabled: enabled) { model.paste() })
        }
        items.append(BarAction(model.operation.primaryTitle, "↵", enabled: enabled) { model.run() })
        let hint = model.stepCount > 0 ? L("Esc 返回上一步") : model.canReturn ? L("↑ ↓ 选择    Esc 返回") : L("↑ ↓ 选择    Esc 关闭")
        return PaletteBar(status: model.message.isEmpty ? hint : model.message,
                          icon: model.message.isEmpty && model.operation.allowsPaste ? model.destinationIcon : nil,
                          emphasized: !model.message.isEmpty, actions: items).frame(height: 45)
    }

    private func unavailable(_ failure: SelectionReader.Failure) -> some View {
        VStack(spacing: 14) {
            Image(systemName: failure == .permission ? "hand.raised" : "selection.pin.in.out")
                .font(.system(size: 30)).foregroundStyle(violet)
                .frame(width: 72, height: 72).background(violet.opacity(0.1), in: Circle())
            let clipboard = model.origin == L("系统剪贴板")
            let screenshot = model.origin == L("截图历史")
            Text(screenshot ? L("无法读取截图") : clipboard ? L("没有可用的剪贴板内容") : failure == .permission ? L("需要辅助功能权限") : L("没有读取到选中内容"))
                .font(.title3.bold())
            Text(screenshot ? L("这张截图可能已过期，请返回重新选择。") : clipboard ? L("请先复制文本、链接、图片或文件。") : L(failure.rawValue)).foregroundStyle(.secondary)
            HStack {
                Button(model.canReturn ? L("返回") : L("关闭")) { model.dismiss(returning: true) }
                if failure == .permission {
                    Button(L("前往授权")) {
                        model.dismiss()
                        model.app.authorizeActions()
                    }.buttonStyle(.borderedProminent)
                }
                if !clipboard && !screenshot {
                    Button(L("使用剪贴板内容")) { model.openClipboard() }
                }
            }.padding(.top, 6)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ResultTextPreview: View {
    let value: String
    let diff: Bool
    let mono: Bool

    var body: some View {
        let clipped = value.utf8.count > 24000
        let visible = clipped ? String(value.prefix(12000)) : value
        return ScrollView {
            VStack(alignment: .leading, spacing: 11) {
                if diff {
                    Text(Self.highlight(visible)).textSelection(.enabled)
                } else {
                    Text(verbatim: visible).textSelection(.enabled)
                }
                if clipped {
                    Text(L("只预览部分内容，复制和粘贴会使用完整结果。")).font(.caption).foregroundStyle(.secondary)
                }
            }
            .onDrag { NSItemProvider(object: value as NSString) }
            .lineSpacing(5).font(.system(size: mono ? 12.5 : 14, design: mono ? .monospaced : .default))
            .frame(maxWidth: .infinity, alignment: .topLeading).padding(16)
        }
    }

    private static func highlight(_ value: String) -> AttributedString {
        var display = AttributedString()
        for line in value.components(separatedBy: "\n") {
            var part = AttributedString(line + "\n")
            if line.hasPrefix("+ ") { part.foregroundColor = Color(nsColor: .qilan(0x13724c, 0x7ddbb1)) }
            if line.hasPrefix("- ") { part.foregroundColor = Color(nsColor: .qilan(0xbc3449, 0xff90a2)) }
            display += part
        }
        return display
    }
}
