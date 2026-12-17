//
//  LCAltStoreSourcesView.swift
//  LiveContainerSwiftUI
//
//  Created by Stephen B on 2025/2/15.
//

import Foundation
import SwiftUI
import UIKit
import CryptoKit

/// Append-only performance log for the Sources page
/// (Documents/LCSourcePerf.log): tap, cache/decode and
/// first-render timings, so a slow source open on
/// device can be pinned to a stage instead of guessed
/// at. Writes run on a serial queue off the main
/// thread; the log never blocks the UI it measures.
enum LCSourcePerfLog {
    private static let queue = DispatchQueue(label: "lc.source.perf.log")
    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter
    }()

    static func log(_ message: String) {
        // Diagnostic only: written while the Settings
        // diagnostic-logging switch is on.
        guard LCDebugLog.enabled else {
            return
        }
        let line = "\(formatter.string(from: Date())) \(message)\n"
        queue.async {
            guard let logs = LCDebugLog.logsDirectory else {
                return
            }
            let url = logs.appendingPathComponent("LCSourcePerf.log")
            // Keep the log bounded: past 1 MB it restarts
            // instead of growing forever.
            if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? nil, size > 1024 * 1024 {
                try? FileManager.default.removeItem(at: url)
            }
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: Data(line.utf8))
            } else {
                try? Data(line.utf8).write(to: url)
            }
        }
    }

    static func ms(since start: Date) -> Int {
        Int(Date().timeIntervalSince(start) * 1000)
    }
}

/// How the Sources page orders apps within the
/// current scope: 默认排序 by app name, 最近更新 by
/// release date, newest first.
struct AltStoreSourceAppVersion: Identifiable, Hashable {
    /// Content-derived identity (assigned by the loader):
    /// fresh random ids on every decode made each refresh
    /// of a 23k-app source a full list teardown.
    let id: UUID
    let version: String
    let buildVersion: String?
    let releaseDate: Date?
    let localizedDescription: String?
    let downloadURL: URL
    let size: Int64?

    static func == (lhs: AltStoreSourceAppVersion, rhs: AltStoreSourceAppVersion) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

struct AltStoreSourceApp: Identifiable, Hashable {
    let id: UUID
    let name: String
    let bundleIdentifier: String
    let developerName: String?
    let subtitle: String?
    let description: String?
    let iconURL: URL?
    let tintColor: Color?
    /// App-level website when the source provides one. The AltStore
    /// format only defines `website` on the source itself, but some
    /// sources add it per app; nil when absent.
    let website: URL?
    /// App-level size some sources provide alongside the legacy
    /// single-version fields; version entries carry their own size.
    let size: Int64?
    let screenshots: [URL]
    let versions: [AltStoreSourceAppVersion]
    let latestVersion: AltStoreSourceAppVersion?
    let isBeta: Bool
    /// Display fallbacks for entries without a usable
    /// version record — chiefly locked apps in
    /// non-standard ("91-style") sources, whose
    /// downloadURL is empty until unlocked, yet whose
    /// version / date / size the source still states
    /// at the app level.
    let versionString: String?
    let fallbackReleaseDate: Date?
    let fallbackSize: Int64?
    /// The source flags this app as locked (paid /
    /// unlock-gated); it stays listed, with an unlock
    /// action instead of install.
    let isLocked: Bool
    /// Precomputed lowercase search text (name, bundle
    /// ID, developer, subtitle) so filtering a 23k-app
    /// source does not lowercase four fields per app
    /// per keystroke.
    let searchHaystack: String
    /// Size/date display strings, formatted once at
    /// decode time (background) so rendering a row
    /// never allocates a formatter on the main thread.
    let displaySizeText: String?
    let displayDateText: String?
    /// Grid-card strings, formatted once at decode
    /// time (background) so a card render is pure
    /// layout: "version · size", the compact MM-dd
    /// date, and the one-line intro (subtitle, else
    /// developer, else the description's first line).
    let versionSizeText: String
    let shortDateText: String?
    let cardIntroText: String
    /// Display name and identity keys, resolved once
    /// at decode time. These used to be computed
    /// properties: the merge pass and the install
    /// evaluator re-ran fullwidth transforms, regex
    /// suffix stripping and ｜ scans per app per
    /// recompute (and the evaluator re-normalized
    /// every installed record per group), which made
    /// each progressive source landing pay a
    /// quadratic-feeling merge on top of rendering.
    let displayName: String
    let strongNameKey: String
    let strongDeveloperKey: String
    let iconKey: String
    /// Banner-row strings, formatted at decode time
    /// like the card strings: the banner body used
    /// to rebuild them per render.
    let bannerMetadataText: String
    let bannerSubtitleText: String

    var displayVersion: String? {
        latestVersion?.version ?? versionString
    }

    var displayReleaseDate: Date? {
        latestVersion?.releaseDate ?? fallbackReleaseDate
    }

    var displaySize: Int64? {
        latestVersion?.size ?? fallbackSize
    }

    /// Name shown in lists and detail titles.
    /// Aggregated sources append version info after a
    /// fullwidth "｜" (e.g. "抖音-多开｜🆕41.6.0",
    /// "Surge｜6.1.0"); when the suffix after the
    /// first "｜" starts with 🆕 or a digit, only the
    /// part before it is displayed. Anything else
    /// keeps the original name, and `name` itself is
    /// untouched for matching, search and sorting.
    static func makeDisplayName(_ name: String) -> String {
        guard let separator = name.firstIndex(of: "｜") else {
            return name
        }
        let suffix = name[name.index(after: separator)...]
            .drop(while: { $0 == " " || $0 == "\u{3000}" })
        guard let first = suffix.first,
              first == "🆕" || ("0"..."9").contains(first) else {
            return name
        }
        let trimmed = name[..<separator]
            .trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? name : trimmed
    }

    /// Icon identity from the icon URL's file name
    /// (host-agnostic: the same artwork is served
    /// from many CDNs under the same file name).
    static func makeIconKey(_ iconURL: URL?) -> String {
        guard let iconURL else { return "" }
        let file = iconURL.deletingPathExtension().lastPathComponent
        return mergeNormalized(file)
    }

    /// Banner "version · size · date • BID" line,
    /// resolved at decode time.
    static func makeBannerMetadataText(
        displayVersion: String?,
        buildVersion: String?,
        displaySizeText: String?,
        displayDateText: String?,
        bundleIdentifier: String,
        hasSynthesizedBundleIdentifier: Bool
    ) -> String {
        var parts: [String] = []
        if let version = displayVersion, !version.isEmpty {
            if let build = buildVersion, !build.isEmpty {
                parts.append("\(version) (\(build))")
            } else {
                parts.append(version)
            }
        }
        if let displaySizeText {
            parts.append(displaySizeText)
        }
        if let displayDateText {
            parts.append(displayDateText)
        }
        var text = parts.joined(separator: " · ")
        if !hasSynthesizedBundleIdentifier {
            text = text.isEmpty ? bundleIdentifier : "\(text) • \(bundleIdentifier)"
        }
        return text
    }

    /// Whether the bundle ID was synthesized for a
    /// source entry that carried none: such IDs are
    /// internal plumbing and never shown to the user.
    var hasSynthesizedBundleIdentifier: Bool {
        bundleIdentifier.hasPrefix("lc.compat.")
    }

    var mergeIdentityKey: String {
        if !hasSynthesizedBundleIdentifier {
            return "bid|\(bundleIdentifier.lowercased())"
        }
        if !strongDeveloperKey.isEmpty {
            return "syn|\(strongNameKey)|dev|\(strongDeveloperKey)"
        }
        if !iconKey.isEmpty {
            return "syn|\(strongNameKey)|icon|\(iconKey)"
        }
        return "syn|\(strongNameKey)|unique|\(id.uuidString)"
    }

    private static func mergeNormalized(_ value: String) -> String {
        value.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// Name normalization for identity matching:
    /// fullwidth folds to halfwidth, version
    /// suffixes and common repack suffixes
    /// （汉化版/破解版/全功能/…) are stripped, then
    /// only letters and digits remain. "DJ串烧集
    /// 2.7.0", "DJ串烧集-汉化版" and "DJ串烧集"
    /// all land on the same key.
    static func strongNormalized(_ value: String) -> String {
        var text = value.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? value
        text = text.lowercased()
        let suffixes = [
            "汉化版", "破解版", "全功能", "解锁版", "专业版", "高级版",
            "去广告", "多开版", "多开", "免费版", "内购版", "直装版",
            "签到版", "最新版", "官方版", "中文版", "英文版", "纯净版",
            "精简版", "魔改版", "增强版", "会员版", "永久版", "稳定版",
            "测试版", "体验版", "ios版", "iphone版", "ipad版", "ios",
        ]
        var stripped = true
        while stripped {
            stripped = false
            let trimmed = text.trimmingCharacters(in: CharacterSet(charactersIn: " -_·.|()[]【】"))
            if trimmed != text {
                text = trimmed
                stripped = true
            }
            // Trailing version token: 2.7.0 / v1.2 / 41.6.0
            if let range = text.range(of: "[\\s\\-_]*v?\\d+(\\.\\d+)+$", options: .regularExpression) {
                text = String(text[..<range.lowerBound])
                stripped = true
            }
            for suffix in suffixes where text.hasSuffix(suffix) && text.count > suffix.count {
                text = String(text.dropLast(suffix.count))
                stripped = true
                break
            }
        }
        return mergeNormalized(text)
    }

    /// Installable entries carry a real download URL.
    /// Locked entries (empty downloadURL) route to the
    /// source's unlock page instead.
    var isInstallable: Bool {
        latestVersion != nil
    }

    static func == (lhs: AltStoreSourceApp, rhs: AltStoreSourceApp) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

struct AltStoreSource: Identifiable, Hashable {
    let id: UUID
    /// One combine pass over the app ids, computed at
    /// decode time, so equality stays cheap with tens
    /// of thousands of apps.
    let contentHash: Int
    let name: String
    let identifier: String?
    let subtitle: String?
    let description: String?
    let iconURL: URL?
    let headerURL: URL?
    let tintColor: Color?
    let website: URL?
    /// Unlock page for paywalled ("91-style") sources;
    /// locked apps route here.
    let unlockURL: URL?
    let apps: [AltStoreSourceApp]
    /// First app icon, resolved at decode time so the
    /// section header never scans the app list on the
    /// main thread.
    let firstAppIconURL: URL?

    static func == (lhs: AltStoreSource, rhs: AltStoreSource) -> Bool {
        lhs.id == rhs.id && lhs.contentHash == rhs.contentHash
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(contentHash)
    }
}

/// Persisted form of a decoded source: the same
/// fields the loader builds, with tint colors as
/// hex strings, so a source reopens from a binary
/// plist read instead of a full JSON decode (the
/// aggregate source's decode alone cost seconds
/// on every cold open). Written after each
/// successful decode, trusted only while its
/// payload hash matches the cache meta.
private struct LCSourceModelSnapshot: Codable {
    struct Version: Codable {
        var id: UUID
        var version: String
        var buildVersion: String?
        var releaseDate: Date?
        var localizedDescription: String?
        var downloadURL: URL
        var size: Int64?
    }

    struct App: Codable {
        var id: UUID
        var name: String
        var bundleIdentifier: String
        var developerName: String?
        var subtitle: String?
        var description: String?
        var iconURL: URL?
        var tintHex: String?
        var website: URL?
        var size: Int64?
        var screenshots: [URL]
        var versions: [Version]
        var latestVersionID: UUID?
        var isBeta: Bool
        var versionString: String?
        var fallbackReleaseDate: Date?
        var fallbackSize: Int64?
        var isLocked: Bool
        var searchHaystack: String
        var displaySizeText: String?
        var displayDateText: String?
        var versionSizeText: String
        var shortDateText: String?
        var cardIntroText: String
        // Optional so snapshots written before these
        // precomputed fields existed still decode;
        // makeSource recomputes them when absent.
        var displayName: String?
        var strongNameKey: String?
        var strongDeveloperKey: String?
        var iconKey: String?
        var bannerMetadataText: String?
        var bannerSubtitleText: String?
    }

    var id: UUID
    var contentHash: Int
    var name: String
    var identifier: String?
    var subtitle: String?
    var description: String?
    var iconURL: URL?
    var headerURL: URL?
    var tintHex: String?
    var website: URL?
    var unlockURL: URL?
    var apps: [App]
    var firstAppIconURL: URL?

    init(source: AltStoreSource) {
        id = source.id
        contentHash = source.contentHash
        name = source.name
        identifier = source.identifier
        subtitle = source.subtitle
        description = source.description
        iconURL = source.iconURL
        headerURL = source.headerURL
        tintHex = Self.hexString(source.tintColor)
        website = source.website
        unlockURL = source.unlockURL
        firstAppIconURL = source.firstAppIconURL
        apps = source.apps.map { app in
            App(
                id: app.id,
                name: app.name,
                bundleIdentifier: app.bundleIdentifier,
                developerName: app.developerName,
                subtitle: app.subtitle,
                description: app.description,
                iconURL: app.iconURL,
                tintHex: Self.hexString(app.tintColor),
                website: app.website,
                size: app.size,
                screenshots: app.screenshots,
                versions: app.versions.map {
                    Version(
                        id: $0.id,
                        version: $0.version,
                        buildVersion: $0.buildVersion,
                        releaseDate: $0.releaseDate,
                        localizedDescription: $0.localizedDescription,
                        downloadURL: $0.downloadURL,
                        size: $0.size
                    )
                },
                latestVersionID: app.latestVersion?.id,
                isBeta: app.isBeta,
                versionString: app.versionString,
                fallbackReleaseDate: app.fallbackReleaseDate,
                fallbackSize: app.fallbackSize,
                isLocked: app.isLocked,
                searchHaystack: app.searchHaystack,
                displaySizeText: app.displaySizeText,
                displayDateText: app.displayDateText,
                versionSizeText: app.versionSizeText,
                shortDateText: app.shortDateText,
                cardIntroText: app.cardIntroText,
                displayName: app.displayName,
                strongNameKey: app.strongNameKey,
                strongDeveloperKey: app.strongDeveloperKey,
                iconKey: app.iconKey,
                bannerMetadataText: app.bannerMetadataText,
                bannerSubtitleText: app.bannerSubtitleText
            )
        }
    }

    func makeSource() -> AltStoreSource {
        AltStoreSource(
            id: id,
            contentHash: contentHash,
            name: name,
            identifier: identifier,
            subtitle: subtitle,
            description: description,
            iconURL: iconURL,
            headerURL: headerURL,
            tintColor: tintHex.flatMap { Color(hexString: $0) },
            website: website,
            unlockURL: unlockURL,
            apps: apps.map { app in
                let versions = app.versions.map {
                    AltStoreSourceAppVersion(
                        id: $0.id,
                        version: $0.version,
                        buildVersion: $0.buildVersion,
                        releaseDate: $0.releaseDate,
                        localizedDescription: $0.localizedDescription,
                        downloadURL: $0.downloadURL,
                        size: $0.size
                    )
                }
                return AltStoreSourceApp(
                    id: app.id,
                    name: app.name,
                    bundleIdentifier: app.bundleIdentifier,
                    developerName: app.developerName,
                    subtitle: app.subtitle,
                    description: app.description,
                    iconURL: app.iconURL,
                    tintColor: app.tintHex.flatMap { Color(hexString: $0) },
                    website: app.website,
                    size: app.size,
                    screenshots: app.screenshots,
                    versions: versions,
                    latestVersion: versions.first { $0.id == app.latestVersionID },
                    isBeta: app.isBeta,
                    versionString: app.versionString,
                    fallbackReleaseDate: app.fallbackReleaseDate,
                    fallbackSize: app.fallbackSize,
                    isLocked: app.isLocked,
                    searchHaystack: app.searchHaystack,
                    displaySizeText: app.displaySizeText,
                    displayDateText: app.displayDateText,
                    versionSizeText: app.versionSizeText,
                    shortDateText: app.shortDateText,
                    cardIntroText: app.cardIntroText,
                    displayName: app.displayName ?? AltStoreSourceApp.makeDisplayName(app.name),
                    strongNameKey: app.strongNameKey ?? AltStoreSourceApp.strongNormalized(app.displayName ?? AltStoreSourceApp.makeDisplayName(app.name)),
                    strongDeveloperKey: app.strongDeveloperKey ?? AltStoreSourceApp.strongNormalized(app.developerName ?? ""),
                    iconKey: app.iconKey ?? AltStoreSourceApp.makeIconKey(app.iconURL),
                    bannerMetadataText: app.bannerMetadataText ?? AltStoreSourceApp.makeBannerMetadataText(
                        displayVersion: versions.first { $0.id == app.latestVersionID }?.version ?? app.versionString,
                        buildVersion: versions.first { $0.id == app.latestVersionID }?.buildVersion,
                        displaySizeText: app.displaySizeText,
                        displayDateText: app.displayDateText,
                        bundleIdentifier: app.bundleIdentifier,
                        hasSynthesizedBundleIdentifier: app.bundleIdentifier.hasPrefix("lc.compat.")
                    ),
                    bannerSubtitleText: app.bannerSubtitleText ?? {
                        if let subtitle = app.subtitle, !subtitle.isEmpty {
                            return subtitle
                        }
                        if let developer = app.developerName, !developer.isEmpty {
                            return developer
                        }
                        return ""
                    }()
                )
            },
            firstAppIconURL: firstAppIconURL
        )
    }

    private static func hexString(_ color: Color?) -> String? {
        guard let color else { return nil }
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        let uiColor = UIColor(color)
        if uiColor.getRed(&red, green: &green, blue: &blue, alpha: &alpha) {
            return String(
                format: "%02X%02X%02X%02X",
                Int((red * 255).rounded()),
                Int((green * 255).rounded()),
                Int((blue * 255).rounded()),
                Int((alpha * 255).rounded())
            )
        }
        var white: CGFloat = 0
        if uiColor.getWhite(&white, alpha: &alpha) {
            let value = Int((white * 255).rounded())
            return String(format: "%02X%02X%02X%02X", value, value, value, Int((alpha * 255).rounded()))
        }
        return nil
    }
}

/// One listing of an app in one source. When the same
/// app is listed by several sources (or twice by one),
/// the flat categories merge the listings into a
/// single entry whose variants these are; the detail
/// page lists them so each source's version can be
/// installed on its own. The display name is resolved
/// (aliases applied) when the variant is built, off
/// the main thread.
struct LCSourceAppVariant: Identifiable {
    let app: AltStoreSourceApp
    let source: AltStoreSource
    let sourceURL: URL?
    let sourceDisplayName: String
    /// Newest release date across the listing's
    /// versions, computed once at build time.
    let latestReleaseDate: Date?

    var id: UUID { app.id }

    init(app: AltStoreSourceApp, source: AltStoreSource, sourceURL: URL?, sourceDisplayName: String) {
        self.app = app
        self.source = source
        self.sourceURL = sourceURL
        self.sourceDisplayName = sourceDisplayName
        let versionDates = app.versions.compactMap { $0.releaseDate }
        self.latestReleaseDate = [app.displayReleaseDate, versionDates.max()]
            .compactMap { $0 }
            .max()
    }
}

/// Version ordering for merged source entries: dotted
/// numeric core first ("1.10" > "1.9", "1.2" == "1.2.0"),
/// then prerelease rank (alpha < beta < rc < release),
/// then build number. Build numbers come from the
/// version record's buildVersion field, a parenthetical
/// suffix ("1.7.3 (464)"), "+464" build metadata, or a
/// purely numeric suffix ("1.7.3-464"). A build number
/// only breaks a tie when both sides carry one: the
/// installed copy reports only its short version, so
/// treating its missing build as zero would show
/// "update" forever after installing that very build.
/// Parsing mirrors `LCVersionCompare` (tag prefixes,
/// prerelease markers, commit-hash rejection) and adds
/// the build tie-break it deliberately omits, so
/// installed-version comparisons agree with it while
/// variant-vs-variant ordering can tell two builds of
/// one version apart. `parse` returns nil when the
/// version has no numeric core (commit hash,
/// "Unknown"); callers order uncomparable versions by
/// date instead.
enum LCSourceVersionOrder {
    struct Parsed {
        let core: [Int]
        let prereleaseRank: Int?
        let prereleaseNumber: Int
        let build: [Int]?
    }

    static func parse(version: String, buildVersion: String?) -> Parsed? {
        var text = version.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !text.isEmpty else {
            return nil
        }
        // A bare commit hash has no ordering; without
        // this guard extracting the core would invent
        // one from its digits.
        if text.count >= 7, text.count <= 64,
           text.allSatisfy({ $0.isHexDigit }),
           text.contains(where: { $0.isLetter }) {
            return nil
        }
        var embeddedBuild: [Int]?
        while let open = text.firstIndex(of: "("),
              let close = text[open...].firstIndex(of: ")") {
            if embeddedBuild == nil {
                embeddedBuild = parseBuild(String(text[text.index(after: open)..<close]))
            }
            text.removeSubrange(open...close)
        }
        if let plusIndex = text.firstIndex(of: "+") {
            if embeddedBuild == nil {
                embeddedBuild = parseBuild(String(text[text.index(after: plusIndex)...]))
            }
            text = String(text[..<plusIndex])
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // The numeric core may sit behind a tag prefix
        // ("v3.0.10", "release-3.0.10"); start parsing
        // at its first digit. A lone number glued to a
        // word ("app3") is not a version, so a prefixed
        // core must be dotted.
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
                // "1.2beta" / "1.2-rc1": numeric part
                // joins the core, the rest is suffix.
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
        // A purely numeric (possibly dotted) suffix is
        // a build/revision number ("3.0.10-464").
        if embeddedBuild == nil, !suffix.isEmpty,
           suffix.allSatisfy({ $0.isNumber || $0 == "." }) {
            embeddedBuild = parseBuild(suffix)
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
        return Parsed(
            core: core,
            prereleaseRank: rank,
            prereleaseNumber: Int(suffixDigits) ?? 0,
            build: parseBuild(buildVersion) ?? embeddedBuild
        )
    }

    static func compare(_ lhs: Parsed, _ rhs: Parsed) -> ComparisonResult {
        let coreCount = max(lhs.core.count, rhs.core.count)
        for index in 0..<coreCount {
            let left = index < lhs.core.count ? lhs.core[index] : 0
            let right = index < rhs.core.count ? rhs.core[index] : 0
            if left != right {
                return left < right ? .orderedAscending : .orderedDescending
            }
        }
        switch (lhs.prereleaseRank, rhs.prereleaseRank) {
        case (nil, nil):
            break
        case (_?, nil):
            return .orderedAscending
        case (nil, _?):
            return .orderedDescending
        case let (leftRank?, rightRank?):
            if leftRank != rightRank {
                return leftRank < rightRank ? .orderedAscending : .orderedDescending
            }
            if lhs.prereleaseNumber != rhs.prereleaseNumber {
                return lhs.prereleaseNumber < rhs.prereleaseNumber ? .orderedAscending : .orderedDescending
            }
        }
        // Build numbers decide only when both sides
        // carry one (see the type comment).
        if let leftBuild = lhs.build, let rightBuild = rhs.build {
            let buildCount = max(leftBuild.count, rightBuild.count)
            for index in 0..<buildCount {
                let left = index < leftBuild.count ? leftBuild[index] : 0
                let right = index < rightBuild.count ? rightBuild[index] : 0
                if left != right {
                    return left < right ? .orderedAscending : .orderedDescending
                }
            }
        }
        return .orderedSame
    }

    /// Dotted numeric build ("464", "2024.01.5") as
    /// components; nil when the text carries no
    /// leading number ("unknown", "a464").
    private static func parseBuild(_ raw: String?) -> [Int]? {
        guard let raw else {
            return nil
        }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let first = text.first, first.isNumber else {
            return nil
        }
        var components: [Int] = []
        for part in text.split(separator: ".", omittingEmptySubsequences: false) {
            let digits = part.prefix(while: { $0.isNumber })
            guard !digits.isEmpty, let number = Int(digits) else {
                break
            }
            components.append(number)
            if digits.count != part.count {
                break
            }
        }
        return components.isEmpty ? nil : components
    }
}

extension LCSourceAppVariant {
    /// The version this listing contributes to merged
    /// ordering: its latest version record, or the
    /// app-level version string for locked listings.
    var effectiveVersion: String? {
        app.displayVersion
    }

    var effectiveBuildVersion: String? {
        app.latestVersion?.buildVersion
    }

    var parsedEffectiveVersion: LCSourceVersionOrder.Parsed? {
        guard let effectiveVersion else {
            return nil
        }
        return LCSourceVersionOrder.parse(version: effectiveVersion, buildVersion: effectiveBuildVersion)
    }

    /// Merged-entry order: installable listings first,
    /// then highest version (`LCSourceVersionOrder`;
    /// uncomparable versions rank below comparable
    /// ones), then latest release date, then size,
    /// source name, source URL and identity, so the
    /// representative never depends on dictionary
    /// iteration order. The first variant in this
    /// order is the entry's representative listing and
    /// its install target: choosing by date alone let
    /// a newer-dated listing carrying an older version
    /// become the target, so 更新 installed a
    /// downgrade and the entry stayed updatable
    /// forever.
    static func precedesInMergedOrder(_ lhs: LCSourceAppVariant, _ rhs: LCSourceAppVariant) -> Bool {
        if lhs.app.isInstallable != rhs.app.isInstallable {
            return lhs.app.isInstallable
        }
        switch (lhs.parsedEffectiveVersion, rhs.parsedEffectiveVersion) {
        case let (left?, right?):
            let result = LCSourceVersionOrder.compare(left, right)
            if result != .orderedSame {
                return result == .orderedDescending
            }
        case (_?, nil):
            return true
        case (nil, _?):
            return false
        case (nil, nil):
            break
        }
        switch (lhs.latestReleaseDate, rhs.latestReleaseDate) {
        case let (left?, right?):
            if left != right { return left > right }
        case (_?, nil):
            return true
        case (nil, _?):
            return false
        case (nil, nil):
            break
        }
        let lhsSize = lhs.app.displaySize ?? 0
        let rhsSize = rhs.app.displaySize ?? 0
        if lhsSize != rhsSize {
            return lhsSize > rhsSize
        }
        if lhs.sourceDisplayName != rhs.sourceDisplayName {
            return lhs.sourceDisplayName < rhs.sourceDisplayName
        }
        let lhsURL = lhs.sourceURL?.absoluteString ?? ""
        let rhsURL = rhs.sourceURL?.absoluteString ?? ""
        if lhsURL != rhsURL {
            return lhsURL < rhsURL
        }
        return lhs.app.id.uuidString < rhs.app.id.uuidString
    }

    static func mergedOrder(_ variants: [LCSourceAppVariant]) -> [LCSourceAppVariant] {
        variants.sorted(by: precedesInMergedOrder)
    }

    /// The variant a merged entry's install/update
    /// action installs: the highest-version
    /// installable listing, latest date breaking
    /// ties. A locked-only entry returns its
    /// representative, whose install action routes to
    /// the source's unlock page. Nil only for an
    /// empty variant list.
    static func installTarget(in variants: [LCSourceAppVariant]) -> LCSourceAppVariant? {
        mergedOrder(variants).first
    }

    /// The download chain behind one install tap:
    /// the primary link first, then same-version
    /// listings from other sources, then other
    /// sources' latest versions, then every
    /// remaining version — deduplicated by URL,
    /// capped so a failure cycle stays short.
    /// Built at entry/detail build time; a tap only
    /// reads the result.
    static func downloadChain(
        primary: LCSourceAppVariant,
        primaryVersion: AltStoreSourceAppVersion,
        variants: [LCSourceAppVariant]
    ) -> [PendingInstall.DownloadLink] {
        var chain: [PendingInstall.DownloadLink] = []
        var seen = Set<URL>()
        func append(_ url: URL, _ sourceName: String, _ versionText: String) {
            guard chain.count < 6, !seen.contains(url) else { return }
            seen.insert(url)
            chain.append(PendingInstall.DownloadLink(url: url, sourceName: sourceName, versionText: versionText))
        }
        append(primaryVersion.downloadURL, primary.sourceDisplayName, primaryVersion.version)
        let others = mergedOrder(variants).filter { $0.app.id != primary.app.id }
        for variant in others {
            if let version = variant.app.latestVersion, version.version == primaryVersion.version {
                append(version.downloadURL, variant.sourceDisplayName, version.version)
            }
        }
        for variant in others {
            if let version = variant.app.latestVersion {
                append(version.downloadURL, variant.sourceDisplayName, version.version)
            }
        }
        for variant in mergedOrder(variants) {
            for version in variant.app.versions {
                append(version.downloadURL, variant.sourceDisplayName, version.version)
            }
        }
        return chain
    }
}

/// One installed app, reduced to the fields merged
/// install-state matching needs, with the normalized
/// forms computed once.
struct LCInstalledAppRecord {
    let bundleIdentifier: String
    let displayName: String
    let version: String
    let bidLowercased: String
    let bidLastComponentNormalized: String
    let displayNameNormalized: String
    /// Strong-normalized display name, computed once
    /// per record: the evaluator's name step used to
    /// re-run the transform+regex normalization for
    /// every record against every merged group
    /// (thousands of groups × dozens of records per
    /// recompute).
    let strongDisplayNameKey: String

    init(bundleIdentifier: String, displayName: String, version: String) {
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.version = version
        self.bidLowercased = bundleIdentifier.lowercased()
        self.bidLastComponentNormalized = Self.normalized(
            bundleIdentifier.components(separatedBy: ".").last ?? ""
        )
        self.displayNameNormalized = Self.normalized(displayName)
        self.strongDisplayNameKey = AltStoreSourceApp.strongNormalized(displayName)
    }

    static func normalized(_ value: String) -> String {
        value.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}

enum LCMergedInstallVerdict {
    case install
    /// Index into the installed array: the guest
    /// this update belongs to (one 更新 entry per
    /// guest, deduped on this).
    case update(Int)
    /// Index into the installed array passed to the
    /// evaluator: the copy to launch.
    case open(Int)
}

/// Install state for a merged entry, shared by the
/// flat list's background 可更新 computation and the
/// row/detail buttons so they can never disagree.
/// Matching mirrors `SharedModel`'s two steps —
/// bundle identifier (plus its vendor-prefix
/// fallback), then name — widened to every variant's
/// identifiers, but the version comparison runs
/// once, against the install target's version with
/// `LCSourceVersionOrder`: an update is shown exactly
/// when installing the target would move the
/// installed copy forward. The previous any-variant
/// judgement could show 更新 for a listing the
/// button did not install, looping forever.
enum LCMergedInstallEvaluator {
    static func verdict(variants: [LCSourceAppVariant], installed: [LCInstalledAppRecord]) -> LCMergedInstallVerdict {
        guard let target = LCSourceAppVariant.installTarget(in: variants) else {
            return .install
        }
        let targetVersion = target.app.latestVersion
        let targetVersionText = targetVersion?.version
        let targetParsed = targetVersion.flatMap {
            LCSourceVersionOrder.parse(version: $0.version, buildVersion: $0.buildVersion)
        }

        // Step 1: bundle-identifier matches across
        // every variant, exact matches first (the copy
        // the target's download actually is), then the
        // vendor-prefix fallback.
        var exactMatches: [Int] = []
        var fallbackMatches: [Int] = []
        for variant in variants {
            let bid = variant.app.bundleIdentifier.lowercased()
            let lastComponent = LCInstalledAppRecord.normalized(
                variant.app.bundleIdentifier.components(separatedBy: ".").last ?? ""
            )
            let name = LCInstalledAppRecord.normalized(variant.app.name)
            for (index, record) in installed.enumerated() {
                if record.bidLowercased == bid {
                    if !exactMatches.contains(index) {
                        exactMatches.append(index)
                    }
                } else if lastComponent.count >= 4,
                          record.bidLastComponentNormalized == lastComponent,
                          prefixMatches(record.displayNameNormalized, name) {
                    if !fallbackMatches.contains(index) {
                        fallbackMatches.append(index)
                    }
                }
            }
        }
        exactMatches.sort()
        fallbackMatches.sort()
        fallbackMatches.removeAll { exactMatches.contains($0) }

        if !exactMatches.isEmpty || !fallbackMatches.isEmpty {
            guard let targetVersionText, !targetVersionText.isEmpty else {
                return exactMatches.isEmpty
                    ? nameVerdict(variants: variants, installed: installed, targetVersionText: targetVersionText, targetParsed: targetParsed)
                    : .update(exactMatches[0])
            }
            // Unorderable target version (commit hash):
            // installed means open, never update.
            guard let targetParsed else {
                return .open(exactMatches.first ?? fallbackMatches[0])
            }
            for index in exactMatches + fallbackMatches {
                if isAtOrPast(installed[index], targetParsed) {
                    return .open(index)
                }
            }
            if !exactMatches.isEmpty {
                return .update(exactMatches[0])
            }
            // Fallback-only matches older than the
            // target never produce "update" on their
            // own; the name step decides, mirroring
            // SharedModel.
            return nameVerdict(variants: variants, installed: installed, targetVersionText: targetVersionText, targetParsed: targetParsed)
        }
        return nameVerdict(variants: variants, installed: installed, targetVersionText: targetVersionText, targetParsed: targetParsed)
    }

    /// Step 2: name matching across every variant's
    /// name, mirroring `SharedModel.nameMatchedInstallState`.
    private static func nameVerdict(
        variants: [LCSourceAppVariant],
        installed: [LCInstalledAppRecord],
        targetVersionText: String?,
        targetParsed: LCSourceVersionOrder.Parsed?
    ) -> LCMergedInstallVerdict {
        // Strong normalization on both sides so
        // repack listings ("DJ串烧集-汉化版",
        // "DJ串烧集 2.7.0") attach to the same
        // installed guest as the plain listing.
        let targetNames = variants
            .map { $0.app.strongNameKey }
            .filter { !$0.isEmpty }
        guard !targetNames.isEmpty else {
            return .install
        }
        var matches: [Int] = []
        for (index, record) in installed.enumerated() {
            let candidates = [
                record.strongDisplayNameKey,
                record.bidLastComponentNormalized,
            ]
            let matched = candidates.contains { candidate in
                !candidate.isEmpty && targetNames.contains { target in
                    candidate == target || prefixMatches(candidate, target)
                }
            }
            if matched {
                matches.append(index)
            }
        }
        guard !matches.isEmpty else {
            return .install
        }
        guard let targetVersionText, !targetVersionText.isEmpty else {
            return .update(matches[0])
        }
        guard let targetParsed else {
            return .open(matches[0])
        }
        for index in matches {
            if isAtOrPast(installed[index], targetParsed) {
                return .open(index)
            }
        }
        return .update(matches[0])
    }

    private static func isAtOrPast(_ record: LCInstalledAppRecord, _ target: LCSourceVersionOrder.Parsed) -> Bool {
        guard let installedParsed = LCSourceVersionOrder.parse(version: record.version, buildVersion: nil) else {
            return false
        }
        let result = LCSourceVersionOrder.compare(installedParsed, target)
        return result == .orderedSame || result == .orderedDescending
    }

    private static func prefixMatches(_ lhs: String, _ rhs: String) -> Bool {
        let shorter = min(lhs.count, rhs.count)
        guard shorter >= 4 else {
            return false
        }
        return lhs.hasPrefix(rhs) || rhs.hasPrefix(lhs)
    }
}

private struct AltStoreSourceResponse: Decodable {
    let name: String?
    let identifier: String?
    let subtitle: String?
    let description: String?
    let iconURL: String?
    /// Non-standard ("91-style") sources name their
    /// source icon `sourceicon` instead of `iconURL`,
    /// carry their announcement in `message`, and
    /// gate downloads behind `unlockURL`.
    let sourceicon: String?
    let message: String?
    let unlockURL: String?
    let headerURL: String?
    let tintColor: String?
    let website: String?
    let apps: [AltStoreSourceAppResponse]?
    /// Apps skipped by lossy decoding (diagnostics).
    let skippedAppCount: Int

    enum CodingKeys: String, CodingKey {
        case name
        case identifier
        case subtitle
        case description
        case iconURL
        case sourceicon
        case message
        case unlockURL
        case headerURL
        case tintColor
        case website
        case apps
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try? container.decodeIfPresent(FlexibleString.self, forKey: .name)?.value
        identifier = try? container.decodeIfPresent(FlexibleString.self, forKey: .identifier)?.value
        subtitle = try? container.decodeIfPresent(FlexibleString.self, forKey: .subtitle)?.value
        description = try? container.decodeIfPresent(FlexibleString.self, forKey: .description)?.value
        iconURL = try? container.decodeIfPresent(FlexibleString.self, forKey: .iconURL)?.value
        sourceicon = try? container.decodeIfPresent(FlexibleString.self, forKey: .sourceicon)?.value
        message = try? container.decodeIfPresent(FlexibleString.self, forKey: .message)?.value
        unlockURL = try? container.decodeIfPresent(FlexibleString.self, forKey: .unlockURL)?.value
        headerURL = try? container.decodeIfPresent(FlexibleString.self, forKey: .headerURL)?.value
        tintColor = try? container.decodeIfPresent(FlexibleString.self, forKey: .tintColor)?.value
        website = try? container.decodeIfPresent(FlexibleString.self, forKey: .website)?.value
        // Lossy per-app decoding: one malformed app entry
        // must not fail the whole source (the big
        // non-standard sources carry tens of thousands of
        // entries, aggregated hourly from upstreams, and
        // a single odd field type used to take the
        // entire list down with it).
        if var appsContainer = try? container.nestedUnkeyedContainer(forKey: .apps) {
            var decoded: [AltStoreSourceAppResponse] = []
            decoded.reserveCapacity(appsContainer.count ?? 0)
            var skipped = 0
            while !appsContainer.isAtEnd {
                if let app = try? appsContainer.decode(AltStoreSourceAppResponse.self) {
                    decoded.append(app)
                } else {
                    skipped += 1
                    _ = try? appsContainer.decode(DiscardedSourceElement.self)
                }
            }
            apps = decoded
            skippedAppCount = skipped
        } else {
            apps = nil
            skippedAppCount = 0
        }
    }
}

/// A no-op Decodable used to step over one malformed
/// element of an unkeyed container: decoding it always
/// succeeds and advances the container past the element
/// that just failed.
private struct DiscardedSourceElement: Decodable {
    init(from decoder: Decoder) throws {}
}

/// A flag that arrives as a JSON bool in some sources,
/// as 0/1 in others, and as a string in a few more
/// (the "91-style" sources' `lock` field): decode any
/// of them, and never fail the app over it.
private struct FlexibleFlag: Decodable {
    let value: Bool

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let bool = try? container.decode(Bool.self) {
            value = bool
        } else if let number = try? container.decode(Int64.self) {
            value = number != 0
        } else if let string = try? container.decode(String.self) {
            value = ["1", "true", "yes"].contains(string.lowercased())
        } else {
            value = false
        }
    }
}

/// A byte count that arrives as a JSON number in most
/// sources but as a string (sometimes a float string
/// like "235457740.8") in a few: decode either, and
/// never let one odd size value fail the whole source.
private struct FlexibleInt64: Decodable {
    let value: Int64?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let number = try? container.decode(Int64.self) {
            value = number
        } else if let double = try? container.decode(Double.self) {
            value = Int64(double.rounded())
        } else if let string = try? container.decode(String.self) {
            value = Int64(string) ?? Double(string).map { Int64($0.rounded()) }
        } else {
            value = nil
        }
    }
}

/// A string field that some sources emit as a bare
/// number (versions, identifiers): decode either and
/// keep the textual form.
private struct FlexibleString: Decodable {
    let value: String?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let string = try? container.decode(String.self) {
            value = string
        } else if let int = try? container.decode(Int64.self) {
            value = String(int)
        } else if let double = try? container.decode(Double.self) {
            value = String(double)
        } else {
            value = nil
        }
    }
}

private struct AltStoreSourceAppResponse: Decodable {
    let beta: Bool?
    let name: String?
    let bundleIdentifier: String?
    let developerName: String?
    let subtitle: String?
    let version: String?
    let versionDate: String?
    let versionDescription: String?
    let downloadURL: String?
    let localizedDescription: String?
    let iconURL: String?
    let tintColor: String?
    let website: String?
    let size: FlexibleInt64?
    let screenshotURLs: FlexibleScreenshotURLs?
    let screenshots: FlexibleScreenshotURLs?
    let versions: [AltStoreSourceAppVersionResponse]?
    /// Non-standard sources flag paid/locked apps whose
    /// downloadURL is empty until unlocked.
    let lock: FlexibleFlag?


    enum CodingKeys: String, CodingKey {
        case beta
        case name
        case bundleIdentifier
        case developerName
        case subtitle
        case version
        case versionDate
        case versionDescription
        case downloadURL
        case localizedDescription
        case iconURL
        case tintColor
        case website
        case size
        case screenshotURLs
        case screenshots
        case versions
        case lock
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        beta = (try? container.decodeIfPresent(FlexibleFlag.self, forKey: .beta))??.value
        name = (try? container.decodeIfPresent(FlexibleString.self, forKey: .name))??.value
        bundleIdentifier = (try? container.decodeIfPresent(FlexibleString.self, forKey: .bundleIdentifier))??.value
        developerName = (try? container.decodeIfPresent(FlexibleString.self, forKey: .developerName))??.value
        subtitle = (try? container.decodeIfPresent(FlexibleString.self, forKey: .subtitle))??.value
        version = (try? container.decodeIfPresent(FlexibleString.self, forKey: .version))??.value
        versionDate = (try? container.decodeIfPresent(FlexibleString.self, forKey: .versionDate))??.value
        versionDescription = (try? container.decodeIfPresent(FlexibleString.self, forKey: .versionDescription))??.value
        downloadURL = (try? container.decodeIfPresent(FlexibleString.self, forKey: .downloadURL))??.value
        localizedDescription = (try? container.decodeIfPresent(FlexibleString.self, forKey: .localizedDescription))??.value
        iconURL = (try? container.decodeIfPresent(FlexibleString.self, forKey: .iconURL))??.value
        tintColor = (try? container.decodeIfPresent(FlexibleString.self, forKey: .tintColor))??.value
        website = (try? container.decodeIfPresent(FlexibleString.self, forKey: .website))??.value
        size = try? container.decodeIfPresent(FlexibleInt64.self, forKey: .size)
        screenshotURLs = try? container.decodeIfPresent(FlexibleScreenshotURLs.self, forKey: .screenshotURLs)
        screenshots = try? container.decodeIfPresent(FlexibleScreenshotURLs.self, forKey: .screenshots)
        lock = try? container.decodeIfPresent(FlexibleFlag.self, forKey: .lock)
        // Lossy per-version decoding, same reasoning as
        // the per-app isolation above.
        if var versionsContainer = try? container.nestedUnkeyedContainer(forKey: .versions) {
            var decoded: [AltStoreSourceAppVersionResponse] = []
            while !versionsContainer.isAtEnd {
                if let version = try? versionsContainer.decode(AltStoreSourceAppVersionResponse.self) {
                    decoded.append(version)
                } else {
                    _ = try? versionsContainer.decode(DiscardedSourceElement.self)
                }
            }
            versions = decoded
        } else {
            versions = nil
        }
    }
}

/// `screenshotURLs` shows up in several shapes across sources: an array
/// of URL strings, an array of objects carrying the URL under
/// `imageURL`/`url`, or an object grouping those arrays by device
/// (`iphone`/`ipad`). Anything unrecognized decodes as empty instead of
/// failing the whole source.
private struct FlexibleScreenshotURLs: Decodable {
    let values: [String]

    private struct Entry: Decodable {
        let value: String?

        private enum CodingKeys: String, CodingKey {
            case imageURL
            case url
        }

        init(from decoder: Decoder) throws {
            if let single = try? decoder.singleValueContainer(),
               let string = try? single.decode(String.self) {
                value = string
                return
            }
            let container = try decoder.container(keyedBy: CodingKeys.self)
            value = try container.decodeIfPresent(String.self, forKey: .imageURL)
                ?? container.decodeIfPresent(String.self, forKey: .url)
        }
    }

    init(from decoder: Decoder) throws {
        if let entries = try? [Entry](from: decoder) {
            values = entries.compactMap { $0.value }
            return
        }
        if let grouped = try? [String: [Entry]](from: decoder) {
            var collected: [String] = []
            for key in ["iphone", "ipad"] {
                if let entries = grouped.first(where: { $0.key.lowercased() == key })?.value {
                    collected.append(contentsOf: entries.compactMap { $0.value })
                }
            }
            values = collected
            return
        }
        values = []
    }
}

private struct AltStoreSourceAppVersionResponse: Decodable {
    let version: String?
    let buildVersion: String?
    let date: String?
    let localizedDescription: String?
    let downloadURL: String?
    let size: FlexibleInt64?

    enum CodingKeys: String, CodingKey {
        case version
        case buildVersion
        case buildNumber
        case date
        case localizedDescription
        case downloadURL
        case size
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? container.decodeIfPresent(FlexibleString.self, forKey: .version))??.value
        // AltStore's standard key is `buildVersion`; some
        // sources use `buildNumber`. Accept both.
        buildVersion = (try? container.decodeIfPresent(FlexibleString.self, forKey: .buildVersion))??.value
            ?? (try? container.decodeIfPresent(FlexibleString.self, forKey: .buildNumber))??.value
        date = (try? container.decodeIfPresent(FlexibleString.self, forKey: .date))??.value
        localizedDescription = (try? container.decodeIfPresent(FlexibleString.self, forKey: .localizedDescription))??.value
        downloadURL = (try? container.decodeIfPresent(FlexibleString.self, forKey: .downloadURL))??.value
        size = try? container.decodeIfPresent(FlexibleInt64.self, forKey: .size)
    }
}

@MainActor
/// Display-name aliases for sources whose own names
/// read badly in a list. Display only: the stored
/// source name and URL never change. The 91 source
/// (its own name is the sentence
/// "91Sign官方源-解锁更多好玩的app") is recognized by
/// its URL host, never by its name: a renamed payload
/// keeps the alias, and an unrelated source that
/// happens to start its name with "91Sign" does not
/// take it.
enum LCSourceDisplayAlias {
    private static let official91Name = "91Sign官方源"
    /// The 91 source's registrable domain: the
    /// canonical host apt.91ios.fun and any subdomain
    /// mirror of it (apt2.91ios.fun, www.91ios.fun…)
    /// alias; the bare domain does too.
    private static let host91Domain = "91ios.fun"

