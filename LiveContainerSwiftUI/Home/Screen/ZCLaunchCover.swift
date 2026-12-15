//
//  ZCLaunchCover.swift
//  LiveContainerSwiftUI
//

import SwiftUI
import UIKit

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

    private static func app(bundleId: String) -> LCAppModel? {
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

/// A guest window's launch cover: the sampled color with the
/// icon at the middle, a little above center — the Home Screen
/// zoom's settled card, held until the guest's first frame.
struct ZCLaunchCoverView: View {
    let bundleId: String
    let isDark: Bool
    /// How far above center the icon stands: the zoom card's
    /// resting offset in a full-screen window, none in a
    /// floating one.
    var iconOffsetY: CGFloat = HomeZoomAnimation.iconCenterYOffset

    var body: some View {
        ZStack {
            Color(uiColor: ZCLaunchCover.backgroundColor(bundleId: bundleId, isDark: isDark))
            if let icon = ZCLaunchCover.icon(bundleId: bundleId, isDark: isDark) {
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
