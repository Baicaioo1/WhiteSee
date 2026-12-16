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

struct ImageDetails {
    var rows: [(String, String)] = []
    var width = 0
    var height = 0
    var pages = 1
    var captureDate = ""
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
    static func outputSpace(_ cg: CGImage) -> CGColorSpace { if let space = cg.colorSpace, space.model == .rgb { return space }; return CGColorSpace(name: CGColorSpace.sRGB)! }
    static func editingFormat(_ cg: CGImage) -> CIFormat { cg.bitsPerComponent > 8 ? .RGBA16 : .RGBA8 }
    static let thumbnails = NSCache<NSURL, NSImage>()
    static let extensions: Set<String> = ["jpg", "jpeg", "jpe", "jfif", "png", "gif", "webp", "heic", "heif", "avif", "bmp", "tif", "tiff", "ico", "icns", "svg", "pdf", "psd", "ai", "eps", "ps", "sketch", "jp2", "jxl", "dng", "cr2", "cr3", "nef", "nrw", "arw", "raf", "rw2", "orf", "pef", "srw", "raw", "exr", "hdr", "tga"]
    static let videoExtensions: Set<String> = ["mp4", "mov", "m4v", "avi"]
    static let liveStillExtensions: Set<String> = ["heic", "heif", "jpg", "jpeg"]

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

