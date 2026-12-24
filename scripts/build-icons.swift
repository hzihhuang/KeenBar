import AppKit

// Run with --options and a directory to export the current Tools icon,
// the six earlier concepts, their template masks and the original comparison.
let options = CommandLine.arguments[1] == "--options"
let folder = URL(fileURLWithPath: options ? CommandLine.arguments[2] : ".", isDirectory: true)
if options { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }

func ink(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 255)/255, green: CGFloat(hex >> 8 & 255)/255,
            blue: CGFloat(hex & 255)/255, alpha: alpha).cgColor
}

func paint(_ c: CGContext, _ n: Int, mono: Bool = false) {
    c.saveGState()
    defer { c.restoreGState() }
    func round(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> CGPath {
        CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil)
    }
    func fill(_ path: CGPath, _ color: Int) {
        c.addPath(path); c.setFillColor(ink(mono ? 0 : color)); c.fillPath()
    }
    func gradient(_ path: CGPath, _ a: Int, _ b: Int) {
        if mono { fill(path, 0); return }
        let grad = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [ink(a),ink(b)] as CFArray, locations: nil)!
        c.saveGState()
        let rect = path.boundingBox
        c.addPath(path); c.clip()
        c.drawLinearGradient(grad, start: CGPoint(x: rect.midX, y: rect.maxY), end: CGPoint(x: rect.midX, y: rect.minY), options: [])
        c.restoreGState()
    }
    func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
    func line(_ points: [CGPoint], _ width: CGFloat, _ color: Int) {
        c.setLineCap(.round); c.setLineJoin(.round); c.setLineWidth(width)
        c.setStrokeColor(ink(mono ? 0 : color)); c.addLines(between: points); c.strokePath()
    }
    let pairs = [(0xffffff,0xe9edf2),(0x529fff,0x174dea),(0x292b31,0x101114),
                 (0xff9b52,0xf64a29),(0xabf4de,0x5fd5bd),(0xeee8ff,0xc4b1fa)]
    if !mono {
        let tile = round(11,11,106,106,25)
        c.saveGState()
        c.setShadow(offset: CGSize(width: 0,height: -2), blur: 4, color: ink(0x101729,0.23))
        fill(tile,pairs[n].1)
        c.restoreGState()
        gradient(tile,pairs[n].0,pairs[n].1)
        c.setLineWidth(1); c.setStrokeColor(ink(0xffffff,0.26))
        c.addPath(round(11.5,11.5,105,105,24.5)); c.strokePath()
    } else {
        c.translateBy(x: 64,y: 64); c.scaleBy(x: 1.56,y: 1.56); c.translateBy(x: -64,y: -64)
    }
    switch n {
    case 0:
        c.setLineWidth(12); c.setLineCap(.round); c.setStrokeColor(ink(mono ? 0 : 0x1b222e))
        c.addArc(center: point(62,66), radius: 26, startAngle: -.pi/2.15, endAngle: -.pi/44, clockwise: true)
        c.strokePath()
        line([point(69,59),point(90,38)],12,0x1b222e)
        fill(round(80,48,13,13,6.5),0xff6633)
    case 1:
        let wing = CGMutablePath()
        wing.move(to: point(28,57))
        wing.addQuadCurve(to: point(29,63), control: point(24,60))
        wing.addLine(to: point(95,95))
        wing.addQuadCurve(to: point(100,90), control: point(102,98))
        wing.addLine(to: point(70,29))
        wing.addQuadCurve(to: point(64,29), control: point(67,23))
        wing.addLine(to: point(56,50))
        wing.addLine(to: point(84,80))
        wing.addLine(to: point(49,53))
        wing.closeSubpath()
        gradient(wing,0xffffff,0xc4eeff)
    case 2:
        line([point(38,83),point(58,64),point(38,45)],11,0xffffff)
        line([point(68,45),point(92,45)],10,0x89efb3)
    case 3:
        let sun = CGMutablePath()
        sun.addArc(center:point(64,62),radius:29,startAngle:0,endAngle:.pi,clockwise:false)
        sun.closeSubpath()
        fill(sun,0xfffbee)
        fill(round(28,47,72,9,4.5),0xffffff)
        fill(round(46,33,36,8,4),0xffe2ba)
    case 4:
        for (x,y) in [(34,34),(34,67),(67,34)] { fill(round(CGFloat(x),CGFloat(y),26,26,7.5),0x103e40) }
        c.translateBy(x: 83,y: 83); c.rotate(by: -.pi / 6)
        fill(round(-12,-12,24,24,7),0xffffff)
    default:
        let star = CGMutablePath()
        star.move(to: point(64,101))
        star.addCurve(to: point(101,64), control1: point(72,77), control2: point(77,72))
        star.addCurve(to: point(64,27), control1: point(77,56), control2: point(72,51))
        star.addCurve(to: point(27,64), control1: point(56,51), control2: point(51,56))
        star.addCurve(to: point(64,101), control1: point(51,72), control2: point(56,77))
        fill(star,0x432381)
        c.setBlendMode(.clear)
        c.fillEllipse(in: CGRect(x:54,y:54,width:20,height:20))
        c.setBlendMode(.normal)
        if !mono { fill(round(54,54,20,20,10),0xddd0ff) }
    }
}

