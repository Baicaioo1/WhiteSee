import AppKit
import SwiftUI
import Translation

private let accent = Color(red: 0.57, green: 0.68, blue: 1)

struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            if event.clickCount == 2 {
                window.performZoom(nil)
            } else {
                window.performDrag(with: event)
            }
        }
    }
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ nsView: DragView, context: Context) {}
}

struct ToolButton: View {
    let symbol: String
    let help: String
    var active = false
    var tooltipPlacement: TooltipPlacement = .below
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button {
            FloatingTooltipController.shared.hide()
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .frame(width: 31, height: 30)
                .foregroundStyle(active ? accent : .primary)
                .background(
                    active ? accent.opacity(0.14) : (hovering ? Color.primary.opacity(0.08) : .clear),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .whiteseeTooltip(help, placement: tooltipPlacement)
    }
}

struct EdgeNavArrowButton: View {
    let symbol: String
    let help: String
    let onHoverChange: (Bool) -> Void
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button {
            FloatingTooltipController.shared.hide()
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .frame(width: 44, height: 44)
                .foregroundStyle((hovering || ViewerSettings.shared.theme != "light") ? Color.white : Color.primary)
                .background {
                    ZStack {
                        Color.clear.whiteseeCapsuleGlass(bordered: !hovering)
                        if hovering {
                            Circle().fill(Color(red: 0.04, green: 0.52, blue: 1.0).opacity(0.86))
                        }
                    }
                }
                .overlay {
                    if hovering {
                        Circle().strokeBorder(Color.white.opacity(0.32), lineWidth: 0.75).allowsHitTesting(false)
                    }
                }
        }
        .buttonStyle(.plain)
        .whiteseeTooltip(help, placement: .above)
        .onHover { over in
            hovering = over
            onHoverChange(over)
        }
    }
}

private enum SideNavEdge: Equatable {
    case left, right
}

