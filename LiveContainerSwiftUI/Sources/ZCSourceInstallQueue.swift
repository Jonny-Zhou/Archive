//
//  ZCSourceInstallQueue.swift
//  LiveContainerSwiftUI
//
//  The serial install pipeline behind the 软件源 built-in app,
//  ported from Jonny's LC fork (LCAppListView's install queue,
//  Ann 2026-11-24/25) and rewired to zContainer's installer:
//  downloads land in the downloads library (LCDownloadStore)
//  through DownloadHelper, installs go through
//  AppLaunchCoordinator.installLocalIpa with the .fromSources
//  policy (replace in place for updates, no extra prompt —
//  tapping 更新 was the confirmation). The queue speaks the
//  same notification language as the fork's source views, so
//  the ported rows, buttons and downloads page drive it
//  unchanged.
//

import Foundation
import SwiftUI

extension NSNotification {
    static let InstallAppNotification = Notification.Name("InstallAppNotification")
    static let InstallLocalFileNotification = Notification.Name("InstallLocalFileNotification")
    static let InstallAppQueueNotification = Notification.Name("InstallAppQueueNotification")
    static let InstallCancelAllNotification = Notification.Name("InstallCancelAllNotification")
    static let InstallCancelJobNotification = Notification.Name("InstallCancelJobNotification")
    static let InstallPrioritizeJobNotification = Notification.Name("InstallPrioritizeJobNotification")
    static let ShowInstallSummaryNotification = Notification.Name("ShowInstallSummaryNotification")
    static let OpenInstalledAppNotification = Notification.Name("OpenInstalledAppNotification")
}

enum ZCSourceInstallJob {
    case url(urlStr: String, name: String?, iconURL: URL?, autoReplace: Bool, bundleID: String?, version: String?)
    case file(URL)

    /// Identity used to drop duplicate requests (e.g. update-all
    /// tapped twice): the same URL or file is never queued twice.
    var dedupeKey: String {
        switch self {
        case .url(let urlStr, _, _, _, _, _):
            return "url:\(urlStr)"
        case .file(let fileUrl):
            return "file:\(fileUrl.path)"
        }
    }

    /// Human-readable name for progress and the batch summary.
    var displayName: String {
        switch self {
        case .url(let urlStr, let name, _, _, _, _):
            return name ?? URL(string: urlStr)?.lastPathComponent ?? urlStr
        case .file(let fileUrl):
            return fileUrl.lastPathComponent
        }
    }

    var bundleID: String? {
        if case .url(_, _, _, _, let bundleID, _) = self { return bundleID }
        return nil
    }
}

/// Owns the serial queue and the per-session accounting the
/// completion card reads. Lives as long as the 软件源 screen's
/// model (ZCSourceScreenModel), so leaving and re-entering the
/// app keeps the queue.
@MainActor
final class ZCSourceInstallQueue: ObservableObject {
    /// The latest single-job failure, for the screen's alert.
    @Published var errorMessage: String?
    /// Batch failure summary text; non-empty while a persistent
    /// batch card is up, shown when the card is tapped.
    @Published var batchSummaryText = ""
    @Published var batchSummaryShow = false

    private let coordinator: AppLaunchCoordinator
    private var downloadHelper: DownloadHelper { coordinator.downloadHelper }
    private var sharedModel: SharedModel { coordinator.sharedModel }

    private var installQueue: [ZCSourceInstallJob] = []
    private var currentInstallJobKey: String?
    private var isInstallQueueRunning = false
    private var sessionTotalJobs = 0
    private var sessionFailures: [(jobKey: String, name: String, error: String)] = []
    private var sessionSuccesses: [(name: String, isUpdate: Bool, version: String?, bundleID: String?, isLocalFile: Bool)] = []
    private var sessionWasCancelled = false
    private var sessionAbortedJobs = 0
    private var observers: [NSObjectProtocol] = []

    @AppStorage("LCSaveDownloadedPackages") private var saveDownloadedPackages = true

