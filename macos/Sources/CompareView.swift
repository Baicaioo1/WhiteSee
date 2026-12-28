import AppKit
@preconcurrency import AVFoundation
import CoreMedia
import QuartzCore
import SwiftUI
import UniformTypeIdentifiers

enum CompareMode: String, CaseIterable, Identifiable {
    case sideBySide = "左右平铺"
    case overlaySlider = "叠放滑块"
    var id: String { rawValue }
}

enum CompareSlot: String, CaseIterable, Identifiable {
    case a = "A"
    case b = "B"
    var id: String { rawValue }
    var other: CompareSlot { self == .a ? .b : .a }
}

enum CompareAudioSource: String, CaseIterable, Identifiable {
    case a = "仅 A 音轨"
    case b = "仅 B 音轨"
    case muted = "静音"
    var id: String { rawValue }
}

enum CompareWindowGeometry {
    static func clampAspect(_ aspect: CGFloat) -> CGFloat {
        guard aspect.isFinite, aspect > 0 else { return 4.0 / 3.0 }
        return min(2.4, max(0.45, aspect))
    }

    static func computeAdaptiveFrame(
        baseFrame: NSRect,
        visibleFrame: NSRect,
        minSize: NSSize,
        mode: CompareMode,
        aspectA: CGFloat,
        aspectB: CGFloat,
        chromeHeight: CGFloat
    ) -> NSRect {
        let a = clampAspect(aspectA)
        let b = clampAspect(aspectB)
        let safeChrome = max(0, chromeHeight)
        let maxTotalH = max(minSize.height, visibleFrame.height * 0.82)
        let maxCanvasH = max(220, maxTotalH - safeChrome)
        let baseCanvasH = max(400, min(visibleFrame.height * 0.78 - safeChrome, baseFrame.height - safeChrome))

        let maxW: CGFloat = mode == .sideBySide
            ? min(visibleFrame.width * 0.86, max(baseFrame.width * 1.65, 1360))
            : min(visibleFrame.width * 0.80, max(baseFrame.width * 1.15, 1120))
        let maxCanvasW = max(240, maxW)

        let targetAspect: CGFloat = mode == .sideBySide ? (a + b) : max(a, b)
        var canvasH = min(baseCanvasH, maxCanvasH)
        var canvasW = canvasH * targetAspect
        if canvasW > maxCanvasW {
            canvasW = maxCanvasW
            canvasH = canvasW / targetAspect
        }
        if canvasH > maxCanvasH {
            canvasH = maxCanvasH
            canvasW = canvasH * targetAspect
        }

        let targetW = min(visibleFrame.width, max(minSize.width, canvasW.rounded()))
        let targetH = min(visibleFrame.height, max(minSize.height, (canvasH + safeChrome).rounded()))

        var originX = baseFrame.midX - targetW / 2
        var originY = baseFrame.midY - targetH / 2
        originX = min(max(visibleFrame.minX, originX), max(visibleFrame.minX, visibleFrame.maxX - targetW))
        originY = min(max(visibleFrame.minY, originY), max(visibleFrame.minY, visibleFrame.maxY - targetH))
        return NSRect(x: originX.rounded(), y: originY.rounded(), width: targetW, height: targetH)
    }

    static func fitRect(mediaSize: CGSize, in bounds: CGRect) -> CGRect {
        guard mediaSize.width > 0, mediaSize.height > 0,
              mediaSize.width.isFinite, mediaSize.height.isFinite,
              bounds.width > 0, bounds.height > 0 else {
            return bounds
        }
        let scale = min(bounds.width / mediaSize.width, bounds.height / mediaSize.height)
        guard scale.isFinite, scale > 0 else { return bounds }
        let w = mediaSize.width * scale
        let h = mediaSize.height * scale
        return CGRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
    }
}

struct CompareMediaState {
    var url: URL?
    var image: CGImage?
    var naturalSize: CGSize = .zero
    var fileSizeBytes: Int64 = 0
    var isVideo = false
    var liveVideoURL: URL?
    var liveActive = false
    var duration: Double = 0
    var fps: Double = 30
    var loading = false
    var error: String?

    var showingVideo: Bool { isVideo || (liveVideoURL != nil && liveActive) }
    var aspect: CGFloat {
        guard naturalSize.width > 0, naturalSize.height > 0,
              naturalSize.width.isFinite, naturalSize.height.isFinite else {
            return 4.0 / 3.0
        }
        return CompareWindowGeometry.clampAspect(naturalSize.width / naturalSize.height)
    }
    var fileName: String { url?.lastPathComponent ?? "未选择文件" }
    var metaLabel: String {
        var parts: [String] = []
        if naturalSize.width > 0 && naturalSize.height > 0 {
            parts.append("\(Int(naturalSize.width.rounded())) × \(Int(naturalSize.height.rounded()))")
        }
        if showingVideo && duration > 0 {
            let s = min(86_400 * 30, max(0, duration))
            let m = Int(s / 60)
            let rem = s.truncatingRemainder(dividingBy: 60)
            parts.append(String(format: "%02d:%04.1f", m, rem))
        } else if fileSizeBytes > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file))
        }
        return parts.joined(separator: " · ")
    }
}

@MainActor
final class CompareModel: ObservableObject {
    @Published var mode: CompareMode = .sideBySide
    @Published var splitRatio: CGFloat = 0.5
    @Published var syncZoomPan = true
    @Published var targetSlot: CompareSlot = .b
    @Published var showPickerStrip = true
    @Published var draggingStripSlider = false

    @Published var zoomA: CGFloat = 1
    @Published var zoomB: CGFloat = 1
    @Published var panA: CGPoint = .zero
    @Published var panB: CGPoint = .zero

    @Published var slotA = CompareMediaState()
    @Published var slotB = CompareMediaState()

    @Published var isPlaying = false
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
    @Published var rate: Float = 1.0
    @Published var audioSource: CompareAudioSource = .a
    @Published var compatibilityNotice: String?

    let playerA = AVPlayer()
    let playerB = AVPlayer()

    nonisolated(unsafe) private var timeObserver: Any?
    nonisolated(unsafe) private var endObserverA: NSObjectProtocol?
    nonisolated(unsafe) private var endObserverB: NSObjectProtocol?
    private var taskA: Task<Void, Never>?
    private var taskB: Task<Void, Never>?
    private var attachTaskA: Task<Void, Never>?
    private var attachTaskB: Task<Void, Never>?
    private var genA = UUID()
    private var genB = UUID()
    private var sessionID = UUID()
    private(set) var preCompareFrame: NSRect?
    private var lastDriftCheck: TimeInterval = 0
    private var isScrubbing = false
    private weak var hostWindow: NSWindow?

