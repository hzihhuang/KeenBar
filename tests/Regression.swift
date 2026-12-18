import AppKit
import Foundation

@main struct Regression {
    static var count = 0
    static func check(_ condition: Bool, _ reason: String) {
        guard condition else { fatalError("FAILED: \(reason)") }
        count += 1
    }

    @MainActor static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "qilan-regression-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = FileManager.default
        let mediaRoot = root.appendingPathComponent("Media")
        try files.createDirectory(at: mediaRoot, withIntermediateDirectories: true)
        let kept = mediaRoot.appendingPathComponent("unrelated.txt")
        try Data("keep".utf8).write(to: kept)
        let orphan = mediaRoot.appendingPathComponent(UUID().uuidString)
        try Data([1]).write(to: orphan)
        let pending = mediaRoot.appendingPathComponent(".pending-" + UUID().uuidString)
        try files.createDirectory(at: pending, withIntermediateDirectories: false)
        guard let temp = AppStorage.writeTemporaryVideo(Data([1, 2, 3]), in: mediaRoot, fileExtension: "mov")
        else { fatalError("Test preview") }
        let db = try DatabaseManager(root: root)
        check(!files.fileExists(atPath: orphan.path) && !files.fileExists(atPath: pending.path), "interrupted archive")
        check(files.fileExists(atPath: kept.path) && !files.fileExists(atPath: temp.path), "preview cleanup")
        check((try? DatabaseManager(root: root)) == nil, "exclusive writer")
        let linkRoot = root.appendingPathComponent("linked")
        try files.createDirectory(at: linkRoot, withIntermediateDirectories: false)
        try files.createSymbolicLink(
            at: linkRoot.appendingPathComponent(DatabaseManager.fileName), withDestinationURL: kept)
        check(
            (try? DatabaseManager(root: linkRoot)) == nil && files.contents(atPath: kept.path) == Data("keep".utf8),
            "database symlink")
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let settings = try SettingsStore(db)
        settings.set(true, forKey: "recording")
        settings.set("深色", forKey: "theme")
        settings.set(200, forKey: "limit")
        settings.set(Data([1, 2, 3]), forKey: "hotkeys")
        settings.set(["a", "b"], forKey: "disabled")
        ScreenshotSaveSettings(defaults: settings).save(to: settings)
        db.flush()
        let copy = try SettingsStore(db)
        check(copy.bool(forKey: "recording") && copy.string(forKey: "theme") == "深色", "settings")
        check(copy.integer(forKey: "limit") == 200 && copy.data(forKey: "hotkeys") == Data([1, 2, 3]), "numeric/data")
        check(copy.stringArray(forKey: "disabled") == ["a", "b"], "arrays")
        check(ScreenshotSaveSettings(defaults: copy).quality == 80, "save settings")
        let samples = [
            "1 + (3 × -2)": "-5", "1÷3": "0.333333333333333", "1+2*3": "7", "32px": "2rem", "2em": "32px",
            "10vw": "144px", "10vh": "90px", "2rem转px @ 10px": "20px", "2.5em -> rem": "2.5rem",
            "1.2 - .5": "0.7", "1e3px": "62.5rem", "0.1+0.2": "0.3", "1/1000000": "0.000001",
            "2^10": "1024", "sqrt(144)": "12", "200*15%": "30", "1024MB": "1GB", "2h30m": "9000秒",
            "200打8折": "160", "0xFF": "255", "1%3": "1", "45%20": "5", "7 ％ 3": "1", "-7%3": "-1", "5.5 % 2": "1.5",
            "2+8%3*4": "10", "18/3%4": "2", "(4+3)%5": "2",
        ]
        for (query, value) in samples { check(Calculator.calculate(query)?.value == value, query) }
        for invalid in ["", "5", "1 / 0", "7%0", "5%(2-2)", "sqrt(-1)", "1+", "2 3", "128d", "1e", "()", "(12", "1 2 + 4", "3rem→em@5px"] {
            check(Calculator.calculate(invalid) == nil, "invalid " + invalid)
        }
        check(Calculator.calculate("32px", disabled: ["units"]) == nil, "units disabled")
        check(Calculator.calculate("32px", bases: ["em": 8], target: "em")?.value == "4em", "custom unit")
        check(Calculator.calculate("2+2", disabled: ["arithmetic"]) == nil, "arithmetic disabled")
        check(
            ScreenshotFilename.pattern("../{date}") == nil && ScreenshotFilename.pattern("{date}_{width}") != nil,
            "filename")
        check(
            HistoryCapacity.overflow(sizes: ["a": 30_000_000, "b": 25_000_000], limitMB: 50, oldestFirst: ["a", "b"])
                == ["a"], "limits")

