import Foundation

enum HistoryCapacity {
    static let minimumMB = 50
    static let maximumMB = 2048
    static let defaultMB = 500
    static let bytesPerMB: Int64 = 1_000_000

    static func isValid(_ megabytes: Int) -> Bool {
        (minimumMB...maximumMB).contains(megabytes)
    }

    static func overflow<ID: Hashable>(sizes: [ID: Int64], limitMB: Int, oldestFirst: @autoclosure () -> [ID]) -> Set<
        ID
    > {
        let limit = Int64(limitMB) * bytesPerMB
        var total = sizes.values.reduce(Int64(0), +)
        guard total > limit else { return [] }
        var expired: Set<ID> = []
        for id in oldestFirst() {
            guard total > limit else { break }
            guard let size = sizes[id], size > 0 else { continue }
            total -= size
            expired.insert(id)
        }
        return expired
    }

    static func removeDirectory(_ url: URL) throws {
        do { try FileManager.default.removeItem(at: url) } catch let error as CocoaError
            where error.code == .fileNoSuchFile
        {}
    }
}

enum AppStorage {
    static let identifier = "local.study.qilan"
    private static let files = FileManager.default
    private static let library = files.homeDirectoryForCurrentUser.appendingPathComponent("Library", isDirectory: true)
    static let applicationSupport = library.appendingPathComponent("Application Support", isDirectory: true)
        .appendingPathComponent(identifier, isDirectory: true)
    private static let preferences = library.appendingPathComponent("Preferences", isDirectory: true)
        .appendingPathComponent(identifier + ".plist")
    private static let savedState = library.appendingPathComponent("Saved Application State", isDirectory: true)
        .appendingPathComponent(identifier + ".savedState", isDirectory: true)
    private static let cacheDirectory = library.appendingPathComponent("Caches", isDirectory: true)
        .appendingPathComponent(identifier, isDirectory: true)

    static func isTemporaryVideo(_ url: URL) -> Bool {
        let basename = url.deletingPathExtension().lastPathComponent
        return basename.hasPrefix(".preview-") && UUID(uuidString: String(basename.dropFirst(9))) != nil
    }

    private static let temporaryLock = NSLock()
    private static var allowsTemporaryWrites = true

    static func setTemporaryWrites(_ enabled: Bool) {
        temporaryLock.lock()
        defer { temporaryLock.unlock() }
        allowsTemporaryWrites = enabled
    }

    static func writeTemporaryVideo(_ data: Data, in folder: URL, fileExtension: String) -> URL? {
        temporaryLock.lock()
        defer { temporaryLock.unlock() }
        guard allowsTemporaryWrites, !fileExtension.isEmpty,
            fileExtension.allSatisfy({ $0.isNumber || $0.isLetter })
        else { return nil }
        let url = folder.appendingPathComponent(".preview-" + UUID().uuidString).appendingPathExtension(fileExtension)
        do {
            // Do not recreate directories after uninstall. Incomplete previews are removed on next launch.
            try data.write(to: url, options: .withoutOverwriting)
            try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return url
        } catch {
            try? files.removeItem(at: url)
            return nil
        }
    }

    struct Usage {
        var items: [(String, Int64)] = []
        var total: Int64 { items.reduce(0) { $0 + $1.1 } }
    }

