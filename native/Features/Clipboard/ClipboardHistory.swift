import AVFoundation
import AppKit
import ApplicationServices
import CryptoKit
import ImageIO
import SQLite3
import UniformTypeIdentifiers

final class ClipboardHistory {
    enum Kind: String, Codable { case text, link, image, video, file }
    typealias Representation = [NSPasteboard.PasteboardType: Data]

    // Retention and sequential paste need order and type, not the entire decoded history.
    struct Record {
        let id: String
        let time: Date
        let kind: Kind
    }

    struct Entry: Codable {
        var id: String
        let time: Date
        let kind: Kind
        var text: String
        var archivedTextBytes: Int? = nil
        let title: String
        let source: String?
        let sourceBundleID: String?
        let sourceApprox: Bool
        let file: URL?
        let containsMedia: Bool?

        // Localize generated labels without rewriting the stored clipboard contents.
        var displayTitle: String {
            if let file, text.contains("\n"), title.hasPrefix(file.lastPathComponent + " 等 ") {
                return file.lastPathComponent + L(" 等 %ld 个文件", text.split(separator: "\n").count)
            }
            if file == nil, (kind == .image && title == "图片") || (kind == .video && title == "视频") {
                return L(title)
            }
            return title
        }

        var displaySource: String? {
            sourceBundleID == Bundle.main.bundleIdentifier && source == "截图与贴图" ? L("截图与贴图") : source
        }

        var record: Record { Record(id: id, time: time, kind: kind) }
        var hasLongText: Bool { archivedTextBytes != nil || (kind == .text && text.utf8.count > 1024) }

        func compacted() -> Entry {
            guard hasLongText, archivedTextBytes == nil else { return self }
            var summary = self
            summary.archivedTextBytes = text.utf8.count
            summary.text = title
            return summary
        }

    }

    private struct Payload {
        let revision = UUID()
        let items: [Representation]
        let media: Data?
        let mediaExtension: String?
    }

    private struct ArchivedPayload: Codable {
        let items: [[String: Data]]
        let mediaExtension: String?

        init(_ payload: Payload) {
            items = payload.items.map { representation in
                Dictionary(uniqueKeysWithValues: representation.map { ($0.key.rawValue, $0.value) })
            }
            mediaExtension = payload.mediaExtension
        }

        func decoded(for kind: Kind) -> Payload {
            let representations: [Representation] = items.map { fields in
                Dictionary(uniqueKeysWithValues: fields.map { (NSPasteboard.PasteboardType($0.key), $0.value) })
            }
            let mediaCandidates = representations.flatMap { representation in
                representation.compactMap { type, data -> (String?, Data)? in
                    guard let uti = UTType(type.rawValue) else { return nil }
                    let match =
                        kind == .image
                        ? uti.conforms(to: .image)
                        : kind == .video && (uti.conforms(to: .movie) || uti.conforms(to: .video))
                    return match ? (uti.preferredFilenameExtension, data) : nil
                }
            }
            let media = mediaCandidates.first(where: { $0.0 == mediaExtension })?.1 ?? mediaCandidates.first?.1
            return Payload(items: representations, media: media, mediaExtension: mediaExtension)
        }
    }

    struct Filters: Equatable {
        var source: String?
        var kind: Kind?
        var dates: DateInterval?
        var isEmpty: Bool { source == nil && kind == nil && dates == nil }
    }

    private struct Identity {
        let digest: Data
        let source: String
        let name: String

        init(row: Connection.Row) {
            digest = row.data(5)
            source = row.string(6)
            name = row.string(7)
        }

        init(_ entry: Entry, restoring key: Data) {
            digest = key
            source = entry.sourceBundleID?.lowercased() ?? entry.source.map { "name:" + $0 } ?? ""
            name = entry.source ?? entry.sourceBundleID ?? "未知来源"
        }

        init(_ entry: Entry, payload: Payload?) {
            // Frame each item so multi-file and multi-text copies cannot collide by concatenation.
            var hash = SHA256()
            func append(_ data: Data) {
                withUnsafeBytes(of: UInt64(data.count).bigEndian) { hash.update(bufferPointer: $0) }
                hash.update(data: data)
            }
            let items = payload?.items ?? []
            if entry.file != nil || entry.containsMedia == true || items.count > 1 {
                if items.isEmpty { append(Data(entry.id.utf8)) }
                for item in items {
                    if let file = item[.fileURL] {
                        append(Data("file".utf8))
                        append(file)
                    } else if let media = item.keys.sorted(by: { $0.rawValue < $1.rawValue }).first(where: {
                        guard let type = UTType($0.rawValue) else { return false }
                        return type.conforms(to: .image) || type.conforms(to: .movie) || type.conforms(to: .video)
                    }), let data = item[media] {
                        append(Data(media.rawValue.utf8))
                        append(data)
                    } else {
                        append(Data("text".utf8))
                        append(item[.string] ?? item[.URL] ?? item[.html] ?? item[.rtf] ?? Data(entry.id.utf8))
                    }
                }
            } else {
                // Text equality ignores styling and the source application, but preserves whitespace.
                append(Data(entry.kind.rawValue.utf8))
                append(Data(entry.text.utf8))
            }
            self.init(entry, restoring: Data(hash.finalize()))
        }

        func save(_ db: Connection, id: String) throws {
            try db.run("INSERT OR REPLACE INTO clipboard_identity(id,digest,source,name) VALUES(?,?,?,?)",
                       [id, digest, source, name])
        }
    }

