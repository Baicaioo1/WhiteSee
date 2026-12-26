import AppKit
import AVFoundation
import ImageIO
import CoreImage
import PDFKit
import UniformTypeIdentifiers
import Vision
import QuickLookThumbnailing

enum ViewerError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
}

enum ImageEdit: Equatable {
    case rotate, flipHorizontal, flipVertical, crop(CGRect)
}

enum MediaKind: Equatable {
    case none
    case image
    case animatedImage
    case livePhoto
    case video
    case document

    var badgeTitle: String? {
        switch self {
        case .video: return "视频"
        case .livePhoto: return "LIVE"
        case .animatedImage: return "动图"
        case .document: return "文档"
        case .image, .none: return nil
        }
    }

    var badgeSymbol: String? {
        switch self {
        case .video: return "video.fill"
        case .livePhoto: return "livephoto"
        case .animatedImage: return "sparkles.rectangle.stack"
        case .document: return "doc.richtext"
        case .image, .none: return nil
        }
    }

    var inspectorTitle: String {
        switch self {
        case .video: return "视频信息"
        case .livePhoto: return "实况照片信息"
        case .animatedImage: return "动图信息"
        case .document: return "文档信息"
        case .image, .none: return "图片信息"
        }
    }

    var infoTooltip: String { "\(inspectorTitle) I" }
    var supportsImageEditing: Bool { self != .video && self != .none }
    var supportsOCR: Bool { self != .video && self != .none }
    var supportsSubjectExtraction: Bool { self == .image || self == .livePhoto }
}

struct DetailSection {
    let title: String
    var rows: [(String, String)]
}

struct ImageDetails {
    var rows: [(String, String)] = []
    var sections: [DetailSection] = []
    var width = 0
    var height = 0
    var pages = 1
    var frameCount = 1
    var isAnimated = false
    var isDocument = false
    var captureDate = ""
    var videoSummary = ""
}

struct RenderedImage {
    let cgImage: CGImage
    let displayImage: NSImage
    let details: ImageDetails
}

enum ExportKind: String, CaseIterable, Identifiable {
    case png = "PNG", jpeg = "JPEG", heic = "HEIC", tiff = "TIFF", bmp = "BMP", pdf = "PDF"
    var id: String { rawValue }
    var type: UTType { switch self { case .png: return .png; case .jpeg: return .jpeg; case .heic: return .heic; case .tiff: return .tiff; case .bmp: return .bmp; case .pdf: return .pdf } }
    var ext: String { type.preferredFilenameExtension ?? "png" }
}

