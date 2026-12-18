import AppKit
import Combine
import ImageIO
import UniformTypeIdentifiers

struct ScreenshotRecall {
    let source: CGImage
    let logicalSize: CGSize
    let pixels: CGRect
    let patch: CGImage?
    let fillsScreen: Bool
}

final class ScreenshotHistory: ObservableObject {
    struct Entry {
        let id: UUID
        let image: CGImage
        let size: CGSize
        let recall: ScreenshotRecall?

        init(id: UUID = UUID(), image: CGImage, size: CGSize, recall: ScreenshotRecall?) {
            self.id = id
            self.image = image
            self.size = size
            self.recall = recall
        }
    }

    struct Record: Identifiable {
        let id: UUID
        let date: Date
    }

    private struct ArchivedRecall: Codable {
        let logicalSize: CGSize
        let pixels: CGRect
        let hasPatch: Bool
        let fillsScreen: Bool
    }

    private struct Metadata: Codable {
        let date: Date
        let size: CGSize
        let recall: ArchivedRecall?
    }

    private let database: DatabaseManager
    private let disk = DispatchQueue(label: "local.study.qilan.screenshot.history", qos: .utility)
    @Published private(set) var records: [Record] = []
    private var pending: [UUID: Entry] = [:]
    private var retentionDays: Int
    private var limitMB: Int
    private var archiveSizes: [UUID: Int64] = [:]
    private var cleanupRequired = true
    private var lifetime: TimeInterval { Double(retentionDays) * 86_400 }
    private(set) var nextExpiration: Date? {
        didSet { if oldValue != nextExpiration { onExpirationChange?() } }
    }
    var onExpirationChange: (() -> Void)?

    init(database: DatabaseManager, retentionDays: Int, limitMB: Int = HistoryCapacity.defaultMB) throws {
        self.database = database
        self.retentionDays = retentionDays
        self.limitMB = limitMB
        records = try database.access { db in
            try db.rows("SELECT id,time,bytes FROM screenshot_entries ORDER BY time,rowid") { row in
                guard let id = UUID(uuidString: row.string(0)) else { throw CocoaError(.fileReadCorruptFile) }
                archiveSizes[id] = row.integer(2)
                return Record(id: id, date: Date(timeIntervalSince1970: row.number(1)))
            }
        }
    }