struct ViewerRoot: View {
    @ObservedObject var model: ViewerModel
    @ObservedObject var settings = ViewerSettings.shared
    @State private var filterPopover = false
    @State private var filterDraft = ""
    @State private var fitAnimationToken = 0
    @State private var hoveringVideoBar = false
    @State private var scrubbingVideo = false
    @State private var videoBarRevealed = true
    @State private var videoBarHideTask: Task<Void, Never>?
    @State private var videoPopoverOpen = false
    @State private var viewportWidth: CGFloat = 1080
    @State private var edgeNavSide: SideNavEdge?
    @State private var hoverLeftNav = false
    @State private var hoverRightNav = false
    @State private var draggingThumbnailSlider = false
    @StateObject private var reveal = BarReveal()
    private var floating: Bool { settings.autoHideBars && model.canOverlayBars && !model.comparing }
    private var docked: Bool { !floating && !model.immersive && !model.comparing }
    private var hasGallery: Bool { model.showGallery && !model.items.isEmpty && !model.cropping }
    private var hasVideoBar: Bool { (model.isVideo || model.livePhotoVideoURL != nil) && !model.cropping }
    private var isPortraitVideo: Bool { model.isPortraitVideo }
    private var useCompactVideoBar: Bool { VideoControlsLayout.isCompact(windowWidth: viewportWidth, isPortraitVideo: isPortraitVideo) }
    private var useCompactTopBar: Bool { viewportWidth < 760 || isPortraitVideo }
    private var topBarHeight: CGFloat { useCompactTopBar ? min(settings[.top], 40) : settings[.top] }
    private var showDockedFooter: Bool { docked && !isPortraitVideo }
    private var shouldShowVideoControls: Bool {
        guard hasVideoBar else { return false }
        if !settings.autoHideVideoControls || model.barsPinned || hoveringVideoBar || scrubbingVideo || videoPopoverOpen {
            return true
        }
        if !model.mediaPlayer.isPlaying { return true }
        if floating && showBottom { return true }
        return videoBarRevealed
    }
    private var showTop: Bool { model.barsPinned || reveal.visible == .top }
    private var showBottom: Bool { model.barsPinned || reveal.visible == .bottom || filterPopover }
    private var bottomHeight: CGFloat { settings[.bottom] + (hasGallery ? settings[.thumbnails] + 1 : 0) }
    private var canvasTopInset: CGFloat { (floating && model.barsPinned) ? (topBarHeight + 1) : 0 }
    private var canvasBottomInset: CGFloat { (floating && model.barsPinned) ? (bottomHeight + 1) : 0 }
    private var canShowSideNav: Bool { model.hasImage && model.items.count > 1 && !model.cropping && !model.busy }
    private var barAnimation: Animation? {
        reveal.resizing == nil ? .timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.34) : nil
    }

    var body: some View {
        Group {
            if model.comparing {
                CompareWorkspaceView(model: model, compare: model.compareModel)
                    .background(Color(nsColor: settings.canvasBackgroundColor))
            } else {
                viewerBody
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .onAppear { syncWindowAppearance() }
        .onChange(of: settings.theme) { _, _ in syncWindowAppearance() }
        .onChange(of: model.showSettings) { _, shown in
            if shown { AppCoordinator.shared.showSettings(for: model) }
            else { AppCoordinator.shared.closeSettingsWindow(); model.focusCanvas() }
        }
        .onChange(of: model.showExport) { _, shown in if !shown { model.focusCanvas() } }
        .onChange(of: model.showBatch) { _, shown in if !shown { model.focusCanvas() } }
        .onChange(of: model.showHelp) { _, shown in if !shown { model.focusCanvas() } }
        .tint(accent)
        .preferredColorScheme(settings.theme == "system" ? nil : (settings.theme == "light" ? .light : .dark))
        .sheet(isPresented: $model.showExport) { ExportView(model: model, batch: false) }
        .sheet(isPresented: $model.showBatch) { ExportView(model: model, batch: true) }
        .sheet(isPresented: $model.showHelp) { HelpView(model: model) }
        .alert("操作未完成", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) { Button("好") { model.error = nil } } message: { Text(model.error ?? "") }
    }

    private var viewerBody: some View {
        VStack(spacing: 0) {
            if docked {
                (useCompactTopBar ? AnyView(compactTopHeader) : AnyView(header))
                    .whiteseeGlass(cornerRadius: 0, bordered: false, behindWindow: true)
                barDivider(.top)
            }
            if let badge = model.windowPurpose.badge {
                HStack(spacing: 10) {
                    Label(badge, systemImage: model.windowPurpose == .subject ? "wand.and.stars" : "macwindow.on.rectangle")
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(.purple)
                    if !model.sourceTitle.isEmpty { Text("来源：\(model.sourceTitle)").font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                    Spacer(minLength: 4)
                    Button("返回原窗口") { model.returnToSource() }.disabled(model.sourceViewer == nil)
                    Button("关闭副窗口") { model.window?.performClose(nil) }
                }.padding(.horizontal, 16).frame(height: 42).background(.purple.opacity(0.09))
                Divider()
            }
            if let request = model.accessRequest {
                HStack(spacing: 12) {
                    Image(systemName: "lock").foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(request.image.map { "允许 WhiteSee 访问“\($0.lastPathComponent)”所在的文件夹？" } ?? "允许 WhiteSee 访问这个图片文件夹？")
                            .font(.headline)
                        if request.afterConfirmation {
                            Text("macOS 仍未允许读取。可检查系统权限，或将图片存储到可访问的位置。").font(.caption)
                            Button("查看系统文件访问设置") { FolderAccessStore.shared.openSystemFileAccessSettings() }.buttonStyle(.link)
                        }
                        Text(verbatim: request.folder.path).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Button("暂不授权") { model.clearAccessRequest() }
                    Button("授权此文件夹…") { model.authorize(request) }.buttonStyle(.borderedProminent)
                }.padding(.horizontal, 16).padding(.vertical, 10).background(.bar)
                Divider()
            }
            if model.cropping { CropControls(model: model); Divider() }
            HStack(spacing: 0) {
                ZStack {
                    CanvasHost(
                        model: model,
                        settings: settings,
                        topInset: canvasTopInset,
                        bottomInset: canvasBottomInset,
                        animateToken: fitAnimationToken,
                        resizingBars: reveal.resizing != nil
                    )
                    if model.isShowingVideoPlayer {
                        AVPlayerSurface(
                            player: model.mediaPlayer.player,
                            onTap: { model.mediaPlayer.togglePlay(); model.focusCanvas() },
                            contextMenu: { model.videoContextMenu() }
                        )
                        .padding(.top, canvasTopInset)
                        .padding(.bottom, canvasBottomInset)
                        .animation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.34), value: canvasTopInset + canvasBottomInset)
                    }
                    if !model.hasImage && !model.busy && !model.loadingImage {
                        Color.clear
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .whiteseeGlass(cornerRadius: 0, bordered: false, behindWindow: true)
                            .allowsHitTesting(false)
                        emptyState
                    }
                    if canShowSideNav {
                        let showLeft = edgeNavSide == .left || hoverLeftNav
                        let inspectorBlocked = (docked && model.inspector != nil && !model.cropping)
                            || (floating && model.inspector != nil)
                        let showRight = !inspectorBlocked && (edgeNavSide == .right || hoverRightNav)
                        HStack {
                            EdgeNavArrowButton(symbol: "chevron.left", help: "上一张 ←", onHoverChange: { hoverLeftNav = $0 }) {
                                model.navigate(-1)
                            }
                            .opacity(showLeft ? 1 : 0)
                            .scaleEffect(showLeft ? 1 : 0.92)
                            .allowsHitTesting(showLeft)

                            Spacer()

                            EdgeNavArrowButton(symbol: "chevron.right", help: "下一张 →", onHoverChange: { hoverRightNav = $0 }) {
                                model.navigate(1)
                            }
                            .opacity(showRight ? 1 : 0)
                            .scaleEffect(showRight ? 1 : 0.92)
                            .allowsHitTesting(showRight)
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, canvasTopInset)
                        .padding(.bottom, canvasBottomInset)
                        .animation(.easeOut(duration: 0.24), value: showLeft)
                        .animation(.easeOut(duration: 0.24), value: showRight)
                    }
                    if model.busy {
                        VStack(spacing: 12) { ProgressView().controlSize(.regular); Text(model.busyText).font(.callout).lineLimit(1) }
                            .padding(22).whiteseeGlass(cornerRadius: 14, bordered: true).frame(maxWidth: 380)
                    }
                    VStack {
                        Spacer()
                        if let toast = model.toast { Label(toast, systemImage: "checkmark.circle.fill").font(.callout).padding(.horizontal, 16).padding(.vertical, 10).whiteseeCapsuleGlass().padding(.bottom, 20 + (floating && showBottom ? bottomHeight : 0)).transition(.opacity) }
                    }.allowsHitTesting(false)
                    if docked && hasVideoBar {
                        VStack {
                            Spacer(minLength: 0)
                            VideoControls(
                                model: model,
                                player: model.mediaPlayer,
                                compact: useCompactVideoBar,
                                onScrubbingChanged: { scrubbingVideo = $0 },
                                onPopoverChanged: { videoPopoverOpen = $0 }
                            )
                            .padding(.bottom, 10)
                            .padding(.horizontal, 12)
                            .onHover { hoveringVideoBar = $0 }
                            .opacity(shouldShowVideoControls ? 1 : 0)
                            .offset(y: shouldShowVideoControls ? 0 : 8)
                            .allowsHitTesting(shouldShowVideoControls)
                            .animation(.easeOut(duration: 0.22), value: shouldShowVideoControls)
                        }
                        .zIndex(20)
                    }
                    if model.immersive && !floating {
                        VStack { HStack { Spacer(); Button { model.immersive = false } label: { Label("退出沉浸", systemImage: "rectangle.topthird.inset.filled") }.buttonStyle(.bordered).padding(.top, 32).padding(16) }; Spacer() }
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if model.showImageLoadingIndicator {
                        HStack(spacing: 7) { ProgressView().controlSize(.small); Text("载入中").font(.caption) }
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .whiteseeCapsuleGlass().padding(16).allowsHitTesting(false)
                    }
                }
                .clipped()
                if model.inspector != nil && docked && !model.cropping { Divider(); InspectorView(model: model).frame(width: 280).whiteseeGlass(cornerRadius: 0, bordered: false, behindWindow: true) }
            }
            if hasGallery && docked {
                VStack(spacing: 0) {
                    barDivider(.thumbnails)
                    gallery.whiteseeGlass(cornerRadius: 0, bordered: false, behindWindow: true)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if showDockedFooter {
                Divider().allowsHitTesting(false)
                (viewportWidth < 760 ? AnyView(compactFooter) : AnyView(footer))
                    .whiteseeGlass(cornerRadius: 0, bordered: false, behindWindow: true)
            }
        }
        .background(
            GeometryReader { g in
                Color.clear
                    .onAppear { viewportWidth = g.size.width }
                    .onChange(of: g.size.width) { _, w in viewportWidth = w }
            }
        )
        .background(Color(nsColor: settings.canvasBackgroundColor))
        .animation(barAnimation, value: hasGallery)
        .overlay { if floating { floatingControls } }
        .background {
            WindowEdgeTracker(
                hideWindowButtons: floating && !showTop,
                isBottomVisible: reveal.visible == .bottom,
                bottomTrigger: hasVideoBar ? 48 : 96
            ) { point, size in
                updateEdgeNav(point: point, in: size)
                handlePointerForVideoBar(point)
                guard floating, !model.barsPinned, !filterPopover, !hoveringVideoBar, !scrubbingVideo, !videoPopoverOpen, !draggingThumbnailSlider, model.canvas?.isPanning != true else { return }
                reveal.track(point, in: size, top: topBarHeight, bottom: bottomHeight, inspector: model.inspector != nil, bottomTrigger: hasVideoBar ? 48 : 96)
            }
        }
        .onChange(of: hasVideoBar) { _, active in
            if !active {
                hoveringVideoBar = false
                scrubbingVideo = false
                videoPopoverOpen = false
                videoBarHideTask?.cancel()
                videoBarHideTask = nil
                videoBarRevealed = true
            }
        }
        .onChange(of: model.mediaPlayer.isPlaying) { _, playing in
            if playing {
                scheduleVideoBarAutoHide()
            } else {
                videoBarHideTask?.cancel()
                videoBarHideTask = nil
                videoBarRevealed = true
            }
        }
        .onChange(of: hoveringVideoBar) { _, hovering in
            if hovering {
                videoBarHideTask?.cancel()
                videoBarHideTask = nil
                videoBarRevealed = true
            } else {
                scheduleVideoBarAutoHide()
            }
        }
        .onChange(of: scrubbingVideo) { _, scrubbing in
            if scrubbing {
                videoBarHideTask?.cancel()
                videoBarHideTask = nil
                videoBarRevealed = true
            } else {
                scheduleVideoBarAutoHide()
            }
        }
        .onChange(of: videoPopoverOpen) { _, open in
            if open {
                videoBarHideTask?.cancel()
                videoBarHideTask = nil
                videoBarRevealed = true
            } else {
                scheduleVideoBarAutoHide()
            }
        }
        .onChange(of: settings.autoHideVideoControls) { _, enabled in
            if enabled {
                scheduleVideoBarAutoHide()
            } else {
                videoBarHideTask?.cancel()
                videoBarHideTask = nil
                videoBarRevealed = true
            }
        }
        .onChange(of: model.currentURL) { _, _ in
            videoBarHideTask?.cancel()
            videoBarHideTask = nil
            videoBarRevealed = true
            if model.mediaPlayer.isPlaying { scheduleVideoBarAutoHide() }
        }
        .onChange(of: canShowSideNav) { _, canShow in if !canShow { edgeNavSide = nil; hoverLeftNav = false; hoverRightNav = false } }
        .onChange(of: floating) { _, _ in
            reveal.show(nil)
            model.barsPinned = false
            if reveal.resizing == nil { fitAnimationToken &+= 1 }
        }
        .onChange(of: hasGallery) { _, _ in
            if reveal.resizing == nil { fitAnimationToken &+= 1 }
        }
        .onChange(of: model.barsPinned) { _, pinned in
            reveal.show(nil)
            if pinned {
                videoBarHideTask?.cancel()
                videoBarHideTask = nil
                videoBarRevealed = true
            } else {
                scheduleVideoBarAutoHide()
            }
            if reveal.resizing == nil { fitAnimationToken &+= 1 }
        }
        .onChange(of: model.inspector) { _, tab in
            if floating && tab != nil { edgeNavSide = nil }
        }
        .onChange(of: model.showGallery) { _, shown in
            if floating && shown && !model.barsPinned { reveal.show(.bottom, briefly: true) }
        }
        .onChange(of: filterPopover) { _, shown in
            if floating && !shown { reveal.scheduleHide() }
            if !shown { model.focusCanvas() }
        }
        .onChange(of: model.sortOrder) { _, _ in model.resort() }
        .onChange(of: model.descending) { _, _ in model.resort() }
        .onChange(of: settings.interval) { _, _ in if model.playing { model.startSlideshow() } }
        .onChange(of: settings.windowMode) { _, _ in model.applyDefaultViewMode() }
    }

    private func handlePointerForVideoBar(_ point: CGPoint?) {
        guard hasVideoBar else { return }
        if point == nil {
            if settings.autoHideVideoControls && model.mediaPlayer.isPlaying && !model.barsPinned && !scrubbingVideo && !videoPopoverOpen {
                videoBarHideTask?.cancel()
                videoBarHideTask = nil
                videoBarRevealed = false
            }
            return
        }
        if !videoBarRevealed { videoBarRevealed = true }
        if model.mediaPlayer.isPlaying {
            scheduleVideoBarAutoHide()
        }
    }

    private func scheduleVideoBarAutoHide() {
        videoBarHideTask?.cancel()
        videoBarHideTask = nil
        guard hasVideoBar,
              settings.autoHideVideoControls,
              model.mediaPlayer.isPlaying,
              !model.barsPinned,
              !hoveringVideoBar,
              !scrubbingVideo,
              !videoPopoverOpen else { return }
        videoBarHideTask = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(1800)) } catch { return }
            guard !Task.isCancelled else { return }
            if hasVideoBar && settings.autoHideVideoControls && model.mediaPlayer.isPlaying && !model.barsPinned && !hoveringVideoBar && !scrubbingVideo && !videoPopoverOpen {
                videoBarRevealed = false
            }
        }
    }

    private func updateEdgeNav(point: CGPoint?, in size: CGSize) {
        guard let point, canShowSideNav, model.canvas?.isPanning != true else {
            if edgeNavSide != nil { edgeNavSide = nil }
            return
        }
        let topGuard = (showTop || docked) ? settings[.top] + 10 : 54
        let bottomGuard = (showBottom || docked) ? bottomHeight + 10 : (hasVideoBar ? 74 : 54)
        let inspectorVisible = (docked && model.inspector != nil && !model.cropping)
            || (floating && model.inspector != nil)
        let next: SideNavEdge?
        if point.y > topGuard && (size.height - point.y) > bottomGuard {
            if point.x <= 110 { next = .left }
            else if (size.width - point.x) <= 110 && !inspectorVisible { next = .right }
            else { next = nil }
        } else {
            next = nil
        }
        if edgeNavSide != next { edgeNavSide = next }
    }

    private func syncWindowAppearance() {
        guard let window = model.window else { return }
        switch settings.theme {
        case "light":
            window.appearance = NSAppearance(named: .aqua)
            window.backgroundColor = NSColor(white: 0.96, alpha: 1)
        case "dark":
            window.appearance = NSAppearance(named: .darkAqua)
            window.backgroundColor = NSColor(srgbRed: 0.035, green: 0.038, blue: 0.048, alpha: 1)
        default:
            window.appearance = nil
            window.backgroundColor = .windowBackgroundColor
        }
    }

    private func barDivider(_ bar: ViewerBar) -> some View {
        BarDivider(bar: bar, settings: settings, reveal: reveal)
            .frame(maxWidth: .infinity).frame(height: 9)
            .overlay {
                if reveal.resizing == bar {
                    Text("\(bar.title)  \(Int(settings[bar])) pt")
                        .font(.caption.monospacedDigit().weight(.medium))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .whiteseeCapsuleGlass()
                        .fixedSize().offset(y: bar == .top ? 20 : -20)
                        .allowsHitTesting(false)
                }
            }
            .padding(.vertical, -4)
            .zIndex(2)
    }

    // Overlay revealed controls; unpinned hover never resizes ImageCanvas, while pinned bars reserve top & bottom insets smoothly.
    private var floatingControls: some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < 760
            let spaceForGallery = geometry.size.height > bottomHeight + settings[.top] + 48
            let glassBehindWindow = model.barsPinned && model.zoom == nil
            let topInset = topBarHeight + 10
            let galleryBarHeight = (hasGallery && spaceForGallery) ? (settings[.thumbnails] + 1) : 0
            let bottomBarHeight = showBottom ? (settings[.bottom] + galleryBarHeight + 10) : 12
            let videoBarReserve: CGFloat = hasVideoBar ? (shouldShowVideoControls ? (useCompactVideoBar ? 60 : (showBottom ? 96 : 116)) : 0) : 0
            let bottomInset = bottomBarHeight + videoBarReserve
            let desiredInspectorWidth = min(CGFloat(296), max(CGFloat(248), geometry.size.width * 0.27))
            let inspectorWidth = min(desiredInspectorWidth, max(CGFloat(220), geometry.size.width - 24))
            let maxCardHeight = min(CGFloat(580), max(CGFloat(200), geometry.size.height - topInset - bottomInset))
            ZStack(alignment: .topTrailing) {
                if model.inspector != nil {
                    InspectorView(model: model)
                        .frame(width: inspectorWidth)
                        .frame(maxHeight: maxCardHeight, alignment: .top)
                        .whiteseeGlass(cornerRadius: 14, bordered: true, behindWindow: glassBehindWindow)
                        .shadow(color: .black.opacity(0.28), radius: 14, y: 6)
                        .padding(.top, topInset)
                        .padding(.trailing, 10)
                        .zIndex(10)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
                VStack(spacing: 0) {
                    if showTop {
                        VStack(spacing: 0) {
                            Group {
                                if compact || isPortraitVideo {
                                    compactTopHeader
                                } else { header }
                            }.whiteseeGlass(cornerRadius: 0, bordered: false, behindWindow: glassBehindWindow)
                            barDivider(.top)
                        }
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }
                    Spacer(minLength: 0)
                    if hasVideoBar {
                        VideoControls(
                            model: model,
                            player: model.mediaPlayer,
                            compact: useCompactVideoBar,
                            onScrubbingChanged: { scrubbingVideo = $0 },
                            onPopoverChanged: { videoPopoverOpen = $0 }
                        )
                        .padding(.bottom, showBottom ? 8 : 12)
                        .padding(.horizontal, 12)
                        .onHover { hoveringVideoBar = $0 }
                        .opacity(shouldShowVideoControls ? 1 : 0)
                        .offset(y: shouldShowVideoControls ? 0 : 8)
                        .allowsHitTesting(shouldShowVideoControls)
                        .animation(.easeOut(duration: 0.22), value: shouldShowVideoControls)
                        .zIndex(20)
                    }
                    if showBottom {
                        VStack(spacing: 0) {
                            if hasGallery && spaceForGallery {
                                VStack(spacing: 0) {
                                    barDivider(.thumbnails)
                                    gallery
                                }
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                            }
                            Divider().allowsHitTesting(false)
                            if compact {
                                compactFooter
                            } else { footer }
                        }
                        .whiteseeGlass(cornerRadius: 0, bordered: false, behindWindow: glassBehindWindow)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topTrailing)
            .clipped()
            .animation(barAnimation, value: showTop)
            .animation(barAnimation, value: showBottom)
            .animation(barAnimation, value: reveal.visible)
            .animation(barAnimation, value: model.barsPinned)
            .animation(barAnimation, value: hasGallery)
        }
    }

    private var immersionButton: some View {
        ToolButton(symbol: floating ? (model.barsPinned ? "pin.slash" : "pin") : "arrow.up.left.and.arrow.down.right",
                   help: floating ? (model.barsPinned ? "恢复自动隐藏工具栏 · Tab" : "固定工具栏与缩略图 · Tab") : "切换沉浸模式 · Tab",
                   active: floating && model.barsPinned,
                   tooltipPlacement: .above) { model.perform(.immersive) }
    }

    private var compactTopHeader: some View {
        HStack(spacing: 6) {
            Text(model.title)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.middle)
            if viewportWidth >= 500, let badge = model.mediaKind.badgeTitle {
                MediaKindBadge(kind: model.mediaKind, title: badge)
            }
            Spacer(minLength: 4)
            ToolButton(symbol: "info.circle", help: model.mediaKind.infoTooltip, active: model.inspector == .info) { model.perform(.info) }
                .disabled(!model.hasImage)
            if viewportWidth >= 500 {
                ToolButton(symbol: "trash", help: "移到废纸篓 · ⌘⌫") { model.trash() }
                    .disabled(model.currentURL.map { !model.canManageFile($0) } ?? true)
            }
            ToolButton(symbol: "gearshape", help: "设置与快捷键 · ⌘,") { AppCoordinator.shared.showSettings(for: model) }
        }
        .padding(.leading, 78)
        .padding(.trailing, 10)
        .frame(height: topBarHeight)
        .background(WindowDragArea())
    }

    private var compactFooter: some View {
        HStack(spacing: 4) {
            ToolButton(symbol: "chevron.left", help: "上一张 ←", tooltipPlacement: .above) { model.navigate(-1) }
            ToolButton(symbol: "chevron.right", help: "下一张 →", tooltipPlacement: .above) { model.navigate(1) }
            ToolButton(symbol: "square.grid.2x2", help: "显示 / 隐藏底部缩略图 · G", active: hasGallery, tooltipPlacement: .above) { model.toggleGallery() }
            if model.hasImage && model.mediaKind != .video {
                ToolButton(symbol: "minus", help: "缩小 ↓", tooltipPlacement: .above) { model.perform(.zoomOut) }
                ToolButton(symbol: "plus", help: "放大 ↑", tooltipPlacement: .above) { model.perform(.zoomIn) }
            }
            immersionButton
            ToolButton(symbol: "arrow.up.left.and.arrow.down.right.circle", help: "进入 / 退出全屏 · F", tooltipPlacement: .above) { model.perform(.fullscreen) }
        }
        .frame(maxWidth: .infinity)
        .frame(height: settings[.bottom])
    }

    private var header: some View {
        HStack(spacing: 8) {
            Menu { Button("打开图片或视频…") { model.openPanel() }; Button("打开文件夹…") { model.openPanel(folderOnly: true) }; Button("新建窗口") { AppCoordinator.shared.newViewer() }; Divider(); Button("粘贴图片或文字") { model.paste() } } label: { Label("打开", systemImage: "folder") }.menuStyle(.borderlessButton).fixedSize().whiteseeTooltip("打开文件或文件夹 · ⌘O", placement: .below)
            Rectangle().fill(.quaternary).frame(width: 1, height: 20).padding(.horizontal, 3)
            ToolButton(symbol: "chevron.left", help: "上一项 · ←") { model.navigate(-1) }.disabled(model.items.isEmpty)
            ToolButton(symbol: "chevron.right", help: "下一项 · →") { model.navigate(1) }.disabled(model.items.isEmpty)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(model.title).font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    if let badge = model.mediaKind.badgeTitle {
                        MediaKindBadge(kind: model.mediaKind, title: badge)
                    }
                }
                if let folderName = model.folder?.lastPathComponent {
                    Text(folderName).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 4)
            HStack(spacing: 3) {
                if model.mediaKind == .video {
                    ToolButton(symbol: "rectangle.split.2x1", help: "A/B 图片与视频对比 · B", active: model.comparing) { model.enterCompare() }
                    ToolButton(symbol: "info.circle", help: model.mediaKind.infoTooltip, active: model.inspector == .info) { model.perform(.info) }
                } else {
                    ToolButton(symbol: "rectangle.split.2x1", help: "A/B 图片与视频对比 · B", active: model.comparing) { model.enterCompare() }
                    ToolButton(symbol: "pin", help: "贴图置顶 · P") { model.pin() }
                    ToolButton(symbol: "text.viewfinder", help: model.textSelectionEnabled ? "原图选字已开启 · 拖选复制 · T 暂停" : "开启原图选字 · T", active: model.textSelectionEnabled) { model.perform(.ocr) }
                    if model.mediaKind.supportsSubjectExtraction {
                        ToolButton(symbol: "person.crop.rectangle", help: "智能提取图片主体") { model.extractSubject() }
                    }
                    Menu {
                        Group {
                            Button("顺时针旋转 R") { model.addEdit(.rotate) }
                            Button("水平翻转 H") { model.addEdit(.flipHorizontal) }
                            Button("垂直翻转") { model.addEdit(.flipVertical) }
                            Button("裁剪 C") { model.perform(.crop) }
                        }.disabled(model.loadingImage)
                        Divider(); Button("撤销上一步 ⌘Z") { model.undo() }.disabled(model.edits.isEmpty || model.loadingImage)
                        Button("还原全部调整") { model.resetEdits() }.disabled(model.edits.isEmpty || model.loadingImage)
                        Divider(); Button(model.mediaKind == .livePhoto ? "实况转换与导出…" : "导出副本…") { model.showExport = true }.disabled(model.loadingImage)
                        Button("批量转换 / 缩放…") { model.showBatch = true }.disabled(model.items.isEmpty)
                    } label: { Image(systemName: "slider.horizontal.3").frame(width: 27) }.menuStyle(.borderlessButton).fixedSize().whiteseeTooltip("图片旋转、裁剪与格式导出", placement: .below)
                    ToolButton(symbol: "info.circle", help: model.mediaKind.infoTooltip, active: model.inspector == .info) { model.perform(.info) }
                }
            }.disabled(!model.hasImage)
            ToolButton(symbol: "trash", help: "移到废纸篓 · ⌘⌫") { model.trash() }
                .disabled(model.currentURL.map { !model.canManageFile($0) } ?? true)
            ToolButton(symbol: "gearshape", help: "设置与快捷键 · ⌘,") { AppCoordinator.shared.showSettings(for: model) }
        }
        .padding(.leading, 82)
        .padding(.trailing, 15)
        .frame(height: settings[.top])
        .background(WindowDragArea())
    }

    private var emptyState: some View {
        VStack(spacing: 22) {
            Image(nsImage: NSApp.applicationIconImage).resizable().interpolation(.high).frame(width: 100, height: 100)
            VStack(spacing: 9) { Text("WhiteSee").font(.system(size: 32, weight: .semibold, design: .rounded)) }
            VStack(spacing: 15) {
                Text("拖入图片或整个文件夹").font(.system(size: 15, weight: .medium))
                Text("也可以粘贴图片 · 浏览相邻文件 · 识别图中文字").font(.system(size: 11)).foregroundStyle(.secondary)
                VStack(spacing: 10) {
                    Button { model.openPanel() } label: {
                        Label("打开图片", systemImage: "photo").frame(minWidth: 168)
                    }.buttonStyle(.borderedProminent).controlSize(.large)
                    Button { model.openPanel(folderOnly: true) } label: {
                        Label("打开文件夹", systemImage: "folder").font(.system(size: 12, weight: .medium))
                    }.buttonStyle(.bordered).controlSize(.regular)
                }
            }.padding(28).frame(width: 420).background(.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 16, style: .continuous)).overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.secondary.opacity(0.2), style: StrokeStyle(lineWidth: 1, dash: [6, 5])))
            HStack(spacing: 22) { hint("← →", "切换"); hint("滚轮", "缩放"); hint("P", "贴图"); hint("T", "识字") }.padding(.top, 8)
            if let folder = settings.folderToResume {
                Button("继续浏览：\(folder.lastPathComponent)") { model.open([folder]) }.buttonStyle(.link).font(.caption)
            }
        }.padding(25)
    }
    private func hint(_ key: String, _ title: String) -> some View { HStack(spacing: 6) { Text(key).font(.system(size: 10, weight: .medium, design: .monospaced)).padding(.horizontal, 6).padding(.vertical, 4).background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 4, style: .continuous)); Text(title).font(.caption).foregroundStyle(.secondary) } }
    private var gallery: some View {
        ThumbnailStripView(
            items: model.items,
            selectedIndex: model.index,
            barHeight: settings[.thumbnails],
            wheelScrollEnabled: settings.thumbnailWheelScroll,
            onSelect: { offset, _ in model.select(offset) },
            onDraggingSliderChanged: { active in
                draggingThumbnailSlider = active
                if floating && !active && !model.barsPinned {
                    reveal.scheduleHide()
                }
            },
            contextMenuBuilder: { url in AnyView(ThumbnailContextMenu(model: model, url: url)) }
        )
    }
    private var footer: some View {
        HStack(spacing: 9) {
            ToolButton(symbol: "square.grid.2x2", help: "显示 / 隐藏底部缩略图 · G", active: hasGallery, tooltipPlacement: .above) { model.toggleGallery() }
            Text(model.countLabel).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
            if model.details.pages > 1 {
                HStack(spacing: 3) {
                    Button { model.stepPage(-1) } label: { Image(systemName: "chevron.left").font(.system(size: 10, weight: .semibold)) }
                        .buttonStyle(.plain).disabled(model.page <= 0).whiteseeTooltip("上一页", placement: .above)
                    Text("第 \(model.page + 1) / \(model.details.pages) 页").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Button { model.stepPage(1) } label: { Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)) }
                        .buttonStyle(.plain).disabled(model.page >= model.details.pages - 1).whiteseeTooltip("下一页", placement: .above)
                }
            }
            Menu { Picker("排序", selection: $model.sortOrder) { ForEach(SortOrder.allCases) { Text($0.rawValue).tag($0) } }; Toggle("降序", isOn: $model.descending); Divider(); Toggle("包含子文件夹", isOn: Binding(get: { model.recursive }, set: { model.setRecursive($0) })) } label: { Image(systemName: "arrow.up.arrow.down").frame(width: 20) }.fixedSize().menuStyle(.borderlessButton).whiteseeTooltip("排序方式与子文件夹开关", placement: .above)
            Button { FloatingTooltipController.shared.hide(); filterDraft = model.extensionFilter; filterPopover.toggle() } label: { Image(systemName: model.extensionFilter.isEmpty ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill") }.buttonStyle(.plain).whiteseeTooltip("按扩展名筛选文件", placement: .above).popover(isPresented: $filterPopover) {
                VStack(alignment: .leading, spacing: 12) { Text("筛选文件类型").font(.headline); TextField("例如：jpg, png, heic, mp4（留空显示全部）", text: $filterDraft).textFieldStyle(.roundedBorder); HStack { Button("清除") { filterDraft = "" }; Spacer(); Button("应用") { model.extensionFilter = filterDraft; filterPopover = false; model.rescan() }.buttonStyle(.borderedProminent) } }.padding(18).frame(width: 330)
            }
            Spacer()
            if !model.edits.isEmpty { Text("\(model.edits.count) 项预览调整 · 导出保存").font(.system(size: 10)).foregroundStyle(accent) }
            Text(model.mediaKind == .video ? model.videoDetailLabel : model.pixelLabel)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            if model.hasImage && model.mediaKind != .video {
                ToolButton(symbol: "minus", help: "缩小图片 · ↓", tooltipPlacement: .above) { model.perform(.zoomOut) }
                Menu {
                    Button("适合窗口 0") { model.fitMode = "fit"; model.zoom = nil }
                    Button("填满窗口") { model.fitMode = "fill"; model.zoom = nil }
                    Button("适合宽度") { model.fitMode = "width"; model.zoom = nil }
                    Button("适合高度") { model.fitMode = "height"; model.zoom = nil }
                    Button("只缩小大图") { model.fitMode = "small"; model.zoom = nil }
                    Divider(); ForEach([0.25, 0.5, 1, 2, 4], id: \.self) { value in Button("\(Int(value * 100))%") { model.setZoom(value) } }
                    Divider(); Button("窗口适应图片") { AppCoordinator.shared.fitWindow(model) }
                    Menu("10 种浏览布局") { ForEach(WindowMode.allCases) { mode in Button(mode.rawValue) { settings.windowMode = mode.rawValue } } }
                } label: { Text("\(Int((model.effectiveZoom.isFinite ? model.effectiveZoom * 100 : 100).rounded()))%").font(.system(size: 11, design: .monospaced)).frame(width: 46) }.menuStyle(.borderlessButton).fixedSize().whiteseeTooltip("缩放比例与窗口布局", placement: .above)
                ToolButton(symbol: "plus", help: "放大图片 · ↑", tooltipPlacement: .above) { model.perform(.zoomIn) }
            }
            ToolButton(symbol: model.playing ? "pause.fill" : "play.fill", help: model.mediaKind == .video ? "自动切换幻灯片" : "幻灯片播放 / 暂停 · Space", active: model.playing, tooltipPlacement: .above) { model.perform(.slideshow) }.disabled(!model.hasImage)
            immersionButton
            ToolButton(symbol: "arrow.up.left.and.arrow.down.right.circle", help: "进入 / 退出全屏 · F", tooltipPlacement: .above) { model.perform(.fullscreen) }
        }.padding(.horizontal, 12).frame(height: settings[.bottom])
    }
}

