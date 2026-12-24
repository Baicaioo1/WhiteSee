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
    static let repo = "Baicaioo1/WhiteSee"
    nonisolated static let pendingUpdatedKey = "pendingJustUpdatedVersion"
    nonisolated static let cacheMetaName = "cache_meta.json"
    nonisolated private static let mirrorPrefixes: [(label: String, prefix: String)] = [
        ("加速节点 HK", "https://hk.gh-proxy.org/"),
        ("加速节点 1", "https://gh-proxy.org/"),
        ("加速节点 2", "https://ghproxy.net/"),
    ]

    nonisolated static let currentReleaseNotes = """
    • 修复 Windows 端视频与实况照片（Live Photo）无法正常播放（静态抽动）及后续工具栏点击失效：移除破坏无边框透明窗体合成与命中的原生 QVideoWidget，回归纯 QVideoSink → ImageCanvas 管线，补齐帧旋转/镜像校正及 10-bit HEVC 自动兼容转码。
    • 修复 Windows 端视频页面无法自适应缩放：视频在智能适应、铺满画布、窗口缩放、全屏及分辨率切换时均可平滑自适应视口。
    • macOS 更新脚本安全加固（移除 /tmp 固定日志与 open -n）、修复 Xcode 27.3 / Swift 6.4 编译兼容性并新增本机 Universal 打包上传脚本。
    """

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
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var cachedPackageSize: Int64?
    @Published var showUpdateSheet = false
    private var updateWindow: NSWindow?
    private var didRunLaunchCheck = false

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.11.22"
    }

    func presentWindow() {
        showUpdateSheet = true
        if updateWindow == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 512, height: 500),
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

        Task.detached(priority: .utility) {
            Self.cleanupObsoleteCache(currentVersion: curVer)
        }

        let lastSeen = settings.lastSeenVersion
        let upgraded = !lastSeen.isEmpty && Self.isNewer(remote: curVer, current: lastSeen)
        if lastSeen != curVer {
            settings.lastSeenVersion = curVer
        }
        if justUpdated || (upgraded && !settings.suppressUpdatePrompts) {
            Task {
                try? await Task.sleep(for: .milliseconds(justUpdated ? 550 : 1200))
                if justUpdated || !ViewerSettings.shared.suppressUpdatePrompts {
                    NSApp.activate(ignoringOtherApps: true)
                    showCurrentReleaseNotes()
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
                    Task.detached(priority: .utility) {
                        Self.cleanupObsoleteCache(currentVersion: curVer)
                    }
                    let notes = (info.version == currentVersion && !info.notes.isEmpty) ? info.notes : Self.currentReleaseNotes
                    state = .upToDate(currentVersion, notes)
                }
            } else {
                let curVer = currentVersion
                Task.detached(priority: .utility) {
                    Self.cleanupObsoleteCache(currentVersion: curVer)
                }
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
        state = .downloading(0, "正在校验本地缓存安装包…")
        Task {
            do {
                let cacheDir = Self.defaultCacheDir()
                let stageDir = FileManager.default.temporaryDirectory.appendingPathComponent("WhiteSeeUpdate", isDirectory: true)
                try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
                try? FileManager.default.createDirectory(at: stageDir, withIntermediateDirectories: true)
                let assetName = info.pkgURL.lastPathComponent
                let pkgDest = cacheDir.appendingPathComponent(assetName)

                let cachedHit = await Task.detached(priority: .userInitiated) { () -> URL? in
                    Self.cleanupObsoleteCache(keepVersion: info.version, in: cacheDir)
                    return Self.findCachedPackage(
                        version: info.version,
                        assetName: assetName,
                        expectedSize: info.pkgSize,
                        expectedSHA256: info.pkgSHA256,
                        in: cacheDir
                    )
                }.value

                if cachedHit == nil {
                    state = .downloading(0, "正在优选最快的 GitHub 下载通道…")
                    try await Self.downloadPackageAccelerated(
                        info: info,
                        dest: pkgDest,
                        cacheDir: cacheDir
                    ) { [weak self] prog, statusText in
                        Task { @MainActor in
                            self?.state = .downloading(prog, statusText)
                        }
                    }
                    cachedPackageSize = (try? FileManager.default.attributesOfItem(atPath: pkgDest.path)[.size] as? NSNumber)?.int64Value
                } else {
                    cachedPackageSize = (try? FileManager.default.attributesOfItem(atPath: pkgDest.path)[.size] as? NSNumber)?.int64Value
                    state = .installing("已命中本地缓存安装包，正在校验并解压…")
                }

                state = .installing("正在解压并校验新版应用签名…")
                let extractedApp = try await Task.detached(priority: .userInitiated) {
                    try Self.extractApp(from: pkgDest, stageDir: stageDir)
                }.value

                let currentApp = Bundle.main.bundleURL.standardizedFileURL
                let strategy = await Task.detached(priority: .userInitiated) {
                    Self.replacementStrategy(for: currentApp)
                }.value

                UserDefaults.standard.set(info.version, forKey: Self.pendingUpdatedKey)

                switch strategy {
                case .directWritable:
                    state = .installing("正在应用内替换并自动重启 WhiteSee…")
                    let pid = ProcessInfo.processInfo.processIdentifier
                    try await Task.detached(priority: .userInitiated) {
                        try Self.launchDirectSwap(
                            oldPID: pid,
                            newApp: extractedApp,
                            targetApp: currentApp,
                            stageDir: stageDir,
                            cacheDir: cacheDir
                        )
                    }.value
                    terminateForUpdate()

                case .adminPackage:
                    state = .installing("请在系统弹窗中输入管理员密码以自动替换并重启…")
                    let pid = ProcessInfo.processInfo.processIdentifier
                    let uid = getuid()
                    let ok = await Task.detached(priority: .userInitiated) {
                        Self.launchAdminInstall(
                            oldPID: pid,
                            userID: uid,
                            newApp: extractedApp,
                            targetApp: currentApp,
                            pkgURL: pkgDest,
                            stageDir: stageDir,
                            cacheDir: cacheDir
                        )
                    }.value
                    if ok {
                        state = .installing("授权已通过，正在自动替换并重启 WhiteSee…")
                        terminateForUpdate()
                    } else {
                        state = .readyToInstall(
                            pkgDest,
                            "已取消系统授权。安装包已保留在本地缓存，下次点击更新可直接安装，无需重新下载；你也可以点击下方按钮直接打开安装器。"
                        )
                        Self.openWithInstallerApp(pkgDest)
                    }

                case .manualOnly(let reason):
                    state = .readyToInstall(
                        pkgDest,
                        reason + "（安装包已缓存在本地，下次重试无需重新下载。）"
                    )
                    Self.openWithInstallerApp(pkgDest)
                }
            } catch {
                state = .failed(error.localizedDescription)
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
        guard !metaSHA.isEmpty, (expSHA.isEmpty || metaSHA == expSHA) else { return nil }
        guard hasValidPkgHeader(dest),
              let actualSHA = try? sha256Hex(of: dest),
              actualSHA == metaSHA,
              (expSHA.isEmpty || actualSHA == expSHA) else {
            return nil
        }
        return dest
    }

    nonisolated static func cleanupObsoleteCache(
        keepVersion: String? = nil,
        currentVersion: String? = nil,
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

    private nonisolated static func downloadPackageAccelerated(
        info: ReleaseInfo,
        dest: URL,
        cacheDir: URL,
        onProgress: @escaping @Sendable (Double, String) -> Void
    ) async throws {
        let expSHA = normalizeSHA256(info.pkgSHA256)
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
                        var req = URLRequest(url: route.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60.0)
                        req.setValue("WhiteSee-Updater", forHTTPHeaderField: "User-Agent")
                        let (tempDownloaded, _) = try await URLSession.shared.download(for: req)
                        try fm.moveItem(at: tempDownloaded, to: tmpURL)
                    }
                } else {
                    var req = URLRequest(url: route.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60.0)
                    req.setValue("WhiteSee-Updater", forHTTPHeaderField: "User-Agent")
                    let (tempDownloaded, _) = try await URLSession.shared.download(for: req)
                    try fm.moveItem(at: tempDownloaded, to: tmpURL)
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
                if !expSHA.isEmpty && actualSHA != expSHA {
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

    // MARK: - Replacement & Deadlock-Free Detached Install

    private enum ReplacementStrategy {
        case directWritable
        case adminPackage
        case manualOnly(String)
    }

    private nonisolated static func replacementStrategy(for currentApp: URL) -> ReplacementStrategy {
        let path = currentApp.path
        if currentApp.pathExtension.lowercased() != "app" {
            return .manualOnly("当前以命令行/开发模式运行，已为你打开安装包。")
        }
        if path.hasPrefix("/Volumes/") || path.contains("/AppTranslocation/") {
            return .manualOnly("当前从只读磁盘映像或临时隔离路径运行，需通过安装器完成更新。")
        }
        let fm = FileManager.default
        let parent = currentApp.deletingLastPathComponent()
        if fm.isWritableFile(atPath: path) && fm.isWritableFile(atPath: parent.path) {
            return .directWritable
        }
        return .adminPackage
    }

    private nonisolated static func runCommand(_ executable: String, _ args: [String]) -> (status: Int32, stdout: String, stderr: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        do {
            try process.run()
        } catch {
            return (-1, "", error.localizedDescription)
        }
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (
            process.terminationStatus,
            String(data: outData, encoding: .utf8) ?? "",
            String(data: errData, encoding: .utf8) ?? ""
        )
    }

    private nonisolated static func runDetachedAdminScript(_ scriptURL: URL) -> Bool {
        // Critical: redirect stdin/stdout/stderr to nullDevice both in osascript AND inside the shell command,
        // so AppleScript returns immediately upon auth instead of deadlocking while waiting for oldPID to exit.
        let shellCmd = "(/usr/bin/nohup /bin/sh \(shellQuote(scriptURL.path)) </dev/null >/dev/null 2>&1 &)"
        let appleScript = "do shell script \"\(appleScriptQuote(shellCmd))\" with administrator privileges"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", appleScript]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }

    private static func openWithInstallerApp(_ pkgURL: URL) {
        let installerURL = URL(fileURLWithPath: "/System/Library/CoreServices/Installer.app")
        if FileManager.default.fileExists(atPath: installerURL.path) {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            NSWorkspace.shared.open([pkgURL], withApplicationAt: installerURL, configuration: cfg, completionHandler: nil)
        } else {
            NSWorkspace.shared.open(pkgURL)
        }
    }

    private nonisolated static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private nonisolated static func appleScriptQuote(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    private nonisolated static func extractApp(from pkgURL: URL, stageDir: URL) throws -> URL {
        let fm = FileManager.default
        let expanded = stageDir.appendingPathComponent("expanded", isDirectory: true)
        try? fm.removeItem(at: expanded)
        let res = runCommand("/usr/sbin/pkgutil", ["--expand-full", pkgURL.path, expanded.path])
        guard res.status == 0 else {
            throw NSError(domain: "WhiteSeeUpdate", code: 1, userInfo: [NSLocalizedDescriptionKey: "解压安装包失败：\(res.stderr)"])
        }
        var foundApp: URL?
        if let enumerator = fm.enumerator(at: expanded, includingPropertiesForKeys: nil) {
            while let item = enumerator.nextObject() as? URL {
                if item.lastPathComponent == "WhiteSee.app" {
                    let bin = item.appendingPathComponent("Contents/MacOS/WhiteSee")
                    let plist = item.appendingPathComponent("Contents/Info.plist")
                    let info = NSDictionary(contentsOf: plist) as? [String: Any]
                    let bid = info?["CFBundleIdentifier"] as? String
                    if fm.fileExists(atPath: bin.path) && bid == "local.baicai.yinglan" {
                        foundApp = item
                        break
                    }
                    enumerator.skipDescendants()
                }
            }
        }
        guard let appURL = foundApp else {
            throw NSError(domain: "WhiteSeeUpdate", code: 2, userInfo: [NSLocalizedDescriptionKey: "安装包校验失败：未找到有效的 WhiteSee.app"])
        }
        let verify = runCommand("/usr/bin/codesign", ["--verify", "--strict", appURL.path])
        guard verify.status == 0 else {
            throw NSError(domain: "WhiteSeeUpdate", code: 3, userInfo: [NSLocalizedDescriptionKey: "新版应用签名校验失败：\(verify.stderr)"])
        }
        _ = runCommand("/usr/bin/xattr", ["-dr", "com.apple.quarantine", appURL.path])
        return appURL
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

    private func terminateForUpdate() {
        UserDefaults.standard.synchronize()
        Self.dismissBlockingModalsForTermination()
        AppCoordinator.shared.closeSettingsWindow()
        let keepWinNumber = updateWindow?.windowNumber
        // Wait briefly for attached SwiftUI sheets to tear down so AppKit won't cancel NSApp.terminate.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            Self.dismissBlockingModalsForTermination()
            AppCoordinator.shared.closeSettingsWindow()
            for win in NSApp.windows where win.windowNumber != keepWinNumber {
                win.orderOut(nil)
            }
            NSApp.terminate(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                exit(0)
            }
        }
    }

    internal nonisolated static func buildDirectSwapScript(
        oldPID: Int32,
        newApp: URL,
        targetApp: URL,
        backupApp: URL,
        stageDir: URL,
        cacheDir: URL
    ) -> String {
        """
        #!/bin/sh
        LOG_DIR="$(dirname "$CACHE_DIR")"
        mkdir -p "$LOG_DIR" 2>/dev/null || true
        LOG="$LOG_DIR/last-update-user.log"
        [ -L "$LOG" ] && rm -f "$LOG" 2>/dev/null || true
        exec </dev/null >"$LOG" 2>&1
        PID=\(oldPID)
        NEW_APP=\(shellQuote(newApp.path))
        TARGET=\(shellQuote(targetApp.path))
        BACKUP=\(shellQuote(backupApp.path))
        STAGE=\(shellQuote(stageDir.path))
        CACHE_DIR=\(shellQuote(cacheDir.path))
        LSREG='/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister'
        i=0
        while kill -0 "$PID" 2>/dev/null; do
          i=$((i + 1))
          [ "$i" -ge 20 ] && break
          sleep 0.2
        done
        if kill -0 "$PID" 2>/dev/null; then
          kill -TERM "$PID" 2>/dev/null || true
          j=0
          while kill -0 "$PID" 2>/dev/null; do
            j=$((j + 1))
            [ "$j" -ge 15 ] && break
            sleep 0.2
          done
        fi
        if kill -0 "$PID" 2>/dev/null; then
          kill -KILL "$PID" 2>/dev/null || true
          sleep 0.3
        fi
        rm -rf "$BACKUP" 2>/dev/null || true
        if [ -d "$TARGET" ]; then
          mv "$TARGET" "$BACKUP" || exit 1
        fi
        if mv "$NEW_APP" "$TARGET"; then
          rm -rf "$BACKUP" 2>/dev/null || true
          /usr/bin/xattr -dr com.apple.quarantine "$TARGET" 2>/dev/null || true
          [ -x "$LSREG" ] && "$LSREG" -f "$TARGET" >/dev/null 2>&1 || true
          rm -rf "$CACHE_DIR" "$STAGE" 2>/dev/null || true
          /usr/bin/open "$TARGET" --args --whitesee-updated
        else
          [ -d "$BACKUP" ] && mv "$BACKUP" "$TARGET"
          exit 1
        fi
        """
    }

    internal nonisolated static func buildAdminInstallScript(
        oldPID: Int32,
        userID: uid_t,
        newApp: URL,
        targetApp: URL,
        backupApp: URL,
        pkgURL: URL,
        stageDir: URL,
        cacheDir: URL
    ) -> String {
        """
        #!/bin/sh
        LOG_DIR="$(dirname "$CACHE_DIR")"
        mkdir -p "$LOG_DIR" 2>/dev/null || true
        LOG="$LOG_DIR/last-update-admin.log"
        [ -L "$LOG" ] && rm -f "$LOG" 2>/dev/null || true
        exec </dev/null >"$LOG" 2>&1
        PID=\(oldPID)
        USER_ID=\(userID)
        USER_NAME=$(/usr/bin/id -un "$USER_ID" 2>/dev/null || /usr/bin/stat -f %Su /dev/console)
        NEW_APP=\(shellQuote(newApp.path))
        TARGET=\(shellQuote(targetApp.path))
        BACKUP=\(shellQuote(backupApp.path))
        PKG=\(shellQuote(pkgURL.path))
        STAGE=\(shellQuote(stageDir.path))
        CACHE_DIR=\(shellQuote(cacheDir.path))
        LSREG='/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister'

        relaunch_as_user() {
          if [ -n "$USER_NAME" ] && [ "$USER_NAME" != "root" ]; then
            /bin/launchctl asuser "$USER_ID" /usr/bin/sudo -H -u "$USER_NAME" "$@" && return 0
          fi
          /bin/launchctl asuser "$USER_ID" /usr/bin/sudo -H -u "#$USER_ID" "$@" && return 0
          /bin/launchctl asuser "$USER_ID" "$@"
        }

        i=0
        while kill -0 "$PID" 2>/dev/null; do
          i=$((i + 1))
          [ "$i" -ge 20 ] && break
          sleep 0.2
        done
        if kill -0 "$PID" 2>/dev/null; then
          kill -TERM "$PID" 2>/dev/null || true
          j=0
          while kill -0 "$PID" 2>/dev/null; do
            j=$((j + 1))
            [ "$j" -ge 15 ] && break
            sleep 0.2
          done
        fi
        if kill -0 "$PID" 2>/dev/null; then
          kill -KILL "$PID" 2>/dev/null || true
          sleep 0.3
        fi

        # Prefer direct elevated atomic swap (and hand ownership to user so future updates need no password).
        rm -rf "$BACKUP" 2>/dev/null || true
        if [ -d "$NEW_APP" ] && [ -d "$TARGET" ]; then
          if mv "$TARGET" "$BACKUP"; then
            if mv "$NEW_APP" "$TARGET"; then
              /usr/sbin/chown -R "$USER_ID:staff" "$TARGET" 2>/dev/null || true
              /usr/sbin/chown "$USER_ID:staff" "$LOG" 2>/dev/null || true
              /usr/bin/xattr -dr com.apple.quarantine "$TARGET" 2>/dev/null || true
              [ -x "$LSREG" ] && relaunch_as_user "$LSREG" -f "$TARGET" >/dev/null 2>&1 || true
              rm -rf "$BACKUP" "$CACHE_DIR" "$STAGE" 2>/dev/null || true
              relaunch_as_user /usr/bin/open "$TARGET" --args --whitesee-updated
              exit 0
            else
              mv "$BACKUP" "$TARGET" 2>/dev/null || true
            fi
          fi
        fi

        # Fallback: install package via system installer CLI.
        if /usr/sbin/installer -pkg "$PKG" -target /; then
          /usr/sbin/chown -R "$USER_ID:staff" /Applications/WhiteSee.app 2>/dev/null || true
          /usr/sbin/chown "$USER_ID:staff" "$LOG" 2>/dev/null || true
          /usr/bin/xattr -dr com.apple.quarantine /Applications/WhiteSee.app 2>/dev/null || true
          [ -x "$LSREG" ] && relaunch_as_user "$LSREG" -f /Applications/WhiteSee.app >/dev/null 2>&1 || true
          rm -rf "$CACHE_DIR" "$STAGE" 2>/dev/null || true
          relaunch_as_user /usr/bin/open /Applications/WhiteSee.app --args --whitesee-updated
          exit 0
        fi

        # Last resort: keep cached pkg intact and explicitly open Installer.app (never Finder).
        rm -rf "$STAGE" 2>/dev/null || true
        if ! relaunch_as_user /usr/bin/open -b com.apple.installer "$PKG" 2>/dev/null; then
          relaunch_as_user /usr/bin/open "$PKG"
        fi
        """
    }

    private nonisolated static func launchDirectSwap(
        oldPID: Int32,
        newApp: URL,
        targetApp: URL,
        stageDir: URL,
        cacheDir: URL
    ) throws {
        let backupApp = targetApp.deletingLastPathComponent().appendingPathComponent(".WhiteSee-old-\(oldPID).app")
        let scriptURL = stageDir.appendingPathComponent("apply_update.sh")
        let script = buildDirectSwapScript(
            oldPID: oldPID,
            newApp: newApp,
            targetApp: targetApp,
            backupApp: backupApp,
            stageDir: stageDir,
            cacheDir: cacheDir
        )
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = [scriptURL.path]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
    }

    private nonisolated static func launchAdminInstall(
        oldPID: Int32,
        userID: uid_t,
        newApp: URL,
        targetApp: URL,
        pkgURL: URL,
        stageDir: URL,
        cacheDir: URL
    ) -> Bool {
        let backupApp = targetApp.deletingLastPathComponent().appendingPathComponent(".WhiteSee-old-\(oldPID).app")
        let scriptURL = stageDir.appendingPathComponent("apply_admin_update.sh")
        let script = buildAdminInstallScript(
            oldPID: oldPID,
            userID: userID,
            newApp: newApp,
            targetApp: targetApp,
            backupApp: backupApp,
            pkgURL: pkgURL,
            stageDir: stageDir,
            cacheDir: cacheDir
        )
        do {
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        } catch {
            return false
        }
        return runDetachedAdminScript(scriptURL)
    }

    // MARK: - Version & Release Note Parsing

    nonisolated static func isNewer(remote: String, current: String) -> Bool {
        let a = parseVersion(remote), b = parseVersion(current)
        let n = max(a.count, b.count)
        for i in 0..<n {
            let av = i < a.count ? a[i] : 0
            let bv = i < b.count ? b[i] : 0
            if av != bv { return av > bv }
        }
        return false
    }

    nonisolated static func parseVersion(_ text: String) -> [Int] {
        text.split { !$0.isNumber }.compactMap { Int($0) }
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
                let rawBody = json["body"] as? String ?? ""
                let notes = Self.cleanReleaseNotes(rawBody, tag: tag)
                let htmlURL = (json["html_url"] as? String).flatMap(URL.init(string:))
                    ?? URL(string: "https://github.com/\(Self.repo)/releases/tag/\(tag)")!
                var pkgURL = URL(string: "https://github.com/\(Self.repo)/releases/download/\(tag)/WhiteSee-\(ver)-macOS-Universal.pkg")!
                var dmgURL = URL(string: "https://github.com/\(Self.repo)/releases/download/\(tag)/WhiteSee-\(ver)-macOS-Universal.dmg")!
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
        return ReleaseInfo(
            version: ver,
            tag: tag,
            notes: notes,
            htmlURL: finalURL,
            pkgURL: URL(string: "https://github.com/\(Self.repo)/releases/download/\(tag)/WhiteSee-\(ver)-macOS-Universal.pkg")!,
            dmgURL: URL(string: "https://github.com/\(Self.repo)/releases/download/\(tag)/WhiteSee-\(ver)-macOS-Universal.dmg")!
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
                    Button(checker.cachedPackageSize != nil ? "直接安装并重启" : "立即更新并重启") {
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
                    Label("待完成安装", systemImage: "arrow.down.circle.fill").foregroundStyle(.orange)
                    Text(note).font(.callout)
                    Text(fileURL.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                HStack {
                    Spacer()
                    Button("打开安装器") {
                        let installer = URL(fileURLWithPath: "/System/Library/CoreServices/Installer.app")
                        if FileManager.default.fileExists(atPath: installer.path) {
                            let cfg = NSWorkspace.OpenConfiguration()
                            cfg.activates = true
                            NSWorkspace.shared.open([fileURL], withApplicationAt: installer, configuration: cfg, completionHandler: nil)
                        } else {
                            NSWorkspace.shared.open(fileURL)
                        }
                    }
                    Button("好") { checker.closeWindow() }.buttonStyle(.borderedProminent)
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
