//
//  AltStoreSource.swift
//  LiveContainerSwiftUI
//  Ported verbatim from Jonny's LC fork for zContainer's
//  built-in 软件源 app (2.0.0.37); models unchanged.
//
//  Split out of LCAltStoreSourcesView.swift (2026-11-26 refactor,
//  stage 1: pure move, no code changes).
//

import CryptoKit
import Foundation
import SwiftUI

struct AltStoreSourceAppVersion: Identifiable, Hashable, Sendable {
    /// Deterministic (content-derived) identity, assigned
    /// by the loader: the same version record keeps the
    /// same id across refreshes, so SwiftUI reuses its
    /// views instead of tearing the list down on every
    /// reload. Equality and hashing ride on the id
    /// alone — the loader's id seed covers every field
    /// a card or detail row renders, so id equality is
    /// content equality where it matters, and comparing
    /// two versions never walks their fields.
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

/// One release channel from the source file
/// (`releaseChannels`, e.g. nightly / stable) — the
/// detail page's version history follows the channel
/// the beta-updates switch selects (Ann 2026-12-12:
/// beta off shows the stable releases, including a
/// just-promoted one the flat `versions` list lacks).
struct AltStoreSourceReleaseChannel: Identifiable, Hashable, Sendable {
    var id: String { track }
    let track: String
    let releases: [AltStoreSourceAppVersion]

    static func == (lhs: AltStoreSourceReleaseChannel, rhs: AltStoreSourceReleaseChannel) -> Bool {
        lhs.track == rhs.track && lhs.releases == rhs.releases
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(track)
        for release in releases {
            hasher.combine(release.id)
        }
    }
}

struct AltStoreSourceApp: Identifiable, Hashable, Sendable {
    /// Deterministic (content-derived) identity, assigned
    /// by the loader — see AltStoreSourceAppVersion.id.
    /// With tens of thousands of apps per source, fresh
    /// random ids on every decode made each refresh a
    /// full list teardown (every card rebuilt, every
    /// icon reloaded) and every equality check a deep
    /// walk over all fields.
    let id: UUID
    let name: String
    let bundleIdentifier: String
    let developerName: String?
    let subtitle: String?
    let description: String?
    let iconURL: URL?
    let tintColor: Color?
    let screenshots: [URL]
    let versions: [AltStoreSourceAppVersion]
    var releaseChannels: [AltStoreSourceReleaseChannel] = []
    let latestVersion: AltStoreSourceAppVersion?
    let isBeta: Bool
    /// Display fallbacks for entries without a usable
    /// version record — chiefly locked apps in
    /// non-standard sources, whose downloadURL is empty
    /// so no AltStoreSourceAppVersion can be built, yet
    /// whose version / date / size the source still
    /// states at the app level.
    let versionString: String?
    let fallbackReleaseDate: Date?
    let fallbackSize: Int64?
    /// The source flags this app as locked (paid /
    /// unlock-gated); it stays listed, with an
    /// unavailable action button.
    let isLocked: Bool

    var displayVersion: String? {
        latestVersion?.version ?? versionString
    }

    var displayReleaseDate: Date? {
        latestVersion?.releaseDate ?? fallbackReleaseDate
    }

    var displaySize: Int64? {
        latestVersion?.size ?? fallbackSize
    }

    /// Whether the bundle ID was synthesized for a
    /// source entry that carried none (see
    /// AltStoreSourceLoader): such IDs are internal
    /// plumbing and never shown to the user.
    var hasSynthesizedBundleIdentifier: Bool {
        bundleIdentifier.hasPrefix("lc.compat.")
    }

    static func == (lhs: AltStoreSourceApp, rhs: AltStoreSourceApp) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

struct AltStoreSource: Identifiable, Hashable, Sendable {
    /// Deterministic identity (from the source
    /// identifier, or its name when it carries none),
    /// assigned by the loader.
    let id: UUID
    /// Hash of the app id sequence, computed once at
    /// decode time. Equality rides on id + contentHash:
    /// comparing two decodes of a 23k-app source is two
    /// integer compares instead of a deep walk over
    /// every app, version and screenshot list — the
    /// walk used to run on every sources publish.
    let contentHash: Int
    let name: String
    let identifier: String?
    let subtitle: String?
    let description: String?
    let iconURL: URL?
    let headerURL: URL?
    let tintColor: Color?
    let website: URL?
    let apps: [AltStoreSourceApp]
    /// The first app icon in the source, precomputed at
    /// decode time for the chips row / manage sheet —
    /// the old per-render `apps.first(where:)` scan
    /// walked the whole list whenever no app carried
    /// an icon.
    let firstAppIconURL: URL?

