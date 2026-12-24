import AppKit

struct FinderTerminal: Codable {
    let bundleID: String
    let title: String
    let path: String?

    static let system = FinderTerminal(bundleID: "com.apple.Terminal", title: "终端", path: nil)

}

extension FinderTerminal {
    var displayTitle: String { bundleID == Self.system.bundleID ? L("终端") : title }

    var applicationURL: URL? {
        if let path {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            if Bundle(url: url)?.bundleIdentifier == bundleID { return url }
        }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
    }
}

struct FinderTemplate: Codable {
    let id: String
    let fileExtension: String

    var title: String { fileExtension.isEmpty ? L("无扩展名") : "." + fileExtension }
    var initialFilename: String { fileExtension.isEmpty ? "index" : "index." + fileExtension }

    static let defaults = ["ts", "tsx", "vue", "css", "md"].map {
        FinderTemplate(id: $0, fileExtension: $0)
    }

}

struct FinderOptions: Codable {
    var language: AppLanguage?
    var enabled = true
    var create = true
    var openTerminal = true
    var copyPath = true
    var terminal = FinderTerminal.system
    var menuOrder: [FinderOperation]?
    var templates = FinderTemplate.defaults
}

enum FinderOperation: String, Codable, CaseIterable {
    case create, terminal, copy

    static func ordered(_ saved: [Self]?) -> [Self] {
        var seen = Set<Self>()
        return ((saved ?? []) + allCases).filter { seen.insert($0).inserted }
    }
}

struct FinderRequest: Codable {
    let operation: FinderOperation
    let paths: [String]
    let template: String?
}

enum FinderFiles {
    // Finder extensions have a container home. The explicit file entitlements refer to the account home.
    static let home: URL = {
        var record = passwd()
        var result: UnsafeMutablePointer<passwd>?
        var buffer = [CChar](repeating: 0, count: max(16384, sysconf(_SC_GETPW_R_SIZE_MAX)))
        let path = buffer.withUnsafeMutableBufferPointer { bytes -> String? in
            guard getpwuid_r(getuid(), &record, bytes.baseAddress!, bytes.count, &result) == 0,
                  result != nil, let directory = record.pw_dir else { return nil }
            return String(cString: directory)
        }
        return URL(fileURLWithPath: path ?? NSHomeDirectory(), isDirectory: true)
    }()
    static let directory = home.appendingPathComponent("Library/Application Support/local.study.qilan/FinderTools", isDirectory: true)
    static let config = directory.appendingPathComponent("menu.json")
    static let inbox = directory.appendingPathComponent("Inbox", isDirectory: true)
    static let change = Notification.Name("local.study.qilan.findertools.updated")

}
