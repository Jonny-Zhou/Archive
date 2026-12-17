//
//  Shared.swift
//  LiveContainerSwiftUI
//
//  Created by s s on 2024/8/22.
//

import SwiftUI
import UniformTypeIdentifiers
import SafariServices
import Security
import Combine

struct LCPath {
    public static let docPath = {
        let fm = FileManager()
        return fm.urls(for: .documentDirectory, in: .userDomainMask).last!
    }()
    public static let bundlePath = docPath.appendingPathComponent("Applications")
    public static let dataPath = docPath.appendingPathComponent("Data/Application")
    public static let appGroupPath = docPath.appendingPathComponent("Data/AppGroup")
    public static let tweakPath = docPath.appendingPathComponent("Tweaks")
    
    public static let lcGroupDocPath = {
        let fm = FileManager()
        // it seems that Apple don't want to create one for us, so we just borrow our Store's
        if let appGroupPathUrl = LCSharedUtils.appGroupPath() {
            return appGroupPathUrl.appendingPathComponent("LiveContainer")
        } else if let appGroupPathUrl =
                    FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.SideStore.SideStore") {
            return appGroupPathUrl.appendingPathComponent("LiveContainer")
        } else {
            return docPath
        }
    }()
    public static let lcGroupBundlePath = lcGroupDocPath.appendingPathComponent("Applications")
    public static let lcGroupDataPath = lcGroupDocPath.appendingPathComponent("Data/Application")
    public static let lcGroupAppGroupPath = lcGroupDocPath.appendingPathComponent("Data/AppGroup")
    public static let lcGroupTweakPath = lcGroupDocPath.appendingPathComponent("Tweaks")
    
    public static func ensureAppGroupPaths() throws {
        let fm = FileManager()
        if !fm.fileExists(atPath: LCPath.lcGroupBundlePath.path) {
            try fm.createDirectory(at: LCPath.lcGroupBundlePath, withIntermediateDirectories: true)
        }
        if !fm.fileExists(atPath: LCPath.lcGroupDataPath.path) {
            try fm.createDirectory(at: LCPath.lcGroupDataPath, withIntermediateDirectories: true)
        }
        if !fm.fileExists(atPath: LCPath.lcGroupTweakPath.path) {
            try fm.createDirectory(at: LCPath.lcGroupTweakPath, withIntermediateDirectories: true)
        }
    }
}


/// One queued install, shown as a placeholder row on the apps
/// tab. Lives on SharedModel so every install entry point
/// (sources tab, deep links, files, the install notification)
/// claims a slot the same way. Downloads for queued installs
/// run in parallel through LCDownloadEngine; the install step
/// itself runs one at a time in queue order.
struct PendingInstall: Identifiable, Equatable {
    enum Phase: Equatable {
        case downloading
        case installing
        /// Blocked on a user choice (replace-existing alert,
        /// hidden app authentication); no progress to report.
        case awaitingChoice
    }

    let id = UUID()
    var name: String
    var iconURL: URL?
    var bundleId: String?
    var phase: Phase = .downloading
    /// Download request not yet picked up by the app list.
    /// Cleared once the download has started, so a request is
    /// never lost just because the apps tab was not mounted
    /// yet, and never runs twice.
    var downloadURL: URL?
    /// Download fraction 0...1; negative means the total
    /// size is unknown.
    var downloadProgress: Float = -1
    var downloadedBytes: Int64 = 0
    var totalBytes: Int64 = 0
    /// LCDownloadEngine job id once the download has
    /// started; nil for local-file installs.
    var downloadJobId: String?
    /// Silent install (sources menu choice, captured
    /// when the install was queued): the install step
    /// skips its confirmation prompts — currently the
    /// replace-vs-install-as-new alert, resolved as
    /// "replace the existing copy" (or install as new
    /// when only an orphan folder is in the way).
    /// Hidden-app authentication is not a confirmation
    /// and still runs.
    var silentInstall: Bool = false
}

class SharedModel: ObservableObject {
    @Published var selectedTab: LCTabIdentifier = .apps
    /// Pending "show 软件源 → 下载" request. Install
    /// entry points set it (with the tab switch) instead
    /// of only mutating the sources view's local page
    /// state: the sources view may not be materialized
    /// yet (its tab never selected this session), or a
    /// detail-page pop in the same transaction can
    /// swallow the local write — either way the request
    /// survives here and the sources view consumes it
    /// on appear / on change.
    @Published var pendingShowDownloads = false

