import AppKit
import SwiftUI

/// Bounded background thumbnail decoder so rapid scrolling on large folders never spawns an unbounded task/process storm.
final class ThumbnailLoader: @unchecked Sendable {
    static let shared = ThumbnailLoader()
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.name = "local.baicai.whitesee.thumbnails"
        q.maxConcurrentOperationCount = 4
        q.qualityOfService = .utility
        return q
    }()

    func load(_ url: URL) async -> NSImage? {
        if let cached = ImageEngine.thumbnails.object(forKey: url as NSURL) {
            return cached
        }
        return await withCheckedContinuation { continuation in
            final class Box: @unchecked Sendable {
                private let lock = NSLock()
                private var done = false
                private let cont: CheckedContinuation<NSImage?, Never>
                init(_ cont: CheckedContinuation<NSImage?, Never>) { self.cont = cont }
                func finish(_ image: NSImage?) {
                    lock.lock()
                    guard !done else { lock.unlock(); return }
                    done = true
                    lock.unlock()
                    cont.resume(returning: image)
                }
            }
            let box = Box(continuation)
            let op = BlockOperation()
            op.addExecutionBlock { [weak op] in
                if op?.isCancelled == true {
                    box.finish(nil)
                    return
                }
                let result = ImageEngine.thumbnail(url)
                box.finish(result)
            }
            queue.addOperation(op)
            if Task.isCancelled {
                op.cancel()
                box.finish(nil)
            }
        }
    }
}

enum ThumbnailScrollMath {
    static let spacing: CGFloat = 9
    static let horizontalPadding: CGFloat = 16
    static let minThumbWidth: CGFloat = 38

    static func thumbHeight(for barHeight: CGFloat) -> CGFloat {
        max(32, barHeight - 47)
    }

    static func cellWidth(for barHeight: CGFloat) -> CGFloat {
        let h = thumbHeight(for: barHeight)
        return max(58, (h * 86 / 63).rounded())
    }

    static func contentWidth(itemCount: Int, barHeight: CGFloat) -> CGFloat {
        guard itemCount > 0 else { return horizontalPadding * 2 }
        let cellW = cellWidth(for: barHeight)
        return horizontalPadding * 2 + CGFloat(itemCount) * cellW + CGFloat(max(0, itemCount - 1)) * spacing
    }

    static func maxOffset(contentWidth: CGFloat, containerWidth: CGFloat) -> CGFloat {
        max(0, contentWidth - max(0, containerWidth))
    }

    static func thumbGeometry(
        trackWidth: CGFloat,
        contentWidth: CGFloat,
        containerWidth: CGFloat,
        offsetX: CGFloat
    ) -> (visible: Bool, width: CGFloat, x: CGFloat) {
        let safeTrack = max(0, trackWidth)
        let maxOff = maxOffset(contentWidth: contentWidth, containerWidth: containerWidth)
        guard safeTrack > 16, contentWidth > 0, containerWidth > 0, maxOff > 2 else {
            return (false, safeTrack, 0)
        }
        let ratio = min(1, max(0, containerWidth / contentWidth))
        let thumbW = min(safeTrack, max(minThumbWidth, (safeTrack * ratio).rounded()))
        let travel = max(0, safeTrack - thumbW)
        let progress = min(1, max(0, offsetX / maxOff))
        return (true, thumbW, travel * progress)
    }

    static func offsetForDrag(
        thumbX: CGFloat,
        trackWidth: CGFloat,
        thumbWidth: CGFloat,
        maxOffset: CGFloat
    ) -> CGFloat {
        guard maxOffset > 0 else { return 0 }
        let travel = max(1, trackWidth - thumbWidth)
        let progress = min(1, max(0, thumbX / travel))
        return progress * maxOffset
    }

    static func centeredOffset(
        index: Int,
        itemCount: Int,
        barHeight: CGFloat,
        containerWidth: CGFloat
    ) -> CGFloat {
        guard itemCount > 0, containerWidth > 0 else { return 0 }
        let clamped = min(itemCount - 1, max(0, index))
        let cellW = cellWidth(for: barHeight)
        let cellCenter = horizontalPadding + CGFloat(clamped) * (cellW + spacing) + cellW / 2
        let contentW = contentWidth(itemCount: itemCount, barHeight: barHeight)
        let maxOff = maxOffset(contentWidth: contentW, containerWidth: containerWidth)
        return min(maxOff, max(0, cellCenter - containerWidth / 2))
    }
}

private struct ThumbnailScrollMetrics: Equatable {
    var offsetX: CGFloat = 0
    var contentWidth: CGFloat = 0
    var containerWidth: CGFloat = 0
}

private struct ThumbnailWheelCatcher: NSViewRepresentable {
    var enabled: Bool
    var onWheelDelta: (CGFloat) -> Void

