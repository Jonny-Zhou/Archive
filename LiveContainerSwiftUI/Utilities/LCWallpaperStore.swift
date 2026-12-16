//
//  LCWallpaperStore.swift
//  LiveContainerSwiftUI
//
//  The app list's wallpaper: a photo chosen in Settings >
//  Wallpaper, or nothing, which leaves the app list on its
//  default background. Ported from zContainer's
//  WallpaperStore / WallpaperFile (Home/Wallpaper), minus
//  the blurred copy and brightness measuring zContainer's
//  Home Screen search and icon labels need: LC's app list
//  shows opaque banners over the wallpaper, so the photo
//  itself, decoded once, is all it takes. A photo is kept
//  as a JPEG no bigger than the largest screens need, in
//  Application Support, and loaded off the main thread.
//

import ImageIO
import SwiftUI
import UIKit

/// Why a photo couldn't become the wallpaper.
enum LCWallpaperError: LocalizedError {
    /// The photo isn't a picture iOS can read.
    case unreadable

    var errorDescription: String? {
        switch self {
        case .unreadable:
            "lc.settings.wallpaper.unreadable".loc
        }
    }
}

/// What the app list shows behind its banners. The decoded
/// photo is kept here, ready to draw, so tab switches and
/// scrolling never decode it again.
final class LCWallpaperStore: ObservableObject {
    static let shared = LCWallpaperStore()

    /// The wallpaper, ready to draw. Nil when no photo is
    /// set, and until the saved one has loaded.
    @Published private(set) var image: UIImage?

    /// Whether the wallpaper is a photo the person chose.
    @Published private(set) var isCustom = false

    /// Whether a new wallpaper is being made from a photo.
    @Published private(set) var isPreparing = false

    /// Whether the photo is dimmed a little while Dark Mode
    /// is on, so text over its bright parts stays readable,
    /// as on iOS. On until it's turned off.
    @Published var dimsInDarkMode: Bool {
        didSet {
            UserDefaults.standard.set(dimsInDarkMode, forKey: Self.dimmedKey)
        }
    }

    /// The defaults key `dimsInDarkMode` is saved under.
    private static let dimmedKey = "LCWallpaperDimmed"

    /// How much Dark Mode dims the photo: a black layer at
    /// this opacity over it (zContainer's
    /// HomeDesign.wallpaperDimming).
    static let dimming = 0.22

    /// How wallpaper changes settle: zContainer's
    /// HomeDesign.modeChange, a 0.3 second spring with no
    /// bounce, spelled with the pre-iOS 17 spring
    /// initializer LC's deployment target needs.
    static let modeChange = Animation.spring(response: 0.3, dampingFraction: 1.0)

    /// Counts the wallpapers set, and the times the default
    /// is chosen again, so one that finishes loading or
    /// being made late can't replace a newer one. Only
    /// touched on the main thread.
    private var generation = 0

    private init() {
        dimsInDarkMode = UserDefaults.standard.object(forKey: Self.dimmedKey) as? Bool ?? true
        load()
    }

    /// Makes a photo's data the wallpaper. Throws when it
    /// isn't a picture iOS can read, leaving the wallpaper
    /// as it was. A photo or the default chosen while it's
    /// being made wins, and this one is dropped. The
    /// store's state is only ever touched on the main
    /// thread: each step below hops there, as zContainer's
    /// @MainActor store has the compiler arrange.
    func set(_ data: Data) async throws {
        let setting = await MainActor.run { () -> Int in
            self.generation += 1
            self.isPreparing = true
            return self.generation
        }
        do {
            let (image, jpeg) = try await Task.detached(priority: .userInitiated) {
                try LCWallpaperFile.make(data)
            }.value
            // Use Default, or a photo chosen after this one,
            // came later and wins. Saving here on the main
            // thread, with no wait after the check, keeps
            // the file in the order useDefault removes it in.
            try await MainActor.run {
                guard setting == self.generation else {
                    return
                }
                try LCWallpaperFile.save(jpeg)
                self.image = image
                self.isCustom = true
            }
        } catch {
            await MainActor.run {
                // A photo chosen after this one is still
                // being made, and owns the spinner.
                if setting == self.generation {
                    self.isPreparing = false
                }
            }
            throw error
        }
        await MainActor.run {
            if setting == self.generation {
                self.isPreparing = false
            }
        }
    }