    /// Routes the user to 软件源 → 下载： selects the
    /// sources tab and leaves the page request for the
    /// sources view to consume.
    func showSourceDownloads() {
        pendingShowDownloads = true
        selectedTab = .sources
    }

    /// Bundle identifiers (lowercased) of installed
    /// guests with an available update, from the
    /// sources view's deduplicated update判定. Drives
    /// the App-tab icon badges and the
    /// LCUpdateBadges.json file LCDesktop reads.
    @Published var updatableBundleIDs: Set<String> = []

    /// 「软件更新提醒」 toggle (Settings, default on):
    /// gates the App-tab per-icon badges and the
    /// desktop badges (through the JSON enabled flag).
    /// The 更新 segment count badge is not gated.
    /// The key name is shared with LCDesktop, which
    /// reads/writes the same switch through the JSON
    /// enabled flag.
    static let updateBadgesEnabledKey = "LCUpdateReminderEnabled"

    var updateBadgesEnabled: Bool {
        UserDefaults.standard.object(forKey: Self.updateBadgesEnabledKey) as? Bool ?? true
    }

    /// LCUpdateBadges.json in Documents: the updatable
    /// BID set for LCDesktop's desktop badges.
    /// Format: {"enabled": Bool, "bids": [String]
    /// (sorted, lowercased), "timestamp": seconds
    /// since 1970}.
    static var updateBadgesFileURL: URL {
        LCPath.docPath.appendingPathComponent("LCUpdateBadges.json")
    }

    private static func persistedUpdateBadgesObject() -> [String: Any]? {
        guard let data = try? Data(contentsOf: updateBadgesFileURL),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return object
    }

    /// Records a fresh update判定： publishes the set
    /// for the App-tab badges and rewrites the JSON
    /// LCDesktop reads. Writes only when the set
    /// actually changed, so recomputes that land on
    /// the same set cost no disk churn.
    func updateUpdatableBundleIDs(_ bundleIDs: Set<String>) {
        let normalized = Set(bundleIDs.map { $0.lowercased() })
        guard normalized != updatableBundleIDs else { return }
        updatableBundleIDs = normalized
        writeUpdateBadgesFile(adoptingFileEnabled: true)
    }

    /// Rewrites LCUpdateBadges.json. With
    /// `adoptingFileEnabled` (the判定-recompute path),
    /// the file's current enabled flag wins — LCDesktop
    /// may have toggled it — and is adopted into
    /// defaults so LC's own toggle reflects it. The
    /// Settings toggle path passes false: the user's
    /// flip in LC settings is authoritative.
    func writeUpdateBadgesFile(adoptingFileEnabled: Bool) {
        var enabled = updateBadgesEnabled
        if adoptingFileEnabled,
           let fileEnabled = Self.persistedUpdateBadgesObject()?["enabled"] as? Bool {
            enabled = fileEnabled
            UserDefaults.standard.set(fileEnabled, forKey: Self.updateBadgesEnabledKey)
        }
        let payload: [String: Any] = [
            "enabled": enabled,
            "bids": updatableBundleIDs.sorted(),
            "timestamp": Date().timeIntervalSince1970,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) else {
            return
        }
        try? data.write(to: Self.updateBadgesFileURL, options: .atomic)
    }

    /// Seeds the badge set (and the enabled flag,
    /// which LCDesktop may have toggled) from the
    /// last session's file so App-tab badges show
    /// before the sources view's first recompute
    /// lands.
    private func loadPersistedUpdateBadges() {
        guard let object = Self.persistedUpdateBadgesObject() else {
            return
        }
        if let fileEnabled = object["enabled"] as? Bool {
            UserDefaults.standard.set(fileEnabled, forKey: Self.updateBadgesEnabledKey)
        }
        if let bids = object["bids"] as? [String] {
            updatableBundleIDs = Set(bids.map { $0.lowercased() })
        }
    }
    /// Install replace-choice alert, presented at
    /// the tab-view level so it can appear while
    /// the user watches progress on 软件源 → 下载
    /// instead of the App tab.
    let installReplaceAlert = AlertHelper<AppReplaceOption>()
    @Published var installOptions: [AppReplaceOption] = []
    @Published var deepLink: URL?
    /// Queued installs in request order. The first entry is
    /// the one installing (or next to install); later entries
    /// may already be downloading in parallel.
    @Published var installQueue: [PendingInstall] = []

