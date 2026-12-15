//
//  ZCLaunchCover.swift
//  LiveContainerSwiftUI
//

import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Launch milestones for guest apps, appended to
/// Documents/ZCLaunch.log (2.0.0.48): tap, card settled, window
/// created, scene ready, first frame, cover dismissed — so any
/// black gap left between tap and picture is measurable after
/// the fact instead of guessed at.
@objc(ZCLaunchLog)
final class ZCLaunchLog: NSObject {
    private static let lock = NSLock()

    @objc(record:)
    static func record(_ message: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = "\(stamp) \(message)\n"
        guard let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("ZCLaunch.log"),
              let data = line.data(using: .utf8) else {
            return
        }
        lock.lock()
        defer { lock.unlock() }
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url)
        }
    }
}

/// What a guest app's launch looks like before its first frame:
/// its icon on a color sampled from the icon's own border, the
/// way iOS's launch screens take the app's color. The Home
/// Screen zoom card settles into exactly this, and every guest
/// window holds it over its scene until the guest renders, so
/// the handoff from card to window to picture never crosses a
/// black frame (2.0.0.48).
@objc(ZCLaunchCover)
@MainActor
final class ZCLaunchCover: NSObject {
    /// The icon the cover shows: the app's Home Screen icon (the
    /// one the person gave it first), or the default icon when
    /// the app or its icon can't be found.
    @objc(iconForBundleId:isDark:)
    static func icon(bundleId: String, isDark: Bool) -> UIImage? {
        app(bundleId: bundleId)?.homeScreenIcon(isDark: isDark) ?? UIImage(named: "DefaultIcon")
    }

    /// The color behind the icon, sampled from the icon's
    /// border and kept, so repeated covers of one app match.
    /// The system background when there's no icon to sample.
    @objc(backgroundColorForBundleId:isDark:)
    static func backgroundColor(bundleId: String, isDark: Bool) -> UIColor {
        let key = "\(bundleId)|\(isDark)"
        if let cached = colorCache[key] {
            return cached
        }
        let color = icon(bundleId: bundleId, isDark: isDark).flatMap(borderColor(of:)) ?? .systemBackground
        colorCache[key] = color
        return color
    }

    private static var colorCache: [String: UIColor] = [:]

    static func app(bundleId: String) -> LCAppModel? {
        let model = DataManager.shared.model
        return model.apps.first { $0.appInfo.relativeBundlePath == bundleId }
            ?? model.hiddenApps.first { $0.appInfo.relativeBundlePath == bundleId }
    }

    /// The average color of the ring just inside the icon's
    /// rounded corners, drawn small first: the color the icon
    /// itself stands on.
    private static func borderColor(of image: UIImage) -> UIColor? {
        guard let picture = image.cgImage else {
            return nil
        }
        let side = 32
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(
                data: bytes.baseAddress, width: side, height: side,
                bitsPerComponent: 8, bytesPerRow: side * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                return false
            }
            context.interpolationQuality = .medium
            context.draw(picture, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else {
            return nil
        }
        let inset = side / 8
        var red = 0.0, green = 0.0, blue = 0.0, count = 0.0
        for y in inset..<(side - inset) {
            for x in inset..<(side - inset)
            where x == inset || y == inset || x == side - inset - 1 || y == side - inset - 1 {
                let i = (y * side + x) * 4
                let alpha = Double(pixels[i + 3]) / 255
                guard alpha > 0.5 else {
                    continue
                }
                red += Double(pixels[i]) / alpha
                green += Double(pixels[i + 1]) / alpha
                blue += Double(pixels[i + 2]) / alpha
                count += 1
            }
        }
        guard count > 0 else {
            return nil
        }
        return UIColor(red: red / count / 255, green: green / count / 255, blue: blue / count / 255, alpha: 1)
    }
}

/// What stands on a guest's launch cover before its first
/// frame (2.0.0.49): the guest's last picture when one was
/// kept, else the guest's own launch picture, else its icon
/// on its sampled color — iOS's order, so opening a guest
/// looks like its interface growing, the way the built-in
/// screens open, instead of an icon spreading first.
struct ZCCover {
    var image: UIImage?
    /// "snapshot", "launchscreen" or "icon".
    var source: String
    /// Seconds since the snapshot was taken; nil otherwise.
    var age: TimeInterval?
    var backgroundColor: UIColor
}

/// Keeps one picture of each guest's last screen for its next
/// launch cover (2.0.0.49). Pictures are taken as a guest
/// closes, goes home, backgrounds or enters the switcher —
/// the switcher's own stills, persisted — rendered at half
/// size and HEIC-compressed into the app group's caches, so
/// the system may purge them under storage pressure and a
/// missing picture only ever falls back to the launch
/// picture or the icon. The twenty most recently used guests
/// keep theirs; older pictures go. Single-task guests take
/// their own picture from inside (TweakLoader) into the same
/// folder under the same name.
@objc(ZCSnapshotStore)
@MainActor
final class ZCSnapshotStore: NSObject {
    static let maxSnapshots = 20

