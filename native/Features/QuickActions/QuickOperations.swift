import AppKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

enum QuickOperation: String, Identifiable, CaseIterable {
    case parameters = "解析 URL 参数"
    case compactJSON = "压缩 JSON"
    case escapeJSON = "转义 JSON"
    case unescapeJSON = "去转义 JSON"
    case typescript = "生成 TypeScript 类型"
    case jwt = "解析 JWT"
    case statistics = "字数统计"
    case pinyin = "转拼音"
    case camel = "小驼峰 camelCase"
    case snake = "下划线 snake_case"
    case kebab = "短横线 kebab-case"
    case baseEncode = "Base64 编码"
    case baseDecode = "Base64 解码"
    case star = "添加收藏"
    case unstar = "取消收藏"
    case remove = "删除记录"
    case edit = "重新编辑"
    case plain = "纯文本"
    case formatJSON = "格式化 JSON"
    case trimSpaces = "移除所有空白"
    case joinLines = "合并为一行"
    case upper = "转为大写"
    case lower = "转为小写"
    case compare = "对比历史文本"
    case encode = "URL 编码"
    case decode = "URL 解码"
    case open = "浏览器打开"
    case clean = "清理跟踪参数"
    case domain = "提取域名"
    case qr = "生成二维码"
    case image = "复制图片"
    case ocr = "提取文字"
    case pin = "钉在屏幕上"
    case save = "另存为 PNG"
    case compress = "压缩为 JPEG"
    case paths = "完整路径"
    case names = "文件名"
    case reveal = "在访达中显示"

    var id: Self { self }
    var title: String { L(rawValue) }
    var allowsPaste: Bool { ![.star, .unstar, .remove, .edit, .reveal, .open].contains(self) }
    private static let search: [QuickOperation: SearchIndex] = {
        let aliases: [QuickOperation: [String]] = [
            .plain: ["plain", "text"], .formatJSON: ["format"], .trimSpaces: ["trim", "去空格"],
            .joinLines: ["join", "去换行"], .upper: ["uppercase"], .lower: ["lowercase"],
            .compare: ["diff", "compare"], .encode: ["encode"], .decode: ["decode"],
            .open: ["open"], .clean: ["clean"], .domain: ["domain"], .qr: ["qr"],
            .image: ["copy"], .ocr: ["ocr", "识别文字"], .pin: ["pin", "贴图"],
            .save: ["save", "保存"], .compress: ["compress", "jpg"], .paths: ["path"],
            .names: ["name"], .reveal: ["finder"],
        ]
        return Dictionary(uniqueKeysWithValues: allCases.map {
            ($0, SearchIndex([$0.rawValue, AppLanguage.english.text($0.rawValue)], aliases: aliases[$0] ?? []))
        })
    }()

    func score(_ query: SearchIndex.Query) -> Int? { Self.search[self]?.score(query) }

    var icon: String {
        switch self {
        case .parameters: return "list.bullet.indent"
        case .compactJSON, .escapeJSON, .unescapeJSON, .typescript: return "curlybraces"
        case .statistics: return "number"
        case .pinyin, .camel, .snake, .kebab: return "textformat"
        case .baseEncode, .baseDecode, .jwt: return "character.textbox"
        case .star: return "star"
        case .unstar: return "star.slash"
        case .remove: return "trash"
        case .edit: return "pencil.and.outline"
        case .plain: return "text.alignleft"
        case .formatJSON: return "curlybraces"
        case .trimSpaces: return "scissors"
        case .joinLines: return "arrow.turn.down.right"
        case .upper, .lower: return "textformat.size"
        case .compare: return "rectangle.split.2x1"
        case .encode: return "chevron.left.forwardslash.chevron.right"
        case .decode: return "arrow.uturn.left"
        case .open: return "safari"
        case .clean: return "link"
        case .domain: return "globe"
        case .qr: return "qrcode"
        case .image: return "photo"
        case .ocr: return "text.viewfinder"
        case .pin: return "pin"
        case .save: return "square.and.arrow.down"
        case .compress: return "arrow.down.right.and.arrow.up.left"
        case .paths: return "point.topleft.down.to.point.bottomright.curvepath"
        case .names: return "doc.text"
        case .reveal: return "folder"
        }
    }