    var hasAnyVideo: Bool { slotA.showingVideo || slotB.showingVideo }
    var primaryFPS: Double {
        let a = slotA.showingVideo ? slotA.fps : 0
        let b = slotB.showingVideo ? slotB.fps : 0
        let v = max(a, b)
        return (v.isFinite && v > 0) ? min(1000, v) : 30
    }
    var currentFrame: Int {
        let d = min(86_400 * 30, max(0, duration))
        guard d > 0 else { return 1 }
        let total = totalFrames
        return min(total, max(1, Int((min(d, max(0, currentTime)) * primaryFPS).rounded()) + 1))
    }
    var totalFrames: Int {
        let d = min(86_400 * 30, max(0, duration))
        guard d > 0 else { return 1 }
        return max(1, Int((d * primaryFPS).rounded()))
    }
    var effectiveZoomLabel: String {
        let z = targetSlot == .a ? zoomA : zoomB
        return "\(Int((z.isFinite ? z * 100 : 100).rounded()))%"
    }

    init() {
        playerA.actionAtItemEnd = .none
        playerB.actionAtItemEnd = .none
        playerA.automaticallyWaitsToMinimizeStalling = true
        playerB.automaticallyWaitsToMinimizeStalling = true
        applyAudioSource()
    }

    deinit {
        if let endObserverA { NotificationCenter.default.removeObserver(endObserverA) }
        if let endObserverB { NotificationCenter.default.removeObserver(endObserverB) }
        if let timeObserver {
            let p = playerA
            if Thread.isMainThread {
                p.removeTimeObserver(timeObserver)
            } else {
                DispatchQueue.main.async { p.removeTimeObserver(timeObserver) }
            }
        }
    }

    func enter(primaryURL: URL?, secondaryURL: URL?, window: NSWindow?) {
        teardownPlayersOnly()
        sessionID = UUID()
        hostWindow = window
        if let window, !window.styleMask.contains(.fullScreen) {
            preCompareFrame = window.frame
        } else {
            preCompareFrame = nil
        }
        splitRatio = 0.5
        zoomA = 1; zoomB = 1; panA = .zero; panB = .zero
        syncZoomPan = true
        targetSlot = .b
        isPlaying = false
        currentTime = 0
        duration = 0
        compatibilityNotice = nil
        installTimeObserver()

        if let primaryURL { loadSlot(.a, url: primaryURL, autoAdapt: true) }
        else { slotA = CompareMediaState() }

        if let secondaryURL { loadSlot(.b, url: secondaryURL, autoAdapt: true) }
        else { slotB = CompareMediaState() }

        adaptWindow(window, animated: false)
    }

    func exit(window: NSWindow?, animated: Bool = true) {
        let restoreFrame = preCompareFrame
        preCompareFrame = nil
        sessionID = UUID()
        teardown()
        let win = window ?? hostWindow
        hostWindow = nil
        if let win, let restoreFrame, !win.styleMask.contains(.fullScreen) {
            win.setFrame(restoreFrame, display: true, animate: animated)
        }
    }

    func teardown() {
        sessionID = UUID()
        taskA?.cancel(); taskA = nil
        taskB?.cancel(); taskB = nil
        attachTaskA?.cancel(); attachTaskA = nil
        attachTaskB?.cancel(); attachTaskB = nil
        genA = UUID(); genB = UUID()
        teardownPlayersOnly()
        slotA = CompareMediaState()
        slotB = CompareMediaState()
        draggingStripSlider = false
        compatibilityNotice = nil
    }

