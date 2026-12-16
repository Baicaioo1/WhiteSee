import AppKit
import SwiftUI

@MainActor
final class UpdateChecker: ObservableObject {
    static let shared = UpdateChecker()
    static let repo = "Baicaioo1/WhiteSee"
    nonisolated static let currentReleaseNotes = """
    • 新增双端统一「软件更新」弹窗，自动过滤网页下载表格并清晰展示本次更新内容。
    • 已升级到最新版或检查已是最新时，仍可随时在弹窗内查看当前版本的「本次更新内容」。
    • 设置新增独立「软件更新」侧栏页，支持一键「检查更新…」「查看本次更新内容」及恢复已忽略版本。
    • 更新弹窗与设置双向同步「自动检查更新」与「不提示更新」开关，开启「不提示更新」后不再自动弹窗提醒，仍可随时手动检查。
    • 修复在设置页点击检查更新时被弹窗遮挡的问题，改为独立置前更新窗口。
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
        case readyToInstall(URL)
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    @Published var showUpdateSheet = false
    private var updateWindow: NSWindow?
    private var didRunLaunchCheck = false

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.11.2"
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
        if case .downloading = state {
            if manual { presentWindow() }
            return
        }
        if case .checking = state {
            if manual { presentWindow() }
            return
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

    func downloadAndOpenInstaller(_ info: ReleaseInfo) {
        state = .downloading(0)
        Task {
            do {
                let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
                    ?? FileManager.default.temporaryDirectory
                let dest = downloads.appendingPathComponent(info.pkgURL.lastPathComponent)
                let tmp = dest.appendingPathExtension("part")
                try? FileManager.default.removeItem(at: tmp)

                let (bytes, response) = try await URLSession.shared.bytes(from: info.pkgURL)
                let expected = max(1, response.expectedContentLength)
                FileManager.default.createFile(atPath: tmp.path, contents: nil)
                let handle = try FileHandle(forWritingTo: tmp)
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
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.moveItem(at: tmp, to: dest)
                state = .readyToInstall(dest)
                NSWorkspace.shared.open(dest)
            } catch {
                state = .failed(error.localizedDescription)
            }
        }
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
                    Link("打开发布页", destination: URL(string: "https://github.com/\(UpdateChecker.repo)/releases/latest")!).font(.callout)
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
                    Link("发布详情页", destination: URL(string: "https://github.com/\(UpdateChecker.repo)/releases/latest")!).font(.callout)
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
                    Button("下载安装包 (.pkg)") { checker.downloadAndOpenInstaller(info) }
                        .buttonStyle(.borderedProminent)
                }

            case .downloading(let progress):
                VStack(alignment: .leading, spacing: 8) {
                    Text("正在下载安装包到“下载”文件夹… \(Int(progress * 100))%").font(.callout)
                    ProgressView(value: progress)
                }
                .padding(.vertical, 12)
                HStack {
                    Spacer()
                    Button("隐藏窗口") { checker.closeWindow() }
                }

            case .readyToInstall(let fileURL):
                VStack(alignment: .leading, spacing: 10) {
                    Label("安装包已就绪并启动安装向导：", systemImage: "arrow.down.circle.fill").foregroundStyle(.green)
                    Text(fileURL.path).font(.caption).foregroundStyle(.secondary)
                    Text("按安装向导完成覆盖升级后重新打开 WhiteSee 即可（偏好设置会保留）。").font(.callout)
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
