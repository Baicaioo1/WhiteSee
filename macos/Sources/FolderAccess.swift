import AppKit
import SwiftUI

struct FolderGrant: Codable, Identifiable, Equatable {
    let id: UUID
    var path: String
    var bookmark: Data
    var securityScoped: Bool
    var updatedAt: Date
    var url: URL { URL(fileURLWithPath: path, isDirectory: true) }
    var name: String { url.lastPathComponent.isEmpty ? path : url.lastPathComponent }
}

enum FolderAccessState: Equatable {
    case notChecked, checking, readable, unavailable, needsAuthorization
    var label: String {
        switch self { case .notChecked: return "尚未检查"; case .checking: return "检查中…"; case .readable: return "当前可访问"; case .unavailable: return "目录不存在或磁盘未连接"; case .needsAuthorization: return "无法访问，请重新授权" }
    }
}

@MainActor
final class FolderAccessStore: ObservableObject {
    static let shared = FolderAccessStore()
    static let recordsKey = "folderAccessBookmarks.v1"
    static let onboardingKey = "completedFileAccessOnboarding.v1"
    @Published private(set) var grants: [FolderGrant] = []
    @Published private(set) var states: [UUID: FolderAccessState] = [:]
    @Published var error: String?
    private let defaults: UserDefaults
    private var scopes: [UUID: URL] = [:]
    private var resolved: [UUID: URL] = [:]
    private var checks: [UUID: UUID] = [:]
    private var choosingFolder = false
    private(set) var lastSelectedFolder: URL?
    var needsOnboarding: Bool { !defaults.bool(forKey: Self.onboardingKey) }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.recordsKey), let saved = try? JSONDecoder().decode([FolderGrant].self, from: data) {
            grants = saved
            for grant in saved {
                var stale = false
                var options: URL.BookmarkResolutionOptions = [.withoutUI, .withoutMounting]
                if grant.securityScoped { options.insert(.withSecurityScope) }
                if let url = try? URL(resolvingBookmarkData: grant.bookmark, options: options, relativeTo: nil, bookmarkDataIsStale: &stale) {
                    resolved[grant.id] = url
                    if url.startAccessingSecurityScopedResource() { scopes[grant.id] = url }
                    states[grant.id] = .notChecked
                } else { states[grant.id] = .needsAuthorization }
            }
        }
    }
    deinit { for url in scopes.values { url.stopAccessingSecurityScopedResource() } }

    func completeOnboarding() { defaults.set(true, forKey: Self.onboardingKey) }

    @discardableResult
    func chooseFolders(replacing id: UUID? = nil, initial: URL? = nil) -> URL? {
        guard !choosingFolder else { return nil }
        choosingFolder = true
        defer { choosingFolder = false }
        error = nil
        let panel = NSOpenPanel()
        panel.title = id == nil ? "允许 WhiteSee 访问图片文件夹" : "重新授权图片文件夹"
        panel.message = "请选择你希望浏览的图片文件夹。WhiteSee 会记住所选目录；以后可在“设置 → 文件访问与授权”中重新选择。"
        panel.prompt = "允许访问"
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = false
        panel.allowsMultipleSelection = id == nil
        panel.directoryURL = initial ?? FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK else { return nil }
        var first: URL?
        for url in panel.urls {
            do {
                try rememberSelectedFolder(url, replacing: id)
                if first == nil { first = url }
            } catch { self.error = "无法记住这个文件夹：\(error.localizedDescription)" }
        }
        lastSelectedFolder = first
        return first
    }

    func rememberSelectedFolder(_ url: URL, replacing id: UUID? = nil) throws {
        let started = url.startAccessingSecurityScopedResource()
        let bookmark: Data
        let scoped: Bool
        do {
            bookmark = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: [.isDirectoryKey], relativeTo: nil)
            scoped = true
        } catch {
            do { bookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: [.isDirectoryKey], relativeTo: nil); scoped = false }
            catch { if started { url.stopAccessingSecurityScopedResource() }; throw error }
        }
        let path = url.standardizedFileURL.path
        let existing = grants.first { $0.path == path }
        let recordID = id ?? existing?.id ?? UUID()
        let removed = grants.filter { $0.id == recordID || $0.path == path }
        for record in removed { release(record.id) }
        grants.removeAll { $0.id == recordID || $0.path == path }
        grants.append(FolderGrant(id: recordID, path: path, bookmark: bookmark, securityScoped: scoped, updatedAt: Date()))
        resolved[recordID] = url
        if started { scopes[recordID] = url }
        states[recordID] = .notChecked
        error = nil
        persist()
        checkAccess(recordID)
    }

    func forget(_ id: UUID) {
        release(id); grants.removeAll { $0.id == id }; states.removeValue(forKey: id); persist()
    }
    private func release(_ id: UUID) {
        scopes.removeValue(forKey: id)?.stopAccessingSecurityScopedResource()
        resolved.removeValue(forKey: id); checks.removeValue(forKey: id)
    }
    private func persist() { if let data = try? JSONEncoder().encode(grants) { defaults.set(data, forKey: Self.recordsKey) } }
    func resolvedURL(for id: UUID) -> URL? { resolved[id] ?? grants.first { $0.id == id }?.url }
    func activateRememberedAccess(to url: URL) {
        for grant in grants where Self.contains(folder: resolvedURL(for: grant.id) ?? grant.url, item: url) {
            if scopes[grant.id] == nil, let folder = resolvedURL(for: grant.id), folder.startAccessingSecurityScopedResource() { scopes[grant.id] = folder }
        }
    }
    func checkAccess(_ id: UUID) {
        guard let folder = resolvedURL(for: id) else { return }
        let token = UUID(); checks[id] = token; states[id] = .checking
        Task {
            let state = await Task.detached(priority: .utility) { Self.probe(folder) }.value
            guard checks[id] == token, grants.contains(where: { $0.id == id }) else { return }
            states[id] = state
        }
    }
    func checkAll() { for grant in grants { checkAccess(grant.id) } }
    func reportFailure(for folder: URL, error: Error) {
        for grant in grants where Self.contains(folder: resolvedURL(for: grant.id) ?? grant.url, item: folder) {
            states[grant.id] = Self.isPermissionError(error) ? .needsAuthorization : .unavailable
        }
    }
    nonisolated static func contains(folder: URL, item: URL) -> Bool {
        item.standardizedFileURL.pathComponents.starts(with: folder.standardizedFileURL.pathComponents)
    }
    nonisolated static func isPermissionError(_ error: Error) -> Bool {
        let value = error as NSError
        if value.domain == NSCocoaErrorDomain && [NSFileReadNoPermissionError, NSFileWriteNoPermissionError].contains(value.code) { return true }
        if value.domain == NSPOSIXErrorDomain && [1, 13].contains(value.code) { return true }
        if let underlying = value.userInfo[NSUnderlyingErrorKey] as? NSError, underlying !== value { return isPermissionError(underlying) }
        return false
    }
    nonisolated static func probe(_ folder: URL) -> FolderAccessState {
        do { _ = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [], options: [.skipsHiddenFiles]); return .readable }
        catch { return isPermissionError(error) ? .needsAuthorization : .unavailable }
    }
    func openSystemFileAccessSettings() {
        if let specific = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders"),
           NSWorkspace.shared.open(specific) { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
    }
}