    /// Adds an install to the queue unless the same download
    /// is already queued. Returns the queued entry's id.
    @discardableResult
    func enqueueInstall(_ pending: PendingInstall) -> UUID {
        if let downloadURL = pending.downloadURL,
           let existing = installQueue.first(where: { $0.downloadURL == downloadURL || $0.downloadJobId == LCDownloadEngine.jobId(for: downloadURL) }) {
            return existing.id
        }
        installQueue.append(pending)
        return pending.id
    }

    func removeInstall(id: UUID) {
        installQueue.removeAll { $0.id == id }
    }

    func updateInstall(id: UUID, _ mutate: (inout PendingInstall) -> Void) {
        guard let index = installQueue.firstIndex(where: { $0.id == id }) else { return }
        mutate(&installQueue[index])
    }
    
    @Published var isHiddenAppUnlocked = false
    @Published var developerMode = false
    // 0 = current liveContainer is the primary one,
    // 2 = current liveContainer is not the primary one
    @Published var multiLCStatus = 0
    @Published var isJITModalOpen = false
    
    @Published var enableMultipleWindow = false

    @Published var appDataFolderNames: [String] = []
    @Published var tweakFolderNames: [String] = []
    
    @Published var apps : [LCAppModel] = []
    @Published var arm32EmuApps : [LCAppModel] = []
    @Published var hiddenApps : [LCAppModel] = []
    
    @Published var pidCallback : ((NSNumber, Error?) -> Void)? = nil
    
    static let isPhone: Bool = {
        UIDevice.current.userInterfaceIdiom == .phone
    }()
    
    static let isLiquidGlassEnabled: Bool = {
        if let symbol = dlsym(UnsafeMutableRawPointer(bitPattern:-2), "_UISolariumEnabled") {
            return unsafeBitCast(symbol, to: (@convention(c) () -> Bool).self)()
        }
        return false
    }()
    
    var mainWindowOpened = false
    
    public static let keychainAccessGroupCount = 128
    
    func updateMultiLCStatus() {
        if LCUtils.appUrlScheme()?.lowercased() != "livecontainer" {
            multiLCStatus = 2
        } else {
            multiLCStatus = 0
        }
    }
    
    init() {
        loadPersistedUpdateBadges()
        updateMultiLCStatus()
        // Always-subscribed install receiver: external
        // installers hand IPAs to LC by posting
        // InstallAppNotification with a file URL. The
        // subscription lives on the model, not on the
        // app-list view, so a posted install registers
        // deterministically even when the apps tab was never
        // selected. The request joins the install queue; the
        // app list picks it up on appear / on change.
        NotificationCenter.default.addObserver(
            forName: NSNotification.InstallAppNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self,
                  let info = notification.object as? [String: Any],
                  let installURL = info["url"] as? URL else {
                return
            }
            let name = installURL.deletingPathExtension().lastPathComponent
            self.enqueueInstall(PendingInstall(
                name: name.isEmpty ? "IPA" : name,
                downloadURL: installURL
            ))
            self.selectedTab = .apps
        }
        // Downloads interrupted by an app restart resume
        // from their persisted state; re-queue them so the
        // user sees progress and the install continues.
        for restored in LCDownloadEngine.shared.restorableInstalls() {
            enqueueInstall(restored)
        }
    }
}

class DataManager {
    static let shared = DataManager()
    let model = SharedModel()
}

enum LCSourceInstallState {
    case install
    case update
    /// Installed and already at (or past) the source's latest
    /// version; carries the copy to launch.
    case open(LCAppModel)
}

