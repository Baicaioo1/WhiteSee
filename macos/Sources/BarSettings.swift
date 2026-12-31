import AppKit
import SwiftUI

struct BarSettingsView: View {
    @ObservedObject var settings: ViewerSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            GroupBox("看图时") {
                VStack(alignment: .leading, spacing: 9) {
                    Toggle("自动隐藏工具栏、缩略图和信息侧栏", isOn: $settings.autoHideBars)
                    Toggle("播放视频时自动隐藏控制栏", isOn: $settings.autoHideVideoControls)
                    Text("视频播放中鼠标静止 1.8 秒后自动淡出悬浮播放栏，暂停或移入鼠标时立即浮现。").font(.caption).foregroundStyle(.secondary)
                    Text("鼠标移到窗口上沿或下沿唤出对应栏，移回图片后自动收起。已打开的信息或文字侧栏可从右沿唤出。")
                    Text("按 Tab 可临时固定这些栏，再按一次恢复自动隐藏。")
                }.font(.callout).frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }
            GroupBox("栏高") {
                VStack(spacing: 16) {
                    preview
                    ForEach(ViewerBar.allCases) { bar in
                        HStack(spacing: 12) {
                            Text(bar.title).frame(width: 76, alignment: .leading)
                            Slider(value: Binding(get: { settings[bar] }, set: { settings[bar] = $0 }),
                                   in: bar.range, step: 1)
                                .accessibilityLabel(bar.title)
                            Text("\(Int(settings[bar])) pt").monospacedDigit().frame(width: 52, alignment: .trailing)
                        }
                    }
                    HStack {
                        Text("在看图窗口上下拖动顶部或缩略图分隔线可调节栏高，双击恢复默认；底部状态栏请在上方滑块调整，避免与缩略图滑块冲突。").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("恢复默认高度") { settings.resetBarHeights() }
                            .disabled(ViewerBar.allCases.allSatisfy { settings[$0] == $0.standard })
                    }
                }.padding(12)
            }
        }
    }

    private var preview: some View {
        VStack(spacing: 2) {
            HStack(spacing: 4) {
                ForEach(0..<3) { _ in Circle().fill(.secondary).frame(width: 5, height: 5) }
                Spacer()
                ForEach(0..<4) { _ in RoundedRectangle(cornerRadius: 2).fill(.secondary).frame(width: 9, height: 6) }
            }.padding(.horizontal, 10).frame(height: settings[.top] / 3).background(.primary.opacity(0.10))
            Image(systemName: "photo").font(.title2).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack(spacing: 4) {
                ForEach(0..<7) { index in
                    RoundedRectangle(cornerRadius: 3).fill(index == 3 ? Color.accentColor.opacity(0.7) : .secondary.opacity(0.25))
                }
            }.padding(4).frame(height: settings[.thumbnails] / 3).background(.primary.opacity(0.06))
            Capsule().fill(.secondary).frame(width: 48, height: 3)
                .frame(maxWidth: .infinity).frame(height: settings[.bottom] / 3).background(.primary.opacity(0.10))
        }
        .frame(width: 252, height: 134)
        .background(.primary.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(.secondary.opacity(0.3)) }
        .accessibilityHidden(true)
    }
}

// Tracks window edges without covering the canvas with a mouse-catching view.
@MainActor
final class BarReveal: ObservableObject {
    enum Edge { case top, bottom, right }
    @Published private(set) var visible: Edge?
    private var hideTask: Task<Void, Never>?
    private var waitingForPointer = false
    @Published private(set) var resizing: ViewerBar?

    func beginResize(_ bar: ViewerBar) {
        show(visible)
        resizing = bar
    }
    func endResize(_ bar: ViewerBar) {
        if resizing == bar { resizing = nil }
    }

    func show(_ edge: Edge?, briefly: Bool = false) {
        hideTask?.cancel()
        hideTask = nil
        waitingForPointer = briefly
        if visible != edge { visible = edge }
        if briefly { scheduleHide(delay: 1600) }
    }