    nonisolated static func name(for url: URL) -> String? {
        is91Source(url) ? official91Name : nil
    }

    /// The name to show for a source: the host alias
    /// when one applies, else the source's own name.
    nonisolated static func displayName(sourceName: String, url: URL?) -> String {
        if let url, let alias = name(for: url) {
            return alias
        }
        return sourceName
    }

    /// Whether a source URL serves the 91 source:
    /// directly (host is 91ios.fun or a subdomain of
    /// it, any path/scheme/port), or through a proxy
    /// or mirror URL embedding the origin host in its
    /// path or query ("https://proxy.example/https://
    /// apt.91ios.fun/appstore", "?url=…", percent-
    /// encoded forms included). The embedded form is
    /// matched as a host token with boundary checks,
    /// so lookalike hosts ("x91ios.fun",
    /// "91ios.fun.evil.example", "91ios.funny") and
    /// userinfo tricks ("apt.91ios.fun@evil.example",
    /// whose real host is evil.example) never match;
    /// the fragment is not scanned.
    nonisolated static func is91Source(_ url: URL) -> Bool {
        if var host = url.host?.lowercased(), !host.isEmpty {
            if host.hasSuffix(".") {
                host = String(host.dropLast())
            }
            if host == host91Domain || host.hasSuffix("." + host91Domain) {
                return true
            }
        }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return false
        }
        var embedded = components.percentEncodedPath
        if let query = components.percentEncodedQuery {
            embedded += "?" + query
        }
        // Decode twice so double-encoded proxy URLs
        // ("https%253A%252F%252Fapt.91ios.fun…") match
        // as well.
        var decoded = embedded
        for _ in 0..<2 {
            guard let next = decoded.removingPercentEncoding, next != decoded else {
                break
            }
            decoded = next
        }
        return contains91HostToken(decoded.lowercased())
    }

    /// Whether `text` (already lowercased) contains
    /// the 91 domain as a host token: preceded by a
    /// subdomain separator or a non-host boundary
    /// (start, "/", ":", "?", "=", "&"…), never glued
    /// to a longer label, and followed by a boundary
    /// that cannot extend the host (not a letter,
    /// digit, "-", "." or "@").
    nonisolated private static func contains91HostToken(_ text: String) -> Bool {
        var searchStart = text.startIndex
        while let range = text.range(of: host91Domain, range: searchStart..<text.endIndex) {
            let beforeOK: Bool
            if range.lowerBound == text.startIndex {
                beforeOK = true
            } else {
                let before = text[text.index(before: range.lowerBound)]
                beforeOK = before == "." || !(before.isLetter || before.isNumber || before == "-")
            }
            let afterOK: Bool
            if range.upperBound == text.endIndex {
                afterOK = true
            } else {
                let after = text[range.upperBound]
                afterOK = !(after.isLetter || after.isNumber || after == "-" || after == "." || after == "@")
            }
            if beforeOK && afterOK {
                return true
            }
            searchStart = range.upperBound
        }
        return false
    }
}

final class AltStoreSourcesViewModel: ObservableObject {
    struct SourceItem: Identifiable, Hashable {
        let id: URL
        let url: URL
        var source: AltStoreSource?
        var isLoading: Bool
        var error: String?
        /// Bumped whenever a freshly decoded payload is
        /// published, so derived lists can tell the
        /// content changed without re-scanning every app.
        var contentStamp: Double = 0
        
        init(url: URL, isLoading: Bool = false, source: AltStoreSource? = nil, error: String? = nil) {
            self.url = url
            self.id = url
            self.isLoading = isLoading
            self.source = source
            self.error = error
        }
        
        var displayName: String {
            // A source's shown name may be aliased (the
            // 91 source's own name is a sentence); the
            // stored name and URL stay as they are.
            if let source {
                return LCSourceDisplayAlias.displayName(sourceName: source.name, url: url)
            }
            if let alias = LCSourceDisplayAlias.name(for: url) {
                return alias
            }
            if let host = url.host, !host.isEmpty {
                return host
            }
            return url.absoluteString
        }
        
        var primaryIconURL: URL? {
            if let icon = source?.iconURL {
                return icon
            }
            return source?.firstAppIconURL
        }
    }
    
    @Published private(set) var sources: [SourceItem] = []
    /// Sources hidden from the flat ("all apps" / updates)
    /// categories; they still show in grouped mode. Persisted
    /// by source URL, like the source list itself.
    @Published private(set) var hiddenFromAllURLs: Set<URL> = []
    @Published var isRefreshingAll = false
    private let defaultsKey = "LCAltStoreSourceURLs"
    private let hiddenDefaultsKey = "LCAltStoreHiddenFromAllSourceURLs"

    /// Cache sidecar metadata: HTTP validators (when
    /// the server sends them), fetch time for the TTL,
    /// the body hash used to skip re-decodes, and the
    /// UDID fingerprint the payload was fetched with.
    struct SourceCacheMeta: Codable {
        var formatVersion: Int = 1
        var etag: String?
        var lastModified: String?
        var fetchedAt: TimeInterval = 0
        var sha256: String = ""
        var udidFingerprint: String = ""
        /// Payload hash the persisted decoded-model
        /// snapshot was built from; the snapshot is
        /// only trusted while it matches `sha256`.
        var modelSha256: String?
        /// Host of the route that last won the fetch
        /// race (primary vs jsDelivr mirror). The
        /// stored validators belong to this route —
        /// they are only replayed when the same
        /// route leads the next fetch.
        var lastRouteHost: String?
    }

    /// Built-in source （热门软件合集， Ann's AltSource
    /// collection): seeded into the stored list once,
    /// so it comes preinstalled on fresh and existing
    /// installs alike. The seed flag is set when the
    /// seed runs — if the user later removes the
    /// source, it stays removed.
    private static let builtInSourceURLString = "https://raw.githubusercontent.com/vaeann/AltSource/main/apps-all.json"
    private static let builtInSourceSeededKey = "LCBuiltInSourceSeededV1"
    private static let builtInSourceURLKey = "LCBuiltInSourceURL"

    /// Automatic refreshes skip the network while the
    /// cache is younger than this; manual refresh
    /// always fetches. The big non-standard sources
    /// cost megabytes per fetch and offer no cache
    /// validators, so the TTL is what keeps reopening
    /// Sources free.
    private static let cacheTTL: TimeInterval = 30 * 60
    /// Total on-disk source cache cap; oldest entries
    /// are evicted first.
    private static let cacheCapBytes: Int64 = 64 * 1024 * 1024

    private let cacheDirectoryName = "AltStoreSourceCache"
    private var hasLoadedSources = false

    func loadSourcesIfNeeded() {
        guard !hasLoadedSources else { return }
        hasLoadedSources = true
        loadStoredSources()
        Task {
            await refreshAllSources(force: false)
        }
    }

    func addSource(from rawValue: String) async -> String? {
        guard let normalizedURL = normalizeSourceURL(from: rawValue) else {
            return "lc.sources.error.invalidUrl".loc
        }

        if sources.contains(where: { $0.url == normalizedURL }) {
            return "lc.sources.error.duplicate".loc
        }

        sources.append(SourceItem(url: normalizedURL, isLoading: true))
        persistSources()
        await refreshSource(url: normalizedURL, force: true)
        return nil
    }

    func removeSource(_ item: SourceItem) {
        var iconURLs: [URL] = []
        if let icon = item.source?.iconURL { iconURLs.append(icon) }
        iconURLs.append(contentsOf: item.source?.apps.compactMap(\.iconURL) ?? [])
        LCSourceIconCache.shared.removeImages(for: iconURLs)
        sources.removeAll { $0.id == item.id }
        if hiddenFromAllURLs.remove(item.url) != nil {
            persistHiddenFromAll()
        }
        persistSources()
        removeCache(for: item.url)
        LCSourceIconCache.shared.purge(sourceURL: item.url)
    }

    func isHiddenFromAll(_ item: SourceItem) -> Bool {
        hiddenFromAllURLs.contains(item.url)
    }

    func toggleHiddenFromAll(_ item: SourceItem) {
        if hiddenFromAllURLs.contains(item.url) {
            hiddenFromAllURLs.remove(item.url)
        } else {
            hiddenFromAllURLs.insert(item.url)
        }
        persistHiddenFromAll()
    }

