import AppKit
import SwiftUI

@MainActor
enum TextRecognitionTest {
    static func run(directory: URL) throws {
        var outcome: Result<Void, Error>?
        let task = Task { do { try await exercise(directory); outcome = .success(()) } catch { outcome = .failure(error) } }
        let deadline = Date(timeIntervalSinceNow: 45)
        while outcome == nil && Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
        guard let outcome else { task.cancel(); throw ViewerError.message("Text selection tests timed out") }
        try outcome.get()
    }
    private static func wait(_ predicate: () -> Bool) async throws {
        let deadline = Date(timeIntervalSinceNow: 12)
        while !predicate() {
            guard Date() < deadline else { throw ViewerError.message("OCR condition timed out") }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }
    private static func event(_ type: NSEvent.EventType, point: CGPoint, view: NSView, shift: Bool = false) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: shift ? [.shift] : [], timestamp: 0, windowNumber: view.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }
    private static func drag(_ overlay: TextSelectionOverlay, from a: CGPoint, to b: CGPoint) {
        overlay.mouseDown(with: event(.leftMouseDown, point: a, view: overlay))
        overlay.mouseDragged(with: event(.leftMouseDragged, point: b, view: overlay))
        overlay.mouseUp(with: event(.leftMouseUp, point: b, view: overlay))
    }
    private static func boundary(_ character: RecognizedCharacter, overlay: TextSelectionOverlay, after: Bool) -> CGPoint {
        let rect = overlay.screenRect(character.bounds!)
        return CGPoint(x: after ? rect.maxX - rect.width * 0.08 : rect.minX + rect.width * 0.08, y: rect.midY)
    }
    private static func capture(_ view: NSView, to url: URL) throws {
        view.layoutSubtreeIfNeeded()
        let scale: CGFloat = 2
        let context = CGContext(data: nil, width: Int(view.bounds.width * scale), height: Int(view.bounds.height * scale), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.scaleBy(x: scale, y: scale)
        let graphics = NSGraphicsContext(cgContext: context, flipped: false)
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = graphics
            NSColor.windowBackgroundColor.setFill(); view.bounds.fill()
            view.displayIgnoringOpacity(view.bounds, in: graphics)
            NSGraphicsContext.restoreGraphicsState()
        }
        try NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!.write(to: url)
    }
    private static func exercise(_ directory: URL) async throws {
        let model = ViewerModel(); model.loadMemory(SelfTest.fixture(), name: "原图拖选测试")
        defer { model.cancelImageLoading() }
        try SelfTest.check(model.hasImage && !model.recognizing && model.inspector == nil, "Image display is ready before automatic recognition starts")
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1080, height: 720), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: ViewerRoot(model: model)); window.contentView = host
        host.frame = CGRect(x: 0, y: 0, width: 1080, height: 720); host.layoutSubtreeIfNeeded()
        defer { window.contentView = nil; window.close(); model.canvas = nil; model.window = nil }
        try await wait { !model.recognizing && !model.recognizedText.lines.isEmpty }
        guard let canvas = model.canvas, let first = model.recognizedText.lines.first(where: { $0.text.contains("YINGLAN") }) else { throw ViewerError.message("Expected image text missing") }
        canvas.refresh(); canvas.layoutSubtreeIfNeeded()
        let overlay = canvas.textOverlay
        try SelfTest.check(model.inspector == nil && !overlay.isHidden, "Original-image selection is available automatically without a panel or mode click")
        let characters = first.characters
        let start = boundary(characters[2], overlay: overlay, after: false), end = boundary(characters[4], overlay: overlay, after: true)
        try SelfTest.check(overlay.hitTest(overlay.convert(start, to: canvas)) === overlay, "Text under the pointer receives selection gestures")
        let blankPoint = CGPoint(x: overlay.imageRect.midX, y: overlay.imageRect.minY + 15)
        try SelfTest.check(overlay.hitTest(overlay.convert(blankPoint, to: canvas)) == nil, "Non-text image regions pass dragging to the original canvas")
        // Both endpoints have the same Y: this must select text, even with a zero-height drag.
        drag(overlay, from: start, to: end)
        try SelfTest.check(model.selectedText == "NGL", "A horizontal drag selects arbitrary letters within a word")
        try await Task.sleep(nanoseconds: 70_000_000)
        try capture(host, to: directory.appendingPathComponent("原图选字-局部文字.png"))
        drag(overlay, from: end, to: start)
        try SelfTest.check(model.selectedText == "NGL", "Right-to-left text dragging preserves the same selection")
        let pasteboard = NSPasteboard.withUniqueName(); defer { pasteboard.releaseGlobally() }
        let copied = model.copySelectedText(to: pasteboard)
        try SelfTest.check(copied && pasteboard.string(forType: .string) == "NGL", "Copy contains the selected letters only")
        let menu = overlay.menu(for: event(.rightMouseDown, point: start, view: overlay))!
        try SelfTest.check(menu.items.first?.title == "复制" && menu.items.first?.isEnabled == true && model.selectedText == "NGL", "Right-click offers Copy without changing the selected text")
        let full = overlay.screenRect(first.bounds)
        let point = CGPoint(x: full.minX + 1, y: full.midY)
        overlay.mouseDown(with: event(.leftMouseDown, point: point, view: overlay))
        overlay.mouseUp(with: event(.leftMouseUp, point: point, view: overlay))
        try SelfTest.check(model.selectedText.isEmpty, "A single click does not unexpectedly select an entire line")
        let emptyCopy = model.copySelectedText(to: pasteboard)
        try SelfTest.check(!emptyCopy && pasteboard.string(forType: .string) == "NGL", "Empty selection preserves existing clipboard contents")
        guard let second = model.recognizedText.lines.first(where: { $0.text.contains("文字") }), let chinese = second.characters.first(where: { $0.text == "文" }) else { throw ViewerError.message("Chinese OCR fixture missing") }
        drag(overlay, from: boundary(chinese, overlay: overlay, after: false), to: boundary(chinese, overlay: overlay, after: true))
        try SelfTest.check(model.selectedText == "文", "A single Chinese character can be selected on the original image")
        drag(overlay, from: boundary(characters[8], overlay: overlay, after: false), to: boundary(second.characters[4], overlay: overlay, after: true))
        try SelfTest.check(model.selectedText == "2026\nImage", "Cross-line dragging follows reading order and keeps line breaks")
        try await Task.sleep(nanoseconds: 70_000_000)
        try capture(host, to: directory.appendingPathComponent("原图选字-跨行色块.png"))
        model.escape()
        try SelfTest.check(model.selectedText.isEmpty && model.inspector == nil && model.textSelectionEnabled, "Escape clears selection while keeping original-image selection available")
        model.showTextPanel(); model.inspector = nil; canvas.refresh(); canvas.layoutSubtreeIfNeeded()
        try SelfTest.check(!model.recognizing && !overlay.isHidden, "Closing the optional transcript panel leaves original-image selection enabled")
        model.setZoom(1.5); canvas.refresh(); canvas.layoutSubtreeIfNeeded()
        drag(overlay, from: boundary(characters[2], overlay: overlay, after: false), to: boundary(characters[4], overlay: overlay, after: true))
        try SelfTest.check(model.selectedText == "NGL", "Character selection tracks image zoom")
        model.toggleTextSelection(); canvas.refresh()
        try SelfTest.check(overlay.isHidden && model.selectedText.isEmpty && !model.recognizing, "Pausing text selection returns all gestures to image browsing")
        model.toggleTextSelection(); try await wait { !model.recognizing && !model.ocrText.isEmpty }
        try SelfTest.check(model.inspector == nil, "Resuming text selection does not open a side panel")
        model.selectAllText()
        try SelfTest.check(model.selectedText == model.ocrText, "Select-all preserves the complete transcript")
        let allCopied = model.copyAllRecognizedText(to: pasteboard)
        try SelfTest.check(allCopied && pasteboard.string(forType: .string) == model.ocrText, "copyAllRecognizedText copies full transcript cleanly")
        try SelfTest.check(!canvas.mouseDownCanMoveWindow && !overlay.mouseDownCanMoveWindow, "Photo canvas and text overlay never trigger window drag")
        let legacySuite = "local.baicai.yinglan.drag-migrate." + UUID().uuidString
        if let legacyDefaults = UserDefaults(suiteName: legacySuite) {
            defer { legacyDefaults.removePersistentDomain(forName: legacySuite) }
            legacyDefaults.set("window", forKey: "dragAction")
            let migrated = ViewerSettings(defaults: legacyDefaults)
            try SelfTest.check(migrated.dragAction == "pan", "Legacy window dragAction migrates cleanly to pan")
            migrated.dragAction = "window"
            try SelfTest.check(migrated.dragAction == "pan", "Assigning legacy window dragAction coerces to pan")
        }
        model.beginCrop(); canvas.refresh()
        try SelfTest.check(overlay.isHidden && model.cropping, "Crop gestures take precedence over direct text selection")
        model.cancelCrop()
        model.recognize(); try await Task.sleep(nanoseconds: 400_000_000)
        model.loadMemory(SelfTest.fixture(label: "SECOND 8844"), name: "第二张")
        try SelfTest.check(model.selectedText.isEmpty && model.ocrText.isEmpty, "Switching images clears old selection immediately")
        try await wait { !model.recognizing && model.ocrText.contains("8844") }
        try SelfTest.check(!model.ocrText.contains("YINGLAN"), "Cancelled recognition cannot replace the new image text")
        let blank = CGContext(data: nil, width: 500, height: 300, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        blank.setFillColor(CGColor(gray: 1, alpha: 1)); blank.fill(CGRect(x: 0, y: 0, width: 500, height: 300))
        model.loadMemory(blank.makeImage()!, name: "无字图片")
        try await wait { !model.recognizing }
        try SelfTest.check(model.ocrText.isEmpty && model.selectedText.isEmpty, "Text-free images have no stale highlights or text")
        let cancelled = TextRecognitionOperation(); cancelled.cancel()
        var rejected = false
        do { _ = try cancelled.run(blank.makeImage()!) } catch is CancellationError { rejected = true }
        try SelfTest.check(rejected, "Cancelled OCR does not start a Vision request")

        let source = ViewerModel(); source.title = "原始产品.png"
        let auxiliary = ViewerController(purpose: .subject, source: source)
        defer { auxiliary.model.cancelImageLoading(); auxiliary.window.contentView = nil; auxiliary.window.close() }
        auxiliary.model.loadMemory(SelfTest.fixture(label: "SUBJECT"), name: "原始产品.png")
        try SelfTest.check(auxiliary.model.windowPurpose.badge == "主体提取 · 副窗口" && auxiliary.window.title.contains("主体提取"), "Subject results are identified as auxiliary windows in the UI and system window title")
        try SelfTest.check(auxiliary.model.sourceViewer === source && auxiliary.model.sourceTitle == "原始产品.png", "Auxiliary windows retain their source identity")
        auxiliary.window.setContentSize(CGSize(width: 800, height: 530))
        auxiliary.window.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 100_000_000)
        try capture(auxiliary.window.contentView!, to: directory.appendingPathComponent("主体提取-副窗口.png"))
        source.title = "已切换的原图.png"
        try SelfTest.check(auxiliary.model.sourceTitle == "原始产品.png", "The source label stays tied to the image used for extraction")
        let controller = ViewerController()
        defer { controller.model.cancelImageLoading(); controller.window.contentView = nil; controller.window.close() }
        try SelfTest.check(controller.model.windowPurpose.badge == nil && !controller.window.title.contains("副窗口"), "Normal viewers do not show the auxiliary-window badge")
    }
}