    private var identities: [String: Identity] = [:]
    private var byDigest: [Data: String] = [:]
    var sources: [(id: String, name: String)] {
        var names = [String: String]()
        for record in records {
            if let key = identities[record.id] { names[key.source] = key.name }
        }
        return names.map { id, name in
            let generated = (id.isEmpty && name == "未知来源") ||
                (id == Bundle.main.bundleIdentifier && name == "截图与贴图")
            return (id: id, name: generated ? L(name) : name)
        }.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    static let retentionChoices: Set<Int> = [1, 3, 7, 14, 30]
    private static let maximumEntryBytes = 32 * 1_024 * 1_024
    private static let sourceType = NSPasteboard.PasteboardType("org.nspasteboard.source")
    private let storage: DatabaseManager
    private let disk = DispatchQueue(label: "local.study.qilan.clipboard.archive", qos: .utility)
    private(set) var retentionDays: Int
    private var limitMB: Int
    private var archiveSizes: [String: Int64] = [:]
    private var storedBytes: Int64 = 0
    var onArchivePrune: (() -> Void)?
    private let board: NSPasteboard
    private var lastChange: Int
    private let maximumTextBytes = 256 * 1_024
    private var pendingPayloads: [String: Payload] = [:]
    private let previews = NSCache<NSString, MediaDetails>()
    private var indexingOrFailed: Set<String> = []
    private var archivedImageText: Set<String> = []
    private var searches: [String: Task<([Entry], Int), Never>] = [:]
    private var indexingImages = false
    private var imageSearchActive = false
    private var recentImages: [Entry] = []
    private var imageBacklog: [String] = []
    var onImageIndexChange: (() -> Void)?
    private static let imageTextLimit = 64 * 1_024
    private let excluded: Set<String> = [
        "org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType",
        "org.nspasteboard.AutoGeneratedType", "com.agilebits.onepassword",
    ]
    private let richTypes = Set(["public.html", "public.rtf", "public.utf16-external-plain-text"])
    static let pageSize = 50
    private var records: [Record] = []  // Oldest first, so copying only appends.
    private(set) var recentEntries: [Entry] = []  // Newest first, matching the palette.
    var count: Int { records.count }
    private(set) var recording = false
    private(set) var sequencePosition = 0
    private(set) var generation = 0
    private(set) var favorites: Set<String>
    private(set) var excludedApps: Set<String>

    init(
        _ board: NSPasteboard, storage: DatabaseManager, retentionDays: Int = 7,
        limitMB: Int = HistoryCapacity.defaultMB
    ) throws {
        self.board = board
        self.storage = storage
        favorites = []
        excludedApps = []
        self.retentionDays = Self.retentionChoices.contains(retentionDays) ? retentionDays : 7
        self.limitMB = limitMB
        lastChange = board.changeCount
        previews.totalCostLimit = 4 * 1_024 * 1_024
        previews.countLimit = 64
        try Self.indexExistingCopies(in: storage)
        try storage.access { db in
            excludedApps = Set(try db.rows("SELECT bundle FROM clipboard_exclusions") { $0.string(0) })
            records = try db.rows(
                """
                SELECT c.id,time,kind,bytes,favorite,
                       CASE WHEN kind='image' THEN EXISTS(SELECT 1 FROM clipboard_ocr WHERE id=c.id) END,
                       i.digest,i.source,i.name
                FROM clipboard_entries c JOIN clipboard_identity i ON c.id=i.id ORDER BY time,c.rowid
                """
            ) { row in
                let id = row.string(0)
                guard UUID(uuidString: id) != nil, let kind = Kind(rawValue: row.string(2)) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                let identity = Identity(row: row)
                identities[id] = identity
                byDigest[identity.digest] = id
                if row.integer(4) == 1 { favorites.insert(id) }
                if row.integer(5) == 1 { archivedImageText.insert(id) }
                archiveSizes[id] = row.integer(3)
                storedBytes += row.integer(3)
                return Record(id: id, time: Date(timeIntervalSince1970: row.number(1)), kind: kind)
            }
            recentEntries = try Self.readPage(db, favoritesOnly: false, offset: 0, limit: Self.pageSize)
        }
        prune()
    }

    // Upgrade pre-index histories once. Keep the latest copy and carry forward any favorite.
    private static func indexExistingCopies(in storage: DatabaseManager) throws {
        let redundant = try storage.access { db -> [String] in
            let missing = try db.rows("""
                SELECT c.id FROM clipboard_entries c LEFT JOIN clipboard_identity i ON c.id=i.id
                WHERE i.id IS NULL
                """) { $0.string(0) }
            guard !missing.isEmpty else { return [] }
            return try db.transaction {
                let decoder = PropertyListDecoder()
                for id in missing {
                    try autoreleasepool {
                        guard UUID(uuidString: id) != nil else { throw CocoaError(.fileReadCorruptFile) }
                        let identity = try db.rows("SELECT id,summary,body FROM clipboard_entries WHERE id=?", [id]) { row in
                            var entry = try summary(row, decoder: decoder)
                            if entry.archivedTextBytes != nil { entry.text = row.string(2) }
                            let payload = try readPayload(entry.record, from: storage, db: db)
                            return Identity(entry, payload: payload)
                        }.first
                        try identity?.save(db, id: id)
                    }
                }
                var latest = [Data: String]()
                var promote = Set<String>()
                var removed = [String]()
                try db.rows("""
                    SELECT c.id,i.digest,c.favorite FROM clipboard_entries c
                    JOIN clipboard_identity i ON c.id=i.id ORDER BY c.time DESC,c.rowid DESC
                    """) { row in
                    let id = row.string(0), key = row.data(1)
                    if let keep = latest[key] {
                        removed.append(id)
                        if row.integer(2) == 1 { promote.insert(keep) }
                    } else { latest[key] = id }
                }
                for id in promote { try db.run("UPDATE clipboard_entries SET favorite=1 WHERE id=?", [id]) }
                for id in removed { try db.run("DELETE FROM clipboard_entries WHERE id=?", [id]) }
                return removed
            }
        }
        for id in redundant { try? HistoryCapacity.removeDirectory(storage.asset(id)) }
    }

    func releasePreviewCaches() {
        previews.removeAllObjects()
    }

    private static func readPayload(_ entry: Record, from storage: DatabaseManager) -> Payload? {
        try? storage.access { try readPayload(entry, from: storage, db: $0) }
    }

    private static func readPayload(_ entry: Record, from storage: DatabaseManager, db: Connection) throws -> Payload? {
        let stored = try db.rows("SELECT payload FROM clipboard_representations WHERE id=?", [entry.id]) { $0.data(0) }.first
        guard var data = stored else { return nil }
        do {
            if data.isEmpty {
                let file = storage.asset(entry.id)
                let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                guard info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize,
                    size <= maximumEntryBytes + 2 * 1_024 * 1_024
                else { return nil }
                data = try Data(contentsOf: file, options: .mappedIfSafe)
            }
            return try PropertyListDecoder().decode(ArchivedPayload.self, from: data).decoded(for: entry.kind)
        } catch { return nil }
    }

    private func archive(_ entry: Entry, payload: Payload, identity: Identity, replacing: Bool) {
        let id = entry.id
        pendingPayloads[id] = payload
        disk.async { [weak self, storage] in
            do {
                let encoder = PropertyListEncoder()
                encoder.outputFormat = .binary
                let summary = try encoder.encode(entry.compacted())
                let data = try encoder.encode(ArchivedPayload(payload))
                let external = payload.media != nil
                let bytes = Int64(summary.count + data.count + entry.text.utf8.count)
                if external { try data.write(to: storage.asset(id), options: .atomic) }
                let size = try storage.access { db in
                    try db.transaction {
                        try db.run(
                            """
                            INSERT INTO clipboard_entries(id,time,kind,summary,title,body,bytes)
                            VALUES(?,?,?,?,?,?,?)
                            ON CONFLICT(id) DO UPDATE SET time=excluded.time,kind=excluded.kind,
                                summary=excluded.summary,title=excluded.title,body=excluded.body,
                                bytes=excluded.bytes+COALESCE((SELECT length(CAST(text AS BLOB))
                                    FROM clipboard_ocr WHERE id=excluded.id),0)
                            """,
                            [
                                id, entry.time.timeIntervalSince1970, entry.kind.rawValue, summary, entry.title,
                                entry.text, bytes,
                            ])
                        try db.run("INSERT OR REPLACE INTO clipboard_representations VALUES(?,?)", [id, external ? nil : data])
                        try identity.save(db, id: id)
                        return try db.rows("SELECT bytes FROM clipboard_entries WHERE id=?", [id]) { $0.integer(0) }.first ?? bytes
                    }
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.pendingPayloads[id]?.revision == payload.revision else { return }
                    self.pendingPayloads.removeValue(forKey: id)
                    if let index = self.recentEntries.firstIndex(where: { $0.id == id }) {
                        self.recentEntries[index] = entry.compacted()
                    }
                    self.recordArchiveSize(size, for: id)
                }
            } catch {
                if !replacing { try? HistoryCapacity.removeDirectory(storage.asset(id)) }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.pendingPayloads[id]?.revision == payload.revision else { return }
                    self.pendingPayloads.removeValue(forKey: id)
                    self.records.removeAll { $0.id == id }
                    if replacing, let prior = Self.storedSummary(id, storage: storage) {
                        let index = self.records.firstIndex { $0.time > prior.time } ?? self.records.endIndex
                        self.records.insert(prior.record, at: index)
                        self.recentEntries.removeAll()
                        self.identities[id] = Identity(prior, restoring: identity.digest)
                        self.cleanupRequired = true
                        self.prune()
                    } else {
                        self.discardCachedData([id])
                    }
                    self.rescheduleAfterRemoval(entry.record)
                    self.resetSequence()
                    self.onArchivePrune?()
                }
                DatabaseManager.report(error)
            }
        }
    }

