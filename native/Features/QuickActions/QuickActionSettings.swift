import SwiftUI

extension AppDelegate {
    func authorizeActions() {
        guard !testing else { return }
        _ = accessibility(true)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}

struct QuickActionSettings: View {
    @ObservedObject var app: AppDelegate

    var body: some View {
        SettingsCard(L("打开方式")) {
            OptionRow(L("通用快捷键"), L("处理搜索中选中的项目、剪贴板记录或其他应用的选区。"), icon: "cursorarrow.rays") {
                app.hotkey("#actions")
            }
            Divider()
            OptionRow(L("系统剪贴板"), L("直接处理已复制的内容，无需开启历史记录。"), icon: "doc.on.clipboard") {
                Button(L("打开快捷操作")) { app.actions.openClipboard() }
            }
        }.disabled(!app.actionsEnabled)
        PermissionCard(app: app, title: L("辅助功能"), granted: app.accessibility(),
                       hint: L("读取其他应用的选区和粘贴结果需要此权限。")) { app.authorizeActions() }
        SettingsCard(L("选区读取")) {
            OptionRow(L("兼容复制"), L("无法直接读取选区时，临时发送 ⌘C 并尝试恢复之前的剪贴板。临时内容不会加入启览历史。"), icon: "doc.on.doc") {
                Toggle(L("兼容复制"), isOn: Binding(get: { app.selectionCopyEnabled },
                    set: { app.set($0, "selectionCopyEnabled") })).labelsHidden().toggleStyle(.switch)
            }
        }.disabled(!app.actionsEnabled)
        SettingsCard(L("可用操作")) {
            OptionRow(L("文本"), L("整理空白、转换大小写、格式化 JSON 或对比历史文本。"), icon: "text.alignleft") { EmptyView() }
            Divider()
            OptionRow(L("链接"), L("在浏览器打开、清理跟踪参数、提取域名、URL 编解码或生成二维码。"), icon: "link") { EmptyView() }
            Divider()
            OptionRow(L("图片与文件"), L("识别文字、贴图、保存或压缩图片、复制文件路径或名称。"), icon: "photo") { EmptyView() }
        }
    }
}