enum LCVersionCompare {
    /// Compares two version strings by their dotted numeric core
    /// ("1.10" > "1.9", "1.2" == "1.2.0"). The core is extracted
    /// from wherever it sits, so tag spellings like "v3.0.10",
    /// "release-3.0.10" and "3.0.10-release" all match an
    /// installed "3.0.10" — previously the differing suffix made
    /// equal cores uncomparable and the app showed "update"
    /// forever right after installing that very version. Equal
    /// cores only differ when one side is a prerelease
    /// ("2.0-beta" < "2.0"); build/revision suffixes and
    /// parenthetical build numbers are ignored. Returns nil
    /// when either side has no numeric core ("Unknown", "?",
    /// commit hash) — callers treat nil as "show update" rather
    /// than risk hiding it, except a hash latest version, which
    /// hasComparableCore screens out before comparing.
    static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult? {
        guard let left = parse(lhs), let right = parse(rhs) else {
            return nil
        }
        let count = max(left.core.count, right.core.count)
        for index in 0..<count {
            let leftComponent = index < left.core.count ? left.core[index] : 0
            let rightComponent = index < right.core.count ? right.core[index] : 0
            if leftComponent != rightComponent {
                return leftComponent < rightComponent ? .orderedAscending : .orderedDescending
            }
        }
        if left.suffix == right.suffix {
            return .orderedSame
        }
        switch (left.prereleaseRank, right.prereleaseRank) {
        case (nil, nil):
            // Same core, only build/release suffixes differ.
            return .orderedSame
        case (_?, nil):
            return .orderedAscending
        case (nil, _?):
            return .orderedDescending
        case let (leftRank?, rightRank?):
            if leftRank != rightRank {
                return leftRank < rightRank ? .orderedAscending : .orderedDescending
            }
            let leftNumber = left.suffixNumber
            let rightNumber = right.suffixNumber
            if leftNumber != rightNumber {
                return leftNumber < rightNumber ? .orderedAscending : .orderedDescending
            }
            return .orderedSame
        }
    }

    /// Whether a version string carries a numeric core that can be
    /// ordered against an installed version. Workflow/nightly
    /// builds that have not been released yet often publish the
    /// commit hash as the version ("ce950e1139759b5ce1d0435b311
    /// ab2cc4db2bb64", or a short hash); a hash has no ordering, so
    /// treating it as "uncomparable, show update" made those apps
    /// sit in the updatable list forever even when the installed
    /// copy came from that very build. Callers use this to show
    /// "open" for an installed app instead. A hash that happens
    /// to start with digits would otherwise parse its leading
    /// digits as a core, so long hex strings are rejected up
    /// front. Normal suffixed versions ("2.0-beta") still have a
    /// core and keep the existing compare behavior.
    static func hasComparableCore(_ version: String) -> Bool {
        let text = version.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.count >= 7, text.count <= 64,
           text.allSatisfy({ $0.isHexDigit }),
           text.contains(where: { $0.isLetter }) {
            return false
        }
        return parse(version) != nil
    }

    private struct ParsedVersion {
        let core: [Int]
        let suffix: String
        /// Non-nil for prerelease suffixes, ordered
        /// alpha < beta < rc/preview < other prerelease markers.
        let prereleaseRank: Int?
        /// First number inside the suffix ("beta2" -> 2), for
        /// ordering two prereleases of the same rank.
        let suffixNumber: Int
    }

