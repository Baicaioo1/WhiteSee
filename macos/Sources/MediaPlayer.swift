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
                    if b0 >= 0 && b0 + 4 <= data.count {
                        let boxSize = (UInt32(data[b0]) << 24)
                            | (UInt32(data[b0 + 1]) << 16)
                            | (UInt32(data[b0 + 2]) << 8)
                            | UInt32(data[b0 + 3])
                        if boxSize >= 8 && boxSize <= 64 {
                            mp4Start = b0
                            break
                        }
                    }
                }
            }
        }

        if let start = mp4Start, start >= 0, data.count - start > 4096 {
            let slice = data.subdata(in: start..<data.count)
            try? slice.write(to: cached, options: .atomic)
            return cached
        }
        return nil
    }
}

struct VideoMetadataInfo: Sendable {
    var duration: Double = 0
    var fps: Double = 30
    var isVariableFrameRate = false
    var width = 0
    var height = 0
    var rotationDegrees = 0
    var container = ""
    var videoCodec = ""
    var videoFourCC = ""
    var videoBitrateBps: Double = 0
    var totalBitrateBps: Double = 0
    var fileSizeBytes: Int64 = 0
    var colorPrimaries = ""
    var transferFunction = ""
    var ycbcrMatrix = ""
    var hdrLabel = ""
    var bitDepth: Int?
    var hasAudio = false
    var audioCodec = ""
    var audioChannels = 0
    var audioChannelLabel = ""
    var audioSampleRateHz: Double = 0
    var audioBitrateBps: Double = 0
    var deviceMake = ""
    var deviceModel = ""
    var software = ""
    var captureDate = ""
    var gpsCoordinate = ""

    var totalFrames: Int {
        guard duration > 0, fps > 0 else { return 0 }
        return max(1, Int((duration * fps).rounded()))
    }

    var shortSummary: String {
        var parts: [String] = []
        if width > 0 && height > 0 { parts.append("\(width) × \(height)") }
        if !videoCodec.isEmpty {
            let short = videoCodec.components(separatedBy: " ").first ?? videoCodec
            parts.append(short)
        }
        if fps > 0 { parts.append(Self.fpsLabel(fps)) }
        if !hdrLabel.isEmpty && hdrLabel != "SDR" { parts.append(hdrLabel) }
        return parts.joined(separator: " · ")
    }

