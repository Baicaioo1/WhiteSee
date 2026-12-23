import AppKit
import SwiftUI

enum TooltipPlacement {
    case above, below
}

/// Non-activating, click-through floating tooltip panel so hover hints appear reliably
/// over transparent titlebars and auto-hiding frosted bars without clipping or stealing focus.
@MainActor
final class FloatingTooltipController {
    static let shared = FloatingTooltipController()

    private var panel: NSPanel?
    private var hosting: NSHostingView<TooltipBubbleView>?
    private var showTask: Task<Void, Never>?
    private var activeID: UUID?
    nonisolated(unsafe) private var eventMonitor: Any?
    nonisolated(unsafe) private var resignObserver: NSObjectProtocol?

    private init() {
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .keyDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.hide() }
            return event
        }
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.hide() }
        }
    }

    func hoverEntered(id: UUID, text: String, placement: TooltipPlacement) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        showTask?.cancel()
        activeID = id
        showTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(360)) } catch { return }
            guard !Task.isCancelled, let self, self.activeID == id, NSApp.isActive else { return }
            self.present(text: trimmed, placement: placement)
        }
    }

    func hoverExited(id: UUID) {
        if activeID == id {
            hide()
        }
    }

    func hide() {
        showTask?.cancel()
        showTask = nil
        activeID = nil
        panel?.orderOut(nil)
    }

    private func present(text: String, placement: TooltipPlacement) {
        let isLight: Bool = {
            let t = ViewerSettings.shared.theme
            if t == "light" { return true }
            if t == "dark" { return false }
            return NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua
        }()
        let bubble = TooltipBubbleView(text: text, isLight: isLight)
        let host: NSHostingView<TooltipBubbleView>
        let win: NSPanel
        if let existingPanel = panel, let existingHost = hosting {
            existingHost.rootView = bubble
            host = existingHost
            win = existingPanel
        } else {
            host = NSHostingView(rootView: bubble)
            let p = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 120, height: 28),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.level = .statusBar
            p.ignoresMouseEvents = true
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.hidesOnDeactivate = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            p.contentView = host
            panel = p
            hosting = host
            win = p
        }

        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        guard size.width > 0, size.height > 0 else { return }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
        let visible = (screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)).insetBy(dx: 8, dy: 8)

        var x = mouse.x - size.width / 2
        var y = placement == .above ? (mouse.y + 18) : (mouse.y - size.height - 20)
        if y < visible.minY { y = mouse.y + 18 }
        if y + size.height > visible.maxY { y = mouse.y - size.height - 20 }
        x = min(max(visible.minX, x), max(visible.minX, visible.maxX - size.width))
        y = min(max(visible.minY, y), max(visible.minY, visible.maxY - size.height))

        win.setFrame(NSRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height), display: true)
        win.alphaValue = 0
        win.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.11
            win.animator().alphaValue = 1
        }
    }
}

private struct TooltipBubbleView: View {
    let text: String
    let isLight: Bool

    var body: some View {
        Text(text)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(isLight ? Color.black.opacity(0.90) : Color.white.opacity(0.95))
            .lineLimit(2)
            .fixedSize()
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isLight ? Color(white: 0.96, opacity: 0.96) : Color(red: 0.08, green: 0.085, blue: 0.105, opacity: 0.95))
            )
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(isLight ? Color.black.opacity(0.14) : Color.white.opacity(0.18), lineWidth: 0.75)
            }
            .padding(2)
    }
}

private struct WhiteSeeTooltipModifier: ViewModifier {
    let text: String
    let placement: TooltipPlacement
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .accessibilityLabel(text)
            .onHover { over in
                if over {
                    FloatingTooltipController.shared.hoverEntered(id: id, text: text, placement: placement)
                } else {
                    FloatingTooltipController.shared.hoverExited(id: id)
                }
            }
            .onDisappear {
                FloatingTooltipController.shared.hoverExited(id: id)
            }
    }
}

extension View {
    func whiteseeTooltip(_ text: String, placement: TooltipPlacement = .below) -> some View {
        modifier(WhiteSeeTooltipModifier(text: text, placement: placement))
    }
}
