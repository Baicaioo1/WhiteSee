import AppKit
import SwiftUI

enum SettingsCategory: String, CaseIterable, Identifiable {
    case appearance, bars, browsing, associations, slideshow, pins, shortcuts, access, updates, about
    var id: String { rawValue }
    var title: String {
        switch self {
        case .appearance: return "外观与画布"
        case .bars: return "工具栏与边栏"
        case .browsing: return "浏览操作"
        case .associations: return "文件关联"
        case .slideshow: return "幻灯片"
        case .pins: return "贴图与剪贴板"
        case .shortcuts: return "快捷键"
        case .access: return "文件访问与授权"
        case .updates: return "软件更新"
        case .about: return "关于 WhiteSee"
        }
    }
    var symbol: String {
        switch self {
        case .appearance: return "paintpalette"
        case .bars: return "rectangle.topthird.inset.filled"
        case .browsing: return "photo.on.rectangle"
        case .associations: return "doc.badge.gearshape"
        case .slideshow: return "play.rectangle"
        case .pins: return "pin"
        case .shortcuts: return "keyboard"
        case .access: return "folder.badge.gearshape"
        case .updates: return "arrow.triangle.2.circlepath"
        case .about: return "info.circle"
        }
    }
    var subtitle: String {
        switch self {
        case .appearance: return "界面主题、画布底色与透明区域显示"
        case .bars: return "看图时自动隐藏控件，调整上、下栏的高度"
        case .browsing: return "窗口布局、打开方式与鼠标操作"
        case .associations: return "选择双击哪些文件时默认使用 WhiteSee 打开"
        case .slideshow: return "播放速度、循环与随机播放"
        case .pins: return "全局贴图快捷键与剪贴板访问"
        case .shortcuts: return "自定义看图、编辑和识别操作的按键"
        case .access: return "管理图片目录、检查访问状态与重新授权"
        case .updates: return "检查新版本、查看本次更新内容与更新提醒偏好"
        case .about: return "版本与支持范围"
        }
    }
}

struct SettingsView: View {
    @Environment(\.colorScheme) private var systemColorScheme
    @ObservedObject var model: ViewerModel
    @ObservedObject var settings: ViewerSettings
    @State private var category: SettingsCategory
    @State private var hoveredCategory: SettingsCategory?
    @StateObject private var associations = FileAssociations()

    init(model: ViewerModel, settings: ViewerSettings = .shared, category: SettingsCategory = .appearance) {
        self.model = model
        self.settings = settings
        _category = State(initialValue: category)
    }

    private var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.11.27" }
    private var isLight: Bool { settings.theme == "light" || (settings.theme == "system" && systemColorScheme == .light) }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Label("设置", systemImage: "gearshape")
                    .font(.title2.bold())
                    .padding(.horizontal, 18)
                    .padding(.top, 22)
                    .padding(.bottom, 14)
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(SettingsCategory.allCases) { item in
                            sidebarRow(item)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                }
                Spacer(minLength: 4)
                Text("WhiteSee \(version)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 16)
            }
            .frame(width: 204)
            .background(isLight ? Color.black.opacity(0.03) : Color(red: 0.030, green: 0.033, blue: 0.043))

