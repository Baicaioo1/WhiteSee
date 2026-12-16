import AppKit
import SwiftUI

@MainActor
final class UpdateChecker: ObservableObject {
    static let shared = UpdateChecker()
    static let repo = "Baicaioo1/WhiteSee"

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
        case upToDate(String)
        case available(ReleaseInfo)
        case downloading(Double)
        case readyToInstall(URL)
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    @Published var showUpdateSheet = false
    private var ignoredVersion: String {
        get { UserDefaults.standard.string(forKey: "ignoredUpdateVersion") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "ignoredUpdateVersion") }
    }

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.11.0"
    }

    func checkOnLaunchIfNeeded() {
        guard ViewerSettings.shared.autoCheckUpdates else { return }
        Task {
            try? await Task.sleep(for: .seconds(3.5))
            await checkForUpdates(manual: false)
        }
    }

    func checkForUpdates(manual: Bool) async {
        guard case .downloading = state else {
            state = .checking
            if manual { showUpdateSheet = true }
            do {
                if let info = try await fetchLatestRelease() {
                    if Self.isNewer(remote: info.version, current: currentVersion) {
                        state = .available(info)
                        if manual || info.version != ignoredVersion {
                            showUpdateSheet = true
                        }
                    } else {
                        state = .upToDate(currentVersion)
                    }
                } else {
                    state = .upToDate(currentVersion)
                }
            } catch {
                state = .failed(error.localizedDescription)
            }
            return
        }
    }

    func ignore(_ version: String) {
        ignoredVersion = version
        showUpdateSheet = false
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
                let notes = (json["body"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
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
        let (_, resp) = try await URLSession.shared.data(for: req)
        guard let finalURL = resp.url,
              let range = finalURL.path.range(of: "/releases/tag/") else { return nil }
        let tag = String(finalURL.path[range.upperBound...])
        let ver = tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
        return ReleaseInfo(
            version: ver,
            tag: tag,
            notes: "发现新版本 \(tag)，可点击下方按钮自动下载通用安装包。",
            htmlURL: finalURL,
            pkgURL: URL(string: "https://github.com/\(Self.repo)/releases/download/\(tag)/WhiteSee-\(ver)-macOS-Universal.pkg")!,
            dmgURL: URL(string: "https://github.com/\(Self.repo)/releases/download/\(tag)/WhiteSee-\(ver)-macOS-Universal.dmg")!
        )
    }
}

struct UpdateSheetView: View {
    @ObservedObject var checker: UpdateChecker

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 4) {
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
                .padding(.vertical, 12)

            case .upToDate(let ver):
                Label("当前已是最新版本（v\(ver)）。", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .padding(.vertical, 12)

            case .available(let info):
                Text("发现新版本 \(info.tag)").font(.headline).foregroundStyle(Color.accentColor)
                ScrollView {
                    Text(info.notes.isEmpty ? "WhiteSee \(info.tag) 更新已发布。" : info.notes)
                        .font(.callout)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 150)
                .padding(10)
                .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))

                HStack {
                    Button("忽略此版本") { checker.ignore(info.version) }
                    Link("发布详情页", destination: info.htmlURL).font(.callout)
                    Spacer()
                    Button("稍后") { checker.showUpdateSheet = false }
                    Button("下载安装包 (.pkg)") { checker.downloadAndOpenInstaller(info) }
                        .buttonStyle(.borderedProminent)
                }

            case .downloading(let progress):
                VStack(alignment: .leading, spacing: 8) {
                    Text("正在下载安装包到“下载”文件夹… \(Int(progress * 100))%").font(.callout)
                    ProgressView(value: progress)
                }
                .padding(.vertical, 10)

            case .readyToInstall(let fileURL):
                VStack(alignment: .leading, spacing: 10) {
                    Label("安装包已就绪并启动安装向导：", systemImage: "arrow.down.circle.fill").foregroundStyle(.green)
                    Text(fileURL.path).font(.caption).foregroundStyle(.secondary)
                    Text("按安装向导完成覆盖升级后重新打开 WhiteSee 即可（偏好设置会保留）。").font(.callout)
                }
                HStack {
                    Spacer()
                    Button("重新打开安装包") { NSWorkspace.shared.open(fileURL) }
                    Button("好") { checker.showUpdateSheet = false }.buttonStyle(.borderedProminent)
                }

            case .failed(let msg):
                Text("检查或下载更新失败：\(msg)").font(.callout).foregroundStyle(.orange)
                HStack {
                    Link("打开发布页手动下载", destination: URL(string: "https://github.com/\(UpdateChecker.repo)/releases/latest")!)
                    Spacer()
                    Button("关闭") { checker.showUpdateSheet = false }
                }
            }
        }
        .padding(24)
        .frame(width: 470)
    }
}
