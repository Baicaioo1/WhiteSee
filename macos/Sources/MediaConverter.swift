import AppKit
@preconcurrency import AVFoundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers

enum MediaConversionTarget: String, CaseIterable, Identifiable {
    case png = "PNG 图片（无损透明）"
    case jpeg = "JPEG 图片"
    case heic = "HEIC 图片"
    case tiff = "TIFF 图片"
    case bmp = "BMP 图片"
    case pdf = "PDF 单页"
    case imageToMP4 = "MP4 短视频 (.mp4)"
    case framePNG = "当前帧导出 PNG"
    case frameJPEG = "当前帧导出 JPEG"
    case videoMP4 = "MP4 视频 (.mp4)"
    case videoMOV = "MOV 视频 (.mov)"
    case videoMKV = "MKV 视频 (.mkv)"
    case videoWebM = "WebM 视频 (.webm)"
    case animatedGIF = "GIF 动图 (.gif)"
    case livePair = "实况照片组 (JPG + MOV)"

    var id: String { rawValue }

    var ext: String {
        switch self {
        case .png, .framePNG: return "png"
        case .jpeg, .frameJPEG, .livePair: return "jpg"
        case .heic: return "heic"
        case .tiff: return "tiff"
        case .bmp: return "bmp"
        case .pdf: return "pdf"
        case .imageToMP4, .videoMP4: return "mp4"
        case .videoMOV: return "mov"
        case .videoMKV: return "mkv"
        case .videoWebM: return "webm"
        case .animatedGIF: return "gif"
        }
    }

    var isVideoOutput: Bool {
        switch self {
        case .videoMP4, .videoMOV, .videoMKV, .videoWebM: return true
        default: return false
        }
    }

    static var imageTargets: [MediaConversionTarget] {
        [.png, .jpeg, .heic, .tiff, .bmp, .pdf, .imageToMP4]
    }

    static var videoTargets: [MediaConversionTarget] {
        [.videoMP4, .videoMOV, .videoMKV, .videoWebM, .animatedGIF, .framePNG, .frameJPEG, .livePair]
    }

    static var livePhotoTargets: [MediaConversionTarget] {
        [.animatedGIF, .videoMP4, .videoMOV, .videoMKV, .videoWebM, .png, .jpeg, .heic, .framePNG, .livePair]
    }

    static var motionTargets: [MediaConversionTarget] {
        videoTargets
    }
}

enum VideoCodecChoice: String, CaseIterable, Identifiable, Sendable {
    case auto = "自动推荐"
    case h264 = "H.264 (AVC · 最佳兼容)"
    case hevc = "H.265 (HEVC · 更小体积)"
    case prores422 = "Apple ProRes 422 (MOV)"
    case vp9 = "VP9 (WebM)"
    case streamCopy = "流复制（极速无损重封装）"
    var id: String { rawValue }
}

enum VideoResolutionPreset: String, CaseIterable, Identifiable, Sendable {
    case original = "原分辨率"
    case p2160 = "4K (2160p)"
    case p1440 = "2K (1440p)"
    case p1080 = "1080p"
    case p720 = "720p"
    case p480 = "480p"
    case custom = "自定义最长边"
    var id: String { rawValue }

    var maxEdgeValue: Int {
        switch self {
        case .original: return 0
        case .p2160: return 3840
        case .p1440: return 2560
        case .p1080: return 1920
        case .p720: return 1280
        case .p480: return 854
        case .custom: return -1
        }
    }
}

enum VideoQualityPreset: String, CaseIterable, Identifiable, Sendable {
    case veryHigh = "极高画质 (CRF 16)"
    case high = "高画质 (CRF 19)"
    case balanced = "均衡推荐 (CRF 23)"
    case compact = "紧凑体积 (CRF 28)"
    case customBitrate = "自定义码率 (Mbps)"
    var id: String { rawValue }

    var defaultCRF: Int {
        switch self {
        case .veryHigh: return 16
        case .high: return 19
        case .balanced: return 23
        case .compact: return 28
        case .customBitrate: return 20
        }
    }
}

enum VideoEncodeSpeed: String, CaseIterable, Identifiable, Sendable {
    case fast = "快速"
    case medium = "均衡"
    case slow = "精细"
    var id: String { rawValue }

    var x264Preset: String {
        switch self {
        case .fast: return "veryfast"
        case .medium: return "medium"
        case .slow: return "slow"
        }
    }
}

enum AudioTranscodeMode: String, CaseIterable, Identifiable, Sendable {
    case aac = "AAC 重编码"
    case copy = "无损复制"
    case mute = "静音（移除音轨）"
    var id: String { rawValue }
}

struct VideoTranscodeOptions: Sendable {
    var codec: VideoCodecChoice = .auto
    var resolution: VideoResolutionPreset = .original
    var customMaxEdge: Int = 0
    var targetFPS: Double = 0
    var qualityPreset: VideoQualityPreset = .high
    var customCRF: Int = 19
    var videoBitrateMbps: Double = 8.0
    var speed: VideoEncodeSpeed = .medium
    var audioMode: AudioTranscodeMode = .aac
    var audioBitrateKbps: Int = 192
    var trimEnabled: Bool = false
    var trimStartSeconds: Double = 0
    var trimEndSeconds: Double = 0
    var fastStart: Bool = true
    var forceSDR8Bit: Bool = true
    var preferNativeAVFoundationForTest: Bool = false

    var effectiveMaxEdge: Int {
        if resolution == .custom { return max(0, customMaxEdge) }
        return max(0, resolution.maxEdgeValue)
    }

    var effectiveCRF: Int {
        qualityPreset == .customBitrate ? max(0, min(51, customCRF)) : qualityPreset.defaultCRF
    }

    var requiresReencode: Bool {
        if effectiveMaxEdge > 0 || targetFPS > 0 || trimEnabled { return true }
        if audioMode == .aac { return false }
        return false
    }
}