/// Current icon master, in a 128-point coordinate space. The menu bar uses
/// a single alpha mask. At 16 and 32 px the tool glyphs would be subpixel.
func drawTools(_ c: CGContext, pixels: Int, template: Bool) {
    c.saveGState()
    defer { c.restoreGState() }
    let black = ink(0x000000)
    func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
    func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> CGPath {
        CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil)
    }
    func stroke(_ shape: CGPath, _ width: CGFloat) -> CGPath {
        shape.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 2)
    }
    func line(_ coords: [CGPoint], _ thickness: CGFloat) -> CGPath {
        let path = CGMutablePath()
        path.addLines(between: coords)
        return stroke(path, thickness)
    }
    func solid(_ shape: CGPath, _ color: CGColor) {
        c.addPath(shape)
        c.setFillColor(template ? black : color)
        c.fillPath()
    }
    func shade(_ shape: CGPath, _ top: Int, _ bottom: Int, lift: CGFloat) {
        if template { solid(shape, black); return }
        let bounds = shape.boundingBoxOfPath
        let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                  colors: [ink(top), ink(bottom)] as CFArray, locations: nil)!
        c.saveGState()
        c.setShadow(offset: CGSize(width: 0, height: -lift), blur: lift * 1.75, color: ink(0x261350, 0.26))
        solid(shape, ink(bottom))
        c.restoreGState()
        c.saveGState()
        c.addPath(shape)
        c.clip()
        c.drawLinearGradient(gradient, start: pt(bounds.minX + bounds.width * 0.28, bounds.maxY),
                             end: pt(bounds.maxX - bounds.width * 0.28, bounds.minY),
                             options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        c.restoreGState()
    }
    if template {
        c.translateBy(x: 64, y: 64)
        c.scaleBy(x: 1.43, y: 1.43)
        c.translateBy(x: -64, y: -64)
    } else {
        let tile = box(11, 11, 106, 106, 24.8)
        shade(tile, 0xffffff, 0xe5e4fa, lift: pixels <= 32 ? 0 : 2)
        solid(stroke(box(11.65, 11.65, 104.7, 104.7, 24.2), 0.9), ink(0xffffff, 0.34))
        c.saveGState()
        c.addPath(tile)
        c.clip()
        let glow = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                              colors: [ink(0xffffff, 0.27), ink(0xffffff, 0)] as CFArray, locations: nil)!
        c.drawRadialGradient(glow, startCenter: pt(38, 111), startRadius: 0,
                            endCenter: pt(38, 111), endRadius: 79, options: [])
        c.restoreGState()
    }

    let colors = [(0x926bff, 0x5732c9), (0x38c6bb, 0x088e94), (0xffab68, 0xf36043)]
    // Snap gaps and strokes to whole pixels for Finder's compact lists.
    if !template && pixels <= 32 {
        let tiny = pixels == 16
        shade(box(24, 64, 80, 32, 13), 0x8f61fb, 0x5136cc, lift: 0)
        let rim = CGPath(ellipseIn: CGRect(x: 34, y: 74, width: 16, height: 16), transform: nil)
        solid(stroke(rim, tiny ? 7 : 5.5), ink(0xffffff))
        solid(line([pt(48, 76), pt(54, 70)], tiny ? 7 : 5.5), ink(0xffffff))
        solid(box(64, tiny ? 76 : 78, 28, tiny ? 8 : 4, 2), ink(0xffffff))
        for (i, color) in colors.enumerated() {
            let x = (tiny ? 22 : 24) + (tiny ? 32 : 28) * CGFloat(i)
            shade(box(x, 32, tiny ? 20 : 24, 20, 5.8), color.0, color.1, lift: 0)
        }
        return
    }

    // Launcher search field. Cut through the mask for both light and dark bars.
    shade(box(24, 62, 80, 35, 14), 0x8f61fb, 0x5136cc, lift: 1.6)
    if template { c.setBlendMode(.clear) }
    let lens = CGMutablePath()
    lens.addArc(center: pt(42, 81), radius: 7.6, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    let weight: CGFloat = template ? 5.5 : 4.2
    let magnifier = CGMutablePath()
    magnifier.addPath(stroke(lens, weight))
    magnifier.addPath(line([pt(47.7, 75.3), pt(53.3, 69.7)], weight * 1.1))
    solid(magnifier, ink(0xffffff))
    solid(line([pt(65, 80), pt(89, 80)], template ? 6.5 : 4.4), ink(0xffffff, 0.83))
    c.setBlendMode(.normal)

    let white = ink(0xffffff)
    for (i, color) in colors.enumerated() {
        let column = CGFloat(i)
        if template {
            solid(box(26 + 27 * column, 30, 22, 22, 6), black)
            continue
        }
        c.saveGState()
        c.translateBy(x: 25 + 27.5 * column, y: 30)
        shade(box(0, 0, 23, 23, 6.7), color.0, color.1, lift: 1.2)
        c.translateBy(x: 4.45, y: 4.45)
        c.scaleBy(x: 14.1 / 24, y: 14.1 / 24)
        c.beginTransparencyLayer(auxiliaryInfo: nil)
        switch i {
        case 0: // Apps
            for x in [CGFloat(0), 13.5] {
                for y in [CGFloat(0), 13.5] { solid(box(x, y, 10.5, 10.5, 2.95), white) }
            }
        case 1: // Clipboard
            solid(box(1.7, 0, 20.6, 21.5, 4.2), white)
            c.setBlendMode(.clear)
            solid(box(4.8, 16.7, 14.4, 9.2, 3.5), black)
            solid(box(6.2, 9.4, 11.6, 2.55, 1.25), black)
            solid(box(6.2, 4.6, 8.2, 2.55, 1.25), black)
            c.setBlendMode(.normal)
            solid(box(7, 18.8, 10, 5.2, 1.8), white)
        default: // Screen capture
            c.translateBy(x: 12, y: 12)
            let corner = CGMutablePath()
            corner.move(to: pt(-10, 4.7))
            corner.addLine(to: pt(-10, 7.4))
            corner.addQuadCurve(to: pt(-7.4, 10), control: pt(-10, 10))
            corner.addLine(to: pt(-4.7, 10))
            for _ in 0..<4 {
                solid(stroke(corner, 3.65), white)
                c.rotate(by: .pi / 2)
            }
            solid(CGPath(ellipseIn: CGRect(x: -3.85, y: -3.85, width: 7.7, height: 7.7), transform: nil), white)
        }
        c.endTransparencyLayer()
        c.restoreGState()
    }
}