    var primaryTitle: String {
        switch self {
        case .star, .unstar, .remove, .edit: return title
        case .open: return L("打开链接")
        case .reveal: return L("在访达中显示")
        case .save, .compress: return L("保存图片")
        case .pin: return L("贴图")
        case .image, .qr: return L("复制图片")
        default: return L("复制结果")
        }
    }
}

struct QuickImage {
    let pixels: CGImage
    let bytes: Data
    var jpeg = false
    var sourceSize: Int?
    var sourceType: String?
    var dragProvider: NSItemProvider {
        let item = NSItemProvider()
        item.suggestedName = jpeg ? "Image.jpg" : "Image.png"
        item.registerDataRepresentation(forTypeIdentifier: (jpeg ? UTType.jpeg : UTType.png).identifier, visibility: .all) { done in
            done(bytes, nil)
            return nil
        }
        return item
    }

    private static func loadPixels(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 48_000_000 / height else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height),
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    }

    static func load(_ content: ClipboardHistory.ActionContent) -> QuickImage? {
        var data = content.media
        if let file = content.files.first, file.isFileURL,
           let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
           info.isRegularFile == true, let size = info.fileSize, size <= 64 * 1024 * 1024 {
            data = try? Data(contentsOf: file, options: .mappedIfSafe)
        }
        guard let data, let pixels = loadPixels(data),
              let png = encodeScreenshot(pixels, type: .png) else { return nil }
        let type = CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceGetType($0) }
        let ext = type.flatMap { UTType($0 as String)?.preferredFilenameExtension }
        return QuickImage(pixels: pixels, bytes: png, sourceSize: data.count, sourceType: ext?.uppercased())
    }

    func compressed(quality: Int) -> QuickImage? {
        guard let context = CGContext(data: nil, width: pixels.width, height: pixels.height, bitsPerComponent: 8,
                                     bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let area = CGRect(x: 0, y: 0, width: pixels.width, height: pixels.height)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(area)
        context.draw(pixels, in: area)
        guard let flat = context.makeImage(),
              let data = encodeScreenshot(flat, type: .jpeg, quality: Double(quality) / 100),
              let preview = Self.loadPixels(data) else { return nil }
        return .init(pixels: preview, bytes: data, jpeg: true)
    }

    static func qrCode(_ text: String) -> QuickImage? {
        guard text.utf8.count <= 2300, let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let area = output.extent.insetBy(dx: -4, dy: -4)
        let background = CIImage(color: .white).cropped(to: area)
        let code = output.composited(over: background).transformed(by: .init(scaleX: 10, y: 10))
        guard let pixels = CIContext().createCGImage(code, from: code.extent),
              let png = encodeScreenshot(pixels, type: .png) else { return nil }
        return .init(pixels: pixels, bytes: png)
    }
}

enum QuickResult {
    case text(String)
    case picture(QuickImage)
    case problem(String)
    var usable: Bool {
        switch self {
        case .problem: return false
        case .text(let value): return !value.isEmpty
        case .picture: return true
        }
    }
    var payload: (Data, NSPasteboard.PasteboardType)? {
        switch self {
        case .text(let text): return (Data(text.utf8), .string)
        case .picture(let image): return (image.bytes, image.jpeg ? .init(UTType.jpeg.identifier) : .png)
        case .problem: return nil
        }
    }
}

struct QuickSource {
    let content: ClipboardHistory.ActionContent
    var text: String { content.text }
    let image: QuickImage?
    let link: URL?
    let actions: [QuickOperation]
    let title: String
    let symbol: String
    let detail: String

