import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
enum ViewerInteractionTest {
    static func run(directory: URL, image: CGImage, file: URL) throws {
        var outcome: Result<Void, Error>?
        let task = Task {
            do {
                try await associations()
                try await bars(directory: directory, image: image, file: file)
                outcome = .success(())
            } catch { outcome = .failure(error) }
        }
        let deadline = Date(timeIntervalSinceNow: 25)
        while outcome == nil && Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
        guard let outcome else { task.cancel(); throw ViewerError.message("Interaction tests timed out") }
        try outcome.get()
    }

    private static func associations() async throws {
        let formats = ImageAssociation.formats
        let app = URL(fileURLWithPath: "/Applications/WhiteSee.app", isDirectory: true)
        var handlers = [UTType.jpeg.identifier: app]
        var requests: [String] = []
        var deny = false
        let associations = FileAssociations(appURL: app, lookup: { handlers[$0.identifier] }, assign: { type in
            requests.append(type.identifier)
            if deny { throw CocoaError(.userCancelled) }
            handlers[type.identifier] = app
        })
        associations.refresh()
        associations.selectCommon()
        try SelfTest.check(Set(formats.map(\.id)).count == formats.count && formats.count >= 10 &&
                           associations.selected.contains(UTType.png.identifier) &&
                           !associations.selected.contains(UTType.jpeg.identifier) &&
                           !associations.selected.contains(UTType.pdf.identifier) &&
                           formats.filter { !$0.common }.allSatisfy { !associations.selected.contains($0.id) } && requests.isEmpty,
                           "Common format selection skips existing handlers and specialist formats without changing defaults")
        associations.selected = [UTType.png.identifier]
        await associations.apply()
        try SelfTest.check(requests == [UTType.png.identifier] && associations.selected.isEmpty && !associations.failed,
                           "Only the requested type reaches the mock assigner and its handler is verified")
        deny = true
        associations.selectCommon()
        let count = associations.selected.count
        await associations.apply()
        try SelfTest.check(count >= 2 && associations.failed && requests.count == 2 && associations.selected.count == count && !associations.applying,
                           "System cancellation stops the batch and preserves unconfirmed selections")
        let unchanged = FileAssociations(appURL: app, lookup: { _ in nil }, assign: { _ in })
        unchanged.selected = [UTType.png.identifier]
        await unchanged.apply()
        try SelfTest.check(unchanged.failed && !unchanged.selected.isEmpty, "Unchanged default handlers are not reported as success")
    }

