// Render the actual SwiftUI settings views for visual review without opening user windows.
import AppKit
import SwiftUI

@main
struct RenderSettings {
    @MainActor static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.appearance = NSAppearance(named: .darkAqua)
        let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        app.applicationIconImage = NSImage(contentsOf: output.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("AppIcon.icns"))
        let suite = "local.baicai.yinglan.settings-render." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = ViewerSettings(defaults: defaults)
        let model = ViewerModel()
        for category in SettingsCategory.allCases {
            let view = NSHostingView(rootView: SettingsView(model: model, settings: settings, category: category))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 790, height: 650), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = view
            view.frame = NSRect(x: 0, y: 0, width: 790, height: 650)
            view.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw ViewerError.message("无法生成设置预览") }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            guard let data = bitmap.representation(using: .png, properties: [:]) else { throw ViewerError.message("无法保存设置预览") }
            let url = output.appendingPathComponent(category.rawValue + ".png")
            try data.write(to: url)
            print("RENDERED \(category.title) \(url.path)")
            window.contentView = nil
            window.close()
        }
    }
}