    private func discardCachedData(_ ids: Set<String>) {
        recentEntries.removeAll { ids.contains($0.id) }
        recentImages.removeAll { ids.contains($0.id) }
        for id in ids {
            if let old = identities.removeValue(forKey: id) { byDigest.removeValue(forKey: old.digest) }
            favorites.remove(id)
            pendingPayloads.removeValue(forKey: id)
            previews.removeObject(forKey: id as NSString)
            indexingOrFailed.remove(id)
            archivedImageText.remove(id)
            storedBytes -= archiveSizes.removeValue(forKey: id) ?? 0
        }
    }

    private func drop(_ ids: Set<String>) {
        discardCachedData(ids)
        disk.async { [storage] in
            do { try storage.delete(.clipboard, ids: Array(ids)) } catch { DatabaseManager.report(error) }
        }
    }

    func setRetention(_ days: Int) {
        guard Self.retentionChoices.contains(days) else { return }
        cleanupRequired = true
        retentionDays = days
        _ = prune()
    }

    func setCapacity(_ megabytes: Int) {
        cleanupRequired = true
        limitMB = megabytes
        if prune() { onArchivePrune?() }
    }

    private var cleanupRequired = true
    private var capacityBytes: Int64 { Int64(limitMB) * HistoryCapacity.bytesPerMB }
    private var lifetime: TimeInterval { Double(retentionDays) * 86_400 }
    private(set) var nextExpiration: Date? {
        didSet { if oldValue != nextExpiration { onExpirationChange?() } }
    }
    var onExpirationChange: (() -> Void)?

    private func rescheduleAfterRemoval(_ record: Record) {
        if nextExpiration == record.time.addingTimeInterval(lifetime) {
            cleanupRequired = true
            prune()
        }
    }

    private func recordArchiveSize(_ bytes: Int64, for id: String) {
        let previous = archiveSizes.updateValue(bytes, forKey: id) ?? 0
        storedBytes += bytes - previous
        if storedBytes > capacityBytes { cleanupRequired = true }
        if prune() { onArchivePrune?() }
    }

    @discardableResult func prune() -> Bool {
        let now = Date()
        guard cleanupRequired || (nextExpiration ?? .distantFuture) <= now else { return false }
        cleanupRequired = false
        let cutoff = now.addingTimeInterval(-lifetime)
        var expired = Set<String>()
        var remaining = storedBytes
        // Apply age before capacity even if the system clock moved backwards since launch.
        for record in records where record.time <= cutoff && !favorites.contains(record.id) {
            expired.insert(record.id)
            remaining -= archiveSizes[record.id] ?? 0
        }
        if remaining > capacityBytes {
            for record in records {
                guard remaining > capacityBytes else { break }
                guard !expired.contains(record.id), !favorites.contains(record.id),
                    let bytes = archiveSizes[record.id], bytes > 0 else { continue }
                expired.insert(record.id)
                remaining -= bytes
            }
        }
        defer {
            nextExpiration = records.lazy.filter { !self.favorites.contains($0.id) }
                .map(\.time).min()?.addingTimeInterval(lifetime)
        }
        guard !expired.isEmpty else { return false }
        let removedBeforeCursor = records.suffix(sequencePosition).filter { expired.contains($0.id) }.count
        records.removeAll { expired.contains($0.id) }
        sequencePosition = min(sequencePosition - removedBeforeCursor, records.count)
        drop(expired)
        return true
    }

    func flush() { disk.sync {} }

    func setRecording(_ value: Bool) {
        guard recording != value else { return }
        lastChange = board.changeCount
        recording = value
        if !value { recentImages.removeAll() }
        resetSequence()
    }

    private func resetSequence() {
        sequencePosition = 0
        generation &+= 1
    }

