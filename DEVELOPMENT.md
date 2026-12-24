# KeenBar 开发指南

[软件介绍](README.md) · [使用指南](GUIDE.md) · [更新日志](CHANGELOG.md) · [源码结构](#源码结构) · [构建与验证](#构建与验证) · [固定签名](#固定签名)

## 从源码运行

需要 macOS 15 或更高版本、Xcode Command Line Tools 和 Git。构建脚本会用本机 Swift 编译器和 SDK 生成与当前 Mac 架构匹配的应用。首次本地构建时配置签名，已有固定签名时请沿用原证书和指纹。

```bash
git clone https://github.com/hzihhuang/KeenBar.git
cd KeenBar
./scripts/setup-local-signing.sh
./scripts/build-app.sh
./scripts/install-app.sh
```

日常更新运行 `./scripts/build-app.sh && ./scripts/install-app.sh`。安装脚本核对固定签名，退出「应用程序」中的启览，保留旧版备份并启动新版本。若已有副本的签名不匹配，或其他路径下还有启览正在运行，脚本会停止替换。按 ⌘ 空格呼出搜索框，输入应用名、`32px` 或 `qr 你好` 即可试用。若快捷键与系统聚焦冲突，可从菜单栏进入「设置 → 搜索工具」修改。

只在排查菜单栏移动问题时，才给安装脚本加 `--check-menu-movement`。启动后会用启览自己的两根临时分隔线检查双向移动，完成后移除。结果写入 `~/Library/Application Support/local.study.qilan/menu-move-diagnostic.txt`。使用 `--check-menu-ui` 还会检查临时图标的左右键菜单、重新折叠与指针位置。检查需要已解锁的桌面和已有的辅助功能权限，正常安装不执行检查。

`--check-menu-peer` 会启动独立的临时进程，用启览自己的图标检查左键、右键、Control 点按、Option 点按、附加菜单的命令和子菜单状态。记录包括点击时图标是否留在屏幕外、指针位置、再次展开和兼容模式下的临时显示与归位。另外检查两区排序、撤销、取消、保存和上次布局预览。检查使用独立控制器，不会写入分区偏好或更改菜单栏开关。

报告中的 `queued` 表示已接受重开请求，`returnedBeforeDisplay` 表示面板显示时真实图标已经移出可见区域，`centered` 表示面板以模拟点击点为中心，`stable` 表示再次展开后没有重复绘制面板内容。`delayMs` 记录从再次点按到显示的毫秒数，包含临时应用自动关闭菜单的等待时间。`at` 是同一时钟的毫秒数，按顺序用 `probe opened` 的时间减去点按时间，可得到临时应用开始弹出菜单的延迟。`peak` 是从点按到图标归位期间，每隔约 3 毫秒采样得到的最大指针偏移量，单位为点。检查时移动鼠标也会被计入。

跨进程点按会在运行时检查 CoreGraphics 是否提供 `CGEventSetWindowLocation`。该符号没有公开的 SDK 接口，缺失时使用系统会话投递。更新 macOS 后如需排查兼容性，请优先检查临时进程实际收到的按键及次数，避免对切换型图标重复发送点击。

从旧版「键控台」升级前请先备份数据。两个版本共用应用标识 `local.study.qilan`，请勿同时运行。原生版默认不导入旧版历史、快捷键或 Finder 菜单。

## 源码结构

启览使用 Swift、AppKit 和 SwiftUI。仓库和发布名称为 KeenBar，应用名为「启览」。为了复用原有数据目录，主程序的内部名称 `Qilan` 和标识 `local.study.qilan` 保持不变。

| 入口 | 职责 |
|---|---|
| [AppDelegate.swift](native/App/AppDelegate.swift) · [AppCoordinator.swift](native/App/AppCoordinator.swift) | 初始化服务、注册快捷键、分派菜单与键盘事件 |
| [MenuBar](native/Features/MenuBar/) | 系统状态项定位与移动、折叠区面板和布局预览 |
| [WindowManager.swift](native/App/WindowManager.swift) · [Launcher](native/Features/Launcher/) | AppKit 搜索面板、导航、预览及窗口释放 |
| [Core](native/Core/) | 应用发现、图标缓存、搜索索引、全局热键及录屏权限 |
| [Calculator](native/Features/Calculator/) · [DeveloperTools](native/Features/DeveloperTools/) · [QuickActions](native/Features/QuickActions/) | 表达式求值、开发工具、选区读取和连续操作 |
| [Clipboard](native/Features/Clipboard/) · [Screenshot](native/Features/Screenshot/) · [OCR](native/Features/OCR/) | 剪贴板、截图画布、历史与 Vision 文字识别 |
| [Storage](native/Storage/) | SQLite、设置、写入队列及磁盘占用统计 |
| [FinderTools](native/FinderTools/) · [FinderMenu.swift](native/FinderMenu.swift) · [FinderActions.swift](native/FinderActions.swift) | 扩展生成右键菜单，共享菜单定义，主应用处理请求 |
| [Regression.swift](tests/Regression.swift) · [UITests.swift](native/App/UITests.swift) | 核心回归测试和隔离的界面测试 |

**从一次输入看调用关系**　热键打开面板，启动器根据查询选择应用、内置命令或工具。工具产出的文本和图片可以继续传给快捷操作。例如先解码 Base64，再格式化其中的 JSON。计算器的 Tab 会把结果带回输入框继续计算。

**三个构建目标**　`scripts/build-app.sh` 分别编译并签名主程序、`QilanOCR` 辅助进程及 `FinderTools.appex`。主程序与扩展的版本分别在 [主程序 Info.plist](native/Info.plist) 和 [扩展 Info.plist](native/FinderTools/Info.plist) 中设置，发布前保持一致。`scripts/swift-flags.sh` 将模块缓存和命令行工具兼容文件放在 `build/` 下。

## 本机存储与卸载

应用自己管理的持久数据放在 `~/Library/Application Support/local.study.qilan/`，不写入签名应用包。

| 位置 | 用途 |
| --- | --- |
| `qilan.sqlite` | 应用配置、快捷键、剪贴板正文和格式、收藏、排除应用、内嵌图片的 OCR 文本、截图元数据。SQLite 可能在同目录创建 `-wal`、`-shm` 文件。 |
| `Media/` | 内嵌图片和视频的剪贴板数据，以及用于回看的截图、贴图和标注图片。 |
| `FinderTools/` | `menu.json` 是从主应用配置导出的菜单副本，`Inbox/` 用于传递扩展请求。Finder 扩展无需读取历史数据库。 |

剪贴板缩略图和应用图标只在内存中缓存。截图历史的缩略图只包含最终选区，与对应截图一起清理。关闭设置和搜索窗口后，闲置约 8 秒释放搜索窗口和预览缓存。视频预览需要的临时文件也放在 `Media/` 下，用完即删。意外退出留下的临时文件在下次启动时清理。macOS 还可能自行保存偏好、窗口状态、权限记录及系统缓存。

**回看截图能重新调整选区，因此历史中可能保存当时所在显示器的完整画面，包括原选区之外的内容。** 数据没有单独加密。清理截图历史不会一并清除剪贴板中的截图副本，反之亦然。

需要卸载时使用「设置 → 通用 → 存储 → 卸载启览」。确认后会注销已开启的登录项，将当前应用、数据目录及已知的缓存、临时文件和偏好文件移到废纸篓。只拖走应用会留下数据目录。手动保存到「下载」或其他目录的截图、Finder 创建的文件和剪贴板引用的原始文件都保留。

## 构建与验证

构建使用系统 Swift 编译器及 SDK。首次从源码构建时，先按[固定签名](#固定签名)配置本机身份。后续更新复用同一份身份。

```bash
./scripts/build-app.sh
./scripts/test-core.sh
./scripts/test.sh
./scripts/test.sh --metrics
./scripts/package-app.sh
```

- `build-app.sh` 生成 `build/启览.app`，并验证应用标识和签名。用 `open build/启览.app --args --show-settings` 可在启动时打开设置。
- `test-core.sh` 使用临时数据库、独立剪贴板及合成记录，检查持久化、清理、搜索、计算器和截图回看。长截图测试用内存中的模拟页面检查快速滚动、回滚续接和接缝像素，不读取屏幕。
- `test.sh` 需在图形会话中运行。它启动隔离的应用副本和测试目标应用，验证快捷键、设置、搜索、复制、OCR 和应用切换。界面快照在 `build/snapshots/`。`--metrics` 单独测量窗口重复打开耗时和闲置释放，不生成快照。
- `package-app.sh` 验证当前构建并创建与本机架构对应的 ZIP。更新代码后先重新构建。
- 系统屏幕录制授权、不同显示器的实际框选和标注、辅助功能授权后的跨应用粘贴、Finder 右键菜单、登录项和卸载需要在目标 Mac 上验证。测试不会替用户授权或卸载应用。

文档和插图独立保存在仓库根目录及 `docs/images/`，构建脚本不会重新生成它们。测试生成的 `build/snapshots/` 只供本机检查。如需更新公开截图，请先检查示例数据、应用名称和路径，再选取需要的图片。

### 本机临时签名

只在没有固定身份的独立工作区需要临时包时，对构建、打包命令都传入 `--ad-hoc`。Apple Silicon 上生成 `build/启览-macOS-arm64-local.zip`。此包未经 Apple 公证，更新后可能需要在「系统设置 → 隐私与安全性」中重新允许辅助功能及屏幕录制。每次编译都可能改变临时签名。

### 固定签名

首次本地开发运行 `./scripts/setup-local-signing.sh`。它会查找并复用本机的 KeenBar Local Code Signing 身份。第一次创建时，它向当前用户的登录钥匙串导入仅供代码签名使用的自签名证书及不可导出的私钥，允许系统 codesign 使用，不更改证书信任设置。可在钥匙串访问中查看。已有签名证书也可以直接将其 40 位 SHA-1 指纹写入项目根目录的 `.qilan-signing-identity`。此文件由 Git 忽略，不要删除或替换原来的私钥。

后续更新依次运行 `./scripts/build-app.sh` 和 `./scripts/package-app.sh`。Apple Silicon 上生成 `build/启览-macOS-arm64.zip`。固定身份后，脚本拒绝切回临时签名，避免误覆盖日常使用版本。私钥保留在钥匙串中。缺少证书或无法签名时构建会停止。ZIP 不包含证书私钥，未经 Apple 公证。

更新时退出启览，将新版覆盖到原来的 `/Applications/启览.app`，不要并行打开第二份。第一次从临时签名切换可能需要重新授权。同证书的后续版本是否保留辅助功能及屏幕录制授权，以目标 Mac 实际表现为准。未公证包能否打开由该 Mac 的安全策略决定。