    private static func parse(_ version: String) -> ParsedVersion? {
        var text = version.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // A bare commit hash has no ordering; without this guard
        // extracting the core would invent one from its digits.
        if text.count >= 7, text.count <= 64,
           text.allSatisfy({ $0.isHexDigit }),
           text.contains(where: { $0.isLetter }) {
            return nil
        }
        // Parenthetical build numbers ("3.0.10 (123)") and build
        // metadata ("3.0.10+123") do not affect precedence.
        while let open = text.firstIndex(of: "("),
              let close = text[open...].firstIndex(of: ")") {
            text.removeSubrange(open...close)
        }
        if let plusIndex = text.firstIndex(of: "+") {
            text = String(text[..<plusIndex])
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // The numeric core may sit behind a tag prefix
        // ("v3.0.10", "release-3.0.10"); start parsing at its
        // first digit. A lone number glued to a word ("app3")
        // is not a version, so a prefixed core must be dotted.
        guard let firstDigit = text.firstIndex(where: { $0.isNumber }) else {
            return nil
        }
        let hasPrefix = firstDigit != text.startIndex
        let body = String(text[firstDigit...])
        var core: [Int] = []
        var suffix = ""
        for component in body.split(separator: ".", omittingEmptySubsequences: false) {
            let digits = component.prefix(while: { $0.isNumber })
            if suffix.isEmpty, !digits.isEmpty, let number = Int(digits) {
                // "1.2beta" / "1.2-rc1": numeric part joins the
                // core, the rest becomes the suffix.
                core.append(number)
                suffix = String(component.dropFirst(digits.count))
            } else {
                suffix += (suffix.isEmpty ? "" : ".") + component
            }
        }
        guard !core.isEmpty, !hasPrefix || core.count > 1 else {
            return nil
        }
        suffix = suffix.trimmingCharacters(in: CharacterSet(charactersIn: "-._ "))
        // A purely numeric suffix is a build/revision number
        // ("3.0.10-1"); the installed copy rarely reports it, so
        // counting it would pin the app in "update" forever.
        if !suffix.isEmpty, suffix.allSatisfy({ $0.isNumber }) {
            suffix = ""
        }
        let rank: Int?
        if suffix.contains("alpha") {
            rank = 0
        } else if suffix.contains("beta") {
            rank = 1
        } else if suffix.contains("rc") || suffix.contains("preview") {
            rank = 2
        } else if ["pre", "dev", "nightly", "snapshot", "canary", "testflight"]
            .contains(where: { suffix.contains($0) }) {
            rank = 1
        } else {
            rank = nil
        }
        let suffixDigits = suffix.drop(while: { !$0.isNumber }).prefix(while: { $0.isNumber })
        return ParsedVersion(
            core: core,
            suffix: suffix,
            prereleaseRank: rank,
            suffixNumber: Int(suffixDigits) ?? 0
        )
    }
}


extension SharedModel {
    /// Install-button state for a source app. Matches installed
    /// apps (including hidden and 32-bit lists) by bundle
    /// identifier, case-insensitively; with several copies the
    /// newest installed version wins. No source version info or
    /// an uncomparable installed version shows "update" instead
    /// of hiding the button; a latest version with no numeric
    /// core (commit hash) shows "open" instead of a permanent
    /// "update" — this already covers AltStore sources, not just
    /// GitHub ones.
    ///
    /// Sources do not always declare the bundle identifier the
    /// IPA actually carries: one source lists two entries under
    /// the same declared identifier, one of them a different
    /// build of the app whose real identifier differs only in
    /// the vendor prefix. Bundle-identifier matching then sees
    /// only the older copy under the declared identifier and
    /// shows "update" forever, even with the new build
    /// installed. A narrow fallback covers that: an installed
    /// app whose bundle identifier's last component matches the
    /// declared one's and whose display name is a prefix of the
    /// source name (or vice versa, "Kazumi" vs "Kazumi for
    /// iOS") also counts, but only ever to show "open" — at or
    /// past the latest version, or when the latest version is a
    /// hash with no ordering. It never produces "update", so a
    /// same-named older copy cannot pin the entry in the
    /// updatable list; with no bundle-identifier match it shows
    /// "install" instead. Exact-name matching was tried first
    /// and did nothing here, because the source name carries a
    /// suffix the installed display name does not.
    func sourceInstallState(bundleIdentifier: String, name: String, latestVersion: String?) -> LCSourceInstallState {
        let target = bundleIdentifier.lowercased()
        let installed = apps + hiddenApps + arm32EmuApps
        let matches = installed.filter {
            $0.bundleIdentifier.lowercased() == target
        }
        let targetLastComponent = Self.normalizedAppName(
            bundleIdentifier.components(separatedBy: ".").last ?? ""
        )
        let targetName = Self.normalizedAppName(name)
        let fallbackMatches = installed.filter { model in
            guard model.bundleIdentifier.lowercased() != target,
                  targetLastComponent.count >= 4,
                  Self.normalizedAppName(
                      model.bundleIdentifier.components(separatedBy: ".").last ?? ""
                  ) == targetLastComponent else {
                return false
            }
            let displayName = Self.normalizedAppName(model.displayName)
            let shorter = min(displayName.count, targetName.count)
            guard shorter >= 4 else { return false }
            return displayName.hasPrefix(targetName) || targetName.hasPrefix(displayName)
        }
        guard !matches.isEmpty || !fallbackMatches.isEmpty else {
            return .install
        }
        guard let latestVersion, !latestVersion.isEmpty else {
            return matches.isEmpty ? .install : .update
        }
        // Latest "version" is a commit hash or otherwise has no
        // numeric core (unreleased workflow build): it cannot be
        // ordered against the installed copy, and showing
        // "update" would pin it in the updatable list forever.
        // Installed means open; not installed never reaches here.
        // The bundle-identifier match wins the launch when both
        // copies exist, since that is the build this entry's
        // download actually is.
        guard LCVersionCompare.hasComparableCore(latestVersion) else {
            return .open(matches.first ?? fallbackMatches[0])
        }
        for match in matches + fallbackMatches {
            guard let result = LCVersionCompare.compare(match.version, latestVersion) else {
                continue
            }
            if result == .orderedSame || result == .orderedDescending {
                return .open(match)
            }
        }
        return matches.isEmpty ? .install : .update
    }

