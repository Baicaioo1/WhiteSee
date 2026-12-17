import AppKit
import SwiftUI

enum CheckerTone: String, CaseIterable, Identifiable {
    case soft, graphite, classic
    var id: String { rawValue }
    var title: String {
        switch self {
        case .soft: return "柔和浅灰"
        case .graphite: return "柔和深灰"
        case .classic: return "经典"
        }
    }
    func tile(for size: CheckerSize) -> CGImage {
        Self.tiles[self]![size]!
    }

    private var levels: (light: CGFloat, dark: CGFloat) {
        switch self {
        case .soft: return (242, 222)
        case .graphite: return (76, 59)
        case .classic: return (230, 184)
        }
    }
    private static let tiles = Dictionary(uniqueKeysWithValues: allCases.map { tone in
        (tone, Dictionary(uniqueKeysWithValues: CheckerSize.allCases.map { size in
            (size, makeTile(light: tone.levels.light, dark: tone.levels.dark, unit: size.rawValue))
        }))
    })
    static let fullCanvasTile = makeTile(light: 33, dark: 17, unit: 16)

    // A complete Retina-size tile keeps edges crisp even when the compositor filters images.
    private static func makeTile(light: CGFloat, dark: CGFloat, unit: Int) -> CGImage {
        let pixels = max(2, unit * 4)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                space: colorSpace,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.scaleBy(x: CGFloat(pixels) / 2, y: CGFloat(pixels) / 2)
        context.setFillColor(red: light / 255, green: light / 255, blue: light / 255, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        context.setFillColor(red: dark / 255, green: dark / 255, blue: dark / 255, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        context.fill(CGRect(x: 1, y: 1, width: 1, height: 1))
        return context.makeImage()!
    }

    // Keep the pattern in view coordinates. Only its clipping rectangle moves with the photo.
    static func draw(in context: CGContext, clip: CGRect, tile: CGImage) {
        guard !clip.isEmpty && !clip.isNull else { return }
        context.saveGState()
        context.clip(to: clip)
        context.interpolationQuality = .none
        let side = CGFloat(tile.width) / 2
        context.draw(tile, in: CGRect(x: 0, y: 0, width: side, height: side), byTiling: true)
        context.restoreGState()
    }
}

enum CheckerSize: Int, CaseIterable, Identifiable {
    case small = 8, medium = 12, large = 18
    var id: Int { rawValue }
    var unit: CGFloat { CGFloat(rawValue) }
    var title: String {
        switch self { case .small: return "小"; case .medium: return "中"; case .large: return "大" }
    }
}

struct TransparencySettings: View {
    @ObservedObject var settings: ViewerSettings
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            if settings.background == "checker" {
                Text("全画布棋盘已开启。选择纯色画布后，可以单独设置图片透明区域的棋盘格。")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                Toggle("图片透明区域显示棋盘格", isOn: $settings.transparencyCheckerboard)
                if settings.transparencyCheckerboard {
                    HStack(spacing: 12) {
                        ForEach(CheckerTone.allCases) { tone in
                            swatch(tone)
                        }
                    }
                    Picker("格子大小", selection: $settings.checkerSize) {
                        ForEach(CheckerSize.allCases) { size in Text(size.title).tag(size) }
                    }.pickerStyle(.segmented)
                    Text("棋盘格只显示在图片的透明区域。导出 PNG 时保留原有透明度。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func swatch(_ tone: CheckerTone) -> some View {
        let selected = settings.checkerTone == tone
        let tile = tone.tile(for: settings.checkerSize)
        return Button {
            settings.checkerTone = tone
        } label: {
            VStack(spacing: 7) {
                Canvas { context, size in
                    context.withCGContext {
                        CheckerTone.draw(in: $0, clip: CGRect(origin: .zero, size: size), tile: tile)
                    }
                }
                .frame(height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .padding(3)
                .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(selected ? Color.blue : .secondary.opacity(0.25), lineWidth: selected ? 2 : 1) }
                Text(tone.title).font(.callout).fontWeight(selected ? .semibold : .regular)
            }
            .frame(maxWidth: .infinity).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tone.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