    private func teardownPlayersOnly() {
        isPlaying = false
        isScrubbing = false
        if let endObserverA { NotificationCenter.default.removeObserver(endObserverA); self.endObserverA = nil }
        if let endObserverB { NotificationCenter.default.removeObserver(endObserverB); self.endObserverB = nil }
        if let timeObserver {
            playerA.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        playerA.pause(); playerA.replaceCurrentItem(with: nil)
        playerB.pause(); playerB.replaceCurrentItem(with: nil)
    }

    private func installTimeObserver() {
        guard timeObserver == nil else { return }
        let interval = CMTime(value: 1, timescale: 30)
        timeObserver = playerA.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            let secA = CMTimeGetSeconds(time)
            Task { @MainActor [weak self] in
                guard let self, self.hasAnyVideo else { return }
                let now = CACurrentMediaTime()
                let tA = secA.isFinite ? max(0, secA) : self.currentTime
                let activeA = self.slotA.showingVideo
                let activeB = self.slotB.showingVideo
                if !self.isScrubbing {
                    if activeA {
                        self.currentTime = tA
                    } else if activeB {
                        let sB = CMTimeGetSeconds(self.playerB.currentTime())
                        if sB.isFinite { self.currentTime = max(0, sB) }
                    }
                }
                if self.isPlaying && activeA && activeB && !self.isScrubbing && now - self.lastDriftCheck > 0.25 {
                    self.lastDriftCheck = now
                    let tB = CMTimeGetSeconds(self.playerB.currentTime())
                    if tB.isFinite && abs(tA - tB) > 0.08 && self.slotB.duration > 0 {
                        let clamped = min(max(0, tA), max(0, self.slotB.duration - 0.05))
                        self.playerB.seek(to: CMTime(seconds: clamped, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                    }
                }
            }
        }
    }

    func setMode(_ newMode: CompareMode, window: NSWindow?) {
        guard mode != newMode else { return }
        mode = newMode
        resetView()
        adaptWindow(window ?? hostWindow, animated: true)
    }

    func resetView() {
        zoomA = 1; zoomB = 1; panA = .zero; panB = .zero
    }

    func setActualSize() {
        zoomA = 1.5; zoomB = 1.5
    }

    func adaptWindow(_ window: NSWindow?, animated: Bool = true) {
        guard let window, !window.styleMask.contains(.fullScreen),
              let screen = window.screen ?? NSScreen.main else { return }
        let chromeH: CGFloat = 54 + (hasAnyVideo ? 56 : 0) + (showPickerStrip ? 104 : 0)
        let anchorFrame = preCompareFrame ?? window.frame
        let target = CompareWindowGeometry.computeAdaptiveFrame(
            baseFrame: anchorFrame,
            visibleFrame: screen.visibleFrame.insetBy(dx: 16, dy: 16),
            minSize: window.minSize,
            mode: mode,
            aspectA: slotA.aspect,
            aspectB: slotB.aspect,
            chromeHeight: chromeH
        )
        window.setFrame(target, display: true, animate: animated)
    }

    func setSlot(_ slot: CompareSlot, url: URL) {
        loadSlot(slot, url: url, autoAdapt: true)
    }

    func swap() {
        let oldA = slotA
        let oldB = slotB
        taskA?.cancel(); taskA = nil
        taskB?.cancel(); taskB = nil
        attachTaskA?.cancel(); attachTaskA = nil
        attachTaskB?.cancel(); attachTaskB = nil
        genA = UUID(); genB = UUID()
        slotA = oldB
        slotB = oldA
        let zA = zoomA; zoomA = zoomB; zoomB = zA
        let pA = panA; panA = panB; panB = pA
        // AVPlayerItem stays permanently bound to its first AVPlayer; clone items from the loaded AVAsset on swap.
        let assetA = playerA.currentItem?.asset
        let assetB = playerB.currentItem?.asset
        let wasPlaying = isPlaying
        let t = currentTime
        playerA.pause(); playerB.pause()
        playerA.replaceCurrentItem(with: assetB.map { AVPlayerItem(asset: $0) })
        playerB.replaceCurrentItem(with: assetA.map { AVPlayerItem(asset: $0) })
        rebindEndObservers()
        applyAudioSource()
        if oldB.loading, let u = oldB.url {
            loadSlot(.a, url: u, autoAdapt: false)
        } else if slotA.showingVideo, playerA.currentItem == nil, let u = slotA.liveActive ? slotA.liveVideoURL : slotA.url {
            attachVideo(slot: .a, url: u)
        }
        if oldA.loading, let u = oldA.url {
            loadSlot(.b, url: u, autoAdapt: false)
        } else if slotB.showingVideo, playerB.currentItem == nil, let u = slotB.liveActive ? slotB.liveVideoURL : slotB.url {
            attachVideo(slot: .b, url: u)
        }
        if hasAnyVideo {
            seek(to: t, resumePlaying: wasPlaying)
        }
        recomputeCombinedDuration()
    }

    func step(_ slot: CompareSlot, delta: Int, items: [URL]) {
        guard !items.isEmpty else { return }
        let currentURL = (slot == .a ? slotA : slotB).url
        let curIdx = currentURL.flatMap { items.firstIndex(of: $0) } ?? 0
        let nextIdx = ((curIdx + delta) % items.count + items.count) % items.count
        loadSlot(slot, url: items[nextIdx], autoAdapt: false)
    }

    func chooseFile(for slot: CompareSlot, window: NSWindow?) {
        let panel = NSOpenPanel()
        panel.title = "选择对比对象 \(slot.rawValue)"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] resp in
            guard resp == .OK, let url = panel.url else { return }
            self?.loadSlot(slot, url: url, autoAdapt: true)
        }
        if let window {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            finish(panel.runModal())
        }
    }

    func toggleLive(for slot: CompareSlot) {
        var state = slot == .a ? slotA : slotB
        guard let liveURL = state.liveVideoURL else { return }
        state.liveActive.toggle()
        if slot == .a { slotA = state } else { slotB = state }
        if state.liveActive {
            attachVideo(slot: slot, url: liveURL)
        } else {
            if slot == .a { genA = UUID(); attachTaskA?.cancel(); attachTaskA = nil }
            else { genB = UUID(); attachTaskB?.cancel(); attachTaskB = nil }
            let player = slot == .a ? playerA : playerB
            player.pause(); player.replaceCurrentItem(with: nil)
            if slot == .a, let obs = endObserverA { NotificationCenter.default.removeObserver(obs); endObserverA = nil }
            if slot == .b, let obs = endObserverB { NotificationCenter.default.removeObserver(obs); endObserverB = nil }
            recomputeCombinedDuration()
        }
    }

    func loadSlot(_ slot: CompareSlot, url: URL, autoAdapt: Bool) {
        let token = UUID()
        let activeSession = sessionID
        if slot == .a {
            genA = token
            taskA?.cancel()
            attachTaskA?.cancel(); attachTaskA = nil
            playerA.pause(); playerA.replaceCurrentItem(with: nil)
            if let obs = endObserverA { NotificationCenter.default.removeObserver(obs); endObserverA = nil }
            slotA = CompareMediaState(url: url, loading: true)
        } else {
            genB = token
            taskB?.cancel()
            attachTaskB?.cancel(); attachTaskB = nil
            playerB.pause(); playerB.replaceCurrentItem(with: nil)
            if let obs = endObserverB { NotificationCenter.default.removeObserver(obs); endObserverB = nil }
            slotB = CompareMediaState(url: url, loading: true)
        }
        recomputeCombinedDuration()

        let task = Task { [weak self] in
            let isVid = ImageEngine.isVideo(url)
            let fileSize = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            var loadedCG: CGImage?
            var natSize = CGSize.zero
            var errMsg: String?
            var liveURL: URL?
            var dur: Double = 0
            var fpsVal: Double = 30

            do {
                if isVid {
                    let meta = await VideoPlaybackController.probeMetadata(url: url)
                    dur = meta.duration.isFinite ? min(86_400 * 30, max(0, meta.duration)) : 0
                    fpsVal = (meta.fps.isFinite && meta.fps > 0) ? min(1000, meta.fps) : 30
                    if meta.width > 0 && meta.height > 0 {
                        natSize = CGSize(width: meta.width, height: meta.height)
                    }
                    loadedCG = try? await Task.detached(priority: .userInitiated) {
                        try ImageEngine.baseImage(url, maxDimension: 1280)
                    }.value
                    if natSize == .zero, let loadedCG {
                        natSize = CGSize(width: loadedCG.width, height: loadedCG.height)
                    }
                } else {
                    let rendered = try await ImageLoadService.shared.load(url, page: 0, priority: .foreground)
                    loadedCG = rendered.cgImage
                    natSize = CGSize(width: rendered.cgImage.width, height: rendered.cgImage.height)
                    liveURL = await Task.detached(priority: .utility) {
                        LivePhotoDetector.companionVideo(for: url)
                    }.value
                }
            } catch {
                errMsg = error.localizedDescription
            }

            guard !Task.isCancelled, let self, self.sessionID == activeSession else { return }
            let expected = slot == .a ? self.genA : self.genB
            guard expected == token else { return }

            let next = CompareMediaState(
                url: url,
                image: loadedCG,
                naturalSize: natSize,
                fileSizeBytes: fileSize,
                isVideo: isVid,
                liveVideoURL: liveURL,
                liveActive: false,
                duration: dur,
                fps: fpsVal,
                loading: false,
                error: errMsg
            )
            if slot == .a { self.slotA = next } else { self.slotB = next }
            self.recomputeCombinedDuration()

            if isVid {
                self.attachVideo(slot: slot, url: url)
            }
            if autoAdapt && self.sessionID == activeSession {
                self.adaptWindow(self.hostWindow, animated: true)
            }
        }

        if slot == .a { taskA = task } else { taskB = task }
    }