    static func == (lhs: AltStoreSource, rhs: AltStoreSource) -> Bool {
        lhs.id == rhs.id && lhs.contentHash == rhs.contentHash
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(contentHash)
    }
    /// This source's badge color (hex), assigned by the
    /// view model when the source is decoded — a random
    /// palette color no other current source uses,
    /// persisted per source URL so it stays fixed across
    /// launches (Ann 2026-11-26). Stamped after decoding,
    /// never part of the source file.
    var badgeColorHex: String?

    var badgeColor: Color? {
        badgeColorHex.flatMap { lcColor(fromHex: $0) }
    }

    /// The name shown on app cards (Jonny 2026-12-13):
    /// some sources pad their name with promotional
    /// tail text ("91Sign官方源解锁更好玩…"), which
    /// makes the source capsule absurdly wide. Display
    /// only — the stored source name is untouched.
    /// The 91Sign source shows as just "91Sign官方源";
    /// any other over-long name is capped so the
    /// capsule stays card-sized.
    var lcDisplayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("91Sign官方源") {
            return "91Sign官方源"
        }
        if trimmed.count > 14 {
            return String(trimmed.prefix(14)) + "…"
        }
        return trimmed
    }

    /// The source capsule's name (Jonny
    /// 2026-12-13, #65 follow-up): show the
    /// source's name as whole as the card
    /// allows — "热门软件合集", "91Sign官方源"
    /// and "聚合自签源" all in full. The #65
    /// cut stripped the names down to core
    /// words （热门 / 91Sign / 聚合） and Jonny
    /// asked for the fuller names back, so
    /// only the promotional tails sources pad
    /// their names with （解锁 / 更好玩 / 推荐…)
    /// come off; the name itself stays. A name
    /// still over-long after that is capped
    /// with an ellipsis, and the capsule
    /// truncates further only when a narrow
    /// card leaves it no room. Display only,
    /// like lcDisplayName. The native card's
    /// badge shows this same name, so the two
    /// card forms always agree.
    var lcShortName: String {
        var result = name.trimmingCharacters(in: .whitespacesAndNewlines)
        for tail in ["解锁", "更好玩", "推荐下载", "推荐"] {
            if let range = result.range(of: tail) {
                result = String(result[..<range.lowerBound])
            }
        }
        result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        // Cutting a marketing tail can leave its
        // separator behind ("91Sign官方源-解锁…" →
        // "91Sign官方源-"); drop trailing separators
        // so the capsule never ends on a dash.
        while let last = result.last, "-—·｜|:：、".contains(last) {
            result.removeLast()
            result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if result.isEmpty {
            return lcDisplayName
        }
        if result.count > 14 {
            return String(result.prefix(14)) + "…"
        }
        return result
    }
}

/// HSL → RGB (hue in degrees, saturation / lightness
/// 0…1), channels truncated like Ann's source
/// generator does.
func lcHSLToRGB(hue: Double, saturation: Double, lightness: Double) -> (r: Double, g: Double, b: Double) {
    let c = (1 - abs(2 * lightness - 1)) * saturation
    let x = c * (1 - abs((hue / 60).truncatingRemainder(dividingBy: 2) - 1))
    let m = lightness - c / 2
    let sector = (Int(hue) / 60) % 6
    let base: (Double, Double, Double)
    switch sector {
    case 0: base = (c, x, 0)
    case 1: base = (x, c, 0)
    case 2: base = (0, c, x)
    case 3: base = (0, x, c)
    case 4: base = (x, 0, c)
    default: base = (c, 0, x)
    }
    return (base.0 + m, base.1 + m, base.2 + m)
}

func lcColor(fromHex hex: String) -> Color? {
    var cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
    cleaned = cleaned.replacingOccurrences(of: "#", with: "")
    guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else { return nil }
    return Color(
        red: Double((value & 0xFF0000) >> 16) / 255,
        green: Double((value & 0x00FF00) >> 8) / 255,
        blue: Double(value & 0x0000FF) / 255
    )
}

extension AltStoreSourceApp {
    /// The card color is decided here, not by the source
    /// file (Ann 2026-11-26): MD5 of the bundle id, with
    /// the exact recipe her own AltSource collection
    /// uses — hue from the digest's first 8 hex digits,
    /// saturation 58–69%, lightness 44–52% (HSL). The
    /// same app gets the same color in every source and
    /// on every launch, with no storage; the narrow S/L
    /// bands keep all cards in one visual family.
    var lcCardColor: Color {
        // Module-qualified: inside this property the name
        // lcCardColor resolves to the property itself.
        LiveContainerSwiftUI.lcCardColor(forKey: bundleIdentifier)
    }
}

/// The shared card-color recipe (see above), keyed by
/// any stable string — the downloads library colors its
/// cards with it too, keyed by bundle id.
func lcCardColor(forKey key: String) -> Color {
    let digest = Insecure.MD5.hash(data: Data(key.utf8))
    let hex = digest.map { String(format: "%02x", $0) }.joined()
    let hue = Double(Int(hex.prefix(8), radix: 16)! % 360)
    let saturation = Double(58 + (Int(hex.dropFirst(8).prefix(2), radix: 16)! % 12)) / 100
    let lightness = Double(44 + (Int(hex.dropFirst(10).prefix(2), radix: 16)! % 9)) / 100
    let rgb = lcHSLToRGB(hue: hue, saturation: saturation, lightness: lightness)
    return Color(red: rgb.r, green: rgb.g, blue: rgb.b)
}

/// The core of a version string for card display
/// (Jonny 2026-12-13, #57): the first three numeric
/// segments — "4.3.0.100.101" reads as "4.3.0" on a
/// card. Fewer than three segments (or a
/// non-numeric segment before the third) keeps the
/// string as stated; the detail page always shows
/// the full version.
func lcCoreVersion(_ version: String) -> String {
    let parts = version.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count > 3 else { return version }
    let head = parts.prefix(3)
    guard head.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) else { return version }
    return head.joined(separator: ".")
}

/// Segment-wise numeric version comparison (1.10 > 1.9); non-numeric
/// segments count as 0.
func lcIsVersion(_ a: String, newerThan b: String) -> Bool {
    let aParts = a.split(separator: ".").map { Int($0) ?? 0 }
    let bParts = b.split(separator: ".").map { Int($0) ?? 0 }
    let count = max(aParts.count, bParts.count)
    for i in 0..<count {
        let av = i < aParts.count ? aParts[i] : 0
        let bv = i < bParts.count ? bParts[i] : 0
        if av != bv { return av > bv }
    }
    return false
}

/// "Ignore this version" storage: per bundle id, the source version the
/// user chose to stop being reminded about. Ignoring only silences the
/// reminder (the sources-page row and the badge count); the app stays in
/// the Updates tab and in "Update All". A newer source version no longer
/// matches the stored one and reminds again.
enum LCSourceUpdateIgnore {
    private static func key(for bundleIdentifier: String) -> String {
        "LCIgnoredSourceUpdate-\(bundleIdentifier)"
    }