struct FolderAccessSettings: View {
    @ObservedObject var store = FolderAccessStore.shared
    let replayOnboarding: () -> Void
    var body: some View {
        GroupBox("文件访问与授权") {
            VStack(alignment: .leading, spacing: 13) {
                Text("选择常用图片文件夹，或在系统拒绝访问、更换磁盘后重新授权。").font(.caption).foregroundStyle(.secondary)
                HStack { Button("选择并授权文件夹…") { store.chooseFolders() }; Button("检查访问状态") { store.checkAll() }.disabled(store.grants.isEmpty) }
                if store.grants.isEmpty { Text("还没有记住任何文件夹。也可以用“打开”临时浏览图片。").font(.caption).foregroundStyle(.secondary) }
                ForEach(store.grants) { grant in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack { Label(grant.name, systemImage: "folder").font(.callout.bold()); Spacer(); Text((store.states[grant.id] ?? .notChecked).label).font(.system(size: 10)).foregroundStyle(store.states[grant.id] == .readable ? .green : .secondary) }
                        Text(grant.path).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
                        HStack {
                            Button("重新授权…") { store.chooseFolders(replacing: grant.id, initial: store.resolvedURL(for: grant.id)) }
                            Button("移除本 App 记录") { store.forget(grant.id) }
                        }.font(.caption)
                    }.padding(10).background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
                }
                Button("打开系统“文件与文件夹”设置") { store.openSystemFileAccessSettings() }
                Button("重新运行首次使用引导…", action: replayOnboarding)
                Text("系统隐私权限以 macOS 的实际设置为准。移除本 App 记录会停止记住该目录，不会替你修改系统隐私设置。").font(.system(size: 10)).foregroundStyle(.secondary)
                if let error = store.error { Text(error).font(.caption).foregroundStyle(.red) }
            }.padding(10)
        }.onAppear { store.checkAll() }
    }
}

