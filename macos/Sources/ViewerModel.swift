import AppKit
import AVFoundation
import SwiftUI

enum InspectorTab: String { case info, text }
enum ViewerWindowPurpose {
    case standard, subject, imageReference
    var badge: String? {
        switch self { case .standard: return nil; case .subject: return "主体提取 · 副窗口"; case .imageReference: return "图片 · 副窗口" }
    }
}
enum SortOrder: String, CaseIterable, Identifiable {
    case name = "名称", kind = "文件类型", modified = "修改时间", created = "创建时间", capture = "拍摄时间", size = "文件大小", pixels = "图片像素", random = "随机"
    var id: String { rawValue }
    func sorted(_ urls: [URL], descending: Bool) -> [URL] {
        if self == .random { return urls.shuffled() }
        var sizes: [URL: Int64] = [:], dates: [URL: Date] = [:], names: [URL: String] = [:]
        for url in urls {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .creationDateKey, .contentModificationDateKey])
            switch self {
            case .size: sizes[url] = Int64(values?.fileSize ?? 0)
            case .modified: dates[url] = values?.contentModificationDate ?? .distantPast
            case .created: dates[url] = values?.creationDate ?? .distantPast
            case .pixels:
                let d = ImageEngine.details(url)
                let (prod, overflow) = Int64(d.width).multipliedReportingOverflow(by: Int64(d.height))
                sizes[url] = overflow ? Int64.max : max(0, prod)
            case .capture: names[url] = ImageEngine.details(url).captureDate
            case .kind: names[url] = url.pathExtension.lowercased()
            default: break
            }
        }
        return urls.sorted { a, b in
            let comparison: ComparisonResult
            switch self {
            case .size, .pixels: comparison = (sizes[a] ?? 0).compare(sizes[b] ?? 0)
            case .modified, .created: comparison = (dates[a] ?? .distantPast).compare(dates[b] ?? .distantPast)
            case .kind, .capture: comparison = (names[a] ?? "").localizedStandardCompare(names[b] ?? "")
            default: comparison = .orderedSame
            }
            let final = comparison == .orderedSame ? a.path.localizedStandardCompare(b.path) : comparison
            return descending ? final == .orderedDescending : final == .orderedAscending
        }
    }
}

private extension Int64 {
    func compare(_ other: Int64) -> ComparisonResult { self == other ? .orderedSame : (self < other ? .orderedAscending : .orderedDescending) }
}

struct FolderAccessRequest: Identifiable {
    enum Retry { case scan, image }
    let id = UUID()
    let folder: URL
    let image: URL?
    let retry: Retry
    var afterConfirmation = false
}

final class IncomingFileAccess {
    private let active: [URL]
    init(_ urls: [URL]) { active = urls.filter { $0.isFileURL && $0.startAccessingSecurityScopedResource() } }
    deinit { active.forEach { $0.stopAccessingSecurityScopedResource() } }
}

@MainActor
final class ViewerModel: ObservableObject {
    @Published var items: [URL] = []
    @Published var index = 0
    @Published var image: NSImage?
    @Published var cgImage: CGImage?
    @Published var details = ImageDetails()
    @Published var title = "WhiteSee"
    @Published var windowPurpose = ViewerWindowPurpose.standard
    @Published var sourceTitle = ""
    weak var sourceViewer: ViewerModel?
    var windowTitle: String { ([title == "WhiteSee" ? nil : title, windowPurpose.badge, "WhiteSee"] as [String?]).compactMap { $0 }.joined(separator: " — ") }
    func updateWindowTitle() { window?.title = windowTitle }
    func returnToSource() {
        guard let source = sourceViewer?.window, source.isVisible else { notify("原图窗口已关闭"); return }
        source.makeKeyAndOrderFront(nil)
    }
    @Published var folder: URL?
    @Published var busy = false
    @Published var busyText = "正在打开…"
    @Published private(set) var loadingImage = false
    @Published private(set) var showImageLoadingIndicator = false
    @Published var error: String?
    @Published var toast: String?
    @Published var zoom: CGFloat? = nil
    @Published var fittedZoom: CGFloat = 1
    var effectiveZoom: CGFloat { zoom ?? fittedZoom }
    @Published var fitMode = "fit"
    @Published var imageID = UUID()
    @Published var showGallery = ViewerSettings.shared.showThumbnails
    @Published var inspector: InspectorTab?
    @Published var comparing = false
    let compareModel = CompareModel()
    @Published var immersive = false
    @Published var barsPinned = false
    var canOverlayBars: Bool { hasImage && !cropping && accessRequest == nil }
    var autoHidingBars: Bool { ViewerSettings.shared.autoHideBars && canOverlayBars }
    @Published var cropping = false
    @Published var cropRect: CGRect?
    @Published private(set) var cropPixelSize = CGSize.zero
    @Published private(set) var cropPreparing = false
    @Published private(set) var cropAnalyzing = false
    @Published private(set) var cropAspect = CropAspect.free
    @Published private(set) var cropAspectFlipped = false
    @Published private(set) var cropCustomRatio = CGSize(width: 1, height: 1)
    @Published private(set) var cropPadding = 0
    @Published var cropNotice: String?
    @Published var edits: [ImageEdit] = []
    @Published var playing = false
    @Published var mediaPlayer = VideoPlaybackController()
    @Published var isVideo = false
    @Published var livePhotoVideoURL: URL?
    @Published var livePlaybackActive = false
    @Published var mediaKind: MediaKind = .none
    var isShowingVideoPlayer: Bool { isVideo || (livePhotoVideoURL != nil && livePlaybackActive) }
    var isPortraitVideo: Bool {
        guard isVideo || (livePhotoVideoURL != nil && livePlaybackActive) else { return false }
        let w = details.width > 0 ? details.width : (cgImage?.width ?? 0)
        let h = details.height > 0 ? details.height : (cgImage?.height ?? 0)
        return w > 0 && h > 0 && h > w
    }
    enum FrameCaptureAction { case save, copy, pin }
    @Published var showSettings = false
    @Published var showExport = false
    @Published var showBatch = false
    @Published var showHelp = false
    @Published var recursive = false
    @Published var extensionFilter = ""
    @Published var sortOrder = SortOrder.name
    @Published var descending = false
    @Published private(set) var recognizedText = RecognizedText()
    @Published private(set) var textSelectionEnabled = true
    @Published private(set) var ocrFailure: String?
    @Published var selectedTextIDs: Set<Int> = []
    @Published var ocrText = ""
    @Published var recognizing = false
    @Published var page = 0
    @Published var batchProgress = ""
    @Published var exporting = false
    @Published var exportProgress: Double = 0
    @Published var exportStage = ""
    private var mediaExportTask: Task<Void, Never>?
    @Published private(set) var presentingFileAction = false
    private var trashConfirmation: TrashConfirmationPanel?
    @Published private(set) var accessRequest: FolderAccessRequest?
    private var incomingAccess: IncomingFileAccess?
    private var pendingPin: URL?
    weak var window: NSWindow?
    var canvas: ImageCanvas?
    private var memoryImage: CGImage?
    private var generation = UUID()
    private var ocrGeneration = UUID()
    private var ocrImageID: UUID?
    private var ocrTask: Task<Void, Never>?
    private var ocrOperation: TextRecognitionOperation?
    var selectedText: String { recognizedText.text(for: selectedTextIDs) }
    private var scanGeneration = UUID()
    private var slideshowTimer: Timer?
    private var lastWindowMode: WindowMode?
    private let imageLoader: ImageLoadService
    private var imageTask: Task<Void, Never>?
    private var scanTask: Task<Void, Never>?
    private var indicatorTask: Task<Void, Never>?
    private var prefetchTask: Task<Void, Never>?
    private var prefetchedURLs: Set<URL> = []
    private var displayedURL: URL?
    private var displayedIndex: Int?
    private var requestedPage = 0
    private var navigationDirection = 1
    private var cropSource: CGImage?
    private var cropToken = UUID()
    private var cropPreparation: Task<CGImage, Error>?
    private var cropScan: Task<CGRect?, Error>?
    private let folderWatcher = FolderWatcher()
    private var folderSyncTask: Task<Void, Never>?
    private var liveMetadataTask: Task<Void, Never>?
    private var subjectTask: Task<Void, Never>?
    private var batchExportTask: Task<Void, Never>?
    private lazy var videoMenuTarget = VideoContextMenuTarget(model: self)
    nonisolated(unsafe) private var appActiveObserver: NSObjectProtocol?

