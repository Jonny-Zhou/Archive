//
//  LCSourceIcon.swift
//  LiveContainerSwiftUI
//
//  Split out of LCAltStoreSourcesView.swift (2026-11-26 refactor,
//  stage 1: pure move, no code changes).
//

import Foundation
import SwiftUI
import UIKit
import CryptoKit

/// Disk + memory cache for source app icons. AsyncImage alone went
/// back to the network on nearly every refresh; icons are now kept
/// in the app-group container, keyed by a hash of the icon URL, and
/// served from memory or disk first. Cleared together with the app
/// icon caches from Data Management (the clear icon cache button).
final class SourceIconCache: ObservableObject {
    static let shared = SourceIconCache()

    /// Bumped whenever the failure list is cleared (a manual
    /// refresh, or the Data Management cache clear). Icon
    /// views key their load task on it, so a bump makes every
    /// icon on screen try again right away instead of sitting
    /// on its placeholder until the view happens to be
    /// recreated.
    @Published private(set) var retryGeneration = 0

    private let memoryCache = NSCache<NSString, UIImage>()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    /// Negative cache (Ann 2026-11-24): when an icon URL failed,
    /// when it failed — dead URLs are not retried for an hour
    /// instead of on every scroll-in.
    private var failedAt: [String: Date] = [:]
    private let lock = NSLock()

    private var cacheDirectory: URL {
        LCPath.lcGroupDocPath.appendingPathComponent("SourceIconCache", isDirectory: true)
    }

    private func fileURL(for url: URL) -> URL {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        return cacheDirectory.appendingPathComponent(name)
    }