struct MediaKindBadge: View {
    let kind: MediaKind
    let title: String

    private var tint: Color {
        switch kind {
        case .video: return Color(red: 0.24, green: 0.58, blue: 1.0)
        case .livePhoto: return Color.orange
        case .animatedImage: return Color(red: 0.72, green: 0.46, blue: 1.0)
        case .document: return Color(red: 0.22, green: 0.76, blue: 0.68)
        case .image, .none: return Color.secondary
        }
    }

    var body: some View {
        HStack(spacing: 3) {
            if let sym = kind.badgeSymbol {
                Image(systemName: sym).font(.system(size: 8.5, weight: .bold))
            }
            Text(title).font(.system(size: 9.5, weight: .bold))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(tint.opacity(0.16), in: Capsule(style: .continuous))
        .fixedSize()
    }
}

struct ThumbnailContextMenu: View {
    @ObservedObject var model: ViewerModel
    let url: URL
    var body: some View {
        Button { model.viewFile(url) } label: { Label("查看大图", systemImage: "photo") }
        Button { model.enterCompare(with: url) } label: { Label("设为 A/B 对比对象", systemImage: "rectangle.split.2x1") }
        Button { AppCoordinator.shared.newViewer(urls: [url], purpose: .imageReference, source: model) } label: { Label("在新窗口中打开", systemImage: "macwindow.badge.plus") }
        Divider()
        Button { model.copyFile(url) } label: { Label("复制文件", systemImage: "doc.on.doc") }
        Button { model.copyFile(url, pathOnly: true) } label: { Label("复制文件路径", systemImage: "link") }
        Divider()
        Button { model.reveal(url) } label: { Label("在访达中显示", systemImage: "folder") }
        Button { model.openInPreview(url) } label: { Label("用系统预览打开", systemImage: "arrow.up.forward.app") }
        Divider()
        Button { model.rename(url) } label: { Label("重命名…", systemImage: "pencil") }
            .disabled(!model.canManageFile(url))
        Button(role: .destructive) { model.trash(url) } label: { Label("移到废纸篓…", systemImage: "trash") }
            .disabled(!model.canManageFile(url))
    }
}

struct ThumbnailCell: View {
    let url: URL
    let selected: Bool
    let height: CGFloat
    var badgeText: String? = nil
    private var width: CGFloat { max(58, (height * 86 / 63).rounded()) }
    private var isVideo: Bool { ImageEngine.isVideo(url) }
    private var isGIF: Bool { url.pathExtension.lowercased() == "gif" }
    private var isPDF: Bool { ImageEngine.documentExtensions.contains(url.pathExtension.lowercased()) }
    let action: () -> Void
    @State private var image: NSImage?
    @State private var hovering = false