    static var directory: URL {
        if let group = LCSharedUtils.appGroupPath() {
            return group.appendingPathComponent("LiveContainer/Library/Caches/ZCLaunchSnapshots")
        }
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches.appendingPathComponent("ZCLaunchSnapshots")
    }

    private static func fileName(bundleId: String, container: String) -> String {
        func clean(_ value: String) -> String {
            value.replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: ":", with: "_")
        }
        return "\(clean(bundleId))__\(clean(container)).heic"
    }

    private static func fileURL(bundleId: String, container: String) -> URL {
        directory.appendingPathComponent(fileName(bundleId: bundleId, container: container))
    }

    /// Takes a guest's picture from its scene view and keeps
    /// it for the next launch. Rendering happens now, while
    /// the picture is on screen; encoding and writing go to a
    /// background queue so closing never waits on them.
    @objc(captureView:bundleId:container:reason:)
    static func capture(view: UIView, bundleId: String, container: String, reason: String) {
        guard !bundleId.isEmpty, !container.isEmpty,
              !view.bounds.isEmpty,
              let still = view.snapshotView(afterScreenUpdates: false) else {
            return
        }
        let size = CGSize(width: max(view.bounds.width / 2, 1),
                          height: max(view.bounds.height / 2, 1))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            still.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: false)
        }
        guard let picture = image.cgImage else {
            return
        }
        let url = fileURL(bundleId: bundleId, container: container)
        let dir = directory
        DispatchQueue.global(qos: .utility).async {
            guard let data = encode(picture) else {
                return
            }
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            do {
                try data.write(to: url, options: .atomic)
                ZCLaunchLog.record("snapshot captured reason=\(reason) bytes=\(data.count) bundle=\(bundleId)")
                evict()
            } catch {
                ZCLaunchLog.record("snapshot write failed reason=\(reason) bundle=\(bundleId)")
            }
        }
    }

    /// HEIC at a quality a half-size picture can't show, JPEG
    /// when HEIC encoding is unavailable.
    private static func encode(_ picture: CGImage) -> Data? {
        for type in [UTType.heic, UTType.jpeg] {
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
                continue
            }
            CGImageDestinationAddImage(destination, picture, [
                kCGImageDestinationLossyCompressionQuality: 0.7,
            ] as CFDictionary)
            if CGImageDestinationFinalize(destination), data.length > 0 {
                return data as Data
            }
        }
        return nil
    }

    /// Keeps the newest pictures only: past twenty guests,
    /// the least recently captured (or used) go first.
    private static func evict() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) else {
            return
        }
        let pictures = files.filter { $0.pathExtension == "heic" || $0.pathExtension == "jpg" }
        guard pictures.count > maxSnapshots else {
            return
        }
        let dated = pictures.map { url -> (URL, Date) in
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                ?? .distantPast
            return (url, date)
        }.sorted { $0.1 < $1.1 }
        for (url, _) in dated.prefix(pictures.count - maxSnapshots) {
            try? fm.removeItem(at: url)
            ZCLaunchLog.record("snapshot evicted file=\(url.lastPathComponent)")
        }
    }

    private static var imageCache: [String: (stamp: Date, image: UIImage)] = [:]

    /// The kept picture for a guest and how old it is. Using
    /// it counts as use: its date is refreshed so eviction
    /// keeps the guests actually opened.
    static func snapshot(bundleId: String, container: String) -> (image: UIImage, age: TimeInterval)? {
        guard !container.isEmpty else {
            return nil
        }
        let url = fileURL(bundleId: bundleId, container: container)
        guard let stamp = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else {
            return nil
        }
        let key = url.path
        let image: UIImage?
        if let cached = imageCache[key], cached.stamp == stamp {
            image = cached.image
        } else {
            image = UIImage(contentsOfFile: url.path)
            if let image {
                imageCache[key] = (stamp, image)
            }
        }
        guard let image else {
            return nil
        }
        let age = Date().timeIntervalSince(stamp)
        if age > 60 {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        }
        return (image, age)
    }

    /// The guest's own launch picture, as iOS shows it while
    /// the app starts: the UILaunchScreen image, else the
    /// largest legacy launch image, else a LaunchImage asset.
    /// A storyboard launch screen can't be rendered here and
    /// falls through to the icon.
    static func launchScreen(bundleId: String) -> (image: UIImage, color: UIColor?)? {
        guard let app = ZCLaunchCover.app(bundleId: bundleId),
              let bundlePath = app.appInfo.bundlePath(),
              let bundle = Bundle(path: bundlePath),
              let info = bundle.infoDictionary else {
            return nil
        }
        if let screen = info["UILaunchScreen"] as? [String: Any] {
            let color = (screen["UIColorName"] as? String).flatMap { UIColor(named: $0, in: bundle, compatibleWith: nil) }
            if let name = screen["UIImageName"] as? String,
               let image = UIImage(named: name, in: bundle, compatibleWith: nil) {
                return (image, color)
            }
            if let color {
                // A launch screen of color alone still beats
                // the icon's sampled color: it is the app's.
                return (solidImage(color), color)
            }
        }
        if let entries = info["UILaunchImages"] as? [[String: Any]] {
            let portrait = entries.filter {
                ($0["UILaunchImageOrientation"] as? String) != "Landscape"
            }
            let best = portrait.max { area($0) < area($1) }
            if let name = best?["UILaunchImageName"] as? String {
                for candidate in [name, "\(name).png", "\(name)@3x.png", "\(name)@2x.png"] {
                    if let path = bundle.path(forResource: candidate, ofType: nil),
                       let image = UIImage(contentsOfFile: path) {
                        return (image, nil)
                    }
                }
            }
        }
        if let image = UIImage(named: "LaunchImage", in: bundle, compatibleWith: nil) {
            return (image, nil)
        }
        return nil
    }

    private static func area(_ entry: [String: Any]) -> CGFloat {
        guard let text = entry["UILaunchImageSize"] as? String else {
            return 0
        }
        let size = NSCoder.cgSize(for: text)
        return size.width * size.height
    }

    private static func solidImage(_ color: UIColor) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
    }

    private static var coverCache: [String: (stamp: Date, cover: ZCCover)] = [:]

    /// Resolves a guest's launch cover in iOS's order: kept
    /// picture, launch picture, icon. Resolved covers are
    /// kept briefly: the zoom card asks every frame, and a
    /// launch only needs the answer it started with.
    static func cover(bundleId: String, container: String, isDark: Bool) -> ZCCover {
        let key = "\(bundleId)|\(container)|\(isDark)"
        if let cached = coverCache[key], Date().timeIntervalSince(cached.stamp) < 5 {
            return cached.cover
        }
        let resolved: ZCCover
        if let kept = snapshot(bundleId: bundleId, container: container) {
            resolved = ZCCover(image: kept.image, source: "snapshot", age: kept.age,
                               backgroundColor: ZCLaunchCover.backgroundColor(bundleId: bundleId, isDark: isDark))
        } else if let launch = launchScreen(bundleId: bundleId) {
            resolved = ZCCover(image: launch.image, source: "launchscreen", age: nil,
                               backgroundColor: launch.color
                                   ?? ZCLaunchCover.backgroundColor(bundleId: bundleId, isDark: isDark))
        } else {
            resolved = ZCCover(image: nil, source: "icon", age: nil,
                               backgroundColor: ZCLaunchCover.backgroundColor(bundleId: bundleId, isDark: isDark))
        }
        coverCache[key] = (Date(), resolved)
        return resolved
    }

    /// The cover's picture for the ObjC window code; nil when
    /// the cover is the icon.
    @objc(coverImageForBundleId:container:)
    static func coverImage(bundleId: String, container: String) -> UIImage? {
        cover(bundleId: bundleId, container: container, isDark: false).image
    }

    /// The cover's source for the ObjC window code, for the
    /// handoff's crossfade and the log.
    @objc(coverSourceForBundleId:container:)
    static func coverSource(bundleId: String, container: String) -> String {
        cover(bundleId: bundleId, container: container, isDark: false).source
    }

    /// A guest leaving takes its pictures with it.
    @objc(deleteSnapshotsForBundleId:)
    static func deleteSnapshots(bundleId: String) {
        let fm = FileManager.default
        let prefix = bundleId.replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_") + "__"
        guard let files = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return
        }
        for url in files where url.lastPathComponent.hasPrefix(prefix) {
            try? fm.removeItem(at: url)
            imageCache[url.path] = nil
        }
        ZCLaunchLog.record("snapshots deleted bundle=\(bundleId)")
    }
}