    func detailSections(for url: URL) -> ([DetailSection], [(String, String)]) {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .creationDateKey, .contentModificationDateKey])
        let formatter = DateFormatter(); formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let bytes = Int64(values?.fileSize ?? Int(fileSizeBytes))

        var basicRows: [(String, String)] = [
            ("文件", url.lastPathComponent),
            ("位置", url.deletingLastPathComponent().path),
            ("容器格式", container.isEmpty ? Self.containerLabel(for: url) : container),
            ("大小", ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
        ]
        if let date = values?.creationDate { basicRows.append(("创建时间", formatter.string(from: date))) }
        if let date = values?.contentModificationDate { basicRows.append(("修改时间", formatter.string(from: date))) }

        var videoRows: [(String, String)] = []
        if width > 0 && height > 0 {
            videoRows.append(("分辨率", "\(width) × \(height)\(Self.resolutionTag(width: width, height: height))"))
            let aspect = Self.aspectRatioLabel(width: width, height: height)
            if !aspect.isEmpty { videoRows.append(("画幅比例", aspect)) }
        }
        if !videoCodec.isEmpty {
            let suffix = (!videoFourCC.isEmpty && !videoCodec.contains(videoFourCC)) ? " [\(videoFourCC)]" : ""
            videoRows.append(("视频编码", "\(videoCodec)\(suffix)"))
        }
        if duration > 0 {
            videoRows.append(("时长", Self.durationLabel(duration)))
        }
        if fps > 0 {
            let vfr = isVariableFrameRate ? "（动态帧率）" : ""
            videoRows.append(("帧率", "\(Self.fpsLabel(fps))\(vfr)"))
        }
        if totalFrames > 0 {
            videoRows.append(("估算总帧数", "\(totalFrames) 帧"))
        }
        if videoBitrateBps > 0 {
            videoRows.append(("视频码率", Self.bitrateLabel(videoBitrateBps)))
        }
        if totalBitrateBps > 0 {
            videoRows.append(("总码率", Self.bitrateLabel(totalBitrateBps)))
        }
        videoRows.append(("画面方向", rotationDegrees == 0 ? "正常 (0°)" : "顺时针旋转 \(rotationDegrees)°"))

        var colorRows: [(String, String)] = []
        if !hdrLabel.isEmpty { colorRows.append(("动态范围", hdrLabel)) }
        if !colorPrimaries.isEmpty { colorRows.append(("色域 / 原色", colorPrimaries)) }
        if !transferFunction.isEmpty { colorRows.append(("传输特性", transferFunction)) }
        if !ycbcrMatrix.isEmpty { colorRows.append(("色彩矩阵", ycbcrMatrix)) }
        if let bitDepth, bitDepth > 0 { colorRows.append(("色彩位深", "\(bitDepth) bit")) }

        var audioRows: [(String, String)] = []
        if hasAudio {
            if !audioCodec.isEmpty { audioRows.append(("音频编码", audioCodec)) }
            if !audioChannelLabel.isEmpty { audioRows.append(("声道布局", audioChannelLabel)) }
            if audioSampleRateHz > 0 {
                let khz = audioSampleRateHz / 1000.0
                let rateText = khz.truncatingRemainder(dividingBy: 1) == 0
                    ? String(format: "%.0f kHz", khz)
                    : String(format: "%.1f kHz", khz)
                audioRows.append(("采样率", rateText))
            }
            if audioBitrateBps > 0 { audioRows.append(("音频码率", Self.bitrateLabel(audioBitrateBps))) }
        } else {
            audioRows.append(("音频轨道", "无音轨"))
        }

        var metaRows: [(String, String)] = []
        let device = [deviceMake, deviceModel].filter { !$0.isEmpty }.joined(separator: " ")
        if !device.isEmpty { metaRows.append(("拍摄设备", device)) }
        if !software.isEmpty { metaRows.append(("拍摄软件", software)) }
        if !captureDate.isEmpty { metaRows.append(("拍摄时间", captureDate)) }
        if !gpsCoordinate.isEmpty { metaRows.append(("GPS", gpsCoordinate)) }

        var sections: [DetailSection] = [
            DetailSection(title: "基本信息", rows: basicRows)
        ]
        if !videoRows.isEmpty { sections.append(DetailSection(title: "视频流", rows: videoRows)) }
        if !colorRows.isEmpty { sections.append(DetailSection(title: "色彩与 HDR", rows: colorRows)) }
        if !audioRows.isEmpty { sections.append(DetailSection(title: "音频流", rows: audioRows)) }
        if !metaRows.isEmpty { sections.append(DetailSection(title: "拍摄与位置", rows: metaRows)) }

        let flat = sections.flatMap(\.rows)
        return (sections, flat)
    }

    func liveCompanionSection(for url: URL) -> DetailSection {
        var rows: [(String, String)] = [("伴随视频", url.lastPathComponent)]
        if width > 0 && height > 0 { rows.append(("视频分辨率", "\(width) × \(height)")) }
        if !videoCodec.isEmpty { rows.append(("视频编码", videoCodec)) }
        if duration > 0 { rows.append(("动态时长", Self.durationLabel(duration))) }
        if fps > 0 { rows.append(("视频帧率", Self.fpsLabel(fps))) }
        if videoBitrateBps > 0 { rows.append(("视频码率", Self.bitrateLabel(videoBitrateBps))) }
        if hasAudio {
            let audioDesc = [audioCodec, audioChannelLabel].filter { !$0.isEmpty }.joined(separator: " · ")
            if !audioDesc.isEmpty { rows.append(("伴随音频", audioDesc)) }
        }
        return DetailSection(title: "实况视频轨", rows: rows)
    }

    static func containerLabel(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "mp4": return "MP4 (MPEG-4)"
        case "mov": return "MOV (QuickTime)"
        case "m4v": return "M4V (MPEG-4 Video)"
        case "avi": return "AVI (Audio Video Interleave)"
        default: return url.pathExtension.uppercased()
        }
    }

    static func resolutionTag(width: Int, height: Int) -> String {
        let longEdge = max(width, height)
        let shortEdge = min(width, height)
        if longEdge >= 7680 || shortEdge >= 4320 { return " · 8K UHD" }
        if longEdge >= 3840 || shortEdge >= 2160 { return " · 4K UHD" }
        if longEdge >= 2560 || shortEdge >= 1440 { return " · 2K QHD" }
        if longEdge >= 1920 || shortEdge >= 1080 { return " · 1080p Full HD" }
        if longEdge >= 1280 || shortEdge >= 720 { return " · 720p HD" }
        return ""
    }

    static func aspectRatioLabel(width: Int, height: Int) -> String {
        guard width > 0, height > 0 else { return "" }
        func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }
        let d = gcd(width, height)
        let rw = width / d, rh = height / d
        if rw <= 21 && rh <= 21 { return "\(rw):\(rh)" }
        let ratio = Double(width) / Double(height)
        if abs(ratio - 16.0 / 9.0) < 0.02 { return "16:9" }
        if abs(ratio - 9.0 / 16.0) < 0.02 { return "9:16" }
        if abs(ratio - 4.0 / 3.0) < 0.02 { return "4:3" }
        if abs(ratio - 3.0 / 4.0) < 0.02 { return "3:4" }
        if abs(ratio - 3.0 / 2.0) < 0.02 { return "3:2" }
        if abs(ratio - 2.39) < 0.05 { return "2.39:1" }
        return String(format: "%.2f:1", ratio)
    }

    static func fpsLabel(_ fps: Double) -> String {
        guard fps.isFinite, fps > 0 else { return "—" }
        let rounded = fps.rounded()
        if abs(fps - rounded) < 0.05 { return "\(Int(rounded)) fps" }
        return String(format: "%.2f fps", fps)
    }

    static func bitrateLabel(_ bps: Double) -> String {
        guard bps.isFinite, bps > 0 else { return "—" }
        if bps >= 1_000_000 { return String(format: "%.2f Mbps", bps / 1_000_000) }
        return String(format: "%.0f kbps", bps / 1_000)
    }

    static func durationLabel(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00.00" }
        let totalSec = Int(seconds)
        let h = totalSec / 3600
        let m = (totalSec % 3600) / 60
        let rem = seconds - Double(h * 3600 + m * 60)
        if h > 0 { return String(format: "%d:%02d:%05.2f", h, m, rem) }
        return String(format: "%02d:%05.2f（%.2f 秒）", m, rem, seconds)
    }

    static func fourCCString(_ code: FourCharCode) -> String {
        let bytes: [UInt8] = [
            UInt8((code >> 24) & 0xFF),
            UInt8((code >> 16) & 0xFF),
            UInt8((code >> 8) & 0xFF),
            UInt8(code & 0xFF)
        ]
        return String(bytes: bytes, encoding: .ascii)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    static func videoCodecLabel(for fourCC: String) -> String {
        switch fourCC.lowercased() {
        case "avc1", "avc3": return "H.264 (AVC)"
        case "hvc1", "hev1": return "H.265 (HEVC)"
        case "dvh1", "dvhe": return "Dolby Vision (HEVC)"
        case "av01": return "AV1"
        case "vp09", "vp90": return "VP9"
        case "ap4h": return "Apple ProRes 4444"
        case "ap4x": return "Apple ProRes 4444 XQ"
        case "apch": return "Apple ProRes 422 HQ"
        case "apcn": return "Apple ProRes 422"
        case "apcs": return "Apple ProRes 422 LT"
        case "apco": return "Apple ProRes 422 Proxy"
        case "mp4v": return "MPEG-4 Visual"
        case "jpeg", "mjpa", "mjpb": return "Motion JPEG"
        default: return fourCC.isEmpty ? "未知编码" : fourCC.uppercased()
        }
    }

    static func audioCodecLabel(for formatID: AudioFormatID) -> String {
        switch formatID {
        case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2: return "AAC"
        case kAudioFormatAppleLossless: return "ALAC (Apple 无损)"
        case kAudioFormatLinearPCM: return "Linear PCM"
        case kAudioFormatOpus: return "Opus"
        case kAudioFormatFLAC: return "FLAC (无损)"
        case kAudioFormatMPEGLayer3: return "MP3"
        case kAudioFormatAC3: return "AC-3 (Dolby Digital)"
        case kAudioFormatEnhancedAC3: return "E-AC-3 (Dolby Digital Plus)"
        default:
            let code = fourCCString(formatID)
            return code.isEmpty ? "未知音频" : code.uppercased()
        }
    }

    static func channelLabel(for count: Int) -> String {
        switch count {
        case 1: return "单声道 (1.0)"
        case 2: return "立体声 (2.0)"
        case 6: return "5.1 环绕声 (6 声道)"
        case 8: return "7.1 环绕声 (8 声道)"
        case let n where n > 0: return "\(n) 声道"
        default: return ""
        }
    }

    static func parseISO6709(_ raw: String) -> String? {
        let pattern = #"^([+-]\d+(?:\.\d+)?)([+-]\d+(?:\.\d+)?)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: raw, range: NSRange(location: 0, length: raw.utf16.count)),
              let latRange = Range(match.range(at: 1), in: raw),
              let lonRange = Range(match.range(at: 2), in: raw),
              let lat = Double(raw[latRange]),
              let lon = Double(raw[lonRange]) else { return nil }
        return String(format: "%.6f, %.6f", lat, lon)
    }
}

