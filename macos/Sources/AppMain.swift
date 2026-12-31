import AppKit
import SwiftUI

@MainActor
final class ViewerController: NSObject, NSWindowDelegate {
    let model = ViewerModel()
    let window: NSWindow
    init(purpose: ViewerWindowPurpose = .standard, source: ViewerModel? = nil) {
        let defaultSize = purpose == .standard ? ViewerSettings.defaultNormalWindowSize : NSSize(width: 1040, height: 700)
        window = NSWindow(contentRect: NSRect(origin: .zero, size: defaultSize), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        super.init()
        model.windowPurpose = purpose; model.sourceViewer = source; model.sourceTitle = source?.title ?? ""
        window.title = "WhiteSee"; window.titleVisibility = .hidden; window.titlebarAppearsTransparent = true
        window.minSize = NSSize(width: 420, height: 500); window.isReleasedWhenClosed = false; window.delegate = self
        switch ViewerSettings.shared.theme {
        case "light":
            window.appearance = NSAppearance(named: .aqua)
            window.backgroundColor = NSColor(white: 0.96, alpha: 1)
        case "dark":
            window.appearance = NSAppearance(named: .darkAqua)
            window.backgroundColor = NSColor(srgbRed: 0.035, green: 0.038, blue: 0.048, alpha: 1)
        default:
            window.appearance = nil
            window.backgroundColor = .windowBackgroundColor
        }
        model.window = window
        window.contentView = NSHostingView(rootView: ViewerRoot(model: model))
        if purpose == .standard, let screen = window.screen ?? NSScreen.main {
            let restored = ViewerSettings.shared.clampedNormalWindowFrame(in: screen.visibleFrame, minSize: window.minSize)
            window.setFrame(restored, display: false)
        } else {
            window.center()
        }
        model.updateWindowTitle()
    }
    private func persistNormalFrameIfAppropriate() {
        guard model.windowPurpose == .standard,
              !model.comparing,
              !window.styleMask.contains(.fullScreen) else { return }
        ViewerSettings.shared.saveNormalWindowFrame(window.frame)
    }
    func show() { window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true) }
    func windowDidEndLiveResize(_ notification: Notification) { persistNormalFrameIfAppropriate() }
    func windowDidMove(_ notification: Notification) { persistNormalFrameIfAppropriate() }
    func windowWillClose(_ notification: Notification) {
        if model.windowPurpose == .standard {
            if model.comparing, let saved = model.compareModel.preCompareFrame {
                ViewerSettings.shared.saveNormalWindowFrame(saved)
            } else {
                persistNormalFrameIfAppropriate()
            }
        }
        model.cleanup()
        AppCoordinator.shared.viewers.removeAll { $0 === self }
    }
}