    @MainActor @discardableResult func poll(frontmost currentApp: @autoclosure () -> NSRunningApplication? = nil) -> Bool {
        guard recording else { return false }
        let changedAt = board.changeCount
        guard lastChange != changedAt else { return false }
        lastChange = changedAt
        resetSequence()
        guard let types = board.types, !types.contains(where: { excluded.contains($0.rawValue) }) else { return true }
        let frontmost = currentApp()
        guard !isExcluded(frontmost?.bundleIdentifier),
            let originals = board.pasteboardItems, !originals.isEmpty, originals.count <= 24,
            let (captured, payload) = capture(
                originals, frontmost: types.contains(.init("com.apple.is-remote-clipboard")) ? nil : frontmost),
            board.changeCount == changedAt
        else { return true }
        var entry = captured
        let identity = Identity(entry, payload: payload)
        let existing = byDigest[identity.digest]
        if let id = existing {
            entry.id = id
            records.removeAll { $0.id == id }
            recentEntries.removeAll { $0.id == id }
            recentImages.removeAll { $0.id == id }
            previews.removeObject(forKey: id as NSString)
        }
        identities[entry.id] = identity
        byDigest[identity.digest] = entry.id
        records.append(entry.record)
        recentEntries.insert(entry, at: 0)
        if recentEntries.count > Self.pageSize { recentEntries.removeLast() }
        let expiration = entry.time.addingTimeInterval(lifetime)
        if expiration < (nextExpiration ?? .distantFuture) { nextExpiration = expiration }
        archive(entry, payload: payload, identity: identity, replacing: existing != nil)
        _ = prune()
        if entry.kind == .image {
            recentImages.append(entry)
            if recentImages.count > 8 { recentImages.removeFirst() }
            startImageIndexing()
        }
        return true
    }

    private func capture(_ originals: [NSPasteboardItem], frontmost: NSRunningApplication?) -> (Entry, Payload)? {
        var items: [Representation] = []
        var consumed = 0
        var wasOversized = false
        var media: Data?
        var mediaKind: Kind?
        var mediaExtension: String?
        var fileURLs: [URL] = []
        var explicitURL: URL?
        var rawText = ""
        let declaredSources = originals.compactMap { $0.string(forType: Self.sourceType) }
        let boardSource = board.string(forType: Self.sourceType)
        guard !isExcluded(boardSource), !declaredSources.contains(where: { isExcluded($0) }) else { return nil }
        let claimedBundle = boardSource ?? declaredSources.first
        var screenshotName: String?

        for original in originals {
            var stored = Representation()
            if screenshotName == nil, let name = original.string(forType: ScreenshotFilename.pasteboardType),
                name.utf8.count <= 234, name.hasSuffix(".png"),
                name.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:").union(.controlCharacters)) == nil
            {
                screenshotName = name
            }
            if let raw = original.string(forType: .fileURL),
                let url = URL(string: raw), url.isFileURL, !url.path.isEmpty
            {
                fileURLs.append(url)
            }
            if explicitURL == nil, let raw = original.string(forType: .URL) { explicitURL = webURL(raw) }
            if rawText.isEmpty, let text = original.string(forType: .string),
                text.utf8.count <= maximumTextBytes
            {
                rawText = text
            }

            // File URLs are references. Never load the entire copied file into memory.
            let types = original.types
            let mediaTypes = types.filter { type in
                guard let uti = UTType(type.rawValue) else { return false }
                return uti.conforms(to: .image) || uti.conforms(to: .movie) || uti.conforms(to: .video)
            }
            let candidates =
                types.filter { type in
                    type == .fileURL || type == .URL || type == .string || richTypes.contains(type.rawValue)
                } + Array(mediaTypes.prefix(4))
            for type in candidates {
                guard let value = original.data(forType: type), !value.isEmpty else { continue }
                let isMedia = mediaTypes.contains(type)
                let limit = isMedia ? Self.maximumEntryBytes : maximumTextBytes
                guard value.count <= limit, consumed + value.count <= Self.maximumEntryBytes else {
                    if isMedia || type == .string { wasOversized = true }
                    continue
                }
                stored[type] = value
                consumed += value.count
                if isMedia, let uti = UTType(type.rawValue) {
                    let kind: Kind = uti.conforms(to: .image) ? .image : .video
                    if media == nil || (kind == .video && mediaKind != .video) {
                        media = value
                        mediaKind = kind
                        mediaExtension = uti.preferredFilenameExtension
                    }
                }
            }
            if !stored.isEmpty { items.append(stored) }
        }

        guard !items.isEmpty else { return nil }
        let firstFile = fileURLs.first
        let link = explicitURL ?? webURL(rawText)
        let isScreenshot =
            originals.count == 1 && mediaKind == .image && firstFile == nil && screenshotName != nil
            && claimedBundle != nil && claimedBundle == Bundle.main.bundleIdentifier
        let kind: Kind
        let title: String
        let text: String
        if let firstFile {
            let type = UTType(filenameExtension: firstFile.pathExtension)
            if type?.conforms(to: .image) == true {
                kind = .image
            } else if type?.conforms(to: .movie) == true || type?.conforms(to: .video) == true {
                kind = .video
            } else {
                kind = .file
            }
            title = firstFile.lastPathComponent + (fileURLs.count > 1 ? " 等 \(fileURLs.count) 个文件" : "")
            text = fileURLs.map { $0.lastPathComponent }.joined(separator: "\n")
        } else if let mediaKind {
            kind = mediaKind
            title = isScreenshot ? (screenshotName ?? "图片") : (mediaKind == .image ? "图片" : "视频")
            text = title
        } else if let link, !wasOversized {
            kind = .link
            text = link.absoluteString
            title = text
            if !items.contains(where: { $0[.string] != nil }), let plain = text.data(using: .utf8) {
                items[0][.string] = plain
            }
        } else {
            guard !wasOversized, !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            kind = .text
            text = rawText
            title = String(rawText.trimmingCharacters(in: .whitespacesAndNewlines).prefix(180))
        }

        let official = claimedBundle.flatMap { bundle in
            isScreenshot ? ("截图与贴图", bundle) : sourceName(bundle).map { ($0, bundle) }
        }
        let name = official?.0 ?? frontmost?.localizedName
        let entry = Entry(
            id: UUID().uuidString, time: Date(), kind: kind, text: text, title: title,
            source: name, sourceBundleID: official?.1 ?? frontmost?.bundleIdentifier,
            sourceApprox: official == nil && name != nil, file: firstFile, containsMedia: media != nil)
        return (entry, Payload(items: items, media: media, mediaExtension: mediaExtension))
    }

