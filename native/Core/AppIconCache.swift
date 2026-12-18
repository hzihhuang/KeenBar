import AppKit

@MainActor
final class AppIconCache {
    let icons = NSCache<NSString, NSImage>()
    init() {
        icons.countLimit = 120
        icons.totalCostLimit = 2 * 1024 * 1024
    }
    func icon(at url: URL) -> NSImage {
        let key = url.path as NSString
        if let cached = icons.object(forKey: key) { return cached }
        let original = NSWorkspace.shared.icon(forFile: url.path)
        // Keep only the 2x bitmap used in the app list, not all representations of the workspace icon.
        let size = NSSize(width: 24, height: 24)
        guard let bitmap = CGContext(
            data: nil, width: 48, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return original }
        bitmap.scaleBy(x: 2, y: 2)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: false)
        original.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        guard let image = bitmap.makeImage() else { return original }
        let thumbnail = NSImage(cgImage: image, size: size)
        icons.setObject(thumbnail, forKey: key, cost: image.bytesPerRow * image.height)
        return thumbnail
    }
    func removeAllObjects() { icons.removeAllObjects() }
}