func png(_ w: Int, _ h: Int, draw: (CGContext) -> Void) -> Data {
    let c = CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:0,
                      space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
    draw(c)
    return NSBitmapImageRep(cgImage:c.makeImage()!).representation(using:.png,properties:[:])!
}

let ids = Array("ABCDEF").map(String.init) + ["Tools"]
if options {
    let board = png(1200, 744) { c in
        c.setFillColor(ink(0xf2f3f5)); c.fill(CGRect(x:0,y:0,width:1200,height:744))
        for i in 0..<6 {
            c.saveGState()
            c.translateBy(x: CGFloat(25 + i%3 * 390),y:CGFloat(i<3 ? 382 : 22))
            c.setFillColor(ink(0xffffff))
            c.addPath(CGPath(roundedRect:CGRect(x:0,y:0,width:370,height:340),cornerWidth:28,cornerHeight:28,transform:nil))
            c.fillPath()
            func icon(_ x: CGFloat, _ y: CGFloat, _ size: CGFloat, mono: Bool = false) {
                c.saveGState(); c.translateBy(x:x,y:y); c.scaleBy(x:size/128,y:size/128)
                paint(c,i,mono:mono)
                c.restoreGState()
            }
            icon(62,83,246)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext:c,flipped:false)
            (ids[i] as NSString).draw(at: NSPoint(x:55,y:31),withAttributes:[.font:NSFont.systemFont(ofSize:28, weight:.medium),.foregroundColor:NSColor(srgbRed:0.15,green:0.16,blue:0.2,alpha:1)])
            NSGraphicsContext.restoreGraphicsState()
            icon(154,17,62)
            icon(269,30,36,mono:true)
            c.restoreGState()
        }
    }
    try board.write(to: folder.appendingPathComponent("KeenBar-options.png"))
}
for (i,id) in ids.enumerated() where options || id == "Tools" {
    func render(_ size: Int,_ mono: Bool = false) -> Data {
        png(size,size) { c in
            c.scaleBy(x:CGFloat(size)/128,y:CGFloat(size)/128)
            if id == "Tools" {
                drawTools(c, pixels: size, template: mono)
            } else {
                paint(c, i, mono: mono)
            }
        }
    }
    if options {
        try render(256).write(to: folder.appendingPathComponent(id + ".png"))
    } else if CommandLine.arguments.count > 3 {
        try render(256).write(to: URL(fileURLWithPath: CommandLine.arguments[3]))
    }
    let status = options ? folder.appendingPathComponent(id + "-status.png") : URL(fileURLWithPath: CommandLine.arguments[2])
    try render(72, true).write(to: status)
    // Let macOS select the correct ICNS encoding for small non-Retina
    // sizes. Raw PNG records in these slots can decode as garbled data.
    let target = options ? folder.appendingPathComponent(id + ".icns") : URL(fileURLWithPath: CommandLine.arguments[1])
    let set = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".iconset")
    try FileManager.default.createDirectory(at: set, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: set) }
    for size in [16, 32, 128, 256, 512] {
        let name = "icon_\(size)x\(size)"
        try render(size).write(to: set.appendingPathComponent(name + ".png"))
        try render(size * 2).write(to: set.appendingPathComponent(name + "@2x.png"))
    }
    let compiler = Process()
    compiler.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    compiler.arguments = ["--convert", "icns", "--output", target.path, set.path]
    try compiler.run()
    compiler.waitUntilExit()
    guard compiler.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
}
