import AppKit
import CryptoKit
import SwiftUI

private final class UpdateChunkWriter: @unchecked Sendable {
    private let handle: FileHandle
    private let lock = NSLock()

    init(url: URL, totalSize: Int64) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let h = try FileHandle(forWritingTo: url)
        try h.truncate(atOffset: UInt64(totalSize))
        self.handle = h
    }

    func write(_ data: Data, at offset: Int64) throws {
        lock.lock()
        defer { lock.unlock() }
        try handle.seek(toOffset: UInt64(offset))
        try handle.write(contentsOf: data)
    }

    func close() throws {
        lock.lock()
        defer { lock.unlock() }
        try handle.close()
    }
}

private final class UpdateProgressCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes: Int64 = 0
    private var lastEmit: CFAbsoluteTime = 0
    private let startTime: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()

    func add(_ delta: Int64, force: Bool = false) -> (bytes: Int64, speedMBs: Double)? {
        lock.lock()
        defer { lock.unlock() }
        bytes += delta
        let now = CFAbsoluteTimeGetCurrent()
        if !force && (now - lastEmit) < 0.12 {
            return nil
        }
        lastEmit = now
        let elapsed = max(0.05, now - startTime)
        return (bytes, Double(bytes) / elapsed / (1024.0 * 1024.0))
    }
}

@MainActor
final class UpdateChecker: ObservableObject {
    static let shared = UpdateChecker()
    nonisolated static let repo = "Baicaioo1/WhiteSee"
    nonisolated static let pendingUpdatedKey = "pendingJustUpdatedVersion"
    nonisolated static let dismissedCleanupKey = "dismissedCleanupPkgNames"
    nonisolated static let cacheMetaName = "cache_meta.json"
    nonisolated private static let mirrorPrefixes: [(label: String, prefix: String)] = [
        ("加速节点 HK", "https://hk.gh-proxy.org/"),
        ("加速节点 1", "https://gh-proxy.org/"),
        ("加速节点 2", "https://ghproxy.net/"),
    ]

    nonisolated static let currentReleaseNotes = """
    • 优化 macOS 端缩略图滑动流畅度：通过 `ThumbnailScrollController` + `ThumbnailScrollBridge` 直驱底层 `NSScrollView` 实现滚动期间零父视图重绘，离屏缩略图解码支持即时取消（`withTaskCancellationHandler`），同步读取缓存避免闪烁，移除空闲单元格阴影合成开销，并将缩略图缓存上限提升至 600 张 / 96 MB、小视频关键帧容差放宽为 `.positiveInfinity`。
    • 新增 macOS `.pkg` 下载更新后删除提示：在「安装包已就绪」界面新增一键「删除安装包」按钮，并在升级重启或检查更新时自动检测更新缓存目录内残留的旧版/当前版本 `.pkg`，弹出删除提示卡片（支持「删除安装包」「在访达中显示」「暂保留」）。
    • 新增 `ThumbnailLoader` 取消与残留 `.pkg` 清理提示回归自检（`SelfTest` 288 项全部通过，无新增编译警告）。
    """

    struct CachedPackageItem: Equatable, Identifiable {
        let url: URL
        let size: Int64
        var id: String { url.path }
    }

    struct CacheMeta: Codable, Equatable {
        let version: String
        let assetName: String
        let size: Int64
        let sha256: String
    }

    struct ReleaseInfo: Equatable {
        let version: String
        let tag: String
        let notes: String
        let htmlURL: URL
        let pkgURL: URL
        let dmgURL: URL
        let pkgSize: Int64
        let pkgSHA256: String
        let dmgSize: Int64
        let dmgSHA256: String

        init(
            version: String,
            tag: String,
            notes: String,
            htmlURL: URL,
            pkgURL: URL,
            dmgURL: URL,
            pkgSize: Int64 = 0,
            pkgSHA256: String = "",
            dmgSize: Int64 = 0,
            dmgSHA256: String = ""
        ) {
            self.version = version
            self.tag = tag
            self.notes = notes
            self.htmlURL = htmlURL
            self.pkgURL = pkgURL
            self.dmgURL = dmgURL
            self.pkgSize = pkgSize
            self.pkgSHA256 = pkgSHA256
            self.dmgSize = dmgSize
            self.dmgSHA256 = dmgSHA256
        }
    }

    enum State: Equatable {
        case idle
        case checking
        case upToDate(String, String)
        case whatsNew(String, String)
        case available(ReleaseInfo)
        case downloading(Double, String)
        case installing(String)
        case readyToInstall(URL, String)
        case packageDeleted(String)
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var cachedPackageSize: Int64?
    @Published private(set) var spentPackages: [CachedPackageItem] = []
    @Published private(set) var cleanupNotice: String?
    @Published var showUpdateSheet = false
    private var updateWindow: NSWindow?
    private var didRunLaunchCheck = false

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.11.27"
    }