    /// `maxPixelSize` bounds the decoded image (icons
    /// render at 52–56pt, so 192px covers @3x): source
    /// icons are often full-size PNGs, and decoding
    /// them at draw time on the main thread was a
    /// visible slice of the switch/scroll jank. The
    /// image is downscaled and force-decoded here, off
    /// the main actor; the disk cache keeps the
    /// original bytes, and each size bucket gets its
    /// own memory entry (screenshots pass nil and stay
    /// full-size).
    func image(for url: URL, maxPixelSize: CGFloat? = nil) async -> UIImage? {
        let key = memoryKey(for: url, maxPixelSize: maxPixelSize)
        if let image = memoryCache.object(forKey: key) {
            return image
        }
        let file = fileURL(for: url)
        if let data = try? Data(contentsOf: file), let image = UIImage(data: data) {
            let prepared = Self.prepared(image, maxPixelSize: maxPixelSize)
            memoryCache.setObject(prepared, forKey: key)
            return prepared
        }
        lock.lock()
        let recentlyFailed = failedAt[url.absoluteString].map { Date().timeIntervalSince($0) < 3600 } ?? false
        lock.unlock()
        if recentlyFailed {
            return nil
        }
        // Share one download between rows asking for the same icon.
        let flightKey = key as String
        let task: Task<UIImage?, Never>
        lock.lock()
        if let existing = inFlight[flightKey] {
            task = existing
        } else {
            let created = Task<UIImage?, Never> { [self] in
                // Up to five attempts with a short, growing
                // pause between them (Ann 2026-11-26): one
                // network hiccup must not cost an icon its
                // hour in the failure list below — only five
                // straight failures earn that.
                //
                // Plain-http icon URLs (a third of the
                // 聚合自签源 feed) fail on device far more
                // often than their https twins — the
                // cleartext hop through the carrier/proxy
                // path is the fragile part, and every
                // major icon host serves the same file
                // over https. Try the https upgrade
                // first, fall back to the original http
                // URL (Jonny 2026-12-13).
                var candidates = [url]
                if url.scheme?.lowercased() == "http",
                   var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                    comps.scheme = "https"
                    if let upgraded = comps.url {
                        candidates.insert(upgraded, at: 0)
                    }
                }
                for attempt in 0..<5 {
                    if attempt > 0 {
                        try? await Task.sleep(nanoseconds: UInt64(attempt) * 1_000_000_000)
                    }
                    // Early attempts go to the https
                    // upgrade; the last two fall back to
                    // the original URL.
                    let fetchURL = candidates[min(attempt / 3, candidates.count - 1)]
                    guard let (data, response) = try? await URLSession.shared.data(from: fetchURL) else {
                        continue
                    }
                    if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                        continue
                    }
                    guard let image = UIImage(data: data) else {
                        continue
                    }
                    try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
                    try? data.write(to: file, options: .atomic)
                    return Self.prepared(image, maxPixelSize: maxPixelSize)
                }
                return nil
            }
            inFlight[flightKey] = created
            task = created
        }
        lock.unlock()
        let image = await task.value
        lock.lock()
        inFlight[flightKey] = nil
        if image == nil {
            failedAt[url.absoluteString] = Date()
        } else {
            failedAt.removeValue(forKey: url.absoluteString)
        }
        lock.unlock()
        if let image {
            memoryCache.setObject(image, forKey: key)
        }
        return image
    }

    private func memoryKey(for url: URL, maxPixelSize: CGFloat?) -> NSString {
        guard let maxPixelSize else { return url.absoluteString as NSString }
        return "\(url.absoluteString)#\(Int(maxPixelSize))" as NSString
    }

    /// Downscales to the size bucket and forces the
    /// pixel decode now (on whatever executor the
    /// caller runs — the load path is off-main), so
    /// the first draw on the main thread is a blit,
    /// not a PNG decode.
    private static func prepared(_ image: UIImage, maxPixelSize: CGFloat?) -> UIImage {
        var result = image
        if let maxPixelSize {
            let pixelSize = CGSize(width: image.size.width * image.scale,
                                   height: image.size.height * image.scale)
            if max(pixelSize.width, pixelSize.height) > maxPixelSize,
               let thumbnail = image.preparingThumbnail(of: CGSize(width: maxPixelSize, height: maxPixelSize)) {
                result = thumbnail
            }
        }
        return result.preparingForDisplay() ?? result
    }

    /// Synchronous memory/disk lookup for the long-press
    /// snapshot (Ann 2026-12-11): ImageRenderer cannot
    /// await image(for:), and the icon on screen has by
    /// definition already been cached. No network, no
    /// failure bookkeeping — a miss is just nil.
    func cachedImage(for url: URL) -> UIImage? {
        // The icon bucket first: it is what the card on
        // screen is showing, already decoded.
        if let image = memoryCache.object(forKey: memoryKey(for: url, maxPixelSize: 192)) {
            return image
        }
        let key = url.absoluteString as NSString
        if let image = memoryCache.object(forKey: key) {
            return image
        }
        guard let data = try? Data(contentsOf: fileURL(for: url)),
              let image = UIImage(data: data) else {
            return nil
        }
        memoryCache.setObject(image, forKey: key)
        return image
    }

    /// Forget every recorded failure (Ann 2026-11-26): a
    /// manual source refresh calls this, so an icon that
    /// failed earlier the same hour is downloaded again
    /// instead of waiting out its hour. Successful icons
    /// are untouched — only the failure list is erased.
    /// The generation bump makes icons already on screen
    /// retry immediately.
    func clearFailures() {
        lock.lock()
        failedAt.removeAll()
        lock.unlock()
        retryGeneration += 1
    }

    static func clearAll() {
        shared.memoryCache.removeAllObjects()
        shared.lock.lock()
        shared.failedAt.removeAll()
        shared.lock.unlock()
        shared.retryGeneration += 1
        try? FileManager.default.removeItem(at: shared.cacheDirectory)
    }

    /// Total bytes the cached source icons take on disk.
    static func cacheSize() -> Int64 {
        guard let enumerator = FileManager.default.enumerator(at: shared.cacheDirectory, includingPropertiesForKeys: [.fileSizeKey]) else {
            return 0
        }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        return total
    }
}

/// Icon main-hue colors for source cards (Jonny
/// 2026-12-13 color unification): the App page card
/// tints its glass from the app icon's average hue
/// (LCAppBannerRootView.extractMainHueColor), while
/// source cards used an MD5-of-bundle-id color —
/// same glass, same 0.18 tint, visibly different
/// families on device (App cards read blue-tinted,
/// source cards did not). Source cards now run the
/// App card's exact recipe on the source icon: 1x1
/// average, HSB with brightness floored at 0.3,
/// near-black icons to systemRed. Extracted colors
/// are cached per icon URL for the process; until
/// an icon loads (or when it fails) callers fall
/// back to the old MD5 card color, so a card never
/// waits on the network to pick a tint.
enum LCSourceIconColor {
    private static var cache: [String: UIColor] = [:]
    private static let lock = NSLock()

