import SwiftUI

struct VideoControls: View {
    @ObservedObject var model: ViewerModel
    @ObservedObject var player: VideoPlaybackController
    @State private var scrubbing = false
    @State private var scrubValue: Double = 0

    private func formatTime(_ seconds: Double) -> String {
        let s = max(0, seconds)
        let m = Int(s / 60)
        let rem = s.truncatingRemainder(dividingBy: 60)
        return String(format: "%02d:%05.2f", m, rem)
    }

    var body: some View {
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
                        .background(model.livePlaybackActive ? Color.orange : Color.orange.opacity(0.22), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("播放 / 切换实况动态画面 (Space)")
            }

            Group {
                stepButton("-5s", help: "后退 5 秒") { ensureLiveActiveAnd { player.stepSeconds(-5) } }
                stepButton("-1s", help: "后退 1 秒 (Shift+←)") { ensureLiveActiveAnd { player.stepSeconds(-1) } }
                stepButton("-1帧", help: "上一帧 ([)") { ensureLiveActiveAnd { player.stepFrames(-1) } }
                Button {
                    if model.livePhotoVideoURL != nil && !model.livePlaybackActive {
                        model.toggleLivePlayback()
                    } else {
                        player.togglePlay()
                    }
                } label: {
                    Image(systemName: (model.isShowingVideoPlayer && player.isPlaying) ? "pause.fill" : "play.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 28, height: 26)
                        .background(.primary.opacity(0.10), in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .help("播放 / 暂停 (Space)")
                stepButton("+1帧", help: "下一帧 (])") { ensureLiveActiveAnd { player.stepFrames(1) } }
                stepButton("+1s", help: "前进 1 秒 (Shift+→)") { ensureLiveActiveAnd { player.stepSeconds(1) } }
                stepButton("+5s", help: "前进 5 秒") { ensureLiveActiveAnd { player.stepSeconds(5) } }
            }

            Slider(
                value: Binding(
                    get: { scrubbing ? scrubValue : player.currentTime },
                    set: { val in
                        scrubValue = val
                        ensureLiveActiveAnd { player.seek(to: val) }
                    }
                ),
                in: 0...max(0.05, player.duration),
                onEditingChanged: { editing in scrubbing = editing }
            )
            .frame(minWidth: 110)

            Text("\(formatTime(player.currentTime)) / \(formatTime(player.duration)) · 帧 \(player.currentFrame)/\(player.totalFrames)")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
                .fixedSize()

            Menu {
                ForEach([Float(0.5), 1.0, 1.5, 2.0], id: \.self) { r in
                    Button("\(String(format: "%g", r))x") { player.setRate(r) }
                }
            } label: {
                Text("\(String(format: "%g", player.rate))x")
                    .font(.system(size: 11, design: .monospaced))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("播放倍速")

            Button {
                player.toggleMute()
            } label: {
                Image(systemName: player.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 12))
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(.plain)
            .help(player.isMuted ? "取消静音" : "静音")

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
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 7))
            } primaryAction: {
                model.captureVideoFrame(.save)
            }
            .fixedSize()
            .help("截取当前画面帧（直接点击保存，下拉可复制或贴图）")

            Button {
                model.showExport = true
            } label: {
                Text("转换")
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(.primary.opacity(0.09), in: RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)
            .help("转换视频或实况为 GIF / MP4 / 帧图")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .whiteseeGlass(cornerRadius: 14, bordered: true)
        .frame(maxWidth: 820)
    }

    private func stepButton(_ title: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func ensureLiveActiveAnd(_ work: () -> Void) {
        if model.livePhotoVideoURL != nil && !model.livePlaybackActive {
            model.activateLiveVideoPaused()
        }
        work()
    }
}