    private func persistHiddenFromAll() {
        UserDefaults.standard.set(
            hiddenFromAllURLs.map { $0.absoluteString }.sorted(),
            forKey: hiddenDefaultsKey
        )
    }
    
    @MainActor
    func refreshSource(_ item: SourceItem) async {
        await refreshSource(url: item.url, force: true)
    }

    @MainActor
    func refreshAllSources() async {
        await refreshAllSources(force: true)
    }

    @MainActor
    func refreshAllSources(force: Bool) async {
        guard !sources.isEmpty else {
            return
        }
        isRefreshingAll = true
        // Sources refresh concurrently and publish
        // independently: a fast source renders while
        // a slow one is still in flight instead of
        // the whole page waiting on the slowest.
        let urls = sources.map { $0.url }
        await withTaskGroup(of: Void.self) { group in
            for url in urls {
                group.addTask { [weak self] in
                    await self?.refreshSource(url: url, force: force)
                }
            }
        }
        isRefreshingAll = false
    }

    @MainActor
    private func refreshSource(url: URL, force: Bool) async {
        guard let index = sources.firstIndex(where: { $0.url == url }) else {
            return
        }
        let meta = cacheMeta(for: url)
        let udidFingerprint = Self.currentUDIDFingerprint()
        let udidChanged = meta != nil && meta?.udidFingerprint != udidFingerprint
        // TTL: a fresh cache with a model already on
        // screen needs no network at all. A UDID change
        // voids the TTL — the payload depends on it
        // (locked vs unlocked download URLs).
        if !force, !udidChanged, let meta,
           Date().timeIntervalSince1970 - meta.fetchedAt < Self.cacheTTL,
           sources[index].source != nil {
            LCSourcePerfLog.log("cacheHit source=\(url.host ?? url.absoluteString) origin=ttl apps=\(sources[index].source?.apps.count ?? 0)")
            return
        }
        sources[index].isLoading = true
        if sources[index].source == nil {
            sources[index].error = nil
        }
        do {
            let result = try await AltStoreSourceLoader.fetchData(
                from: url,
                etag: udidChanged ? nil : meta?.etag,
                lastModified: udidChanged ? nil : meta?.lastModified,
                force: force || udidChanged,
                preferredRouteHost: udidChanged ? nil : meta?.lastRouteHost
            )
            guard let sourceIndex = sources.firstIndex(where: { $0.url == url }) else {
                return
            }
            switch result {
            case .notModified:
                updateCacheMeta(for: url) { $0.fetchedAt = Date().timeIntervalSince1970 }
                sources[sourceIndex].isLoading = false
                sources[sourceIndex].error = nil
                revalidateSourceIcon(for: sources[sourceIndex])
            case .data(let data, let newMeta):
                // Hash-compare before decoding: unchanged
                // bytes skip the decode entirely (the big
                // sources' servers send no validators, so
                // the body hash is the validator).
                if let meta, meta.sha256 == newMeta.sha256, sources[sourceIndex].source != nil {
                    LCSourcePerfLog.log("cacheHit source=\(url.host ?? url.absoluteString) origin=hashSkip apps=\(sources[sourceIndex].source?.apps.count ?? 0)")
                    updateCacheMeta(for: url) {
                        $0.fetchedAt = newMeta.fetchedAt
                        $0.etag = newMeta.etag ?? $0.etag
                        $0.lastModified = newMeta.lastModified ?? $0.lastModified
                        $0.udidFingerprint = newMeta.udidFingerprint
                        $0.lastRouteHost = newMeta.lastRouteHost ?? $0.lastRouteHost
                    }
                    sources[sourceIndex].isLoading = false
                    sources[sourceIndex].error = nil
                    revalidateSourceIcon(for: sources[sourceIndex])
                    return
                }
                let decodeStarted = Date()
                let decoded = try await Task.detached(priority: .userInitiated) {
                    try AltStoreSourceLoader.decode(from: data, baseURL: url)
                }.value
                LCSourcePerfLog.log("decode source=\(decoded.name) origin=network bytes=\(data.count) ms=\(LCSourcePerfLog.ms(since: decodeStarted)) apps=\(decoded.apps.count)")
                guard let publishIndex = sources.firstIndex(where: { $0.url == url }) else {
                    return
                }
                sources[publishIndex].source = decoded
                sources[publishIndex].contentStamp = Date().timeIntervalSince1970
                sources[publishIndex].isLoading = false
                sources[publishIndex].error = nil
                storeCache(data, meta: newMeta, for: url)
                // Persist the decoded model so the
                // next open renders from disk without
                // re-running the full JSON decode.
                writeModelSnapshot(decoded, payloadSha256: newMeta.sha256, for: url)
                revalidateSourceIcon(for: sources[publishIndex])
            }
        } catch {
            if let sourceIndex = sources.firstIndex(where: { $0.url == url }) {
                // A cached model stays on screen through
                // refresh failures; only a source with
                // nothing to show surfaces the error.
                if sources[sourceIndex].source == nil {
                    sources[sourceIndex].error = error.localizedDescription
                }
                sources[sourceIndex].isLoading = false
            }
        }
    }

    /// After a source refresh settles, conditionally
    /// revalidate its own icon: unchanged icons cost a
    /// 304, a swapped icon downloads once and replaces
    /// the cached copy. The list keeps showing the
    /// cached icon throughout — no placeholder flash.
    private func revalidateSourceIcon(for item: SourceItem) {
        guard let icon = item.primaryIconURL else { return }
        LCSourceIconCache.shared.revalidate(urls: [icon])
    }

    private func loadStoredSources() {
        let defaults = UserDefaults.standard
        let stored = seedBuiltInSourceIfNeeded(defaults.array(forKey: defaultsKey) as? [String] ?? [])
        let urls = stored.compactMap { URL(string: $0) }
        self.sources = urls.map { SourceItem(url: $0, isLoading: false) }
        let hidden = defaults.array(forKey: hiddenDefaultsKey) as? [String] ?? []
        self.hiddenFromAllURLs = Set(hidden.compactMap { URL(string: $0) })
            .intersection(Set(urls))
        // Instant open: each source renders from its
        // persisted decoded-model snapshot (a binary
        // plist read, no JSON decode on the critical
        // path), then refreshAllSources revalidates
        // in the background and swaps in updates
        // per source. Sources without a snapshot
        // fall back to decoding the cached payload
        // off-main — and write a snapshot for next
        // time. Each source publishes the moment it
        // is ready; nothing waits for the slowest.
        let openStarted = Date()
        for url in urls {
            let meta = cacheMeta(for: url)
            Task.detached(priority: .userInitiated) { [weak self] in
                guard let self else { return }
                var decoded: AltStoreSource?
                var origin = "snapshot"
                if let snapshot = self.loadModelSnapshot(for: url, meta: meta) {
                    decoded = snapshot
                } else if let data = self.cachedData(for: url) {
                    origin = "cache"
                    let decodeStarted = Date()
                    decoded = try? AltStoreSourceLoader.decode(from: data, baseURL: url)
                    if let decoded {
                        LCSourcePerfLog.log("decode source=\(decoded.name) origin=cache bytes=\(data.count) ms=\(LCSourcePerfLog.ms(since: decodeStarted)) apps=\(decoded.apps.count)")
                        if let meta {
                            self.writeModelSnapshot(decoded, payloadSha256: meta.sha256, for: url)
                        }
                    }
                }
                guard let decoded else { return }
                LCSourcePerfLog.log("openpath source=\(decoded.name) origin=\(origin) ms=\(LCSourcePerfLog.ms(since: openStarted)) apps=\(decoded.apps.count)")
                await MainActor.run {
                    guard let index = self.sources.firstIndex(where: { $0.url == url }),
                          self.sources[index].source == nil else { return }
                    self.sources[index].source = decoded
                    self.sources[index].contentStamp = Date().timeIntervalSince1970
                    // Warm the source's own icon into the
                    // memory tier as its row appears:
                    // disk copy first (no network), the
                    // prefetch behind it downloads only
                    // when nothing is cached.
                    if let icon = self.sources[index].primaryIconURL {
                        LCSourceIconCache.shared.warmMemory(for: [icon])
                        LCSourceIconCache.shared.prefetch([(url: icon, sourceURL: url)])
                    }
                }
            }
        }
    }

    private func seedBuiltInSourceIfNeeded(_ stored: [String]) -> [String] {
        let defaults = UserDefaults.standard
        let builtIn = Self.builtInSourceURLString
        var seeded = stored
        if !defaults.bool(forKey: Self.builtInSourceSeededKey) {
            defaults.set(true, forKey: Self.builtInSourceSeededKey)
            if !seeded.contains(builtIn) {
                seeded.insert(builtIn, at: 0)
                defaults.set(seeded, forKey: defaultsKey)
            }
        }
        defaults.set(builtIn, forKey: Self.builtInSourceURLKey)
        return seeded
    }

    /// SHA-256 fingerprint of the UDID currently sent
    /// with source requests (never the UDID itself):
    /// cached payloads are only valid for the UDID
    /// that fetched them.
    private static func currentUDIDFingerprint() -> String {
        let udid = LCSourceDeviceUDID.current() ?? ""
        let digest = SHA256.hash(data: Data(udid.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func persistSources() {
        let urls = sources.map { $0.url.absoluteString }
        UserDefaults.standard.set(urls, forKey: defaultsKey)
    }
    
    private func normalizeSourceURL(from rawValue: String) -> URL? {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }
        if trimmed.hasPrefix("/") {
            return URL(fileURLWithPath: trimmed)
        }
        if let url = URL(string: trimmed), let scheme = url.scheme, !scheme.isEmpty {
            return url
        }
        if let httpsURL = URL(string: "https://\(trimmed)") {
            return httpsURL
        }
        return nil
    }
}

private extension AltStoreSourcesViewModel {
    func cachedData(for url: URL) -> Data? {
        guard let fileURL = cacheFileURL(for: url) else { return nil }
        return try? Data(contentsOf: fileURL)
    }

    func cacheMeta(for url: URL) -> SourceCacheMeta? {
        guard let metaURL = cacheMetaFileURL(for: url),
              let data = try? Data(contentsOf: metaURL) else { return nil }
        return try? JSONDecoder().decode(SourceCacheMeta.self, from: data)
    }

    func updateCacheMeta(for url: URL, mutate: (inout SourceCacheMeta) -> Void) {
        var meta = cacheMeta(for: url) ?? SourceCacheMeta()
        mutate(&meta)
        storeCacheMeta(meta, for: url)
    }

    func storeCacheMeta(_ meta: SourceCacheMeta, for url: URL) {
        guard let metaURL = cacheMetaFileURL(for: url),
              let data = try? JSONEncoder().encode(meta) else { return }
        try? data.write(to: metaURL, options: .atomic)
    }

    func storeCache(_ data: Data, meta: SourceCacheMeta, for url: URL) {
        guard let fileURL = cacheFileURL(for: url) else { return }
        do {
            try data.write(to: fileURL, options: .atomic)
        } catch {
            // Ignore cache write errors
        }
        storeCacheMeta(meta, for: url)
        enforceCacheCap(keeping: url)
    }

    /// Evicts oldest cache entries (by fetch time)
    /// until the cache directory fits the cap. The
    /// just-stored source is never evicted.
    func enforceCacheCap(keeping keptURL: URL) {
        guard let directory = ensureCacheDirectory() else { return }
        let fileManager = FileManager.default
        guard let files = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey]) else { return }
        var total: Int64 = 0
        var entries: [(base: String, size: Int64, fetchedAt: TimeInterval)] = []
        for file in files where file.pathExtension == "json" && !file.lastPathComponent.hasSuffix(".meta.json") {
            var size = Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            // The decoded-model snapshot rides with
            // its payload: counted here, evicted
            // with it below.
            let modelFile = directory.appendingPathComponent("\(file.deletingPathExtension().lastPathComponent).model.plist")
            size += Int64((try? modelFile.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            total += size
            let base = file.deletingPathExtension().lastPathComponent
            var fetchedAt: TimeInterval = 0
            let metaFile = directory.appendingPathComponent("\(base).meta.json")
            if let metaData = try? Data(contentsOf: metaFile),
               let meta = try? JSONDecoder().decode(SourceCacheMeta.self, from: metaData) {
                fetchedAt = meta.fetchedAt
            }
            entries.append((base, size, fetchedAt))
        }
        guard total > Self.cacheCapBytes else { return }
        let keptBase = cacheFileName(for: keptURL).replacingOccurrences(of: ".json", with: "")
        for entry in entries.sorted(by: { $0.fetchedAt < $1.fetchedAt }) {
            if total <= Self.cacheCapBytes { break }
            if entry.base == keptBase { continue }
            try? fileManager.removeItem(at: directory.appendingPathComponent("\(entry.base).json"))
            try? fileManager.removeItem(at: directory.appendingPathComponent("\(entry.base).meta.json"))
            try? fileManager.removeItem(at: directory.appendingPathComponent("\(entry.base).model.plist"))
            total -= entry.size
        }
    }

    func cacheFileURL(for url: URL) -> URL? {
        guard let directory = ensureCacheDirectory() else { return nil }
        return directory.appendingPathComponent(cacheFileName(for: url))
    }

    func cacheMetaFileURL(for url: URL) -> URL? {
        guard let directory = ensureCacheDirectory() else { return nil }
        let base = cacheFileName(for: url).replacingOccurrences(of: ".json", with: "")
        return directory.appendingPathComponent("\(base).meta.json")
    }

    func modelFileURL(for url: URL) -> URL? {
        guard let directory = ensureCacheDirectory() else { return nil }
        let base = cacheFileName(for: url).replacingOccurrences(of: ".json", with: "")
        return directory.appendingPathComponent("\(base).model.plist")
    }

    /// Loads the persisted decoded model for a
    /// source, trusted only while the snapshot's
    /// payload hash matches the cache meta (a
    /// payload change always rewrites the
    /// snapshot, so a mismatch means the snapshot
    /// is stale and the raw payload decode wins).
    func loadModelSnapshot(for url: URL, meta: SourceCacheMeta?) -> AltStoreSource? {
        guard let meta, !meta.sha256.isEmpty,
              meta.modelSha256 == meta.sha256,
              let fileURL = modelFileURL(for: url),
              let data = try? Data(contentsOf: fileURL) else { return nil }
        let started = Date()
        guard let snapshot = try? PropertyListDecoder().decode(LCSourceModelSnapshot.self, from: data) else {
            return nil
        }
        let model = snapshot.makeSource()
        LCSourcePerfLog.log("snapshot source=\(model.name) bytes=\(data.count) ms=\(LCSourcePerfLog.ms(since: started)) apps=\(model.apps.count)")
        return model
    }

    /// Persists the decoded model next to the raw
    /// payload. Encoding runs detached; the meta
    /// records which payload hash the snapshot
    /// belongs to once the write lands.
    func writeModelSnapshot(_ source: AltStoreSource, payloadSha256: String, for url: URL) {
        guard let fileURL = modelFileURL(for: url) else { return }
        Task.detached(priority: .utility) { [weak self] in
            let snapshot = LCSourceModelSnapshot(source: source)
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            guard let data = try? encoder.encode(snapshot) else { return }
            do {
                try data.write(to: fileURL, options: .atomic)
            } catch {
                return
            }
            await MainActor.run {
                self?.updateCacheMeta(for: url) { $0.modelSha256 = payloadSha256 }
            }
        }
    }

    func ensureCacheDirectory() -> URL? {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let directory = caches.appendingPathComponent(cacheDirectoryName, isDirectory: true)
        if !FileManager.default.fileExists(atPath: directory.path) {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            } catch {
                return nil
            }
        }
        return directory
    }

    func cacheFileName(for url: URL) -> String {
        let data = Data(url.absoluteString.utf8)
        let digest = SHA256.hash(data: data)
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "\(hex).json"
    }

    func removeCache(for url: URL) {
        if let fileURL = cacheFileURL(for: url) {
            try? FileManager.default.removeItem(at: fileURL)
        }
        if let metaURL = cacheMetaFileURL(for: url) {
            try? FileManager.default.removeItem(at: metaURL)
        }
        if let modelURL = modelFileURL(for: url) {
            try? FileManager.default.removeItem(at: modelURL)
        }
    }
}

/// The device UDID sent with source requests.
/// Non-standard ("91-style") sources gate their
/// download links on it: a request carrying a UDID
/// that has an unlock code bound to it returns real
/// download URLs, while a bare request gets empty
/// links and locked entries. Standard AltStore
/// sources ignore the extra parameter and header.
///
/// The UDID is read automatically from the app's own
/// signing profile — `embedded.mobileprovision`
/// carries a `ProvisionedDevices` list for
/// development / ad-hoc signing (AltStore and
/// self-signing tools included), the same place
/// Esign-family signers read it from. A manually
/// entered value in Manage Sources overrides the
/// automatic one. The value is stored only in local
/// defaults and is never logged.
enum LCSourceDeviceUDID {
    static let defaultsKey = "LCSourceDeviceUDID"

    /// The UDID to send, if any: the stored value
    /// (manual override or a previously cached
    /// automatic read), else a fresh automatic read
    /// from the provisioning profile, cached for
    /// next time.
    static func current() -> String? {
        if let stored = UserDefaults.standard.string(forKey: defaultsKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !stored.isEmpty {
            return stored
        }
        if let detected = autoDetected() {
            UserDefaults.standard.set(detected, forKey: defaultsKey)
            return detected
        }
        return nil
    }

    /// Saves a manual override; an empty value clears
    /// it so the automatic read takes over again.
    static func setManual(_ rawValue: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            UserDefaults.standard.removeObject(forKey: defaultsKey)
        } else {
            UserDefaults.standard.set(trimmed, forKey: defaultsKey)
        }
    }

    /// Reads the first provisioned device UDID from
    /// `embedded.mobileprovision`. The file is a
    /// CMS-signed plist, so the XML plist segment is
    /// located by its markers and parsed on its own;
    /// any failure (no profile, enterprise profile
    /// without a device list, unparseable content)
    /// simply yields nil.
    static func autoDetected() -> String? {
        guard let profileURL = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: profileURL) else {
            return nil
        }
        guard let plistData = extractPlistData(from: data),
              let plist = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil),
              let dictionary = plist as? [String: Any],
              let devices = dictionary["ProvisionedDevices"] as? [String],
              let first = devices.first?.trimmingCharacters(in: .whitespacesAndNewlines),
              !first.isEmpty else {
            return nil
        }
        return first
    }

    private static func extractPlistData(from data: Data) -> Data? {
        // An unsigned profile is a plain plist.
        if (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) != nil {
            return data
        }
        // A signed profile wraps the XML plist inside
        // CMS data; slice out the XML segment.
        guard let start = data.range(of: Data("<?xml".utf8))?.lowerBound,
              let end = data.range(of: Data("</plist>".utf8))?.upperBound,
              start < end else {
            return nil
        }
        return data.subdata(in: start..<end)
    }

    /// The request URL with `udid` appended as a
    /// query item (existing query items are kept;
    /// a URL that already carries a `udid` item is
    /// left untouched). Non-HTTP URLs pass through.
    static func requestURL(for url: URL, udid: String) -> URL {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url
        }
        var queryItems = components.queryItems ?? []
        guard !queryItems.contains(where: { $0.name == "udid" }) else {
            return url
        }
        queryItems.append(URLQueryItem(name: "udid", value: udid))
        components.queryItems = queryItems
        return components.url ?? url
    }
}

enum AltStoreSourceLoader {
    enum FetchResult {
        case notModified
        case data(Data, AltStoreSourcesViewModel.SourceCacheMeta)
    }

    /// One fetch route for a source payload: the
    /// source's own URL, or a CDN mirror of it.
    private struct FetchRoute {
        let url: URL
        let host: String
        let isMirror: Bool
    }

    /// Mirror routes for GitHub-hosted payloads.
    /// raw.githubusercontent.com is the slow /
    /// flaky leg on some networks (TLS failures
    /// while the same file loads instantly from a
    /// CDN), so GitHub payloads also race their
    /// jsDelivr mirror and keep whichever answers
    /// first. Non-GitHub sources (the UDID-gated
    /// ones included) have no mirror and keep the
    /// single-route path.
    private static func routes(for url: URL) -> [FetchRoute] {
        var routes = [FetchRoute(url: url, host: url.host ?? "", isMirror: false)]
        guard let host = url.host?.lowercased() else { return routes }
        let parts = url.pathComponents.filter { $0 != "/" }
        if host == "raw.githubusercontent.com", parts.count >= 4 {
            let owner = parts[0]
            let repo = parts[1]
            var rest = Array(parts.dropFirst(2))
            if rest.count >= 3, rest[0] == "refs", rest[1] == "heads" {
                rest = Array(rest.dropFirst(2))
            }
            if rest.count >= 2 {
                let branch = rest[0]
                let path = rest.dropFirst().joined(separator: "/")
                if let mirror = URL(string: "https://cdn.jsdelivr.net/gh/\(owner)/\(repo)@\(branch)/\(path)") {
                    routes.append(FetchRoute(url: mirror, host: "cdn.jsdelivr.net", isMirror: true))
                }
            }
        } else if host.hasSuffix(".github.io"), parts.count >= 2 {
            let owner = String(host.dropLast(".github.io".count))
            let repo = parts[0]
            let path = parts.dropFirst().joined(separator: "/")
            if let mirror = URL(string: "https://cdn.jsdelivr.net/gh/\(owner)/\(repo)@gh-pages/\(path)") {
                routes.append(FetchRoute(url: mirror, host: "cdn.jsdelivr.net", isMirror: true))
            }
        }
        return routes
    }

    /// Fetches the raw payload only, split from decode
    /// so the caller can hash-compare against the
    /// cache and skip the decode entirely when
    /// nothing changed. Sends the device UDID (query
    /// item + header) so unlock-gated sources return
    /// real download URLs for bound devices, and
    /// replays stored HTTP validators when present.
    ///
    /// GitHub-hosted payloads race the primary URL
    /// against its jsDelivr mirror: the route that
    /// won last time leads, the other starts after
    /// a short stagger, the first success wins and
    /// the loser is cancelled. The winning host is
    /// recorded in the meta so the next fetch leads
    /// with it — and validators are only replayed
    /// on the route that issued them. Mirror
    /// requests never carry the UDID (GitHub
    /// sources don't gate on it).
    static func fetchData(from url: URL, etag: String?, lastModified: String?, force: Bool, preferredRouteHost: String?) async throws -> FetchResult {
        let routes = routes(for: url)
        guard routes.count > 1 else {
            return try await fetch(route: routes[0], sourceURL: url, etag: etag, lastModified: lastModified, force: force, sendValidators: true)
        }
        let ordered = routes.sorted { lhs, rhs in
            let lhsPreferred = lhs.host == preferredRouteHost
            let rhsPreferred = rhs.host == preferredRouteHost
            if lhsPreferred != rhsPreferred { return lhsPreferred }
            return !lhs.isMirror && rhs.isMirror
        }
        return try await withThrowingTaskGroup(of: FetchResult.self) { group in
            for (offset, route) in ordered.enumerated() {
                group.addTask {
                    if offset > 0 {
                        // Stagger: give the leading
                        // route a head start so the
                        // mirror only spends bandwidth
                        // when the leader is slow.
                        try await Task.sleep(nanoseconds: 300_000_000)
                    }
                    return try await fetch(
                        route: route,
                        sourceURL: url,
                        etag: etag,
                        lastModified: lastModified,
                        force: force,
                        sendValidators: route.host == preferredRouteHost
                    )
                }
            }
            var lastError: Error?
            while let result = try await group.nextResult() {
                switch result {
                case .success(let fetchResult):
                    group.cancelAll()
                    return fetchResult
                case .failure(let error):
                    lastError = error
                }
            }
            throw lastError ?? NSError(domain: "AltStoreSource", code: -1, userInfo: [NSLocalizedDescriptionKey: "lc.sources.error.fetchFailed".loc])
        }
    }

