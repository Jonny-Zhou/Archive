//
//  LCSourceIconCache.swift
//  LiveContainerSwiftUI
//
//  The Sources pages' icon cache: memory over disk, keyed by
//  icon URL. Source icons used to ride AsyncImage's URLSession
//  cache, which dropped them under pressure and left rows
//  blank ("图标刷不出来"); this cache keeps them on disk,
//  shows them instantly, and refreshes them in the
//  background. Discipline (Jonny, 2026-12-16): icons are
//  downscaled to display size before storing, the whole cache
//  is capped at 50 MB with LRU eviction, one URL is stored
//  once, and a removed source's icons are purged with it.
//  Cleartext http icon URLs (thousands in aggregator
//  sources) are fetched over https first — their hosts
//  serve the same files there, and the http requests
//  fail on device while https succeeds. The cache lives in Caches, so the system may reclaim it
//  under storage pressure — icons simply download again.
//

import CryptoKit
import ImageIO
import UIKit

final class LCSourceIconCache {
    static let shared = LCSourceIconCache()

    /// Hard cap for the disk cache; eviction trims back to
    /// the soft target so it doesn't run on every store.
    private static let hardCapBytes = 50 * 1024 * 1024
    private static let softCapBytes = 45 * 1024 * 1024
    /// Icons are stored at most this many pixels on a side —
    /// the largest Sources slot is the detail sheet's 72pt,
    /// 216px at 3x; 180px keeps files at 5–20 KB.
    private static let maxPixelSize: CGFloat = 180
    /// A cached icon older than this is shown instantly and
    /// refreshed behind the scenes (stale-while-revalidate).
    private static let revalidateAfter: TimeInterval = 24 * 3600
    /// How long a failed icon stays negatively cached before
    /// the next row showing it retries the download.
    /// Transient failures (timeout, 5xx, 429) retry soon;
    /// permanent ones (404/410 on every candidate) are
    /// upstream-dead icons and stay cached far longer so
    /// scrolling doesn't refetch them.
    private static let negativeTTL: TimeInterval = 30
    private static let negativeTTLPermanent: TimeInterval = 3600
    /// Downloads in flight at once.
    private static let maxConcurrent = 6
    /// Prefetch downloads in flight at once. Prefetch runs
    /// through its own narrow gate before the shared one,
    /// so warming the next screen can never starve the
    /// rows actually on screen.
    private static let maxPrefetchConcurrent = 2
    /// Per-launch cap on individual failure log lines;
    /// beyond it only the aggregate stats line speaks.
    private static let maxFailureLogs = 20
    /// Minimum spacing between conditional
    /// revalidations of the same icon.
    private static let revalidateThrottle: TimeInterval = 3600
    /// Index saves are coalesced over this window:
    /// encoding the whole index on every access made
    /// the cache queue (and every queue.sync behind
    /// it) stall during scrolling.
    private static let indexSaveDebounce: TimeInterval = 2

    private struct Entry: Codable {
        var url: String
        var fileName: String
        var byteCount: Int
        var storedAt: TimeInterval
        var lastAccessAt: TimeInterval
        /// Source URLs whose apps referenced this icon; the
        /// entry is purged when its last source goes away.
        var sourceURLs: [String]
        /// HTTP validators from the response that stored
        /// this icon, for conditional revalidation: a
        /// refresh asks the server "changed?" and only a
        /// changed icon is downloaded again. Optional so
        /// indexes written before validators existed
        /// still decode.
        var etag: String?
        var lastModified: String?
    }

