import AppKit

@MainActor
enum CanvasAppearanceTest {
    static func run(directory: URL) throws {
        let suite = "local.baicai.yinglan.canvas-test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = ViewerSettings(defaults: defaults)
        settings.background = "custom"
        settings.customCanvasColor = "#223344"
        settings.transparencyCheckerboard = true

        let context = CGContext(data: nil, width: 256, height: 256, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.clear(CGRect(x: 0, y: 0, width: 256, height: 256))
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 64, y: 64, width: 128, height: 128))
        context.setFillColor(CGColor(srgbRed: 0.15, green: 0.36, blue: 0.82, alpha: 0.5))
        context.fill(CGRect(x: 80, y: 208, width: 96, height: 32))
        let image = context.makeImage()!
        let png = directory.appendingPathComponent("透明背景测试.png")
        try ImageEngine.export(image, to: png, kind: .png)

        let model = ViewerModel()
        model.loadMemory(try ImageEngine.baseImage(png), name: "透明背景测试")
        model.zoom = 1
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        let canvas = ImageCanvas(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
        canvas.model = model; canvas.settings = settings
        window.contentView = canvas

        func capture() throws -> NSBitmapImageRep {
            canvas.refresh(); canvas.layoutSubtreeIfNeeded()
            let scale = window.backingScaleFactor
            guard let bitmapContext = CGContext(data: nil, width: Int(canvas.bounds.width * scale), height: Int(canvas.bounds.height * scale), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw ViewerError.message("无法生成画布检查图。") }
            bitmapContext.scaleBy(x: scale, y: scale)
            canvas.displayIgnoringOpacity(canvas.bounds, in: NSGraphicsContext(cgContext: bitmapContext, flipped: false))
            guard let rendered = bitmapContext.makeImage() else { throw ViewerError.message("无法读取画布检查图。") }
            return NSBitmapImageRep(cgImage: rendered)
        }
        func sample(_ bitmap: NSBitmapImageRep, _ x: CGFloat, _ y: CGFloat) -> NSColor {
            let px = min(bitmap.pixelsWide - 1, max(0, Int(x * CGFloat(bitmap.pixelsWide) / canvas.bounds.width)))
            let py = min(bitmap.pixelsHigh - 1, max(0, bitmap.pixelsHigh - 1 - Int(y * CGFloat(bitmap.pixelsHigh) / canvas.bounds.height)))
            // The test context is explicitly sRGB; avoid colorAt's device-space conversion.
            var components = [UInt](repeating: 0, count: bitmap.samplesPerPixel)
            bitmap.getPixel(&components, atX: px, y: py)
            return NSColor(srgbRed: CGFloat(components[0]) / 255, green: CGFloat(components[1]) / 255, blue: CGFloat(components[2]) / 255, alpha: 1)
        }
        func close(_ a: NSColor, _ b: NSColor) -> Bool {
            abs(a.redComponent - b.redComponent) < 0.035 && abs(a.greenComponent - b.greenComponent) < 0.035 && abs(a.blueComponent - b.blueComponent) < 0.035
        }
        let retina = window.backingScaleFactor
        let left = (canvas.bounds.width - 256 / retina) / 2
        let row = canvas.bounds.midY + 3
        let enabled = try capture()
        let outside = sample(enabled, 20, row)
        if let data = enabled.representation(using: .png, properties: [:]) { try data.write(to: directory.appendingPathComponent("透明棋盘画布预览.png")) }
        try SelfTest.check(close(outside, settings.customBackgroundColor) && close(outside, sample(enabled, 28, row)), "Canvas outside image remains the chosen solid color")
        let tileA = sample(enabled, left + 4, row), tileB = sample(enabled, left + 16, row)
        let contrast = abs(tileA.redComponent - tileB.redComponent)
        try SelfTest.check(settings.checkerTone == .soft && settings.checkerSize == .medium &&
                           contrast > 0.06 && contrast < 0.095 && min(tileA.redComponent, tileB.redComponent) > 0.85,
                           "The default PNG checker is a low-contrast pair of light neutral greys")
        for tone in CheckerTone.allCases {
            settings.checkerTone = tone
            for size in CheckerSize.allCases {
                settings.checkerSize = size
                let tile = tone.tile(for: size)
                try SelfTest.check(tile.width == size.rawValue * 4 && tile.height == tile.width,
                                   "Retina tile for \(tone.rawValue) at \(size.rawValue) pt is drawn at native resolution")
                let bitmap = try capture()
                let a = sample(bitmap, left + 3, row)
                let b = sample(bitmap, left + 3 + size.unit, row)
                let expected: CGFloat = tone == .soft ? 20 : (tone == .graphite ? 17 : 46)
                let delta = abs(a.redComponent - b.redComponent) * 255
                try SelfTest.check(abs(delta - expected) <= 2 && close(outside, sample(bitmap, 20, row)),
                                   "Checker tone \(tone.rawValue) at \(size.rawValue) pt stays inside the PNG bounds")
            }
        }
        let restored = ViewerSettings(defaults: defaults)
        try SelfTest.check(restored.checkerTone == .classic && restored.checkerSize == .large, "Checker appearance survives relaunch")
        settings.checkerTone = .soft; settings.checkerSize = .medium
        let center = sample(enabled, canvas.bounds.midX, row)
        try SelfTest.check(center.redComponent > 0.95 && center.greenComponent < 0.05 && center.blueComponent < 0.05, "Opaque PNG pixels cover the checkerboard")

        settings.transparencyCheckerboard = false
        let disabled = try capture()
        try SelfTest.check(close(sample(disabled, left + 4, row), settings.customBackgroundColor), "Turning off transparency checkerboard reveals solid canvas")

        settings.transparencyCheckerboard = true
        model.zoom = 2
        let enlarged = try capture()
        let zoomedLeft = (canvas.bounds.width - 512 / retina) / 2
        try SelfTest.check(abs(sample(enlarged, zoomedLeft + 4, row).redComponent - sample(enlarged, zoomedLeft + 16, row).redComponent) > 0.06 && close(sample(enlarged, 20, row), settings.customBackgroundColor), "Checkerboard follows zoomed image bounds")
        canvas.zoom(by: 1.11, at: CGPoint(x: canvas.bounds.midX, y: row))
        let afterZoom = try capture()
        let aligned = (4...26).allSatisfy { i in
            close(sample(enlarged, zoomedLeft + CGFloat(i), row), sample(afterZoom, zoomedLeft + CGFloat(i), row))
        }
        try SelfTest.check(aligned, "The screen-space checker pattern stays stationary during zoom")
        for tone in CheckerTone.allCases {
            settings.checkerTone = tone
            let bitmap = try capture()
            if let data = bitmap.representation(using: .png, properties: [:]) {
                try data.write(to: directory.appendingPathComponent("透明预览-" + tone.title + ".png"))
            }
        }
        let exported = directory.appendingPathComponent("透明背景导出.png")
        try ImageEngine.export(model.cgImage!, to: exported, kind: .png)
        let result = NSBitmapImageRep(cgImage: try ImageEngine.baseImage(exported))
        try SelfTest.check(result.colorAt(x: 2, y: 128)!.alphaComponent == 0, "Exported PNG keeps transparency without baked-in checkerboard")
        try SelfTest.check(abs(result.colorAt(x: 128, y: 32)!.alphaComponent - 0.5) < 0.01 &&
                           result.colorAt(x: 128, y: 128)!.alphaComponent == 1,
                           "Changing checker styles preserves semi-transparent and opaque alpha on export")
    }
}
