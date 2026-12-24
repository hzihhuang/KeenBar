import Foundation

enum DeveloperTool: String, CaseIterable {
    case json, time, timestamp, base64, uuid, color, qr, diff, url, jwt, words, path

    init?(command: String) {
        guard command.hasPrefix("#tool.") else { return nil }
        self.init(rawValue: String(command.dropFirst(6)))
    }

    var title: String { L(titleKey) }

    var titleKey: String {
        switch self {
        case .json: return "JSON 工具"
        case .jwt: return "JWT 解析"
        case .words: return "文本转换"
        case .path: return "文件路径"
        case .time: return "当前时间戳"
        case .timestamp: return "时间戳转日期"
        case .base64: return "Base64 编解码"
        case .uuid: return "生成 UUID"
        case .color: return "颜色转换"
        case .qr: return "生成二维码"
        case .diff: return "文本对比"
        case .url: return "URL 编解码"
        }
    }

    var symbol: String {
        switch self {
        case .jwt: return "key.horizontal"
        case .words: return "textformat"
        case .path: return "folder"
        case .json: return "curlybraces"
        case .time: return "clock"
        case .timestamp: return "calendar"
        case .base64: return "character.textbox"
        case .uuid: return "number"
        case .color: return "paintpalette"
        case .qr: return "qrcode"
        case .diff: return "rectangle.split.2x1"
        case .url: return "link"
        }
    }

    var example: String {
        switch self {
        case .timestamp: return "1735689600"
        case .color: return "#FF5733"
        default: return rawValue
        }
    }

    var demo: String {
        switch self {
        case .jwt: return "jwt eyJhbGciOiJub25lIn0.eyJzdWIiOiJkZW1vIn0."
        case .words: return "words userProfileName"
        case .path: return "~/Downloads"
        case .json: return #"json {"a":1,"b":2}"#
        case .base64: return "base64 Hello"
        case .color: return "rgba(255, 87, 51, .5)"
        case .url: return "url hello%20world"
        case .qr: return "qr https://example.com"
        case .diff: return L("diff 旧标题 | 新标题")
        default: return example
        }
    }

    var instruction: String {
        switch self {
        case .words: return L("输入 words 加空格和内容，可统计字数、转拼音或转换变量名。")
        case .jwt: return L("仅在本机查看 JWT 的内容和过期时间，不验证签名。")
        case .path: return L("粘贴本地绝对路径或 ~/ 开头的路径，可打开或在访达中显示。")
        case .json: return L("直接粘贴 JSON 对象或数组，或输入 json 加空格和内容。")
        case .base64: return L("粘贴 Base64 自动解码。输入普通文本后按 ⌘B，或输入 base64 加空格和原文即可编码。")
        case .url: return L("粘贴含 % 转义的内容即可解码。输入 url 加空格和原文即可编码。")
        case .qr: return L("直接粘贴网页链接，或输入 qr 加空格和文字，回车复制二维码。")
        case .diff: return L("选择两条历史文本，或在左右两栏分别粘贴旧版和新版。")
        case .timestamp: return L("输入 10 位秒或 13 位毫秒时间戳，切换日期显示格式。")
        case .time: return L("输入 time 获取当前时间戳，可切换秒和毫秒。")
        case .uuid: return L("输入 uuid 生成标识符，回车复制。")
        case .color: return L("直接输入 HEX、RGB、RGBA、HSL 或 HSLA 色值。转换时保留透明度。")
        }
    }

    var acceptsText: Bool { [.json, .base64, .qr, .url, .jwt, .words, .path].contains(self) }

    var options: [String] {
        switch self {
        case .time: return [L("秒"), L("毫秒")]
        case .timestamp: return [L("本地时间"), "UTC", "ISO 8601"]
        case .json: return [L("格式化"), L("压缩"), L("转义"), L("去转义"), "TypeScript"]
        case .words: return [L("统计"), L("拼音"), L("驼峰"), L("下划线"), L("短横线")]
        case .base64, .url: return [L("编码"), L("解码")]
        case .uuid: return [L("小写"), L("大写")]
        case .color: return CSSColor.Format.allCases.map(\.rawValue)
        case .diff: return [L("历史记录"), L("手动输入")]
        default: return []
        }
    }

    struct Request: Equatable {
        let tool: DeveloperTool
        let argument: String
        var automatic = false
        var implicitWords = false
        init(words: String) {
            tool = .words
            argument = words
            automatic = true
            implicitWords = true
        }
        var decodedBase64: String?

        init?(_ input: String) {
            let value = input.drop(while: \.isWhitespace)
            guard !value.isEmpty else { return nil }
            let key = value.prefix(14).prefix(while: { !$0.isWhitespace })
            if key.utf8.count <= 13, let command = DeveloperTool(rawValue: key.lowercased()),
               command != .color, command != .timestamp {
                let suffix = value[key.endIndex...].dropFirst()
                let empty = suffix.allSatisfy(\.isWhitespace)
                guard empty || command.acceptsText || command == .diff else { return nil }
                tool = command
                argument = empty ? "" : String(suffix)
                return
            }

            guard value.utf8.count <= 1_048_576 else { return nil }
            let text = String(value).trimmingCharacters(in: .whitespacesAndNewlines)
            automatic = true
            if [10, 13].contains(text.utf8.count), text.utf8.allSatisfy({ (48...57).contains($0) }) {
                tool = .timestamp
                argument = text
            } else if CSSColor.recognizes(text) {
                tool = .color
                argument = text
            } else if (text.first == "{" && text.last == "}") || (text.first == "[" && text.last == "]") {
                tool = .json
                argument = text
            } else if TextTools.jwt(text) {
                tool = .jwt
                argument = text
            } else if TextTools.path(text) != nil, !text.hasPrefix("//"), text.count > 1 {
                tool = .path
                argument = text
            } else if text.hasPrefix("\"{") || text.hasPrefix("\"[") || text.hasPrefix("{\\\"") {
                tool = .json
                argument = text
            } else if DeveloperTool.percentDecoded(text) != nil {
                tool = .url
                argument = text
            } else if text.range(of: "https?://", options: [.regularExpression, .anchored, .caseInsensitive]) != nil,
                      !text.contains(where: \.isWhitespace), URL(string: text)?.host?.isEmpty == false {
                tool = .qr
                argument = text
            } else if let decoded = DeveloperTool.detectBase64(text) {
                tool = .base64
                argument = text
                decodedBase64 = decoded
            } else { return nil }
        }