    /// Name-based install-state fallback for source entries whose
    /// declared bundle identifier matches no installed app (the
    /// source lists a different identifier than the IPA actually
    /// carries, or none at all). Installed apps are matched by
    /// name instead: the source name and the installed display
    /// name (or the last component of its bundle identifier) are
    /// compared with case, spaces and punctuation removed, and
    /// one being a prefix of the other also counts ("Kazumi-Swift"
    /// vs the installed "Kazumi"). A name match with an older or
    /// uncomparable version shows "update", at or past the latest
    /// version (or a hash version with no numeric core) shows
    /// "open", and no match shows "install" — so the updatable
    /// category only lists entries recognized as installed. The
    /// trade-off is that a same-named unrelated app can be
    /// mistaken for this one; tapping update still installs over
    /// it only after the usual replace prompt. Callers only use
    /// this when bundle-identifier matching found nothing, so
    /// entries with a reliable identifier keep the stricter
    /// behavior above.
    func nameMatchedInstallState(name: String, latestVersion: String?) -> LCSourceInstallState {
        let target = Self.normalizedAppName(name)
        guard !target.isEmpty else {
            return .install
        }
        let matches = (apps + hiddenApps + arm32EmuApps).filter { model in
            let candidates = [
                Self.normalizedAppName(model.displayName),
                Self.normalizedAppName(model.bundleIdentifier.components(separatedBy: ".").last ?? ""),
            ]
            return candidates.contains { candidate in
                guard !candidate.isEmpty else { return false }
                if candidate == target { return true }
                let shorter = min(candidate.count, target.count)
                guard shorter >= 4 else { return false }
                return candidate.hasPrefix(target) || target.hasPrefix(candidate)
            }
        }
        guard !matches.isEmpty else {
            return .install
        }
        guard let latestVersion, !latestVersion.isEmpty else {
            return .update
        }
        // Latest "version" is a commit hash or otherwise has no
        // numeric core (unreleased workflow build): it cannot be
        // ordered against the installed copy, and showing
        // "update" would pin it in the updatable list forever.
        // Installed means open; not installed never reaches here.
        guard LCVersionCompare.hasComparableCore(latestVersion) else {
            return .open(matches[0])
        }
        for match in matches {
            guard let result = LCVersionCompare.compare(match.version, latestVersion) else {
                continue
            }
            if result == .orderedSame || result == .orderedDescending {
                return .open(match)
            }
        }
        return .update
    }

    private static func normalizedAppName(_ name: String) -> String {
        name.lowercased().filter { $0.isLetter || $0.isNumber }
    }}

extension LCAppModel {
    /// The home-screen tap-to-launch path, shared with the sources
    /// "open" button: bring an existing multitask window to the
    /// front when there is one, authenticate locked apps, then
    /// launch with the selected (default/last) container.
    func launchFromHomeScreen(onError: @escaping (String) -> Void) {
        if #available(iOS 16.0, *),
           let currentDataFolder = uiSelectedContainer?.folderName,
           MultitaskManager.isUsing(container: currentDataFolder) {
            var found = false
            if #available(iOS 16.1, *) {
                found = MultitaskWindowManager.openExistingAppWindow(dataUUID: currentDataFolder)
            }
            if !found {
                found = MultitaskDockManager.shared.bringMultitaskViewToFront(uuid: currentDataFolder)
            }
            if found {
                return
            }
        }