struct TranscodeProgress: Sendable {
    var fraction: Double
    var stage: String
}

typealias TranscodeProgressHandler = @Sendable (TranscodeProgress) -> Void

enum MediaConverter {
    private final class PumpState: @unchecked Sendable {
        let reader: AVAssetReader
        let writer: AVAssetWriter
        let videoOut: AVAssetReaderVideoCompositionOutput
        let videoIn: AVAssetWriterInput
        let audioOut: AVAssetReaderTrackOutput?
        let audioIn: AVAssetWriterInput?
        let expectedDur: Double
        let trimStartSec: Double
        let onProgress: TranscodeProgressHandler?
        let lock = NSLock()
        var videoDone = false
        var audioDone = false
        var abortedError: Error?
        var lastFrac: Double = 0
        var lastFrameCount = 0

        init(
            reader: AVAssetReader,
            writer: AVAssetWriter,
            videoOut: AVAssetReaderVideoCompositionOutput,
            videoIn: AVAssetWriterInput,
            audioOut: AVAssetReaderTrackOutput?,
            audioIn: AVAssetWriterInput?,
            expectedDur: Double,
            trimStartSec: Double,
            onProgress: TranscodeProgressHandler?
        ) {
            self.reader = reader
            self.writer = writer
            self.videoOut = videoOut
            self.videoIn = videoIn
            self.audioOut = audioOut
            self.audioIn = audioIn
            self.expectedDur = expectedDur
            self.trimStartSec = trimStartSec
            self.onProgress = onProgress
        }

        func recordError(_ err: Error) {
            lock.lock()
            if abortedError == nil { abortedError = err }
            lock.unlock()
            reader.cancelReading()
            writer.cancelWriting()
        }

        func currentError() -> Error? {
            lock.lock()
            defer { lock.unlock() }
            return abortedError
        }

        func reportVideoTime(_ pts: CMTime) {
            let sec = pts.isNumeric ? max(0, pts.seconds - trimStartSec) : 0
            var emit: Double?
            lock.lock()
            lastFrameCount += 1
            if expectedDur > 0 {
                let frac = min(0.94, max(0.0, sec / expectedDur))
                if frac >= lastFrac + 0.01 {
                    lastFrac = frac
                    emit = frac
                }
            }
            lock.unlock()
            if let emit {
                onProgress?(TranscodeProgress(fraction: emit, stage: "正在使用原生硬件引擎转码…"))
            }
        }
    }

    static func fileType(for ext: String) -> AVFileType {
        switch ext.lowercased() {
        case "mov": return .mov
        default: return .mp4
        }
    }

    static func verifyVideoOutput(url: URL, expectedDuration: Double, expectAudio: Bool = false) async throws {
        let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard vals?.isRegularFile == true, let size = vals?.fileSize, size > 1024 else {
            throw ViewerError.message("转码输出文件为空或已损坏。")
        }
        let meta = await VideoPlaybackController.probeMetadata(url: url)
        guard meta.width > 0 && meta.height > 0 else {
            throw ViewerError.message("转码输出缺少有效视频轨。")
        }
        if expectedDuration >= 1.5 {
            if meta.duration <= 0.1 || meta.duration < expectedDuration * 0.90 {
                throw ViewerError.message(String(format: "转码输出不完整（预期 %.1fs，实际 %.1fs）。", expectedDuration, meta.duration))
            }
        }
        _ = expectAudio
    }

    private static func makeTempURL(near destination: URL, ext: String) -> URL {
        destination.deletingLastPathComponent()
            .appendingPathComponent(".whitesee-tc-\(UUID().uuidString).\(ext)")
    }

    private static func resolvedTrimRange(sourceDuration: Double, options: VideoTranscodeOptions) -> (start: Double, duration: Double) {
        guard options.trimEnabled else {
            return (0, max(0, sourceDuration))
        }
        let start = max(0, options.trimStartSeconds)
        if options.trimEndSeconds > start + 0.05 {
            let end = sourceDuration > 0 ? min(sourceDuration, options.trimEndSeconds) : options.trimEndSeconds
            return (start, max(0.1, end - start))
        }
        return (start, sourceDuration > 0 ? max(0.1, sourceDuration - start) : 0)
    }

    static func transcodeVideo(
        source: URL,
        destination: URL,
        fileType: AVFileType,
        options: VideoTranscodeOptions = .init(),
        onProgress: TranscodeProgressHandler? = nil
    ) async throws {
        let ext = (fileType == .mov) ? "mov" : (destination.pathExtension.isEmpty ? "mp4" : destination.pathExtension.lowercased())
        try await transcodeVideo(source: source, destination: destination, containerExt: ext, options: options, onProgress: onProgress)
    }

    static func transcodeVideo(
        source: URL,
        destination: URL,
        containerExt: String,
        options: VideoTranscodeOptions = .init(),
        onProgress: TranscodeProgressHandler? = nil
    ) async throws {
        let ext = containerExt.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        let srcMeta = await VideoPlaybackController.probeMetadata(url: source)
        let trim = resolvedTrimRange(sourceDuration: srcMeta.duration, options: options)
        let expectedDur = trim.duration
        let wantAudio = (options.audioMode != .mute && srcMeta.hasAudio)

        onProgress?(TranscodeProgress(fraction: 0.02, stage: "正在分析视频流参数…"))

        let tempURL = makeTempURL(near: destination, ext: ext)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        if !options.preferNativeAVFoundationForTest, let ffmpeg = VideoCompatibilityBridge.findExecutable("ffmpeg") {
            do {
                try await transcodeWithFFmpeg(
                    ffmpeg: ffmpeg,
                    source: source,
                    tempURL: tempURL,
                    containerExt: ext,
                    srcMeta: srcMeta,
                    trimStart: trim.start,
                    trimDuration: trim.duration,
                    expectedDur: expectedDur,
                    wantAudio: wantAudio,
                    options: options,
                    onProgress: onProgress
                )
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: tempURL, to: destination)
                onProgress?(TranscodeProgress(fraction: 1.0, stage: "转码完成"))
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Fall back to native AVFoundation for MP4/MOV if FFmpeg fails unexpectedly.
                if ext != "mp4" && ext != "mov" {
                    throw error
                }
                onProgress?(TranscodeProgress(fraction: 0.05, stage: "FFmpeg 失败，正在切换原生引擎重试…"))
            }
        }