    private func attachVideo(slot: CompareSlot, url: URL) {
        let token = slot == .a ? genA : genB
        let activeSession = sessionID
        if slot == .a { attachTaskA?.cancel() } else { attachTaskB?.cancel() }
        let task = Task { [weak self] in
            guard let self else { return }
            let ext = url.pathExtension.lowercased()
            let playable: URL
            if ["mp4", "mov", "m4v"].contains(ext) {
                playable = url
            } else {
                self.compatibilityNotice = "正在兼容转换 \(ext.uppercased())…"
                do {
                    playable = try await VideoCompatibilityBridge.shared.preparePlayableURL(for: url)
                } catch {
                    guard !Task.isCancelled, self.sessionID == activeSession, (slot == .a ? self.genA : self.genB) == token else { return }
                    self.compatibilityNotice = error.localizedDescription
                    return
                }
                guard !Task.isCancelled, self.sessionID == activeSession, (slot == .a ? self.genA : self.genB) == token else { return }
                self.compatibilityNotice = nil
            }

            let meta = await VideoPlaybackController.probeMetadata(url: playable)
            guard !Task.isCancelled, self.sessionID == activeSession, (slot == .a ? self.genA : self.genB) == token else { return }
            var st = slot == .a ? self.slotA : self.slotB
            if meta.duration.isFinite && meta.duration > 0 { st.duration = min(86_400 * 30, meta.duration) }
            if meta.fps.isFinite && meta.fps > 0 { st.fps = min(1000, meta.fps) }
            if meta.width > 0 && meta.height > 0 { st.naturalSize = CGSize(width: meta.width, height: meta.height) }
            if slot == .a { self.slotA = st } else { self.slotB = st }

            let player = slot == .a ? self.playerA : self.playerB
            let item = AVPlayerItem(asset: AVURLAsset(url: playable))
            player.replaceCurrentItem(with: item)
            self.rebindEndObservers()
            self.applyAudioSource()
            self.recomputeCombinedDuration()
            if self.currentTime > 0 {
                let target = min(max(0, self.currentTime), max(0, st.duration - 0.05))
                await player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                guard !Task.isCancelled, self.sessionID == activeSession, (slot == .a ? self.genA : self.genB) == token else { return }
            }
            if self.isPlaying {
                player.rate = self.rate
            }
        }
        if slot == .a { attachTaskA = task } else { attachTaskB = task }
    }

    private func rebindEndObservers() {
        if let endObserverA { NotificationCenter.default.removeObserver(endObserverA); self.endObserverA = nil }
        if let endObserverB { NotificationCenter.default.removeObserver(endObserverB); self.endObserverB = nil }
        if let itemA = playerA.currentItem {
            endObserverA = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: itemA, queue: .main) { [weak self, weak itemA] _ in
                Task { @MainActor [weak self, weak itemA] in
                    guard let self, let itemA, self.playerA.currentItem === itemA, !self.isScrubbing else { return }
                    self.seek(to: 0, resumePlaying: self.isPlaying)
                }
            }
        }
        if let itemB = playerB.currentItem {
            endObserverB = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: itemB, queue: .main) { [weak self, weak itemB] _ in
                Task { @MainActor [weak self, weak itemB] in
                    guard let self, let itemB, self.playerB.currentItem === itemB, !self.isScrubbing else { return }
                    if !self.slotA.showingVideo {
                        self.seek(to: 0, resumePlaying: self.isPlaying)
                    }
                }
            }
        }
    }

    private func recomputeCombinedDuration() {
        let dA = slotA.showingVideo ? slotA.duration : 0
        let dB = slotB.showingVideo ? slotB.duration : 0
        duration = max(dA, dB)
    }

    func applyAudioSource() {
        switch audioSource {
        case .a:
            playerA.isMuted = false
            playerB.isMuted = true
        case .b:
            playerA.isMuted = true
            playerB.isMuted = false
        case .muted:
            playerA.isMuted = true
            playerB.isMuted = true
        }
    }

    func setAudioSource(_ src: CompareAudioSource) {
        audioSource = src
        applyAudioSource()
    }

    func setRate(_ newRate: Float) {
        rate = max(0.25, min(4.0, newRate))
        if isPlaying {
            if slotA.showingVideo { playerA.rate = rate }
            if slotB.showingVideo { playerB.rate = rate }
        }
    }

    func togglePlay() {
        guard hasAnyVideo else { return }
        isPlaying.toggle()
        if isPlaying {
            if slotA.showingVideo { playerA.rate = rate }
            if slotB.showingVideo { playerB.rate = rate }
        } else {
            playerA.pause()
            playerB.pause()
        }
    }

    func beginScrubbing() {
        isScrubbing = true
        playerA.pause()
        playerB.pause()
    }

    func finishScrubbing(at seconds: Double, resumePlaying: Bool) {
        isScrubbing = false
        seek(to: seconds, resumePlaying: resumePlaying)
    }

    func seek(to seconds: Double, resumePlaying: Bool? = nil) {
        let upper = max(0, duration)
        let target = upper > 0 ? min(upper, max(0, seconds.isFinite ? seconds : 0)) : max(0, seconds.isFinite ? seconds : 0)
        currentTime = target
        let shouldPlay = resumePlaying ?? isPlaying
        isPlaying = shouldPlay
        let activeSession = sessionID
        if slotA.showingVideo {
            let tokA = genA
            let tA = CMTime(seconds: min(target, max(0, slotA.duration - 0.03)), preferredTimescale: 600)
            playerA.seek(to: tA, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.sessionID == activeSession, self.genA == tokA, self.isPlaying, self.slotA.showingVideo else { return }
                    self.playerA.rate = self.rate
                }
            }
        }
        if slotB.showingVideo {
            let tokB = genB
            let tB = CMTime(seconds: min(target, max(0, slotB.duration - 0.03)), preferredTimescale: 600)
            playerB.seek(to: tB, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.sessionID == activeSession, self.genB == tokB, self.isPlaying, self.slotB.showingVideo else { return }
                    self.playerB.rate = self.rate
                }
            }
        }
    }

    func stepFrames(_ count: Int) {
        guard hasAnyVideo, count != 0 else { return }
        isPlaying = false
        playerA.pause(); playerB.pause()
        seek(to: currentTime + Double(count) / primaryFPS, resumePlaying: false)
    }

    func stepSeconds(_ delta: Double) {
        guard hasAnyVideo, delta.isFinite else { return }
        seek(to: currentTime + delta, resumePlaying: isPlaying)
    }

    func applyZoom(factor: CGFloat, slot: CompareSlot) {
        guard factor.isFinite, factor > 0 else { return }
        if syncZoomPan || mode == .overlaySlider {
            let next = min(12, max(0.5, zoomA * factor))
            zoomA = next
            zoomB = next
        } else if slot == .a {
            zoomA = min(12, max(0.5, zoomA * factor))
        } else {
            zoomB = min(12, max(0.5, zoomB * factor))
        }
    }

    func applyPan(deltaNormalized: CGPoint, slot: CompareSlot) {
        func clampPan(_ p: CGPoint, zoom: CGFloat) -> CGPoint {
            let limit = max(0, (zoom - 1) * 0.65)
            return CGPoint(
                x: min(limit, max(-limit, p.x)),
                y: min(limit, max(-limit, p.y))
            )
        }
        if syncZoomPan || mode == .overlaySlider {
            let next = clampPan(CGPoint(x: panA.x + deltaNormalized.x, y: panA.y + deltaNormalized.y), zoom: zoomA)
            panA = next
            panB = next
        } else if slot == .a {
            panA = clampPan(CGPoint(x: panA.x + deltaNormalized.x, y: panA.y + deltaNormalized.y), zoom: zoomA)
        } else {
            panB = clampPan(CGPoint(x: panB.x + deltaNormalized.x, y: panB.y + deltaNormalized.y), zoom: zoomB)
        }
    }

    func trashSlot(_ slot: CompareSlot, using viewer: ViewerModel) {
        let state = slot == .a ? slotA : slotB
        guard let url = state.url else { return }
        guard viewer.items.contains(url) else {
            viewer.trash(url)
            return
        }
        do {
            let oldIdx = viewer.items.firstIndex(of: url) ?? 0
            try viewer.moveFileToTrash(at: url)
            viewer.notify("已移到废纸篓：\(url.lastPathComponent)")
            if viewer.items.isEmpty {
                viewer.exitCompare()
                return
            }
            let otherURL = (slot == .a ? slotB : slotA).url
            let fallback = viewer.items[min(oldIdx, viewer.items.count - 1)]
            let nextURL = (fallback == otherURL && viewer.items.count > 1)
                ? viewer.items[(min(oldIdx, viewer.items.count - 1) + 1) % viewer.items.count]
                : fallback
            loadSlot(slot, url: nextURL, autoAdapt: false)
        } catch {
            viewer.error = "无法移到废纸篓：\(error.localizedDescription)"
        }
    }
}

