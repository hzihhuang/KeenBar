import AppKit
import SwiftUI

enum MenuBarPlacement {
    static func leftEdge(at x: CGFloat, width: CGFloat, within bounds: CGRect) -> CGFloat {
        max(bounds.minX, min(x - width / 2, bounds.maxX - width))
    }
}

/// This panel never activates KeenBar or rearranges the system bar.
@MainActor
final class MenuBarPanel {
    unowned let controller: MenuBarController
    private var window: NSPanel?
    private var global: Any?
    private var local: Any?
    private var anchor = CGRect.zero
    private var screen: NSScreen?
    private struct Icon: Equatable {
        let id: String
        let pid: pid_t
        let title: String
        let image: ObjectIdentifier?
    }
    private struct Content: Equatable {
        let icons: [Icon]
        let frame: CGRect
        let scanning: Bool
        let authorized: Bool
        let scale: CGFloat
    }
    private var rendered: Content?
    private let icons = MenuBarIconSession()
    private(set) var renderCount = 0
    private(set) var isWaiting = false
    var isOpen: Bool { window != nil }
    var isVisible: Bool { window?.isVisible == true }
    var centerX: CGFloat? { window?.frame.midX }
    var pendingBounds: CGRect? {
        guard isWaiting, let rect = window?.frame, let main = NSScreen.screens.first else { return nil }
        return CGRect(x: rect.minX, y: main.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
            .insetBy(dx: -6, dy: -6)
    }

    init(controller: MenuBarController) { self.controller = controller }

    func show(below button: NSStatusBarButton, at click: CGPoint? = nil, waitForReturn: Bool = false) {
        if isVisible {
            render()
            return
        }
        guard !isOpen, let host = button.window else { return }
        anchor = host.convertToScreen(button.convert(button.bounds, to: nil))
        // Capture the original mouse-down once, even if a mirrored button
        // was clicked or the user moves while the previous popup dismisses.
        if let click, let clicked = NSScreen.screens.first(where: { $0.frame.contains(click) }) {
            screen = clicked
            if !clicked.frame.intersects(anchor) {
                let height = max(NSStatusBar.system.thickness, clicked.safeAreaInsets.top)
                anchor.origin.y = clicked.frame.maxY - height
            }
            anchor.origin.x = click.x - anchor.width / 2
        } else {
            screen = host.screen ?? NSScreen.screens.first { $0.frame.intersects(anchor) }
        }
        guard screen != nil else { return }
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.animationBehavior = .none
        panel.hidesOnDeactivate = false
        // Let a native menu appear immediately above the shelf while we wait
        // for the first window notification from its owner.
        panel.level = .statusBar
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        panel.appearance = controller.app.theme.appearance
        window = panel
        isWaiting = waitForReturn
        controller.loadPreviews()
        render()
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        global = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            guard let self, !MenuBarMover.isManaged(event),
                  event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) != Int64(getpid()) else { return }
            if let button = self.controller.shelf?.button, let host = button.window,
               host.convertToScreen(button.convert(button.bounds, to: nil)).contains(NSEvent.mouseLocation) { return }
            self.controller.closePanel()
        }
        local = NSEvent.addLocalMonitorForEvents(matching: mask.union(.keyDown)) { [weak self] event in
            guard let self, !MenuBarMover.isManaged(event) else { return event }
            if event.type == .keyDown {
                if event.keyCode == 53 { self.controller.closePanel(); return nil }
            } else if event.window !== self.window &&
                      event.window !== self.controller.shelf?.button?.window {
                self.controller.closePanel()
            }
            return event
        }
    }

    // Prepare the content and install dismissal monitors immediately, but
    // never composite it on top of a closing system popup or a status drag.
    func presentAfterReturn() {
        guard isWaiting, let window else { return }
        isWaiting = false
        window.orderFrontRegardless()
    }

    func finishPreparingIcons() {
        guard icons.preparing, !controller.needsFirstPreview(controller.panelItems) else { return }
        present()
    }

    func render() {
        guard !icons.preparing else { return }
        // A scan can finish after the panel first shows its progress view.
        // Apply the same budget to that first nonempty row. Keep the native
        // popup return path independent so its pending hit bounds exist now.
        if !isWaiting, rendered?.icons.isEmpty != false, controller.needsFirstPreview(controller.panelItems) {
            icons.begin(wait: true) { [weak self] in self?.present() }
            return
        }
        present()
    }

    private func present() {
        guard let window, let screen else { return }
        let area = screen.visibleFrame
        let scale = controller.app.interfaceSize.scale
        let authorized = controller.app.accessibility()
        let entries = authorized ? controller.panelItems : []
        icons.pin(entries)
        let shown = icons.showing(entries)
        let maxWidth = min(area.width - 16, 660 * scale)
        let columns = min(max(1, shown.count), max(1, Int((maxWidth / scale - 16) / 38)))
        let width = min(maxWidth, CGFloat(shown.isEmpty ? 245 : columns * 38 + 16) * scale)
        let rows = (shown.count + columns - 1) / columns
        let height = (shown.isEmpty ? 76 : CGFloat(min(4, rows) * 38 + 14)) * scale
        let top = min(anchor.minY, area.maxY) - 5
        let x = MenuBarPlacement.leftEdge(at: anchor.midX, width: width, within: area.insetBy(dx: 6, dy: 0))
        let y = max(area.minY + 6, top - height)
        let rect = NSRect(x: x.rounded(), y: y.rounded(), width: width, height: height)
        let content = Content(icons: shown.map {
            Icon(id: $0.id, pid: $0.owner.pid, title: $0.title, image: $0.preview.map(ObjectIdentifier.init))
        }, frame: rect, scanning: shown.isEmpty && controller.scanning,
           authorized: authorized, scale: scale)
        guard content != rendered else { return }
        rendered = content
        renderCount += 1
        let view = MenuBarStrip(controller: controller, entries: shown, columns: columns)
        let root = ScaledInterface(size: controller.app.interfaceSize) { view }
        if window.frame != rect {
            window.setFrame(rect, display: false)
            window.invalidateShadow()
        }
        if let host = window.contentView as? MenuBarHost<ScaledInterface<MenuBarStrip>> {
            host.rootView = root
        } else {
            let host = MenuBarHost(rootView: root)
            host.sizingOptions = []
            window.contentView = host
        }
        if !isWaiting && !isVisible { window.orderFrontRegardless() }
    }

    private weak var highlighted: MenuBarClickTarget.Target?

    func showActivation(in view: NSView) {
        clearActivation()
        highlighted = view as? MenuBarClickTarget.Target
        highlighted?.activating = true
    }

    func clearActivation() {
        highlighted?.activating = false
        highlighted = nil
    }

    // Exercise the actual hit target inside this panel only. No global
    // pointer event is used to choose an item in the diagnostic.
    func pressTemporaryItem(_ button: CGMouseButton, modifiers: NSEvent.ModifierFlags = []) -> Bool {
        guard CommandLine.arguments.contains("--check-menu-peer"), let window, window.isVisible,
              let content = window.contentView else { return false }
        content.layoutSubtreeIfNeeded()
        let point = CGPoint(x: content.frame.midX, y: content.frame.midY)
        guard content.hitTest(point) is MenuBarClickTarget.Target else { return false }
        let types: [NSEvent.EventType] = button == .right ? [.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp]
        for type in types {
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers,
                                                timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: window.windowNumber, context: nil,
                                                eventNumber: 0, clickCount: 1, pressure: 1) else { return false }
            window.sendEvent(event)
        }
        return true
    }

    func close() {
        clearActivation()
        icons.reset()
        isWaiting = false
        if let global { NSEvent.removeMonitor(global); self.global = nil }
        if let local { NSEvent.removeMonitor(local); self.local = nil }
        window?.orderOut(nil)
        window?.contentView = nil
        window = nil
        rendered = nil
        screen = nil
    }
}

