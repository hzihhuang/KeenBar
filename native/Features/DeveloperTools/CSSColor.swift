import Foundation

/// Keep the original precision for conversion. Only HEX needs byte-sized channels.
struct CSSColor {
    enum Format: String, CaseIterable { case hex = "HEX", rgb = "RGB", hsl = "HSL" }

    let source: Format
    let red: Double
    let green: Double
    let blue: Double
    let alpha: Double?

    var labels: [String] {
        alpha == nil ? Format.allCases.map(\.rawValue) : ["HEX8", "RGBA", "HSLA"]
    }

    private init(rgb: CSSColor, alpha: Double) {
        source = rgb.source
        (red, green, blue) = (rgb.red, rgb.green, rgb.blue)
        self.alpha = alpha
    }

    func withAlpha(_ value: Double) -> CSSColor { CSSColor(rgb: self, alpha: value) }

    private static func function(_ text: String) -> Format? {
        guard let paren = text.firstIndex(of: "(") else { return nil }
        switch text[..<paren].trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "rgb", "rgba": return .rgb
        case "hsl", "hsla": return .hsl
        default: return nil
        }
    }

    // Keep the color tool open while the user is typing the remaining channels.
    static func recognizes(_ text: String) -> Bool {
        guard text.utf8.count <= 256 else { return false }
        if text.first == "#" {
            return [4, 5, 7, 9].contains(text.utf8.count) && text.dropFirst().allSatisfy { $0.isASCII && $0.isHexDigit }
        }
        return function(text) != nil
    }

    init?(_ text: String) {
        if text.first == "#" {
            guard Self.recognizes(text) else { return nil }
            let digits = text.dropFirst()
            let hex = digits.count <= 4 ? digits.map { "\($0)\($0)" }.joined() : String(digits)
            guard let value = UInt32(hex, radix: 16) else { return nil }
            let rgb = hex.count == 8 ? value >> 8 : value
            source = .hex
            red = Double(rgb >> 16) / 255
            green = Double((rgb >> 8) & 255) / 255
            blue = Double(rgb & 255) / 255
            alpha = hex.count == 8 ? Double(value & 255) / 255 : nil
            return
        }

        guard let format = Self.function(text), let open = text.firstIndex(of: "("), text.last == ")" else { return nil }
        let body = text[open...].dropFirst().dropLast()
        let channels: [String]
        if body.contains(",") {
            channels = body.split(separator: ",", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        } else {
            let parts = body.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
            let values = parts[0].split(whereSeparator: \.isWhitespace).map(String.init)
            guard values.count == 3 else { return nil }
            channels = values + parts.dropFirst().map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        guard channels.count == 3 || channels.count == 4 else { return nil }
        if channels.count == 4 {
            guard let opacity = Self.channel(channels[3], scale: 1) else { return nil }
            alpha = opacity
        } else {
            alpha = nil
        }
        source = format
        if format == .rgb {
            guard let r = Self.channel(channels[0], scale: 255),
                  let g = Self.channel(channels[1], scale: 255),
                  let b = Self.channel(channels[2], scale: 255) else { return nil }
            (red, green, blue) = (r, g, b)
        } else {
            guard let hue = Self.degrees(channels[0]),
                  let saturation = Self.channel(channels[1], scale: 100),
                  let lightness = Self.channel(channels[2], scale: 100) else { return nil }
            let amplitude = saturation * min(lightness, 1 - lightness)
            func component(_ offset: Double) -> Double {
                let k = (offset + hue / 30).truncatingRemainder(dividingBy: 12)
                return lightness - amplitude * max(-1, min(k - 3, 9 - k, 1))
            }
            (red, green, blue) = (component(0), component(8), component(4))
        }
    }

    private static func channel(_ text: String, scale: Double) -> Double? {
        let percent = text.last == "%"
        let maximum = percent ? 100 : scale
        guard let number = Double(percent ? String(text.dropLast()) : text),
              (0...maximum).contains(number) else { return nil }
        return number / maximum
    }

    private static func degrees(_ token: String) -> Double? {
        let text = token.lowercased()
        let unit = text.reversed().prefix(while: \.isLetter)
        let turn: Double
        switch String(unit.reversed()) {
        case "", "deg": turn = 360
        case "turn": turn = 1
        case "rad": turn = 2 * .pi
        case "grad": turn = 400
        default: return nil
        }
        guard let value = Double(text.dropLast(unit.count)), value.isFinite else { return nil }
        let wrapped = value.truncatingRemainder(dividingBy: turn)
        return (wrapped < 0 ? wrapped + turn : wrapped) / turn * 360
    }

    static func hsl(red: Double, green: Double, blue: Double) -> (h: Double, s: Double, l: Double) {
        let hi = max(red, green, blue), lo = min(red, green, blue), delta = hi - lo
        let lightness = (hi + lo) / 2
        guard delta > 0, lightness > 0, lightness < 1 else { return (0, 0, lightness * 100) }
        let hue: Double
        if hi == red { hue = (green - blue) / delta }
        else if hi == green { hue = 2 + (blue - red) / delta }
        else { hue = 4 + (red - green) / delta }
        let saturation = delta / (2 * min(lightness, 1 - lightness))
        return ((hue < 0 ? hue + 6 : hue) * 60, min(1, saturation) * 100, lightness * 100)
    }

    func value(_ format: Format) -> String {
        func decimal(_ value: Double) -> String {
            let rounded = (value * 100_000).rounded() / 100_000
            return rounded == rounded.rounded() ? String(Int(rounded)) : String(rounded)
        }
        let suffix = alpha.map { ", " + decimal($0) } ?? ""
        switch format {
        case .hex:
            func hex(_ value: Double) -> String { String(format: "%02X", Int((value * 255).rounded())) }
            return "#" + hex(red) + hex(green) + hex(blue) + (alpha.map(hex) ?? "")
        case .rgb:
            let name = alpha == nil ? "rgb" : "rgba"
            let values = [red, green, blue].map { decimal($0 * 255) }.joined(separator: ", ")
            return "\(name)(\(values)\(suffix))"
        case .hsl:
            let name = alpha == nil ? "hsl" : "hsla"
            let (h, s, l) = Self.hsl(red: red, green: green, blue: blue)
            return "\(name)(\(decimal(h)), \(decimal(s))%, \(decimal(l))%\(suffix))"
        }
    }
}
