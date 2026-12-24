import Foundation
import os

/// Each process uses the language selected in KeenBar, independent of the system locale.
/// Background workers also produce user-facing messages, so they read a synchronized snapshot.
enum AppLanguage: String, Codable {
    case chinese = "zh-Hans"
    case english = "en"

    private static let selection = OSAllocatedUnfairLock(initialState: AppLanguage.chinese)
    static var current: Self {
        get { selection.withLock { $0 } }
        set { selection.withLock { $0 = newValue } }
    }

    var locale: Locale { Locale(identifier: rawValue) }

    func text(_ key: String) -> String {
        guard self == .english else { return key }
        return Bundle.main.localizedString(forKey: key, value: key, table: "English")
    }
}

/// Only pass app-owned labels or format strings as keys. User content goes in arguments.
func L(_ key: String, _ arguments: CVarArg...) -> String {
    let text = AppLanguage.current.text(key)
    return arguments.isEmpty ? text : String(format: text, arguments: arguments)
}
