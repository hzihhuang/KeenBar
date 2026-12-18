import AppKit

struct InstalledApp: Equatable {
    let id: String
    let title: String
    let filename: String
    let url: URL
    let search: SearchIndex

    init(id: String, title: String, filename: String, url: URL) {
        self.id = id
        self.title = title
        self.filename = filename
        self.url = url
        self.search = SearchIndex(title == filename ? [title] : [title, filename])
    }
}

func discoverApps(roots: [URL]? = nil) -> [InstalledApp] {
    let paths =
        roots ?? [
            URL(fileURLWithPath: "/Applications"),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications"),
            URL(fileURLWithPath: "/System/Applications"),
            URL(fileURLWithPath: "/System/Library/CoreServices/Applications"),
            URL(fileURLWithPath: "/System/Cryptexes/App/System/Applications"),
        ]
    var apps = [String: InstalledApp]()
    for dir in paths {
        guard
            let entries = FileManager.default.enumerator(
                at: dir, includingPropertiesForKeys: [.isDirectoryKey, .localizedNameKey],
                options: [.skipsPackageDescendants]
            )
        else { continue }
        for case let url as URL in entries {
            if entries.level > 4 || url.lastPathComponent.hasPrefix(".") {
                entries.skipDescendants()
                continue
            }
            guard url.pathExtension.lowercased() == "app" else { continue }
            entries.skipDescendants()
            guard let bundle = Bundle(url: url), bundle.executableURL != nil,
                bundle.bundleIdentifier != Bundle.main.bundleIdentifier
            else { continue }
            let filename = url.deletingPathExtension().lastPathComponent
            let localized = (try? url.resourceValues(forKeys: [.localizedNameKey]))?.localizedName
            let name = localized.map { $0.hasSuffix(".app") ? String($0.dropLast(4)) : $0 }
            let id = bundle.bundleIdentifier ?? url.path
            if apps[id] == nil {
                apps[id] = InstalledApp(id: id, title: name ?? filename, filename: filename, url: url)
            }
        }
    }
    return apps.values.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
}
