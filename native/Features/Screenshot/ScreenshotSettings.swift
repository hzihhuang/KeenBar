import AppKit
import ApplicationServices
import CoreImage
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

enum ScreenshotFilename {
    static var defaultPattern: String { L("截图 {date} {time}") }
    static let pasteboardType = NSPasteboard.PasteboardType("local.study.qilan.screenshot-filename")

    static func pattern(_ input: String) -> String? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let literal = ["{date}", "{time}", "{width}", "{height}"].reduce(value) {
            $0.replacingOccurrences(of: $1, with: "")
        }
        guard !value.isEmpty, value.count <= 120, value != ".", value != "..",
              literal.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:{}").union(.controlCharacters)) == nil
        else { return nil }
        return value
    }

    static func baseName(_ value: String, image: CGImage, at date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        let day = formatter.string(from: date)
        formatter.dateFormat = "HH.mm.ss"
        let time = formatter.string(from: date)
        var result = value
            .replacingOccurrences(of: "{date}", with: day)
            .replacingOccurrences(of: "{time}", with: time)
            .replacingOccurrences(of: "{width}", with: String(image.width))
            .replacingOccurrences(of: "{height}", with: String(image.height))
        while ["png", "jpg", "jpeg"].contains((result as NSString).pathExtension.lowercased()) {
            result = (result as NSString).deletingPathExtension
        }
        result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.isEmpty || result == "." || result == ".." { return L("截图 ") + day + " " + time }
        while result.utf8.count > 230 { result.removeLast() }
        return result
    }
}

struct ScreenshotSaveSettings {
    enum Format: String {
        case png, jpeg

        var type: UTType { self == .png ? .png : .jpeg }
    }

    private static let key = "screenshotSaveSettings"
    private static let defaultDirectory = "~/Downloads"
    let directory: String
    let format: Format
    let quality: Int

    var expandedDirectory: String { (directory as NSString).expandingTildeInPath }
    var json: [String: Any] { ["directory": directory, "format": format.rawValue, "quality": quality] }

    init(defaults: SettingsStore) {
        if let values = defaults.dictionary(forKey: Self.key), let settings = Self(values: values) {
            self = settings
        } else {
            directory = Self.defaultDirectory
            format = .png
            quality = 80
        }
    }

    init?(values: [String: Any]) {
        guard let directory = values["directory"] as? String,
              let rawFormat = values["format"] as? String, let format = Format(rawValue: rawFormat),
              let quality = values["quality"] as? Int, (1...100).contains(quality) else { return nil }
        guard directory.hasPrefix("/") || directory == "~" || directory.hasPrefix("~/"),
              directory.utf8.count <= 4096, !directory.contains("\0") else { return nil }
        self.directory = directory
        self.format = format
        self.quality = quality
    }

    func save(to defaults: SettingsStore) { defaults.set(json, forKey: Self.key) }
}