    private static func capture(_ view: NSView, _ path: URL) throws {
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw ViewerError.message("Cannot render viewer test") }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])!.write(to: path)
    }

    private static func bars(directory: URL, image: CGImage, file: URL) async throws {
        let suite = "local.baicai.yinglan.controls-test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = ViewerSettings(defaults: defaults)
        try SelfTest.check(!settings.autoHideBars && settings.panButton == .both && ViewerBar.allCases.allSatisfy { settings[$0] == $0.standard },
                           "Existing layout and left drag remain available by default with new middle drag support")
        settings[.top] = 75; settings[.bottom] = 38; settings[.thumbnails] = 156
        settings.autoHideBars = true; settings.panButton = .middle
        let restored = ViewerSettings(defaults: defaults)
        try SelfTest.check(restored[.top] == 75 && restored[.bottom] == 38 && restored[.thumbnails] == 156 &&
                           restored.autoHideBars && restored.panButton == .middle, "All bar heights, auto-hide and button selection persist independently")
        restored[.top] = -10; restored[.thumbnails] = 900
        try SelfTest.check(restored[.top] == 44 && restored[.thumbnails] == 168, "Stored bar heights are bounded")
        restored.resetBarHeights()
        try SelfTest.check(ViewerBar.allCases.allSatisfy { restored[$0] == $0.standard } && restored.autoHideBars, "Resetting heights preserves auto-hide")
        let reveal = BarReveal()
        func move(_ x: CGFloat, _ y: CGFloat) {
            reveal.track(CGPoint(x: x, y: y), in: CGSize(width: 1040, height: 740), top: 75, bottom: 195, inspector: true)
        }
        move(460, 5); move(460, 70)
        try SelfTest.check(reveal.visible == .top, "Top controls stay visible inside a custom height")
        move(440, 738); move(440, 555)
        try SelfTest.check(reveal.visible == .bottom, "Bottom controls include the resized thumbnail strip")
        move(1038, 340); move(780, 270); move(1018, 22)
        try SelfTest.check(reveal.visible == .right, "The right edge reveals the open inspector")
        move(520, 320)
        try await Task.sleep(for: .milliseconds(420))
        try SelfTest.check(reveal.visible == nil, "Leaving the controls hides them after a short delay")

        let model = ViewerModel()
        model.showGallery = true
        model.loadMemory(image, name: "边栏测试")
        model.items = [file]
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1040, height: 740), styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        defer { model.cancelImageLoading(); window.contentView = nil; window.close(); model.canvas = nil; model.window = nil }
        let host = NSHostingView(rootView: ViewerRoot(model: model, settings: settings))
        window.contentView = host
        host.frame = CGRect(x: 0, y: 0, width: 1040, height: 740)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(130))
        guard let canvas = model.canvas else { throw ViewerError.message("Missing test canvas") }
        canvas.layoutSubtreeIfNeeded()
        let originalBounds = canvas.bounds
        try SelfTest.check(originalBounds.size == host.bounds.size, "Auto-hide lets the image use the whole window")
        let focus = CGPoint(x: 280, y: 340)
        canvas.zoom(by: 1.5, at: focus)
        let rect = canvas.textOverlay.imageRect
        try capture(host, directory.appendingPathComponent("自动隐藏-纯图.png"))
        func tracker(in view: NSView) -> WindowEdgeTracker.TrackingView? {
            if let tracking = view as? WindowEdgeTracker.TrackingView { return tracking }
            for child in view.subviews { if let result = tracker(in: child) { return result } }
            return nil
        }
        guard let tracking = tracker(in: host) else { throw ViewerError.message("Missing edge tracker") }
        try SelfTest.check(tracking.bounds.size == host.bounds.size && tracking.hitTest(focus) == nil,
                           "Edge tracking spans the image without capturing clicks")
        func divider(_ bar: ViewerBar, in view: NSView) -> BarDividerView? {
            if let handle = view as? BarDividerView, handle.bar == bar { return handle }
            for child in view.subviews { if let match = divider(bar, in: child) { return match } }
            return nil
        }
        func dragBar(_ bar: ViewerBar, amount: CGFloat, floating: Bool) async throws {
            guard let handle = divider(bar, in: host) else { throw ViewerError.message("Missing \(bar) drag separator") }
            let original = settings[bar]
            let initial = handle.convert(CGPoint(x: handle.bounds.width * 0.4, y: handle.bounds.midY), to: nil)
            func event(_ type: NSEvent.EventType, _ dy: CGFloat = 0, count: Int = 1) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: CGPoint(x: initial.x, y: initial.y + dy), modifierFlags: [],
                                   timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1)!
            }
            let hits = [-3, 0, 3].map { offset -> Bool in
                let p = handle.convert(CGPoint(x: handle.bounds.width * 0.4, y: handle.bounds.midY + CGFloat(offset)), to: host.superview)
                return host.hitTest(p) === handle
            }
            print("BAR HIT \(bar.rawValue) \(handle.bounds) matches=\(hits)")
            try SelfTest.check(hits.allSatisfy { $0 }, "Mouse can grab the \(bar.rawValue) divider across its hit area")
            handle.mouseDown(with: event(.leftMouseDown))
            handle.mouseDragged(with: event(.leftMouseDragged, amount / 2))
            if floating { tracking.onMove?(nil, tracking.bounds.size) }
            try await Task.sleep(for: .milliseconds(floating ? 420 : 55))
            handle.mouseDragged(with: event(.leftMouseDragged, amount))
            try await Task.sleep(for: .milliseconds(90))
            host.layoutSubtreeIfNeeded()
            let moved = handle.convert(CGPoint(x: handle.bounds.midX, y: handle.bounds.midY), to: nil)
            let expected = original + (bar == .top ? -amount : amount)
            try SelfTest.check(handle.window === window && abs(moved.y - initial.y - amount) <= 1 && settings[bar] == expected,
                               "The \(bar.rawValue) bar follows the pointer through layout changes")
            if floating { try capture(host, directory.appendingPathComponent("鼠标拖动栏高.png")) }
            handle.mouseUp(with: event(.leftMouseUp, amount))
            try SelfTest.check(ViewerSettings(defaults: defaults)[bar] == expected, "Mouse resized \(bar.rawValue) height persists")
            handle.mouseDown(with: event(.leftMouseDown, amount, count: 2))
            handle.mouseUp(with: event(.leftMouseUp, amount, count: 2))
            try SelfTest.check(settings[bar] == bar.standard, "Double click restores only the \(bar.rawValue) bar")
            settings[bar] = original
            try await Task.sleep(for: .milliseconds(80))
        }
        func checkCanvasHit() throws {
            let point = CGPoint(x: 520, y: 370)
            let hit = host.hitTest(point)
            try SelfTest.check(hit === canvas || hit?.isDescendant(of: canvas) == true, "Image gestures reach the canvas through the floating layout")
        }
        try checkCanvasHit()
        // Regression: floating inspector must stay anchored to the right edge even when top/bottom bars are hidden
        // AppKit host.hitTest uses bottom-left coords (y=520 is ~220pt below top of 740pt window).
        model.inspector = .info
        try await Task.sleep(for: .milliseconds(160))
        host.layoutSubtreeIfNeeded()
        let centerHitWithInspector = host.hitTest(CGPoint(x: 520, y: 520))
        let rightHitWithInspector = host.hitTest(CGPoint(x: 900, y: 520))
        try SelfTest.check(centerHitWithInspector === canvas || centerHitWithInspector?.isDescendant(of: canvas) == true,
                           "Floating inspector stays out of window center when bars auto-hide")
        try SelfTest.check(rightHitWithInspector != nil && rightHitWithInspector !== canvas && rightHitWithInspector?.isDescendant(of: canvas) != true,
                           "Floating inspector stays anchored at the trailing edge when bars auto-hide")
        tracking.onMove?(CGPoint(x: 460, y: 12), tracking.bounds.size)
        try await Task.sleep(for: .milliseconds(160))
        host.layoutSubtreeIfNeeded()
        let rightHitTopShown = host.hitTest(CGPoint(x: 900, y: 520))
        try SelfTest.check(rightHitTopShown != nil && rightHitTopShown !== canvas && rightHitTopShown?.isDescendant(of: canvas) != true,
                           "Floating inspector stays at the trailing edge when top bar reveals")
        tracking.onMove?(CGPoint(x: 900, y: 220), tracking.bounds.size)
        try await Task.sleep(for: .milliseconds(420))
        host.layoutSubtreeIfNeeded()
        let centerHitAfterHover = host.hitTest(CGPoint(x: 520, y: 520))
        let rightHitAfterHover = host.hitTest(CGPoint(x: 900, y: 520))
        try SelfTest.check(centerHitAfterHover === canvas || centerHitAfterHover?.isDescendant(of: canvas) == true,
                           "Hovering the floating inspector never shifts it to window center")
        try SelfTest.check(rightHitAfterHover != nil && rightHitAfterHover !== canvas && rightHitAfterHover?.isDescendant(of: canvas) != true,
                           "Hovering the floating inspector keeps it pinned to the right edge")
        model.inspector = nil
        try await Task.sleep(for: .milliseconds(120))
        host.layoutSubtreeIfNeeded()
        tracking.onMove?(CGPoint(x: 510, y: 739), tracking.bounds.size)
        try await Task.sleep(for: .milliseconds(420))
        try checkCanvasHit()
        try capture(host, directory.appendingPathComponent("自动隐藏-下栏.png"))
        try await dragBar(.thumbnails, amount: -24, floating: true)
        model.barsPinned = true
        try await Task.sleep(for: .milliseconds(420))
        try capture(host, directory.appendingPathComponent("自动隐藏-固定.png"))
        try SelfTest.check(canvas === model.canvas && canvas.bounds == originalBounds && canvas.textOverlay.imageRect == rect,
                           "Revealing and pinning controls never changes the zoomed canvas geometry")
        settings.autoHideBars = false
        try await Task.sleep(for: .milliseconds(420))
        host.layoutSubtreeIfNeeded()
        let usedHeight = host.bounds.height - canvas.bounds.height
        try SelfTest.check(abs(usedHeight - 269) <= 4, "Docked bars respect independent top, bottom and gallery heights")
        try await dragBar(.top, amount: 16, floating: false)
        try await dragBar(.thumbnails, amount: -18, floating: false)
        try SelfTest.check(divider(.bottom, in: host) == nil, "Bottom status bar has no draggable divider interfering with thumbnail slider")
        window.contentView = nil
        let titled = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1000, height: 700),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        titled.titleVisibility = .hidden
        titled.titlebarAppearsTransparent = true
        titled.isReleasedWhenClosed = false
        defer { titled.contentView = nil; titled.close() }
        settings.autoHideBars = true
        let nativeHost = NSHostingView(rootView: ViewerRoot(model: model, settings: settings))
        titled.contentView = nativeHost
        nativeHost.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(180))
        guard let edgeView = tracker(in: nativeHost), let close = titled.standardWindowButton(.closeButton),
              let mainCanvas = model.canvas else { throw ViewerError.message("Missing native window controls") }
        print("BARS window=\(nativeHost.bounds) tracker=\(edgeView.bounds) canvas=\(mainCanvas.bounds)")
        try SelfTest.check(close.isHidden, "Native window controls hide during automatic browsing")
        try SelfTest.check(edgeView.bounds.size == nativeHost.bounds.size && mainCanvas.bounds.size == nativeHost.bounds.size,
                           "The title bar does not reserve space above a floating canvas")
        edgeView.onMove?(CGPoint(x: 510, y: 12), edgeView.bounds.size)
        try await Task.sleep(for: .milliseconds(420))
        try SelfTest.check(!close.isHidden, "Revealing the top bar restores native window controls")
        edgeView.onMove?(CGPoint(x: 510, y: 310), edgeView.bounds.size)
        try await Task.sleep(for: .milliseconds(490))
        try SelfTest.check(close.isHidden, "Native controls are hidden again on returning to the image")
        settings.autoHideBars = false
        try await Task.sleep(for: .milliseconds(420))
        try SelfTest.check(!close.isHidden, "Turning off auto-hide restores native window controls")
        titled.contentView = nil
        for category in [SettingsCategory.appearance, .bars, .browsing, .associations] {
            let panel = NSHostingView(rootView: SettingsView(model: model, settings: settings, category: category))
            window.setContentSize(CGSize(width: 790, height: 650))
            window.contentView = panel
            panel.frame = CGRect(x: 0, y: 0, width: 790, height: 650)
            panel.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(160))
            try capture(panel, directory.appendingPathComponent("设置-" + category.title + ".png"))
            window.contentView = nil
        }
    }
}
