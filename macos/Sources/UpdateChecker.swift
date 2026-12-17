import AppKit
import SwiftUI

@MainActor
final class UpdateChecker: ObservableObject {
    static let shared = UpdateChecker()
    static let repo = "Baicaioo1/WhiteSee"
    nonisolated static let currentReleaseNotes = """
    • macOS 文件夹实时同步：浏览期间往当前文件夹新增或删除图片/视频时自动同步刷新列表，不打断当前画面与视频播放。
    • macOS 苹果相册风格视频进度条：拖动时自动拉长加高胶片轨道便于精准操控，并在指针上方悬浮当前画面实时缩略图与帧号。
    • macOS 默认打开方式升级为「不同文件夹新建窗口」：同文件夹复用窗口，跨文件夹打开自动新建窗口（可在设置中切换）。
    • 修复 macOS 设置左侧栏偶发变灰无法点击的问题，并全面排查加固实况/视频/PDF/缓存/缩放防闪退隐患。
    • 新增专业视频详情信息（编码、分辨率等级、帧率、码率、色域/HDR/位深、音频流、拍摄设备与 GPS），修复视频右上角详情标题并严格区分各类媒体格式与功能。
    """

    struct ReleaseInfo: Equatable {
        let version: String
        let tag: String
        let notes: String
        let htmlURL: URL
        let pkgURL: URL
        let dmgURL: URL
    }

    enum State: Equatable {
        case idle
        case checking
        case upToDate(String, String)
        case whatsNew(String, String)
        case available(ReleaseInfo)
        case downloading(Double)
        case installing(String)
        case readyToInstall(URL, String)
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    @Published var showUpdateSheet = false
    private var updateWindow: NSWindow?
    private var didRunLaunchCheck = false

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.11.5"
    }

