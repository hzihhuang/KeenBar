import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let appIcon = URL(fileURLWithPath: CommandLine.arguments[1])
let statusIcon = URL(fileURLWithPath: CommandLine.arguments[2])

func rgb(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 255) / 255,
            green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255,
            alpha: alpha)
}

func rounded(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, radius: CGFloat) -> CGPath {
    CGPath(roundedRect: CGRect(x: x, y: y, width: width, height: height),
           cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func fillGradient(_ context: CGContext, path: CGPath, from top: CGColor, to bottom: CGColor) {
    guard let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                    colors: [top, bottom] as CFArray, locations: nil) else {
        fatalError("Could not create icon gradient")
    }
    let rect = path.boundingBoxOfPath
    context.saveGState()
    context.addPath(path)
    context.clip()
    context.drawLinearGradient(gradient, start: CGPoint(x: rect.minX, y: rect.maxY),
                               end: CGPoint(x: rect.maxX, y: rect.minY), options: [.drawsBeforeStartLocation])
    context.restoreGState()
}

func strokeChevrons(_ context: CGContext, startX: CGFloat, centerY: CGFloat,
                    rise: CGFloat, spacing: CGFloat, weight: CGFloat) {
    context.setLineWidth(weight)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    for x in [startX, startX + spacing] {
        context.addLines(between: [CGPoint(x: x, y: centerY + rise),
                                   CGPoint(x: x + rise, y: centerY),
                                   CGPoint(x: x, y: centerY - rise)])
    }
    context.strokePath()
}

func drawAppIcon(_ context: CGContext) {
    let tile = rounded(8, 8, 112, 112, radius: 25)
    fillGradient(context, path: tile, from: rgb(0x34486A), to: rgb(0x101826))
    context.setStrokeColor(rgb(0xC8D8FF, alpha: 0.24))
    context.setLineWidth(0.8)
    context.addPath(rounded(8.6, 8.6, 110.8, 110.8, radius: 24.4))
    context.strokePath()

    let keyBase = rounded(29, 26, 70, 72, radius: 17)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -4), blur: 7, color: rgb(0x000814, alpha: 0.52))
    context.setFillColor(rgb(0x318E87))
    context.addPath(keyBase)
    context.fillPath()
    context.restoreGState()

    let keyTop = rounded(29, 32, 70, 66, radius: 17)
    fillGradient(context, path: keyTop, from: rgb(0xE5FFF5), to: rgb(0x78DFC9))
    context.setStrokeColor(rgb(0xF0FFF7, alpha: 0.78))
    context.setLineWidth(0.9)
    context.addPath(rounded(29.7, 32.7, 68.6, 64.6, radius: 16.3))
    context.strokePath()

    context.setStrokeColor(rgb(0x18313F))
    strokeChevrons(context, startX: 46, centerY: 65, rise: 13, spacing: 18, weight: 6.5)
}

func drawStatusIcon(_ context: CGContext) {
    context.setFillColor(gray: 0, alpha: 1)
    context.addPath(rounded(1.8, 2.6, 16.4, 14.8, radius: 4.1))
    context.fillPath()
    context.saveGState()
    context.setBlendMode(.clear)
    context.setStrokeColor(gray: 0, alpha: 1)
    strokeChevrons(context, startX: 5.9, centerY: 10, rise: 3.3, spacing: 4.9, weight: 1.65)
    context.restoreGState()
}

func iconPNG(size: Int, template: Bool = false) -> Data {
    guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        fatalError("Could not create icon bitmap")
    }
    let scale = CGFloat(size) / (template ? 20 : 128)
    context.scaleBy(x: scale, y: scale)
    if template {
        drawStatusIcon(context)
    } else {
        drawAppIcon(context)
    }

    let png = NSMutableData()
    guard let image = context.makeImage(),
          let output = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil) else {
        fatalError("Could not create icon image")
    }
    CGImageDestinationAddImage(output, image, nil)
    guard CGImageDestinationFinalize(output) else { fatalError("Could not encode icon as PNG") }
    return png as Data
}

func icnsRecord(_ type: String, _ payload: Data) -> Data {
    var length = UInt32(8 + payload.count).bigEndian
    var record = Data(type.utf8)
    withUnsafeBytes(of: &length) { record.append(contentsOf: $0) }
    record.append(payload)
    return record
}

// ICNS stores a PNG per size. Include Retina representations for the Finder.
let sizes = [("icp4", 16), ("ic11", 32), ("icp5", 32), ("ic12", 64), ("ic07", 128),
             ("ic13", 256), ("ic08", 256), ("ic14", 512), ("ic09", 512), ("ic10", 1024)]
var representations = Data()
for (type, size) in sizes {
    representations.append(icnsRecord(type, iconPNG(size: size)))
}
try icnsRecord("icns", representations).write(to: appIcon)
try iconPNG(size: 72, template: true).write(to: statusIcon)
