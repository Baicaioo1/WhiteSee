import AppKit
import SwiftUI

@MainActor
enum CropTest {
    static func run(directory: URL) throws {
        var outcome: Result<Void, Error>?
        let task = Task { do { try await exercise(directory); outcome = .success(()) } catch { outcome = .failure(error) } }
        let deadline = Date(timeIntervalSinceNow: 40)
        while outcome == nil && Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
        guard let outcome else { task.cancel(); throw ViewerError.message("Crop tests timed out") }
        try outcome.get()
    }
    private static func wait(_ condition: () -> Bool) async throws {
        let deadline = Date(timeIntervalSinceNow: 8)
        while !condition() {
            guard Date() < deadline else { throw ViewerError.message("Crop condition timed out") }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
    }
    private static func alphaFixture() -> CGImage {
        var data = [UInt8](repeating: 0, count: 120 * 100 * 4)
        func pixel(_ x: Int, _ y: Int, _ alpha: UInt8) {
            let offset = (y * 120 + x) * 4
            data[offset] = 35; data[offset + 1] = 140; data[offset + 2] = 220; data[offset + 3] = alpha
        }
        for y in 20..<60 { for x in 25..<85 { pixel(x, y, 255) } }
        pixel(12, 9, 1); pixel(90, 75, 64)
        return CGImage(width: 120, height: 100, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 120 * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue), provider: CGDataProvider(data: Data(data) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }
    private static func capture(_ model: ViewerModel, size: CGSize, to url: URL) throws {
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.appearance = NSAppearance(named: .darkAqua)
        let view = NSHostingView(rootView: ViewerRoot(model: model)); window.contentView = view; view.frame = CGRect(origin: .zero, size: size)
        defer { window.contentView = nil; window.close(); model.canvas = nil; model.window = nil }
        view.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.08))
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw ViewerError.message("Crop screenshot unavailable") }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])!.write(to: url)
    }
    private static func exercise(_ directory: URL) async throws {
        let size = CGSize(width: 1200, height: 800), rect = CGRect(x: 200, y: 150, width: 400, height: 300)
        let exact = CGRect(x: 17, y: 23, width: 317, height: 211)
        try SelfTest.check(CropGeometry.pixels(CropGeometry.normalized(exact, size: size), size: size) == exact, "Crop coordinates round-trip without gaining an extra pixel")
        let moved = CropGeometry.moved(rect, delta: CGPoint(x: -500, y: 900), size: size)
        try SelfTest.check(moved == CGRect(x: 0, y: 500, width: 400, height: 300), "Moving a crop preserves its size and stops at the image edges")
        let extended = CropGeometry.resized(rect, handle: .topRight, delta: CGPoint(x: 100, y: 50), size: size, ratio: nil)
        try SelfTest.check(extended == CGRect(x: 200, y: 150, width: 500, height: 350), "Dragging a crop corner keeps its opposite corner anchored")
        var valid = true
        for handle in CropHandle.allCases {
            for delta in [CGPoint(x: -2000, y: -2000), CGPoint(x: 2000, y: 2000), CGPoint(x: 137, y: -89)] {
                for ratio in [nil, CGFloat(4.0 / 3), CGFloat(9.0 / 16)] as [CGFloat?] {
                    let result = CropGeometry.resized(rect, handle: handle, delta: delta, size: size, ratio: ratio)
                    valid = valid && result.width >= 1 && result.height >= 1 && CGRect(origin: .zero, size: size).contains(result)
                    if let ratio, result.width > 3, result.height > 3 { valid = valid && abs(result.width - result.height * ratio) <= max(1, ratio) }
                }
            }
        }
        try SelfTest.check(valid, "All eight crop handles stay in bounds and honor locked ratios at every edge")
        let drawn = CropGeometry.drawn(from: CGPoint(x: 1000, y: 700), to: CGPoint(x: -100, y: -100), size: size, ratio: 1)
        try SelfTest.check(drawn.width == drawn.height && CGRect(origin: .zero, size: size).contains(drawn), "Reverse-direction square drawing stays inside the image")

        let source = alphaFixture()
        let bounds = try CropGeometry.alphaBounds(source)
        try SelfTest.check(bounds == CGRect(x: 12, y: 24, width: 79, height: 67), "Transparent trimming includes faint alpha and uses the correct vertical coordinates")
        let cropped = try ImageEngine.apply([.crop(CropGeometry.normalized(bounds!, size: CGSize(width: 120, height: 100)))], to: source)
        let bitmap = NSBitmapImageRep(cgImage: cropped)
        try SelfTest.check(cropped.width == 79 && cropped.height == 67 && bitmap.colorAt(x: 0, y: 0)!.alphaComponent > 0 && bitmap.colorAt(x: 78, y: 66)!.alphaComponent > 0.2, "Applying transparent bounds keeps content at both asymmetric corners")
        var highDepth = [UInt16](repeating: 0, count: 4 * 3 * 4)
        highDepth[7] = 1
        let highData = highDepth.withUnsafeBytes { Data($0) }
        let sixteen = CGImage(width: 4, height: 3, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: 32, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder16Little.rawValue | CGImageAlphaInfo.last.rawValue), provider: CGDataProvider(data: highData as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        let faintBounds = try CropGeometry.alphaBounds(sixteen)
        try SelfTest.check(faintBounds == CGRect(x: 1, y: 2, width: 1, height: 1), "16-bit PNG alpha below 1/255 is retained by transparent trimming")
        let faintCrop = try ImageEngine.apply([.crop(CropGeometry.normalized(faintBounds!, size: CGSize(width: 4, height: 3)))], to: sixteen)
        let faintURL = directory.appendingPathComponent("裁剪-16位透明度.png")
        try ImageEngine.export(faintCrop, to: faintURL, kind: .png)
        let faintResult = try ImageEngine.baseImage(faintURL)
        let faintResultBounds = try CropGeometry.alphaBounds(faintResult)
        try SelfTest.check(faintResult.bitsPerComponent == 16 && faintResultBounds == CGRect(x: 0, y: 0, width: 1, height: 1), "Cropped 16-bit PNG export preserves very faint nonzero alpha")
        let emptyContext = CGContext(data: nil, width: 20, height: 20, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        emptyContext.clear(CGRect(x: 0, y: 0, width: 20, height: 20))
        let empty = emptyContext.makeImage()!
        let emptyBounds = try CropGeometry.alphaBounds(empty)
        try SelfTest.check(emptyBounds == nil, "Fully transparent images have no invented content bounds")
        var cancelled = false
        do { _ = try CropGeometry.alphaBounds(source, isCancelled: { true }) } catch is CancellationError { cancelled = true }
        try SelfTest.check(cancelled, "Transparent scanning honors cancellation")

        let model = ViewerModel()
        defer { model.cancelImageLoading() }
        model.loadMemory(source, name: "裁剪透明素材"); model.beginCrop()
        try SelfTest.check(model.cropping && model.cropRect == CropGeometry.unit && model.cropPixelSize == CGSize(width: 120, height: 100), "Entering crop starts with the whole image selected")
        model.setCropAspect(.wide)
        try SelfTest.check(abs(model.cropPixels.width - model.cropPixels.height * 16 / 9) <= 1, "Crop ratio presets constrain the selection")
        model.flipCropAspect()
        try SelfTest.check(model.cropPixels.height > model.cropPixels.width, "Crop aspect can switch between landscape and portrait")
        model.setCustomCropRatio(width: "5", height: "4")
        try SelfTest.check(model.cropAspect == .custom && model.cropRatio == 1.25, "Custom crop ratio is applied")
        model.setCropAspect(.free)
        let accepted = model.setCropDimensions(width: "53", height: "37", drivingWidth: true)
        try SelfTest.check(accepted && model.cropPixels.size == CGSize(width: 53, height: 37), "Pixel input sets exact crop dimensions")
        let previous = model.cropRect
        let rejected = !model.setCropDimensions(width: "999", height: "37", drivingWidth: true)
        try SelfTest.check(rejected && model.cropRect == previous && model.cropNotice != nil, "Oversized pixel input leaves the selection unchanged with a useful message")
        model.setCropAspect(.square)
        let linked = model.setCropDimensions(width: "40", height: "7", drivingWidth: true)
        try SelfTest.check(linked && model.cropPixels.size == CGSize(width: 40, height: 40), "Locked dimensions follow the last edited axis")
        model.trimTransparent(padding: "8")
        try await wait { !model.cropAnalyzing }
        try SelfTest.check(model.cropPixels == CGRect(x: 4, y: 16, width: 95, height: 83) && model.cropAspect == .free && model.edits.isEmpty, "Transparent trim with padding previews the entire content before applying")
        try capture(model, size: CGSize(width: 1080, height: 760), to: directory.appendingPathComponent("裁剪-透明留边.png"))
        try capture(model, size: CGSize(width: 800, height: 530), to: directory.appendingPathComponent("裁剪-最小窗口.png"))
        let previousGrid = ViewerSettings.shared.cropGrid
        do {
            defer { ViewerSettings.shared.cropGrid = previousGrid }
            ViewerSettings.shared.cropGrid = false
            try capture(model, size: CGSize(width: 800, height: 530), to: directory.appendingPathComponent("裁剪-关闭网格.png"))
            ViewerSettings.shared.cropGrid = true
            let contrastModel = ViewerModel()
            defer { contrastModel.cancelImageLoading() }
            let context = CGContext(data: nil, width: 640, height: 480, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            for (name, brightness) in [("白底", CGFloat(1)), ("黑底", CGFloat(0))] {
                context.setFillColor(CGColor(srgbRed: brightness, green: brightness, blue: brightness, alpha: 1))
                context.fill(CGRect(x: 0, y: 0, width: 640, height: 480))
                contrastModel.loadMemory(context.makeImage()!, name: name + "网格可见性检查"); contrastModel.beginCrop()
                contrastModel.setCropDimensions(width: "480", height: "360", drivingWidth: true)
                try capture(contrastModel, size: CGSize(width: 800, height: 600), to: directory.appendingPathComponent("裁剪-" + name + "网格.png"))
            }
        }
        model.commitCrop()
        try SelfTest.check(!model.cropping && model.cgImage?.width == 95 && model.cgImage?.height == 83 && model.edits.count == 1, "Applying a crop updates the preview with exact dimensions")
        let png = directory.appendingPathComponent("裁剪-透明导出.png")
        try ImageEngine.export(model.cgImage!, to: png, kind: .png)
        let exported = NSBitmapImageRep(cgImage: try ImageEngine.baseImage(png))
        try SelfTest.check(exported.pixelsWide == 95 && exported.pixelsHigh == 83 && exported.colorAt(x: 0, y: 0)!.alphaComponent == 0, "Cropped PNG export preserves transparent padding")
        model.undo()
        try SelfTest.check(model.cgImage?.width == 120 && model.cgImage?.height == 100 && model.edits.isEmpty, "Crop undo restores the uncropped image")
        model.beginCrop(); model.setCropDimensions(width: "1", height: "1", drivingWidth: true); model.commitCrop()
        try SelfTest.check(model.cgImage?.width == 1 && model.cgImage?.height == 1, "A one-pixel crop is valid and exports at one pixel")
        model.undo(); model.beginCrop(); model.setCropDimensions(width: "40", height: "30", drivingWidth: true); model.cancelCrop()
        try SelfTest.check(model.edits.isEmpty && model.cgImage?.width == 120, "Canceling a crop discards its selection without applying edits")
        model.loadMemory(empty, name: "全透明"); model.beginCrop(); model.trimTransparent(padding: "0")
        try await wait { !model.cropAnalyzing }
        try SelfTest.check(model.cropRect == CropGeometry.unit && model.cropNotice?.contains("完全透明") == true, "Fully transparent trim leaves the selection intact")
        model.loadMemory(source, name: "待取消"); model.beginCrop(); model.trimTransparent(padding: "0"); model.loadMemory(empty, name: "另一张")
        try await Task.sleep(nanoseconds: 30_000_000)
        try SelfTest.check(!model.cropping && model.cropRect == nil && model.title == "另一张", "An obsolete transparency scan cannot modify a newly opened image")

        let canvasModel = ViewerModel(); canvasModel.loadMemory(source, name: "手势测试"); canvasModel.beginCrop()
        canvasModel.setCropDimensions(width: "60", height: "40", drivingWidth: true)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 480), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let canvas = ImageCanvas(frame: CGRect(x: 0, y: 0, width: 640, height: 480)); canvas.model = canvasModel; window.contentView = canvas
        defer { window.contentView = nil; window.close(); canvasModel.cancelImageLoading() }
        canvas.refresh(); canvas.layoutSubtreeIfNeeded()
        let overlay = canvas.subviews.compactMap { $0 as? CropOverlay }.first!
        let before = canvasModel.cropRect!
        canvasModel.zoom = 3; canvas.refresh(); canvas.layoutSubtreeIfNeeded()
        window.setContentSize(CGSize(width: 800, height: 600)); canvas.layoutSubtreeIfNeeded()
        let projected = CropGeometry.screenRect(before, imageRect: overlay.imageRect)
        try SelfTest.check(canvasModel.cropRect == before && overlay.selection == projected, "Zooming and resizing keep crop geometry attached to the image")
        let start = CGPoint(x: projected.midX, y: projected.midY)
        func event(_ type: NSEvent.EventType, point: CGPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: overlay.convert(point, to: nil), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        overlay.mouseDown(with: event(.leftMouseDown, point: start))
        overlay.mouseDragged(with: event(.leftMouseDragged, point: CGPoint(x: start.x + overlay.imageRect.width / 120 * 5, y: start.y)))
        overlay.mouseUp(with: event(.leftMouseUp, point: start))
        try SelfTest.check(canvasModel.cropPixels.minX == 35 && canvasModel.cropPixels.width == 60, "Dragging inside the native crop overlay moves the existing selection")
        let corner = CropHandle.topRight.point(in: overlay.selection!)
        overlay.mouseDown(with: event(.leftMouseDown, point: corner))
        overlay.mouseDragged(with: event(.leftMouseDragged, point: CGPoint(x: corner.x + overlay.imageRect.width / 120 * 10, y: corner.y + overlay.imageRect.height / 100 * 5)))
        overlay.mouseUp(with: event(.leftMouseUp, point: corner))
        try SelfTest.check(canvasModel.cropPixels.width == 70 && canvasModel.cropPixels.height == 45 && canvasModel.cropPixels.minX == 35, "Dragging a native crop handle resizes rather than replacing the selection")

        let large = directory.appendingPathComponent("裁剪原尺寸.png")
        try ImageEngine.export(SelfTest.fixture(width: 12000, height: 120), to: large, kind: .png)
        let fileModel = ViewerModel(imageLoader: ImageLoadService())
        defer { fileModel.cancelImageLoading() }
        fileModel.items = [large]; fileModel.select(0)
        try await wait { !fileModel.loadingImage }
        try SelfTest.check(fileModel.cgImage?.width == 10000, "Large image fixture uses the normal downsampled browsing preview")
        fileModel.beginCrop(); try await wait { !fileModel.cropPreparing }
        try SelfTest.check(fileModel.cropPixelSize == CGSize(width: 12000, height: 120), "Precise crop dimensions use full-resolution pixels rather than preview pixels")
        fileModel.setCropDimensions(width: "1234", height: "67", drivingWidth: true); fileModel.commitCrop()
        try await wait { !fileModel.loadingImage }
        let full = try ImageEngine.baseImage(large)
        let fullCrop = try ImageEngine.apply(fileModel.edits, to: full)
        try SelfTest.check(fullCrop.width == 1234 && fullCrop.height == 67 && full.width == 12000, "Full-resolution export exactly matches typed crop dimensions and preserves the original")
        fileModel.beginCrop(); try await wait { !fileModel.cropPreparing }
        fileModel.setCropDimensions(width: "321", height: "29", drivingWidth: true); fileModel.commitCrop()
        try await wait { !fileModel.loadingImage }
        let sequential = try ImageEngine.apply(fileModel.edits, to: full)
        try SelfTest.check(sequential.width == 321 && sequential.height == 29, "Repeated precise crops keep exact export dimensions through the edit history")
        fileModel.beginCrop(); fileModel.cancelCrop(); try await Task.sleep(nanoseconds: 30_000_000)
        try SelfTest.check(!fileModel.cropping && !fileModel.cropPreparing && fileModel.cropRect == nil, "Canceled full-resolution preparation cannot reopen the crop editor")
    }
}