    func presentWindow() {
        showUpdateSheet = true
        if updateWindow == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 512, height: 560),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            window.title = "WhiteSee 软件更新"
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: UpdateSheetView(checker: self, settings: ViewerSettings.shared))
            window.center()
            updateWindow = window
        }
        updateWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func closeWindow() {
        showUpdateSheet = false
        updateWindow?.close()
    }

    func showCurrentReleaseNotes() {
        state = .whatsNew(currentVersion, Self.currentReleaseNotes)
        presentWindow()
    }

    func checkOnLaunchIfNeeded() {
        guard !didRunLaunchCheck else { return }
        didRunLaunchCheck = true
        let settings = ViewerSettings.shared
        let curVer = currentVersion

        let pendingVer = UserDefaults.standard.string(forKey: Self.pendingUpdatedKey) ?? ""
        let pendingMatched = !pendingVer.isEmpty && !Self.isNewer(remote: pendingVer, current: curVer)
        let justUpdated = CommandLine.arguments.contains("--whitesee-updated") || pendingMatched
        if justUpdated {
            UserDefaults.standard.removeObject(forKey: Self.pendingUpdatedKey)
        }

        let lastSeen = settings.lastSeenVersion
        let upgraded = !lastSeen.isEmpty && Self.isNewer(remote: curVer, current: lastSeen)
        if lastSeen != curVer {
            settings.lastSeenVersion = curVer
        }
        if justUpdated || upgraded {
            UserDefaults.standard.removeObject(forKey: Self.dismissedCleanupKey)
        }

        Task { [weak self] in
            let spent = await Task.detached(priority: .utility) { () -> [CachedPackageItem] in
                Self.cleanupObsoleteCache(currentVersion: curVer, preserveSpentPackages: true)
                return Self.findSpentPackages(currentVersion: curVer)
            }.value
            guard let self else { return }
            let dismissed = Set(UserDefaults.standard.stringArray(forKey: Self.dismissedCleanupKey) ?? [])
            let visibleSpent = (justUpdated || upgraded)
                ? spent
                : spent.filter { !dismissed.contains($0.url.lastPathComponent) }
            self.spentPackages = visibleSpent

            if justUpdated || (upgraded && !ViewerSettings.shared.suppressUpdatePrompts) {
                try? await Task.sleep(for: .milliseconds(justUpdated ? 550 : 1200))
                if justUpdated || !ViewerSettings.shared.suppressUpdatePrompts {
                    NSApp.activate(ignoringOtherApps: true)
                    self.showCurrentReleaseNotes()
                }
            } else if !visibleSpent.isEmpty && !ViewerSettings.shared.suppressUpdatePrompts {
                try? await Task.sleep(for: .milliseconds(900))
                if !ViewerSettings.shared.suppressUpdatePrompts && !self.spentPackages.isEmpty {
                    NSApp.activate(ignoringOtherApps: true)
                    self.state = .upToDate(curVer, Self.currentReleaseNotes)
                    self.presentWindow()
                }
            }
        }
        guard settings.autoCheckUpdates && !settings.suppressUpdatePrompts else { return }
        Task {
            try? await Task.sleep(for: .seconds(3.5))
            guard ViewerSettings.shared.autoCheckUpdates && !ViewerSettings.shared.suppressUpdatePrompts else { return }
            await checkForUpdates(manual: false)
        }
    }

    func checkForUpdates(manual: Bool) async {
        switch state {
        case .downloading, .installing, .checking:
            if manual { presentWindow() }
            return
        default:
            break
        }
        state = .checking
        cachedPackageSize = nil
        cleanupNotice = nil
        if manual { presentWindow() }
        do {
            if let info = try await fetchLatestRelease() {
                if Self.isNewer(remote: info.version, current: currentVersion) {
                    let foundCached = await Task.detached(priority: .userInitiated) { () -> Int64? in
                        Self.cleanupObsoleteCache(keepVersion: info.version)
                        if let cached = Self.findCachedPackage(
                            version: info.version,
                            assetName: info.pkgURL.lastPathComponent,
                            expectedSize: info.pkgSize,
                            expectedSHA256: info.pkgSHA256
                        ) {
                            let attrs = try? FileManager.default.attributesOfItem(atPath: cached.path)
                            return (attrs?[.size] as? NSNumber)?.int64Value
                        }
                        return nil
                    }.value
                    cachedPackageSize = foundCached
                    state = .available(info)
                    let settings = ViewerSettings.shared
                    if manual || (!settings.suppressUpdatePrompts && info.version != settings.ignoredUpdateVersion) {
                        presentWindow()
                    }
                } else {
                    let curVer = currentVersion
                    let spent = await Task.detached(priority: .utility) { () -> [CachedPackageItem] in
                        Self.cleanupObsoleteCache(currentVersion: curVer, preserveSpentPackages: true)
                        return Self.findSpentPackages(currentVersion: curVer)
                    }.value
                    spentPackages = spent
                    let notes = (info.version == currentVersion && !info.notes.isEmpty) ? info.notes : Self.currentReleaseNotes
                    state = .upToDate(currentVersion, notes)
                }
            } else {
                let curVer = currentVersion
                let spent = await Task.detached(priority: .utility) { () -> [CachedPackageItem] in
                    Self.cleanupObsoleteCache(currentVersion: curVer, preserveSpentPackages: true)
                    return Self.findSpentPackages(currentVersion: curVer)
                }.value
                spentPackages = spent
                state = .upToDate(currentVersion, Self.currentReleaseNotes)
            }
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    func ignore(_ version: String) {
        ViewerSettings.shared.ignoredUpdateVersion = version
        closeWindow()
    }

    func downloadAndInstall(_ info: ReleaseInfo) {
        switch state {
        case .downloading, .installing:
            return
        default:
            break
        }
        let expectedSHA = Self.normalizeSHA256(info.pkgSHA256)
        guard !expectedSHA.isEmpty else {
            state = .failed("发布包缺少可信 SHA-256 校验值，已拒绝自动下载与安装。请前往 GitHub 发布页核验后手动下载。")
            return
        }
        state = .downloading(0, "正在校验本地缓存安装包…")
        Task { [weak self] in
            guard let self else { return }
            do {
                let cacheDir = Self.defaultCacheDir()
                try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
                let assetName = info.pkgURL.lastPathComponent
                let pkgDest = cacheDir.appendingPathComponent(assetName)

                let cachedHit = await Task.detached(priority: .userInitiated) { () -> URL? in
                    Self.cleanupObsoleteCache(keepVersion: info.version, in: cacheDir)
                    return Self.findCachedPackage(
                        version: info.version,
                        assetName: assetName,
                        expectedSize: info.pkgSize,
                        expectedSHA256: expectedSHA,
                        in: cacheDir
                    )
                }.value

                if cachedHit == nil {
                    self.state = .downloading(0, "正在优选最快的 GitHub 下载通道…")
                    try await Self.downloadPackageAccelerated(
                        info: info,
                        dest: pkgDest,
                        cacheDir: cacheDir
                    ) { [weak self] prog, statusText in
                        Task { @MainActor in
                            self?.state = .downloading(prog, statusText)
                        }
                    }
                } else {
                    self.state = .installing("已命中本地缓存安装包，正在校验…")
                }

                let validPkg = await Task.detached(priority: .userInitiated) { () -> Bool in
                    guard Self.validateDownloadedPackage(at: pkgDest),
                          let actualSHA = try? Self.sha256Hex(of: pkgDest),
                          actualSHA == expectedSHA else { return false }
                    Self.clearQuarantineAttribute(at: pkgDest)
                    return true
                }.value

                guard validPkg else {
                    try? FileManager.default.removeItem(at: pkgDest)
                    throw NSError(
                        domain: "WhiteSeeUpdate",
                        code: 10,
                        userInfo: [NSLocalizedDescriptionKey: "安装包校验失败（文件损坏或非有效 .pkg），请重试下载或前往发布页手动下载。"]
                    )
                }

                self.cachedPackageSize = (try? FileManager.default.attributesOfItem(atPath: pkgDest.path)[.size] as? NSNumber)?.int64Value
                self.cleanupNotice = nil
                UserDefaults.standard.set(info.version, forKey: Self.pendingUpdatedKey)
                self.state = .readyToInstall(
                    pkgDest,
                    "WhiteSee \(info.tag) 安装包已下载并完成校验，已为你打开系统「安装器」。请按提示完成安装，随后重新打开 WhiteSee 即可生效。安装完成后可点击「删除安装包」清理缓存，或在下次启动新版本时按提示一键删除。"
                )
                Self.openWithInstallerApp(pkgDest)
            } catch {
                self.state = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: - Persistent Cache & SHA-256 Verification

    nonisolated static func defaultCacheDir() -> URL {
        let fm = FileManager.default
        let base = fm.urls(for: .cachesDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        let dir = base.appendingPathComponent("local.baicai.yinglan/Updates", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    nonisolated static func normalizeSHA256(_ raw: String?) -> String {
        guard let raw else { return "" }
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if s.hasPrefix("sha256:") {
            s = String(s.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard s.count == 64, s.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }) else {
            return ""
        }
        return s
    }

    nonisolated static func sha256Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            guard let chunk = try handle.read(upToCount: 262_144), !chunk.isEmpty else {
                break
            }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    nonisolated static func hasValidPkgHeader(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 4), head.count == 4 else { return false }
        return head == Data([0x78, 0x61, 0x72, 0x21]) // "xar!"
    }

    private nonisolated static func readCacheMeta(in cacheDir: URL) -> CacheMeta? {
        let url = cacheDir.appendingPathComponent(cacheMetaName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(CacheMeta.self, from: data)
    }

    private nonisolated static func writeCacheMeta(_ meta: CacheMeta, in cacheDir: URL) throws {
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let url = cacheDir.appendingPathComponent(cacheMetaName)
        let tmp = cacheDir.appendingPathComponent(cacheMetaName + ".tmp")
        let data = try JSONEncoder().encode(meta)
        try data.write(to: tmp, options: .atomic)
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: tmp, to: url)
    }

    nonisolated static func findCachedPackage(
        version: String,
        assetName: String,
        expectedSize: Int64 = 0,
        expectedSHA256: String = "",
        in cacheDir: URL? = nil
    ) -> URL? {
        let dir = cacheDir ?? defaultCacheDir()
        guard let meta = readCacheMeta(in: dir),
              meta.version == version,
              meta.assetName == assetName else {
            return nil
        }
        let dest = dir.appendingPathComponent(assetName)
        let fm = FileManager.default
        guard fm.fileExists(atPath: dest.path),
              let attrs = try? fm.attributesOfItem(atPath: dest.path),
              let sizeNum = attrs[.size] as? NSNumber else {
            return nil
        }
        let actualSize = sizeNum.int64Value
        guard actualSize > 0, actualSize == meta.size else { return nil }
        if expectedSize > 0 && actualSize != expectedSize { return nil }
        let metaSHA = normalizeSHA256(meta.sha256)
        let expSHA = normalizeSHA256(expectedSHA256)
        guard !expSHA.isEmpty, !metaSHA.isEmpty, metaSHA == expSHA else { return nil }
        guard hasValidPkgHeader(dest),
              let actualSHA = try? sha256Hex(of: dest),
              actualSHA == metaSHA,
              actualSHA == expSHA else {
            return nil
        }
        return dest
    }

    nonisolated static func packageVersion(fromFilename name: String) -> String? {
        firstCapture(name, pattern: #"^WhiteSee-([0-9]+(?:\.[0-9]+)*)-"#)
    }

    nonisolated static func findSpentPackages(
        currentVersion: String,
        in cacheDir: URL? = nil
    ) -> [CachedPackageItem] {
        let dir = cacheDir ?? defaultCacheDir()
        let fm = FileManager.default
        guard fm.fileExists(atPath: dir.path),
              let entries = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey]) else {
            return []
        }
        let meta = readCacheMeta(in: dir)
        var items: [CachedPackageItem] = []
        for entry in entries where entry.pathExtension.lowercased() == "pkg" {
            let name = entry.lastPathComponent
            let isSpent: Bool
            if let meta, meta.assetName == name {
                isSpent = !isNewer(remote: meta.version, current: currentVersion)
            } else if let fileVer = packageVersion(fromFilename: name) {
                isSpent = !isNewer(remote: fileVer, current: currentVersion)
            } else {
                isSpent = false
            }
            guard isSpent,
                  let attrs = try? fm.attributesOfItem(atPath: entry.path),
                  let size = (attrs[.size] as? NSNumber)?.int64Value,
                  size > 0 else {
                continue
            }
            items.append(CachedPackageItem(url: entry, size: size))
        }
        return items.sorted { $0.url.lastPathComponent < $1.url.lastPathComponent }
    }

    @discardableResult
    nonisolated static func deletePackageFiles(_ urls: [URL], in cacheDir: URL? = nil) -> Int64 {
        let dir = cacheDir ?? defaultCacheDir()
        let fm = FileManager.default
        var freed: Int64 = 0
        var removedNames = Set<String>()
        for url in urls {
            let partURL = url.appendingPathExtension("part")
            if let partAttrs = try? fm.attributesOfItem(atPath: partURL.path),
               let partSize = (partAttrs[.size] as? NSNumber)?.int64Value {
                freed += max(0, partSize)
                try? fm.removeItem(at: partURL)
            }
            if let attrs = try? fm.attributesOfItem(atPath: url.path),
               let size = (attrs[.size] as? NSNumber)?.int64Value {
                freed += max(0, size)
            }
            if fm.fileExists(atPath: url.path) {
                try? fm.removeItem(at: url)
                removedNames.insert(url.lastPathComponent)
            }
        }
        if let meta = readCacheMeta(in: dir) {
            let metaTarget = dir.appendingPathComponent(meta.assetName)
            if removedNames.contains(meta.assetName) || !fm.fileExists(atPath: metaTarget.path) {
                try? fm.removeItem(at: dir.appendingPathComponent(cacheMetaName))
            }
        }
        return freed
    }

    func deleteSpentPackages() {
        let urls = spentPackages.map(\.url)
        let freed = Self.deletePackageFiles(urls)
        spentPackages = []
        cachedPackageSize = nil
        UserDefaults.standard.removeObject(forKey: Self.dismissedCleanupKey)
        cleanupNotice = String(format: "已删除安装包，释放 %.1f MB 磁盘空间。", Double(freed) / 1_048_576.0)
    }

    func dismissSpentPackagesPrompt() {
        let names = spentPackages.map { $0.url.lastPathComponent }.sorted()
        UserDefaults.standard.set(names, forKey: Self.dismissedCleanupKey)
        spentPackages = []
    }

    func deleteDownloadedPackage(at fileURL: URL) {
        let freed = Self.deletePackageFiles([fileURL])
        cachedPackageSize = nil
        UserDefaults.standard.removeObject(forKey: Self.pendingUpdatedKey)
        spentPackages.removeAll { $0.url.path == fileURL.path }
        state = .packageDeleted(
            String(
                format: "已删除安装包 %@（释放 %.1f MB）。",
                fileURL.lastPathComponent,
                Double(freed) / 1_048_576.0
            )
        )
    }

    nonisolated static func cleanupObsoleteCache(
        keepVersion: String? = nil,
        currentVersion: String? = nil,
        preserveSpentPackages: Bool = false,
        in cacheDir: URL? = nil
    ) {
        let dir = cacheDir ?? defaultCacheDir()
        let fm = FileManager.default
        guard fm.fileExists(atPath: dir.path) else { return }
        let meta = readCacheMeta(in: dir)
        var keepNames = Set<String>()
        var verPrefix = ""

        if let keepVersion, !keepVersion.isEmpty {
            verPrefix = "WhiteSee-\(keepVersion)-"
            if let meta, meta.version == keepVersion {
                keepNames.insert(meta.assetName)
                keepNames.insert(meta.assetName + ".part")
                keepNames.insert(cacheMetaName)
            }
        } else if let currentVersion, !currentVersion.isEmpty {
            if let meta, isNewer(remote: meta.version, current: currentVersion) {
                keepNames.insert(meta.assetName)
                keepNames.insert(meta.assetName + ".part")
                keepNames.insert(cacheMetaName)
            }
            if preserveSpentPackages {
                let spent = findSpentPackages(currentVersion: currentVersion, in: dir)
                for item in spent {
                    keepNames.insert(item.url.lastPathComponent)
                }
                if let meta, keepNames.contains(meta.assetName) {
                    keepNames.insert(cacheMetaName)
                }
            }
        } else {
            return
        }

        guard let entries = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        for entry in entries {
            let name = entry.lastPathComponent
            if keepNames.contains(name) { continue }
            if !verPrefix.isEmpty && meta == nil && name.hasPrefix(verPrefix) && name.hasSuffix(".part") {
                continue
            }
            try? fm.removeItem(at: entry)
        }
    }

    // MARK: - Accelerated GitHub Download (Route Racing + 4-Way Parallel Range)

    private nonisolated static func buildRoutes(for pkgURL: URL, expectedSHA256: String) -> [(label: String, url: URL)] {
        var routes: [(label: String, url: URL)] = [("GitHub 直连", pkgURL)]
        if !normalizeSHA256(expectedSHA256).isEmpty {
            for item in mirrorPrefixes {
                if let u = URL(string: item.prefix + pkgURL.absoluteString) {
                    routes.append((item.label, u))
                }
            }
        }
        return routes
    }

    private nonisolated static func parseContentRangeTotal(_ header: String?) -> Int64 {
        guard let header, let slash = header.lastIndex(of: "/") else { return 0 }
        let tail = header[header.index(after: slash)...].trimmingCharacters(in: .whitespaces)
        return Int64(tail) ?? 0
    }

    private nonisolated static func probeRoute(
        label: String,
        url: URL,
        expectedSize: Int64
    ) async throws -> (label: String, finalURL: URL, total: Int64, acceptsRange: Bool) {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5.0)
        req.setValue("WhiteSee-Updater", forHTTPHeaderField: "User-Agent")
        req.setValue("bytes=0-65535", forHTTPHeaderField: "Range")
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 || http.statusCode == 206 else {
            throw NSError(domain: "WhiteSeeUpdate", code: 10, userInfo: [NSLocalizedDescriptionKey: "探测状态异常"])
        }
        guard data.count >= 4, data.prefix(4) == Data([0x78, 0x61, 0x72, 0x21]) else {
            throw NSError(domain: "WhiteSeeUpdate", code: 11, userInfo: [NSLocalizedDescriptionKey: "探测文件头无效"])
        }
        let acceptsRange = http.statusCode == 206
            || (http.value(forHTTPHeaderField: "Accept-Ranges")?.lowercased().contains("bytes") == true)
        var total = parseContentRangeTotal(http.value(forHTTPHeaderField: "Content-Range"))
        if total <= 0 && http.statusCode == 200 {
            total = http.expectedContentLength > 0 ? http.expectedContentLength : 0
        }
        if expectedSize > 0 && total > 0 && total != expectedSize {
            throw NSError(domain: "WhiteSeeUpdate", code: 12, userInfo: [NSLocalizedDescriptionKey: "探测大小不匹配"])
        }
        return (label, http.url ?? url, total, acceptsRange)
    }

    private nonisolated static func probeFastestRoutes(
        _ routes: [(label: String, url: URL)],
        expectedSize: Int64
    ) async -> [(label: String, url: URL, total: Int64, acceptsRange: Bool)] {
        if routes.count <= 1, let first = routes.first {
            return [(first.label, first.url, expectedSize, true)]
        }
        let winner = await withTaskGroup(of: (label: String, finalURL: URL, total: Int64, acceptsRange: Bool)?.self) { group -> (label: String, finalURL: URL, total: Int64, acceptsRange: Bool)? in
            for route in routes {
                group.addTask {
                    try? await probeRoute(label: route.label, url: route.url, expectedSize: expectedSize)
                }
            }
            for await result in group {
                if let valid = result {
                    group.cancelAll()
                    return valid
                }
            }
            return nil
        }

        var ordered: [(label: String, url: URL, total: Int64, acceptsRange: Bool)] = []
        var seen = Set<String>()
        if let winner {
            ordered.append((winner.label, winner.finalURL, winner.total, winner.acceptsRange))
            seen.insert(winner.label)
        }
        for route in routes where !seen.contains(route.label) {
            ordered.append((route.label, route.url, expectedSize, true))
        }
        return ordered
    }

    private nonisolated static func downloadChunkWithRetry(url: URL, start: Int64, end: Int64) async throws -> Data {
        let expectedLen = Int(end - start + 1)
        var lastErr: Error?
        for attempt in 0..<3 {
            do {
                var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25.0)
                req.setValue("WhiteSee-Updater", forHTTPHeaderField: "User-Agent")
                req.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
                let (data, resp) = try await URLSession.shared.data(for: req)
                guard let http = resp as? HTTPURLResponse, http.statusCode == 206, data.count == expectedLen else {
                    throw NSError(domain: "WhiteSeeUpdate", code: 20, userInfo: [NSLocalizedDescriptionKey: "分片返回不完整"])
                }
                return data
            } catch {
                lastErr = error
                if attempt < 2 {
                    try? await Task.sleep(for: .milliseconds(350 * (attempt + 1)))
                }
            }
        }
        throw lastErr ?? NSError(domain: "WhiteSeeUpdate", code: 21, userInfo: [NSLocalizedDescriptionKey: "分片下载失败"])
    }

    private nonisolated static func downloadParallelRanges(
        url: URL,
        tmpURL: URL,
        total: Int64,
        routeLabel: String,
        onProgress: @escaping @Sendable (Double, String) -> Void
    ) async throws {
        let chunkSize: Int64 = 1_048_576
        var ranges: [(Int64, Int64)] = []
        var offset: Int64 = 0
        while offset < total {
            let end = min(total - 1, offset + chunkSize - 1)
            ranges.append((offset, end))
            offset = end + 1
        }

        let writer = try UpdateChunkWriter(url: tmpURL, totalSize: total)
        let counter = UpdateProgressCounter()
        var nextIdx = 0
        let maxConcurrent = min(4, ranges.count)

        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                func enqueueNext() {
                    guard nextIdx < ranges.count else { return }
                    let (start, end) = ranges[nextIdx]
                    nextIdx += 1
                    group.addTask {
                        let data = try await downloadChunkWithRetry(url: url, start: start, end: end)
                        try writer.write(data, at: start)
                        if let snap = counter.add(Int64(data.count)) {
                            let pct = min(0.99, Double(snap.bytes) / Double(total))
                            let txt = String(
                                format: "正在下载更新（%@）… %.1f / %.1f MB (%d%%) · %.2f MB/s",
                                routeLabel,
                                Double(snap.bytes) / 1_048_576.0,
                                Double(total) / 1_048_576.0,
                                Int(pct * 100),
                                snap.speedMBs
                            )
                            onProgress(pct, txt)
                        }
                    }
                }
                for _ in 0..<maxConcurrent { enqueueNext() }
                while try await group.next() != nil {
                    enqueueNext()
                }
            }
            try writer.close()
            onProgress(1.0, "正在校验安装包 SHA-256…")
        } catch {
            try? writer.close()
            throw error
        }
    }

    private nonisolated static func downloadSingleStream(from url: URL, to tmpURL: URL) async throws {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60.0)
        req.setValue("WhiteSee-Updater", forHTTPHeaderField: "User-Agent")
        let (tempDownloaded, resp) = try await URLSession.shared.download(for: req)
        defer { try? FileManager.default.removeItem(at: tempDownloaded) }
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw NSError(domain: "WhiteSeeUpdate", code: 29, userInfo: [NSLocalizedDescriptionKey: "下载响应状态异常"])
        }
        try FileManager.default.moveItem(at: tempDownloaded, to: tmpURL)
    }

    private nonisolated static func downloadPackageAccelerated(
        info: ReleaseInfo,
        dest: URL,
        cacheDir: URL,
        onProgress: @escaping @Sendable (Double, String) -> Void
    ) async throws {
        let expSHA = normalizeSHA256(info.pkgSHA256)
        guard !expSHA.isEmpty else {
            throw NSError(domain: "WhiteSeeUpdate", code: 33, userInfo: [NSLocalizedDescriptionKey: "缺少可信 SHA-256 校验值，已拒绝下载。"])
        }
        let routes = buildRoutes(for: info.pkgURL, expectedSHA256: expSHA)
        let ordered = await probeFastestRoutes(routes, expectedSize: info.pkgSize)
        let tmpURL = dest.appendingPathExtension("part")
        let fm = FileManager.default
        var lastError: Error?

        for (idx, route) in ordered.enumerated() {
            let total = info.pkgSize > 0 ? info.pkgSize : route.total
            onProgress(0.0, "正在通过「\(route.label)」高速下载…")
            do {
                try? fm.removeItem(at: tmpURL)
                if route.acceptsRange && total >= 1_048_576 {
                    do {
                        try await downloadParallelRanges(
                            url: route.url,
                            tmpURL: tmpURL,
                            total: total,
                            routeLabel: route.label,
                            onProgress: onProgress
                        )
                    } catch {
                        try? fm.removeItem(at: tmpURL)
                        try await downloadSingleStream(from: route.url, to: tmpURL)
                    }
                } else {
                    try await downloadSingleStream(from: route.url, to: tmpURL)
                }

                let attrs = try fm.attributesOfItem(atPath: tmpURL.path)
                let actualSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                if info.pkgSize > 0 && actualSize != info.pkgSize {
                    throw NSError(domain: "WhiteSeeUpdate", code: 30, userInfo: [NSLocalizedDescriptionKey: "安装包大小不匹配"])
                }
                guard hasValidPkgHeader(tmpURL) else {
                    throw NSError(domain: "WhiteSeeUpdate", code: 31, userInfo: [NSLocalizedDescriptionKey: "安装包格式校验失败"])
                }
                let actualSHA = try sha256Hex(of: tmpURL)
                guard actualSHA == expSHA else {
                    throw NSError(domain: "WhiteSeeUpdate", code: 32, userInfo: [NSLocalizedDescriptionKey: "SHA-256 完整性校验失败"])
                }

                try? fm.removeItem(at: dest)
                try fm.moveItem(at: tmpURL, to: dest)
                try writeCacheMeta(
                    CacheMeta(version: info.version, assetName: dest.lastPathComponent, size: actualSize, sha256: actualSHA),
                    in: cacheDir
                )
                return
            } catch {
                lastError = error
                try? fm.removeItem(at: tmpURL)
                if idx + 1 < ordered.count {
                    onProgress(0.0, "「\(route.label)」异常，正在自动切换备用通道…")
                }
            }
        }
        throw lastError ?? NSError(domain: "WhiteSeeUpdate", code: 39, userInfo: [NSLocalizedDescriptionKey: "所有下载通道均失败"])
    }

    // MARK: - Package Validation & System Installer Handoff

    internal nonisolated static func validateDownloadedPackage(at pkgURL: URL) -> Bool {
        guard pkgURL.pathExtension.lowercased() == "pkg",
              let attrs = try? FileManager.default.attributesOfItem(atPath: pkgURL.path),
              let fileSize = (attrs[.size] as? NSNumber)?.int64Value,
              fileSize >= 64,
              let handle = try? FileHandle(forReadingFrom: pkgURL) else {
            return false
        }
        defer { try? handle.close() }
        guard let magic = try? handle.read(upToCount: 4), magic.count == 4 else {
            return false
        }
        return magic == Data([0x78, 0x61, 0x72, 0x21]) // "xar!"
    }

    private nonisolated static func clearQuarantineAttribute(at url: URL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
        process.arguments = ["-d", "com.apple.quarantine", url.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        if (try? process.run()) != nil {
            process.waitUntilExit()
        }
    }

    static func openWithInstallerApp(_ pkgURL: URL) {
        let installerURL = URL(fileURLWithPath: "/System/Library/CoreServices/Installer.app")
        if FileManager.default.fileExists(atPath: installerURL.path) {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            NSWorkspace.shared.open([pkgURL], withApplicationAt: installerURL, configuration: cfg, completionHandler: nil)
        } else {
            NSWorkspace.shared.open(pkgURL)
        }
    }

    func quitAppForInstaller() {
        UserDefaults.standard.synchronize()
        Self.dismissBlockingModalsForTermination()
        NSApp.terminate(nil)
    }

    @MainActor static func dismissBlockingModalsForTermination() {
        AppCoordinator.shared.closeSettingsWindow()
        for vc in AppCoordinator.shared.viewers {
            vc.model.showSettings = false
            vc.model.showExport = false
            vc.model.showBatch = false
            vc.model.showHelp = false
            vc.model.error = nil
            vc.model.cancelTrashConfirmation()
        }
        if NSApp.modalWindow != nil {
            NSApp.abortModal()
        }
        for win in NSApp.windows {
            for sheet in win.sheets {
                win.endSheet(sheet, returnCode: .cancel)
                sheet.orderOut(nil)
            }
            if let attached = win.attachedSheet {
                win.endSheet(attached, returnCode: .cancel)
                attached.orderOut(nil)
            }
        }
    }

    // MARK: - Version & Release Note Parsing

    nonisolated static func parseSHA256Manifest(_ text: String, assetName: String) -> String {
        let target = assetName.lowercased()
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            let parts = line.split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count == 2 else { continue }
            let name = parts[1].trimmingCharacters(in: .whitespaces).drop(while: { $0 == "*" })
            if name.lowercased() == target {
                return normalizeSHA256(String(parts[0]))
            }
        }
        return ""
    }

    private nonisolated static func fetchSHA256Sums(tag: String) async -> String {
        let safeTag = tag.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? ""
        guard !safeTag.isEmpty,
              let url = URL(string: "https://github.com/\(Self.repo)/releases/download/\(safeTag)/SHA256SUMS.txt") else {
            return ""
        }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8.0)
        req.setValue("WhiteSee-Updater", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            return ""
        }
        return String(decoding: data.prefix(65_536), as: UTF8.self)
    }

    nonisolated static func isNewer(remote: String, current: String) -> Bool {
        let a = parseSemver(remote), b = parseSemver(current)
        let n = max(a.core.count, b.core.count)
        for i in 0..<n {
            let av = i < a.core.count ? a.core[i] : 0
            let bv = i < b.core.count ? b.core[i] : 0
            if av != bv { return av > bv }
        }
        if a.pre.isEmpty != b.pre.isEmpty {
            return a.pre.isEmpty // release > prerelease
        }
        let pn = max(a.pre.count, b.pre.count)
        for i in 0..<pn {
            if i >= a.pre.count { return false }
            if i >= b.pre.count { return true }
            let ap = a.pre[i], bp = b.pre[i]
            if ap == bp { continue }
            let ai = Int(ap), bi = Int(bp)
            switch (ai, bi) {
            case let (.some(x), .some(y)): return x > y
            case (.some, .none): return false
            case (.none, .some): return true
            case (.none, .none): return ap > bp
            }
        }
        return false
    }

    nonisolated static func parseSemver(_ text: String) -> (core: [Int], pre: [String]) {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasPrefix("v") || s.hasPrefix("V") { s.removeFirst() }
        if let plus = s.firstIndex(of: "+") { s = String(s[..<plus]) }
        let coreStr: String
        let preStr: String
        if let dash = s.firstIndex(of: "-") {
            coreStr = String(s[..<dash])
            preStr = String(s[s.index(after: dash)...])
        } else {
            coreStr = s
            preStr = ""
        }
        let core = coreStr.split(separator: ".").compactMap { Int($0.filter(\.isNumber)) }
        let pre = preStr.isEmpty ? [] : preStr.split(separator: ".").map { $0.lowercased() }
        return (core.isEmpty ? [0] : core, pre)
    }

    nonisolated static func parseVersion(_ text: String) -> [Int] {
        parseSemver(text).core
    }

    private nonisolated static func firstCapture(_ text: String, pattern: String, options: NSRegularExpression.Options = []) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges > 1,
              let captureRange = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[captureRange])
    }

    private nonisolated static func regexReplace(_ text: String, pattern: String, with replacement: String, options: NSRegularExpression.Options = []) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return text }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: replacement)
    }

    private nonisolated static func decodeEntities(_ text: String) -> String {
        text.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")
    }

    private nonisolated static func formatLines(_ text: String) -> String {
        var out: [String] = []
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        for rawLine in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                if let last = out.last, !last.isEmpty { out.append("") }
                continue
            }
            if line.contains("Download based on your OS")
                || line.contains("选择对应系统直接下载")
                || line.contains("Windows Setup x64")
                || line.contains("Windows Portable x64")
                || line.contains("macOS DMG")
                || line.contains("macOS PKG") {
                break
            }
            line = regexReplace(line, pattern: #"^#{1,6}\s+"#, with: "")
            line = regexReplace(line, pattern: #"\*\*(.*?)\*\*"#, with: "$1")
            line = regexReplace(line, pattern: #"^\s*[-*+]\s+"#, with: "• ")
            out.append(line)
        }
        while out.last?.isEmpty == true { out.removeLast() }
        return out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated static func cleanReleaseNotes(_ rawBody: String, tag: String) -> String {
        let raw = rawBody.trimmingCharacters(in: .whitespacesAndNewlines)
        if !raw.isEmpty {
            if let marked = firstCapture(raw, pattern: #"<!--\s*WHITESEE_CHANGELOG_START\s*-->([\s\S]*?)<!--\s*WHITESEE_CHANGELOG_END\s*-->"#, options: [.caseInsensitive]) {
                let plain = decodeEntities(regexReplace(marked, pattern: #"<[^>]+>"#, with: ""))
                let cleaned = formatLines(plain)
                if !cleaned.isEmpty { return cleaned }
            }
            let noTable = regexReplace(raw, pattern: #"<table[\s\S]*?</table>"#, with: "\n", options: [.caseInsensitive])
            let withBreaks = regexReplace(noTable, pattern: #"(?i)<br\s*/?>|</li>|</p>|</h[1-6]>"#, with: "\n")
            let withBullets = regexReplace(withBreaks, pattern: #"(?i)<li[^>]*>"#, with: "• ")
            let plain = decodeEntities(regexReplace(withBullets, pattern: #"<[^>]+>"#, with: ""))
            let candidate: String
            if let section = firstCapture(plain, pattern: #"(?:本次更新内容[^\n]*\n)([\s\S]+)"#) {
                candidate = section
            } else {
                candidate = plain
            }
            let cleaned = formatLines(candidate)
            if !cleaned.isEmpty { return cleaned }
        }
        return "WhiteSee \(tag) 更新已发布。"
    }

    internal nonisolated static func safeReleaseURLs(tag: String, version: String) -> (html: URL, pkg: URL, dmg: URL)? {
        let safeTag = tag.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? ""
        let safeVer = version.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? ""
        guard !safeTag.isEmpty, !safeVer.isEmpty,
              let html = URL(string: "https://github.com/\(Self.repo)/releases/tag/\(safeTag)"),
              let pkg = URL(string: "https://github.com/\(Self.repo)/releases/download/\(safeTag)/WhiteSee-\(safeVer)-macOS-Universal.pkg"),
              let dmg = URL(string: "https://github.com/\(Self.repo)/releases/download/\(safeTag)/WhiteSee-\(safeVer)-macOS-Universal.dmg") else {
            return nil
        }
        return (html, pkg, dmg)
    }

    private func fetchLatestRelease() async throws -> ReleaseInfo? {
        if let apiURL = URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest") {
            var req = URLRequest(url: apiURL)
            req.timeoutInterval = 8
            req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            req.setValue("WhiteSee/\(currentVersion)", forHTTPHeaderField: "User-Agent")
            if let (data, resp) = try? await URLSession.shared.data(for: req),
               let http = resp as? HTTPURLResponse, http.statusCode == 200,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let tag = json["tag_name"] as? String {
                let ver = tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
                guard let fallbacks = Self.safeReleaseURLs(tag: tag, version: ver) else { return nil }
                let rawBody = json["body"] as? String ?? ""
                let notes = Self.cleanReleaseNotes(rawBody, tag: tag)
                let htmlURL = (json["html_url"] as? String).flatMap(URL.init(string:)) ?? fallbacks.html
                var pkgURL = fallbacks.pkg
                var dmgURL = fallbacks.dmg
                var pkgSize: Int64 = 0
                var pkgSHA = ""
                var dmgSize: Int64 = 0
                var dmgSHA = ""
                if let assets = json["assets"] as? [[String: Any]] {
                    for asset in assets {
                        let name = (asset["name"] as? String ?? "").lowercased()
                        let size = (asset["size"] as? NSNumber)?.int64Value ?? 0
                        let sha = Self.normalizeSHA256(asset["digest"] as? String)
                        if let dl = (asset["browser_download_url"] as? String).flatMap(URL.init(string:)) {
                            if name.hasSuffix(".pkg") {
                                pkgURL = dl
                                pkgSize = size
                                pkgSHA = sha
                            } else if name.hasSuffix(".dmg") {
                                dmgURL = dl
                                dmgSize = size
                                dmgSHA = sha
                            }
                        }
                    }
                }
                if pkgSHA.isEmpty || dmgSHA.isEmpty {
                    let sums = await Self.fetchSHA256Sums(tag: tag)
                    if !sums.isEmpty {
                        if pkgSHA.isEmpty { pkgSHA = Self.parseSHA256Manifest(sums, assetName: pkgURL.lastPathComponent) }
                        if dmgSHA.isEmpty { dmgSHA = Self.parseSHA256Manifest(sums, assetName: dmgURL.lastPathComponent) }
                    }
                }
                return ReleaseInfo(
                    version: ver,
                    tag: tag,
                    notes: notes,
                    htmlURL: htmlURL,
                    pkgURL: pkgURL,
                    dmgURL: dmgURL,
                    pkgSize: pkgSize,
                    pkgSHA256: pkgSHA,
                    dmgSize: dmgSize,
                    dmgSHA256: dmgSHA
                )
            }
        }

        // Fallback to web redirect URL when GitHub API rate limit is hit
        guard let webURL = URL(string: "https://github.com/\(Self.repo)/releases/latest") else { return nil }
        var req = URLRequest(url: webURL)
        req.timeoutInterval = 8
        req.setValue("WhiteSee/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let finalURL = resp.url,
              let range = finalURL.path.range(of: "/releases/tag/") else { return nil }
        let tag = String(finalURL.path[range.upperBound...])
        let ver = tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
        let bodyHTML = String(decoding: data.prefix(256_000), as: UTF8.self)
        let frag = Self.firstCapture(
            bodyHTML,
            pattern: #"<div[^>]*class="[^"]*markdown-body[^"]*"[^>]*>([\s\S]*?)(?:<h[1-6][^>]*>\s*(?:Download based on your OS|安装说明)|</div>\s*</div>)"#,
            options: [.caseInsensitive]
        ) ?? ""
        let notes = Self.cleanReleaseNotes(frag, tag: tag)
        guard let fallbacks = Self.safeReleaseURLs(tag: tag, version: ver) else { return nil }
        let sums = await Self.fetchSHA256Sums(tag: tag)
        let pkgSHA = Self.parseSHA256Manifest(sums, assetName: fallbacks.pkg.lastPathComponent)
        let dmgSHA = Self.parseSHA256Manifest(sums, assetName: fallbacks.dmg.lastPathComponent)
        return ReleaseInfo(
            version: ver,
            tag: tag,
            notes: notes,
            htmlURL: finalURL,
            pkgURL: fallbacks.pkg,
            dmgURL: fallbacks.dmg,
            pkgSHA256: pkgSHA,
            dmgSHA256: dmgSHA
        )
    }
}

struct UpdateSheetView: View {
    @ObservedObject var checker: UpdateChecker
    @ObservedObject var settings = ViewerSettings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text("WhiteSee 软件更新").font(.title3.bold())
                    Text("当前版本 v\(checker.currentVersion)").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }

            switch checker.state {
            case .idle, .checking:
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("正在检查 GitHub 最新版本…").font(.callout)
                }
                notesBox(UpdateChecker.currentReleaseNotes)
                HStack {
                    Spacer()
                    Button("关闭") { checker.closeWindow() }
                }

            case .upToDate(let ver, let notes):
                Label("当前已是最新版本（v\(ver)）。", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.headline)
                spentPackagesBanner()
                notesBox(notes)
                HStack {
                    Button("重新检查") { Task { await checker.checkForUpdates(manual: true) } }
                    if let url = URL(string: "https://github.com/\(UpdateChecker.repo)/releases/latest") {
                        Link("打开发布页", destination: url).font(.callout)
                    }
                    Spacer()
                    Button("关闭") { checker.closeWindow() }.buttonStyle(.borderedProminent)
                }

            case .whatsNew(let ver, let notes):
                Label("WhiteSee 已更新至 v\(ver)", systemImage: "sparkles")
                    .foregroundStyle(Color.accentColor)
                    .font(.headline)
                spentPackagesBanner()
                notesBox(notes)
                HStack {
                    Button("检查更新") { Task { await checker.checkForUpdates(manual: true) } }
                    if let url = URL(string: "https://github.com/\(UpdateChecker.repo)/releases/latest") {
                        Link("发布详情页", destination: url).font(.callout)
                    }
                    Spacer()
                    Button("好") { checker.closeWindow() }.buttonStyle(.borderedProminent)
                }

            case .available(let info):
                VStack(alignment: .leading, spacing: 4) {
                    Text("发现新版本 \(info.tag)").font(.headline).foregroundStyle(Color.accentColor)
                    if let cachedSize = checker.cachedPackageSize, cachedSize > 0 {
                        Text(String(format: "已缓存本地安装包（%.1f MB），本次更新无需重新下载。", Double(cachedSize) / 1_048_576.0))
                            .font(.caption)
                            .foregroundStyle(.green)
                    } else if info.pkgSize > 0 {
                        Text(String(format: "安装包约 %.1f MB · 自动优选最快通道并校验 SHA-256。", Double(info.pkgSize) / 1_048_576.0))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                notesBox(info.notes.isEmpty ? "WhiteSee \(info.tag) 更新已发布。" : info.notes)
                HStack {
                    Button("忽略此版本") { checker.ignore(info.version) }
                    Link("发布详情页", destination: info.htmlURL).font(.callout)
                    Spacer()
                    Button("稍后") { checker.closeWindow() }
                    Button(checker.cachedPackageSize != nil ? "打开安装包 (.pkg)" : "下载安装包 (.pkg)") {
                        checker.downloadAndInstall(info)
                    }
                    .buttonStyle(.borderedProminent)
                }

            case .downloading(let progress, let status):
                VStack(alignment: .leading, spacing: 8) {
                    Text(status.isEmpty ? "正在应用内下载更新… \(Int(progress * 100))%" : status)
                        .font(.callout)
                    if progress > 0 {
                        ProgressView(value: min(1.0, progress))
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .padding(.vertical, 12)
                HStack {
                    Spacer()
                    Button("后台继续") { checker.closeWindow() }
                }

            case .installing(let message):
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(message).font(.callout)
                }
                .padding(.vertical, 14)

            case .readyToInstall(let fileURL, let note):
                VStack(alignment: .leading, spacing: 10) {
                    Label("安装包已就绪，请通过系统安装器安装", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.headline)
                    Text(note).font(.callout)
                    Text(fileURL.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    HStack(spacing: 8) {
                        Button("在访达中显示") {
                            NSWorkspace.shared.activateFileViewerSelecting([fileURL])
                        }
                        Button("删除安装包") {
                            checker.deleteDownloadedPackage(at: fileURL)
                        }
                        .tint(.red)
                        Spacer()
                    }
                }
                HStack(spacing: 8) {
                    Button("退出 WhiteSee") {
                        checker.quitAppForInstaller()
                    }
                    Spacer()
                    Button("稍后") { checker.closeWindow() }
                    Button("打开安装器 (.pkg)") {
                        UpdateChecker.openWithInstallerApp(fileURL)
                    }
                    .buttonStyle(.borderedProminent)
                }

            case .packageDeleted(let msg):
                VStack(alignment: .leading, spacing: 8) {
                    Label("安装包已删除", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.headline)
                    Text(msg).font(.callout)
                }
                HStack {
                    Button("检查更新") { Task { await checker.checkForUpdates(manual: true) } }
                    Spacer()
                    Button("关闭") { checker.closeWindow() }.buttonStyle(.borderedProminent)
                }

            case .failed(let msg):
                Text("检查或下载更新失败：\(msg)").font(.callout).foregroundStyle(.orange)
                notesBox(UpdateChecker.currentReleaseNotes)
                HStack {
                    Button("重试") { Task { await checker.checkForUpdates(manual: true) } }
                    Link("打开发布页手动下载", destination: URL(string: "https://github.com/\(UpdateChecker.repo)/releases/latest")!)
                    Spacer()
                    Button("关闭") { checker.closeWindow() }
                }
            }

            Divider()
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 18) {
                    Toggle("自动检查更新", isOn: $settings.autoCheckUpdates)
                    Toggle("不提示更新", isOn: $settings.suppressUpdatePrompts)
                    Spacer()
                }
                .toggleStyle(.checkbox)
                .font(.callout)
                if settings.suppressUpdatePrompts {
                    Text("已开启「不提示更新」：不会自动弹窗提醒，仍可随时在设置或菜单手动检查更新。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(22)
        .frame(width: 512)
        .preferredColorScheme(settings.theme == "system" ? nil : (settings.theme == "light" ? .light : .dark))
    }

    @ViewBuilder
    private func spentPackagesBanner() -> some View {
        if !checker.spentPackages.isEmpty {
            let totalBytes = checker.spentPackages.reduce(Int64(0)) { $0 + $1.size }
            let totalMB = Double(totalBytes) / 1_048_576.0
            let names = checker.spentPackages.map { $0.url.lastPathComponent }.joined(separator: "、")
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 7) {
                    Image(systemName: "trash.circle.fill")
                        .foregroundStyle(.orange)
                    Text(String(format: "检测到已下载的安装包（共 %.1f MB）", totalMB))
                        .font(.callout.weight(.semibold))
                }
                Text("更新已完成，是否删除安装包以释放空间？\n\(names)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                HStack(spacing: 8) {
                    Button("删除安装包") {
                        checker.deleteSpentPackages()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .controlSize(.small)
                    Button("在访达中显示") {
                        NSWorkspace.shared.activateFileViewerSelecting(checker.spentPackages.map(\.url))
                    }
                    .controlSize(.small)
                    Spacer()
                    Button("暂保留") {
                        checker.dismissSpentPackagesPrompt()
                    }
                    .controlSize(.small)
                }
            }
            .padding(10)
            .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
        } else if let notice = checker.cleanupNotice {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text(notice)
                    .font(.caption)
                Spacer()
            }
            .padding(8)
            .background(Color.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private func notesBox(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("本次更新内容").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ScrollView {
                Text(text)
                    .font(.callout)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 156)
            .padding(10)
            .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
        }
    }
}
