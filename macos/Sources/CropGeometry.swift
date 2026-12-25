import AppKit

enum CropAspect: String, CaseIterable, Identifiable {
    case free = "自由", original = "原图比例", square = "1:1", fourThree = "4:3", threeTwo = "3:2", wide = "16:9", portrait = "9:16", custom = "自定义"
    var id: String { rawValue }
}

enum CropHandle: CaseIterable {
    case bottomLeft, bottom, bottomRight, right, topRight, top, topLeft, left
    var x: Int { switch self { case .bottomLeft, .topLeft, .left: return -1; case .bottomRight, .topRight, .right: return 1; default: return 0 } }
    var y: Int { switch self { case .bottomLeft, .bottomRight, .bottom: return -1; case .topLeft, .topRight, .top: return 1; default: return 0 } }
    func point(in rect: CGRect) -> CGPoint { CGPoint(x: x < 0 ? rect.minX : (x > 0 ? rect.maxX : rect.midX), y: y < 0 ? rect.minY : (y > 0 ? rect.maxY : rect.midY)) }
}

enum CropGeometry {
    static let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
    static func pixels(_ normalized: CGRect, size: CGSize) -> CGRect {
        guard size.width >= 1, size.height >= 1, [normalized.minX, normalized.minY, normalized.width, normalized.height].allSatisfy(\.isFinite) else { return .zero }
        let rect = normalized.standardized.intersection(unit)
        guard !rect.isNull else { return .zero }
        let x = min(size.width - 1, max(0, (rect.minX * size.width).rounded()))
        let y = min(size.height - 1, max(0, (rect.minY * size.height).rounded()))
        let right = min(size.width, max(x + 1, (rect.maxX * size.width).rounded()))
        let top = min(size.height, max(y + 1, (rect.maxY * size.height).rounded()))
        return CGRect(x: x, y: y, width: right - x, height: top - y)
    }
    static func normalized(_ rect: CGRect, size: CGSize) -> CGRect {
        guard size.width > 0, size.height > 0 else { return .zero }
        return CGRect(x: rect.minX / size.width, y: rect.minY / size.height, width: rect.width / size.width, height: rect.height / size.height)
    }
    static func screenRect(_ normalized: CGRect, imageRect: CGRect) -> CGRect {
        CGRect(x: imageRect.minX + normalized.minX * imageRect.width, y: imageRect.minY + normalized.minY * imageRect.height, width: normalized.width * imageRect.width, height: normalized.height * imageRect.height)
    }
    static func positioned(width: CGFloat, height: CGFloat, center: CGPoint, size: CGSize) -> CGRect {
        let w = min(size.width, max(1, width.rounded())), h = min(size.height, max(1, height.rounded()))
        return CGRect(x: min(size.width - w, max(0, (center.x - w / 2).rounded())), y: min(size.height - h, max(0, (center.y - h / 2).rounded())), width: w, height: h)
    }
    static func fit(_ rect: CGRect, ratio: CGFloat?, size: CGSize) -> CGRect {
        guard let ratio, ratio > 0, ratio.isFinite else { return rect }
        let w = min(rect.width, rect.height * ratio)
        return positioned(width: w, height: w / ratio, center: CGPoint(x: rect.midX, y: rect.midY), size: size)
    }
    static func moved(_ rect: CGRect, delta: CGPoint, size: CGSize) -> CGRect {
        CGRect(x: min(size.width - rect.width, max(0, (rect.minX + delta.x).rounded())), y: min(size.height - rect.height, max(0, (rect.minY + delta.y).rounded())), width: rect.width, height: rect.height)
    }
    static func resized(_ rect: CGRect, handle: CropHandle, delta: CGPoint, size: CGSize, ratio: CGFloat?) -> CGRect {
        let sx = CGFloat(handle.x), sy = CGFloat(handle.y)
        guard let ratio, ratio > 0, ratio.isFinite else {
            let x0 = sx < 0 ? min(rect.maxX - 1, max(0, (rect.minX + delta.x).rounded())) : rect.minX
            let x1 = sx > 0 ? max(rect.minX + 1, min(size.width, (rect.maxX + delta.x).rounded())) : rect.maxX
            let y0 = sy < 0 ? min(rect.maxY - 1, max(0, (rect.minY + delta.y).rounded())) : rect.minY
            let y1 = sy > 0 ? max(rect.minY + 1, min(size.height, (rect.maxY + delta.y).rounded())) : rect.maxY
            return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        }
        let anchor = CGPoint(x: sx < 0 ? rect.maxX : (sx > 0 ? rect.minX : rect.midX), y: sy < 0 ? rect.maxY : (sy > 0 ? rect.minY : rect.midY))
        let availableWidth = sx == 0 ? 2 * min(anchor.x, size.width - anchor.x) : (sx < 0 ? anchor.x : size.width - anchor.x)
        let availableHeight = sy == 0 ? 2 * min(anchor.y, size.height - anchor.y) : (sy < 0 ? anchor.y : size.height - anchor.y)
        var width: CGFloat
        if sx == 0 { width = (rect.height + delta.y * sy) * ratio }
        else if sy == 0 || abs(delta.x) >= abs(delta.y) * ratio { width = rect.width + delta.x * sx }
        else { width = (rect.height + delta.y * sy) * ratio }
        width = min(max(1, width), availableWidth, availableHeight * ratio)
        let w = max(1, width.rounded()), h = max(1, (width / ratio).rounded())
        let x = sx < 0 ? anchor.x - w : (sx > 0 ? anchor.x : anchor.x - w / 2)
        let y = sy < 0 ? anchor.y - h : (sy > 0 ? anchor.y : anchor.y - h / 2)
        return CGRect(x: min(size.width - w, max(0, x.rounded())), y: min(size.height - h, max(0, y.rounded())), width: w, height: h)
    }
    static func drawn(from start: CGPoint, to end: CGPoint, size: CGSize, ratio: CGFloat?) -> CGRect {
        let a = CGPoint(x: min(size.width - 1, max(0, start.x.rounded())), y: min(size.height - 1, max(0, start.y.rounded())))
        let b = CGPoint(x: min(size.width, max(0, end.x)), y: min(size.height, max(0, end.y)))
        let sx: CGFloat = b.x < a.x ? -1 : 1, sy: CGFloat = b.y < a.y ? -1 : 1
        var w = max(1, abs(b.x - a.x)), h = max(1, abs(b.y - a.y))
        if let ratio {
            w = min(max(w, h * ratio), sx < 0 ? a.x : size.width - a.x, (sy < 0 ? a.y : size.height - a.y) * ratio)
            h = w / ratio
        }
        return positioned(width: w, height: h, center: CGPoint(x: a.x + sx * w / 2, y: a.y + sy * h / 2), size: size)
    }

