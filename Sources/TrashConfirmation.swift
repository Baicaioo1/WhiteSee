import AppKit

@MainActor
final class TrashConfirmationPanel: NSPanel {
    enum Choice: Int { case cancel, trash }
    private(set) var selectedChoice = Choice.cancel
    private let cancelButton = TrashChoiceButton(frame: NSRect(x: 20, y: 45, width: 174, height: 32))
    private let trashButton = TrashChoiceButton(frame: NSRect(x: 206, y: 45, width: 174, height: 32))
    private var finished = false

    init(url: URL) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 400, height: 196), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        title = "移到废纸篓确认"; titleVisibility = .hidden; titlebarAppearsTransparent = true
        isReleasedWhenClosed = false; isMovable = false; animationBehavior = .alertPanel
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 196))
        contentView = content
        func label(_ text: String, y: CGFloat, height: CGFloat, font: NSFont, color: NSColor = .labelColor) -> NSTextField {
            let field = NSTextField(wrappingLabelWithString: text)
            field.frame = NSRect(x: 20, y: y, width: 360, height: height)
            field.font = font; field.textColor = color; field.lineBreakMode = .byTruncatingMiddle
            content.addSubview(field); return field
        }
        _ = label("将这张图片移到废纸篓？", y: 156, height: 22, font: .systemFont(ofSize: 16, weight: .semibold))
        let filename = label(url.lastPathComponent, y: 132, height: 18, font: .systemFont(ofSize: 13, weight: .medium))
        filename.maximumNumberOfLines = 1; filename.toolTip = url.lastPathComponent
        let path = label(url.deletingLastPathComponent().path, y: 114, height: 16, font: .systemFont(ofSize: 11), color: .secondaryLabelColor)
        path.maximumNumberOfLines = 1; path.toolTip = url.deletingLastPathComponent().path
        _ = label("可在访达的废纸篓中恢复。", y: 90, height: 17, font: .systemFont(ofSize: 12), color: .secondaryLabelColor)
        let hint = label("← → / Tab 切换　回车确认　Esc 取消", y: 17, height: 14, font: .systemFont(ofSize: 10.5), color: .secondaryLabelColor)
        hint.alignment = .center
        for (button, choice, text) in [(cancelButton, Choice.cancel, "取消"), (trashButton, Choice.trash, "移到废纸篓")] {
            button.title = text; button.tag = choice.rawValue; button.destructive = choice == .trash
            button.target = self; button.action = #selector(clicked(_:)); content.addSubview(button)
        }
        initialFirstResponder = cancelButton
        select(.cancel)
    }

    private func select(_ choice: Choice) {
        selectedChoice = choice
        cancelButton.chosen = choice == .cancel; trashButton.chosen = choice == .trash
        makeFirstResponder(choice == .cancel ? cancelButton : trashButton)
    }

    @objc private func clicked(_ sender: TrashChoiceButton) {
        guard let choice = Choice(rawValue: sender.tag) else { return }
        select(choice); finish(choice)
    }

    private func finish(_ choice: Choice) {
        guard !finished, let parent = sheetParent else { return }
        finished = true
        parent.endSheet(self, returnCode: choice == .trash ? .alertFirstButtonReturn : .alertSecondButtonReturn)
    }

    // Handle only this sheet's events, independently of macOS keyboard-navigation preferences.
    private func handleSelectionKey(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        switch event.keyCode {
        case 123, 126: select(.cancel)
        case 124, 125: select(.trash)
        case 48: select(selectedChoice == .cancel ? .trash : .cancel)
        case 36, 76, 49:
            if !event.isARepeat { finish(selectedChoice) }
        case 53: finish(.cancel)
        default: return false
        }
        return true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        handleSelectionKey(event) || super.performKeyEquivalent(with: event)
    }
    override func sendEvent(_ event: NSEvent) {
        if !handleSelectionKey(event) { super.sendEvent(event) }
    }
}

@MainActor
private final class TrashChoiceButton: NSButton {
    var destructive = false
    var chosen = false {
        didSet {
            needsDisplay = true
            setAccessibilityHelp(chosen ? "已选中，按回车执行" : "用方向键选择，或点击执行")
        }
    }
    override var acceptsFirstResponder: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        setButtonType(.momentaryPushIn); isBordered = false; focusRingType = .none
    }
    required init?(coder: NSCoder) { fatalError() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7)
        let fill: NSColor = chosen
            ? (destructive ? NSColor(srgbRed: 0.8, green: 0.2, blue: 0.22, alpha: 1) : NSColor(srgbRed: 0.23, green: 0.39, blue: 0.78, alpha: 1))
            : .controlBackgroundColor
        fill.setFill(); shape.fill()
        if isHighlighted { NSColor.black.withAlphaComponent(0.15).setFill(); shape.fill() }
        NSColor.separatorColor.setStroke(); shape.lineWidth = 1; shape.stroke()
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: chosen ? NSColor.white : NSColor.labelColor]
        let size = (title as NSString).size(withAttributes: attributes)
        (title as NSString).draw(at: CGPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2), withAttributes: attributes)
    }
}