/// A guest window's launch cover: its last picture or launch
/// picture full-bleed when one stands (2.0.0.49), else the
/// sampled color with the icon at the middle, a little above
/// center — the Home Screen zoom's settled card, held until
/// the guest's first frame.
struct ZCLaunchCoverView: View {
    let bundleId: String
    var container: String = ""
    let isDark: Bool
    /// How far above center the icon stands: the zoom card's
    /// resting offset in a full-screen window, none in a
    /// floating one.
    var iconOffsetY: CGFloat = HomeZoomAnimation.iconCenterYOffset

    var body: some View {
        let cover = ZCSnapshotStore.cover(bundleId: bundleId, container: container, isDark: isDark)
        ZStack {
            Color(uiColor: cover.backgroundColor)
            if let image = cover.image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else if let icon = ZCLaunchCover.icon(bundleId: bundleId, isDark: isDark) {
                Image(uiImage: icon)
                    .resizable()
                    .frame(width: HomeZoomAnimation.windowIconSize,
                           height: HomeZoomAnimation.windowIconSize)
                    .clipShape(RoundedRectangle(
                        cornerRadius: HomeZoomAnimation.windowIconSize * HomeDesign.iconCornerFraction,
                        style: .continuous))
                    .offset(y: iconOffsetY)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension Notification.Name {
    /// A native multitask window's launch cover is on screen;
    /// the userInfo carries the window's dataUUID. The Home
    /// Screen zoom card hands off to the window then.
    static let zcLaunchCoverReady = Notification.Name("ZCLaunchCoverReady")
}