    init(url: URL, selected: Bool, height: CGFloat, badgeText: String? = nil, action: @escaping () -> Void) {
        self.url = url
        self.selected = selected
        self.height = height
        self.badgeText = badgeText
        self.action = action
        _image = State(initialValue: ImageEngine.thumbnails.object(forKey: url as NSURL))
    }

    var body: some View {
        let displayImage = image ?? ImageEngine.thumbnails.object(forKey: url as NSURL)
        Button(action: action) {
            VStack(spacing: 5) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.primary.opacity(0.045))
                    if let displayImage { Image(nsImage: displayImage).resizable().scaledToFit().padding(3) }
                    else { Image(systemName: isVideo ? "film" : "photo").foregroundStyle(.tertiary) }
                }
                .overlay(alignment: .topLeading) {
                    if let badgeText {
                        Text(badgeText)
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Color.accentColor, in: Capsule())
                            .padding(4)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if isVideo {
                        Image(systemName: "play.fill")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2.5)
                            .background(Color.black.opacity(0.72), in: Capsule())
                            .padding(4)
                    } else if isGIF || isPDF {
                        Text(isGIF ? "GIF" : "PDF")
                            .font(.system(size: 7.5, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1.5)
                            .background(Color.black.opacity(0.72), in: Capsule())
                            .padding(4)
                    }
                }
                .frame(width: width, height: height)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay {
                    let stroke = RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(
                            selected
                                ? (hovering ? Color(red: 0.22, green: 0.74, blue: 0.97) : accent)
                                : (hovering ? Color.white.opacity(0.88) : Color.white.opacity(0.10)),
                            lineWidth: selected ? 1.75 : (hovering ? 1.5 : 0.75)
                        )
                    if selected || hovering {
                        stroke.shadow(
                            color: selected
                                ? accent.opacity(hovering ? 0.68 : 0.50)
                                : Color.white.opacity(0.45),
                            radius: selected ? (hovering ? 6.5 : 5.0) : 5.0,
                            x: 0,
                            y: 0
                        )
                    } else {
                        stroke
                    }
                }
                Text(url.lastPathComponent).font(.system(size: 9)).foregroundStyle(selected ? .primary : .secondary).lineLimit(1).truncationMode(.middle).frame(width: width)
            }
        }.buttonStyle(.plain).help(url.lastPathComponent).accessibilityLabel(url.lastPathComponent)
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
            .animation(.easeOut(duration: 0.12), value: selected)
            .task(id: url) {
                if let cached = ImageEngine.thumbnails.object(forKey: url as NSURL) {
                    if image !== cached { image = cached }
                    return
                }
                if image != nil { image = nil }
                let result = await ThumbnailLoader.shared.load(url)
                if !Task.isCancelled { image = result }
            }
    }
}