struct ClipboardAccessSettings: View {
    @State private var status = ""
    private func refresh() {
        if #available(macOS 15.4, *) {
            switch NSPasteboard.general.accessBehavior {
            case .default: status = "尚未触发系统剪贴板许可提示"
            case .ask: status = "由系统按需询问"
            case .alwaysAllow: status = "系统设置：始终允许"
            case .alwaysDeny: status = "系统设置：拒绝程序访问"
            @unknown default: status = "由系统管理"
            }
        } else { status = "此系统版本未提供剪贴板许可状态查询" }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("剪贴板贴图与便笺", systemImage: "doc.on.clipboard").font(.callout.bold())
            Text(status).font(.caption).foregroundStyle(.secondary)
            Text("先复制一张测试图片或测试文字，再点击试用。是否弹出许可提示由 macOS 决定；如需修改许可，可前往系统“隐私与安全性”的剪贴板相关设置。").font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("试用剪贴板贴图") { AppCoordinator.shared.pinClipboard(); refresh() }
                Button("打开系统隐私设置") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }.onAppear { refresh() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
    }
}

struct FirstRunView: View {
    @ObservedObject var store = FolderAccessStore.shared
    let finish: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 16) {
                Image(nsImage: NSApp.applicationIconImage).resizable().interpolation(.high).frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 5) { Text("欢迎使用 WhiteSee").font(.largeTitle.bold()); Text("先选择图片文件夹，开始浏览和贴图。").foregroundStyle(.secondary) }
            }
            GroupBox {
                VStack(alignment: .leading, spacing: 12) {
                    Label("图片文件夹访问", systemImage: "folder.badge.gearshape").font(.headline)
                    Text("接下来会打开 macOS 的文件夹选择窗口。请选择你希望浏览的目录，点击“允许访问”。以后可以在设置里重新选择。").font(.callout).fixedSize(horizontal: false, vertical: true)
                    Button(store.grants.isEmpty ? "选择并授权图片文件夹…" : "添加或重新选择文件夹…") { store.chooseFolders() }.buttonStyle(.borderedProminent)
                    if !store.grants.isEmpty { Text("已记住 \(store.grants.count) 个文件夹；开始浏览时会检查实际访问权限。").font(.caption).foregroundStyle(.secondary) }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(13)
            }
            VStack(alignment: .leading, spacing: 11) {
                Label("OCR 和主体提取在本机处理。", systemImage: "text.viewfinder")
                Label("全局贴图快捷键为 ⌥⌘N；无需授予辅助功能或录屏权限。", systemImage: "keyboard")
                Label("剪贴板许可会在使用贴图时按系统规则询问，可在设置中检查。", systemImage: "doc.on.clipboard")
                Label("访问受保护目录时，macOS 可能另外弹出系统许可提示。", systemImage: "lock.shield")
            }.font(.callout).foregroundStyle(.secondary)
            if let error = store.error { Text(error).font(.caption).foregroundStyle(.red) }
            Spacer(minLength: 0)
            HStack {
                Button("系统文件访问设置") { store.openSystemFileAccessSettings() }
                Spacer()
                Button(store.grants.isEmpty ? "稍后设置并开始使用" : "完成并开始使用", action: finish).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }.padding(30).frame(width: 650, height: 545)
    }
}