    private func sourceName(_ bundleID: String) -> String? {
        guard bundleID.utf8.count < 180, bundleID.contains("."),
            bundleID.utf8.allSatisfy({
                $0 == 45 || $0 == 46 || (48...57).contains($0)
                    || (65...90).contains($0) || (97...122).contains($0)
            }),
            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        else { return nil }
        return (try? url.resourceValues(forKeys: [.localizedNameKey]))?.localizedName.map {
            $0.hasSuffix(".app") ? String($0.dropLast(4)) : $0
        } ?? url.deletingPathExtension().lastPathComponent
    }

    private func webURL(_ text: String) -> URL? {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.utf8.count <= 8_192, !cleaned.contains(where: { $0.isWhitespace }),
            let url = URL(string: cleaned), let scheme = url.scheme?.lowercased(),
            ["http", "https"].contains(scheme), url.host?.isEmpty == false
        else { return nil }
        return url
    }

    func contains(_ id: String) -> Bool { archiveSizes[id] != nil || pendingPayloads[id] != nil }

    @MainActor func fullText(_ entry: Entry) async -> String? {
        let id = entry.id
        guard contains(id) else { return nil }
        guard entry.archivedTextBytes != nil else { return entry.text }
        return await Task.detached(priority: .userInitiated) { [storage] in
            try? storage.access { db in
                try db.rows("SELECT body FROM clipboard_entries WHERE id=?", [id]) { $0.string(0) }.first
            }
        }.value
    }

    func cancelSearch(_ surface: String) { searches.removeValue(forKey: surface)?.cancel() }

    func cachedPage(offset: Int, limit: Int) -> [Entry]? {
        guard offset < count else { return [] }
        let end = offset + min(limit, count - offset)
        guard end <= recentEntries.count else { return nil }
        return Array(recentEntries[offset..<end])
    }

    private static func summary(_ row: Connection.Row, decoder: PropertyListDecoder) throws -> Entry {
        let entry = try decoder.decode(Entry.self, from: row.data(1))
        guard entry.id == row.string(0), UUID(uuidString: entry.id) != nil else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return entry
    }

    private static func readPage(_ db: Connection, favoritesOnly: Bool, offset: Int, limit: Int) throws -> [Entry] {
        let filter = favoritesOnly ? "WHERE favorite=1" : ""
        let decoder = PropertyListDecoder()
        return try db.rows(
            "SELECT id,summary FROM clipboard_entries \(filter) ORDER BY time DESC,rowid DESC LIMIT ? OFFSET ?",
            [limit, offset]
        ) { try summary($0, decoder: decoder) }
    }

    @MainActor func page(
        surface: String, query: String, kinds: Set<String> = [], favoritesOnly: Bool = false, scope: Filters = Filters(),
        offset: Int, limit: Int
    ) async -> ([Entry], Int) {
        cancelSearch(surface)
        if scope.isEmpty, query.isEmpty, !favoritesOnly, let cached = cachedPage(offset: offset, limit: limit) {
            return (cached, count)
        }
        let unfilteredCount = favoritesOnly ? favorites.count : count
        let task = Task.detached(priority: .userInitiated) { [storage, disk] () -> ([Entry], Int) in
            disk.sync {}  // Include copies and favorite changes queued just before this query.
            guard !Task.isCancelled else { return ([], 0) }
            do {
                return try storage.access { db in
                    sqlite3_progress_handler(db.handle, 512, { _ in Task.isCancelled ? 1 : 0 }, nil)
                    defer { sqlite3_progress_handler(db.handle, 0, nil, nil) }
                    if scope.isEmpty, query.isEmpty {
                        let page = try Self.readPage(db, favoritesOnly: favoritesOnly, offset: offset, limit: limit)
                        return (page, unfilteredCount)
                    }
                    var filters = [String]()
                    var parameters = [Any?]()
                    if favoritesOnly { filters.append("favorite=1") }
                    if let source = scope.source {
                        filters.append("c.id IN (SELECT id FROM clipboard_identity WHERE source=?)")
                        parameters.append(source)
                    }
                    if let kind = scope.kind {
                        filters.append("c.kind=?")
                        parameters.append(kind.rawValue)
                    }
                    if let range = scope.dates {
                        filters.append("c.time >= ? AND c.time < ?")
                        parameters += [range.start.timeIntervalSince1970, range.end.timeIntervalSince1970]
                    }
                    if !query.isEmpty {
                        var matches = [
                            "contains_text(c.title,?)", "contains_text(c.body,?)",
                            "(c.kind='image' AND contains_text((SELECT text FROM clipboard_ocr WHERE id=c.id),?))",
                            "(c.kind='image' AND contains_text((SELECT text FROM clipboard_session_ocr WHERE id=c.id),?))",
                        ]
                        parameters += [query, query, query, query]
                        for kind in kinds {
                            matches.append("c.kind=?")
                            parameters.append(kind)
                        }
                        filters.append("(" + matches.joined(separator: " OR ") + ")")
                    }
                    let clause = filters.joined(separator: " AND ")
                    let decoder = PropertyListDecoder()
                    var total = 0
                    // Sort identifiers and dates only. Fetch the larger property lists for this page.
                    let page = try db.rows(
                        """
                        WITH hits AS (
                            SELECT c.rowid AS rid,c.time,COUNT(*) OVER() AS total FROM clipboard_entries c
                            WHERE \(clause) ORDER BY c.time DESC,c.rowid DESC LIMIT ? OFFSET ?
                        )
                        SELECT c.id,c.summary,hits.total FROM hits JOIN clipboard_entries c ON c.rowid=hits.rid
                        ORDER BY hits.time DESC,hits.rid DESC
                        """, parameters + [limit, offset]
                    ) { row in
                        total = Int(row.integer(2))
                        return try Self.summary(row, decoder: decoder)
                    }
                    return (page, total)
                }
            } catch {
                if !Task.isCancelled { DatabaseManager.report(error) }
                return ([], 0)
            }
        }
        searches[surface] = task
        let result = await task.value
        guard !task.isCancelled else { return ([], 0) }
        searches.removeValue(forKey: surface)
        if scope.isEmpty, query.isEmpty, !favoritesOnly, offset == 0, recentEntries.count < result.0.count {
            let first = result.0.prefix(Self.pageSize)
            if first.map(\.id) == records.reversed().prefix(first.count).map(\.id) {
                recentEntries = Array(first)
            }
        }
        return result
    }

