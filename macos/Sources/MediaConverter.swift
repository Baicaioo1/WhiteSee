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
    case videoMP4 = "MP4 视频 (H.264)"
    case videoMOV = "MOV 视频"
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
        case .animatedGIF: return "gif"
        }
    }

    static var imageTargets: [MediaConversionTarget] {
        [.png, .jpeg, .heic, .tiff, .bmp, .pdf, .imageToMP4]
    }

    static var videoTargets: [MediaConversionTarget] {
        [.videoMP4, .videoMOV, .animatedGIF, .framePNG, .frameJPEG, .livePair]
    }

    static var livePhotoTargets: [MediaConversionTarget] {
        [.animatedGIF, .videoMP4, .videoMOV, .png, .jpeg, .heic, .framePNG, .livePair]
    }

    static var motionTargets: [MediaConversionTarget] {
        videoTargets
    }
}

enum MediaConverter {
    static func transcodeVideo(source: URL, destination: URL, fileType: AVFileType) async throws {
        try? FileManager.default.removeItem(at: destination)
        let playable = try await VideoCompatibilityBridge.shared.preparePlayableURL(for: source)
        let asset = AVURLAsset(url: playable)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
            throw ViewerError.message("无法初始化视频导出任务。")
        }
        try await session.export(to: destination, as: fileType)
    }

    static func videoToGIF(source: URL, destination: URL, fps: Int = 12, maxEdge: Int = 640) async throws {
        let clampedFPS = max(2, min(24, fps))
        let targetMax = maxEdge > 0 ? min(1280, maxEdge) : 640
        let playable = try await VideoCompatibilityBridge.shared.preparePlayableURL(for: source)
        let meta = await VideoPlaybackController.probeMetadata(url: playable)
        let dur = max(0.2, min(15.0, meta.duration > 0 ? meta.duration : 3.0))
        let total = min(150, max(2, Int((dur * Double(clampedFPS)).rounded())))
        let times = (0..<total).map { idx in
            CMTime(seconds: dur * Double(idx) / Double(max(1, total)), preferredTimescale: 600)
        }

        try await Task.detached(priority: .userInitiated) {
            let asset = AVURLAsset(url: playable)
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 20)
            gen.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 20)
            gen.maximumSize = CGSize(width: targetMax, height: targetMax)

            let tempURL = destination.deletingLastPathComponent().appendingPathComponent(".whitesee-gif-\(UUID().uuidString).tmp")
            defer { try? FileManager.default.removeItem(at: tempURL) }
            guard let dest = CGImageDestinationCreateWithURL(tempURL as CFURL, UTType.gif.identifier as CFString, total, nil) else {
                throw ViewerError.message("无法创建 GIF 文件。")
            }
            CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
            let delay = 1.0 / Double(clampedFPS)
            let frameProps = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]] as CFDictionary
            var written = 0
            // Stream frames straight into CGImageDestination to avoid holding up to 150 uncompressed frames in RAM.
            for t in times {
                if Task.isCancelled { throw CancellationError() }
                autoreleasepool {
                    if let cg = try? gen.copyCGImage(at: t, actualTime: nil) {
                        CGImageDestinationAddImage(dest, cg, frameProps)
                        written += 1
                    }
                }
            }
            guard written > 0 else { throw ViewerError.message("无法从视频提取动画帧。") }
            guard CGImageDestinationFinalize(dest) else {
                throw ViewerError.message("保存 GIF 动图失败。")
            }
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: tempURL, to: destination)
        }.value
    }

    static func imageToMP4(image: CGImage, destination: URL, durationSeconds: Double = 3.0, maxEdge: Int = 0) async throws {
        let scaled = try ImageEngine.resized(image, maxLength: maxEdge > 0 ? maxEdge : 1920)
        let w = max(2, scaled.width - (scaled.width % 2))
        let h = max(2, scaled.height - (scaled.height % 2))
        let dur = max(0.5, min(30.0, durationSeconds))

        try await Task.detached(priority: .userInitiated) {
            try? FileManager.default.removeItem(at: destination)
            let writer = try AVAssetWriter(outputURL: destination, fileType: .mp4)
            let settings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.h264,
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

            let fps = 24
            let totalFrames = max(12, Int((dur * Double(fps)).rounded()))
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
                if !adaptor.append(pixelBuffer, withPresentationTime: CMTime(value: CMTimeValue(idx), timescale: CMTimeScale(fps))) {
                    throw writer.error ?? ViewerError.message("写入 MP4 视频帧失败。")
                }
            }
            input.markAsFinished()
            await writer.finishWriting()
            if writer.status == .failed, let err = writer.error { throw err }
        }.value
    }

    static func exportLivePair(image: CGImage, videoURL: URL, folder: URL, stem: String, quality: Double, maxLength: Int) async throws -> URL {
        let jpgURL = ImageEngine.uniqueURL(in: folder, stem: stem, ext: "jpg")
        let pairStem = jpgURL.deletingPathExtension().lastPathComponent
        let movURL = folder.appendingPathComponent("\(pairStem).mov")
        try ImageEngine.export(image, to: jpgURL, kind: .jpeg, quality: quality, maxLength: maxLength)
        if videoURL.pathExtension.lowercased() == "mov" {
            try? FileManager.default.removeItem(at: movURL)
            try FileManager.default.copyItem(at: videoURL, to: movURL)
        } else {
            try await transcodeVideo(source: videoURL, destination: movURL, fileType: .mov)
        }
        return jpgURL
    }
}
