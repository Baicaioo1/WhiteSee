import AppKit
import SwiftUI

final class PassThroughVisualEffectView: NSVisualEffectView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

struct VisualEffectBackdrop: NSViewRepresentable {
    let isLight: Bool
    var blending: NSVisualEffectView.BlendingMode = .behindWindow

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
        let backdrop = ZStack {
            VisualEffectBackdrop(isLight: isLight, blending: behindWindow ? .behindWindow : .withinWindow)
            tint
        }
        .allowsHitTesting(false)

        if capsule {
            content
                .background(backdrop.clipShape(Capsule()))
                .overlay {
                    if bordered {
                        Capsule().strokeBorder(stroke, lineWidth: 1).allowsHitTesting(false)
                    }
                }
        } else if cornerRadius > 0 {
            content
                .background(backdrop.clipShape(RoundedRectangle(cornerRadius: cornerRadius)))
                .overlay {
                    if bordered {
                        RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(stroke, lineWidth: 1).allowsHitTesting(false)
                    }
                }
        } else {
            content
                .background(backdrop)
                .overlay {
                    if bordered {
                        Rectangle().strokeBorder(stroke, lineWidth: 1).allowsHitTesting(false)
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