            Divider()

            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(category.title).font(.title2.bold())
                        Text(category.subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Button("完成") {
                        associations.cancelApplying()
                        model.showSettings = false
                        AppCoordinator.shared.closeSettingsWindow()
                    }.keyboardShortcut(.defaultAction)
                }.padding(24)
                Divider()
                if category == .associations {
                    AssociationSettingsView(associations: associations)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            categoryContent
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(24)
                    }.id(category)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 790, height: 650)
        .onChange(of: settings.theme) { _, _ in AppCoordinator.shared.syncSettingsWindowAppearance() }
        .onDisappear { associations.cancelApplying() }
        .background(
            isLight
                ? Color(nsColor: .windowBackgroundColor)
                : Color(red: 0.042, green: 0.045, blue: 0.056)
        )
        .preferredColorScheme(settings.theme == "system" ? nil : (settings.theme == "light" ? .light : .dark))
    }

    private func sidebarRow(_ item: SettingsCategory) -> some View {
        let selected = category == item
        let hovered = hoveredCategory == item
        return Button {
            if category == .associations && item != .associations {
                associations.cancelApplying()
            }
            category = item
        } label: {
            HStack(spacing: 9) {
                Image(systemName: item.symbol)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .frame(width: 18)
                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                Text(item.title)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundStyle(Color.primary.opacity(selected ? 1.0 : 0.86))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        selected
                            ? Color.accentColor.opacity(isLight ? 0.16 : 0.24)
                            : (hovered ? Color.primary.opacity(0.06) : Color.clear)
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { over in
            hoveredCategory = over ? item : (hoveredCategory == item ? nil : hoveredCategory)
        }
    }

    @ViewBuilder private var categoryContent: some View {
        switch category {
        case .appearance: appearance
        case .bars: BarSettingsView(settings: settings)
        case .browsing: browsing
        case .associations: EmptyView()
        case .slideshow: slideshow
        case .pins: pins
        case .shortcuts: shortcuts
        case .access:
            FolderAccessSettings(replayOnboarding: {
                model.showSettings = false
                AppCoordinator.shared.closeSettingsWindow()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { AppCoordinator.shared.showFileAccessGuide() }
            })
        case .updates: updates
        case .about: about
        }
    }

    private var appearance: some View {
        VStack(alignment: .leading, spacing: 20) {
            GroupBox("界面主题") {
                Picker("界面", selection: $settings.theme) {
                    Text("深色").tag("dark")
                    Text("浅色").tag("light")
                    Text("跟随系统").tag("system")
                }.pickerStyle(.segmented).frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }
            GroupBox("画布与透明图片") {
                VStack(alignment: .leading, spacing: 16) {
                    Picker("画布底色", selection: $settings.background) {
                        Text("深灰").tag("dark")
                        Text("浅灰").tag("light")
                        Text("自定纯色").tag("custom")
                        Text("全画布棋盘").tag("checker")
                    }.pickerStyle(.segmented)
                    if settings.background == "custom" {
                        ColorPicker("选择纯色", selection: Binding(get: { Color(nsColor: settings.customBackgroundColor) }, set: { settings.setCanvasColor(NSColor($0)) }), supportsOpacity: false)
                    }
                    Divider()
                    TransparencySettings(settings: settings)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }
        }
    }

    private var browsing: some View {
        VStack(alignment: .leading, spacing: 20) {
            GroupBox("首页") {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("显示“继续浏览”", isOn: $settings.continueBrowsingEnabled)
                    Text("开启后记住上次浏览的文件夹，方便从首页继续。关闭时不读取或更新这条记录。")
                        .font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }
            GroupBox("窗口与打开方式") {
                VStack(alignment: .leading, spacing: 14) {
                    Picker("默认浏览布局", selection: $settings.windowMode) { ForEach(WindowMode.allCases) { Text($0.rawValue).tag($0.rawValue) } }
                    Picker("打开方式", selection: $settings.openingMode) {
                        Text("不同文件夹新建窗口（推荐）").tag("differentFolder")
                        Text("单窗口（始终替换当前）").tag("single")
                        Text("多窗口（每张图新建窗口）").tag("multiple")
                        Text("直接贴图").tag("pin")
                    }
                    Text("默认「不同文件夹新建窗口」：同文件夹图片复用当前窗口，打开其他文件夹的图片时自动新建一个 WhiteSee 窗口。")
                        .font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }
            GroupBox("鼠标操作") {
                VStack(alignment: .leading, spacing: 16) {
                    Picker("滚轮操作", selection: $settings.scrollMode) { Text("缩放图片").tag("zoom"); Text("切换图片").tag("page"); Text("移动图片").tag("move") }
                    Toggle("在缩略图区域使用鼠标滚轮前后滚动缩略图", isOn: $settings.thumbnailWheelScroll)
                    Picker("双击图片", selection: $settings.doubleClick) { Text("全屏").tag("fullscreen"); Text("适合 / 实际像素").tag("zoom"); Text("关闭窗口").tag("close"); Text("不操作").tag("none") }
                    Picker("拖动大图", selection: $settings.panButton) {
                        ForEach(PanButton.allCases) { button in Text(button.title).tag(button) }
                    }
                    Picker("拖动小图", selection: $settings.dragAction) { Text("移动图片").tag("pan"); Text("拖出复制").tag("copy") }
                    VStack(alignment: .leading, spacing: 5) {
                        Text("拖动顶部栏空白处可移动窗口；按住滚轮可用中键拖图。")
                        Text("图片内文字默认自动识别，直接在文字上用左键拖选或右键复制。")
                        Text("默认用 ⌘ + 滚轮切图，⌥ + 滚轮移动图片。滚轮设为切图时，用 ⌘ + 滚轮缩放。")
                    }.font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }
        }
    }

    private var slideshow: some View {
        GroupBox("播放设置") {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    Text("播放间隔")
                    Slider(value: $settings.interval, in: 1...20, step: 1)
                    Text("\(Int(settings.interval)) 秒").monospacedDigit().frame(width: 40)
                }
                Toggle("循环浏览与播放", isOn: $settings.loop)
                Toggle("随机播放", isOn: $settings.shuffle)
                Text("在看图时按空格键开始或暂停幻灯片。").font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
        }
    }

    private var pins: some View {
        VStack(alignment: .leading, spacing: 20) {
            GroupBox("全局贴图") {
                VStack(alignment: .leading, spacing: 12) {
                    Picker("从剪贴板新建贴图", selection: $settings.globalShortcut) {
                        Text("⌥⌘N").tag("optionCommandN")
                        Text("⌃⌥P").tag("controlOptionP")
                        Text("⌃⌥V").tag("controlOptionV")
                        Text("关闭").tag("off")
                    }
                    Text("WhiteSee 运行时，在其他软件中复制图片或文字，再按此快捷键即可贴到桌面。").font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }
            GroupBox("剪贴板访问") { ClipboardAccessSettings().frame(maxWidth: .infinity, alignment: .leading).padding(12) }
        }
    }

    private var shortcuts: some View {
        GroupBox("自定义快捷键") {
            VStack(spacing: 12) {
                Text("点击右侧按键后，按下新的单键。⌘O、⌘S 等标准快捷键不受影响。重复分配会清除原来的绑定。").font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                ForEach(ViewerAction.allCases) { action in
                    HStack {
                        Text(action.title).font(.callout)
                        Spacer()
                        ShortcutRecorder(action: action, settings: settings).frame(width: 112, height: 25)
                    }
                }
                HStack { Spacer(); Button("恢复默认快捷键") { settings.keys = [:] } }.padding(.top, 8)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
        }
    }

    private var updates: some View {
        VStack(alignment: .leading, spacing: 20) {
            GroupBox("更新提醒设置") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("当前版本：v\(version)").font(.callout.weight(.medium))
                    Toggle("启动时自动检查更新", isOn: $settings.autoCheckUpdates)
                    Toggle("不提示更新（关闭自动更新弹窗提醒）", isOn: $settings.suppressUpdatePrompts)
                    Text("开启「不提示更新」后，启动与升级完成时都不会自动弹出更新窗口，您仍可随时点击下方按钮手动检查更新。")
                        .font(.caption).foregroundStyle(.secondary)
                    if !settings.ignoredUpdateVersion.isEmpty {
                        HStack {
                            Text("已忽略版本：v\(settings.ignoredUpdateVersion)").font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("恢复该版本提醒") { settings.ignoredUpdateVersion = "" }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }
            GroupBox("检查与本次更新内容") {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        Button("检查更新…") {
                            Task { await UpdateChecker.shared.checkForUpdates(manual: true) }
                        }.buttonStyle(.borderedProminent)
                        Button("弹出更新内容窗口") {
                            UpdateChecker.shared.showCurrentReleaseNotes()
                        }
                        Spacer()
                    }
                    Divider()
                    Text("WhiteSee v\(version) 本次更新内容").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Text(UpdateChecker.currentReleaseNotes)
                        .font(.callout)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }
        }
    }

    private var about: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 16) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 72, height: 72)
                VStack(alignment: .leading, spacing: 6) {
                    Text("WhiteSee").font(.title.bold())
                    Text("v\(version) · Mac 内部测试通用版").foregroundStyle(.secondary)
                }
            }
            GroupBox("软件更新") {
                HStack(spacing: 10) {
                    Text("可检查新版本、查看本次更新内容或设置「不提示更新」。")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("本次更新内容") { UpdateChecker.shared.showCurrentReleaseNotes() }
                    Button("检查更新…") {
                        Task { await UpdateChecker.shared.checkForUpdates(manual: true) }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }
            GroupBox("支持范围") {
                VStack(alignment: .leading, spacing: 12) {
                    Text("适用于 macOS 15 或更新版本，支持 Apple 芯片与 Intel Mac。")
                    Text("支持照片、实况照片 (Live Photo)、常见视频播放（按帧/秒步进与截帧），支持图片/视频/实况互转。")
                }.font(.callout).frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }
        }
    }
}
