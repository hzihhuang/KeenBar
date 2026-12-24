import CoreGraphics
import Foundation

// Only deterministic in-memory pixels. No display, capture permission or app windows.
@main
struct ScrollRegression {
    static let width = 384
    static let height = 600

    // Uneven lines of text-like marks, a stationary margin and optional
    // fixed navigation at both ends. All coordinates are top-down.
    static func page(from offset: Int, rows: Int = height, fixed: Int = 0,
                     period: Int? = nil, noise: Int = 0) -> CGImage {
        var pixels = [UInt8](repeating: 255, count: width * rows * 4)
        for y in 0..<rows {
            let row = (offset + y) % (period ?? Int.max)
            let line = row / 26
            for x in 0..<width {
                var tone = 248
                if y < fixed || y >= rows - fixed {
                    tone = 67 + (x / 7) % 25
                } else if x < 58 {
                    tone = x % 31 < 12 ? 185 : 215
                } else if x > 76 && x < 374 - (line * 59 % 142) && row % 26 < 15 {
                    let glyph = x / 11 + 17 * line
                    if x % 11 < 8 && (row + x * 11 + glyph * 19) % 7 < 4 { tone = 22 + glyph % 92 }
                }
                let jitter = (x * 17 + y * 7) % (noise * 2 + 1) - noise
                let i = (y * width + x) * 4
                for c in 0..<3 { pixels[i + c] = UInt8(clamping: tone + jitter) }
            }
        }
        return CGImage(width: width, height: rows, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: CGDataProvider(data: Data(pixels) as CFData)!, decode: nil,
                       shouldInterpolate: false, intent: .defaultIntent)!
    }

    static func check(_ ok: Bool, _ reason: String) {
        guard ok else { print("FAIL: \(reason)"); exit(1) }
    }

    static func expect(_ stitcher: ScrollStitcher, _ image: CGImage, _ expected: ScrollStitcher.Progress,
                       line: Int = #line) async {
        let result = await stitcher.add(image)
        check(result == expected, "Line \(line): expected \(expected), got \(result)")
    }

    static func main() async {
        let fast = ScrollStitcher()
        for offset in [0, 0, 1, 3, 55, 66, 319, 777, 1257, 1288] {
            await expect(fast, page(from: offset), .captured(height + offset))
        }
        let result = await fast.finish()!
        let expected = page(from: 0, rows: height + 1288)
        check(result.height == expected.height && result.width == expected.width, "Wrong output size")
        check(result.dataProvider!.data! as Data == expected.dataProvider!.data! as Data, "Skipped or duplicated pixels")

        let recovery = ScrollStitcher()
        await expect(recovery, page(from: 0, fixed: 42), .captured(height))
        await expect(recovery, page(from: 302, fixed: 42), .captured(height + 302))
        await expect(recovery, page(from: 1294, fixed: 42), .missingOverlap(height + 302))
        await expect(recovery, page(from: 209, fixed: 42), .missingOverlap(height + 302))
        await expect(recovery, page(from: 727, fixed: 42), .captured(height + 727))
        let recovered = await recovery.finish()!
        let reference = page(from: 0, rows: height + 727, fixed: 42)
        check(recovered.dataProvider!.data! as Data == reference.dataProvider!.data! as Data, "Bad recovery seam")
        await expect(recovery, page(from: 888, fixed: 42, noise: 3), .captured(height + 888))
        await expect(recovery, page(from: 900, rows: 599), .sizeChanged)

        let repeated = ScrollStitcher()
        await expect(repeated, page(from: 0, period: 78), .captured(height))
        await expect(repeated, page(from: 31, period: 78), .missingOverlap(height))
        let similar = ScrollStitcher()
        await expect(similar, page(from: 750), .captured(height))
        for delta in [-429, 660, 1692, 1968, 2097, 2103] {
            await expect(similar, page(from: 750 + delta), .missingOverlap(height))
        }
        await expect(similar, page(from: 1150), .captured(height + 400))
        let small = ScrollStitcher()
        let source = page(from: 0, rows: height + 640)
        for pos in stride(from: 0, through: 640, by: 2) {
            let image = source.cropping(to: CGRect(x: 0, y: pos, width: width, height: height))!
            await expect(small, image, .captured(height + pos))
        }
        let long = await small.finish()!
        check(long.dataProvider!.data! as Data == source.dataProvider!.data! as Data, "Bad merged strips")
        print("PASS: fast scrolling, pixel continuity, recovery, ambiguity and 320 small advances")
    }
}