    init(imageLoader: ImageLoadService = .shared) {
        self.imageLoader = imageLoader
        mediaPlayer.onMetadataReady = { [weak self] url, meta in
            self?.applyVideoMetadata(meta, for: url)
        }
        appActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.syncFolderChanges()
            }
        }
    }

    deinit {
        folderWatcher.stop()
        slideshowTimer?.invalidate()
        if let appActiveObserver {
            NotificationCenter.default.removeObserver(appActiveObserver)
        }
    }

    func cleanup() {
        stopWatchingFolder()
        if let appActiveObserver {
            NotificationCenter.default.removeObserver(appActiveObserver)
            self.appActiveObserver = nil
        }
        liveMetadataTask?.cancel(); liveMetadataTask = nil
        scanTask?.cancel(); scanTask = nil
        subjectTask?.cancel(); subjectTask = nil
        batchExportTask?.cancel(); batchExportTask = nil
        compareModel.teardown()
        comparing = false
        mediaPlayer.teardown()
        clearAccessRequest()
        cancelTrashConfirmation()
        stopSlideshow()
        cancelImageLoading()
        canvas = nil
    }

    var requestedURL: URL? { items.indices.contains(index) ? items[index] : nil }
    var currentURL: URL? { displayedURL }
    var hasImage: Bool { image != nil }
    var countLabel: String {
        if let displayedIndex, items.indices.contains(displayedIndex), items[displayedIndex] == displayedURL { return "\(displayedIndex + 1) / \(items.count)" }
        return loadingImage ? "载入中…" : (hasImage ? "剪贴板图片" : "尚未打开文件")
    }
    var pixelLabel: String {
        if details.width > 0 && details.height > 0 { return "\(details.width) × \(details.height)" }
        guard let cgImage else { return "" }
        return "\(cgImage.width) × \(cgImage.height)"
    }
    var videoDetailLabel: String {
        if !details.videoSummary.isEmpty { return details.videoSummary }
        return pixelLabel
    }

    private func resolveMediaKind(details: ImageDetails, isVideo: Bool, liveURL: URL?, hasContent: Bool) -> MediaKind {
        if isVideo { return .video }
        if liveURL != nil { return .livePhoto }
        if details.isAnimated { return .animatedImage }
        if details.isDocument || details.pages > 1 { return .document }
        return hasContent ? .image : .none
    }

    func applyVideoMetadata(_ meta: VideoMetadataInfo, for url: URL) {
        let targetPath = url.standardizedFileURL.resolvingSymlinksInPath().path
        if isVideo, displayedURL?.standardizedFileURL.resolvingSymlinksInPath().path == targetPath {
            let (sections, flat) = meta.detailSections(for: url)
            details.sections = sections
            details.rows = flat
            if meta.width > 0 && meta.height > 0 {
                details.width = meta.width
                details.height = meta.height
            }
            details.videoSummary = meta.shortSummary
        } else if let liveURL = livePhotoVideoURL, liveURL.standardizedFileURL.resolvingSymlinksInPath().path == targetPath {
            let section = meta.liveCompanionSection(for: liveURL)
            if let existingIdx = details.sections.firstIndex(where: { $0.title == "实况视频轨" }) {
                details.sections[existingIdx] = section
            } else {
                details.sections.append(section)
            }
            details.rows = details.sections.flatMap(\.rows)
        }
    }

    func startWatchingFolder(_ folderURL: URL) {
        folderWatcher.watch(folder: folderURL, recursive: recursive) { [weak self] in
            Task { @MainActor [weak self] in
                self?.syncFolderChanges()
            }
        }
    }

    func stopWatchingFolder() {
        folderSyncTask?.cancel(); folderSyncTask = nil
        folderWatcher.stop()
    }

    func syncFolderChanges() {
        guard let folder, !busy, !exporting, !presentingFileAction, accessRequest == nil else { return }
        let token = scanGeneration
        let recursive = self.recursive, filter = extensionFilter, order = sortOrder, descending = self.descending
        let oldItemsSnapshot = items
        folderSyncTask?.cancel()
        folderSyncTask = Task { [weak self] in
            let diffOutcome = await Task.detached(priority: .utility) { () -> Result<([URL], Bool, String, String), Error> in
                do {
                    let scanned = try ImageEngine.readableFiles(in: folder, recursive: recursive, filter: filter)
                    let rawRoot = folder.standardizedFileURL.path
                    let canonRoot = folder.standardizedFileURL.resolvingSymlinksInPath().path
                    let fastCanonical: (URL) -> String = { url in
                        let p = url.standardizedFileURL.path
                        if p.hasPrefix(canonRoot) { return p }
                        if p.hasPrefix(rawRoot) {
                            return canonRoot + p.dropFirst(rawRoot.count)
                        }
                        return url.standardizedFileURL.resolvingSymlinksInPath().path
                    }
                    let oldSet = Set(oldItemsSnapshot.map(fastCanonical))
                    let newSet = Set(scanned.map(fastCanonical))
                    return .success((scanned, oldSet == newSet, rawRoot, canonRoot))
                } catch {
                    return .failure(error)
                }
            }.value
            guard !Task.isCancelled, let self, self.scanGeneration == token, self.folder == folder,
                  !self.busy, !self.exporting, !self.presentingFileAction else { return }
            guard case .success(let (scanned, unchanged, rawRoot, canonRoot)) = diffOutcome else { return }

            let canonical: (URL) -> String = { url in
                let p = url.standardizedFileURL.path
                if p.hasPrefix(canonRoot) { return p }
                if p.hasPrefix(rawRoot) {
                    return canonRoot + p.dropFirst(rawRoot.count)
                }
                return url.standardizedFileURL.resolvingSymlinksInPath().path
            }

            if unchanged {
                // Still check if a companion MOV arrived for the currently displayed still photo.
                if !self.isVideo, self.livePhotoVideoURL == nil, let current = self.displayedURL {
                    let live = await Task.detached(priority: .utility) {
                        LivePhotoDetector.companionVideo(for: current)
                    }.value
                    guard !Task.isCancelled, self.scanGeneration == token, self.displayedURL == current, let live else { return }
                    self.livePhotoVideoURL = live
                    self.mediaKind = .livePhoto
                    self.probeLiveMetadata(live)
                }
                return
            }

            let updated: [URL]
            if order == .random {
                let byPath = Dictionary(scanned.map { (canonical($0), $0) }, uniquingKeysWith: { first, _ in first })
                let kept = self.items.compactMap { byPath[canonical($0)] }
                let keptSet = Set(kept.map(canonical))
                let added = scanned.filter { !keptSet.contains(canonical($0)) }
                updated = kept + added
            } else {
                updated = await Task.detached(priority: .utility) { order.sorted(scanned, descending: descending) }.value
            }
            guard !Task.isCancelled, self.scanGeneration == token, self.folder == folder,
                  !self.busy, !self.exporting, !self.presentingFileAction else { return }

            let current = self.displayedURL ?? self.requestedURL
            let currentPath = current.map(canonical)
            self.items = updated

            if let currentPath, let newPos = updated.firstIndex(where: { canonical($0) == currentPath }) {
                self.index = newPos
                if self.displayedURL != nil {
                    self.displayedIndex = newPos
                }
                if !self.isVideo, self.livePhotoVideoURL == nil {
                    let target = updated[newPos]
                    let live = await Task.detached(priority: .utility) {
                        LivePhotoDetector.companionVideo(for: target)
                    }.value
                    if !Task.isCancelled, self.scanGeneration == token, self.displayedURL == target, let live {
                        self.livePhotoVideoURL = live
                        self.mediaKind = .livePhoto
                        self.probeLiveMetadata(live)
                    }
                }
                if !self.loadingImage { self.preloadNeighbors() }
            } else if updated.isEmpty {
                self.cancelImageLoading()
                self.index = 0
                self.clearDisplayedFile()
            } else {
                self.index = min(max(0, self.index), updated.count - 1)
                self.loadCurrent(resetEdits: true)
            }
        }
    }

    private func probeLiveMetadata(_ url: URL) {
        liveMetadataTask?.cancel()
        liveMetadataTask = Task { [weak self] in
            let meta = await VideoPlaybackController.probeMetadata(url: url)
            guard !Task.isCancelled, let self else { return }
            self.applyVideoMetadata(meta, for: url)
        }
    }

    func toggleGallery() {
        showGallery.toggle()
        ViewerSettings.shared.showThumbnails = showGallery
        restoreCanvasFocus()
    }

    func setRecursive(_ value: Bool) {
        guard recursive != value else { return }
        recursive = value
        rescan()
    }

    func focusCanvas() {
        guard let window, let canvas,
              (!showSettings || window.isKeyWindow), !showExport, !showBatch, !showHelp,
              accessRequest == nil,
              !(window.firstResponder is NSTextView) else { return }
        if window.firstResponder === canvas.textOverlay && !selectedTextIDs.isEmpty { return }
        if window.firstResponder !== canvas {
            window.makeFirstResponder(canvas)
        }
    }

    private func restoreCanvasFocus() {
        focusCanvas()
        DispatchQueue.main.async { [weak self] in
            self?.focusCanvas()
        }
    }

    private func handleScanFailure(_ problem: Error, folderURL: URL, selected: URL?, afterConfirmation: Bool) {
        FolderAccessStore.shared.reportFailure(for: folderURL, error: problem)
        if FolderAccessStore.isPermissionError(problem) {
            stopSlideshow()
            accessRequest = FolderAccessRequest(folder: folderURL, image: selected, retry: .scan, afterConfirmation: afterConfirmation)
            if let selected {
                folder = nil; items = [selected]; index = 0
                loadCurrent(resetEdits: true)
            }
        } else { error = "无法读取文件夹：\(problem.localizedDescription)\n\n\(folderURL.path)" }
        busy = false
    }

    func openPanel(folderOnly: Bool = false) {
        let panel = NSOpenPanel()
        panel.title = folderOnly ? "打开图片文件夹" : "打开图片或文件夹"
        panel.canChooseDirectories = true; panel.canChooseFiles = !folderOnly; panel.allowsMultipleSelection = !folderOnly
        if panel.runModal() == .OK { open(panel.urls, rememberChosenDirectory: true) }
        else { restoreCanvasFocus() }
    }

    func open(_ urls: [URL], pinWhenReady: Bool = false, rememberChosenDirectory: Bool = false) {
        guard let first = urls.first else { return }
        clearAccessRequest()
        incomingAccess = IncomingFileAccess(urls)
        error = nil
        pendingPin = pinWhenReady ? first : nil
        scanGeneration = UUID(); cancelImageLoading(); busy = false
        stopSlideshow()
        guard urls.allSatisfy(\.isFileURL) else { error = "来源应用没有提供本地文件路径。请先将图片存储到文件夹，再用 WhiteSee 打开。"; return }
        for url in urls { FolderAccessStore.shared.activateRememberedAccess(to: url) }
        if urls.count == 1 {
            var isDirectory: ObjCBool = false
            if first.hasDirectoryPath || (FileManager.default.fileExists(atPath: first.path, isDirectory: &isDirectory) && isDirectory.boolValue) {
                if rememberChosenDirectory { try? FolderAccessStore.shared.rememberSelectedFolder(first) }
                recursive = true
                scan(first, selected: nil, notifyIndexedCount: true)
            }
            else {
                if pinWhenReady { stopWatchingFolder(); folder = nil; items = [first]; index = 0; loadCurrent(resetEdits: true) }
                else { scan(first.deletingLastPathComponent(), selected: first, includeSelected: true) }
            }
        } else {
            var seen = Set<String>()
            let supported = urls.filter { ImageEngine.isSupported($0) && seen.insert($0.standardizedFileURL.resolvingSymlinksInPath().path).inserted }
            guard !supported.isEmpty else { error = "所选文件中没有可读取的图片或视频。"; return }
            stopWatchingFolder(); folder = nil; items = sortOrder.sorted(supported, descending: descending); index = 0; loadCurrent(resetEdits: true)
        }
    }

    func scan(_ folderURL: URL, selected: URL?, includeSelected: Bool = false, afterConfirmation: Bool = false, notifyIndexedCount: Bool = false) {
        clearAccessRequest()
        scanTask?.cancel(); scanTask = nil
        cancelImageLoading()
        stopWatchingFolder()
        let token = UUID(); scanGeneration = token
        let recursive = self.recursive, filter = extensionFilter, order = sortOrder, descending = self.descending
        FolderAccessStore.shared.activateRememberedAccess(to: folderURL)
        busy = true; busyText = "正在读取文件夹…"
        if selected == nil && recursive {
            scanTask = Task { [weak self] in
                let firstOutcome = await Task.detached(priority: .userInitiated) {
                    Result { try ImageEngine.firstReadableMedia(in: folderURL, recursive: true, filter: filter) }
                }.value
                guard !Task.isCancelled, let self, token == self.scanGeneration else { return }
                guard case .success(let maybeFirst) = firstOutcome else {
                    if case .failure(let problem) = firstOutcome {
                        self.handleScanFailure(problem, folderURL: folderURL, selected: nil, afterConfirmation: afterConfirmation)
                    }
                    return
                }
                guard let first = maybeFirst else {
                    self.image = nil; self.cgImage = nil; self.memoryImage = nil; self.displayedURL = nil; self.displayedIndex = nil; self.details = ImageDetails(); self.mediaKind = .none; self.title = folderURL.lastPathComponent; self.imageID = UUID()
                    self.folder = folderURL; self.items = []; self.index = 0
                    self.startWatchingFolder(folderURL)
                    self.busy = false; self.notify("文件夹及子文件夹里没有符合筛选条件的图片或视频")
                    ViewerSettings.shared.rememberBrowsingFolder(folderURL)
                    return
                }
                self.folder = folderURL; self.items = [first]; self.index = 0; self.busy = false
                self.requestImage(first, page: 0, edits: [], resetView: true, afterConfirmation: afterConfirmation)
                ViewerSettings.shared.rememberBrowsingFolder(folderURL)
                self.restoreCanvasFocus()

                let fullOutcome = await Task.detached(priority: .utility) {
                    Result { order.sorted(try ImageEngine.readableFiles(in: folderURL, recursive: true, filter: filter), descending: descending) }
                }.value
                guard !Task.isCancelled, token == self.scanGeneration, self.folder == folderURL else { return }
                guard case .success(var files) = fullOutcome else {
                    self.startWatchingFolder(folderURL)
                    return
                }
                let active = self.currentURL ?? self.requestedURL ?? first
                let activeCanon = active.standardizedFileURL.resolvingSymlinksInPath()
                if !files.contains(active) {
                    if let matchIdx = files.firstIndex(where: {
                        $0.lastPathComponent == active.lastPathComponent && $0.standardizedFileURL.resolvingSymlinksInPath() == activeCanon
                    }) {
                        files[matchIdx] = active
                    } else if FileManager.default.fileExists(atPath: active.path), filter.isEmpty, ImageEngine.isSupported(active) {
                        files.append(active)
                        files = order.sorted(files, descending: descending)
                    }
                }
                self.items = files
                if let idx = files.firstIndex(of: active) { self.index = idx }
                else if files.isEmpty { self.index = 0 }
                if let shown = self.displayedURL { self.displayedIndex = files.firstIndex(of: shown) }
                self.startWatchingFolder(folderURL)
                self.updateWindowTitle()
                self.preloadNeighbors()
                if notifyIndexedCount && files.count > 1 {
                    self.notify("已索引共 \(files.count) 个媒体文件（含子文件夹）")
                }
            }
            return
        }

        scanTask = Task { [weak self] in
            let outcome = await Task.detached(priority: .userInitiated) { Result { order.sorted(try ImageEngine.readableFiles(in: folderURL, recursive: recursive, filter: filter), descending: descending) } }.value
            guard !Task.isCancelled, let self, token == self.scanGeneration else { return }
            guard case .success(var files) = outcome else {
                if case .failure(let problem) = outcome {
                    self.handleScanFailure(problem, folderURL: folderURL, selected: selected, afterConfirmation: afterConfirmation)
                }
                return
            }
            if let selected, !files.contains(selected), includeSelected || (filter.isEmpty && ImageEngine.isSupported(selected)) {
                // Enumeration can return /private/var for a /var URL supplied by the source app.
                let target = selected.resolvingSymlinksInPath().standardizedFileURL
                if let match = files.firstIndex(where: {
                    $0.lastPathComponent == selected.lastPathComponent && $0.resolvingSymlinksInPath().standardizedFileURL == target
                }) { files[match] = selected }
                else { files.append(selected); files = order.sorted(files, descending: descending) }
            }
            self.folder = folderURL; self.items = files; self.index = selected.flatMap { files.firstIndex(of: $0) } ?? 0
            self.startWatchingFolder(folderURL)
            if files.isEmpty {
                self.image = nil; self.cgImage = nil; self.memoryImage = nil; self.displayedURL = nil; self.displayedIndex = nil; self.details = ImageDetails(); self.mediaKind = .none; self.title = folderURL.lastPathComponent; self.imageID = UUID()
                self.busy = false; self.notify("文件夹里没有符合筛选条件的图片或视频")
            } else {
                self.busy = false
                if let url = self.requestedURL {
                    self.requestImage(url, page: 0, edits: [], resetView: true, afterConfirmation: afterConfirmation)
                    self.restoreCanvasFocus()
                }
            }
            ViewerSettings.shared.rememberBrowsingFolder(folderURL)
        }
    }

    func clearAccessRequest() { accessRequest = nil }

    func authorize(_ request: FolderAccessRequest) {
        guard accessRequest?.id == request.id, let window else { return }
        let panel = NSOpenPanel()
        panel.title = "授权图片所在文件夹"
        panel.message = "请选择此文件夹：\n\(request.folder.path)"
        panel.prompt = "允许访问"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = request.folder
        panel.showsHiddenFiles = request.folder.pathComponents.contains { $0.hasPrefix(".") }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let chosen = panel.url else { return }
            self?.completeAuthorization(request, chosen: chosen)
        }
    }

    func completeAuthorization(_ request: FolderAccessRequest, chosen: URL) {
        guard accessRequest?.id == request.id else { return }
        do {
            let expected = request.folder.standardizedFileURL.resolvingSymlinksInPath().path
            guard chosen.standardizedFileURL.resolvingSymlinksInPath().path == expected else {
                error = "所选位置与图片所在文件夹不同。请选择：\n\(request.folder.path)"
                return
            }
            try FolderAccessStore.shared.rememberSelectedFolder(chosen)
            clearAccessRequest()
            switch request.retry {
            case .scan: scan(chosen, selected: request.image, includeSelected: true, afterConfirmation: true)
            case .image:
                guard let url = requestedURL, url == request.image else { return }
                requestImage(url, page: 0, edits: [], resetView: true, afterConfirmation: true)
            }
        } catch { self.error = "无法保存这个文件夹的访问授权。\n\(chosen.path)\n\(error.localizedDescription)" }
    }

    func rescan() { if let folder { scan(folder, selected: currentURL) } }
    func resort() {
        cancelImageLoading()
        let existing = items, selected = currentURL, order = sortOrder, descending = self.descending
        let token = UUID(); scanGeneration = token; busy = true; busyText = "正在排序…"
        Task {
            let sorted = await Task.detached { order.sorted(existing, descending: descending) }.value
            guard token == scanGeneration else { return }
            items = sorted; index = selected.flatMap { sorted.firstIndex(of: $0) } ?? 0
            displayedIndex = displayedURL.flatMap { sorted.firstIndex(of: $0) }; busy = false
            if !hasImage && !sorted.isEmpty { loadCurrent(resetEdits: true) }
        }
    }

    func select(_ i: Int) { guard items.indices.contains(i) else { return }; navigationDirection = i >= index ? 1 : -1; index = i; loadCurrent(resetEdits: true); restoreCanvasFocus() }

    func loadCurrent(resetEdits: Bool = false) {
        guard let url = requestedURL else { return }
        requestImage(url, page: resetEdits ? 0 : page, edits: resetEdits ? [] : edits, resetView: resetEdits)
    }

    private func requestImage(_ url: URL, page targetPage: Int, edits targetEdits: [ImageEdit], resetView: Bool, afterConfirmation: Bool = false) {
        liveMetadataTask?.cancel(); liveMetadataTask = nil
        mediaPlayer.stop(); isVideo = false; livePhotoVideoURL = nil; livePlaybackActive = false
        if accessRequest?.image != url { clearAccessRequest() }
        if pendingPin != url { pendingPin = nil }
        cancelCrop()
        let folderPromptWasShown = accessRequest != nil
        imageTask?.cancel(); indicatorTask?.cancel()
        if !prefetchedURLs.contains(url) {
            prefetchTask?.cancel(); prefetchTask = nil; prefetchedURLs.removeAll()
        }
        let token = UUID(); generation = token
        requestedPage = targetPage; loadingImage = true; showImageLoadingIndicator = false
        cancelTextRecognition()
        let loader = imageLoader
        indicatorTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 300_000_000) } catch { return }
            guard let self, token == self.generation, self.loadingImage else { return }
            self.showImageLoadingIndicator = true
        }
        imageTask = Task { [weak self] in
            do {
                let base = try await loader.load(url, page: targetPage)
                try Task.checkCancellation()
                let result: RenderedImage
                if targetEdits.isEmpty { result = base }
                else {
                    result = try await Task.detached(priority: .userInitiated) {
                        let cg = try ImageEngine.apply(targetEdits, to: base.cgImage)
                        return RenderedImage(cgImage: cg, displayImage: NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)), details: base.details)
                    }.value
                }
                try Task.checkCancellation()
                let vid = ImageEngine.isVideo(url)
                let live: URL? = vid ? nil : await Task.detached(priority: .utility) {
                    LivePhotoDetector.companionVideo(for: url)
                }.value
                try Task.checkCancellation()
                guard let self, token == self.generation else { return }
                // Commit image identity, metadata and view reset together; keep the old canvas stable until now.
                self.image = result.displayImage; self.cgImage = result.cgImage; self.details = result.details; self.memoryImage = nil
                self.displayedURL = url; self.displayedIndex = self.items.firstIndex(of: url); self.page = targetPage; self.edits = targetEdits
                self.title = url.lastPathComponent; self.cancelTextRecognition()
                self.isVideo = vid; self.livePhotoVideoURL = live; self.livePlaybackActive = false
                self.mediaKind = self.resolveMediaKind(details: result.details, isVideo: vid, liveURL: live, hasContent: true)
                if vid {
                    if self.inspector == .text { self.inspector = nil }
                    self.mediaPlayer.load(url: url, autoplay: true)
                } else if let live {
                    self.probeLiveMetadata(live)
                }
                if resetView { self.zoom = nil; self.cropping = false; self.cropRect = nil }
                self.imageID = UUID(); self.finishImageLoading()
                self.updateWindowTitle(); self.window?.representedURL = url
                if resetView { self.applyDefaultViewMode() }
                if self.pendingPin == url {
                    self.pendingPin = nil
                    if !vid { self.pin(); self.window?.close(); return }
                }
                if !vid { self.prepareImageText() }
                self.preloadNeighbors()
                self.restoreCanvasFocus()
            } catch {
                guard let self, token == self.generation, !Task.isCancelled else { return }
                self.finishImageLoading()
                if error is CancellationError { return }
                self.image = nil; self.cgImage = nil; self.memoryImage = nil; self.mediaKind = .none
                self.displayedURL = url; self.displayedIndex = self.items.firstIndex(of: url); self.page = targetPage; self.edits = []
                self.cancelTextRecognition(); self.title = url.lastPathComponent; self.details = ImageDetails(); self.imageID = UUID()
                self.updateWindowTitle(); self.window?.representedURL = url
                if FolderAccessStore.isPermissionError(error) {
                    self.stopSlideshow()
                    let folder = url.deletingLastPathComponent()
                    FolderAccessStore.shared.reportFailure(for: folder, error: error)
                    if self.accessRequest == nil && !folderPromptWasShown {
                        self.accessRequest = FolderAccessRequest(folder: folder, image: url, retry: .image, afterConfirmation: afterConfirmation)
                    }
                } else { self.error = error.localizedDescription }
            }
        }
    }

    private func finishImageLoading() {
        indicatorTask?.cancel(); indicatorTask = nil
        loadingImage = false; showImageLoadingIndicator = false
    }

    func cancelImageLoading() {
        cancelCrop()
        cancelTextRecognition()
        generation = UUID(); imageTask?.cancel(); imageTask = nil
        prefetchTask?.cancel(); prefetchTask = nil; prefetchedURLs.removeAll()
        finishImageLoading()
    }

    private func preloadNeighbors() {
        prefetchTask?.cancel()
        let candidates = [index + navigationDirection, index - navigationDirection]
        var neighbors: [URL] = []
        for candidate in candidates {
            let position = ViewerSettings.shared.loop && !items.isEmpty ? (candidate % items.count + items.count) % items.count : candidate
            if items.indices.contains(position), position != index, !neighbors.contains(items[position]) { neighbors.append(items[position]) }
        }
        let loader = imageLoader
        prefetchedURLs = Set(neighbors)
        prefetchTask = Task {
            for url in neighbors {
                guard !Task.isCancelled else { return }
                _ = try? await loader.load(url, priority: .prefetch)
            }
        }
    }

    func loadMemory(_ cg: CGImage, name: String) {
        stopWatchingFolder()
        liveMetadataTask?.cancel(); liveMetadataTask = nil
        mediaPlayer.stop(); isVideo = false; livePhotoVideoURL = nil; livePlaybackActive = false; mediaKind = .image
        clearAccessRequest(); incomingAccess = nil; pendingPin = nil
        cancelImageLoading(); displayedURL = nil; displayedIndex = nil; requestedPage = 0
        generation = UUID(); scanGeneration = UUID(); ocrGeneration = UUID(); stopSlideshow()
        items = []; index = 0; folder = nil; edits = []; page = 0; details = ImageDetails(); memoryImage = cg
        cgImage = cg; image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)); title = name; imageID = UUID(); zoom = nil
        cancelTextRecognition(); busy = false; window?.representedURL = nil; updateWindowTitle()
        prepareImageText()
        restoreCanvasFocus()
    }

    func stepPage(_ delta: Int) {
        guard details.pages > 1, let url = requestedURL ?? displayedURL else { return }
        let target = page + delta
        guard (0..<details.pages).contains(target) else { return }
        requestImage(url, page: target, edits: [], resetView: true)
    }

    func navigate(_ delta: Int) {
        guard !items.isEmpty else { return }
        let startingPage = loadingImage ? requestedPage : page
        if requestedURL == currentURL, details.pages > 1, (0..<details.pages).contains(startingPage + delta), let url = requestedURL {
            requestImage(url, page: startingPage + delta, edits: [], resetView: true); return
        }
        let target = index + delta
        if items.indices.contains(target) { select(target) }
        else if ViewerSettings.shared.loop { select((target % items.count + items.count) % items.count) }
        else if playing { stopSlideshow() }
    }

    func perform(_ action: ViewerAction) {
        switch action {
        case .next: navigate(1)
        case .previous: navigate(-1)
        case .zoomIn: if mediaKind != .video { stepZoom(by: 1.25) }
        case .zoomOut: if mediaKind != .video { stepZoom(by: 1 / 1.25) }
        case .fit: if mediaKind != .video { fitMode = "fit"; zoom = nil }
        case .actual: if mediaKind != .video { setZoom(1) }
        case .fullscreen: window?.toggleFullScreen(nil)
        case .immersive:
            if autoHidingBars { barsPinned.toggle() } else { immersive.toggle() }
        case .gallery: toggleGallery()
        case .info: inspector = inspector == .info ? nil : .info
        case .ocr:
            guard mediaKind.supportsOCR else { notify("视频不支持原图选字，可先截帧后识别"); return }
            exitLivePlaybackIfNeeded()
            toggleTextSelection()
        case .pin:
            if mediaKind == .video { captureVideoFrame(.pin) } else { pin() }
        case .crop:
            guard mediaKind.supportsImageEditing else { notify("视频不支持图片裁剪"); return }
            exitLivePlaybackIfNeeded()
            cropping ? cancelCrop() : beginCrop()
        case .rotate:
            guard mediaKind.supportsImageEditing else { notify("视频不支持图片旋转"); return }
            exitLivePlaybackIfNeeded()
            addEdit(.rotate)
        case .flip:
            guard mediaKind.supportsImageEditing else { notify("视频不支持图片翻转"); return }
            exitLivePlaybackIfNeeded()
            addEdit(.flipHorizontal)
        case .slideshow: playing ? stopSlideshow() : startSlideshow()
        case .compare:
            if comparing { exitCompare() } else { enterCompare() }
        }
    }

    func enterCompare(with secondary: URL? = nil) {
        let primary = currentURL ?? requestedURL
        guard primary != nil || secondary != nil else { notify("请先打开图片或视频"); return }
        stopSlideshow()
        if cropping { cancelCrop() }
        exitLivePlaybackIfNeeded()
        mediaPlayer.pause()
        let chosenSecondary: URL? = {
            if let secondary, secondary != primary { return secondary }
            if let primary, let idx = items.firstIndex(of: primary), items.count > 1 {
                return items[(idx + 1) % items.count]
            }
            return items.first(where: { $0 != primary }) ?? primary
        }()
        comparing = true
        compareModel.enter(primaryURL: primary, secondaryURL: chosenSecondary, window: window)
    }

    func exitCompare(animated: Bool = true) {
        guard comparing else { return }
        compareModel.exit(window: window, animated: animated)
        comparing = false
        restoreCanvasFocus()
    }

    private func exitLivePlaybackIfNeeded() {
        if livePlaybackActive {
            livePlaybackActive = false
            mediaPlayer.stop()
        }
    }

    private func stepZoom(by factor: CGFloat) {
        guard factor.isFinite, factor > 0 else { return }
        if let canvas, canvas.currentPixelZoom != nil {
            canvas.zoom(by: factor, at: CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY))
        } else { zoom = min(40, max(0.01, effectiveZoom * factor)) }
    }
    func setZoom(_ value: CGFloat) {
        guard value.isFinite, value > 0 else { return }
        if let canvas, let current = canvas.currentPixelZoom, current.isFinite, current > 0 {
            canvas.zoom(by: value / current, at: CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY))
            if zoom == nil { zoom = min(40, max(0.01, value)) }
        } else { zoom = min(40, max(0.01, value)) }
    }
    func applyDefaultViewMode() {
        guard let image, image.size.width.isFinite, image.size.height.isFinite, image.size.width > 0, image.size.height > 0,
              let window, let screen = window.screen ?? NSScreen.main else { return }
        let mode = WindowMode(rawValue: ViewerSettings.shared.windowMode) ?? .fixedStretch
        let changed = lastWindowMode != mode
        lastWindowMode = mode
        if [.fixedFit, .fixedStretch, .fixedActual, .fixedCover].contains(mode) {
            if changed, window.minSize.width < 800 { immersive = false; showGallery = true }
            window.minSize = NSSize(width: 800, height: 530)
            if window.frame.width < 800 || window.frame.height < 530 { window.setContentSize(NSSize(width: max(800, window.frame.width), height: max(530, window.frame.height))) }
            if changed, window.styleMask.contains(.fullScreen) { immersive = false; window.toggleFullScreen(nil) }
        }
        let retina = max(1, window.backingScaleFactor)
        switch mode {
        case .fixedFit: fitMode = "small"; zoom = nil
        case .fixedStretch: fitMode = "fit"; zoom = nil
        case .fixedActual: zoom = 1
        case .fixedCover: fitMode = "fill"; zoom = nil
        case .fullCover, .fullFit:
            fitMode = mode == .fullCover ? "fill" : "fit"; zoom = nil; immersive = true
            if !window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
            NSCursor.setHiddenUntilMouseMoves(true)
        case .windowFit, .windowStretch, .windowActual, .fixedArea:
            immersive = true; showGallery = false; window.minSize = NSSize(width: 220, height: 180)
            let available = screen.visibleFrame.insetBy(dx: 45, dy: 45)
            let limit = mode == .fixedArea ? CGSize(width: min(900, available.width), height: min(650, available.height)) : available.size
            var scale = min(max(1, limit.width) / image.size.width, max(1, limit.height) / image.size.height)
            if mode == .windowFit || mode == .windowActual { scale = min(scale, 1 / retina) }
            guard scale.isFinite, scale > 0 else { return }
            let size = NSSize(width: max(220, image.size.width * scale + 36), height: max(180, image.size.height * scale + 36))
            window.setContentSize(size); window.center(); fitMode = "fit"; zoom = mode == .windowActual ? 1 : nil
        }
    }
    func addEdit(_ edit: ImageEdit) {
        guard mediaKind.supportsImageEditing, cgImage != nil, !loadingImage else { return }
        exitLivePlaybackIfNeeded()
        edits.append(edit); cancelCrop(); cancelTextRecognition()
        rerender()
    }
    func rerender() {
        cancelTextRecognition()
        if currentURL != nil { loadCurrent() }
        else if let original = memoryImage {
            do { let cg = try ImageEngine.apply(edits, to: original); cgImage = cg; image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)); imageID = UUID(); prepareImageText() }
            catch { self.error = error.localizedDescription }
        }
    }
    func undo() { guard mediaKind.supportsImageEditing, !edits.isEmpty, !loadingImage else { return }; cancelCrop(); edits.removeLast(); rerender() }
    func resetEdits() { guard mediaKind.supportsImageEditing, !loadingImage else { return }; cancelCrop(); edits = []; rerender() }

    var cropPixels: CGRect { CropGeometry.pixels(cropRect ?? CropGeometry.unit, size: cropPixelSize) }
    var cropRatio: CGFloat? {
        let value: CGFloat
        switch cropAspect {
        case .free: return nil
        case .original: value = max(1, cropPixelSize.width) / max(1, cropPixelSize.height)
        case .square: value = 1
        case .fourThree: value = 4.0 / 3
        case .threeTwo: value = 3.0 / 2
        case .wide: value = 16.0 / 9
        case .portrait: value = 9.0 / 16
        case .custom: value = max(0.001, cropCustomRatio.width) / max(0.001, cropCustomRatio.height)
        }
        guard value.isFinite, value > 0 else { return nil }
        return cropAspectFlipped ? 1 / value : value
    }
    func beginCrop() {
        guard mediaKind.supportsImageEditing, let cg = cgImage, !loadingImage, !busy, !exporting else { return }
        exitLivePlaybackIfNeeded()
        cancelCrop(); stopSlideshow()
        cropping = true; cropRect = CropGeometry.unit; cropPixelSize = CGSize(width: cg.width, height: cg.height)
        cropAspect = .free; cropAspectFlipped = false; cropCustomRatio = CGSize(width: 1, height: 1); cropPadding = 0; cropNotice = nil
        fitMode = "fit"; zoom = nil; canvas?.centerForCrop()
        guard let url = currentURL else { cropSource = cg; return }
        cropPreparing = true
        let token = UUID(); cropToken = token
        let edits = self.edits, page = self.page
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let base = try ImageEngine.baseImage(url, page: page)
            try Task.checkCancellation()
            let result = try ImageEngine.apply(edits, to: base)
            try Task.checkCancellation()
            return result
        }
        cropPreparation = worker
        Task { [weak self] in
            do {
                let source = try await worker.value
                guard let self, self.cropping, self.cropToken == token else { return }
                self.cropSource = source; self.cropPixelSize = CGSize(width: source.width, height: source.height)
                self.cropPreparing = false; self.cropPreparation = nil
            } catch {
                guard let self, self.cropToken == token else { return }
                self.cancelCrop()
                if !(error is CancellationError) { self.error = "无法准备原尺寸裁剪：\(error.localizedDescription)" }
            }
        }
    }
    func cancelCrop() {
        cropToken = UUID(); cropPreparation?.cancel(); cropScan?.cancel()
        cropPreparation = nil; cropScan = nil; cropSource = nil
        if cropping || cropPreparing || cropAnalyzing || cropRect != nil {
            cropping = false; cropRect = nil; cropPreparing = false; cropAnalyzing = false; cropNotice = nil
        }
    }
    func setCropSelection(_ normalized: CGRect) {
        guard cropping, !cropPreparing, !cropAnalyzing else { return }
        let pixels = CropGeometry.pixels(normalized, size: cropPixelSize)
        guard !pixels.isEmpty else { return }
        cropRect = CropGeometry.normalized(pixels, size: cropPixelSize); cropNotice = nil
    }
    func setCropAspect(_ aspect: CropAspect) {
        guard cropping, !cropPreparing, !cropAnalyzing else { return }
        cropAspect = aspect; cropAspectFlipped = false
        fitCropAspect()
    }
    private func fitCropAspect() {
        setCropSelection(CropGeometry.normalized(CropGeometry.fit(cropPixels, ratio: cropRatio, size: cropPixelSize), size: cropPixelSize))
    }
    func flipCropAspect() {
        guard cropRatio != nil, !cropPreparing, !cropAnalyzing else { return }
        cropAspectFlipped.toggle()
        let rect = cropPixels
        let swapped = CropGeometry.positioned(width: min(rect.height, cropPixelSize.width), height: min(rect.width, cropPixelSize.height), center: CGPoint(x: rect.midX, y: rect.midY), size: cropPixelSize)
        setCropSelection(CropGeometry.normalized(CropGeometry.fit(swapped, ratio: cropRatio, size: cropPixelSize), size: cropPixelSize))
    }
    @discardableResult func setCustomCropRatio(width: String, height: String) -> Bool {
        guard cropping, !cropPreparing, !cropAnalyzing else { return false }
        guard let w = Double(width), let h = Double(height), w.isFinite, h.isFinite, w > 0, h > 0, w <= 10000, h <= 10000, (w / h).isFinite, (h / w).isFinite else { cropNotice = "比例需为大于 0、且不超过 10000 的有效数字。"; return false }
        cropCustomRatio = CGSize(width: w, height: h); setCropAspect(.custom)
        return true
    }
    @discardableResult func setCropDimensions(width: String, height: String, drivingWidth: Bool) -> Bool {
        guard cropping, !cropPreparing, !cropAnalyzing else { return false }
        guard let w = Int(width), let h = Int(height), w > 0, h > 0 else { cropNotice = "裁剪宽高需为大于 0 的整数像素。"; return false }
        var size = CGSize(width: w, height: h)
        if let ratio = cropRatio {
            if drivingWidth { size.height = max(1, (size.width / ratio).rounded()) }
            else { size.width = max(1, (size.height * ratio).rounded()) }
        }
        guard size.width <= cropPixelSize.width, size.height <= cropPixelSize.height else { cropNotice = "裁剪区域不能超过图片尺寸 \(Int(cropPixelSize.width)) × \(Int(cropPixelSize.height)) px。"; return false }
        let rect = cropPixels
        setCropSelection(CropGeometry.normalized(CropGeometry.positioned(width: size.width, height: size.height, center: CGPoint(x: rect.midX, y: rect.midY), size: cropPixelSize), size: cropPixelSize))
        return true
    }
    func resetCropSelection() { setCropSelection(CropGeometry.unit); fitCropAspect() }
    func nudgeCrop(x: CGFloat, y: CGFloat) {
        setCropSelection(CropGeometry.normalized(CropGeometry.moved(cropPixels, delta: CGPoint(x: x, y: y), size: cropPixelSize), size: cropPixelSize))
    }
    func trimTransparent(padding: String) {
        guard cropping, !cropPreparing, !cropAnalyzing, let source = cropSource else { return }
        guard let padding = Int(padding), padding >= 0, padding <= 100000 else { cropNotice = "留边需为 0–100000 的整数像素。"; return }
        cropPadding = padding
        cropAnalyzing = true; cropNotice = nil
        let token = cropToken
        let worker = Task.detached(priority: .userInitiated) { try CropGeometry.alphaBounds(source, isCancelled: { Task.isCancelled }) }
        cropScan = worker
        Task { [weak self] in
            do {
                let bounds = try await worker.value
                guard let self, self.cropping, self.cropToken == token else { return }
                self.cropAnalyzing = false; self.cropScan = nil
                guard let bounds else { self.cropNotice = "这张图片完全透明，选区保持不变。"; return }
                let full = CGRect(origin: .zero, size: self.cropPixelSize)
                guard bounds != full else { self.cropNotice = "没有可去除的外围透明空白，选区保持不变。"; return }
                let expanded = bounds.insetBy(dx: -CGFloat(padding), dy: -CGFloat(padding)).intersection(full)
                self.cropAspect = .free; self.cropAspectFlipped = false
                self.setCropSelection(CropGeometry.normalized(expanded, size: self.cropPixelSize))
                self.cropNotice = "已框选内容并切换为自由比例；保留半透明像素，留边限制在原图内。"
            } catch {
                guard let self, self.cropToken == token else { return }
                self.cropAnalyzing = false; self.cropScan = nil
                if !(error is CancellationError) { self.cropNotice = "透明边缘识别失败：\(error.localizedDescription)" }
            }
        }
    }
    func commitCrop() {
        guard cropping, !cropPreparing, !cropAnalyzing, let cropRect, !cropPixels.isEmpty else { return }
        if cropPixels == CGRect(origin: .zero, size: cropPixelSize) { cancelCrop(); return }
        addEdit(.crop(cropRect))
    }

    func beginTextSelection() {
        guard mediaKind.supportsOCR, hasImage, !loadingImage else { return }
        exitLivePlaybackIfNeeded()
        cancelCrop(); stopSlideshow(); textSelectionEnabled = true
        if ocrImageID != imageID && !recognizing { recognize() }
    }
    func showTextPanel() {
        guard mediaKind.supportsOCR else { return }
        beginTextSelection(); inspector = .text
    }
    func toggleTextSelection() {
        guard mediaKind.supportsOCR else { return }
        if textSelectionEnabled { textSelectionEnabled = false; cancelTextRecognition() }
        else { beginTextSelection() }
    }
    func prepareImageText() {
        guard mediaKind.supportsOCR, !isShowingVideoPlayer, textSelectionEnabled, canvas?.window != nil, !loadingImage, !cropping, !recognizing, ocrImageID != imageID else { return }
        recognize(automatically: true)
    }

    func cancelTextRecognition() {
        ocrGeneration = UUID(); ocrTask?.cancel(); ocrTask = nil
        ocrOperation?.cancel(); ocrOperation = nil
        recognizing = false; ocrImageID = nil; recognizedText = RecognizedText(); selectedTextIDs = []; ocrText = ""; ocrFailure = nil
    }

    func recognize(automatically: Bool = false) {
        guard mediaKind.supportsOCR, let cg = cgImage, !loadingImage else { return }
        cancelTextRecognition()
        let token = UUID(), identity = imageID; ocrGeneration = token; recognizing = true
        let operation = TextRecognitionOperation(); ocrOperation = operation
        ocrTask = Task { [weak self] in
            do {
                // Let fast repeated navigation settle before starting expensive recognition.
                try await Task.sleep(nanoseconds: 350_000_000)
                guard !Task.isCancelled, self?.ocrGeneration == token else { return }
                if automatically, self?.canvas?.window == nil { self?.cancelTextRecognition(); return }
                let result = try await Task.detached(priority: .utility) { try operation.run(cg) }.value
                guard let self, !Task.isCancelled, token == self.ocrGeneration, identity == self.imageID else { return }
                self.recognizedText = result; self.ocrText = result.transcript; self.ocrImageID = identity
                self.recognizing = false; self.ocrOperation = nil; self.ocrTask = nil
            } catch {
                guard let self, !Task.isCancelled, token == self.ocrGeneration else { return }
                self.recognizing = false; self.ocrOperation = nil; self.ocrTask = nil
                self.ocrImageID = identity
                if !(error is CancellationError) { self.ocrFailure = "文字识别未完成，可在全文面板重试。" }
            }
        }
    }

    func selectAllText() { if textSelectionEnabled && !cropping && !loadingImage && !recognizing { selectedTextIDs = recognizedText.allIDs } }
    @discardableResult func copySelectedText(to pasteboard: NSPasteboard = .general) -> Bool {
        guard !loadingImage, !recognizing, !selectedText.isEmpty else { return false }
        pasteboard.clearContents(); let copied = pasteboard.setString(selectedText, forType: .string)
        if copied { notify("已复制选中文字") }; return copied
    }
    @discardableResult func copyAllRecognizedText(to pasteboard: NSPasteboard = .general) -> Bool {
        guard !loadingImage, !recognizing, !ocrText.isEmpty else { return false }
        pasteboard.clearContents(); let copied = pasteboard.setString(ocrText, forType: .string)
        if copied { notify("已复制全部识别文字") }; return copied
    }

    func extractSubject() {
        guard !busy, mediaKind.supportsSubjectExtraction, let cg = cgImage, !loadingImage else {
            if mediaKind == .video { notify("视频不支持直接提取主体，请先截帧") }
            return
        }
        exitLivePlaybackIfNeeded()
        busy = true; busyText = "正在提取主体…"
        subjectTask?.cancel()
        subjectTask = Task { [weak self] in
            do {
                let result = try await Task.detached(priority: .userInitiated) { try ImageEngine.extractSubject(cg) }.value
                guard !Task.isCancelled, let self else { return }
                let ns = NSImage(cgImage: result, size: NSSize(width: result.width, height: result.height))
                NSPasteboard.general.clearContents(); NSPasteboard.general.writeObjects([ns])
                AppCoordinator.shared.newViewer(image: result, title: self.title, purpose: .subject, source: self)
                self.notify("主体已提取，也已复制到剪贴板")
            } catch {
                if !Task.isCancelled { self?.error = error.localizedDescription }
            }
            self?.busy = false
            self?.subjectTask = nil
        }
    }

    func copyText() { guard !ocrText.isEmpty, !loadingImage, !recognizing else { return }; NSPasteboard.general.clearContents(); NSPasteboard.general.setString(ocrText, forType: .string); notify("已复制文字") }
    func copyImage() { guard let image else { return }; NSPasteboard.general.clearContents(); NSPasteboard.general.writeObjects([image]); notify("已复制图片") }
    func paste() {
        let pb = NSPasteboard.general
        if let urls = pb.readObjects(forClasses: [NSURL.self]) as? [URL], !urls.isEmpty { open(urls); return }
        if let image = NSImage(pasteboard: pb), let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) { loadMemory(cg, name: "剪贴板图片"); return }
        if let text = pb.string(forType: .string), !text.isEmpty { AppCoordinator.shared.pinText(text); return }
        notify("剪贴板中没有图片、文件或文字")
    }

    func pin() { if let image { AppCoordinator.shared.pinImage(image, title: title) } }
    func reveal(_ target: URL? = nil) { if let url = target ?? currentURL { NSWorkspace.shared.activateFileViewerSelecting([url]) } }
    func viewFile(_ url: URL) { if let position = items.firstIndex(of: url) { stopSlideshow(); select(position) } }
    func copyFile(_ url: URL, pathOnly: Bool = false, pasteboard: NSPasteboard = .general) {
        guard items.contains(url) else { return }
        pasteboard.clearContents()
        let copied = pathOnly ? pasteboard.setString(url.path, forType: .string) : pasteboard.writeObjects([url as NSURL])
        if copied { notify(pathOnly ? "已复制文件路径" : "已复制文件，可粘贴到访达") }
        else { error = "无法复制文件，请重试。" }
    }
    func openInPreview(_ target: URL? = nil) {
        guard let url = target ?? currentURL else { return }
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Preview") else { error = "未找到系统预览。"; return }
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { [weak self] _, error in
            if let error { Task { @MainActor in self?.error = "无法用系统预览打开：\(error.localizedDescription)" } }
        }
    }
    func canManageFile(_ url: URL) -> Bool { !busy && !exporting && !presentingFileAction && items.contains(url) }

    func rename(_ target: URL? = nil) {
        guard let url = target ?? currentURL, canManageFile(url) else { return }
        stopSlideshow(); presentingFileAction = true
        defer { presentingFileAction = false }
        let alert = NSAlert(); alert.messageText = "重命名图片"; alert.informativeText = "\(url.lastPathComponent)\n\n修改名称会同步修改磁盘中的文件。格式转换请使用“导出”。"
        let input = NSTextField(string: url.lastPathComponent); input.frame = NSRect(x: 0, y: 0, width: 350, height: 24); alert.accessoryView = input
        alert.addButton(withTitle: "重命名"); alert.addButton(withTitle: "取消")
        alert.window.initialFirstResponder = input
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do { try renameFile(at: url, to: input.stringValue); notify("已重命名") }
        catch { self.error = error.localizedDescription }
    }

    @discardableResult func renameFile(at url: URL, to proposedName: String) throws -> URL {
        guard !busy, !exporting, let position = items.firstIndex(of: url) else { throw ViewerError.message("图片列表已变化，请重新选择文件。") }
        let name = proposedName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.contains("/"), !name.contains(":"), !name.contains("\0"), name != ".", name != ".." else { throw ViewerError.message("请输入有效的文件名。") }
        let destination = url.deletingLastPathComponent().appendingPathComponent(name)
        guard destination.pathExtension.lowercased() == url.pathExtension.lowercased() else { throw ViewerError.message("请保留原扩展名。更改图片格式可以使用“导出”。") }
        if destination == url { return url }
        try FileManager.default.moveItem(at: url, to: destination)
        stopSlideshow()
        let restartLoad = loadingImage && requestedURL == url, pendingPage = requestedPage
        if restartLoad { cancelImageLoading() }
        items[position] = destination
        ImageEngine.thumbnails.removeObject(forKey: url as NSURL)
        if displayedURL == url {
            displayedURL = destination; displayedIndex = position; title = name
            details.rows = details.rows.map { $0.0 == "文件" ? ($0.0, name) : $0 }
            details.sections = details.sections.map { section in
                DetailSection(title: section.title, rows: section.rows.map { $0.0 == "文件" ? ($0.0, name) : $0 })
            }
            updateWindowTitle(); window?.representedURL = destination
        }
        if restartLoad { requestImage(destination, page: pendingPage, edits: displayedURL == destination ? edits : [], resetView: displayedURL != destination) }
        else if !loadingImage { preloadNeighbors() }
        return destination
    }

    func trash(_ target: URL? = nil) {
        guard let url = target ?? currentURL, canManageFile(url), let window, window.attachedSheet == nil else { return }
        stopSlideshow(); presentingFileAction = true
        let panel = TrashConfirmationPanel(url: url)
        panel.appearance = window.contentView?.effectiveAppearance ?? window.effectiveAppearance
        trashConfirmation = panel
        window.beginSheet(panel) { [weak self, weak panel, weak window] response in
            panel?.orderOut(nil)
            guard let self, let panel, self.trashConfirmation === panel else { return }
            self.trashConfirmation = nil; self.presentingFileAction = false
            guard response == .alertFirstButtonReturn, let window, self.window === window else { return }
            do {
                try self.moveFileToTrash(at: url)
                self.notify("已移到废纸篓：\(url.lastPathComponent)")
            } catch { self.error = "无法移到废纸篓，文件未被删除。\n\n\(error.localizedDescription)" }
        }
    }

    func cancelTrashConfirmation() {
        guard let panel = trashConfirmation else { return }
        // Invalidate first so a delayed completion cannot delete after its viewer closes.
        trashConfirmation = nil; presentingFileAction = false
        if let parent = panel.sheetParent { parent.endSheet(panel, returnCode: .cancel) }
        panel.orderOut(nil)
    }

    // The UI confirms the captured file URL before calling this operation.
    @discardableResult func moveFileToTrash(at url: URL) throws -> URL? {
        guard !busy, !exporting, let position = items.firstIndex(of: url) else { throw ViewerError.message("图片列表已变化，请重新选择文件。") }
        var trashed: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &trashed)
        stopSlideshow()
        let selected = requestedURL, removesDisplayed = displayedURL == url, removesRequested = selected == url
        if removesRequested { cancelImageLoading() }
        else { prefetchTask?.cancel(); prefetchTask = nil }
        items.remove(at: position)
        ImageEngine.thumbnails.removeObject(forKey: url as NSURL)
        displayedIndex = displayedURL.flatMap { items.firstIndex(of: $0) }
        if items.isEmpty {
            cancelImageLoading(); index = 0; clearDisplayedFile()
        } else if removesDisplayed {
            clearDisplayedFile()
            index = selected.flatMap { items.firstIndex(of: $0) } ?? min(position, items.count - 1)
            if !loadingImage { loadCurrent(resetEdits: true) }
        } else {
            index = selected.flatMap { items.firstIndex(of: $0) } ?? displayedIndex ?? min(position, items.count - 1)
            if !loadingImage {
                if displayedURL == nil { loadCurrent(resetEdits: true) }
                else { preloadNeighbors() }
            }
        }
        return trashed as URL?
    }

    private func clearDisplayedFile() {
        liveMetadataTask?.cancel(); liveMetadataTask = nil
        mediaPlayer.stop(); isVideo = false; livePhotoVideoURL = nil; livePlaybackActive = false; mediaKind = .none
        cancelCrop()
        displayedURL = nil; displayedIndex = nil; image = nil; cgImage = nil; memoryImage = nil
        details = ImageDetails(); title = "WhiteSee"; edits = []; page = 0; zoom = nil; cropping = false; cropRect = nil
        cancelTextRecognition(); error = nil
        showExport = false; imageID = UUID(); window?.representedURL = nil; updateWindowTitle()
    }

    func export(kind: ExportKind, quality: Double, maxLength: Int) {
        guard let preview = cgImage, !loadingImage else { return }
        let panel = NSSavePanel(); panel.title = "导出图片副本"; panel.allowedContentTypes = [kind.type]
        let stem = currentURL?.deletingPathExtension().lastPathComponent ?? title
        panel.nameFieldStringValue = "\(stem)-导出.\(kind.ext)"
        guard panel.runModal() == .OK, let output = panel.url else { return }
        if output.standardizedFileURL == currentURL?.standardizedFileURL { error = "请选择新的文件名，保留原图。"; return }
        let url = currentURL, edits = self.edits, page = self.page, memory = memoryImage
        exporting = true
        Task { [weak self] in
            do {
                try await Task.detached(priority: .userInitiated) {
                    let base = try url.map { try ImageEngine.baseImage($0, page: page) } ?? memory ?? preview
                    let rendered = try ImageEngine.apply(edits, to: base)
                    try ImageEngine.export(rendered, to: output, kind: kind, quality: quality, maxLength: maxLength)
                }.value
                guard let self else { return }
                self.showExport = false; self.notify("已导出：\(output.lastPathComponent)")
            } catch { self?.error = error.localizedDescription }
            self?.exporting = false
        }
    }

    func batchExport(kind: ExportKind, quality: Double, maxLength: Int) {
        let urls = items.filter { !ImageEngine.isVideo($0) }
        guard !urls.isEmpty else { error = "当前列表中没有可批量转换的图片（视频请在播放栏单独转换）。"; return }
        let panel = NSOpenPanel(); panel.title = "选择批量导出的目标文件夹"; panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let output = panel.url else { return }
        exporting = true; batchProgress = "准备处理 \(urls.count) 张图片…"
        batchExportTask?.cancel()
        batchExportTask = Task { [weak self] in
            var failures: [String] = []
            for (i, url) in urls.enumerated() {
                if Task.isCancelled { break }
                guard let self else { return }
                self.batchProgress = "\(i + 1) / \(urls.count) · \(url.lastPathComponent)"
                do {
                    try await Task.detached(priority: .utility) {
                        try autoreleasepool {
                            let cg = try ImageEngine.baseImage(url)
                            let dest = ImageEngine.uniqueURL(in: output, stem: url.deletingPathExtension().lastPathComponent + "-WhiteSee", ext: kind.ext)
                            try ImageEngine.export(cg, to: dest, kind: kind, quality: quality, maxLength: maxLength)
                        }
                    }.value
                } catch {
                    if Task.isCancelled { break }
                    failures.append("\(url.lastPathComponent)：\(error.localizedDescription)")
                }
            }
            guard let self else { return }
            self.exporting = false; self.showBatch = false; self.batchProgress = ""; self.batchExportTask = nil
            if Task.isCancelled { return }
            if failures.isEmpty { self.notify("已导出 \(urls.count) 张图片") }
            else { self.error = "成功 \(urls.count - failures.count) 张，失败 \(failures.count) 张。\n\n" + failures.prefix(8).joined(separator: "\n") }
        }
    }

    func toggleLivePlayback() {
        guard let url = livePhotoVideoURL else { return }
        if !livePlaybackActive {
            livePlaybackActive = true
            mediaPlayer.load(url: url, autoplay: true)
        } else {
            livePlaybackActive = false
            mediaPlayer.stop()
        }
    }

    func activateLiveVideoPaused() {
        guard let url = livePhotoVideoURL, !livePlaybackActive else { return }
        livePlaybackActive = true
        mediaPlayer.load(url: url, autoplay: false)
    }

    func stepVideoFrames(_ count: Int) {
        if livePhotoVideoURL != nil && !livePlaybackActive { activateLiveVideoPaused() }
        mediaPlayer.stepFrames(count)
    }

    func stepVideoSeconds(_ delta: Double) {
        if livePhotoVideoURL != nil && !livePlaybackActive { activateLiveVideoPaused() }
        mediaPlayer.stepSeconds(delta)
    }

    func captureVideoFrame(_ action: FrameCaptureAction) {
        Task { [weak self] in
            guard let self else { return }
            do {
                let rawCG: CGImage
                if self.isShowingVideoPlayer {
                    rawCG = try await self.mediaPlayer.captureCurrentFrame()
                } else if let cg = self.cgImage {
                    rawCG = cg
                } else { return }
                let finalCG = try ImageEngine.apply(self.edits, to: rawCG)
                let nsImg = NSImage(cgImage: finalCG, size: NSSize(width: finalCG.width, height: finalCG.height))
                switch action {
                case .copy:
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.writeObjects([nsImg])
                    self.notify("已复制当前画面帧到剪贴板")
                case .pin:
                    AppCoordinator.shared.pinImage(nsImg, title: "\(self.title) · 截帧")
                    self.notify("已将当前画面帧贴图置顶")
                case .save:
                    let folder = self.currentURL?.deletingLastPathComponent()
                        ?? FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
                        ?? FileManager.default.homeDirectoryForCurrentUser
                    let stem = self.currentURL?.deletingPathExtension().lastPathComponent ?? self.title
                    let dest = ImageEngine.uniqueURL(in: folder, stem: "\(stem)-帧\(self.mediaPlayer.currentFrame)", ext: "png")
                    try ImageEngine.export(finalCG, to: dest, kind: .png)
                    self.notify("已截取当前帧：\(dest.lastPathComponent)")
                }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func videoContextMenu() -> NSMenu {
        let menu = NSMenu(); menu.autoenablesItems = false
        let target = videoMenuTarget
        let playItem = NSMenuItem(title: mediaPlayer.isPlaying ? "暂停播放" : "播放视频", action: #selector(VideoContextMenuTarget.togglePlay), keyEquivalent: "")
        playItem.target = target
        menu.addItem(playItem)
        menu.addItem(.separator())
        let saveFrame = NSMenuItem(title: "保存当前帧为 PNG…", action: #selector(VideoContextMenuTarget.saveFrame), keyEquivalent: "")
        let copyFrame = NSMenuItem(title: "复制当前帧到剪贴板", action: #selector(VideoContextMenuTarget.copyFrame), keyEquivalent: "")
        let pinFrame = NSMenuItem(title: "将当前帧贴图置顶", action: #selector(VideoContextMenuTarget.pinFrame), keyEquivalent: "")
        let convertItem = NSMenuItem(title: mediaKind == .livePhoto ? "实况转换与导出…" : "视频转换与截帧…", action: #selector(VideoContextMenuTarget.openConvert), keyEquivalent: "")
        let infoItem = NSMenuItem(title: mediaKind.inspectorTitle, action: #selector(VideoContextMenuTarget.toggleInfo), keyEquivalent: "")
        for item in [saveFrame, copyFrame, pinFrame, convertItem, infoItem] {
            item.target = target
            menu.addItem(item)
        }
        if let url = currentURL {
            menu.addItem(.separator())
            let revealItem = NSMenuItem(title: "在访达中显示", action: #selector(VideoContextMenuTarget.revealCurrent), keyEquivalent: "")
            let renameItem = NSMenuItem(title: "重命名…", action: #selector(VideoContextMenuTarget.renameCurrent), keyEquivalent: "")
            let trashItem = NSMenuItem(title: "移到废纸篓…", action: #selector(VideoContextMenuTarget.trashCurrent), keyEquivalent: "")
            revealItem.target = target
            renameItem.target = target; renameItem.isEnabled = canManageFile(url)
            trashItem.target = target; trashItem.isEnabled = canManageFile(url)
            menu.addItem(revealItem); menu.addItem(renameItem); menu.addItem(trashItem)
        }
        return menu
    }

    private func resolveExportCGImage(preferVideoFrame: Bool = true) async throws -> (cg: CGImage, alreadyEdited: Bool) {
        if preferVideoFrame && isShowingVideoPlayer {
            return (try await mediaPlayer.captureCurrentFrame(), false)
        }
        if let cgImage { return (cgImage, true) }
        if let currentURL {
            let page = self.page
            let raw = try await Task.detached(priority: .userInitiated) { try ImageEngine.baseImage(currentURL, page: page) }.value
            return (raw, false)
        }
        throw ViewerError.message("当前没有可导出的画面。")
    }

    func cancelMediaExport() {
        mediaExportTask?.cancel()
        mediaExportTask = nil
        exporting = false
        exportProgress = 0
        exportStage = ""
    }

    func exportMedia(
        target: MediaConversionTarget,
        quality: Double,
        maxLength: Int,
        fps: Int,
        duration: Double,
        videoOptions: VideoTranscodeOptions = .init()
    ) {
        let edits = self.edits, current = self.currentURL, liveVid = self.livePhotoVideoURL
        let videoSrc = isVideo ? current : liveVid
        let stem = current?.deletingPathExtension().lastPathComponent ?? title

        let progressHandler: TranscodeProgressHandler = { [weak self] prog in
            Task { @MainActor [weak self] in
                guard let self, self.exporting else { return }
                self.exportProgress = max(0, min(1, prog.fraction))
                self.exportStage = prog.stage
            }
        }

        if target == .livePair {
            let panel = NSOpenPanel()
            panel.title = "选择实况照片组保存文件夹"
            panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
            guard panel.runModal() == .OK, let folder = panel.url else { return }
            exporting = true; exportProgress = 0; exportStage = "正在准备导出实况照片组…"
            mediaExportTask?.cancel()
            mediaExportTask = Task { [weak self] in
                guard let self else { return }
                do {
                    guard let vid = videoSrc else { throw ViewerError.message("当前文件不包含实况或视频轨。") }
                    let resolved = try await self.resolveExportCGImage(preferVideoFrame: true)
                    let coverCG = resolved.alreadyEdited ? resolved.cg : try ImageEngine.apply(edits, to: resolved.cg)
                    let saved = try await MediaConverter.exportLivePair(
                        image: coverCG,
                        videoURL: vid,
                        folder: folder,
                        stem: "\(stem)-实况",
                        quality: quality,
                        maxLength: maxLength,
                        videoOptions: videoOptions,
                        onProgress: progressHandler
                    )
                    self.showExport = false; self.notify("已保存实况照片组：\(saved.deletingPathExtension().lastPathComponent)")
                } catch is CancellationError {
                    self.notify("已取消导出")
                } catch { self.error = error.localizedDescription }
                self.exporting = false; self.exportProgress = 0; self.exportStage = ""; self.mediaExportTask = nil
            }
            return
        }

        let panel = NSSavePanel()
        panel.title = "转换并导出"
        panel.nameFieldStringValue = "\(stem)-WhiteSee.\(target.ext)"
        guard panel.runModal() == .OK, let output = panel.url else { return }
        exporting = true; exportProgress = 0; exportStage = "正在准备转换任务…"
        mediaExportTask?.cancel()
        mediaExportTask = Task { [weak self] in
            guard let self else { return }
            do {
                switch target {
                case .png, .framePNG, .jpeg, .frameJPEG, .heic, .tiff, .bmp, .pdf:
                    let preferFrame = (target == .png || target == .framePNG || target == .jpeg || target == .frameJPEG)
                    let resolved = try await self.resolveExportCGImage(preferVideoFrame: preferFrame)
                    let kind: ExportKind = {
                        switch target {
                        case .png, .framePNG: return .png
                        case .jpeg, .frameJPEG: return .jpeg
                        case .heic: return .heic
                        case .tiff: return .tiff
                        case .bmp: return .bmp
                        default: return .pdf
                        }
                    }()
                    self.exportStage = "正在导出图片…"
                    try await Task.detached(priority: .userInitiated) {
                        let rendered = resolved.alreadyEdited ? resolved.cg : try ImageEngine.apply(edits, to: resolved.cg)
                        try ImageEngine.export(rendered, to: output, kind: kind, quality: quality, maxLength: maxLength)
                    }.value
                case .imageToMP4:
                    let resolved = try await self.resolveExportCGImage(preferVideoFrame: false)
                    let rendered = resolved.alreadyEdited ? resolved.cg : try await Task.detached(priority: .userInitiated) {
                        try ImageEngine.apply(edits, to: resolved.cg)
                    }.value
                    self.exportStage = "正在生成 MP4 短视频…"
                    let outFPS = videoOptions.targetFPS > 0 ? Int(videoOptions.targetFPS.rounded()) : 24
                    try await MediaConverter.imageToMP4(
                        image: rendered,
                        destination: output,
                        durationSeconds: duration,
                        maxEdge: maxLength,
                        fps: outFPS,
                        codec: videoOptions.codec
                    )
                case .videoMP4, .videoMOV, .videoMKV, .videoWebM:
                    guard let vid = videoSrc else { throw ViewerError.message("没有可转换的视频轨。") }
                    try await MediaConverter.transcodeVideo(
                        source: vid,
                        destination: output,
                        containerExt: target.ext,
                        options: videoOptions,
                        onProgress: progressHandler
                    )
                case .animatedGIF:
                    guard let vid = videoSrc else { throw ViewerError.message("没有可转换的视频轨。") }
                    let trimStart = videoOptions.trimEnabled ? videoOptions.trimStartSeconds : 0
                    let trimEnd = videoOptions.trimEnabled ? videoOptions.trimEndSeconds : 0
                    try await MediaConverter.videoToGIF(
                        source: vid,
                        destination: output,
                        fps: fps,
                        maxEdge: maxLength,
                        trimStartSeconds: trimStart,
                        trimEndSeconds: trimEnd,
                        onProgress: progressHandler
                    )
                case .livePair:
                    break
                }
                self.showExport = false; self.notify("转换成功：\(output.lastPathComponent)")
            } catch is CancellationError {
                self.notify("已取消转码")
            } catch { self.error = error.localizedDescription }
            self.exporting = false; self.exportProgress = 0; self.exportStage = ""; self.mediaExportTask = nil
        }
    }

    func startSlideshow() {
        guard items.count > 1 || details.pages > 1 else { notify("打开多张图片后即可播放幻灯片"); return }
        playing = true
        slideshowTimer?.invalidate()
        slideshowTimer = Timer.scheduledTimer(withTimeInterval: max(1, ViewerSettings.shared.interval), repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if ViewerSettings.shared.shuffle, self.items.count > 1 {
                    var next = Int.random(in: 0..<self.items.count)
                    if next == self.index { next = (next + 1) % self.items.count }; self.select(next)
                } else { self.navigate(1) }
            }
        }
    }
    func stopSlideshow() { playing = false; slideshowTimer?.invalidate(); slideshowTimer = nil }
    func notify(_ text: String) {
        toast = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [weak self] in if self?.toast == text { self?.toast = nil } }
    }
    func escape() {
        if comparing { exitCompare() }
        else if cropping { cancelCrop() }
        else if !selectedTextIDs.isEmpty { selectedTextIDs = [] }
        else if inspector == .text { inspector = nil }
        else if playing { stopSlideshow() }
        else if autoHidingBars && barsPinned { barsPinned = false }
        else if immersive && !autoHidingBars { immersive = false }
        else if window?.styleMask.contains(.fullScreen) == true { window?.toggleFullScreen(nil) }
        else { window?.performClose(nil) }
    }
}

@MainActor
private final class VideoContextMenuTarget: NSObject {
    private weak var model: ViewerModel?

    init(model: ViewerModel) {
        self.model = model
    }

    @objc func togglePlay() { model?.mediaPlayer.togglePlay() }
    @objc func saveFrame() { model?.captureVideoFrame(.save) }
    @objc func copyFrame() { model?.captureVideoFrame(.copy) }
    @objc func pinFrame() { model?.captureVideoFrame(.pin) }
    @objc func openConvert() { model?.showExport = true }
    @objc func toggleInfo() { model?.perform(.info) }
    @objc func revealCurrent() { model?.reveal() }
    @objc func renameCurrent() { model?.rename() }
    @objc func trashCurrent() { model?.trash() }
}
