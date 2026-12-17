import AppKit
import SwiftUI
import VisionKit

final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class PinnedImageView: NSView {
    var image: NSImage
    private let imageView = PassiveImageView()
    private let liveText = ImageAnalysisOverlayView()
    private var analysisToken = UUID()
    private let closeButton = NSButton()
    override var acceptsFirstResponder: Bool { true }
    init(image: NSImage) {
        self.image = image; super.init(frame: .zero)
        wantsLayer = true; layer?.cornerRadius = 8; layer?.masksToBounds = true
        imageView.image = image; imageView.imageScaling = .scaleAxesIndependently; imageView.animates = true; addSubview(imageView)
        liveText.isHidden = true; liveText.trackingImageView = imageView; liveText.preferredInteractionTypes = [.textSelection, .dataDetectors, .imageSubject]; addSubview(liveText)
        closeButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "关闭贴图")
        closeButton.bezelStyle = .inline; closeButton.isBordered = false; closeButton.target = self; closeButton.action = #selector(closePin)
        closeButton.contentTintColor = .white; closeButton.isHidden = true; addSubview(closeButton)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        analyzeText()
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout(); closeButton.frame = NSRect(x: bounds.width - 30, y: bounds.height - 30, width: 24, height: 24)
        let ratio = min(bounds.width / max(1, image.size.width), bounds.height / max(1, image.size.height))
        let size = CGSize(width: image.size.width * ratio, height: image.size.height * ratio)
        imageView.frame = CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
        liveText.frame = bounds; liveText.setContentsRectNeedsUpdate()
    }
    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 0.09, alpha: 0.94).setFill(); bounds.fill()
    }
    override func mouseEntered(with event: NSEvent) { closeButton.isHidden = false }
    override func mouseExited(with event: NSEvent) { closeButton.isHidden = true }
    override func mouseDown(with event: NSEvent) { if event.clickCount == 2 { closePin() } else { window?.performDrag(with: event) } }
    override func scrollWheel(with event: NSEvent) {
        guard let window else { return }
        let frame = window.frame
        guard frame.width > 1, frame.height > 1 else { return }
        let rawDelta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.005 : 0.06)
        let factor = exp(min(4, max(-4, rawDelta)))
        guard factor.isFinite, factor > 0 else { return }
        let width = min(2500, max(70, frame.width * factor)), height = width * frame.height / frame.width
        window.setFrame(NSRect(x: frame.midX - width / 2, y: frame.midY - height / 2, width: width, height: height), display: true)
    }
    override func magnify(with event: NSEvent) {
        guard let window else { return }
        let rect = window.frame
        guard rect.width > 1, rect.height > 1 else { return }
        let factor = min(2, max(0.5, 1 + event.magnification))
        guard factor.isFinite, factor > 0 else { return }
        let width = min(2500, max(70, rect.width * factor)), height = width * rect.height / rect.width
        window.setFrame(NSRect(x: rect.midX - width / 2, y: rect.midY - height / 2, width: width, height: height), display: true)
    }
    override func keyDown(with event: NSEvent) { if event.keyCode == 53 { closePin() } else { super.keyDown(with: event) } }
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        for alpha in [100, 85, 70, 50, 30] {
            let item = NSMenuItem(title: "透明度 \(alpha)%", action: #selector(setOpacity(_:)), keyEquivalent: ""); item.tag = alpha; item.target = self; menu.addItem(item)
        }
        menu.addItem(.separator())
        let shadow = NSMenuItem(title: "显示阴影", action: #selector(toggleShadow), keyEquivalent: ""); shadow.target = self; shadow.state = window?.hasShadow == true ? .on : .off; menu.addItem(shadow)
        let copy = NSMenuItem(title: "复制图片", action: #selector(copyPin), keyEquivalent: ""); copy.target = self; menu.addItem(copy)
        for (title, action) in [("识别并选择文字", #selector(toggleText)), ("顺时针旋转", #selector(rotatePin)), ("水平翻转", #selector(flipPin)), ("垂直翻转", #selector(flipPinVertical)), ("在看图窗口中打开", #selector(openPin))] { let item = NSMenuItem(title: title, action: action, keyEquivalent: ""); item.target = self; menu.addItem(item) }
        let close = NSMenuItem(title: "关闭贴图", action: #selector(closePin), keyEquivalent: ""); close.target = self; menu.addItem(close)
        return menu
    }
    @objc private func setOpacity(_ sender: NSMenuItem) { window?.alphaValue = CGFloat(sender.tag) / 100 }
    @objc private func toggleShadow() { window?.hasShadow.toggle() }
    @objc private func closePin() { window?.close() }
    @objc private func copyPin() { NSPasteboard.general.clearContents(); NSPasteboard.general.writeObjects([image]) }
    @objc private func toggleText() { if liveText.analysis == nil { analyzeText() } else { liveText.isHidden.toggle() } }
    @objc private func rotatePin() { transform(.rotate) }
    @objc private func flipPin() { transform(.flipHorizontal) }
    @objc private func flipPinVertical() { transform(.flipVertical) }
    @objc private func openPin() { if let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) { AppCoordinator.shared.newViewer(image: cg, title: "贴图") } }
    private func transform(_ edit: ImageEdit) {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil), let result = try? ImageEngine.apply([edit], to: cg) else { return }
        image = NSImage(cgImage: result, size: NSSize(width: result.width, height: result.height)); imageView.image = image; needsLayout = true
        if case .rotate = edit, let window { let frame = window.frame; window.contentAspectRatio = NSSize(width: result.width, height: result.height); window.setContentSize(NSSize(width: frame.height, height: frame.width)) }
        analyzeText()
    }
    private func analyzeText() {
        guard ImageAnalyzer.isSupported else { return }
        let token = UUID(); analysisToken = token; liveText.analysis = nil; liveText.isHidden = true
        let source = image
        Task { [weak self] in
            guard let result = try? await ImageAnalyzer().analyze(source, orientation: .up, configuration: .init([.text, .machineReadableCode])), let self, self.analysisToken == token else { return }
            self.liveText.analysis = result; self.liveText.isHidden = !result.hasResults(for: .text)
        }
    }
}

struct TextPinView: View {
    @State var text: String
    var body: some View {
        TextEditor(text: $text).font(.system(size: 15)).foregroundStyle(Color(red: 0.22, green: 0.18, blue: 0.09)).scrollContentBackground(.hidden).padding(14).background(Color(red: 1, green: 0.94, blue: 0.67))
    }
}