        Task {
            if appInfo.isLocked && !DataManager.shared.model.isHiddenAppUnlocked {
                do {
                    if !(try await LCUtils.authenticateUser()) {
                        return
                    }
                } catch {
                    onError(error.localizedDescription)
                    return
                }
            }
            do {
                try await runApp(multitask: nil)
            } catch {
                onError(error.localizedDescription)
            }
        }
    }
}

class AlertHelper<T> : ObservableObject {
    @Published var show = false
    private var result : T?
    private var c : UnsafeContinuation<Void, Never>? = nil
    
    func open() async -> T? {
        await withUnsafeContinuation { c in
            self.c = c
            Task { await MainActor.run {
                self.show = true
            }}
        }
        return self.result
    }
    
    func close(result: T?) {
        if let c {
            self.result = result
            c.resume()
            self.c = nil
        }
        DispatchQueue.main.async {
            self.show = false
        }

    }
}

typealias YesNoHelper = AlertHelper<Bool>

class InputHelper : AlertHelper<String> {
    @Published var initVal = ""
    
    func open(initVal: String) async -> String? {
        self.initVal = initVal
        return await super.open()
    }
    
    override func open() async -> String? {
        self.initVal = ""
        return await super.open()
    }
}

extension String: @retroactive Error {}
extension String: @retroactive LocalizedError {
    public var errorDescription: String? { return self }
        
    private static var enBundle : Bundle? = {
        let language = "en"
        let path = Bundle.main.path(forResource:language, ofType: "lproj")
        let bundle = Bundle(path: path!)
        return bundle
    }()
    
    var loc: String {
        let message = NSLocalizedString(self, comment: "")
        if message != self {
            return message
        }

        if let forcedString = String.enBundle?.localizedString(forKey: self, value: nil, table: nil){
            return forcedString
        }else {
            return self
        }
    }
    
    func localizeWithFormat(_ arguments: CVarArg...) -> String{
        String.localizedStringWithFormat(self.loc, arguments)
    }
    
    func sanitizeNonACSII() -> String  {
        filter { $0.isASCII }
    }
}

extension UTType {
    static let ipa = UTType(filenameExtension: "ipa")!
    static let tipa = UTType(filenameExtension: "tipa")!
    static let dylib = UTType(filenameExtension: "dylib")!
    static let deb = UTType(filenameExtension: "deb")!
    static let lcFramework = UTType(filenameExtension: "framework", conformingTo: .package)!
    static let p12 = UTType(filenameExtension: "p12")!
}

extension Color {
    func readableTextColor() -> Color {
        let color = Color(.systemBackground)
        let percentage = 0.5
        
        // https://stackoverflow.com/a/78649412
        let components1 = UIColor(self).cgColor.components!
        var bgR: CGFloat = 0, bgG: CGFloat = 0, bgB: CGFloat = 0, bgA: CGFloat = 0
        UIColor(color).getRed(&bgR, green: &bgG, blue: &bgB, alpha: &bgA)
        var red = (1.0 - percentage) * components1[0] + percentage * bgR
        var green = (1.0 - percentage) * components1[1] + percentage * bgG
        var blue = (1.0 - percentage) * components1[2] + percentage * bgB
        //var alpha = (1.0 - percentage) * components1[3] + percentage * bgA
        //UIColor(mix(with: Color(.systemBackground), by: 0.5)).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        
        let brightness = (0.2126*red + 0.7152*green + 0.0722*blue);
        let brightnessOffset = brightness < 0.5 ? 0.4 : -0.4
        red = min(Double(red) + brightnessOffset, 1.0)
        green = min(Double(green) + brightnessOffset, 1.0)
        blue = min(Double(blue) + brightnessOffset, 1.0)
        return Color(red: red, green: green, blue: blue)
    }
}

struct ImageDocument: FileDocument {
    var data: Data
    
    static var readableContentTypes: [UTType] {
        [UTType.image] // Specify that the document supports image files
    }
    
    // Initialize with data
    init(uiImage: UIImage) {
        self.data = uiImage.pngData()!
    }
    