    func remember(_ entry: Entry) {
        prune()
        let date = Date()
        records.append(Record(id: entry.id, date: date))
        let expiration = date.addingTimeInterval(lifetime)
        if expiration < (nextExpiration ?? .distantFuture) { nextExpiration = expiration }
        pending[entry.id] = entry
        disk.async { [weak self, database] in
            do {
                let data = try Self.archive(entry, at: date, in: database.media)
                let size = try AppStorage.diskSize(of: database.asset(entry.id.uuidString)) + Int64(data.count)
                try database.access { db in
                    try db.run("INSERT INTO screenshot_entries VALUES(?,?,?,?)",
                               [entry.id.uuidString, date.timeIntervalSince1970, data, size])
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.pending.removeValue(forKey: entry.id) != nil else { return }
                    self.archiveSizes[entry.id] = size
                    self.cleanupRequired = true
                    self.prune()
                }
            } catch {
                try? HistoryCapacity.removeDirectory(database.asset(entry.id.uuidString))
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.pending.removeValue(forKey: entry.id) != nil else { return }
                    self.records.removeAll { $0.id == entry.id }
                    self.cleanupRequired = true
                    self.prune()
                }
                DatabaseManager.report(error)
            }
        }
    }

    func contains(_ id: UUID) -> Bool {
        prune()
        return records.contains { $0.id == id }
    }

    @MainActor func entry(id: UUID, includeRecall: Bool) async -> Entry? {
        prune()
        if let entry = pending[id] { return entry }
        guard contains(id) else { return nil }
        let result = await Task.detached(priority: .userInitiated) { [database] in
            Self.load(id, database: database, includeRecall: includeRecall)
        }.value
        return !Task.isCancelled && contains(id) ? result : nil
    }

    // Decode older full-display archives one at a time, only for visible tiles.
    private actor ThumbnailReader {
        func read(_ id: UUID, pending: CGImage?, database: DatabaseManager) -> CGImage? {
            guard !Task.isCancelled else { return nil }
            return autoreleasepool {
                if let pending { return ScreenshotHistory.scaledPreview(pending) }
                let directory = database.asset(id.uuidString)
                guard (try? directory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false else { return nil }
                if let preview = ScreenshotHistory.readImage("preview.png", in: directory) { return preview }
                guard let entry = ScreenshotHistory.load(id, database: database, includeRecall: false) else { return nil }
                return ScreenshotHistory.scaledPreview(entry.image)
            }
        }
    }

    private let thumbnails = ThumbnailReader()

    @MainActor func thumbnail(id: UUID) async -> CGImage? {
        await thumbnails.read(id, pending: pending[id]?.image, database: database)
    }

    private static func scaledPreview(_ image: CGImage) -> CGImage? {
        let scale = min(1, 420.0 / Double(max(image.width, image.height)))
        let w = max(1, Int((Double(image.width) * scale).rounded()))
        let h = max(1, Int((Double(image.height) * scale).rounded()))
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return context.makeImage()
    }

    @MainActor func neighbor(of id: UUID?, step: Int, fromNewestWhenMissing: Bool, includeRecall: Bool = true) async -> Entry? {
        guard step == -1 || step == 1 else { return nil }
        prune()
        let snapshot = records
        let current = snapshot.firstIndex { $0.id == id } ?? (fromNewestWhenMissing ? snapshot.count : -1)
        var index = current + step
        while snapshot.indices.contains(index), !Task.isCancelled {
            let target = snapshot[index].id
            if let entry = pending[target] { return entry }
            let entry = await Task.detached(priority: .userInitiated) { [database] in
                Self.load(target, database: database, includeRecall: includeRecall)
            }.value
            if let entry, records.contains(where: { $0.id == target }) { return entry }
            index += step
        }
        return nil
    }

    func setRetention(_ days: Int) {
        retentionDays = days
        cleanupRequired = true
        prune()
    }

    func setCapacity(_ megabytes: Int) {
        limitMB = megabytes
        cleanupRequired = true
        prune()
    }

    func prune() {
        let now = Date()
        guard cleanupRequired || (nextExpiration ?? .distantFuture) <= now else { return }
        cleanupRequired = false
        let cutoff = now.addingTimeInterval(-lifetime)
        let oldIDs = Set(records.filter { $0.date <= cutoff }.map(\.id))
        let remainingSizes = oldIDs.isEmpty ? archiveSizes : archiveSizes.filter { !oldIDs.contains($0.key) }
        let expired = oldIDs.union(HistoryCapacity.overflow(
            sizes: remainingSizes, limitMB: limitMB, oldestFirst: records.map(\.id)
        ))
        defer { nextExpiration = records.lazy.map(\.date).min()?.addingTimeInterval(lifetime) }
        guard !expired.isEmpty else { return }
        records.removeAll { expired.contains($0.id) }
        for id in expired {
            pending.removeValue(forKey: id)
            archiveSizes.removeValue(forKey: id)
        }
        disk.async { [database] in
            do { try database.delete(.screenshot, ids: expired.map(\.uuidString)) }
            catch { DatabaseManager.report(error) }
        }
    }

    func clear(completion: @escaping (String?) -> Void) {
        records.removeAll()
        nextExpiration = nil
        pending.removeAll()
        archiveSizes.removeAll()
        disk.async { [database] in
            let error: String?
            do {
                try database.delete(.screenshot)
                error = nil
            } catch let failure {
                error = failure.localizedDescription
            }
            DispatchQueue.main.async { completion(error) }
        }
    }

    func flush() { disk.sync {} }

    private static func directory(_ id: UUID, in root: URL) -> URL {
        root.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    private static func load(_ id: UUID, database: DatabaseManager, includeRecall: Bool) -> Entry? {
        let directory = database.asset(id.uuidString)
        guard let data = try? database.access({ db in
            try db.rows("SELECT metadata FROM screenshot_entries WHERE id=?", [id.uuidString]) { $0.data(0) }.first
        }), let metadata = try? PropertyListDecoder().decode(Metadata.self, from: data), isValid(metadata.size),
            (try? directory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false else { return nil }
        let image: CGImage
        let recall: ScreenshotRecall?
        if let saved = metadata.recall {
            guard Self.isValid(saved.logicalSize), !saved.pixels.isEmpty, saved.pixels == saved.pixels.integral else { return nil }
            let patch = saved.hasPatch ? Self.readImage("image.png", in: directory) : nil
            if saved.hasPatch {
                guard let patch, CGFloat(patch.width) == saved.pixels.width, CGFloat(patch.height) == saved.pixels.height
                else { return nil }
                if !includeRecall { return Entry(id: id, image: patch, size: metadata.size, recall: nil) }
            }
            guard let source = Self.readImage("source.png", in: directory),
                  CGRect(x: 0, y: 0, width: source.width, height: source.height).contains(saved.pixels),
                  let selected = patch ?? source.cropping(to: saved.pixels) else { return nil }
            image = selected
            recall = ScreenshotRecall(source: source, logicalSize: saved.logicalSize, pixels: saved.pixels,
                                      patch: saved.hasPatch ? image : nil, fillsScreen: saved.fillsScreen)
        } else {
            guard let pasted = Self.readImage("image.png", in: directory) else { return nil }
            image = pasted
            recall = nil
        }
        return Entry(id: id, image: image, size: metadata.size, recall: recall)
    }

    private static func isValid(_ size: CGSize) -> Bool {
        size.width.isFinite && size.height.isFinite && size.width > 0 && size.height > 0
    }

    private static func readImage(_ name: String, in directory: URL) -> CGImage? {
        let url = directory.appendingPathComponent(name)
        guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              info.isRegularFile == true, info.isSymbolicLink != true,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    private static func archive(_ entry: Entry, at date: Date, in root: URL) throws -> Data {
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let staging = root.appendingPathComponent(".pending-" + entry.id.uuidString, isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: staging) }
        if let recall = entry.recall { try writeImage(recall.source, named: "source.png", in: staging) }
        if entry.recall == nil || entry.recall?.patch != nil {
            try writeImage(entry.image, named: "image.png", in: staging)
        }
        // The gallery always shows the exported crop with annotations, never the original display.
        if max(entry.image.width, entry.image.height) > 420 || entry.recall != nil,
           let preview = scaledPreview(entry.image) {
            try? writeImage(preview, named: "preview.png", in: staging)
        }
        let recall = entry.recall.map {
            ArchivedRecall(logicalSize: $0.logicalSize, pixels: $0.pixels, hasPatch: $0.patch != nil, fillsScreen: $0.fillsScreen)
        }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(Metadata(date: date, size: entry.size, recall: recall))
        try manager.moveItem(at: staging, to: directory(entry.id, in: root))
        return data
    }

    private static func writeImage(_ image: CGImage, named name: String, in directory: URL) throws {
        let url = directory.appendingPathComponent(name)
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    }
}