    static func usage(database: DatabaseManager, testing: Bool) throws -> Usage {
        let root = database.root
        let filesByID = try database.access { db in
            Set(try db.rows("SELECT id FROM screenshot_entries") { $0.string(0) })
        }
        var temporary: Int64 = 0
        var clips: Int64 = 0
        var shots: Int64 = 0
        let files = try files.contentsOfDirectory(at: database.media, includingPropertiesForKeys: nil)
        for file in files {
            if isTemporaryVideo(file) {
                temporary += try diskSize(of: file)
            } else if filesByID.contains(file.lastPathComponent) {
                shots += try diskSize(of: file)
            } else {
                clips += try diskSize(of: file)
            }
        }
        let sql = try ["", "-wal", "-shm"].reduce(Int64(0)) {
            try $0 + diskSize(of: root.appendingPathComponent(DatabaseManager.fileName + $1))
        }
        let otherFiles = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        let other = try otherFiles.reduce(Int64(0)) { sum, url in
            let name = url.lastPathComponent
            if name == "Media" || name.hasPrefix(DatabaseManager.fileName) { return sum }
            return try sum + diskSize(of: url)
        }
        let settings = testing ? other : try other + diskSize(of: preferences) + diskSize(of: savedState)
        let cache = testing ? 0 : try diskSize(of: cacheDirectory)
        return Usage(items: [
            (L("软件本体"), try diskSize(of: Bundle.main.bundleURL)), (L("数据库（含文本历史）"), sql),
            (L("剪贴板媒体"), clips), (L("截图与贴图历史"), shots), (L("设置与其他文件"), settings),
            (L("缓存"), cache), (L("临时文件"), temporary),
        ])
    }

    private static let sizeKeys: Set<URLResourceKey> = [
        .isDirectoryKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey,
    ]

    static func diskSize(of url: URL) throws -> Int64 {
        let root: URLResourceValues
        do {
            root = try url.resourceValues(forKeys: sizeKeys)
        } catch  where isMissing(error) {
            return 0
        }
        func bytes(_ value: URLResourceValues) -> Int64 {
            Int64(value.totalFileAllocatedSize ?? value.fileAllocatedSize ?? value.fileSize ?? 0)
        }
        var size = bytes(root)
        guard root.isDirectory == true, root.isSymbolicLink != true else { return size }
        var traversalError: Error?
        guard
            let children = files.enumerator(
                at: url, includingPropertiesForKeys: Array(sizeKeys),
                errorHandler: { _, error in
                    if isMissing(error) { return true }
                    traversalError = error
                    return false
                })
        else { throw CocoaError(.fileReadUnknown) }
        for case let child as URL in children {
            do {
                let values = try child.resourceValues(forKeys: sizeKeys)
                size += bytes(values)
                if values.isSymbolicLink == true { children.skipDescendants() }
            } catch  where isMissing(error) {
                continue
            }
        }
        if let traversalError { throw traversalError }
        return size
    }

    private static func isMissing(_ error: Error) -> Bool {
        let failure = error as NSError
        return
            (failure.domain == NSCocoaErrorDomain
            && [CocoaError.fileNoSuchFile.rawValue, CocoaError.fileReadNoSuchFile.rawValue].contains(failure.code))
            || (failure.domain == NSPOSIXErrorDomain && failure.code == Int(ENOENT))
    }

    static func trashApplicationAndData(at bundleURL: URL) -> String? {
        let targets: [(label: String, url: URL)] =
            [
                (L("启览应用"), bundleURL),
                (L("历史记录"), applicationSupport),
                (L("窗口状态"), savedState),
                (L("缓存"), cacheDirectory),
                (L("设置"), preferences),
            ]
        var moved: [(original: URL, trashed: URL)] = []
        for (label, url) in targets {
            do {
                _ = try files.attributesOfItem(atPath: url.path)
                var result: NSURL?
                try files.trashItem(at: url, resultingItemURL: &result)
                if let result { moved.append((url, result as URL)) }
            } catch  where isMissing(error) && url != bundleURL {
                continue
            } catch {
                var couldNotRestore: [String] = []
                for item in moved.reversed() {
                    do { try files.moveItem(at: item.trashed, to: item.original) } catch {
                        couldNotRestore.append(item.trashed.lastPathComponent)
                    }
                }
                var message = L("无法移除%@。%@", label, error.localizedDescription)
                if !couldNotRestore.isEmpty {
                    message += L(" 请在废纸篓检查：%@。", couldNotRestore.joined(separator: AppLanguage.current == .english ? ", " : "、"))
                }
                return message
            }
        }
        return nil
    }
}
