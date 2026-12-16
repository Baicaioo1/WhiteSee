import AppKit
@preconcurrency import AVFoundation
import CoreMedia
import QuartzCore
import SwiftUI

enum LivePhotoDetector {
    private static let microVideoRegex = try? NSRegularExpression(pattern: #"MicroVideoOffset\s*[=>]\s*"?(\d+)"?"#)

    static func companionVideo(for imageURL: URL) -> URL? {
        let ext = imageURL.pathExtension.lowercased()
        guard ["heic", "heif", "jpg", "jpeg"].contains(ext) else { return nil }

        // 1. Apple Live Photo pair: same directory, same case-insensitive stem + .mov
        let folder = imageURL.deletingLastPathComponent()
        let targetStem = imageURL.deletingPathExtension().lastPathComponent.lowercased()
        if let children = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) {
            if let match = children.first(where: {
                $0.pathExtension.lowercased() == "mov"
                    && $0.deletingPathExtension().lastPathComponent.lowercased() == targetStem
                    && ((try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true)
            }) {
                return match
            }
        }

        // 2. Android / Google Motion Photo embedded MP4 after JPEG EOI
        guard ext == "jpg" || ext == "jpeg" else { return nil }
        guard let values = try? imageURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = values.fileSize, size > 8192, size <= 48 * 1024 * 1024 else { return nil }

        let cacheDir = FileManager.default.temporaryDirectory.appendingPathComponent("WhiteSeeMotion", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let key = "\(imageURL.path)|\(size)|\(values.contentModificationDate?.timeIntervalSince1970 ?? 0)"
        let safeName = String(abs(key.hashValue)) + ".mp4"
        let cached = cacheDir.appendingPathComponent(safeName)
        if let cachedSize = (try? cached.resourceValues(forKeys: [.fileSizeKey]).fileSize), cachedSize > 4096 {
            return cached
        }

        guard let data = try? Data(contentsOf: imageURL, options: .mappedIfSafe) else { return nil }
        var mp4Start: Int?

        let headLen = min(data.count, 512_000)
        if let headStr = String(data: data.prefix(headLen), encoding: .utf8),
           let match = microVideoRegex?.firstMatch(in: headStr, range: NSRange(location: 0, length: headStr.utf16.count)),
           let range = Range(match.range(at: 1), in: headStr),
           let offset = Int(headStr[range]) {
            let cand = data.count - offset
            if cand > 4096, cand + 8 < data.count, data.subdata(in: (cand + 4)..<(cand + 8)) == Data("ftyp".utf8) {
                mp4Start = cand
            }
        }

        if mp4Start == nil, let eoi = data.range(of: Data([0xFF, 0xD9])) {
            for sig in ["ftypmp42", "ftypisom", "ftypmp41", "ftypqt  ", "ftypM4V "] {
                if let range = data.range(of: Data(sig.utf8), in: eoi.upperBound..<data.count), range.lowerBound >= 4 {
                    let b0 = range.lowerBound - 4
                    let boxSize = data.subdata(in: b0..<range.lowerBound).withUnsafeBytes {
                        $0.load(as: UInt32.self).bigEndian
                    }
                    if boxSize >= 8 && boxSize <= 64 {
                        mp4Start = b0
                        break
                    }
                }
            }
        }

        if let start = mp4Start, data.count - start > 4096 {
            let slice = data.subdata(in: start..<data.count)
            try? slice.write(to: cached, options: .atomic)
            return cached
        }
        return nil
    }
}

@MainActor
final class VideoPlaybackController: ObservableObject {
    @Published var isLoaded = false
    @Published var isPlaying = false
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
    @Published var fps: Double = 30
    @Published var rate: Float = 1.0
    @Published var isMuted = false
    @Published var activeVideoURL: URL?

    let player = AVPlayer()
    nonisolated(unsafe) private var timeObserver: Any?
    nonisolated(unsafe) private var endObserver: NSObjectProtocol?
    private var loadGeneration = UUID()

    var currentFrame: Int {
        guard duration > 0 else { return 1 }
        return min(totalFrames, max(1, Int((currentTime * fps).rounded()) + 1))
    }

    var totalFrames: Int {
        guard duration > 0 else { return 1 }
        return max(1, Int((duration * fps).rounded()))
    }

    init() {
        player.actionAtItemEnd = .none
        let interval = CMTime(value: 1, timescale: 30)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            let sec = CMTimeGetSeconds(time)
            Task { @MainActor [weak self] in
                guard let self, sec.isFinite else { return }
                self.currentTime = max(0, sec)
                self.isPlaying = self.player.rate > 0.01
            }
        }
    }

    deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
    }

