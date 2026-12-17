//
//  LCSourceIconCache.swift
//  LiveContainerSwiftUI
//
//  The Sources pages' icon cache: memory over disk, keyed by
//  icon URL. Rebuilt on the zContainer pipeline (the proven
//  smooth one): async/await with one shared Task per URL,
//  original bytes on disk, ImageIO-prepared thumbnails in
//  memory, and no thread-blocking semaphore or serial-queue
//  gate in front of a download. The previous design ran
//  every hit, miss, store and index save through one
//  utility-QoS serial queue and blocked global-pool threads
//  on a 6-wide semaphore; under a scroll storm the queue
//  backlog (index encodes, disk decodes, bookkeeping)
//  starved visible rows' icons behind prefetch work.
//  Here reads are direct (NSCache / file), bookkeeping is
//  lock-guarded and persisted off the hot path, visible
//  rows download at high task priority, and prefetch is a
//  narrow lane that yields while visible loads are in
//  flight. Discipline kept: 50 MB disk cap with LRU
//  eviction, one URL stored once, removed sources' icons
//  purged, cleartext http fetched over https first,
//  GitHub icons via jsDelivr mirror first, mzstatic icons
//  at display size (200px) instead of the 512px original.
//

import CryptoKit
import ImageIO
import UIKit

final class LCSourceIconCache {
    static let shared = LCSourceIconCache()

    private static let hardCapBytes = 50 * 1024 * 1024
    private static let softCapBytes = 45 * 1024 * 1024
    /// Default prepared size when a caller names no slot
    /// (detail sheet renders 72pt = 216px at 3x).
    private static let defaultPixels: CGFloat = 216
    private static let revalidateAfter: TimeInterval = 24 * 3600
    private static let revalidateThrottle: TimeInterval = 3600
    private static let negativeTTL: TimeInterval = 30
    private static let negativeTTLPermanent: TimeInterval = 3600
    private static let maxPrefetchConcurrent = 2
    private static let maxFailureLogs = 20
    private static let indexSaveDebounce: TimeInterval = 5

    private struct Entry: Codable {
        var url: String
        var fileName: String
        var byteCount: Int
        var storedAt: TimeInterval
        var lastAccessAt: TimeInterval
        var sourceURLs: [String]
        var etag: String?
        var lastModified: String?
    }

    private let memory = NSCache<NSString, UIImage>()
    private let session: URLSession
    private let lock = NSLock()
    private let maintenanceQueue = DispatchQueue(label: "lc.sourceIconCache.maintenance", qos: .utility)
    private var entries: [String: Entry] = [:]
    private var negativeUntil: [String: Date] = [:]
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    private var lastRevalidateAt: [String: TimeInterval] = [:]
    private var visibleInFlight = 0
    private var prefetchInFlight = 0
    private var totalBytes = 0
    private var indexDirty = false
    private var indexSaveScheduled = false
    private var hitCount = 0
    private var missCount = 0
    private var failCount = 0
    private var failureLogs = 0
    private var loadsSinceLog = 0

