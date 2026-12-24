import SwiftUI
import ApplicationServices
import Carbon

struct Snippet: Identifiable, Codable {
    var id = UUID()
    var name: String
    var trigger: String
    var body: String

    static let initial = [
        Snippet(name: "当前日期", trigger: ";date", body: "{date}"),
        Snippet(name: "随机 UUID", trigger: ";uuid", body: "{uuid}"),
        Snippet(name: "控制台日志", trigger: ";log", body: "console.log()")
    ]

    var expanded: String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd"
        let day = format.string(from: Date())
        format.dateFormat = "HH:mm:ss"
        return body.replacingOccurrences(of: "{date}", with: day)
            .replacingOccurrences(of: "{time}", with: format.string(from: Date()))
            .replacingOccurrences(of: "{uuid}", with: UUID().uuidString.lowercased())
    }
}

extension AppDelegate {
    var snippets: [Snippet] {
        if let data = defaults.data(forKey: "snippets"), let list = try? JSONDecoder().decode([Snippet].self, from: data) { return list }
        return Snippet.initial.map { template in
            var snippet = template
            snippet.name = L(template.name)
            return snippet
        }
    }

    func saveSnippets(_ list: [Snippet]) {
        guard let data = try? JSONEncoder().encode(list) else { return }
        defaults.set(data, forKey: "snippets")
        configureExpansion()
        changed()
        palette?.appsChanged()
    }

    func configureExpansion() {
        if let snippetMonitor { NSEvent.removeMonitor(snippetMonitor); self.snippetMonitor = nil }
        guard !testing, defaults.bool(forKey: "expandSnippets"), accessibility() else { return }
        let triggers = Dictionary(grouping: snippets, by: { $0.trigger.last })
        // No keystroke buffer. Inspect only a possible trigger immediately before the caret.
        snippetMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyUp) { [weak self] event in
            guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
                  !IsSecureEventInputEnabled(), let key = event.characters?.last, let candidates = triggers[key] else { return }
            self?.expandSnippet(candidates)
        }
    }

    private func expandSnippet(_ candidates: [Snippet]) {
        guard let target = externalForeground(), !pastePending, clipboardWindow?.isKeyWindow != true,
              !history.excludedApps.contains(target.bundleIdentifier?.lowercased() ?? "") else { return }
        func get(_ item: AXUIElement, _ attr: String) -> CFTypeRef? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(item, attr as CFString, &value) == .success else { return nil }
            return value
        }
        let app = AXUIElementCreateApplication(target.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.06)
        guard let object = get(app, kAXFocusedUIElementAttribute), CFGetTypeID(object) == AXUIElementGetTypeID() else { return }
        let field = object as! AXUIElement
        AXUIElementSetMessagingTimeout(field, 0.06)
        guard get(field, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole,
              let role = get(field, kAXRoleAttribute) as? String,
              [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role),
              let selection = get(field, kAXSelectedTextRangeAttribute), CFGetTypeID(selection) == AXValueGetTypeID() else { return }
        var caret = CFRange()
        var writable = DarwinBoolean(false)
        guard AXValueGetValue(selection as! AXValue, .cfRange, &caret), caret.length == 0,
              AXUIElementIsAttributeSettable(field, kAXSelectedTextAttribute as CFString, &writable) == .success,
              writable.boolValue else { return }
        for candidate in candidates {
            let n = candidate.trigger.utf16.count
            guard caret.location >= n else { continue }
            var range = CFRange(location: caret.location - n, length: n)
            var match: CFTypeRef?
            guard let arg = AXValueCreate(.cfRange, &range),
                  AXUIElementCopyParameterizedAttributeValue(field, kAXStringForRangeParameterizedAttribute as CFString,
                                                            arg, &match) == .success,
                  match as? String == candidate.trigger else { continue }
            guard target.isActive, !IsSecureEventInputEnabled(),
                  let focus = get(app, kAXFocusedUIElementAttribute), CFEqual(focus, field),
                  let current = get(field, kAXSelectedTextRangeAttribute), CFEqual(current, selection),
                  AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, arg) == .success else { return }
            if get(field, kAXSelectedTextAttribute) as? String != candidate.trigger ||
                AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, candidate.expanded as CFString) != .success {
                AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, selection)
            }
            return
        }
    }
}

