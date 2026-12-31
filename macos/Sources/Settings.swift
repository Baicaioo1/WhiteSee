import AppKit
import SwiftUI

enum WindowMode: String, CaseIterable, Identifiable {
    case fixedFit = "固定窗口 · 仅缩小大图"
    case windowFit = "窗口适应图片 · 仅缩小大图"
    case windowStretch = "窗口与图片适应屏幕"
    case fixedStretch = "固定窗口 · 图片适合窗口"
    case fixedActual = "固定窗口 · 实际像素"
    case fixedCover = "固定窗口 · 图片填满窗口"
    case fullCover = "全屏 · 图片填满屏幕"
    case fullFit = "全屏 · 图片适合屏幕"
    case windowActual = "实际像素 · 窗口适应图片"
    case fixedArea = "窗口与图片适应固定区域"
    var id: String { rawValue }
}

enum ViewerAction: String, CaseIterable, Identifiable {
    case next, previous, zoomIn, zoomOut, fit, actual, fullscreen, immersive, gallery, info, ocr, pin, crop, rotate, flip, slideshow, compare
    var id: String { rawValue }
    var title: String {
        switch self { case .next: return "下一张"; case .previous: return "上一张"; case .zoomIn: return "放大"; case .zoomOut: return "缩小"; case .fit: return "适合窗口"; case .actual: return "实际像素"; case .fullscreen: return "全屏"; case .immersive: return "沉浸模式"; case .gallery: return "缩略图"; case .info: return "媒体信息"; case .ocr: return "文字识别"; case .pin: return "贴图置顶"; case .crop: return "裁剪"; case .rotate: return "顺时针旋转"; case .flip: return "水平翻转"; case .slideshow: return "幻灯片播放 / 暂停"; case .compare: return "A/B 对比" }
    }
    var defaultKey: String {
        switch self { case .next: return "\u{F703}"; case .previous: return "\u{F702}"; case .zoomIn: return "\u{F700}"; case .zoomOut: return "\u{F701}"; case .fit: return "0"; case .actual: return "1"; case .fullscreen: return "f"; case .immersive: return "\t"; case .gallery: return "g"; case .info: return "i"; case .ocr: return "t"; case .pin: return "p"; case .crop: return "c"; case .rotate: return "r"; case .flip: return "h"; case .slideshow: return " "; case .compare: return "b" }
    }
}

enum PanButton: String, CaseIterable, Identifiable {
    case left, middle, both
    var id: String { rawValue }
    var title: String {
        switch self {
        case .left: return "仅左键"
        case .middle: return "仅中键（按住滚轮）"
        case .both: return "左键或中键"
        }
    }
    func accepts(_ button: Int) -> Bool {
        (button == 0 && self != .middle) || (button == 2 && self != .left)
    }
}

enum ViewerBar: String, CaseIterable, Identifiable {
    case top, bottom, thumbnails
    var id: String { rawValue }
    var title: String {
        switch self { case .top: return "顶部工具栏"; case .bottom: return "底部状态栏"; case .thumbnails: return "缩略图栏" }
    }
    var standard: Double {
        switch self { case .top: return 58; case .bottom: return 41; case .thumbnails: return 110 }
    }
    var range: ClosedRange<Double> {
        switch self { case .top: return 44...88; case .bottom: return 34...72; case .thumbnails: return 80...168 }
    }
}