struct InspectorView: View {
    @ObservedObject var model: ViewerModel
    @State private var translate = false

    private var exportActionTitle: String {
        switch model.mediaKind {
        case .video: return "视频转换与截帧…"
        case .livePhoto: return "实况转换与导出…"
        default: return "导出副本…"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Text(model.inspector == .text ? "识别全文 · 侧栏" : model.mediaKind.inspectorTitle)
                    .font(.system(size: 13, weight: .semibold))
                if model.inspector != .text, let badge = model.mediaKind.badgeTitle {
                    MediaKindBadge(kind: model.mediaKind, title: badge)
                }
                Spacer()
                ToolButton(symbol: "xmark", help: "关闭面板") { model.inspector = nil }
            }.padding(.horizontal, 14).frame(height: 40)
            Divider()
            if model.inspector == .text && model.mediaKind.supportsOCR {
                VStack(alignment: .leading, spacing: 11) {
                    Text("在原图文字上按住鼠标拖选，半透明色块表示选中文字，右键或 ⌘C 复制。关闭侧栏后仍可直接选字。").font(.caption).foregroundStyle(.secondary)
                    HStack { Button { model.recognize() } label: { Label("重新识别", systemImage: "arrow.clockwise") }.disabled(model.recognizing || !model.hasImage || model.loadingImage); Spacer(); if model.recognizing { ProgressView().controlSize(.small) } }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(model.recognizing ? "正在识别图中文字…" : (model.selectedText.isEmpty ? "在原图拖选文字" : "已选 \(model.selectedText.count) 个字符")).font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("全选") { model.selectAllText() }.buttonStyle(.link).disabled(model.recognizedText.lines.isEmpty || model.recognizing || model.loadingImage)
                        }
                        if !model.selectedText.isEmpty {
                            ScrollView { Text(model.selectedText).font(.system(size: 13)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.frame(height: 58)
                        }
                        Button { model.copySelectedText() } label: { Label("复制选中文字", systemImage: "doc.on.doc").frame(maxWidth: .infinity) }
                            .buttonStyle(.borderedProminent).disabled(model.selectedText.isEmpty || model.recognizing || model.loadingImage)
                    }.padding(10).background(.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
                    Text("全文 · 可编辑").font(.caption).foregroundStyle(.secondary)
                    TextEditor(text: $model.ocrText).font(.system(size: 13)).scrollContentBackground(.hidden).padding(8).background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
                        .overlay { if model.ocrText.isEmpty && !model.recognizing { Text(model.ocrFailure ?? "未识别到文字\n试试清晰的截图或文档图片").font(.caption).foregroundStyle(.tertiary).multilineTextAlignment(.center).allowsHitTesting(false) } }
                    HStack { Button("复制全文") { model.copyText() }; Button("翻译") { translate = true }.translationPresentation(isPresented: $translate, text: model.ocrText) }.disabled(model.ocrText.isEmpty || model.recognizing || model.loadingImage)
                    Text("识别在本机完成。首次翻译可能需要下载系统语言包。").font(.system(size: 10)).foregroundStyle(.tertiary)
                }.padding(12)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let image = model.image {
                            ZStack(alignment: .bottomTrailing) {
                                Image(nsImage: image)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(maxHeight: 112)
                                    .frame(maxWidth: .infinity)
                                    .background(Color.black.opacity(0.28))
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                if model.mediaKind == .video, !model.videoDetailLabel.isEmpty {
                                    Text(model.videoDetailLabel)
                                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(Color.black.opacity(0.72), in: Capsule())
                                        .padding(6)
                                }
                            }
                        }

                        if !model.details.sections.isEmpty {
                            ForEach(Array(model.details.sections.enumerated()), id: \.offset) { _, section in
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(section.title)
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                    VStack(alignment: .leading, spacing: 6) {
                                        ForEach(Array(section.rows.enumerated()), id: \.offset) { _, row in
                                            detailRow(row)
                                        }
                                    }
                                    .padding(8)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                                }
                            }
                        } else {
                            ForEach(Array(model.details.rows.enumerated()), id: \.offset) { _, row in
                                detailRow(row)
                            }
                        }

                        if !model.edits.isEmpty { Text("调整后像素：\(model.pixelLabel)").font(.caption).foregroundStyle(accent) }
                        if model.currentURL == nil { Text(model.pixelLabel).font(.callout) }
                        Divider()
                        HStack {
                            Button("显示文件") { model.reveal() }.disabled(model.currentURL == nil)
                            Button("重命名") { model.rename() }.disabled(model.currentURL.map { !model.canManageFile($0) } ?? true)
                        }
                        Button(role: .destructive) { model.trash() } label: { Label("移到废纸篓…", systemImage: "trash") }
                            .disabled(model.currentURL.map { !model.canManageFile($0) } ?? true)
                        Button(exportActionTitle) { model.showExport = true }.disabled(!model.hasImage)
                    }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }.background(.primary.opacity(0.015))
    }

    @ViewBuilder
    private func detailRow(_ row: (String, String)) -> some View {
        if row.0 == "位置" {
            VStack(alignment: .leading, spacing: 3) {
                Text(row.0).font(.system(size: 10.5, weight: .medium)).foregroundStyle(.secondary)
                Text(row.1).font(.system(size: 11.5)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        } else {
            HStack(alignment: .top, spacing: 8) {
                Text(row.0)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 64, alignment: .leading)
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.1)
                        .font(.system(size: 11.5))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if row.0 == "GPS", let url = URL(string: "https://maps.apple.com/?ll=" + row.1.replacingOccurrences(of: " ", with: "")) {
                        Link("在地图中查看", destination: url).font(.caption)
                    }
                }
            }
        }
    }
}