    private static func fetch(route: FetchRoute, sourceURL: URL, etag: String?, lastModified: String?, force: Bool, sendValidators: Bool) async throws -> FetchResult {
        var request = URLRequest(url: route.url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let udid = route.isMirror ? nil : LCSourceDeviceUDID.current()
        if let udid {
            request.url = LCSourceDeviceUDID.requestURL(for: route.url, udid: udid)
            // The query item is the Esign-family
            // convention; the header rides along as a
            // second channel for servers that look
            // there instead.
            request.setValue(udid, forHTTPHeaderField: "udid")
        }
        if !force, sendValidators {
            if let etag {
                request.setValue(etag, forHTTPHeaderField: "If-None-Match")
            }
            if let lastModified {
                request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since")
            }
        }
        let started = Date()
        let (data, response) = try await URLSession.shared.data(for: request)
        if let httpResponse = response as? HTTPURLResponse {
            if httpResponse.statusCode == 304 {
                LCSourcePerfLog.log("fetch source=\(sourceURL.host ?? "?") route=\(route.host) result=304 ms=\(LCSourcePerfLog.ms(since: started))")
                return .notModified
            }
            if !(200...299).contains(httpResponse.statusCode) {
                throw NSError(domain: "AltStoreSource", code: httpResponse.statusCode, userInfo: [NSLocalizedDescriptionKey: "HTTP \(httpResponse.statusCode)"])
            }
            LCSourcePerfLog.log("fetch source=\(sourceURL.host ?? "?") route=\(route.host) bytes=\(data.count) ms=\(LCSourcePerfLog.ms(since: started))")
            let digest = SHA256.hash(data: data)
            let meta = AltStoreSourcesViewModel.SourceCacheMeta(
                etag: httpResponse.value(forHTTPHeaderField: "ETag"),
                lastModified: httpResponse.value(forHTTPHeaderField: "Last-Modified"),
                fetchedAt: Date().timeIntervalSince1970,
                sha256: digest.map { String(format: "%02x", $0) }.joined(),
                udidFingerprint: SHA256.hash(data: Data((LCSourceDeviceUDID.current() ?? "").utf8)).map { String(format: "%02x", $0) }.joined(),
                lastRouteHost: route.host
            )
            return .data(data, meta)
        }
        let digest = SHA256.hash(data: data)
        let meta = AltStoreSourcesViewModel.SourceCacheMeta(
            fetchedAt: Date().timeIntervalSince1970,
            sha256: digest.map { String(format: "%02x", $0) }.joined(),
            udidFingerprint: SHA256.hash(data: Data((LCSourceDeviceUDID.current() ?? "").utf8)).map { String(format: "%02x", $0) }.joined(),
            lastRouteHost: route.host
        )
        return .data(data, meta)
    }

    static func decode(from data: Data, baseURL: URL) throws -> AltStoreSource {
        try decodeSource(from: data, baseURL: baseURL)
    }

    private static func decodeSource(from data: Data, baseURL: URL) throws -> AltStoreSource {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom({ decoder in
            let container = try decoder.singleValueContainer()
            let rawValue = try container.decode(String.self)
            if let date = parseDateValue(rawValue) {
                return date
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid date format: \(rawValue)")
        })

        let response = try decoder.decode(AltStoreSourceResponse.self, from: data)
        guard let name = response.name else {
            throw NSError(domain: "AltStoreSource", code: 0, userInfo: [NSLocalizedDescriptionKey: "lc.sources.error.malformed".loc])
        }
        var seenBundleIdentifiers = Set<String>()
        var identityOccurrences: [String: Int] = [:]
        var apps: [AltStoreSourceApp] = []
        apps.reserveCapacity(response.apps?.count ?? 0)
        for (index, appResponse) in (response.apps ?? []).enumerated() {
            if let app = buildApp(from: appResponse, baseURL: baseURL, fallbackTint: response.tintColor, index: index, seenBundleIdentifiers: &seenBundleIdentifiers, identityOccurrences: &identityOccurrences) {
                apps.append(app)
            }
        }
        // Content identity for cheap equality: one
        // combine pass over the app ids, here at
        // decode time instead of on every comparison.
        var contentHasher = Hasher()
        for app in apps {
            contentHasher.combine(app.id)
        }
        return AltStoreSource(
            id: deterministicUUID(seed: response.identifier ?? name),
            contentHash: contentHasher.finalize(),
            name: name,
            identifier: response.identifier,
            subtitle: response.subtitle,
            description: response.description ?? response.message,
            iconURL: url(for: response.iconURL ?? response.sourceicon, baseURL: baseURL),
            headerURL: url(for: response.headerURL, baseURL: baseURL),
            tintColor: color(from: response.tintColor),
            website: url(for: response.website, baseURL: baseURL),
            unlockURL: url(for: response.unlockURL, baseURL: baseURL),
            apps: apps,
            firstAppIconURL: apps.first(where: { $0.iconURL != nil })?.iconURL
        )
    }

    /// A UUID derived from content: the same seed
    /// yields the same UUID on every decode, so an
    /// unchanged app keeps its SwiftUI identity across
    /// refreshes (fresh random ids used to rebuild the
    /// whole list and restart every icon load).
    private static func deterministicUUID(seed: String) -> UUID {
        let digest = SHA256.hash(data: Data(seed.utf8))
        let bytes = Array(digest.prefix(16))
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3],
                           bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11],
                           bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    private static func buildApp(from response: AltStoreSourceAppResponse, baseURL: URL, fallbackTint: String?, index: Int, seenBundleIdentifiers: inout Set<String>, identityOccurrences: inout [String: Int]) -> AltStoreSourceApp? {
        guard let name = response.name else {
            return nil
        }

        // Aggregator sources pad their lists with
        // non-app entries (announcements, certificate
        // ads). Keep them out of every list, search
        // and count. The patterns are narrow so real
        // apps are never caught.
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedName.hasPrefix("【公告】") || trimmedName.contains("P12个人证书") {
            return nil
        }

        // Non-standard ("91-style") sources carry no
        // bundleIdentifier at all; dropping those apps
        // used to empty the whole source. Synthesize a
        // stable ID from the fields that distinguish one
        // entry from another (same name, different
        // version / link / size stays distinct), and
        // disambiguate the rare exact duplicate with its
        // position in the source. Real bundle IDs are
        // never rewritten.
        let bundleIdentifier: String
        if let rawIdentifier = response.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawIdentifier.isEmpty {
            bundleIdentifier = rawIdentifier
            seenBundleIdentifiers.insert(rawIdentifier)
        } else {
            bundleIdentifier = synthesizedBundleIdentifier(name: name, response: response, index: index, seenBundleIdentifiers: &seenBundleIdentifiers)
        }

        let versions = buildVersions(from: response, baseURL: baseURL, appSeed: bundleIdentifier)
        let latest = versions.first ?? buildLegacyVersion(from: response, baseURL: baseURL, appSeed: bundleIdentifier)

        // Aggregator junk rows (the canmore source's
        // announcement / certificate / "二次认证已破解"
        // entries) share one shape: not locked, size
        // exactly 0, and a download URL that is a web
        // page on the source's own site rather than an
        // IPA. Real locked apps may also carry size 0
        // (the source never filled it in) but they are
        // flagged locked, and real installable apps
        // point at an IPA — both survive. Audited
        // 2026-12-16 against the live canmore (23,468)
        // and 91 (4,883) payloads: this drops exactly
        // the 3 junk rows and nothing else.
        let isLockedEntry = response.lock?.value ?? false
        let effectiveSize = latest?.size ?? response.size?.value
        let downloadURLString = latest?.downloadURL.absoluteString ?? response.downloadURL ?? ""
        if !isLockedEntry, effectiveSize == 0,
           !downloadURLString.lowercased().contains(".ipa") {
            return nil
        }

        // Content-derived identity: the seed covers
        // every field a card renders, so an app whose
        // listing changed — unlocked, new version, new
        // icon — gets a fresh identity and its card
        // rebuilds, while an unchanged app keeps its
        // view and loaded icon. Exact duplicate
        // listings within one source are disambiguated
        // by occurrence, stable as long as their order
        // is.
        let identitySeed = [
            bundleIdentifier,
            name,
            latest?.version ?? response.version ?? "",
            latest?.downloadURL.absoluteString ?? response.downloadURL ?? "",
            (latest?.size ?? response.size?.value).map { String($0) } ?? "",
            response.iconURL ?? "",
            response.subtitle ?? "",
            response.developerName ?? ""
        ].joined(separator: "|")
        let occurrence = identityOccurrences[identitySeed, default: 0]
        identityOccurrences[identitySeed] = occurrence + 1
        let identity = deterministicUUID(seed: occurrence == 0 ? identitySeed : "\(identitySeed)#\(occurrence)")

        let haystack = [name, bundleIdentifier, response.developerName ?? "", response.subtitle ?? ""]
            .joined(separator: "\n")
            .lowercased()

        // Display strings formatted here, on the
        // decode thread: the row view used to call
        // ByteCountFormatter per render, allocating a
        // formatter for every row on the main thread.
        let sizeValue = latest?.size ?? response.size?.value
        let dateValue = latest?.releaseDate ?? parseDate(response.versionDate)
        let sizeText = sizeValue.map { Self.byteCountText($0) }
        var versionSizeParts: [String] = []
        if let versionText = latest?.version ?? response.version, !versionText.isEmpty {
            versionSizeParts.append(versionText)
        }
        if let sizeText {
            versionSizeParts.append(sizeText)
        }
        let introText: String = {
            if let subtitle = response.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines),
               !subtitle.isEmpty {
                return subtitle
            }
            if let developer = response.developerName?.trimmingCharacters(in: .whitespacesAndNewlines),
               !developer.isEmpty {
                return developer
            }
            let description = response.localizedDescription ?? response.versionDescription ?? ""
            let firstLine = description
                .components(separatedBy: .newlines)
                .first?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return String(firstLine.prefix(80))
        }()
        let screenshotStrings: [String] = (response.screenshotURLs ?? response.screenshots)?.values ?? []
        let screenshots: [URL] = screenshotStrings.compactMap { url(for: $0, baseURL: baseURL) }

        return AltStoreSourceApp(
            id: identity,
            name: name,
            bundleIdentifier: bundleIdentifier,
            developerName: response.developerName,
            subtitle: response.subtitle,
            description: response.localizedDescription ?? response.versionDescription,
            iconURL: url(for: response.iconURL, baseURL: baseURL),
            tintColor: color(from: response.tintColor ?? fallbackTint),
            website: url(for: response.website, baseURL: baseURL),
            size: response.size?.value,
            screenshots: screenshots,
            versions: versions,
            latestVersion: latest,
            isBeta: response.beta ?? false,
            versionString: latest?.version ?? response.version,
            fallbackReleaseDate: parseDate(response.versionDate),
            fallbackSize: response.size?.value,
            isLocked: response.lock?.value ?? false,
            searchHaystack: haystack,
            displaySizeText: sizeText,
            displayDateText: dateValue.map { Self.displayDateText($0) },
            versionSizeText: versionSizeParts.joined(separator: " · "),
            shortDateText: dateValue.map { Self.shortDateText($0) },
            cardIntroText: introText,
            displayName: AltStoreSourceApp.makeDisplayName(name),
            strongNameKey: AltStoreSourceApp.strongNormalized(AltStoreSourceApp.makeDisplayName(name)),
            strongDeveloperKey: AltStoreSourceApp.strongNormalized(response.developerName ?? ""),
            iconKey: AltStoreSourceApp.makeIconKey(url(for: response.iconURL, baseURL: baseURL)),
            bannerMetadataText: AltStoreSourceApp.makeBannerMetadataText(
                displayVersion: latest?.version ?? response.version,
                buildVersion: latest?.buildVersion,
                displaySizeText: sizeText,
                displayDateText: dateValue.map { Self.displayDateText($0) },
                bundleIdentifier: bundleIdentifier,
                hasSynthesizedBundleIdentifier: bundleIdentifier.hasPrefix("lc.compat.")
            ),
            bannerSubtitleText: {
                if let subtitle = response.subtitle, !subtitle.isEmpty {
                    return subtitle
                }
                if let developer = response.developerName, !developer.isEmpty {
                    return developer
                }
                return ""
            }()
        )
    }

    /// A stable stand-in bundle ID for source entries
    /// that do not carry one: `lc.compat.<hash>` over
    /// name + version + download URL + size + icon URL,
    /// so the same entry keeps the same ID across
    /// refreshes while distinct entries stay distinct.
    private static func synthesizedBundleIdentifier(name: String, response: AltStoreSourceAppResponse, index: Int, seenBundleIdentifiers: inout Set<String>) -> String {
        let seed = [
            name,
            response.version ?? "",
            response.downloadURL ?? "",
            response.size?.value.map { String($0) } ?? "",
            response.iconURL ?? ""
        ].joined(separator: "|")
        let digest = SHA256.hash(data: Data(seed.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        var candidate = "lc.compat.\(hex.prefix(16))"
        if seenBundleIdentifiers.contains(candidate) {
            candidate = "\(candidate).\(index)"
        }
        seenBundleIdentifiers.insert(candidate)
        return candidate
    }

    private static func buildVersions(from response: AltStoreSourceAppResponse, baseURL: URL, appSeed: String) -> [AltStoreSourceAppVersion] {
        var occurrences: [String: Int] = [:]
        return (response.versions ?? []).compactMap { version in
            guard let versionString = version.version,
                  let downloadURLString = version.downloadURL,
                  let downloadURL = url(for: downloadURLString, baseURL: baseURL) else {
                return nil
            }
            let seed = [appSeed, versionString, version.buildVersion ?? "", downloadURL.absoluteString].joined(separator: "|")
            let occurrence = occurrences[seed, default: 0]
            occurrences[seed] = occurrence + 1
            return AltStoreSourceAppVersion(
                id: deterministicUUID(seed: occurrence == 0 ? seed : "\(seed)#\(occurrence)"),
                version: versionString,
                buildVersion: version.buildVersion,
                releaseDate: parseDate(version.date),
                localizedDescription: version.localizedDescription,
                downloadURL: downloadURL,
                size: version.size?.value
            )
        }
    }

    private static func buildLegacyVersion(from response: AltStoreSourceAppResponse, baseURL: URL, appSeed: String) -> AltStoreSourceAppVersion? {
        guard let versionString = response.version,
              let downloadURLString = response.downloadURL,
              let downloadURL = url(for: downloadURLString, baseURL: baseURL) else {
            return nil
        }
        return AltStoreSourceAppVersion(
            id: deterministicUUID(seed: [appSeed, versionString, downloadURL.absoluteString].joined(separator: "|")),
            version: versionString,
            buildVersion: nil,
            releaseDate: parseDate(response.versionDate),
            localizedDescription: response.versionDescription ?? response.localizedDescription,
            downloadURL: downloadURL,
            size: response.size?.value
        )
    }

    private static func parseDate(_ value: String?) -> Date? {
        guard let value else { return nil }
        return parseDateValue(value)
    }

    // Formatters are created once: formatter creation
    // is expensive, and the old code built fresh ones
    // per app — tens of thousands of allocations per
    // decode. Formatters are thread-safe for parsing
    // once configured and never mutated after
    // creation, so concurrent decodes can share them.
    private static let iso8601Formatter = ISO8601DateFormatter()
    private static let iso8601FractionalFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private static let plainDateFormatter = makeDateFormatter("yyyy-MM-dd")
    private static let tDateTimeFormatter = makeDateFormatter("yyyy-MM-dd'T'HH:mm:ss")
    private static let spaceDateTimeFormatter = makeDateFormatter("yyyy-MM-dd HH:mm:ss")

    private static func makeDateFormatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        return formatter
    }

    // Display formatters for row metadata, created
    // once and shared by concurrent decodes behind a
    // lock (formatter thread-safety is not something
    // to lean on across simultaneous source decodes).
    private static let displayFormatterLock = NSLock()
    private static let byteCountFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()
    private static let displayDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter
    }()

    private static func byteCountText(_ value: Int64) -> String {
        displayFormatterLock.lock()
        defer { displayFormatterLock.unlock() }
        return byteCountFormatter.string(fromByteCount: value)
    }

    private static func displayDateText(_ value: Date) -> String {
        displayFormatterLock.lock()
        defer { displayFormatterLock.unlock() }
        return displayDateFormatter.string(from: value)
    }

    /// Compact MM-dd for the grid card's source line:
    /// a full date overflows the half-width card.
    private static let shortDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MM-dd"
        return formatter
    }()

    private static func shortDateText(_ value: Date) -> String {
        displayFormatterLock.lock()
        defer { displayFormatterLock.unlock() }
        return shortDateFormatter.string(from: value)
    }

    /// The date spellings sources actually use: plain
    /// dates, ISO timestamps (with timezone offsets),
    /// ISO timestamps with fractional seconds (the
    /// plain ISO8601 formatter rejects those), and
    /// space-separated datetimes. The string's shape
    /// picks the likely formatter first; the rest
    /// still get their turn for oddballs.
    private static func parseDateValue(_ rawValue: String) -> Date? {
        if rawValue.count == 10, !rawValue.contains("T"), !rawValue.contains(" ") {
            if let date = plainDateFormatter.date(from: rawValue) {
                return date
            }
        } else if rawValue.contains("T") {
            let first = rawValue.contains(".") ? iso8601FractionalFormatter : iso8601Formatter
            if let date = first.date(from: rawValue) {
                return date
            }
            if let date = tDateTimeFormatter.date(from: rawValue) {
                return date
            }
        } else if rawValue.contains(" ") {
            if let date = spaceDateTimeFormatter.date(from: rawValue) {
                return date
            }
        }
        if let date = iso8601Formatter.date(from: rawValue) {
            return date
        }
        if let date = iso8601FractionalFormatter.date(from: rawValue) {
            return date
        }
        for formatter in [plainDateFormatter, tDateTimeFormatter, spaceDateTimeFormatter] {
            if let date = formatter.date(from: rawValue) {
                return date
            }
        }
        return nil
    }

    private static func url(for string: String?, baseURL: URL) -> URL? {
        guard let string = string, !string.isEmpty else { return nil }
        if let absoluteURL = URL(string: string), absoluteURL.scheme != nil {
            return absoluteURL
        }
        return URL(string: string, relativeTo: baseURL)?.absoluteURL
    }

    private static func color(from hex: String?) -> Color? {
        guard let hex = hex else { return nil }
        return Color(hexString: hex)
    }
}

private extension Color {
    init?(hexString: String) {
        var cleaned = hexString.trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned = cleaned.replacingOccurrences(of: "#", with: "")
        
        if cleaned.count == 3 {
            var expanded = ""
            for character in cleaned {
                expanded.append(character)
                expanded.append(character)
            }
            cleaned = expanded
        }
        
        if cleaned.count == 6 {
            cleaned.append("FF")
        }
        
        guard cleaned.count == 8,
              let value = UInt64(cleaned, radix: 16) else {
            return nil
        }
        
        let red = Double((value & 0xFF00_0000) >> 24) / 255.0
        let green = Double((value & 0x00FF_0000) >> 16) / 255.0
        let blue = Double((value & 0x0000_FF00) >> 8) / 255.0
        let alpha = Double(value & 0x0000_00FF) / 255.0
        
        self = Color(red: red, green: green, blue: blue, opacity: alpha)
    }
}

/// The three pages below the search bar: 软件 lists
/// apps (all sources merged, or one source picked
/// from the chips row), 更新 lists installed apps
/// with a newer source version, 下载 lists the
/// download engine's records and stored IPA files.
private enum LCSourcesPage: String, CaseIterable {
    case apps
    case updates
    case downloads

    var displayName: String {
        switch self {
        case .apps: return "lc.sources.page.apps".loc
        case .updates: return "lc.sources.page.updates".loc
        case .downloads: return "lc.sources.page.downloads".loc
        }
    }
}

/// How the 软件 page orders apps within the current
/// chip scope: 默认排序 by app name, 最近更新 by
/// release date, newest first. Chosen from the
/// top-right menu; the 更新 page always lists
/// newest first, as the old 可更新 category did.
private enum LCSourcesSortMode: String, CaseIterable {
    case name
    case recentUpdate

    var displayName: String {
        switch self {
        case .name: return "lc.sources.sort.name".loc
        case .recentUpdate: return "lc.sources.sort.recentUpdate".loc
        }
    }

    var systemImage: String {
        switch self {
        case .name: return "list.bullet"
        case .recentUpdate: return "clock"
        }
    }
}

/// How app entries are laid out: 横幅显示 is the wide
/// banner row, 列表显示 is a two-column grid of cards
/// with equal widths.
private enum LCSourcesLayoutMode: String, CaseIterable {
    case banner
    case grid

    var systemImage: String {
        switch self {
        case .banner: return "rectangle.stack"
        case .grid: return "rectangle.grid.2x2"
        }
    }
}