struct SnippetEditor: View {
    @ObservedObject var app: AppDelegate
    @State var item: Snippet
    let finish: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("常用片段")).font(.headline)
            TextField(L("名称"), text: $item.name)
            TextField(L("缩写，如 ;api"), text: $item.trigger)
            TextEditor(text: $item.body).font(.system(.body, design: .monospaced))
                .autocorrectionDisabled().frame(height: 145).padding(6).background(.background, in: RoundedRectangle(cornerRadius: 8))
            let valid = item.trigger.wholeMatch(of: #/^;[a-zA-Z0-9_-]{1,32}$/#) != nil &&
                !app.snippets.contains { $0.id != item.id && ($0.trigger.hasPrefix(item.trigger) || item.trigger.hasPrefix($0.trigger)) }
            Text(valid ? L("可用 {date}、{time}、{uuid}。内容保存在本机，请勿存放密码。") : L("用英文分号开头，后接字母、数字、- 或 _。缩写之间不能互为前缀。"))
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(L("取消"), action: finish).keyboardShortcut(.cancelAction)
                Button(L("保存")) {
                    app.saveSnippets(app.snippets.filter { $0.id != item.id } + [item])
                    finish()
                }.keyboardShortcut(.defaultAction).disabled(!valid || item.name.isEmpty || item.body.isEmpty || item.body.utf8.count > 65536)
            }
        }.padding(22).frame(width: 426)
            .scaleEffect(app.interfaceSize.scale)
            .frame(width: 426 * app.interfaceSize.scale, height: 375 * app.interfaceSize.scale)
    }
}

struct SnippetSettings: View {
    @ObservedObject var app: AppDelegate
    @State private var draft: Snippet?
    var body: some View {
        SettingsCard(L("常用片段")) {
            OptionRow(L("在其他应用自动展开"), L("需要辅助功能权限。仅在支持文本选区的输入框中生效，跳过受保护输入框和排除的应用。")) {
                Toggle(L("自动展开"), isOn: Binding(get: { app.defaults.bool(forKey: "expandSnippets") }, set: { on in
                    if on && !app.accessibility(true) { app.changed(L("请先授予辅助功能权限后再开启。")); return }
                    app.set(on, "expandSnippets")
                    app.configureExpansion()
                })).labelsHidden()
            }
            Divider()
            OptionRow(L("在搜索框输入 ; 查看所有片段"), L("支持 {date}、{time}、{uuid}，回车复制。")) {
                Menu(L("新增片段")) {
                    Button(L("空白片段")) { draft = Snippet(name: "", trigger: ";", body: "") }
                    Button(L("我的邮箱")) { draft = Snippet(name: L("我的邮箱"), trigger: ";email", body: "") }
                    Button(L("常用地址")) { draft = Snippet(name: L("常用地址"), trigger: ";addr", body: "") }
                    Button(L("接口模板")) { draft = Snippet(name: L("接口模板"), trigger: ";api", body: "const response = await fetch('/api/', { method: 'GET' })") }
                }.fixedSize()
            }
            ForEach(app.snippets) { snippet in
                Divider()
                OptionRow(snippet.name, snippet.trigger, icon: "text.bubble") {
                    Button(L("编辑")) { draft = snippet }
                    Button(L("删除")) {
                        guard let window = app.window else { return }
                        app.confirmDestructiveAction(in: window, title: L("删除这个片段？"), detail: snippet.name, button: L("删除")) { ok in
                            if ok { app.saveSnippets(app.snippets.filter { $0.id != snippet.id }) }
                        }
                    }
                }
            }
        }
        .sheet(item: $draft) { value in SnippetEditor(app: app, item: value) { draft = nil } }
    }
}