struct ExportView: View {
    @ObservedObject var model: ViewerModel
    let batch: Bool
    @State private var kind = ExportKind.png
    @State private var mediaTarget = MediaConversionTarget.png
    @State private var quality = 0.9
    @State private var maxLength = 0
    @State private var gifFPS = 15
    @State private var videoDuration = 3.0
    @State private var videoOpts = VideoTranscodeOptions()

    private var batchImageCount: Int { model.items.filter { !ImageEngine.isVideo($0) }.count }
    private var batchVideoCount: Int { model.items.count - batchImageCount }
    private var srcMeta: VideoMetadataInfo { model.mediaPlayer.metadata ?? VideoMetadataInfo() }

    private var availableTargets: [MediaConversionTarget] {
        switch model.mediaKind {
        case .video: return MediaConversionTarget.videoTargets
        case .livePhoto: return MediaConversionTarget.livePhotoTargets
        default: return MediaConversionTarget.imageTargets
        }
    }

    private var availableCodecs: [VideoCodecChoice] {
        switch mediaTarget {
        case .videoWebM: return [.auto, .vp9, .streamCopy]
        case .videoMOV: return [.auto, .h264, .hevc, .prores422, .streamCopy]
        default: return [.auto, .h264, .hevc, .streamCopy]
        }
    }