private struct CompareCanvasHost: NSViewRepresentable {
    @ObservedObject var compare: CompareModel

    func makeNSView(context: Context) -> CompareCanvasView {
        let view = CompareCanvasView()
        view.compare = compare
        view.sync()
        return view
    }

    func updateNSView(_ view: CompareCanvasView, context: Context) {
        view.compare = compare
        view.sync()
    }
}

final class CompareCanvasView: NSView {
    weak var compare: CompareModel?

    private let leftClipLayer = CALayer()
    private let rightClipLayer = CALayer()
    private let leftImageLayer = CALayer()
    private let rightImageLayer = CALayer()
    private let leftVideoLayer = AVPlayerLayer()
    private let rightVideoLayer = AVPlayerLayer()
    private let dividerLayer = CALayer()
    private let handleLayer = CALayer()
    private let handleIconLayer = CATextLayer()

    private var draggingDivider = false
    private var hoveringDivider = false
    private var panSlot: CompareSlot?
    private var lastDragPoint: CGPoint?
    private var lastImageA: CGImage?
    private var lastImageB: CGImage?
    private var tracking: NSTrackingArea?

    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor(srgbRed: 0.04, green: 0.042, blue: 0.052, alpha: 1).cgColor

        leftClipLayer.masksToBounds = true
        rightClipLayer.masksToBounds = true

        leftImageLayer.contentsGravity = .resizeAspect
        rightImageLayer.contentsGravity = .resizeAspect
        leftVideoLayer.videoGravity = .resizeAspect
        rightVideoLayer.videoGravity = .resizeAspect

        leftClipLayer.addSublayer(leftImageLayer)
        leftClipLayer.addSublayer(leftVideoLayer)
        rightClipLayer.addSublayer(rightImageLayer)
        rightClipLayer.addSublayer(rightVideoLayer)

        dividerLayer.backgroundColor = NSColor.white.withAlphaComponent(0.9).cgColor
        dividerLayer.shadowColor = NSColor.black.cgColor
        dividerLayer.shadowOpacity = 0.55
        dividerLayer.shadowRadius = 4
        dividerLayer.shadowOffset = .zero

        handleLayer.backgroundColor = NSColor(srgbRed: 0.10, green: 0.11, blue: 0.14, alpha: 0.88).cgColor
        handleLayer.borderColor = NSColor.white.withAlphaComponent(0.88).cgColor
        handleLayer.borderWidth = 1.5
        handleLayer.cornerRadius = 17
        handleLayer.shadowColor = NSColor.black.cgColor
        handleLayer.shadowOpacity = 0.45
        handleLayer.shadowRadius = 8
        handleLayer.shadowOffset = CGSize(width: 0, height: -2)

        handleIconLayer.string = "◂  ▸"
        handleIconLayer.alignmentMode = .center
        handleIconLayer.fontSize = 11
        handleIconLayer.foregroundColor = NSColor.white.cgColor
        handleLayer.addSublayer(handleIconLayer)

