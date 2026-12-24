import ScreenCaptureKit
import SwiftUI

/// Only request isolated status windows for the settings or the open strip.
/// Never request a display image or trigger a permission dialog.
enum MenuBarPreviews {
    struct Key: Hashable {
        let id: String
        let pid: pid_t
        let window: CGWindowID

        init?(_ entry: MenuBarEntry) {
            guard !entry.isStar, !entry.isShelf, let window = entry.windowID else { return nil }
            id = entry.id
            pid = entry.owner.pid
            self.window = window
        }
    }

    struct Icon {
        let image: CGImage
        let template: Bool
    }

    static func images(_ keys: Set<Key>, receive: @MainActor (Key, Icon) -> Void) async {
        guard !Task.isCancelled, ScreenCapturePermission.isGranted(),
              let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        else { return }
        let wanted = Dictionary(keys.map { ($0.window, $0) }, uniquingKeysWith: { first, _ in first })
        let windows = content.windows.compactMap { window -> (Key, SCWindow)? in
            guard let key = wanted[window.windowID], window.owningApplication?.processID == key.pid,
                  window.windowLayer == Int(CGWindowLevelForKey(.statusWindow)),
                  (6...240).contains(window.frame.width), (12...64).contains(window.frame.height) else { return nil }
            return (key, window)
        }
        // Bound concurrent requests even when settings contains many extras.
        // Deliver completed windows individually so a slow extra cannot
        // force all its neighbors to use fallback art at the deadline.
        await withTaskGroup(of: (Key, Icon?).self) { group in
            var remaining = windows.makeIterator()
            for _ in 0..<3 {
                guard let (key, window) = remaining.next() else { break }
                group.addTask { (key, await capture(window)) }
            }
            while let (key, icon) = await group.next() {
                if Task.isCancelled { break }
                if let (next, window) = remaining.next() {
                    group.addTask { (next, await capture(window)) }
                }
                if let icon { await receive(key, icon) }
            }
        }
    }

    private static func capture(_ window: SCWindow) async -> Icon? {
        guard !Task.isCancelled else { return nil }
        let config = SCStreamConfiguration()
        config.width = Int(window.frame.width * 2)
        config.height = Int(window.frame.height * 2)
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        let filter = SCContentFilter(desktopIndependentWindow: window)
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        else { return nil }
        return inspect(image)
    }

    private static func inspect(_ image: CGImage) -> Icon? {
        // Offscreen windows sometimes yield an empty or uniform surface.
        var pixels = [UInt8](repeating: 0, count: 24 * 16 * 4)
        return pixels.withUnsafeMutableBytes { buffer in
            guard let c = CGContext(data: buffer.baseAddress, width: 24, height: 16, bitsPerComponent: 8,
                                    bytesPerRow: 96, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            c.draw(image, in: CGRect(x: 0, y: 0, width: 24, height: 16))
            let colors = buffer.bindMemory(to: UInt32.self)
            guard Set(colors).count >= 4 else { return nil }
            var transparent = false
            var colored = false
            for i in stride(from: 0, to: buffer.count, by: 4) {
                let r = buffer[i], g = buffer[i + 1], b = buffer[i + 2]
                if buffer[i + 3] < 20 { transparent = true }
                if max(r, g, b) - min(r, g, b) > 28 { colored = true }
            }
            // The transparent side margins in a wide status button are
            // useful for hit testing but can make its glyph nearly invisible.
            var bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            if transparent {
                let ink = (0..<(24 * 16)).filter { buffer[$0 * 4 + 3] > 32 }
                let columns = ink.map { $0 % 24 }
                if let start = columns.min(), let end = columns.max() {
                    let unit = CGFloat(image.width) / 24
                    let left = CGFloat(max(0, start - 1)) * unit
                    let right = CGFloat(min(24, end + 2)) * unit
                    bounds = CGRect(x: left, y: 0, width: right - left, height: bounds.height).integral
                }
            }
            return Icon(image: image.cropping(to: bounds) ?? image, template: transparent && !colored)
        }
    }
}

/// Keep the artwork that was visible on first presentation, including a
/// fallback when capture was slow. Layout and click targets remain live.
@MainActor
final class MenuBarIconSession {
    private struct Artwork { let preview: NSImage? }
    private var pinned = [MenuBarPreviews.Key: Artwork]()
    private var deadline: Task<Void, Never>?
    var preparing: Bool { deadline != nil }

