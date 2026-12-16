import AppKit

@MainActor
enum ZoomStabilityTest {
    static func run(_ image: CGImage) throws {
        let model = ViewerModel()
        model.loadMemory(image, name: "缩放测试")
        let canvas = ImageCanvas(frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
        let window = NSWindow(contentRect: canvas.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        canvas.model = model; model.canvas = canvas; window.contentView = canvas
        defer { window.contentView = nil; window.close(); model.canvas = nil }
        func layout() { canvas.refresh(); canvas.layoutSubtreeIfNeeded() }
        layout()
        let initial = canvas.textOverlay.imageRect
        let anchor = CGPoint(x: initial.midX + initial.width * 0.23, y: initial.midY - initial.height * 0.24)
        let startScale = initial.width / model.image!.size.width * window.backingScaleFactor
        let count = 24, factor: CGFloat = 1.035
        // No run-loop yield: successive gesture events can precede SwiftUI's next view update.
        for _ in 0..<count { canvas.zoom(by: factor, at: anchor) }
        let expected = startScale * pow(factor, CGFloat(count))
        let final = canvas.textOverlay.imageRect
        let drift = hypot(final.minX + 0.73 * final.width - anchor.x, final.minY + 0.26 * final.height - anchor.y)
        print("ZOOM burst expected=\(expected) actual=\(model.zoom ?? 0) anchorDrift=\(drift)pt")
        try SelfTest.check(abs((model.zoom ?? 0) - expected) < 0.00001, "Successive zoom inputs accumulate from the currently displayed scale")
        try SelfTest.check(drift < 0.01, "The image detail under an off-centre pointer stays anchored throughout zoom")
        for _ in 0..<count { canvas.zoom(by: 1 / factor, at: anchor) }
        let restored = canvas.textOverlay.imageRect
        try SelfTest.check(hypot(restored.minX - initial.minX, restored.minY - initial.minY) < 0.01 && abs(restored.width - initial.width) < 0.01,
                           "Reversing a zoom burst restores the same framing")
        model.perform(.fit); layout()
        window.setContentSize(NSSize(width: 920, height: 520)); layout()
        let resized = canvas.textOverlay.imageRect
        let resizedZoom = resized.width / model.image!.size.width * window.backingScaleFactor
        model.perform(.zoomIn); model.perform(.zoomIn)
        try SelfTest.check(abs((model.zoom ?? 0) - resizedZoom * 1.25 * 1.25) < 0.00001,
                           "Keyboard zoom after a viewport resize uses the new fit and accumulates every step")

        let suite = "local.baicai.yinglan.pan-test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        canvas.settings = ViewerSettings(defaults: defaults)
        defer { defaults.removePersistentDomain(forName: suite) }
        func left(_ type: NSEvent.EventType, _ point: CGPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: canvas.convert(point, to: nil), modifierFlags: [],
                               timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        func middle(_ type: CGEventType, _ point: CGPoint) -> NSEvent {
            // Build an event locally. Nothing is posted to the user's event stream.
            let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .center)!
            return NSEvent(cgEvent: event)!
        }
        func displacement(_ old: CGRect, _ new: CGRect, _ dx: CGFloat, _ dy: CGFloat) -> Bool {
            hypot(new.minX - old.minX - dx, new.minY - old.minY - dy) < 0.01
        }
        func zoomDrift(_ factor: CGFloat, _ at: CGPoint) -> CGFloat {
            let old = canvas.textOverlay.imageRect
            let u = (at.x - old.minX) / old.width, v = (at.y - old.minY) / old.height
            canvas.zoom(by: factor, at: at)
            let new = canvas.textOverlay.imageRect
            return hypot(new.minX + u * new.width - at.x, new.minY + v * new.height - at.y)
        }
        let a = CGPoint(x: 320, y: 330), b = CGPoint(x: 462, y: 216), c = CGPoint(x: 488, y: 231)
        canvas.zoom(by: 2, at: a)
        let preDrag = canvas.textOverlay.imageRect
        canvas.mouseDown(with: left(.leftMouseDown, a))
        canvas.mouseDragged(with: left(.leftMouseDragged, b))
        layout()
        try SelfTest.check(displacement(preDrag, canvas.textOverlay.imageRect, 142, -114), "Left drag pans by the pointer displacement")
        let heldDrift = zoomDrift(1.25, b)
        let afterZoom = canvas.textOverlay.imageRect
        canvas.mouseDragged(with: left(.leftMouseDragged, c))
        canvas.mouseUp(with: left(.leftMouseUp, c))
        layout()
        try SelfTest.check(heldDrift < 0.01 && displacement(afterZoom, canvas.textOverlay.imageRect, 26, 15),
                           "Dragging through zoom does not reuse the pre-zoom pan offset")

        let newFocus = CGPoint(x: 167, y: 390)
        let beforeBurst = canvas.textOverlay.imageRect
        var worst: CGFloat = 0
        for _ in 0..<35 { worst = max(worst, zoomDrift(1 / 1.048, newFocus)) }
        for _ in 0..<35 { worst = max(worst, zoomDrift(1.048, newFocus)) }
        print("ZOOM pan then refocus maxDrift=\(worst)pt")
        try SelfTest.check(worst < 0.01 && displacement(beforeBurst, canvas.textOverlay.imageRect, 0, 0),
                           "Changing pointer after release preserves a new detail through 70 steps across fit size")
        canvas.settings.panButton = .middle
        let beforeMiddle = canvas.textOverlay.imageRect
        canvas.mouseDown(with: left(.leftMouseDown, a))
        canvas.mouseDragged(with: left(.leftMouseDragged, b))
        canvas.mouseUp(with: left(.leftMouseUp, b))
        layout()
        try SelfTest.check(canvas.textOverlay.imageRect == beforeMiddle, "Middle-only mode ignores left-button panning of a large image")
        let down = middle(.otherMouseDown, a), dragged = middle(.otherMouseDragged, b)
        let actualDelta = CGPoint(x: dragged.locationInWindow.x - down.locationInWindow.x, y: dragged.locationInWindow.y - down.locationInWindow.y)
        canvas.textOverlay.otherMouseDown(with: down)
        canvas.textOverlay.otherMouseDragged(with: dragged)
        try SelfTest.check(canvas.isPanning && abs(actualDelta.x) > 1 && displacement(beforeMiddle, canvas.textOverlay.imageRect, actualDelta.x, actualDelta.y),
                           "Button 2 pans through the OCR overlay")
        let midDrift = zoomDrift(1.16, c), rebased = canvas.textOverlay.imageRect
        let next = middle(.otherMouseDragged, c)
        canvas.textOverlay.otherMouseDragged(with: next)
        canvas.textOverlay.otherMouseUp(with: middle(.otherMouseUp, c))
        try SelfTest.check(!canvas.isPanning && midDrift < 0.01 &&
                           displacement(rebased, canvas.textOverlay.imageRect, next.locationInWindow.x - dragged.locationInWindow.x,
                                        next.locationInWindow.y - dragged.locationInWindow.y),
                           "Middle drag can resume immediately after zoom and stops on release")
        canvas.settings.panButton = .left
        canvas.otherMouseDown(with: down)
        try SelfTest.check(!canvas.isPanning && !PanButton.both.accepts(1) && !PanButton.both.accepts(3),
                           "Left-only mode disables middle pan and leaves other mouse buttons untouched")
        model.perform(.fit); layout()
        try SelfTest.check(canvas.textOverlay.imageRect == resized, "Fit resets the pan and manual scale after mixed input")

        model.setZoom(10)
        canvas.mouseDown(with: left(.leftMouseDown, b))
        let far = CGPoint(x: -12000, y: b.y)
        canvas.mouseDragged(with: left(.leftMouseDragged, far))
        canvas.mouseUp(with: left(.leftMouseUp, far))
        let extreme = canvas.textOverlay.imageRect
        let edge = CGPoint(x: 2, y: canvas.bounds.midY)
        let edgeDrift = max(zoomDrift(0.02, edge), zoomDrift(50, edge))
        print("ZOOM near-edge maxDrift=\(edgeDrift)pt")
        try SelfTest.check(edgeDrift < 0.01 && displacement(extreme, canvas.textOverlay.imageRect, 0, 0),
                           "Deep zoom out and back after a long pan near an edge does not accumulate drag-inset error")
    }
}
