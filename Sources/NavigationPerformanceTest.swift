import AppKit
import ImageIO
import SwiftUI

@MainActor
enum NavigationPerformanceTest {
    private final class Probe: @unchecked Sendable {
        private let lock = NSLock()
        private var counts: [String: Int] = [:]
        let blocked: String?
        let gate = DispatchSemaphore(value: 0)
        init(blocked: String? = nil) { self.blocked = blocked }
        func count(_ url: URL) -> Int { lock.lock(); defer { lock.unlock() }; return counts[url.lastPathComponent] ?? 0 }
        func decode(_ url: URL, page: Int, cancelled: () -> Bool) throws -> RenderedImage {
            lock.lock(); counts[url.lastPathComponent, default: 0] += 1; lock.unlock()
            if url.lastPathComponent == blocked { _ = gate.wait(timeout: .now() + 8) }
            return try ImageEngine.load(url, page: page, isCancelled: cancelled)
        }
    }

    static func run(directory: URL) throws {
        var outcome: Result<Void, Error>?
        let task = Task { do { try await exercise(directory: directory); outcome = .success(()) } catch { outcome = .failure(error) } }
        let deadline = Date(timeIntervalSinceNow: 25)
        while outcome == nil && Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
        guard let outcome else { task.cancel(); throw ViewerError.message("Navigation tests timed out") }
        try outcome.get()
    }

