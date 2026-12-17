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
        view.material = .underWindowBackground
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
        let tint = behindWindow
            ? (isLight ? Color.white.opacity(0.08) : Color(red: 0.08, green: 0.09, blue: 0.12).opacity(0.12))
            : (isLight ? Color.white.opacity(0.10) : Color(red: 0.08, green: 0.09, blue: 0.13).opacity(0.14))
        let stroke = isLight ? Color.black.opacity(0.12) : Color.white.opacity(0.22)
        let backdrop = ZStack {
            if behindWindow {
                VisualEffectBackdrop(isLight: isLight, blending: .behindWindow)
            } else {
                Rectangle().fill(.ultraThinMaterial)
            }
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
