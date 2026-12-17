//
//  LCDownloadEngine.swift
//  LiveContainerSwiftUI
//
//  Resumable, segmented, background download engine
//  for IPA downloads.
//
//  - Background URLSession (fixed identifier): transfers
//    continue while LC is backgrounded or killed; on
//    relaunch the engine reattaches to the system's
//    tasks and picks every job back up. Downloads are
//    owned here, never by a view, so tab switches and
//    view disappearances cannot cancel or error them.
//  - Resume survives everything: every job persists
//    its URL, route, total size, ETag / Last-Modified
//    validators and per-segment byte counts (jobs.json
//    next to the partial files) and resumes with Range
//    requests (If-Range guarded).
//  - Route selection （择优）: GitHub-hosted downloads
//    race candidate routes (direct, jsDelivr for raw
//    files, public gh-proxy mirrors) with a 64 KB
//    range probe; the fastest range-capable route
//    carries the transfer and is remembered per host.
//    A route that fails mid-download falls back to
//    the next candidate and resumes from the partial
//    bytes. Transfers start immediately on the
//    known-best route (or direct) while probes run in
//    parallel; a clearly faster route takes over only
//    while little has arrived.
//  - Segmented multi-connection downloads when the
//    route supports Range: >= 8 MB -> 4 segments,
//    >= 2 MB -> 2, smaller -> 1.
//  - Concurrency caps: at most 3 jobs active at once
//    and at most 6 segment connections in flight
//    across all jobs. Installs stay serial upstream.
//  - Transient segment failures retry with backoff
//    (3 retries), then the route falls back; only a
//    job that exhausts routes and retries fails.
//  - Partial data lives in one bounded directory: at
//    most 6 unfinished/finished-not-installed jobs
//    are kept, and anything untouched for 7 days is
//    pruned.
//  - Every job continuation is resumed exactly once:
//    whoever takes the continuation list out of the
//    job owns the resume, so finish / fail / cancel
//    can never double-resume.
//

import CryptoKit
import Foundation

enum LCDownloadError: LocalizedError {
    case cancelled
    case http(Int)
    case invalidResponse
    case incomplete

    var errorDescription: String? {
        switch self {
        case .cancelled:
            return "lc.download.cancelled".loc
        case .http(let status):
            return "lc.download.httpError %lld".localizeWithFormat(status)
        case .invalidResponse:
            return "lc.download.invalidResponse".loc
        case .incomplete:
            return "lc.download.incomplete".loc
        }
    }
}

/// Snapshot of one persisted download job, for the
/// Sources 下载 page: what the engine holds for it
/// (partial segments or a finished IPA), how far it
/// got, and whether it is still transferring.
struct LCDownloadRecordInfo: Identifiable {
    enum Status {
        case downloading
        case paused
        case completed
        case failed
    }

    let id: String
    let name: String
    let iconURL: URL?
    let bundleId: String?
    let downloadURL: URL
    /// Expected total size; negative when unknown.
    let totalBytes: Int64
    let receivedBytes: Int64
    /// Bytes the job's files currently occupy on disk.
    let storedBytes: Int64
    let updatedAt: Date
    let status: Status
    /// The engine is actively transferring (or queued
    /// to transfer) this job.
    let isActive: Bool
    let hasCompletedFile: Bool
}

final class LCDownloadEngine: NSObject {
    static let shared = LCDownloadEngine()

    // MARK: - Tunables

    private static let maxActiveJobs = 3
    private static let maxSegmentConnections = 6
    private static let maxRetainedJobs = 6
    private static let retentionInterval: TimeInterval = 7 * 24 * 3600
    private static let segmentThreshold4: Int64 = 8 * 1024 * 1024
    private static let segmentThreshold2: Int64 = 2 * 1024 * 1024
    /// Transient-failure retries per segment before the
    /// route falls back (delays in seconds).
    private static let segmentRetryDelays: [TimeInterval] = [1, 3, 6]
    private static let probeByteCount: Int64 = 64 * 1024
    private static let probeTimeout: TimeInterval = 20
    /// A probed route only displaces the route already
    /// transferring when it is this much faster and
    /// little has arrived yet.
    private static let routeSwitchSpeedFactor = 1.5
    private static let routeSwitchMaxReceived: Int64 = 1024 * 1024
    private static let backgroundIdentifier = "com.kdt.livecontainer.downloads"
    private static let routeWinnersKey = "LCDownloadRouteWinners"

    // MARK: - Routes

    private struct Route {
        let kind: String
        let url: URL
    }

    /// Candidate routes for a download URL, direct
    /// first. GitHub hosts get mirror candidates;
    /// everything else downloads direct.
    private static func candidateRoutes(for url: URL) -> [Route] {
        var routes = [Route(kind: "direct", url: url)]
        guard let host = url.host?.lowercased() else { return routes }
        if host == "raw.githubusercontent.com" {
            // /<user>/<repo>/<branch>/<path...>
            let parts = url.path.split(separator: "/").map(String.init)
            if parts.count >= 4 {
                let mirror = "https://cdn.jsdelivr.net/gh/\(parts[0])/\(parts[1])@\(parts[2])/\(parts[3...].joined(separator: "/"))"
                if let mirrorURL = URL(string: mirror) {
                    routes.append(Route(kind: "jsdelivr", url: mirrorURL))
                }
            }
        }
        if host == "github.com" || host == "raw.githubusercontent.com" {
            for proxy in ["gh-proxy.com", "ghfast.top", "mirror.ghproxy.com", "ghproxy.net"] {
                if let proxyURL = URL(string: "https://\(proxy)/\(url.absoluteString)") {
                    routes.append(Route(kind: proxy, url: proxyURL))
                }
            }
        }
        return routes
    }

    private func rememberedRouteKind(for url: URL) -> String? {
        guard let host = url.host?.lowercased() else { return nil }
        let winners = UserDefaults.standard.dictionary(forKey: Self.routeWinnersKey) as? [String: String]
        return winners?[host]
    }

    private func rememberRouteKind(_ kind: String, for url: URL) {
        guard let host = url.host?.lowercased() else { return }
        var winners = UserDefaults.standard.dictionary(forKey: Self.routeWinnersKey) as? [String: String] ?? [:]
        winners[host] = kind
        UserDefaults.standard.set(winners, forKey: Self.routeWinnersKey)
    }

    // MARK: - Persisted state

    private struct Segment: Codable {
        var start: Int64
        /// Inclusive end offset; -1 means open-ended (unknown total).
        var end: Int64
        var received: Int64 = 0
        /// Bytes already in the segment file when the
        /// current task started; the task's cumulative
        /// written count adds onto this.
        var taskBase: Int64 = 0
        /// The segment's stream ended cleanly (covers the
        /// open-ended and zero-byte cases length math can't).
        var finished: Bool = false