    private var dialogTitle: String {
        if batch { return "批量图片转换与缩放" }
        switch model.mediaKind {
        case .video: return "视频转码与导出"
        case .livePhoto: return "实况照片转换与导出"
        case .animatedImage: return "动图导出与转换"
        case .document: return "文档页面导出"
        default: return "图片格式转换与导出"
        }
    }

    private var dialogSubtitle: String {
        if batch {
            if batchVideoCount > 0 {
                return "将转换列表中的 \(batchImageCount) 张图片（自动跳过 \(batchVideoCount) 个视频），原文件保持不变。"
            }
            return "处理当前列表中的 \(batchImageCount) 张图片，原图保持不变。批量导出使用原图，不套用当前图片的预览调整。"
        }
        switch model.mediaKind {
        case .video: return "支持详细编码/分辨率/帧率/码率/音频/裁剪参数，导出前自动校验完整性与时长。"
        case .livePhoto: return "可导出静态画面，或将实况动态轨转码为 GIF / MP4 / MOV / MKV / WebM 或配对组。"
        default: return "将当前画面与预览调整导出为其他图片格式，或生成静态 MP4 短视频。"
        }
    }

    private var sourceInfoLine: String? {
        guard !batch, (model.mediaKind == .video || model.mediaKind == .livePhoto) else { return nil }
        var parts: [String] = []
        if !srcMeta.shortSummary.isEmpty { parts.append(srcMeta.shortSummary) }
        if srcMeta.duration > 0 { parts.append(VideoMetadataInfo.durationLabel(srcMeta.duration)) }
        parts.append(srcMeta.hasAudio ? "含音频" : "无音轨")
        return parts.joined(separator: " · ")
    }