        let clips = try ClipboardHistory(board, storage: db)
        clips.setRecording(true)
        for text in ["A", "B", "A", "A"] {
            board.clearContents()
            board.setString(text, forType: .string)
            check(clips.poll(), "new change")
        }
        check(clips.recentEntries.map(\.text) == ["A", "B"], "repeated copies move to the front")
        let initial = clips.generation
        clips.advance(generation: initial)
        check(clips.next()?.id == clips.recentEntries[1].id, "next")
        let body = String(repeating: "超长文本 ", count: 500) + "END-tail"
        board.clearContents()
        board.setString(body, forType: .string)
        board.setData(Data("html".utf8), forType: .html)
        clips.poll()
        clips.advance(generation: initial)
        let id = clips.recentEntries[0].id
        check(clips.next()?.id == id && clips.recentEntries[0].text == body, "generation reset")
        clips.setFavorite(id, enabled: true)
        clips.setExcludedApp("com.test.password", enabled: true)
        board.clearContents()
        board.setString("excluded", forType: .string)
        board.setString("com.test.password", forType: .init("org.nspasteboard.source"))
        clips.poll()
        check(clips.count == 3, "excluded source")
        board.clearContents()
        board.setString("private", forType: .string)
        board.setString("yes", forType: .init("org.nspasteboard.ConcealedType"))
        clips.poll()
        check(clips.count == 3, "concealed")
        clips.flush()
        db.close()
        try db.reopen()
        let restored = try ClipboardHistory(board, storage: db)
        restored.setRecording(true)
        check(restored.count == 3 && restored.recentEntries[0].text != body, "restore compact")
        check(
            restored.favorites.contains(id) && restored.excludedApps.contains("com.test.password"), "restore favorites")
        check(await restored.fullText(restored.recentEntries[0]) == body, "restore body")
        check(
            restored.put(await restored.prepare(restored.recentEntries[0].record)) && board.string(forType: .string) == body
                && board.data(forType: .html) == Data("html".utf8), "restore formats")
        check(!restored.poll(), "ignore own paste")
        let stale = await restored.prepare(restored.recentEntries[0].record)
        board.clearContents()
        board.setString("new", forType: .string)
        check(!restored.put(stale) && board.string(forType: .string) == "new", "keep newer copy")
        for term in ["长文", "end-TAIL", "长"] {
            let page = await restored.page(surface: "test", query: term, favoritesOnly: true, offset: 0, limit: 10)
            check(page.1 == 1 && page.0.first?.id == id, "search " + term)
        }
        let paging = await restored.page(surface: "test", query: "a", offset: 1, limit: 1)
        check(paging.0.count == 1 && paging.1 == 2, "pagination")
        try db.access { sql in
            try sql.run("UPDATE clipboard_entries SET bytes=60000000 WHERE id=?", [id])
        }
        let bounded = try ClipboardHistory(board, storage: db, limitMB: 50)
        bounded.flush()
        check(bounded.recentEntries.map(\.id) == [id] && bounded.count == 1, "favorite protection")
        bounded.setFavorite(id, enabled: false)
        bounded.prune()
        bounded.flush()
        check(bounded.count == 0 && bounded.nextExpiration == nil, "unfavorite prune")
        let context = CGContext(
            data: nil, width: 120, height: 80, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0, green: 0.4, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 120, height: 80))
        let image = context.makeImage()!
        let pixelRect = CGRect(x: 3, y: 4, width: 40, height: 30)
        let shot = ScreenshotHistory.Entry(
            image: image.cropping(to: pixelRect)!, size: pixelRect.size,
            recall: ScreenshotRecall(
                source: image, logicalSize: CGSize(width: 120, height: 80), pixels: pixelRect, patch: nil,
                fillsScreen: true))
        let shots = try ScreenshotHistory(database: db, retentionDays: 7)
        shots.remember(shot)
        shots.flush()
        let rebuilt = try ScreenshotHistory(database: db, retentionDays: 7)
        let recall = await rebuilt.neighbor(of: nil, step: -1, fromNewestWhenMissing: true)
        check(recall?.image.width == 40 && recall?.recall?.source.height == 80, "screenshot restore")
        bounded.setRecording(true)
        board.clearContents()
        let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
        board.setData(png, forType: .png)
        bounded.poll()
        bounded.flush()
        let media = try ClipboardHistory(board, storage: db)
        let item = media.recentEntries[0]
        let key = item.id
        check(FileManager.default.fileExists(atPath: db.asset(key).path), "media exists")
        check(media.put(await media.prepare(item.record)) && board.data(forType: .png) == png, "image restore")
        let preview = await media.preview(item)
        check(preview?.thumbnail?.width == 120 && preview?.height == 80 && preview?.bytes == png.count, "image preview")
        check(await media.preview(item) === preview, "bounded preview reuse")
        media.releasePreviewCaches()
        check(await media.preview(item) !== preview, "release preview")
        try db.access { try $0.run("INSERT INTO clipboard_ocr(id,text) VALUES(?,?)", [key, "截图搜索"]) }
        let found = await media.page(surface: "test", query: "图搜", offset: 0, limit: 1)
        check(found.0.first?.id == key, "OCR index")
        let failure = await withCheckedContinuation { resume in media.clear { resume.resume(returning: $0) } }
        check(failure == nil && !FileManager.default.fileExists(atPath: db.asset(key).path), "delete media")
        check(FileManager.default.fileExists(atPath: db.asset(shot.id.uuidString).path), "maintain shots")
        check(try db.access { try $0.rows("SELECT id FROM clipboard_ocr") { $0.string(0) }.isEmpty }, "OCR cascade")
        let removed = await withCheckedContinuation { resume in rebuilt.clear { resume.resume(returning: $0) } }
        check(rebuilt.nextExpiration == nil && media.nextExpiration == nil, "no idle expiration after clear")
        check(
            removed == nil && !FileManager.default.fileExists(atPath: db.asset(shot.id.uuidString).path),
            "delete screenshot")
        try db.access { sql in
            try sql.transaction {
                for i in 0..<10000 {
                    let text = "中文记录 \(i)"
                    let record = ClipboardHistory.Entry(
                        id: UUID().uuidString, time: Date().addingTimeInterval(i < 2 ? -172800 : 0), kind: .text,
                        text: text, title: text,
                        source: nil, sourceBundleID: nil, sourceApprox: false, file: nil, containsMedia: false)
                    try sql.run(
                        "INSERT INTO clipboard_entries(id,time,kind,summary,title,body,bytes) VALUES(?,?,?,?,?,?,?)",
                        [
                            record.id, record.time.timeIntervalSince1970, "text",
                            try PropertyListEncoder().encode(record), text, text, 256,
                        ])
                }
            }
        }
        let start = Date()
        let many = try ClipboardHistory(board, storage: db)
        print("10k restore (ms)", Date().timeIntervalSince(start) * 1000)
        for term in ["记录 999", "中", "no-match"] {
            let tick = Date()
            let page = await many.page(surface: "test", query: term, offset: 0, limit: 50)
            print("10k query", term, page.1, "(ms)", Date().timeIntervalSince(tick) * 1000)
            check(page.1 == (term == "中" ? 10000 : term == "no-match" ? 0 : 11), "10k query")
        }
        check(many.count == 10000 && many.recentEntries.count == 50, "only the first page is resident")
        let second = await many.page(surface: "test", query: "", offset: 50, limit: 50)
        check(second.0.count == 50 && second.1 == 10000, "unfiltered second page")
        for _ in 0..<50 { many.advance(generation: many.generation) }
        check(many.next()?.id == second.0.first?.id, "sequential paste across pages")
        let last = await many.page(surface: "test", query: "", offset: 9998, limit: 50)
        check(last.0.count == 2 && last.1 == 10000, "partial last page")
        let lastID = last.0[1].id
        let selected = last.0[0]
        many.setFavorite(lastID, enabled: true)
        let saved = await many.page(surface: "test", query: "", favoritesOnly: true, offset: 0, limit: 50)
        check(saved.1 == 1 && saved.0.first?.id == lastID, "favorite outside the recent page")
        many.flush()
        let expired = try ClipboardHistory(board, storage: db, retentionDays: 1)
        expired.flush()
        check(expired.contains(lastID) && !expired.contains(selected.id), "retention with favorites")
        check(try expired.remove(lastID) && !expired.contains(lastID), "single delete")
        let after = try ClipboardHistory(board, storage: db)
        check(after.count == 9998, "retention persisted")
        check(try db.access { try $0.rows("PRAGMA foreign_key_check") { $0.string(0) }.isEmpty }, "foreign keys")
        check(try db.access { try $0.rows("PRAGMA integrity_check") { $0.string(0) }.first == "ok" }, "integrity")
        db.close()
        print("PASS: \(count) native assertions")
    }
}