        guard ext == "mp4" || ext == "mov" else {
            throw ViewerError.message("导出 .\(ext.uppercased()) 需要 FFmpeg（可在终端执行 brew install ffmpeg），或请选择 MP4 / MOV 格式。")
        }

        let avFileType: AVFileType = (ext == "mov") ? .mov : .mp4
        try await transcodeWithNativeAVFoundation(
            source: source,
            tempURL: tempURL,
            fileType: avFileType,
            expectedDur: expectedDur,
            trimStart: trim.start,
            trimDuration: trim.duration,
            wantAudio: wantAudio,
            options: options,
            onProgress: onProgress
        )
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: tempURL, to: destination)
        onProgress?(TranscodeProgress(fraction: 1.0, stage: "转码完成"))
    }

    private static func buildFFmpegVideoFilter(options: VideoTranscodeOptions, includePixelFormat: Bool, pixFmt: String = "yuv420p") -> String {
        var parts: [String] = []
        let maxEdge = options.effectiveMaxEdge
        if maxEdge > 0 {
            let evenMax = max(2, maxEdge - (maxEdge % 2))
            parts.append("scale='min(\(evenMax),iw)':'min(\(evenMax),ih)':force_original_aspect_ratio=decrease:flags=lanczos")
        }
        parts.append("scale=trunc(iw/2)*2:trunc(ih/2)*2")
        if options.targetFPS > 0 {
            let fpsStr = options.targetFPS.truncatingRemainder(dividingBy: 1) == 0
                ? String(Int(options.targetFPS))
                : String(format: "%.3f", options.targetFPS)
            parts.append("fps=\(fpsStr)")
        }
        if includePixelFormat {
            parts.append("format=\(pixFmt)")
        }
        return parts.joined(separator: ",")
    }

    private static func transcodeWithFFmpeg(
        ffmpeg: URL,
        source: URL,
        tempURL: URL,
        containerExt: String,
        srcMeta: VideoMetadataInfo,
        trimStart: Double,
        trimDuration: Double,
        expectedDur: Double,
        wantAudio: Bool,
        options: VideoTranscodeOptions,
        onProgress: TranscodeProgressHandler?
    ) async throws {
        struct FFmpegAttempt {
            let label: String
            let args: [String]
        }

        let isMP4OrMOV = (containerExt == "mp4" || containerExt == "mov")
        let isWebM = (containerExt == "webm")
        let crf = options.effectiveCRF
        let preset = options.speed.x264Preset
        let audioK = max(64, min(320, options.audioBitrateKbps))
        let bpsInt = max(300_000, Int((options.videoBitrateMbps * 1_000_000.0).rounded()))

        func makeBaseArgs() -> [String] {
            var a = ["-nostdin", "-y", "-hide_banner", "-loglevel", "error", "-fflags", "+genpts+discardcorrupt", "-err_detect", "ignore_err"]
            if options.trimEnabled && trimStart > 0.01 {
                a += ["-ss", String(format: "%.3f", trimStart)]
            }
            a += ["-i", source.path]
            if options.trimEnabled && trimDuration > 0.05 {
                a += ["-t", String(format: "%.3f", trimDuration)]
            }
            a += ["-map", "0:v:0"]
            if options.audioMode != .mute {
                a += ["-map", "0:a:0?"]
            }
            a += ["-progress", "pipe:1", "-nostats"]
            return a
        }

        func appendAudioArgs(_ a: inout [String], forceAAC: Bool = false) {
            if options.audioMode == .mute {
                a += ["-an"]
            } else if options.audioMode == .copy && !forceAAC && !isWebM {
                a += ["-c:a", "copy"]
            } else if isWebM {
                a += ["-c:a", "libopus", "-ac", "2", "-b:a", "\(min(256, audioK))k"]
            } else {
                a += ["-c:a", "aac", "-ac", "2", "-ar", "48000", "-b:a", "\(audioK)k"]
            }
        }

        var attempts: [FFmpegAttempt] = []
        let canStreamCopy = options.codec == .streamCopy && options.effectiveMaxEdge == 0 && options.targetFPS <= 0 && !options.trimEnabled
        if canStreamCopy {
            var a = makeBaseArgs()
            a += ["-c:v", "copy"]
            appendAudioArgs(&a)
            if isMP4OrMOV && options.fastStart { a += ["-movflags", "+faststart"] }
            a += [tempURL.path]
            attempts.append(FFmpegAttempt(label: "正在极速无损流复制重封装…", args: a))
        }

        // Primary encoder selection
        let effectiveCodec: VideoCodecChoice = {
            if options.codec == .auto || options.codec == .streamCopy {
                if isWebM { return .vp9 }
                return .h264
            }
            if isWebM { return .vp9 }
            if options.codec == .prores422 && containerExt != "mov" { return .h264 }
            return options.codec
        }()

        do {
            var a = makeBaseArgs()
            let sdr8 = options.forceSDR8Bit
            switch effectiveCodec {
            case .prores422:
                a += ["-vf", buildFFmpegVideoFilter(options: options, includePixelFormat: true, pixFmt: "yuv422p10le")]
                a += ["-c:v", "prores_ks", "-profile:v", "2"]
                if options.audioMode == .mute { a += ["-an"] }
                else { a += ["-c:a", "pcm_s16le", "-ar", "48000"] }
            case .vp9:
                a += ["-vf", buildFFmpegVideoFilter(options: options, includePixelFormat: sdr8, pixFmt: "yuv420p")]
                a += ["-c:v", "libvpx-vp9", "-row-mt", "1", "-deadline", options.speed == .slow ? "best" : "good", "-cpu-used", options.speed == .fast ? "4" : "2"]
                if options.qualityPreset == .customBitrate {
                    a += ["-b:v", "\(bpsInt)"]
                } else {
                    a += ["-crf", "\(min(50, max(15, crf + 8)))", "-b:v", "0"]
                }
                appendAudioArgs(&a, forceAAC: true)
            case .hevc:
                let useVT = (options.qualityPreset == .customBitrate && options.speed == .fast)
                a += ["-vf", buildFFmpegVideoFilter(options: options, includePixelFormat: sdr8, pixFmt: "yuv420p")]
                if useVT {
                    a += ["-c:v", "hevc_videotoolbox", "-b:v", "\(bpsInt)", "-tag:v", "hvc1"]
                } else {
                    a += ["-c:v", "libx265", "-preset", preset, "-tag:v", "hvc1"]
                    if options.qualityPreset == .customBitrate {
                        a += ["-b:v", "\(bpsInt)"]
                    } else {
                        a += ["-crf", "\(crf)"]
                    }
                }
                appendAudioArgs(&a)
            case .h264, .auto, .streamCopy:
                let useVT = (options.qualityPreset == .customBitrate && options.speed == .fast)
                a += ["-vf", buildFFmpegVideoFilter(options: options, includePixelFormat: sdr8, pixFmt: "yuv420p")]
                if useVT {
                    a += ["-c:v", "h264_videotoolbox", "-b:v", "\(bpsInt)"]
                } else {
                    a += ["-c:v", "libx264", "-preset", preset]
                    if options.qualityPreset == .customBitrate {
                        a += ["-b:v", "\(bpsInt)"]
                    } else {
                        a += ["-crf", "\(crf)"]
                    }
                }
                appendAudioArgs(&a)
            }
            if isMP4OrMOV && options.fastStart { a += ["-movflags", "+faststart"] }
            a += ["-max_muxing_queue_size", "2048", tempURL.path]
            attempts.append(FFmpegAttempt(label: "正在使用 FFmpeg 转码 (\(effectiveCodec.rawValue))…", args: a))
        }

        // Safe software compatibility fallback (handles hardware errors, 10-bit profiles, exotic audio copy)
        if isWebM {
            var fb = makeBaseArgs()
            fb += ["-vf", buildFFmpegVideoFilter(options: options, includePixelFormat: true, pixFmt: "yuv420p")]
            fb += ["-c:v", "libvpx", "-b:v", "\(bpsInt)", "-c:a", "libopus", "-ac", "2", "-b:a", "128k", "-max_muxing_queue_size", "2048", tempURL.path]
            attempts.append(FFmpegAttempt(label: "正在使用 VP8 兼容模式重试…", args: fb))
        } else {
            var fb = makeBaseArgs()
            fb += ["-vf", buildFFmpegVideoFilter(options: options, includePixelFormat: true, pixFmt: "yuv420p")]
            fb += ["-c:v", "libx264", "-preset", "veryfast", "-crf", "\(max(18, min(28, crf)))"]
            if options.audioMode == .mute {
                fb += ["-an"]
            } else {
                fb += ["-c:a", "aac", "-ac", "2", "-ar", "48000", "-b:a", "\(audioK)k"]
            }
            if isMP4OrMOV && options.fastStart { fb += ["-movflags", "+faststart"] }
            fb += ["-max_muxing_queue_size", "2048", tempURL.path]
            attempts.append(FFmpegAttempt(label: "正在使用 H.264 高兼容软件模式重试…", args: fb))
        }

        let dynTimeout = max(600.0, (expectedDur > 0 ? expectedDur : srcMeta.duration) * 12.0 + 180.0)
        var lastErrorMsg = "FFmpeg 转码失败。"
        for attempt in attempts {
            try Task.checkCancellation()
            try? FileManager.default.removeItem(at: tempURL)
            onProgress?(TranscodeProgress(fraction: 0.04, stage: attempt.label))
            let box = VideoCompatibilityBridge.ProcessBox()
            let res = await withTaskCancellationHandler {
                await Task.detached(priority: .userInitiated) {
                    VideoCompatibilityBridge.runFFmpegWithProgress(
                        ffmpeg,
                        arguments: attempt.args,
                        timeoutSeconds: dynTimeout,
                        expectedDuration: expectedDur,
                        cancelBox: box,
                        onProgress: { frac in
                            onProgress?(TranscodeProgress(fraction: frac, stage: attempt.label))
                        }
                    )
                }.value
            } onCancel: {
                box.cancel()
            }
            try Task.checkCancellation()
            if res.status != 0 {
                if !res.stderrTail.isEmpty {
                    lastErrorMsg = "转码失败：\(String(res.stderrTail.prefix(320)))"
                }
                continue
            }
            do {
                try await verifyVideoOutput(url: tempURL, expectedDuration: expectedDur, expectAudio: wantAudio)
                return
            } catch {
                lastErrorMsg = error.localizedDescription
            }
        }
        throw ViewerError.message(lastErrorMsg)
    }

    private static func makeVideoComposition(
        for asset: AVAsset,
        videoTrack: AVAssetTrack,
        maxEdge: Int,
        targetFPS: Double
    ) async throws -> (AVMutableVideoComposition, CGSize) {
        let naturalSize = try await videoTrack.load(.naturalSize)
        let prefTransform = try await videoTrack.load(.preferredTransform)
        let transformed = CGRect(origin: .zero, size: naturalSize).applying(prefTransform)
        var outW = max(2.0, abs(transformed.width))
        var outH = max(2.0, abs(transformed.height))
        var scale: CGFloat = 1.0
        if maxEdge > 0 && max(outW, outH) > CGFloat(maxEdge) {
            scale = CGFloat(maxEdge) / max(outW, outH)
            outW *= scale
            outH *= scale
        }
        let evenW = max(2, Int(outW.rounded()) - (Int(outW.rounded()) % 2))
        let evenH = max(2, Int(outH.rounded()) - (Int(outH.rounded()) % 2))
        let renderSize = CGSize(width: evenW, height: evenH)

        let composition = AVMutableVideoComposition()
        composition.renderSize = renderSize
        if targetFPS > 0 {
            composition.frameDuration = CMTime(seconds: 1.0 / max(1.0, min(120.0, targetFPS)), preferredTimescale: 60000)
        } else {
            let nom = (try? await videoTrack.load(.nominalFrameRate)) ?? 30
            let safeFPS = (nom.isFinite && nom >= 1 && nom <= 240) ? Double(nom) : 30.0
            composition.frameDuration = CMTime(seconds: 1.0 / safeFPS, preferredTimescale: 60000)
        }

        let instruction = AVMutableVideoCompositionInstruction()
        let dur = try await asset.load(.duration)
        instruction.timeRange = CMTimeRange(start: .zero, duration: dur.isNumeric && dur.seconds > 0 ? dur : CMTime(seconds: 3600, preferredTimescale: 600))
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: videoTrack)
        var tx = prefTransform.concatenating(CGAffineTransform(translationX: -transformed.origin.x, y: -transformed.origin.y))
        if scale != 1.0 {
            tx = tx.concatenating(CGAffineTransform(scaleX: scale, y: scale))
        }
        layer.setTransform(tx, at: .zero)
        instruction.layerInstructions = [layer]
        composition.instructions = [instruction]
        return (composition, renderSize)
    }

    private static func transcodeWithNativeAVFoundation(
        source: URL,
        tempURL: URL,
        fileType: AVFileType,
        expectedDur: Double,
        trimStart: Double,
        trimDuration: Double,
        wantAudio: Bool,
        options: VideoTranscodeOptions,
        onProgress: TranscodeProgressHandler?
    ) async throws {
        let playable = try await VideoCompatibilityBridge.shared.preparePlayableURL(for: source)
        let asset = AVURLAsset(url: playable)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let vTrack = videoTracks.first else {
            throw ViewerError.message("源文件不包含有效视频轨。")
        }
        let audioTracks = wantAudio ? ((try? await asset.loadTracks(withMediaType: .audio)) ?? []) : []

        let timeRange: CMTimeRange? = {
            guard options.trimEnabled else { return nil }
            let start = CMTime(seconds: max(0, trimStart), preferredTimescale: 600)
            let dur = trimDuration > 0.05 ? CMTime(seconds: trimDuration, preferredTimescale: 600) : CMTime.positiveInfinity
            return CMTimeRange(start: start, duration: dur)
        }()

        // Try dual-queue AVAssetReader + AVAssetWriter (with audio first, then without audio only if audio setup fails)
        var lastErr: Error?
        let audioPlans: [AVAssetTrack?] = audioTracks.first != nil ? [audioTracks.first, nil] : [nil]
        for aTrack in audioPlans {
            try Task.checkCancellation()
            try? FileManager.default.removeItem(at: tempURL)
            do {
                try await runNativeReaderWriter(
                    asset: asset,
                    videoTrack: vTrack,
                    audioTrack: aTrack,
                    outputURL: tempURL,
                    fileType: fileType,
                    timeRange: timeRange,
                    expectedDur: expectedDur,
                    trimStart: trimStart,
                    options: options,
                    onProgress: onProgress
                )
                try await verifyVideoOutput(url: tempURL, expectedDuration: expectedDur, expectAudio: aTrack != nil)
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastErr = error
            }
        }

        // Last-resort native fallback: AVAssetExportSession preset
        try Task.checkCancellation()
        try? FileManager.default.removeItem(at: tempURL)
        onProgress?(TranscodeProgress(fraction: 0.1, stage: "正在使用系统导出通道回退重试…"))
        let preset: String = {
            let maxE = options.effectiveMaxEdge
            if options.codec == .hevc {
                return AVAssetExportPresetHEVCHighestQuality
            }
            if maxE > 0 && maxE <= 1280 { return AVAssetExportPreset1280x720 }
            if maxE > 0 && maxE <= 1920 { return AVAssetExportPreset1920x1080 }
            return AVAssetExportPresetHighestQuality
        }()
        if let session = AVAssetExportSession(asset: asset, presetName: preset) {
            if let timeRange { session.timeRange = timeRange }
            session.shouldOptimizeForNetworkUse = options.fastStart
            do {
                try await session.export(to: tempURL, as: fileType)
                try await verifyVideoOutput(url: tempURL, expectedDuration: expectedDur, expectAudio: false)
                return
            } catch {
                lastErr = error
            }
        }
        throw lastErr ?? ViewerError.message("原生视频转码失败。")
    }

    private static func runNativeReaderWriter(
        asset: AVAsset,
        videoTrack: AVAssetTrack,
        audioTrack: AVAssetTrack?,
        outputURL: URL,
        fileType: AVFileType,
        timeRange: CMTimeRange?,
        expectedDur: Double,
        trimStart: Double,
        options: VideoTranscodeOptions,
        onProgress: TranscodeProgressHandler?
    ) async throws {
        let (composition, renderSize) = try await makeVideoComposition(
            for: asset,
            videoTrack: videoTrack,
            maxEdge: options.effectiveMaxEdge,
            targetFPS: options.targetFPS
        )
        let w = Int(renderSize.width)
        let h = Int(renderSize.height)

        let reader = try AVAssetReader(asset: asset)
        if let timeRange { reader.timeRange = timeRange }

        let vOutSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        ]
        let videoOut = AVAssetReaderVideoCompositionOutput(videoTracks: [videoTrack], videoSettings: vOutSettings)
        videoOut.videoComposition = composition
        videoOut.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOut) else {
            throw ViewerError.message("无法创建原生视频读取通道。")
        }
        reader.add(videoOut)

        let writer = try AVAssetWriter(outputURL: outputURL, fileType: fileType)
        writer.shouldOptimizeForNetworkUse = options.fastStart

        let codecType: AVVideoCodecType = {
            switch options.codec {
            case .hevc: return .hevc
            case .prores422: return fileType == .mov ? .proRes422 : .h264
            default: return .h264
            }
        }()
        var videoSettings: [String: Any] = [
            AVVideoCodecKey: codecType,
            AVVideoWidthKey: w,
            AVVideoHeightKey: h
        ]
        if codecType != .proRes422 {
            let autoBps: Int = {
                let pixels = Double(w * h)
                let crfFactor: Double
                switch options.qualityPreset {
                case .veryHigh: crfFactor = 0.24
                case .high: crfFactor = 0.16
                case .balanced: crfFactor = 0.10
                case .compact: crfFactor = 0.06
                case .customBitrate: return max(300_000, Int((options.videoBitrateMbps * 1_000_000.0).rounded()))
                }
                let fps = options.targetFPS > 0 ? options.targetFPS : 30.0
                return max(500_000, Int((pixels * fps * crfFactor / 8.0 * 1.4).rounded()))
            }()
            var compression: [String: Any] = [
                AVVideoAverageBitRateKey: autoBps
            ]
            if codecType == .h264 {
                compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
            }
            videoSettings[AVVideoCompressionPropertiesKey] = compression
        }

        let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoIn.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoIn) else {
            throw ViewerError.message("无法创建原生视频编码通道。")
        }
        writer.add(videoIn)

        var audioOut: AVAssetReaderTrackOutput?
        var audioIn: AVAssetWriterInput?
        if let audioTrack {
            let aReadSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 48000,
                AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsNonInterleaved: false
            ]
            let aOut = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: aReadSettings)
            aOut.alwaysCopiesSampleData = false
            let aWriteSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: max(64, min(320, options.audioBitrateKbps)) * 1000
            ]
            let aIn = AVAssetWriterInput(mediaType: .audio, outputSettings: aWriteSettings)
            aIn.expectsMediaDataInRealTime = false
            if reader.canAdd(aOut) && writer.canAdd(aIn) {
                reader.add(aOut)
                writer.add(aIn)
                audioOut = aOut
                audioIn = aIn
            }
        }

        guard writer.startWriting() else {
            throw writer.error ?? ViewerError.message("无法启动原生视频写入。")
        }
        guard reader.startReading() else {
            writer.cancelWriting()
            throw reader.error ?? ViewerError.message("无法启动原生视频读取。")
        }
        let sessionStart = timeRange?.start ?? .zero
        writer.startSession(atSourceTime: sessionStart)

        let state = PumpState(
            reader: reader,
            writer: writer,
            videoOut: videoOut,
            videoIn: videoIn,
            audioOut: audioOut,
            audioIn: audioIn,
            expectedDur: expectedDur,
            trimStartSec: trimStart,
            onProgress: onProgress
        )

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                let group = DispatchGroup()
                let videoQ = DispatchQueue(label: "local.baicai.whitesee.tc.video")
                group.enter()
                videoIn.requestMediaDataWhenReady(on: videoQ) {
                    while state.videoIn.isReadyForMoreMediaData {
                        if state.currentError() != nil {
                            if !state.videoDone {
                                state.videoDone = true
                                state.videoIn.markAsFinished()
                                group.leave()
                            }
                            return
                        }
                        if let sample = state.videoOut.copyNextSampleBuffer() {
                            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
                            if !state.videoIn.append(sample) {
                                state.recordError(state.writer.error ?? ViewerError.message("写入视频帧失败。"))
                                if !state.videoDone {
                                    state.videoDone = true
                                    state.videoIn.markAsFinished()
                                    group.leave()
                                }
                                return
                            }
                            state.reportVideoTime(pts)
                        } else {
                            if state.reader.status == .failed {
                                state.recordError(state.reader.error ?? ViewerError.message("读取视频帧中断。"))
                            }
                            if !state.videoDone {
                                state.videoDone = true
                                state.videoIn.markAsFinished()
                                group.leave()
                            }
                            return
                        }
                    }
                }

                if let audioInput = state.audioIn, state.audioOut != nil {
                    let audioQ = DispatchQueue(label: "local.baicai.whitesee.tc.audio")
                    group.enter()
                    audioInput.requestMediaDataWhenReady(on: audioQ) {
                        guard let aOut = state.audioOut, let aIn = state.audioIn else {
                            if !state.audioDone {
                                state.audioDone = true
                                group.leave()
                            }
                            return
                        }
                        while aIn.isReadyForMoreMediaData {
                            if state.currentError() != nil {
                                if !state.audioDone {
                                    state.audioDone = true
                                    aIn.markAsFinished()
                                    group.leave()
                                }
                                return
                            }
                            if let sample = aOut.copyNextSampleBuffer() {
                                if !aIn.append(sample) {
                                    // Don't fail entire video for isolated audio write glitch on trailing sample
                                    if state.writer.status == .failed {
                                        state.recordError(state.writer.error ?? ViewerError.message("写入音频失败。"))
                                    }
                                    if !state.audioDone {
                                        state.audioDone = true
                                        aIn.markAsFinished()
                                        group.leave()
                                    }
                                    return
                                }
                            } else {
                                if !state.audioDone {
                                    state.audioDone = true
                                    aIn.markAsFinished()
                                    group.leave()
                                }
                                return
                            }
                        }
                    }
                }

                group.notify(queue: .global(qos: .userInitiated)) {
                    if let err = state.currentError() {
                        cont.resume(throwing: err)
                        return
                    }
                    state.writer.finishWriting {
                        if state.writer.status == .completed {
                            cont.resume()
                        } else {
                            cont.resume(throwing: state.writer.error ?? ViewerError.message("完成原生视频写入失败。"))
                        }
                    }
                }
            }
        } onCancel: {
            state.recordError(CancellationError())
        }
    }

    static func videoToGIF(
        source: URL,
        destination: URL,
        fps: Int = 12,
        maxEdge: Int = 640,
        trimStartSeconds: Double = 0,
        trimEndSeconds: Double = 0,
        onProgress: TranscodeProgressHandler? = nil
    ) async throws {
        let clampedFPS = max(2, min(30, fps))
        let targetMax = maxEdge > 0 ? min(1920, maxEdge) : 720
        let srcMeta = await VideoPlaybackController.probeMetadata(url: source)
        let start = max(0, trimStartSeconds)
        let hasTrim = (trimEndSeconds > start + 0.05) || start > 0.01
        let dur: Double = {
            if trimEndSeconds > start + 0.05 {
                let end = srcMeta.duration > 0 ? min(srcMeta.duration, trimEndSeconds) : trimEndSeconds
                return max(0.1, end - start)
            }
            return max(0.2, srcMeta.duration > 0 ? max(0.1, srcMeta.duration - start) : 3.0)
        }()

        let tempURL = makeTempURL(near: destination, ext: "gif")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        if let ffmpeg = VideoCompatibilityBridge.findExecutable("ffmpeg") {
            let vf = "fps=\(clampedFPS),scale='min(\(targetMax),iw)':'min(\(targetMax),ih)':force_original_aspect_ratio=decrease:flags=lanczos,split[s0][s1];[s0]palettegen=stats_mode=diff[p];[s1][p]paletteuse=dither=bayer:bayer_scale=3"
            var args = ["-nostdin", "-y", "-hide_banner", "-loglevel", "error", "-fflags", "+genpts+discardcorrupt"]
            if hasTrim && start > 0.01 { args += ["-ss", String(format: "%.3f", start)] }
            args += ["-i", source.path]
            if trimEndSeconds > start + 0.05 { args += ["-t", String(format: "%.3f", dur)] }
            args += ["-vf", vf, "-loop", "0", "-progress", "pipe:1", "-nostats", tempURL.path]

            onProgress?(TranscodeProgress(fraction: 0.05, stage: "正在生成高质量调色板并编码 GIF…"))
            let box = VideoCompatibilityBridge.ProcessBox()
            let res = await withTaskCancellationHandler {
                await Task.detached(priority: .userInitiated) {
                    VideoCompatibilityBridge.runFFmpegWithProgress(
                        ffmpeg,
                        arguments: args,
                        timeoutSeconds: max(300.0, dur * 10.0 + 120.0),
                        expectedDuration: dur,
                        cancelBox: box,
                        onProgress: { frac in
                            onProgress?(TranscodeProgress(fraction: frac, stage: "正在编码 GIF 动图…"))
                        }
                    )
                }.value
            } onCancel: {
                box.cancel()
            }
            try Task.checkCancellation()
            if res.status == 0, let sz = (try? tempURL.resourceValues(forKeys: [.fileSizeKey]).fileSize), sz > 100 {
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: tempURL, to: destination)
                onProgress?(TranscodeProgress(fraction: 1.0, stage: "GIF 导出完成"))
                return
            }
        }

        // Native sequential AVAssetReader fallback (no silent 15s / 150-frame truncation)
        let playable = try await VideoCompatibilityBridge.shared.preparePlayableURL(for: source)
        let asset = AVURLAsset(url: playable)
        guard let vTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw ViewerError.message("源文件不包含视频轨。")
        }
        let (comp, _) = try await makeVideoComposition(for: asset, videoTrack: vTrack, maxEdge: targetMax, targetFPS: Double(clampedFPS))
        let reader = try AVAssetReader(asset: asset)
        if hasTrim {
            reader.timeRange = CMTimeRange(
                start: CMTime(seconds: start, preferredTimescale: 600),
                duration: trimEndSeconds > start + 0.05 ? CMTime(seconds: dur, preferredTimescale: 600) : .positiveInfinity
            )
        }
        let outSettings: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)]
        let vOut = AVAssetReaderVideoCompositionOutput(videoTracks: [vTrack], videoSettings: outSettings)
        vOut.videoComposition = comp
        guard reader.canAdd(vOut) else { throw ViewerError.message("无法读取视频帧生成 GIF。") }
        reader.add(vOut)
        guard reader.startReading() else {
            throw reader.error ?? ViewerError.message("无法启动视频帧读取。")
        }

        let delay = 1.0 / Double(clampedFPS)
        let estFrames = max(2, Int((dur * Double(clampedFPS)).rounded()))
        guard let dest = CGImageDestinationCreateWithURL(tempURL as CFURL, UTType.gif.identifier as CFString, estFrames, nil) else {
            reader.cancelReading()
            throw ViewerError.message("无法创建 GIF 文件。")
        }
        CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        let frameProps = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]] as CFDictionary
        let ciContext = CIContext(options: [.useSoftwareRenderer: false])
        var written = 0
        var nextTargetTime = start
        while let sample = vOut.copyNextSampleBuffer() {
            if Task.isCancelled {
                reader.cancelReading()
                throw CancellationError()
            }
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
            let sec = pts.isNumeric ? pts.seconds : nextTargetTime
            if written > 0 && sec + 0.002 < nextTargetTime {
                continue
            }
            guard let pb = CMSampleBufferGetImageBuffer(sample) else { continue }
            autoreleasepool {
                let ci = CIImage(cvPixelBuffer: pb)
                if let cg = ciContext.createCGImage(ci, from: ci.extent) {
                    CGImageDestinationAddImage(dest, cg, frameProps)
                    written += 1
                    nextTargetTime = sec + delay
                }
            }
            if written % 5 == 0 {
                onProgress?(TranscodeProgress(fraction: min(0.94, Double(written) / Double(max(1, estFrames))), stage: "正在提取并写入 GIF 帧…"))
            }
        }
        guard written > 0 else { throw ViewerError.message("无法从视频提取动画帧。") }
        guard CGImageDestinationFinalize(dest) else {
            throw ViewerError.message("保存 GIF 动图失败。")
        }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: tempURL, to: destination)
        onProgress?(TranscodeProgress(fraction: 1.0, stage: "GIF 导出完成"))
    }

    static func imageToMP4(
        image: CGImage,
        destination: URL,
        durationSeconds: Double = 3.0,
        maxEdge: Int = 0,
        fps: Int = 24,
        codec: VideoCodecChoice = .h264
    ) async throws {
        let scaled = try ImageEngine.resized(image, maxLength: maxEdge > 0 ? maxEdge : 1920)
        let w = max(2, scaled.width - (scaled.width % 2))
        let h = max(2, scaled.height - (scaled.height % 2))
        let dur = max(0.5, min(60.0, durationSeconds))
        let outFPS = max(12, min(60, fps))
        let tempURL = makeTempURL(near: destination, ext: "mp4")

        try await Task.detached(priority: .userInitiated) {
            defer { try? FileManager.default.removeItem(at: tempURL) }
            let writer = try AVAssetWriter(outputURL: tempURL, fileType: .mp4)
            writer.shouldOptimizeForNetworkUse = true
            let avCodec: AVVideoCodecType = (codec == .hevc) ? .hevc : .h264
            let settings: [String: Any] = [
                AVVideoCodecKey: avCodec,
                AVVideoWidthKey: w,
                AVVideoHeightKey: h
            ]
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
            let attrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32ARGB),
                kCVPixelBufferWidthKey as String: w,
                kCVPixelBufferHeightKey as String: h
            ]
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: attrs)
            guard writer.canAdd(input) else { throw ViewerError.message("无法创建 MP4 编码通道。") }
            writer.add(input)
            guard writer.startWriting() else { throw ViewerError.message("无法写入 MP4 文件。") }
            writer.startSession(atSourceTime: .zero)

            var pb: CVPixelBuffer?
            let status = CVPixelBufferCreate(kCFAllocatorDefault, w, h, kCVPixelFormatType_32ARGB, attrs as CFDictionary, &pb)
            guard status == kCVReturnSuccess, let pixelBuffer = pb else { throw ViewerError.message("无法分配视频像素缓冲。") }
            CVPixelBufferLockBaseAddress(pixelBuffer, [])
            do {
                defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
                guard let baseAddr = CVPixelBufferGetBaseAddress(pixelBuffer),
                      let ctx = CGContext(data: baseAddr, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer), space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue) else {
                    throw ViewerError.message("无法初始化视频绘制上下文。")
                }
                ctx.draw(scaled, in: CGRect(x: 0, y: 0, width: w, height: h))
            }

            let totalFrames = max(12, Int((dur * Double(outFPS)).rounded()))
            for idx in 0..<totalFrames {
                if Task.isCancelled {
                    writer.cancelWriting()
                    throw CancellationError()
                }
                while !input.isReadyForMoreMediaData {
                    if Task.isCancelled || writer.status != .writing { break }
                    try await Task.sleep(for: .milliseconds(10))
                }
                guard writer.status == .writing else {
                    throw writer.error ?? ViewerError.message("写入 MP4 视频中断。")
                }
                if !adaptor.append(pixelBuffer, withPresentationTime: CMTime(value: CMTimeValue(idx), timescale: CMTimeScale(outFPS))) {
                    throw writer.error ?? ViewerError.message("写入 MP4 视频帧失败。")
                }
            }
            input.markAsFinished()
            await writer.finishWriting()
            guard writer.status == .completed else {
                throw writer.error ?? ViewerError.message("完成 MP4 写入失败。")
            }
            try await verifyVideoOutput(url: tempURL, expectedDuration: dur)
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: tempURL, to: destination)
        }.value
    }

    static func exportLivePair(
        image: CGImage,
        videoURL: URL,
        folder: URL,
        stem: String,
        quality: Double,
        maxLength: Int,
        videoOptions: VideoTranscodeOptions = .init(),
        onProgress: TranscodeProgressHandler? = nil
    ) async throws -> URL {
        let jpgURL = ImageEngine.uniqueURL(in: folder, stem: stem, ext: "jpg")
        let pairStem = jpgURL.deletingPathExtension().lastPathComponent
        let movURL = folder.appendingPathComponent("\(pairStem).mov")
        try ImageEngine.export(image, to: jpgURL, kind: .jpeg, quality: quality, maxLength: maxLength)
        if videoURL.pathExtension.lowercased() == "mov" && videoOptions.effectiveMaxEdge == 0 && !videoOptions.trimEnabled {
            try? FileManager.default.removeItem(at: movURL)
            try FileManager.default.copyItem(at: videoURL, to: movURL)
            onProgress?(TranscodeProgress(fraction: 1.0, stage: "实况照片组导出完成"))
        } else {
            var movOpts = videoOptions
            if movOpts.codec == .vp9 { movOpts.codec = .auto }
            try await transcodeVideo(source: videoURL, destination: movURL, fileType: .mov, options: movOpts, onProgress: onProgress)
        }
        guard FileManager.default.fileExists(atPath: jpgURL.path),
              FileManager.default.fileExists(atPath: movURL.path) else {
            throw ViewerError.message("实况照片组导出不完整。")
        }
        return jpgURL
    }
}