/// Dedicated preview frame decoder isolated from filmstrip generation so scrubbing never stalls behind background strip decodes.
private actor LivePreviewGenerator {
    private var currentURL: URL?
    private var generator: AVAssetImageGenerator?

    private func ensureGenerator(for url: URL) -> AVAssetImageGenerator {
        if currentURL == url, let generator { return generator }
        generator?.cancelAllCGImageGeneration()
        let asset = AVURLAsset(url: url)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 320, height: 200)
        currentURL = url
        generator = gen
        return gen
    }

    func reset() {
        generator?.cancelAllCGImageGeneration()
        generator = nil
        currentURL = nil
    }

    func frame(url: URL, at seconds: Double, duration: Double, exact: Bool) async -> CGImage? {
        guard seconds.isFinite else { return nil }
        let gen = ensureGenerator(for: url)
        // Always use strictly bounded tolerance (NEVER .positiveInfinity on both sides, which lets AVFoundation return frame 0 for all times!).
        let tolSec: Double
        if exact {
            tolSec = duration > 120 ? 0.20 : 0.04
        } else {
            tolSec = min(1.5, max(0.08, duration * 0.008))
        }
        let tol = CMTime(seconds: tolSec, preferredTimescale: 600)
        gen.requestedTimeToleranceBefore = tol
        gen.requestedTimeToleranceAfter = tol
        let safeSec = max(0, duration > 0.1 ? min(duration - 0.05, seconds) : seconds)
        let t = CMTime(seconds: safeSec, preferredTimescale: 600)
        if let (cg, _) = try? await gen.image(at: t) { return cg }
        // One bounded wider retry if the nearest GOP is sparse.
        let retryTol = CMTime(seconds: min(4.0, max(0.5, duration * 0.03)), preferredTimescale: 600)
        gen.requestedTimeToleranceBefore = retryTol
        gen.requestedTimeToleranceAfter = retryTol
        if let (cg, _) = try? await gen.image(at: t) { return cg }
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
    @Published var metadata: VideoMetadataInfo?
    @Published var filmstrip: [NSImage?] = []
    @Published var scrubPreview: NSImage?

    var onMetadataReady: ((URL, VideoMetadataInfo) -> Void)?

    let player = AVPlayer()
    nonisolated(unsafe) private var timeObserver: Any?
    nonisolated(unsafe) private var endObserver: NSObjectProtocol?
    private var loadGeneration = UUID()
    private var metadataTask: Task<Void, Never>?
    private var filmstripTask: Task<Void, Never>?
    private var previewLoopTask: Task<Void, Never>?
    private var refinePreviewTask: Task<Void, Never>?
    private var pendingPreviewTarget: (url: URL, seconds: Double, exact: Bool)?
    private var previewCache: [Int: NSImage] = [:]
    private var previewCacheOrder: [Int] = []
    private var isScrubbing = false
    private var isSeekInProgress = false
    private var chaseSeekTime: CMTime?
    private var chaseSeekExact = false
    private var seekWatchdogTask: Task<Void, Never>?
    private let previewGenerator = LivePreviewGenerator()

    var currentFrame: Int {
        guard duration > 0, fps > 0 else { return 1 }
        return min(totalFrames, max(1, Int((currentTime * fps).rounded()) + 1))
    }

    var totalFrames: Int {
        guard duration > 0, fps > 0 else { return 1 }
        return max(1, Int((duration * fps).rounded()))
    }

    private var maxSeekableSecond: Double {
        var upper = duration > 0 ? duration : 0
        if let ranges = player.currentItem?.seekableTimeRanges, let last = ranges.last?.timeRangeValue {
            let end = CMTimeGetSeconds(CMTimeRangeGetEnd(last))
            if end.isFinite && end > 0.1 {
                upper = upper > 0 ? min(upper, end) : end
            }
        }
        guard upper > 0 else { return 0 }
        let frameMargin = 1.0 / max(24, fps)
        return max(0, upper - max(0.05, frameMargin))
    }

    init() {
        player.actionAtItemEnd = .none
        player.automaticallyWaitsToMinimizeStalling = true
        let interval = CMTime(value: 1, timescale: 30)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            let sec = CMTimeGetSeconds(time)
            Task { @MainActor [weak self] in
                guard let self, sec.isFinite else { return }
                if !self.isScrubbing && !self.isSeekInProgress {
                    self.currentTime = max(0, sec)
                }
                self.isPlaying = self.player.rate > 0.01
            }
        }
    }

    deinit {
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let timeObserver {
            let p = player
            if Thread.isMainThread {
                p.removeTimeObserver(timeObserver)
            } else {
                DispatchQueue.main.async {
                    p.removeTimeObserver(timeObserver)
                }
            }
        }
    }

    func teardown() {
        stop()
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
    }

    func load(url: URL, autoplay: Bool) {
        let token = UUID()
        loadGeneration = token
        metadataTask?.cancel(); metadataTask = nil
        filmstripTask?.cancel(); filmstripTask = nil
        previewLoopTask?.cancel(); previewLoopTask = nil
        refinePreviewTask?.cancel(); refinePreviewTask = nil
        seekWatchdogTask?.cancel(); seekWatchdogTask = nil
        pendingPreviewTarget = nil
        previewCache.removeAll()
        previewCacheOrder.removeAll()
        isScrubbing = false
        isSeekInProgress = false
        chaseSeekTime = nil
        chaseSeekExact = false
        player.pause()
        activeVideoURL = url
        currentTime = 0
        duration = 0
        fps = 30
        metadata = nil
        filmstrip = []
        scrubPreview = nil
        isLoaded = true
        isPlaying = autoplay
        player.isMuted = isMuted

        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self, weak item] _ in
            Task { @MainActor [weak self, weak item] in
                guard let self, let item, self.player.currentItem === item, !self.isScrubbing else { return }
                await self.player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
                if self.isPlaying {
                    self.player.rate = self.rate
                }
            }
        }
        player.replaceCurrentItem(with: item)
        if autoplay {
            player.rate = rate
        }

        let gen = previewGenerator
        metadataTask = Task { [weak self] in
            await gen.reset()
            let meta = await Self.probeMetadata(url: url)
            guard !Task.isCancelled, let self, self.loadGeneration == token else { return }
            self.duration = max(0, meta.duration)
            self.fps = max(1, meta.fps)
            self.metadata = meta
            self.onMetadataReady?(url, meta)

            guard meta.duration > 0.05 else { return }
            self.startProgressiveFilmstrip(url: url, duration: meta.duration, token: token)
        }
    }

    private func startProgressiveFilmstrip(url: URL, duration: Double, token: UUID) {
        let count = 12
        filmstrip = Array(repeating: nil, count: count)
        filmstripTask?.cancel()
        filmstripTask = Task.detached(priority: .utility) { [weak self] in
            let asset = AVURLAsset(url: url)
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 140, height: 84)
            // Keep per-slot tolerance strictly smaller than half a slot interval so every thumbnail is unique across the full duration.
            let step = duration / Double(count)
            let tolSec = min(2.0, max(0.08, step * 0.30))
            let tol = CMTime(seconds: tolSec, preferredTimescale: 600)
            gen.requestedTimeToleranceBefore = tol
            gen.requestedTimeToleranceAfter = tol

            let safeEnd = max(0.05, duration - 0.1)
            let times: [CMTime] = (0..<count).map { idx in
                let frac = (Double(idx) + 0.5) / Double(count)
                return CMTime(seconds: max(0, min(safeEnd, frac * duration)), preferredTimescale: 600)
            }
            var fallbackIndex = 0
            for await result in gen.images(for: times) {
                if Task.isCancelled { return }
                switch result {
                case .success(requestedTime: let reqTime, image: let cg, actualTime: _):
                    let slot = times.firstIndex(where: { CMTimeCompare($0, reqTime) == 0 }) ?? fallbackIndex
                    fallbackIndex += 1
                    guard slot < count else { continue }
                    await MainActor.run { [weak self] in
                        guard let self, self.loadGeneration == token, slot < self.filmstrip.count else { return }
                        self.filmstrip[slot] = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                    }
                case .failure:
                    fallbackIndex += 1
                }
            }
        }
    }

    func stop() {
        loadGeneration = UUID()
        metadataTask?.cancel(); metadataTask = nil
        filmstripTask?.cancel(); filmstripTask = nil
        previewLoopTask?.cancel(); previewLoopTask = nil
        refinePreviewTask?.cancel(); refinePreviewTask = nil
        seekWatchdogTask?.cancel(); seekWatchdogTask = nil
        pendingPreviewTarget = nil
        previewCache.removeAll()
        previewCacheOrder.removeAll()
        isScrubbing = false
        isSeekInProgress = false
        chaseSeekTime = nil
        chaseSeekExact = false
        player.pause()
        player.replaceCurrentItem(with: nil)
        activeVideoURL = nil
        metadata = nil
        filmstrip = []
        scrubPreview = nil
        isLoaded = false
        isPlaying = false
        currentTime = 0
        duration = 0
        fps = 30
        let gen = previewGenerator
        Task { await gen.reset() }
    }

    func togglePlay() {
        guard isLoaded else { return }
        if player.rate > 0.01 {
            pause()
        } else {
            player.rate = rate
            isPlaying = true
        }
    }

    func pause() {
        player.pause()
        isPlaying = false
    }

    func setRate(_ newRate: Float) {
        guard newRate.isFinite, newRate > 0 else { return }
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
        guard isLoaded, seconds.isFinite else { return }
        let upper = duration > 0 ? maxSeekableSecond : max(0, seconds)
        let clamped = max(0, min(upper, seconds))
        currentTime = clamped
        chaseSeekTime = CMTime(seconds: clamped, preferredTimescale: 600)
        chaseSeekExact = true
        if !isSeekInProgress {
            runChaseSeek()
        }
    }

    func beginScrubbing() {
        isScrubbing = true
    }

    func seekScrubbing(to seconds: Double) {
        guard isLoaded, seconds.isFinite else { return }
        isScrubbing = true
        let upper = duration > 0 ? maxSeekableSecond : max(0, seconds)
        let clamped = max(0, min(upper, seconds))
        currentTime = clamped
        chaseSeekTime = CMTime(seconds: clamped, preferredTimescale: 600)
        chaseSeekExact = false
        if !isSeekInProgress {
            runChaseSeek()
        }
        requestScrubPreview(at: clamped, exact: false)
    }

    private func armSeekWatchdog(token: UUID) {
        seekWatchdogTask?.cancel()
        seekWatchdogTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(1200)) } catch { return }
            guard let self, self.loadGeneration == token else { return }
            self.isSeekInProgress = false
        }
    }

    private func runChaseSeek() {
        guard let target = chaseSeekTime else {
            seekWatchdogTask?.cancel(); seekWatchdogTask = nil
            isSeekInProgress = false
            return
        }
        let exact = chaseSeekExact
        chaseSeekTime = nil
        isSeekInProgress = true
        let token = loadGeneration
        armSeekWatchdog(token: token)

        // Strictly bounded tolerance: fast keyframe jump without ever allowing AVFoundation to stay at t=0.
        let tolSec: Double = exact
            ? (duration > 120 ? 0.25 : 0.0)
            : min(0.8, max(0.05, duration * 0.004))
        let tol = tolSec == 0 ? CMTime.zero : CMTime(seconds: tolSec, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: tol, toleranceAfter: tol) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.loadGeneration == token else { return }
                if self.chaseSeekTime != nil {
                    self.runChaseSeek()
                } else {
                    self.seekWatchdogTask?.cancel(); self.seekWatchdogTask = nil
                    self.isSeekInProgress = false
                }
            }
        }
    }

    func finishScrubbing(at seconds: Double, resumePlaying: Bool) {
        isScrubbing = false
        clearScrubPreview()
        let upper = duration > 0 ? maxSeekableSecond : max(0, seconds)
        let clamped = max(0, min(upper, seconds))
        currentTime = clamped
        let cm = CMTime(seconds: clamped, preferredTimescale: 600)
        let token = loadGeneration
        chaseSeekTime = nil
        isSeekInProgress = true
        armSeekWatchdog(token: token)
        let tol = duration > 120 ? CMTime(seconds: 0.25, preferredTimescale: 600) : CMTime.zero
        player.seek(to: cm, toleranceBefore: tol, toleranceAfter: tol) { [weak self] finished in
            Task { @MainActor [weak self] in
                guard let self, self.loadGeneration == token else { return }
                if !finished && !self.isScrubbing {
                    let relaxed = CMTime(seconds: 1.5, preferredTimescale: 600)
                    self.player.seek(to: cm, toleranceBefore: relaxed, toleranceAfter: relaxed) { [weak self] _ in
                        Task { @MainActor [weak self] in
                            guard let self, self.loadGeneration == token else { return }
                            self.seekWatchdogTask?.cancel(); self.seekWatchdogTask = nil
                            self.isSeekInProgress = false
                            if resumePlaying && self.isLoaded {
                                self.player.rate = self.rate
                                self.isPlaying = true
                            }
                        }
                    }
                    return
                }
                self.seekWatchdogTask?.cancel(); self.seekWatchdogTask = nil
                self.isSeekInProgress = false
                if resumePlaying && self.isLoaded {
                    self.player.rate = self.rate
                    self.isPlaying = true
                }
            }
        }
    }

    private func previewBucket(for seconds: Double) -> Int {
        guard duration > 0 else { return 0 }
        let frac = max(0, min(1, seconds / duration))
        return Int((frac * 140.0).rounded())
    }

    func requestScrubPreview(at seconds: Double, exact: Bool = false) {
        guard let url = activeVideoURL, seconds.isFinite else { return }
        let upper = duration > 0 ? maxSeekableSecond : max(0, seconds)
        let clamped = max(0, min(upper, seconds))
        let bucket = previewBucket(for: clamped)
        if !exact, let cached = previewCache[bucket] {
            scrubPreview = cached
            return
        }

        // Latest-target chase loop: never cancels an active decode on 60Hz mouse movement,
        // so long-video scrub previews stay responsive and never freeze.
        pendingPreviewTarget = (url, clamped, exact)
        if previewLoopTask == nil {
            let token = loadGeneration
            let gen = previewGenerator
            previewLoopTask = Task { [weak self] in
                while let self, !Task.isCancelled, self.loadGeneration == token {
                    guard let next = self.pendingPreviewTarget else { break }
                    self.pendingPreviewTarget = nil
                    let dur = self.duration
                    let cg = await gen.frame(url: next.url, at: next.seconds, duration: dur, exact: next.exact)
                    guard !Task.isCancelled, self.loadGeneration == token else { break }
                    if let cg {
                        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                        let b = self.previewBucket(for: next.seconds)
                        if self.previewCache[b] == nil {
                            self.previewCacheOrder.append(b)
                            if self.previewCacheOrder.count > 72 {
                                let evicted = self.previewCacheOrder.removeFirst()
                                self.previewCache.removeValue(forKey: evicted)
                            }
                        }
                        self.previewCache[b] = img
                        self.scrubPreview = img
                    }
                }
                self?.previewLoopTask = nil
            }
        }

        // Refine frame accuracy if pointer pauses briefly during drag on short/medium videos.
        refinePreviewTask?.cancel()
        if !exact && duration > 0 && duration <= 120 {
            let token = loadGeneration
            refinePreviewTask = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
                guard let self, self.loadGeneration == token, self.activeVideoURL == url else { return }
                self.pendingPreviewTarget = (url, clamped, true)
                if self.previewLoopTask == nil {
                    self.requestScrubPreview(at: clamped, exact: true)
                }
            }
        }
    }

    func clearScrubPreview() {
        pendingPreviewTarget = nil
        refinePreviewTask?.cancel(); refinePreviewTask = nil
        previewLoopTask?.cancel(); previewLoopTask = nil
        scrubPreview = nil
    }

    func filmstripFallback(at seconds: Double) -> NSImage? {
        guard !filmstrip.isEmpty, duration > 0, seconds.isFinite else { return filmstrip.compactMap { $0 }.first }
        let frac = max(0, min(1, seconds / duration))
        let target = min(filmstrip.count - 1, max(0, Int((frac * Double(filmstrip.count)).rounded(.down))))
        if let direct = filmstrip[target] { return direct }
        for offset in 1..<filmstrip.count {
            if target - offset >= 0, let img = filmstrip[target - offset] { return img }
            if target + offset < filmstrip.count, let img = filmstrip[target + offset] { return img }
        }
        return nil
    }

    func stepFrames(_ count: Int) {
        guard isLoaded, count != 0 else { return }
        pause()
        if let item = player.currentItem, item.status == .readyToPlay, player.rate == 0 {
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
        guard delta.isFinite else { return }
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

    nonisolated static func probeMetadata(url: URL) async -> VideoMetadataInfo {
        var info = VideoMetadataInfo()
        info.container = VideoMetadataInfo.containerLabel(for: url)
        if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) {
            info.fileSizeBytes = Int64(size)
        }

        let asset = AVURLAsset(url: url)
        if let dur = try? await asset.load(.duration) {
            let s = CMTimeGetSeconds(dur)
            if s.isFinite && s > 0 { info.duration = s }
        }
        if info.duration > 0 && info.fileSizeBytes > 0 {
            info.totalBitrateBps = Double(info.fileSizeBytes) * 8.0 / info.duration
        }

        if let videoTrack = (try? await asset.loadTracks(withMediaType: .video))?.first {
            if let timeRange = try? await videoTrack.load(.timeRange) {
                let vidEnd = CMTimeGetSeconds(CMTimeRangeGetEnd(timeRange))
                if vidEnd.isFinite && vidEnd > 0.5 {
                    if info.duration <= 0 || info.duration > vidEnd + 1.5 {
                        info.duration = vidEnd
                        if info.fileSizeBytes > 0 {
                            info.totalBitrateBps = Double(info.fileSizeBytes) * 8.0 / info.duration
                        }
                    }
                }
            }
            if let r = try? await videoTrack.load(.nominalFrameRate), r.isFinite, r > 0 {
                info.fps = Double(r)
            }
            if let minDur = try? await videoTrack.load(.minFrameDuration) {
                let minSec = CMTimeGetSeconds(minDur)
                if minSec.isFinite && minSec > 0 && info.fps > 0 {
                    let maxFps = 1.0 / minSec
                    if abs(maxFps - info.fps) / max(1, info.fps) > 0.15 {
                        info.isVariableFrameRate = true
                    }
                }
            }
            if let natural = try? await videoTrack.load(.naturalSize),
               let transform = try? await videoTrack.load(.preferredTransform) {
                let rect = CGRect(origin: .zero, size: natural).applying(transform)
                info.width = Int(abs(rect.width).rounded())
                info.height = Int(abs(rect.height).rounded())
                let angle = atan2(transform.b, transform.a) * 180.0 / .pi
                info.rotationDegrees = (Int(angle.rounded()) % 360 + 360) % 360
            }
            if let rate = try? await videoTrack.load(.estimatedDataRate), rate.isFinite, rate > 0 {
                info.videoBitrateBps = Double(rate)
            }
            if let descs = try? await videoTrack.load(.formatDescriptions), let desc = descs.first {
                let fourCC = VideoMetadataInfo.fourCCString(CMFormatDescriptionGetMediaSubType(desc))
                info.videoFourCC = fourCC
                info.videoCodec = VideoMetadataInfo.videoCodecLabel(for: fourCC)

                if let ext = CMFormatDescriptionGetExtensions(desc) as? [String: Any] {
                    if let rawPrim = ext[kCMFormatDescriptionExtension_ColorPrimaries as String] as? String {
                        if rawPrim.localizedCaseInsensitiveContains("2020") { info.colorPrimaries = "Rec. 2020 (广色域)" }
                        else if rawPrim.localizedCaseInsensitiveContains("P3") { info.colorPrimaries = "Display P3" }
                        else if rawPrim.localizedCaseInsensitiveContains("709") { info.colorPrimaries = "Rec. 709 (HD)" }
                        else if rawPrim.localizedCaseInsensitiveContains("SMPTE") || rawPrim.localizedCaseInsensitiveContains("EBU") || rawPrim.localizedCaseInsensitiveContains("601") { info.colorPrimaries = "Rec. 601 (SD)" }
                        else { info.colorPrimaries = rawPrim }
                    }
                    if let rawTf = ext[kCMFormatDescriptionExtension_TransferFunction as String] as? String {
                        if rawTf.localizedCaseInsensitiveContains("2084") || rawTf.localizedCaseInsensitiveContains("PQ") {
                            info.transferFunction = "SMPTE ST 2084 (PQ)"
                            info.hdrLabel = "HDR10 (PQ)"
                        } else if rawTf.localizedCaseInsensitiveContains("HLG") || rawTf.localizedCaseInsensitiveContains("2100") {
                            info.transferFunction = "ITU-R BT.2100 (HLG)"
                            info.hdrLabel = "HLG HDR"
                        } else if rawTf.localizedCaseInsensitiveContains("709") {
                            info.transferFunction = "Rec. 709"
                            info.hdrLabel = "SDR"
                        } else {
                            info.transferFunction = rawTf
                            info.hdrLabel = "SDR"
                        }
                    }
                    if let rawMat = ext[kCMFormatDescriptionExtension_YCbCrMatrix as String] as? String {
                        if rawMat.localizedCaseInsensitiveContains("2020") { info.ycbcrMatrix = "Rec. 2020" }
                        else if rawMat.localizedCaseInsensitiveContains("709") { info.ycbcrMatrix = "Rec. 709" }
                        else if rawMat.localizedCaseInsensitiveContains("601") { info.ycbcrMatrix = "Rec. 601" }
                        else { info.ycbcrMatrix = rawMat }
                    }
                    if let atoms = ext[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms as String] as? [String: Any],
                       atoms["dvcC"] != nil || atoms["dvvC"] != nil || fourCC.lowercased() == "dvh1" || fourCC.lowercased() == "dvhe" {
                        info.hdrLabel = "Dolby Vision HDR"
                    }
                    if let bpc = ext[kCMFormatDescriptionExtension_BitsPerComponent as String] as? Int, bpc > 0 {
                        info.bitDepth = bpc
                    } else if let depth = ext[kCMFormatDescriptionExtension_Depth as String] as? Int, depth == 24 || depth == 32 {
                        info.bitDepth = 8
                    } else if info.hdrLabel.contains("HDR") || info.hdrLabel.contains("Dolby") {
                        info.bitDepth = 10
                    }
                }
            }
        }

        if let audioTrack = (try? await asset.loadTracks(withMediaType: .audio))?.first {
            info.hasAudio = true
            if let rate = try? await audioTrack.load(.estimatedDataRate), rate.isFinite, rate > 0 {
                info.audioBitrateBps = Double(rate)
            }
            if let descs = try? await audioTrack.load(.formatDescriptions), let desc = descs.first {
                if let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee {
                    info.audioCodec = VideoMetadataInfo.audioCodecLabel(for: asbd.mFormatID)
                    info.audioSampleRateHz = asbd.mSampleRate
                    info.audioChannels = Int(asbd.mChannelsPerFrame)
                    info.audioChannelLabel = VideoMetadataInfo.channelLabel(for: info.audioChannels)
                } else {
                    info.audioCodec = VideoMetadataInfo.audioCodecLabel(for: CMFormatDescriptionGetMediaSubType(desc))
                }
            }
        }

        if let createdItem = try? await asset.load(.creationDate) {
            if let d = try? await createdItem.load(.dateValue) {
                let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd HH:mm:ss"
                info.captureDate = df.string(from: d)
            } else if let s = try? await createdItem.load(.stringValue), !s.isEmpty {
                info.captureDate = s
            }
        }
        if let common = try? await asset.load(.commonMetadata) {
            for item in common {
                guard let key = item.commonKey else { continue }
                guard let val = try? await item.load(.stringValue), !val.isEmpty else { continue }
                switch key {
                case .commonKeyMake: if info.deviceMake.isEmpty { info.deviceMake = val }
                case .commonKeyModel: if info.deviceModel.isEmpty { info.deviceModel = val }
                case .commonKeySoftware: if info.software.isEmpty { info.software = val }
                case .commonKeyLocation:
                    if info.gpsCoordinate.isEmpty, let coord = VideoMetadataInfo.parseISO6709(val) {
                        info.gpsCoordinate = coord
                    }
                default: break
                }
            }
        }

        return info
    }
}

struct AVPlayerSurface: NSViewRepresentable {
    let player: AVPlayer
    let onTap: () -> Void
    var contextMenu: (() -> NSMenu?)? = nil

    func makeNSView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.playerLayer.player = player
        view.onTap = onTap
        view.contextMenuProvider = contextMenu
        return view
    }

    func updateNSView(_ view: PlayerLayerView, context: Context) {
        if view.playerLayer.player !== player {
            view.playerLayer.player = player
        }
        view.onTap = onTap
        view.contextMenuProvider = contextMenu
    }

    final class PlayerLayerView: NSView {
        let playerLayer = AVPlayerLayer()
        var onTap: (() -> Void)?
        var contextMenuProvider: (() -> NSMenu?)?

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layerContentsRedrawPolicy = .duringViewResize
            layer?.backgroundColor = NSColor.clear.cgColor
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

        override func menu(for event: NSEvent) -> NSMenu? {
            contextMenuProvider?()
        }
    }
}
