import AppKit

// Only reached with --ui-test, a private pasteboard, a private data root and a throwaway fixture.
extension AppDelegate {
    func runUITests() {
        guard let fixture, fixture.id.hasPrefix("local.study.qilan.fixture.") else { finishTest("Missing test target") }
        print("init", Date().timeIntervalSince(startTime) * 1000, "ms, footprint MiB", processFootprint())
        DispatchQueue.main.asyncAfter(deadline: .now() + 45) { self.finishTest("Native tests timed out") }
        Task { @MainActor in
            record(true)
            localPasteboard.clearContents()
            localPasteboard.setString("启览集成测试", forType: .string)
            sampleClipboard()
            guard
                let key = Shortcut(["code": "KeyJ", "control": true, "option": true, "shift": true, "command": true]),
                register("#clipboard", key)
            else { finishTest("Shortcut unavailable") }
            for page in ["launcher", "launcher", "clipboard", "clipboard"] {
                let tick = Date()
                if page == "clipboard" {
                    guard hotkeys?.sendTestEvent("#clipboard", pressed: true) == true,
                        hotkeys?.sendTestEvent("#clipboard", pressed: false) == true
                    else { finishTest("Hotkey event failed") }
                } else {
                    show(page)
                }
                guard let view = palette, let panel = clipboardWindow, panel.isVisible else {
                    finishTest("Missing panel")
                }
                panel.displayIfNeeded()
                print("ready", page, Date().timeIntervalSince(tick) * 1000, "ms")
                try? await Task.sleep(for: .milliseconds(450))
                if page == "clipboard" {
                    guard view.selection?.text == "启览集成测试" else { finishTest("Clipboard contents") }
                    view.copySelected()
                    await view.copyTask?.value
                    guard localPasteboard.string(forType: .string) == "启览集成测试" else { finishTest("Copy") }
                }
                snapshot(view, name: page)
                print(page, "process footprint MiB", processFootprint())
                hideClipboard()
                guard !panel.isVisible, view.clips.isEmpty, view.search.stringValue.isEmpty else {
                    finishTest("Release")
                }
            }
            if CommandLine.arguments.contains("--metrics") {
                await measureReopening()
                finishTest()
            }
            guard let view = palette else { finishTest("Missing palette") }
            show("launcher")
            for (query, title) in [("截屏", "区域截图"), ("拾色", "屏幕吸色"), ("favorites", "剪贴板收藏")] {
                view.search.stringValue = query
                view.update(newQuery: true)
                guard case .command(_, let found, _) = view.current, found == title else {
                    let matches = view.rows.prefix(3).compactMap(\.launchID).joined(separator: ", ")
                    finishTest("Command search \(query): expected \(title), selected \(view.table.selectedRow), results [\(matches)]")
                }
            }
            defaults.set(true, forKey: "calculatorEnabled")
            view.search.stringValue = "32px"
            view.update(newQuery: true)
            view.activate()
            guard localPasteboard.string(forType: .string) == "2rem" else { finishTest("Calculator") }
            hideClipboard()
            show("clipboard")
            guard let selected = view.selection, selected.text == "2rem" else { finishTest("History refresh") }
            history.setFavorite(selected.id, enabled: true)
            view.showManagement(favorites: true)
            await view.queryTask?.value
            guard view.clips.count == 1, view.selection?.id == selected.id else { finishTest("Favorites") }
            view.search.stringValue = "启览"
            view.filter.selectedSegment = 0
            view.filterChanged()
            await view.queryTask?.value
            guard view.clips.count == 1, view.selection?.text == "启览集成测试" else { finishTest("Chinese search") }
            view.layoutSubtreeIfNeeded()
            guard let row = view.table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? PaletteCell else {
                finishTest("Management row")
            }
            snapshot(view, name: "管理")
            view.copyManagedItem(row.copyItem)
            await view.copyTask?.value
            guard localPasteboard.string(forType: .string) == "启览集成测试" else { finishTest("Management copy") }
            view.goBack()
            view.move(1)
            guard view.selection?.text == "启览集成测试" else { finishTest("Selection") }
            hideClipboard()
            do {
                var options = FinderOptions()
                options.copyPath = false
                try saveFinderOptions(options)
                guard try finderOptions().copyPath == false else { finishTest("Finder settings") }
                try saveFinderOptions(FinderOptions())
            } catch { finishTest("Menu settings") }
            show("settings")
            for page in SettingsSection.allCases {
                select(page)
                try? await Task.sleep(for: .milliseconds(320))
                guard let view = window?.contentView else { finishTest("Settings") }
                snapshot(view, name: page.rawValue)
            }
            guard apps.contains(where: { $0.id == fixture.id }) else { finishTest("Discovery") }
            window?.close()
            await testOCR()
            verifyAppHotkeyToggle()
        }
    }

