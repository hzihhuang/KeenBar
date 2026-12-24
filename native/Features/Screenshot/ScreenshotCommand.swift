import Foundation

enum ScreenshotCommand: String, CaseIterable {
    case capture = "#screenshot"
    case pin = "#pinImage"
    case color = "#pickColor"
    case previous = "#previousImage"
    case next = "#nextImage"

    var title: String {
        switch self {
        case .capture: return L("区域截图")
        case .pin: return L("贴出剪贴板图片")
        case .color: return L("屏幕吸色")
        case .previous: return L("上一张")
        case .next: return L("下一张")
        }
    }

    var defaultKey: String {
        switch self {
        case .capture: return "KeyS"
        case .pin: return "KeyP"
        case .color: return "KeyC"
        case .previous: return "Comma"
        case .next: return "Period"
        }
    }

    var historyStep: Int? {
        switch self {
        case .previous: return -1
        case .next: return 1
        default: return nil
        }
    }
}
