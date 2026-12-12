//
//  AltStoreSourcesViewModel.swift
//  LiveContainerSwiftUI
//
//  Split out of LCAltStoreSourcesView.swift (2026-11-26 refactor,
//  stage 1: pure move, no code changes).
//

import Foundation
import SwiftUI
import UIKit
import CryptoKit

private struct AltStoreSourceResponse: Decodable {
    let name: String?
    let identifier: String?
    let subtitle: String?
    let description: String?
    let iconURL: String?
    /// Non-standard ("91-style") sources name their
    /// source icon `sourceicon` instead of `iconURL`.
    let sourceicon: String?
    let headerURL: String?
    let tintColor: String?
    let website: String?
    let apps: [AltStoreSourceAppResponse]?

    enum CodingKeys: String, CodingKey {
        case name
        case identifier
        case subtitle
        case description
        case iconURL
        case sourceicon
        case headerURL
        case tintColor
        case website
        case apps
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        identifier = try container.decodeIfPresent(String.self, forKey: .identifier)
        subtitle = try container.decodeIfPresent(String.self, forKey: .subtitle)
        description = try container.decodeIfPresent(String.self, forKey: .description)
        iconURL = try container.decodeIfPresent(String.self, forKey: .iconURL)
        sourceicon = try container.decodeIfPresent(String.self, forKey: .sourceicon)
        headerURL = try container.decodeIfPresent(String.self, forKey: .headerURL)
        tintColor = try container.decodeIfPresent(String.self, forKey: .tintColor)
        website = try container.decodeIfPresent(String.self, forKey: .website)
        // Lossy per-app decoding: one malformed app entry
        // must not fail the whole source (the big
        // non-standard sources carry tens of thousands of
        // entries, and a single odd field type used to
        // take the entire list down with it).
        if var appsContainer = try? container.nestedUnkeyedContainer(forKey: .apps) {
            var decoded: [AltStoreSourceAppResponse] = []
            decoded.reserveCapacity(appsContainer.count ?? 0)
            while !appsContainer.isAtEnd {
                if let app = try? appsContainer.decode(AltStoreSourceAppResponse.self) {
                    decoded.append(app)
                } else {
                    _ = try? appsContainer.decode(DiscardedSourceElement.self)
                }
            }
            apps = decoded
        } else {
            apps = nil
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
/// sources but as a string in a few: decode either, and
/// never let one odd size value fail the whole source.
private struct FlexibleInt64: Decodable {
    let value: Int64?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let number = try? container.decode(Int64.self) {
            value = number
        } else if let string = try? container.decode(String.self) {
            value = Int64(string)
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
    let size: FlexibleInt64?
    let screenshotURLs: [String]?
    let versions: [AltStoreSourceAppVersionResponse]?
    let releaseChannels: [AltStoreSourceReleaseChannelResponse]?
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
        case size
        case screenshotURLs
        case versions
        case releaseChannels
        case lock
    }
}

private struct AltStoreSourceReleaseChannelResponse: Decodable {
    let track: String?
    let releases: [AltStoreSourceAppVersionResponse]?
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
        case buildVersion = "buildNumber"
        case date
        case localizedDescription
        case downloadURL
        case size
    }
}

@MainActor
final class AltStoreSourcesViewModel: ObservableObject {
    struct SourceItem: Identifiable, Hashable {
        let id: URL
        let url: URL
        var source: AltStoreSource?
        var isLoading: Bool
        var error: String?
        
        init(url: URL, isLoading: Bool = false, source: AltStoreSource? = nil, error: String? = nil) {
            self.url = url
            self.id = url
            self.isLoading = isLoading
            self.source = source
            self.error = error
        }
        
        var displayName: String {
            if let source {
                return source.name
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
            if let appIcon = source?.apps.first(where: { $0.iconURL != nil })?.iconURL {
                return appIcon
            }
            return nil
        }
    }
    
    @Published private(set) var sources: [SourceItem] = []
    @Published var isRefreshingAll = false
    /// Sources the user switched off in Manage Sources
    /// (Ann 2026-11-26): a switched-off source is paused,
    /// not deleted — refresh-all and the auto-refresh skip
    /// it, and the sources / updates segments, search and
    /// the tab badge all ignore it. Its row stays in
    /// Manage Sources (name / icon / app count come from
    /// the on-disk source cache, no fetch needed), and
    /// switching it back on refreshes it once. Persisted
    /// as the sources' absolute URL strings.
    @Published private(set) var disabledSourceURLs: Set<String> = []
    private static let disabledSourcesKey = "LCDisabledSourceURLs"
    /// Per-source badge colors (hex by source URL),
    /// assigned once when a source first appears and
    /// then fixed (Ann 2026-11-26): a random palette
    /// color no other current source holds. Removing a
    /// source frees its color, so re-adding rolls again.
    private var sourceBadgeColorHex: [String: String] = [:]
    private static let badgeColorsKey = "LCSourceBadgeColors"
    private let defaultsKey = "LCAltStoreSourceURLs"
    /// Built-in source (Ann's own AltSource collection): seeded into
    /// the stored list once, so it comes preinstalled on fresh and
    /// existing installs alike. The seed flag is set when the seed
    /// runs — if the user later removes the source, it stays removed.
    private static let builtInSourceURLString = "https://raw.githubusercontent.com/vaeann/AltSource/main/apps-all.json"
    private static let builtInSourceSeededKey = "LCBuiltInSourceSeededV1"
    /// When the last full refresh ran (any path: initial load, manual,
    /// auto). Persisted so the auto-refresh throttle survives the view
    /// being recreated — see autoRefreshSourcesIfNeeded.
    static let lastFullRefreshKey = "LCLastSourceFullRefreshDate"

