<p align="center">
  <img src="docs/images/icon.png" width="92" height="92" alt="启览应用图标">
</p>

<h1 align="center">KeenBar · 启览</h1>

<p align="center">
  用一个搜索框打开应用、找回复制过的内容、处理截图和代码。<br>
  <sub>原生 macOS 菜单栏工具 · macOS 15+ · Apple Silicon</sub>
</p>

<p align="center">
  <strong><a href="https://github.com/hzihhuang/KeenBar/releases/download/V1/KeenBar-V1-macOS-arm64.zip">下载 V1</a></strong>
  &nbsp; · &nbsp; <a href="https://github.com/hzihhuang/KeenBar/releases/tag/V1">版本说明</a>
  &nbsp; · &nbsp; <a href="GUIDE.md">使用指南</a>
  &nbsp; · &nbsp; <a href="DEVELOPMENT.md">开发文档</a>
</p>

<p align="center">
  <img src="docs/images/color.png" width="720" alt="在启览搜索框输入 #59D7B3，同时预览 HEX、RGB 和 HSL，调节透明度并复制渐变 CSS">
  <br><sub>按 ⌘ 空格，输入 <code>#59D7B3</code>，就能复制 RGB、HSL 或渐变 CSS。</sub>
</p>

## 第一次打开

1. 下载并解压 ZIP，把 **启览.app** 拖到「应用程序」后打开。菜单栏会出现双箭头图标。
2. 按 <kbd>⌘</kbd> <kbd>空格</kbd>，输入应用名、拼音首字母或 `32px`。用 ↑ ↓ 选结果，按回车打开应用或复制计算结果。
3. 如果弹出的是系统聚焦，点菜单栏图标 →「设置」→「搜索工具」，换一个快捷键。

V1 下载包采用临时签名，未经 Apple 公证。若 macOS 阻止打开，可以[从源码构建](DEVELOPMENT.md#从源码运行)。

## 选中内容，接着处理

在编辑器里选中一段 JSON，按 <kbd>⌃</kbd> <kbd>⌥</kbd> <kbd>K</kbd>，选择「生成 TypeScript 类型」。先看预览，再按 ⌘C 复制，或按 ⌘↩ 把结果粘回原处。

也可以直接在搜索框里输入。试试 `json {"name":"KeenBar"}`，或输入 `diff 旧标题 | 新标题` 看看两段文本哪里不同。

| 格式化 JSON、生成类型 | 逐行对比两段文本 |
|:---:|:---:|
| ![JSON 工具预览](docs/images/json.png) | ![文本对比预览](docs/images/diff.png) |

## 日常能做什么

| 想做的事 | 试试这样操作 |
|---|---|
| [切换常用应用](GUIDE.md#全局搜索) | 给应用绑定独立快捷键，按一次打开或切换，再按一次隐藏。 |
| [找回上次复制的内容](GUIDE.md#剪贴板) | 先在设置中开启记录。按来源和日期筛选，用图片里的文字搜图，或多选几条链接合并复制。 |
| [从长网页提取文字](GUIDE.md#截图与贴图) | ⌃⌥S 框选，点「长截图」后向下滚动，点「完成」。按 ⇧⌘C 识别文字，或按 ⌃⌥P 把图片悬浮在屏幕上。 |
| [把设计稿转成 CSS](GUIDE.md#吸色与色板) | ⌃⌥C 吸色，粘贴到搜索框切换格式。输入 `32px` 或 `2rem` 换算尺寸。 |
| [处理开发数据](GUIDE.md#搜索工具) | 输入 `time` 看时间戳、`uuid` 生成标识符，或输入 `qr` 加链接生成二维码。还支持 Base64、URL 和 JWT 解析。 |
| [在访达里开始工作](GUIDE.md#访达右键) | 启用 Finder 扩展后，右键新建文件、打开终端，或复制相对 Git 仓库根目录的路径。 |

## 权限与隐私

- 截图需要屏幕录制权限。跨应用读取选区、自动粘贴需要辅助功能权限，按需开启即可。
- 剪贴板记录默认关闭。开启后可排除密码管理器，也可以分别设置剪贴板和截图历史的保留时间与容量。
- 文字识别和历史存储都在本机完成。**历史数据没有单独加密。** 为了重新裁剪，普通截图历史可能保留选区外的屏幕内容。

[查看完整快捷键](GUIDE.md#快捷键) · [管理本地数据](GUIDE.md#设置与隐私) · [排查问题](GUIDE.md#排查问题) · [下载离线图文指南](https://github.com/hzihhuang/KeenBar/releases/download/V1/KeenBar-V1-Guide.html)