    /// Goes back to the default look: no wallpaper.
    func useDefault() {
        DispatchQueue.main.async { [self] in
            generation += 1
            isPreparing = false
            LCWallpaperFile.remove()
            image = nil
            isCustom = false
        }
    }

    /// Loads the saved photo off the main thread. The
    /// wallpaper shows as soon as it's decoded.
    private func load() {
        let loading = generation
        Task { @MainActor in
            let loaded = await Task.detached(priority: .userInitiated) {
                LCWallpaperFile.load()
            }.value
            // A wallpaper set meanwhile is newer than this one.
            guard loading == self.generation, let loaded else {
                return
            }
            self.image = loaded
            self.isCustom = true
        }
    }
}

/// The wallpaper's file: in Application Support a JPEG made
/// from the chosen photo, turned upright and made no bigger
/// than the largest screens need, so it loads quickly and
/// doesn't hold a 48 megapixel photo in memory.
enum LCWallpaperFile {
    /// The longest side, in pixels, a wallpaper is made at
    /// on iPhone: a little more than the largest iPhone
    /// screen. iPads never go below it either.
    private static let maximumPixelSize = 3000

    /// The longest side of the largest iPad screen, in
    /// pixels: the 13 inch iPad Pro's 2752. The photo's
    /// short side has to reach it, since an iPad turns and
    /// a photo then fills the screen along its short side.
    private static let padScreenLongSide = 2752

    /// The longest side, in pixels, a wallpaper is made at
    /// on iPad, however long and narrow the photo, so a
    /// panorama doesn't take up a lot of memory.
    private static let padMaximumPixelSize = 4096

    /// The JPEG quality the wallpaper is saved at.
    private static let quality = 0.9

    private static var directory: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("LCWallpaper", isDirectory: true)
    }

    private static var url: URL? {
        directory?.appendingPathComponent("Wallpaper.jpg")
    }

    /// The saved wallpaper, decoded for drawing, or nil
    /// when there's none.
    static func load() -> UIImage? {
        guard let url else {
            return nil
        }
        return UIImage(contentsOfFile: url.path)?.preparingForDisplay()
    }

    /// Makes a wallpaper from a photo's data: the picture
    /// decoded for drawing, and the JPEG to save it as.
    static func make(_ data: Data) throws -> (image: UIImage, jpeg: Data) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw LCWallpaperError.unreadable
        }
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: pixelSize(for: source)
        ] as CFDictionary
        guard let picture = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else {
            throw LCWallpaperError.unreadable
        }
        let image = UIImage(cgImage: picture)
        guard let jpeg = image.jpegData(compressionQuality: quality) else {
            throw LCWallpaperError.unreadable
        }
        return (image.preparingForDisplay() ?? image, jpeg)
    }

    /// Saves a wallpaper `make` made in place of the last one.
    static func save(_ jpeg: Data) throws {
        guard let directory, let url else {
            throw LCWallpaperError.unreadable
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try jpeg.write(to: url, options: .atomic)
    }

    /// The longest side, in pixels, to make a photo's
    /// wallpaper at. On iPhone it's always
    /// `maximumPixelSize`. On iPad it's enough for the
    /// photo's short side to cover the largest iPad's long
    /// side, so the wallpaper stays sharp in both
    /// orientations, up to `padMaximumPixelSize`. A photo
    /// smaller than that keeps its own size, since
    /// thumbnails never grow.
    private static func pixelSize(for source: CGImageSource) -> Int {
        guard
            !SharedModel.isPhone,
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int,
            width > 0, height > 0
        else {
            return maximumPixelSize
        }
        let long = max(width, height)
        let short = min(width, height)
        let covering = (padScreenLongSide * long + short - 1) / short
        return min(max(covering, maximumPixelSize), padMaximumPixelSize)
    }

    /// Deletes the saved wallpaper.
    static func remove() {
        guard let url else {
            return
        }
        try? FileManager.default.removeItem(at: url)
    }
}