final class ViewerSettings: ObservableObject {
    static let shared = ViewerSettings()
    private let defaults: UserDefaults
    @Published var continueBrowsingEnabled: Bool {
        didSet { defaults.set(continueBrowsingEnabled, forKey: "continueBrowsingEnabled") }
    }
    @Published var showThumbnails: Bool {
        didSet { defaults.set(showThumbnails, forKey: "showThumbnails") }
    }
    @Published var videoVolume: Double {
        didSet {
            let clamped = min(1, max(0, videoVolume.isFinite ? videoVolume : 1))
            if clamped != videoVolume { videoVolume = clamped; return }
            defaults.set(clamped, forKey: "videoVolume")
        }
    }
    @Published var videoMuted: Bool {
        didSet { defaults.set(videoMuted, forKey: "videoMuted") }
    }
    @Published var theme: String { didSet { defaults.set(theme, forKey: "theme") } }
    @Published var background: String { didSet { defaults.set(background, forKey: "background") } }
    @Published var transparencyCheckerboard: Bool { didSet { defaults.set(transparencyCheckerboard, forKey: "transparencyCheckerboard") } }
    @Published var checkerTone: CheckerTone { didSet { defaults.set(checkerTone.rawValue, forKey: "checkerTone") } }
    @Published var checkerSize: CheckerSize { didSet { defaults.set(checkerSize.rawValue, forKey: "checkerSize") } }
    @Published var cropGrid: Bool { didSet { defaults.set(cropGrid, forKey: "cropGrid") } }
    @Published var customCanvasColor: String { didSet { defaults.set(customCanvasColor, forKey: "customCanvasColor") } }
    @Published var interval: Double { didSet { defaults.set(interval, forKey: "interval") } }
    @Published var loop: Bool { didSet { defaults.set(loop, forKey: "loop") } }
    @Published var shuffle: Bool { didSet { defaults.set(shuffle, forKey: "shuffle") } }
    @Published var scrollMode: String { didSet { defaults.set(scrollMode, forKey: "scrollMode") } }
    @Published var thumbnailWheelScroll: Bool { didSet { defaults.set(thumbnailWheelScroll, forKey: "thumbnailWheelScroll") } }
    @Published var keys: [String: String] { didSet { defaults.set(keys, forKey: "keys") } }
    @Published var windowMode: String { didSet { defaults.set(windowMode, forKey: "windowMode") } }
    @Published var doubleClick: String { didSet { defaults.set(doubleClick, forKey: "doubleClick") } }
    @Published var dragAction: String {
        didSet {
            // Window dragging is restricted strictly to the top bar; coerce legacy "window" mode to "pan".
            let normalized = (dragAction == "window") ? "pan" : dragAction
            if normalized != dragAction { dragAction = normalized; return }
            defaults.set(normalized, forKey: "dragAction")
        }
    }
    @Published var panButton: PanButton { didSet { defaults.set(panButton.rawValue, forKey: "panButton") } }
    @Published var autoHideBars: Bool { didSet { defaults.set(autoHideBars, forKey: "autoHideBars") } }
    @Published var autoHideVideoControls: Bool { didSet { defaults.set(autoHideVideoControls, forKey: "autoHideVideoControls") } }
    @Published private var barHeights: [String: Double] { didSet { defaults.set(barHeights, forKey: "barHeights") } }
    subscript(bar: ViewerBar) -> Double {
        get {
            guard let value = barHeights[bar.rawValue], value.isFinite else { return bar.standard }
            return min(bar.range.upperBound, max(bar.range.lowerBound, value.rounded()))
        }
        set {
            guard newValue.isFinite else { return }
            let value = min(bar.range.upperBound, max(bar.range.lowerBound, newValue.rounded()))
            if value != self[bar] { barHeights[bar.rawValue] = value }
        }
    }
    func resetBarHeights() { barHeights = [:] }
    @Published var openingMode: String { didSet { defaults.set(openingMode, forKey: "openingMode") } }
    @Published var globalShortcut: String { didSet { defaults.set(globalShortcut, forKey: "globalShortcut"); GlobalHotKey.shared.register() } }
    @Published var autoCheckUpdates: Bool { didSet { defaults.set(autoCheckUpdates, forKey: "autoCheckUpdates") } }
    @Published var suppressUpdatePrompts: Bool { didSet { defaults.set(suppressUpdatePrompts, forKey: "suppressUpdatePrompts") } }
    @Published var ignoredUpdateVersion: String { didSet { defaults.set(ignoredUpdateVersion, forKey: "ignoredUpdateVersion") } }
    var lastSeenVersion: String {
        get { defaults.string(forKey: "lastSeenVersion") ?? "" }
        set { defaults.set(newValue, forKey: "lastSeenVersion") }
    }
    static let defaultNormalWindowSize = NSSize(width: 1080, height: 720)
    var savedNormalWindowFrame: NSRect? {
        get {
            guard let raw = defaults.string(forKey: "savedNormalWindowFrame") else { return nil }
            let rect = NSRectFromString(raw)
            guard rect.width.isFinite, rect.height.isFinite, rect.width >= 400, rect.height >= 300 else { return nil }
            return rect
        }
        set {
            if let rect = newValue, rect.width.isFinite, rect.height.isFinite, rect.width >= 400, rect.height >= 300 {
                defaults.set(NSStringFromRect(rect), forKey: "savedNormalWindowFrame")
            } else if newValue == nil {
                defaults.removeObject(forKey: "savedNormalWindowFrame")
            }
        }
    }
    func saveNormalWindowFrame(_ rect: NSRect) {
        savedNormalWindowFrame = rect
    }
    func clampedNormalWindowFrame(in visibleFrame: NSRect, minSize: NSSize) -> NSRect {
        let base = savedNormalWindowFrame
        let maxW = max(minSize.width, visibleFrame.width * 0.90)
        let maxH = max(minSize.height, visibleFrame.height * 0.90)
        let targetW = min(maxW, max(minSize.width, (base?.width ?? Self.defaultNormalWindowSize.width).rounded()))
        let targetH = min(maxH, max(minSize.height, (base?.height ?? Self.defaultNormalWindowSize.height).rounded()))
        let x: CGFloat
        let y: CGFloat
        if let base {
            x = min(max(visibleFrame.minX, base.minX), max(visibleFrame.minX, visibleFrame.maxX - targetW))
            y = min(max(visibleFrame.minY, base.minY), max(visibleFrame.minY, visibleFrame.maxY - targetH))
        } else {
            x = visibleFrame.midX - targetW / 2
            y = visibleFrame.midY - targetH / 2
        }
        return NSRect(x: x.rounded(), y: y.rounded(), width: targetW, height: targetH)
    }
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        continueBrowsingEnabled = defaults.bool(forKey: "continueBrowsingEnabled")
        showThumbnails = defaults.object(forKey: "showThumbnails") as? Bool ?? true
        let savedVol = defaults.object(forKey: "videoVolume") as? Double ?? 1.0
        videoVolume = min(1, max(0, savedVol.isFinite ? savedVol : 1.0))
        videoMuted = defaults.bool(forKey: "videoMuted")
        theme = defaults.string(forKey: "theme") ?? "dark"
        background = defaults.string(forKey: "background") ?? "dark"
        transparencyCheckerboard = defaults.object(forKey: "transparencyCheckerboard") as? Bool ?? true
        checkerTone = defaults.string(forKey: "checkerTone").flatMap(CheckerTone.init) ?? .soft
        checkerSize = CheckerSize(rawValue: defaults.integer(forKey: "checkerSize")) ?? .medium
        cropGrid = defaults.object(forKey: "cropGrid") as? Bool ?? true
        customCanvasColor = defaults.string(forKey: "customCanvasColor") ?? "#202124"
        interval = defaults.object(forKey: "interval") as? Double ?? 4
        loop = defaults.object(forKey: "loop") as? Bool ?? true
        shuffle = defaults.bool(forKey: "shuffle")
        scrollMode = defaults.string(forKey: "scrollMode") ?? "zoom"
        thumbnailWheelScroll = defaults.object(forKey: "thumbnailWheelScroll") as? Bool ?? true
        keys = defaults.dictionary(forKey: "keys") as? [String: String] ?? [:]
        windowMode = defaults.string(forKey: "windowMode") ?? WindowMode.fixedStretch.rawValue
        doubleClick = defaults.string(forKey: "doubleClick") ?? "fullscreen"
        let savedDrag = defaults.string(forKey: "dragAction") ?? "pan"
        dragAction = (savedDrag == "window") ? "pan" : savedDrag
        panButton = defaults.string(forKey: "panButton").flatMap(PanButton.init) ?? .both
        autoHideBars = defaults.bool(forKey: "autoHideBars")
        autoHideVideoControls = defaults.object(forKey: "autoHideVideoControls") as? Bool ?? true
        barHeights = defaults.dictionary(forKey: "barHeights") as? [String: Double] ?? [:]
        openingMode = defaults.string(forKey: "openingMode") ?? "differentFolder"
        globalShortcut = defaults.string(forKey: "globalShortcut") ?? "optionCommandN"
        autoCheckUpdates = defaults.object(forKey: "autoCheckUpdates") as? Bool ?? true
        suppressUpdatePrompts = defaults.bool(forKey: "suppressUpdatePrompts")
        ignoredUpdateVersion = defaults.string(forKey: "ignoredUpdateVersion") ?? ""
    }
    var folderToResume: URL? {
        guard continueBrowsingEnabled, let path = defaults.string(forKey: "lastFolder") else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    func rememberBrowsingFolder(_ folder: URL) {
        guard continueBrowsingEnabled else { return }
        defaults.set(folder.path, forKey: "lastFolder")
        objectWillChange.send()
    }

    var canvasBackgroundColor: NSColor {
        if background == "light" { return NSColor(white: 0.92, alpha: 1) }
        if background == "custom" { return customBackgroundColor }
        return NSColor(srgbRed: 0.035, green: 0.038, blue: 0.048, alpha: 1)
    }
    var customBackgroundColor: NSColor {
        let value = UInt32(customCanvasColor.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0x202124
        return NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255, blue: CGFloat(value & 255) / 255, alpha: 1)
    }
    func setCanvasColor(_ color: NSColor) {
        guard let rgb = color.usingColorSpace(.sRGB) else { return }
        let byte: (CGFloat) -> Int = { Int((min(1, max(0, $0)) * 255).rounded()) }
        customCanvasColor = String(format: "#%02X%02X%02X", byte(rgb.redComponent), byte(rgb.greenComponent), byte(rgb.blueComponent))
    }
    func key(for action: ViewerAction) -> String { keys[action.rawValue] ?? action.defaultKey }
    func action(for event: NSEvent) -> ViewerAction? {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return nil }
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        return ViewerAction.allCases.first { self.key(for: $0) == key }
    }
    func assign(_ key: String, to action: ViewerAction) {
        for other in ViewerAction.allCases where other != action && self.key(for: other) == key { keys[other.rawValue] = "" }
        keys[action.rawValue] = key
    }
    static func label(_ key: String) -> String {
        switch key { case "\u{F703}": return "→"; case "\u{F702}": return "←"; case "\u{F700}": return "↑"; case "\u{F701}": return "↓"; case "\t": return "Tab"; case " ": return "Space"; case "": return "未设置"; default: return key.uppercased() }
    }
}