    private let cacheDirectoryName = "AltStoreSourceCache"
    private var hasLoadedSources = false

    init() {
        disabledSourceURLs = Set(UserDefaults.standard.stringArray(forKey: Self.disabledSourcesKey) ?? [])
        sourceBadgeColorHex = UserDefaults.standard.dictionary(forKey: Self.badgeColorsKey) as? [String: String] ?? [:]
    }

    /// The source's badge color, assigned on first sight
    /// and persisted. Stamped onto the decoded source so
    /// every row can reach it.
    private func badgeColorHex(for url: URL) -> String {
        let key = url.absoluteString
        if let existing = sourceBadgeColorHex[key] {
            return existing
        }
        // Twelve hues around the wheel in the card
        // colors' S/L family; unclaimed ones first, and
        // once all twelve are taken, the least-held.
        let palette = (0..<12).map { i -> String in
            let rgb = lcHSLToRGB(hue: Double(i) * 30 + 15, saturation: 0.62, lightness: 0.42)
            return String(format: "#%02X%02X%02X", Int(rgb.r * 255), Int(rgb.g * 255), Int(rgb.b * 255))
        }
        let used = Set(sourceBadgeColorHex.values)
        let pick: String
        if let free = palette.filter({ !used.contains($0) }).randomElement() {
            pick = free
        } else {
            let counts = Dictionary(grouping: sourceBadgeColorHex.values.filter { palette.contains($0) }, by: { $0 }).mapValues(\.count)
            pick = palette.min(by: { (counts[$0] ?? 0) < (counts[$1] ?? 0) })!
        }
        sourceBadgeColorHex[key] = pick
        UserDefaults.standard.set(sourceBadgeColorHex, forKey: Self.badgeColorsKey)
        return pick
    }

    private func stampedWithBadgeColor(_ source: AltStoreSource, url: URL) -> AltStoreSource {
        var stamped = source
        stamped.badgeColorHex = badgeColorHex(for: url)
        return stamped
    }

    func isSourceEnabled(_ item: SourceItem) -> Bool {
        !disabledSourceURLs.contains(item.url.absoluteString)
    }

    /// The sources the browsing UI works with — everything
    /// except the switched-off ones.
    var enabledSources: [SourceItem] {
        sources.filter { isSourceEnabled($0) }
    }

    func isBuiltInSource(_ item: SourceItem) -> Bool {
        item.url.absoluteString == Self.builtInSourceURLString
    }

    func setSourceEnabled(_ item: SourceItem, _ enabled: Bool) {
        if enabled {
            disabledSourceURLs.remove(item.url.absoluteString)
        } else {
            disabledSourceURLs.insert(item.url.absoluteString)
        }
        UserDefaults.standard.set(Array(disabledSourceURLs), forKey: Self.disabledSourcesKey)
        if enabled {
            // Catch up right away (Ann 2026-11-26): a source
            // that was off may be stale.
            Task { await refreshSource(item) }
        }
    }
    