struct LCSourcesView: View {
    /// Compact numeric date for the flat card header.
    private static let releaseDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static let downloadDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    /// MM-dd for download cards' source line, the
    /// same short form the 软件/更新 cards use.
    private static let shortDownloadDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MM-dd"
        return formatter
    }()

    private static let byteCountFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    @AppStorage("lcSourcesSortMode") private var sortMode: LCSourcesSortMode = .name
    @AppStorage("lcSourcesLayoutMode") private var layoutMode: LCSourcesLayoutMode = .banner
    /// 静默安装 on, 手动安装 off (the default). The
    /// choice is stamped onto each queued install.
    @AppStorage("lcSourcesSilentInstall") private var silentInstall = false
    @StateObject private var viewModel = AltStoreSourcesViewModel()
    @State private var errorMessage: String?
    @State private var sourcePendingRemoval: AltStoreSourcesViewModel.SourceItem?
    @ObservedObject public var searchContext: SearchContext = SearchContext()
    @State private var selectedAppDetail: SourceAppDetailSelection?
    @State private var isManagingSources = false
    /// Selected page below the search bar.
    @State private var selectedPage: LCSourcesPage = .apps
    /// Source picked on the 软件 page chips row; nil
    /// is 全部源 (every source merged).
    @State private var selectedSourceURL: URL?

    @EnvironmentObject private var sharedModel : SharedModel

    @State private var isViewAppeared = false

    /// App entries for the 软件 page and update
    /// entries for the 更新 page, computed off the
    /// main thread and cached: flattening and sorting
    /// tens of thousands of apps inside `body` stalled
    /// every tab switch (the whole tab view re-renders
    /// when the selection changes), which also smeared
    /// the tab bar's glass selection animation. The
    /// all-updates list is the unfiltered set the
    /// 全部更新 bar acts on; the displayed updates
    /// list is its search-filtered subset.
    /// Every chip's 软件 lists (both orders) from
    /// the last background pass, keyed by chip:
    /// "all" for 全部源， else the source URL. Chip
    /// and sort switches are array picks, never a
    /// recompute — recomputing on a chip tap merged
    /// ~30k entries again and then diffed the whole
    /// list, which froze the switch.
    private struct ChipEntries {
        let byName: [FlatSourceApp]
        let byRecent: [FlatSourceApp]
    }
    @State private var cachedAppsByChip: [String: ChipEntries] = [:]
    @State private var cachedChipCounts: [String: Int] = [:]

    /// Chip badge count: exact under 1000, else
    /// K with one decimal, rounded (4,883 → 4.9K,
    /// 12,987 → 13.0K, 24,205 → 24.2K).
    private func chipCountText(_ count: Int) -> String {
        if count < 1000 {
            return "\(count)"
        }
        let k = (Double(count) / 100.0).rounded() / 10.0
        return String(format: "%.1fK", k)
    }
    @State private var cachedUpdateEntries: [FlatSourceApp] = []
    @State private var cachedAllUpdateEntries: [FlatSourceApp] = []

    /// Ignored updates (guest bundle ID lowercased
    /// → skipped target version), loaded once and
    /// persisted on every toggle. Part of
    /// flatCacheKey, so a toggle recomputes the
    /// entries with fresh ignored flags.
    @State private var ignoredUpdates: [String: String] = LCIgnoredUpdatesStore.load()

    /// Updates the user can still act on: every
    /// listed update except the ignored ones. The
    /// 更新 count badge, 全部更新 and the update
    /// badges read this; the 更新 page itself
    /// lists ignored entries too, muted.
    private var actionableUpdateEntries: [FlatSourceApp] {
        cachedAllUpdateEntries.filter { !$0.isUpdateIgnored }
    }

    /// Long-press 忽略更新 / 取消忽略 on a card:
    /// ignoring records the entry's current target
    /// version (a newer target later re-prompts),
    /// unignoring drops the record.
    private func toggleIgnore(_ entry: FlatSourceApp) {
        guard case .update(let bundleID) = entry.installVerdict,
              let targetVersion = entry.targetVersion else {
            return
        }
        toggleIgnoredUpdate(
            bundleID: bundleID,
            targetVersion: targetVersion,
            currentlyIgnored: entry.isUpdateIgnored
        )
    }

    private func toggleIgnoredUpdate(bundleID: String, targetVersion: String, currentlyIgnored: Bool) {
        var updated = ignoredUpdates
        if currentlyIgnored {
            updated.removeValue(forKey: bundleID.lowercased())
        } else {
            updated[bundleID.lowercased()] = targetVersion
        }
        ignoredUpdates = updated
        LCIgnoredUpdatesStore.save(updated)
    }

    /// The detail page's ignore state for one
    /// selection: the guest this update belongs to
    /// and the version ignoring would skip, from
    /// the same merged verdict the list rows use.
    /// Nil when the selection is not an update.
    private func detailIgnoreInfo(for selection: SourceAppDetailSelection) -> (bundleID: String, targetVersion: String, isIgnored: Bool)? {
        let variants = selection.variants.isEmpty
            ? [LCSourceAppVariant(
                app: selection.app,
                source: selection.source,
                sourceURL: selection.sourceURL,
                sourceDisplayName: LCSourceDisplayAlias.displayName(sourceName: selection.source.name, url: selection.sourceURL)
            )]
            : selection.variants
        let models = sharedModel.apps + sharedModel.hiddenApps + sharedModel.arm32EmuApps
        let records = models.map { model in
            LCInstalledAppRecord(
                bundleIdentifier: model.bundleIdentifier,
                displayName: model.displayName,
                version: model.version
            )
        }
        guard case .update(let index) = LCMergedInstallEvaluator.verdict(variants: variants, installed: records),
              let targetVersion = LCSourceAppVariant.installTarget(in: variants)?.app.latestVersion?.version else {
            return nil
        }
        let bundleID = models[index].bundleIdentifier
        return (
            bundleID: bundleID,
            targetVersion: targetVersion,
            isIgnored: LCIgnoredUpdatesStore.isIgnored(bundleID: bundleID, targetVersion: targetVersion, in: ignoredUpdates)
        )
    }

    private var cachedAppsEntries: [FlatSourceApp] {
        let key = selectedSourceURL?.absoluteString ?? "all"
        guard let chip = cachedAppsByChip[key] else { return [] }
        return sortMode == .name ? chip.byName : chip.byRecent
    }

    /// Download-engine records for the 下载 page,
    /// refreshed when the page shows, when the
    /// install queue changes shape, and after a
    /// delete/install action here.
    /// Download records live on the model, republished
    /// by the engine after every persist (and seeded
    /// optimistically at enqueue), so this page never
    /// polls the engine on the main thread.
    private var downloadRecords: [LCDownloadRecordInfo] {
        sharedModel.downloadRecords
    }
    @State private var downloadsRefreshToken = 0
    /// Rows materialized so far per list page (the
    /// old line's batching): a 5K-entry ForEach diffs
    /// 5K identities on every body evaluation, so
    /// the list renders a prefix and grows it as the
    /// last row appears, prefetching the next
    /// batch's icons ahead of the scroll.
    @State private var appsVisibleCount = 240
    @State private var updatesVisibleCount = 240
    private static let entryBatchSize = 240
    /// Installed models by bundle identifier for
    /// verdict resolution, rebuilt when entries
    /// recompute (the installed set is part of the
    /// entries cache key) instead of per body
    /// evaluation.
    @State private var installedByBIDState: [String: LCAppModel] = [:]
    @State private var firstFrameLogged = false
    @State private var showDeleteAllDownloads = false
    @State private var downloadPendingDeletion: LCDownloadRecordInfo?
    /// Source entry matched to each download record
    /// (by download job id), so 下载 cards can show
    /// the same version/intro/source/colors as the
    /// 软件/更新 card for that app. Rebuilt when the
    /// records or the entry set change — never per
    /// render or progress tick.
    @State private var downloadEntryMatches: [String: FlatSourceApp] = [:]

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                pagePicker
                if selectedPage == .apps, !viewModel.sources.isEmpty {
                    sourceChipsRow
                }
                pageContent
            }
            // Automatic drawer placement inside the navigation view so the
            // search bar hides again when scrolling up (the previous
            // .always placement pinned it open).
            .searchable(
                text: $searchContext.query,
                placement: .navigationBarDrawer(displayMode: .automatic)
            )
            .background(
                NavigationLink(
                    isActive: Binding<Bool>(
                        get: { selectedAppDetail != nil },
                        set: { if !$0 { selectedAppDetail = nil } }
                    )
                ) {
                    if let selectedAppDetail {
                        let ignoreInfo = detailIgnoreInfo(for: selectedAppDetail)
                        LCSourceAppDetailView(
                            app: selectedAppDetail.app,
                            source: selectedAppDetail.source,
                            sourceURL: selectedAppDetail.sourceURL,
                            variants: selectedAppDetail.variants,
                            installState: installState(for: selectedAppDetail),
                            queuedInstall: queuedInstall(for: selectedAppDetail),
                            onInstall: install(pending:),
                            onOpen: openInstalled,
                            onShowQueued: showQueuedInstall,
                            isUpdateIgnored: ignoreInfo?.isIgnored ?? false,
                            onToggleIgnore: ignoreInfo.map { info in
                                {
                                    toggleIgnoredUpdate(
                                        bundleID: info.bundleID,
                                        targetVersion: info.targetVersion,
                                        currentlyIgnored: info.isIgnored
                                    )
                                }
                            }
                        )
                    }
                } label: {
                    EmptyView()
                }
                .hidden()
            )
            .navigationTitle("lc.tabView.sources".loc)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if viewModel.isRefreshingAll {
                        ProgressView()
                    } else {
                        Button("lc.sources.refreshAll".loc, systemImage: "arrow.clockwise") {
                            Task { await viewModel.refreshAllSources() }
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("lc.sources.sort".loc, selection: $sortMode) {
                            ForEach(LCSourcesSortMode.allCases, id: \.self) { mode in
                                Label(mode.displayName, systemImage: mode.systemImage)
                                    .tag(mode)
                            }
                        }
                        Divider()
                        // One row per pair of options,
                        // naming only the current state;
                        // a tap switches sides.
                        Button {
                            silentInstall.toggle()
                        } label: {
                            Label(
                                silentInstall
                                    ? "lc.sources.installMode.silent".loc
                                    : "lc.sources.installMode.manual".loc,
                                systemImage: silentInstall ? "speaker.slash" : "hand.tap"
                            )
                        }
                        Button {
                            layoutMode = layoutMode == .banner ? .grid : .banner
                        } label: {
                            Label(
                                layoutMode == .banner
                                    ? "lc.sources.layout.banner".loc
                                    : "lc.sources.layout.grid".loc,
                                systemImage: layoutMode.systemImage
                            )
                        }
                    } label: {
                        Label(sortMode.displayName, systemImage: sortMode.systemImage)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("lc.sources.addSource".loc, systemImage: "plus") {
                        isManagingSources = true
                    }
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
        .alert("lc.common.error".loc, isPresented: Binding<Bool>(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } })
        ) {
            Button("lc.common.ok".loc, role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .alert("lc.sources.removeConfirmation.title".loc, isPresented: Binding(
            get: { sourcePendingRemoval != nil },
            set: { if !$0 { sourcePendingRemoval = nil } })
        ) {
            Button("lc.common.remove".loc, role: .destructive) {
                if let sourcePendingRemoval {
                    viewModel.removeSource(sourcePendingRemoval)
                }
                sourcePendingRemoval = nil
            }
            Button("lc.common.cancel".loc, role: .cancel) {
                sourcePendingRemoval = nil
            }
        } message: {
            if let name = sourcePendingRemoval?.displayName {
                Text("lc.sources.removeConfirmation.message %@".localizeWithFormat(name))
            } else {
                Text("lc.sources.removeConfirmation.message %@".localizeWithFormat(""))
            }
        }
        .confirmationDialog(
            "lc.sources.downloads.deleteAll.title".loc,
            isPresented: $showDeleteAllDownloads,
            titleVisibility: .visible
        ) {
            Button("lc.sources.downloads.deleteAll".loc, role: .destructive) {
                deleteAllDownloads()
            }
            Button("lc.common.cancel".loc, role: .cancel) {}
        } message: {
            Text("lc.sources.downloads.deleteAll.message".loc)
        }
        .confirmationDialog(
            "lc.sources.downloads.delete.title".loc,
            isPresented: Binding<Bool>(
                get: { downloadPendingDeletion != nil },
                set: { if !$0 { downloadPendingDeletion = nil } }
            ),
            titleVisibility: .visible,
            presenting: downloadPendingDeletion
        ) { record in
            Button("lc.common.delete".loc, role: .destructive) {
                deleteDownload(record)
                downloadPendingDeletion = nil
            }
            Button("lc.common.cancel".loc, role: .cancel) {
                downloadPendingDeletion = nil
            }
        } message: { record in
            Text("lc.sources.downloads.delete.message %@".localizeWithFormat(record.name))
        }
        .sheet(isPresented: $isManagingSources) {
            if #available(iOS 16.0, *) {
                ManageSourcesSheet(
                    viewModel: viewModel,
                    isPresented: $isManagingSources,
                    onAddBatch: { rawValues in
                        await handleAddSources(rawValues)
                    }
                )
                .presentationDetents([.large])
            } else {
                ManageSourcesSheet(
                    viewModel: viewModel,
                    isPresented: $isManagingSources,
                    onAddBatch: { rawValues in
                        await handleAddSources(rawValues)
                    }
                )
            }
        }
        .onAppear {
            if sharedModel.selectedTab == .sources {
                viewModel.loadSourcesIfNeeded()
            }
            consumePendingDownloadsNavigation()
            // One-time migration from the old display
            // mode: 最近更新 carries over as the sort.
            if let legacyMode = UserDefaults.standard.string(forKey: "lcSourcesDisplayMode") {
                if legacyMode == "recentUpdates" {
                    sortMode = .recentUpdate
                }
                UserDefaults.standard.removeObject(forKey: "lcSourcesDisplayMode")
            }
            reloadDownloadRecords()
            // Deep links are consumed whenever this view
            // mounts or observes one, regardless of which
            // tab was selected when the link arrived.
            if let link = sharedModel.deepLink, link.host?.lowercased() == "source" {
                sharedModel.deepLink = nil
                handleURL(url: link)
            }
            isViewAppeared = true
        }
        .onChange(of: sharedModel.selectedTab) { tab in
            if tab == .sources {
                viewModel.loadSourcesIfNeeded()
                consumePendingDownloadsNavigation()
            }
        }
        .onChange(of: sharedModel.pendingShowDownloads) { pending in
            if pending {
                consumePendingDownloadsNavigation()
            }
        }
        .onChange(of: viewModel.sources) { newSources in
            if let selectedSourceURL,
               !newSources.contains(where: { $0.url == selectedSourceURL }) {
                self.selectedSourceURL = nil
            }
        }
        .onChange(of: sharedModel.deepLink) { link in
            guard let link, link.host?.lowercased() == "source" else { return }
            sharedModel.deepLink = nil
            handleURL(url: link)
        }
        .onChange(of: sortMode) { _ in
            // The other order is already computed;
            // restart pagination at its first screen
            // and warm its icons.
            appsVisibleCount = Self.entryBatchSize
            warmEntryIcons(from: 0, in: cachedAppsEntries)
        }
        .onChange(of: selectedSourceURL) { _ in
            // Every chip's list is already computed;
            // restart pagination and warm icons.
            appsVisibleCount = Self.entryBatchSize
            warmEntryIcons(from: 0, in: cachedAppsEntries)
        }
        .onChange(of: flatCacheKey) { _ in
            // New entry set (search, source landing,
            // installed-set change): restart both
            // lists at their first batch.
            appsVisibleCount = Self.entryBatchSize
            updatesVisibleCount = Self.entryBatchSize
        }
        .task(id: flatCacheKey) {
            await refreshFlatEntries()
        }
        .task(id: downloadsTaskKey) {
            reloadDownloadRecords()
        }
        .task(id: downloadMatchKey) {
            refreshDownloadEntryMatches()
        }
    }

    // MARK: - Page chrome

    private var pagePicker: some View {
        Picker("lc.tabView.sources".loc, selection: $selectedPage) {
            ForEach(LCSourcesPage.allCases, id: \.self) { page in
                Text(page.displayName).tag(page)
            }
        }
        .pickerStyle(.segmented)
        .overlay {
            // 更新 count badge, system badge styling
            // (red pill, white semibold number) over
            // the 更新 segment's top-right corner.
            // Overlaid, never in layout: the picker
            // keeps its exact frame and segments.
            // Always shown while actionable updates
            // exist (the 软件更新提醒 toggle gates
            // only the per-icon badges; ignored
            // updates never count).
            if !actionableUpdateEntries.isEmpty {
                GeometryReader { geometry in
                    updatesCountBadge
                        .position(
                            x: geometry.size.width * 2 / 3 - 4,
                            y: 7
                        )
                }
                .allowsHitTesting(false)
            }
        }
        .padding(.horizontal)
        .padding(.top, 8)
        .padding(.bottom, 8)
    }

    private var updatesCountBadge: some View {
        let count = actionableUpdateEntries.count
        return Text(count > 99 ? "99+" : "\(count)")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Color.white)
            .padding(.horizontal, 5)
            .frame(minWidth: 18, minHeight: 18)
            .background(Capsule().fill(Color.red))
            .accessibilityLabel("lc.sources.updates.count %lld".localizeWithFormat(count))
    }

    /// Only the selected page builds its list. The
    /// previous ZStack kept all three pages alive:
    /// hidden pages still materialized their visible
    /// cells and re-ran their bodies on every
    /// publish, tripling cell work on open and
    /// during scroll. Data for every page is
    /// precomputed in the same background pass, so
    /// a switch only builds one screen of cells
    /// from ready arrays (pagination caps the diff).
    @ViewBuilder
    private var pageContent: some View {
        switch selectedPage {
        case .apps:
            appsPage
        case .updates:
            updatesPage
        case .downloads:
            downloadsPage
        }
    }

    /// Horizontally scrollable source chips, 软件
    /// page only: 全部源 first, then every source in
    /// add order. A chip tap scopes the list to that
    /// source; long-press keeps the source menu
    /// (remove / refresh / copy URL, plus the
    /// hide-from-all toggle the grouped rows had).
    private var sourceChipsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                allSourcesChip
                ForEach(viewModel.sources) { item in
                    sourceChip(item)
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 2)
        }
        .padding(.bottom, 8)
    }

    private var allSourcesChip: some View {
        let selected = selectedSourceURL == nil
        return Button {
            selectedSourceURL = nil
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "square.grid.2x2")
                    .font(.caption.weight(.semibold))
                Text("lc.sources.allSources".loc)
                    .font(.subheadline.weight(selected ? .semibold : .regular))
                    .lineLimit(1)
                if let count = cachedChipCounts["all"] {
                    Text(chipCountText(count))
                        .font(.caption2)
                        .foregroundStyle(selected ? Color.white.opacity(0.85) : Color.secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(
                Capsule().fill(selected ? Color.accentColor : Color(uiColor: .tertiarySystemFill))
            )
            .foregroundStyle(selected ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
    }

    private func sourceChip(_ item: AltStoreSourcesViewModel.SourceItem) -> some View {
        let selected = selectedSourceURL == item.url
        return Button {
            selectedSourceURL = item.url
        } label: {
            HStack(spacing: 6) {
                SourceIconView(url: item.primaryIconURL, sourceURL: item.url, targetPointSize: 20)
                    .frame(width: 20, height: 20)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                Text(item.displayName)
                    .font(.subheadline.weight(selected ? .semibold : .regular))
                    .lineLimit(1)
                if let count = cachedChipCounts[item.url.absoluteString] {
                    Text(chipCountText(count))
                        .font(.caption2)
                        .foregroundStyle(selected ? Color.white.opacity(0.85) : Color.secondary)
                }
                if item.isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .tint(selected ? Color.white : Color.secondary)
                } else if item.error != nil {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(selected ? Color.white : Color.orange)
                }
                if viewModel.isHiddenFromAll(item) {
                    Image(systemName: "eye.slash")
                        .font(.caption2)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(
                Capsule().fill(selected ? Color.accentColor : Color(uiColor: .tertiarySystemFill))
            )
            .foregroundStyle(selected ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(role: .destructive) {
                sourcePendingRemoval = item
            } label: {
                Label("lc.common.remove".loc, systemImage: "trash")
            }
            Button {
                Task { await viewModel.refreshSource(item) }
            } label: {
                Label("lc.sources.refresh".loc, systemImage: "arrow.clockwise")
            }
            Button {
                UIPasteboard.general.string = item.url.absoluteString
            } label: {
                Label("lc.sources.copySourceURL".loc, systemImage: "doc.on.doc")
            }
            Divider()
            Button {
                viewModel.toggleHiddenFromAll(item)
            } label: {
                Label(
                    viewModel.isHiddenFromAll(item) ? "lc.sources.showInAll".loc : "lc.sources.hideFromAll".loc,
                    systemImage: viewModel.isHiddenFromAll(item) ? "eye" : "eye.slash"
                )
            }
        }
    }

    private var selectedSourceItem: AltStoreSourcesViewModel.SourceItem? {
        guard let selectedSourceURL else { return nil }
        return viewModel.sources.first { $0.url == selectedSourceURL }
    }

    // MARK: - 软件 page

    @ViewBuilder
    private var appsPage: some View {
        if viewModel.sources.isEmpty {
            emptySourcesView
        } else if let item = selectedSourceItem, item.source == nil {
            if let error = item.error {
                sourceErrorView(item: item, error: error)
            } else {
                loadingView
            }
        } else if cachedAppsEntries.isEmpty,
                  viewModel.sources.allSatisfy({ $0.source == nil }),
                  viewModel.sources.contains(where: { $0.isLoading }) {
            loadingView
        } else {
            entriesList(cachedAppsEntries, visibleCount: $appsVisibleCount) {
                noAppsView
            }
        }
    }

    // MARK: - 更新 page

    @ViewBuilder
    private var updatesPage: some View {
        if viewModel.sources.isEmpty {
            emptySourcesView
        } else {
            VStack(spacing: 0) {
                if !cachedAllUpdateEntries.isEmpty {
                    updateAllBar
                }
                entriesList(cachedUpdateEntries, visibleCount: $updatesVisibleCount) {
                    if isFiltering {
                        noAppsView
                    } else {
                        noUpdatesView
                    }
                }
            }
        }
    }

    /// 全部更新 capsule: enqueues every actionable
    /// (not ignored) entry's install target into
    /// the shared serial install queue (downloads
    /// parallel, installs one at a time), then
    /// lands on the 下载 page once — the same
    /// landing a single install uses — where each
    /// app's progress shows. Ignored updates stay
    /// listed below but never count or queue here;
    /// with none actionable the bar disables.
    private var updateAllBar: some View {
        let actionable = actionableUpdateEntries
        let total = actionable.count
        let queuedCount = actionable.filter { queuedInstall(for: $0) != nil }.count
        return Button(action: updateAll) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.circle.fill")
                Text("lc.sources.updateAll".loc)
                    .font(.headline)
                Spacer(minLength: 8)
                if queuedCount > 0 {
                    Text("\(queuedCount)/\(total)")
                        .font(.subheadline)
                } else {
                    Text("lc.sources.updates.count %lld".localizeWithFormat(total))
                        .font(.subheadline)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.white)
        .background(Capsule().fill(Color.accentColor))
        .padding(.horizontal)
        .padding(.bottom, 8)
        .disabled(total == 0 || queuedCount == total)
        .opacity(total == 0 || queuedCount == total ? 0.5 : 1)
    }

    @MainActor
    private func updateAll() {
        var enqueued = 0
        for entry in actionableUpdateEntries {
            // Locked entries have no install target to
            // queue; their own button routes to the
            // unlock page instead.
            guard entry.app.isInstallable,
                  queuedInstall(for: entry) == nil,
                  let downloadURL = entry.downloadChain.first?.url else {
                continue
            }
            var pending = PendingInstall(
                name: entry.app.name,
                iconURL: entry.app.iconURL,
                bundleId: entry.app.hasSynthesizedBundleIdentifier ? nil : entry.app.bundleIdentifier,
                phase: .downloading,
                downloadURL: downloadURL
            )
            pending.downloadChain = entry.downloadChain
            enqueue(pending: pending)
            enqueued += 1
        }
        if enqueued > 0 {
            sharedModel.showSourceDownloads()
            consumePendingDownloadsNavigation()
        }
    }

    // MARK: - 下载 page

    @ViewBuilder
    private var downloadsPage: some View {
        VStack(spacing: 0) {
            if !downloadRecords.isEmpty {
                deleteAllDownloadsBar
            }
            if filteredDownloadRecords.isEmpty {
                downloadsEmptyView
            } else {
                ScrollView {
                    // Downloads follow the same display
                    // mode as 软件/更新： 列表显示 is the
                    // two-column card grid, 横幅显示 the
                    // full-width rows.
                    if layoutMode == .grid {
                        LazyVGrid(
                            columns: [
                                GridItem(.flexible(), spacing: 12),
                                GridItem(.flexible(), spacing: 12)
                            ],
                            spacing: 12
                        ) {
                            ForEach(filteredDownloadRecords) { record in
                                downloadCard(record)
                            }
                        }
                        .padding()
                    } else {
                        LazyVStack(spacing: 12) {
                            ForEach(filteredDownloadRecords) { record in
                                downloadRow(record)
                            }
                        }
                        .padding()
                    }
                }
                .refreshable {
                    reloadDownloadRecords()
                }
            }
        }
    }

    private var filteredDownloadRecords: [LCDownloadRecordInfo] {
        let query = searchContext.debouncedQuery
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard !query.isEmpty else { return downloadRecords }
        return downloadRecords.filter { $0.name.lowercased().contains(query) }
    }

    /// 一键删除所有 capsule: shown while any record
    /// exists; the confirmation dialog guards the
    /// destructive sweep, which skips in-progress
    /// downloads.
    private var deleteAllDownloadsBar: some View {
        let deletableCount = downloadRecords.filter { !isDownloadInProgress($0) }.count
        return Button {
            showDeleteAllDownloads = true
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "trash.fill")
                Text("lc.sources.downloads.deleteAll".loc)
                    .font(.headline)
                Spacer(minLength: 8)
                Text("\(downloadRecords.count)")
                    .font(.subheadline)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.white)
        .background(Capsule().fill(Color.red))
        .padding(.horizontal)
        .padding(.bottom, 8)
        .disabled(deletableCount == 0)
        .opacity(deletableCount == 0 ? 0.5 : 1)
    }

    private func downloadRow(_ record: LCDownloadRecordInfo) -> some View {
        let pending = pendingInstall(for: record)
        let entry = downloadEntryMatches[record.id]
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(downloadHeaderSourceName(record, pending: pending, entry: entry))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(Self.releaseDateFormatter.string(from: record.updatedAt))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 4)
            LCUnifiedBannerRow(
                colorKey: record.id,
                iconURL: record.iconURL,
                sourceURL: entry?.sourceURL,
                name: entry?.app.displayName ?? record.name,
                metadataText: downloadVersionSizeText(record, pending: pending, entry: entry),
                subtitleText: downloadBannerSubtitleText(record, pending: pending, entry: entry),
                subtitleIsError: downloadIsFailed(record, pending: pending),
                declaredTint: entry.flatMap { $0.app.tintColor ?? $0.source.tintColor },
                capsuleQueued: pending,
                capsuleTitle: downloadActionTitle(record, pending: pending),
                onCapsuleTap: { installDownload(record) },
                onCapsuleRetry: {
                    if let pending {
                        sharedModel.retryInstall(id: pending.id)
                    }
                },
                onDelete: { downloadPendingDeletion = record },
                deleteDisabled: isDownloadInProgress(record)
            )
            .equatable()
        }
    }

    /// 列表显示 card for a download record: the
    /// same unified card the 软件/更新 pages use —
    /// icon-tinted background, icon + name /
    /// version·size / intro / source lines, and the
    /// full-width progress capsule along the bottom.
    /// Only the text mapping is download-specific:
    /// the size line carries received/total, the
    /// source line the current source (with the
    /// switch note after a fallback), and a failure
    /// puts its reason on the intro line while the
    /// capsule turns into tap-to-retry. Delete stays
    /// one tap on the trash button at the card's
    /// top-right, guarded by the same confirmation.
    private func downloadCard(_ record: LCDownloadRecordInfo) -> some View {
        let pending = pendingInstall(for: record)
        let entry = downloadEntryMatches[record.id]
        return LCUnifiedGridCard(
            colorKey: record.id,
            iconURL: record.iconURL,
            sourceURL: entry?.sourceURL,
            name: entry?.app.displayName ?? record.name,
            versionSizeText: downloadVersionSizeText(record, pending: pending, entry: entry),
            introText: downloadIntroText(record, pending: pending, entry: entry),
            introIsError: downloadIsFailed(record, pending: pending),
            sourceLineText: downloadSourceLineText(record, pending: pending, entry: entry),
            declaredColors: entry?.declaredColors,
            capsuleQueued: pending,
            capsuleTitle: downloadActionTitle(record, pending: pending),
            onCapsuleTap: { installDownload(record) },
            onCapsuleRetry: {
                if let pending {
                    sharedModel.retryInstall(id: pending.id)
                }
            },
            onDelete: { downloadPendingDeletion = record },
            deleteDisabled: isDownloadInProgress(record)
        )
        .equatable()
    }

    private func downloadIsFailed(_ record: LCDownloadRecordInfo, pending: PendingInstall?) -> Bool {
        pending?.isFailed == true || record.status == .failed
    }

    /// Version · size line, in the 软件/更新 cards'
    /// shape: the version (from the live download
    /// chain, else the matched source entry) and the
    /// transfer sizes — received/total while a
    /// download runs, the full size once it lands.
    private func downloadVersionSizeText(_ record: LCDownloadRecordInfo, pending: PendingInstall?, entry: FlatSourceApp?) -> String {
        let sizeText: String
        if let pending, pending.phase == .downloading, pending.totalBytes > 0 {
            sizeText = "\(Self.byteCountFormatter.string(fromByteCount: pending.downloadedBytes)) / \(Self.byteCountFormatter.string(fromByteCount: pending.totalBytes))"
        } else if record.status == .completed || record.totalBytes <= 0 {
            sizeText = Self.byteCountFormatter.string(fromByteCount: max(record.storedBytes, record.totalBytes))
        } else {
            sizeText = "\(Self.byteCountFormatter.string(fromByteCount: record.receivedBytes)) / \(Self.byteCountFormatter.string(fromByteCount: record.totalBytes))"
        }
        var parts: [String] = []
        if let version = downloadVersionText(pending: pending, entry: entry) {
            parts.append(version)
        }
        parts.append(sizeText)
        return parts.joined(separator: " · ")
    }

    private func downloadVersionText(pending: PendingInstall?, entry: FlatSourceApp?) -> String? {
        if let pending, pending.chainIndex < pending.downloadChain.count {
            let version = pending.downloadChain[pending.chainIndex].versionText
            if !version.isEmpty {
                return version
            }
        }
        if let version = entry?.app.versionString, !version.isEmpty {
            return version
        }
        return nil
    }

    /// Intro line: a failure's reason first, then
    /// the matched entry's intro (the same text its
    /// 软件/更新 card shows), else the plain state.
    private func downloadIntroText(_ record: LCDownloadRecordInfo, pending: PendingInstall?, entry: FlatSourceApp?) -> String {
        if let failureReason = pending?.failureReason {
            return failureReason
        }
        if record.status == .failed {
            return "lc.sources.downloads.status.failed".loc
        }
        if let entry, !entry.app.cardIntroText.isEmpty {
            return entry.app.cardIntroText
        }
        return downloadStateText(record, pending: pending)
    }

    /// 横幅显示 subtitle: the failure reason, else
    /// the source line (the banner has no separate
    /// intro/source lines).
    private func downloadBannerSubtitleText(_ record: LCDownloadRecordInfo, pending: PendingInstall?, entry: FlatSourceApp?) -> String {
        if let failureReason = pending?.failureReason {
            return failureReason
        }
        if record.status == .failed {
            return "lc.sources.downloads.status.failed".loc
        }
        return downloadSourceLineText(record, pending: pending, entry: entry)
    }

    /// Source line: the source currently downloading
    /// (with the switch note after a fallback took
    /// over), else the matched entry's source line,
    /// else just the record's short date.
    private func downloadSourceLineText(_ record: LCDownloadRecordInfo, pending: PendingInstall?, entry: FlatSourceApp?) -> String {
        let shortDate = Self.shortDownloadDateFormatter.string(from: record.updatedAt)
        if let pending {
            if pending.chainIndex > 0, let sourceName = pending.currentSourceName {
                var text = "lc.download.switchedSource %@".localizeWithFormat(sourceName)
                if let versionText = pending.switchedVersionText {
                    text += " · \(versionText)"
                }
                return text
            }
            if let sourceName = pending.currentSourceName, !sourceName.isEmpty {
                return "\(sourceName) · \(shortDate)"
            }
        }
        if let entry, !entry.sourceLineText.isEmpty {
            return entry.sourceLineText
        }
        return shortDate
    }

    private func downloadHeaderSourceName(_ record: LCDownloadRecordInfo, pending: PendingInstall?, entry: FlatSourceApp?) -> String {
        if let sourceName = pending?.currentSourceName, !sourceName.isEmpty {
            return sourceName
        }
        return entry?.sourceName ?? ""
    }

    private func downloadStateText(_ record: LCDownloadRecordInfo, pending: PendingInstall?) -> String {
        if let pending {
            switch pending.phase {
            case .downloading:
                return "lc.download.downloading".loc
            case .installing:
                return pending.installStage == .signing
                    ? "lc.progress.signing %lld".localizeWithFormat(Int(pending.installProgress * 100))
                    : "lc.progress.installing %lld".localizeWithFormat(Int(pending.installProgress * 100))
            case .awaitingChoice:
                return "lc.appList.waitingChoice".loc
            }
        }
        switch record.status {
        case .downloading:
            return "lc.download.downloading".loc
        case .paused:
            return "lc.sources.downloads.status.paused".loc
        case .completed:
            return "lc.sources.downloads.status.completed".loc
        case .failed:
            return "lc.sources.downloads.status.failed".loc
        }
    }

    /// Rebuilds the record → source-entry matches
    /// when the records or the entry set change.
    /// The updates list is checked first (small);
    /// the full merged list only for records it
    /// does not cover.
    private var downloadMatchKey: String {
        downloadRecords.map { $0.id }.joined(separator: ",") + "#" + flatCacheKey
    }

    private func refreshDownloadEntryMatches() {
        guard !downloadRecords.isEmpty else {
            if !downloadEntryMatches.isEmpty {
                downloadEntryMatches = [:]
            }
            return
        }
        let allEntries = cachedAppsByChip["all"]?.byName ?? []
        var matches: [String: FlatSourceApp] = [:]
        for record in downloadRecords {
            if let entry = cachedAllUpdateEntries.first(where: { $0.downloadJobIDs.contains(record.id) }) {
                matches[record.id] = entry
            } else if let entry = allEntries.first(where: { $0.downloadJobIDs.contains(record.id) }) {
                matches[record.id] = entry
            }
        }
        downloadEntryMatches = matches
    }

    private func downloadActionTitle(_ record: LCDownloadRecordInfo, pending: PendingInstall?) -> String {
        if let pending {
            switch pending.phase {
            case .downloading:
                return pending.downloadProgress >= 0
                    ? "\(Int(pending.downloadProgress * 100))%"
                    : "lc.download.downloading".loc
            case .installing:
                return "lc.appList.installing".loc
            case .awaitingChoice:
                return "lc.appList.waitingChoice".loc
            }
        }
        switch record.status {
        case .completed:
            return isInstalled(record)
                ? "lc.sources.downloads.reinstall".loc
                : "lc.common.install".loc
        case .downloading, .paused, .failed:
            return "lc.sources.downloads.resume".loc
        }
    }

    private func isInstalled(_ record: LCDownloadRecordInfo) -> Bool {
        guard let bundleId = record.bundleId?.lowercased(), !bundleId.isEmpty else {
            return false
        }
        return (sharedModel.apps + sharedModel.hiddenApps + sharedModel.arm32EmuApps)
            .contains { $0.bundleIdentifier.lowercased() == bundleId }
    }

    /// The queued install for a download record, if
    /// one is already downloading/installing it.
    private func pendingInstall(for record: LCDownloadRecordInfo) -> PendingInstall? {
        sharedModel.installQueue.first { pending in
            pending.downloadJobId == record.id
                || pending.downloadURL == record.downloadURL
                || pending.downloadChain.contains { $0.url == record.downloadURL }
        }
    }

    /// In-progress downloads are never deleted: the
    /// engine is actively transferring them, or an
    /// install queue entry is downloading/installing
    /// from their file.
    private func isDownloadInProgress(_ record: LCDownloadRecordInfo) -> Bool {
        record.isActive || pendingInstall(for: record) != nil
    }

    /// Install (or resume-then-install) from a
    /// download record: the queued install carries
    /// the engine job id, so a completed file installs
    /// straight away and a partial one resumes where
    /// it stopped — the same path restorable installs
    /// take after an app restart.
    @MainActor
    private func installDownload(_ record: LCDownloadRecordInfo) {
        if pendingInstall(for: record) != nil {
            showQueuedInstall()
            return
        }
        var pending = PendingInstall(
            name: record.name,
            iconURL: record.iconURL,
            bundleId: record.bundleId,
            phase: .downloading,
            downloadURL: record.downloadURL
        )
        pending.downloadJobId = record.id
        pending.downloadedBytes = record.receivedBytes
        pending.totalBytes = record.totalBytes
        pending.downloadProgress = record.totalBytes > 0
            ? Float(record.receivedBytes) / Float(record.totalBytes)
            : -1
        install(pending: pending)
        downloadsRefreshToken += 1
    }

    private func deleteDownload(_ record: LCDownloadRecordInfo) {
        guard !isDownloadInProgress(record) else { return }
        LCDownloadEngine.shared.discard(jobId: record.id)
        reloadDownloadRecords()
    }

    private func deleteAllDownloads() {
        let protected = Set(downloadRecords.filter { isDownloadInProgress($0) }.map { $0.id })
        LCDownloadEngine.shared.discardAll(excludingJobIds: protected)
        reloadDownloadRecords()
    }

    private func reloadDownloadRecords() {
        sharedModel.refreshDownloadRecords()
    }

    /// Reload trigger for the download records: page,
    /// explicit refreshes, and install-queue shape
    /// changes (entries joining/leaving or moving
    /// phase). Progress ticks deliberately stay out —
    /// rows read progress live from the queue.
    private var downloadsTaskKey: String {
        let queueShape = sharedModel.installQueue.map {
            "\($0.id.uuidString)|\($0.phase)|\($0.downloadJobId ?? "")"
        }.joined(separator: ",")
        return "\(downloadsRefreshToken)|\(queueShape)"
    }

    private var downloadsEmptyView: some View {
        VStack(spacing: 8) {
            Text("lc.sources.downloads.empty".loc)
                .foregroundStyle(.gray)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .padding(.horizontal)
    }

    // MARK: - Entry lists

    /// Merged-entry list shared by the 软件 and 更新
    /// pages: banner rows, or a two-column card grid
    /// in 列表显示. Entries arrive precomputed; a
    /// render is layout only. Only a prefix is
    /// materialized (see appsVisibleCount): the
    /// prefix grows as its last row appears, with
    /// the next batch's icons warmed ahead.
    private func entriesList<EmptyContent: View>(
        _ entries: [FlatSourceApp],
        visibleCount: Binding<Int>,
        @ViewBuilder emptyContent: () -> EmptyContent
    ) -> some View {
        let installedByBID = installedByBIDState
        let visible = Array(entries.prefix(visibleCount.wrappedValue))
        return ScrollView {
            if layoutMode == .grid {
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 12),
                        GridItem(.flexible(), spacing: 12)
                    ],
                    spacing: 12
                ) {
                    ForEach(Array(visible.enumerated()), id: \.element.id) { index, entry in
                        LCSourceAppGridCard(
                            app: entry.app,
                            source: entry.source,
                            sourceURL: entry.sourceURL,
                            sourceLineText: entry.sourceLineText,
                            declaredColors: entry.declaredColors,
                            installState: installState(for: entry, installedByBID: installedByBID),
                            queuedInstall: queuedInstall(for: entry),
                            installAction: { _ in install(entry: entry) },
                            openAction: openInstalled,
                            onShowQueued: showQueuedInstall,
                            onSelect: {
                                selectedAppDetail = SourceAppDetailSelection(
                                    app: entry.app,
                                    source: entry.source,
                                    sourceURL: entry.sourceURL,
                                    variants: entry.variants
                                )
                            },
                            isIgnored: entry.isUpdateIgnored,
                            downloadURL: entry.downloadChain.first?.url,
                            onToggleIgnore: { toggleIgnore(entry) }
                        )
                        .equatable()
                        .onAppear {
                            growVisibleIfNeeded(at: index, visibleCount: visibleCount, entries: entries)
                        }
                    }
                }
                .padding(.horizontal)
                .padding(.vertical)
            } else {
                LazyVStack(spacing: 12) {
                    ForEach(Array(visible.enumerated()), id: \.element.id) { index, entry in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(entry.sourceName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Spacer(minLength: 8)
                                if let releaseDate = entry.latestReleaseDate {
                                    Text(Self.releaseDateFormatter.string(from: releaseDate))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            .padding(.horizontal, 4)
                            LCSourceAppBanner(
                                app: entry.app,
                                source: entry.source,
                                sourceURL: entry.sourceURL,
                                installState: installState(for: entry, installedByBID: installedByBID),
                                queuedInstall: queuedInstall(for: entry),
                                installAction: { _ in install(entry: entry) },
                                openAction: openInstalled,
                                onShowQueued: showQueuedInstall,
                                onSelect: {
                                    selectedAppDetail = SourceAppDetailSelection(
                                        app: entry.app,
                                        source: entry.source,
                                        sourceURL: entry.sourceURL,
                                        variants: entry.variants
                                    )
                                },
                                isIgnored: entry.isUpdateIgnored,
                                downloadURL: entry.downloadChain.first?.url,
                                onToggleIgnore: { toggleIgnore(entry) }
                            )
                            .equatable()
                        }
                        .padding(.horizontal)
                        .onAppear {
                            growVisibleIfNeeded(at: index, visibleCount: visibleCount, entries: entries)
                        }
                    }
                }
                .padding(.vertical)
            }

            if entries.isEmpty {
                emptyContent()
            }
        }
        .refreshable {
            await viewModel.refreshAllSources()
        }
    }

    /// Grows the materialized prefix as its last row
    /// appears and warms the next batch's icons
    /// before its rows draw.
    private func growVisibleIfNeeded(at index: Int, visibleCount: Binding<Int>, entries: [FlatSourceApp]) {
        warmEntryIcons(from: index, in: entries)
        guard index >= visibleCount.wrappedValue - 1,
              visibleCount.wrappedValue < entries.count else { return }
        let nextStart = visibleCount.wrappedValue
        warmEntryIcons(from: nextStart, in: entries)
        visibleCount.wrappedValue += Self.entryBatchSize
    }

    /// Warms the icon cache for the rows around
    /// `index`: disk-held icons move to the memory
    /// tier so upcoming rows seed on their first
    /// frame, and prefetch downloads the rest behind
    /// them. Runs in strides so fast scrolling does
    /// not enqueue a warm per row.
    private func warmEntryIcons(from index: Int, in entries: [FlatSourceApp]) {
        guard index % 12 == 0, index < entries.count else { return }
        let slice = entries[index..<min(index + 24, entries.count)]
        let pairs = slice.compactMap { entry in
            entry.app.iconURL.map { (url: $0, sourceURL: entry.sourceURL) }
        }
        LCSourceIconCache.shared.warmMemory(for: pairs.map { $0.url })
        LCSourceIconCache.shared.prefetch(pairs)
    }

    private struct SourceAppDetailSelection {
        let app: AltStoreSourceApp
        let source: AltStoreSource
        let sourceURL: URL?
        /// Merged listings of this app across the
        /// sources in scope; the detail page lists
        /// them as 来源版本.
        let variants: [LCSourceAppVariant]
    }

    /// One merged entry: an app merged across every
    /// source in scope that lists it. `app`/`source`
    /// are the representative listing — the install
    /// target, the highest-version installable variant
    /// (latest date breaking ties; see
    /// `LCSourceAppVariant.precedesInMergedOrder`) —
    /// so the version the row displays is the version
    /// its install/update button installs. `variants`
    /// keeps every listing, in the same order, for the
    /// detail page. `latestReleaseDate` stays the
    /// newest date across variants: it only orders
    /// 最近更新 and labels the row's date, never the
    /// install decision. All display strings are
    /// resolved when the entry is built, off the main
    /// thread.
    /// The merged install verdict, reduced to what a
    /// row render needs: the launch target is carried
    /// as a bundle identifier and resolved to its
    /// model at render time, so the verdict itself is
    /// computed once per entry build (off the main
    /// thread) instead of once per cell per render.
    private enum EntryInstallVerdict {
        case install
        case update(bundleIdentifier: String)
        case open(bundleIdentifier: String)
    }

    private struct FlatSourceApp: Identifiable {
        let app: AltStoreSourceApp
        let source: AltStoreSource
        let sourceURL: URL?
        let variants: [LCSourceAppVariant]
        let latestReleaseDate: Date?
        let shortDateText: String?
        /// Precomputed at entry build: the merged
        /// install verdict and every variant version's
        /// download identity, so a cell render never
        /// rebuilds installed records, re-runs the
        /// evaluator, or re-collects version URLs.
        /// Entries rebuild whenever the installed set
        /// changes (it is part of the cache key), so
        /// the verdict cannot go stale on screen.
        let installVerdict: EntryInstallVerdict
        let downloadURLs: Set<URL>
        let downloadJobIDs: Set<String>
        /// The install tap's whole decision, resolved
        /// at entry build: the chosen download URL and
        /// the source chain behind it (same version
        /// from other sources first, then their latest
        /// versions, then remaining versions). A tap
        /// reads these stored values and does zero
        /// resolution work; the chain is consulted
        /// only when a download fails.
        let downloadChain: [PendingInstall.DownloadLink]
        /// Representative source name (aliases applied,
        /// merged count noted) and the card's
        /// "来源 · MM-dd" line, resolved at build: the
        /// computed forms ran a localized-format call
        /// per access — in the name sort's key pass
        /// and again per card render.
        let sourceName: String
        let sourceLineText: String
        /// Card colors derived from a declared tint,
        /// computed at build; nil when neither the
        /// app nor its source declares one (the card
        /// then uses extracted icon colors).
        let declaredColors: LCSourceCardColors?
        /// The install target's version — the
        /// version an update would install, and the
        /// version 忽略更新 records. Nil when the
        /// target has no version (locked listing).
        let targetVersion: String?
        /// Whether this entry's update is ignored:
        /// set by computeEntries' post-pass from
        /// LCIgnoredUpdatesStore, never at build, so
        /// the chip entries cache stays
        /// ignore-agnostic. Ignored entries stay
        /// listed with a muted 已忽略 capsule but
        /// leave every count and badge.
        var isUpdateIgnored: Bool = false

        var id: UUID { app.id }

        func withIgnoredFlag(_ ignored: Bool) -> FlatSourceApp {
            var copy = self
            copy.isUpdateIgnored = ignored
            return copy
        }

        init(variants: [LCSourceAppVariant], shortDateFormatter: DateFormatter, installVerdict: EntryInstallVerdict) {
            let sorted = LCSourceAppVariant.mergedOrder(variants)
            self.variants = sorted
            let primary = sorted[0]
            self.app = primary.app
            self.source = primary.source
            self.sourceURL = primary.sourceURL
            let latestDate = sorted.compactMap { $0.latestReleaseDate }.max()
            self.latestReleaseDate = latestDate
            let resolvedShortDate = latestDate.map { shortDateFormatter.string(from: $0) }
            self.shortDateText = resolvedShortDate
            let primaryName = primary.sourceDisplayName
            let resolvedSourceName = sorted.count > 1
                ? "lc.sources.mergedSourceCount".localizeWithFormat(primaryName, sorted.count)
                : primaryName
            self.sourceName = resolvedSourceName
            self.sourceLineText = [resolvedSourceName, resolvedShortDate]
                .compactMap { $0 }
                .filter { !$0.isEmpty }
                .joined(separator: " · ")
            self.declaredColors = (primary.app.tintColor ?? primary.source.tintColor).map {
                LCSourceCardColors.derive(from: UIColor($0))
            }
            self.installVerdict = installVerdict
            var urls = Set<URL>()
            var jobIDs = Set<String>()
            for variant in sorted {
                for version in variant.app.versions {
                    urls.insert(version.downloadURL)
                    jobIDs.insert(LCDownloadEngine.jobId(for: version.downloadURL))
                }
            }
            self.downloadURLs = urls
            self.downloadJobIDs = jobIDs
            if let primaryVersion = primary.app.latestVersion {
                self.downloadChain = LCSourceAppVariant.downloadChain(
                    primary: primary,
                    primaryVersion: primaryVersion,
                    variants: sorted
                )
            } else {
                self.downloadChain = []
            }
            self.targetVersion = LCSourceAppVariant.installTarget(in: sorted)?.app.latestVersion?.version
        }
    }

    /// Everything the entry lists depend on, folded
    /// into one string: recomputation runs only when
    /// one of these actually changes, never per
    /// render. Page, chip and sort are NOT part of
    /// the fingerprint — one pass computes both
    /// pages, every chip and both orders, so
    /// switching any of them is an array pick while
    /// the previous entries stay on screen.
    private var flatCacheKey: String {
        var parts: [String] = [
            searchContext.debouncedQuery,
            viewModel.hiddenFromAllURLs.map { $0.absoluteString }.sorted().joined(separator: ","),
            viewModel.sources.map {
                "\($0.id.absoluteString)|\($0.contentStamp)|\($0.source?.apps.count ?? -1)"
            }.joined(separator: ","),
        ]
        let installed = sharedModel.apps + sharedModel.hiddenApps + sharedModel.arm32EmuApps
        parts.append(installed.map { "\($0.bundleIdentifier)|\($0.version)" }.joined(separator: ","))
        // Ignored updates: toggling one recomputes
        // the entries so flags, counts and badges
        // move together.
        parts.append(ignoredUpdates.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: ","))
        return parts.joined(separator: "#")
    }

    private struct InstalledAppSnapshot {
        let bundleIdentifier: String
        let displayName: String
        let version: String
    }

    private struct EntriesComputation {
        /// Every chip's 软件 lists in both orders,
        /// merged and sorted in the same background
        /// pass: chip and sort switches then only
        /// pick another array instead of redoing the
        /// merge, the verdicts and the sort.
        let appsByChip: [String: ChipEntries]
        /// Deduplicated app count per chip (before
        /// search filtering), for the chip badges.
        let chipCounts: [String: Int]
        let updates: [FlatSourceApp]
        let allUpdates: [FlatSourceApp]
    }

    /// Rebuilds the cached entries off the main
    /// thread. The previous entries stay on screen
    /// until the new ones land, so a recompute never
    /// blanks the list mid-scroll.
    private func refreshFlatEntries() async {
        // Coalesce bursts: when several sources land
        // within a beat of each other, one recompute
        // serves them all instead of a merge per
        // publish. The first paint (nothing on
        // screen yet) never waits — fast sources
        // render as soon as they decode.
        if !cachedAppsByChip.isEmpty {
            try? await Task.sleep(nanoseconds: 120_000_000)
            if Task.isCancelled { return }
        }
        let page = selectedPage
        let sort = sortMode
        let query = searchContext.debouncedQuery
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let hiddenFromAll = viewModel.hiddenFromAllURLs
        let items = viewModel.sources
        let selectedURL = selectedSourceURL
        let installed = (sharedModel.apps + sharedModel.hiddenApps + sharedModel.arm32EmuApps).map {
            InstalledAppSnapshot(
                bundleIdentifier: $0.bundleIdentifier,
                displayName: $0.displayName,
                version: $0.version
            )
        }
        let ignoredSnapshot = ignoredUpdates
        let computeStarted = Date()
        let result = await Task.detached(priority: .userInitiated) {
            Self.computeEntries(
                items: items,
                query: query,
                hiddenFromAll: hiddenFromAll,
                installed: installed,
                ignoredUpdates: ignoredSnapshot
            )
        }.value
        if Task.isCancelled { return }
        LCSourcePerfLog.log("entries sources=\(items.filter { $0.source != nil }.count)/\(items.count) ms=\(LCSourcePerfLog.ms(since: computeStarted)) all=\(result.chipCounts["all"] ?? 0)")
        installedByBIDState = buildInstalledByBID()
        cachedAppsByChip = result.appsByChip
        cachedChipCounts = result.chipCounts
        cachedUpdateEntries = result.updates
        cachedAllUpdateEntries = result.allUpdates
        // The deduplicated update判定 feeds the
        // badges: the 更新 segment count, the App-tab
        // per-icon dots, and LCUpdateBadges.json for
        // LCDesktop. One entry per guest, carrying
        // the guest's bundle identifier. Ignored
        // updates are excluded here (and from the
        // count, via actionableUpdateEntries) while
        // staying listed on the 更新 page.
        // uniquingKeysWith, not uniqueKeysWithValues:
        // a duplicate bundle id slipping through the
        // dedupe must never trap here.
        sharedModel.updateUpdatableInstalls(Dictionary(result.allUpdates.filter { !$0.isUpdateIgnored }.compactMap { entry -> (String, SharedModel.SourceUpdateInfo)? in
            guard case .update(let bundleIdentifier) = entry.installVerdict else { return nil }
            return (bundleIdentifier, SharedModel.SourceUpdateInfo(
                name: entry.app.name,
                iconURL: entry.app.iconURL,
                bundleId: bundleIdentifier,
                chain: entry.downloadChain
            ))
        }, uniquingKeysWith: { first, _ in first }))
        if !firstFrameLogged, !result.appsByChip.isEmpty {
            firstFrameLogged = true
            LCSourcePerfLog.log("openpath firstframe ms=\(LCSourcePerfLog.ms(since: computeStarted)) entries=\(result.chipCounts["all"] ?? 0)")
        }
        let chipKey = selectedURL?.absoluteString ?? "all"
        let chip = result.appsByChip[chipKey]
        warmEntryIcons(from: 0, in: page == .updates ? result.updates : (sort == .name ? (chip?.byName ?? []) : (chip?.byRecent ?? [])))
    }

    /// Per-source merged chip entries, cached across
    /// recomputes: keyed by source URL + content
    /// stamp + installed-set fingerprint, so only a
    /// source whose payload (or the installed set)
    /// changed pays its merge again. Bounded: the
    /// map is dropped wholesale past a small size —
    /// entries are cheap to rebuild and stale keys
    /// would otherwise accumulate per refresh.
    private final class LCSourceChipEntriesCache {
        static let shared = LCSourceChipEntriesCache()
        private let lock = NSLock()
        private var storage: [String: [FlatSourceApp]] = [:]

        func entries(for key: String) -> [FlatSourceApp]? {
            lock.lock()
            defer { lock.unlock() }
            return storage[key]
        }

        func store(_ entries: [FlatSourceApp], for key: String) {
            lock.lock()
            defer { lock.unlock() }
            if storage.count > 64 {
                storage.removeAll()
            }
            storage[key] = entries
        }
    }

    /// Entry computation for both list pages from one
    /// merge pass. The all-sources merge (sources
    /// hidden from "all" excluded) feeds 全部源 and
    /// the 更新 page; a picked source chip merges
    /// that source alone, hidden or not. Duplicate
    /// listings of one app merge into a single entry
    /// (see `AltStoreSourceApp.mergeIdentityKey`).
    /// Search filters within the current scope, then
    /// the 软件 list sorts by name or newest release
    /// date and the 更新 list keeps the newest-first
    /// order. Runs off the main thread; sort keys are
    /// computed once per entry (decorate-sort-
    /// undecorate), never inside a comparator.
    private static func computeEntries(
        items: [AltStoreSourcesViewModel.SourceItem],
        query: String,
        hiddenFromAll: Set<URL>,
        installed: [InstalledAppSnapshot],
        ignoredUpdates: [String: String]
    ) -> EntriesComputation {
        let shortDateFormatter = DateFormatter()
        shortDateFormatter.locale = Locale(identifier: "en_US_POSIX")
        shortDateFormatter.dateFormat = "MM-dd"
        let lowerQuery = query.lowercased()

        func matches(_ entry: FlatSourceApp) -> Bool {
            lowerQuery.isEmpty
                || entry.variants.contains { $0.app.searchHaystack.contains(lowerQuery) }
        }

        let index = InstalledIndex(installed: installed)

        func mergedEntries(for scopedItems: [AltStoreSourcesViewModel.SourceItem], respectHidden: Bool) -> [FlatSourceApp] {
            var allVariants: [LCSourceAppVariant] = []
            for item in scopedItems {
                guard let source = item.source,
                      !respectHidden || !hiddenFromAll.contains(item.url) else { continue }
                let displayName = LCSourceDisplayAlias.displayName(sourceName: source.name, url: item.url)
                for app in source.apps {
                    allVariants.append(LCSourceAppVariant(
                        app: app,
                        source: source,
                        sourceURL: item.url,
                        sourceDisplayName: displayName
                    ))
                }
            }
            // Layered identity grouping. Pass 1: real
            // bundle IDs group together. Pass 2: a
            // BID-less entry joins a BID group when
            // its strong name matches a member's and
            // developer or icon agrees. Pass 3: the
            // rest group by name+developer, else
            // name+icon, else stay unique — name
            // alone never merges, and different BIDs
            // never merge.
            var groups: [[LCSourceAppVariant]] = []
            var bidGroupIndex: [String: Int] = [:]
            var bidless: [LCSourceAppVariant] = []
            for variant in allVariants {
                if variant.app.hasSynthesizedBundleIdentifier {
                    bidless.append(variant)
                } else {
                    let key = variant.app.bundleIdentifier.lowercased()
                    if let groupIndex = bidGroupIndex[key] {
                        groups[groupIndex].append(variant)
                    } else {
                        bidGroupIndex[key] = groups.count
                        groups.append([variant])
                    }
                }
            }
            // Name-key index over the BID groups so a
            // BID-less variant only tests groups that
            // share its strong name — scanning every
            // group per variant made the aggregate
            // source's merge quadratic.
            var nameGroupIndex: [String: [Int]] = [:]
            for (groupIndex, group) in groups.enumerated() {
                for member in group where !member.app.strongNameKey.isEmpty {
                    nameGroupIndex[member.app.strongNameKey, default: []].append(groupIndex)
                }
            }
            var remaining: [LCSourceAppVariant] = []
            for variant in bidless {
                let app = variant.app
                var attached = false
                if !app.strongNameKey.isEmpty,
                   let candidates = nameGroupIndex[app.strongNameKey] {
                    for groupIndex in candidates {
                        let agrees = groups[groupIndex].contains { member in
                            member.app.strongNameKey == app.strongNameKey
                                && ((!app.strongDeveloperKey.isEmpty && member.app.strongDeveloperKey == app.strongDeveloperKey)
                                    || (!app.iconKey.isEmpty && member.app.iconKey == app.iconKey))
                        }
                        if agrees {
                            groups[groupIndex].append(variant)
                            attached = true
                            break
                        }
                    }
                }
                if !attached {
                    remaining.append(variant)
                }
            }
            var synGroupIndex: [String: Int] = [:]
            for variant in remaining {
                let key = variant.app.mergeIdentityKey
                if key.contains("|unique|") {
                    groups.append([variant])
                } else if let groupIndex = synGroupIndex[key] {
                    groups[groupIndex].append(variant)
                } else {
                    synGroupIndex[key] = groups.count
                    groups.append([variant])
                }
            }
            return groups.map {
                FlatSourceApp(
                    variants: $0,
                    shortDateFormatter: shortDateFormatter,
                    installVerdict: index.verdict(for: $0)
                )
            }
        }

        // Ignored marking runs as a post-pass over
        // merged entries, never inside the merge:
        // the chip entries cache below stays
        // ignore-agnostic, and toggling an ignore
        // only re-marks, never re-merges. An entry
        // is ignored when its guest's recorded
        // version is its target version or newer.
        func markingIgnored(_ entries: [FlatSourceApp]) -> [FlatSourceApp] {
            guard !ignoredUpdates.isEmpty else { return entries }
            return entries.map { entry in
                guard case .update(let guestBID) = entry.installVerdict,
                      LCIgnoredUpdatesStore.isIgnored(
                          bundleID: guestBID,
                          targetVersion: entry.targetVersion,
                          in: ignoredUpdates
                      ) else {
                    return entry
                }
                return entry.withIgnoredFlag(true)
            }
        }

        let allMerged = markingIgnored(mergedEntries(for: items, respectHidden: true))
        // One 更新 entry per installed guest: when
        // several merged entries still resolve to
        // the same guest (repacks the identity
        // layers could not merge), keep the one
        // whose install target is the highest
        // version (tie: newest release date). The
        // other sources' versions stay reachable
        // through the kept entry's 来源版本.
        var bestUpdateByGuest: [String: FlatSourceApp] = [:]
        var guestlessUpdates: [FlatSourceApp] = []
        for entry in allMerged {
            guard case .update(let guestBID) = entry.installVerdict else { continue }
            if let existing = bestUpdateByGuest[guestBID] {
                if Self.updateEntry(entry, beats: existing) {
                    bestUpdateByGuest[guestBID] = entry
                }
            } else {
                bestUpdateByGuest[guestBID] = entry
            }
        }
        // The display list keeps ignored entries
        // (muted, in the same order); counts,
        // 全部更新 and badges filter them out at
        // their read sites.
        let allUpdates = sortedByRecentUpdate(Array(bestUpdateByGuest.values) + guestlessUpdates)
        let updates = lowerQuery.isEmpty ? allUpdates : allUpdates.filter(matches)

        // Every chip's list in this same pass:
        // 全部源 from the all-sources merge, each
        // source chip from its own merge (hidden
        // sources included, as before). A chip tap
        // afterwards only swaps arrays.
        func chipEntries(for base: [FlatSourceApp]) -> ChipEntries {
            let filtered = lowerQuery.isEmpty ? base : base.filter(matches)
            return ChipEntries(
                byName: sortedByName(filtered),
                byRecent: sortedByRecentUpdate(filtered)
            )
        }
        var appsByChip: [String: ChipEntries] = ["all": chipEntries(for: allMerged)]
        var chipCounts: [String: Int] = ["all": allMerged.count]
        // Per-source chip lists are cached by the
        // source's content stamp + installed-set
        // fingerprint: when one source refreshes,
        // the other sources' chip lists are reused
        // instead of re-merged, so a slow source
        // landing never redoes the fast ones' work.
        let installedFingerprint = installed.map { "\($0.bundleIdentifier)|\($0.version)" }.joined(separator: ",")
        for item in items where item.source != nil {
            let cacheKey = "\(item.url.absoluteString)|\(item.contentStamp)|\(installedFingerprint.hashValue)"
            let merged: [FlatSourceApp]
            if let cached = LCSourceChipEntriesCache.shared.entries(for: cacheKey) {
                merged = cached
            } else {
                merged = mergedEntries(for: [item], respectHidden: false)
                LCSourceChipEntriesCache.shared.store(merged, for: cacheKey)
            }
            // The cache stored the unmarked merge;
            // marking happens per recompute so an
            // ignore toggle needs no cache eviction.
            appsByChip[item.url.absoluteString] = chipEntries(for: markingIgnored(merged))
            chipCounts[item.url.absoluteString] = merged.count
        }
        return EntriesComputation(
            appsByChip: appsByChip,
            chipCounts: chipCounts,
            updates: updates,
            allUpdates: allUpdates
        )
    }

    /// Whether `candidate` should represent a
    /// guest's update over `existing`: higher
    /// install-target version wins, then newer
    /// release date.
    private static func updateEntry(_ candidate: FlatSourceApp, beats existing: FlatSourceApp) -> Bool {
        func targetVersion(_ entry: FlatSourceApp) -> LCSourceVersionOrder.Parsed? {
            LCSourceAppVariant.installTarget(in: entry.variants)?.app.latestVersion.flatMap {
                LCSourceVersionOrder.parse(version: $0.version, buildVersion: $0.buildVersion)
            }
        }
        switch (targetVersion(candidate), targetVersion(existing)) {
        case let (left?, right?):
            let order = LCSourceVersionOrder.compare(left, right)
            if order != .orderedSame {
                return order == .orderedDescending
            }
        case (_?, nil):
            return true
        case (nil, _?):
            return false
        case (nil, nil):
            break
        }
        switch (candidate.latestReleaseDate, existing.latestReleaseDate) {
        case let (left?, right?): return left > right
        case (_?, nil): return true
        default: return false
        }
    }

    /// Name order; ties fall back to source name.
    /// Keys are computed once per entry instead of
    /// inside the comparator.
    private static func sortedByName(_ entries: [FlatSourceApp]) -> [FlatSourceApp] {
        entries
            .map { (key: $0.app.displayName.lowercased(), sourceKey: $0.sourceName.lowercased(), entry: $0) }
            .sorted {
                if $0.key != $1.key { return $0.key < $1.key }
                return $0.sourceKey < $1.sourceKey
            }
            .map { $0.entry }
    }

    /// Newest version date first; apps without a date
    /// go last, ties fall back to name order. Dates and
    /// name keys are computed once per entry: reading
    /// them inside the comparator re-scanned every
    /// app's versions on every comparison.
    private static func sortedByRecentUpdate(_ entries: [FlatSourceApp]) -> [FlatSourceApp] {
        entries
            .map { (date: $0.latestReleaseDate, nameKey: $0.app.name.lowercased(), entry: $0) }
            .sorted { lhs, rhs in
                switch (lhs.date, rhs.date) {
                case let (left?, right?):
                    if left != right { return left > right }
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                case (nil, nil):
                    break
                }
                return lhs.nameKey < rhs.nameKey
            }
            .map { $0.entry }
    }

    /// Installed-app matching for the 更新 page: the
    /// same merged-entry verdict the row button uses
    /// (`LCMergedInstallEvaluator`, against the
    /// install target's version), with the installed
    /// records' normalized forms computed once instead
    /// of per source app.
    private struct InstalledIndex {
        private let records: [LCInstalledAppRecord]

        init(installed: [InstalledAppSnapshot]) {
            self.records = installed.map { snapshot in
                LCInstalledAppRecord(
                    bundleIdentifier: snapshot.bundleIdentifier,
                    displayName: snapshot.displayName,
                    version: snapshot.version
                )
            }
        }

        /// The merged entry's verdict, with the launch
        /// target carried as a bundle identifier so
        /// the entry can hold it without holding the
        /// installed model itself.
        func verdict(for variants: [LCSourceAppVariant]) -> EntryInstallVerdict {
            switch LCMergedInstallEvaluator.verdict(variants: variants, installed: records) {
            case .install:
                return .install
            case .update(let index):
                return .update(bundleIdentifier: records[index].bundleIdentifier)
            case .open(let index):
                return .open(bundleIdentifier: records[index].bundleIdentifier)
            }
        }
    }

    // MARK: - Empty / loading states

    private var emptySourcesView: some View {
        VStack(spacing: 12) {
            Image(systemName: "link.badge.plus")
                .font(.system(size: 48))
                .foregroundColor(.secondary)
            Text("lc.sources.empty".loc)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    private var loadingView: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("lc.sources.loading".loc)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .padding()
    }

    private func sourceErrorView(item: AltStoreSourcesViewModel.SourceItem, error: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("lc.sources.section.error".loc)
                .font(.subheadline)
                .bold()
            Text(error)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button("lc.sources.refresh".loc) {
                Task { await viewModel.refreshSource(item) }
            }
            .font(.footnote)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 18)
                .fill(Color(uiColor: UIColor.secondarySystemBackground))
        )
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var noUpdatesView: some View {
        VStack(spacing: 8) {
            Text("lc.sources.noUpdates".loc)
                .foregroundStyle(.gray)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: 160, alignment: .center)
        .padding(.horizontal)
    }

    private var noAppsView: some View {
        VStack(spacing: 8) {
            Text("lc.sources.section.noApps".loc)
                .foregroundStyle(.gray)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: 160, alignment: .center)
        .padding(.horizontal)
    }

    private var isFiltering: Bool {
        !searchContext.debouncedQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - Source adding

    @MainActor
    private func handleAddSource(_ rawValue: String) async -> Bool {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let error = await viewModel.addSource(from: trimmed)
        if let error {
            errorMessage = error
            return false
        }
        return true
    }

    /// Batch add from the add-source sheet: adds each
    /// value in order and returns the ones that failed
    /// (invalid or already added), so the sheet can
    /// report the outcome in place instead of raising
    /// one alert per failure behind the sheet.
    @MainActor
    private func handleAddSources(_ rawValues: [String]) async -> [String] {
        var failed: [String] = []
        for rawValue in rawValues {
            let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if await viewModel.addSource(from: trimmed) != nil {
                failed.append(trimmed)
            }
        }
        return failed
    }

    // MARK: - Install state and actions

    private func installState(for app: AltStoreSourceApp) -> LCSourceInstallState {
        let state = sharedModel.sourceInstallState(
            bundleIdentifier: app.bundleIdentifier,
            name: app.name,
            latestVersion: app.latestVersion?.version
        )
        if case .install = state {
            // No installed app carries the declared bundle
            // identifier; the entry may still be installed under
            // a different identifier, so fall back to matching
            // by name before showing "install".
            return sharedModel.nameMatchedInstallState(
                name: app.name,
                latestVersion: app.latestVersion?.version
            )
        }
        return state
    }

    /// Install state for a merged entry, from the
    /// verdict precomputed at entry build (the same
    /// shared evaluator, run off the main thread):
    /// matching considers every variant's
    /// identifiers, but the version comparison runs
    /// against the install target (the
    /// highest-version installable variant) — the
    /// same listing the button installs — so 更新
    /// appears exactly when installing the target
    /// moves the installed copy forward. Only the
    /// launch target's model is resolved here, from
    /// the per-render lookup the list built once.
    private func installState(for entry: FlatSourceApp, installedByBID: [String: LCAppModel]) -> LCSourceInstallState {
        switch entry.installVerdict {
        case .install:
            return .install
        case .update(_):
            return .update
        case .open(let bundleIdentifier):
            if let model = installedByBID[bundleIdentifier] {
                return .open(model)
            }
            return .install
        }
    }

    /// Installed models by bundle identifier for
    /// verdict resolution, rebuilt in
    /// refreshFlatEntries into installedByBIDState.
    private func buildInstalledByBID() -> [String: LCAppModel] {
        var models: [String: LCAppModel] = [:]
        for model in sharedModel.apps + sharedModel.hiddenApps + sharedModel.arm32EmuApps {
            models[model.bundleIdentifier] = model
        }
        return models
    }

    private func installState(for selection: SourceAppDetailSelection) -> LCSourceInstallState {
        if selection.variants.isEmpty {
            return installState(for: selection.app)
        }
        return installState(forVariants: selection.variants)
    }

    private func installState(forVariants variants: [LCSourceAppVariant]) -> LCSourceInstallState {
        let models = sharedModel.apps + sharedModel.hiddenApps + sharedModel.arm32EmuApps
        let records = models.map { model in
            LCInstalledAppRecord(
                bundleIdentifier: model.bundleIdentifier,
                displayName: model.displayName,
                version: model.version
            )
        }
        switch LCMergedInstallEvaluator.verdict(variants: variants, installed: records) {
        case .install:
            return .install
        case .update(_):
            return .update
        case .open(let index):
            return .open(models[index])
        }
    }

    private func queuedInstall(for entry: FlatSourceApp) -> PendingInstall? {
        // The entry carries every variant version's
        // download identity precomputed, so this is
        // one scan of the (small) install queue
        // instead of a URL set rebuilt per variant
        // per render.
        sharedModel.installQueue.first { pending in
            if let downloadURL = pending.downloadURL, entry.downloadURLs.contains(downloadURL) {
                return true
            }
            if let jobId = pending.downloadJobId {
                return entry.downloadJobIDs.contains(jobId)
            }
            return false
        }
    }

    private func queuedInstall(for selection: SourceAppDetailSelection) -> PendingInstall? {
        if selection.variants.isEmpty {
            return queuedInstall(for: selection.app)
        }
        for variant in selection.variants {
            if let queued = queuedInstall(for: variant.app) {
                return queued
            }
        }
        return nil
    }

    /// The queued install for this app, if one is already
    /// downloading/installing: matched by download URL (the
    /// identity a queue entry carries) so any version's
    /// install shows its progress on the row.
    private func queuedInstall(for app: AltStoreSourceApp) -> PendingInstall? {
        let urls = Set(app.versions.map { $0.downloadURL })
        return sharedModel.installQueue.first { pending in
            if let downloadURL = pending.downloadURL, urls.contains(downloadURL) {
                return true
            }
            if let jobId = pending.downloadJobId {
                return urls.contains { LCDownloadEngine.jobId(for: $0) == jobId }
            }
            return false
        }
    }

    /// Lands the user on the 下载 page: pops any
    /// pushed detail, switches the segment, and
    /// refreshes the records so the just-queued
    /// download is already listed.
    private func navigateToDownloads() {
        selectedAppDetail = nil
        withAnimation {
            selectedPage = .downloads
        }
        reloadDownloadRecords()
    }

    /// Consumes a pending 软件源 → 下载 request
    /// (see SharedModel.showSourceDownloads). Runs
    /// on appear and on change, so the landing
    /// happens whether this view was already alive
    /// on the sources tab, alive on another tab, or
    /// not materialized at all when the install
    /// started.
    private func consumePendingDownloadsNavigation() {
        guard sharedModel.pendingShowDownloads else { return }
        sharedModel.pendingShowDownloads = false
        navigateToDownloads()
    }

    private func showQueuedInstall() {
        // Download/install progress lives on the
        // 下载 page, never the App tab.
        sharedModel.showSourceDownloads()
        consumePendingDownloadsNavigation()
    }

    private func openInstalled(_ model: LCAppModel) {
        model.launchFromHomeScreen { message in
            errorMessage = message
        }
    }

    /// Row/card install tap: reads the entry's
    /// precomputed chain and nothing else — no
    /// source/version resolution on the tap path.
    @MainActor
    private func install(entry: FlatSourceApp) {
        guard let downloadURL = entry.downloadChain.first?.url else {
            // Locked entries carry no download URL until
            // the device's UDID has an unlock code bound;
            // route to the source's unlock page.
            if let unlockURL = entry.source.unlockURL {
                UIApplication.shared.open(unlockURL)
            } else {
                errorMessage = "lc.sources.error.missingDownload".loc
            }
            return
        }
        var pending = PendingInstall(
            name: entry.app.name,
            iconURL: entry.app.iconURL,
            bundleId: entry.app.hasSynthesizedBundleIdentifier ? nil : entry.app.bundleIdentifier,
            phase: .downloading,
            downloadURL: downloadURL
        )
        pending.downloadChain = entry.downloadChain
        install(pending: pending)
    }

    /// Shared install entry point: the row button installs
    /// the latest version, the detail page can install any
    /// listed version. The install joins the shared queue
    /// (downloads run in parallel; installs run one at a
    /// time in order) before switching tabs, and the app
    /// list consumes it whenever it mounts or observes the
    /// change, so no request can be lost.
    @MainActor
    private func install(pending: PendingInstall) {
        enqueue(pending: pending)
        // Progress shows on 软件源 → 下载； the App
        // tab is never the install flow's home. The
        // request goes through the shared model
        // (tab switch + pending page request) and is
        // consumed here at once, so the landing
        // survives a detail-page pop in the same
        // transaction and a not-yet-materialized
        // sources view alike.
        sharedModel.showSourceDownloads()
        consumePendingDownloadsNavigation()
    }

    /// Queues an install without switching tabs (the
    /// 全部更新 batch switches once after queueing).
    /// The menu's install-mode choice is stamped onto
    /// the queued install, so the install step knows
    /// whether to ask before replacing an existing
    /// copy. Detail-page installs arrive here too,
    /// through `install(pending:)`.
    @MainActor
    private func enqueue(pending: PendingInstall) {
        var pending = pending
        pending.silentInstall = silentInstall
        pending.fromSource = true
        sharedModel.enqueueInstall(pending)
    }

    func handleURL(url : URL) {
        if url.host == "source" {
            if let components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                var sourceUrl : String? = nil
                for queryItem in components.queryItems ?? [] {
                    if queryItem.name == "url", let installUrl1 = queryItem.value {
                        sourceUrl = installUrl1
                    }
                }
                if let sourceUrl {
                    DataManager.shared.model.selectedTab = .sources
                    Task { await handleAddSource(sourceUrl) }
                }
            }
        }
    }
}

