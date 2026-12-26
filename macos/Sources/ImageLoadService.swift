import AppKit
import ImageIO

/// Main-image cache and cancellable decode queues. Thumbnail work uses its own cache.
final class ImageLoadService: @unchecked Sendable {
    enum Priority { case foreground, prefetch }
    typealias Decoder = (URL, Int, () -> Bool) throws -> RenderedImage
    static let shared = ImageLoadService()

    private struct Key: Hashable {
        let url: URL
        let page: Int
        let size: Int
        let modified: Date?
        let created: Date?
        init(_ url: URL, page: Int) throws {
            var fresh = URL(fileURLWithPath: url.standardizedFileURL.path)
            fresh.removeAllCachedResourceValues()
            self.url = fresh
            self.page = page
            let values = try fresh.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .creationDateKey])
            size = values.fileSize ?? 0; modified = values.contentModificationDate; created = values.creationDate
        }
    }
    private struct Entry {
        let image: RenderedImage
        let cost: Int
        var use: UInt64
    }
    private final class Ticket {
        let id = UUID()
        let priority: Priority
        private let lock = NSLock()
        private var continuation: CheckedContinuation<RenderedImage, Error>?
        private var result: Result<RenderedImage, Error>?
        init(_ priority: Priority) { self.priority = priority }
        var isFinished: Bool { lock.lock(); defer { lock.unlock() }; return result != nil }
        func install(_ continuation: CheckedContinuation<RenderedImage, Error>) {
            lock.lock()
            if let result { lock.unlock(); continuation.resume(with: result) }
            else { self.continuation = continuation; lock.unlock() }
        }
        func finish(_ result: Result<RenderedImage, Error>) {
            lock.lock()
            guard self.result == nil else { lock.unlock(); return }
            self.result = result
            let continuation = self.continuation; self.continuation = nil
            lock.unlock()
            continuation?.resume(with: result)
        }
    }
    private final class Job {
        let key: Key
        let priority: Priority
        let operation = BlockOperation()
        var tickets: [UUID: Ticket] = [:] // protected by the service lock
        init(key: Key, priority: Priority) { self.key = key; self.priority = priority }
    }

    private let lock = NSLock()
    private let foreground = OperationQueue()
    private let prefetch = OperationQueue()
    private let decoder: Decoder
    let memoryLimit: Int
    private let countLimit: Int
    private var entries: [Key: Entry] = [:]
    private var jobs: [Key: Job] = [:]
    private var tickets: [UUID: Key] = [:]
    private var bytes = 0
    private var clock: UInt64 = 0
    private var hits = 0

    static var defaultMemoryLimit: Int {
        let minimum: UInt64 = 64 * 1024 * 1024
        let maximum: UInt64 = 256 * 1024 * 1024
        return Int(min(maximum, max(minimum, ProcessInfo.processInfo.physicalMemory / 32)))
    }
    init(memoryLimit: Int = ImageLoadService.defaultMemoryLimit, countLimit: Int = 12,
         decoder: @escaping Decoder = { try ImageEngine.load($0, page: $1, isCancelled: $2) }) {
        self.memoryLimit = max(1, memoryLimit); self.countLimit = max(1, countLimit); self.decoder = decoder
        foreground.name = "WhiteSee主图读取"; foreground.maxConcurrentOperationCount = 1; foreground.qualityOfService = .userInitiated
        prefetch.name = "WhiteSee相邻图片预读"; prefetch.maxConcurrentOperationCount = 1; prefetch.qualityOfService = .utility
    }

    // This nonisolated async method performs file metadata reads away from the main actor.
    func load(_ url: URL, page: Int = 0, priority: Priority = .foreground) async throws -> RenderedImage {
        try Task.checkCancellation()
        let key = try Key(url, page: page)
        if let cached = cached(key) { return cached }
        if priority == .prefetch && !canPrefetch(url) { throw CancellationError() }
        try Task.checkCancellation()
        let ticket = Ticket(priority)
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                ticket.install(continuation)
                enqueue(key, ticket: ticket)
            }
        }, onCancel: {
            ticket.finish(.failure(CancellationError()))
            self.remove(ticket)
        })
    }

    var cacheUsage: (count: Int, bytes: Int, hits: Int) {
        lock.lock(); defer { lock.unlock() }; return (entries.count, bytes, hits)
    }
    var pendingRequestCount: Int { lock.lock(); defer { lock.unlock() }; return tickets.count }

    private func cached(_ key: Key) -> RenderedImage? {
        lock.lock(); defer { lock.unlock() }
        return cachedLocked(key)
    }
    private func cachedLocked(_ key: Key) -> RenderedImage? {
        guard var entry = entries[key] else { return nil }
        clock &+= 1; entry.use = clock; entries[key] = entry; hits += 1
        return entry.image
    }
    private func canPrefetch(_ url: URL) -> Bool {
        // Avoid speculative animation, document rendering, external preview tools and oversized images.
        guard ["png", "jpg", "jpeg", "jpe", "jfif", "bmp", "tif", "tiff", "heic", "heif", "avif"].contains(url.pathExtension.lowercased()),
              let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int, let height = props[kCGImagePropertyPixelHeight] as? Int else { return false }
        let ratio = min(1, 10000 / Double(max(1, max(width, height))))
        let estimate = Double(width) * Double(height) * ratio * ratio * 8
        return estimate <= Double(memoryLimit) / 2
    }

    private func enqueue(_ key: Key, ticket: Ticket) {
        lock.lock()
        guard !ticket.isFinished else { lock.unlock(); return }
        if let cached = cachedLocked(key) { lock.unlock(); ticket.finish(.success(cached)); return }
        var inherited: [UUID: Ticket] = [:]
        if let existing = jobs[key] {
            if ticket.priority == .foreground && existing.priority == .prefetch && !existing.operation.isExecuting {
                // A queued speculative read must not make a user request wait behind other speculation.
                inherited = existing.tickets
                existing.operation.cancel()
            } else {
                existing.tickets[ticket.id] = ticket; tickets[ticket.id] = key
                updatePrefetchSuspensionLocked(); lock.unlock(); return
            }
        }
        let job = Job(key: key, priority: ticket.priority)
        job.tickets = inherited; job.tickets[ticket.id] = ticket; tickets[ticket.id] = key
        job.operation.addExecutionBlock { [weak self, weak job] in
            guard let self, let job else { return }
            let result = Result {
                if job.operation.isCancelled { throw CancellationError() }
                return try self.decoder(key.url, key.page, { job.operation.isCancelled })
            }
            self.complete(job, result: result)
        }
        jobs[key] = job
        updatePrefetchSuspensionLocked()
        (ticket.priority == .foreground ? foreground : prefetch).addOperation(job.operation)
        lock.unlock()
    }

    private func remove(_ ticket: Ticket) {
        lock.lock(); defer { lock.unlock() }
        guard let key = tickets.removeValue(forKey: ticket.id), let job = jobs[key] else { return }
        job.tickets.removeValue(forKey: ticket.id)
        if job.tickets.isEmpty { jobs.removeValue(forKey: key); job.operation.cancel() }
        updatePrefetchSuspensionLocked()
    }
    private func updatePrefetchSuspensionLocked() {
        prefetch.isSuspended = jobs.values.contains { $0.tickets.values.contains { $0.priority == .foreground } }
    }
    private func complete(_ job: Job, result: Result<RenderedImage, Error>) {
        lock.lock()
        guard jobs[job.key] === job else { lock.unlock(); return }
        jobs.removeValue(forKey: job.key)
        let pending = Array(job.tickets.values)
        for ticket in pending { tickets.removeValue(forKey: ticket.id) }
        if case .success(let image) = result, !job.operation.isCancelled { cacheLocked(image, key: job.key) }
        updatePrefetchSuspensionLocked()
        lock.unlock()
        for ticket in pending { ticket.finish(result) }
    }
    private func cacheLocked(_ image: RenderedImage, key: Key) {
        // Animated NSImage representations may hold many frames; don't retain them speculatively.
        guard !image.details.isAnimated, !["gif", "webp"].contains(key.url.pathExtension.lowercased()) else { return }
        let (raw, overflow) = image.cgImage.bytesPerRow.multipliedReportingOverflow(by: image.cgImage.height)
        let factor = ["heic", "heif", "avif", "exr", "hdr"].contains(key.url.pathExtension.lowercased()) ? 2 : 1
        guard !overflow, raw <= memoryLimit / factor else { return }
        let cost = raw * factor
        for old in Array(entries.keys) where old.url == key.url && old.page == key.page {
            if let removed = entries.removeValue(forKey: old) { bytes = max(0, bytes - removed.cost) }
        }
        while !entries.isEmpty && (bytes + cost > memoryLimit || entries.count >= countLimit) {
            guard let oldest = entries.min(by: { $0.value.use < $1.value.use })?.key else { break }
            if let removed = entries.removeValue(forKey: oldest) { bytes = max(0, bytes - removed.cost) }
        }
        clock &+= 1; entries[key] = Entry(image: image, cost: cost, use: clock); bytes += cost
    }
}
