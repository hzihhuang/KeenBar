import AppKit
import FinderSync
import UniformTypeIdentifiers

@objc(QilanFinderSync) final class QilanFinderSync: FIFinderSync {
    private var options: FinderOptions?
    private var commands: [Int: FinderRequest] = [:]
    private var terminalIcon: NSImage?
    private var fileIcons: [String: NSImage] = [:]
    private lazy var createIcon = actionIcon("doc.badge.plus")
    private lazy var copyIcon = actionIcon("doc.on.doc")
    private var nextTag = 1
    override init() {
        super.init()
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(refresh),
            name: FinderFiles.change, object: nil, suspensionBehavior: .deliverImmediately)
        let volumes = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            volumes.addObserver(self, selector: #selector(updateDirectories), name: name, object: nil)
        }
        refresh()
    }

    deinit {
        DistributedNotificationCenter.default().removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    @objc private func updateDirectories() {
        let finder = FIFinderSyncController.default()
        guard options?.enabled == true else { finder.directoryURLs = []; return }
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? []
        finder.directoryURLs = Set(volumes + [URL(fileURLWithPath: "/", isDirectory: true), FinderFiles.home])
    }

    @objc private func refresh() {
        do {
            let config = try JSONDecoder().decode(FinderOptions.self, from: Data(contentsOf: FinderFiles.config))
            AppLanguage.current = config.language ?? .chinese
            options = config
        }
        catch {
            options = nil
            NSLog("Qilan Finder menu settings unavailable (%@ %ld)", (error as NSError).domain, (error as NSError).code)
        }
        terminalIcon = nil
        fileIcons.removeAll()
        updateDirectories()
    }

    override func menu(for kind: FIMenuKind) -> NSMenu? {
        commands.removeAll(keepingCapacity: true)
        guard let options, options.enabled, [.contextualMenuForContainer, .contextualMenuForItems, .contextualMenuForSidebar].contains(kind) else { return nil }
        let finder = FIFinderSyncController.default()
        let targets = kind == .contextualMenuForItems ? finder.selectedItemURLs() : finder.targetedURL().map { [$0] }
        guard let targets, !targets.isEmpty, targets.allSatisfy({ $0.isFileURL }) else { return nil }
        let paths = targets.map(\.path)
        let menu = NSMenu()
        func add(_ title: String, to menu: NSMenu, operation: FinderOperation, template: String? = nil, image: NSImage? = nil) {
            let item = menu.addItem(withTitle: title, action: #selector(runAction(_:)), keyEquivalent: "")
            item.image = image
            item.target = self
            item.tag = nextTag
            nextTag &+= 1
            commands[item.tag] = FinderRequest(operation: operation, paths: paths, template: template)
        }
        for operation in FinderOperation.ordered(options.menuOrder) {
            switch operation {
            case .create where paths.count == 1 && options.create && !options.templates.isEmpty:
                let sub = NSMenu()
                for template in options.templates {
                    add(template.title, to: sub, operation: .create, template: template.id, image: fileIcon(for: template.fileExtension))
                }
                let item = menu.addItem(withTitle: L("新建文件"), action: nil, keyEquivalent: "")
                item.image = createIcon
                item.submenu = sub
            case .terminal where paths.count == 1 && options.openTerminal:
                if terminalIcon == nil {
                    let source = options.terminal.applicationURL.map { NSWorkspace.shared.icon(forFile: $0.path) }
                        ?? NSImage(systemSymbolName: "terminal", accessibilityDescription: nil)
                    let size = NSSize(width: 16, height: 16)
                    if let source {
                        terminalIcon = NSImage(size: size, flipped: false) { rect in
                            source.draw(in: rect)
                            return true
                        }
                        // Store just the rendered menu image instead of retaining the original app icon.
                        terminalIcon = terminalIcon?.tiffRepresentation.flatMap { NSImage(data: $0) }
                        terminalIcon?.size = size
                    }
                }
                add(L("在%@打开", options.terminal.displayTitle), to: menu, operation: .terminal, image: terminalIcon)
            case .copy where options.copyPath:
                add(L("拷贝文件位置"), to: menu, operation: .copy, image: copyIcon)
            default: break
            }
        }
        return menu.items.isEmpty ? nil : menu
    }

    // Finder receives a rendered image across the extension boundary.
    // Bake in the white ink so it can't be retinted as a black template.
    private func actionIcon(_ name: String) -> NSImage? {
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return nil }
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        let source = symbol.withSymbolConfiguration(config) ?? symbol
        let size = NSSize(width: 16, height: 16)
        let white = NSImage(size: size, flipped: false) { bounds in
            let scale = 15 / max(source.size.width, source.size.height, 1)
            let w = source.size.width * scale, h = source.size.height * scale
            source.draw(in: NSRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h))
            NSColor.white.setFill()
            bounds.fill(using: .sourceIn)
            return true
        }
        // A soft edge keeps white strokes legible on light menus too.
        let outlined = NSImage(size: size, flipped: false) { bounds in
            let shadow = NSShadow()
            shadow.shadowOffset = .zero
            shadow.shadowBlurRadius = 1
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.5)
            shadow.set()
            white.draw(in: bounds)
            return true
        }
        let rendered = outlined.tiffRepresentation.flatMap { NSImage(data: $0) }
        rendered?.size = size
        rendered?.isTemplate = false
        return rendered
    }

    private func fileIcon(for fileExtension: String) -> NSImage? {
        let key = fileExtension.lowercased()
        if let icon = fileIcons[key] { return icon }
        let style: (symbol: String, tint: NSColor)
        switch key {
        case "js", "mjs", "cjs": style = ("curlybraces", .systemOrange)
        case "ts": style = ("chevron.left.forwardslash.chevron.right", .systemBlue)
        case "tsx", "jsx": style = ("atom", .systemTeal)
        case "vue": style = ("chevron.down", .systemGreen)
        case "css", "scss", "less": style = ("paintbrush", .systemPurple)
        case "md", "markdown": style = ("doc.plaintext", .systemIndigo)
        case "gitignore": style = ("line.diagonal", .systemOrange)
        default:
            if !key.isEmpty, let type = UTType(filenameExtension: key), !type.isDynamic,
               let rendered = menuIcon(NSWorkspace.shared.icon(for: type)) {
                fileIcons[key] = rendered
                return rendered
            }
            style = ("doc", .systemBlue)
        }
        let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        guard let symbol = NSImage(systemSymbolName: style.symbol, accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "doc", accessibilityDescription: nil) else { return nil }
        let rendered = menuIcon(symbol.withSymbolConfiguration(config) ?? symbol, tint: style.tint)
        fileIcons[key] = rendered
        return rendered
    }

    private func menuIcon(_ image: NSImage, tint: NSColor? = nil) -> NSImage? {
        let size = NSSize(width: 16, height: 16)
        let drawing = NSImage(size: size, flipped: false) { rect in
            if let tint {
                tint.withAlphaComponent(0.15).setFill()
                NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3).fill()
                let glyph = NSImage(size: size, flipped: false) { bounds in
                    image.draw(in: bounds.insetBy(dx: 2.25, dy: 2.25))
                    tint.setFill()
                    bounds.fill(using: .sourceAtop)
                    return true
                }
                glyph.draw(in: rect)
            } else {
                image.draw(in: rect)
            }
            return true
        }
        let rendered = drawing.tiffRepresentation.flatMap { NSImage(data: $0) }
        rendered?.size = size
        return rendered
    }

    @objc private func runAction(_ sender: NSMenuItem) {
        guard let request = commands.removeValue(forKey: sender.tag) else { return }
        let file = FinderFiles.inbox.appendingPathComponent(UUID().uuidString).appendingPathExtension("qilanrequest")
        do {
            try JSONEncoder().encode(request).write(to: file, options: .atomic)
            // The running host observes this private inbox. Wake it only if it has exited.
            if NSRunningApplication.runningApplications(withBundleIdentifier: "local.study.qilan").isEmpty {
                let app = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                let launch = NSWorkspace.OpenConfiguration()
                launch.activates = false
                NSWorkspace.shared.openApplication(at: app, configuration: launch) { _, error in
                    if let error {
                        try? FileManager.default.removeItem(at: file)
                        DispatchQueue.main.async { NSAlert(error: error).runModal() }
                    }
                }
            }
        } catch { NSAlert(error: error).runModal() }
    }
}