    func load(url: URL, autoplay: Bool) {
        let token = UUID()
        loadGeneration = token
        player.pause()
        activeVideoURL = url
        currentTime = 0
        duration = 0
        fps = 30
        isLoaded = true
        isPlaying = autoplay
        player.isMuted = isMuted

        let item = AVPlayerItem(url: url)
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
                if self.isPlaying {
                    self.player.playImmediately(atRate: self.rate)
                }
            }
        }
        player.replaceCurrentItem(with: item)
        if autoplay {
            player.playImmediately(atRate: rate)
        }

        Task { [weak self] in
            let meta = await Self.probeMetadata(url: url)
            guard let self, self.loadGeneration == token else { return }
            self.duration = max(0, meta.duration)
            self.fps = max(1, meta.fps)
        }
    }

    func stop() {
        loadGeneration = UUID()
        player.pause()
        player.replaceCurrentItem(with: nil)
        activeVideoURL = nil
        isLoaded = false
        isPlaying = false
        currentTime = 0
        duration = 0
        fps = 30
    }

    func togglePlay() {
        guard isLoaded else { return }
        if player.rate > 0.01 {
            pause()
        } else {
            player.playImmediately(atRate: rate)
            isPlaying = true
        }
    }

    func pause() {
        player.pause()
        isPlaying = false
    }

    func setRate(_ newRate: Float) {
        rate = newRate
        if isPlaying {
            player.rate = newRate
        }
    }

    func toggleMute() {
        isMuted.toggle()
        player.isMuted = isMuted
    }

    func seek(to seconds: Double) {
        guard isLoaded else { return }
        let clamped = max(0, min(duration > 0 ? duration : seconds, seconds))
        currentTime = clamped
        let cm = CMTime(seconds: clamped, preferredTimescale: 600)
        player.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func stepFrames(_ count: Int) {
        guard isLoaded else { return }
        pause()
        if let item = player.currentItem {
            if (count < 0 && item.canStepBackward) || (count > 0 && item.canStepForward) {
                item.step(byCount: count)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
                    guard let self else { return }
                    let s = CMTimeGetSeconds(self.player.currentTime())
                    if s.isFinite { self.currentTime = max(0, s) }
                }
                return
            }
        }
        let stepSec = Double(count) / max(1, fps)
        seek(to: currentTime + stepSec)
    }

    func stepSeconds(_ delta: Double) {
        seek(to: currentTime + delta)
    }

    func captureCurrentFrame() async throws -> CGImage {
        guard let url = activeVideoURL else {
            throw ViewerError.message("当前没有正在播放的视频或实况画面。")
        }
        let time = player.currentTime()
        return try await Task.detached(priority: .userInitiated) {
            let asset = AVURLAsset(url: url)
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.requestedTimeToleranceBefore = .zero
            gen.requestedTimeToleranceAfter = .zero
            let (cg, _) = try await gen.image(at: time)
            return cg
        }.value
    }

    nonisolated static func probeMetadata(url: URL) async -> (duration: Double, fps: Double) {
        let asset = AVURLAsset(url: url)
        var durSeconds = 0.0
        if let dur = try? await asset.load(.duration) {
            let s = CMTimeGetSeconds(dur)
            if s.isFinite && s > 0 { durSeconds = s }
        }
        var nominalFps = 30.0
        if let track = (try? await asset.loadTracks(withMediaType: .video))?.first,
           let r = try? await track.load(.nominalFrameRate), r > 0 {
            nominalFps = Double(r)
        }
        return (durSeconds, nominalFps)
    }
}

struct AVPlayerSurface: NSViewRepresentable {
    let player: AVPlayer
    let onTap: () -> Void

    func makeNSView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.playerLayer.player = player
        view.onTap = onTap
        return view
    }

    func updateNSView(_ view: PlayerLayerView, context: Context) {
        if view.playerLayer.player !== player {
            view.playerLayer.player = player
        }
        view.onTap = onTap
    }

    final class PlayerLayerView: NSView {
        let playerLayer = AVPlayerLayer()
        var onTap: (() -> Void)?

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            playerLayer.videoGravity = .resizeAspect
            playerLayer.backgroundColor = nil
            layer?.addSublayer(playerLayer)
        }

        required init?(coder: NSCoder) { fatalError() }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            playerLayer.frame = bounds
            CATransaction.commit()
        }

        override func mouseDown(with event: NSEvent) {
            onTap?()
        }
    }
}
