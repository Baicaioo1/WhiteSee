import AppKit
import SwiftUI

// A one-point separator with a wider hit area, so it is easy to grab at any display scale.
struct BarDivider: NSViewRepresentable {
    let bar: ViewerBar
    let settings: ViewerSettings
    let reveal: BarReveal

    func makeNSView(context: Context) -> BarDividerView {
        BarDividerView(bar: bar, settings: settings, reveal: reveal)
    }
    func updateNSView(_ view: BarDividerView, context: Context) {
        view.settings = settings
        view.reveal = reveal
    }
    static func dismantleNSView(_ view: BarDividerView, coordinator: ()) { view.cancelDrag() }
}

final class BarDividerView: NSView {
    let bar: ViewerBar
    var settings: ViewerSettings
    weak var reveal: BarReveal?
    private var start: (windowY: CGFloat, height: CGFloat)?
    private var hovering = false { didSet { needsDisplay = true } }
    override var mouseDownCanMoveWindow: Bool { false }

    init(bar: ViewerBar, settings: ViewerSettings, reveal: BarReveal) {
        self.bar = bar
        self.settings = settings
        self.reveal = reveal
        super.init(frame: .zero)
        toolTip = "上下拖动调整\(bar.title)高度，双击恢复默认高度"
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
        setAccessibilityLabel(bar.title + "高度")
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited],
                                       owner: self, userInfo: nil))
    }
    required init?(coder: NSCoder) { fatalError() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeUpDown) }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let active = hovering || start != nil
        let pixel = 1 / max(1, window?.backingScaleFactor ?? 1)
        let y = (bounds.midY / pixel).rounded(.down) * pixel
        (active ? NSColor.controlAccentColor.withAlphaComponent(0.75) : NSColor.separatorColor).setFill()
        NSRect(x: 0, y: y, width: bounds.width, height: active ? 1 : pixel).fill()
        let width: CGFloat = active ? 40 : 26
        let grip = CGRect(x: bounds.midX - width / 2, y: bounds.midY - 1.5, width: width, height: 3)
        (active ? NSColor.controlAccentColor : NSColor.tertiaryLabelColor).setFill()
        NSBezierPath(roundedRect: grip, xRadius: 1.5, yRadius: 1.5).fill()
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            settings[bar] = bar.standard
            return
        }
        start = (event.locationInWindow.y, CGFloat(settings[bar]))
        reveal?.beginResize(bar)
        needsDisplay = true
    }
    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        // Window coordinates stay fixed as the divider moves underneath the pointer.
        let dy = event.locationInWindow.y - start.windowY
        settings[bar] = start.height + (bar == .top ? -dy : dy)
    }
    override func mouseUp(with event: NSEvent) {
        guard start != nil else { return }
        mouseDragged(with: event)
        hovering = bounds.contains(convert(event.locationInWindow, from: nil))
        cancelDrag()
        if !hovering { reveal?.scheduleHide() }
    }
    func cancelDrag() {
        guard start != nil else { return }
        start = nil
        reveal?.endResize(bar)
        needsDisplay = true
    }
}
