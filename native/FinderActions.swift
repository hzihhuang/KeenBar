import AppKit
import FinderSync
import ApplicationServices
import Carbon

enum FinderActions {
    private static let manager = FileManager.default
    private static func failure(_ text: String) -> NSError {
        NSError(domain: "local.study.qilan.findertools", code: 1, userInfo: [NSLocalizedDescriptionKey: text])
    }

    private static func prepareDirectory() throws {
        for folder in [FinderFiles.directory, FinderFiles.inbox] {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let info = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard info.isDirectory == true, info.isSymbolicLink == false else { throw CocoaError(.fileWriteNoPermission) }
            try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        }
    }

    @MainActor static func observeRequests() -> DispatchSourceFileSystemObject? {
        let fd = open(FinderFiles.inbox.path, O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        source.setEventHandler { processInbox() }
        source.setCancelHandler { close(fd) }
        source.resume()
        DispatchQueue.main.async { processInbox() }
        return source
    }

    @MainActor private static var processing = false
    @MainActor private static func processInbox() {
        guard !processing else { return }
        processing = true
        defer { processing = false }
        while let files = try? manager.contentsOfDirectory(at: FinderFiles.inbox, includingPropertiesForKeys: nil),
              let file = files.first(where: { $0.pathExtension == "qilanrequest" && UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil }) {
            // Claim one request before opening any modal UI (which runs a nested event loop).
            let claimed = file.deletingPathExtension().appendingPathExtension("processing")
            do {
                try manager.moveItem(at: file, to: claimed)
                defer { try? manager.removeItem(at: claimed) }
                let info = try claimed.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey])
                guard info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize, size <= 4*1024*1024,
                      let time = info.contentModificationDate, time.timeIntervalSinceNow >= -120 else { continue }
                let request = try JSONDecoder().decode(FinderRequest.self, from: Data(contentsOf: claimed))
                try manager.removeItem(at: claimed)
                try perform(request)
            } catch {
                present(error)
                if manager.fileExists(atPath: file.path) { return }
            }
        }
    }

    private static func notifyExtension() {
        DistributedNotificationCenter.default().postNotificationName(FinderFiles.change, object: nil, userInfo: nil, deliverImmediately: true)
    }

    private static func read() throws -> FinderOptions {
        try JSONDecoder().decode(FinderOptions.self, from: Data(contentsOf: FinderFiles.config))
    }

    static func showExtensionSettings() { FIFinderSyncController.showExtensionManagementInterface() }

    static func publish(_ config: FinderOptions) throws {
        var menu = config
        menu.language = .current
        let data = try JSONEncoder().encode(menu)
        guard config.templates.count <= 100, data.count <= 2 * 1024 * 1024,
              Set(config.templates.map(\.id)).count == config.templates.count,
              config.templates.allSatisfy({ !$0.id.isEmpty && validName($0.initialFilename) &&
                  !$0.fileExtension.contains(".") && $0.fileExtension.rangeOfCharacter(from: .whitespacesAndNewlines) == nil }),
              !config.terminal.bundleID.isEmpty, !config.terminal.title.isEmpty,
              config.menuOrder.map({ $0 == FinderOperation.ordered($0) }) ?? true
        else { throw failure(L("请检查文件扩展名或终端设置。")) }
        try prepareDirectory()
        try data.write(to: FinderFiles.config, options: .atomic)
        notifyExtension()
    }

    static func validName(_ name: String) -> Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name != "." && name != ".." &&
            name.utf8.count <= 255 && name.rangeOfCharacter(from: CharacterSet(charactersIn: "/:").union(.controlCharacters)) == nil
    }

    static func relativePath(_ url: URL) -> String {
        var dir = url.hasDirectoryPath ? url : url.deletingLastPathComponent()
        while true {
            if manager.fileExists(atPath: dir.appendingPathComponent(".git").path) {
                return dir.path == url.path ? "." : String(url.path.dropFirst(dir.path == "/" ? 1 : dir.path.count + 1))
            }
            let parent = dir.deletingLastPathComponent()
            if parent.path == dir.path || dir.path == "/" || parent.path.isEmpty { return url.path }
            dir = parent
        }
    }

    @MainActor private static func perform(_ request: FinderRequest) throws {
        let config = try read()
        guard config.enabled else { throw failure(L("右键工具已关闭。")) }
        guard !request.paths.isEmpty, request.paths.allSatisfy({ $0.hasPrefix("/") }) else { throw failure(L("Finder 选择无效。")) }
        let urls = request.paths.map { URL(fileURLWithPath: $0).standardizedFileURL }
        guard let first = urls.first else { return }
        if request.operation == .copy && config.copyPath {
            let text = urls.map(relativePath).joined(separator: "\n")
            NSPasteboard.general.clearContents()
            if !NSPasteboard.general.setString(text, forType: .string) { throw failure(L("无法复制路径。")) }
            return
        }
        guard urls.count == 1 else { throw failure(L("请选择一个文件或文件夹。")) }
        let dir = first.hasDirectoryPath ? first : first.deletingLastPathComponent()
        guard (try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { throw failure(L("目标文件夹不可用。")) }
        switch request.operation {
        case .terminal where config.openTerminal: try terminal(config.terminal, at: dir)
        case .create where config.create:
            guard let template = config.templates.first(where: { $0.id == request.template }) else { throw failure(L("文件模板已移除。")) }
            try create(template, in: dir)
        default: throw failure(L("此菜单项已关闭。"))
        }
    }

    @MainActor private static func present(_ error: Error) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert(error: error)
        alert.runModal()
    }

    @MainActor private static func terminal(_ choice: FinderTerminal, at directory: URL) throws {
        guard let app = choice.applicationURL else { throw failure(L("未找到%@，请在右键工具设置中重新选择。", choice.displayTitle)) }
        if choice.bundleID == "com.mitchellh.ghostty" {
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            board.setPropertyList([directory.path], forType: .init("NSFilenamesPboardType"))
            if NSPerformService("New Ghostty Window Here", board) { return }
        }
        var target = directory
        if ["dev.warp.Warp-Stable", "dev.warp.Warp-Preview"].contains(choice.bundleID) {
            var uri = URLComponents()
            uri.scheme = "warp"; uri.host = "action"; uri.path = "/new_window"
            uri.queryItems = [URLQueryItem(name: "path", value: directory.path)]
            guard let url = uri.url else { throw failure(L("无法打开目录。")) }
            target = url
        }
        NSWorkspace.shared.open([target], withApplicationAt: app, configuration: .init()) { _, error in
            if let error { DispatchQueue.main.async { present(error) } }
        }
    }

    @MainActor private static func create(_ template: FinderTemplate, in directory: URL) throws {
        let filename = template.initialFilename
        guard validName(filename) else { throw failure(L("文件扩展名无效。")) }
        let suffix = template.fileExtension.isEmpty ? "" : "." + template.fileExtension
        for number in 1...10_000 {
            let candidate = number == 1 ? filename : "index " + String(number) + suffix
            let file = directory.appendingPathComponent(candidate)
            do { try Data().write(to: file, options: .withoutOverwriting) }
            catch let error as CocoaError where error.code == .fileWriteFileExists { continue }
            NSWorkspace.shared.activateFileViewerSelecting([file])
            beginFinderRename(file)
            return
        }
        throw failure(L("无法为新文件分配名称。"))
    }

    @MainActor private static func beginFinderRename(_ file: URL) {
        guard AXIsProcessTrusted(),
              let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else { return }
        let pid = finder.processIdentifier
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        let deadline = ProcessInfo.processInfo.systemUptime + 1.2

        Task { @MainActor in
            repeat {
                try? await Task.sleep(for: .milliseconds(60))
                if finder.isActive, finderSelected(file, in: app),
                   let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Return), keyDown: true),
                   let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Return), keyDown: false) {
                    down.flags = []
                    up.flags = []
                    down.postToPid(pid)
                    up.postToPid(pid)
                    return
                }
            } while ProcessInfo.processInfo.systemUptime < deadline
        }
    }

    private static func finderSelected(_ file: URL, in app: AXUIElement) -> Bool {
        func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success ? value : nil
        }
        func element(_ key: String) -> AXUIElement? {
            guard let value = attribute(app, key), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            return (value as! AXUIElement)
        }
        func url(_ value: CFTypeRef?) -> URL? {
            if let url = value as? URL { return url }
            return (value as? String).flatMap(URL.init(string:))
        }
        let target = file.standardizedFileURL
        let window = element(kAXFocusedWindowAttribute)
        let folder = target.deletingLastPathComponent()
        let windowFolder = window.flatMap { url(attribute($0, kAXDocumentAttribute)) }
        let windowTitle = window.flatMap { attribute($0, kAXTitleAttribute) as? String }
        let expectedFolder = windowFolder.map { $0.standardizedFileURL.path == folder.path }
            ?? (windowTitle == folder.lastPathComponent || windowTitle == manager.displayName(atPath: folder.path))
        let displayName = manager.displayName(atPath: target.path)

        func matches(_ item: AXUIElement, depth: Int) -> Bool {
            if let itemURL = url(attribute(item, kAXURLAttribute)), itemURL.isFileURL {
                return itemURL.standardizedFileURL.path == target.path
            }
            if expectedFolder {
                for key in [kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute] {
                    if let name = attribute(item, key) as? String,
                       name == target.lastPathComponent || name == displayName { return true }
                }
            }
            guard depth > 0 else { return false }
            let children = attribute(item, kAXChildrenAttribute) as? [AXUIElement] ?? []
            return children.prefix(8).contains { matches($0, depth: depth - 1) }
        }
        func hasSelection(_ element: AXUIElement, depth: Int) -> Bool {
            let role = attribute(element, kAXRoleAttribute) as? String
            guard role != kAXTextFieldRole, role != kAXTextAreaRole else { return false }
            for key in [kAXSelectedChildrenAttribute, kAXSelectedRowsAttribute] {
                if let selected = attribute(element, key) as? [AXUIElement], selected.count == 1,
                   matches(selected[0], depth: 2) { return true }
            }
            if attribute(element, kAXSelectedAttribute) as? Bool == true, matches(element, depth: 1) { return true }
            guard depth > 0, role != kAXRowRole, role != kAXCellRole else { return false }
            let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
            return children.prefix(12).contains { hasSelection($0, depth: depth - 1) }
        }
        if let focused = element(kAXFocusedUIElementAttribute) {
            let role = attribute(focused, kAXRoleAttribute) as? String
            if role == kAXTextFieldRole || role == kAXTextAreaRole { return false }
            if hasSelection(focused, depth: 1) { return true }
        }
        return window.map { hasSelection($0, depth: 5) } ?? false
    }
}