private struct ManageSourcesSheet: View {
    @ObservedObject var viewModel: AltStoreSourcesViewModel
    @Binding var isPresented: Bool
    /// Adds each value in order, returns the failed ones.
    let onAddBatch: ([String]) async -> [String]

    private enum AddMode: String, CaseIterable {
        case input
        case clipboard
    }

    @State private var addMode: AddMode = .input
    @State private var manualSourceValue = ""
    @State private var isAdding = false
    @State private var addResultText: String?
    @State private var clipboardURLs: [String] = []
    @State private var selectedClipboardURLs: Set<String> = []
    @State private var sourcePendingRemoval: AltStoreSourcesViewModel.SourceItem?
    @FocusState private var isManualFieldFocused: Bool
    @State private var currentUDID: String?
    @State private var udidDraft = ""
    @State private var udidCopied = false

    /// Fixed height for both add panes (editor/list
    /// area plus the add button), so the 输入 /
    /// 剪贴板 switch keeps the section height steady.
    private static let addPaneHeight: CGFloat = 164
    private static let addButtonHeight: CGFloat = 44

    /// Non-empty input lines, trimmed and de-duplicated
    /// in first-seen order: one source link per line.
    private var inputLines: [String] {
        var seen: Set<String> = []
        return manualSourceValue
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private var selectableClipboardURLs: [String] {
        clipboardURLs.filter { !isAlreadyAdded($0) }
    }

    private var allClipboardSelected: Bool {
        !selectableClipboardURLs.isEmpty
            && selectableClipboardURLs.allSatisfy { selectedClipboardURLs.contains($0) }
    }

    var body: some View {
        NavigationView {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        Picker("lc.sources.add.mode".loc, selection: $addMode) {
                            Text("lc.sources.add.mode.input".loc).tag(AddMode.input)
                            Text("lc.sources.add.mode.clipboard".loc).tag(AddMode.clipboard)
                        }
                        .pickerStyle(.segmented)

                        // Both panes share one fixed height
                        // so switching segments never jumps
                        // the layout; the clipboard list
                        // scrolls inside its share.
                        Group {
                            if addMode == .input {
                                inputContent
                            } else {
                                clipboardContent
                            }
                        }
                        .frame(height: Self.addPaneHeight)

                        if let addResultText {
                            Text(addResultText)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text("lc.sources.manage.manual".loc)
                } footer: {
                    Text("lc.sources.manage.manual.footer".loc)
                }
                Section {
                    if viewModel.sources.isEmpty {
                        Text("lc.sources.empty".loc)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(viewModel.sources, id: \.id) { item in
                            HStack(alignment: .top, spacing: 12) {
                                SourceIconView(url: resolvedIconURL(for: item), sourceURL: item.url, targetPointSize: 36)
                                    .frame(width: 36, height: 36)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.displayName)
                                        .bold()
                                    Text(item.url.absoluteString)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                }
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    sourcePendingRemoval = item
                                } label: {
                                    Label("lc.sources.removeSource".loc, systemImage: "trash")
                                }
                            }
                            .contextMenu {
                                Button(role: .destructive) {
                                    sourcePendingRemoval = item
                                } label: {
                                    Label("lc.common.remove".loc, systemImage: "trash")
                                }
                                Button {
                                    Task { await viewModel.refreshSource(item) }
                                } label: {
                                    Label("lc.sources.refresh".loc, systemImage: "arrow.clockwise")
                                }
                                Button {
                                    UIPasteboard.general.string = item.url.absoluteString
                                } label: {
                                    Label("lc.sources.copySourceURL".loc, systemImage: "doc.on.doc")
                                }
                            }
                        }
                    }
                } header: {
                    Text("lc.sources.manage.current".loc)
                }
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 8) {
                            Text(currentUDID ?? "lc.sources.udid.notDetected".loc)
                                .font(.footnote.monospaced())
                                .foregroundStyle(currentUDID == nil ? .secondary : .primary)
                                .textSelection(.enabled)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            if let currentUDID {
                                Button {
                                    UIPasteboard.general.string = currentUDID
                                    udidCopied = true
                                } label: {
                                    Text((udidCopied ? "lc.sources.udid.copied" : "lc.sources.udid.copy").loc)
                                        .font(.footnote)
                                }
                            }
                        }
                        TextField("lc.sources.udid.manualPlaceholder".loc, text: $udidDraft)
                            .textContentType(.none)
                            .autocapitalization(.none)
                            .disableAutocorrection(true)
                            .font(.footnote.monospaced())
                        HStack(spacing: 12) {
                            Button {
                                LCSourceDeviceUDID.setManual(udidDraft)
                                udidDraft = ""
                                currentUDID = LCSourceDeviceUDID.current()
                                Task { await viewModel.refreshAllSources(force: true) }
                            } label: {
                                Text("lc.sources.udid.save".loc)
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(udidDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                            Button {
                                LCSourceDeviceUDID.setManual("")
                                udidDraft = ""
                                currentUDID = LCSourceDeviceUDID.current()
                                Task { await viewModel.refreshAllSources(force: true) }
                            } label: {
                                Text("lc.sources.udid.clearManual".loc)
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text("lc.sources.udid.section".loc)
                } footer: {
                    Text("lc.sources.udid.footer".loc)
                }
            }
            .listStyle(.insetGrouped)
            .onAppear {
                currentUDID = LCSourceDeviceUDID.current()
                if addMode == .clipboard {
                    readClipboard()
                }
            }
            .onChange(of: addMode) { mode in
                addResultText = nil
                if mode == .clipboard {
                    readClipboard()
                }
            }
            .navigationTitle("lc.sources.addSource".loc)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("lc.common.close".loc) {
                        isPresented = false
                    }
                }
            }
        }
        .confirmationDialog(
            "lc.sources.removeConfirmation.title".loc,
            isPresented: Binding<Bool>(
                get: { sourcePendingRemoval != nil },
                set: { if !$0 { sourcePendingRemoval = nil } }
            ),
            presenting: sourcePendingRemoval
        ) { item in
            Button("lc.common.remove".loc, role: .destructive) {
                viewModel.removeSource(item)
                sourcePendingRemoval = nil
            }
            Button("lc.common.cancel".loc, role: .cancel) {
                sourcePendingRemoval = nil
            }
        } message: { item in
            Text("lc.sources.removeConfirmation.message %@".localizeWithFormat(item.displayName))
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    private func resolvedIconURL(for item: AltStoreSourcesViewModel.SourceItem) -> URL? {
        if let icon = item.primaryIconURL {
            return icon
        }
        if let existing = viewModel.sources.first(where: { $0.url == item.url }) {
            if let icon = existing.primaryIconURL {
                return icon
            }
        }
        return nil
    }

    // MARK: - Input mode

    /// Multi-line editor, about three lines tall; the
    /// requirements sit in light placeholder text until
    /// the user types.
    private var inputContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $manualSourceValue)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                    .focused($isManualFieldFocused)
                    .frame(maxHeight: .infinity)
                if manualSourceValue.isEmpty {
                    Text("lc.sources.add.input.placeholder".loc)
                        .foregroundStyle(.secondary)
                        .padding(.top, 8)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                }
            }

            Button {
                attemptInputAdd()
            } label: {
                if isAdding {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .frame(height: Self.addButtonHeight)
                } else {
                    Text("lc.sources.addSource".loc)
                        .frame(maxWidth: .infinity)
                        .frame(height: Self.addButtonHeight)
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(inputLines.isEmpty || isAdding)
        }
    }

    private func attemptInputAdd() {
        let lines = inputLines
        guard !lines.isEmpty, !isAdding else { return }
        isAdding = true
        addResultText = nil
        Task {
            let failed = await onAddBatch(lines)
            addResultText = batchResultText(total: lines.count, failed: failed.count)
            if failed.isEmpty {
                manualSourceValue = ""
                isManualFieldFocused = false
            } else {
                // Keep only the lines that did not go
                // through, so they can be fixed in place.
                manualSourceValue = failed.joined(separator: "\n")
            }
            isAdding = false
        }
    }

    // MARK: - Clipboard mode

    private var clipboardContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("lc.sources.add.clipboard.detected %@".localizeWithFormat("\(clipboardURLs.count)"))
                    .font(.subheadline)
                Spacer()
                Button {
                    readClipboard()
                } label: {
                    Label("lc.sources.add.clipboard.refresh".loc, systemImage: "arrow.clockwise")
                        .font(.subheadline)
                }
                .disabled(isAdding)
                if !selectableClipboardURLs.isEmpty {
                    Button(allClipboardSelected
                        ? "lc.sources.add.clipboard.selectNone".loc
                        : "lc.sources.add.clipboard.selectAll".loc) {
                        if allClipboardSelected {
                            selectedClipboardURLs = []
                        } else {
                            selectedClipboardURLs = Set(selectableClipboardURLs)
                        }
                    }
                    .font(.subheadline)
                    .disabled(isAdding)
                }
            }

            if clipboardURLs.isEmpty {
                Text("lc.sources.add.clipboard.empty".loc)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(clipboardURLs, id: \.self) { urlString in
                            clipboardRow(urlString)
                            if urlString != clipboardURLs.last {
                                Divider()
                            }
                        }
                    }
                }
                .frame(maxHeight: .infinity)
            }

            Button {
                attemptClipboardAdd()
            } label: {
                if isAdding {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .frame(height: Self.addButtonHeight)
                } else {
                    Text("lc.sources.add.clipboard.addSelected %@".localizeWithFormat("\(selectedClipboardURLs.count)"))
                        .frame(maxWidth: .infinity)
                        .frame(height: Self.addButtonHeight)
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(selectedClipboardURLs.isEmpty || isAdding)
        }
    }

    private func clipboardRow(_ urlString: String) -> some View {
        let alreadyAdded = isAlreadyAdded(urlString)
        let selected = selectedClipboardURLs.contains(urlString)
        return Button {
            guard !alreadyAdded, !isAdding else { return }
            if selected {
                selectedClipboardURLs.remove(urlString)
            } else {
                selectedClipboardURLs.insert(urlString)
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: alreadyAdded
                    ? "checkmark.circle"
                    : (selected ? "checkmark.circle.fill" : "circle"))
                    .foregroundColor(alreadyAdded || !selected ? Color.secondary : Color.accentColor)
                Text(urlString)
                    .font(.footnote)
                    .foregroundStyle(alreadyAdded ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                if alreadyAdded {
                    Text("lc.sources.add.clipboard.alreadyAdded".loc)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(alreadyAdded || isAdding)
    }

    private func attemptClipboardAdd() {
        let values = clipboardURLs.filter { selectedClipboardURLs.contains($0) }
        guard !values.isEmpty, !isAdding else { return }
        isAdding = true
        addResultText = nil
        Task {
            let failed = await onAddBatch(values)
            addResultText = batchResultText(total: values.count, failed: failed.count)
            // Added sources now read as already added;
            // keep the failures selected for a retry.
            selectedClipboardURLs = Set(failed)
            isAdding = false
        }
    }

    /// Reads the pasteboard and extracts source URLs:
    /// http(s) links in the text, de-duplicated in
    /// first-seen order, with sentence punctuation
    /// trimmed off the end. Everything not already
    /// added starts out selected.
    private func readClipboard() {
        let text = UIPasteboard.general.string ?? ""
        clipboardURLs = Self.extractSourceURLs(from: text)
        selectedClipboardURLs = Set(selectableClipboardURLs)
    }

    private static func extractSourceURLs(from text: String) -> [String] {
        guard let regex = try? NSRegularExpression(
            pattern: #"https?://[^\s<>"'\)\]]+"#,
            options: [.caseInsensitive]
        ) else {
            return []
        }
        let trailingPunctuation = CharacterSet(charactersIn: ".,;:!?。，；：！？、")
        var seen: Set<String> = []
        var results: [String] = []
        let range = NSRange(text.startIndex..., in: text)
        for match in regex.matches(in: text, range: range) {
            guard let matchRange = Range(match.range, in: text) else { continue }
            var candidate = String(text[matchRange])
            while let last = candidate.unicodeScalars.last,
                  trailingPunctuation.contains(last) {
                candidate.removeLast()
            }
            // A bare scheme with no host is not a
            // source link.
            guard let url = URL(string: candidate), url.host != nil,
                  seen.insert(candidate).inserted else {
                continue
            }
            results.append(candidate)
        }
        return results
    }

    private func isAlreadyAdded(_ urlString: String) -> Bool {
        viewModel.sources.contains { item in
            item.url.absoluteString == urlString
                || item.url.absoluteString == "https://\(urlString)"
        }
    }

    private func batchResultText(total: Int, failed: Int) -> String {
        if failed == 0 {
            return "lc.sources.add.batch.added %@".localizeWithFormat("\(total)")
        }
        return "lc.sources.add.batch.partial %@ %@".localizeWithFormat("\(total - failed)", "\(failed)")
    }
}

/// Colors for one grid card, derived from a single
/// base color (the declared tint, or the icon's
/// extracted average): a deep background, a brighter
/// install button, and readable text on both.
private struct LCSourceCardColors: Equatable {
    let background: Color
    let button: Color
    let foreground: Color
    let secondary: Color

    /// Native card colors while dynamic colors are
    /// off or no base color is known yet.
    static let fallback = LCSourceCardColors(
        background: Color(uiColor: .secondarySystemBackground),
        button: Color(uiColor: .tertiarySystemFill),
        foreground: .primary,
        secondary: .secondary
    )

    static func derive(from base: UIColor) -> LCSourceCardColors {
        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        var brightness: CGFloat = 0
        var alpha: CGFloat = 0
        guard base.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha) else {
            return fallback
        }
        if saturation < 0.08 {
            // A gray base has no usable hue; keep the
            // card neutral instead of tinting it.
            return LCSourceCardColors(
                background: Color(uiColor: UIColor(white: 0.24, alpha: 1)),
                button: Color(uiColor: UIColor(white: 0.45, alpha: 1)),
                foreground: .white,
                secondary: .white.opacity(0.75)
            )
        }
        let background = UIColor(
            hue: hue,
            saturation: min(max(saturation, 0.5), 0.85),
            brightness: min(max(brightness, 0.30), 0.46),
            alpha: 1
        )
        let button = UIColor(
            hue: hue,
            saturation: min(max(saturation, 0.55), 0.9),
            brightness: min(max(brightness, 0.72), 0.92),
            alpha: 1
        )
        return LCSourceCardColors(
            background: Color(uiColor: background),
            button: Color(uiColor: button),
            foreground: .white,
            secondary: .white.opacity(0.78)
        )
    }
}

/// Extracted card colors per icon URL, computed off
/// the main thread and cached: averaging an icon's
/// pixels per card render used to cost frames while
/// scrolling the grid. Icons that fail to load or
/// average out are negatively cached so scrolling
/// never retries them in a loop.
private actor LCSourceCardColorCache {
    static let shared = LCSourceCardColorCache()

    private var cache: [String: LCSourceCardColors] = [:]
    private var negative: Set<String> = []

    func colors(iconURL: URL) async -> LCSourceCardColors? {
        let key = iconURL.absoluteString
        if let hit = cache[key] {
            return hit
        }
        if negative.contains(key) {
            return nil
        }
        guard let image = await LCSourceIconCache.shared.image(for: iconURL) else {
            noteNegative(key)
            return nil
        }
        let colors = await Task.detached(priority: .utility) {
            Self.extractColors(from: image)
        }.value
        if let colors {
            if cache.count > 3000 {
                cache.removeAll()
            }
            cache[key] = colors
        } else {
            noteNegative(key)
        }
        return colors
    }

    /// The negative set is capped like the cache
    /// itself: a session scrolling a huge source
    /// must not accumulate one entry per dead icon
    /// forever.
    private func noteNegative(_ key: String) {
        if negative.count > 3000 {
            negative.removeAll()
        }
        negative.insert(key)
    }

    /// Average color of the icon's saturated pixels:
    /// the icon is drawn into a 16x16 bitmap and
    /// near-white / near-black pixels (icon padding,
    /// glyphs) are skipped when enough colored pixels
    /// remain, so a white-backed icon still yields
    /// its brand color instead of a washed-out gray.
    private nonisolated static func extractColors(from image: UIImage) -> LCSourceCardColors? {
        let side = 16
        let bytesPerPixel = 4
        var pixels = [UInt8](repeating: 0, count: side * side * bytesPerPixel)
        guard let context = CGContext(
            data: &pixels,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side * bytesPerPixel,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let cgImage = image.cgImage else {
            return nil
        }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))

        var sums: [(r: Double, g: Double, b: Double, n: Double)] = [(0, 0, 0, 0), (0, 0, 0, 0)]
        for index in 0..<(side * side) {
            let offset = index * bytesPerPixel
            let alpha = Double(pixels[offset + 3]) / 255
            guard alpha > 0.6 else { continue }
            let r = Double(pixels[offset]) / 255 / alpha
            let g = Double(pixels[offset + 1]) / 255 / alpha
            let b = Double(pixels[offset + 2]) / 255 / alpha
            sums[0].r += r; sums[0].g += g; sums[0].b += b; sums[0].n += 1
            let isNearWhite = r > 0.92 && g > 0.92 && b > 0.92
            let isNearBlack = r < 0.08 && g < 0.08 && b < 0.08
            if !isNearWhite && !isNearBlack {
                sums[1].r += r; sums[1].g += g; sums[1].b += b; sums[1].n += 1
            }
        }
        let chosen = sums[1].n >= max(8, sums[0].n * 0.2) ? sums[1] : sums[0]
        guard chosen.n > 0 else { return nil }
        let base = UIColor(
            red: CGFloat(min(chosen.r / chosen.n, 1)),
            green: CGFloat(min(chosen.g / chosen.n, 1)),
            blue: CGFloat(min(chosen.b / chosen.n, 1)),
            alpha: 1
        )
        return LCSourceCardColors.derive(from: base)
    }
}