    func loadSourcesIfNeeded() {
        guard !hasLoadedSources else { return }
        hasLoadedSources = true
        loadStoredSources()
        Task {
            await refreshAllSources()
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
        await refreshSource(url: normalizedURL)
        // A fetch failure is the add's failure too (Ann
        // 2026-11-27 audit): it used to vanish into the
        // item's error card behind the sheet, so the add
        // looked successful and the input cleared. The
        // source stays added — its card on the page offers
        // the retry — but the caller hears about it.
        if let item = sources.first(where: { $0.url == normalizedURL }), let error = item.error {
            return error
        }
        return nil
    }
    
    func removeSource(_ item: SourceItem) {
        sources.removeAll { $0.id == item.id }
        if disabledSourceURLs.contains(item.url.absoluteString) {
            disabledSourceURLs.remove(item.url.absoluteString)
            UserDefaults.standard.set(Array(disabledSourceURLs), forKey: Self.disabledSourcesKey)
        }
        if sourceBadgeColorHex.removeValue(forKey: item.url.absoluteString) != nil {
            UserDefaults.standard.set(sourceBadgeColorHex, forKey: Self.badgeColorsKey)
        }
        persistSources()
        removeCache(for: item.url)
    }
    
    func refreshSource(_ item: SourceItem) async {
        // An explicit refresh also forgives icon failures
        // (Ann 2026-11-26): an icon that failed earlier the
        // same hour gets downloaded again instead of
        // waiting out its hour in the failure list.
        SourceIconCache.shared.clearFailures()
        await refreshSource(url: item.url)
    }

    func refreshAllSources() async {
        guard !sources.isEmpty else {
            return
        }
        SourceIconCache.shared.clearFailures()
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.lastFullRefreshKey)
        isRefreshingAll = true
        // Switched-off sources are skipped (Ann 2026-11-26):
        // off means paused, no fetching.
        for url in sources.filter({ isSourceEnabled($0) }).map({ $0.url }) {
            await refreshSource(url: url)
        }
        isRefreshingAll = false
    }
    
    private func refreshSource(url: URL) async {
        guard let index = sources.firstIndex(where: { $0.url == url }) else {
            return
        }
        sources[index].isLoading = true
        sources[index].error = nil
        let previousData = cachedData(for: url)
        do {
            let (source, data) = try await AltStoreSourceLoader.load(from: url)
            guard let sourceIndex = sources.firstIndex(where: { $0.url == url }) else {
                return
            }
            if let previousData, previousData == data {
                sources[sourceIndex].isLoading = false
                return
            }
            sources[sourceIndex].source = stampedWithBadgeColor(source, url: url)
            sources[sourceIndex].isLoading = false
            storeCache(data, for: url)
        } catch {
            if let sourceIndex = sources.firstIndex(where: { $0.url == url }) {
                sources[sourceIndex].error = error.localizedDescription
                sources[sourceIndex].isLoading = false
            }
        }
    }
    
    private func seedBuiltInSourceIfNeeded(_ stored: [String]) -> [String] {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: Self.builtInSourceSeededKey) else { return stored }
        defaults.set(true, forKey: Self.builtInSourceSeededKey)
        guard !stored.contains(Self.builtInSourceURLString) else { return stored }
        var seeded = stored
        seeded.insert(Self.builtInSourceURLString, at: 0)
        defaults.set(seeded, forKey: defaultsKey)
        return seeded
    }
    