private final class MenuBarHost<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct MenuBarStrip: View {
    let controller: MenuBarController
    let entries: [MenuBarEntry]
    let columns: Int
    @State private var hovering: String?
    @State private var dragging: String?
    @State private var destination: String?
    @State private var translation = CGSize.zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var arranged: [MenuBarEntry] {
        guard let moving = entries.first(where: { $0.id == dragging }),
              let index = entries.firstIndex(where: { $0.id == destination }) else { return entries }
        return MenuBarDestination(folded: true, index: index).applying(moving, to: entries)
    }

    private func target(_ item: MenuBarEntry) -> some View {
        MenuBarClickTarget(id: item.id, title: item.title,
                           activating: controller.deliveringToPanel && controller.activatingID == item.id) { button, option, view in
            controller.activate(item, button: button, option: option, anchor: view)
        } reorder: { target, offset, finished in
            dragging = finished ? nil : item.id
            destination = finished ? nil : target
            translation = offset
            if finished, !controller.savingDraft, let target, let index = entries.firstIndex(where: { $0.id == target }) {
                controller.move(item.id, to: .init(folded: true, index: index))
            }
        }
        .frame(width: 38, height: 38)
        .onHover { over in hovering = over ? item.id : nil }
        .overlay {
            if dragging == item.id {
                MenuBarGlyph(entry: item, cache: controller.app.iconCache)
                    .frame(width: 34, height: 34)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                    .shadow(color: .black.opacity(0.2), radius: 4, y: 1)
                    .offset(translation).allowsHitTesting(false)
            }
        }
    }