/// The one card every sources page renders, in
/// both display modes: 软件, 更新 and 下载 all
/// feed their own texts into these two shapes —
/// the half-width grid card and the full-width
/// banner row — so the three pages can never drift
/// apart visually again. Icon-tinted background
/// (declared tint first, else the icon's extracted
/// colors, native colors while dynamic colors are
/// off), icon at the left, name / version·size /
/// intro / source lines, and the install capsule
/// (full-width at the grid card's bottom, fixed
/// width at the banner row's right). The download
/// page adds its trash button (top-right on the
/// grid card, beside the capsule on the banner
/// row); source cards pass none. All strings
/// arrive precomputed; a render is layout only.
private struct LCUnifiedGridCard: View {
    let colorKey: String
    let iconURL: URL?
    var sourceURL: URL? = nil
    let name: String
    var betaBadge: Bool = false
    var lockedBadge: Bool = false
    let versionSizeText: String
    let introText: String
    var introIsError: Bool = false
    let sourceLineText: String
    var declaredColors: LCSourceCardColors? = nil
    var capsuleQueued: PendingInstall? = nil
    let capsuleTitle: String
    var capsuleLocked: Bool = false
    let onCapsuleTap: () -> Void
    var onCapsuleRetry: (() -> Void)? = nil
    var onSelect: (() -> Void)? = nil
    var onDelete: (() -> Void)? = nil
    var deleteDisabled: Bool = false

