import AppKit
import ImageIO
import PDFKit
import SwiftUI

enum SelfTest {
    private static var activeFilter: String?

    static func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw ViewerError.message(message) }; print("PASS \(message)")
    }
    static func fixture(width: Int = 960, height: Int = 640, label: String = "YINGLAN 2026") -> CGImage {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill(); NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSColor(red: 0.17, green: 0.3, blue: 0.68, alpha: 1).setFill(); NSRect(x: 0, y: 0, width: width / 2, height: height / 2).fill()
        NSColor(red: 0.93, green: 0.46, blue: 0.27, alpha: 1).setFill(); NSRect(x: width / 2, y: 0, width: width / 2, height: height / 2).fill()
        (label as NSString).draw(at: CGPoint(x: 45, y: CGFloat(height) - 110), withAttributes: [.font: NSFont.systemFont(ofSize: 54, weight: .bold), .foregroundColor: NSColor.black])
        ("Image viewer · 文字识别测试" as NSString).draw(at: CGPoint(x: 45, y: CGFloat(height) - 175), withAttributes: [.font: NSFont.systemFont(ofSize: 30), .foregroundColor: NSColor.darkGray])
        NSGraphicsContext.restoreGraphicsState(); return rep.cgImage!
    }

    private static func matchesGroup(_ name: String) -> Bool {
        guard let filter = activeFilter else { return true }
        return name.localizedCaseInsensitiveContains(filter)
    }

    @MainActor static func run(filter: String? = nil) throws {
        activeFilter = filter?.isEmpty == true ? nil : filter
        let dir = URL(fileURLWithPath: "/private/tmp/yinglan-selftest-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        print("FIXTURES \(dir.path)")
        let base = fixture()
        let png = dir.appendingPathComponent("图片2.png")
        var text = ""
        if matchesGroup("core") {
            try ZoomStabilityTest.run(base)
            let ten = dir.appendingPathComponent("图片10.png")
            try ImageEngine.export(base, to: png, kind: .png); try ImageEngine.export(base, to: ten, kind: .png)
            let loaded = try ImageEngine.baseImage(png)
            try check(loaded.width == 960 && loaded.height == 640, "PNG round trip preserves dimensions")
            let rotate = try ImageEngine.apply([.rotate], to: loaded)
            try check(rotate.width == 640 && rotate.height == 960, "90 degree rotation")
            let crop = try ImageEngine.apply([.crop(CGRect(x: 0, y: 0, width: 0.5, height: 0.5))], to: loaded)
            try check(crop.width == 480 && crop.height == 320, "Normalized crop dimensions")
            let flip = try ImageEngine.apply([.flipHorizontal], to: loaded)
            let a = NSBitmapImageRep(cgImage: loaded).colorAt(x: 20, y: 620)!.usingColorSpace(.sRGB)!
            let b = NSBitmapImageRep(cgImage: flip).colorAt(x: 939, y: 620)!.usingColorSpace(.sRGB)!
            try check(abs(a.redComponent - b.redComponent) < 0.02 && abs(a.blueComponent - b.blueComponent) < 0.02, "Horizontal flip moves pixels correctly")
            let vertical = try ImageEngine.apply([.flipVertical], to: loaded)
            let v = NSBitmapImageRep(cgImage: vertical).colorAt(x: 20, y: 19)!.usingColorSpace(.sRGB)!
            try check(abs(a.redComponent - v.redComponent) < 0.02, "Vertical flip moves pixels correctly")
            let resized = try ImageEngine.resized(loaded, maxLength: 240)
            try check(resized.width == 240 && resized.height == 160, "Resize preserves aspect ratio")
            let list = SortOrder.name.sorted(ImageEngine.files(in: dir, recursive: false), descending: false)
            try check(list.first?.lastPathComponent == "图片2.png", "Natural numeric filename sorting")
            let nested = dir.appendingPathComponent("子目录"); try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
            try ImageEngine.export(base, to: nested.appendingPathComponent("子图.png"), kind: .png)
            try check(ImageEngine.files(in: dir, recursive: true).count == 3 && ImageEngine.files(in: dir, recursive: false).count == 2, "Recursive folder scan")
            try check(ImageEngine.files(in: dir, recursive: true, filter: "jpeg").isEmpty, "Extension filter")
            try check(ImageEngine.uniqueURL(in: dir, stem: "图片2", ext: "png").lastPathComponent == "图片2-2.png", "Export avoids filename collisions")
            for kind in [ExportKind.jpeg, .heic, .tiff, .bmp, .pdf] {
                let url = dir.appendingPathComponent("转换.\(kind.ext)")
                try ImageEngine.export(loaded, to: url, kind: kind, maxLength: 320)
                let decoded = try ImageEngine.baseImage(url, maxDimension: 320)
                try check(max(decoded.width, decoded.height) == 320, "\(kind.rawValue) export / decode")
            }
            let ai = dir.appendingPathComponent("矢量.ai")
            try FileManager.default.copyItem(at: dir.appendingPathComponent("转换.pdf"), to: ai)
            let aiImage = try ImageEngine.baseImage(ai, maxDimension: 320)
            try check(aiImage.width == 320, "PDF-compatible Illustrator content")
            let sketchFolder = dir.appendingPathComponent("sketch-source")
            try FileManager.default.createDirectory(at: sketchFolder.appendingPathComponent("previews"), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: png, to: sketchFolder.appendingPathComponent("previews/preview.png"))
            let sketch = dir.appendingPathComponent("设计.sketch")
            let zip = Process(); zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip"); zip.currentDirectoryURL = sketchFolder; zip.arguments = ["-q", "-r", sketch.path, "previews"]; try zip.run(); zip.waitUntilExit()
            let sketchImage = try ImageEngine.baseImage(sketch)
            try check(sketchImage.width == 960 && sketchImage.height == 640, "Sketch embedded preview")
            let multi = dir.appendingPathComponent("多页.tiff")
            let destination = CGImageDestinationCreateWithURL(multi as CFURL, "public.tiff" as CFString, 2, nil)!
            CGImageDestinationAddImage(destination, loaded, nil); CGImageDestinationAddImage(destination, rotate, nil); _ = CGImageDestinationFinalize(destination)
            try check(ImageEngine.details(multi).pages == 2 && ImageEngine.details(multi, page: 1).width == 640, "Multi-page TIFF")
            let oriented = dir.appendingPathComponent("方向.jpeg")
            let jpeg = CGImageDestinationCreateWithURL(oriented as CFURL, "public.jpeg" as CFString, 1, nil)!
            CGImageDestinationAddImage(jpeg, loaded, [kCGImagePropertyOrientation: 6] as CFDictionary); _ = CGImageDestinationFinalize(jpeg)
            let normalized = try ImageEngine.baseImage(oriented)
            try check(normalized.width == 640 && normalized.height == 960, "EXIF orientation is applied")
            let gifURL = dir.appendingPathComponent("动画.gif")
            let gif = CGImageDestinationCreateWithURL(gifURL as CFURL, "com.compuserve.gif" as CFString, 2, nil)!
            let frameProperties = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.2]] as CFDictionary
            CGImageDestinationAddImage(gif, loaded, frameProperties); CGImageDestinationAddImage(gif, try ImageEngine.apply([.flipHorizontal], to: loaded), frameProperties); _ = CGImageDestinationFinalize(gif)
            let animated = try ImageEngine.load(gifURL)
            try check(animated.displayImage.representations.contains { ($0 as? NSBitmapImageRep)?.value(forProperty: .frameCount) as? Int == 2 }, "Animated GIF retains frames")
            let invalid = dir.appendingPathComponent("损坏.jpg"); try Data("invalid image".utf8).write(to: invalid)
            var rejected = false
            do { _ = try ImageEngine.baseImage(invalid) } catch { rejected = true }
            try check(rejected, "Corrupt image is rejected")
            text = try ImageEngine.recognize(loaded)
            try check(text.localizedCaseInsensitiveContains("YINGLAN") && text.contains("2026"), "OCR recognizes known fixture text")
            let grayContext = CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
            grayContext.setFillColor(gray: 0.5, alpha: 1); grayContext.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
            let gray = try ImageEngine.apply([.rotate], to: grayContext.makeImage()!)
            try check(gray.width == 100 && gray.height == 200, "Grayscale image editing")
            let model = ViewerModel(); model.loadMemory(loaded, name: "test"); model.addEdit(.rotate)
            try check(model.cgImage?.width == 640 && model.edits.count == 1, "Viewer preview edit uses production pipeline")
            model.undo()
            try check(model.cgImage?.width == 960 && model.edits.isEmpty, "Viewer undo restores original preview")
            let unchanged = try ImageEngine.baseImage(png)
            try check(unchanged.width == 960 && unchanged.height == 640, "Original file is unchanged")
        }
        if matchesGroup("canvas") { try CanvasAppearanceTest.run(directory: dir) }
        if matchesGroup("continue") { try ContinueBrowsingTest.run(directory: dir) }
        if matchesGroup("folder") { try FolderAccessTest.run(directory: dir) }
        if matchesGroup("nav") { try NavigationPerformanceTest.run(directory: dir) }
        if matchesGroup("file") { try FileActionTest.run(directory: dir) }
        if matchesGroup("crop") { try CropTest.run(directory: dir) }
        if matchesGroup("ocr") { try TextRecognitionTest.run(directory: dir) }
        if matchesGroup("interaction") {
            if !FileManager.default.fileExists(atPath: png.path) {
                try ImageEngine.export(base, to: png, kind: .png)
            }
            try ViewerInteractionTest.run(directory: dir, image: base, file: png)
        }
        if matchesGroup("media") { try runMediaAndWatchTests(directory: dir, image: base) }
        if !text.isEmpty { print("OCR \(text)") }
        print("ALL TESTS PASSED")
    }

    @MainActor private static func runMediaAndWatchTests(directory: URL, image: CGImage) throws {
        // 1. Default openingMode is differentFolder
        let suite = "local.baicai.yinglan.v1115-test." + UUID().uuidString
        if let defaults = UserDefaults(suiteName: suite) {
            defer { defaults.removePersistentDomain(forName: suite) }
            let settings = ViewerSettings(defaults: defaults)
            try check(settings.openingMode == "differentFolder", "Default openingMode opens a new window for different folders")
        }

        // 2. MediaKind titles and feature separation
        try check(MediaKind.video.inspectorTitle == "视频信息" && !MediaKind.video.supportsImageEditing && !MediaKind.video.supportsOCR,
                  "Video media kind exposes video inspector title and blocks image-only edits")
        try check(MediaKind.livePhoto.inspectorTitle == "实况照片信息" && MediaKind.animatedImage.inspectorTitle == "动图信息" && MediaKind.document.inspectorTitle == "文档信息",
                  "Each media kind uses its own inspector title")

        // 3. Async video metadata & live folder sync tests
        var outcome: Result<Void, Error>?
        let task = Task {
            do {
                let watchDir = directory.appendingPathComponent("实时监听测试", isDirectory: true)
                try FileManager.default.createDirectory(at: watchDir, withIntermediateDirectories: true)
                let first = watchDir.appendingPathComponent("a.png")
                try ImageEngine.export(image, to: first, kind: .png)
                let model = ViewerModel(imageLoader: ImageLoadService())
                defer { model.cleanup() }
                model.scan(watchDir, selected: first)
                let canonicalFirst = first.standardizedFileURL.resolvingSymlinksInPath()
                let waitLoaded = Date(timeIntervalSinceNow: 5)
                while (model.busy || model.loadingImage || model.currentURL?.standardizedFileURL.resolvingSymlinksInPath() != canonicalFirst) && Date() < waitLoaded {
                    try await Task.sleep(nanoseconds: 20_000_000)
                }
                let stableID = model.imageID
                try check(model.items.count == 1 && model.mediaKind == .image, "Initial folder scan loads image and starts folder watcher")

                // Add a new image while viewing the folder; FolderWatcher should sync it without reloading current photo.
                let added = watchDir.appendingPathComponent("b.png")
                try ImageEngine.export(image, to: added, kind: .png)
                let waitSync = Date(timeIntervalSinceNow: 5)
                while model.items.count < 2 && Date() < waitSync {
                    try await Task.sleep(nanoseconds: 40_000_000)
                }
                try check(model.items.count == 2 && model.imageID == stableID && model.currentURL?.standardizedFileURL.resolvingSymlinksInPath() == canonicalFirst,
                          "FolderWatcher adds newly created image without flickering current display")

                // Generate a short MP4 and verify professional video metadata extraction
                let mp4 = watchDir.appendingPathComponent("clip.mp4")
                try await MediaConverter.imageToMP4(image: image, destination: mp4, durationSeconds: 1.0, maxEdge: 480)
                let meta = await VideoPlaybackController.probeMetadata(url: mp4)
                let (sections, _) = meta.detailSections(for: mp4)
                try check(meta.width == 480 && meta.height == 320 && meta.duration >= 0.8 && !meta.videoCodec.isEmpty && sections.count >= 3,
                          "Professional video metadata reports codec, dimensions, duration, and grouped sections")

                // 4. Persisted thumbnail toggle preference
                let thumbSuite = "local.baicai.yinglan.thumb-pref." + UUID().uuidString
                if let thumbDefaults = UserDefaults(suiteName: thumbSuite) {
                    defer { thumbDefaults.removePersistentDomain(forName: thumbSuite) }
                    let s1 = ViewerSettings(defaults: thumbDefaults)
                    try check(s1.showThumbnails, "Thumbnail bar is enabled by default")
                    s1.showThumbnails = false
                    let s2 = ViewerSettings(defaults: thumbDefaults)
                    try check(!s2.showThumbnails, "Thumbnail bar preference persists across launches")
                }

                // 5. BFS firstReadableMedia, Live companion exclusion, recursive TCC error propagation & folder open indexing
                let deepTree = directory.appendingPathComponent("深层目录测试", isDirectory: true)
                let nestedLvl2 = deepTree.appendingPathComponent("lvl1/lvl2", isDirectory: true)
                let nestedOther = deepTree.appendingPathComponent("other", isDirectory: true)
                try FileManager.default.createDirectory(at: nestedLvl2, withIntermediateDirectories: true)
                try FileManager.default.createDirectory(at: nestedOther, withIntermediateDirectories: true)
                let n1 = nestedLvl2.appendingPathComponent("deep.png")
                let n2 = nestedOther.appendingPathComponent("shallow.png")
                try ImageEngine.export(image, to: n1, kind: .png)
                try ImageEngine.export(image, to: n2, kind: .png)

                let quickFirst = try ImageEngine.firstReadableMedia(in: deepTree, recursive: true)
                try check(quickFirst?.lastPathComponent == "shallow.png", "BFS firstReadableMedia picks shallower nested image first")

                let livePairDir = directory.appendingPathComponent("实况配对过滤", isDirectory: true)
                try FileManager.default.createDirectory(at: livePairDir, withIntermediateDirectories: true)
                let liveStill = livePairDir.appendingPathComponent("IMG_001.heic")
                try ImageEngine.export(image, to: liveStill, kind: .heic)
                try Data(count: 16).write(to: livePairDir.appendingPathComponent("IMG_001.mov"))
                let quickLive = try ImageEngine.firstReadableMedia(in: livePairDir, recursive: true)
                try check(quickLive?.pathExtension.lowercased() == "heic", "firstReadableMedia skips Live Photo companion MOV")

                let deniedRecursive = directory.appendingPathComponent("无权限递归目录", isDirectory: true)
                try FileManager.default.createDirectory(at: deniedRecursive, withIntermediateDirectories: true)
                try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: deniedRecursive.path)
                defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: deniedRecursive.path) }
                var recursivePermCaught = false
                do { _ = try ImageEngine.readableFiles(in: deniedRecursive, recursive: true) } catch {
                    recursivePermCaught = FolderAccessStore.isPermissionError(error)
                }
                var quickPermCaught = false
                do { _ = try ImageEngine.firstReadableMedia(in: deniedRecursive, recursive: true) } catch {
                    quickPermCaught = FolderAccessStore.isPermissionError(error)
                }
                try check(recursivePermCaught && quickPermCaught, "Recursive scans propagate root permission errors")

                let folderModel = ViewerModel(imageLoader: ImageLoadService())
                defer { folderModel.cleanup() }
                folderModel.open([deepTree])
                let waitNested = Date(timeIntervalSinceNow: 6)
                while (folderModel.busy || folderModel.loadingImage || folderModel.items.count < 2 || !folderModel.hasImage) && Date() < waitNested {
                    try await Task.sleep(nanoseconds: 20_000_000)
                }
                try check(folderModel.recursive && folderModel.items.count == 2 && folderModel.hasImage,
                          "Opening a folder auto-enables recursive scan, loads first image and indexes all subfolders")

                // 6. Video volume persistence & expanded format recognition
                let volSuite = "local.baicai.yinglan.volume-test." + UUID().uuidString
                if let volDefaults = UserDefaults(suiteName: volSuite) {
                    defer { volDefaults.removePersistentDomain(forName: volSuite) }
                    let vs1 = ViewerSettings(defaults: volDefaults)
                    try check(abs(vs1.videoVolume - 1.0) < 0.001 && !vs1.videoMuted, "Default video volume is 100% unmuted")
                    vs1.videoVolume = 0.42
                    vs1.videoMuted = true
                    let vs2 = ViewerSettings(defaults: volDefaults)
                    try check(abs(vs2.videoVolume - 0.42) < 0.01 && vs2.videoMuted, "Video volume and mute state persist across launches")
                }
                let majorExts = ["mkv", "webm", "flv", "ts", "wmv", "mpg", "3gp", "ogv", "rmvb"]
                try check(majorExts.allSatisfy { ext in
                    let u = URL(fileURLWithPath: "/tmp/sample.\(ext)")
                    return ImageEngine.isVideo(u) && ImageEngine.isSupported(u) && !VideoMetadataInfo.containerLabel(for: u).isEmpty
                }, "All major video containers are recognized on macOS")

                // 7. Update cache reuse, SHA-256 rejection & obsolete package cleanup
                let cacheTestDir = directory.appendingPathComponent("update-cache-test", isDirectory: true)
                try FileManager.default.createDirectory(at: cacheTestDir, withIntermediateDirectories: true)
                let pkgName = "WhiteSee-9.9.1-macOS-Universal.pkg"
                let fakePkg = cacheTestDir.appendingPathComponent(pkgName)
                let fakeBytes = Data([0x78, 0x61, 0x72, 0x21]) + Data(repeating: 0x42, count: 128)
                try fakeBytes.write(to: fakePkg)
                let fakeSHA = try UpdateChecker.sha256Hex(of: fakePkg)
                let cacheMeta = UpdateChecker.CacheMeta(version: "9.9.1", assetName: pkgName, size: Int64(fakeBytes.count), sha256: fakeSHA)
                try JSONEncoder().encode(cacheMeta).write(to: cacheTestDir.appendingPathComponent(UpdateChecker.cacheMetaName))
                try check(UpdateChecker.findCachedPackage(version: "9.9.1", assetName: pkgName, expectedSize: Int64(fakeBytes.count), expectedSHA256: fakeSHA, in: cacheTestDir) != nil,
                          "Update cache reuses verified package matching version/size/SHA-256")
                try check(UpdateChecker.findCachedPackage(version: "9.9.1", assetName: pkgName, expectedSize: Int64(fakeBytes.count), expectedSHA256: String(repeating: "0", count: 64), in: cacheTestDir) == nil,
                          "Update cache rejects mismatched SHA-256")
                UpdateChecker.cleanupObsoleteCache(keepVersion: "9.9.2", in: cacheTestDir)
                try check(!FileManager.default.fileExists(atPath: fakePkg.path) && !FileManager.default.fileExists(atPath: cacheTestDir.appendingPathComponent(UpdateChecker.cacheMetaName).path),
                          "Update cache removes older version when a newer version is targeted")
                let oldPkgName = "WhiteSee-1.0.0-macOS-Universal.pkg"
                let oldPkg = cacheTestDir.appendingPathComponent(oldPkgName)
                try fakeBytes.write(to: oldPkg)
                let oldMeta = UpdateChecker.CacheMeta(version: "1.0.0", assetName: oldPkgName, size: Int64(fakeBytes.count), sha256: fakeSHA)
                try JSONEncoder().encode(oldMeta).write(to: cacheTestDir.appendingPathComponent(UpdateChecker.cacheMetaName))
                UpdateChecker.cleanupObsoleteCache(currentVersion: "1.11.17", in: cacheTestDir)
                try check(!FileManager.default.fileExists(atPath: oldPkg.path),
                          "Update cache cleans up spent packages <= currentVersion")

                let spentDir = directory.appendingPathComponent("update-spent-prompt-test", isDirectory: true)
                try FileManager.default.createDirectory(at: spentDir, withIntermediateDirectories: true)
                let spentPkgName = "WhiteSee-1.11.0-macOS-Universal.pkg"
                let spentPkg = spentDir.appendingPathComponent(spentPkgName)
                try fakeBytes.write(to: spentPkg)
                let spentPart = spentDir.appendingPathComponent(spentPkgName + ".part")
                try Data(repeating: 0x01, count: 32).write(to: spentPart)
                let spentMeta = UpdateChecker.CacheMeta(version: "1.11.0", assetName: spentPkgName, size: Int64(fakeBytes.count), sha256: fakeSHA)
                try JSONEncoder().encode(spentMeta).write(to: spentDir.appendingPathComponent(UpdateChecker.cacheMetaName))
                UpdateChecker.cleanupObsoleteCache(currentVersion: "1.11.26", preserveSpentPackages: true, in: spentDir)
                let futurePkg = spentDir.appendingPathComponent("WhiteSee-9.9.9-macOS-Universal.pkg")
                try fakeBytes.write(to: futurePkg)
                let spentFound = UpdateChecker.findSpentPackages(currentVersion: "1.11.26", in: spentDir)
                try check(
                    !FileManager.default.fileExists(atPath: spentPart.path)
                        && spentFound.count == 1
                        && spentFound[0].url.lastPathComponent == spentPkgName
                        && FileManager.default.fileExists(atPath: futurePkg.path),
                    "Update cache preserves spent .pkg for user delete prompt while removing .part and skipping newer packages"
                )
                let freedBytes = UpdateChecker.deletePackageFiles(spentFound.map(\.url), in: spentDir)
                try check(
                    freedBytes == Int64(fakeBytes.count)
                        && !FileManager.default.fileExists(atPath: spentPkg.path)
                        && !FileManager.default.fileExists(atPath: spentDir.appendingPathComponent(UpdateChecker.cacheMetaName).path)
                        && FileManager.default.fileExists(atPath: futurePkg.path),
                    "Deleting spent .pkg removes package and metadata, reports freed bytes, and keeps newer package"
                )

                // 8. PKG validation, termination sheet dismissal & Settings independent window
                let validPkg = cacheTestDir.appendingPathComponent("valid.pkg")
                try fakeBytes.write(to: validPkg)
                let corruptPkg = cacheTestDir.appendingPathComponent("corrupt.pkg")
                try Data("not a pkg".utf8).write(to: corruptPkg)
                let tinyPkg = cacheTestDir.appendingPathComponent("tiny.pkg")
                try Data([0x78, 0x61, 0x72, 0x21]).write(to: tinyPkg)
                try check(
                    UpdateChecker.validateDownloadedPackage(at: validPkg)
                        && !UpdateChecker.validateDownloadedPackage(at: corruptPkg)
                        && !UpdateChecker.validateDownloadedPackage(at: tinyPkg),
                    "UpdateChecker validates xar! .pkg magic and rejects corrupt/truncated downloads"
                )

                let hostWin = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 220), styleMask: [.titled], backing: .buffered, defer: false)
                hostWin.isReleasedWhenClosed = false
                hostWin.orderBack(nil)
                let sheetWin = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 220, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
                sheetWin.isReleasedWhenClosed = false
                hostWin.beginSheet(sheetWin) { _ in }
                try check(hostWin.attachedSheet === sheetWin, "Test sheet attaches to host window before termination dismissal")
                UpdateChecker.dismissBlockingModalsForTermination()
                let sheetDeadline = Date(timeIntervalSinceNow: 2)
                while (!hostWin.sheets.isEmpty || hostWin.attachedSheet != nil) && Date() < sheetDeadline {
                    try await Task.sleep(nanoseconds: 20_000_000)
                }
                try check(hostWin.sheets.isEmpty && hostWin.attachedSheet == nil, "Update termination dismisses attached sheets so AppKit can quit")
                hostWin.close()

                defer { AppCoordinator.shared.closeSettingsWindow() }
                AppCoordinator.shared.showSettings(for: folderModel, activate: false)
                guard let sw = AppCoordinator.shared.settingsWindow else {
                    throw ViewerError.message("Settings window was not created")
                }
                try check(sw.isVisible && sw.sheetParent == nil && folderModel.showSettings,
                          "Settings opens as an independent non-modal window (never a blocking sheet)")
                UpdateChecker.dismissBlockingModalsForTermination()
                try check(!sw.isVisible && !folderModel.showSettings,
                          "Update termination dismissal closes the Settings window cleanly")
                AppCoordinator.shared.showSettings(for: folderModel, activate: false)
                let termReply = AppCoordinator.shared.applicationShouldTerminate(NSApp)
                try check(termReply == .terminateNow && !sw.isVisible,
                          "applicationShouldTerminate closes Settings and allows immediate restart")

                // 9. Thumbnail wheel setting, slider math, A/B compare & stability regressions
                let extraSuite = "local.baicai.yinglan.compare-wheel-test." + UUID().uuidString
                if let extraDefaults = UserDefaults(suiteName: extraSuite) {
                    defer { extraDefaults.removePersistentDomain(forName: extraSuite) }
                    let s1 = ViewerSettings(defaults: extraDefaults)
                    try check(s1.thumbnailWheelScroll, "Thumbnail wheel scrolling is enabled by default")
                    s1.thumbnailWheelScroll = false
                    let s2 = ViewerSettings(defaults: extraDefaults)
                    try check(!s2.thumbnailWheelScroll, "Thumbnail wheel scroll preference persists")
                }

                let cw = ThumbnailScrollMath.contentWidth(itemCount: 30, barHeight: 110)
                let geomStart = ThumbnailScrollMath.thumbGeometry(trackWidth: 400, contentWidth: cw, containerWidth: 400, offsetX: 0)
                let geomEnd = ThumbnailScrollMath.thumbGeometry(trackWidth: 400, contentWidth: cw, containerWidth: 400, offsetX: cw)
                let maxOff = ThumbnailScrollMath.maxOffset(contentWidth: cw, containerWidth: 400)
                let dragMid = ThumbnailScrollMath.offsetForDrag(thumbX: (400 - geomStart.width) / 2, trackWidth: 400, thumbWidth: geomStart.width, maxOffset: maxOff)
                try check(geomStart.visible && geomStart.width >= ThumbnailScrollMath.minThumbWidth && geomStart.x == 0 && abs(geomEnd.x + geomEnd.width - 400) < 0.5 && abs(dragMid - maxOff / 2) < 1.0,
                          "Thumbnail slider proportional thumb width and drag mapping are bounded and accurate")
                let noOverflow = ThumbnailScrollMath.thumbGeometry(trackWidth: 400, contentWidth: 300, containerWidth: 400, offsetX: 0)
                try check(!noOverflow.visible, "Thumbnail slider hides cleanly when thumbnails fit without scrolling")

                let thumbURLs = (0..<15).map { URL(fileURLWithPath: "/nonexistent/whitesee-thumb-\($0).png") }
                let thumbWin = NSWindow(
                    contentRect: NSRect(x: 0, y: 0, width: 400, height: 110),
                    styleMask: [.titled],
                    backing: .buffered,
                    defer: false
                )
                thumbWin.isReleasedWhenClosed = false
                defer { thumbWin.close() }
                let thumbHost = NSHostingView(
                    rootView: ThumbnailStripView(
                        items: thumbURLs,
                        selectedIndex: 0,
                        barHeight: 110,
                        wheelScrollEnabled: true,
                        onSelect: { _, _ in }
                    )
                )
                thumbWin.contentView = thumbHost
                thumbWin.orderBack(nil)
                thumbHost.layoutSubtreeIfNeeded()
                try await Task.sleep(nanoseconds: 100_000_000)
                var scrollViews: [NSScrollView] = []
                var scrollers: [NSScroller] = []
                var stack: [NSView] = [thumbHost]
                while let view = stack.popLast() {
                    if let sv = view as? NSScrollView { scrollViews.append(sv) }
                    if let sc = view as? NSScroller { scrollers.append(sc) }
                    stack.append(contentsOf: view.subviews)
                }
                try check(
                    scrollViews.count >= 1
                        && scrollViews.allSatisfy { !$0.hasHorizontalScroller && !$0.hasVerticalScroller && $0.horizontalScroller == nil }
                        && scrollers.isEmpty,
                    "ThumbnailStripView never displays a native NSScroller alongside the custom slider"
                )

                let cancelTask = Task { () -> NSImage? in
                    await ThumbnailLoader.shared.load(URL(fileURLWithPath: "/nonexistent/whitesee-cancel-check.png"))
                }
                cancelTask.cancel()
                let cancelResult = await cancelTask.value
                try check(cancelResult == nil, "ThumbnailLoader returns nil immediately when task is cancelled")

                let screen = NSRect(x: 0, y: 0, width: 2560, height: 1410)
                let cur = NSRect(x: 740, y: 345, width: 1080, height: 720)
                let sbs = CompareWindowGeometry.computeAdaptiveFrame(baseFrame: cur, visibleFrame: screen, minSize: NSSize(width: 800, height: 530), mode: .sideBySide, aspectA: 1.5, aspectB: 1.5, chromeHeight: 158)
                let ovl = CompareWindowGeometry.computeAdaptiveFrame(baseFrame: cur, visibleFrame: screen, minSize: NSSize(width: 800, height: 530), mode: .overlaySlider, aspectA: 1.5, aspectB: 1.5, chromeHeight: 158)
                let sbsAgain = CompareWindowGeometry.computeAdaptiveFrame(baseFrame: cur, visibleFrame: screen, minSize: NSSize(width: 800, height: 530), mode: .sideBySide, aspectA: 1.5, aspectB: 1.5, chromeHeight: 158)
                try check(
                    sbs.width > ovl.width
                        && sbs.width <= 1782
                        && ovl.width <= 1242
                        && sbs == sbsAgain
                        && screen.contains(sbs)
                        && screen.contains(ovl),
                    "Compare adaptive geometry stays restrained on 2560x1410, wider for side-by-side than overlay, and never drifts from baseFrame"
                )

                let frameSuite = "local.baicai.yinglan.window-frame-test." + UUID().uuidString
                if let frameDefaults = UserDefaults(suiteName: frameSuite) {
                    defer { frameDefaults.removePersistentDomain(forName: frameSuite) }
                    let fs1 = ViewerSettings(defaults: frameDefaults)
                    let initial = fs1.clampedNormalWindowFrame(in: screen, minSize: NSSize(width: 800, height: 530))
                    try check(initial.size == ViewerSettings.defaultNormalWindowSize, "Default single-view window size is 1080x720")
                    fs1.saveNormalWindowFrame(NSRect(x: 400, y: 200, width: 1100, height: 740))
                    let fs2 = ViewerSettings(defaults: frameDefaults)
                    let restored = fs2.clampedNormalWindowFrame(in: NSRect(x: 0, y: 0, width: 1000, height: 680), minSize: NSSize(width: 800, height: 530))
                    try check(restored.width <= 900 && restored.height <= 612 && restored.minX >= 0 && restored.minY >= 0,
                              "Saved single-view window frame clamps cleanly to smaller screens")
                }

                let cmp = CompareModel()
                let cmpWin = NSWindow(contentRect: cur, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
                cmpWin.minSize = NSSize(width: 800, height: 530)
                cmpWin.isReleasedWhenClosed = false
                let originalFrame = cmpWin.frame
                defer { cmp.teardown(); cmpWin.close() }
                cmp.enter(primaryURL: n1, secondaryURL: n2, window: cmpWin)
                let cmpWait = Date(timeIntervalSinceNow: 5)
                while (cmp.slotA.loading || cmp.slotB.loading || cmp.slotA.image == nil || cmp.slotB.image == nil) && Date() < cmpWait {
                    try await Task.sleep(nanoseconds: 20_000_000)
                }
                try check(cmp.slotA.image != nil && cmp.slotB.image != nil && !cmp.hasAnyVideo, "CompareModel loads both A and B images")
                cmp.applyZoom(factor: 2.0, slot: .a)
                try check(abs(cmp.zoomA - 2.0) < 0.01 && abs(cmp.zoomB - 2.0) < 0.01, "CompareModel syncs zoom across A and B")
                cmp.setMode(.overlaySlider, window: cmpWin)
                try check(cmp.mode == .overlaySlider && abs(cmp.zoomA - 1.0) < 0.01, "Switching compare mode resets zoom cleanly")
                cmp.swap()
                try check(cmp.slotA.url == n2 && cmp.slotB.url == n1, "CompareModel swaps A and B cleanly")
                cmp.loadSlot(.a, url: mp4, autoAdapt: false)
                let cmpVidWait = Date(timeIntervalSinceNow: 5)
                while (cmp.slotA.loading || !cmp.hasAnyVideo || cmp.duration <= 0) && Date() < cmpVidWait {
                    try await Task.sleep(nanoseconds: 20_000_000)
                }
                try check(cmp.hasAnyVideo && cmp.duration >= 0.8, "CompareModel supports mixed video and image comparison")
                cmp.exit(window: cmpWin, animated: false)
                try check(abs(cmpWin.frame.width - originalFrame.width) <= 2 && abs(cmpWin.frame.height - originalFrame.height) <= 2,
                          "Exiting compare restores the original single-view window dimensions")

                // Stability regressions
                let safeURLs = UpdateChecker.safeReleaseURLs(tag: "v1.11.24 测试", version: "1.11.24 测试")
                try check(safeURLs != nil, "UpdateChecker safely percent-encodes remote tags without force-unwrap crash")
                var hugeMeta = VideoMetadataInfo()
                hugeMeta.duration = 1e20; hugeMeta.fps = 1e12
                try check(hugeMeta.totalFrames > 0 && !VideoMetadataInfo.fpsLabel(1e12).isEmpty && !VideoMetadataInfo.durationLabel(1e20).isEmpty,
                          "VideoMetadataInfo clamps extreme finite values without Int overflow trap")
                let fw = FolderWatcher()
                for _ in 0..<20 {
                    fw.watch(folder: watchDir, recursive: true) {}
                    fw.stop()
                }
                try check(true, "FolderWatcher rapid watch/stop cycles without crashing")

                // 10. Extreme regressions: CompareModel 5x video swap, process cancellation, fail-closed updater, semver, stableKey, APNG cache bypass
                let mp4B = watchDir.appendingPathComponent("clipB.mp4")
                try await MediaConverter.imageToMP4(image: image, destination: mp4B, durationSeconds: 1.0, maxEdge: 320)
                let cmp2 = CompareModel()
                defer { cmp2.teardown() }
                cmp2.enter(primaryURL: mp4, secondaryURL: mp4B, window: nil)
                let waitBothVid = Date(timeIntervalSinceNow: 5)
                while (cmp2.slotA.loading || cmp2.slotB.loading || cmp2.playerA.currentItem == nil || cmp2.playerB.currentItem == nil) && Date() < waitBothVid {
                    try await Task.sleep(nanoseconds: 20_000_000)
                }
                for _ in 0..<5 {
                    cmp2.swap()
                    try await Task.sleep(nanoseconds: 15_000_000)
                }
                try check(cmp2.slotA.url == mp4B && cmp2.slotB.url == mp4 && cmp2.hasAnyVideo,
                          "CompareModel swaps two live video players 5x without AVPlayerItem crash")
                cmp2.loadSlot(.b, url: n2, autoAdapt: false)
                let waitMix = Date(timeIntervalSinceNow: 5)
                while cmp2.slotB.loading && Date() < waitMix {
                    try await Task.sleep(nanoseconds: 15_000_000)
                }
                cmp2.swap()
                cmp2.swap()
                try check(cmp2.slotA.url == mp4B && cmp2.slotB.url == n2 && cmp2.hasAnyVideo,
                          "CompareModel swaps video+image safely after repeated toggles")

                let tCancel0 = CFAbsoluteTimeGetCurrent()
                let sleepTask = Task {
                    await VideoCompatibilityBridge.runCancellableProcess(
                        URL(fileURLWithPath: "/bin/sleep"),
                        arguments: ["30"],
                        timeoutSeconds: 30
                    )
                }
                try await Task.sleep(nanoseconds: 120_000_000)
                sleepTask.cancel()
                _ = await sleepTask.value
                let cancelElapsed = CFAbsoluteTimeGetCurrent() - tCancel0
                try check(cancelElapsed < 3.0, "VideoCompatibilityBridge cancels child process promptly without hanging")

                let failClosedDir = directory.appendingPathComponent("update-failclosed-test", isDirectory: true)
                try FileManager.default.createDirectory(at: failClosedDir, withIntermediateDirectories: true)
                let fcPkg = failClosedDir.appendingPathComponent(pkgName)
                try fakeBytes.write(to: fcPkg)
                try JSONEncoder().encode(UpdateChecker.CacheMeta(version: "9.9.1", assetName: pkgName, size: Int64(fakeBytes.count), sha256: fakeSHA))
                    .write(to: failClosedDir.appendingPathComponent(UpdateChecker.cacheMetaName))
                try check(UpdateChecker.findCachedPackage(version: "9.9.1", assetName: pkgName, expectedSize: Int64(fakeBytes.count), expectedSHA256: "", in: failClosedDir) == nil,
                          "UpdateChecker fails closed when expected SHA-256 is empty")
                try check(UpdateChecker.parseSHA256Manifest("deadbeef  \(pkgName)\n", assetName: pkgName).isEmpty
                    && UpdateChecker.parseSHA256Manifest("\(fakeSHA) *\(pkgName)\n", assetName: pkgName) == fakeSHA,
                          "UpdateChecker manifest parser accepts valid 64-hex SHA-256 and rejects truncated digests")
                try check(!UpdateChecker.isNewer(remote: "1.12.0-beta.1", current: "1.12.0")
                    && UpdateChecker.isNewer(remote: "1.12.0", current: "1.12.0-beta.1")
                    && UpdateChecker.isNewer(remote: "1.12.0-beta.2", current: "1.12.0-beta.1")
                    && !UpdateChecker.isNewer(remote: "1.12.0+build.9", current: "1.12.0"),
                          "UpdateChecker prerelease semver compares release > prerelease and ignores build metadata")

                let k1 = VideoCompatibilityBridge.stableKey(for: n1)
                let k2 = VideoCompatibilityBridge.stableKey(for: n1)
                try check(k1 == k2 && k1.count == 16, "VideoCompatibilityBridge stableKey returns deterministic 16-hex FNV-1a key")

                let apngURL = directory.appendingPathComponent("动画.png")
                if let apngDest = CGImageDestinationCreateWithURL(apngURL as CFURL, "public.png" as CFString, 2, nil) {
                    let pngProps = [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGDelayTime: 0.2]] as CFDictionary
                    CGImageDestinationAddImage(apngDest, image, pngProps)
                    CGImageDestinationAddImage(apngDest, try ImageEngine.apply([.flipHorizontal], to: image), pngProps)
                    if CGImageDestinationFinalize(apngDest) {
                        let apngDet = ImageEngine.details(apngURL)
                        let isoLoader = ImageLoadService()
                        let apngLoaded = try await isoLoader.load(apngURL, page: 0, priority: .foreground)
                        try check(apngDet.isAnimated && apngLoaded.details.isAnimated && isoLoader.cacheUsage.count == 0,
                                  "APNG is marked animated and skipped by ImageLoadService cache")
                    }
                }

                // 11. Detailed video transcode options (FFmpeg + native AVAssetReader/Writer), trimmed GIF, and fail-closed verification
                let tcDir = directory.appendingPathComponent("transcode-test", isDirectory: true)
                try FileManager.default.createDirectory(at: tcDir, withIntermediateDirectories: true)
                let tcSrc = tcDir.appendingPathComponent("source.mp4")
                try await MediaConverter.imageToMP4(image: image, destination: tcSrc, durationSeconds: 2.0, maxEdge: 480, fps: 24)

                var ffOpts = VideoTranscodeOptions()
                ffOpts.codec = .h264
                ffOpts.resolution = .custom
                ffOpts.customMaxEdge = 320
                ffOpts.targetFPS = 24
                ffOpts.qualityPreset = .balanced
                ffOpts.audioMode = .mute
                ffOpts.trimEnabled = true
                ffOpts.trimStartSeconds = 0.2
                ffOpts.trimEndSeconds = 1.4
                ffOpts.fastStart = true
                let tcFF = tcDir.appendingPathComponent("out_ff.mp4")
                try await MediaConverter.transcodeVideo(source: tcSrc, destination: tcFF, containerExt: "mp4", options: ffOpts)
                let metaFF = await VideoPlaybackController.probeMetadata(url: tcFF)
                try check(metaFF.width == 320 && metaFF.height % 2 == 0 && metaFF.duration >= 0.9 && metaFF.duration <= 1.6,
                          "Transcode (default/FFmpeg) respects resize, trim duration, and completeness")

                var avOpts = ffOpts
                avOpts.preferNativeAVFoundationForTest = true
                let tcAV = tcDir.appendingPathComponent("out_av.mp4")
                try await MediaConverter.transcodeVideo(source: tcSrc, destination: tcAV, containerExt: "mp4", options: avOpts)
                let metaAV = await VideoPlaybackController.probeMetadata(url: tcAV)
                try check(metaAV.width == 320 && metaAV.height % 2 == 0 && metaAV.duration >= 0.9 && metaAV.duration <= 1.6,
                          "Transcode (native AVAssetReader/Writer) respects resize, trim duration, and completeness")

                let tcGif = tcDir.appendingPathComponent("out.gif")
                try await MediaConverter.videoToGIF(source: tcSrc, destination: tcGif, fps: 10, maxEdge: 240, trimStartSeconds: 0.2, trimEndSeconds: 1.2)
                if let gifSrc = CGImageSourceCreateWithURL(tcGif as CFURL, nil) {
                    try check(CGImageSourceGetCount(gifSrc) >= 2, "Trimmed GIF export writes multiple frames")
                } else {
                    try check(false, "Trimmed GIF export produces readable GIF")
                }

                let badClip = tcDir.appendingPathComponent("corrupt.mp4")
                try Data(repeating: 0x00, count: 2048).write(to: badClip)
                var rejectedCorrupt = false
                do {
                    try await MediaConverter.verifyVideoOutput(url: badClip, expectedDuration: 2.0)
                } catch {
                    rejectedCorrupt = true
                }
                try check(rejectedCorrupt, "verifyVideoOutput fails closed on corrupt output")

                let leftoverTemps = (try? FileManager.default.contentsOfDirectory(atPath: tcDir.path))?.filter { $0.contains(".whitesee-tc-") } ?? []
                try check(leftoverTemps.isEmpty, "Transcode leaves no temporary files behind")

                // 12. Portrait video compact bar, auto-hide setting, and relaxed min window width
                let pvSuite = "local.baicai.yinglan.portrait-video-test." + UUID().uuidString
                let pvDefaults = UserDefaults(suiteName: pvSuite)!
                defer { pvDefaults.removePersistentDomain(forName: pvSuite) }
                let pvSettings = ViewerSettings(defaults: pvDefaults)
                try check(pvSettings.autoHideVideoControls, "autoHideVideoControls defaults to true")
                pvSettings.autoHideVideoControls = false
                try check(!ViewerSettings(defaults: pvDefaults).autoHideVideoControls, "autoHideVideoControls persists false")
                pvSettings.autoHideVideoControls = true
                try check(VideoControlsLayout.isCompact(windowWidth: 1080, isPortraitVideo: true)
                    && VideoControlsLayout.isCompact(windowWidth: 640, isPortraitVideo: false)
                    && !VideoControlsLayout.isCompact(windowWidth: 1080, isPortraitVideo: false),
                          "VideoControlsLayout enables compact mode for portrait video or narrow windows")

                let minSizeVC = ViewerController()
                let minW = minSizeVC.window.minSize.width
                minSizeVC.window.delegate = nil
                minSizeVC.window.contentView = nil
                minSizeVC.window.close()
                minSizeVC.model.cleanup()
                try check(minW <= 420, "macOS viewer minSize width allows narrow portrait windows (got \(minW))")

                let pvModel = ViewerModel()
                pvModel.showGallery = false
                pvModel.loadMemory(image, name: "竖屏测试.mp4")
                pvModel.isVideo = true
                pvModel.mediaKind = .video
                pvModel.details.width = 720
                pvModel.details.height = 1280
                pvSettings.autoHideBars = false
                let pvWindow = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 460, height: 760), styleMask: .borderless, backing: .buffered, defer: false)
                pvWindow.isReleasedWhenClosed = false
                defer { pvModel.cancelImageLoading(); pvWindow.contentView = nil; pvWindow.close(); pvModel.canvas = nil; pvModel.window = nil }
                let pvHost = NSHostingView(rootView: ViewerRoot(model: pvModel, settings: pvSettings))
                pvWindow.contentView = pvHost
                pvHost.frame = CGRect(x: 0, y: 0, width: 460, height: 760)
                pvHost.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(160))
                pvHost.layoutSubtreeIfNeeded()
                let pvCanvasH = pvModel.canvas?.bounds.height ?? 0
                try check(pvModel.isPortraitVideo && pvCanvasH >= 710,
                          "Portrait video overlays floating bar without docked footer or video bar (canvasH=\(pvCanvasH))")

                outcome = .success(())
            } catch {
                outcome = .failure(error)
            }
        }
        let deadline = Date(timeIntervalSinceNow: 45)
        while outcome == nil && Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
        guard let outcome else { task.cancel(); throw ViewerError.message("Media & watch tests timed out") }
        try outcome.get()
    }
}