    /// Returns bounds in bottom-left pixel coordinates. Only alpha == 0 is discarded.
    static func alphaBounds(_ image: CGImage, isCancelled: () -> Bool = { false }) throws -> CGRect? {
        let width = image.width, height = image.height
        guard width > 0, height > 0 else { return nil }
        if [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo) { return CGRect(x: 0, y: 0, width: width, height: height) }
        var minX = width, minY = height, maxX = -1, maxY = -1
        // Floating-point alpha also preserves faint 16-bit PNG shadows. Scan bounded strips.
        let rows = min(64, height)
        let (pixelCount, overflowPixels) = width.multipliedReportingOverflow(by: rows)
        let (floatCount, overflowFloats) = pixelCount.multipliedReportingOverflow(by: 4)
        let (bytesPerRow, overflowRow) = width.multipliedReportingOverflow(by: 16)
        guard !overflowPixels, !overflowFloats, !overflowRow, floatCount > 0, bytesPerRow > 0 else {
            throw ViewerError.message("图片尺寸超出透明通道扫描范围。")
        }
        var buffer = [Float](repeating: 0, count: floatCount)
        let colorSpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB) ?? CGColorSpaceCreateDeviceRGB()
        try buffer.withUnsafeMutableBytes { bytes in
            for start in stride(from: 0, to: height, by: rows) {
                if isCancelled() { throw CancellationError() }
                let count = min(rows, height - start)
                guard let strip = image.cropping(to: CGRect(x: 0, y: start, width: width, height: count)),
                      let context = CGContext(data: bytes.baseAddress, width: width, height: count, bitsPerComponent: 32, bytesPerRow: bytesPerRow, space: colorSpace, bitmapInfo: CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue) else { throw ViewerError.message("无法读取图片透明通道。") }
                context.clear(CGRect(x: 0, y: 0, width: width, height: count))
                context.interpolationQuality = .none
                context.draw(strip, in: CGRect(x: 0, y: 0, width: width, height: count))
                let pixels = bytes.bindMemory(to: Float.self)
                for y in 0..<count {
                    for x in 0..<width where pixels[(y * width + x) * 4 + 3] > 0 {
                        minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, start + y); maxY = max(maxY, start + y)
                    }
                }
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        return CGRect(x: minX, y: height - 1 - maxY, width: maxX - minX + 1, height: maxY - minY + 1)
    }
}