    @AppStorage("dynamicColors", store: LCUtils.appGroupUserDefault) private var dynamicColors = true
    /// Extracted colors tagged with their card, so a
    /// recycled card never paints the previous
    /// app's colors while its own extraction runs.
    @State private var extracted: (key: String, colors: LCSourceCardColors)?

    private var extractedColors: LCSourceCardColors? {
        extracted?.key == colorKey ? extracted?.colors : nil
    }

    private var colors: LCSourceCardColors {
        guard dynamicColors else { return .fallback }
        if let declaredColors {
            return declaredColors
        }
        return extractedColors ?? .fallback
    }

    private var hasDeclaredTint: Bool {
        declaredColors != nil
    }

    private var buttonColor: Color {
        if capsuleLocked {
            return Color.gray
        }
        return colors.button
    }

    private var buttonTextColor: Color {
        // The fallback button fill is a light system
        // gray: accent text on it, white on a dynamic
        // color (and on the locked gray).
        if dynamicColors && (hasDeclaredTint || extractedColors != nil) {
            return .white
        }
        return capsuleLocked ? .white : .accentColor
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let onSelect {
                Button(action: onSelect) {
                    headerContent
                }
                .buttonStyle(.plain)
            } else {
                headerContent
            }
            Spacer(minLength: 0)
            LCInstallCapsule(
                queued: capsuleQueued,
                title: capsuleTitle,
                fillColor: buttonColor,
                textColor: buttonTextColor,
                onTap: onCapsuleTap,
                onRetry: onCapsuleRetry
            )
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .frame(height: 150)
        .background(colors.background, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(alignment: .topTrailing) {
            if let onDelete {
                Button {
                    onDelete()
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(deleteDisabled ? colors.secondary.opacity(0.45) : Color.red)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .disabled(deleteDisabled)
                .padding(6)
            }
        }
        .task(id: "\(colorKey)-\(dynamicColors)") {
            guard dynamicColors, !hasDeclaredTint, let iconURL else { return }
            if let colors = await LCSourceCardColorCache.shared.colors(iconURL: iconURL) {
                extracted = (key: colorKey, colors: colors)
            }
        }
    }

    private var headerContent: some View {
        HStack(alignment: .top, spacing: 10) {
            SourceIconView(url: iconURL, sourceURL: sourceURL, targetPointSize: 52)
                .frame(width: 52, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(name)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(colors.foreground)
                        .lineLimit(1)
                    if betaBadge {
                        Text("lc.sources.badge.beta".loc.uppercased())
                            .font(.system(size: 9, weight: .heavy))
                            .foregroundColor(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.orange))
                    }
                    if lockedBadge {
                        Text("lc.sources.badge.locked".loc)
                            .font(.system(size: 9, weight: .heavy))
                            .foregroundColor(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.gray))
                    }
                }
                if !versionSizeText.isEmpty {
                    Text(versionSizeText)
                        .font(.system(size: 12))
                        .foregroundStyle(colors.secondary)
                        .lineLimit(1)
                }
                if !introText.isEmpty {
                    Text(introText)
                        .font(.system(size: 12))
                        .foregroundStyle(introIsError ? colors.foreground : colors.secondary)
                        .lineLimit(1)
                }
                if !sourceLineText.isEmpty {
                    Text(sourceLineText)
                        .font(.system(size: 11))
                        .foregroundStyle(colors.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.trailing, onDelete != nil ? 26 : 0)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
    }
}

extension LCUnifiedGridCard: Equatable {
    static func == (lhs: LCUnifiedGridCard, rhs: LCUnifiedGridCard) -> Bool {
        lhs.colorKey == rhs.colorKey
            && lhs.iconURL == rhs.iconURL
            && lhs.name == rhs.name
            && lhs.betaBadge == rhs.betaBadge
            && lhs.lockedBadge == rhs.lockedBadge
            && lhs.versionSizeText == rhs.versionSizeText
            && lhs.introText == rhs.introText
            && lhs.introIsError == rhs.introIsError
            && lhs.sourceLineText == rhs.sourceLineText
            && lhs.declaredColors == rhs.declaredColors
            && lhs.capsuleTitle == rhs.capsuleTitle
            && lhs.capsuleLocked == rhs.capsuleLocked
            && lhs.deleteDisabled == rhs.deleteDisabled
            && lhs.dynamicColors == rhs.dynamicColors
            && lcQueuedSignature(lhs.capsuleQueued) == lcQueuedSignature(rhs.capsuleQueued)
    }
}

/// Banner-mode counterpart of LCUnifiedGridCard:
/// full-width row, icon + name/metadata/subtitle,
/// fixed-width capsule at the right (trash beside
/// it on the download page). Tint resolution
/// matches the grid card's: declared tint first,
/// else the icon's extracted colors.
private struct LCUnifiedBannerRow: View {
    let colorKey: String
    let iconURL: URL?
    var sourceURL: URL? = nil
    let name: String
    var betaBadge: Bool = false
    var lockedBadge: Bool = false
    let metadataText: String
    let subtitleText: String
    var subtitleIsError: Bool = false
    var declaredTint: Color? = nil
    var capsuleQueued: PendingInstall? = nil
    let capsuleTitle: String
    var capsuleLocked: Bool = false
    let onCapsuleTap: () -> Void
    var onCapsuleRetry: (() -> Void)? = nil
    var onSelect: (() -> Void)? = nil
    var onDelete: (() -> Void)? = nil
    var deleteDisabled: Bool = false

    @AppStorage("dynamicColors", store: LCUtils.appGroupUserDefault) private var dynamicColors = true
    @State private var extracted: (key: String, colors: LCSourceCardColors)?

    private var extractedColors: LCSourceCardColors? {
        extracted?.key == colorKey ? extracted?.colors : nil
    }

    private var primaryColor: Color? {
        guard dynamicColors else { return nil }
        if let declaredTint {
            return declaredTint
        }
        return extractedColors?.button
    }

    private var textColor: Color {
        guard let primaryColor else { return .secondary }
        return primaryColor.readableTextColor()
    }

    private var backgroundColor: Color {
        guard let primaryColor else {
            return Color(uiColor: .secondarySystemBackground)
        }
        return primaryColor.opacity(0.5)
    }

    var body: some View {
        HStack {
            if let onSelect {
                Button(action: onSelect) {
                    headerContent
                }
                .buttonStyle(.plain)
            } else {
                headerContent
            }
            LCInstallCapsule(
                queued: capsuleQueued,
                title: capsuleTitle,
                fillColor: capsuleLocked ? Color.gray : (primaryColor ?? Color(uiColor: .tertiarySystemFill)),
                textColor: primaryColor == nil ? .accentColor : .white,
                height: 32,
                font: .system(size: 13, weight: .semibold),
                onTap: onCapsuleTap,
                onRetry: onCapsuleRetry
            )
            .frame(width: 96)
            if let onDelete {
                Button {
                    onDelete()
                } label: {
                    Image(systemName: "trash")
                        .font(.subheadline)
                        .foregroundStyle(deleteDisabled ? Color.secondary : Color.red)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .disabled(deleteDisabled)
            }
        }
        .padding()
        .frame(height: 88)
        .background {
            RoundedRectangle(cornerSize: CGSize(width: 22, height: 22))
                .fill(backgroundColor)
        }
        .task(id: "\(colorKey)-\(dynamicColors)") {
            guard dynamicColors, declaredTint == nil, let iconURL else { return }
            if let colors = await LCSourceCardColorCache.shared.colors(iconURL: iconURL) {
                extracted = (key: colorKey, colors: colors)
            }
        }
    }

    private var headerContent: some View {
        HStack(alignment: .center, spacing: 12) {
            SourceIconView(url: iconURL, sourceURL: sourceURL, targetPointSize: 60)
                .frame(width: 60, height: 60)
                .clipShape(RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(name)
                        .font(.system(size: 16)).bold()
                        .lineLimit(1)
                    if betaBadge {
                        Text("lc.sources.badge.beta".loc.uppercased())
                            .font(.system(size: 9, weight: .heavy))
                            .foregroundColor(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.orange))
                    }
                    if lockedBadge {
                        Text("lc.sources.badge.locked".loc)
                            .font(.system(size: 9, weight: .heavy))
                            .foregroundColor(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.gray))
                    }
                }
                Text(metadataText)
                    .font(.system(size: 12))
                    .foregroundColor(textColor)
                    .lineLimit(1)
                if !subtitleText.isEmpty {
                    Text(subtitleText)
                        .font(.system(size: 11))
                        .foregroundColor(subtitleIsError ? Color.red : textColor)
                        .lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

extension LCUnifiedBannerRow: Equatable {
    static func == (lhs: LCUnifiedBannerRow, rhs: LCUnifiedBannerRow) -> Bool {
        lhs.colorKey == rhs.colorKey
            && lhs.iconURL == rhs.iconURL
            && lhs.name == rhs.name
            && lhs.betaBadge == rhs.betaBadge
            && lhs.lockedBadge == rhs.lockedBadge
            && lhs.metadataText == rhs.metadataText
            && lhs.subtitleText == rhs.subtitleText
            && lhs.subtitleIsError == rhs.subtitleIsError
            && lhs.declaredTint == rhs.declaredTint
            && lhs.capsuleTitle == rhs.capsuleTitle
            && lhs.capsuleLocked == rhs.capsuleLocked
            && lhs.deleteDisabled == rhs.deleteDisabled
            && lhs.dynamicColors == rhs.dynamicColors
            && lcQueuedSignature(lhs.capsuleQueued) == lcQueuedSignature(rhs.capsuleQueued)
    }
}

/// 列表显示 card for a source entry: feeds the
/// entry's precomputed texts into the unified
/// grid card every sources page shares.
private struct LCSourceAppGridCard: View {
    let app: AltStoreSourceApp
    let source: AltStoreSource
    var sourceURL: URL? = nil
    /// "来源 · MM-dd", precomputed at entry build.
    var sourceLineText: String = ""
    /// Declared-tint colors, precomputed at entry
    /// build; nil falls back to extracted icon colors.
    var declaredColors: LCSourceCardColors? = nil
    let installState: LCSourceInstallState
    var queuedInstall: PendingInstall? = nil
    let installAction: (AltStoreSourceApp) -> Void
    let openAction: (LCAppModel) -> Void
    var onShowQueued: () -> Void = {}
    let onSelect: () -> Void
    /// This entry's update is ignored: the capsule
    /// reads 已忽略， muted, and does nothing.
    var isIgnored: Bool = false
    /// The install target's download link, for
    /// the long-press 复制链接 item.
    var downloadURL: URL? = nil
    var onToggleIgnore: (() -> Void)? = nil

    @AppStorage("dynamicColors", store: LCUtils.appGroupUserDefault) private var dynamicColors = true

    private var actionTitle: String {
        switch installState {
        case .install:
            return "lc.common.install".loc
        case .update:
            return "lc.common.update".loc
        case .open:
            return "lc.common.open".loc
        }
    }

    private var isUpdateState: Bool {
        if case .update = installState { return true }
        return false
    }

    private var ignoredActive: Bool {
        isIgnored && isUpdateState
    }

    var body: some View {
        let card = LCUnifiedGridCard(
            colorKey: app.id.uuidString,
            iconURL: app.iconURL,
            sourceURL: sourceURL,
            name: app.displayName,
            betaBadge: app.isBeta,
            lockedBadge: !app.isInstallable,
            versionSizeText: app.versionSizeText,
            introText: app.cardIntroText,
            sourceLineText: sourceLineText,
            declaredColors: declaredColors,
            capsuleQueued: queuedInstall,
            capsuleTitle: ignoredActive
                ? "lc.sources.ignored".loc
                : (app.isInstallable ? actionTitle : "lc.sources.action.locked".loc),
            capsuleLocked: !app.isInstallable || ignoredActive,
            onCapsuleTap: {
                if queuedInstall != nil {
                    onShowQueued()
                } else if ignoredActive {
                    // Ignored update: the capsule is a
                    // muted status, not an action;
                    // long-press 取消忽略 re-enables it.
                } else if case .open(let model) = installState {
                    openAction(model)
                } else {
                    installAction(app)
                }
            },
            onCapsuleRetry: {
                if let queuedInstall {
                    DataManager.shared.model.retryInstall(id: queuedInstall.id)
                }
            },
            onSelect: onSelect
        )
        .equatable()
        // The menu sits outside the unified card's
        // equatable gate (a ModifiedContent cannot
        // be .equatable()) but inside this wrapper,
        // whose == carries isIgnored/downloadURL —
        // so the menu content is always current.
        // No download link (locked listing) means
        // no menu at all.
        if downloadURL != nil {
            card.contextMenu {
                lcSourceCardMenuItems(
                    downloadURL: downloadURL,
                    isUpdate: isUpdateState,
                    isIgnored: isIgnored,
                    onToggleIgnore: onToggleIgnore
                )
            }
        } else {
            card
        }
    }
}

/// Long-press menu shared by the source cards:
/// copy the install target's download link, and
/// for updates ignore/unignore the target
/// version. The ignore item needs a download
/// link: without one there is no target version
/// to record (locked listing).
@ViewBuilder
private func lcSourceCardMenuItems(
    downloadURL: URL?,
    isUpdate: Bool,
    isIgnored: Bool,
    onToggleIgnore: (() -> Void)?
) -> some View {
    if let downloadURL {
        Button {
            UIPasteboard.general.string = downloadURL.absoluteString
        } label: {
            Label("lc.sources.copyDownloadLink".loc, systemImage: "doc.on.doc")
        }
    }
    if isUpdate, downloadURL != nil, let onToggleIgnore {
        Divider()
        Button {
            onToggleIgnore()
        } label: {
            Label(
                isIgnored ? "lc.sources.unignoreUpdate".loc : "lc.sources.ignoreUpdate".loc,
                systemImage: isIgnored ? "bell" : "bell.slash"
            )
        }
    }
}

/// Render-relevant equality for the list cells: the
/// parent view re-evaluates on every publish (source
/// landings, install-queue progress ticks), and
/// without this every visible card's body re-ran —
/// text layout included — on each tick. The app's
/// content-derived id covers listing changes; the
/// signatures cover the button state. Extracted
/// colors live in @State, whose changes still
/// invalidate the card on their own.
private func lcInstallStateSignature(_ state: LCSourceInstallState) -> String {
    switch state {
    case .install: return "i"
    case .update: return "u"
    case .open(let model): return "o:\(model.bundleIdentifier)"
    }
}

private func lcQueuedSignature(_ queued: PendingInstall?) -> String {
    guard let queued else { return "-" }
    if queued.isFailed { return "f" }
    switch queued.phase {
    case .downloading:
        return "d:\(Int(queued.downloadProgress * 100)):\(queued.currentSourceName ?? "")"
    case .installing:
        return "s:\(Int(queued.installProgress * 100)):\(queued.installStage == .signing ? 1 : 0)"
    case .awaitingChoice:
        return "w"
    }
}

extension LCSourceAppGridCard: Equatable {
    static func == (lhs: LCSourceAppGridCard, rhs: LCSourceAppGridCard) -> Bool {
        lhs.app.id == rhs.app.id
            && lhs.sourceLineText == rhs.sourceLineText
            && lhs.declaredColors == rhs.declaredColors
            && lhs.dynamicColors == rhs.dynamicColors
            && lhs.isIgnored == rhs.isIgnored
            && lhs.downloadURL == rhs.downloadURL
            && lcInstallStateSignature(lhs.installState) == lcInstallStateSignature(rhs.installState)
            && lcQueuedSignature(lhs.queuedInstall) == lcQueuedSignature(rhs.queuedInstall)
    }
}

extension LCSourceAppBanner: Equatable {
    static func == (lhs: LCSourceAppBanner, rhs: LCSourceAppBanner) -> Bool {
        lhs.app.id == rhs.app.id
            && lhs.dynamicColors == rhs.dynamicColors
            && lhs.isIgnored == rhs.isIgnored
            && lhs.downloadURL == rhs.downloadURL
            && lcInstallStateSignature(lhs.installState) == lcInstallStateSignature(rhs.installState)
            && lcQueuedSignature(lhs.queuedInstall) == lcQueuedSignature(rhs.queuedInstall)
    }
}

private struct LCSourceAppBanner: View {
    let app: AltStoreSourceApp
    let source: AltStoreSource
    var sourceURL: URL? = nil
    let installState: LCSourceInstallState
    var queuedInstall: PendingInstall? = nil
    let installAction: (AltStoreSourceApp) -> Void
    let openAction: (LCAppModel) -> Void
    var onShowQueued: () -> Void = {}
    let onSelect: () -> Void
    /// This entry's update is ignored: the capsule
    /// reads 已忽略， muted, and does nothing.
    var isIgnored: Bool = false
    /// The install target's download link, for
    /// the long-press 复制链接 item.
    var downloadURL: URL? = nil
    var onToggleIgnore: (() -> Void)? = nil

    @AppStorage("dynamicColors", store: LCUtils.appGroupUserDefault) private var dynamicColors = true

    private var actionTitle: String {
        switch installState {
        case .install:
            return "lc.common.install".loc
        case .update:
            return "lc.common.update".loc
        case .open:
            return "lc.common.open".loc
        }
    }

    private var isUpdateState: Bool {
        if case .update = installState { return true }
        return false
    }

    private var ignoredActive: Bool {
        isIgnored && isUpdateState
    }

    init(
        app: AltStoreSourceApp,
        source: AltStoreSource,
        sourceURL: URL? = nil,
        installState: LCSourceInstallState,
        queuedInstall: PendingInstall? = nil,
        installAction: @escaping (AltStoreSourceApp) -> Void,
        openAction: @escaping (LCAppModel) -> Void,
        onShowQueued: @escaping () -> Void = {},
        onSelect: @escaping () -> Void,
        isIgnored: Bool = false,
        downloadURL: URL? = nil,
        onToggleIgnore: (() -> Void)? = nil
    ) {
        self.app = app
        self.source = source
        self.sourceURL = sourceURL
        self.installState = installState
        self.queuedInstall = queuedInstall
        self.installAction = installAction
        self.openAction = openAction
        self.onShowQueued = onShowQueued
        self.onSelect = onSelect
        self.isIgnored = isIgnored
        self.downloadURL = downloadURL
        self.onToggleIgnore = onToggleIgnore
    }

    var body: some View {
        let card = LCUnifiedBannerRow(
            colorKey: app.id.uuidString,
            iconURL: app.iconURL,
            sourceURL: sourceURL,
            name: app.displayName,
            betaBadge: app.isBeta,
            lockedBadge: !app.isInstallable,
            metadataText: app.bannerMetadataText,
            subtitleText: app.bannerSubtitleText,
            declaredTint: app.tintColor ?? source.tintColor,
            capsuleQueued: queuedInstall,
            capsuleTitle: ignoredActive
                ? "lc.sources.ignored".loc
                : (app.isInstallable ? actionTitle : "lc.sources.action.locked".loc),
            capsuleLocked: !app.isInstallable || ignoredActive,
            onCapsuleTap: {
                if queuedInstall != nil {
                    onShowQueued()
                } else if ignoredActive {
                    // Ignored update: the capsule is a
                    // muted status, not an action;
                    // long-press 取消忽略 re-enables it.
                } else if case .open(let model) = installState {
                    openAction(model)
                } else {
                    installAction(app)
                }
            },
            onCapsuleRetry: {
                if let queuedInstall {
                    DataManager.shared.model.retryInstall(id: queuedInstall.id)
                }
            },
            onSelect: onSelect
        )
        .equatable()
        // Same placement as the grid card: outside
        // the unified row's equatable gate, inside
        // this wrapper whose == carries
        // isIgnored/downloadURL. No download link
        // (locked listing) means no menu.
        if downloadURL != nil {
            card.contextMenu {
                lcSourceCardMenuItems(
                    downloadURL: downloadURL,
                    isUpdate: isUpdateState,
                    isIgnored: isIgnored,
                    onToggleIgnore: onToggleIgnore
                )
            }
        } else {
            card
        }
    }
}

/// A source app's icon, served by LCSourceIconCache (memory
/// over disk, stale-while-revalidate) instead of AsyncImage,
/// whose session cache kept dropping icons and leaving rows
/// blank. The image renders plain: no overlay, no tint.
///
/// The load state lives in an ObservableObject, not in
/// view @State: chips and cards sit inside Button labels,
/// where a label subview's own @State change does not
/// reliably re-render the label — a chip created before
/// its icon landed stayed on the placeholder forever
/// (chips never recycle, so nothing re-triggered the
/// load). Object observation invalidates the label
/// correctly, and the task below retries while the
/// placeholder shows, so a transient first failure
/// (cold-start race, negative cache) heals itself
/// instead of waiting for a recycle that never comes.
struct SourceIconView: View {
    let url: URL?
    var sourceURL: URL? = nil
    /// Display slot size in points. When set, the
    /// cache prepares the icon at the slot's pixel
    /// size off the main thread instead of letting
    /// the full-size image decode at first draw.
    var targetPointSize: CGFloat? = nil

    @StateObject private var loader = SourceIconLoader()

    var body: some View {
        Group {
            if let image = loader.image {
                // No imageRef, no SwiftUI Image: normalize
                // vector/CIImage-backed art first.
                Image(uiImage: image.cgImage != nil ? image : (LCIconBitmapImage(image) ?? LCIconPlaceholderImage()))
                    .resizable()
                    .scaledToFill()
            } else {
                placeholder
            }
        }
        .task(id: taskKey) {
            await loader.load(url: url, sourceURL: sourceURL, targetPointSize: targetPointSize)
        }
    }

    private var taskKey: String {
        "\(url?.absoluteString ?? "nil")@\(targetPointSize ?? 0)"
    }

    private var placeholder: some View {
        Image("DefaultIcon")
            .resizable()
            .scaledToFill()
    }
}

@MainActor
private final class SourceIconLoader: ObservableObject {
    @Published private(set) var image: UIImage?
    private var loadedKey: String?

    /// Seeds from the memory tier, then loads the
    /// prepared thumbnail through the shared cache;
    /// while nothing is on screen the attempt repeats
    /// with backoff (the task is cancelled when the
    /// view leaves or its URL changes, so the loop
    /// never outlives its row).
    func load(url: URL?, sourceURL: URL?, targetPointSize: CGFloat?) async {
        guard let url else {
            image = nil
            loadedKey = nil
            return
        }
        let key = "\(url.absoluteString)@\(targetPointSize ?? 0)"
        if loadedKey == key, image != nil { return }
        loadedKey = key
        if let seeded = LCSourceIconCache.shared.seedImage(for: url, targetPointSize: targetPointSize) {
            image = seeded
            // The seed paints now; the async path below
            // still runs so a stale icon revalidates
            // behind the scenes and swaps in if changed.
        }
        var attempt = 0
        while !Task.isCancelled {
            attempt += 1
            let loaded = await LCSourceIconCache.shared.image(for: url, sourceURL: sourceURL, targetPointSize: targetPointSize)
            if Task.isCancelled || loadedKey != key { return }
            if let loaded {
                image = loaded
                return
            }
            // A nil here means "nothing better than
            // what you have": never blank an icon
            // already on screen (a failed background
            // revalidation used to wipe seeded icons).
            if image != nil { return }
            // Nothing on screen yet: the first attempt
            // may have raced the cache index load or a
            // transient failure's negative cache. Retry
            // with backoff instead of sitting on the
            // placeholder until a recycle that, for
            // chips, never happens.
            if attempt >= 5 { return }
            try? await Task.sleep(nanoseconds: UInt64(2 << (attempt - 1)) * 1_000_000_000)
        }
    }
}