    init(_ content: ClipboardHistory.ActionContent, allowPin: Bool, allowCompare: Bool,
         prepared: QuickImage? = nil, editable: Bool = false, saved: Bool? = nil) {
        self.content = content
        let input = content.text.trimmingCharacters(in: .whitespacesAndNewlines)
        var link: URL?
        if input.utf8.count <= 8192, !input.contains(where: \.isWhitespace),
           let url = URL(string: input), let scheme = url.scheme?.lowercased(),
           ["https", "http"].contains(scheme), url.host?.isEmpty == false { link = url }
        self.link = link
        image = prepared ?? (content.isImage ? QuickImage.load(content) : nil)
        var list: [QuickOperation] = []
        if let image {
            title = L("图片")
            symbol = "photo"
            detail = "\(image.pixels.width) × \(image.pixels.height)"
            list += [.image, .ocr]
            if editable { list.append(.edit) }
            if allowPin { list.append(.pin) }
            list += [.save, .compress]
        } else if !content.files.isEmpty {
            title = L("文件")
            symbol = "folder"
            detail = L("%ld 个项目", content.files.count)
        } else if content.isImage {
            title = L("图片")
            symbol = "photo"
            detail = L("无法解码")
        } else if let link {
            title = L("链接")
            symbol = "link"
            detail = link.host ?? ""
            list = [.plain, .parameters, .open, .clean, .domain, .qr, .encode, .decode]
        } else {
            title = L("文本")
            symbol = "text.alignleft"
            detail = L("%@ 字符", content.text.count.formatted())
            list = [.plain, .joinLines, .trimSpaces, .upper, .lower, .encode, .decode, .qr]
            var recommended = [QuickOperation]()
            if input.first == "{" || input.first == "[" { recommended = [.formatJSON, .typescript, .compactJSON] }
            else if TextTools.jwt(input) { recommended = [.jwt] }
            else if input.hasPrefix("\"") || input.contains("\\\"") { recommended = [.unescapeJSON] }
            else if DeveloperTool.percentDecoded(input) != nil { recommended = [.decode] }
            else if DeveloperTool.detectBase64(input) != nil { recommended = [.baseDecode] }
            else if TextTools.chinese(input) { recommended = [.statistics, .pinyin] }
            else if TextTools.variable(input) { recommended = [.camel, .snake, .kebab] }
            list += TextTools.json + TextTools.words + [.baseEncode, .baseDecode, .jwt]
            list.removeAll { recommended.contains($0) }
            list.insert(contentsOf: recommended, at: 1)
        }
        if !content.files.isEmpty { list += [.paths, .names, .reveal] }
        else if image == nil && allowCompare { list.append(.compare) }
        if let saved {
            list.insert(saved ? .unstar : .star, at: min(1, list.count))
            list.append(.remove)
        }
        actions = list
    }

