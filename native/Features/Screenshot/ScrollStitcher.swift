import CoreGraphics
import Foundation

/// Retain only the newly revealed strips and one trailing edge, bounded by the output pixel count.
actor ScrollStitcher {
    enum Progress: Equatable {
        case captured(Int)
        case missingOverlap(Int)
        case sizeChanged, limit, failed
    }

    private var strips = [CGImage]()
    private var last: [UInt8] = []
    private var tail: CGImage?
    private var width = 0, height = 0, total = 0
    private static let samples = 64

    private func signature(_ image: CGImage) -> [UInt8]? {
        let cols = Self.samples
        var bytes = [UInt8](repeating: 0, count: cols * image.height)
        let success = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: cols, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: cols, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: cols, height: image.height))
            return true
        }
        return success ? bytes : nil
    }

    // Find downward motion in pixels. Score only parts of the page that
    // changed, so a fixed sidebar cannot overwhelm the scrolling text.
    private func offset(_ next: [UInt8]) -> Int? {
        let cols = Self.samples
        if last == next { return 0 }
        var change = [UInt8](repeating: 0, count: next.count)
        var motion = 0, firstChange = height, lastChange = -1
        for row in 0..<height {
            let start = row * cols
            var rowMotion = 0
            for i in (start + 3)..<(start + cols - 3) {
                let diff = min(48, abs(Int(last[i]) - Int(next[i])))
                if diff <= 2 { continue }
                change[i] = UInt8(diff)
                rowMotion += diff
            }
            motion += rowMotion
            if rowMotion > cols {
                firstChange = min(firstChange, row)
                lastChange = row
            }
        }
        if motion < next.count / 10 { return 0 }
        let fixedTop = min(firstChange, height / 10)
        let fixedBottom = min(height - 1 - lastChange, height / 10)

        // Compare each candidate to the error without scrolling *in its
        // own overlap*. Whitespace alone is never evidence of alignment.
        func score(_ delta: Int, verify: Bool) -> Double {
            let overlap = height - delta
            let pad = min(height / 10, overlap / 4)
            let top = max(fixedTop, pad), end = overlap - max(fixedBottom, pad)
            guard end - top >= 16 else { return .infinity }
            let step = max(1, (end - top) / (verify ? 220 : 44))
            var error = 0, baseline = 0, support = 0
            for row in stride(from: top, to: end, by: step) {
                let start = row * cols
                var detailed = false
                for col in stride(from: 3, to: cols - 3, by: verify ? 1 : 3) {
                    let b = start + col, a = b + delta * cols
                    let weight = max(change[a], change[b])
                    if weight == 0 { continue }
                    let diff = min(48, abs(Int(last[a]) - Int(next[b])))
                    error += diff
                    baseline += Int(change[a]) + Int(change[b])
                    if verify && diff <= 6 && weight > 7 {
                        // Matching vertical detail on multiple rows rules
                        // out an accidental match between two blank spaces.
                        let da = Int(last[a]) - Int(last[a + 2 * cols])
                        let db = Int(next[b]) - Int(next[b + 2 * cols])
                        if abs(da) >= 5 && abs(da - db) <= 5 { detailed = true }
                    }
                }
                if detailed { support += 1 }
            }
            // A similar line spacing or a repeated list layout can reduce
            // the average error. Require distinct, closely matching lines too.
            guard baseline >= (verify ? 360 : 60), !verify || support >= 3 else { return .infinity }
            return Double(2 * error) / Double(baseline)
        }

        // Keep at least 20% overlap and enough rows for a second, denser
        // comparison. Don't choose between indistinguishable repeated rows.
        let limit = height - max(40, height / 5)
        let candidates = (1...limit).compactMap { delta -> (Int, Double)? in
            let cost = score(delta, verify: false)
            return cost < 0.72 ? (delta, cost) : nil
        }.sorted { $0.1 < $1.1 }
        let matches = candidates.prefix(12).map { ($0.0, score($0.0, verify: true)) }
        // Prefer waiting for a sharper frame to skipping a block of text.
        guard let best = matches.min(by: { $0.1 < $1.1 }), best.1 < 0.06,
              !matches.contains(where: { abs($0.0 - best.0) > 2 && $0.1 < best.1 + 0.035 }) else { return nil }
        return best.0
    }

    private func strip(_ image: CGImage, y: Int, rows: Int) -> CGImage? {
        // Cropping alone retains the original display surface. Copy only the useful pixels.
        guard let crop = image.cropping(to: CGRect(x: 0, y: y, width: width, height: rows)),
              let ctx = CGContext(data: nil, width: width, height: rows, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: rows))
        return ctx.makeImage()
    }

    func add(_ image: CGImage) -> Progress {
        if last.isEmpty { width = image.width; height = image.height }
        guard image.width == width, image.height == height, height > 90 else { return .sizeChanged }
        guard let next = signature(image) else { return .failed }
        let pad = height / 10
        let advance: Int
        if last.isEmpty { advance = height - pad }
        else {
            guard let shift = offset(next) else { return .missingOverlap(total + pad) }
            guard shift > 0 else { return .captured(total + pad) }
            advance = shift
        }
        // Coalesce small steps while both pieces are still safely visible
        // in this frame. A high frame rate needn't consume 300 strips.
        let previous = strips.last?.height ?? 0
        let merge = previous > 0 && previous + advance <= min(256, height / 3)
        let rows = advance + (merge ? previous : 0)
        guard total + advance + pad <= min(32000, 48_000_000 / width), merge || strips.count < 300 else { return .limit }
        guard let piece = strip(image, y: height - pad - rows, rows: rows),
              let end = strip(image, y: height - pad, rows: pad) else { return .failed }
        last = next
        if merge { strips.removeLast() }
        strips.append(piece)
        total += advance
        tail = end
        return .captured(total + pad)
    }

    func finish() -> CGImage? {
        guard let tail else { return nil }
        let rows = total + tail.height
        guard let ctx = CGContext(data: nil, width: width, height: rows, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        var y = rows
        for image in strips + [tail] {
            y -= image.height
            ctx.draw(image, in: CGRect(x: 0, y: y, width: width, height: image.height))
        }
        return ctx.makeImage()
    }
}