    private func loadStoredSources() {
        let defaults = UserDefaults.standard
        let stored = seedBuiltInSourceIfNeeded(defaults.array(forKey: defaultsKey) as? [String] ?? [])
        let urls = stored.compactMap { URL(string: $0) }
        self.sources = urls.map { SourceItem(url: $0, isLoading: false) }
        for index in sources.indices {
            let url = sources[index].url
            if let data = cachedData(for: url),
               let cachedSource = try? AltStoreSourceLoader.decode(from: data, baseURL: url) {
                sources[index].source = stampedWithBadgeColor(cachedSource, url: url)
            }
        }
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
    
    func storeCache(_ data: Data, for url: URL) {
        guard let fileURL = cacheFileURL(for: url) else { return }
        do {
            try data.write(to: fileURL, options: .atomic)
        } catch {
            // Ignore cache write errors
        }
    }
    
    func cacheFileURL(for url: URL) -> URL? {
        guard let directory = ensureCacheDirectory() else { return nil }
        let fileName = cacheFileName(for: url)
        return directory.appendingPathComponent(fileName)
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
        guard let fileURL = cacheFileURL(for: url) else { return }
        do {
            try FileManager.default.removeItem(at: fileURL)
        } catch {
            // Ignore cache removal errors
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
    static func load(from url: URL) async throws -> (AltStoreSource, Data) {
        var request = URLRequest(url: url)
        if let udid = LCSourceDeviceUDID.current() {
            request.url = LCSourceDeviceUDID.requestURL(for: url, udid: udid)
            // The query item is the Esign-family
            // convention; the header rides along as a
            // second channel for servers that look
            // there instead.
            request.setValue(udid, forHTTPHeaderField: "udid")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        if let httpResponse = response as? HTTPURLResponse,
           !(200...299).contains(httpResponse.statusCode) {
            throw NSError(domain: "AltStoreSource", code: httpResponse.statusCode, userInfo: [NSLocalizedDescriptionKey: "HTTP \(httpResponse.statusCode)"])
        }
        let source = try decode(from: data, baseURL: url)
        return (source, data)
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
        var apps: [AltStoreSourceApp] = []
        apps.reserveCapacity(response.apps?.count ?? 0)
        for (index, appResponse) in (response.apps ?? []).enumerated() {
            if let app = buildApp(from: appResponse, baseURL: baseURL, fallbackTint: response.tintColor, index: index, seenBundleIdentifiers: &seenBundleIdentifiers) {
                apps.append(app)
            }
        }
        return AltStoreSource(
            name: name,
            identifier: response.identifier,
            subtitle: response.subtitle,
            description: response.description,
            iconURL: url(for: response.iconURL ?? response.sourceicon, baseURL: baseURL),
            headerURL: url(for: response.headerURL, baseURL: baseURL),
            tintColor: color(from: response.tintColor),
            website: url(for: response.website, baseURL: baseURL),
            apps: apps
        )
    }
    
    private static func buildApp(from response: AltStoreSourceAppResponse, baseURL: URL, fallbackTint: String?, index: Int, seenBundleIdentifiers: inout Set<String>) -> AltStoreSourceApp? {
        guard let name = response.name else {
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

        let versions = buildVersions(from: response, baseURL: baseURL)
        let latest = versions.first ?? buildLegacyVersion(from: response, baseURL: baseURL)

        return AltStoreSourceApp(
            name: name,
            bundleIdentifier: bundleIdentifier,
            developerName: response.developerName,
            subtitle: response.subtitle,
            description: response.localizedDescription ?? response.versionDescription,
            iconURL: url(for: response.iconURL, baseURL: baseURL),
            tintColor: color(from: response.tintColor ?? fallbackTint),
            screenshots: (response.screenshotURLs ?? []).compactMap { url(for: $0, baseURL: baseURL) },
            versions: versions,
            releaseChannels: buildReleaseChannels(from: response, baseURL: baseURL),
            latestVersion: latest,
            isBeta: response.beta ?? false,
            versionString: latest?.version ?? response.version,
            fallbackReleaseDate: parseDate(response.versionDate),
            fallbackSize: response.size?.value,
            isLocked: response.lock?.value ?? false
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
    
    private static func buildVersions(from response: AltStoreSourceAppResponse, baseURL: URL) -> [AltStoreSourceAppVersion] {
        buildVersions(from: response.versions ?? [], baseURL: baseURL)
    }

    private static func buildReleaseChannels(from response: AltStoreSourceAppResponse, baseURL: URL) -> [AltStoreSourceReleaseChannel] {
        (response.releaseChannels ?? []).compactMap { channel in
            guard let track = channel.track, !track.isEmpty else { return nil }
            let releases = buildVersions(from: channel.releases ?? [], baseURL: baseURL)
            guard !releases.isEmpty else { return nil }
            return AltStoreSourceReleaseChannel(track: track, releases: releases)
        }
    }

    private static func buildVersions(from versions: [AltStoreSourceAppVersionResponse], baseURL: URL) -> [AltStoreSourceAppVersion] {
        return versions.compactMap { version in
            guard let versionString = version.version,
                  let downloadURLString = version.downloadURL,
                  let downloadURL = url(for: downloadURLString, baseURL: baseURL) else {
                return nil
            }
            return AltStoreSourceAppVersion(
                version: versionString,
                buildVersion: version.buildVersion,
                releaseDate: parseDate(version.date),
                localizedDescription: version.localizedDescription,
                downloadURL: downloadURL,
                size: version.size?.value
            )
        }
    }
    
    private static func buildLegacyVersion(from response: AltStoreSourceAppResponse, baseURL: URL) -> AltStoreSourceAppVersion? {
        guard let versionString = response.version,
              let downloadURLString = response.downloadURL,
              let downloadURL = url(for: downloadURLString, baseURL: baseURL) else {
            return nil
        }
        return AltStoreSourceAppVersion(
            version: versionString,
            buildVersion: nil,
            releaseDate: parseDate(response.versionDate),
            localizedDescription: response.versionDescription ?? response.localizedDescription,
            downloadURL: downloadURL,
            // Legacy sources carry the size at the app
            // level, beside the version — it used to be
            // dropped here, so legacy cards and detail
            // pages showed no size at all (Ann 2026-11-26
            // audit; CyPwn is a legacy source).
            size: response.size?.value
        )
    }
    
    private static func parseDate(_ value: String?) -> Date? {
        guard let value else { return nil }
        return parseDateValue(value)
    }

    /// The date spellings sources actually use: plain
    /// dates, ISO timestamps, ISO timestamps with
    /// fractional seconds (the plain ISO8601 formatter
    /// rejects those, and the date — and with it the
    /// recently-updated sort — used to just vanish),
    /// and space-separated datetimes.
    private static func parseDateValue(_ rawValue: String) -> Date? {
        if let isoDate = ISO8601DateFormatter().date(from: rawValue) {
            return isoDate
        }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let isoDate = fractional.date(from: rawValue) {
            return isoDate
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for format in ["yyyy-MM-dd", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm:ss"] {
            formatter.dateFormat = format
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