    func transform(_ operation: QuickOperation, comparison: String?, quality: Int) -> QuickResult {
        switch operation {
        case .parameters, .compactJSON, .escapeJSON, .unescapeJSON, .typescript, .jwt, .statistics, .pinyin,
             .camel, .snake, .kebab, .baseEncode, .baseDecode: return TextTools.transform(operation, text)
        case .star, .unstar, .remove:
            if let image { return .picture(image) }
            return .text(text.isEmpty ? (content.files.first?.path ?? title) : text)
        case .plain, .open: return .text(text)
        case .upper: return .text(text.uppercased())
        case .lower: return .text(text.lowercased())
        case .joinLines:
            return .text(text.split(whereSeparator: \.isNewline).map {
                $0.trimmingCharacters(in: .whitespaces)
            }.filter { !$0.isEmpty }.joined(separator: " "))
        case .trimSpaces: return .text(text.filter { !$0.isWhitespace })
        case .encode:
            let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
            return .text(text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text)
        case .decode:
            guard let decoded = text.removingPercentEncoding else { return .problem(L("无法解码，请检查百分号后的字符。")) }
            return .text(decoded)
        case .formatJSON:
            guard let value = Self.prettyJSON(text) else { return .problem(L("无法解析 JSON，请检查引号、逗号和括号。")) }
            return .text(value)
        case .clean:
            guard let link, var parts = URLComponents(url: link, resolvingAgainstBaseURL: false) else {
                return .problem(L("无法解析链接。"))
            }
            let trackers: Set<String> = ["gclid", "fbclid", "dclid", "msclkid", "mc_cid", "mc_eid", "igshid", "ttclid"]
            if let raw = parts.percentEncodedQuery {
                let kept = raw.split(separator: "&", omittingEmptySubsequences: false).filter {
                    let key = String($0.prefix { $0 != "=" })
                    let name = (key.removingPercentEncoding ?? key).lowercased()
                    return !name.hasPrefix("utm_") && !trackers.contains(name)
                }
                parts.percentEncodedQuery = kept.isEmpty ? nil : kept.joined(separator: "&")
            }
            return .text(parts.string ?? text)
        case .domain: return .text(link?.host ?? "")
        case .qr:
            guard let qr = QuickImage.qrCode(text) else { return .problem(L("内容过长，无法生成二维码。")) }
            return .picture(qr)
        case .paths, .reveal: return .text(content.files.map(\.path).joined(separator: "\n"))
        case .names: return .text(content.files.map(\.lastPathComponent).joined(separator: "\n"))
        case .compare:
            guard let comparison else { return .problem(L("请从剪贴板历史中选择另一条文本。")) }
            return Self.diff(from: comparison, to: text)
        case .ocr:
            guard let image, let blocks = try? RecognizedTextBlock.recognize(in: image.pixels) else {
                return .problem(L("未能读取图片文字。"))
            }
            if blocks.isEmpty { return .problem(L("图片中没有识别到文字。")) }
            return .text(blocks.map(\.text).joined(separator: "\n"))
        case .compress:
            guard let output = image?.compressed(quality: quality) else { return .problem(L("无法压缩这张图片。")) }
            return .picture(output)
        case .pin, .image, .save, .edit:
            guard let image else { return .problem(L("无法读取图片。")) }
            return .picture(image)
        }
    }

    // Preserve key order, number precision, duplicate keys and escape sequences exactly as entered.
    private static func prettyJSON(_ text: String) -> String? {
        guard (try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed)) != nil else { return nil }
        var result = "", quoted = false, escaped = false, depth = 0
        var previous: Character?
        func newline() { result += "\n" + String(repeating: "  ", count: depth) }
        for ch in text {
            if quoted {
                result.append(ch)
                if escaped { escaped = false }
                else if ch == "\\" { escaped = true }
                else if ch == "\"" { quoted = false }
                continue
            }
            if ch.isWhitespace { continue }
            let close = ch == "}" || ch == "]"
            let afterOpen = previous == "{" || previous == "["
            if close { depth -= 1 }
            guard (0...128).contains(depth), result.utf8.count < 4_194_304 else { return nil }
            if close ? !afterOpen : afterOpen || previous == "," { newline() }
            result.append(ch)
            if ch == ":" { result.append(" ") }
            if ch == "[" || ch == "{" { depth += 1 }
            if ch == "\"" { quoted = true }
            previous = ch
        }
        return result
    }

    private static func diff(from old: String, to new: String) -> QuickResult {
        guard old != new else { return .problem(L("两条文本完全相同。")) }
        let first = old.components(separatedBy: "\n")
        let second = new.components(separatedBy: "\n")
        guard first.count + second.count <= 1800 else { return .problem(L("对比文本过长，请选择较短的片段。")) }
        let changes = second.difference(from: first)
        var removed = Set<Int>(), added = Set<Int>()
        for change in changes {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): added.insert(offset)
            }
        }
        var output: [String] = []
        var a = 0, b = 0
        while a < first.count || b < second.count {
            if removed.contains(a) { output.append("- " + first[a]); a += 1 }
            else if added.contains(b) { output.append("+ " + second[b]); b += 1 }
            else { output.append("  " + first[a]); a += 1; b += 1 }
        }
        return .text(output.joined(separator: "\n"))
    }
}