enum ImageEngine {
    static let context = CIContext(options: [.cacheIntermediates: false])
    static func outputSpace(_ cg: CGImage) -> CGColorSpace { if let space = cg.colorSpace, space.model == .rgb { return space }; return CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB() }
    static func editingFormat(_ cg: CGImage) -> CIFormat { cg.bitsPerComponent > 8 ? .RGBA16 : .RGBA8 }
    static let thumbnails: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.countLimit = 600
        cache.totalCostLimit = 96 * 1024 * 1024
        return cache
    }()
    static let extensions: Set<String> = ["jpg", "jpeg", "jpe", "jfif", "png", "gif", "webp", "heic", "heif", "avif", "bmp", "tif", "tiff", "ico", "icns", "svg", "pdf", "psd", "ai", "eps", "ps", "sketch", "jp2", "jxl", "dng", "cr2", "cr3", "nef", "nrw", "arw", "raf", "rw2", "orf", "pef", "srw", "raw", "exr", "hdr", "tga"]
    static let videoExtensions: Set<String> = [
        "mp4", "mov", "m4v", "mkv", "webm", "avi", "wmv",
        "flv", "f4v", "ts", "mts", "m2ts", "mpg", "mpeg",
        "3gp", "3g2", "ogv", "vob", "asf", "rm", "rmvb"
    ]
    static let liveStillExtensions: Set<String> = ["heic", "heif", "jpg", "jpeg"]
    static let documentExtensions: Set<String> = ["pdf", "ai"]

    static func isVideo(_ url: URL) -> Bool {
        videoExtensions.contains(url.pathExtension.lowercased())
    }

    static func isSupported(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if extensions.contains(ext) || videoExtensions.contains(ext) { return true }
        return UTType(filenameExtension: ext)?.conforms(to: .image) == true
    }

    static func files(in folder: URL, recursive: Bool, filter: String = "") -> [URL] {
        (try? readableFiles(in: folder, recursive: recursive, filter: filter)) ?? []
    }

    private static let skipScanDirectories: Set<String> = ["__pycache__", "node_modules"]

    private static func allowedExtensions(from filter: String) -> Set<String> {
        Set(
            filter.lowercased()
                .split(whereSeparator: { ",; ，；".contains($0) })
                .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: ". ")) }
                .filter { !$0.isEmpty }
        )
    }

    private static func partitionEntries(
        _ children: [URL],
        includeSubdirs: Bool,
        allowed: Set<String>
    ) -> (media: [URL], dirs: [URL]) {
        var media: [URL] = []
        var dirs: [URL] = []
        for child in children {
            let rv = try? child.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey])
            if rv?.isSymbolicLink == true { continue }
            if rv?.isDirectory == true {
                if includeSubdirs && !skipScanDirectories.contains(child.lastPathComponent.lowercased()) {
                    dirs.append(child)
                }
                continue
            }
            if rv?.isRegularFile == true && isSupported(child) && (allowed.isEmpty || allowed.contains(child.pathExtension.lowercased())) {
                media.append(child)
            }
        }
        return (media, dirs)
    }

    private static func collapseLiveCompanions(_ urls: [URL], allowed: Set<String>) -> [URL] {
        var seenPaths = Set<String>()
        let uniqueMatches = urls.filter {
            seenPaths.insert($0.standardizedFileURL.resolvingSymlinksInPath().path).inserted
        }
        guard allowed.isEmpty else { return uniqueMatches }
        var liveKeys = Set<String>()
        for url in uniqueMatches where liveStillExtensions.contains(url.pathExtension.lowercased()) {
            let dir = url.deletingLastPathComponent().path.lowercased()
            let stem = url.deletingPathExtension().lastPathComponent.lowercased()
            liveKeys.insert("\(dir)|\(stem)")
        }
        guard !liveKeys.isEmpty else { return uniqueMatches }
        return uniqueMatches.filter { url in
            guard url.pathExtension.lowercased() == "mov" else { return true }
            let dir = url.deletingLastPathComponent().path.lowercased()
            let stem = url.deletingPathExtension().lastPathComponent.lowercased()
            return !liveKeys.contains("\(dir)|\(stem)")
        }
    }

    static func firstReadableMedia(in folder: URL, recursive: Bool, filter: String = "") throws -> URL? {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]
        let allowed = allowedExtensions(from: filter)
        let options: FileManager.DirectoryEnumerationOptions = [.skipsHiddenFiles, .skipsPackageDescendants]
        let topChildren = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: options)

        let top = partitionEntries(topChildren, includeSubdirs: recursive, allowed: allowed)
        if !top.media.isEmpty {
            let candidates = collapseLiveCompanions(top.media, allowed: allowed)
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            if let first = candidates.first { return first }
        }
        guard recursive, !top.dirs.isEmpty else { return nil }

        var queue = top.dirs.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        var head = 0
        while head < queue.count {
            let dir = queue[head]
            head += 1
            guard let children = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: options) else { continue }
            let scanned = partitionEntries(children, includeSubdirs: true, allowed: allowed)
            if !scanned.media.isEmpty {
                let candidates = collapseLiveCompanions(scanned.media, allowed: allowed)
                    .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
                if let first = candidates.first { return first }
            }
            if !scanned.dirs.isEmpty {
                let sortedDirs = scanned.dirs.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
                queue.append(contentsOf: sortedDirs)
            }
        }
        return nil
    }

    static func readableFiles(in folder: URL, recursive: Bool, filter: String = "") throws -> [URL] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey, .creationDateKey]
        let allowed = allowedExtensions(from: filter)
        let options: FileManager.DirectoryEnumerationOptions = [.skipsHiddenFiles, .skipsPackageDescendants]
        let topChildren = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: options)

        let initial = partitionEntries(topChildren, includeSubdirs: recursive, allowed: allowed)
        if !recursive {
            return collapseLiveCompanions(initial.media, allowed: allowed)
        }

        var rawMatches = initial.media
        var stack: [URL] = initial.dirs.reversed()
        while let dir = stack.popLast() {
            guard let children = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: options) else { continue }
            let part = partitionEntries(children, includeSubdirs: true, allowed: allowed)
            rawMatches.append(contentsOf: part.media)
            if !part.dirs.isEmpty {
                stack.append(contentsOf: part.dirs.reversed())
            }
        }
        return collapseLiveCompanions(rawMatches, allowed: allowed)
    }

    private static let detailDateLock = NSLock()
    private static let detailDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return df
    }()
    static func formatTimestamp(_ date: Date) -> String {
        detailDateLock.lock()
        defer { detailDateLock.unlock() }
        return detailDateFormatter.string(from: date)
    }

    static func details(_ url: URL, page: Int = 0) -> ImageDetails {
        var result = ImageDetails()
        let ext = url.pathExtension.lowercased()
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .creationDateKey, .contentModificationDateKey])

        var basicRows: [(String, String)] = [
            ("文件", url.lastPathComponent),
            ("位置", url.deletingLastPathComponent().path),
            ("大小", ByteCountFormatter.string(fromByteCount: Int64(values?.fileSize ?? 0), countStyle: .file))
        ]
        if let date = values?.creationDate { basicRows.append(("创建时间", formatTimestamp(date))) }
        if let date = values?.contentModificationDate { basicRows.append(("修改时间", formatTimestamp(date))) }

        if isVideo(url) {
            let streamRows: [(String, String)] = [
                ("容器格式", VideoMetadataInfo.containerLabel(for: url)),
                ("状态", "正在解析音视频轨道与色彩参数…")
            ]
            result.sections = [
                DetailSection(title: "基本信息", rows: basicRows),
                DetailSection(title: "视频流", rows: streamRows)
            ]
            result.rows = basicRows + streamRows
            return result
        }

        if documentExtensions.contains(ext), let doc = PDFDocument(url: url) {
            result.isDocument = true
            result.pages = max(1, doc.pageCount)
            var docRows: [(String, String)] = [("文档格式", ext.uppercased()), ("PDF 页数", "\(doc.pageCount) 页")]
            if let p = doc.page(at: min(max(0, page), max(0, doc.pageCount - 1))) {
                let rect = p.bounds(for: .mediaBox)
                if rect.width.isFinite, rect.height.isFinite, rect.width > 0, rect.height > 0 {
                    result.width = Int(min(65536, rect.width.rounded()))
                    result.height = Int(min(65536, rect.height.rounded()))
                    docRows.append(("当前页尺寸", "\(result.width) × \(result.height) pt"))
                }
            }
            if let attrs = doc.documentAttributes {
                if let author = attrs[PDFDocumentAttribute.authorAttribute] as? String, !author.isEmpty { docRows.append(("作者", author)) }
                if let creator = attrs[PDFDocumentAttribute.creatorAttribute] as? String, !creator.isEmpty { docRows.append(("创建工具", creator)) }
            }
            result.sections = [
                DetailSection(title: "基本信息", rows: basicRows),
                DetailSection(title: "文档信息", rows: docRows)
            ]
            result.rows = basicRows + docRows
            return result
        }

        var imageRows: [(String, String)] = []
        if !ext.isEmpty { imageRows.append(("文件格式", ext.uppercased())) }
        if ext == "sketch" { imageRows.append(("显示方式", "Sketch 内嵌预览（导出为预览图尺寸）")) }

        var cameraRows: [(String, String)] = []
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
            let count = CGImageSourceGetCount(source)
            if count > 0 {
                let safePage = min(max(0, page), count - 1)
                if let props = CGImageSourceCopyPropertiesAtIndex(source, safePage, nil) as? [String: Any] {
                    result.width = props[kCGImagePropertyPixelWidth as String] as? Int ?? 0
                    result.height = props[kCGImagePropertyPixelHeight as String] as? Int ?? 0
                    let orientation = props[kCGImagePropertyOrientation as String] as? Int ?? 1
                    if orientation >= 5 { swap(&result.width, &result.height) }

                    if ["tif", "tiff", "ico", "icns"].contains(ext) {
                        result.pages = count
                        if count > 1 { result.isDocument = true; imageRows.append(("页数", "\(count) 页")) }
                    } else if ["gif", "webp", "png"].contains(ext), count > 1 {
                        result.frameCount = count
                        result.isAnimated = true
                        imageRows.append(("动图帧数", "\(count) 帧"))
                    }

                    if result.width > 0 && result.height > 0 {
                        let ratio = VideoMetadataInfo.aspectRatioLabel(width: result.width, height: result.height)
                        imageRows.append(("原始像素", "\(result.width) × \(result.height)" + (ratio.isEmpty ? "" : " (\(ratio))")))
                    }
                    if let color = props[kCGImagePropertyColorModel as String] { imageRows.append(("色彩模型", "\(color)")) }
                    if let profile = props[kCGImagePropertyProfileName as String] { imageRows.append(("色彩配置", "\(profile)")) }
                    if let depth = props[kCGImagePropertyDepth as String] { imageRows.append(("位深", "\(depth) bit")) }

                    if let exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any] {
                        let fields = [("DateTimeOriginal", "拍摄时间"), ("LensModel", "镜头"), ("FNumber", "光圈 ƒ"), ("ExposureTime", "曝光时间 / 秒"), ("ISOSpeedRatings", "ISO"), ("FocalLength", "焦距 / mm"), ("ExposureBiasValue", "曝光补偿")]
                        for (key, label) in fields { if let value = exif[key] { cameraRows.append((label, "\(value)")) } }
                        result.captureDate = exif["DateTimeOriginal"] as? String ?? ""
                    }
                    if let tiff = props[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
                        for (key, label) in [("Make", "品牌"), ("Model", "相机"), ("Software", "软件")] { if let value = tiff[key] { cameraRows.append((label, "\(value)")) } }
                    }
                    if let gps = props[kCGImagePropertyGPSDictionary as String] as? [String: Any], let lat = gps["Latitude"] as? Double, let lon = gps["Longitude"] as? Double {
                        let a = gps["LatitudeRef"] as? String == "S" ? -lat : lat
                        let b = gps["LongitudeRef"] as? String == "W" ? -lon : lon
                        cameraRows.append(("GPS", String(format: "%.6f, %.6f", a, b)))
                    }
                }
            }
        }

        result.sections = [DetailSection(title: "基本信息", rows: basicRows)]
        if !imageRows.isEmpty { result.sections.append(DetailSection(title: result.isAnimated ? "动图参数" : "图像参数", rows: imageRows)) }
        if !cameraRows.isEmpty { result.sections.append(DetailSection(title: "拍摄与相机", rows: cameraRows)) }
        result.rows = basicRows + imageRows + cameraRows
        return result
    }

    static func baseImage(_ url: URL, page: Int = 0, maxDimension: Int? = nil) throws -> CGImage {
        if isVideo(url) {
            let asset = AVURLAsset(url: url)
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            let isSmallThumb = (maxDimension ?? 960) <= 300
            let tolerance = isSmallThumb ? CMTime.positiveInfinity : CMTime(seconds: 1.0, preferredTimescale: 600)
            gen.requestedTimeToleranceBefore = tolerance
            gen.requestedTimeToleranceAfter = tolerance
            let capped = min(maxDimension ?? 960, 960)
            if capped > 0 { gen.maximumSize = CGSize(width: capped, height: capped) }
            let probeTimes = [CMTime.zero, CMTime(seconds: 0.25, preferredTimescale: 600)]
            for t in probeTimes {
                if let cg = try? gen.copyCGImage(at: t, actualTime: nil) { return cg }
            }
            if let ffPoster = VideoCompatibilityBridge.extractPosterImage(url: url, maxDimension: capped) {
                return ffPoster
            }
            // Fallback placeholder poster if first keyframes fail, so AVPlayer / compat loader can handle it safely.
            let color = CGColorSpaceCreateDeviceRGB()
            if let ctx = CGContext(data: nil, width: 16, height: 9, bitsPerComponent: 8, bytesPerRow: 0, space: color, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) {
                ctx.setFillColor(CGColor(gray: 0.05, alpha: 1))
                ctx.fill(CGRect(x: 0, y: 0, width: 16, height: 9))
                if let placeholder = ctx.makeImage() { return placeholder }
            }
            throw ViewerError.message("无法读取视频首帧（\(url.lastPathComponent)）。")
        }
        if documentExtensions.contains(url.pathExtension.lowercased()), let doc = PDFDocument(url: url) {
            guard page >= 0, page < doc.pageCount, let pdfPage = doc.page(at: page) else { throw ViewerError.message("无法读取 PDF 页面。") }
            let rect = pdfPage.bounds(for: .mediaBox)
            guard rect.width.isFinite, rect.height.isFinite, rect.width > 0, rect.height > 0 else {
                throw ViewerError.message("PDF 页面尺寸无效。")
            }
            let length = CGFloat(maxDimension ?? 4096)
            let ratio = min(length / max(rect.width, rect.height), 4)
            let image = pdfPage.thumbnail(of: NSSize(width: max(1, rect.width * ratio), height: max(1, rect.height * ratio)), for: .mediaBox)
            if let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) { return cg }
        }
        if url.pathExtension.lowercased() == "sketch" {
            let process = Process(); let pipe = Pipe(); process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            process.arguments = ["-p", "-P", "", url.path, "previews/preview.png"]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            if (try? process.run()) != nil {
                let timeoutWork = DispatchWorkItem { [weak process] in
                    guard let p = process, p.isRunning else { return }
                    p.terminate()
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.0) { [weak p] in
                        if let p, p.isRunning { kill(p.processIdentifier, SIGKILL) }
                    }
                }
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 15, execute: timeoutWork)
                var data = Data()
                while true {
                    let chunk = pipe.fileHandleForReading.readData(ofLength: 1024 * 1024)
                    if chunk.isEmpty { break }
                    if data.count + chunk.count > 96 * 1024 * 1024 {
                        timeoutWork.cancel()
                        process.terminate()
                        pipe.fileHandleForReading.closeFile()
                        process.waitUntilExit()
                        throw ViewerError.message("Sketch 内嵌预览过大，无法安全载入。")
                    }
                    data.append(chunk)
                }
                process.waitUntilExit()
                timeoutWork.cancel()
                if process.terminationStatus == 0, let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0, let image = CGImageSourceCreateImageAtIndex(source, 0, nil) { return image }
            }
        }
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
            let count = CGImageSourceGetCount(source)
            if count > 0 {
                let index = min(max(0, page), count - 1)
                if let maxDimension {
                    let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: maxDimension, kCGImageSourceShouldCacheImmediately: true]
                    if let cg = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) { return cg }
                } else if let cg = CGImageSourceCreateImageAtIndex(source, index, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) {
                    let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any]
                    let orientation = props?[kCGImagePropertyOrientation as String] as? Int32 ?? 1
                    if orientation == 1 { return cg }
                    let ci = CIImage(cgImage: cg).oriented(forExifOrientation: orientation)
                    if let oriented = context.createCGImage(ci, from: ci.extent, format: editingFormat(cg), colorSpace: outputSpace(cg)) { return oriented }
                }
            }
        }
        let fileBytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if fileBytes > 0, fileBytes <= 64 * 1024 * 1024,
           let image = NSImage(contentsOf: url),
           let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return cg
        }
        if ["ai", "eps", "ps", "sketch"].contains(url.pathExtension.lowercased()) {
            let semaphore = DispatchSemaphore(value: 0)
            var preview: CGImage?
            let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: maxDimension ?? 2400, height: maxDimension ?? 2400), scale: 1, representationTypes: .thumbnail)
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { result, _ in preview = result?.cgImage; semaphore.signal() }
            if semaphore.wait(timeout: .now() + 12) == .success, let preview { return preview }
            QLThumbnailGenerator.shared.cancel(request)
        }
        // ImageIO returns nil both for unreadable files and for unsupported image data.
        let file = try FileHandle(forReadingFrom: url)
        try file.close()
        throw ViewerError.message("macOS 无法解码这张图片（\(url.pathExtension.uppercased())）。你仍可浏览文件夹中的其他图片。")
    }

    static func apply(_ edits: [ImageEdit], to original: CGImage) throws -> CGImage {
        if edits.isEmpty { return original }
        var ci = CIImage(cgImage: original)
        for edit in edits {
            switch edit {
            case .rotate: ci = ci.oriented(.right)
            case .flipHorizontal: ci = ci.oriented(.upMirrored)
            case .flipVertical: ci = ci.oriented(.downMirrored)
            case .crop(let normalized):
                let e = ci.extent
                let pixels = CropGeometry.pixels(normalized, size: e.size)
                let box = pixels.offsetBy(dx: e.minX, dy: e.minY).intersection(e)
                guard box.width > 0, box.height > 0 else { throw ViewerError.message("裁剪区域太小，请重新选择。") }
                ci = ci.cropped(to: box)
            }
            ci = ci.transformed(by: CGAffineTransform(translationX: -ci.extent.minX, y: -ci.extent.minY))
        }
        guard !ci.extent.isInfinite, !ci.extent.isEmpty, ci.extent.width > 0, ci.extent.height > 0,
              let cg = context.createCGImage(ci, from: ci.extent, format: editingFormat(original), colorSpace: outputSpace(original)) else { throw ViewerError.message("图片处理失败。") }
        return cg
    }

    static func load(_ url: URL, page: Int = 0, edits: [ImageEdit] = [], isCancelled: () -> Bool = { false }) throws -> RenderedImage {
        if isCancelled() { throw CancellationError() }
        let base = try baseImage(url, page: page, maxDimension: 10000)
        if isCancelled() { throw CancellationError() }
        let cg = try apply(edits, to: base)
        if isCancelled() { throw CancellationError() }
        var detail = details(url, page: page)
        if isVideo(url), detail.width == 0, cg.width > 0 {
            detail.width = cg.width
            detail.height = cg.height
        }
        var image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        let ext = url.pathExtension.lowercased()
        let fileBytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let withinBudget = fileBytes > 0 && fileBytes <= 64 * 1024 * 1024 && (cg.width * cg.height <= 64_000_000)
        if edits.isEmpty, detail.isAnimated || ["gif", "webp"].contains(ext), withinBudget, let animated = NSImage(contentsOf: url) {
            image = animated
            image.size = NSSize(width: cg.width, height: cg.height)
        } else if edits.isEmpty, ["heic", "heif", "avif", "exr", "hdr"].contains(ext), withinBudget, let hdr = NSImage(contentsOf: url) {
            image = hdr
            image.size = NSSize(width: cg.width, height: cg.height)
        }
        if isCancelled() { throw CancellationError() }
        return RenderedImage(cgImage: cg, displayImage: image, details: detail)
    }

    static func thumbnail(_ url: URL) -> NSImage? {
        if let image = thumbnails.object(forKey: url as NSURL) { return image }
        guard let cg = try? baseImage(url, maxDimension: 240) else { return nil }
        let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        thumbnails.setObject(image, forKey: url as NSURL, cost: cg.width * cg.height * 4)
        return image
    }

    static func resized(_ cg: CGImage, maxLength: Int) throws -> CGImage {
        guard maxLength > 0, cg.width > 0, cg.height > 0, max(cg.width, cg.height) > maxLength else { return cg }
        let ratio = Double(maxLength) / Double(max(cg.width, cg.height))
        let ci = CIImage(cgImage: cg).applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: ratio, kCIInputAspectRatioKey: 1.0])
        guard !ci.extent.isInfinite, !ci.extent.isEmpty,
              let out = context.createCGImage(ci, from: ci.extent.integral, format: editingFormat(cg), colorSpace: outputSpace(cg)) else { throw ViewerError.message("调整尺寸失败。") }
        return out
    }

    static func export(_ cg: CGImage, to url: URL, kind: ExportKind, quality: Double = 0.9, maxLength: Int = 0) throws {
        let result = try resized(cg, maxLength: maxLength)
        if kind == .pdf {
            var rect = CGRect(x: 0, y: 0, width: result.width, height: result.height)
            guard let pdf = CGContext(url as CFURL, mediaBox: &rect, nil) else { throw ViewerError.message("无法创建 PDF。") }
            pdf.beginPDFPage(nil); pdf.draw(result, in: rect); pdf.endPDFPage(); pdf.closePDF()
            return
        }
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, kind.type.identifier as CFString, 1, nil) else { throw ViewerError.message("系统不支持导出 \(kind.rawValue)，请尝试 PNG 或 JPEG。") }
        var output = result
        if kind == .jpeg || kind == .bmp {
            let color = CGColorSpaceCreateDeviceRGB()
            guard let ctx = CGContext(data: nil, width: result.width, height: result.height, bitsPerComponent: 8, bytesPerRow: 0, space: color, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw ViewerError.message("无法创建输出图片。") }
            ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: result.width, height: result.height))
            ctx.draw(result, in: CGRect(x: 0, y: 0, width: result.width, height: result.height))
            if let flattened = ctx.makeImage() { output = flattened }
        }
        CGImageDestinationAddImage(destination, output, [kCGImageDestinationLossyCompressionQuality: quality, kCGImagePropertyOrientation: 1] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ViewerError.message("导出失败，请检查目标文件夹是否可写。") }
    }

    static func recognize(_ cg: CGImage) throws -> String {
        try TextRecognitionOperation().run(cg).transcript
    }

    static func extractSubject(_ cg: CGImage) throws -> CGImage {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: cg)
        try handler.perform([request])
        guard let observation = request.results?.first, !observation.allInstances.isEmpty else { throw ViewerError.message("没有找到可以提取的主体，请尝试人物、动物或物品照片。") }
        let buffer = try observation.generateMaskedImage(ofInstances: observation.allInstances, from: handler, croppedToInstancesExtent: true)
        let image = CIImage(cvPixelBuffer: buffer)
        guard let result = context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: outputSpace(cg)) else { throw ViewerError.message("主体提取失败。") }
        return result
    }

    static func uniqueURL(in folder: URL, stem: String, ext: String) -> URL {
        var url = folder.appendingPathComponent("\(stem).\(ext)")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) { url = folder.appendingPathComponent("\(stem)-\(n).\(ext)"); n += 1 }
        return url
    }
}