    func begin(wait: Bool, timeout: @escaping @MainActor () -> Void) {
        reset()
        guard wait else { return }
        deadline = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled, let self else { return }
            self.deadline = nil
            timeout()
        }
    }

    func reset() {
        deadline?.cancel()
        deadline = nil
        pinned.removeAll()
    }

    @discardableResult
    func pin(_ entries: [MenuBarEntry]) -> Bool {
        var changed = preparing
        deadline?.cancel()
        deadline = nil
        for item in entries {
            guard let key = MenuBarPreviews.Key(item), pinned[key] == nil else { continue }
            pinned[key] = Artwork(preview: item.preview)
            changed = true
        }
        return changed
    }

    func showing(_ entries: [MenuBarEntry]) -> [MenuBarEntry] {
        entries.map { item in
            guard let key = MenuBarPreviews.Key(item), let artwork = pinned[key] else { return item }
            var copy = item
            copy.preview = artwork.preview
            return copy
        }
    }
}

/// Shared between the floating panel, the preview and the drag targets.
struct MenuBarGlyph: View {
    let entry: MenuBarEntry
    let cache: AppIconCache
    var size: CGFloat = 22
    var preparing = false
    var body: some View {
        Group {
            if preparing, entry.preview == nil, MenuBarPreviews.Key(entry) != nil {
                Color.clear
            } else if let icon = entry.image(cache) {
                Image(nsImage: icon).resizable().scaledToFit()
            } else {
                Image(systemName: "app.dashed").resizable().scaledToFit()
            }
        }
        .frame(width: size * 1.52, height: size)
        .transaction { $0.animation = nil }
        .help(entry.title)
    }
}

struct MenuBarPreview: View {
    let app: AppDelegate
    let entries: [MenuBarEntry]
    let moving: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var shown: [MenuBarEntry] { entries.filter { !$0.folded } }
    private var folded: [MenuBarEntry] { entries.filter { $0.zone == .folded } }

    var body: some View {
        GeometryReader { proxy in
            let barWidth = max(1, proxy.size.width - 20)
            let cell = min(34, barWidth / CGFloat(max(1, shown.count)))
            let panelWidth = min(barWidth, folded.isEmpty ? 178 : CGFloat(folded.count) * 38 + 16)
            let afterDots = shown.firstIndex(where: \.isShelf).map { shown.count - $0 - 1 } ?? 0
            let center = barWidth - (CGFloat(afterDots) + 0.5) * cell
            let left = MenuBarPlacement.leftEdge(at: center, width: panelWidth,
                                                 within: CGRect(x: 0, y: 0, width: barWidth, height: 52))
            VStack(spacing: 7) {
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    ForEach(shown) { item in
                        glyph(item, size: min(20, cell * 0.81)).frame(width: cell, height: 32)
                            .transition(.identity)
                    }
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: shown.map(\.id))
                .padding(.horizontal, 10).frame(maxWidth: .infinity).background(.ultraThinMaterial)
                Group {
                    if folded.isEmpty {
                        Text(L("折叠区暂无图标")).font(.callout).foregroundStyle(.secondary)
                    } else {
                        ScrollView(.horizontal) {
                            HStack(spacing: 0) {
                                ForEach(folded) { entry in
                                    glyph(entry, size: 22).frame(width: 38, height: 38)
                                }
                            }
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: folded.map(\.id))
                            .padding(.horizontal, 8)
                        }.scrollBounceBehavior(.basedOnSize).scrollIndicators(.hidden)
                    }
                }
                .frame(width: panelWidth, height: 52)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 13))
                .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Color.primary.opacity(0.12)))
                .shadow(color: .black.opacity(0.14), radius: 6, y: 3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .offset(x: 10 + left)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: left)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(LinearGradient(colors: [Color(red: 0.40, green: 0.59, blue: 0.87),
                                               Color(red: 0.66, green: 0.60, blue: 0.87),
                                               Color(red: 0.26, green: 0.67, blue: 0.76)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing))
            .clipShape(RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Color.primary.opacity(0.08)))
        }.frame(height: 110)
    }

    private func glyph(_ entry: MenuBarEntry, size: CGFloat) -> some View {
        MenuBarGlyph(entry: entry, cache: app.iconCache, size: size, preparing: app.menuBar.preparingSettingsIcons)
            .frame(maxWidth: .infinity).padding(.vertical, 3)
            .background(entry.id == moving ? Color.accentColor.opacity(0.22) : .clear, in: RoundedRectangle(cornerRadius: 7))
    }
}