struct ShortcutRecorder: NSViewRepresentable {
    let action: ViewerAction
    @ObservedObject var settings: ViewerSettings
    func makeNSView(context: Context) -> RecordKeyButton {
        let button = RecordKeyButton()
        button.onKey = { settings.assign($0, to: action) }
        return button
    }
    func updateNSView(_ button: RecordKeyButton, context: Context) {
        if !button.recording { button.title = ViewerSettings.label(settings.key(for: action)) }
    }
}

final class RecordKeyButton: NSButton {
    var onKey: ((String) -> Void)?
    var recording = false
    override var acceptsFirstResponder: Bool { true }
    init() { super.init(frame: .zero); bezelStyle = .rounded; target = self; action = #selector(startRecording) }
    required init?(coder: NSCoder) { fatalError() }
    @objc func startRecording() { recording = true; title = "按下一个键…"; window?.makeFirstResponder(self) }
    override func keyDown(with event: NSEvent) {
        guard recording else { super.keyDown(with: event); return }
        if event.keyCode == 53 { recording = false; title = "已取消"; window?.makeFirstResponder(nil); return }
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty, let key = event.charactersIgnoringModifiers?.lowercased(), !key.isEmpty else { return }
        onKey?(key); title = ViewerSettings.label(key); recording = false; window?.makeFirstResponder(nil)
    }
}
