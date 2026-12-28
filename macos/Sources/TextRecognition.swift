import AppKit
import Vision

struct RecognizedCharacter {
    let id: Int
    let text: String
    let bounds: CGRect?
}

struct RecognizedLine {
    let text: String
    let bounds: CGRect
    let characters: [RecognizedCharacter]
}

struct RecognizedText {
    var lines: [RecognizedLine] = []
    var transcript: String { lines.map(\.text).joined(separator: "\n") }
    var allIDs: Set<Int> { Set(lines.flatMap(\.characters).filter { $0.bounds != nil }.map(\.id)) }

    // A caret is the boundary before a character; selections are half-open ranges.
    func caret(at point: CGPoint, line: RecognizedLine) -> Int? {
        guard let first = line.characters.first, let last = line.characters.last else { return nil }
        for character in line.characters {
            if let box = character.bounds, point.x < box.midX { return character.id }
        }
        return point.x < line.bounds.minX ? first.id : last.id + 1
    }

    func line(at point: CGPoint, tolerance: CGSize = .zero, nearest: Bool = false) -> RecognizedLine? {
        let hits = lines.filter { $0.bounds.insetBy(dx: -tolerance.width, dy: -tolerance.height).contains(point) }
        if let hit = hits.min(by: { abs($0.bounds.midY - point.y) < abs($1.bounds.midY - point.y) }) { return hit }
        guard nearest else { return nil }
        return lines.min {
            func distance(_ rect: CGRect) -> CGFloat {
                let dy = max(rect.minY - point.y, point.y - rect.maxY, 0)
                let dx = max(rect.minX - point.x, point.x - rect.maxX, 0)
                return dy * 4 + dx
            }
            return distance($0.bounds) < distance($1.bounds)
        }
    }

    func selecting(from anchor: Int, to focus: Int) -> Set<Int> {
        let range = min(anchor, focus)..<max(anchor, focus)
        return Set(lines.flatMap(\.characters).filter { range.contains($0.id) }.map(\.id))
    }

    func text(for selection: Set<Int>) -> String {
        lines.compactMap { line -> String? in
            let selected = line.characters.filter { selection.contains($0.id) }
            guard let first = selected.first?.id, let last = selected.last?.id else { return nil }
            return line.characters.filter {
                selection.contains($0.id) || ($0.bounds == nil && $0.id > first && $0.id < last)
            }.map(\.text).joined()
        }.joined(separator: "\n")
    }
}

/// Each image owns a cancellable Vision request. No shared request or user data leaves the Mac.
final class TextRecognitionOperation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var request: VNRecognizeTextRequest?

    func cancel() {
        lock.lock(); cancelled = true; let active = request; lock.unlock()
        active?.cancel()
    }

    func run(_ image: CGImage) throws -> RecognizedText {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US", "ja-JP", "ko-KR"]
        request.automaticallyDetectsLanguage = true
        request.minimumTextHeight = 0.0
        request.usesLanguageCorrection = true
        lock.lock(); let stopped = cancelled; self.request = request; lock.unlock()
        guard !stopped else { throw CancellationError() }
        defer { lock.lock(); self.request = nil; lock.unlock() }
        try VNImageRequestHandler(cgImage: image).perform([request])
        lock.lock(); let finishedAfterCancel = cancelled; lock.unlock()
        guard !finishedAfterCancel else { throw CancellationError() }
        var nextID = 0
        let lines = (request.results ?? []).compactMap { observation -> RecognizedLine? in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let string = candidate.string
            let indices = Array(string.indices)
            var boxes: [CGRect?] = indices.map { start in
                let end = string.index(after: start)
                return (try? candidate.boundingBox(for: start..<end))?.boundingBox
            }
            // Some Vision scripts/ligatures share a word box. Split only those duplicate boxes.
            var offset = 0
            while offset < boxes.count {
                guard let box = boxes[offset] else { offset += 1; continue }
                var end = offset + 1
                while end < boxes.count, boxes[end] == box { end += 1 }
                if end - offset > 1 {
                    let width = box.width / CGFloat(end - offset)
                    for i in offset..<end { boxes[i] = CGRect(x: box.minX + CGFloat(i - offset) * width, y: box.minY, width: width, height: box.height) }
                }
                offset = end
            }
            let characters = indices.enumerated().map { index, start -> RecognizedCharacter in
                let end = string.index(after: start), text = String(string[start..<end])
                let whitespace = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                var box = boxes[index]
                if box == nil || whitespace {
                    let left = index > 0 ? boxes[index - 1]?.maxX : observation.boundingBox.minX
                    let right = index + 1 < boxes.count ? boxes[index + 1]?.minX : observation.boundingBox.maxX
                    if let left, let right, right > left {
                        box = CGRect(x: left, y: observation.boundingBox.minY, width: right - left, height: observation.boundingBox.height)
                    } else {
                        let width = observation.boundingBox.width / CGFloat(max(1, indices.count))
                        box = CGRect(x: observation.boundingBox.minX + CGFloat(index) * width, y: observation.boundingBox.minY, width: width, height: observation.boundingBox.height)
                    }
                }
                defer { nextID += 1 }
                return RecognizedCharacter(id: nextID, text: text, bounds: box)
            }
            return RecognizedLine(text: string, bounds: observation.boundingBox, characters: characters)
        }
        return RecognizedText(lines: lines)
    }
}

