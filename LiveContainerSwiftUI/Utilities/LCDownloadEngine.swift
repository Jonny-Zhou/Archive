//
//  LCDownloadEngine.swift
//  LiveContainerSwiftUI
//
//  Resumable, segmented download engine for IPA downloads.
//
//  - Resume survives app restart: every job persists its URL,
//    total size, ETag / Last-Modified validators and per-segment
//    byte counts next to its partial files, and resumes with
//    Range requests (If-Range guarded).
//  - Segmented multi-connection downloads when the server
//    supports Range (probed with `Range: bytes=0-0`):
//    >= 8 MB -> 4 segments, >= 2 MB -> 2, smaller -> 1.
//  - Concurrency caps: at most 3 jobs active at once and at
//    most 4 segment connections in flight across all jobs.
//  - Partial data lives in one bounded directory: at most 6
//    unfinished/finished-not-installed jobs are kept, and
//    anything untouched for 7 days is pruned.
//  - Every job continuation is resumed exactly once: whoever
//    takes the continuation list out of the job owns the
//    resume, so finish / fail / cancel can never double-resume.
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
    private static let maxSegmentConnections = 4
    private static let maxRetainedJobs = 6
    private static let retentionInterval: TimeInterval = 7 * 24 * 3600
    private static let segmentThreshold4: Int64 = 8 * 1024 * 1024
    private static let segmentThreshold2: Int64 = 2 * 1024 * 1024
    private static let maxSegmentRetries = 2

    // MARK: - Persisted state

    private struct Segment: Codable {
        var start: Int64
        /// Inclusive end offset; -1 means open-ended (unknown total).
        var end: Int64
        var received: Int64 = 0
        /// The segment's stream ended cleanly (covers the
        /// open-ended and zero-byte cases length math can't).
        var finished: Bool = false

        var length: Int64 { end >= 0 ? end - start + 1 : -1 }
        var isComplete: Bool { finished || (end >= 0 && received >= length) }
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
    }

    // MARK: - Runtime state (all touched only on `queue`)

    private final class Job {
        var record: JobRecord
        var progressHandlers: [(Int64, Int64) -> Void] = []
        var continuations: [CheckedContinuation<URL, Error>] = []
        var segmentTasks: [Int: URLSessionDataTask] = [:]
        var segmentHandles: [Int: FileHandle] = [:]
        var segmentRetries: [Int: Int] = [:]
        var isProbing = false
        var isActive = false
        var isCancelled = false
        var lastPersistAt: Date = .distantPast
        var lastProgressReportAt: Date = .distantPast
        /// Set when a segment response proves the server will
        /// not honor ranges for this job; the job restarts as
        /// a single stream.
        var needsSingleStreamRestart = false

        init(record: JobRecord) {
            self.record = record
        }

        var receivedBytes: Int64 {
            record.segments.reduce(0) { $0 + $1.received }
        }
    }

    private let queue = DispatchQueue(label: "lc.download.engine")
    private var jobs: [String: Job] = [:]
    private var session: URLSession!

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
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.httpMaximumConnectionsPerHost = Self.maxSegmentConnections
        let delegateQueue = OperationQueue()
        delegateQueue.maxConcurrentOperationCount = 1
        session = URLSession(configuration: config, delegate: self, delegateQueue: delegateQueue)
        queue.sync {
            loadRecords()
            pruneRetainedJobs()
        }
    }

    // MARK: - Public API

    static func jobId(for url: URL) -> String {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        return String(digest.map { String(format: "%02x", $0) }.joined().prefix(24))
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
        queue.sync {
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
            // segment's received count is its file size.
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
        for job in jobs.values where job.isActive && !job.isProbing {
            startSegmentsLocked(job)
        }
    }

    private func startJobLocked(_ job: Job) {
        // Probe when there is no plan yet, and also before
        // resuming a partial download that carries
        // validators: the probe confirms the file on the
        // server is still the one the partial bytes came
        // from (see handleProbeResponse).
        let needsProbe = job.record.segments.isEmpty
            || (job.record.totalBytes < 0 && job.record.etag == nil && job.record.lastModified == nil)
            || (job.receivedBytes > 0 && (job.record.etag != nil || job.record.lastModified != nil))
        if needsProbe {
            probeLocked(job)
        } else {
            startSegmentsLocked(job)
        }
    }

    private func probeLocked(_ job: Job) {
        guard let url = URL(string: job.record.urlString) else {
            finishJobLocked(job, result: .failure(LCDownloadError.invalidResponse), status: .failed)
            return
        }
        job.isProbing = true
        var request = URLRequest(url: url)
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        let task = session.dataTask(with: request)
        task.taskDescription = "probe:\(job.record.id)"
        task.resume()
    }

    private func planSegmentsLocked(_ job: Job) {
        let total = job.record.totalBytes
        if total > 0, job.record.supportsRanges {
            let count = total >= Self.segmentThreshold4 ? 4 : (total >= Self.segmentThreshold2 ? 2 : 1)
            // Reuse an existing plan when it matches: resume
            // state is keyed to these boundaries.
            if job.record.segments.count == count,
               job.record.segments.first?.start == 0,
               job.record.segments.last?.end == total - 1 {
                return
            }
            let base = total / Int64(count)
            var segments: [Segment] = []
            var start: Int64 = 0
            for index in 0..<count {
                let end = index == count - 1 ? total - 1 : start + base - 1
                segments.append(Segment(start: start, end: end))
                start = end + 1
            }
            job.record.segments = segments
        } else {
            job.record.segments = [Segment(start: 0, end: total > 0 ? total - 1 : -1)]
        }
        // A fresh plan invalidates old segment files.
        for index in job.record.segments.indices {
            let url = segmentURL(jobId: job.record.id, index: index)
            if fileSize(url) != job.record.segments[index].received {
                try? FileManager.default.removeItem(at: url)
                job.record.segments[index].received = 0
            }
        }
        persistLocked()
    }

    private func startSegmentsLocked(_ job: Job) {
        guard job.isActive, !job.isCancelled, !job.isProbing else { return }
        if job.record.segments.allSatisfy({ $0.isComplete }), !job.record.segments.isEmpty {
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
        guard let url = URL(string: job.record.urlString) else { return }
        let segment = job.record.segments[index]
        var request = URLRequest(url: url)
        let rangeStart = segment.start + segment.received
        if job.record.supportsRanges {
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
        // Open the segment file for appending at the right offset.
        let fileURL = segmentURL(jobId: job.record.id, index: index)
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            FileManager.default.createFile(atPath: fileURL.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: fileURL) else {
            finishJobLocked(job, result: .failure(LCDownloadError.incomplete), status: .failed)
            return
        }
        try? handle.seek(toOffset: UInt64(segment.received))
        job.segmentHandles[index] = handle

        let task = session.dataTask(with: request)
        task.taskDescription = "segment:\(job.record.id):\(index)"
        job.segmentTasks[index] = task
        task.resume()
    }

    private func restartAsSingleStreamLocked(_ job: Job) {
        for (index, task) in job.segmentTasks {
            task.cancel()
            try? job.segmentHandles[index]?.close()
        }
        job.segmentTasks = [:]
        job.segmentHandles = [:]
        job.segmentRetries = [:]
        job.needsSingleStreamRestart = false
        job.record.supportsRanges = false
        for index in job.record.segments.indices {
            try? FileManager.default.removeItem(at: segmentURL(jobId: job.record.id, index: index))
        }
        job.record.segments = [Segment(start: 0, end: job.record.totalBytes > 0 ? job.record.totalBytes - 1 : -1)]
        persistLocked()
        startSegmentsLocked(job)
    }

    private func assembleLocked(_ job: Job) {
        for handle in job.segmentHandles.values {
            try? handle.close()
        }
        job.segmentHandles = [:]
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
                    let data = try Data(contentsOf: segmentURL(jobId: job.record.id, index: index))
                    try output.write(contentsOf: data)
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
            finishJobLocked(job, result: .failure(LCDownloadError.incomplete), status: .failed)
            return
        }
        job.record.status = .completed
        job.record.updatedAt = Date().timeIntervalSince1970
        finishJobLocked(job, result: .success(destination), status: .completed)
    }

    /// Terminal transition for a job. The continuation list is
    /// taken out first, so exactly one caller resumes it even
    /// when finish, failure and cancel race.
    private func finishJobLocked(_ job: Job, result: Result<URL, Error>, status: JobStatus) {
        for (index, task) in job.segmentTasks {
            task.cancel()
            try? job.segmentHandles[index]?.close()
        }
        job.segmentTasks = [:]
        job.segmentHandles = [:]
        job.isActive = false
        job.isProbing = false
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

extension LCDownloadEngine: URLSessionDataDelegate {
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let description = dataTask.taskDescription ?? ""
        guard let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            queue.async { [weak self] in
                self?.handleTaskFailure(description: description, error: LCDownloadError.invalidResponse, status: 0)
            }
            return
        }
        if description.hasPrefix("probe:") {
            completionHandler(.cancel)
            let jobId = String(description.dropFirst("probe:".count))
            queue.async { [weak self] in
                self?.handleProbeResponse(jobId: jobId, http: http)
            }
            return
        }
        // Segment task: validate before accepting the body.
        let parts = description.split(separator: ":")
        guard parts.count == 3, let index = Int(parts[2]) else {
            completionHandler(.cancel)
            return
        }
        let jobId = String(parts[1])
        var accept = false
        queue.sync {
            guard let job = jobs[jobId], index < job.record.segments.count else { return }
            let segment = job.record.segments[index]
            switch http.statusCode {
            case 206:
                if let range = parseContentRange(http.value(forHTTPHeaderField: "Content-Range")),
                   range.start == segment.start + segment.received {
                    accept = true
                    if range.total > 0, job.record.totalBytes < 0 {
                        job.record.totalBytes = range.total
                    }
                } else {
                    // The server answered a different range
                    // than asked; fall back to one stream
                    // rather than stall on a cancelled task.
                    job.needsSingleStreamRestart = true
                }
            case 200:
                // Range ignored (or validator changed). Only a
                // fresh single stream may accept the full body.
                if job.record.segments.count == 1, segment.received == 0 {
                    accept = true
                    if job.record.totalBytes < 0, http.expectedContentLength > 0 {
                        job.record.totalBytes = http.expectedContentLength
                        job.record.segments[index].end = http.expectedContentLength - 1
                    }
                } else {
                    job.needsSingleStreamRestart = true
                }
            case 416:
                // Already have everything (or the range is
                // stale): complete if the segment is full,
                // otherwise restart this segment.
                if segment.isComplete {
                    accept = false
                    queue.async { [weak self] in
                        guard let self, let job = self.jobs[jobId] else { return }
                        self.segmentFinishedLocked(job, index: index)
                    }
                } else {
                    job.needsSingleStreamRestart = true
                }
            default:
                break
            }
            if http.statusCode >= 400 {
                queue.async { [weak self] in
                    self?.handleTaskFailure(description: description, error: LCDownloadError.http(http.statusCode), status: http.statusCode)
                }
            } else if job.needsSingleStreamRestart {
                queue.async { [weak self] in
                    guard let self, let job = self.jobs[jobId], job.needsSingleStreamRestart else { return }
                    self.restartAsSingleStreamLocked(job)
                }
            }
        }
        completionHandler(accept ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let description = dataTask.taskDescription ?? ""
        let parts = description.split(separator: ":")
        guard parts.count == 3, let index = Int(parts[2]) else { return }
        let jobId = String(parts[1])
        queue.async { [weak self] in
            // Identity check: a chunk from a superseded task
            // (segment restarted as single stream, or retried)
            // must never write into the new task's file — it
            // belongs to a different byte stream and would
            // corrupt the assembled IPA.
            guard let self, let job = self.jobs[jobId],
                  index < job.record.segments.count,
                  job.segmentTasks[index] === dataTask,
                  let handle = job.segmentHandles[index] else { return }
            var chunk = data
            let segment = job.record.segments[index]
            if segment.end >= 0 {
                let remaining = segment.length - segment.received
                if remaining <= 0 { return }
                if Int64(chunk.count) > remaining {
                    chunk = chunk.prefix(Int(remaining))
                }
            }
            do {
                try handle.write(contentsOf: chunk)
            } catch {
                self.finishJobLocked(job, result: .failure(error), status: .failed)
                return
            }
            job.record.segments[index].received += Int64(chunk.count)
            self.persistThrottledLocked(job)
            self.reportProgressLocked(job)
            if job.record.segments[index].isComplete {
                self.segmentFinishedLocked(job, index: index)
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let description = task.taskDescription ?? ""
        if description.hasPrefix("probe:") {
            // Probe completion after our own cancel is
            // expected; a real error before any response
            // fails the job.
            if let error, (error as NSError).code != NSURLErrorCancelled {
                let jobId = String(description.dropFirst("probe:".count))
                queue.async { [weak self] in
                    guard let self, let job = self.jobs[jobId], job.isProbing else { return }
                    self.finishJobLocked(job, result: .failure(error), status: .failed)
                }
            }
            return
        }
        let parts = description.split(separator: ":")
        guard parts.count == 3, let index = Int(parts[2]) else { return }
        let jobId = String(parts[1])
        queue.async { [weak self] in
            guard let self, let job = self.jobs[jobId] else { return }
            // Ignore completions from superseded tasks: only
            // the currently registered task may finish or
            // fail the segment.
            guard job.segmentTasks[index] === task else { return }
            job.segmentTasks[index] = nil
            guard !job.isCancelled, job.isActive else { return }
            let segment = job.record.segments[index]
            if error == nil {
                if segment.end < 0 {
                    // Open-ended stream finished cleanly.
                    self.segmentFinishedLocked(job, index: index, forceComplete: true)
                } else if segment.isComplete {
                    self.segmentFinishedLocked(job, index: index)
                } else {
                    self.retryOrFailSegmentLocked(job, index: index, error: LCDownloadError.incomplete)
                }
            } else if (error as NSError?)?.code == NSURLErrorCancelled {
                // Cancelled by response validation; the
                // restart/failure path already ran.
                return
            } else {
                self.retryOrFailSegmentLocked(job, index: index, error: error!)
            }
        }
    }

    // MARK: - Delegate helpers (queue only)

    private func handleProbeResponse(jobId: String, http: HTTPURLResponse) {
        guard let job = jobs[jobId], job.isProbing else { return }
        job.isProbing = false
        switch http.statusCode {
        case 206:
            job.record.supportsRanges = true
            if let range = parseContentRange(http.value(forHTTPHeaderField: "Content-Range")), range.total > 0 {
                job.record.totalBytes = range.total
            }
        case 200...299:
            job.record.supportsRanges = false
            if http.expectedContentLength > 0 {
                job.record.totalBytes = http.expectedContentLength
            }
        default:
            finishJobLocked(job, result: .failure(LCDownloadError.http(http.statusCode)), status: .failed)
            return
        }
        let newETag = http.value(forHTTPHeaderField: "ETag")
        let newLastModified = http.value(forHTTPHeaderField: "Last-Modified")
        // Resuming: if the server's file changed since the
        // partial bytes were fetched (validator or total
        // moved), the partial data is worthless — drop it
        // and plan fresh instead of splicing two files.
        if !job.record.segments.isEmpty, job.receivedBytes > 0 {
            let etagChanged = job.record.etag != nil && newETag != nil && job.record.etag != newETag
            let modifiedChanged = job.record.etag == nil && job.record.lastModified != nil
                && newLastModified != nil && job.record.lastModified != newLastModified
            if etagChanged || modifiedChanged {
                for index in job.record.segments.indices {
                    try? FileManager.default.removeItem(at: segmentURL(jobId: job.record.id, index: index))
                }
                job.record.segments = []
            }
        }
        job.record.etag = newETag
        job.record.lastModified = newLastModified
        planSegmentsLocked(job)
        startSegmentsLocked(job)
    }

    private func handleTaskFailure(description: String, error: Error, status: Int) {
        let parts = description.split(separator: ":")
        guard parts.count == 3, let index = Int(parts[2]) else { return }
        let jobId = String(parts[1])
        guard let job = jobs[jobId], job.isActive, !job.isCancelled else { return }
        if status == 429 || (400...499).contains(status) {
            finishJobLocked(job, result: .failure(error), status: .failed)
        } else {
            retryOrFailSegmentLocked(job, index: index, error: error)
        }
    }

    private func segmentFinishedLocked(_ job: Job, index: Int, forceComplete: Bool = false) {
        job.segmentTasks[index]?.cancel()
        job.segmentTasks[index] = nil
        try? job.segmentHandles[index]?.close()
        job.segmentHandles[index] = nil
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

    private func retryOrFailSegmentLocked(_ job: Job, index: Int, error: Error) {
        job.segmentTasks[index] = nil
        try? job.segmentHandles[index]?.close()
        job.segmentHandles[index] = nil
        let retries = (job.segmentRetries[index] ?? 0) + 1
        job.segmentRetries[index] = retries
        if retries <= Self.maxSegmentRetries {
            queue.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, let job = self.jobs[job.record.id], job.isActive, !job.isCancelled else { return }
                self.startSegmentsLocked(job)
            }
        } else {
            finishJobLocked(job, result: .failure(error), status: .failed)
        }
    }
}