@MainActor
final class AppCoordinator: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSWindowDelegate {
    static let shared = AppCoordinator()
    var viewers: [ViewerController] = []
    var pins: [NSWindow] = []
    private var onboardingWindow: NSWindow?
    private(set) var settingsWindow: NSWindow?
    private weak var settingsModel: ViewerModel?
    private var pendingOpenURLs: [URL] = []
    private var initialOnboarding = false
    var current: ViewerModel? { viewers.first { $0.window === NSApp.keyWindow }?.model ?? viewers.first { $0.window === NSApp.mainWindow }?.model ?? viewers.last?.model }
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        NSImageView.defaultPreferredImageDynamicRange = .high
        buildMenus()
        GlobalHotKey.shared.register()
        if viewers.isEmpty {
            let paths = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") && FileManager.default.fileExists(atPath: $0) }
            let urls = paths.map { URL(fileURLWithPath: $0) }
            if FolderAccessStore.shared.needsOnboarding { pendingOpenURLs.append(contentsOf: urls); newViewer() }
            else { newViewer(urls: urls) }
        }
        NSApp.activate(ignoringOtherApps: true)
        if FolderAccessStore.shared.needsOnboarding { showFileAccessGuide(automaticallyAskForFolder: true) }
        UpdateChecker.shared.checkOnLaunchIfNeeded()
    }
    private static func normalizedFolder(for url: URL) -> URL {
        var isDirectory: ObjCBool = false
        let dir = (url.hasDirectoryPath || (FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue))
            ? url
            : url.deletingLastPathComponent()
        return dir.standardizedFileURL.resolvingSymlinksInPath()
    }

    private static func normalizedFolder(of model: ViewerModel) -> URL? {
        if let folder = model.folder {
            return folder.standardizedFileURL.resolvingSymlinksInPath()
        }
        if let url = model.currentURL ?? model.requestedURL {
            return url.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
        }
        return nil
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if FolderAccessStore.shared.needsOnboarding { pendingOpenURLs.append(contentsOf: urls); return }
        let mode = ViewerSettings.shared.openingMode
        if mode == "pin" {
            for url in urls {
                FolderAccessStore.shared.activateRememberedAccess(to: url)
                let access = IncomingFileAccess([url])
                if url.isFileURL, !ImageEngine.isVideo(url), let image = NSImage(contentsOf: url) {
                    withExtendedLifetime(access) { pinImage(image, title: url.lastPathComponent) }
                } else { newViewer().open([url], pinWhenReady: !ImageEngine.isVideo(url)) }
            }
        } else if mode == "multiple" {
            for url in urls { newViewer(urls: [url]) }
        } else if mode == "single" {
            if let current { current.open(urls); current.window?.makeKeyAndOrderFront(nil) }
            else { newViewer(urls: urls) }
        } else {
            // Default ("differentFolder"): reuse the window for the same folder (or an empty Home window);
            // open a new WhiteSee window when opening media from another folder.
            let targetDir = urls.first.map(Self.normalizedFolder(for:))
            if let targetDir, let current, Self.normalizedFolder(of: current) == targetDir {
                current.open(urls)
                current.window?.makeKeyAndOrderFront(nil)
            } else if let targetDir, let existing = viewers.first(where: {
                $0.model.windowPurpose == .standard && Self.normalizedFolder(of: $0.model) == targetDir
            }) {
                existing.model.open(urls)
                existing.show()
            } else if let current, current.windowPurpose == .standard, !current.hasImage, current.folder == nil, current.items.isEmpty, !current.busy {
                current.open(urls)
                current.window?.makeKeyAndOrderFront(nil)
            } else {
                newViewer(urls: urls)
            }
        }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { if !flag { newViewer() }; return true }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        closeSettingsWindow()
        onboardingWindow?.orderOut(nil)
        UpdateChecker.dismissBlockingModalsForTermination()
        return .terminateNow
    }

    @discardableResult func newViewer(urls: [URL] = [], image: CGImage? = nil, title: String = "图片", purpose: ViewerWindowPurpose = .standard, source: ViewerModel? = nil) -> ViewerModel {
        let anchorFrame = (viewers.first { $0.window === NSApp.keyWindow } ?? viewers.last)?.window.frame
        let controller = ViewerController(purpose: purpose, source: source)
        if let anchor = anchorFrame, let screen = controller.window.screen ?? NSScreen.main {
            let visible = screen.visibleFrame
            var origin = NSPoint(x: anchor.origin.x + 28, y: anchor.origin.y - 28)
            if origin.x + controller.window.frame.width > visible.maxX { origin.x = visible.minX + 40 }
            if origin.y < visible.minY { origin.y = visible.maxY - controller.window.frame.height - 24 }
            controller.window.setFrameOrigin(origin)
        }
        viewers.append(controller); controller.show()
        if let image { controller.model.loadMemory(image, name: title) }
        else if !urls.isEmpty { controller.model.open(urls) }
        return controller.model
    }

    func pinImage(_ image: NSImage, title: String) {
        guard image.size.width.isFinite, image.size.height.isFinite, image.size.width > 0, image.size.height > 0 else { return }
        let maxSize = CGSize(width: 480, height: 480)
        let ratio = min(maxSize.width / max(1, image.size.width), maxSize.height / max(1, image.size.height))
        let size = CGSize(width: max(100, image.size.width * ratio), height: max(70, image.size.height * ratio))
        let panel = FloatingPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .resizable], backing: .buffered, defer: false)
        configurePin(panel, title: title); panel.isOpaque = false; panel.backgroundColor = .clear; panel.minSize = NSSize(width: 70, height: 70)
        panel.contentView = PinnedImageView(image: image); panel.contentAspectRatio = size
        placePin(panel)
    }
    func pinText(_ text: String) {
        let panel = FloatingPanel(contentRect: NSRect(x: 0, y: 0, width: 330, height: 300), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        configurePin(panel, title: "便笺 · WhiteSee"); panel.contentView = NSHostingView(rootView: TextPinView(text: text)); panel.minSize = NSSize(width: 190, height: 140)
        placePin(panel)
    }
    private func configurePin(_ panel: NSPanel, title: String) {
        panel.title = title; panel.level = .floating; panel.hidesOnDeactivate = false; panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hasShadow = true; panel.isReleasedWhenClosed = false; panel.delegate = self
    }
    private func placePin(_ panel: NSPanel) {
        panel.center(); let offset = CGFloat(pins.count % 6) * 26
        panel.setFrameOrigin(NSPoint(x: panel.frame.minX + offset, y: panel.frame.minY - offset)); pins.append(panel); panel.makeKeyAndOrderFront(nil)
    }
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === onboardingWindow {
            FolderAccessStore.shared.completeOnboarding()
            onboardingWindow = nil
            let openSelection = initialOnboarding
            initialOnboarding = false
            let pending = pendingOpenURLs; pendingOpenURLs = []
            if !pending.isEmpty { application(NSApp, open: pending) }
            else if openSelection, let selected = FolderAccessStore.shared.lastSelectedFolder { current?.open([selected]) }
        } else if window === settingsWindow {
            settingsModel?.showSettings = false
            for vc in viewers { vc.model.showSettings = false }
            window.contentView = nil
            settingsWindow = nil
            settingsModel = nil
            current?.focusCanvas()
        } else { pins.removeAll { $0 === window } }
    }

    func syncSettingsWindowAppearance() {
        guard let settingsWindow else { return }
        switch ViewerSettings.shared.theme {
        case "light": settingsWindow.appearance = NSAppearance(named: .aqua)
        case "dark": settingsWindow.appearance = NSAppearance(named: .darkAqua)
        default: settingsWindow.appearance = nil
        }
    }

    func showSettings(for model: ViewerModel? = nil, category: SettingsCategory = .appearance, activate: Bool = true) {
        let target: ViewerModel
        if let model { target = model }
        else if let current { target = current }
        else { target = newViewer() }

        if let existing = settingsWindow, settingsModel === target {
            syncSettingsWindowAppearance()
            target.showSettings = true
            if activate {
                existing.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            } else {
                existing.orderBack(nil)
            }
            return
        }

        if let old = settingsWindow {
            old.delegate = nil
            old.close()
            settingsWindow = nil
            settingsModel = nil
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 790, height: 650),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "设置 · WhiteSee"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = NSHostingView(rootView: SettingsView(model: target, settings: .shared, category: category))
        window.center()
        settingsWindow = window
        settingsModel = target
        syncSettingsWindowAppearance()
        target.showSettings = true
        if activate {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            window.orderBack(nil)
        }
    }

    func closeSettingsWindow() {
        if let w = settingsWindow {
            if w.isVisible { w.close() }
            w.contentView = nil
        }
        settingsWindow = nil
        settingsModel?.showSettings = false
        settingsModel = nil
        for vc in viewers { vc.model.showSettings = false }
    }
    func showFileAccessGuide(automaticallyAskForFolder: Bool = false) {
        if let onboardingWindow { onboardingWindow.makeKeyAndOrderFront(nil); return }
        initialOnboarding = automaticallyAskForFolder
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 650, height: 545), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "首次使用与文件授权 · WhiteSee"; window.isReleasedWhenClosed = false; window.delegate = self
        window.contentView = NSHostingView(rootView: FirstRunView(finish: { [weak self] in self?.onboardingWindow?.close() }))
        onboardingWindow = window; window.center(); window.makeKeyAndOrderFront(nil)
        if automaticallyAskForFolder {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self, weak window] in
                guard let self, let window, self.onboardingWindow === window, window.isVisible, self.pendingOpenURLs.isEmpty, FolderAccessStore.shared.grants.isEmpty, NSApp.modalWindow == nil else { return }
                FolderAccessStore.shared.chooseFolders()
            }
        }
    }
    func fitWindow(_ model: ViewerModel) {
        if model.comparing {
            model.compareModel.adaptWindow(model.window, animated: true)
            return
        }
        guard model.mediaKind != .video, let image = model.image,
              image.size.width.isFinite, image.size.height.isFinite, image.size.width > 0, image.size.height > 0,
              let window = model.window, let screen = window.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame.insetBy(dx: 40, dy: 40)
        let bars = ViewerSettings.shared
        let extra: CGFloat = model.autoHidingBars || model.immersive ? 0
            : bars[.top] + bars[.bottom] + 2 + (model.showGallery && !model.items.isEmpty ? bars[.thumbnails] + 1 : 0)
        let availableHeight = max(120, visible.height - extra)
        let ratio = min(max(120, visible.width) / image.size.width, availableHeight / image.size.height, 1)
        guard ratio.isFinite, ratio > 0 else { return }
        let targetW = min(visible.width, max(800, (image.size.width * ratio).rounded()))
        let targetH = min(visible.height, max(530, (image.size.height * ratio + extra).rounded()))
        let oldFrame = window.frame
        let x = min(max(visible.minX, oldFrame.midX - targetW / 2), max(visible.minX, visible.maxX - targetW))
        let y = min(max(visible.minY, oldFrame.midY - targetH / 2), max(visible.minY, visible.maxY - targetH))
        window.setFrame(NSRect(x: x.rounded(), y: y.rounded(), width: targetW, height: targetH), display: true, animate: true)
        model.zoom = nil
        if model.windowPurpose == .standard && !window.styleMask.contains(.fullScreen) {
            ViewerSettings.shared.saveNormalWindowFrame(window.frame)
        }
    }
    private func add(_ menu: NSMenu, _ title: String, _ action: Selector, key: String = "", modifiers: NSEvent.ModifierFlags = .command) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key); item.target = self; item.keyEquivalentModifierMask = modifiers; menu.addItem(item)
    }
    private func submenu(_ title: String, root: NSMenu) -> NSMenu { let item = NSMenuItem(title: title, action: nil, keyEquivalent: ""); let menu = NSMenu(title: title); item.submenu = menu; root.addItem(item); return menu }
    private func buildMenus() {
        let root = NSMenu()
        let app = submenu("WhiteSee", root: root)
        add(app, "关于 WhiteSee", #selector(about)); add(app, "检查更新…", #selector(checkForUpdates)); app.addItem(.separator()); add(app, "设置…", #selector(settings), key: ",")
        app.addItem(.separator()); let servicesItem = NSMenuItem(title: "服务", action: nil, keyEquivalent: ""); let services = NSMenu(); servicesItem.submenu = services; app.addItem(servicesItem); NSApp.servicesMenu = services
        app.addItem(.separator()); add(app, "隐藏 WhiteSee", #selector(hideApp), key: "h"); add(app, "隐藏其他", #selector(hideOthers), key: "h", modifiers: [.command, .option]); add(app, "全部显示", #selector(showAll))
        app.addItem(.separator()); add(app, "退出 WhiteSee", #selector(quit), key: "q")
        let file = submenu("文件", root: root)
        add(file, "新建窗口", #selector(newWindow), key: "n"); add(file, "打开图片或文件夹…", #selector(openFile), key: "o"); add(file, "打开文件夹…", #selector(openFolder), key: "o", modifiers: [.command, .shift]); file.addItem(.separator())
        add(file, "导出副本…", #selector(exportImage), key: "s"); add(file, "批量转换与缩放…", #selector(batchExport), key: "s", modifiers: [.command, .shift]); add(file, "打印…", #selector(printImage), key: "p")
        file.addItem(.separator()); add(file, "重命名…", #selector(rename)); add(file, "在访达中显示", #selector(reveal), key: "r", modifiers: [.command, .shift]); add(file, "用系统预览打开", #selector(openInPreview)); add(file, "移到废纸篓…", #selector(trash), key: "\u{8}", modifiers: .command)
        file.addItem(.separator()); add(file, "关闭窗口", #selector(closeWindow), key: "w")
        let edit = submenu("编辑", root: root)
        add(edit, "撤销预览调整", #selector(undo), key: "z"); add(edit, "还原全部调整", #selector(resetEdits)); edit.addItem(.separator())
        let copy = NSMenuItem(title: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c"); edit.addItem(copy)
        let paste = NSMenuItem(title: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v"); edit.addItem(paste)
        let all = NSMenuItem(title: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"); edit.addItem(all)
        add(edit, "复制图片", #selector(copyImage), key: "c", modifiers: [.command, .shift]); add(edit, "粘贴图片 / 文字", #selector(pasteContent), key: "v", modifiers: [.command, .option]); add(edit, "剪贴板贴图 / 便笺", #selector(pinClipboard), key: "v", modifiers: [.command, .shift])
        edit.addItem(.separator()); add(edit, "顺时针旋转", #selector(rotate)); add(edit, "水平翻转", #selector(flip)); add(edit, "垂直翻转", #selector(flipVertical)); add(edit, "裁剪…", #selector(crop)); add(edit, "提取图片主体", #selector(subject))
        let view = submenu("显示", root: root)
        add(view, "上一张", #selector(previous)); add(view, "下一张", #selector(next)); view.addItem(.separator())
        add(view, "适合窗口", #selector(fit)); add(view, "实际像素", #selector(actual)); add(view, "窗口适应图片", #selector(fitWindowAction)); view.addItem(.separator())
        add(view, "缩略图", #selector(gallery)); add(view, "A/B 对比", #selector(compare)); add(view, "图片信息", #selector(info)); add(view, "识别文字", #selector(ocr)); add(view, "贴图置顶", #selector(pin)); add(view, "播放 / 暂停幻灯片", #selector(slideshow)); view.addItem(.separator())
        add(view, "沉浸模式", #selector(immersive)); add(view, "全屏", #selector(fullscreen), key: "f", modifiers: [.command, .control])
        let windows = submenu("窗口", root: root); NSApp.windowsMenu = windows
        add(windows, "最小化", #selector(minimize), key: "m"); add(windows, "关闭所有贴图与便笺", #selector(closePins))
        let help = submenu("帮助", root: root); add(help, "使用指南与快捷键", #selector(helpAction), key: "/", modifiers: [.command, .shift])
        NSApp.mainMenu = root
    }
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(info) {
            menuItem.title = current?.mediaKind.inspectorTitle ?? "图片信息"
            return current?.hasImage == true
        }
        if menuItem.action == #selector(exportImage) {
            switch current?.mediaKind {
            case .video: menuItem.title = "视频转换与截帧…"
            case .livePhoto: menuItem.title = "实况转换与导出…"
            default: menuItem.title = "导出副本…"
            }
            return current?.hasImage == true && current?.loadingImage == false
        }
        let imageOnly: [Selector] = [#selector(printImage), #selector(copyImage), #selector(rotate), #selector(flip), #selector(flipVertical), #selector(crop), #selector(subject), #selector(pin), #selector(ocr), #selector(fitWindowAction)]
        if imageOnly.contains(menuItem.action ?? #selector(about)) {
            return current?.hasImage == true && current?.loadingImage == false && current?.mediaKind != .video
        }
        if menuItem.action == #selector(compare) {
            return current?.hasImage == true
        }
        if menuItem.action == #selector(undo) || menuItem.action == #selector(resetEdits) {
            return current?.edits.isEmpty == false && current?.loadingImage == false && current?.mediaKind != .video
        }
        if menuItem.action == #selector(rename) || menuItem.action == #selector(trash) {
            return current.flatMap { model in model.currentURL.map { model.canManageFile($0) } } ?? false
        }
        if menuItem.action == #selector(reveal) || menuItem.action == #selector(openInPreview) { return current?.currentURL != nil }
        return true
    }
    @objc func about() { NSApp.orderFrontStandardAboutPanel(options: [.applicationName: "WhiteSee", .credits: NSAttributedString(string: "本地看图 · 实况视频 · 格式转换 · 桌面贴图 · 文字识别\nMac 内部测试通用版。")]) }
    @objc func checkForUpdates() { Task { await UpdateChecker.shared.checkForUpdates(manual: true) } }
    @objc func settings() { showSettings(for: current) }
    @objc func newWindow() { newViewer() }
    @objc func openFile() { if current == nil { newViewer() }; current?.openPanel() }
    @objc func openFolder() { if current == nil { newViewer() }; current?.openPanel(folderOnly: true) }
    @objc func exportImage() { current?.showExport = true }
    @objc func batchExport() { current?.showBatch = true }
    @objc func rename() { current?.rename() }
    @objc func reveal() { current?.reveal() }
    @objc func trash() { current?.trash() }
    @objc func closeWindow() { NSApp.keyWindow?.performClose(nil) }
    @objc func minimize() { NSApp.keyWindow?.miniaturize(nil) }
    @objc func undo() { current?.undo() }
    @objc func resetEdits() { current?.resetEdits() }
    @objc func copyImage() { current?.copyImage() }
    @objc func pasteContent() { if current == nil { newViewer() }; current?.paste() }
    @objc func rotate() { current?.addEdit(.rotate) }
    @objc func flip() { current?.addEdit(.flipHorizontal) }
    @objc func flipVertical() { current?.addEdit(.flipVertical) }
    @objc func crop() { current?.perform(.crop) }
    @objc func subject() { current?.extractSubject() }
    @objc func previous() { current?.navigate(-1) }
    @objc func next() { current?.navigate(1) }
    @objc func fit() { current?.perform(.fit) }
    @objc func actual() { current?.perform(.actual) }
    @objc func fitWindowAction() { if let current { fitWindow(current) } }
    @objc func gallery() { current?.perform(.gallery) }
    @objc func compare() { current?.perform(.compare) }
    @objc func info() { current?.perform(.info) }
    @objc func ocr() { current?.perform(.ocr) }
    @objc func pin() { current?.pin() }
    @objc func slideshow() { current?.perform(.slideshow) }
    @objc func immersive() { current?.perform(.immersive) }
    @objc func fullscreen() { current?.perform(.fullscreen) }
    @objc func helpAction() { if current == nil { newViewer() }; current?.showHelp = true }
    @objc func hideApp() { NSApp.hide(nil) }
    @objc func hideOthers() { NSApp.hideOtherApplications(nil) }
    @objc func showAll() { NSApp.unhideAllApplications(nil) }
    @objc func quit() { NSApp.terminate(nil) }
    @objc func closePins() { for pin in Array(pins) { pin.close() } }
    @objc func pinClipboard() {
        let pb = NSPasteboard.general
        if let image = NSImage(pasteboard: pb) { pinImage(image, title: "剪贴板贴图") }
        else if let urls = pb.readObjects(forClasses: [NSURL.self]) as? [URL], let url = urls.first, let image = NSImage(contentsOf: url) { pinImage(image, title: url.lastPathComponent) }
        else if let text = pb.string(forType: .string), !text.isEmpty { pinText(text) }
        else { current?.notify("剪贴板中没有可贴出的图片或文字") }
    }
    @objc func printImage() {
        guard current?.mediaKind != .video, let image = current?.image,
              image.size.width > 0, image.size.height > 0 else { return }
        let view = NSImageView(frame: NSRect(origin: .zero, size: image.size)); view.image = image; view.imageScaling = .scaleProportionallyUpOrDown
        let info = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo()
        info.horizontalPagination = .fit; info.verticalPagination = .fit
        NSPrintOperation(view: view, printInfo: info).run()
    }
    @objc func openInPreview() { current?.openInPreview() }
}

extension ImageCanvas {
    @objc func copy(_ sender: Any?) {
        if model?.selectedText.isEmpty == false, model?.cropping == false { model?.copySelectedText() }
        else { model?.copyImage() }
    }
    override func selectAll(_ sender: Any?) { model?.selectAllText() }
    @objc func paste(_ sender: Any?) { model?.paste() }
}

@main
struct WhiteSeeApplication {
    @MainActor static func main() {
        let application = NSApplication.shared
        if CommandLine.arguments.contains("--self-test") || CommandLine.arguments.contains("--canvas-test") {
            setbuf(stdout, nil)
            do {
                if CommandLine.arguments.contains("--canvas-test") {
                    let directory = URL(fileURLWithPath: "/private/tmp/yinglan-canvas-test-" + UUID().uuidString)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    print("FIXTURES \(directory.path)")
                    try CanvasAppearanceTest.run(directory: directory)
                } else {
                    var filter: String?
                    if let fIdx = CommandLine.arguments.firstIndex(of: "--filter"), fIdx + 1 < CommandLine.arguments.count {
                        filter = CommandLine.arguments[fIdx + 1]
                    }
                    try SelfTest.run(filter: filter)
                }
                exit(0)
            }
            catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
        }
        application.setActivationPolicy(.regular)
        application.delegate = AppCoordinator.shared
        application.run()
    }
}