        var usesClipboard: Bool { tool.acceptsText && argument.isEmpty }
    }

    static func percentDecoded(_ input: String) -> String? {
        guard input.contains("%"), let text = input.removingPercentEncoding, text != input else { return nil }
        return text
    }

    // Be conservative in ordinary app searches. Allow URL-safe and unpadded Base64, but only
    // identify canonical text payloads. Binary or ambiguous input can still use the explicit command.
    static func detectBase64(_ input: String) -> String? {
        guard input.utf8.count >= 4, input.utf8.count <= 1_048_576,
              input.utf8.contains(where: { (65...90).contains($0) || $0 == 61 || $0 == 43 || $0 == 47 || $0 == 95 || $0 == 45 }) else { return nil }
        var compact = [UInt8]()
        compact.reserveCapacity(input.utf8.count)
        for byte in input.utf8 {
            switch byte {
            case 9, 10, 13, 32: continue
            case 45: compact.append(43)
            case 95: compact.append(47)
            case 65...90, 97...122, 48...57, 43, 47, 61: compact.append(byte)
            default: return nil
            }
        }
        guard compact.count >= 4, compact.count % 4 != 1 else { return nil }
        if compact.last != 61 {
            while compact.count % 4 != 0 { compact.append(61) }
        }
        guard let data = Data(base64Encoded: Data(compact)), !data.isEmpty,
              data.base64EncodedData().elementsEqual(compact),
              let text = String(data: data, encoding: .utf8),
              text.unicodeScalars.allSatisfy({ scalar in
                  [9, 10, 13].contains(scalar.value) || !CharacterSet.controlCharacters.contains(scalar)
              }) else { return nil }
        return text
    }

    static func timestamp(_ date: Date, milliseconds: Bool) -> String {
        String(Int64(floor(date.timeIntervalSince1970 * (milliseconds ? 1000 : 1))))
    }

    static func dateString(_ date: Date, mode: Int, milliseconds: Bool) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = mode == 0 ? .current : TimeZone(secondsFromGMT: 0)
        let fraction = milliseconds ? ".SSS" : ""
        formatter.dateFormat = mode == 2 ? "yyyy-MM-dd'T'HH:mm:ss" + fraction + "'Z'" : "yyyy-MM-dd HH:mm:ss" + fraction
        return formatter.string(from: date)
    }

    func output(for input: String, mode: Int, previous: String? = nil) -> QuickResult {
        switch self {
        case .base64:
            if mode == 0 { return .text(Data(input.utf8).base64EncodedString()) }
            var encoded = input.filter { !$0.isWhitespace }
                .replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            if !encoded.contains("=") {
                encoded += String(repeating: "=", count: (4 - encoded.utf8.count % 4) % 4)
            }
            guard !encoded.isEmpty, let bytes = Data(base64Encoded: encoded),
                  let text = String(data: bytes, encoding: .utf8) else {
                return .problem(L("无法解码为 UTF-8 文本，请检查 Base64 内容。"))
            }
            return .text(text)
        case .uuid: return .text(mode == 0 ? input.lowercased() : input.uppercased())
        case .timestamp:
            guard let number = Int64(input) else { return .problem(L("时间戳格式不正确。")) }
            let milliseconds = input.count == 13
            let date = Date(timeIntervalSince1970: Double(number) / (milliseconds ? 1000 : 1))
            return .text(Self.dateString(date, mode: mode, milliseconds: milliseconds))
        case .time: return .text(Self.timestamp(Date(), milliseconds: mode == 1))
        case .color:
            guard let color = CSSColor(input) else {
                return .problem(L("请补全色值，例如 rgb(255, 87, 51) 或 hsla(12, 100%, 60%, 0.5)。\n透明度可填 0 到 1 的小数或百分比。"))
            }
            return .text(color.value(CSSColor.Format.allCases[mode]))
        case .jwt: return TextTools.transform(.jwt, input)
        case .words: return TextTools.transform(TextTools.words[mode], input)
        case .path:
            guard let url = TextTools.path(input), FileManager.default.fileExists(atPath: url.path) else {
                return .problem(L("未找到对应的本地文件或目录。"))
            }
            return .text(url.path)
        case .json, .qr, .diff, .url:
            let action: QuickOperation
            switch self {
            case .json: action = TextTools.json[mode]
            case .qr: action = .qr
            case .diff: action = .compare
            default: action = mode == 2 ? .parameters : mode == 0 ? .encode : .decode
            }
            let source = QuickSource(.init(text: input), allowPin: false, allowCompare: false)
            return source.transform(action, comparison: previous, quality: 100)
        }
    }
}
