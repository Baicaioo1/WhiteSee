import AppKit
import SwiftUI

final class PassThroughVisualEffectView: NSVisualEffectView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

struct VisualEffectBackdrop: NSViewRepresentable {
    let isLight: Bool

    func makeNSView(context: Context) -> PassThroughVisualEffectView {
        let view = PassThroughVisualEffectView()
        view.blendingMode = .withinWindow
        view.state = .active
        view.isEmphasized = true
        view.material = isLight ? .popover : .hudWindow
        return view
    }

    func updateNSView(_ view: PassThroughVisualEffectView, context: Context) {
        view.state = .active
        view.isEmphasized = true
        view.material = isLight ? .popover : .hudWindow
    }
}

struct WhiteSeeGlassModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    var cornerRadius: CGFloat = 0
    var bordered: Bool = true
    var capsule: Bool = false

    func body(content: Content) -> some View {
        let isLight = colorScheme == .light
        let tint = isLight
            ? Color.white.opacity(0.62)
            : Color(red: 0.082, green: 0.090, blue: 0.118).opacity(0.56)
        let stroke = isLight ? Color.black.opacity(0.10) : Color.white.opacity(0.15)
        let backdrop = ZStack {
            VisualEffectBackdrop(isLight: isLight)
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
    func whiteseeGlass(cornerRadius: CGFloat = 0, bordered: Bool = false) -> some View {
        modifier(WhiteSeeGlassModifier(cornerRadius: cornerRadius, bordered: bordered, capsule: false))
    }

    func whiteseeCapsuleGlass(bordered: Bool = true) -> some View {
        modifier(WhiteSeeGlassModifier(cornerRadius: 0, bordered: bordered, capsule: true))
    }
}
