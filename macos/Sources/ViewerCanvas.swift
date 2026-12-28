import AppKit
import SwiftUI

struct CanvasHost: NSViewRepresentable {
    @ObservedObject var model: ViewerModel
    @ObservedObject var settings: ViewerSettings
    var topInset: CGFloat = 0
    var bottomInset: CGFloat = 0
    var animateToken: Int = 0
    var resizingBars: Bool = false
    func makeNSView(context: Context) -> ImageCanvas {
        let view = ImageCanvas()
        view.model = model
        view.settings = settings
        view.topContentInset = topInset
        view.bottomContentInset = bottomInset
        view.resizingBars = resizingBars
        view.lastAnimateToken = animateToken
        model.canvas = view
        return view
    }
    func updateNSView(_ view: ImageCanvas, context: Context) {
        view.settings = settings
        view.resizingBars = resizingBars
        if view.topContentInset != topInset { view.topContentInset = topInset }
        if view.bottomContentInset != bottomInset { view.bottomContentInset = bottomInset }
        if view.lastAnimateToken != animateToken {
            view.lastAnimateToken = animateToken
            if !resizingBars { view.armFitAnimation() }
        }
        view.refresh()
    }
    static func dismantleNSView(_ view: ImageCanvas, coordinator: ()) { view.model?.canvas = nil }
}

final class PassiveImageView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class ImageCanvas: NSView {
    weak var model: ViewerModel?
    var settings = ViewerSettings.shared
    private let imageView = PassiveImageView()
    let textOverlay = TextSelectionOverlay()
    private let cropOverlay = CropOverlay()
    private var pan = CGPoint.zero
    private var dragPoint: CGPoint?
    private var dragButton: Int?
    var isPanning: Bool { dragPoint != nil }
    var topContentInset: CGFloat = 0 { didSet { if oldValue != topContentInset { needsLayout = true } } }
    var bottomContentInset: CGFloat = 0 { didSet { if oldValue != bottomContentInset { needsLayout = true } } }
    var resizingBars: Bool = false
    var lastAnimateToken: Int = 0
    private var animateFitUntil: CFAbsoluteTime = 0
    private var lastWindowOrigin: CGPoint?
    private var lastID: UUID?
    private var lastZoom: CGFloat?
    private var pinchAnchor: CGPoint?
    private var fitLabelUpdatePending = false
    private var imageRect = CGRect.zero
    private var previousImageRect = CGRect.zero
    private var animatingFit = false
    private var fitAnimGen = 0
    private var scrollAccumulator: CGFloat = 0
    private var lastScrollTime: TimeInterval = 0
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    private var imageHasAlpha: Bool {
        guard let model, !model.isVideo, let cg = model.cgImage else { return false }
        switch cg.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return false
        default: return true
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        layerContentsRedrawPolicy = .duringViewResize
        layer?.backgroundColor = settings.canvasBackgroundColor.cgColor
        imageView.wantsLayer = true
        imageView.imageScaling = .scaleAxesIndependently; imageView.animates = true
        addSubview(imageView)
        addSubview(textOverlay); textOverlay.canvas = self; textOverlay.isHidden = true
        addSubview(cropOverlay); cropOverlay.isHidden = true; cropOverlay.canvas = self
        registerForDraggedTypes([.fileURL, .tiff, .png])
    }
    func armFitAnimation() {
        animateFitUntil = CFAbsoluteTimeGetCurrent() + 0.18
        needsLayout = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { endPan(); pinchAnchor = nil }
        if let model { model.window = window }
        DispatchQueue.main.async { [weak self] in guard let self else { return }; self.window?.makeFirstResponder(self); self.model?.prepareImageText() }
    }
    func refresh() {
        guard let model else { return }
        layer?.backgroundColor = settings.canvasBackgroundColor.cgColor
        syncImage(model)
        textOverlay.isHidden = !model.mediaKind.supportsOCR || model.isShowingVideoPlayer || !model.textSelectionEnabled || !model.hasImage || model.cropping || model.loadingImage
        if textOverlay.isHidden, window?.firstResponder === textOverlay { window?.makeFirstResponder(self) }
        textOverlay.sync()
        cropOverlay.isHidden = !model.cropping
        cropOverlay.sync()
        needsLayout = true; needsDisplay = true
        if model.mediaKind.supportsOCR && !model.isShowingVideoPlayer {
            DispatchQueue.main.async { [weak model] in model?.prepareImageText() }
        }
    }