    static func readableFiles(in folder: URL, recursive: Bool, filter: String = "") throws -> [URL] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .creationDateKey]
        let allowed = Set(filter.lowercased().split(whereSeparator: { ",; ，；".contains($0) }).map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: ". ")) }.filter { !$0.isEmpty })
        let matches: (URL) -> Bool = { url in
            guard isSupported(url), (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return false }
            return allowed.isEmpty || allowed.contains(url.pathExtension.lowercased())
        }
        let rawMatches: [URL]
        if recursive {
            let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants])
            rawMatches = (enumerator?.allObjects as? [URL] ?? []).filter(matches)
        } else {
            let children = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants])
            rawMatches = children.filter(matches)
        }
        guard allowed.isEmpty else { return rawMatches }
        var liveKeys = Set<String>()
        for url in rawMatches where liveStillExtensions.contains(url.pathExtension.lowercased()) {
            let dir = url.deletingLastPathComponent().path.lowercased()
            let stem = url.deletingPathExtension().lastPathComponent.lowercased()
            liveKeys.insert("\(dir)|\(stem)")
        }
        guard !liveKeys.isEmpty else { return rawMatches }
        return rawMatches.filter { url in
            guard url.pathExtension.lowercased() == "mov" else { return true }
            let dir = url.deletingLastPathComponent().path.lowercased()
            let stem = url.deletingPathExtension().lastPathComponent.lowercased()
            return !liveKeys.contains("\(dir)|\(stem)")
        }
    }

    static func details(_ url: URL, page: Int = 0) -> ImageDetails {
        var result = ImageDetails()
        result.rows.append(("文件", url.lastPathComponent))
        result.rows.append(("位置", url.deletingLastPathComponent().path))
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .creationDateKey, .contentModificationDateKey])
        result.rows.append(("大小", ByteCountFormatter.string(fromByteCount: Int64(values?.fileSize ?? 0), countStyle: .file)))
        let formatter = DateFormatter(); formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        if let date = values?.creationDate { result.rows.append(("创建时间", formatter.string(from: date))) }
        if let date = values?.contentModificationDate { result.rows.append(("修改时间", formatter.string(from: date))) }
        if isVideo(url) {
            let asset = AVURLAsset(url: url)
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            if let cg = try? gen.copyCGImage(at: .zero, actualTime: nil) {
                result.width = cg.width
                result.height = cg.height
                result.rows.append(("原始像素", "\(cg.width) × \(cg.height)"))
            }
            result.rows.append(("媒体类型", "视频（支持按帧 / 按秒浏览与截帧）"))
            return result
        }
        if ["pdf", "ai"].contains(url.pathExtension.lowercased()), let doc = PDFDocument(url: url) {
            result.pages = doc.pageCount
            if let p = doc.page(at: page) { let rect = p.bounds(for: .mediaBox); result.width = Int(rect.width); result.height = Int(rect.height) }
            result.rows.append(("PDF 页数", "\(doc.pageCount)"))
            return result
        }
        if url.pathExtension.lowercased() == "sketch" { result.rows.append(("显示方式", "Sketch 内嵌预览（导出为预览图尺寸）")) }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let props = CGImageSourceCopyPropertiesAtIndex(source, min(page, max(0, CGImageSourceGetCount(source) - 1)), nil) as? [String: Any] else { return result }
        result.width = props[kCGImagePropertyPixelWidth as String] as? Int ?? 0
        result.height = props[kCGImagePropertyPixelHeight as String] as? Int ?? 0
        let orientation = props[kCGImagePropertyOrientation as String] as? Int ?? 1
        if orientation >= 5 { swap(&result.width, &result.height) }
        let ext = url.pathExtension.lowercased()
        result.pages = ["tif", "tiff", "ico", "icns"].contains(ext) ? CGImageSourceGetCount(source) : 1
        result.rows.append(("原始像素", "\(result.width) × \(result.height)"))
        if let color = props[kCGImagePropertyColorModel as String] { result.rows.append(("色彩模型", "\(color)")) }
        if let profile = props[kCGImagePropertyProfileName as String] { result.rows.append(("色彩配置", "\(profile)")) }
        if let depth = props[kCGImagePropertyDepth as String] { result.rows.append(("位深", "\(depth) bit")) }
        if let exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any] {
            let fields = [("DateTimeOriginal", "拍摄时间"), ("LensModel", "镜头"), ("FNumber", "光圈 ƒ"), ("ExposureTime", "曝光时间 / 秒"), ("ISOSpeedRatings", "ISO"), ("FocalLength", "焦距 / mm"), ("ExposureBiasValue", "曝光补偿")]
            for (key, label) in fields { if let value = exif[key] { result.rows.append((label, "\(value)")) } }
            result.captureDate = exif["DateTimeOriginal"] as? String ?? ""
        }
        if let tiff = props[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
            for (key, label) in [("Make", "品牌"), ("Model", "相机"), ("Software", "软件")] { if let value = tiff[key] { result.rows.append((label, "\(value)")) } }
        }
        if let gps = props[kCGImagePropertyGPSDictionary as String] as? [String: Any], let lat = gps["Latitude"] as? Double, let lon = gps["Longitude"] as? Double {
            let a = gps["LatitudeRef"] as? String == "S" ? -lat : lat
            let b = gps["LongitudeRef"] as? String == "W" ? -lon : lon
            result.rows.append(("GPS", "\(a), \(b)"))
        }
        return result
    }

    static func baseImage(_ url: URL, page: Int = 0, maxDimension: Int? = nil) throws -> CGImage {
        if isVideo(url) {
            let asset = AVURLAsset(url: url)
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            if let maxDimension { gen.maximumSize = CGSize(width: maxDimension, height: maxDimension) }
            if let cg = try? gen.copyCGImage(at: .zero, actualTime: nil) { return cg }
            throw ViewerError.message("无法读取视频首帧（\(url.lastPathComponent)）。")
        }
        if ["pdf", "ai"].contains(url.pathExtension.lowercased()), let doc = PDFDocument(url: url) {
            guard let pdfPage = doc.page(at: page) else { throw ViewerError.message("无法读取 PDF 页面。") }
            let rect = pdfPage.bounds(for: .mediaBox)
            let length = CGFloat(maxDimension ?? 4096)
            let ratio = min(length / max(rect.width, rect.height), 4)
            let image = pdfPage.thumbnail(of: NSSize(width: rect.width * ratio, height: rect.height * ratio), for: .mediaBox)
            if let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) { return cg }
        }
        if url.pathExtension.lowercased() == "sketch" {
            let process = Process(); let pipe = Pipe(); process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            process.arguments = ["-p", url.path, "previews/preview.png"]; process.standardOutput = pipe; process.standardError = FileHandle.nullDevice
            if (try? process.run()) != nil {
                var data = Data()
                while true {
                    let chunk = pipe.fileHandleForReading.readData(ofLength: 1024 * 1024)
                    if chunk.isEmpty { break }
                    if data.count + chunk.count > 96 * 1024 * 1024 { process.terminate(); pipe.fileHandleForReading.closeFile(); process.waitUntilExit(); throw ViewerError.message("Sketch 内嵌预览过大，无法安全载入。") }
                    data.append(chunk)
                }
                process.waitUntilExit()
                if process.terminationStatus == 0, let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) { return image }
            }
        }
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
            let index = min(page, max(0, CGImageSourceGetCount(source) - 1))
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
        if let image = NSImage(contentsOf: url), let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) { return cg }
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
        guard let cg = context.createCGImage(ci, from: ci.extent, format: editingFormat(original), colorSpace: outputSpace(original)) else { throw ViewerError.message("图片处理失败。") }
        return cg
    }

    static func load(_ url: URL, page: Int = 0, edits: [ImageEdit] = [], isCancelled: () -> Bool = { false }) throws -> RenderedImage {
        if isCancelled() { throw CancellationError() }
        let base = try baseImage(url, page: page, maxDimension: 10000)
        if isCancelled() { throw CancellationError() }
        let cg = try apply(edits, to: base)
        if isCancelled() { throw CancellationError() }
        var image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        if edits.isEmpty, ["gif", "webp"].contains(url.pathExtension.lowercased()), let animated = NSImage(contentsOf: url) { image = animated; image.size = NSSize(width: cg.width, height: cg.height) }
        if edits.isEmpty, ["heic", "heif", "avif", "exr", "hdr"].contains(url.pathExtension.lowercased()), let hdr = NSImage(contentsOf: url) { image = hdr; image.size = NSSize(width: cg.width, height: cg.height) }
        if isCancelled() { throw CancellationError() }
        return RenderedImage(cgImage: cg, displayImage: image, details: details(url, page: page))
    }

    static func thumbnail(_ url: URL) -> NSImage? {
        if let image = thumbnails.object(forKey: url as NSURL) { return image }
        guard let cg = try? baseImage(url, maxDimension: 240) else { return nil }
        let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        thumbnails.countLimit = 180
        thumbnails.totalCostLimit = 50 * 1024 * 1024
        thumbnails.setObject(image, forKey: url as NSURL, cost: cg.width * cg.height * 4)
        return image
    }

    static func resized(_ cg: CGImage, maxLength: Int) throws -> CGImage {
        guard maxLength > 0, max(cg.width, cg.height) > maxLength else { return cg }
        let ratio = Double(maxLength) / Double(max(cg.width, cg.height))
        let ci = CIImage(cgImage: cg).applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: ratio, kCIInputAspectRatioKey: 1.0])
        guard let out = context.createCGImage(ci, from: ci.extent.integral, format: editingFormat(cg), colorSpace: outputSpace(cg)) else { throw ViewerError.message("调整尺寸失败。") }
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