    /// Synchronous cache read for view bodies: a card
    /// scrolling back on screen gets its tint in the
    /// same pass, no flash through the fallback.
    static func cachedColor(for url: URL?) -> UIColor? {
        guard let url else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return cache[url.absoluteString]
    }

    /// Loads the icon through the shared cache and
    /// extracts (or returns the cached) main-hue
    /// color. Nil when the icon cannot be loaded or
    /// carries no pixels — failures are not cached,
    /// so the cache's retry generation gets another
    /// chance.
    static func color(for url: URL?) async -> UIColor? {
        guard let url else { return nil }
        if let cached = cachedColor(for: url) { return cached }
        guard let image = await SourceIconCache.shared.image(for: url, maxPixelSize: 192) else {
            return nil
        }
        return extract(from: image, for: url)
    }

    /// Extraction from an already-loaded icon (the
    /// UIKit banner card loads its icon itself and
    /// hands the image over). Same recipe as the App
    /// card's extractMainHueColor.
    @discardableResult
    static func extract(from image: UIImage, for url: URL?) -> UIColor? {
        if let cached = cachedColor(for: url) { return cached }
        guard let color = mainHueColor(of: image) else { return nil }
        if let url {
            lock.lock()
            cache[url.absoluteString] = color
            lock.unlock()
        }
        return color
    }

    private static func mainHueColor(of icon: UIImage) -> UIColor? {
        guard let cgImage = icon.cgImage else { return nil }
        var pixelData = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(
            data: &pixelData,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let averageColor = UIColor(
            red: CGFloat(pixelData[0]) / 255,
            green: CGFloat(pixelData[1]) / 255,
            blue: CGFloat(pixelData[2]) / 255,
            alpha: 1
        )
        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        var brightness: CGFloat = 0
        var alpha: CGFloat = 0
        averageColor.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        if brightness < 0.1 && saturation < 0.1 {
            return .systemRed
        }
        return UIColor(hue: hue, saturation: saturation, brightness: max(brightness, 0.3), alpha: 1)
    }
}

struct SourceIconView: View {
    let url: URL?
    @State private var image: UIImage?
    /// The URL the currently shown image belongs to: a
    /// retry-generation bump re-runs the load for the SAME
    /// url, and the old image stays up until the new load
    /// lands — clearing it would blink every visible icon
    /// to the placeholder on each manual refresh.
    @State private var loadedURL: URL?
    @ObservedObject private var cache = SourceIconCache.shared

    /// The load task's identity: the URL, plus the cache's
    /// retry generation, so clearing the failure list
    /// re-runs the load for icons already on screen.
    /// Shared with the screenshot view below.
    struct LoadID: Hashable {
        let url: URL?
        let generation: Int
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                placeholder
            }
        }
        .task(id: LoadID(url: url, generation: cache.retryGeneration)) {
            if loadedURL != url {
                image = nil
            }
            guard let url else {
                loadedURL = nil
                return
            }
            image = await SourceIconCache.shared.image(for: url, maxPixelSize: 192)
            loadedURL = url
        }
    }

    private var placeholder: some View {
        Image("DefaultIcon")
            .resizable()
            .scaledToFill()
    }
}

/// A detail-page screenshot, loaded through the same
/// cache as the icons (Ann 2026-11-26 audit): AsyncImage
/// re-downloaded every visit and left a grey box forever
/// on failure; this gets the memory/disk cache and the
/// five-attempt retry for free.
struct LCSourceScreenshotView: View {
    let url: URL
    @State private var image: UIImage?
    @State private var loadedURL: URL?
    @ObservedObject private var cache = SourceIconCache.shared

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color(uiColor: UIColor.secondarySystemBackground))
                    .frame(width: 160, height: 280)
            }
        }
        .task(id: SourceIconView.LoadID(url: url, generation: cache.retryGeneration)) {
            if loadedURL != url {
                image = nil
            }
            image = await SourceIconCache.shared.image(for: url)
            loadedURL = url
        }
    }
}