        var length: Int64 { end >= 0 ? end - start + 1 : -1 }
        var isComplete: Bool { finished || (end >= 0 && received >= length) }

        init(start: Int64, end: Int64) {
            self.start = start
            self.end = end
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            start = try container.decode(Int64.self, forKey: .start)
            end = try container.decode(Int64.self, forKey: .end)
            received = try container.decodeIfPresent(Int64.self, forKey: .received) ?? 0
            taskBase = try container.decodeIfPresent(Int64.self, forKey: .taskBase) ?? received
            finished = try container.decodeIfPresent(Bool.self, forKey: .finished) ?? false
        }
    }

    private enum JobStatus: String, Codable {
        case active
        case paused
        case completed
        case failed
    }

    private struct JobRecord: Codable {
        var id: String
        var urlString: String
        var name: String
        var iconURLString: String?
        var bundleId: String?
        var totalBytes: Int64 = -1
        var etag: String?
        var lastModified: String?
        var supportsRanges: Bool = false
        var segments: [Segment] = []
        var status: JobStatus = .paused
        var updatedAt: TimeInterval = 0
        /// Winning route for this job (nil = direct).
        var routeURLString: String?
        var routeKind: String?
        /// Route kinds that already failed this job.
        var failedRouteKinds: [String] = []
        /// Whether a segment plan exists (probes done
        /// at least once). Optimistic single-stream
        /// starts run before this flips.
        var planned: Bool = false

        init(id: String, urlString: String, name: String, iconURLString: String?, bundleId: String?, updatedAt: TimeInterval) {
            self.id = id
            self.urlString = urlString
            self.name = name
            self.iconURLString = iconURLString
            self.bundleId = bundleId
            self.updatedAt = updatedAt
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(String.self, forKey: .id)
            urlString = try container.decode(String.self, forKey: .urlString)
            name = try container.decode(String.self, forKey: .name)
            iconURLString = try container.decodeIfPresent(String.self, forKey: .iconURLString)
            bundleId = try container.decodeIfPresent(String.self, forKey: .bundleId)
            totalBytes = try container.decodeIfPresent(Int64.self, forKey: .totalBytes) ?? -1
            etag = try container.decodeIfPresent(String.self, forKey: .etag)
            lastModified = try container.decodeIfPresent(String.self, forKey: .lastModified)
            supportsRanges = try container.decodeIfPresent(Bool.self, forKey: .supportsRanges) ?? false
            segments = try container.decodeIfPresent([Segment].self, forKey: .segments) ?? []
            status = try container.decodeIfPresent(JobStatus.self, forKey: .status) ?? .paused
            updatedAt = try container.decodeIfPresent(TimeInterval.self, forKey: .updatedAt) ?? 0
            routeURLString = try container.decodeIfPresent(String.self, forKey: .routeURLString)
            routeKind = try container.decodeIfPresent(String.self, forKey: .routeKind)
            failedRouteKinds = try container.decodeIfPresent([String].self, forKey: .failedRouteKinds) ?? []
            planned = try container.decodeIfPresent(Bool.self, forKey: .planned) ?? !segments.isEmpty
        }
    }

    // MARK: - Runtime state (all touched only on `queue`)

    private final class Job {
        var record: JobRecord
        var progressHandlers: [(Int64, Int64) -> Void] = []
        var continuations: [CheckedContinuation<URL, Error>] = []
        var segmentTasks: [Int: URLSessionDownloadTask] = [:]
        var segmentRetries: [Int: Int] = [:]
        var isActive = false
        var isCancelled = false
        var lastPersistAt: Date = .distantPast
        var lastProgressReportAt: Date = .distantPast
        /// Set when a segment response proves the route
        /// will not honor ranges for this job; the job
        /// restarts as a single stream.
        var needsSingleStreamRestart = false
        /// Route probe race state.
        var probing = false
        var probeTasks: [String: URLSessionDownloadTask] = [:]
        var probeStartedAt: [String: Date] = [:]
        var probeResults: [String: ProbeResult] = [:]
        /// Monotonic token so stale probe completions
        /// from a superseded race are ignored.
        var probeGeneration = 0
        /// Tap→first-byte measurement.
        var downloadStartedAt: Date?
        var firstByteLogged = false

        init(record: JobRecord) {
            self.record = record
        }

        var receivedBytes: Int64 {
            record.segments.reduce(0) { $0 + $1.received }
        }

        var routeURL: URL? {
            if let routeURLString = record.routeURLString {
                return URL(string: routeURLString)
            }
            return URL(string: record.urlString)
        }
    }

    private struct ProbeResult {
        var elapsed: TimeInterval
        var supportsRanges: Bool
        var totalBytes: Int64
        var etag: String?
        var lastModified: String?
        var statusCode: Int
    }

    private let queue = DispatchQueue(label: "lc.download.engine")
    private var jobs: [String: Job] = [:]
    private var session: URLSession!

    /// Set by the app delegate from
    /// handleEventsForBackgroundURLSession; called
    /// once the background session has no more events.
    var backgroundCompletionHandler: (() -> Void)?

    /// Fired (on the engine queue) whenever persisted
    /// job state changes, so the model can republish
    /// download records without polling.
    var onRecordsChanged: (() -> Void)?