    private func syncImage(_ model: ViewerModel) {
        if lastID != model.imageID {
            lastID = model.imageID; imageView.layer?.removeAllAnimations(); imageView.image = model.image; animateFitUntil = 0; animatingFit = false; fitAnimGen &+= 1; previousImageRect = .zero; pan = .zero; pinchAnchor = nil; endPan()
        }
        if lastZoom != nil && model.zoom == nil { pan = .zero; pinchAnchor = nil; endPan() }
        lastZoom = model.zoom
    }

    private var backingScale: CGFloat { max(1, window?.backingScaleFactor ?? 2) }

    // Both layout and input use the current viewport, including during a full-screen resize.
    var currentPixelZoom: CGFloat? {
        guard let model, let size = model.image?.size, size.width > 0, size.height > 0,
              bounds.width > 0, bounds.height > 0 else { return nil }
        if let zoom = model.zoom { return zoom }
        let width = max(1, bounds.width - 36) * backingScale / size.width
        let availableHeight = max(1, bounds.height - topContentInset - bottomContentInset - 36)
        let height = availableHeight * backingScale / size.height
        switch model.fitMode {
        case "width": return width
        case "height": return height
        case "small": return min(1, width, height)
        case "fill": return max(width, height)
        default: return min(width, height)
        }
    }