    var body: some View {
        VStack(spacing: 2) {
            if entries.isEmpty {
                if controller.scanning {
                    ProgressView().controlSize(.small)
                } else {
                    VStack(spacing: 7) {
                        Text(controller.app.accessibility() ? L("折叠区暂无图标") : L("需要辅助功能权限"))
                            .font(.callout).foregroundStyle(.secondary)
                        Text(L("设置 → 菜单栏")).font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else {
                ScrollView {
                    let grid = Array(repeating: GridItem(.fixed(38), spacing: 0), count: columns)
                    let display = arranged
                    LazyVGrid(columns: grid, spacing: 0) {
                        ForEach(display) { item in
                            MenuBarGlyph(entry: item, cache: controller.app.iconCache)
                                .frame(width: 35, height: 35)
                                .opacity(dragging == item.id ? 0.2 : 1)
                                .background {
                                    if dragging == item.id {
                                        RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .violet))
                                    } else if dragging == nil && hovering == item.id {
                                        RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .selectedWash))
                                    }
                                }
                                .frame(width: 38, height: 38)
                        }
                    }
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: display.map(\.id))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .overlay {
                        LazyVGrid(columns: grid, spacing: 0) {
                            ForEach(entries) { item in
                                target(item).zIndex(dragging == item.id ? 1 : 0)
                            }
                        }
                    }
                }.scrollBounceBehavior(.basedOnSize).scrollIndicators(.hidden)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.vertical, 7).padding(.horizontal, 8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 13))
        .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Color.primary.opacity(0.13)).allowsHitTesting(false))
    }
}

/// A non-activating panel must accept the first mouse click. Handle the
/// secondary button directly, without synthesizing a SwiftUI context menu.
private struct MenuBarClickTarget: NSViewRepresentable {
    let id: String
    let title: String
    let activating: Bool
    let action: (CGMouseButton, Bool, NSView) -> Void
    let reorder: (String?, CGSize, Bool) -> Void

    func makeNSView(context: Context) -> Target { Target() }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Target, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 38, height: 38))
    }
    func updateNSView(_ view: Target, context: Context) {
        view.itemID = id
        view.action = action
        view.reorder = reorder
        view.activating = activating
        view.toolTip = title
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.button)
        view.setAccessibilityLabel(title)
    }

    final class Target: NSView {
        var itemID: String?
        var action: ((CGMouseButton, Bool, NSView) -> Void)?
        var reorder: ((String?, CGSize, Bool) -> Void)?
        private var pressed: CGMouseButton?
        private var option = false
        private var start = CGPoint.zero
        private var dragging = false
        var activating = false { didSet { if oldValue != activating { needsDisplay = true } } }
        override func draw(_ dirtyRect: NSRect) {
            guard activating || (pressed != nil && !dragging) else { return }
            NSColor.controlAccentColor.withAlphaComponent(0.19).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8).fill()
        }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        override func mouseDown(with event: NSEvent) {
            start = event.locationInWindow
            dragging = false
            option = event.modifierFlags.contains(.option)
            pressed = event.type == .rightMouseDown || event.modifierFlags.contains(.control) ? .right : .left
            needsDisplay = true
        }
        override func rightMouseDown(with event: NSEvent) { mouseDown(with: event) }
        override func mouseDragged(with event: NSEvent) {
            let point = event.locationInWindow
            guard pressed == .left, dragging || hypot(point.x - start.x, point.y - start.y) >= 5 else { return }
            dragging = true
            needsDisplay = true
            let begin = convert(start, from: nil), end = convert(point, from: nil)
            let offset = CGSize(width: end.x - begin.x, height: (end.y - begin.y) * (isFlipped ? 1 : -1))
            reorder?(target(at: point), offset, false)
        }
        private func target(at point: CGPoint) -> String? {
            guard let content = window?.contentView else { return nil }
            let local = content.superview?.convert(point, from: nil) ?? point
            return (content.hitTest(local) as? Target)?.itemID
        }
        override func mouseUp(with event: NSEvent) { finish(event) }
        override func rightMouseUp(with event: NSEvent) { finish(event) }
        override func accessibilityPerformPress() -> Bool { action?(.left, false, self); return true }
        override func accessibilityPerformShowMenu() -> Bool { action?(.right, false, self); return true }

        private func finish(_ event: NSEvent) {
            defer { pressed = nil; dragging = false; needsDisplay = true }
            if dragging { reorder?(target(at: event.locationInWindow), .zero, true); return }
            if let pressed, bounds.contains(convert(event.locationInWindow, from: nil)) { action?(pressed, option, self) }
        }
    }
}
