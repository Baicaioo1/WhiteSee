import AppKit
import SwiftUI

final class PassThroughVisualEffectView: NSVisualEffectView {
    var cornerRadiusValue: CGFloat = 0 {
        didSet { if oldValue != cornerRadiusValue { updateMask() } }
    }
    var isCapsule: Bool = false {
        didSet { if oldValue != isCapsule { updateMask() } }
    }
    private var lastMaskSize: CGSize = .zero
    private var lastMaskRadius: CGFloat = -1

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        updateMask()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateMask()
    }

    func updateMask() {
        wantsLayer = true
        let w = bounds.width
        let h = bounds.height
        let r = isCapsule ? (min(w, h) * 0.5) : cornerRadiusValue
        layer?.cornerRadius = max(0, r)
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = r > 0

        guard w > 1, h > 1, r > 0 else {
            if maskImage != nil { maskImage = nil }
            lastMaskSize = .zero
            lastMaskRadius = -1
            return
        }
        if abs(lastMaskSize.width - w) < 0.25 && abs(lastMaskSize.height - h) < 0.25 && abs(lastMaskRadius - r) < 0.25 {
            return
        }
        lastMaskSize = bounds.size
        lastMaskRadius = r

        // Use native anti-aliased NSVisualEffectView.maskImage instead of SwiftUI .clipShape() jaggies.
        let img = NSImage(size: bounds.size, flipped: false) { rect in
            NSGraphicsContext.current?.shouldAntialias = true
            NSColor.black.setFill()
            let insetRect = rect.insetBy(dx: 0.25, dy: 0.25)
            let clamped = min(r, insetRect.width * 0.5, insetRect.height * 0.5)
            NSBezierPath(roundedRect: insetRect, xRadius: clamped, yRadius: clamped).fill()
            return true
        }
        img.capInsets = NSEdgeInsetsZero
        img.resizingMode = .stretch
        maskImage = img
    }
}

struct VisualEffectBackdrop: NSViewRepresentable {
    let isLight: Bool
    var blending: NSVisualEffectView.BlendingMode = .behindWindow
    var cornerRadius: CGFloat = 0
    var isCapsule: Bool = false

    func makeNSView(context: Context) -> PassThroughVisualEffectView {
        let view = PassThroughVisualEffectView()
        apply(to: view)
        return view
    }

    func updateNSView(_ view: PassThroughVisualEffectView, context: Context) {
        apply(to: view)
    }

    private func apply(to view: PassThroughVisualEffectView) {
        view.appearance = NSAppearance(named: isLight ? .aqua : .darkAqua)
        view.blendingMode = blending
        view.state = .active
        view.isEmphasized = false
        view.material = isLight ? .underWindowBackground : .fullScreenUI
        view.cornerRadiusValue = cornerRadius
        view.isCapsule = isCapsule
        view.updateMask()
    }
}

struct WhiteSeeGlassModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    var cornerRadius: CGFloat = 0
    var bordered: Bool = true
    var capsule: Bool = false
    var behindWindow: Bool = false

    func body(content: Content) -> some View {
        let isLight = colorScheme == .light
        let darkTint = Color(red: 0.032, green: 0.034, blue: 0.044).opacity(behindWindow ? 0.54 : 0.44)
        let lightTint = Color.white.opacity(behindWindow ? 0.14 : 0.18)
        let tint = isLight ? lightTint : darkTint
        let stroke = isLight ? Color.black.opacity(0.10) : Color.white.opacity(0.14)

        if capsule {
            content
                .background {
                    ZStack {
                        VisualEffectBackdrop(isLight: isLight, blending: behindWindow ? .behindWindow : .withinWindow, isCapsule: true)
                        Capsule(style: .continuous).fill(tint)
                    }
                    .allowsHitTesting(false)
                }
                .overlay {
                    if bordered {
                        Capsule(style: .continuous).strokeBorder(stroke, lineWidth: 0.75).allowsHitTesting(false)
                    }
                }
        } else if cornerRadius > 0 {
            content
                .background {
                    ZStack {
                        VisualEffectBackdrop(isLight: isLight, blending: behindWindow ? .behindWindow : .withinWindow, cornerRadius: cornerRadius)
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(tint)
                    }
                    .allowsHitTesting(false)
                }
                .overlay {
                    if bordered {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).strokeBorder(stroke, lineWidth: 0.75).allowsHitTesting(false)
                    }
                }
        } else {
            content
                .background {
                    ZStack {
                        VisualEffectBackdrop(isLight: isLight, blending: behindWindow ? .behindWindow : .withinWindow)
                        tint
                    }
                    .allowsHitTesting(false)
                }
                .overlay {
                    if bordered {
                        Rectangle().strokeBorder(stroke, lineWidth: 0.75).allowsHitTesting(false)
                    }
                }
        }
    }
}

extension View {
    func whiteseeGlass(cornerRadius: CGFloat = 0, bordered: Bool = false, behindWindow: Bool = false) -> some View {
        modifier(WhiteSeeGlassModifier(cornerRadius: cornerRadius, bordered: bordered, capsule: false, behindWindow: behindWindow))
    }

    func whiteseeCapsuleGlass(bordered: Bool = true) -> some View {
        modifier(WhiteSeeGlassModifier(cornerRadius: 0, bordered: bordered, capsule: true, behindWindow: false))
    }
}