    private var baseDirectory: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return support.appendingPathComponent("LCDownloads", isDirectory: true)
    }

    private var partialsDirectory: URL {
        baseDirectory.appendingPathComponent("partials", isDirectory: true)
    }

    private var completedDirectory: URL {
        baseDirectory.appendingPathComponent("completed", isDirectory: true)
    }

    private var recordsURL: URL {
        baseDirectory.appendingPathComponent("jobs.json")
    }

    private override init() {
        super.init()
        let config = URLSessionConfiguration.background(withIdentifier: Self.backgroundIdentifier)
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        config.timeoutIntervalForRequest = 60
        config.httpMaximumConnectionsPerHost = Self.maxSegmentConnections
        let delegateQueue = OperationQueue()
        delegateQueue.maxConcurrentOperationCount = 1
        session = URLSession(configuration: config, delegate: self, delegateQueue: delegateQueue)
        queue.sync {
            loadRecords()
            pruneRetainedJobs()
        }
        // Reattach to transfers the system kept running
        // while LC was suspended or killed.
        session.getAllTasks { [weak self] tasks in
            guard let self else { return }
            self.queue.async {
                self.reattachLocked(tasks: tasks)
            }
        }
    }

    private func log(_ message: String) {
        LCDebugLog.append("LCDownload.log", message)
    }

    // MARK: - Public API

    static func jobId(for url: URL) -> String {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        return String(digest.map { String(format: "%02x", $0) }.joined().prefix(24))
    }

    /// Creates (or refreshes) the persisted job record
    /// without starting the transfer. Runs on the
    /// engine queue: the record exists before any
    /// records snapshot taken after this call, and no
    /// disk work happens on the caller's thread.
    @discardableResult
    func registerJob(url: URL, name: String, iconURL: URL?, bundleId: String?) -> String {
        let jobId = Self.jobId(for: url)
        queue.async { [weak self] in
            guard let self else { return }
            let job = self.jobLocked(id: jobId, url: url, name: name, iconURL: iconURL, bundleId: bundleId)
            if job.record.status != .completed {
                job.record.status = .active
            }
            job.record.updatedAt = Date().timeIntervalSince1970
            self.persistLocked()
        }
        return jobId
    }

    /// Downloads `url`, resuming any persisted partial state.
    /// Concurrent calls for the same URL share one job.
    /// Returns the completed file (owned by the engine; call
    /// `consume(jobId:)` after installing from it).
    func download(url: URL,
                  name: String,
                  iconURL: URL?,
                  bundleId: String?,
                  progress: @escaping (Int64, Int64) -> Void) async throws -> URL {
        let jobId = Self.jobId(for: url)
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: LCDownloadError.cancelled)
                    return
                }
                let job = self.jobLocked(id: jobId, url: url, name: name, iconURL: iconURL, bundleId: bundleId)
                if job.record.status == .completed, let file = self.completedFileLocked(jobId: jobId) {
                    progress(job.record.totalBytes, job.record.totalBytes)
                    continuation.resume(returning: file)
                    return
                }
                job.continuations.append(continuation)
                job.progressHandlers.append(progress)
                job.isCancelled = false
                job.record.status = .active
                job.record.updatedAt = Date().timeIntervalSince1970
                if job.downloadStartedAt == nil {
                    job.downloadStartedAt = Date()
                    job.firstByteLogged = false
                }
                self.persistLocked()
                progress(job.receivedBytes, job.record.totalBytes)
                self.pumpLocked()
            }
        }
    }

    /// Stops the job's connections and fails its waiters with
    /// `.cancelled`. Partial data and resume state are kept,
    /// so starting the same download again resumes.
    func cancel(jobId: String) {
        queue.async { [weak self] in
            guard let self, let job = self.jobs[jobId] else { return }
            job.isCancelled = true
            self.finishJobLocked(job, result: .failure(LCDownloadError.cancelled), status: .paused)
        }
    }

    /// Cancels and deletes everything held for the job.
    func discard(jobId: String) {
        queue.async { [weak self] in
            guard let self, let job = self.jobs[jobId] else { return }
            job.isCancelled = true
            self.finishJobLocked(job, result: .failure(LCDownloadError.cancelled), status: .paused)
            self.deleteJobFilesLocked(job)
            self.jobs[jobId] = nil
            self.persistLocked()
        }
    }

    /// Deletes every non-active job's partial/completed data.
    /// Returns the number of bytes freed.
    @discardableResult
    func discardAllPartials() -> Int64 {
        queue.sync {
            var freed: Int64 = 0
            // A job with waiters is mid-download even
            // before its first segment starts; deleting
            // it would leave those waiters unresumed.
            for (id, job) in jobs where !job.isActive && job.continuations.isEmpty {
                freed += jobFilesSizeLocked(job)
                deleteJobFilesLocked(job)
                jobs[id] = nil
            }
            persistLocked()
            return freed
        }
    }

    /// Snapshots of every persisted job, newest
    /// activity first.
    func records() -> [LCDownloadRecordInfo] {
        queue.sync { recordsLocked() }
    }

    private func recordsLocked() -> [LCDownloadRecordInfo] {
        jobs.values.compactMap { job -> LCDownloadRecordInfo? in
            guard let url = URL(string: job.record.urlString) else { return nil }
            let active = job.isActive || job.record.status == .active
            let status: LCDownloadRecordInfo.Status
            if active {
                status = .downloading
            } else if job.record.status == .completed {
                status = .completed
            } else if job.record.status == .failed {
                status = .failed
            } else {
                status = .paused
            }
            return LCDownloadRecordInfo(
                id: job.record.id,
                name: job.record.name,
                iconURL: job.record.iconURLString.flatMap { URL(string: $0) },
                bundleId: job.record.bundleId,
                downloadURL: url,
                totalBytes: job.record.totalBytes,
                receivedBytes: job.receivedBytes,
                storedBytes: jobFilesSizeLocked(job),
                updatedAt: Date(timeIntervalSince1970: job.record.updatedAt),
                status: status,
                isActive: active,
                hasCompletedFile: completedFileLocked(jobId: job.record.id) != nil
            )
        }
        .sorted { $0.updatedAt > $1.updatedAt }
    }

    /// Deletes every job's record and files except
    /// active transfers, jobs with waiters, and the
    /// excluded ids (jobs an install is currently
    /// reading from). Returns how many jobs were
    /// deleted.
    @discardableResult
    func discardAll(excludingJobIds: Set<String>) -> Int {
        queue.sync {
            var deleted = 0
            for (id, job) in jobs
            where !job.isActive && job.continuations.isEmpty && !excludingJobIds.contains(id) {
                deleteJobFilesLocked(job)
                jobs[id] = nil
                deleted += 1
            }
            if deleted > 0 {
                persistLocked()
            }
            return deleted
        }
    }

    /// Total bytes currently held in partial + completed files.
    func heldBytes() -> Int64 {
        queue.sync {
            jobs.values.reduce(0) { $0 + jobFilesSizeLocked($1) }
        }
    }

    /// The finished file for a job, if it already downloaded.
    func completedFile(jobId: String) -> URL? {
        queue.sync { completedFileLocked(jobId: jobId) }
    }

    /// Removes a completed job after its file was installed.
    func consume(jobId: String) {
        queue.async { [weak self] in
            guard let self, let job = self.jobs[jobId] else { return }
            self.deleteJobFilesLocked(job)
            self.jobs[jobId] = nil
            self.persistLocked()
        }
    }

    /// Installs to re-queue after an app restart: jobs that
    /// were downloading, paused, failed, or finished but not
    /// yet installed.
    func restorableInstalls() -> [PendingInstall] {
        queue.sync {
            jobs.values
                .sorted { $0.record.updatedAt < $1.record.updatedAt }
                .compactMap { job in
                    guard let url = URL(string: job.record.urlString) else { return nil }
                    var pending = PendingInstall(
                        name: job.record.name,
                        iconURL: job.record.iconURLString.flatMap { URL(string: $0) },
                        bundleId: job.record.bundleId,
                        phase: .downloading,
                        downloadURL: url
                    )
                    pending.downloadJobId = job.record.id
                    pending.fromSource = true
                    pending.downloadedBytes = job.receivedBytes
                    pending.totalBytes = job.record.totalBytes
                    pending.downloadProgress = job.record.totalBytes > 0
                        ? Float(job.receivedBytes) / Float(job.record.totalBytes)
                        : -1
                    return pending
                }
        }
    }

    // MARK: - Job lookup / persistence (queue only)

    private func jobLocked(id: String, url: URL, name: String, iconURL: URL?, bundleId: String?) -> Job {
        if let job = jobs[id] {
            job.record.name = name
            job.record.iconURLString = iconURL?.absoluteString
            job.record.bundleId = bundleId
            return job
        }
        let record = JobRecord(
            id: id,
            urlString: url.absoluteString,
            name: name,
            iconURLString: iconURL?.absoluteString,
            bundleId: bundleId,
            updatedAt: Date().timeIntervalSince1970
        )
        let job = Job(record: record)
        jobs[id] = job
        return job
    }

    private func loadRecords() {
        ensureDirectories()
        guard let data = try? Data(contentsOf: recordsURL),
              let records = try? JSONDecoder().decode([JobRecord].self, from: data) else {
            return
        }
        for var record in records {
            if record.status == .active {
                record.status = .paused
            }
            // Trust the files on disk over the record: a
            // segment's received count is its file size,
            // unless a reattached task reports more.
            for index in record.segments.indices {
                let size = fileSize(segmentURL(jobId: record.id, index: index))
                if record.segments[index].end >= 0 {
                    record.segments[index].received = min(size, record.segments[index].length)
                    if record.segments[index].received >= record.segments[index].length {
                        record.segments[index].finished = true
                    }
                } else {
                    record.segments[index].received = size
                }
                record.segments[index].taskBase = record.segments[index].received
            }
            if record.status == .completed, completedFileLocked(jobId: record.id) == nil {
                record.status = .paused
            }
            jobs[record.id] = Job(record: record)
        }
    }

    private func persistLocked() {
        ensureDirectories()
        let records = jobs.values.map { $0.record }
        guard let data = try? JSONEncoder().encode(records) else { return }
        try? data.write(to: recordsURL, options: .atomic)
        onRecordsChanged?()
    }

    private func persistThrottledLocked(_ job: Job) {
        let now = Date()
        guard now.timeIntervalSince(job.lastPersistAt) >= 1 else { return }
        job.lastPersistAt = now
        job.record.updatedAt = now.timeIntervalSince1970
        persistLocked()
    }

    private func pruneRetainedJobs() {
        let now = Date().timeIntervalSince1970
        let sorted = jobs.values.sorted { $0.record.updatedAt < $1.record.updatedAt }
        var retained = sorted.count
        for job in sorted {
            let expired = now - job.record.updatedAt > Self.retentionInterval
            if expired || retained > Self.maxRetainedJobs {
                deleteJobFilesLocked(job)
                jobs[job.record.id] = nil
                retained -= 1
            }
        }
        persistLocked()
    }

    private func ensureDirectories() {
        try? FileManager.default.createDirectory(at: partialsDirectory, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: completedDirectory, withIntermediateDirectories: true)
    }

    private func segmentURL(jobId: String, index: Int) -> URL {
        partialsDirectory.appendingPathComponent("\(jobId).seg\(index).part")
    }

    private func completedURL(jobId: String) -> URL {
        completedDirectory.appendingPathComponent("\(jobId).ipa")
    }

    private func completedFileLocked(jobId: String) -> URL? {
        let url = completedURL(jobId: jobId)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    private func fileSize(_ url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    private func jobFilesSizeLocked(_ job: Job) -> Int64 {
        var total: Int64 = 0
        for index in job.record.segments.indices {
            total += fileSize(segmentURL(jobId: job.record.id, index: index))
        }
        total += fileSize(completedURL(jobId: job.record.id))
        return total
    }

    private func deleteJobFilesLocked(_ job: Job) {
        for index in job.record.segments.indices {
            try? FileManager.default.removeItem(at: segmentURL(jobId: job.record.id, index: index))
        }
        try? FileManager.default.removeItem(at: completedURL(jobId: job.record.id))
    }

    // MARK: - Reattach (queue only)

    /// Adopts download tasks the system kept alive
    /// across suspension/kill. Segment tasks rejoin
    /// their job (progress resumes from the task's
    /// cumulative count); probe tasks are dropped —
    /// probing restarts cleanly if still needed.
    private func reattachLocked(tasks: [URLSessionTask]) {
        var adopted = 0
        for task in tasks {
            guard let downloadTask = task as? URLSessionDownloadTask,
                  let description = task.taskDescription else { continue }
            let parts = description.split(separator: ":")
            if parts.count == 3, parts[0] == "segment", let index = Int(parts[2]) {
                let jobId = String(parts[1])
                guard let job = jobs[jobId], index < job.record.segments.count else {
                    downloadTask.cancel()
                    continue
                }
                if job.segmentTasks[index] == nil {
                    job.segmentTasks[index] = downloadTask
                    job.isActive = true
                    job.record.status = .active
                    adopted += 1
                } else {
                    downloadTask.cancel()
                }
            } else {
                downloadTask.cancel()
            }
        }
        if adopted > 0 {
            log("reattach adopted=\(adopted)")
            persistLocked()
        }
        pumpLocked()
    }

    // MARK: - Scheduling (queue only)

    private func pumpLocked() {
        let activeJobs = jobs.values.filter { $0.isActive }.count
        var slots = Self.maxActiveJobs - activeJobs
        if slots > 0 {
            for job in jobs.values.sorted(by: { $0.record.updatedAt < $1.record.updatedAt })
            where !job.isActive && !job.continuations.isEmpty && !job.isCancelled {
                job.isActive = true
                startJobLocked(job)
                slots -= 1
                if slots == 0 { break }
            }
        }
        // Fill segment connections for active jobs.
        for job in jobs.values where job.isActive {
            startSegmentsLocked(job)
        }
    }

    private func startJobLocked(_ job: Job) {
        if job.record.planned, !job.record.segments.isEmpty {
            // Resume with the stored plan and route.
            // Re-probe only to revalidate validators
            // when partial bytes exist; the transfer
            // itself starts now, the probe runs beside
            // it and only intervenes if the file moved.
            startSegmentsLocked(job)
            if job.receivedBytes > 0, job.record.etag != nil || job.record.lastModified != nil {
                startProbeRaceLocked(job, revalidateOnly: true)
            }
            return
        }
        // Fresh job: transfer starts immediately on
        // the known-best route (or direct) as a single
        // open stream while the probe race runs; the
        // probe result replans into segments and may
        // switch routes while little has arrived.
        let fallbackURL = URL(string: job.record.urlString) ?? URL(fileURLWithPath: "/")
        applyRouteLocked(job, kind: job.record.routeKind ?? rememberedRouteKind(for: fallbackURL) ?? "direct", persist: false)
        if job.record.segments.isEmpty {
            job.record.segments = [Segment(start: 0, end: -1)]
        }
        startSegmentsLocked(job)
        startProbeRaceLocked(job, revalidateOnly: false)
    }

    private func applyRouteLocked(_ job: Job, kind: String, persist: Bool = true) {
        guard let url = URL(string: job.record.urlString) else { return }
        let route = Self.candidateRoutes(for: url).first { $0.kind == kind }
            ?? Route(kind: "direct", url: url)
        job.record.routeKind = route.kind
        job.record.routeURLString = route.kind == "direct" ? nil : route.url.absoluteString
        if persist {
            persistLocked()
        }
    }

    // MARK: - Probe race (queue only)

    private func startProbeRaceLocked(_ job: Job, revalidateOnly: Bool) {
        guard let url = URL(string: job.record.urlString) else { return }
        let candidates = Self.candidateRoutes(for: url)
            .filter { !job.record.failedRouteKinds.contains($0.kind) }
        guard !candidates.isEmpty else { return }
        job.probing = true
        job.probeGeneration += 1
        let generation = job.probeGeneration
        job.probeResults = [:]
        job.probeStartedAt = [:]
        for route in candidates {
            var request = URLRequest(url: route.url)
            request.setValue("bytes=0-\(Self.probeByteCount - 1)", forHTTPHeaderField: "Range")
            request.timeoutInterval = Self.probeTimeout
            let task = session.downloadTask(with: request)
            task.taskDescription = "probe:\(job.record.id):\(route.kind):\(generation)"
            job.probeTasks[route.kind] = task
            job.probeStartedAt[route.kind] = Date()
            task.resume()
        }
        // A race that never finishes (hung route)
        // still resolves with whatever landed.
        queue.asyncAfter(deadline: .now() + Self.probeTimeout + 2) { [weak self] in
            guard let self, let job = self.jobs[job.record.id],
                  job.probing, job.probeGeneration == generation else { return }
            self.finishProbeRaceLocked(job, revalidateOnly: revalidateOnly)
        }
    }

    private func probeFinishedLocked(_ job: Job, kind: String, generation: Int, result: ProbeResult?) {
        guard job.probing, job.probeGeneration == generation else { return }
        if let result {
            job.probeResults[kind] = result
        }
        job.probeTasks[kind] = nil
        if job.probeTasks.isEmpty {
            finishProbeRaceLocked(job, revalidateOnly: job.record.planned)
        }
    }

    private func finishProbeRaceLocked(_ job: Job, revalidateOnly: Bool) {
        job.probing = false
        for task in job.probeTasks.values {
            task.cancel()
        }
        job.probeTasks = [:]
        let results = job.probeResults
        job.probeResults = [:]
        guard let url = URL(string: job.record.urlString) else { return }

        // Rank: range-capable first, then fastest.
        let ranked = results
            .filter { (200...299).contains($0.value.statusCode) }
            .sorted { lhs, rhs in
                if lhs.value.supportsRanges != rhs.value.supportsRanges {
                    return lhs.value.supportsRanges
                }
                return lhs.value.elapsed < rhs.value.elapsed
            }
        let summary = ranked.map { "\($0.key)=\(Int($0.value.elapsed * 1000))ms" }.joined(separator: " ")
        guard let winner = ranked.first else {
            log("probe job=\(job.record.id) no-route \(summary)")
            if !job.record.planned {
                // Nothing answered: if the optimistic
                // stream is also dead the segment path
                // will fail the job with its own error.
                job.record.planned = true
                persistLocked()
            }
            return
        }
        log("probe job=\(job.record.id) winner=\(winner.key) \(summary)")
        rememberRouteKind(winner.key, for: url)

        let currentKind = job.record.routeKind ?? "direct"
        let currentElapsed = results[currentKind]?.elapsed
        let clearlyFaster = currentElapsed.map { winner.value.elapsed * Self.routeSwitchSpeedFactor < $0 } ?? true
        let maySwitch = winner.key != currentKind
            && clearlyFaster
            && job.receivedBytes < Self.routeSwitchMaxReceived
            && !revalidateOnly

        // Validator drift: the server's file changed
        // under our partial bytes — drop them.
        if job.receivedBytes > 0 {
            let etagChanged = job.record.etag != nil && winner.value.etag != nil && job.record.etag != winner.value.etag
            let modifiedChanged = job.record.etag == nil && job.record.lastModified != nil
                && winner.value.lastModified != nil && job.record.lastModified != winner.value.lastModified
            let totalChanged = job.record.totalBytes > 0 && winner.value.totalBytes > 0
                && job.record.totalBytes != winner.value.totalBytes
            if etagChanged || modifiedChanged || totalChanged {
                log("probe job=\(job.record.id) file-changed restart")
                restartJobBytesLocked(job)
            }
        }

        if maySwitch {
            log("probe job=\(job.record.id) switch \(currentKind)->\(winner.key)")
            switchRouteLocked(job, kind: winner.key)
        }
        job.record.etag = winner.value.etag
        job.record.lastModified = winner.value.lastModified
        if winner.value.totalBytes > 0 {
            job.record.totalBytes = winner.value.totalBytes
        }
        job.record.supportsRanges = winner.value.supportsRanges
        if !job.record.planned {
            job.record.planned = true
            replanSegmentsLocked(job)
        }
        persistLocked()
        startSegmentsLocked(job)
    }

    /// Drops all partial bytes (server file changed).
    private func restartJobBytesLocked(_ job: Job) {
        for task in job.segmentTasks.values {
            task.cancel()
        }
        job.segmentTasks = [:]
        job.segmentRetries = [:]
        for index in job.record.segments.indices {
            try? FileManager.default.removeItem(at: segmentURL(jobId: job.record.id, index: index))
        }
        job.record.segments = [Segment(start: 0, end: -1)]
        job.record.planned = false
    }

    /// Switches the job's route, keeping partial
    /// bytes: in-flight tasks restart on the new
    /// route from their segment offsets.
    private func switchRouteLocked(_ job: Job, kind: String) {
        for task in job.segmentTasks.values {
            task.cancel()
        }
        job.segmentTasks = [:]
        job.segmentRetries = [:]
        for index in job.record.segments.indices {
            job.record.segments[index].taskBase = job.record.segments[index].received
        }
        applyRouteLocked(job, kind: kind)
    }

    /// Turns the optimistic single stream into the
    /// segmented plan, redistributing bytes already
    /// on disk across segment files (the stream was
    /// contiguous from byte 0).
    private func replanSegmentsLocked(_ job: Job) {
        let total = job.record.totalBytes
        guard total > 0, job.record.supportsRanges else {
            // Single stream it is; just close the end.
            if total > 0, job.record.segments.count == 1 {
                job.record.segments[0].end = total - 1
            }
            return
        }
        let count = total >= Self.segmentThreshold4 ? 4 : (total >= Self.segmentThreshold2 ? 2 : 1)
        guard count > 1 else {
            if job.record.segments.count == 1 {
                job.record.segments[0].end = total - 1
            }
            return
        }
        // Existing plan already matches: keep it.
        if job.record.segments.count == count,
           job.record.segments.first?.start == 0,
           job.record.segments.last?.end == total - 1 {
            return
        }
        // Stop the optimistic task; its bytes are the
        // contiguous prefix in segment 0's file.
        for task in job.segmentTasks.values {
            task.cancel()
        }
        job.segmentTasks = [:]
        job.segmentRetries = [:]
        let prefixBytes = job.receivedBytes
        let prefixURL = segmentURL(jobId: job.record.id, index: 0)
        let base = total / Int64(count)
        var segments: [Segment] = []
        var start: Int64 = 0
        for index in 0..<count {
            let end = index == count - 1 ? total - 1 : start + base - 1
            var segment = Segment(start: start, end: end)
            segment.received = min(max(prefixBytes - start, 0), segment.length)
            segment.taskBase = segment.received
            segment.finished = segment.received >= segment.length
            segments.append(segment)
            start = end + 1
        }
        // Split the prefix file into segment files.
        if prefixBytes > 0, let handle = try? FileHandle(forReadingFrom: prefixURL) {
            defer { try? handle.close() }
            for index in segments.indices where segments[index].received > 0 {
                let destination = segmentURL(jobId: job.record.id, index: index)
                let tempURL = destination.appendingPathExtension("split")
                FileManager.default.createFile(atPath: tempURL.path, contents: nil)
                if let output = try? FileHandle(forWritingTo: tempURL) {
                    try? handle.seek(toOffset: UInt64(segments[index].start))
                    var remaining = segments[index].received
                    while remaining > 0 {
                        let chunk = handle.readData(ofLength: Int(min(remaining, 256 * 1024)))
                        if chunk.isEmpty { break }
                        try? output.write(contentsOf: chunk)
                        remaining -= Int64(chunk.count)
                    }
                    try? output.close()
                    try? FileManager.default.removeItem(at: destination)
                    try? FileManager.default.moveItem(at: tempURL, to: destination)
                }
            }
        }
        job.record.segments = segments
        persistLocked()
    }

    // MARK: - Segments (queue only)

    private func startSegmentsLocked(_ job: Job) {
        guard job.isActive, !job.isCancelled else { return }
        if !job.record.segments.isEmpty, job.record.segments.allSatisfy({ $0.isComplete }) {
            assembleLocked(job)
            return
        }
        var inFlight = jobs.values.reduce(0) { $0 + $1.segmentTasks.count }
        for index in job.record.segments.indices {
            if inFlight >= Self.maxSegmentConnections { break }
            let segment = job.record.segments[index]
            if segment.isComplete || job.segmentTasks[index] != nil { continue }
            startSegmentLocked(job, index: index)
            inFlight += 1
        }
    }

    private func startSegmentLocked(_ job: Job, index: Int) {
        guard let url = job.routeURL else { return }
        var segment = job.record.segments[index]
        segment.taskBase = segment.received
        job.record.segments[index] = segment
        var request = URLRequest(url: url)
        let rangeStart = segment.start + segment.received
        if job.record.supportsRanges || !job.record.planned {
            if segment.end >= 0 {
                request.setValue("bytes=\(rangeStart)-\(segment.end)", forHTTPHeaderField: "Range")
            } else if rangeStart > 0 {
                request.setValue("bytes=\(rangeStart)-", forHTTPHeaderField: "Range")
            }
            if segment.received > 0 {
                if let etag = job.record.etag {
                    request.setValue(etag, forHTTPHeaderField: "If-Range")
                } else if let lastModified = job.record.lastModified {
                    request.setValue(lastModified, forHTTPHeaderField: "If-Range")
                }
            }
        }
        let task = session.downloadTask(with: request)
        task.taskDescription = "segment:\(job.record.id):\(index)"
        job.segmentTasks[index] = task
        task.resume()
    }

    private func restartAsSingleStreamLocked(_ job: Job) {
        for task in job.segmentTasks.values {
            task.cancel()
        }
        job.segmentTasks = [:]
        job.segmentRetries = [:]
        job.needsSingleStreamRestart = false
        job.record.supportsRanges = false
        job.record.planned = true
        for index in job.record.segments.indices {
            try? FileManager.default.removeItem(at: segmentURL(jobId: job.record.id, index: index))
        }
        job.record.segments = [Segment(start: 0, end: job.record.totalBytes > 0 ? job.record.totalBytes - 1 : -1)]
        persistLocked()
        startSegmentsLocked(job)
    }

    /// Segment bytes landed on disk (download task
    /// finished): append the temp file at the
    /// segment's task base and advance the segment.
    private func segmentDownloadFinishedLocked(_ job: Job, index: Int, tempURL: URL) {
        job.segmentTasks[index] = nil
        let segment = job.record.segments[index]
        let destination = segmentURL(jobId: job.record.id, index: index)
        do {
            if !FileManager.default.fileExists(atPath: destination.path) {
                FileManager.default.createFile(atPath: destination.path, contents: nil)
            }
            let output = try FileHandle(forWritingTo: destination)
            try output.seek(toOffset: UInt64(segment.taskBase))
            let input = try FileHandle(forReadingFrom: tempURL)
            var written: Int64 = 0
            let cap = segment.end >= 0 ? segment.length - segment.taskBase : Int64.max
            while written < cap {
                let chunk = input.readData(ofLength: Int(min(cap - written, 512 * 1024)))
                if chunk.isEmpty { break }
                try output.write(contentsOf: chunk)
                written += Int64(chunk.count)
            }
            try input.close()
            try output.truncate(atOffset: UInt64(segment.taskBase + written))
            try output.close()
            job.record.segments[index].received = segment.taskBase + written
        } catch {
            retryOrFailSegmentLocked(job, index: index, error: error)
            return
        }
        if job.record.segments[index].end < 0 {
            // Open-ended stream finished cleanly.
            segmentFinishedLocked(job, index: index, forceComplete: true)
        } else if job.record.segments[index].isComplete {
            segmentFinishedLocked(job, index: index)
        } else {
            retryOrFailSegmentLocked(job, index: index, error: LCDownloadError.incomplete)
        }
    }

    private func segmentFinishedLocked(_ job: Job, index: Int, forceComplete: Bool = false) {
        job.segmentTasks[index]?.cancel()
        job.segmentTasks[index] = nil
        job.record.segments[index].finished = true
        if forceComplete, job.record.segments[index].end < 0 {
            job.record.segments[index].end = job.record.segments[index].start + job.record.segments[index].received - 1
            if job.record.totalBytes < 0 {
                job.record.totalBytes = job.receivedBytes
            }
        }
        persistLocked()
        reportProgressLocked(job, force: true)
        if job.record.segments.allSatisfy({ $0.isComplete }) {
            assembleLocked(job)
        } else {
            startSegmentsLocked(job)
        }
    }

    /// Transient failures retry with backoff; a
    /// segment that keeps failing takes its route
    /// down with it — the job falls back to the next
    /// route and resumes, and only fails when routes
    /// are exhausted.
    private func retryOrFailSegmentLocked(_ job: Job, index: Int, error: Error) {
        job.segmentTasks[index] = nil
        guard job.isActive, !job.isCancelled else { return }
        // Roll the segment back to what is on disk.
        job.record.segments[index].received = min(
            fileSize(segmentURL(jobId: job.record.id, index: index)),
            job.record.segments[index].end >= 0 ? job.record.segments[index].length : Int64.max
        )
        job.record.segments[index].taskBase = job.record.segments[index].received
        let retries = (job.segmentRetries[index] ?? 0) + 1
        job.segmentRetries[index] = retries
        if retries <= Self.segmentRetryDelays.count {
            let delay = Self.segmentRetryDelays[retries - 1]
            log("segment retry job=\(job.record.id) seg=\(index) attempt=\(retries) delay=\(delay)s err=\(error.localizedDescription)")
            queue.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, let job = self.jobs[job.record.id], job.isActive, !job.isCancelled else { return }
                self.startSegmentsLocked(job)
            }
            persistLocked()
            return
        }
        // Route fallback.
        let failedKind = job.record.routeKind ?? "direct"
        if !job.record.failedRouteKinds.contains(failedKind) {
            job.record.failedRouteKinds.append(failedKind)
        }
        guard let url = URL(string: job.record.urlString) else {
            finishJobLocked(job, result: .failure(error), status: .failed)
            return
        }
        let remaining = Self.candidateRoutes(for: url)
            .filter { !job.record.failedRouteKinds.contains($0.kind) }
        if let next = remaining.first {
            log("route fallback job=\(job.record.id) \(failedKind)->\(next.kind)")
            switchRouteLocked(job, kind: next.kind)
            job.record.planned = false
            persistLocked()
            startSegmentsLocked(job)
            startProbeRaceLocked(job, revalidateOnly: false)
        } else {
            log("job failed job=\(job.record.id) routes-exhausted err=\(error.localizedDescription)")
            finishJobLocked(job, result: .failure(error), status: .failed)
        }
    }

    private func assembleLocked(_ job: Job) {
        let destination = completedURL(jobId: job.record.id)
        do {
            if job.record.segments.count == 1 {
                let source = segmentURL(jobId: job.record.id, index: 0)
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: source, to: destination)
            } else {
                FileManager.default.createFile(atPath: destination.path, contents: nil)
                let output = try FileHandle(forWritingTo: destination)
                for index in job.record.segments.indices {
                    let input = try FileHandle(forReadingFrom: segmentURL(jobId: job.record.id, index: index))
                    while true {
                        let chunk = input.readData(ofLength: 512 * 1024)
                        if chunk.isEmpty { break }
                        try output.write(contentsOf: chunk)
                    }
                    try input.close()
                }
                try output.close()
                for index in job.record.segments.indices {
                    try? FileManager.default.removeItem(at: segmentURL(jobId: job.record.id, index: index))
                }
            }
        } catch {
            finishJobLocked(job, result: .failure(error), status: .failed)
            return
        }
        if job.record.totalBytes > 0, fileSize(destination) != job.record.totalBytes {
            finishJobLocked(job, result: .failure(LCDownloadError.incomplete), status: .failed)
            return
        }
        // An IPA is a zip: verify the local-file-header
        // magic before handing the file to the installer.
        // A corrupt assembly (or an HTML error page saved
        // with a 200) must fail here as a download problem
        // and reset the job, so a retry re-downloads
        // cleanly instead of failing at unzip time.
        let magic = (try? FileHandle(forReadingFrom: destination))?.readData(ofLength: 4) ?? Data()
        let isZip = magic.count == 4 && magic[0] == 0x50 && magic[1] == 0x4B
            && (magic[2] == 0x03 || magic[2] == 0x05 || magic[2] == 0x07)
        if !isZip {
            try? FileManager.default.removeItem(at: destination)
            for index in job.record.segments.indices {
                try? FileManager.default.removeItem(at: segmentURL(jobId: job.record.id, index: index))
            }
            job.record.segments = []
            job.record.totalBytes = -1
            job.record.planned = false
            finishJobLocked(job, result: .failure(LCDownloadError.incomplete), status: .failed)
            return
        }
        job.record.status = .completed
        job.record.updatedAt = Date().timeIntervalSince1970
        log("job completed job=\(job.record.id) bytes=\(fileSize(destination)) route=\(job.record.routeKind ?? "direct")")
        finishJobLocked(job, result: .success(destination), status: .completed)
    }

    /// Terminal transition for a job. The continuation list is
    /// taken out first, so exactly one caller resumes it even
    /// when finish, failure and cancel race.
    private func finishJobLocked(_ job: Job, result: Result<URL, Error>, status: JobStatus) {
        for task in job.segmentTasks.values {
            task.cancel()
        }
        job.segmentTasks = [:]
        for task in job.probeTasks.values {
            task.cancel()
        }
        job.probeTasks = [:]
        job.probing = false
        job.isActive = false
        if status != .completed {
            job.record.status = status
        }
        job.record.updatedAt = Date().timeIntervalSince1970
        persistLocked()

        let continuations = job.continuations
        job.continuations = []
        job.progressHandlers = []
        for continuation in continuations {
            continuation.resume(with: result)
        }
        pumpLocked()
    }

    /// Progress reaches the UI through the shared
    /// install queue, so every report re-renders
    /// every view observing it. Reporting per data
    /// chunk turned a fast download into a render
    /// storm; chunk reports are throttled to 10/s
    /// and segment finishes always report, so the
    /// final 100% still lands.
    private func reportProgressLocked(_ job: Job, force: Bool = false) {
        let now = Date()
        guard force || now.timeIntervalSince(job.lastProgressReportAt) >= 0.1 else { return }
        job.lastProgressReportAt = now
        let received = job.receivedBytes
        let total = job.record.totalBytes
        for handler in job.progressHandlers {
            handler(received, total)
        }
    }

    private func parseContentRange(_ value: String?) -> (start: Int64, end: Int64, total: Int64)? {
        guard let value, value.hasPrefix("bytes ") else { return nil }
        let parts = value.dropFirst(6).split(separator: "/")
        guard parts.count == 2 else { return nil }
        let rangeParts = parts[0].split(separator: "-")
        guard rangeParts.count == 2,
              let start = Int64(rangeParts[0]),
              let end = Int64(rangeParts[1]) else { return nil }
        let total = Int64(parts[1]) ?? -1
        return (start, end, total)
    }
}

