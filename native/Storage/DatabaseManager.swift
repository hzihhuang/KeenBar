import Foundation
import SQLite3

struct DatabaseError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Only used within a DatabaseManager connection block. Statements never leave the queue.
struct Connection {
    let handle: OpaquePointer

    private func check(_ code: Int32) throws {
        guard code == SQLITE_OK else { throw DatabaseError(message: String(cString: sqlite3_errmsg(handle))) }
    }

    @discardableResult
    func rows<T>(_ sql: String, _ values: [Any?] = [], _ transform: (Row) throws -> T) throws -> [T] {
        var statement: OpaquePointer?
        try check(sqlite3_prepare_v2(handle, sql, -1, &statement, nil))
        defer { sqlite3_finalize(statement) }
        guard sqlite3_bind_parameter_count(statement) == Int32(values.count) else {
            throw DatabaseError(message: L("SQL 参数数量错误"))
        }
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            switch value {
            case nil: try check(sqlite3_bind_null(statement, index))
            case let number as Int: try check(sqlite3_bind_int64(statement, index, Int64(number)))
            case let number as Int64: try check(sqlite3_bind_int64(statement, index, number))
            case let number as Double: try check(sqlite3_bind_double(statement, index, number))
            case let text as String:
                try check(sqlite3_bind_text(statement, index, text, Int32(text.utf8.count), transient))
            case let data as Data:
                if data.isEmpty {
                    try check(sqlite3_bind_zeroblob(statement, index, 0))
                } else {
                    try data.withUnsafeBytes {
                        try check(sqlite3_bind_blob(statement, index, $0.baseAddress, Int32($0.count), transient))
                    }
                }
            default: throw DatabaseError(message: L("不支持的 SQL 参数"))
            }
        }
        var result = [T]()
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE { return result }
            guard code == SQLITE_ROW else {
                try check(code)
                return result
            }
            result.append(try transform(Row(statement: statement!)))
        }
    }

    func run(_ sql: String, _ values: [Any?] = []) throws {
        try rows(sql, values) { _ in () }
    }

    func transaction<T>(_ body: () throws -> T) throws -> T {
        try run("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try run("COMMIT")
            return result
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }

    struct Row {
        let statement: OpaquePointer
        func string(_ i: Int32) -> String {
            guard let bytes = sqlite3_column_text(statement, i) else { return "" }
            return String(
                decoding: UnsafeBufferPointer(start: bytes, count: Int(sqlite3_column_bytes(statement, i))),
                as: UTF8.self)
        }
        func integer(_ i: Int32) -> Int64 { sqlite3_column_int64(statement, i) }
        func number(_ i: Int32) -> Double { sqlite3_column_double(statement, i) }
        func data(_ i: Int32) -> Data {
            guard let bytes = sqlite3_column_blob(statement, i) else { return Data() }
            return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, i)))
        }
    }
}

final class DatabaseManager {
    let root: URL
    let media: URL
    private let queue = DispatchQueue(label: "local.study.qilan.database", qos: .userInitiated)
    private var connection: Connection?
    private var lockFile: Int32 = -1
    static let fileName = "qilan.sqlite"

