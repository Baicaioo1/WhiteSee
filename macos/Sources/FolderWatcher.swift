import Darwin
import Foundation

/// Lightweight directory monitor using POSIX `O_EVTONLY` + `DispatchSource` with debounce.
/// Keeps file descriptors strictly bounded and closes every descriptor inside `cancelHandler`.
final class FolderWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "local.baicai.whitesee.folderwatcher", qos: .utility)
    private let lock = NSLock()
    private var sources: [DispatchSourceFileSystemObject] = []
    private var pendingWork: DispatchWorkItem?
    private var watchedPath: String?
    private var watchedRecursive = false
    private var generation: UInt64 = 0
    private let maxDescriptors = 64

    deinit {
        stop()
    }

    func watch(folder: URL, recursive: Bool, onChange: @escaping @Sendable () -> Void) {
        let canonical = folder.standardizedFileURL.resolvingSymlinksInPath()
        let path = canonical.path

        lock.lock()
        let unchanged = (watchedPath == path && watchedRecursive == recursive && !sources.isEmpty)
        lock.unlock()
        if unchanged { return }

        stop()

        lock.lock()
        generation &+= 1
        let expectedGen = generation
        lock.unlock()

        queue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let cancelledBeforeEnum = (self.generation != expectedGen)
            self.lock.unlock()
            if cancelledBeforeEnum { return }

            var directories: [URL] = [canonical]
            if recursive,
               let enumerator = FileManager.default.enumerator(
                at: canonical,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
               ) {
                for case let child as URL in enumerator {
                    if directories.count >= self.maxDescriptors { break }
                    self.lock.lock()
                    let cancelled = (self.generation != expectedGen)
                    self.lock.unlock()
                    if cancelled { return }
                    let name = child.lastPathComponent.lowercased()
                    if name == "node_modules" || name == "__pycache__" || name == ".git" {
                        enumerator.skipDescendants()
                        continue
                    }
                    if (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                        directories.append(child)
                    }
                }
            }

            var created: [DispatchSourceFileSystemObject] = []
            for dir in directories {
                self.lock.lock()
                let cancelled = (self.generation != expectedGen)
                self.lock.unlock()
                if cancelled {
                    created.forEach { $0.cancel() }
                    return
                }
                let fd = Darwin.open(dir.path, O_EVTONLY)
                guard fd >= 0 else { continue }
                let source = DispatchSource.makeFileSystemObjectSource(
                    fileDescriptor: fd,
                    eventMask: [.write, .rename, .delete, .extend, .attrib],
                    queue: self.queue
                )
                source.setEventHandler { [weak self] in
                    self?.schedule(onChange)
                }
                source.setCancelHandler {
                    Darwin.close(fd)
                }
                source.resume()
                created.append(source)
            }

            self.lock.lock()
            guard self.generation == expectedGen else {
                self.lock.unlock()
                created.forEach { $0.cancel() }
                return
            }
            let stale = self.sources
            self.sources = created
            self.watchedPath = created.isEmpty ? nil : path
            self.watchedRecursive = recursive
            self.lock.unlock()
            stale.forEach { $0.cancel() }
        }
    }

    func stop() {
        lock.lock()
        generation &+= 1
        let activeSources = sources
        sources.removeAll()
        let work = pendingWork
        pendingWork = nil
        watchedPath = nil
        lock.unlock()
        work?.cancel()
        activeSources.forEach { $0.cancel() }
    }

    private func schedule(_ onChange: @escaping @Sendable () -> Void) {
        let item = DispatchWorkItem {
            onChange()
        }
        lock.lock()
        let old = pendingWork
        pendingWork = item
        lock.unlock()
        old?.cancel()
        queue.asyncAfter(deadline: .now() + 0.35, execute: item)
    }
}
