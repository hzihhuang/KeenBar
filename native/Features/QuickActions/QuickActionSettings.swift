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
        SettingsCard("打开方式") {
            OptionRow("通用快捷键", "处理搜索中选中的项目、剪贴板记录或其他应用的选区。", icon: "cursorarrow.rays") {
                app.hotkey("#actions")
            }
            Divider()
            OptionRow("系统剪贴板", "直接处理已复制的内容，无需开启历史记录。", icon: "doc.on.clipboard") {
                Button("打开快捷操作") { app.actions.openClipboard() }
            }
        }.disabled(!app.actionsEnabled)
        PermissionCard(app: app, title: "辅助功能", granted: app.accessibility(),
                       hint: "读取其他应用的选区和粘贴结果需要此权限。") { app.authorizeActions() }
        SettingsCard("选区读取") {
            OptionRow("兼容复制", "无法直接读取选区时，临时发送 ⌘C 并尝试恢复之前的剪贴板。临时内容不会加入启览历史。", icon: "doc.on.doc") {
                Toggle("兼容复制", isOn: Binding(get: { app.selectionCopyEnabled },
                    set: { app.set($0, "selectionCopyEnabled") })).labelsHidden().toggleStyle(.switch)
            }
        }.disabled(!app.actionsEnabled)
        SettingsCard("可用操作") {
            OptionRow("文本", "整理空白、转换大小写、格式化 JSON 或对比历史文本。", icon: "text.alignleft") { EmptyView() }
            Divider()
            OptionRow("链接", "在浏览器打开、清理跟踪参数、提取域名、URL 编解码或生成二维码。", icon: "link") { EmptyView() }
            Divider()
            OptionRow("图片与文件", "识别文字、贴图、保存或压缩图片、复制文件路径或名称。", icon: "photo") { EmptyView() }
        }
    }
}
