import Foundation

/// Main-thread preferences snapshot. Persist ordered changes without blocking window interaction.
final class SettingsStore {
    let database: DatabaseManager
    private var values = [String: Any]()
    init(_ database: DatabaseManager) throws {
        self.database = database
        _ = try database.access { db in
            try db.rows("SELECT key,value FROM settings") { row in
                values[row.string(0)] =
                    (try PropertyListSerialization.propertyList(from: row.data(1), format: nil) as? [Any])?.first
            }
        }
    }

    func string(forKey key: String) -> String? { values[key] as? String }
    func data(forKey key: String) -> Data? { values[key] as? Data }
    func integer(forKey key: String) -> Int { values[key] as? Int ?? 0 }
    func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
    func double(forKey key: String) -> Double { values[key] as? Double ?? 0 }
    func object(forKey key: String) -> Any? { values[key] }
    func dictionary(forKey key: String) -> [String: Any]? { values[key] as? [String: Any] }
    func stringArray(forKey key: String) -> [String]? { values[key] as? [String] }

    func set(_ value: Any, forKey key: String) {
        if let previous = values[key] as? NSObject, previous.isEqual(value) { return }
        do {
            let data = try PropertyListSerialization.data(fromPropertyList: [value], format: .binary, options: 0)
            values[key] = value
            database.enqueue { try $0.run("INSERT OR REPLACE INTO settings VALUES(?,?)", [key, data]) }
        } catch { DatabaseManager.report(error) }
    }
}
