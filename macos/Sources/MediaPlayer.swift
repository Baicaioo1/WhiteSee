import AppKit
@preconcurrency import AVFoundation
import CoreMedia
import ImageIO
import QuartzCore
import SwiftUI

enum LivePhotoDetector {
    private static let microVideoRegex = try? NSRegularExpression(pattern: #"MicroVideoOffset\s*[=>]\s*"?(\d+)"?"#)
    private static let mp4Signatures: [Data] = ["ftypmp42", "ftypisom", "ftypmp41", "ftypqt  ", "ftypM4V "].map { Data($0.utf8) }

    static func companionVideo(for imageURL: URL) -> URL? {
        let ext = imageURL.pathExtension.lowercased()
        guard ["heic", "heif", "jpg", "jpeg"].contains(ext) else { return nil }

        // 1. Apple Live Photo pair: direct sibling probe first before falling back to directory scan
        let baseURL = imageURL.deletingPathExtension()
        for movExt in ["mov", "MOV"] {
            let candidate = baseURL.appendingPathExtension(movExt)
            if FileManager.default.fileExists(atPath: candidate.path),
               ((try? candidate.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true) {
                return candidate
            }
        }
        let folder = imageURL.deletingLastPathComponent()
        let targetStem = baseURL.lastPathComponent.lowercased()
        if let children = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) {
            if let match = children.first(where: {
                $0.pathExtension.lowercased() == "mov"
                    && $0.deletingPathExtension().lastPathComponent.lowercased() == targetStem
                    && ((try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true)
            }) {
                return match
            }
        }

        // 2. Android / Google Motion Photo embedded MP4 after JPEG EOI (bounded streaming scan)
        guard ext == "jpg" || ext == "jpeg" else { return nil }
        guard let values = try? imageURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = values.fileSize, size > 8192, size <= 48 * 1024 * 1024 else { return nil }

        let cacheDir = FileManager.default.temporaryDirectory.appendingPathComponent("WhiteSeeMotion", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let safeName = VideoCompatibilityBridge.stableKey(for: imageURL) + ".mp4"
        let cached = cacheDir.appendingPathComponent(safeName)
        if let cachedSize = (try? cached.resourceValues(forKeys: [.fileSizeKey]).fileSize), cachedSize > 4096 {
            return cached
        }

        guard let fh = try? FileHandle(forReadingFrom: imageURL) else { return nil }
        defer { try? fh.close() }
        var mp4Start: Int64?

        let headLen = min(size, 512_000)
        if let headData = try? fh.read(upToCount: headLen),
           let headStr = String(data: headData, encoding: .utf8),
           let match = microVideoRegex?.firstMatch(in: headStr, range: NSRange(location: 0, length: headStr.utf16.count)),
           let range = Range(match.range(at: 1), in: headStr),
           let offset = Int64(headStr[range]) {
            let cand = Int64(size) - offset
            if cand > 4096, cand + 8 < Int64(size) {
                try? fh.seek(toOffset: UInt64(cand + 4))
                if let tag = try? fh.read(upToCount: 4), tag == Data("ftyp".utf8) {
                    mp4Start = cand
                }
            }
        }

        if mp4Start == nil {
            let chunkSize = 4 * 1024 * 1024
            let overlap = 16
            var pos: Int64 = 0
            var seenEOI = false
            var tail = Data()
            try? fh.seek(toOffset: 0)
            while pos < Int64(size) {
                guard let chunk = try? fh.read(upToCount: chunkSize), !chunk.isEmpty else { break }
                let buf = tail.isEmpty ? chunk : (tail + chunk)
                let bufStart = pos - Int64(tail.count)
                var searchFrom = buf.startIndex
                if !seenEOI {
                    if let eoi = buf.range(of: Data([0xFF, 0xD9])) {
                        seenEOI = true
                        searchFrom = eoi.upperBound
                    }
                }
                if seenEOI && searchFrom < buf.endIndex {
                    for sig in mp4Signatures {
                        if let r = buf.range(of: sig, in: searchFrom..<buf.endIndex), r.lowerBound >= 4 {
                            let b0 = r.lowerBound - 4
                            let boxSize = (UInt32(buf[b0]) << 24)
                                | (UInt32(buf[b0 + 1]) << 16)
                                | (UInt32(buf[b0 + 2]) << 8)
                                | UInt32(buf[b0 + 3])
                            if boxSize >= 8 && boxSize <= 64 {
                                mp4Start = bufStart + Int64(b0)
                                break
                            }
                        }
                    }
                }
                if mp4Start != nil { break }
                pos += Int64(chunk.count)
                if buf.count > overlap { tail = Data(buf.suffix(overlap)) } else { tail = buf }
            }
        }

        guard let start = mp4Start, start >= 0, Int64(size) - start > 4096 else { return nil }
        let tmp = cacheDir.appendingPathComponent("\(safeName).\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard FileManager.default.createFile(atPath: tmp.path, contents: nil),
              let out = try? FileHandle(forWritingTo: tmp) else { return nil }
        do {
            try fh.seek(toOffset: UInt64(start))
            while let slice = try fh.read(upToCount: 1024 * 1024), !slice.isEmpty {
                try out.write(contentsOf: slice)
            }
            try out.close()
            try? FileManager.default.removeItem(at: cached)
            try FileManager.default.moveItem(at: tmp, to: cached)
            VideoCompatibilityBridge.pruneTempCache(at: cacheDir)
            return cached
        } catch {
            try? out.close()
            return nil
        }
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
        guard duration.isFinite, fps.isFinite, duration > 0, fps > 0 else { return 0 }
        let safeDur = min(86_400 * 30, duration)
        let safeFPS = min(1000, fps)
        return max(1, Int((safeDur * safeFPS).rounded()))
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
        let bytes = Int64(values?.fileSize ?? Int(fileSizeBytes))

        var basicRows: [(String, String)] = [
            ("文件", url.lastPathComponent),
            ("位置", url.deletingLastPathComponent().path),
            ("容器格式", container.isEmpty ? Self.containerLabel(for: url) : container),
            ("大小", ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
        ]
        if let date = values?.creationDate { basicRows.append(("创建时间", ImageEngine.formatTimestamp(date))) }
        if let date = values?.contentModificationDate { basicRows.append(("修改时间", ImageEngine.formatTimestamp(date))) }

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
        case "mkv": return "MKV (Matroska)"
        case "webm": return "WebM (VP8/VP9/AV1)"
        case "avi": return "AVI (Audio Video Interleave)"
        case "wmv": return "WMV (Windows Media Video)"
        case "flv": return "FLV (Flash Video)"
        case "f4v": return "F4V (Flash MP4)"
        case "ts": return "TS (MPEG Transport Stream)"
        case "mts", "m2ts": return "M2TS (AVCHD / Blu-ray Stream)"
        case "mpg", "mpeg": return "MPEG (MPEG-1/2)"
        case "3gp": return "3GP (3GPP Multimedia)"
        case "3g2": return "3G2 (3GPP2 Multimedia)"
        case "ogv": return "OGV (Ogg Video)"
        case "vob": return "VOB (DVD Video)"
        case "asf": return "ASF (Advanced Systems Format)"
        case "rm", "rmvb": return "RMVB (RealMedia)"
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
        let safe = min(1000, fps)
        let rounded = safe.rounded()
        if abs(safe - rounded) < 0.05 { return "\(Int(rounded)) fps" }
        return String(format: "%.2f fps", safe)
    }

    static func bitrateLabel(_ bps: Double) -> String {
        guard bps.isFinite, bps > 0 else { return "—" }
        if bps >= 1_000_000 { return String(format: "%.2f Mbps", bps / 1_000_000) }
        return String(format: "%.0f kbps", bps / 1_000)
    }

    static func durationLabel(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00.00" }
        let safe = min(86_400 * 365, seconds)
        let totalSec = Int(safe)
        let h = totalSec / 3600
        let m = (totalSec % 3600) / 60
        let rem = safe - Double(h * 3600 + m * 60)
        if h > 0 { return String(format: "%d:%02d:%05.2f", h, m, rem) }
        return String(format: "%02d:%05.2f（%.2f 秒）", m, rem, safe)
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

/// Resolves non-Apple video containers (MKV/WebM/FLV/WMV/AVI/TS/RMVB, etc.) via system FFmpeg with cached fast remux/transcode.
actor VideoCompatibilityBridge {
    static let shared = VideoCompatibilityBridge()

    final class ProcessBox: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var cancelled = false

        func launch(_ p: Process) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if cancelled { return false }
            do {
                try p.run()
            } catch {
                return false
            }
            process = p
            return true
        }

        func cancel() {
            lock.lock()
            cancelled = true
            let p = process
            lock.unlock()
            guard let p, p.isRunning else { return }
            p.terminate()
            let pid = p.processIdentifier
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.0) { [weak p] in
                if let p, p.isRunning { kill(pid, SIGKILL) }
            }
        }
    }

    private struct ActiveEntry {
        let id: UUID
        let task: Task<URL, Error>
        var waiters: Set<UUID>
    }

    private var cachedPlayable: [String: URL] = [:]
    private var activeEntries: [String: ActiveEntry] = [:]

    nonisolated static func pruneTempCache(at dir: URL, maxBytes: Int64 = 512 * 1024 * 1024) {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        var entries: [(url: URL, size: Int64, mtime: Date)] = []
        var total: Int64 = 0
        for u in urls where !u.lastPathComponent.hasSuffix(".tmp") && !u.lastPathComponent.hasSuffix(".tmp.mp4") {
            guard let vals = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]),
                  vals.isRegularFile == true else { continue }
            let sz = Int64(vals.fileSize ?? 0)
            total += sz
            entries.append((u, sz, vals.contentModificationDate ?? .distantPast))
        }
        guard total > maxBytes else { return }
        entries.sort { $0.mtime < $1.mtime }
        for item in entries {
            guard total > maxBytes else { break }
            try? fm.removeItem(at: item.url)
            total -= item.size
        }
    }

    nonisolated static func findExecutable(_ name: String) -> URL? {
        var candidates: [String] = []
        if let res = Bundle.main.resourceURL {
            candidates.append(res.appendingPathComponent(name).path)
        }
        candidates.append(contentsOf: [
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
            "/usr/bin/\(name)"
        ])
        if let envPath = ProcessInfo.processInfo.environment["PATH"] {
            for dir in envPath.split(separator: ":") {
                candidates.append(String(dir) + "/" + name)
            }
        }
        let fm = FileManager.default
        for path in candidates where fm.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    nonisolated static func stableKey(for url: URL) -> String {
        let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let size = vals?.fileSize ?? 0
        let mtime = Int64(((vals?.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1000).rounded())
        let raw = "\(url.standardizedFileURL.path)|\(size)|\(mtime)"
        var hash: UInt64 = 14695981039346656037
        for byte in raw.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return String(format: "%016llx", hash)
    }

    private nonisolated static func runProcess(
        _ executable: URL,
        arguments: [String],
        timeoutSeconds: TimeInterval,
        cancelBox: ProcessBox? = nil
    ) -> (status: Int32, stdout: Data)? {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        if let cancelBox {
            guard cancelBox.launch(process) else { return nil }
        } else {
            do {
                try process.run()
            } catch {
                return nil
            }
        }
        let killer = DispatchWorkItem { [weak process] in
            guard let p = process, p.isRunning else { return }
            p.terminate()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.5) { [weak p] in
                if let p, p.isRunning { kill(p.processIdentifier, SIGKILL) }
            }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeoutSeconds, execute: killer)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        killer.cancel()
        return (process.terminationStatus, data)
    }

    nonisolated static func runCancellableProcess(
        _ executable: URL,
        arguments: [String],
        timeoutSeconds: TimeInterval
    ) async -> (status: Int32, stdout: Data)? {
        let box = ProcessBox()
        return await withTaskCancellationHandler {
            await Task.detached(priority: .utility) {
                runProcess(executable, arguments: arguments, timeoutSeconds: timeoutSeconds, cancelBox: box)
            }.value
        } onCancel: {
            box.cancel()
        }
    }

    private nonisolated static func parseFraction(_ text: String?) -> Double? {
        guard let text, !text.isEmpty else { return nil }
        let parts = text.split(separator: "/")
        if parts.count == 2, let a = Double(parts[0]), let b = Double(parts[1]), b > 0 {
            let val = a / b
            return val.isFinite && val > 0 ? val : nil
        }
        if let val = Double(text), val.isFinite, val > 0 { return val }
        return nil
    }

    nonisolated static func extractPosterImage(url: URL, maxDimension: Int) -> CGImage? {
        guard let ffmpeg = findExecutable("ffmpeg") else { return nil }
        let vfArgs = maxDimension > 0
            ? ["-vf", "scale='min(\(maxDimension),iw)':'min(\(maxDimension),ih)':force_original_aspect_ratio=decrease"]
            : []
        for seekAt in ["0.25", "0"] {
            let args = ["-hide_banner", "-loglevel", "error", "-ss", seekAt, "-i", url.path, "-frames:v", "1"]
                + vfArgs + ["-f", "image2pipe", "-vcodec", "png", "pipe:1"]
            guard let res = runProcess(ffmpeg, arguments: args, timeoutSeconds: 8),
                  res.status == 0,
                  !res.stdout.isEmpty,
                  let src = CGImageSourceCreateWithData(res.stdout as CFData, nil),
                  CGImageSourceGetCount(src) > 0,
                  let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { continue }
            return cg
        }
        return nil
    }

    nonisolated static func probeWithFFprobe(url: URL) -> VideoMetadataInfo? {
        guard let ffprobe = findExecutable("ffprobe"),
              let res = runProcess(
                  ffprobe,
                  arguments: ["-v", "quiet", "-print_format", "json", "-show_format", "-show_streams", url.path],
                  timeoutSeconds: 8
              ),
              res.status == 0,
              let root = (try? JSONSerialization.jsonObject(with: res.stdout)) as? [String: Any] else { return nil }

        var info = VideoMetadataInfo()
        info.container = VideoMetadataInfo.containerLabel(for: url)
        if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) {
            info.fileSizeBytes = Int64(size)
        }
        if let format = root["format"] as? [String: Any] {
            if let durStr = format["duration"] as? String, let d = Double(durStr), d.isFinite, d > 0 {
                info.duration = d
            }
            if let brStr = format["bit_rate"] as? String, let br = Double(brStr), br.isFinite, br > 0 {
                info.totalBitrateBps = br
            }
        }
        let streams = (root["streams"] as? [[String: Any]]) ?? []
        if let v = streams.first(where: { ($0["codec_type"] as? String) == "video" }) {
            var w = (v["width"] as? Int) ?? 0
            var h = (v["height"] as? Int) ?? 0
            var rot = 0
            if let tags = v["tags"] as? [String: Any], let rotStr = tags["rotate"] as? String, let deg = Int(rotStr) {
                rot = (deg % 360 + 360) % 360
            } else if let sideList = v["side_data_list"] as? [[String: Any]] {
                for sd in sideList {
                    if let rNum = sd["rotation"] as? NSNumber {
                        rot = (-rNum.intValue % 360 + 360) % 360
                        break
                    }
                }
            }
            if rot == 90 || rot == 270 { swap(&w, &h) }
            info.width = w
            info.height = h
            info.rotationDegrees = rot
            if let r = parseFraction(v["avg_frame_rate"] as? String) ?? parseFraction(v["r_frame_rate"] as? String) {
                info.fps = r
            }
            if info.duration <= 0, let durStr = v["duration"] as? String, let d = Double(durStr), d.isFinite, d > 0 {
                info.duration = d
            }
            if let cname = v["codec_name"] as? String, !cname.isEmpty {
                info.videoCodec = cname.uppercased()
            }
            if let tagStr = v["codec_tag_string"] as? String, !tagStr.isEmpty, !tagStr.contains("[") {
                info.videoFourCC = tagStr
            }
            if let brStr = v["bit_rate"] as? String, let br = Double(brStr), br.isFinite, br > 0 {
                info.videoBitrateBps = br
            }
            if let bitsStr = v["bits_per_raw_sample"] as? String, let b = Int(bitsStr), b > 0 {
                info.bitDepth = b
            }
            if let cp = v["color_primaries"] as? String { info.colorPrimaries = cp }
            if let ct = v["color_transfer"] as? String {
                info.transferFunction = ct
                let low = ct.lowercased()
                if low.contains("2084") { info.hdrLabel = "HDR10 (PQ)" }
                else if low.contains("hlg") || low.contains("arib-std-b67") { info.hdrLabel = "HLG HDR" }
            }
            if let cs = v["color_space"] as? String { info.ycbcrMatrix = cs }
        }
        if let a = streams.first(where: { ($0["codec_type"] as? String) == "audio" }) {
            info.hasAudio = true
            if let ac = a["codec_name"] as? String { info.audioCodec = ac.uppercased() }
            if let ch = a["channels"] as? Int {
                info.audioChannels = ch
                info.audioChannelLabel = VideoMetadataInfo.channelLabel(for: ch)
            }
            if let srStr = a["sample_rate"] as? String, let sr = Double(srStr), sr.isFinite {
                info.audioSampleRateHz = sr
            }
            if let brStr = a["bit_rate"] as? String, let br = Double(brStr), br.isFinite {
                info.audioBitrateBps = br
            }
        }
        return (info.width > 0 || info.duration > 0 || !info.videoCodec.isEmpty) ? info : nil
    }

    private nonisolated static func appendTail(_ chunk: Data, into buffer: inout Data, maxBytes: Int) {
        guard !chunk.isEmpty, maxBytes > 0 else { return }
        buffer.append(chunk)
        if buffer.count > maxBytes {
            buffer.removeFirst(buffer.count - maxBytes)
        }
    }

    nonisolated static func runFFmpegWithProgress(
        _ executable: URL,
        arguments: [String],
        timeoutSeconds: TimeInterval,
        expectedDuration: Double,
        cancelBox: ProcessBox,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) -> (status: Int32, stderrTail: String) {
        final class PipeAccumulator: @unchecked Sendable {
            private let lock = NSLock()
            var stdoutLine = ""
            var stderrTail = Data()
            var lastFrac: Double = 0
            let expectedDur: Double
            let onProgress: (@Sendable (Double) -> Void)?

            init(expectedDur: Double, onProgress: (@Sendable (Double) -> Void)?) {
                self.expectedDur = expectedDur
                self.onProgress = onProgress
            }

            func consumeStdout(_ data: Data) {
                guard !data.isEmpty else { return }
                var emit: Double?
                lock.lock()
                if let text = String(data: data, encoding: .utf8) {
                    stdoutLine += text
                    let parts = stdoutLine.components(separatedBy: .newlines)
                    if parts.count > 1 {
                        stdoutLine = parts.last ?? ""
                        for rawLine in parts.dropLast() {
                            let line = rawLine.trimmingCharacters(in: .whitespaces)
                            let sec: Double?
                            if line.hasPrefix("out_time_us="), let us = Double(line.dropFirst(12)), us >= 0 {
                                sec = us / 1_000_000.0
                            } else if line.hasPrefix("out_time_ms="), let us = Double(line.dropFirst(12)), us >= 0 {
                                sec = us / 1_000_000.0
                            } else if line == "progress=end" {
                                sec = expectedDur > 0 ? expectedDur : nil
                            } else {
                                sec = nil
                            }
                            if let sec, expectedDur > 0 {
                                let frac = min(0.96, max(0.0, sec / expectedDur))
                                if frac >= lastFrac + 0.005 || line == "progress=end" {
                                    lastFrac = frac
                                    emit = frac
                                }
                            }
                        }
                    }
                }
                lock.unlock()
                if let emit { onProgress?(emit) }
            }

            func consumeStderr(_ data: Data) {
                guard !data.isEmpty else { return }
                lock.lock()
                VideoCompatibilityBridge.appendTail(data, into: &stderrTail, maxBytes: 8192)
                lock.unlock()
            }

            func finalStderr() -> String {
                lock.lock()
                defer { lock.unlock() }
                return String(data: stderrTail, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            }
        }

        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        let acc = PipeAccumulator(expectedDur: expectedDuration, onProgress: onProgress)
        let drainGroup = DispatchGroup()
        drainGroup.enter()
        let outQ = DispatchQueue(label: "local.baicai.whitesee.ffmpeg.out")
        let errQ = DispatchQueue(label: "local.baicai.whitesee.ffmpeg.err")

        guard cancelBox.launch(process) else {
            drainGroup.leave()
            return (-1, "任务已取消或无法启动 FFmpeg。")
        }

        drainGroup.enter()
        outQ.async {
            while true {
                let chunk = outPipe.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                acc.consumeStdout(chunk)
            }
            drainGroup.leave()
        }
        errQ.async {
            while true {
                let chunk = errPipe.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                acc.consumeStderr(chunk)
            }
            drainGroup.leave()
        }

        let killer = DispatchWorkItem { [weak process] in
            guard let p = process, p.isRunning else { return }
            p.terminate()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.5) { [weak p] in
                if let p, p.isRunning { kill(p.processIdentifier, SIGKILL) }
            }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + max(30.0, timeoutSeconds), execute: killer)
        process.waitUntilExit()
        killer.cancel()
        drainGroup.wait()
        return (process.terminationStatus, acc.finalStderr())
    }

    func preparePlayableURL(for url: URL) async throws -> URL {
        let asset = AVURLAsset(url: url)
        let nativePlayable = (try? await asset.load(.isPlayable)) ?? false
        let videoTracks = (try? await asset.loadTracks(withMediaType: .video)) ?? []
        if nativePlayable && !videoTracks.isEmpty {
            return url
        }

        let key = Self.stableKey(for: url)
        if let cached = cachedPlayable[key], FileManager.default.fileExists(atPath: cached.path) {
            return cached
        }

        let cacheDir = FileManager.default.temporaryDirectory.appendingPathComponent("WhiteSeeVideoCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let dest = cacheDir.appendingPathComponent("\(key).mp4")
        if let sz = (try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize), sz > 1024 {
            cachedPlayable[key] = dest
            return dest
        }

        let entryID: UUID
        let task: Task<URL, Error>
        let waiterID = UUID()
        if var existing = activeEntries[key] {
            existing.waiters.insert(waiterID)
            activeEntries[key] = existing
            entryID = existing.id
            task = existing.task
        } else {
            let ext = url.pathExtension.uppercased()
            guard let ffmpeg = Self.findExecutable("ffmpeg") else {
                throw ViewerError.message("当前格式（.\(ext.isEmpty ? "VIDEO" : ext)）需 FFmpeg 支持：请在终端执行 brew install ffmpeg")
            }

            let sourcePath = url.path
            let srcMeta = Self.probeWithFFprobe(url: url)
            let srcDur = srcMeta?.duration ?? 0
            let dynTimeout = max(300.0, srcDur * 10.0 + 120.0)
            let created = Task.detached(priority: .userInitiated) { () async throws -> URL in
                let tmp = cacheDir.appendingPathComponent("\(key).\(UUID().uuidString).tmp.mp4")
                defer { try? FileManager.default.removeItem(at: tmp) }

                let attempts: [[String]] = [
                    ["-nostdin", "-y", "-hide_banner", "-loglevel", "error", "-fflags", "+genpts+discardcorrupt", "-i", sourcePath, "-map", "0:v:0", "-map", "0:a:0?", "-c", "copy", "-movflags", "+faststart", tmp.path],
                    ["-nostdin", "-y", "-hide_banner", "-loglevel", "error", "-fflags", "+genpts+discardcorrupt", "-i", sourcePath, "-map", "0:v:0", "-map", "0:a:0?", "-c:v", "copy", "-c:a", "aac", "-ac", "2", "-ar", "48000", "-b:a", "192k", "-movflags", "+faststart", tmp.path],
                    ["-nostdin", "-y", "-hide_banner", "-loglevel", "error", "-fflags", "+genpts+discardcorrupt", "-err_detect", "ignore_err", "-i", sourcePath, "-map", "0:v:0", "-map", "0:a:0?", "-vf", "scale=trunc(iw/2)*2:trunc(ih/2)*2", "-c:v", "h264_videotoolbox", "-q:v", "65", "-pix_fmt", "yuv420p", "-c:a", "aac", "-ac", "2", "-ar", "48000", "-b:a", "192k", "-max_muxing_queue_size", "2048", "-movflags", "+faststart", tmp.path],
                    ["-nostdin", "-y", "-hide_banner", "-loglevel", "error", "-fflags", "+genpts+discardcorrupt", "-err_detect", "ignore_err", "-i", sourcePath, "-map", "0:v:0", "-map", "0:a:0?", "-vf", "scale=trunc(iw/2)*2:trunc(ih/2)*2", "-c:v", "libx264", "-preset", "veryfast", "-crf", "20", "-pix_fmt", "yuv420p", "-c:a", "aac", "-ac", "2", "-ar", "48000", "-b:a", "192k", "-max_muxing_queue_size", "2048", "-movflags", "+faststart", tmp.path]
                ]

                var lastErr = ""
                for args in attempts {
                    try Task.checkCancellation()
                    try? FileManager.default.removeItem(at: tmp)
                    let box = ProcessBox()
                    let res = await withTaskCancellationHandler {
                        Self.runFFmpegWithProgress(ffmpeg, arguments: args, timeoutSeconds: dynTimeout, expectedDuration: srcDur, cancelBox: box)
                    } onCancel: {
                        box.cancel()
                    }
                    try Task.checkCancellation()
                    if res.status != 0 {
                        if !res.stderrTail.isEmpty { lastErr = res.stderrTail }
                        continue
                    }
                    guard let sz = (try? tmp.resourceValues(forKeys: [.fileSizeKey]).fileSize), sz > 1024 else {
                        lastErr = "输出文件为空"
                        continue
                    }
                    let checkAsset = AVURLAsset(url: tmp)
                    let playable = (try? await checkAsset.load(.isPlayable)) ?? false
                    if playable {
                        if srcDur >= 1.5, let outMeta = Self.probeWithFFprobe(url: tmp), outMeta.duration > 0, outMeta.duration < srcDur * 0.90 {
                            lastErr = String(format: "输出不完整（预期 %.1fs，实际 %.1fs）", srcDur, outMeta.duration)
                            continue
                        }
                        try? FileManager.default.removeItem(at: dest)
                        try FileManager.default.moveItem(at: tmp, to: dest)
                        Self.pruneTempCache(at: cacheDir)
                        return dest
                    }
                }
                let detail = lastErr.isEmpty ? "" : "（\(String(lastErr.prefix(220)))）"
                throw ViewerError.message("无法转换播放该视频格式（.\(ext.isEmpty ? "VIDEO" : ext)）\(detail)")
            }
            entryID = UUID()
            activeEntries[key] = ActiveEntry(id: entryID, task: created, waiters: [waiterID])
            task = created
        }

        defer {
            releaseWaiter(key: key, entryID: entryID, waiterID: waiterID, cancelIfIdle: false)
        }
        return try await withTaskCancellationHandler {
            let result = try await task.value
            cachedPlayable[key] = result
            return result
        } onCancel: {
            Task { await self.releaseWaiter(key: key, entryID: entryID, waiterID: waiterID, cancelIfIdle: true) }
        }
    }

    private func releaseWaiter(key: String, entryID: UUID, waiterID: UUID, cancelIfIdle: Bool) {
        guard var entry = activeEntries[key], entry.id == entryID else { return }
        entry.waiters.remove(waiterID)
        if entry.waiters.isEmpty {
            activeEntries.removeValue(forKey: key)
            if cancelIfIdle {
                entry.task.cancel()
            }
        } else {
            activeEntries[key] = entry
        }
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
        gen.maximumSize = CGSize(width: 640, height: 420)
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
    @Published var volume: Float = Float(min(1, max(0, ViewerSettings.shared.videoVolume)))
    @Published var isMuted = ViewerSettings.shared.videoMuted
    @Published var compatibilityMessage: String?
    @Published var activeVideoURL: URL?
    private var playbackURL: URL?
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
    private var previewLoopID = UUID()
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
        guard duration.isFinite, fps.isFinite, duration > 0, fps > 0 else { return 1 }
        let safeCur = min(86_400 * 30, max(0, currentTime.isFinite ? currentTime : 0))
        let safeFPS = min(1000, fps)
        return min(totalFrames, max(1, Int((safeCur * safeFPS).rounded()) + 1))
    }

    var totalFrames: Int {
        guard duration.isFinite, fps.isFinite, duration > 0, fps > 0 else { return 1 }
        let safeDur = min(86_400 * 30, duration)
        let safeFPS = min(1000, fps)
        return max(1, Int((safeDur * safeFPS).rounded()))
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
        let settings = ViewerSettings.shared
        let initVol = Float(min(1, max(0, settings.videoVolume)))
        volume = initVol
        isMuted = settings.videoMuted
        player.volume = initVol
        player.isMuted = settings.videoMuted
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

    private func attachPlayerItem(playableURL: URL, startPlayback: Bool) {
        let asset = AVURLAsset(url: playableURL)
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
        if startPlayback {
            player.rate = rate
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
        playbackURL = url
        compatibilityMessage = nil
        currentTime = 0
        duration = 0
        fps = 30
        metadata = nil
        filmstrip = []
        scrubPreview = nil
        isLoaded = true
        isPlaying = autoplay
        player.volume = volume
        player.isMuted = isMuted

        let ext = url.pathExtension.lowercased()
        let isAppleContainer = ["mp4", "mov", "m4v"].contains(ext)
        if isAppleContainer {
            attachPlayerItem(playableURL: url, startPlayback: autoplay)
        } else {
            player.replaceCurrentItem(with: nil)
        }

        let gen = previewGenerator
        metadataTask = Task { [weak self] in
            await gen.reset()
            var resolvedURL = url
            let probeAsset = AVURLAsset(url: url)
            let nativePlayable = (try? await probeAsset.load(.isPlayable)) ?? false
            let nativeTracks = (try? await probeAsset.loadTracks(withMediaType: .video)) ?? []

            if !nativePlayable || nativeTracks.isEmpty || !isAppleContainer {
                guard !Task.isCancelled, let self, self.loadGeneration == token else { return }
                if !nativePlayable || nativeTracks.isEmpty {
                    self.compatibilityMessage = "正在兼容转换 \(ext.uppercased())…"
                }
                do {
                    resolvedURL = try await VideoCompatibilityBridge.shared.preparePlayableURL(for: url)
                } catch {
                    guard !Task.isCancelled, self.loadGeneration == token else { return }
                    self.compatibilityMessage = error.localizedDescription
                    let meta = await Self.probeMetadata(url: url)
                    guard !Task.isCancelled, self.loadGeneration == token else { return }
                    self.duration = max(0, meta.duration)
                    self.fps = max(1, meta.fps)
                    self.metadata = meta
                    self.onMetadataReady?(url, meta)
                    return
                }
                guard !Task.isCancelled, self.loadGeneration == token else { return }
                self.compatibilityMessage = nil
                self.playbackURL = resolvedURL
                if !isAppleContainer || resolvedURL != url {
                    self.attachPlayerItem(playableURL: resolvedURL, startPlayback: self.isPlaying)
                }
            }

            guard !Task.isCancelled, let self, self.loadGeneration == token else { return }
            self.playbackURL = resolvedURL
            var meta = await Self.probeMetadata(url: url)
            if (meta.duration <= 0 || meta.width == 0), resolvedURL != url {
                let fallbackMeta = await Self.probeMetadata(url: resolvedURL)
                if meta.duration <= 0 { meta.duration = fallbackMeta.duration }
                if meta.width == 0 { meta.width = fallbackMeta.width; meta.height = fallbackMeta.height }
                if meta.fps <= 0 { meta.fps = fallbackMeta.fps }
                if meta.videoCodec.isEmpty { meta.videoCodec = fallbackMeta.videoCodec }
            }
            guard !Task.isCancelled, self.loadGeneration == token else { return }
            self.duration = max(0, meta.duration)
            self.fps = max(1, meta.fps)
            self.metadata = meta
            self.onMetadataReady?(url, meta)

            guard meta.duration > 0.05 else { return }
            self.startProgressiveFilmstrip(url: resolvedURL, duration: meta.duration, token: token)
        }
    }

    private func startProgressiveFilmstrip(url: URL, duration: Double, token: UUID) {
        let count = 16
        filmstrip = Array(repeating: nil, count: count)
        filmstripTask?.cancel()
        filmstripTask = Task.detached(priority: .utility) { [weak self] in
            let asset = AVURLAsset(url: url)
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 360, height: 240)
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
            await withTaskCancellationHandler {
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
            } onCancel: {
                gen.cancelAllCGImageGeneration()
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
        playbackURL = nil
        compatibilityMessage = nil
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

    func setVolume(_ newVolume: Float) {
        guard newVolume.isFinite else { return }
        let clamped = max(0, min(1, newVolume))
        volume = clamped
        player.volume = clamped
        if clamped > 0.001 && isMuted {
            isMuted = false
            player.isMuted = false
            ViewerSettings.shared.videoMuted = false
        }
        ViewerSettings.shared.videoVolume = Double(clamped)
    }

    func toggleMute() {
        isMuted.toggle()
        if !isMuted && volume <= 0.001 {
            volume = 0.7
            player.volume = 0.7
            ViewerSettings.shared.videoVolume = 0.7
        }
        player.isMuted = isMuted
        ViewerSettings.shared.videoMuted = isMuted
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
        guard let url = playbackURL ?? activeVideoURL, seconds.isFinite else { return }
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
            let loopID = UUID()
            previewLoopID = loopID
            let gen = previewGenerator
            previewLoopTask = Task { [weak self] in
                while let self, !Task.isCancelled, self.loadGeneration == token, self.previewLoopID == loopID {
                    guard let next = self.pendingPreviewTarget else { break }
                    self.pendingPreviewTarget = nil
                    let dur = self.duration
                    let cg = await gen.frame(url: next.url, at: next.seconds, duration: dur, exact: next.exact)
                    guard !Task.isCancelled, self.loadGeneration == token, self.previewLoopID == loopID else { break }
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
                if let self, self.previewLoopID == loopID {
                    self.previewLoopTask = nil
                }
            }
        }

        // Refine frame accuracy if pointer pauses briefly during drag on short/medium videos.
        refinePreviewTask?.cancel()
        if !exact && duration > 0 && duration <= 120 {
            let token = loadGeneration
            refinePreviewTask = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
                guard let self, self.loadGeneration == token, (self.playbackURL ?? self.activeVideoURL) == url else { return }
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
        guard let url = playbackURL ?? activeVideoURL else {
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
                if rect.width.isFinite, rect.height.isFinite, rect.width != 0, rect.height != 0 {
                    info.width = Int(min(65536, abs(rect.width).rounded()))
                    info.height = Int(min(65536, abs(rect.height).rounded()))
                }
                let angle = atan2(transform.b, transform.a) * 180.0 / .pi
                info.rotationDegrees = angle.isFinite ? ((Int(angle.rounded()) % 360 + 360) % 360) : 0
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
                info.captureDate = ImageEngine.formatTimestamp(d)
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

        if info.width == 0 || info.height == 0 || info.duration <= 0 || info.videoCodec.isEmpty {
            if let ff = VideoCompatibilityBridge.probeWithFFprobe(url: url) {
                if info.width == 0 { info.width = ff.width; info.height = ff.height; info.rotationDegrees = ff.rotationDegrees }
                if info.duration <= 0 { info.duration = ff.duration }
                if info.fps <= 0 || info.fps == 30 { if ff.fps > 0 { info.fps = ff.fps } }
                if info.videoCodec.isEmpty { info.videoCodec = ff.videoCodec; info.videoFourCC = ff.videoFourCC }
                if info.videoBitrateBps <= 0 { info.videoBitrateBps = ff.videoBitrateBps }
                if info.totalBitrateBps <= 0 { info.totalBitrateBps = ff.totalBitrateBps }
                if info.bitDepth == nil { info.bitDepth = ff.bitDepth }
                if info.colorPrimaries.isEmpty { info.colorPrimaries = ff.colorPrimaries }
                if info.transferFunction.isEmpty { info.transferFunction = ff.transferFunction }
                if info.ycbcrMatrix.isEmpty { info.ycbcrMatrix = ff.ycbcrMatrix }
                if info.hdrLabel.isEmpty { info.hdrLabel = ff.hdrLabel }
                if !info.hasAudio && ff.hasAudio {
                    info.hasAudio = true
                    info.audioCodec = ff.audioCodec
                    info.audioChannels = ff.audioChannels
                    info.audioChannelLabel = ff.audioChannelLabel
                    info.audioSampleRateHz = ff.audioSampleRateHz
                    info.audioBitrateBps = ff.audioBitrateBps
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