    init(coordinator: AppLaunchCoordinator) {
        self.coordinator = coordinator
        installObservers()
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - Notification wiring (the fork's view contract)

    private func installObservers() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSNotification.InstallAppNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, let payload = note.object as? [String: Any], let installUrl = payload["url"] as? URL else { return }
            self.enqueue(.url(urlStr: installUrl.absoluteString,
                              name: payload["name"] as? String,
                              iconURL: payload["iconURL"] as? URL,
                              autoReplace: payload["autoReplace"] as? Bool ?? false,
                              bundleID: payload["bundleID"] as? String,
                              version: payload["version"] as? String))
        })
        observers.append(center.addObserver(forName: NSNotification.InstallLocalFileNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, let fileUrl = note.object as? URL else { return }
            self.enqueue(.file(fileUrl))
        })
        observers.append(center.addObserver(forName: NSNotification.InstallAppQueueNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, let payload = note.object as? [String: Any], let items = payload["items"] as? [[String: Any]] else { return }
            for item in items {
                guard let url = item["url"] as? URL else { continue }
                self.enqueue(.url(urlStr: url.absoluteString,
                                  name: item["name"] as? String,
                                  iconURL: item["iconURL"] as? URL,
                                  autoReplace: true,
                                  bundleID: item["bundleID"] as? String,
                                  version: item["version"] as? String))
            }
        })
        observers.append(center.addObserver(forName: NSNotification.InstallCancelAllNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.installQueue.removeAll()
            self.downloadHelper.queuedInstallCount = 0
            self.downloadHelper.clearAllSourceInstallStates()
        })
        observers.append(center.addObserver(forName: NSNotification.InstallCancelJobNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, let bundleID = note.object as? String else { return }
            if let idx = self.installQueue.firstIndex(where: { $0.bundleID == bundleID }) {
                self.installQueue.remove(at: idx)
                self.downloadHelper.queuedInstallCount = self.installQueue.count
                self.downloadHelper.clearSourceInstallState(bundleID)
            } else if self.downloadHelper.activeSourceBundleID == bundleID {
                self.downloadHelper.cancelCurrentJob()
            }
        })
        observers.append(center.addObserver(forName: NSNotification.InstallPrioritizeJobNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, let bundleID = note.object as? String,
                  let idx = self.installQueue.firstIndex(where: { $0.bundleID == bundleID }), idx > 0 else { return }
            let job = self.installQueue.remove(at: idx)
            self.installQueue.insert(job, at: 0)
        })
        observers.append(center.addObserver(forName: NSNotification.ShowInstallSummaryNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, !self.batchSummaryText.isEmpty else { return }
            self.batchSummaryShow = true
        })
        observers.append(center.addObserver(forName: NSNotification.OpenInstalledAppNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, let bundleID = note.object as? String else { return }
            Task { await self.launchApp(bundleID: bundleID) }
        })
    }

    // MARK: - Queue

    func enqueue(_ job: ZCSourceInstallJob) {
        let key = job.dedupeKey
        guard currentInstallJobKey != key,
              !installQueue.contains(where: { $0.dedupeKey == key }) else {
            return
        }
        installQueue.append(job)
        downloadHelper.queuedInstallCount = installQueue.count
        if let bundleID = job.bundleID {
            downloadHelper.setSourceInstallState(bundleID, .queued)
        }
        Task { await processQueue() }
    }

    private func processQueue() async {
        guard !isInstallQueueRunning else { return }
        isInstallQueueRunning = true
        sessionTotalJobs = 0
        sessionFailures = []
        sessionSuccesses = []
        sessionWasCancelled = false
        sessionAbortedJobs = 0
        downloadHelper.isInstallSessionActive = true
        defer {
            isInstallQueueRunning = false
            downloadHelper.isInstallSessionActive = false
            downloadHelper.isInstallingPhase = false
            downloadHelper.queuedInstallCount = 0
            reportSessionResults()
        }
        while !installQueue.isEmpty {
            let job = installQueue.removeFirst()
            currentInstallJobKey = job.dedupeKey
            sessionTotalJobs += 1
            downloadHelper.queuedInstallCount = installQueue.count
            downloadHelper.isInstallingPhase = false

            let result = await perform(job)

            if downloadHelper.cancelled {
                sessionWasCancelled = true
            } else {
                switch result {
                case .success(let model, let isUpdate, let version, let bundleID):
                    sessionSuccesses.append((name: job.displayName,
                                             isUpdate: isUpdate,
                                             version: model?.version ?? version,
                                             bundleID: model?.appInfo.bundleIdentifier() ?? bundleID,
                                             isLocalFile: job.bundleID == nil && version == nil))
                case .aborted:
                    sessionAbortedJobs += 1
                case .failed(let message):
                    sessionFailures.append((jobKey: job.dedupeKey, name: job.displayName, error: message))
                }
            }
            if let bundleID = job.bundleID {
                downloadHelper.clearSourceInstallState(bundleID)
            }
            currentInstallJobKey = nil
        }
    }

    private enum JobResult {
        case success(model: LCAppModel?, isUpdate: Bool, version: String?, bundleID: String?)
        case aborted
        case failed(String)
    }

    private func perform(_ job: ZCSourceInstallJob) async -> JobResult {
        // zContainer's own installs (links, Files picks) claim the
        // same installer; wait for a free slot, then hold it for
        // this job the way startInstallApp does.
        while coordinator.isInstalling {
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        coordinator.isInstalling = true
        defer { coordinator.isInstalling = false }

        switch job {
        case .url(let urlStr, let name, let iconURL, let autoReplace, let bundleID, let version):
            return await performURL(urlStr: urlStr, name: name, iconURL: iconURL, autoReplace: autoReplace, bundleID: bundleID, version: version)
        case .file(let fileUrl):
            return await performFile(fileUrl)
        }
    }

    // MARK: - URL jobs (download → library → install)

    private func performURL(urlStr: String, name: String?, iconURL: URL?, autoReplace: Bool, bundleID: String?, version: String?) async -> JobResult {
        if sharedModel.multiLCStatus == 2 {
            return .failed("lc.appList.manageInPrimaryTip".loc)
        }
        guard let installUrl = URL(string: urlStr) else {
            return .failed("lc.appList.urlInvalidError".loc)
        }
        if installUrl.isFileURL {
            return await performFile(installUrl)
        }

        let fileManager = FileManager.default
        let store = LCDownloadStore.shared
        let record = saveDownloadedPackages
            ? store.beginDownload(sourceURL: urlStr, name: name, bundleID: bundleID, version: version, iconURL: iconURL)
            : nil
        let destinationURL = record.map { store.fileURL(for: $0) }
            ?? fileManager.temporaryDirectory.appendingPathComponent("LCInstall-\(UUID().uuidString).ipa")
        if fileManager.fileExists(atPath: destinationURL.path) {
            try? fileManager.removeItem(at: destinationURL)
        }

        downloadHelper.downloadName = name ?? installUrl.lastPathComponent
        downloadHelper.downloadIconURL = iconURL
        if let bundleID {
            downloadHelper.activeSourceBundleID = bundleID
            downloadHelper.setSourceInstallState(bundleID, .downloading)
        }
        do {
            try await downloadHelper.download(url: installUrl, to: destinationURL, recordID: record?.id)
        } catch {
            if let record {
                if downloadHelper.currentJobCancelled || downloadHelper.cancelled {
                    store.remove(record)
                } else {
                    store.markPartial(record, downloadedBytes: downloadHelper.downloadedSize, totalBytes: downloadHelper.totalSize, resumeData: downloadHelper.lastResumeData)
                }
            } else {
                try? fileManager.removeItem(at: destinationURL)
            }
            return downloadHelper.currentJobCancelled || downloadHelper.cancelled ? .aborted : .failed(error.localizedDescription)
        }
        if downloadHelper.currentJobCancelled || downloadHelper.cancelled {
            if let record {
                store.remove(record)
            } else {
                try? fileManager.removeItem(at: destinationURL)
            }
            return .aborted
        }
        if let record {
            store.markCompleted(record)
        }

        downloadHelper.isInstallingPhase = true
        if let bundleID {
            downloadHelper.setSourceInstallState(bundleID, .installing)
        }
        let policy = sourcesPolicy(bundleID: bundleID, autoReplace: autoReplace)
        let outcome = await installMirroringProgress(destinationURL, policy: policy)
        if record == nil {
            try? fileManager.removeItem(at: destinationURL)
        }
        switch outcome {
        case .added(let model):
            if let record { finalize(record, with: model) }
            return .success(model: model, isUpdate: false, version: version, bundleID: bundleID)
        case .replaced(let model):
            if let record { finalize(record, with: model) }
            return .success(model: model, isUpdate: true, version: version, bundleID: bundleID)
        case .cancelled:
            return .aborted
        }
    }

    // MARK: - File jobs (downloads page / library)

    private func performFile(_ fileUrl: URL) async -> JobResult {
        downloadHelper.downloadName = fileUrl.lastPathComponent
        downloadHelper.downloadIconURL = nil
        downloadHelper.isInstallingPhase = true

        let store = LCDownloadStore.shared
        let inStore = fileUrl.standardizedFileURL.path.hasPrefix(store.folderURL.standardizedFileURL.path + "/")
        let record = inStore
            ? store.packages.first { store.fileURL(for: $0).standardizedFileURL == fileUrl.standardizedFileURL }
            : (saveDownloadedPackages ? store.beginImport(sourceFileURL: fileUrl) : nil)

        let outcome = await installMirroringProgress(fileUrl, policy: .ask)
        switch outcome {
        case .added(let model), .replaced(let model):
            if !inStore {
                try? FileManager.default.removeItem(at: fileUrl)
            }
            if let record { finalize(record, with: model) }
            let isUpdate: Bool = { if case .replaced = outcome { return true }; return false }()
            return .success(model: model, isUpdate: isUpdate, version: record?.version, bundleID: record?.bundleID)
        case .cancelled:
            if !inStore, let record {
                store.remove(record)
            }
            return .aborted
        }
    }

    // MARK: - Helpers

    /// The .fromSources policy for a URL job: an update replaces
    /// the installed copy the row was showing (its folder named
    /// explicitly), a fresh install installs as new.
    private func sourcesPolicy(bundleID: String?, autoReplace: Bool) -> AppInstallPolicy {
        guard autoReplace, let bundleID else {
            return .fromSources(bundleIdentifier: bundleID, replacesFolder: nil)
        }
        let installed = (sharedModel.apps + sharedModel.hiddenApps)
            .first { $0.appInfo.bundleIdentifier() == bundleID }
        return .fromSources(bundleIdentifier: bundleID, replacesFolder: installed?.appInfo.relativeBundlePath)
    }

    /// Runs the coordinator's install while mirroring its real
    /// decompress/sign progress into the helper the source rows
    /// and downloads page read.
    private func installMirroringProgress(_ url: URL, policy: AppInstallPolicy) async -> AppInstallOutcome {
        let mirror = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.downloadHelper.installProgressPercentage = self.coordinator.installProgress
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
        defer { mirror.cancel() }
        let outcome = await coordinator.installLocalIpa(url, policy: policy)
        if outcome.isCancelled, let message = coordinator.errorMessage {
            errorMessage = message
        }
        return outcome
    }

    /// Points a downloads-library record at the app just
    /// installed from it: real name/version from the parsed IPA
    /// plus the installed app's icon when it exists.
    private func finalize(_ record: LCDownloadedPackage, with model: LCAppModel) {
        let store = LCDownloadStore.shared
        store.updateMetadata(record, appName: model.displayName, bundleID: model.appInfo.bundleIdentifier(), version: model.version)
        let base = model.uiIsShared ? LCPath.lcGroupBundlePath : LCPath.bundlePath
        let icon = base.appendingPathComponent(model.appInfo.relativeBundlePath).appendingPathComponent("LCAppIconLight.png")
        if FileManager.default.fileExists(atPath: icon.path) {
            store.attachIcon(record, fromIconFile: icon)
        }
    }

    private func launchApp(bundleID: String) async {
        guard let model = (sharedModel.apps + sharedModel.hiddenApps)
            .first(where: { $0.appInfo.bundleIdentifier() == bundleID || $0.appInfo.relativeBundlePath == bundleID }) else {
            return
        }
        if model.appInfo.isLocked && !sharedModel.isHiddenAppUnlocked {
            guard (try? await LCUtils.authenticateUser()) == true else { return }
        }
        try? await model.runApp()
    }

    // MARK: - Session report (mirrors the fork's)

    private func reportSessionResults() {
        let failures = sessionFailures
        let successes = sessionSuccesses
        let total = sessionTotalJobs
        let cancelled = sessionWasCancelled
        let abortedJobs = sessionAbortedJobs
        sessionFailures = []
        sessionSuccesses = []
        sessionWasCancelled = false
        sessionAbortedJobs = 0
        guard total > 0 else { return }

        if total <= 1 {
            if let failure = failures.first {
                errorMessage = failure.error
            } else if !cancelled, let success = successes.first {
                downloadHelper.installCompletion = success.isLocalFile
                    ? .localFile(name: success.name)
                    : .single(name: success.name, isUpdate: success.isUpdate, version: success.version, bundleID: success.bundleID)
            }
            return
        }

        let failedJobs = Set(failures.map { $0.jobKey }).count
        let updates = successes.filter { $0.isUpdate }.count
        let installs = successes.count - updates
        if !failures.isEmpty {
            var text = "lc.install.batchSummary.result %lld %lld".localizeWithFormat(total - failedJobs - abortedJobs, failedJobs)
            for failure in failures {
                text += "\n\(failure.name)：\(failure.error)"
            }
            batchSummaryText = text
            downloadHelper.installCompletion = .batch(done: total - failedJobs - abortedJobs, failed: failedJobs, updates: updates, installs: installs)
        } else if !cancelled && abortedJobs < total {
            downloadHelper.installCompletion = .batch(done: total - abortedJobs, failed: 0, updates: updates, installs: installs)
        }
    }
}

private extension AppInstallOutcome {
    var isCancelled: Bool {
        if case .cancelled = self { return true }
        return false
    }
}