// MARK: - URLSession delegate

extension LCDownloadEngine: URLSessionDownloadDelegate {
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        let description = downloadTask.taskDescription ?? ""
        let parts = description.split(separator: ":")
        guard parts.count == 3, parts[0] == "segment", let index = Int(parts[2]) else { return }
        let jobId = String(parts[1])
        queue.async { [weak self] in
            guard let self, let job = self.jobs[jobId],
                  index < job.record.segments.count,
                  job.segmentTasks[index] === downloadTask else { return }
            if !job.firstByteLogged, let started = job.downloadStartedAt {
                job.firstByteLogged = true
                self.log("firstbyte job=\(jobId) ms=\(Int(Date().timeIntervalSince(started) * 1000)) route=\(job.record.routeKind ?? "direct")")
            }
            var segment = job.record.segments[index]
            var received = segment.taskBase + totalBytesWritten
            if segment.end >= 0 {
                received = min(received, segment.length)
            }
            segment.received = max(segment.received, received)
            job.record.segments[index] = segment
            self.persistThrottledLocked(job)
            self.reportProgressLocked(job)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        let description = downloadTask.taskDescription ?? ""
        let parts = description.split(separator: ":")
        // The temp file dies when this callback
        // returns: copy it out synchronously first.
        let stash = FileManager.default.temporaryDirectory
            .appendingPathComponent("lc-dl-\(UUID().uuidString)")
        let copied = (try? FileManager.default.moveItem(at: location, to: stash)) != nil
        let http = downloadTask.response as? HTTPURLResponse
        queue.async { [weak self] in
            defer { try? FileManager.default.removeItem(at: stash) }
            guard let self else { return }
            if parts.count == 4, parts[0] == "probe", let generation = Int(parts[3]) {
                let jobId = String(parts[1])
                let kind = String(parts[2])
                guard let job = self.jobs[jobId] else { return }
                var result: ProbeResult?
                if let http, let started = job.probeStartedAt[kind] {
                    var total: Int64 = -1
                    var supportsRanges = false
                    if http.statusCode == 206 {
                        supportsRanges = true
                        if let range = self.parseContentRange(http.value(forHTTPHeaderField: "Content-Range")), range.total > 0 {
                            total = range.total
                        }
                    } else if (200...299).contains(http.statusCode), http.expectedContentLength > 0 {
                        total = http.expectedContentLength
                    }
                    result = ProbeResult(
                        elapsed: Date().timeIntervalSince(started),
                        supportsRanges: supportsRanges,
                        totalBytes: total,
                        etag: http.value(forHTTPHeaderField: "ETag"),
                        lastModified: http.value(forHTTPHeaderField: "Last-Modified"),
                        statusCode: http.statusCode
                    )
                }
                self.probeFinishedLocked(job, kind: kind, generation: generation, result: result)
                return
            }
            guard parts.count == 3, parts[0] == "segment", let index = Int(parts[2]) else { return }
            let jobId = String(parts[1])
            guard let job = self.jobs[jobId],
                  index < job.record.segments.count,
                  job.segmentTasks[index] === downloadTask else { return }
            guard copied, let http else {
                self.retryOrFailSegmentLocked(job, index: index, error: LCDownloadError.invalidResponse)
                return
            }
            let segment = job.record.segments[index]
            switch http.statusCode {
            case 206:
                if let range = self.parseContentRange(http.value(forHTTPHeaderField: "Content-Range")),
                   range.start == segment.start + segment.taskBase {
                    if range.total > 0, job.record.totalBytes < 0 {
                        job.record.totalBytes = range.total
                    }
                    self.segmentDownloadFinishedLocked(job, index: index, tempURL: stash)
                } else {
                    // The route answered a different
                    // range than asked; fall back to
                    // one stream rather than stall.
                    job.segmentTasks[index] = nil
                    self.restartAsSingleStreamLocked(job)
                }
            case 200:
                // Range ignored (or validator changed).
                // Only a fresh single stream may accept
                // the full body.
                if job.record.segments.count == 1, segment.taskBase == 0 {
                    if job.record.totalBytes < 0, http.expectedContentLength > 0 {
                        job.record.totalBytes = http.expectedContentLength
                        job.record.segments[index].end = http.expectedContentLength - 1
                    }
                    self.segmentDownloadFinishedLocked(job, index: index, tempURL: stash)
                } else {
                    job.segmentTasks[index] = nil
                    self.restartAsSingleStreamLocked(job)
                }
            case 416:
                job.segmentTasks[index] = nil
                if segment.isComplete {
                    self.segmentFinishedLocked(job, index: index)
                } else {
                    self.restartAsSingleStreamLocked(job)
                }
            default:
                if http.statusCode >= 400 {
                    job.segmentTasks[index] = nil
                    if (400...499).contains(http.statusCode), http.statusCode != 429 {
                        self.finishJobLocked(job, result: .failure(LCDownloadError.http(http.statusCode)), status: .failed)
                    } else {
                        self.retryOrFailSegmentLocked(job, index: index, error: LCDownloadError.http(http.statusCode))
                    }
                } else {
                    self.retryOrFailSegmentLocked(job, index: index, error: LCDownloadError.invalidResponse)
                }
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let description = task.taskDescription ?? ""
        let parts = description.split(separator: ":")
        if parts.count == 4, parts[0] == "probe", let generation = Int(parts[3]) {
            // Probe completion without a finish means
            // the route failed; a nil error here was
            // already handled by didFinishDownloadingTo.
            if error != nil {
                let jobId = String(parts[1])
                let kind = String(parts[2])
                queue.async { [weak self] in
                    guard let self, let job = self.jobs[jobId] else { return }
                    self.probeFinishedLocked(job, kind: kind, generation: generation, result: nil)
                }
            }
            return
        }
        guard parts.count == 3, parts[0] == "segment", let index = Int(parts[2]) else { return }
        let jobId = String(parts[1])
        queue.async { [weak self] in
            guard let self, let job = self.jobs[jobId] else { return }
            // Ignore completions from superseded tasks:
            // only the currently registered task may
            // fail the segment. A nil error was handled
            // by didFinishDownloadingTo already.
            guard job.segmentTasks[index] === task else { return }
            job.segmentTasks[index] = nil
            guard let error, !job.isCancelled, job.isActive else { return }
            if (error as NSError).code == NSURLErrorCancelled {
                return
            }
            self.retryOrFailSegmentLocked(job, index: index, error: error)
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        DispatchQueue.main.async { [weak self] in
            self?.backgroundCompletionHandler?()
            self?.backgroundCompletionHandler = nil
        }
    }
}