    @MainActor @discardableResult
    func setImageSearchActive(_ active: Bool) -> Bool {
        if active != imageSearchActive {
            imageSearchActive = active
            imageBacklog =
                active
                ? records.compactMap {
                    $0.kind == .image && !indexingOrFailed.contains($0.id) && !archivedImageText.contains($0.id)
                        ? $0.id : nil
                } : []
        }
        if active { startImageIndexing() }
        return active && indexingImages
    }

    @MainActor private func startImageIndexing() {
        guard !indexingImages, !recentImages.isEmpty || !imageBacklog.isEmpty else { return }
        indexingImages = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            var publishedAt = Date.distantPast
            var hasNewText = false
            while !self.recentImages.isEmpty || !self.imageBacklog.isEmpty {
                let recent = self.recentImages.popLast()
                guard let id = recent?.id ?? self.imageBacklog.popLast(),
                    !self.indexingOrFailed.contains(id), !self.archivedImageText.contains(id), self.contains(id)
                else { continue }
                let cached = recent ?? self.recentEntries.first { $0.id == id }
                let pending = self.pendingPayloads[id]
                let storage = self.storage
                let indexed = await Task.detached(priority: .utility) { () -> (ImageText, Bool)? in
                    autoreleasepool {
                        guard let original = cached ?? Self.storedSummary(id, storage: storage),
                            let result = Self.readImageText(original, pending: pending, archive: storage)
                        else { return nil }
                        return (result, original.file == nil)
                    }
                }.value
                guard self.contains(id) else { continue }
                self.indexingOrFailed.insert(id)
                guard let (result, persistent) = indexed else { continue }
                self.saveImageText(result, id: id, persistent: persistent)
                hasNewText = hasNewText || !result.text.isEmpty
                if self.imageSearchActive, hasNewText, Date().timeIntervalSince(publishedAt) >= 0.35 {
                    self.publishImageIndex()
                    publishedAt = Date()
                    hasNewText = false
                }
            }
            self.indexingImages = false
            if self.imageSearchActive { self.publishImageIndex() }
        }
    }

    private func publishImageIndex() {
        onImageIndexChange?()
    }

    private static func storedSummary(_ id: String, storage: DatabaseManager) -> Entry? {
        try? storage.access { db in
            try db.rows("SELECT id,summary FROM clipboard_entries WHERE id=?", [id]) {
                try summary($0, decoder: PropertyListDecoder())
            }.first
        }
    }

    private struct ImageText {
        let text: String
        let digest: Data?
    }

    private func saveImageText(_ result: ImageText, id: String, persistent: Bool) {
        let text = result.text
        disk.async { [weak self, storage] in
            do {
                let size = try storage.access { db -> Int64? in
                    try db.transaction {
                        if persistent {
                            try db.run(
                                "INSERT INTO clipboard_ocr(id,text,digest) SELECT id,?,? FROM clipboard_entries WHERE id=?",
                                [text, result.digest, id])
                            try db.run("UPDATE clipboard_entries SET bytes=bytes+? WHERE id=?", [text.utf8.count, id])
                        } else {
                            try db.run(
                                "INSERT OR REPLACE INTO clipboard_session_ocr SELECT id,? FROM clipboard_entries WHERE id=?",
                                [text, id])
                        }
                        return try db.rows("SELECT bytes FROM clipboard_entries WHERE id=?", [id]) { $0.integer(0) }
                            .first
                    }
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self, let size, self.contains(id) else { return }
                    self.archivedImageText.insert(id)
                    self.indexingOrFailed.remove(id)
                    self.recordArchiveSize(size, for: id)
                }
            } catch { DatabaseManager.report(error) }
        }
    }

    private static func readImageText(_ entry: Entry, pending: Payload?, archive: DatabaseManager) -> ImageText? {
        // File references are mutable. Index them only for this session, never by path alone.
        let blocks: [RecognizedTextBlock]
        var digest: Data?
        if let file = entry.file.flatMap(safeLocalFile),
            let found = try? OCRClient.shared.recognizeClipboard(file: file)
        {
            blocks = found
        } else {
            guard let data = (pending ?? readPayload(entry.record, from: archive))?.media else { return nil }
            if entry.file == nil {
                let hash = Data(SHA256.hash(data: data))
                if let text = try? archive.access({ db in
                    try db.rows("SELECT text FROM clipboard_ocr WHERE digest=? LIMIT 1", [hash]) { $0.string(0) }.first
                }) {
                    return ImageText(text: text, digest: hash)
                }
                digest = hash
            }
            guard let found = try? OCRClient.shared.recognizeClipboard(data: data) else { return nil }
            blocks = found
        }
        let text = blocks.map(\.text).joined(separator: " ").split(whereSeparator: \.isWhitespace).joined(
            separator: " ")
        return ImageText(text: String(decoding: text.utf8.prefix(imageTextLimit - 3), as: UTF8.self), digest: digest)
    }

    @discardableResult func setFavorite(_ id: String, enabled: Bool) -> Bool {
        guard contains(id) else { return false }
        cleanupRequired = true
        if enabled { favorites.insert(id) } else { favorites.remove(id) }
        disk.async { [storage] in
            do {
                try storage.access {
                    try $0.run("UPDATE clipboard_entries SET favorite=? WHERE id=?", [enabled ? 1 : 0, id])
                }
            } catch { DatabaseManager.report(error) }
        }
        return true
    }

    func setExcludedApp(_ bundleID: String, enabled: Bool) {
        let id = bundleID.lowercased()
        if enabled { excludedApps.insert(id) } else { excludedApps.remove(id) }
        storage.enqueue { db in
            try db.run(
                enabled
                    ? "INSERT OR IGNORE INTO clipboard_exclusions VALUES(?)"
                    : "DELETE FROM clipboard_exclusions WHERE bundle=?", [id])
        }
    }

    private func isExcluded(_ bundleID: String?) -> Bool {
        bundleID.map { excludedApps.contains($0.lowercased()) } ?? false
    }

    private struct Deleted {
        let entry: Entry
        let payload: Payload
        let identity: Identity
        let saved: Bool
    }
    private var deleted = [Deleted]()
    private var undoExpiry: Task<Void, Never>?
    var canUndoDeletion: Bool { !deleted.isEmpty }

    @discardableResult func remove(_ id: String) throws -> Bool { try removeMany([id]) }

    @discardableResult func removeMany(_ ids: Set<String>) throws -> Bool {
        let targets = records.filter { ids.contains($0.id) }
        guard !targets.isEmpty else { return false }
        // Bound the undo buffer. Deleted data is removed from storage immediately.
        let backup: [Deleted] = try disk.sync {
            var saved = [Deleted]()
            var remaining = 64 * 1024 * 1024
            for record in targets {
                let id = record.id
                guard (archiveSizes[id] ?? 0) <= Int64(remaining),
                      let identity = identities[id], var entry = Self.storedSummary(id, storage: storage),
                      let payload = Self.readPayload(record, from: storage) else { break }
                remaining -= payload.items.reduce(0) { $0 + $1.values.reduce(0) { $0 + $1.count } }
                guard remaining >= 0 else { break }
                if entry.archivedTextBytes != nil {
                    guard let body = try storage.access({ db in
                        try db.rows("SELECT body FROM clipboard_entries WHERE id=?", [id]) { $0.string(0) }.first
                    }) else { break }
                    entry.text = body
                    entry.archivedTextBytes = nil
                }
                saved.append(Deleted(entry: entry, payload: payload, identity: identity, saved: favorites.contains(id)))
            }
            try storage.delete(.clipboard, ids: targets.map(\.id))
            return saved.count == targets.count ? saved : []
        }
        undoExpiry?.cancel()
        deleted = backup
        undoExpiry = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            self?.deleted = []
            self?.onArchivePrune?()
        }
        records.removeAll { ids.contains($0.id) }
        discardCachedData(ids)
        cleanupRequired = true
        resetSequence()
        return true
    }

    func undoDeletion() -> Int {
        undoExpiry?.cancel()
        let snapshot = deleted
        deleted = []
        var count = 0
        for item in snapshot {
            let entry = item.entry
            if let existing = byDigest[item.identity.digest] {
                if item.saved { setFavorite(existing, enabled: true) }
                continue
            }
            records.append(entry.record)
            identities[entry.id] = item.identity
            byDigest[item.identity.digest] = entry.id
            archive(entry, payload: item.payload, identity: item.identity, replacing: false)
            if item.saved { setFavorite(entry.id, enabled: true) }
            count += 1
        }
        records.sort { $0.time < $1.time }
        recentEntries.removeAll()
        cleanupRequired = true
        resetSequence()
        return count
    }

    func next() -> Record? {
        guard sequencePosition < count else { return nil }
        return records[count - 1 - sequencePosition]
    }

    func advance(generation expected: Int) {
        if generation == expected && sequencePosition < count { sequencePosition += 1 }
    }

    func dragItem(_ entry: Entry) -> NSPasteboardWriting? {
        guard recording, contains(entry.id) else { return nil }
        if let file = entry.file { return file as NSURL }
        guard let payload = pendingPayloads[entry.id] ?? Self.readPayload(entry.record, from: storage) else { return nil }
        let item = NSPasteboardItem()
        for (type, data) in payload.items.first ?? [:] { item.setData(data, forType: type) }
        return item
    }

    struct PreparedCopy {
        fileprivate let id: String
        fileprivate let items: [Representation]
        fileprivate let change: Int
    }

    @MainActor func prepare(_ entry: Record, plainText: Bool = false) async -> PreparedCopy? {
        guard contains(entry.id) else { return nil }
        let change = board.changeCount
        let payload: Payload?
        if let pending = pendingPayloads[entry.id] {
            payload = pending
        } else {
            payload = await Task.detached(priority: .userInitiated) { [storage] in
                Self.readPayload(entry, from: storage)
            }.value
        }
        guard let payload, !Task.isCancelled else { return nil }
        if plainText {
            guard entry.kind == .text || entry.kind == .link else { return nil }
            let parts = payload.items.compactMap { fields -> String? in
                let item = NSPasteboardItem()
                for type in [NSPasteboard.PasteboardType.string, .URL] {
                    if let data = fields[type], item.setData(data, forType: type), let text = item.string(forType: type) {
                        return text
                    }
                }
                return nil
            }
            guard !parts.isEmpty else { return nil }
            return PreparedCopy(id: entry.id, items: [[.string: Data(parts.joined(separator: "\n").utf8)]], change: change)
        }
        return PreparedCopy(id: entry.id, items: payload.items, change: change)
    }

    @MainActor func put(_ payload: PreparedCopy?) -> Bool {
        guard let payload, contains(payload.id), board.changeCount == payload.change else { return false }
        let restored: [NSPasteboardItem] = payload.items.compactMap { representation in
            let item = NSPasteboardItem()
            var okay = false
            for (type, data) in representation { okay = item.setData(data, forType: type) || okay }
            return okay ? item : nil
        }
        guard !restored.isEmpty, board.changeCount == payload.change else { return false }
        board.clearContents()
        let result = board.writeObjects(restored)
        lastChange = board.changeCount
        return result
    }

    func clear(completion: @escaping (String?) -> Void) {
        undoExpiry?.cancel()
        deleted = []
        records.removeAll()
        recentEntries.removeAll()
        pendingPayloads.removeAll()
        indexingOrFailed.removeAll()
        archivedImageText.removeAll()
        archiveSizes.removeAll()
        identities.removeAll()
        byDigest.removeAll()
        storedBytes = 0
        nextExpiration = nil
        favorites.removeAll()
        previews.removeAllObjects()
        recentImages.removeAll()
        imageBacklog.removeAll()
        lastChange = board.changeCount
        resetSequence()
        disk.async { [storage] in
            let error: String?
            do {
                try storage.delete(.clipboard)
                error = nil
            } catch let failure {
                error = failure.localizedDescription
            }
            DispatchQueue.main.async { completion(error) }
        }
    }

    final class MediaDetails {
        var width: Int?
        var height: Int?
        var bytes: Int?
        var duration: Double?
        var thumbnail: CGImage?
    }

    // Load the payload and open one image source / video asset for both metadata and preview.
    @MainActor func preview(_ original: Entry) async -> MediaDetails? {
        let id = original.id
        guard contains(id) else { return nil }
        if let cached = previews.object(forKey: id as NSString) { return cached }
        let pending = pendingPayloads[id]
        let work = Task.detached(priority: .userInitiated) { [storage] in
            await Self.readDetails(original, pending: pending, archive: storage)
        }
        let detail = await withTaskCancellationHandler(operation: { await work.value }, onCancel: { work.cancel() })
        guard !Task.isCancelled, contains(id) else { return nil }
        let cost = detail.thumbnail.map { $0.bytesPerRow * $0.height } ?? 0
        previews.setObject(detail, forKey: id as NSString, cost: cost)
        return detail
    }

    private static func readDetails(_ entry: Entry, pending: Payload?, archive: DatabaseManager) async -> MediaDetails {
        lazy var payload = pending ?? Self.readPayload(entry.record, from: archive)
        let local = entry.file.flatMap(safeLocalFile)
        let localBytes = local.flatMap { (try? $0.resourceValues(forKeys: [.fileSizeKey]))?.fileSize }
        let detail = MediaDetails()
        detail.bytes = localBytes
        if localBytes == nil, entry.kind == .image || entry.kind == .video { detail.bytes = payload?.media?.count }
        switch entry.kind {
        case .image:
            let source =
                local.flatMap { CGImageSourceCreateWithURL($0 as CFURL, nil) }
                ?? payload?.media.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }
            let props = source.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) } as? [CFString: Any]
            let width = (props?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue
            let height = (props?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
            let orientation = (props?[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
            let rotated = (5...8).contains(orientation)
            detail.width = rotated ? height : width
            detail.height = rotated ? width : height
            guard let source, !Task.isCancelled else { return detail }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 640,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            detail.thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        case .video:
            guard !Task.isCancelled else { return detail }
            let url: URL
            if let local {
                url = local
            } else {
                guard let data = payload?.media,
                    let file = AppStorage.writeTemporaryVideo(
                        data, in: archive.media, fileExtension: payload?.mediaExtension ?? "mov"
                    )
                else { return detail }
                url = file
            }
            defer { if local == nil { try? FileManager.default.removeItem(at: url) } }
            let asset = AVURLAsset(url: url)
            if let seconds = (try? await asset.load(.duration))?.seconds, seconds.isFinite, seconds >= 0 {
                detail.duration = seconds
            }
            if let track = (try? await asset.loadTracks(withMediaType: .video))?.first,
                let natural = try? await track.load(.naturalSize)
            {
                let transform = (try? await track.load(.preferredTransform)) ?? .identity
                let rect = CGRect(origin: .zero, size: natural).applying(transform).standardized
                if rect.width.isFinite && rect.height.isFinite,
                    rect.width > 0, rect.height > 0, rect.width <= 100_000, rect.height <= 100_000
                {
                    detail.width = Int(rect.width.rounded())
                    detail.height = Int(rect.height.rounded())
                }
            }
            guard !Task.isCancelled else { return detail }
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 640, height: 400)
            detail.thumbnail = try? await generator.image(at: .zero).image
        case .text, .link:
            detail.bytes = entry.archivedTextBytes ?? entry.text.utf8.count
        case .file:
            break
        }
        return detail
    }

    // Avoid trying to preview directories, playlists, or special device paths via AVFoundation.
    private static func safeLocalFile(_ url: URL) -> URL? {
        guard url.isFileURL, (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else {
            return nil
        }
        return url
    }
}

extension ClipboardHistory {
    /// Transient data for a user-invoked action. Never creates an archive or indexes an external selection.
    struct ActionContent {
        var text: String = ""
        var media: Data?
        var files: [URL] = []
        var isImage = false
    }

    private static func actionContent(_ entry: Entry, payload: Payload?, text: String) -> ActionContent {
        let urls = payload?.items.compactMap { fields -> URL? in
            guard let data = fields[.fileURL], let raw = String(data: data, encoding: .utf8),
                  let url = URL(string: raw), url.isFileURL else { return nil }
            return url
        } ?? []
        return ActionContent(text: text, media: entry.kind == .image ? payload?.media : nil,
                             files: urls.isEmpty ? [entry.file].compactMap { $0 } : urls,
                             isImage: entry.kind == .image && urls.count <= 1)
    }

    @MainActor func actionContent(for entry: Entry) async -> ActionContent? {
        guard let text = await fullText(entry), contains(entry.id) else { return nil }
        let payload: Payload?
        if entry.file == nil && entry.containsMedia != true {
            payload = nil
        } else if let pending = pendingPayloads[entry.id] {
            payload = pending
        } else {
            payload = await Task.detached(priority: .userInitiated) { [storage] in
                Self.readPayload(entry.record, from: storage)
            }.value
        }
        guard contains(entry.id), !Task.isCancelled else { return nil }
        return Self.actionContent(entry, payload: payload, text: text)
    }

    // Commands need only the current plain text. Do not load file or image representations.
    @MainActor func developerText() -> String? {
        let start = board.changeCount
        guard let items = board.pasteboardItems, items.count == 1, let item = items.first,
              !item.types.contains(where: { excluded.contains($0.rawValue) || $0 == .fileURL }),
              !isExcluded(item.string(forType: Self.sourceType)),
              let text = item.string(forType: .string) ?? item.string(forType: .URL),
              board.changeCount == start, !text.isEmpty else { return nil }
        return text
    }

    @MainActor func currentActionContent(frontmost: NSRunningApplication?) -> ActionContent? {
        let start = board.changeCount
        guard let types = board.types, !types.contains(where: { excluded.contains($0.rawValue) }),
              !isExcluded(frontmost?.bundleIdentifier),
              let originals = board.pasteboardItems, !originals.isEmpty, originals.count <= 24,
              let (entry, payload) = capture(originals, frontmost: frontmost), board.changeCount == start else { return nil }
        return Self.actionContent(entry, payload: payload, text: entry.text)
    }

    @MainActor func temporaryCopyBackup() -> [NSPasteboardItem]? {
        let initial = board.changeCount
        let originals = board.pasteboardItems ?? []
        guard originals.count <= 24 else { return nil }
        var copies: [NSPasteboardItem] = []
        var size = 0
        for item in originals {
            guard !item.types.contains(where: { excluded.contains($0.rawValue) }) else { return nil }
            let backup = NSPasteboardItem()
            for type in item.types {
                guard let data = item.data(forType: type) else { return nil }
                size += data.count
                guard size <= Self.maximumEntryBytes, backup.setData(data, forType: type) else { return nil }
            }
            copies.append(backup)
        }
        return initial == board.changeCount ? copies : nil
    }

    @MainActor func restoreTemporaryCopy(_ backup: [NSPasteboardItem], change: Int) {
        guard board.changeCount == change else { return }
        board.clearContents()
        if !backup.isEmpty { board.writeObjects(backup) }
        lastChange = board.changeCount
    }

    @MainActor func writeActionResult(_ data: Data, type: NSPasteboard.PasteboardType, remember: Bool) -> Bool {
        board.clearContents()
        let success = board.setData(data, forType: type)
        if !remember { lastChange = board.changeCount }
        return success
    }
}
