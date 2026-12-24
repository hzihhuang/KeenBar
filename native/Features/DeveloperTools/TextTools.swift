import Foundation
import CoreFoundation

enum TextTools {
    static let json: [QuickOperation] = [.formatJSON, .compactJSON, .escapeJSON, .unescapeJSON, .typescript]
    static let words: [QuickOperation] = [.statistics, .pinyin, .camel, .snake, .kebab]

    static func variable(_ text: String) -> Bool {
        text.utf8.count <= 256 && text.wholeMatch(of: #/^[a-zA-Z][a-zA-Z0-9]*(?:[_-][a-zA-Z0-9]+)*$/#) != nil
    }

    static func chinese(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x3400...0x9fff).contains($0.value) }
    }

    static func jwt(_ text: String) -> Bool {
        text.utf8.count < 65536 && text.hasPrefix("eyJ") &&
            text.wholeMatch(of: #/^[\w-]+\.[\w-]+\.[\w-]*$/#) != nil
    }

    static func path(_ text: String) -> URL? {
        guard text.utf8.count < 4096, !text.contains("\n"), !text.contains("\0") else { return nil }
        if text.hasPrefix("file:///") { return URL(string: text) }
        guard text.hasPrefix("/") || text.hasPrefix("~/") else { return nil }
        return URL(fileURLWithPath: (text as NSString).expandingTildeInPath)
    }

    static func unescape(_ text: String) -> String? {
        let source = text.hasPrefix("\"") ? text : "\"" + text + "\""
        return try? JSONDecoder().decode(String.self, from: Data(source.utf8))
    }

    private static func quote(_ text: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return (try? String(decoding: encoder.encode(text), as: UTF8.self)) ?? "\"\""
    }

    private static func type(_ value: Any, depth: Int = 0) -> String {
        guard depth < 20 else { return "unknown" }
        if value is NSNull { return "null" }
        if let n = value as? NSNumber { return CFGetTypeID(n) == CFBooleanGetTypeID() ? "boolean" : "number" }
        if let array = value as? [Any] {
            let types = Set(array.map { type($0, depth: depth + 1) })
            return "Array<" + (types.isEmpty ? "unknown" : types.sorted().joined(separator: " | ")) + ">"
        }
        if let object = value as? [String: Any] {
            let pad = String(repeating: "  ", count: depth)
            let fields = object.keys.sorted().map { key -> String in
                let name = key.wholeMatch(of: #/^[a-zA-Z_$][a-zA-Z0-9_$]*$/#) != nil ? key : quote(key)
                return pad + "  " + name + ": " + type(object[key]!, depth: depth + 1) + ";"
            }
            return "{\n" + fields.joined(separator: "\n") + "\n" + pad + "}"
        }
        return "string"
    }

    private static func tokenDetails(_ text: String) -> QuickResult {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        func object(_ part: Substring) -> [String: Any]? {
            var encoded = part.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            encoded += String(repeating: "=", count: (4 - encoded.count % 4) % 4)
            guard let data = Data(base64Encoded: encoded) else { return nil }
            return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        }
        guard parts.count == 3, let header = object(parts[0]), let payload = object(parts[1]) else {
            return .problem(L("无法读取 JWT 的 Header 或 Payload。"))
        }
        func pretty(_ value: [String: Any]) -> String {
            let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            return data.map { String(decoding: $0, as: UTF8.self) } ?? ""
        }
        var expires = L("未指定过期时间")
        if let seconds = payload["exp"] as? Double, seconds.isFinite, abs(seconds) < 253402300800 {
            let date = Date(timeIntervalSince1970: seconds)
            expires = (date <= Date() ? L("已过期  ") : L("到期时间  ")) + date.formatted(.dateTime.locale(AppLanguage.current.locale).year().month().day().hour().minute().second())
        }
        return .text(L("本地解析 · 未验证签名") + "\n\(expires)\n\nHeader\n\(pretty(header))\n\nPayload\n\(pretty(payload))")
    }

    static func transform(_ operation: QuickOperation, _ input: String) -> QuickResult {
        guard input.utf8.count <= 1_048_576 else { return .problem(L("文本超过 1 MB。")) }
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        switch operation {
        case .parameters:
            guard let parts = URLComponents(string: text) else { return .problem(L("无法解析网址。")) }
            let params = (parts.queryItems ?? []).map { $0.name + " = " + ($0.value ?? "") }
            return .text("\(L("主机"))    \(parts.host ?? "")\n\(L("路径"))    \(parts.path)\n" +
                         (parts.fragment.map { L("片段") + "    " + $0 + "\n" } ?? "") +
                         "\n" + L("查询参数（%ld）", params.count) + "\n" + params.joined(separator: "\n"))
        case .jwt: return tokenDetails(text)
        case .escapeJSON: return .text(quote(input))
        case .unescapeJSON:
            guard let value = unescape(text) else { return .problem(L("请粘贴转义后的 JSON 字符串。")) }
            return .text(value)
        case .compactJSON, .typescript:
            guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed) else {
                return .problem(L("请输入有效的 JSON。"))
            }
            if operation == .typescript { return .text("type Root = " + type(object) + ";") }
            var output = "", quoted = false, escaped = false
            for ch in text {
                if quoted || !ch.isWhitespace { output.append(ch) }
                if escaped { escaped = false }
                else if ch == "\\" && quoted { escaped = true }
                else if ch == "\"" { quoted.toggle() }
            }
            return .text(output)
        case .statistics:
            let han = input.unicodeScalars.filter { (0x3400...0x9fff).contains($0.value) }.count
            let lines = input.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count
            return .text([
                "\(L("字符数"))    \(input.count)",
                "\(L("不含空白"))    \(input.filter { !$0.isWhitespace }.count)",
                "\(L("汉字"))    \(han)",
                "\(L("行数"))    \(lines)",
                "UTF-8    \(input.utf8.count) \(L("字节"))"
            ].joined(separator: "\n"))
        case .pinyin:
            return .text((text.applyingTransform(.mandarinToLatin, reverse: false) ?? text)
                .folding(options: .diacriticInsensitive, locale: Locale(identifier: "zh_CN")).lowercased())
        case .camel, .snake, .kebab:
            let tokens = text.replacingOccurrences(of: "([A-Z])([A-Z][a-z])", with: "$1 $2", options: .regularExpression)
                .replacingOccurrences(of: "([a-z0-9])([A-Z])", with: "$1 $2", options: .regularExpression)
                .lowercased().split { !$0.isLetter && !$0.isNumber }
            guard let first = tokens.first else { return .problem(L("请输入变量名。")) }
            if operation == .camel { return .text(String(first) + tokens.dropFirst().map { $0.capitalized }.joined()) }
            return .text(tokens.joined(separator: operation == .snake ? "_" : "-"))
        case .baseEncode, .baseDecode: return DeveloperTool.base64.output(for: input, mode: operation == .baseEncode ? 0 : 1)
        default: return .problem(L("无法转换这段内容。"))
        }
    }
}