    private static func wait(_ condition: () -> Bool) async throws {
        let deadline = Date(timeIntervalSinceNow: 5)
        while !condition() {
            guard Date() < deadline else { throw ViewerError.message("Navigation condition timed out") }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
    }
    private static func fixture(width: Int) -> CGImage {
        let context = CGContext(data: nil, width: width, height: 80, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.clear(CGRect(x: 0, y: 0, width: width, height: 80))
        context.setFillColor(CGColor(srgbRed: 0.25, green: 0.6, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 20, y: 20, width: width - 40, height: 40))
        return context.makeImage()!
    }
    private static func capture(_ model: ViewerModel, to url: URL) throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 720), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.appearance = NSAppearance(named: .darkAqua)
        let view = NSHostingView(rootView: ViewerRoot(model: model))
        window.contentView = view; view.frame = NSRect(x: 0, y: 0, width: 1080, height: 720)
        defer { window.contentView = nil; window.close(); model.window = nil; model.canvas = nil }
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.04))
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw ViewerError.message("无法生成切图预览") }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])!.write(to: url)
    }

    private static func exercise(directory: URL) async throws {
        let folder = directory.appendingPathComponent("切图测试", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let urls = try (0..<6).map { i -> URL in
            let url = folder.appendingPathComponent("图片\(i).png")
            try ImageEngine.export(fixture(width: 100 + i * 10), to: url, kind: .png)
            return url
        }

        let counter = Probe()
        let cache = ImageLoadService(memoryLimit: 128 * 1024, countLimit: 2, decoder: counter.decode)
        _ = try await cache.load(urls[0]); _ = try await cache.load(urls[1]); _ = try await cache.load(urls[0])
        try SelfTest.check(counter.count(urls[0]) == 1 && cache.cacheUsage.hits == 1, "Main-image cache avoids decoding a file twice")
        _ = try await cache.load(urls[2]); _ = try await cache.load(urls[0])
        try SelfTest.check(counter.count(urls[0]) == 1 && cache.cacheUsage.count == 2 && cache.cacheUsage.bytes <= cache.memoryLimit, "Cache keeps recently used images within its count and memory limits")
        _ = try await cache.load(urls[1])
        try SelfTest.check(counter.count(urls[1]) == 2, "Least recently used main image is evicted")
        try ImageEngine.export(fixture(width: 175), to: urls[1], kind: .png)
        let changed = try await cache.load(urls[1])
        try SelfTest.check(changed.cgImage.width == 175 && counter.count(urls[1]) == 3, "Changed files invalidate cached pixels")
        let huge = folder.appendingPathComponent("超出缓存预算.png")
        try ImageEngine.export(fixture(width: 1000), to: huge, kind: .png)
        _ = try await cache.load(huge); _ = try await cache.load(huge)
        try SelfTest.check(counter.count(huge) == 2 && cache.cacheUsage.bytes <= cache.memoryLimit, "Oversized main images are displayed without retaining them in cache")
        let deleted = folder.appendingPathComponent("已移除.png")
        try FileManager.default.copyItem(at: urls[0], to: deleted); _ = try await cache.load(deleted)
        try FileManager.default.removeItem(at: deleted)
        var missingRejected = false
        do { _ = try await cache.load(deleted) } catch { missingRejected = true }
        try SelfTest.check(missingRejected, "Deleted files are not served from stale cache")

        let queuedProbe = Probe(blocked: urls[5].lastPathComponent)
        defer { queuedProbe.gate.signal() }
        let queued = ImageLoadService(decoder: queuedProbe.decode)
        let first = Task { try await queued.load(urls[5]) }
        try await wait { queuedProbe.count(urls[5]) == 1 }
        let skipped = Task { try await queued.load(urls[2]) }
        try await wait { queued.pendingRequestCount == 2 }
        skipped.cancel()
        let latest = Task { try await queued.load(urls[3]) }
        try await wait { queued.pendingRequestCount == 2 }
        first.cancel(); queuedProbe.gate.signal()
        _ = try? await first.value; _ = try? await skipped.value
        let lastImage = try await latest.value
        try SelfTest.check(queuedProbe.count(urls[2]) == 0 && lastImage.cgImage.width == 130, "Cancelled queued navigation skips decoding and the latest request wins")
        try SelfTest.check(queued.pendingRequestCount == 0, "Cancelling loads resolves and removes all waiting requests")

        let sharedProbe = Probe(blocked: urls[5].lastPathComponent)
        defer { sharedProbe.gate.signal() }
        let shared = ImageLoadService(decoder: sharedProbe.decode)
        let one = Task { try await shared.load(urls[5]) }
        try await wait { sharedProbe.count(urls[5]) == 1 }
        let two = Task { try await shared.load(urls[5]) }
        try await wait { shared.pendingRequestCount == 2 }
        sharedProbe.gate.signal()
        _ = try await one.value; _ = try await two.value
        try SelfTest.check(sharedProbe.count(urls[5]) == 1, "Concurrent requests for the same main image share a decode")

        let navigationProbe = Probe(blocked: urls[1].lastPathComponent)
        defer { navigationProbe.gate.signal() }
        let navigation = ImageLoadService(decoder: navigationProbe.decode)
        let model = ViewerModel(imageLoader: navigation)
        defer { model.cancelImageLoading() }
        model.items = urls; model.select(0)
        try await wait { model.currentURL == urls[0] && !model.loadingImage }
        try await wait { navigationProbe.count(urls[1]) == 1 }
        model.zoom = 2.25
        let before = model.cgImage
        try capture(model, to: directory.appendingPathComponent("切图-开始前.png"))
        model.select(1)
        try await Task.sleep(nanoseconds: 80_000_000)
        try SelfTest.check(model.loadingImage && !model.busy && !model.showImageLoadingIndicator, "Short navigation waits show no central spinner or immediate loading indicator")
        try capture(model, to: directory.appendingPathComponent("切图-短暂等待.png"))
        try await wait { model.showImageLoadingIndicator }
        try SelfTest.check(model.cgImage === before && model.zoom == 2.25 && model.title == urls[0].lastPathComponent && model.currentURL == urls[0] && model.countLabel == "1 / 6", "Previous image, zoom, file identity and counter remain consistent while loading")
        try capture(model, to: directory.appendingPathComponent("切图-角落提示.png"))
        model.addEdit(.rotate)
        try SelfTest.check(model.edits.isEmpty, "Pending navigation cannot apply edits to mismatched pixels and file names")
        model.select(2); model.select(3)
        try SelfTest.check(!model.showImageLoadingIndicator, "A new navigation request resets the delayed indicator immediately")
        try await wait { model.currentURL == urls[3] && !model.loadingImage }
        try SelfTest.check(model.cgImage?.width == 130 && model.title == urls[3].lastPathComponent && model.countLabel == "4 / 6" && model.error == nil && navigationProbe.count(urls[2]) == 0, "Rapid navigation commits only the final image and matching metadata")
        navigationProbe.gate.signal()
        try await wait { navigationProbe.count(urls[4]) == 1 && navigation.pendingRequestCount == 0 }
        let hits = navigation.cacheUsage.hits
        model.select(4)
        try await wait { model.currentURL == urls[4] && !model.loadingImage }
        try SelfTest.check(navigation.cacheUsage.hits > hits && navigationProbe.count(urls[4]) == 1 && !model.showImageLoadingIndicator, "Neighbor preloading serves the next main image directly from cache")
        let bitmap = NSBitmapImageRep(cgImage: model.cgImage!)
        try SelfTest.check(bitmap.colorAt(x: 1, y: 1)!.alphaComponent == 0, "Cached PNG main images preserve transparent pixels")
        let exported = directory.appendingPathComponent("缓存透明图片导出.png")
        try ImageEngine.export(model.cgImage!, to: exported, kind: .png)
        let exportedBitmap = NSBitmapImageRep(cgImage: try ImageEngine.baseImage(exported))
        try SelfTest.check(exportedBitmap.colorAt(x: 1, y: 1)!.alphaComponent == 0, "PNG export after cached navigation preserves transparency")

        // Loading clipboard content must also invalidate an older file request and its delayed indicator.
        model.select(0)
        model.loadMemory(fixture(width: 190), name: "测试剪贴板图片")
        try await Task.sleep(nanoseconds: 350_000_000)
        try SelfTest.check(model.currentURL == nil && model.cgImage?.width == 190 && model.title == "测试剪贴板图片" && !model.loadingImage && !model.showImageLoadingIndicator, "Clipboard images cancel older navigation and delayed feedback")

        let multi = folder.appendingPathComponent("多页切换.tiff")
        let destination = CGImageDestinationCreateWithURL(multi as CFURL, "public.tiff" as CFString, 3, nil)!
        for width in [200, 220, 240] { CGImageDestinationAddImage(destination, fixture(width: width), nil) }
        CGImageDestinationFinalize(destination)
        model.items = [multi]; model.select(0)
        try await wait { model.currentURL == multi && !model.loadingImage }
        model.navigate(1); model.navigate(1)
        try await wait { model.page == 2 && !model.loadingImage }
        try SelfTest.check(model.cgImage?.width == 240 && model.details.pages == 3, "Rapid page navigation preserves TIFF page identity")
        model.cancelImageLoading()
    }
}