    override func layout() {
        super.layout()
        guard let model else { return }
        syncImage(model)
        guard let size = model.image?.size, let zoom = currentPixelZoom else {
            imageView.layer?.removeAllAnimations(); imageView.frame = .zero; imageRect = .zero; needsDisplay = true; return
        }
        let w = size.width * zoom / backingScale, h = size.height * zoom / backingScale
        let appliedTop = model.zoom == nil ? topContentInset : 0
        let appliedBottom = model.zoom == nil ? bottomContentInset : 0
        let viewportHeight = max(1, bounds.height - appliedTop - appliedBottom)
        func limit(_ offset: CGFloat, image: CGFloat, viewport: CGFloat) -> CGFloat {
            // The 24 pt drag inset must not shift a detail near the window edge when
            // shrinking. Keep just one display pixel reachable for manually zoomed images.
            let maximum = model.zoom == nil ? max(0, (image - viewport) / 2 + 24)
                : (image + viewport) / 2 - min(1 / backingScale, image / 2, viewport / 2)
            return min(max(offset, -maximum), maximum)
        }
        pan.x = limit(pan.x, image: w, viewport: bounds.width)
        pan.y = limit(pan.y, image: h, viewport: viewportHeight)
        let centerY = appliedBottom + viewportHeight / 2
        let rect = CGRect(x: bounds.midX - w / 2 + pan.x, y: centerY - h / 2 + pan.y, width: w, height: h)
        let currentOrigin = window != nil ? convert(CGPoint.zero, to: nil) : nil
        layer?.backgroundColor = settings.canvasBackgroundColor.cgColor
        if imageRect != rect {
            let shouldAnimate = animateFitUntil > CFAbsoluteTimeGetCurrent()
                && model.zoom == nil
                && !imageRect.isEmpty
                && !isPanning
                && !resizingBars
                && !(window?.inLiveResize ?? false)
            let previousRect = imageRect
            previousImageRect = previousRect
            imageRect = rect
            if shouldAnimate {
                animateFitUntil = 0
                animatingFit = true
                fitAnimGen &+= 1
                let gen = fitAnimGen
                if let prev = lastWindowOrigin, let cur = currentOrigin {
                    let dx = cur.x - prev.x
                    let dy = cur.y - prev.y
                    if abs(dx) > 0.5 || abs(dy) > 0.5 {
                        imageView.layer?.removeAllAnimations()
                        imageView.frame = previousRect.offsetBy(dx: -dx, dy: -dy)
                    }
                }
                NSAnimationContext.runAnimationGroup({ context in
                    context.duration = 0.34
                    context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                    context.allowsImplicitAnimation = true
                    imageView.animator().frame = rect
                }, completionHandler: { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self, self.fitAnimGen == gen else { return }
                        self.animatingFit = false
                        self.needsDisplay = true
                    }
                })
            } else {
                animatingFit = false
                fitAnimGen &+= 1
                imageView.layer?.removeAllAnimations()
                imageView.frame = rect
            }
            needsDisplay = true
        }
        lastWindowOrigin = currentOrigin
        if textOverlay.frame != bounds || textOverlay.imageRect != rect {
            textOverlay.frame = bounds; textOverlay.imageRect = rect; textOverlay.sync()
        }
        if cropOverlay.frame != bounds || cropOverlay.imageRect != rect {
            cropOverlay.frame = bounds; cropOverlay.imageRect = rect; cropOverlay.sync()
        }
        if model.zoom == nil, !fitLabelUpdatePending, abs(model.fittedZoom - zoom) > 0.0001 {
            fitLabelUpdatePending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.fitLabelUpdatePending = false
                guard let model = self.model, model.canvas === self, model.zoom == nil,
                      let latest = self.currentPixelZoom, abs(model.fittedZoom - latest) > 0.0001 else { return }
                model.fittedZoom = latest
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        settings.canvasBackgroundColor.setFill()
        dirtyRect.fill()
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let visible = bounds.intersection(dirtyRect)
        if settings.background == "checker" {
            CheckerTone.draw(in: context, clip: visible, tile: CheckerTone.fullCanvasTile)
        } else if settings.transparencyCheckerboard && imageHasAlpha && !imageRect.isEmpty {
            let clipRect = (animatingFit && !previousImageRect.isEmpty)
                ? visible.intersection(imageRect).intersection(previousImageRect)
                : visible.intersection(imageRect)
            CheckerTone.draw(in: context, clip: clipRect,
                             tile: settings.checkerTone.tile(for: settings.checkerSize))
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        model?.selectedTextIDs = []
        endPan()
        if event.clickCount == 2 {
            switch settings.doubleClick {
            case "zoom":
                if event.modifierFlags.contains(.option) { zoom(by: 2, at: convert(event.locationInWindow, from: nil)) }
                else if model?.zoom == nil { model?.setZoom(1) } else { model?.zoom = nil }
            case "close": window?.performClose(nil)
            case "none": break
            default: window?.toggleFullScreen(nil)
            }
            return
        }
        if settings.dragAction == "copy", imageRect.width <= bounds.width, imageRect.height <= bounds.height, let image = model?.image {
            let writer: NSPasteboardWriting
            if let url = model?.currentURL { writer = url as NSURL } else { writer = image }
            let item = NSDraggingItem(pasteboardWriter: writer)
            item.setDraggingFrame(imageRect, contents: image); beginDraggingSession(with: [item], event: event, source: self); return
        }
        let fits = imageRect.width <= bounds.width && imageRect.height <= bounds.height
        if fits ? settings.dragAction == "pan" : settings.panButton.accepts(0) {
            beginPan(with: event, button: 0)
        }
    }
    override func mouseDragged(with event: NSEvent) { continuePan(with: event, button: 0) }
    override func mouseUp(with event: NSEvent) { if dragButton == 0 { endPan() } }

    override func otherMouseDown(with event: NSEvent) {
        guard event.buttonNumber == 2, settings.panButton.accepts(2) else { super.otherMouseDown(with: event); return }
        beginPan(with: event, button: 2)
    }
    override func otherMouseDragged(with event: NSEvent) {
        guard event.buttonNumber == 2, dragButton == 2 else { super.otherMouseDragged(with: event); return }
        continuePan(with: event, button: 2)
    }
    override func otherMouseUp(with event: NSEvent) {
        guard event.buttonNumber == 2, dragButton == 2 else { super.otherMouseUp(with: event); return }
        endPan()
    }

    private func beginPan(with event: NSEvent, button: Int) {
        guard model?.hasImage == true else { return }
        animateFitUntil = 0
        layoutSubtreeIfNeeded()
        endPan()
        pinchAnchor = nil
        window?.makeFirstResponder(self)
        dragButton = button
        dragPoint = convert(event.locationInWindow, from: nil)
        NSCursor.closedHand.set()
    }

    private func continuePan(with event: NSEvent, button: Int) {
        guard dragButton == button, let previous = dragPoint else { return }
        let current = convert(event.locationInWindow, from: nil)
        // Only consume new motion. Zoom may have changed the entire transform since the last drag event.
        dragPoint = current
        moveImage(by: CGPoint(x: current.x - previous.x, y: current.y - previous.y))
        NSCursor.closedHand.set()
    }

    private func endPan() {
        guard dragButton != nil else { return }
        dragButton = nil
        dragPoint = nil
        NSCursor.arrow.set()
        window?.invalidateCursorRects(for: self)
    }

    private func moveImage(by delta: CGPoint) {
        pinchAnchor = nil
        layoutSubtreeIfNeeded()
        // Keep normal drag limits, but never snap a letterboxed axis back from an anchored zoom.
        func offset(_ start: CGFloat, _ movement: CGFloat, _ image: CGFloat, _ viewport: CGFloat) -> CGFloat {
            let limit = max(0, (image - viewport) / 2 + 24)
            return min(max(start + movement, min(-limit, start)), max(limit, start))
        }
        pan = CGPoint(x: offset(pan.x, delta.x, imageRect.width, bounds.width),
                      y: offset(pan.y, delta.y, imageRect.height, bounds.height))
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    func zoom(by factor: CGFloat, at point: CGPoint) {
        guard let model, factor.isFinite, factor > 0, point.x.isFinite, point.y.isFinite else { return }
        animateFitUntil = 0
        syncImage(model)
        // Finish pending moves and resizes before finding the detail under this particular pointer.
        layoutSubtreeIfNeeded()
        guard let old = currentPixelZoom, let size = model.image?.size,
              !imageRect.isEmpty, imageRect.width > 0, imageRect.height > 0 else { return }
        let value = min(40, max(0.01, old * factor))
        guard value != old, value.isFinite else { return }
        let anchor = CGPoint(x: min(imageRect.maxX, max(imageRect.minX, point.x)),
                             y: min(imageRect.maxY, max(imageRect.minY, point.y)))
        let u = (anchor.x - imageRect.minX) / imageRect.width
        let v = (anchor.y - imageRect.minY) / imageRect.height
        let scale = value / backingScale
        pan = CGPoint(x: anchor.x - bounds.midX + (0.5 - u) * size.width * scale,
                      y: anchor.y - bounds.midY + (0.5 - v) * size.height * scale)
        model.zoom = value
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    override func scrollWheel(with event: NSEvent) {
        guard let model else { return }
        pinchAnchor = nil
        let mode = settings.scrollMode
        let command = event.modifierFlags.contains(.command), option = event.modifierFlags.contains(.option)
        if (option && mode != "move") || (mode == "move" && !command && !option) {
            moveImage(by: CGPoint(x: event.scrollingDeltaX, y: -event.scrollingDeltaY)); return
        }
        if model.cropping {
            let raw = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.008 : event.scrollingDeltaY * 0.1
            let delta = min(4, max(-4, raw))
            zoom(by: exp(delta), at: convert(event.locationInWindow, from: nil)); return
        }
        let pageMode = (command && mode != "page") || (mode == "page" && !command) || (mode == "zoom" && event.hasPreciseScrollingDeltas && abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) * 1.5)
        if pageMode {
            guard event.momentumPhase.isEmpty else { return }
            let value = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
            let now = event.timestamp
            if now - lastScrollTime > 0.35 { scrollAccumulator = 0 }
            lastScrollTime = now; scrollAccumulator += value
            let threshold: CGFloat = event.hasPreciseScrollingDeltas ? 65 : 1
            if abs(scrollAccumulator) >= threshold { model.navigate(scrollAccumulator < 0 ? 1 : -1); scrollAccumulator = 0 }
        } else {
            guard model.mediaKind != .video else { return }
            let raw = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.008 : event.scrollingDeltaY * 0.1
            let delta = min(4, max(-4, raw))
            zoom(by: exp(delta), at: convert(event.locationInWindow, from: nil))
        }
    }
    override func magnify(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if pinchAnchor == nil || event.phase.isEmpty || event.phase.contains(.began) { pinchAnchor = point }
        if !event.phase.contains(.cancelled) { zoom(by: max(0.1, 1 + event.magnification), at: pinchAnchor ?? point) }
        if event.phase.isEmpty || event.phase.contains(.ended) || event.phase.contains(.cancelled) { pinchAnchor = nil }
    }
    override func swipe(with event: NSEvent) { if abs(event.deltaX) > 0 { model?.navigate(event.deltaX > 0 ? -1 : 1) } }
    override func keyDown(with event: NSEvent) {
        guard let model else { return }
        if event.keyCode == 53 { model.escape(); return }
        if event.keyCode == 36, model.cropping { model.commitCrop(); return }
        if model.cropping, [123, 124, 125, 126].contains(event.keyCode) {
            let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
            model.nudgeCrop(x: event.keyCode == 123 ? -step : (event.keyCode == 124 ? step : 0), y: event.keyCode == 125 ? -step : (event.keyCode == 126 ? step : 0)); return
        }
        if (model.isVideo || model.livePhotoVideoURL != nil), !model.cropping {
            if event.charactersIgnoringModifiers == "[" { model.stepVideoFrames(-1); return }
            if event.charactersIgnoringModifiers == "]" { model.stepVideoFrames(1); return }
            if event.keyCode == 123, event.modifierFlags.contains(.shift) { model.stepVideoSeconds(-1); return }
            if event.keyCode == 124, event.modifierFlags.contains(.shift) { model.stepVideoSeconds(1); return }
            if event.charactersIgnoringModifiers == " " {
                if model.livePhotoVideoURL != nil && !model.livePlaybackActive { model.toggleLivePlayback() }
                else { model.mediaPlayer.togglePlay() }
                return
            }
        }
        if event.keyCode == 115 { if !model.items.isEmpty { model.select(0) }; return }
        if event.keyCode == 119 { if !model.items.isEmpty { model.select(model.items.count - 1) }; return }
        if event.charactersIgnoringModifiers == "+" || event.charactersIgnoringModifiers == "=" { model.perform(.zoomIn); return }
        if event.charactersIgnoringModifiers == "-" { model.perform(.zoomOut); return }
        if let action = settings.action(for: event) { model.perform(action) }
        else { super.keyDown(with: event) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        if model?.mediaKind == .video { return model?.videoContextMenu() }
        let menu = NSMenu(); menu.autoenablesItems = false
        if model?.selectedText.isEmpty == false {
            let copy = NSMenuItem(title: "复制选中文字", action: #selector(copySelected), keyEquivalent: "c")
            copy.target = self; menu.addItem(copy); menu.addItem(.separator())
        }
        var actions: [(String, Selector)] = [
            ("复制图片", #selector(copyCurrent)),
            ("贴图置顶", #selector(pinCurrent)),
            ("查看识别全文…", #selector(ocrCurrent))
        ]
        if model?.ocrText.isEmpty == false {
            actions.insert(("复制全部识别文字", #selector(copyAllOCR)), at: 2)
        }
        if model?.mediaKind.supportsSubjectExtraction == true {
            actions.append(("提取主体", #selector(subjectCurrent)))
        }
        actions.append((model?.mediaKind == .livePhoto ? "实况转换与导出…" : "导出副本…", #selector(exportCurrent)))
        for (title, action) in actions {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: ""); item.target = self; item.isEnabled = model?.hasImage == true && model?.loadingImage == false; menu.addItem(item)
        }
        if let url = model?.currentURL {
            menu.addItem(.separator())
            for (title, action) in [("在访达中显示", #selector(revealFile(_:))), ("重命名…", #selector(renameFile(_:))), ("移到废纸篓…", #selector(trashFile(_:)))] {
                let item = NSMenuItem(title: title, action: action, keyEquivalent: ""); item.target = self; item.representedObject = url
                item.isEnabled = action == #selector(revealFile(_:)) || model?.canManageFile(url) == true
                menu.addItem(item)
            }
        }
        return menu
    }
    @objc private func copyCurrent() { model?.copyImage() }
    @objc private func copySelected() { model?.copySelectedText() }
    @objc private func copyAllOCR() { model?.copyAllRecognizedText() }
    @objc private func pinCurrent() { model?.pin() }
    @objc private func ocrCurrent() { model?.showTextPanel() }
    @objc private func subjectCurrent() { model?.extractSubject() }
    @objc private func exportCurrent() { model?.showExport = true }
    @objc private func revealFile(_ sender: NSMenuItem) { if let url = sender.representedObject as? URL { model?.reveal(url) } }
    @objc private func renameFile(_ sender: NSMenuItem) { if let url = sender.representedObject as? URL { model?.rename(url) } }
    @objc private func trashFile(_ sender: NSMenuItem) { if let url = sender.representedObject as? URL { model?.trash(url) } }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let pb = sender.draggingPasteboard
        if let urls = pb.readObjects(forClasses: [NSURL.self]) as? [URL], !urls.isEmpty { model?.open(urls); return true }
        if let image = NSImage(pasteboard: pb), let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) { model?.loadMemory(cg, name: "拖入的图片"); return true }
        return false
    }

    func centerForCrop() { endPan(); pinchAnchor = nil; pan = .zero; needsLayout = true }
}

extension ImageCanvas: NSDraggingSource {
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
}

final class CropOverlay: NSView {
    weak var canvas: ImageCanvas?
    var imageRect = CGRect.zero
    private(set) var selection: CGRect?
    private enum Drag { case move, resize(CropHandle), draw }
    private var drag: Drag?
    private var start = CGPoint.zero
    private var initial = CGRect.zero
    private var identity: UUID?
    private var ready: Bool { canvas?.model.map { $0.cropping && !$0.cropPreparing && !$0.cropAnalyzing } ?? false }
    func sync() {
        let rect = canvas?.model?.cropRect.map { CropGeometry.screenRect($0, imageRect: imageRect) }
        if rect != selection { selection = rect; window?.invalidateCursorRects(for: self) }
        if !ready || canvas?.model?.imageID != identity { drag = nil }
        needsDisplay = true
    }
    func handle(at point: CGPoint) -> CropHandle? {
        guard let selection else { return nil }
        // Corners take precedence when a very small selection has overlapping hit areas.
        let handles: [CropHandle] = [.bottomLeft, .bottomRight, .topLeft, .topRight, .bottom, .right, .top, .left]
        return handles.first { handle in
            let p = handle.point(in: selection)
            return abs(p.x - point.x) <= 9 && abs(p.y - point.y) <= 9
        }
    }
    private func pixelPoint(_ point: CGPoint, size: CGSize) -> CGPoint {
        CGPoint(x: (point.x - imageRect.minX) / max(1, imageRect.width) * size.width, y: (point.y - imageRect.minY) / max(1, imageRect.height) * size.height)
    }
    override func resetCursorRects() {
        guard ready, let selection else { return }
        addCursorRect(bounds, cursor: .crosshair)
        let inside = selection.intersection(bounds)
        if !inside.isEmpty, !inside.isNull { addCursorRect(inside, cursor: .openHand) }
        for handle in CropHandle.allCases {
            let point = handle.point(in: selection)
            let rect = CGRect(x: point.x - 9, y: point.y - 9, width: 18, height: 18).intersection(bounds)
            if !rect.isEmpty, !rect.isNull { addCursorRect(rect, cursor: handle.x == 0 ? .resizeUpDown : (handle.y == 0 ? .resizeLeftRight : .crosshair)) }
        }
    }
    override func mouseDown(with event: NSEvent) {
        guard ready, let model = canvas?.model else { return }
        window?.makeFirstResponder(canvas)
        let point = convert(event.locationInWindow, from: nil)
        guard imageRect.insetBy(dx: -9, dy: -9).contains(point) else { return }
        start = pixelPoint(point, size: model.cropPixelSize); initial = model.cropPixels; identity = model.imageID
        if event.modifierFlags.contains(.option) { drag = .draw }
        else if let handle = handle(at: point) { drag = .resize(handle) }
        else if selection?.contains(point) == true { drag = .move }
        else { drag = .draw }
    }
    override func mouseDragged(with event: NSEvent) {
        guard ready, let drag, let model = canvas?.model, identity == model.imageID else { return }
        let point = pixelPoint(convert(event.locationInWindow, from: nil), size: model.cropPixelSize)
        let delta = CGPoint(x: point.x - start.x, y: point.y - start.y)
        let ratio = model.cropRatio ?? (event.modifierFlags.contains(.shift) ? 1 : nil)
        let rect: CGRect
        switch drag {
        case .move: rect = CropGeometry.moved(initial, delta: delta, size: model.cropPixelSize)
        case .resize(let handle): rect = CropGeometry.resized(initial, handle: handle, delta: delta, size: model.cropPixelSize, ratio: ratio)
        case .draw: rect = CropGeometry.drawn(from: start, to: point, size: model.cropPixelSize, ratio: ratio)
        }
        model.setCropSelection(CropGeometry.normalized(rect, size: model.cropPixelSize)); sync()
    }
    override func mouseUp(with event: NSEvent) { drag = nil }
    override func otherMouseDown(with event: NSEvent) { canvas?.otherMouseDown(with: event) }
    override func otherMouseDragged(with event: NSEvent) { canvas?.otherMouseDragged(with: event) }
    override func otherMouseUp(with event: NSEvent) { canvas?.otherMouseUp(with: event) }
    override func scrollWheel(with event: NSEvent) { canvas?.scrollWheel(with: event) }
    override func magnify(with event: NSEvent) { canvas?.magnify(with: event) }
    override func draw(_ dirtyRect: NSRect) {
        let dim = NSBezierPath(rect: bounds); dim.windingRule = .evenOdd
        if let selection { dim.appendRect(selection) }
        NSColor.black.withAlphaComponent(0.55).setFill(); dim.fill()
        guard let selection else { return }
        func strokeGuide(_ path: NSBezierPath, width: CGFloat) {
            // A dark outline and light core keep guides visible over both light and dark pixels.
            NSColor.black.withAlphaComponent(0.75).setStroke(); path.lineWidth = width + 2; path.stroke()
            NSColor.white.withAlphaComponent(0.9).setStroke(); path.lineWidth = width; path.stroke()
        }
        if canvas?.settings.cropGrid == true {
            let grid = NSBezierPath()
            for i in 1...2 {
                let x = selection.minX + selection.width * CGFloat(i) / 3, y = selection.minY + selection.height * CGFloat(i) / 3
                grid.move(to: CGPoint(x: x, y: selection.minY)); grid.line(to: CGPoint(x: x, y: selection.maxY))
                grid.move(to: CGPoint(x: selection.minX, y: y)); grid.line(to: CGPoint(x: selection.maxX, y: y))
            }
            strokeGuide(grid, width: 1)
        }
        strokeGuide(NSBezierPath(rect: selection), width: 1.5)
        for handle in CropHandle.allCases {
            let point = handle.point(in: selection)
            let rect = CGRect(x: point.x - 3.5, y: point.y - 3.5, width: 7, height: 7)
            NSColor.white.setFill(); NSBezierPath(roundedRect: rect, xRadius: 1.5, yRadius: 1.5).fill()
            NSColor.black.withAlphaComponent(0.6).setStroke(); NSBezierPath(rect: rect).stroke()
        }
    }
}
