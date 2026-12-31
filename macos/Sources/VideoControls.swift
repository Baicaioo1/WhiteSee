import AppKit
import SwiftUI

enum VideoControlsLayout {
    static let compactWidthThreshold: CGFloat = 780
    static func isCompact(windowWidth: CGFloat, isPortraitVideo: Bool) -> Bool {
        isPortraitVideo || windowWidth < compactWidthThreshold
    }
}

struct VideoControls: View {
    @ObservedObject var model: ViewerModel
    @ObservedObject var player: VideoPlaybackController
    var compact: Bool = false
    var onScrubbingChanged: (Bool) -> Void = { _ in }
    var onPopoverChanged: (Bool) -> Void = { _ in }
    @State private var scrubbing = false
    @State private var showVolumePopover = false

    private func formatTime(_ seconds: Double) -> String {
        let s = seconds.isFinite ? max(0, seconds) : 0
        let m = Int(s / 60)
        let rem = s.truncatingRemainder(dividingBy: 60)
        return String(format: "%02d:%05.2f", m, rem)
    }

    private func formatShortTime(_ seconds: Double) -> String {
        let s = seconds.isFinite ? max(0, seconds) : 0
        let total = Int(s.rounded(.down))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    var body: some View {
        Group {
            if compact { compactBody } else { fullBody }
        }
        .onChange(of: showVolumePopover) { _, open in onPopoverChanged(open) }
        .onChange(of: compact) { _, isCompact in
            if !isCompact && showVolumePopover { showVolumePopover = false }
        }
    }

    private var compactBody: some View {
        HStack(spacing: 6) {
            if model.livePhotoVideoURL != nil && !scrubbing {
                Button {
                    model.toggleLivePlayback()
                } label: {
                    Label("LIVE", systemImage: model.livePlaybackActive ? "livephoto.play" : "livephoto")
                        .font(.system(size: 10, weight: .bold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .foregroundStyle(model.livePlaybackActive ? Color.black : Color(red: 0.99, green: 0.82, blue: 0.32))
                        .background(model.livePlaybackActive ? Color.orange : Color.orange.opacity(0.22), in: Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .whiteseeTooltip("播放 / 切换实况动态画面 (Space)", placement: .above)
            }

            Button {
                FloatingTooltipController.shared.hide()
                if model.livePhotoVideoURL != nil && !model.livePlaybackActive {
                    model.toggleLivePlayback()
                } else {
                    player.togglePlay()
                }
            } label: {
                Image(systemName: (model.isShowingVideoPlayer && player.isPlaying) ? "pause.fill" : "play.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 26, height: 24)
                    .background(.primary.opacity(0.10), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
            .whiteseeTooltip("播放 / 暂停 (Space)", placement: .above)

            VideoScrubberView(
                model: model,
                player: player,
                scrubbing: $scrubbing,
                slim: true,
                formatTime: formatTime,
                onScrubbingChanged: onScrubbingChanged
            )
            .frame(minWidth: scrubbing ? 180 : 90, maxWidth: .infinity)

            Text("\(formatShortTime(player.currentTime))/\(formatShortTime(player.duration))")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
                .fixedSize()

            if !scrubbing {
                Button {
                    FloatingTooltipController.shared.hide()
                    showVolumePopover.toggle()
                } label: {
                    Image(systemName: volumeSymbolName)
                        .font(.system(size: 11.5))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .whiteseeTooltip(
                    player.isMuted ? "已静音（点击调整音量）" : "音量 \(Int((player.volume * 100).rounded()))%（点击调整）",
                    placement: .above
                )
                .popover(isPresented: $showVolumePopover, arrowEdge: .top) {
                    HStack(spacing: 8) {
                        Button {
                            player.toggleMute()
                        } label: {
                            Image(systemName: volumeSymbolName)
                                .font(.system(size: 12))
                                .frame(width: 22, height: 22)
                        }
                        .buttonStyle(.plain)
                        Slider(
                            value: Binding(
                                get: { Double(player.isMuted ? 0 : player.volume) },
                                set: { player.setVolume(Float($0)) }
                            ),
                            in: 0...1
                        )
                        .controlSize(.mini)
                        .frame(width: 110)
                        Text("\(Int(((player.isMuted ? 0 : player.volume) * 100).rounded()))%")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 34, alignment: .trailing)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                }

                Menu {
                    Menu("跳秒与逐帧") {
                        Button("后退 5 秒") { ensureLiveActiveAnd { player.stepSeconds(-5) } }
                        Button("后退 1 秒 (Shift+←)") { ensureLiveActiveAnd { player.stepSeconds(-1) } }
                        Button("上一帧 ([)") { ensureLiveActiveAnd { player.stepFrames(-1) } }
                        Button("下一帧 (])") { ensureLiveActiveAnd { player.stepFrames(1) } }
                        Button("前进 1 秒 (Shift+→)") { ensureLiveActiveAnd { player.stepSeconds(1) } }
                        Button("前进 5 秒") { ensureLiveActiveAnd { player.stepSeconds(5) } }
                    }
                    Menu("播放倍速 (\(String(format: "%g", player.rate))x)") {
                        ForEach([Float(0.5), 1.0, 1.5, 2.0], id: \.self) { r in
                            Button("\(String(format: "%g", r))x") { player.setRate(r) }
                        }
                    }
                    Menu("截取当前帧") {
                        Button("保存当前帧为 PNG…") { model.captureVideoFrame(.save) }
                        Button("复制当前帧到剪贴板") { model.captureVideoFrame(.copy) }
                        Button("将当前帧贴图置顶") { model.captureVideoFrame(.pin) }
                    }
                    Button("转换 / 导出视频…") { model.showExport = true }
                    Divider()
                    Button("A/B 对比 (B)") { model.enterCompare() }
                    Button("媒体信息 (I)") { model.perform(.info) }
                    Button(model.showGallery ? "隐藏缩略图 (G)" : "显示缩略图 (G)") { model.toggleGallery() }
                    Button("全屏 (F)") { model.perform(.fullscreen) }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 12.5, weight: .semibold))
                        .frame(width: 26, height: 24)
                        .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .whiteseeTooltip("更多视频控制（跳秒 / 倍速 / 截帧 / 转换）", placement: .above)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, scrubbing ? 7 : 5)
        .whiteseeGlass(cornerRadius: 12, bordered: true)
        .overlay(alignment: .top) { compatibilityBanner }
        .frame(maxWidth: scrubbing ? 640 : 480)
        .animation(.spring(response: 0.28, dampingFraction: 0.85), value: scrubbing)
    }

    private var fullBody: some View {
        HStack(spacing: 8) {
            if model.livePhotoVideoURL != nil {
                Button {
                    model.toggleLivePlayback()
                } label: {
                    Label("LIVE", systemImage: model.livePlaybackActive ? "livephoto.play" : "livephoto")
                        .font(.system(size: 11, weight: .bold))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .foregroundStyle(model.livePlaybackActive ? Color.black : Color(red: 0.99, green: 0.82, blue: 0.32))
                        .background(model.livePlaybackActive ? Color.orange : Color.orange.opacity(0.22), in: Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .whiteseeTooltip("播放 / 切换实况动态画面 (Space)", placement: .above)
            }

            if !scrubbing {
                Group {
                    stepButton("-5s", help: "后退 5 秒") { ensureLiveActiveAnd { player.stepSeconds(-5) } }
                    stepButton("-1s", help: "后退 1 秒 (Shift+←)") { ensureLiveActiveAnd { player.stepSeconds(-1) } }
                    stepButton("-1帧", help: "上一帧 ([)") { ensureLiveActiveAnd { player.stepFrames(-1) } }
                }
                .transition(.opacity)
            }

            Button {
                FloatingTooltipController.shared.hide()
                if model.livePhotoVideoURL != nil && !model.livePlaybackActive {
                    model.toggleLivePlayback()
                } else {
                    player.togglePlay()
                }
            } label: {
                Image(systemName: (model.isShowingVideoPlayer && player.isPlaying) ? "pause.fill" : "play.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 28, height: 26)
                    .background(.primary.opacity(0.10), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(.plain)
            .whiteseeTooltip("播放 / 暂停 (Space)", placement: .above)

            if !scrubbing {
                Group {
                    stepButton("+1帧", help: "下一帧 (])") { ensureLiveActiveAnd { player.stepFrames(1) } }
                    stepButton("+1s", help: "前进 1 秒 (Shift+→)") { ensureLiveActiveAnd { player.stepSeconds(1) } }
                    stepButton("+5s", help: "前进 5 秒") { ensureLiveActiveAnd { player.stepSeconds(5) } }
                }
                .transition(.opacity)
            }

            VideoScrubberView(
                model: model,
                player: player,
                scrubbing: $scrubbing,
                formatTime: formatTime,
                onScrubbingChanged: onScrubbingChanged
            )
            .frame(minWidth: scrubbing ? 380 : 155, maxWidth: .infinity)

            Text("\(formatTime(player.currentTime)) / \(formatTime(player.duration)) · 帧 \(player.currentFrame)/\(player.totalFrames)")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
                .fixedSize()

            if !scrubbing {
                Group {
                    Menu {
                        ForEach([Float(0.5), 1.0, 1.5, 2.0], id: \.self) { r in
                            Button("\(String(format: "%g", r))x") { player.setRate(r) }
                        }
                    } label: {
                        Text("\(String(format: "%g", player.rate))x")
                            .font(.system(size: 11, design: .monospaced))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                            .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .whiteseeTooltip("切换视频播放倍速", placement: .above)

                    HStack(spacing: 4) {
                        Button {
                            FloatingTooltipController.shared.hide()
                            player.toggleMute()
                        } label: {
                            Image(systemName: volumeSymbolName)
                                .font(.system(size: 12))
                                .frame(width: 24, height: 26)
                        }
                        .buttonStyle(.plain)
                        .whiteseeTooltip(
                            player.isMuted ? "已静音（点击取消静音）" : "音量 \(Int((player.volume * 100).rounded()))%（点击静音）",
                            placement: .above
                        )

                        Slider(
                            value: Binding(
                                get: { Double(player.isMuted ? 0 : player.volume) },
                                set: { player.setVolume(Float($0)) }
                            ),
                            in: 0...1
                        )
                        .controlSize(.mini)
                        .frame(width: 66)
                        .whiteseeTooltip("调节音量（当前 \(Int(((player.isMuted ? 0 : player.volume) * 100).rounded()))%）", placement: .above)
                    }

                    Menu {
                        Button("保存当前帧为 PNG…") { model.captureVideoFrame(.save) }
                        Button("复制当前帧到剪贴板") { model.captureVideoFrame(.copy) }
                        Button("将当前帧贴图置顶") { model.captureVideoFrame(.pin) }
                    } label: {
                        Label("截帧", systemImage: "camera.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .foregroundStyle(.white)
                            .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    } primaryAction: {
                        FloatingTooltipController.shared.hide()
                        model.captureVideoFrame(.save)
                    }
                    .fixedSize()
                    .whiteseeTooltip("截取当前画面帧（直接点击保存，下拉可复制或贴图）", placement: .above)

                    Button {
                        FloatingTooltipController.shared.hide()
                        model.showExport = true
                    } label: {
                        Text("转换")
                            .font(.system(size: 11, weight: .medium))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(.primary.opacity(0.09), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .whiteseeTooltip("转换视频或实况为 GIF / MP4 / MOV / 帧图", placement: .above)
                }
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, scrubbing ? 9 : 7)
        .whiteseeGlass(cornerRadius: 14, bordered: true)
        .overlay(alignment: .top) { compatibilityBanner }
        .frame(maxWidth: scrubbing ? 1080 : 960)
        .animation(.spring(response: 0.28, dampingFraction: 0.85), value: scrubbing)
    }

    @ViewBuilder
    private var compatibilityBanner: some View {
        if let compatMsg = player.compatibilityMessage, !compatMsg.isEmpty {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(compatMsg)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .whiteseeCapsuleGlass()
            .offset(y: -30)
            .allowsHitTesting(false)
        }
    }

    private var volumeSymbolName: String {
        if player.isMuted || player.volume <= 0.01 { return "speaker.slash.fill" }
        if player.volume < 0.34 { return "speaker.wave.1.fill" }
        if player.volume < 0.68 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    private func stepButton(_ title: String, help: String, action: @escaping () -> Void) -> some View {
        Button {
            FloatingTooltipController.shared.hide()
            action()
        } label: {
            Text(title)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .whiteseeTooltip(help, placement: .above)
    }

    private func ensureLiveActiveAnd(_ work: () -> Void) {
        if model.livePhotoVideoURL != nil && !model.livePlaybackActive {
            model.activateLiveVideoPaused()
        }
        work()
    }
}

/// Apple Photos-style filmstrip scrubber: stretches wider & taller while dragging
/// for fine-grained control and shows a live floating thumbnail preview above the playhead.
private struct VideoScrubberView: View {
    @ObservedObject var model: ViewerModel
    @ObservedObject var player: VideoPlaybackController
    @Binding var scrubbing: Bool
    var slim: Bool = false
    let formatTime: (Double) -> String
    let onScrubbingChanged: (Bool) -> Void

    @State private var scrubFraction: Double = 0
    @State private var hoverFraction: Double? = nil
    @State private var wasPlayingBeforeScrub = false
    @State private var isPressing = false
    @State private var pressStartFraction: Double = 0

    private var safeDuration: Double { max(0.05, player.duration) }
    private var displayedFraction: Double {
        if isPressing || scrubbing { return scrubFraction }
        guard player.duration > 0 else { return 0 }
        return min(1, max(0, player.currentTime / player.duration))
    }
    private var previewFraction: Double? {
        (isPressing || scrubbing) ? scrubFraction : hoverFraction
    }

    var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let height: CGFloat = scrubbing ? (slim ? 40 : 44) : (slim ? 22 : 26)
            let playheadX = CGFloat(displayedFraction) * width

            Group {
                if slim && !scrubbing {
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.primary.opacity(0.22))
                            .frame(width: width, height: 6)
                        Capsule()
                            .fill(Color.white.opacity(0.88))
                            .frame(width: max(0, min(width, playheadX)), height: 6)
                        if let hoverFrac = hoverFraction {
                            Capsule()
                                .fill(Color.white.opacity(0.68))
                                .frame(width: 1.5, height: 10)
                                .offset(x: max(1, min(width - 2, CGFloat(hoverFrac) * width - 0.75)))
                                .allowsHitTesting(false)
                        }
                        Circle()
                            .fill(Color.white)
                            .frame(width: 10, height: 10)
                            .shadow(color: .black.opacity(0.55), radius: 2.5, x: 0, y: 1)
                            .offset(x: max(0, min(width - 10, playheadX - 5)))
                            .allowsHitTesting(false)
                    }
                    .frame(width: width, height: height)
                } else {
                    ZStack(alignment: .leading) {
                        // Progressive filmstrip thumbnail strip
                        HStack(spacing: 0) {
                            if !player.filmstrip.isEmpty {
                                let tileW = width / CGFloat(player.filmstrip.count)
                                ForEach(Array(player.filmstrip.enumerated()), id: \.offset) { idx, thumb in
                                    ZStack(alignment: .leading) {
                                        if let thumb {
                                            Image(nsImage: thumb)
                                                .resizable()
                                                .interpolation(.high)
                                                .scaledToFill()
                                                .frame(width: tileW, height: height)
                                                .clipped()
                                        } else {
                                            Rectangle()
                                                .fill(Color.primary.opacity(0.09))
                                                .frame(width: tileW, height: height)
                                        }
                                        if idx > 0 {
                                            Rectangle()
                                                .fill(Color.black.opacity(0.28))
                                                .frame(width: 0.5, height: height)
                                        }
                                    }
                                    .frame(width: tileW, height: height)
                                }
                            } else {
                                Rectangle().fill(Color.primary.opacity(0.12))
                            }
                        }
                        .frame(width: width, height: height)
                        .overlay {
                            // Subtle dimming on unplayed region right of playhead
                            HStack(spacing: 0) {
                                Color.clear.frame(width: playheadX)
                                Color.black.opacity(scrubbing ? 0.28 : 0.42)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: scrubbing ? 8 : 6))
                        .overlay {
                            RoundedRectangle(cornerRadius: scrubbing ? 8 : 6)
                                .strokeBorder(
                                    scrubbing ? Color.white.opacity(0.65) : Color.white.opacity(0.18),
                                    lineWidth: scrubbing ? 1.5 : 1
                                )
                        }

                        // Hover hairline indicator
                        if let hoverFrac = hoverFraction, !scrubbing {
                            Capsule()
                                .fill(Color.white.opacity(0.65))
                                .frame(width: 1.5, height: height - 4)
                                .offset(x: max(1, min(width - 2, CGFloat(hoverFrac) * width - 0.75)))
                                .allowsHitTesting(false)
                        }

                        // Crisp Apple Photos vertical playhead bar
                        Capsule()
                            .fill(Color.white)
                            .frame(width: scrubbing ? 3.5 : 2.5, height: height + (scrubbing ? 6 : 2))
                            .shadow(color: .black.opacity(0.7), radius: 3, x: 0, y: 1)
                            .offset(x: max(0, min(width - (scrubbing ? 3.5 : 2.5), playheadX - (scrubbing ? 1.75 : 1.25))))
                            .allowsHitTesting(false)
                    }
                    .frame(width: width, height: height)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { value in
                        let frac = min(1, max(0, Double(value.location.x / width)))
                        if !isPressing {
                            isPressing = true
                            pressStartFraction = frac
                            scrubFraction = frac
                            wasPlayingBeforeScrub = player.isPlaying
                            if model.livePhotoVideoURL != nil && !model.livePlaybackActive {
                                model.activateLiveVideoPaused()
                            }
                            player.pause()
                            player.beginScrubbing()
                            onScrubbingChanged(true)
                            player.seekScrubbing(to: frac * safeDuration)
                        } else {
                            // Expand into the stretched Apple Photos scrubber only once actual dragging begins,
                            // so simple clicks jump cleanly to the clicked timestamp without width-shift coordinate drift.
                            if !scrubbing && abs(value.translation.width) >= 4 {
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                    scrubbing = true
                                }
                            }
                            if scrubbing {
                                scrubFraction = frac
                                player.seekScrubbing(to: frac * safeDuration)
                            }
                        }
                    }
                    .onEnded { value in
                        let finalFrac = scrubbing ? min(1, max(0, Double(value.location.x / width))) : pressStartFraction
                        let finalTime = finalFrac * safeDuration
                        let resume = wasPlayingBeforeScrub
                        isPressing = false
                        scrubFraction = finalFrac
                        if scrubbing {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                scrubbing = false
                            }
                        }
                        onScrubbingChanged(false)
                        player.finishScrubbing(at: finalTime, resumePlaying: resume)
                    }
            )
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    let frac = min(1, max(0, Double(location.x / width)))
                    hoverFraction = frac
                    if !scrubbing && player.duration > 0 {
                        player.requestScrubPreview(at: frac * safeDuration, exact: false)
                    }
                case .ended:
                    hoverFraction = nil
                    if !scrubbing {
                        player.clearScrubPreview()
                    }
                }
            }
            .overlay(alignment: .topLeading) {
                if let frac = previewFraction, player.duration > 0 {
                    let previewTime = frac * safeDuration
                    let safePreviewTime = previewTime.isFinite ? min(86_400 * 30, max(0, previewTime)) : 0
                    let safeFPS = player.fps.isFinite ? min(1000, max(1, player.fps)) : 30
                    let previewFrame = min(player.totalFrames, max(1, Int((safePreviewTime * safeFPS).rounded()) + 1))
                    let cardW: CGFloat = scrubbing ? 224 : 180
                    let cardH: CGFloat = scrubbing ? 136 : 108
                    let rawX = CGFloat(frac) * width - cardW / 2
                    let clampedX = min(max(0, rawX), max(0, width - cardW))
                    let previewImg = player.scrubPreview ?? player.filmstripFallback(at: previewTime)

                    ZStack(alignment: .bottom) {
                        Color(red: 0.05, green: 0.055, blue: 0.07)
                        if let img = previewImg {
                            Image(nsImage: img)
                                .resizable()
                                .interpolation(.high)
                                .scaledToFit()
                                .frame(width: cardW, height: cardH)
                        } else {
                            Image(systemName: "film")
                                .font(.title2)
                                .foregroundStyle(.secondary)
                        }
                        HStack(spacing: 5) {
                            Text(formatTime(previewTime))
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            Text("· 帧 \(previewFrame)")
                                .font(.system(size: 9.5, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.82))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.black.opacity(0.72), in: Capsule())
                        .padding(.bottom, 6)
                    }
                    .frame(width: cardW, height: cardH)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(Color.white.opacity(scrubbing ? 0.42 : 0.25), lineWidth: 1)
                    }
                    .shadow(color: .black.opacity(0.55), radius: 14, x: 0, y: 6)
                    .offset(x: clampedX, y: -cardH - 14)
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .bottom)))
                }
            }
        }
        .frame(height: scrubbing ? (slim ? 40 : 44) : (slim ? 22 : 26))
    }
}
