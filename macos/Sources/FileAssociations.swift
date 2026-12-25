import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ImageAssociation: Identifiable {
    let title: String
    let type: UTType
    let common: Bool
    var id: String { type.identifier }

    // One row per system content type. JPEG and TIFF each have two common extensions.
    static let formats: [ImageAssociation] = {
        let entries = [
            ("JPG / JPEG", "jpg", true), ("PNG", "png", true), ("GIF", "gif", true),
            ("WebP", "webp", true), ("HEIC", "heic", true), ("HEIF", "heif", true),
            ("AVIF", "avif", true), ("BMP", "bmp", true), ("TIF / TIFF", "tif", true),
            ("SVG", "svg", false), ("PSD", "psd", false), ("PDF", "pdf", false),
            ("DNG", "dng", false), ("CR2", "cr2", false), ("CR3", "cr3", false),
            ("NEF", "nef", false), ("ARW", "arw", false),
            ("MP4 视频", "mp4", false), ("MOV 实况/视频", "mov", false),
            ("M4V 视频", "m4v", false), ("MKV 视频", "mkv", false),
            ("WebM 视频", "webm", false), ("AVI 视频", "avi", false),
            ("WMV 视频", "wmv", false), ("FLV 视频", "flv", false),
            ("TS 视频流", "ts", false), ("MPEG / MPG 视频", "mpg", false),
            ("3GP 视频", "3gp", false)
        ]
        var seen = Set<String>()
        return entries.compactMap { title, ext, common in
            guard let type = UTType(filenameExtension: ext), !type.isDynamic,
                  seen.insert(type.identifier).inserted else { return nil }
            return ImageAssociation(title: title, type: type, common: common)
        }
    }()
}

@MainActor
final class FileAssociations: ObservableObject {
    @Published private(set) var handlers: [String: URL] = [:]
    @Published var selected = Set<String>()
    @Published private(set) var applying = false
    @Published private(set) var message: String?
    @Published private(set) var failed = false
    private let lookup: (UTType) -> URL?
    private let assign: (UTType) async throws -> Void
    private let appURL: URL
    private var applyTask: Task<Void, Never>?
    private var applyToken: UUID?

    init(appURL: URL = Bundle.main.bundleURL,
         lookup: @escaping (UTType) -> URL? = { NSWorkspace.shared.urlForApplication(toOpen: $0) },
         assign: @escaping (UTType) async throws -> Void = {
             try await NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpen: $0)
         }) {
        self.appURL = appURL.standardizedFileURL.resolvingSymlinksInPath()
        self.lookup = lookup
        self.assign = assign
    }

    func isCurrent(_ item: ImageAssociation) -> Bool {
        handlers[item.id]?.standardizedFileURL.resolvingSymlinksInPath() == appURL
    }

    func refresh() {
        var current: [String: URL] = [:]
        for item in ImageAssociation.formats { current[item.id] = lookup(item.type) }
        handlers = current
        selected.formIntersection(ImageAssociation.formats.filter { !isCurrent($0) }.map(\.id))
    }

    func selectCommon() {
        selected = Set(ImageAssociation.formats.filter { $0.common && !isCurrent($0) }.map(\.id))
    }

    func startApplying() {
        guard !applying else { return }
        applyTask?.cancel()
        applyTask = Task { [weak self] in
            await self?.apply()
        }
    }

    func cancelApplying() {
        applyTask?.cancel()
        applyTask = nil
        applyToken = nil
        if applying {
            applying = false
            message = "已取消剩余默认应用设置，已完成的更改会保留。"
        }
    }

    func apply() async {
        guard !applying else { return }
        refresh()
        let pending = ImageAssociation.formats.filter { selected.contains($0.id) }
        guard !pending.isEmpty else { return }
        let token = UUID()
        applyToken = token
        applying = true
        failed = false
        defer {
            if applyToken == token {
                applying = false
                applyTask = nil
                applyToken = nil
            }
        }
        // Wait for each macOS consent dialog and check the actual handler before proceeding.
        for (index, item) in pending.enumerated() {
            if Task.isCancelled {
                message = "已取消剩余默认应用设置，已完成的更改会保留。"
                return
            }
            message = "正在设置 \(item.title)（\(index + 1)/\(pending.count)），如有系统提示请确认。"
            do {
                try await assign(item.type)
                if Task.isCancelled { return }
                refresh()
                guard isCurrent(item) else {
                    failed = true
                    message = "\(item.title) 的默认应用尚未更改。已暂停，请刷新后重试。"
                    return
                }
            } catch {
                refresh()
                failed = true
                message = "已停止设置 \(item.title)。\(error.localizedDescription)"
                return
            }
        }
        message = "已将 \(pending.count) 种格式的默认打开方式设为 WhiteSee。"
    }
}

struct AssociationSettingsView: View {
    @ObservedObject var associations: FileAssociations

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Button("选中常用图片") { associations.selectCommon() }.disabled(associations.applying)
                Button("清空选择") { associations.selected.removeAll() }.disabled(associations.selected.isEmpty || associations.applying)
                Spacer()
                Button("刷新", systemImage: "arrow.clockwise") { associations.refresh() }.disabled(associations.applying)
                if associations.applying {
                    Button("停止") { associations.cancelApplying() }
                } else {
                    Button("设为默认应用（\(associations.selected.count)）") {
                        associations.startApplying()
                    }.buttonStyle(.borderedProminent).disabled(associations.selected.isEmpty)
                }
            }.padding(.trailing, 12)
            if let message = associations.message {
                Text(message).font(.callout).foregroundStyle(associations.failed ? Color.orange : .primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("只更改勾选的格式。macOS 可能逐项请求确认，取消后会停止，已完成的更改会保留。")
                .font(.caption).foregroundStyle(.secondary)
            ScrollView {
                formatList.padding(.trailing, 12)
            }
        }
        .padding(.leading, 24).padding(.trailing, 12).padding(.top, 20).padding(.bottom, 14)
        .onAppear { associations.refresh() }
        .onDisappear { associations.cancelApplying() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if !associations.applying { associations.refresh() }
        }
    }

    private var formatList: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach([true, false], id: \.self) { common in
                GroupBox {
                    VStack(spacing: 0) {
                        ForEach(ImageAssociation.formats.filter { $0.common == common }) { item in
                            row(item)
                        }
                    }.padding(.horizontal, 10).padding(.vertical, 4)
                } label: {
                    HStack {
                        Text(common ? "常用图片" : "其他格式 · 单独选择")
                        Spacer()
                        Text("当前默认应用").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Text("要换回其他应用，可在访达中选中相应格式的文件，按 ⌘I，在“打开方式”中选择应用并点“全部更改”。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func row(_ item: ImageAssociation) -> some View {
        let current = associations.isCurrent(item)
        return HStack {
            Toggle(item.title, isOn: Binding(get: { associations.selected.contains(item.id) }, set: { value in
                if value { associations.selected.insert(item.id) } else { associations.selected.remove(item.id) }
            })).toggleStyle(.checkbox).disabled(current || associations.applying)
            Spacer()
            if current {
                Label("WhiteSee", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else if let handler = associations.handlers[item.id] {
                Text(FileManager.default.displayName(atPath: handler.path)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).help(handler.path)
            } else {
                Text("未指定").foregroundStyle(.secondary)
            }
        }.frame(height: 29)
    }
}