    init(root: URL) throws {
        self.root = root
        media = root.appendingPathComponent("Media", isDirectory: true)
        let files = FileManager.default
        for folder in [root, media] {
            try files.createDirectory(
                at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let values = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else {
                throw CocoaError(.fileWriteNoPermission)
            }
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        }
        lockFile = open(root.path, O_RDONLY | O_CLOEXEC)
        guard lockFile >= 0 else { throw CocoaError(.fileReadNoPermission) }
        do {
            guard flock(lockFile, LOCK_EX | LOCK_NB) == 0 else {
                throw DatabaseError(message: L("数据目录正在使用中，请先退出另一份启览。"))
            }
            try connect()
            try removeOrphans()
        } catch {
            disconnect()
            Darwin.close(lockFile)
            lockFile = -1
            throw error
        }
    }

    deinit {
        disconnect()
        if lockFile >= 0 { Darwin.close(lockFile) }
    }

    private func connect() throws {
        // macOS temporaryDirectory can start with /var (a symlink to /private/var).
        // Resolve the validated parent only, keeping NOFOLLOW protection for the database file.
        guard let path = realpath(root.path, nil) else { throw CocoaError(.fileReadNoPermission) }
        defer { free(path) }
        let url = URL(fileURLWithPath: String(cString: path)).appendingPathComponent(Self.fileName)
        var raw: OpaquePointer?
        let code = sqlite3_open_v2(
            url.path, &raw, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW, nil)
        guard code == SQLITE_OK, let raw else {
            sqlite3_close(raw)
            throw DatabaseError(message: L("无法打开本地数据库（SQLite %ld）。", Int(code)))
        }
        let db = Connection(handle: raw)
        connection = db
        sqlite3_busy_timeout(raw, 3000)
        try db.run("PRAGMA foreign_keys=ON")
        try db.run("PRAGMA journal_mode=WAL")
        try db.run("PRAGMA secure_delete=ON")
        try db.run("PRAGMA temp_store=MEMORY")
        let version = try db.rows("PRAGMA user_version") { $0.integer(0) }.first
        guard version == 0 || version == 1 else { throw DatabaseError(message: L("请使用更新版本的启览打开数据。")) }
        try db.transaction {
            try db.run("CREATE TABLE IF NOT EXISTS settings(key TEXT PRIMARY KEY,value BLOB NOT NULL)")
            try db.run(
                """
                CREATE TABLE IF NOT EXISTS clipboard_entries(
                    id TEXT PRIMARY KEY, time REAL NOT NULL, kind TEXT NOT NULL,
                    summary BLOB NOT NULL, title TEXT NOT NULL, body TEXT NOT NULL,
                    favorite INTEGER NOT NULL DEFAULT 0, bytes INTEGER NOT NULL)
                """)
            try db.run("CREATE INDEX IF NOT EXISTS clips_time ON clipboard_entries(time DESC)")
            try db.run("CREATE INDEX IF NOT EXISTS clips_favorite ON clipboard_entries(favorite,time DESC)")
            try db.run(
                """
                CREATE TABLE IF NOT EXISTS clipboard_identity(
                    id TEXT PRIMARY KEY REFERENCES clipboard_entries(id) ON DELETE CASCADE,
                    digest BLOB NOT NULL, source TEXT NOT NULL, name TEXT NOT NULL)
                """)
            try db.run("CREATE INDEX IF NOT EXISTS clips_source ON clipboard_identity(source)")
            try db.run(
                """
                CREATE TABLE IF NOT EXISTS clipboard_representations(
                    id TEXT PRIMARY KEY REFERENCES clipboard_entries(id) ON DELETE CASCADE,payload BLOB)
                """)
            try db.run(
                """
                CREATE TABLE IF NOT EXISTS clipboard_ocr(
                    id TEXT PRIMARY KEY REFERENCES clipboard_entries(id) ON DELETE CASCADE, text TEXT NOT NULL, digest BLOB)
                """)
            try db.run("CREATE INDEX IF NOT EXISTS ocr_digest ON clipboard_ocr(digest)")
            try db.run("CREATE TABLE IF NOT EXISTS clipboard_exclusions(bundle TEXT PRIMARY KEY)")
            try db.run(
                """
                CREATE TABLE IF NOT EXISTS screenshot_entries(
                    id TEXT PRIMARY KEY,time REAL NOT NULL,metadata BLOB NOT NULL,bytes INTEGER NOT NULL)
                """)
            try db.run("CREATE INDEX IF NOT EXISTS shots_time ON screenshot_entries(time DESC)")
            try db.run("PRAGMA user_version=1")
        }
        try db.run("CREATE TEMP TABLE clipboard_session_ocr(id TEXT PRIMARY KEY, text TEXT NOT NULL)")
        // Preserve localized, case-insensitive substring matching including one-character Chinese queries.
        sqlite3_create_function_v2(
            raw, "contains_text", 2, SQLITE_UTF8 | SQLITE_DETERMINISTIC, nil,
            { ctx, _, args in
                guard let args, let a = sqlite3_value_text(args[0]), let b = sqlite3_value_text(args[1]) else {
                    sqlite3_result_int(ctx, 0)
                    return
                }
                let text = String(
                    decoding: UnsafeBufferPointer(start: a, count: Int(sqlite3_value_bytes(args[0]))), as: UTF8.self)
                sqlite3_result_int(ctx, text.localizedCaseInsensitiveContains(String(cString: b)) ? 1 : 0)
            }, nil, nil, nil)
    }

    private func disconnect() {
        if let connection { sqlite3_close_v2(connection.handle) }
        connection = nil
    }

    func close() { queue.sync { disconnect() } }
    func reopen() throws { try queue.sync { if connection == nil { try connect() } } }
    func flush() { queue.sync {} }

    func access<T>(_ body: (Connection) throws -> T) throws -> T {
        try queue.sync {
            guard let connection else { throw DatabaseError(message: L("数据库已关闭")) }
            return try body(connection)
        }
    }

    func enqueue(_ body: @escaping (Connection) throws -> Void) {
        queue.async {
            guard let connection = self.connection else { return }
            do { try body(connection) } catch { Self.report(error) }
        }
    }

    static func report(_ error: Error) {
        NSLog("Qilan storage error: %@", error.localizedDescription)
        DispatchQueue.main.async { NotificationCenter.default.post(name: .storageFailure, object: nil) }
    }

    func asset(_ id: String) -> URL {
        precondition(UUID(uuidString: id) != nil)
        return media.appendingPathComponent(id)
    }

    // Files are published before DB commit and removed after deletion. Recover interrupted operations.
    private func removeOrphans() throws {
        let known = try access { db in
            Set(
                try db.rows("SELECT id FROM clipboard_entries UNION ALL SELECT id FROM screenshot_entries") {
                    $0.string(0)
                })
        }
        let files = FileManager.default
        for url in try files.contentsOfDirectory(at: media, includingPropertiesForKeys: nil) {
            let name = url.lastPathComponent
            let pending = name.hasPrefix(".pending-") && UUID(uuidString: String(name.dropFirst(9))) != nil
            if pending || AppStorage.isTemporaryVideo(url) || (UUID(uuidString: name) != nil && !known.contains(name)) {
                try files.removeItem(at: url)
            }
        }
    }

    enum History: String {
        case clipboard = "clipboard_entries"
        case screenshot = "screenshot_entries"
    }

    /// Call on the corresponding history's serial disk queue, after all outstanding archives.
    func delete(_ kind: History, ids: [String]? = nil) throws {
        let removed = try access { db in
            try db.transaction {
                let table = kind.rawValue
                let keys = try ids ?? db.rows("SELECT id FROM " + table) { $0.string(0) }
                if ids == nil {
                    try db.run("DELETE FROM " + table)
                    if kind == .clipboard { try db.run("DELETE FROM clipboard_session_ocr") }
                } else {
                    for id in keys {
                        try db.run("DELETE FROM " + table + " WHERE id=?", [id])
                        if kind == .clipboard { try db.run("DELETE FROM clipboard_session_ocr WHERE id=?", [id]) }
                    }
                }
                return keys
            }
        }
        var failure: Error?
        for id in removed where UUID(uuidString: id) != nil {
            do { try HistoryCapacity.removeDirectory(asset(id)) } catch { failure = error }
        }
        if ids == nil {
            try access { db in
                try db.run("VACUUM")
                try db.run("PRAGMA wal_checkpoint(TRUNCATE)")
            }
        }
        if let failure { throw failure }
    }
}

extension Notification.Name {
    static let storageFailure = Notification.Name("QilanStorageFailure")
}