    private var cacheDirectory: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("LCSourceIconCache", isDirectory: true)
    }

    private var indexURL: URL {
        cacheDirectory.appendingPathComponent("index.json")
    }

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.httpMaximumConnectionsPerHost = 8
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: config)
        memory.countLimit = 600
        memory.totalCostLimit = 32 * 1024 * 1024
        maintenanceQueue.async { [weak self] in
            self?.loadIndex()
        }
    }

    // MARK: - Public API

    /// Synchronous memory-tier seed for a cell about to
    /// draw: never touches disk or waits on anything.
    func seedImage(for url: URL?, targetPointSize: CGFloat?) -> UIImage? {
        memoryImage(for: url, targetPointSize: targetPointSize)
    }

    func memoryImage(for url: URL?, targetPointSize: CGFloat?) -> UIImage? {
        guard let url else { return nil }
        let key = Self.key(for: url)
        if let image = memory.object(forKey: Self.memoryKey(key, pixels: Self.pixels(for: targetPointSize)) as NSString) {
            return image
        }
        return memory.object(forKey: Self.memoryKey(key, pixels: Self.defaultPixels) as NSString)
    }

    func cachedImage(for url: URL?) -> UIImage? {
        memoryImage(for: url, targetPointSize: nil)
    }

    /// The icon prepared at the slot's pixel size (3x),
    /// from memory or disk when held, downloaded
    /// otherwise. A stale disk hit returns at once and
    /// revalidates behind the scenes.
    func image(for url: URL, sourceURL: URL?, targetPointSize: CGFloat?) async -> UIImage? {
        let pixels = Self.pixels(for: targetPointSize)
        let key = Self.key(for: url)
        if let image = memory.object(forKey: Self.memoryKey(key, pixels: pixels) as NSString) {
            noteAccess(key: key, sourceURL: sourceURL, hit: true)
            maybeRevalidate(key: key, url: url)
            return image
        }
        if let image = await preparedFromDisk(key: key, pixels: pixels) {
            noteAccess(key: key, sourceURL: sourceURL, hit: true)
            maybeRevalidate(key: key, url: url)
            return image
        }
        noteAccess(key: key, sourceURL: sourceURL, hit: false)
        if isNegativelyCached(key) {
            noteFailureStats()
            return nil
        }
        let task = sharedDownloadTask(key: key, url: url, sourceURL: sourceURL, priority: true)
        guard let downloaded = await task.value else { return nil }
        // Prepare off the caller's thread: icon views
        // load from the main actor, and a downscale
        // there is exactly the first-draw decode this
        // cache exists to avoid.
        return await Task.detached(priority: .utility) { [weak self] in
            self?.prepared(downloaded, key: key, pixels: pixels) ?? downloaded
        }.value
    }

    func image(for url: URL) async -> UIImage? {
        await image(for: url, sourceURL: nil, targetPointSize: nil)
    }

    func image(for url: URL, sourceURL: URL?) async -> UIImage? {
        await image(for: url, sourceURL: sourceURL, targetPointSize: nil)
    }

    /// Completion form kept for existing callers.
    func icon(for url: URL, sourceURL: URL?, completion: @escaping (UIImage?) -> Void) {
        Task {
            let image = await image(for: url, sourceURL: sourceURL, targetPointSize: nil)
            await MainActor.run { completion(image) }
        }
    }

    /// Loads disk-held icons into the memory tier
    /// without network, so rows about to draw seed
    /// synchronously. Decoding runs detached.
    func warmMemory(for urls: [URL]) {
        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            for url in urls {
                let key = Self.key(for: url)
                if memory.object(forKey: Self.memoryKey(key, pixels: Self.defaultPixels) as NSString) != nil {
                    continue
                }
                _ = await preparedFromDisk(key: key, pixels: Self.defaultPixels)
            }
        }
    }

    /// Warms the cache for rows about to show, through
    /// the narrow prefetch lane.
    func prefetch(_ requests: [(url: URL, sourceURL: URL?)]) {
        for request in requests {
            let key = Self.key(for: request.url)
            if memory.object(forKey: Self.memoryKey(key, pixels: Self.defaultPixels) as NSString) != nil {
                continue
            }
            if entry(for: key) != nil {
                continue
            }
            if isNegativelyCached(key) {
                continue
            }
            _ = sharedDownloadTask(key: key, url: request.url, sourceURL: request.sourceURL, priority: false)
        }
    }

    /// Conditional revalidation for the given icons
    /// (source refresh): 304 keeps the copy, a changed
    /// icon downloads once. Throttled per icon.
    func revalidate(urls: [URL]) {
        for url in urls {
            let key = Self.key(for: url)
            guard entry(for: key) != nil else {
                _ = sharedDownloadTask(key: key, url: url, sourceURL: nil, priority: false)
                continue
            }
            let now = Date().timeIntervalSince1970
            lock.lock()
            let throttled = lastRevalidateAt[key].map { now - $0 < Self.revalidateThrottle } ?? false
            if !throttled { lastRevalidateAt[key] = now }
            lock.unlock()
            if throttled { continue }
            Task.detached(priority: .utility) { [weak self] in
                await self?.revalidate(key: key, url: url)
            }
        }
    }

    func removeImages(for urls: [URL]) {
        maintenanceQueue.async { [weak self] in
            guard let self else { return }
            var removed = 0
            lock.lock()
            for url in urls {
                let key = Self.key(for: url)
                removeMemory(key: key)
                if let entry = entries[key] {
                    try? FileManager.default.removeItem(at: cacheDirectory.appendingPathComponent(entry.fileName))
                    totalBytes -= entry.byteCount
                    entries[key] = nil
                    removed += 1
                }
            }
            if removed > 0 { indexDirty = true }
            lock.unlock()
            if removed > 0 { flushIndex() }
        }
    }

    func purge(sourceURL: URL) {
        maintenanceQueue.async { [weak self] in
            guard let self else { return }
            let target = sourceURL.absoluteString
            var removed = 0
            lock.lock()
            for (key, entry) in entries where entry.sourceURLs.contains(target) {
                var entry = entry
                entry.sourceURLs.removeAll { $0 == target }
                if entry.sourceURLs.isEmpty {
                    try? FileManager.default.removeItem(at: cacheDirectory.appendingPathComponent(entry.fileName))
                    removeMemory(key: key)
                    totalBytes -= entry.byteCount
                    entries[key] = nil
                    removed += 1
                } else {
                    entries[key] = entry
                }
            }
            if removed > 0 { indexDirty = true }
            let sizeText = sizeMBLocked
            let count = entries.count
            lock.unlock()
            if removed > 0 { flushIndex() }
            LCSourcePerfLog.log("iconcache purge source=\(sourceURL.host ?? target) removed=\(removed) sizeMB=\(sizeText) entries=\(count)")
        }
    }

    // MARK: - Download

    /// One shared download per key; concurrent rows
    /// asking for the same icon await the same task.
    private func sharedDownloadTask(key: String, url: URL, sourceURL: URL?, priority: Bool) -> Task<UIImage?, Never> {
        lock.lock()
        if let existing = inFlight[key] {
            lock.unlock()
            return existing
        }
        let task = Task<UIImage?, Never> { [weak self] in
            guard let self else { return nil }
            let image = await download(key: key, url: url, sourceURL: sourceURL, priority: priority)
            lock.lock()
            inFlight[key] = nil
            lock.unlock()
            return image
        }
        inFlight[key] = task
        lock.unlock()
        return task
    }

    private func download(key: String, url: URL, sourceURL: URL?, priority: Bool) async -> UIImage? {
        if priority {
            adjustVisibleInFlight(1)
        } else {
            await acquirePrefetchSlot()
        }
        defer {
            if priority {
                adjustVisibleInFlight(-1)
            } else {
                adjustPrefetchInFlight(-1)
            }
        }
        let candidates = Self.candidates(for: url)
        let attempts = priority ? 3 : 1
        var lastStatus = 0
        var lastError: Error?
        var sawPermanent = false
        for candidate in candidates {
            for attempt in 0..<attempts {
                if attempt > 0 {
                    try? await Task.sleep(nanoseconds: UInt64(attempt) * 600_000_000)
                }
                if Task.isCancelled { return nil }
                let result = await fetch(candidate, key: key, priority: priority)
                switch result {
                case .image(let image, let data, let etag, let lastModified):
                    store(data: data, key: key, url: url, sourceURL: sourceURL, etag: etag, lastModified: lastModified)
                    return image
                case .notModified:
                    if let image = await preparedFromDisk(key: key, pixels: Self.defaultPixels) {
                        touchStoredAt(key: key)
                        return image
                    }
                    continue
                case .failure(let status, let error):
                    lastStatus = status
                    lastError = error
                    if status == 404 || status == 410 {
                        sawPermanent = true
                        break
                    }
                }
            }
        }
        // Nothing downloaded: a cached copy (stale
        // revalidation racing a disk read) still beats
        // a placeholder.
        if let image = await preparedFromDisk(key: key, pixels: Self.defaultPixels) {
            return image
        }
        logFailure(url: url, status: lastStatus, error: lastError)
        lock.lock()
        negativeUntil[key] = Date().addingTimeInterval(sawPermanent ? Self.negativeTTLPermanent : Self.negativeTTL)
        failCount += 1
        lock.unlock()
        noteFailureStats()
        return nil
    }

    private enum FetchResult {
        case image(UIImage, Data, String?, String?)
        case notModified
        case failure(Int, Error?)
    }

    private func fetch(_ url: URL, key: String, priority: Bool) async -> FetchResult {
        var request = URLRequest(url: url)
        request.setValue("LiveContainer", forHTTPHeaderField: "User-Agent")
        if let entry = entry(for: key) {
            if let etag = entry.etag {
                request.setValue(etag, forHTTPHeaderField: "If-None-Match")
            }
            if let lastModified = entry.lastModified {
                request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since")
            }
        }
        let taskPriority: Float = priority ? 0.9 : 0.2
        do {
            let (data, response) = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(Data, URLResponse), Error>) in
                let fetchTask = session.dataTask(with: request) { data, response, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else if let data, let response {
                        continuation.resume(returning: (data, response))
                    } else {
                        continuation.resume(throwing: URLError(.unknown))
                    }
                }
                fetchTask.priority = taskPriority
                fetchTask.resume()
            }
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            if status == 304 {
                return .notModified
            }
            if status == 200 || status == 0, let image = UIImage(data: data) {
                return .image(image, data,
                              http?.value(forHTTPHeaderField: "ETag"),
                              http?.value(forHTTPHeaderField: "Last-Modified"))
            }
            return .failure(status, nil)
        } catch {
            return .failure(0, error)
        }
    }

    private func revalidate(key: String, url: URL) async {
        let result = await fetch(url, key: key, priority: false)
        switch result {
        case .image(_, let data, let etag, let lastModified):
            store(data: data, key: key, url: url, sourceURL: nil, etag: etag, lastModified: lastModified)
            removeMemory(key: key)
        case .notModified:
            touchStoredAt(key: key)
        case .failure:
            break
        }
    }

    private func maybeRevalidate(key: String, url: URL) {
        guard let entry = entry(for: key),
              Date().timeIntervalSince1970 - entry.storedAt > Self.revalidateAfter else { return }
        let now = Date().timeIntervalSince1970
        lock.lock()
        let throttled = lastRevalidateAt[key].map { now - $0 < Self.revalidateThrottle } ?? false
        if !throttled { lastRevalidateAt[key] = now }
        lock.unlock()
        if throttled { return }
        Task.detached(priority: .utility) { [weak self] in
            await self?.revalidate(key: key, url: url)
        }
    }

    /// Prefetch lane: at most two at once, and it
    /// yields while visible rows are loading so
    /// warming never starves the screen.
    private func acquirePrefetchSlot() async {
        while true {
            lock.lock()
            let visible = visibleInFlight
            let prefetch = prefetchInFlight
            if prefetch < Self.maxPrefetchConcurrent && visible == 0 {
                prefetchInFlight += 1
                lock.unlock()
                return
            }
            lock.unlock()
            if Task.isCancelled { return }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
    }

    private func adjustVisibleInFlight(_ delta: Int) {
        lock.lock()
        visibleInFlight = max(0, visibleInFlight + delta)
        lock.unlock()
    }

    private func adjustPrefetchInFlight(_ delta: Int) {
        lock.lock()
        prefetchInFlight = max(0, prefetchInFlight + delta)
        lock.unlock()
    }

    // MARK: - Candidates

    /// The URLs to try for an icon, best first:
    /// mzstatic at display size, GitHub via jsDelivr,
    /// cleartext upgraded to https, original last.
    /// The cache key stays the original URL.
    private static func candidates(for url: URL) -> [URL] {
        var list: [URL] = []
        if let sized = mzstaticSized(url) {
            list.append(sized)
        }
        var base: [URL]
        if url.scheme?.lowercased() == "http",
           var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            components.scheme = "https"
            base = components.url.map { [$0, url] } ?? [url]
        } else {
            base = [url]
        }
        if let mirror = jsDelivrMirror(for: base[0]) {
            list.append(mirror)
        }
        for candidate in base where !list.contains(candidate) {
            list.append(candidate)
        }
        return list
    }

    /// Apple CDN serves any size from the same thumb
    /// path: a 512px icon is ~20 KB, the 200px
    /// variant a quarter of that, and the largest
    /// Sources slot needs 216px. First candidate
    /// only; the original stays as fallback.
    private static func mzstaticSized(_ url: URL) -> URL? {
        guard let host = url.host?.lowercased(), host.hasSuffix("mzstatic.com") else { return nil }
        let path = url.path
        guard let range = path.range(of: #"/\d+x\d+bb\.(jpg|png)$"#, options: .regularExpression) else { return nil }
        let ext = path.hasSuffix(".png") ? "png" : "jpg"
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.path = String(path[..<range.lowerBound]) + "/200x200bb.\(ext)"
        return components?.url
    }

    private static func jsDelivrMirror(for url: URL) -> URL? {
        guard url.host?.lowercased() == "raw.githubusercontent.com" else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count >= 4 else { return nil }
        let owner = parts[0]
        let repo = parts[1]
        var rest = Array(parts.dropFirst(2))
        if rest.count >= 3, rest[0] == "refs", rest[1] == "heads" {
            rest = Array(rest.dropFirst(2))
        }
        guard rest.count >= 2 else { return nil }
        let branch = rest[0]
        let path = rest.dropFirst().joined(separator: "/")
        return URL(string: "https://cdn.jsdelivr.net/gh/\(owner)/\(repo)@\(branch)/\(path)")
    }

    // MARK: - Disk

    private func entry(for key: String) -> Entry? {
        lock.lock()
        defer { lock.unlock() }
        return entries[key]
    }

    private func isNegativelyCached(_ key: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let until = negativeUntil[key] else { return false }
        return until > Date()
    }

    /// Disk bytes → prepared thumbnail at `pixels`,
    /// decoded via ImageIO off the caller's thread
    /// and kept in the memory tier.
    private func preparedFromDisk(key: String, pixels: CGFloat) async -> UIImage? {
        guard let entry = entry(for: key) else { return nil }
        let path = cacheDirectory.appendingPathComponent(entry.fileName)
        let image = await Task.detached(priority: .utility) {
            Self.decodeThumbnail(at: path, maxPixels: Int(pixels))
        }.value
        guard let image else {
            // Caches reclaim: drop the dead entry.
            lock.lock()
            if entries[key] != nil {
                entries[key] = nil
                totalBytes -= entry.byteCount
                indexDirty = true
            }
            lock.unlock()
            scheduleIndexSave()
            return nil
        }
        memory.setObject(image, forKey: Self.memoryKey(key, pixels: pixels) as NSString, cost: Self.decodedCost(image))
        return image
    }

    private func prepared(_ image: UIImage, key: String, pixels: CGFloat) -> UIImage {
        if let cached = memory.object(forKey: Self.memoryKey(key, pixels: pixels) as NSString) {
            return cached
        }
        let preparedImage = Self.downscaled(image, maxPixels: pixels)
        memory.setObject(preparedImage, forKey: Self.memoryKey(key, pixels: pixels) as NSString, cost: Self.decodedCost(preparedImage))
        return preparedImage
    }

    /// Stores the original bytes (no re-encode on the
    /// store path: write + bookkeeping only), then
    /// evicts past the cap in the background.
    private func store(data: Data, key: String, url: URL, sourceURL: URL?, etag: String?, lastModified: String?) {
        maintenanceQueue.async { [weak self] in
            guard let self else { return }
            try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
            let fileName = key + ".img"
            do {
                try data.write(to: cacheDirectory.appendingPathComponent(fileName), options: .atomic)
            } catch {
                return
            }
            let now = Date().timeIntervalSince1970
            lock.lock()
            if let old = entries[key] {
                totalBytes -= old.byteCount
                if old.fileName != fileName {
                    try? FileManager.default.removeItem(at: cacheDirectory.appendingPathComponent(old.fileName))
                }
            }
            var sourceURLs = entries[key]?.sourceURLs ?? []
            if let sourceURL, !sourceURLs.contains(sourceURL.absoluteString) {
                sourceURLs.append(sourceURL.absoluteString)
            }
            entries[key] = Entry(url: url.absoluteString, fileName: fileName, byteCount: data.count,
                                 storedAt: now, lastAccessAt: now, sourceURLs: sourceURLs,
                                 etag: etag, lastModified: lastModified)
            totalBytes += data.count
            negativeUntil[key] = nil
            indexDirty = true
            let overCap = totalBytes > Self.hardCapBytes
            lock.unlock()
            if overCap {
                evict()
            }
            scheduleIndexSave()
        }
    }

    private func evict() {
        lock.lock()
        let sorted = entries.sorted { $0.value.lastAccessAt < $1.value.lastAccessAt }
        var evicted = 0
        for (key, entry) in sorted {
            if totalBytes <= Self.softCapBytes { break }
            try? FileManager.default.removeItem(at: cacheDirectory.appendingPathComponent(entry.fileName))
            removeMemory(key: key)
            totalBytes -= entry.byteCount
            entries[key] = nil
            evicted += 1
        }
        if evicted > 0 { indexDirty = true }
        let sizeText = sizeMBLocked
        let count = entries.count
        lock.unlock()
        if evicted > 0 {
            LCSourcePerfLog.log("iconcache evict count=\(evicted) sizeMB=\(sizeText) entries=\(count)")
        }
    }

    private func removeMemory(key: String) {
        for pixels in [Self.defaultPixels, 60, 156, 180] as [CGFloat] {
            memory.removeObject(forKey: Self.memoryKey(key, pixels: pixels) as NSString)
        }
    }

    private func touchStoredAt(key: String) {
        lock.lock()
        if var entry = entries[key] {
            entry.storedAt = Date().timeIntervalSince1970
            entries[key] = entry
            indexDirty = true
        }
        lock.unlock()
        scheduleIndexSave()
    }

    private func noteAccess(key: String, sourceURL: URL?, hit: Bool) {
        lock.lock()
        if hit { hitCount += 1 } else { missCount += 1 }
        loadsSinceLog += 1
        if var entry = entries[key] {
            var changed = false
            let now = Date().timeIntervalSince1970
            if now - entry.lastAccessAt > 3600 {
                entry.lastAccessAt = now
                changed = true
            }
            if let sourceURL, !entry.sourceURLs.contains(sourceURL.absoluteString) {
                entry.sourceURLs.append(sourceURL.absoluteString)
                changed = true
            }
            if changed {
                entries[key] = entry
                indexDirty = true
            }
        }
        let shouldLog = loadsSinceLog >= 50
        if shouldLog { loadsSinceLog = 0 }
        let stats = (hitCount, missCount, failCount, sizeMBLocked, entries.count)
        lock.unlock()
        if shouldLog {
            LCSourcePerfLog.log("iconcache hit=\(stats.0) miss=\(stats.1) fail=\(stats.2) sizeMB=\(stats.3) entries=\(stats.4)")
            scheduleIndexSave()
        }
    }

    private func noteFailureStats() {
        lock.lock()
        loadsSinceLog += 1
        let shouldLog = loadsSinceLog >= 50
        if shouldLog { loadsSinceLog = 0 }
        let stats = (hitCount, missCount, failCount, sizeMBLocked, entries.count)
        lock.unlock()
        if shouldLog {
            LCSourcePerfLog.log("iconcache hit=\(stats.0) miss=\(stats.1) fail=\(stats.2) sizeMB=\(stats.3) entries=\(stats.4)")
        }
    }

    private func logFailure(url: URL, status: Int, error: Error?) {
        lock.lock()
        guard failureLogs < Self.maxFailureLogs else {
            lock.unlock()
            return
        }
        failureLogs += 1
        lock.unlock()
        let nsError = error as NSError?
        let errText = nsError.map { "\($0.domain):\($0.code)" } ?? "none"
        LCSourcePerfLog.log("iconcache fail host=\(url.host ?? "?") scheme=\(url.scheme ?? "?") status=\(status) err=\(errText)")
    }

    private var sizeMBLocked: String {
        String(format: "%.1f", Double(totalBytes) / 1024 / 1024)
    }

    private func loadIndex() {
        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) else {
            lock.lock()
            entries = [:]
            totalBytes = 0
            lock.unlock()
            return
        }
        lock.lock()
        entries = decoded
        totalBytes = decoded.values.reduce(0) { $0 + $1.byteCount }
        let sizeText = sizeMBLocked
        let count = entries.count
        lock.unlock()
        LCSourcePerfLog.log("iconcache load sizeMB=\(sizeText) entries=\(count)")
    }

    private func scheduleIndexSave() {
        lock.lock()
        guard indexDirty, !indexSaveScheduled else {
            lock.unlock()
            return
        }
        indexSaveScheduled = true
        lock.unlock()
        maintenanceQueue.asyncAfter(deadline: .now() + Self.indexSaveDebounce) { [weak self] in
            guard let self else { return }
            lock.lock()
            indexSaveScheduled = false
            lock.unlock()
            flushIndex()
        }
    }

    private func flushIndex() {
        lock.lock()
        guard indexDirty else {
            lock.unlock()
            return
        }
        indexDirty = false
        let snapshot = entries
        lock.unlock()
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        try? data.write(to: indexURL, options: .atomic)
    }

    // MARK: - Helpers

    private static func pixels(for targetPointSize: CGFloat?) -> CGFloat {
        guard let targetPointSize else { return defaultPixels }
        return targetPointSize * 3
    }

    private static func memoryKey(_ key: String, pixels: CGFloat) -> String {
        "\(key)@\(Int(pixels))"
    }

    private static func decodedCost(_ image: UIImage) -> Int {
        Int(image.size.width * image.scale * image.size.height * image.scale) * 4
    }

    private static func key(for url: URL) -> String {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func decodeThumbnail(at path: URL, maxPixels: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(path as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixels),
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }

    private static func downscaled(_ image: UIImage, maxPixels: CGFloat) -> UIImage {
        let pixelWidth = image.size.width * image.scale
        let pixelHeight = image.size.height * image.scale
        let longest = max(pixelWidth, pixelHeight)
        guard longest > maxPixels, longest > 0 else { return image }
        let ratio = maxPixels / longest
        let target = CGSize(width: (pixelWidth * ratio).rounded(), height: (pixelHeight * ratio).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }
}