        layer?.addSublayer(leftClipLayer)
        layer?.addSublayer(rightClipLayer)
        layer?.addSublayer(dividerLayer)
        layer?.addSublayer(handleLayer)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    func sync() {
        guard let compare else { return }
        if leftVideoLayer.player !== compare.playerA { leftVideoLayer.player = compare.playerA }
        if rightVideoLayer.player !== compare.playerB { rightVideoLayer.player = compare.playerB }

        let scale = max(1, window?.backingScaleFactor ?? 2)
        handleIconLayer.contentsScale = scale

        if lastImageA !== compare.slotA.image {
            lastImageA = compare.slotA.image
            leftImageLayer.contents = compare.slotA.image
        }
        if lastImageB !== compare.slotB.image {
            lastImageB = compare.slotB.image
            rightImageLayer.contents = compare.slotB.image
        }

        leftImageLayer.isHidden = compare.slotA.showingVideo
        leftVideoLayer.isHidden = !compare.slotA.showingVideo
        rightImageLayer.isHidden = compare.slotB.showingVideo
        rightVideoLayer.isHidden = !compare.slotB.showingVideo

        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard let compare else { return }
        let b = bounds
        guard b.width > 2, b.height > 2 else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        if compare.mode == .sideBySide {
            let mid = (b.width * 0.5).rounded()
            leftClipLayer.frame = CGRect(x: 0, y: 0, width: max(0, mid - 0.5), height: b.height)
            rightClipLayer.frame = CGRect(x: mid + 0.5, y: 0, width: max(0, b.width - mid - 0.5), height: b.height)

            let rectA = mediaRect(size: compare.slotA.naturalSize, in: leftClipLayer.bounds, zoom: compare.zoomA, pan: compare.panA)
            let rectB = mediaRect(size: compare.slotB.naturalSize, in: rightClipLayer.bounds, zoom: compare.zoomB, pan: compare.panB)
            leftImageLayer.frame = rectA
            leftVideoLayer.frame = rectA
            rightImageLayer.frame = rectB
            rightVideoLayer.frame = rectB

            dividerLayer.frame = CGRect(x: mid - 0.5, y: 0, width: 1, height: b.height)
            dividerLayer.backgroundColor = NSColor.white.withAlphaComponent(0.18).cgColor
            handleLayer.isHidden = true
        } else {
            let ratio = min(0.98, max(0.02, compare.splitRatio))
            let splitX = (b.width * ratio).rounded()
            leftClipLayer.frame = CGRect(x: 0, y: 0, width: splitX, height: b.height)
            rightClipLayer.frame = CGRect(x: splitX, y: 0, width: max(0, b.width - splitX), height: b.height)

            let baseA = CompareWindowGeometry.fitRect(mediaSize: compare.slotA.naturalSize, in: b)
            let baseB = CompareWindowGeometry.fitRect(mediaSize: compare.slotB.naturalSize, in: b)
            let stage = CGRect(
                x: min(baseA.minX, baseB.minX),
                y: min(baseA.minY, baseB.minY),
                width: max(baseA.width, baseB.width),
                height: max(baseA.height, baseB.height)
            )
            let sharedRectA = scaledRect(base: CompareWindowGeometry.fitRect(mediaSize: compare.slotA.naturalSize, in: stage), in: b, zoom: compare.zoomA, pan: compare.panA)
            let sharedRectB = scaledRect(base: CompareWindowGeometry.fitRect(mediaSize: compare.slotB.naturalSize, in: stage), in: b, zoom: compare.zoomB, pan: compare.panB)

            leftImageLayer.frame = sharedRectA
            leftVideoLayer.frame = sharedRectA
            // Counter-offset right sublayers so both sides align pixel-for-pixel across the curtain edge.
            rightImageLayer.frame = sharedRectB.offsetBy(dx: -splitX, dy: 0)
            rightVideoLayer.frame = sharedRectB.offsetBy(dx: -splitX, dy: 0)

            let lineW: CGFloat = (draggingDivider || hoveringDivider) ? 2.5 : 1.75
            dividerLayer.frame = CGRect(x: splitX - lineW / 2, y: 0, width: lineW, height: b.height)
            dividerLayer.backgroundColor = NSColor.white.withAlphaComponent((draggingDivider || hoveringDivider) ? 0.98 : 0.85).cgColor
            handleLayer.isHidden = false
            handleLayer.frame = CGRect(x: splitX - 17, y: b.midY - 17, width: 34, height: 34)
            handleIconLayer.frame = CGRect(x: 0, y: 10, width: 34, height: 14)
        }

        CATransaction.commit()
    }

    private func mediaRect(size: CGSize, in pane: CGRect, zoom: CGFloat, pan: CGPoint) -> CGRect {
        let base = CompareWindowGeometry.fitRect(mediaSize: size, in: pane.insetBy(dx: 10, dy: 10))
        return scaledRect(base: base, in: pane, zoom: zoom, pan: pan)
    }

    private func scaledRect(base: CGRect, in container: CGRect, zoom: CGFloat, pan: CGPoint) -> CGRect {
        let z = zoom.isFinite ? max(0.5, min(12, zoom)) : 1
        let w = base.width * z
        let h = base.height * z
        let cx = container.midX + pan.x * container.width
        let cy = container.midY + pan.y * container.height
        return CGRect(x: cx - w / 2, y: cy - h / 2, width: w, height: h)
    }

    private func isOverDivider(_ point: CGPoint) -> Bool {
        guard let compare, compare.mode == .overlaySlider else { return false }
        let splitX = bounds.width * min(0.98, max(0.02, compare.splitRatio))
        return abs(point.x - splitX) <= 14
    }