    func makeNSView(context: Context) -> WheelCatcherView {
        let view = WheelCatcherView()
        view.enabled = enabled
        view.onWheelDelta = onWheelDelta
        return view
    }

    func updateNSView(_ view: WheelCatcherView, context: Context) {
        view.enabled = enabled
        view.onWheelDelta = onWheelDelta
    }

    static func dismantleNSView(_ view: WheelCatcherView, coordinator: ()) {
        view.stopMonitoring()
    }

    final class WheelCatcherView: NSView {
        var enabled = true
        var onWheelDelta: ((CGFloat) -> Void)?
        nonisolated(unsafe) private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                startMonitoring()
            } else {
                stopMonitoring()
            }
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil {
                stopMonitoring()
            }
            super.viewWillMove(toWindow: newWindow)
        }

        deinit {
            stopMonitoring()
        }

        private func startMonitoring() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self,
                      let window = self.window,
                      event.window === window,
                      !self.isHiddenOrHasHiddenAncestor else {
                    return event
                }
                let local = self.convert(event.locationInWindow, from: nil)
                guard self.bounds.contains(local) else {
                    return event
                }
                // Let native horizontal trackpad swipes scroll the strip directly.
                if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) * 1.25 {
                    return event
                }
                let rawY = event.scrollingDeltaY
                if abs(rawY) < 0.001 {
                    return event
                }
                if self.enabled {
                    let step = -rawY * (event.hasPreciseScrollingDeltas ? 1.0 : 28.0)
                    DispatchQueue.main.async { [weak self] in
                        self?.onWheelDelta?(step)
                    }
                }
                // Always swallow vertical wheel over the thumbnail bar so it never zooms the main canvas underneath.
                return nil
            }
        }

        func stopMonitoring() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }
    }
}

struct ThumbnailSliderBar: View {
    let contentWidth: CGFloat
    let containerWidth: CGFloat
    let offsetX: CGFloat
    let onSeekOffset: (CGFloat) -> Void
    let onDraggingChanged: (Bool) -> Void

    @State private var hovering = false
    @State private var dragging = false
    @State private var grabOffsetInThumb: CGFloat?