    private var isStreamCopySelected: Bool {
        mediaTarget.isVideoOutput && videoOpts.codec == .streamCopy
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(dialogTitle, systemImage: "square.and.arrow.up").font(.title2.bold())
            Text(dialogSubtitle).font(.callout).foregroundStyle(.secondary)

            if let info = sourceInfoLine {
                HStack(spacing: 6) {
                    Image(systemName: "film").foregroundStyle(accent)
                    Text("源文件：\(info)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            }

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 12) {
                    if batch {
                        Picker("输出格式", selection: $kind) { ForEach(ExportKind.allCases) { Text($0.rawValue).tag($0) } }
                        if kind == .jpeg || kind == .heic { HStack { Text("质量"); Slider(value: $quality, in: 0.1...1, step: 0.05); Text("\(Int(quality * 100))%").monospacedDigit().frame(width: 45) } }
                        HStack { Text("最长边像素"); TextField("0", value: $maxLength, format: .number).textFieldStyle(.roundedBorder).frame(width: 110); Text("0 = 保留原尺寸").font(.caption).foregroundStyle(.secondary) }
                        if kind == .jpeg { Text("透明区域会填充为白色。").font(.caption).foregroundStyle(.secondary) }
                    } else {
                        Picker("目标格式", selection: $mediaTarget) {
                            ForEach(availableTargets) { Text($0.rawValue).tag($0) }
                        }
                        .onChange(of: mediaTarget) { _, next in
                            if !availableCodecs.contains(videoOpts.codec) {
                                videoOpts.codec = .auto
                            }
                            if next == .animatedGIF && maxLength == 0 {
                                maxLength = 720
                            }
                        }

                        if mediaTarget.isVideoOutput {
                            Divider()
                            Picker("视频编码", selection: $videoOpts.codec) {
                                ForEach(availableCodecs) { Text($0.rawValue).tag($0) }
                            }
                            if isStreamCopySelected {
                                Text("流复制直接封装原始音视频流，极速零损；修改分辨率、帧率、画质或裁剪时请改选具体编码器。")
                                    .font(.caption).foregroundStyle(.secondary)
                            }

                            Group {
                                Picker("分辨率", selection: $videoOpts.resolution) {
                                    ForEach(VideoResolutionPreset.allCases) { Text($0.rawValue).tag($0) }
                                }
                                if videoOpts.resolution == .custom {
                                    HStack {
                                        Text("自定义最长边")
                                        TextField("1920", value: $videoOpts.customMaxEdge, format: .number)
                                            .textFieldStyle(.roundedBorder).frame(width: 100)
                                        Text("px（等比缩放，自动偶数对齐）").font(.caption).foregroundStyle(.secondary)
                                    }
                                }

                                Picker("帧率 (FPS)", selection: $videoOpts.targetFPS) {
                                    Text("保持原帧率").tag(0.0)
                                    Text("60 fps").tag(60.0)
                                    Text("30 fps").tag(30.0)
                                    Text("24 fps").tag(24.0)
                                    Text("15 fps").tag(15.0)
                                }

                                Picker("画质 / 码率", selection: $videoOpts.qualityPreset) {
                                    ForEach(VideoQualityPreset.allCases) { Text($0.rawValue).tag($0) }
                                }
                                if videoOpts.qualityPreset == .customBitrate {
                                    HStack {
                                        Text("目标视频码率")
                                        Slider(value: $videoOpts.videoBitrateMbps, in: 1...60, step: 0.5)
                                        Text(String(format: "%.1f Mbps", videoOpts.videoBitrateMbps))
                                            .monospacedDigit().frame(width: 74, alignment: .trailing)
                                    }
                                }

                                Picker("编码速度", selection: $videoOpts.speed) {
                                    ForEach(VideoEncodeSpeed.allCases) { Text($0.rawValue).tag($0) }
                                }.pickerStyle(.segmented)
                            }
                            .disabled(isStreamCopySelected)

                            Divider()
                            Picker("音频处理", selection: $videoOpts.audioMode) {
                                ForEach(AudioTranscodeMode.allCases) { Text($0.rawValue).tag($0) }
                            }
                            if videoOpts.audioMode == .aac {
                                Picker("音频码率", selection: $videoOpts.audioBitrateKbps) {
                                    Text("128 kbps").tag(128)
                                    Text("192 kbps").tag(192)
                                    Text("256 kbps").tag(256)
                                    Text("320 kbps").tag(320)
                                }
                            }

                            Toggle("裁剪时间片段", isOn: $videoOpts.trimEnabled)
                                .disabled(isStreamCopySelected)
                            if videoOpts.trimEnabled && !isStreamCopySelected {
                                HStack(spacing: 12) {
                                    Text("开始 (秒)")
                                    TextField("0", value: $videoOpts.trimStartSeconds, format: .number)
                                        .textFieldStyle(.roundedBorder).frame(width: 74)
                                    Text("结束 (秒)")
                                    TextField("0", value: $videoOpts.trimEndSeconds, format: .number)
                                        .textFieldStyle(.roundedBorder).frame(width: 74)
                                    Text("0 = 至结尾").font(.caption).foregroundStyle(.secondary)
                                }
                            }

                            HStack(spacing: 18) {
                                if mediaTarget == .videoMP4 || mediaTarget == .videoMOV {
                                    Toggle("Faststart 快速播放", isOn: $videoOpts.fastStart)
                                }
                                Toggle("兼容 8-bit SDR", isOn: $videoOpts.forceSDR8Bit)
                                    .disabled(isStreamCopySelected)
                            }.font(.callout)
                        } else {
                            if [.jpeg, .heic, .frameJPEG, .livePair].contains(mediaTarget) {
                                HStack { Text("画质"); Slider(value: $quality, in: 0.1...1, step: 0.05); Text("\(Int(quality * 100))%").monospacedDigit().frame(width: 45) }
                            }
                            if mediaTarget == .animatedGIF {
                                HStack { Text("GIF 帧率"); Slider(value: Binding(get: { Double(gifFPS) }, set: { gifFPS = Int($0) }), in: 2...30, step: 1); Text("\(gifFPS) fps").monospacedDigit().frame(width: 55) }
                                Toggle("裁剪时间片段", isOn: $videoOpts.trimEnabled)
                                if videoOpts.trimEnabled {
                                    HStack(spacing: 12) {
                                        Text("开始 (秒)")
                                        TextField("0", value: $videoOpts.trimStartSeconds, format: .number)
                                            .textFieldStyle(.roundedBorder).frame(width: 74)
                                        Text("结束 (秒)")
                                        TextField("0", value: $videoOpts.trimEndSeconds, format: .number)
                                            .textFieldStyle(.roundedBorder).frame(width: 74)
                                        Text("0 = 至结尾").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                if srcMeta.duration > 20 && !videoOpts.trimEnabled {
                                    Text("提示：原视频超过 20 秒，完整导出 GIF 体积可能较大；可启用裁剪或降低帧率。")
                                        .font(.caption).foregroundStyle(.orange)
                                }
                            }
                            if mediaTarget == .imageToMP4 {
                                HStack { Text("生成时长"); Slider(value: $videoDuration, in: 1...30, step: 0.5); Text("\(String(format: "%.1f", videoDuration)) 秒").monospacedDigit().frame(width: 55) }
                            }
                            HStack { Text("最长边像素"); TextField("0", value: $maxLength, format: .number).textFieldStyle(.roundedBorder).frame(width: 110); Text("0 = 保留原尺寸").font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .frame(maxHeight: batch ? 190 : (mediaTarget.isVideoOutput ? 390 : 260))

            if model.exporting {
                VStack(alignment: .leading, spacing: 6) {
                    if batch {
                        HStack { ProgressView().controlSize(.small); Text(model.batchProgress).font(.caption).lineLimit(1) }
                    } else {
                        ProgressView(value: model.exportProgress, total: 1.0)
                        HStack {
                            Text(model.exportStage.isEmpty ? "正在转换导出…" : model.exportStage)
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            Spacer()
                            Text("\(Int((model.exportProgress * 100).rounded()))%")
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                }
            }

            HStack {
                Button(model.exporting && !batch ? "取消转码" : "取消") {
                    if batch {
                        model.showBatch = false
                    } else if model.exporting {
                        model.cancelMediaExport()
                    } else {
                        model.showExport = false
                    }
                }
                .disabled(batch && model.exporting)
                Spacer()
                Button(batch || mediaTarget == .livePair ? "选择目标文件夹…" : "选择保存位置…") {
                    if batch { model.batchExport(kind: kind, quality: quality, maxLength: maxLength) }
                    else { model.exportMedia(target: mediaTarget, quality: quality, maxLength: maxLength, fps: gifFPS, duration: videoDuration, videoOptions: videoOpts) }
                }.buttonStyle(.borderedProminent).disabled(model.exporting || maxLength < 0 || (batch && batchImageCount == 0))
            }
        }
        .padding(24)
        .frame(width: 530)
        .interactiveDismissDisabled(model.exporting)
        .onAppear {
            switch model.mediaKind {
            case .video:
                mediaTarget = .videoMP4
                if srcMeta.duration > 0 { videoOpts.trimEndSeconds = (srcMeta.duration * 10).rounded() / 10 }
            case .livePhoto:
                mediaTarget = .animatedGIF
                maxLength = 720
                if srcMeta.duration > 0 { videoOpts.trimEndSeconds = (srcMeta.duration * 10).rounded() / 10 }
            default:
                mediaTarget = .png
            }
        }
    }
}

struct HelpView: View {
    @ObservedObject var model: ViewerModel
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("WhiteSee 使用指南").font(.title2.bold())
            Text("打开一张图，即可用方向键浏览同文件夹图片；也可以拖入整个文件夹。打开“包含子文件夹”可跨目录浏览。").font(.callout)
            Text("点击顶部垃圾桶或按 ⌘⌫ 可移到废纸篓。右键缩略图可复制文件、重命名、删除及在其他窗口打开；菜单操作针对右键点中的图片。").font(.caption).foregroundStyle(.secondary)
            Text("裁剪支持拖动边角、框内移动、比例与像素尺寸设置；去透明边可保留半透明阴影并留边。裁剪中用方向键微调，⌥拖动重画，Enter 应用、Esc 取消，导出副本保存。").font(.caption).foregroundStyle(.secondary)
            Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 9) {
                ForEach([( "⌘O", "打开图片或文件夹"), ("← / →", "上一张 / 下一张"), ("↑ / ↓ · 滚轮", "放大 / 缩小"), ("⌘ + 滚轮", "切换图片"), ("⌥ + 滚轮 · 拖动", "移动大图"), ("0 / 1", "适合窗口 / 实际像素"), ("F / Tab", "全屏 / 沉浸"), ("P / ⌘⇧V", "贴图 / 剪贴板贴图或便笺"), ("T / I / G", "文字 / 信息 / 缩略图"), ("C / Enter", "框选裁剪 / 应用"), ("R / H / ⌘Z", "旋转 / 翻转 / 撤销"), ("Space", "幻灯片播放 / 暂停"), ("⌘S", "导出副本"), ("Esc", "取消操作或关闭窗口")], id: \.0) { key, meaning in GridRow { Text(key).font(.system(.caption, design: .monospaced)).foregroundStyle(accent); Text(meaning).font(.callout) } }
            }
            Text("原图文字默认可拖选，右键或 ⌘C 复制，T 暂停或恢复选字。文字之外仍可拖动图片；右键“查看识别全文”打开侧栏。主体提取等结果窗口带有副窗口标识，可返回原图。").font(.caption).foregroundStyle(.secondary)
            HStack { Spacer(); Button("知道了") { model.showHelp = false }.keyboardShortcut(.defaultAction) }
        }.padding(28).frame(width: 535)
    }
}