    private func measureReopening() async {
        for name in ["launcher", "clipboard"] {
            var samples = [Double]()
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(90))
                let start = ProcessInfo.processInfo.systemUptime
                show(name)
                guard let panel = clipboardWindow, panel.isVisible else { finishTest("Reopen") }
                panel.displayIfNeeded()
                samples.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
                try? await Task.sleep(for: .milliseconds(120))
                hideClipboard()
            }
            samples.sort()
            print(name, "20 warm opens (ms) median", (samples[9] + samples[10]) / 2, "p95", samples[18])
        }
        let released = { [weak lastView = palette] in lastView == nil }
        try? await Task.sleep(for: .seconds(9))
        guard palette == nil, released(), clipboardWindow == nil else { finishTest("Idle window release") }
        print("idle main process footprint MiB", processFootprint())
    }

    private func testOCR() async {
        let rect = NSRect(x: 0, y: 0, width: 640, height: 150)
        let image = NSImage(size: rect.size)
        image.lockFocus()
        NSColor.white.setFill()
        rect.fill()
        ("QILAN 2026" as NSString).draw(
            at: NSPoint(x: 48, y: 24),
            withAttributes: [.font: NSFont.boldSystemFont(ofSize: 82), .foregroundColor: NSColor.black])
        image.unlockFocus()
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
            let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
        else { finishTest("Synthetic image") }
        // Exercise the actual crop-to-pin pipeline on an offscreen, synthetic display.
        let bounds = NSRect(x: 0, y: 0, width: 1024, height: 640)
        let panel = NSPanel(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false
        let canvas = ScreenshotCanvas(frame: bounds, image: cg, defaults: defaults)
        panel.contentView = canvas
        let pixels = CGRect(x: 32, y: 16, width: 320, height: 96)
        let recall = ScreenshotRecall(source: cg, logicalSize: rect.size, pixels: pixels, patch: nil, fillsScreen: true)
        var pinned = false
        canvas.onOutput = { action, output, _, _, saved in
            pinned = action == .pin && output.width == 320 && output.height == 96 && saved?.pixels == pixels
        }
        canvas.showHistory(image: cg.cropping(to: pixels)!, size: pixels.size, recall: recall)
        canvas.pinSelectedImage()
        guard pinned && canvas.isUnmodifiedHistoryImage else { finishTest("Screenshot selection and pin") }
        canvas.restoreLive()
        panel.close()
        do {
            let blocks = try await Task.detached { try RecognizedTextBlock.recognize(in: cg) }.value
            guard blocks.contains(where: { $0.text.contains("2026") && !$0.bounds.isEmpty }) else {
                finishTest("Screenshot OCR")
            }
            for _ in 1...2 {
                localPasteboard.clearContents()
                localPasteboard.setData(png, forType: .png)
                sampleClipboard()
                let until = Date().addingTimeInterval(10)
                while history.setImageSearchActive(true) {
                    guard Date() < until else { finishTest("Clipboard OCR timed out") }
                    try await Task.sleep(for: .milliseconds(100))
                }
                let page = await history.page(surface: "test", query: "2026", offset: 0, limit: 10)
                guard page.1 == 1 else { finishTest("Clipboard OCR search") }
            }
            history.setImageSearchActive(false)
            let copies = try database.access { db in
                try db.rows("SELECT COUNT(*) FROM clipboard_ocr GROUP BY digest HAVING digest IS NOT NULL") {
                    $0.integer(0)
                }
            }
            guard copies == [1] else { finishTest("Repeated image index") }
            print("PASS: screenshot Vision recognition and repeated clipboard image search")
        } catch { finishTest("OCR: " + error.localizedDescription) }
    }

    func snapshot(_ view: NSView, name: String) {
        guard let target = ProcessInfo.processInfo.environment["QILAN_TEST_SNAPSHOTS"],
            let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let file = URL(fileURLWithPath: target).appendingPathComponent(name + ".png")
        try? bitmap.representation(using: .png, properties: [:])?.write(to: file)
    }

    func finishTest(_ failure: String? = nil) -> Never {
        if let fixture, fixture.id.hasPrefix("local.study.qilan.fixture.") {
            NSRunningApplication.runningApplications(withBundleIdentifier: fixture.id).forEach { _ = $0.terminate() }
        }
        history.flush()
        screenshotHistory.flush()
        database.close()
        if testing {
            localPasteboard.releaseGlobally()
            try? FileManager.default.removeItem(at: database.root)
        }
        if let failure {
            NSLog("FAIL: %@", failure)
            exit(1)
        }
        if CommandLine.arguments.contains("--metrics") {
            print("PASS: reopen and idle release")
        } else {
            print("PASS: native settings, clipboard, search, shortcuts, reopen and real app toggle")
        }
        exit(0)
    }

    private func verifyAppHotkeyToggle() {
        guard let fixture,
            let key = Shortcut(["code": "KeyG", "control": true, "option": true, "shift": true, "command": true]),
            register(fixture.id, key), hotkeys?.sendTestEvent(fixture.id, pressed: true) == true,
            hotkeys?.sendTestEvent(fixture.id, pressed: false) == true
        else {
            finishTest("Cannot register or dispatch test app shortcut")
        }
        checkToggle(fixture, phase: 0, until: Date().addingTimeInterval(5))
    }

    private func checkToggle(_ fixture: InstalledApp, phase: Int, until: Date) {
        let foreground = NSWorkspace.shared.frontmostApplication
        let isForeground = isMatch(foreground, for: fixture) && foreground?.isHidden == false
        let reached: Bool
        switch phase {
        case 0: reached = isForeground
        case 1: reached = testFixtureProcess?.isHidden == true && !isForeground
        default: reached = isForeground && foreground?.processIdentifier == testFixtureProcess?.processIdentifier
        }
        if reached {
            if phase == 2 { finishTest() }
            if phase == 0 { testFixtureProcess = foreground }
            guard hotkeys?.sendTestEvent(fixture.id, pressed: true) == true,
                hotkeys?.sendTestEvent(fixture.id, pressed: false) == true
            else {
                finishTest("Cannot dispatch toggle event")
            }
            checkToggle(fixture, phase: phase + 1, until: Date().addingTimeInterval(5))
        } else if Date() >= until {
            finishTest("Native app toggle did not reach phase " + String(phase))
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                self.checkToggle(fixture, phase: phase, until: until)
            }
        }
    }

    private func processFootprint() -> String {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { raw in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), raw, &count)
            }
        }
        guard result == KERN_SUCCESS else { return "未知" }
        return String(format: "%.1f", Double(info.phys_footprint) / 1_048_576)
    }

}
