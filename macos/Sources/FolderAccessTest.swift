import AppKit

@MainActor
enum FolderAccessTest {
    static func run(directory: URL) throws {
        let name = "local.baicai.yinglan.permissions-test." + UUID().uuidString
        let preferences = UserDefaults(suiteName: name)!
        defer { preferences.removePersistentDomain(forName: name) }
        let store = FolderAccessStore(defaults: preferences)
        try SelfTest.check(store.needsOnboarding && store.grants.isEmpty, "New user receives first-run file access onboarding")
        let folder = directory.appendingPathComponent("授权图片目录", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try store.rememberSelectedFolder(folder)
        let id = store.grants[0].id
        try SelfTest.check(store.grants.count == 1 && !store.grants[0].bookmark.isEmpty, "Selected folder creates a persistent URL bookmark")
        try store.rememberSelectedFolder(folder)
        try SelfTest.check(store.grants.count == 1 && store.grants[0].id == id, "Reauthorizing a folder replaces its existing record")
        let restored = FolderAccessStore(defaults: preferences)
        try SelfTest.check(restored.resolvedURL(for: id)?.standardizedFileURL == folder.standardizedFileURL, "Folder bookmark resolves after reopening settings")
        try SelfTest.check(FolderAccessStore.probe(folder) == .readable, "Access state reflects a real filesystem read")
        let different = directory.appendingPathComponent("另一个授权目录", isDirectory: true)
        try FileManager.default.createDirectory(at: different, withIntermediateDirectories: true)
        try store.rememberSelectedFolder(different, replacing: id)
        try SelfTest.check(store.grants.count == 1 && store.grants[0].path == different.standardizedFileURL.path && store.grants[0].id == id, "Reauthorization can select a replacement folder")
        try SelfTest.check(!FolderAccessStore.contains(folder: folder, item: directory.appendingPathComponent("授权图片目录-其它/图片.png")), "Folder access matching respects path boundaries")
        let denied = directory.appendingPathComponent("无读取权限的测试目录", isDirectory: true)
        try FileManager.default.createDirectory(at: denied, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: denied.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: denied.path) }
        try SelfTest.check(FolderAccessStore.probe(denied) == .needsAuthorization, "Denied access is distinguished from an empty folder")
        var failed = false
        do { _ = try ImageEngine.readableFiles(in: denied, recursive: false) } catch { failed = FolderAccessStore.isPermissionError(error) }
        try SelfTest.check(failed, "Image scanning preserves the underlying permission failure")
        try SelfTest.check(FolderAccessStore.probe(directory.appendingPathComponent("已卸载的目录")) == .unavailable, "Missing folders are distinguished from denied access")
        store.forget(id)
        try SelfTest.check(store.grants.isEmpty && FileManager.default.fileExists(atPath: different.path), "Removing an access record preserves the user's folder")
        try exerciseIncomingImage(in: directory)
        store.completeOnboarding()
        try SelfTest.check(!FolderAccessStore(defaults: preferences).needsOnboarding, "Completed onboarding does not repeat at every launch")
    }

    private static func waitFor(line: Int = #line, _ condition: () -> Bool) throws {
        let deadline = Date(timeIntervalSinceNow: 8)
        while !condition() && Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
        guard condition() else { throw ViewerError.message("等待外部图片或文件夹授权结果超时（第 \(line) 行）") }
    }

    private static func exerciseIncomingImage(in directory: URL) throws {
        let fm = FileManager.default
        let folder = directory.appendingPathComponent("来源应用 缓存", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let image = folder.appendingPathComponent("待打开的图片.png")
        let neighbor = folder.appendingPathComponent("另一张.png")
        for url in [image, neighbor] { try fm.copyItem(at: directory.appendingPathComponent("图片2.png"), to: url) }
        let model = ViewerModel(imageLoader: ImageLoadService())
        // Directory execute permission allows access by filename while denying enumeration.
        try fm.setAttributes([.posixPermissions: 0o100], ofItemAtPath: folder.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        model.open([image])
        try waitFor { model.accessRequest != nil && model.hasImage && !model.loadingImage }
        guard let request = model.accessRequest else { throw ViewerError.message("未生成目录授权请求") }
        try SelfTest.check(request.folder.path == folder.path && request.image == image && model.items == [image] && model.error == nil, "External image remains visible when its exact parent folder cannot be listed")
        let store = FolderAccessStore.shared
        let initialGrants = store.grants
        model.completeAuthorization(request, chosen: directory)
        try SelfTest.check(model.error != nil && model.accessRequest?.id == request.id && store.grants == initialGrants, "A different directory cannot be saved as the requested grant")
        model.error = nil
        model.clearAccessRequest()
        model.completeAuthorization(request, chosen: folder)
        try SelfTest.check(model.hasImage && model.accessRequest == nil && store.grants == initialGrants, "Declining or completing an obsolete prompt does not change grants or the image")
        model.open([image])
        try waitFor { model.accessRequest != nil && !model.loadingImage }
        guard let pending = model.accessRequest else { throw ViewerError.message("未生成重试请求") }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        model.completeAuthorization(pending, chosen: folder)
        try waitFor { !model.busy && !model.loadingImage && model.items.count == 2 }
        try SelfTest.check(model.accessRequest == nil && model.currentURL == image && model.items.contains { $0.resolvingSymlinksInPath().path == neighbor.resolvingSymlinksInPath().path } && store.grants.contains { $0.path == folder.standardizedFileURL.path }, "Confirming the directory retries the original selection, restores neighbors and saves the grant")
        let other = directory.appendingPathComponent("图片2.png")
        let reader = ViewerModel(imageLoader: ImageLoadService())
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: image.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: image.path) }
        reader.open([image, other])
        guard let index = reader.items.firstIndex(of: image) else { throw ViewerError.message("未找到测试图片") }
        reader.select(index)
        try waitFor { reader.accessRequest != nil && !reader.loadingImage }
        guard let fileRequest = reader.accessRequest else { throw ViewerError.message("未生成文件授权请求") }
        try SelfTest.check(fileRequest.image == image && fileRequest.folder.path == folder.path && reader.error == nil, "A file read denial in a multi-file selection reports the actual parent")
        reader.completeAuthorization(fileRequest, chosen: folder)
        try waitFor { reader.accessRequest?.afterConfirmation == true }
        guard let stillDenied = reader.accessRequest else { throw ViewerError.message("未保留读取失败提示") }
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: image.path)
        reader.completeAuthorization(stillDenied, chosen: folder)
        try waitFor { !reader.loadingImage && reader.hasImage && reader.currentURL == image }
        try SelfTest.check(reader.items.count == 2 && reader.accessRequest == nil, "Retrying a denied file keeps the external multi-file selection")
        let cacheFile = folder.appendingPathComponent("attachment_2187")
        try fm.copyItem(at: image, to: cacheFile)
        reader.open([cacheFile])
        try waitFor { !reader.busy && !reader.loadingImage && reader.currentURL == cacheFile }
        try SelfTest.check(reader.hasImage && reader.accessRequest == nil, "A directly supplied image cache file opens even without a filename extension")
        let missing = folder.appendingPathComponent("已被来源应用清理.png")
        reader.open([missing])
        try waitFor { reader.error != nil }
        try SelfTest.check(reader.accessRequest == nil, "An expired source file does not request directory permission")
    }
}