    var body: some View {
        GeometryReader { geo in
            let trackW = max(1, geo.size.width - 24)
            let geom = ThumbnailScrollMath.thumbGeometry(
                trackWidth: trackW,
                contentWidth: contentWidth,
                containerWidth: containerWidth,
                offsetX: offsetX
            )
            let maxOff = ThumbnailScrollMath.maxOffset(contentWidth: contentWidth, containerWidth: containerWidth)
            let active = hovering || dragging
            let trackH: CGFloat = dragging ? 5.5 : (hovering ? 4.5 : 3)
            let thumbH: CGFloat = dragging ? 8.5 : (hovering ? 5.5 : 4)
            let expandX: CGFloat = dragging ? 3 : 0

            ZStack(alignment: .leading) {
                if geom.visible {
                    Capsule(style: .continuous)
                        .fill(Color.primary.opacity(active ? 0.14 : 0.08))
                        .frame(width: trackW, height: trackH)

                    Capsule(style: .continuous)
                        .fill(dragging ? Color.accentColor : Color.primary.opacity(hovering ? 0.56 : 0.34))
                        .frame(width: geom.width + expandX * 2, height: thumbH)
                        .shadow(color: dragging ? Color.accentColor.opacity(0.45) : .clear, radius: dragging ? 5 : 0, y: 0)
                        .offset(x: max(0, min(trackW - geom.width, geom.x)) - expandX)
                } else {
                    Color.clear.frame(width: trackW, height: 1)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .contentShape(Rectangle())
            .onHover { over in
                withAnimation(.spring(response: 0.22, dampingFraction: 0.78)) {
                    hovering = over
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { value in
                        guard geom.visible else { return }
                        let localX = value.location.x - 12
                        if !dragging {
                            withAnimation(.spring(response: 0.22, dampingFraction: 0.72)) {
                                dragging = true
                            }
                            onDraggingChanged(true)
                            if localX >= geom.x - 4 && localX <= geom.x + geom.width + 4 {
                                grabOffsetInThumb = localX - geom.x
                                return
                            } else {
                                grabOffsetInThumb = geom.width / 2
                            }
                        }
                        let anchor = grabOffsetInThumb ?? (geom.width / 2)
                        let targetThumbX = max(0, min(trackW - geom.width, localX - anchor))
                        let nextOffset = ThumbnailScrollMath.offsetForDrag(
                            thumbX: targetThumbX,
                            trackWidth: trackW,
                            thumbWidth: geom.width,
                            maxOffset: maxOff
                        )
                        onSeekOffset(nextOffset)
                    }
                    .onEnded { _ in
                        grabOffsetInThumb = nil
                        withAnimation(.spring(response: 0.22, dampingFraction: 0.76)) {
                            dragging = false
                        }
                        onDraggingChanged(false)
                    }
            )
            .animation(.spring(response: 0.22, dampingFraction: 0.72), value: dragging)
            .animation(.easeOut(duration: 0.14), value: hovering)
        }
        .frame(height: 15)
        .accessibilityLabel("缩略图滚动滑块")
    }
}

struct ThumbnailStripView: View {
    let items: [URL]
    let selectedIndex: Int
    let barHeight: CGFloat
    let wheelScrollEnabled: Bool
    var badgeProvider: ((URL) -> String?)? = nil
    let onSelect: (Int, URL) -> Void
    var onDraggingSliderChanged: (Bool) -> Void = { _ in }
    var contextMenuBuilder: ((URL) -> AnyView)? = nil

    @State private var scrollPosition = ScrollPosition(edge: .leading)
    @State private var metrics = ThumbnailScrollMetrics()
    @State private var lastClickIndex: Int?
    @State private var lastScrollTargetX: CGFloat = 0

    private var sliderHeight: CGFloat { 15 }
    private var listHeight: CGFloat { max(56, barHeight - sliderHeight) }
    private var thumbHeight: CGFloat { max(32, listHeight - 36) }
    private var effectiveContentWidth: CGFloat {
        max(metrics.contentWidth, ThumbnailScrollMath.contentWidth(itemCount: items.count, barHeight: barHeight))
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: ThumbnailScrollMath.spacing) {
                    ForEach(Array(items.enumerated()), id: \.element) { offset, url in
                        let cell = ThumbnailCell(
                            url: url,
                            selected: offset == selectedIndex,
                            height: thumbHeight,
                            badgeText: badgeProvider?(url)
                        ) {
                            lastClickIndex = offset
                            onSelect(offset, url)
                        }
                        if let contextMenuBuilder {
                            cell.contextMenu { contextMenuBuilder(url) }
                        } else {
                            cell
                        }
                    }
                }
                .padding(.horizontal, ThumbnailScrollMath.horizontalPadding)
                .padding(.top, 7)
                .padding(.bottom, 3)
            }
            .frame(height: listHeight)
            .scrollIndicators(.never)
            .scrollPosition($scrollPosition)
            .onScrollGeometryChange(for: ThumbnailScrollMetrics.self) { geo in
                ThumbnailScrollMetrics(
                    offsetX: max(0, geo.contentOffset.x + geo.contentInsets.leading),
                    contentWidth: geo.contentSize.width,
                    containerWidth: geo.containerSize.width
                )
            } action: { _, next in
                metrics = next
                lastScrollTargetX = next.offsetX
            }

            ThumbnailSliderBar(
                contentWidth: effectiveContentWidth,
                containerWidth: metrics.containerWidth,
                offsetX: metrics.offsetX,
                onSeekOffset: { offset in
                    lastScrollTargetX = offset
                    scrollPosition.scrollTo(x: offset)
                },
                onDraggingChanged: onDraggingSliderChanged
            )
            .padding(.bottom, 2)
        }
        .frame(height: barHeight)
        .background {
            ThumbnailWheelCatcher(enabled: wheelScrollEnabled) { delta in
                let maxOff = ThumbnailScrollMath.maxOffset(
                    contentWidth: effectiveContentWidth,
                    containerWidth: metrics.containerWidth
                )
                guard maxOff > 0 else { return }
                let base = abs(lastScrollTargetX - metrics.offsetX) > 120 ? metrics.offsetX : lastScrollTargetX
                let next = min(maxOff, max(0, base + delta))
                lastScrollTargetX = next
                scrollPosition.scrollTo(x: next)
            }
        }
        .onAppear {
            scrollToIndex(selectedIndex, animated: false)
        }
        .onChange(of: selectedIndex) { _, newIndex in
            if lastClickIndex == newIndex {
                lastClickIndex = nil
                return
            }
            lastClickIndex = nil
            scrollToIndex(newIndex, animated: true)
        }
        .onChange(of: items) { _, _ in
            scrollToIndex(selectedIndex, animated: false)
        }
    }

    private func scrollToIndex(_ idx: Int, animated: Bool) {
        guard items.indices.contains(idx), metrics.containerWidth > 0 else { return }
        let target = ThumbnailScrollMath.centeredOffset(
            index: idx,
            itemCount: items.count,
            barHeight: barHeight,
            containerWidth: metrics.containerWidth
        )
        lastScrollTargetX = target
        if animated {
            withAnimation(.easeOut(duration: 0.16)) {
                scrollPosition.scrollTo(x: target)
            }
        } else {
            scrollPosition.scrollTo(x: target)
        }
    }
}