    static func ignoredVersion(for bundleIdentifier: String) -> String? {
        UserDefaults.standard.string(forKey: key(for: bundleIdentifier))
    }

    static func setIgnoredVersion(_ version: String?, for bundleIdentifier: String) {
        if let version {
            UserDefaults.standard.set(version, forKey: key(for: bundleIdentifier))
        } else {
            UserDefaults.standard.removeObject(forKey: key(for: bundleIdentifier))
        }
    }

    static func isIgnored(app: AltStoreSourceApp) -> Bool {
        guard let latest = app.latestVersion else { return false }
        return ignoredVersion(for: app.bundleIdentifier) == latest.version
    }
}

/// Per-source app ordering, chosen from the sort menu in
/// the source's section header (Ann 2026-11-26). Stored
/// per source URL, mirroring LCSourceUpdateIgnore above;
/// unstored means the source's own order. "Recently
/// updated" keys on each app's latest version date —
/// every app in a well-formed source carries one.
enum LCSourceAppSort: String, CaseIterable {
    case sourceOrder
    case recentlyUpdated

    var title: String {
        switch self {
        case .sourceOrder: return "lc.sources.sort.sourceOrder".loc
        case .recentlyUpdated: return "lc.sources.sort.recent".loc
        }
    }

    /// Menu icon, mirroring the App page's sort menu
    /// (its default is "ellipsis", its recency sort
    /// is "clock").
    var systemImage: String {
        switch self {
        case .sourceOrder: return "ellipsis"
        case .recentlyUpdated: return "clock"
        }
    }

    private static func key(for sourceURL: URL) -> String {
        "LCSourceAppSort-\(sourceURL.absoluteString)"
    }

    static func storedMode(for sourceURL: URL) -> LCSourceAppSort {
        guard let raw = UserDefaults.standard.string(forKey: key(for: sourceURL)) else {
            return .sourceOrder
        }
        return LCSourceAppSort(rawValue: raw) ?? .sourceOrder
    }

    static func storeMode(_ mode: LCSourceAppSort, for sourceURL: URL) {
        UserDefaults.standard.set(mode.rawValue, forKey: key(for: sourceURL))
    }
}

/// What the single action button on a source app row offers.
enum LCSourceAppButtonState {
    case get
    case open
    case update
    /// The updates segment's form for an ignored update
    /// (Ann 2026-11-27): the button says Ignored, and
    /// tapping it lifts the ignore instead of updating —
    /// it turns back into Update.
    case ignored
    /// No installable version exists (a locked app in a
    /// non-standard source, downloadURL empty): the
    /// button rests disabled instead of offering a Get
    /// that can only fail.
    case unavailable

    var title: String {
        switch self {
        case .get: return "lc.sources.action.get".loc
        case .open: return "lc.sources.action.open".loc
        case .update: return "lc.sources.action.update".loc
        case .ignored: return "lc.sources.action.ignored".loc
        case .unavailable: return "lc.sources.action.locked".loc
        }
    }
}
