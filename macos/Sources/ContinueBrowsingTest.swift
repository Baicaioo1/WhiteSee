import Foundation

enum ContinueBrowsingTest {
    private final class TrackedDefaults: UserDefaults {
        var reads = 0
        var writes = 0

        override func string(forKey key: String) -> String? {
            if key == "lastFolder" { reads += 1 }
            return super.string(forKey: key)
        }
        override func object(forKey key: String) -> Any? {
            if key == "lastFolder" { reads += 1 }
            return super.object(forKey: key)
        }
        override func set(_ value: Any?, forKey key: String) {
            if key == "lastFolder" { writes += 1 }
            super.set(value, forKey: key)
        }
    }

    @MainActor static func run(directory: URL) throws {
        let domain = "local.baicai.yinglan.resume-test." + UUID().uuidString
        let defaults = TrackedDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        // Simulate preferences left by a version that always recorded the last folder.
        defaults.set(directory.path, forKey: "lastFolder")
        defaults.reads = 0; defaults.writes = 0
        let settings = ViewerSettings(defaults: defaults)
        let next = directory.appendingPathComponent("继续浏览测试", isDirectory: true)
        try FileManager.default.createDirectory(at: next, withIntermediateDirectories: false)
        settings.rememberBrowsingFolder(next)
        try SelfTest.check(!settings.continueBrowsingEnabled && settings.folderToResume == nil && defaults.reads == 0 && defaults.writes == 0,
                           "Default-off homepage does not read or update legacy browsing history")
        settings.continueBrowsingEnabled = true
        try SelfTest.check(settings.folderToResume?.path == directory.path, "Opting in makes an existing folder available on the homepage")
        settings.rememberBrowsingFolder(next)
        let relaunched = ViewerSettings(defaults: defaults)
        try SelfTest.check(relaunched.continueBrowsingEnabled && relaunched.folderToResume?.path == next.path,
                           "Opt-in and the last visited folder persist across launches")
        relaunched.continueBrowsingEnabled = false
        defaults.reads = 0; defaults.writes = 0
        relaunched.rememberBrowsingFolder(directory)
        let disabled = ViewerSettings(defaults: defaults)
        try SelfTest.check(relaunched.folderToResume == nil && disabled.folderToResume == nil && defaults.reads == 0 && defaults.writes == 0,
                           "Disabling immediately and after relaunch performs zero history reads or writes")
        disabled.continueBrowsingEnabled = true
        try FileManager.default.removeItem(at: next)
        try SelfTest.check(disabled.folderToResume == nil, "Unavailable folders do not produce a continue browsing link")
    }
}