    private let queue = DispatchQueue(label: "lc.sourceIconCache", qos: .utility)
    private let memory = NSCache<NSString, UIImage>()
    private let session: URLSession
    private let semaphore = DispatchSemaphore(value: maxConcurrent)
    private let prefetchSemaphore = DispatchSemaphore(value: maxPrefetchConcurrent)
    private var entries: [String: Entry] = [:]
    private var negativeUntil: [String: Date] = [:]
    private var inFlight: [String: [(UIImage?) -> Void]] = [:]
    private var lastRevalidateAt: [String: TimeInterval] = [:]
    private var indexSaveScheduled = false
    private var totalBytes = 0
    private var indexDirty = false
    private var hitCount = 0
    private var missCount = 0
    private var failCount = 0
    private var upgradeCount = 0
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
        config.timeoutIntervalForRequest = 20
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: config)
        memory.countLimit = 400
        // Costs below are decoded bytes, so this
        // binds at roughly 200 icons; NSCache still
        // evicts under memory pressure on top.
        memory.totalCostLimit = 24 * 1024 * 1024
        queue.async { [weak self] in
            self?.loadIndex()
        }
    }

    // MARK: - Public API

    /// The icon for a URL, from memory or disk when held;
    /// downloads (bounded, retried) otherwise. A stale disk
    /// hit completes at once and refreshes in the background.
    /// Completion runs on the main queue.
    func icon(for url: URL, sourceURL: URL?, completion: @escaping (UIImage?) -> Void) {
        icon(for: url, sourceURL: sourceURL, priority: true, completion: completion)
    }

    private func icon(for url: URL, sourceURL: URL?, priority: Bool, completion: @escaping (UIImage?) -> Void) {
        let key = Self.key(for: url)
        if let image = memory.object(forKey: key as NSString) {
            queue.async { [weak self] in
                self?.noteAccess(key: key, sourceURL: sourceURL, hit: true)
                self?.maybeRevalidate(key: key, url: url)
            }
            DispatchQueue.main.async { completion(image) }
            return
        }
        queue.async { [weak self] in
            guard let self else { return }
            if let entry = entries[key], let image = loadFromDisk(key: key, entry: entry) {
                memory.setObject(image, forKey: key as NSString, cost: Self.decodedCost(image))
                noteAccess(key: key, sourceURL: sourceURL, hit: true)
                DispatchQueue.main.async { completion(image) }
                maybeRevalidate(key: key, url: url)
                return
            }
            noteAccess(key: key, sourceURL: sourceURL, hit: false)
            if let until = negativeUntil[key], until > Date() {
                failCount += 1
                logStatsIfNeeded()
                DispatchQueue.main.async { completion(nil) }
                return
            }
            if inFlight[key] != nil {
                inFlight[key]?.append(completion)
                return
            }
            inFlight[key] = [completion]
            download(key: key, candidates: Self.candidates(for: url), attempt: 0, priority: priority)
        }
    }

    /// Synchronous memory-tier lookup, for seeding a recreated
    /// cell without a placeholder flash.
    func cachedImage(for url: URL?) -> UIImage? {
        guard let url else { return nil }
        return memory.object(forKey: Self.key(for: url) as NSString)
    }

    /// Synchronous seed for a cell about to draw:
    /// memory tier only. It must never touch the disk
    /// or wait on the cache queue — view creation runs
    /// on the main thread, and the .8 disk seed
    /// (queue.sync + synchronous decode per cell)
    /// stalled source-page entry behind queue work
    /// such as full-index saves. Disk icons reach the
    /// memory tier through warmMemory(for:) and the
    /// async icon(for:) path, both off the main
    /// thread; a seed miss just means the async path
    /// fills the row a beat later.
    func seedImage(for url: URL?, targetPointSize: CGFloat?) -> UIImage? {
        guard let url else { return nil }
        return memory.object(forKey: Self.key(for: url) as NSString)
    }

    /// Loads disk-held icons into the memory tier
    /// without any network, so rows about to draw can
    /// seed synchronously. Decoding happens on the
    /// cache queue via ImageIO, pre-decoded to the
    /// stored size so first draw never decodes on
    /// the main thread. Icons not on disk are left
    /// to the async download path.
    func warmMemory(for urls: [URL]) {
        queue.async { [weak self] in
            guard let self else { return }
            for url in urls {
                let key = Self.key(for: url)
                guard memory.object(forKey: key as NSString) == nil,
                      let entry = entries[key],
                      let image = loadFromDisk(key: key, entry: entry) else { continue }
                memory.setObject(image, forKey: key as NSString, cost: Self.decodedCost(image))
            }
        }
    }

    /// Conditional revalidation for the given icons,
    /// whatever their age: the server answers 304 for
    /// an unchanged icon (the cached copy stays, its
    /// freshness clock resets) and only a changed icon
    /// downloads. Called when sources refresh, so a
    /// source that swapped its icon shows the new one
    /// without every visit refetching every icon.
    func revalidate(urls: [URL]) {
        queue.async { [weak self] in
            guard let self else { return }
            let now = Date().timeIntervalSince1970
            for url in urls {
                let key = Self.key(for: url)
                guard entries[key] != nil, inFlight[key] == nil else {
                    if entries[key] == nil {
                        icon(for: url, sourceURL: nil, priority: false) { _ in }
                    }
                    continue
                }
                // One conditional check per icon per
                // hour is plenty; source refreshes can
                // fire in bursts and each 304 used to
                // cost a full index save.
                if let last = lastRevalidateAt[key], now - last < Self.revalidateThrottle {
                    continue
                }
                lastRevalidateAt[key] = now
                inFlight[key] = []
                download(key: key, candidates: Self.candidates(for: url), attempt: 0, priority: false)
            }
        }
    }

    /// Async form of icon(for:sourceURL:completion:), for
    /// callers that don't track a source (dominant-color
    /// extraction, detail pages).
    func image(for url: URL) async -> UIImage? {
        await image(for: url, sourceURL: nil)
    }

    /// Async form carrying the referencing source, for
    /// the icon views' task-driven loads.
    func image(for url: URL, sourceURL: URL?) async -> UIImage? {
        await withCheckedContinuation { continuation in
            icon(for: url, sourceURL: sourceURL) { image in
                continuation.resume(returning: image)
            }
        }
    }

    /// Drop cached icons for the given URLs (source removed).
    func removeImages(for urls: [URL]) {
        queue.async { [weak self] in
            guard let self else { return }
            var removed = 0
            for url in urls {
                let key = Self.key(for: url)
                memory.removeObject(forKey: key as NSString)
                if let entry = entries[key] {
                    try? FileManager.default.removeItem(at: cacheDirectory.appendingPathComponent(entry.fileName))
                    totalBytes -= entry.byteCount
                    entries[key] = nil
                    removed += 1
                }
            }
            if removed > 0 {
                indexDirty = true
                flushIndex()
            }
        }
    }

    /// Warms the cache for rows about to show.
    func prefetch(_ requests: [(url: URL, sourceURL: URL?)]) {
        for request in requests {
            icon(for: request.url, sourceURL: request.sourceURL, priority: false) { _ in }
        }
    }

    /// Drops every icon only the removed source referenced.
    func purge(sourceURL: URL) {
        queue.async { [weak self] in
            guard let self else { return }
            let target = sourceURL.absoluteString
            var removed = 0
            for (key, entry) in entries where entry.sourceURLs.contains(target) {
                var entry = entry
                entry.sourceURLs.removeAll { $0 == target }
                if entry.sourceURLs.isEmpty {
                    try? FileManager.default.removeItem(at: cacheDirectory.appendingPathComponent(entry.fileName))
                    memory.removeObject(forKey: key as NSString)
                    totalBytes -= entry.byteCount
                    entries[key] = nil
                    removed += 1
                } else {
                    entries[key] = entry
                }
            }
            if removed > 0 {
                indexDirty = true
                flushIndex()
            }
            LCSourcePerfLog.log("iconcache purge source=\(sourceURL.host ?? target) removed=\(removed) sizeMB=\(sizeMB) entries=\(entries.count)")
        }
    }

    // MARK: - Download

    /// The URLs to try for an icon, best first. Aggregator
    /// sources hand out thousands of cleartext http icon
    /// URLs (8,536 of 23,468 in the canmore payload) whose
    /// hosts all serve the same file over https — the http
    /// endpoint only 301s there. On device the cleartext
    /// requests fail while https to the same host succeeds
    /// (Jonny's 2026-12-16 screenshot: every http icon a
    /// placeholder, every https icon loaded), so an http
    /// icon is fetched over https first and the original
    /// URL kept as fallback for hosts without TLS. The
    /// cache key stays the original URL either way.
    private static func candidates(for url: URL) -> [URL] {
        var base: [URL]
        if url.scheme?.lowercased() == "http",
           var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            components.scheme = "https"
            base = components.url.map { [$0, url] } ?? [url]
        } else {
            base = [url]
        }
        // GitHub-hosted icons (AltGallery serves all
        // 134 of its icons from raw.githubusercontent
        // as .webp) get their jsDelivr mirror first:
        // on networks where raw.githubusercontent is
        // slow or TLS-flaky the mirror answers
        // immediately, and the original stays as
        // fallback. The cache key remains the
        // original URL either way.
        if let mirror = jsDelivrMirror(for: base[0]) {
            return [mirror] + base
        }
        return base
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

    /// Downloads the first candidate that yields a decodable
    /// image. Each candidate gets two attempts (one retry
    /// for transient network noise) before the next is
    /// tried; a 404/410 moves on at once. Total failure is
    /// negatively cached — briefly for transient causes,
    /// long for upstream-dead icons — and logged with its
    /// status/error so a device log can name the cause.
    private func download(key: String, candidates: [URL], attempt: Int, priority: Bool) {
        guard let url = candidates.first else {
            queue.async { [weak self] in
                guard let self else { return }
                negativeUntil[key] = Date().addingTimeInterval(Self.negativeTTL)
                failCount += 1
                logStatsIfNeeded()
                finish(key: key, image: nil)
            }
            return
        }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            if !priority { prefetchSemaphore.wait() }
            semaphore.wait()
            var request = URLRequest(url: url)
            request.setValue("LiveContainer", forHTTPHeaderField: "User-Agent")
            // Conditional revalidation when this icon is
            // already stored: unchanged icons answer 304
            // and cost no download.
            let validators: (etag: String?, lastModified: String?) = queue.sync {
                (self.entries[key]?.etag, self.entries[key]?.lastModified)
            }
            if let etag = validators.etag {
                request.setValue(etag, forHTTPHeaderField: "If-None-Match")
            }
            if let lastModified = validators.lastModified {
                request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since")
            }
            let task = session.dataTask(with: request) { [weak self] data, response, error in
                guard let self else { return }
                semaphore.signal()
                if !priority { prefetchSemaphore.signal() }
                let httpResponse = response as? HTTPURLResponse
                let status = httpResponse?.statusCode ?? 0
                if status == 304 {
                    // Unchanged: keep the stored icon,
                    // restart its freshness clock, and
                    // hand waiters the disk copy. If the
                    // file is gone (Caches reclaim), fall
                    // through to a full download instead
                    // of completing waiters with nil —
                    // a nil here used to blank icons
                    // rows were already showing.
                    queue.async { [weak self] in
                        guard let self else { return }
                        if var entry = entries[key] {
                            entry.storedAt = Date().timeIntervalSince1970
                            entries[key] = entry
                            indexDirty = true
                            saveIndexIfNeeded()
                            if let image = loadFromDisk(key: key, entry: entry) {
                                memory.setObject(image, forKey: key as NSString, cost: Self.decodedCost(image))
                                finish(key: key, image: image)
                                return
                            }
                        }
                        download(key: key, candidates: candidates, attempt: 0, priority: priority)
                    }
                    return
                }
                if let data, error == nil, status == 200 || status == 0,
                   let image = UIImage(data: data) {
                    if url.scheme?.lowercased() == "https", candidates.count > 1 {
                        queue.async { [weak self] in self?.upgradeCount += 1 }
                    }
                    store(image, key: key, url: url,
                          etag: httpResponse?.value(forHTTPHeaderField: "ETag"),
                          lastModified: httpResponse?.value(forHTTPHeaderField: "Last-Modified"))
                    return
                }
                let permanent = status == 404 || status == 410
                if !permanent, attempt < 1 {
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) { [weak self] in
                        self?.download(key: key, candidates: candidates, attempt: attempt + 1, priority: priority)
                    }
                    return
                }
                if candidates.count > 1 {
                    download(key: key, candidates: Array(candidates.dropFirst()), attempt: 0, priority: priority)
                    return
                }
                queue.async { [weak self] in
                    guard let self else { return }
                    logFailure(url: url, status: status, error: error)
                    logStatsIfNeeded()
                    // A failed background revalidation
                    // must not blank an icon rows are
                    // showing: complete waiters with the
                    // cached copy and skip negative
                    // caching (the copy is still valid).
                    // Only a key with nothing cached is
                    // negatively cached.
                    if let entry = entries[key], let image = loadFromDisk(key: key, entry: entry) {
                        memory.setObject(image, forKey: key as NSString, cost: Self.decodedCost(image))
                        finish(key: key, image: image)
                        return
                    }
                    negativeUntil[key] = Date().addingTimeInterval(permanent ? Self.negativeTTLPermanent : Self.negativeTTL)
                    failCount += 1
                    finish(key: key, image: nil)
                }
            }
            task.resume()
        }
    }

    /// One bounded log line per failed icon download, so a
    /// device log shows the failing host, HTTP status, and
    /// URL error code instead of only aggregate counts.
    private func logFailure(url: URL, status: Int, error: Error?) {
        guard failureLogs < Self.maxFailureLogs else { return }
        failureLogs += 1
        let nsError = error as NSError?
        let errText = nsError.map { "\($0.domain):\($0.code)" } ?? "none"
        LCSourcePerfLog.log("iconcache fail host=\(url.host ?? "?") scheme=\(url.scheme ?? "?") status=\(status) err=\(errText)")
    }

    /// Downscales, re-encodes, stores, evicts, and completes
    /// everyone waiting on this key.
    private func store(_ image: UIImage, key: String, url: URL, etag: String? = nil, lastModified: String? = nil) {
        queue.async { [weak self] in
            guard let self else { return }
            let scaled = Self.downscaled(image)
            let hasAlpha = scaled.cgImage.map {
                let info = $0.alphaInfo
                return info == .first || info == .last || info == .premultipliedFirst || info == .premultipliedLast
            } ?? false
            let data = hasAlpha ? scaled.pngData() : scaled.jpegData(compressionQuality: 0.85)
            guard let data else {
                negativeUntil[key] = Date().addingTimeInterval(Self.negativeTTL)
                failCount += 1
                finish(key: key, image: nil)
                return
            }
            try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
            let fileName = key + (hasAlpha ? ".png" : ".jpg")
            do {
                try data.write(to: cacheDirectory.appendingPathComponent(fileName), options: .atomic)
            } catch {
                finish(key: key, image: scaled)
                return
            }
            if let old = entries[key] {
                totalBytes -= old.byteCount
                if old.fileName != fileName {
                    try? FileManager.default.removeItem(at: cacheDirectory.appendingPathComponent(old.fileName))
                }
            }
            let now = Date().timeIntervalSince1970
            var entry = Entry(url: url.absoluteString, fileName: fileName, byteCount: data.count,
                              storedAt: now, lastAccessAt: now, sourceURLs: entries[key]?.sourceURLs ?? [],
                              etag: etag, lastModified: lastModified)
            if entry.sourceURLs.isEmpty {
                entry.sourceURLs = []
            }
            entries[key] = entry
            totalBytes += data.count
            negativeUntil[key] = nil
            memory.setObject(scaled, forKey: key as NSString, cost: Self.decodedCost(scaled))
            indexDirty = true
            evictIfNeeded()
            saveIndexIfNeeded()
            finish(key: key, image: scaled)
        }
    }

    private func finish(key: String, image: UIImage?) {
        let waiters = inFlight[key] ?? []
        inFlight[key] = nil
        guard !waiters.isEmpty else { return }
        DispatchQueue.main.async {
            for waiter in waiters {
                waiter(image)
            }
        }
    }

    private func maybeRevalidate(key: String, url: URL) {
        guard let entry = entries[key],
              Date().timeIntervalSince1970 - entry.storedAt > Self.revalidateAfter,
              inFlight[key] == nil else { return }
        inFlight[key] = []
        download(key: key, candidates: Self.candidates(for: url), attempt: 0, priority: false)
    }

    // MARK: - Bookkeeping

    private func noteAccess(key: String, sourceURL: URL?, hit: Bool) {
        if hit { hitCount += 1 } else { missCount += 1 }
        loadsSinceLog += 1
        if var entry = entries[key] {
            // Only persist when something durable
            // changed: a new referencing source, or
            // an access time stale enough to matter
            // for LRU. Marking the index dirty on
            // every hit made each stats flush encode
            // and write the whole index.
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
        logStatsIfNeeded()
    }

    private var sizeMB: String {
        String(format: "%.1f", Double(totalBytes) / 1024 / 1024)
    }

    private func logStatsIfNeeded() {
        guard loadsSinceLog >= 50 else { return }
        loadsSinceLog = 0
        LCSourcePerfLog.log("iconcache hit=\(hitCount) miss=\(missCount) fail=\(failCount) upgraded=\(upgradeCount) sizeMB=\(sizeMB) entries=\(entries.count)")
        saveIndexIfNeeded()
    }

    private func evictIfNeeded() {
        guard totalBytes > Self.hardCapBytes else { return }
        let sorted = entries.sorted { $0.value.lastAccessAt < $1.value.lastAccessAt }
        var evicted = 0
        for (key, entry) in sorted {
            if totalBytes <= Self.softCapBytes { break }
            try? FileManager.default.removeItem(at: cacheDirectory.appendingPathComponent(entry.fileName))
            memory.removeObject(forKey: key as NSString)
            totalBytes -= entry.byteCount
            entries[key] = nil
            evicted += 1
        }
        if evicted > 0 {
            indexDirty = true
            LCSourcePerfLog.log("iconcache evict count=\(evicted) sizeMB=\(sizeMB) entries=\(entries.count)")
        }
    }

    private func loadFromDisk(key: String, entry: Entry) -> UIImage? {
        let path = cacheDirectory.appendingPathComponent(entry.fileName)
        // Pre-decode via ImageIO on this queue:
        // UIImage(data:) defers decoding to first
        // draw, which happens on the main thread.
        guard let image = Self.decodeThumbnail(at: path, maxPixels: Int(Self.maxPixelSize)) else {
            // The system reclaimed the file (Caches): drop
            // the entry and let the caller download again.
            // The key is the caller's — recomputing it
            // from entry.url misses whenever the stored
            // URL is the https-upgraded candidate, which
            // left the dead entry (and its bytes) behind.
            entries[key] = nil
            totalBytes -= entry.byteCount
            indexDirty = true
            return nil
        }
        return image
    }

    /// Decodes a stored icon file straight to at most
    /// maxPixels on a side via ImageIO, which reads
    /// just enough of the file for the thumbnail.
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

    private func loadIndex() {
        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) else {
            entries = [:]
            totalBytes = 0
            return
        }
        entries = decoded
        totalBytes = decoded.values.reduce(0) { $0 + $1.byteCount }
        LCSourcePerfLog.log("iconcache load sizeMB=\(sizeMB) entries=\(entries.count)")
    }

    /// Coalesced index save: the first dirty mark
    /// schedules one encode+write a couple of
    /// seconds out; marks inside the window ride
    /// along. Durability-critical paths (purge,
    /// removal) call flushIndex() instead.
    private func saveIndexIfNeeded() {
        guard indexDirty, !indexSaveScheduled else { return }
        indexSaveScheduled = true
        queue.asyncAfter(deadline: .now() + Self.indexSaveDebounce) { [weak self] in
            guard let self else { return }
            indexSaveScheduled = false
            flushIndex()
        }
    }

    private func flushIndex() {
        guard indexDirty else { return }
        indexDirty = false
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        try? data.write(to: indexURL, options: .atomic)
    }

    // MARK: - Helpers

    /// Decoded RGBA bytes — what the memory tier
    /// actually holds. (The file's byte count
    /// understates it by an order of magnitude.)
    private static func decodedCost(_ image: UIImage) -> Int {
        Int(image.size.width * image.scale * image.size.height * image.scale) * 4
    }

    private static func key(for url: URL) -> String {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func downscaled(_ image: UIImage) -> UIImage {
        let pixelWidth = image.size.width * image.scale
        let pixelHeight = image.size.height * image.scale
        let longest = max(pixelWidth, pixelHeight)
        guard longest > maxPixelSize, longest > 0 else { return image }
        let ratio = maxPixelSize / longest
        let target = CGSize(width: (pixelWidth * ratio).rounded(), height: (pixelHeight * ratio).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }
}