    func scheduleHide(delay: Int = 320) {
        guard resizing == nil, visible != nil, hideTask == nil else { return }
        hideTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            self?.show(nil)
        }
    }

    func track(_ point: CGPoint?, in size: CGSize, top: CGFloat, bottom: CGFloat, inspector: Bool, bottomTrigger: CGFloat = 96) {
        guard resizing == nil else { return }
        guard let point else { scheduleHide(); return }
        let y = point.y, toBottom = size.height - y, toRight = size.width - point.x
        if inspector && toRight <= 306 && (visible == .right || (visible != .top && y > top)) { show(.right) }
        else if y <= 60 || (visible == .top && y <= top + 18) { show(.top) }
        else if toBottom <= bottomTrigger || (visible == .bottom && toBottom <= bottom + 18) { show(.bottom) }
        else if inspector && toRight <= 36 { show(.right) }
        else if !waitingForPointer { scheduleHide() }
    }
}

struct WindowEdgeTracker: NSViewRepresentable {
    let hideWindowButtons: Bool
    var isBottomVisible: Bool = false
    var bottomTrigger: CGFloat = 96
    let onMove: (CGPoint?, CGSize) -> Void

    func makeNSView(context: Context) -> TrackingView { TrackingView() }
    func updateNSView(_ view: TrackingView, context: Context) {
        view.onMove = onMove
        view.isBottomVisible = isBottomVisible
        view.bottomTrigger = bottomTrigger
        if view.hideButtons != hideWindowButtons { view.hideButtons = hideWindowButtons; view.syncButtons() }
    }
    static func dismantleNSView(_ view: TrackingView, coordinator: ()) { view.restoreButtons() }

    final class TrackingView: NSView {
        var onMove: ((CGPoint?, CGSize) -> Void)?
        var hideButtons = false
        var isBottomVisible = false
        var bottomTrigger: CGFloat = 96
        private var armedBottomFromInterior = false
        private var lastY: CGFloat?
        private var hiddenButtons: [NSButton] = []
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override init(frame: NSRect) {
            super.init(frame: frame)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .mouseMoved, .activeAlways],
                                           owner: self, userInfo: nil))
        }
        required init?(coder: NSCoder) { fatalError() }
        override func viewWillMove(toWindow newWindow: NSWindow?) { restoreButtons(); super.viewWillMove(toWindow: newWindow) }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); syncButtons() }
        func restoreButtons() {
            for button in hiddenButtons { button.isHidden = false }
            hiddenButtons.removeAll()
        }
        func syncButtons() {
            guard hideButtons, let window, !window.styleMask.contains(.fullScreen) else { restoreButtons(); return }
            for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                if let button = window.standardWindowButton(kind), !button.isHidden {
                    button.isHidden = true
                    hiddenButtons.append(button)
                }
            }
        }
        override func mouseEntered(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            let toBottom = bounds.height - point.y
            lastY = point.y
            let armThreshold = bottomTrigger + 18
            if toBottom > armThreshold {
                armedBottomFromInterior = true
                onMove?(point, bounds.size)
            } else {
                armedBottomFromInterior = false
            }
        }
        override func mouseExited(with event: NSEvent) {
            armedBottomFromInterior = false
            lastY = nil
            onMove?(nil, bounds.size)
        }
        override func mouseMoved(with event: NSEvent) {
            guard NSEvent.pressedMouseButtons == 0 else { return }
            let point = convert(event.locationInWindow, from: nil)
            let toBottom = bounds.height - point.y
            let armThreshold = bottomTrigger + 18
            if toBottom > armThreshold {
                armedBottomFromInterior = true
            }
            let movingUp = lastY.map { point.y < $0 - 1.5 } ?? false
            lastY = point.y
            if !isBottomVisible && toBottom <= bottomTrigger && (!armedBottomFromInterior || movingUp) {
                return
            }
            onMove?(point, bounds.size)
        }
    }
}
