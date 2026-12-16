import AppKit

@MainActor
enum FileActionTest {
    private final class Probe: @unchecked Sendable {
        let blocked: URL
        let gate = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var started = false
        init(_ blocked: URL) { self.blocked = blocked }
        var isWaiting: Bool { lock.lock(); defer { lock.unlock() }; return started }
        func decode(_ url: URL, page: Int, cancelled: () -> Bool) throws -> RenderedImage {
            if url.standardizedFileURL == blocked.standardizedFileURL {
                lock.lock(); started = true; lock.unlock()
                _ = gate.wait(timeout: .now() + 8)
            }
            return try ImageEngine.load(url, page: page, isCancelled: cancelled)
        }
    }

    static func run(directory: URL) throws {
        var outcome: Result<Void, Error>?
        let task = Task { do { try await exercise(directory); outcome = .success(()) } catch { outcome = .failure(error) } }
        let deadline = Date(timeIntervalSinceNow: 25)
        while outcome == nil && Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
        guard let outcome else { task.cancel(); throw ViewerError.message("File action tests timed out") }
        try outcome.get()
    }

    private static func wait(_ condition: () -> Bool) async throws {
        let deadline = Date(timeIntervalSinceNow: 5)
        while !condition() {
            guard Date() < deadline else { throw ViewerError.message("File action condition timed out") }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    private static func key(_ panel: NSWindow, _ code: UInt16, repeatKey: Bool = false) {
        let characters = [UInt16(123): "\u{F702}", 124: "\u{F703}", 125: "\u{F701}", 126: "\u{F700}", 36: "\r", 76: "\u{3}", 53: "\u{1b}", 48: "\t"][code] ?? ""
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: repeatKey, keyCode: code)!
        panel.sendEvent(event)
    }

    private static func capture(_ panel: NSWindow, to url: URL) throws {
        guard let view = panel.contentView else { throw ViewerError.message("Delete dialog screenshot unavailable") }
        let scale = panel.backingScaleFactor
        guard let context = CGContext(data: nil, width: Int(view.bounds.width * scale), height: Int(view.bounds.height * scale), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw ViewerError.message("Delete dialog render context unavailable") }
        context.scaleBy(x: scale, y: scale)
        let graphics = NSGraphicsContext(cgContext: context, flipped: false)
        panel.effectiveAppearance.performAsCurrentDrawingAppearance {
            NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = graphics
            NSColor.windowBackgroundColor.setFill(); view.bounds.fill()
            view.displayIgnoringOpacity(view.bounds, in: graphics)
            NSGraphicsContext.restoreGraphicsState()
        }
        guard let image = context.makeImage() else { throw ViewerError.message("Delete dialog render unavailable") }
        let bitmap = NSBitmapImageRep(cgImage: image)
        try bitmap.representation(using: .png, properties: [:])!.write(to: url)
    }

    private static func confirmation(_ urls: [URL], directory: URL) async throws {
        let first = NSWindow(contentRect: CGRect(x: 50, y: 50, width: 800, height: 600), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        let second = NSWindow(contentRect: CGRect(x: 300, y: 150, width: 800, height: 600), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        first.isReleasedWhenClosed = false; second.isReleasedWhenClosed = false
        let model = ViewerModel(imageLoader: ImageLoadService())
        model.items = urls; model.window = first
        defer { model.cancelTrashConfirmation(); model.window = nil; first.close(); second.close() }
        model.trash(urls[0])
        try await wait { first.attachedSheet != nil }
        guard let sheet = first.attachedSheet as? TrashConfirmationPanel else { throw ViewerError.message("Keyboard delete confirmation unavailable") }
        try SelfTest.check(sheet.sheetParent === first && second.attachedSheet == nil && model.presentingFileAction, "Delete confirmation attaches to the originating viewer window")
        try SelfTest.check(sheet.selectedChoice == .cancel, "Delete confirmation initially selects Cancel")
        sheet.appearance = NSAppearance(named: .darkAqua)
        try capture(sheet, to: directory.appendingPathComponent("删除确认-取消高亮.png"))
        model.trash(urls[1])
        try SelfTest.check(first.attachedSheet === sheet && first.sheets.count == 1 && !model.canManageFile(urls[1]), "Repeated delete actions cannot stack dialogs or replace the pending target")
        key(sheet, 124)
        try SelfTest.check(sheet.selectedChoice == .trash && first.attachedSheet === sheet && urls.allSatisfy { FileManager.default.fileExists(atPath: $0.path) }, "Right arrow selects Delete without performing the file operation")
        try capture(sheet, to: directory.appendingPathComponent("删除确认-删除高亮.png"))
        sheet.appearance = NSAppearance(named: .aqua)
        try capture(sheet, to: directory.appendingPathComponent("删除确认-浅色.png"))
        key(sheet, 123)
        try SelfTest.check(sheet.selectedChoice == .cancel, "Left arrow returns the highlight to Cancel")
        key(sheet, 36)
        try await wait { !model.presentingFileAction && first.attachedSheet == nil }
        try SelfTest.check(urls.allSatisfy { FileManager.default.fileExists(atPath: $0.path) } && model.items == urls, "Canceling a window-attached delete dialog preserves every file and unlocks file actions")
        model.window = second; model.trash(urls[1])
        try await wait { second.attachedSheet != nil }
        try SelfTest.check(second.attachedSheet?.sheetParent === second && first.attachedSheet == nil, "A later delete confirmation follows its new originating window")
        key(second.attachedSheet!, 124); key(second.attachedSheet!, 53)
        try await wait { !model.presentingFileAction && second.attachedSheet == nil }
        try SelfTest.check(urls.allSatisfy { FileManager.default.fileExists(atPath: $0.path) }, "Escape cancels even when Delete is highlighted")
        model.trash(urls[1]); try await wait { second.attachedSheet != nil }
        model.cancelTrashConfirmation()
        try await wait { second.attachedSheet == nil }
        try SelfTest.check(!model.presentingFileAction && urls.allSatisfy { FileManager.default.fileExists(atPath: $0.path) }, "Viewer-close cleanup cancels pending deletion without removing a file")

        // Exercise affirmative keyboard/mouse responses without deleting any file from this dialog.
        let keyboardPanel = TrashConfirmationPanel(url: urls[0])
        var response: NSApplication.ModalResponse?
        first.beginSheet(keyboardPanel) { value in keyboardPanel.orderOut(nil); response = value }
        key(keyboardPanel, 125); let downSelected = keyboardPanel.selectedChoice == .trash
        key(keyboardPanel, 126); let upSelected = keyboardPanel.selectedChoice == .cancel
        key(keyboardPanel, 48)
        try SelfTest.check(downSelected && upSelected && keyboardPanel.selectedChoice == .trash && response == nil, "Up/down arrows and Tab move the selected option without confirming")
        key(keyboardPanel, 36, repeatKey: true)
        try SelfTest.check(response == nil && first.attachedSheet === keyboardPanel, "A held Return key cannot automatically confirm a new delete dialog")
        key(keyboardPanel, 76)
        try await wait { response != nil }
        try SelfTest.check(response == .alertFirstButtonReturn, "Keypad Enter confirms Delete when that option is selected")
        let mousePanel = TrashConfirmationPanel(url: urls[0])
        response = nil
        first.beginSheet(mousePanel) { value in mousePanel.orderOut(nil); response = value }
        let button = mousePanel.contentView?.subviews.compactMap { $0 as? NSButton }.first { $0.tag == TrashConfirmationPanel.Choice.trash.rawValue }
        button?.performClick(nil)
        try await wait { response != nil }
        try SelfTest.check(response == .alertFirstButtonReturn, "Clicking Delete still directly confirms the clicked option")
    }

    private static func exercise(_ directory: URL) async throws {
        let folder = directory.appendingPathComponent("文件操作测试", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let urls = try (0..<5).map { i -> URL in
            let url = folder.appendingPathComponent("图片\(i).png")
            try ImageEngine.export(SelfTest.fixture(width: 320 + i * 10, height: 240), to: url, kind: .png)
            return url
        }
        try await confirmation(urls, directory: directory)
        var restored: [(URL, URL)] = []
        defer {
            for (original, trashed) in restored where !FileManager.default.fileExists(atPath: original.path) {
                try? FileManager.default.moveItem(at: trashed, to: original)
            }
        }
        func trash(_ model: ViewerModel, _ url: URL) throws {
            guard let location = try model.moveFileToTrash(at: url) else { throw ViewerError.message("Trash did not return a recoverable file URL") }
            restored.append((url, location))
            guard !FileManager.default.fileExists(atPath: url.path), FileManager.default.fileExists(atPath: location.path) else { throw ViewerError.message("File did not reach the system Trash") }
        }

        let model = ViewerModel(imageLoader: ImageLoadService())
        defer { model.cancelImageLoading(); model.stopSlideshow() }
        model.items = Array(urls.prefix(4)); model.select(1)
        try await wait { !model.loadingImage && model.currentURL == urls[1] }
        let clipboard = NSPasteboard.withUniqueName()
        defer { clipboard.releaseGlobally() }
        model.copyFile(urls[0], pasteboard: clipboard)
        let copied = clipboard.readObjects(forClasses: [NSURL.self]) as? [URL]
        try SelfTest.check(copied?.first?.standardizedFileURL == urls[0].standardizedFileURL && model.currentURL == urls[1], "Thumbnail copy targets its own file without changing the large image")
        model.copyFile(urls[0], pathOnly: true, pasteboard: clipboard)
        try SelfTest.check(clipboard.string(forType: .string) == urls[0].path, "Thumbnail path copy writes the selected file path")

        let originalID = model.imageID
        let renamed = try model.renameFile(at: urls[0], to: "改名.png")
        try SelfTest.check(model.items[0] == renamed && !FileManager.default.fileExists(atPath: urls[0].path) && FileManager.default.fileExists(atPath: renamed.path) && model.currentURL == urls[1] && model.imageID == originalID, "Renaming another thumbnail changes only its file and list entry")
        var collisionRejected = false
        do { try model.renameFile(at: renamed, to: urls[1].lastPathComponent) } catch { collisionRejected = true }
        try SelfTest.check(collisionRejected && model.items[0] == renamed && FileManager.default.fileExists(atPath: renamed.path), "Rename collision preserves both existing files and model state")
        var invalidRejected = 0
        for name in ["../bad.png", "other.jpg", "", "a\0.png"] {
            do { try model.renameFile(at: renamed, to: name) } catch { invalidRejected += 1 }
        }
        try SelfTest.check(invalidRejected == 4 && model.items[0] == renamed, "Invalid names and extension changes cannot mutate files")

        model.addEdit(.rotate)
        try await wait { !model.loadingImage }
        model.zoom = 2.5
        let imageID = model.imageID, image = model.cgImage
        try trash(model, renamed)
        try SelfTest.check(model.currentURL == urls[1] && model.index == 0 && model.countLabel == "1 / 3" && model.cgImage === image && model.imageID == imageID && model.edits == [.rotate] && model.zoom == 2.5, "Trashing another thumbnail preserves current pixels, edits and zoom while updating its position")
        let currentRenamed = try model.renameFile(at: urls[1], to: "当前图.png")
        try SelfTest.check(model.currentURL == currentRenamed && model.title == "当前图.png" && model.details.rows.first { $0.0 == "文件" }?.1 == "当前图.png" && model.cgImage === image, "Renaming the displayed file updates title and metadata without reloading pixels")
        try trash(model, currentRenamed)
        try await wait { !model.loadingImage && model.currentURL == urls[2] }
        try SelfTest.check(model.countLabel == "1 / 2" && model.edits.isEmpty && model.cgImage?.width == 340, "Trashing the current file displays the next file and clears its preview edits")
        model.select(1)
        try await wait { !model.loadingImage && model.currentURL == urls[3] }
        try trash(model, urls[3])
        try await wait { !model.loadingImage && model.currentURL == urls[2] }
        try SelfTest.check(model.countLabel == "1 / 1", "Trashing the final list position falls back to the previous file")

        model.ocrText = "stale text"; model.cropping = true; model.showExport = true; model.startSlideshow()
        try trash(model, urls[2])
        try SelfTest.check(model.items.isEmpty && !model.hasImage && model.currentURL == nil && model.details.rows.isEmpty && model.ocrText.isEmpty && !model.cropping && !model.showExport && !model.playing && !model.loadingImage, "Trashing the last file clears the canvas, metadata, OCR and slideshow")
        var staleRejected = false
        do { try model.moveFileToTrash(at: urls[4]) } catch { staleRejected = true }
        try SelfTest.check(staleRejected && FileManager.default.fileExists(atPath: urls[4].path), "A stale context target outside the list cannot delete a file")

        let missing = folder.appendingPathComponent("已在外部移走.png")
        model.items = [urls[4], missing]; model.select(0)
        try await wait { !model.loadingImage && model.currentURL == urls[4] }
        let unchanged = model.imageID
        var failed = false
        do { try model.moveFileToTrash(at: missing) } catch { failed = true }
        try SelfTest.check(failed && model.items == [urls[4], missing] && model.currentURL == urls[4] && model.imageID == unchanged, "A failed trash operation leaves the list and visible image unchanged")
        model.cancelImageLoading()

        // Hold a real decode so file changes can happen while navigation is pending.
        let race = try (0..<4).map { i -> URL in
            let url = folder.appendingPathComponent("切图并发\(i).png")
            try ImageEngine.export(SelfTest.fixture(width: 400 + i * 10, height: 240), to: url, kind: .png)
            return url
        }
        let probe = Probe(race[3])
        defer { probe.gate.signal() }
        let loading = ViewerModel(imageLoader: ImageLoadService(decoder: probe.decode))
        defer { loading.cancelImageLoading() }
        loading.items = race; loading.select(1)
        try await wait { !loading.loadingImage && loading.currentURL == race[1] }
        loading.select(3)
        try await wait { probe.isWaiting }
        try trash(loading, race[0])
        try SelfTest.check(loading.loadingImage && loading.currentURL == race[1] && loading.requestedURL == race[3] && loading.countLabel == "1 / 3", "Deleting an unrelated thumbnail during navigation preserves both visible and requested identities")
        try trash(loading, race[1])
        try SelfTest.check(loading.loadingImage && loading.currentURL == nil && loading.requestedURL == race[3], "Deleting the old visible file keeps an in-flight request for another file")
        probe.gate.signal()
        try await wait { !loading.loadingImage && loading.currentURL == race[3] }
        try SelfTest.check(loading.countLabel == "2 / 2" && loading.cgImage?.width == 430 && loading.error == nil, "A pending decode commits with its new index after earlier files are deleted")

        let pendingProbe = Probe(race[2])
        defer { pendingProbe.gate.signal() }
        let pending = ViewerModel(imageLoader: ImageLoadService(decoder: pendingProbe.decode))
        defer { pending.cancelImageLoading() }
        pending.items = [race[3], race[2]]; pending.select(0)
        try await wait { !pending.loadingImage && pending.currentURL == race[3] }
        pending.select(1)
        try await wait { pendingProbe.isWaiting }
        try trash(pending, race[2]); pendingProbe.gate.signal()
        try await Task.sleep(nanoseconds: 350_000_000)
        try SelfTest.check(pending.currentURL == race[3] && pending.requestedURL == race[3] && pending.countLabel == "1 / 1" && !pending.loadingImage && pending.error == nil, "Deleting a pending target cancels its stale result and preserves the current file")

        let renameProbe = Probe(race[3])
        defer { renameProbe.gate.signal() }
        let renamePending = ViewerModel(imageLoader: ImageLoadService(decoder: renameProbe.decode))
        defer { renamePending.cancelImageLoading() }
        renamePending.items = [race[3]]; renamePending.select(0)
        try await wait { renameProbe.isWaiting }
        let newURL = try renamePending.renameFile(at: race[3], to: "载入中改名.png")
        renameProbe.gate.signal()
        try await wait { !renamePending.loadingImage }
        try SelfTest.check(renamePending.currentURL == newURL && renamePending.title == newURL.lastPathComponent && renamePending.cgImage?.width == 430 && renamePending.error == nil, "Renaming a pending target restarts loading from its new file URL")
        renamePending.loadMemory(SelfTest.fixture(width: 320, height: 240), name: "内存图片")
        try SelfTest.check(renamePending.currentURL == nil && !renamePending.canManageFile(newURL), "Memory images do not expose file deletion or rename")
    }
}