    private func updateHandleScale() {
        let scale: CGFloat = draggingDivider ? 1.18 : (hoveringDivider ? 1.08 : 1.0)
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.16)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        handleLayer.transform = CATransform3DMakeScale(scale, scale, 1)
        handleLayer.borderColor = (draggingDivider ? NSColor.controlAccentColor : NSColor.white.withAlphaComponent(0.9)).cgColor
        CATransaction.commit()
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let over = isOverDivider(p)
        if over != hoveringDivider {
            hoveringDivider = over
            updateHandleScale()
            if over { NSCursor.resizeLeftRight.set() } else { NSCursor.arrow.set() }
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoveringDivider && !draggingDivider {
            hoveringDivider = false
            updateHandleScale()
            NSCursor.arrow.set()
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard let compare else { return }
        let p = convert(event.locationInWindow, from: nil)
        if event.clickCount == 2 {
            if compare.zoomA > 1.05 || compare.zoomB > 1.05 { compare.resetView() }
            else { compare.setActualSize() }
            return
        }
        if isOverDivider(p) {
            draggingDivider = true
            updateHandleScale()
            NSCursor.resizeLeftRight.set()
            return
        }
        if ViewerSettings.shared.panButton.accepts(0) {
            panSlot = p.x < bounds.midX ? .a : .b
            lastDragPoint = p
            NSCursor.closedHand.set()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let compare else { return }
        let p = convert(event.locationInWindow, from: nil)
        if draggingDivider {
            let ratio = min(0.98, max(0.02, p.x / max(1, bounds.width)))
            compare.splitRatio = ratio
            needsLayout = true
            return
        }
        if let panSlot, let last = lastDragPoint {
            let paneW = max(1, compare.mode == .sideBySide ? bounds.width * 0.5 : bounds.width)
            let paneH = max(1, bounds.height)
            let delta = CGPoint(x: (p.x - last.x) / paneW, y: (p.y - last.y) / paneH)
            lastDragPoint = p
            compare.applyPan(deltaNormalized: delta, slot: panSlot)
            needsLayout = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        if draggingDivider {
            draggingDivider = false
            updateHandleScale()
            NSCursor.arrow.set()
        }
        if panSlot != nil {
            panSlot = nil
            lastDragPoint = nil
            NSCursor.arrow.set()
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard let compare else { return }
        let p = convert(event.locationInWindow, from: nil)
        let slot: CompareSlot = p.x < bounds.midX ? .a : .b
        let raw = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.008 : event.scrollingDeltaY * 0.1
        let delta = min(4, max(-4, raw))
        compare.applyZoom(factor: exp(delta), slot: slot)
        needsLayout = true
    }

    override func magnify(with event: NSEvent) {
        guard let compare else { return }
        let p = convert(event.locationInWindow, from: nil)
        let slot: CompareSlot = p.x < bounds.midX ? .a : .b
        compare.applyZoom(factor: max(0.1, 1 + event.magnification), slot: slot)
        needsLayout = true
    }

    override func keyDown(with event: NSEvent) {
        guard let compare else { super.keyDown(with: event); return }
        if event.keyCode == 53 {
            NotificationCenter.default.post(name: .whiteseeExitCompare, object: window)
            return
        }
        if event.charactersIgnoringModifiers == " " && compare.hasAnyVideo {
            compare.togglePlay()
            return
        }
        if event.charactersIgnoringModifiers == "[" { compare.stepFrames(-1); return }
        if event.charactersIgnoringModifiers == "]" { compare.stepFrames(1); return }
        if event.charactersIgnoringModifiers?.lowercased() == "x" { compare.swap(); return }
        super.keyDown(with: event)
    }
}

extension Notification.Name {
    static let whiteseeExitCompare = Notification.Name("local.baicai.whitesee.exitCompare")
}

struct CompareWorkspaceView: View {
    @ObservedObject var model: ViewerModel
    @ObservedObject var compare: CompareModel
    @ObservedObject var settings = ViewerSettings.shared
    @State private var wasPlayingBeforeScrub = false

    private func formatTime(_ seconds: Double) -> String {
        let s = (seconds.isFinite ? max(0, seconds) : 0)
        let m = Int(s / 60)
        let rem = s.truncatingRemainder(dividingBy: 60)
        return String(format: "%02d:%05.2f", m, rem)
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
                .background(WindowDragArea())
                .whiteseeGlass(cornerRadius: 0, bordered: false, behindWindow: true)
            Divider().allowsHitTesting(false)

            ZStack {
                CompareCanvasHost(compare: compare)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                // Slot info pills overlaid on A / B corners
                VStack {
                    HStack(alignment: .top, spacing: 12) {
                        slotBadge(.a, state: compare.slotA)
                        Spacer(minLength: 16)
                        slotBadge(.b, state: compare.slotB)
                    }
                    .padding(12)
                    Spacer()
                }

                if let msg = compare.compatibilityNotice, !msg.isEmpty {
                    VStack {
                        Spacer()
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini)
                            Text(msg).font(.caption).lineLimit(1)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .whiteseeCapsuleGlass()
                        .padding(.bottom, 16)
                    }
                    .allowsHitTesting(false)
                }
            }
            .clipped()

            if compare.hasAnyVideo {
                Divider().allowsHitTesting(false)
                videoSyncBar
                    .whiteseeGlass(cornerRadius: 0, bordered: false, behindWindow: true)
            }

            if compare.showPickerStrip && !model.items.isEmpty {
                Divider().allowsHitTesting(false)
                ThumbnailStripView(
                    items: model.items,
                    selectedIndex: pickerSelectedIndex,
                    barHeight: 102,
                    wheelScrollEnabled: settings.thumbnailWheelScroll,
                    badgeProvider: { url in
                        if compare.slotA.url == url && compare.slotB.url == url { return "A/B" }
                        if compare.slotA.url == url { return "A" }
                        if compare.slotB.url == url { return "B" }
                        return nil
                    },
                    onSelect: { _, url in
                        compare.setSlot(compare.targetSlot, url: url)
                    },
                    onDraggingSliderChanged: { compare.draggingStripSlider = $0 }
                )
                .whiteseeGlass(cornerRadius: 0, bordered: false, behindWindow: true)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .whiteseeExitCompare)) { note in
            if let sender = note.object as? NSWindow, sender === model.window {
                model.exitCompare()
            }
        }
    }

    private var pickerSelectedIndex: Int {
        let targetURL = (compare.targetSlot == .a ? compare.slotA : compare.slotB).url
        return targetURL.flatMap { model.items.firstIndex(of: $0) } ?? -1
    }

    private var topBar: some View {
        HStack(spacing: 8) {
            Picker("对比方式", selection: Binding(
                get: { compare.mode },
                set: { compare.setMode($0, window: model.window) }
            )) {
                ForEach(CompareMode.allCases) { m in
                    Text(m.rawValue).tag(m)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 176)

            Rectangle().fill(.quaternary).frame(width: 1, height: 18).padding(.horizontal, 2)

            Toggle(isOn: $compare.syncZoomPan) {
                Text("同步缩放").font(.system(size: 11.5, weight: .medium))
            }
            .toggleStyle(.checkbox)
            .disabled(compare.mode == .overlaySlider)

            Button {
                compare.swap()
            } label: {
                Label("A↔B", systemImage: "arrow.left.arrow.right")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .whiteseeTooltip("互换左右 A/B 对象 (X)", placement: .below)

            Button {
                compare.adaptWindow(model.window, animated: true)
            } label: {
                Image(systemName: "aspectratio")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .whiteseeTooltip("按媒体比例自适应窗口", placement: .below)

            Spacer(minLength: 4)

            HStack(spacing: 4) {
                Text("选片目标:").font(.system(size: 11)).foregroundStyle(.secondary)
                Picker("目标", selection: $compare.targetSlot) {
                    Text("A").tag(CompareSlot.a)
                    Text("B").tag(CompareSlot.b)
                }
                .pickerStyle(.segmented)
                .frame(width: 68)
            }

            Menu {
                Button("适合窗口") { compare.resetView() }
                Button("放大 150%") { compare.setActualSize() }
                Divider()
                ForEach([1.0, 2.0, 4.0], id: \.self) { z in
                    Button("\(Int(z * 100))%") {
                        compare.zoomA = z; compare.zoomB = z
                    }
                }
            } label: {
                Text(compare.effectiveZoomLabel)
                    .font(.system(size: 11, design: .monospaced))
                    .frame(width: 44)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            ToolButton(
                symbol: "square.grid.2x2",
                help: "显示 / 隐藏底部选片缩略图",
                active: compare.showPickerStrip,
                tooltipPlacement: .below
            ) {
                compare.showPickerStrip.toggle()
            }

            Button("退出对比") {
                model.exitCompare()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .whiteseeTooltip("退出 A/B 对比 (Esc / B)", placement: .below)
        }
        .padding(.leading, 82)
        .padding(.trailing, 14)
        .frame(height: 54)
    }

    private func slotBadge(_ slot: CompareSlot, state: CompareMediaState) -> some View {
        let isTarget = compare.targetSlot == slot
        return HStack(spacing: 6) {
            Button {
                compare.targetSlot = slot
            } label: {
                Text(slot.rawValue)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(isTarget ? Color.white : Color.primary)
                    .frame(width: 22, height: 22)
                    .background(isTarget ? Color.accentColor : Color.primary.opacity(0.14), in: Circle())
            }
            .buttonStyle(.plain)
            .whiteseeTooltip("将 \(slot.rawValue) 设为底部缩略图替换目标", placement: .below)

            VStack(alignment: .leading, spacing: 1) {
                Text(state.fileName)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 190, alignment: .leading)
                if state.loading {
                    Text("载入中…").font(.system(size: 9.5)).foregroundStyle(.secondary)
                } else if let err = state.error {
                    Text(err).font(.system(size: 9.5)).foregroundStyle(.red).lineLimit(1)
                } else if !state.metaLabel.isEmpty {
                    Text(state.metaLabel).font(.system(size: 9.5, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
                }
            }

            if !model.items.isEmpty {
                Button { compare.step(slot, delta: -1, items: model.items) } label: {
                    Image(systemName: "chevron.left").font(.system(size: 10, weight: .semibold))
                }.buttonStyle(.plain)
                Button { compare.step(slot, delta: 1, items: model.items) } label: {
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                }.buttonStyle(.plain)
            }

            if state.liveVideoURL != nil {
                Button {
                    compare.toggleLive(for: slot)
                } label: {
                    Text("LIVE")
                        .font(.system(size: 9, weight: .bold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .foregroundStyle(state.liveActive ? .black : .orange)
                        .background(state.liveActive ? Color.orange : Color.orange.opacity(0.2), in: Capsule())
                }.buttonStyle(.plain)
            }

            Button {
                compare.chooseFile(for: slot, window: model.window)
            } label: {
                Image(systemName: "folder").font(.system(size: 10.5))
            }
            .buttonStyle(.plain)
            .whiteseeTooltip("选择外部文件作为 \(slot.rawValue)", placement: .below)

            Button {
                compare.trashSlot(slot, using: model)
            } label: {
                Image(systemName: "trash").font(.system(size: 10.5)).foregroundStyle(.red.opacity(0.85))
            }
            .buttonStyle(.plain)
            .disabled(state.url == nil)
            .whiteseeTooltip("将 \(slot.rawValue) 移到废纸篓", placement: .below)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .whiteseeGlass(cornerRadius: 12, bordered: true)
    }

    private var videoSyncBar: some View {
        HStack(spacing: 8) {
            Button { compare.stepSeconds(-1) } label: { Text("-1s").font(.system(size: 10.5, design: .monospaced)) }
                .buttonStyle(.bordered).controlSize(.mini)
            Button { compare.stepFrames(-1) } label: { Text("-1帧").font(.system(size: 10.5, design: .monospaced)) }
                .buttonStyle(.bordered).controlSize(.mini)
            Button { compare.togglePlay() } label: {
                Image(systemName: compare.isPlaying ? "pause.fill" : "play.fill")
                    .frame(width: 22, height: 18)
            }
            .buttonStyle(.borderedProminent).controlSize(.small)
            Button { compare.stepFrames(1) } label: { Text("+1帧").font(.system(size: 10.5, design: .monospaced)) }
                .buttonStyle(.bordered).controlSize(.mini)
            Button { compare.stepSeconds(1) } label: { Text("+1s").font(.system(size: 10.5, design: .monospaced)) }
                .buttonStyle(.bordered).controlSize(.mini)

            Slider(
                value: Binding(
                    get: { compare.duration > 0 ? min(compare.duration, max(0, compare.currentTime)) : 0 },
                    set: { compare.seek(to: $0, resumePlaying: compare.isPlaying) }
                ),
                in: 0...max(0.1, compare.duration),
                onEditingChanged: { editing in
                    if editing {
                        wasPlayingBeforeScrub = compare.isPlaying
                        compare.beginScrubbing()
                    } else {
                        compare.finishScrubbing(at: compare.currentTime, resumePlaying: wasPlayingBeforeScrub)
                        wasPlayingBeforeScrub = false
                    }
                }
            )
            .frame(minWidth: 160, maxWidth: .infinity)

            Text("\(formatTime(compare.currentTime)) / \(formatTime(compare.duration)) · 帧 \(compare.currentFrame)/\(compare.totalFrames)")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
                .fixedSize()

            Menu {
                ForEach([Float(0.5), 1.0, 1.5, 2.0], id: \.self) { r in
                    Button("\(String(format: "%g", r))x") { compare.setRate(r) }
                }
            } label: {
                Text("\(String(format: "%g", compare.rate))x")
                    .font(.system(size: 10.5, design: .monospaced))
                    .frame(width: 34)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            Picker("音轨", selection: Binding(
                get: { compare.audioSource },
                set: { compare.setAudioSource($0) }
            )) {
                ForEach(CompareAudioSource.allCases) { s in
                    Text(s.rawValue).tag(s)
                }
            }
            .frame(width: 106)
        }
        .padding(.horizontal, 14)
        .frame(height: 52)
    }
}