    func presentWindow() {
        showUpdateSheet = true
        if updateWindow == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 500, height: 495),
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
        let lastSeen = settings.lastSeenVersion
        let upgraded = !lastSeen.isEmpty && Self.isNewer(remote: currentVersion, current: lastSeen)
        if lastSeen != currentVersion {
            settings.lastSeenVersion = currentVersion
        }
        if upgraded && !settings.suppressUpdatePrompts {
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                if !ViewerSettings.shared.suppressUpdatePrompts {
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
        if manual { presentWindow() }
        do {
            if let info = try await fetchLatestRelease() {
                if Self.isNewer(remote: info.version, current: currentVersion) {
                    state = .available(info)
                    let settings = ViewerSettings.shared
                    if manual || (!settings.suppressUpdatePrompts && info.version != settings.ignoredUpdateVersion) {
                        presentWindow()
                    }
                } else {
                    let notes = (info.version == currentVersion && !info.notes.isEmpty) ? info.notes : Self.currentReleaseNotes
                    state = .upToDate(currentVersion, notes)
                }
            } else {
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
        state = .downloading(0)
        Task {
            do {
                let stageDir = FileManager.default.temporaryDirectory.appendingPathComponent("WhiteSeeUpdate", isDirectory: true)
                try? FileManager.default.createDirectory(at: stageDir, withIntermediateDirectories: true)
                let pkgDest = stageDir.appendingPathComponent(info.pkgURL.lastPathComponent)
                let partFile = pkgDest.appendingPathExtension("part")
                try? FileManager.default.removeItem(at: partFile)

                let (bytes, response) = try await URLSession.shared.bytes(from: info.pkgURL)
                let expected = max(1, response.expectedContentLength)
                FileManager.default.createFile(atPath: partFile.path, contents: nil)
                let handle = try FileHandle(forWritingTo: partFile)
                defer { try? handle.close() }

                var written: Int64 = 0
                var buffer = Data()
                buffer.reserveCapacity(65536)
                for try await byte in bytes {
                    buffer.append(byte)
                    if buffer.count >= 65536 {
                        try handle.write(contentsOf: buffer)
                        written += Int64(buffer.count)
                        buffer.removeAll(keepingCapacity: true)
                        state = .downloading(min(0.99, Double(written) / Double(expected)))
                    }
                }
                if !buffer.isEmpty {
                    try handle.write(contentsOf: buffer)
                }
                try handle.close()
                try? FileManager.default.removeItem(at: pkgDest)
                try FileManager.default.moveItem(at: partFile, to: pkgDest)

                state = .installing("正在解压并校验新版应用…")
                let extractedApp = try await Task.detached(priority: .userInitiated) {
                    try Self.extractApp(from: pkgDest, stageDir: stageDir)
                }.value

                let currentApp = Bundle.main.bundleURL.standardizedFileURL
                let strategy = await Task.detached(priority: .userInitiated) {
                    Self.replacementStrategy(for: currentApp)
                }.value

                switch strategy {
                case .directWritable:
                    state = .installing("正在应用内替换并自动重启 WhiteSee…")
                    let pid = ProcessInfo.processInfo.processIdentifier
                    try await Task.detached(priority: .userInitiated) {
                        try Self.launchDirectSwap(oldPID: pid, newApp: extractedApp, targetApp: currentApp, stageDir: stageDir)
                    }.value
                    try? await Task.sleep(for: .milliseconds(160))
                    NSApp.terminate(nil)

                case .adminPackage:
                    state = .installing("正在请求系统授权以自动替换并重启…")
                    let pid = ProcessInfo.processInfo.processIdentifier
                    let uid = getuid()
                    let ok = await Task.detached(priority: .userInitiated) {
                        Self.launchAdminInstall(oldPID: pid, userID: uid, pkgURL: pkgDest, stageDir: stageDir)
                    }.value
                    if ok {
                        try? await Task.sleep(for: .milliseconds(160))
                        NSApp.terminate(nil)
                    } else {
                        let manualPkg = try await Task.detached(priority: .userInitiated) {
                            try Self.copyToDownloads(pkgDest, filename: info.pkgURL.lastPathComponent)
                        }.value
                        state = .readyToInstall(manualPkg, "未授予自动替换权限，已为你打开安装向导手动完成更新。")
                        NSWorkspace.shared.open(manualPkg)
                    }

                case .manualOnly(let reason):
                    let manualPkg = try await Task.detached(priority: .userInitiated) {
                        try Self.copyToDownloads(pkgDest, filename: info.pkgURL.lastPathComponent)
                    }.value
                    state = .readyToInstall(manualPkg, reason)
                    NSWorkspace.shared.open(manualPkg)
                }
            } catch {
                state = .failed(error.localizedDescription)
            }
        }
    }

    private enum ReplacementStrategy {
        case directWritable
        case adminPackage
        case manualOnly(String)
    }

    private nonisolated static func replacementStrategy(for currentApp: URL) -> ReplacementStrategy {
        let path = currentApp.path
        if currentApp.pathExtension.lowercased() != "app" {
            return .manualOnly("当前以命令行/开发模式运行，已下载安装包并打开安装向导。")
        }
        if path.hasPrefix("/Volumes/") || path.contains("/AppTranslocation/") {
            return .manualOnly("当前从只读磁盘映像或临时隔离路径运行，需通过安装向导完成更新。")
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
        _ = runCommand("/usr/bin/xattr", ["-dr", "com.apple.quarantine", appURL.path])
        return appURL
    }

    private nonisolated static func launchDirectSwap(oldPID: Int32, newApp: URL, targetApp: URL, stageDir: URL) throws {
        let backupApp = targetApp.deletingLastPathComponent().appendingPathComponent(".WhiteSee-old-\(oldPID).app")
        let scriptURL = stageDir.appendingPathComponent("apply_update.sh")
        let script = """
        #!/bin/sh
        PID=\(oldPID)
        NEW_APP=\(shellQuote(newApp.path))
        TARGET=\(shellQuote(targetApp.path))
        BACKUP=\(shellQuote(backupApp.path))
        STAGE=\(shellQuote(stageDir.path))
        i=0
        while kill -0 "$PID" 2>/dev/null; do
          i=$((i + 1))
          [ "$i" -ge 120 ] && break
          sleep 0.2
        done
        sleep 0.2
        rm -rf "$BACKUP" 2>/dev/null || true
        if [ -d "$TARGET" ]; then
          mv "$TARGET" "$BACKUP" || exit 1
        fi
        if mv "$NEW_APP" "$TARGET"; then
          rm -rf "$BACKUP" 2>/dev/null || true
          /usr/bin/xattr -dr com.apple.quarantine "$TARGET" 2>/dev/null || true
          /usr/bin/open -n "$TARGET"
          rm -rf "$STAGE" 2>/dev/null || true
        else
          [ -d "$BACKUP" ] && mv "$BACKUP" "$TARGET"
          exit 1
        fi
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = [scriptURL.path]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
    }

    private nonisolated static func launchAdminInstall(oldPID: Int32, userID: uid_t, pkgURL: URL, stageDir: URL) -> Bool {
        let scriptURL = stageDir.appendingPathComponent("apply_admin_update.sh")
        let script = """
        #!/bin/sh
        PID=\(oldPID)
        USER_ID=\(userID)
        PKG=\(shellQuote(pkgURL.path))
        STAGE=\(shellQuote(stageDir.path))
        i=0
        while kill -0 "$PID" 2>/dev/null; do
          i=$((i + 1))
          [ "$i" -ge 120 ] && break
          sleep 0.2
        done
        sleep 0.3
        if /usr/sbin/installer -pkg "$PKG" -target /; then
          /usr/bin/xattr -dr com.apple.quarantine /Applications/WhiteSee.app 2>/dev/null || true
          /bin/launchctl asuser "$USER_ID" /usr/bin/open -n /Applications/WhiteSee.app
        else
          /bin/launchctl asuser "$USER_ID" /usr/bin/open "$PKG"
        fi
        rm -rf "$STAGE" 2>/dev/null || true
        """
        do {
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        } catch {
            return false
        }
        let shellCmd = "/bin/sh \(shellQuote(scriptURL.path)) >/dev/null 2>&1 &"
        let appleScript = "do shell script \"\(appleScriptQuote(shellCmd))\" with administrator privileges"
        let res = runCommand("/usr/bin/osascript", ["-e", appleScript])
        return res.status == 0
    }

    private nonisolated static func copyToDownloads(_ pkgURL: URL, filename: String) throws -> URL {
        let fm = FileManager.default
        let downloads = fm.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        let dest = downloads.appendingPathComponent(filename)
        try? fm.removeItem(at: dest)
        try fm.copyItem(at: pkgURL, to: dest)
        return dest
    }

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
            req.timeoutInterval = 10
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
                if let assets = json["assets"] as? [[String: Any]] {
                    for asset in assets {
                        let name = (asset["name"] as? String ?? "").lowercased()
                        if let dl = (asset["browser_download_url"] as? String).flatMap(URL.init(string:)) {
                            if name.hasSuffix(".pkg") { pkgURL = dl }
                            else if name.hasSuffix(".dmg") { dmgURL = dl }
                        }
                    }
                }
                return ReleaseInfo(version: ver, tag: tag, notes: notes, htmlURL: htmlURL, pkgURL: pkgURL, dmgURL: dmgURL)
            }
        }

        // Fallback to web redirect URL when GitHub API rate limit is hit
        guard let webURL = URL(string: "https://github.com/\(Self.repo)/releases/latest") else { return nil }
        var req = URLRequest(url: webURL)
        req.timeoutInterval = 10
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
                Text("发现新版本 \(info.tag)").font(.headline).foregroundStyle(Color.accentColor)
                notesBox(info.notes.isEmpty ? "WhiteSee \(info.tag) 更新已发布。" : info.notes)
                HStack {
                    Button("忽略此版本") { checker.ignore(info.version) }
                    Link("发布详情页", destination: info.htmlURL).font(.callout)
                    Spacer()
                    Button("稍后") { checker.closeWindow() }
                    Button("立即更新并重启") { checker.downloadAndInstall(info) }
                        .buttonStyle(.borderedProminent)
                }

            case .downloading(let progress):
                VStack(alignment: .leading, spacing: 8) {
                    Text("正在应用内下载更新… \(Int(progress * 100))%").font(.callout)
                    ProgressView(value: progress)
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
                    Label("需要手动完成安装向导", systemImage: "arrow.down.circle.fill").foregroundStyle(.orange)
                    Text(note).font(.callout)
                    Text(fileURL.path).font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Spacer()
                    Button("重新打开安装包") { NSWorkspace.shared.open(fileURL) }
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
                    Text("已开启「不提示更新」：不再自动弹窗提醒，仍可随时在设置或菜单手动检查更新。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(22)
        .frame(width: 500)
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