final class TextSelectionOverlay: NSView {
    weak var canvas: ImageCanvas?
    var imageRect = CGRect.zero
    private var anchor: Int?
    private var dragging = false
    private var identity: UUID?
    private var contextLineText: String?
    private var model: ViewerModel? { canvas?.model }
    private var ready: Bool { model.map { $0.textSelectionEnabled && !$0.recognizing && !$0.loadingImage && !$0.cropping && !$0.recognizedText.lines.isEmpty } ?? false }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    func sync() {
        if identity != model?.imageID || !ready { anchor = nil; dragging = false }
        identity = model?.imageID
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    func screenRect(_ normalized: CGRect) -> CGRect {
        CGRect(x: imageRect.minX + normalized.minX * imageRect.width,
               y: imageRect.minY + normalized.minY * imageRect.height,
               width: normalized.width * imageRect.width, height: normalized.height * imageRect.height)
    }
    private func normalized(_ point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - imageRect.minX) / max(1, imageRect.width), y: (point.y - imageRect.minY) / max(1, imageRect.height))
    }
    private func line(at point: CGPoint, nearest: Bool = false) -> RecognizedLine? {
        model?.recognizedText.line(at: normalized(point), tolerance: CGSize(width: 3 / max(1, imageRect.width), height: 3 / max(1, imageRect.height)), nearest: nearest)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, ready, let superview else { return nil }
        let local = convert(point, from: superview)
        guard bounds.contains(local), imageRect.contains(local), line(at: local) != nil else { return nil }
        return self
    }
    override func resetCursorRects() {
        guard ready, let model else { return }
        for line in model.recognizedText.lines {
            let rect = screenRect(line.bounds).insetBy(dx: -2, dy: -2).intersection(bounds)
            if !rect.isNull && !rect.isEmpty { addCursorRect(rect, cursor: .iBeam) }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let model, ready else { return }
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: imageRect.intersection(bounds)).addClip()
        // Only selected characters receive a translucent fill. Unselected text has no boxes.
        for line in model.recognizedText.lines {
            var boxes: [CGRect] = [], run: CGRect?
            for character in line.characters {
                if model.selectedTextIDs.contains(character.id), let rect = character.bounds {
                    run = run.map { $0.union(rect) } ?? rect
                } else if let completed = run {
                    boxes.append(completed); run = nil
                }
            }
            if let run { boxes.append(run) }
            for box in boxes {
                NSColor.systemBlue.withAlphaComponent(0.30).setFill()
                NSBezierPath(roundedRect: screenRect(box).insetBy(dx: 0, dy: -1), xRadius: 1.5, yRadius: 1.5).fill()
            }
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    override func mouseDown(with event: NSEvent) {
        guard ready, let model else { return }
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        guard let line = line(at: point), let caret = model.recognizedText.caret(at: normalized(point), line: line) else { return }
        if event.modifierFlags.contains(.shift), let anchor {
            model.selectedTextIDs = model.recognizedText.selecting(from: anchor, to: caret)
        } else {
            anchor = caret; model.selectedTextIDs = []
        }
        dragging = true
        if event.clickCount == 2 {
            model.selectedTextIDs = Set(line.characters.map(\.id)); dragging = false
            anchor = line.characters.first?.id
        }
        needsDisplay = true
    }
    override func mouseDragged(with event: NSEvent) {
        guard ready, dragging, let anchor, let model else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard let line = line(at: point, nearest: true), let caret = model.recognizedText.caret(at: normalized(point), line: line) else { return }
        model.selectedTextIDs = model.recognizedText.selecting(from: anchor, to: caret)
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        if dragging { mouseDragged(with: event) }
        dragging = false; needsDisplay = true
    }
    @objc func copy(_ sender: Any?) {
        if model?.selectedText.isEmpty == false {
            model?.copySelectedText()
        } else if let lineText = contextLineText, !lineText.isEmpty {
            NSPasteboard.general.clearContents()
            if NSPasteboard.general.setString(lineText, forType: .string) {
                model?.notify("已复制当前行文字")
            }
        }
    }
    @objc private func copyAllOCR() { model?.copyAllRecognizedText() }
    override func selectAll(_ sender: Any?) { model?.selectAllText(); needsDisplay = true }
    override func keyDown(with event: NSEvent) { canvas?.keyDown(with: event) }
    override func otherMouseDown(with event: NSEvent) { canvas?.otherMouseDown(with: event) }
    override func otherMouseDragged(with event: NSEvent) { canvas?.otherMouseDragged(with: event) }
    override func otherMouseUp(with event: NSEvent) { canvas?.otherMouseUp(with: event) }
    override func scrollWheel(with event: NSEvent) { canvas?.scrollWheel(with: event) }
    override func magnify(with event: NSEvent) { canvas?.magnify(with: event) }
    override func swipe(with event: NSEvent) { canvas?.swipe(with: event) }
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let model else { return nil }
        window?.makeFirstResponder(self)
        let local = convert(event.locationInWindow, from: nil)
        contextLineText = line(at: local)?.text
        let menu = NSMenu(); menu.autoenablesItems = false
        let hasSelection = !model.selectedText.isEmpty
        let copy = NSMenuItem(title: hasSelection ? "复制" : "复制当前行文字", action: #selector(copy(_:)), keyEquivalent: "c")
        copy.target = self; copy.isEnabled = ready && (hasSelection || !(contextLineText?.isEmpty ?? true)); menu.addItem(copy)
        let all = NSMenuItem(title: "全选文字", action: #selector(selectAll(_:)), keyEquivalent: "a")
        all.target = self; all.isEnabled = ready; menu.addItem(all)
        let copyAll = NSMenuItem(title: "复制全部识别文字", action: #selector(copyAllOCR), keyEquivalent: "")
        copyAll.target = self; copyAll.isEnabled = ready && !model.ocrText.isEmpty; menu.addItem(copyAll)
        menu.addItem(.separator())
        let full = NSMenuItem(title: "查看识别全文…", action: #selector(showTranscript), keyEquivalent: "")
        full.target = self; menu.addItem(full)
        return menu
    }
    @objc private func showTranscript() { model?.showTextPanel() }
}