    // Function to read the data from the file
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.data = data
    }
    
    // Write data to the file
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        return FileWrapper(regularFileWithContents: data)
    }
}


struct SiteAssociationDetailItem : Codable {
    var appID: String?
    var appIDs: [String]?
    
    func getBundleIds() -> [String] {
        var ans : [String] = []
        // get rid of developer id
        if let appID = appID, appID.count > 11 {
            let index = appID.index(appID.startIndex, offsetBy: 11)
            let modifiedString = String(appID[index...])
            ans.append(modifiedString)
        }
        if let appIDs = appIDs {
            for appID in appIDs {
                if appID.count > 11 {
                    let index = appID.index(appID.startIndex, offsetBy: 11)
                    let modifiedString = String(appID[index...])
                    ans.append(modifiedString)
                }
            }
        }
        return ans
    }
}

struct AppLinks : Codable {
    var details : [SiteAssociationDetailItem]?
}

struct SiteAssociation : Codable {
    var applinks: AppLinks?
}


struct JITStreamerEBLaunchAppResponse : Codable {
    let ok: Bool
    let launching: Bool
    let position: Int?
    let error: String?
}

struct JITStreamerEBStatusResponse : Codable {
    let ok: Bool
    let done: Bool
    let position: Int?
    let error: String?
}

struct JITStreamerEBMountResponse : Codable {
    let ok: Bool
    let mounting: Bool
    let error: String?
}



extension NSNotification {
    static let InstallAppNotification = Notification.Name.init("InstallAppNotification")
}

public enum LCTabIdentifier: Hashable {
    case sources
    case apps
    case tweaks
    case settings
}


enum BatchMoveError: LocalizedError {
    case emptySource(URL)
    case sourceDoesNotExist(URL)
    case sourceIsNotReachable(URL, underlying: Error)
    case sourceParentIsNotWritable(URL)
    case destinationAlreadyExists(URL)
    case destinationParentDoesNotExist(URL)
    case destinationParentIsNotDirectory(URL)
    case destinationParentIsNotWritable(URL)
    case duplicateSource(URL)
    case duplicateDestination(URL)
    case sourceEqualsDestination(URL)
    case moveWouldPlaceDirectoryInsideItself(source: URL, destination: URL)
    case moveFailed(source: URL, destination: URL, underlying: Error)

    var errorDescription: String? {
        switch self {
        case .emptySource(let url):
            return "lc.batchMove.emptySource %@".localizeWithFormat(url.absoluteString)
        case .sourceDoesNotExist(let url):
            return "lc.batchMove.sourceDoesNotExist %@".localizeWithFormat(url.path)
        case .sourceIsNotReachable(let url, let error):
            return "lc.batchMove.sourceNotReachable %@ %@".localizeWithFormat(url.path, String(describing: error))
        case .sourceParentIsNotWritable(let url):
            return "lc.batchMove.sourceParentNotWritable %@".localizeWithFormat(url.path)
        case .destinationAlreadyExists(let url):
            return "lc.batchMove.destinationExists %@".localizeWithFormat(url.path)
        case .destinationParentDoesNotExist(let url):
            return "lc.batchMove.destinationParentMissing %@".localizeWithFormat(url.path)
        case .destinationParentIsNotDirectory(let url):
            return "lc.batchMove.destinationParentNotDirectory %@".localizeWithFormat(url.path)
        case .destinationParentIsNotWritable(let url):
            return "lc.batchMove.destinationParentNotWritable %@".localizeWithFormat(url.path)
        case .duplicateSource(let url):
            return "lc.batchMove.duplicateSource %@".localizeWithFormat(url.path)
        case .duplicateDestination(let url):
            return "lc.batchMove.duplicateDestination %@".localizeWithFormat(url.path)
        case .sourceEqualsDestination(let url):
            return "lc.batchMove.sourceEqualsDestination %@".localizeWithFormat(url.path)
        case .moveWouldPlaceDirectoryInsideItself(let source, let destination):
            return "lc.batchMove.moveInsideItself %@ %@".localizeWithFormat(source.path, destination.path)
        case .moveFailed(let source, let destination, let error):
            return "lc.batchMove.moveFailed %@ %@ %@".localizeWithFormat(source.path, destination.path, String(describing: error))
        }
    }

}
