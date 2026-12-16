//
//  LCWallpaperStore.swift
//  LiveContainerSwiftUI
//
//  The app list's wallpaper: a photo, a Live Photo, or a
//  video chosen in Settings > Wallpaper, or nothing, which
//  leaves the app list on its default background. Ported
//  from zContainer's WallpaperStore / WallpaperFile
//  (Home/Wallpaper), minus the blurred copy and brightness
//  measuring zContainer's Home Screen search and icon
//  labels need: LC's app list shows opaque banners over
//  the wallpaper, so the media itself, prepared once, is
//  all it takes. A photo is kept as a JPEG no bigger than
//  the largest screens need; a video (or a Live Photo's
//  paired video) is transcoded to a bounded H.264 MP4
//  with a JPEG poster frame beside it, which doubles as
//  the settings preview and the picture shown until the
//  video's first frame is ready. Everything lives in
//  Application Support and is prepared off the main
//  thread.
//

import AVFoundation
import ImageIO
import SwiftUI
import UIKit

/// Why media couldn't become the wallpaper.
enum LCWallpaperError: LocalizedError {
    /// The photo isn't a picture iOS can read.
    case unreadable
    /// The video or Live Photo isn't media iOS can read.
    case unreadableMedia
    /// The video stays too big to keep as wallpaper even
    /// after transcoding (or can't be transcoded and the
    /// original is too big to keep as-is).
    case tooLarge

    var errorDescription: String? {
        switch self {
        case .unreadable:
            "lc.settings.wallpaper.unreadable".loc
        case .unreadableMedia:
            "lc.settings.wallpaper.unreadableMedia".loc
        case .tooLarge:
            "lc.settings.wallpaper.tooLarge".loc
        }
    }
}

/// What kind of media the wallpaper is. A Live Photo is
/// kept as its paired video, so it counts as a video here.
enum LCWallpaperMediaType: String {
    case image
    case video
}

/// What the app list shows behind its banners. The decoded
/// photo (or a video's poster frame) is kept here, ready
/// to draw, so tab switches and scrolling never decode it
/// again; a video wallpaper also keeps its file's URL for
/// the background view's player.
final class LCWallpaperStore: ObservableObject {
    static let shared = LCWallpaperStore()

    /// The wallpaper's picture, ready to draw: the photo
    /// itself, or a video's poster frame. Nil when no
    /// wallpaper is set, and until the saved one has
    /// loaded.
    @Published private(set) var image: UIImage?

    /// The wallpaper video's file, when the wallpaper is
    /// a video (or a Live Photo). Nil otherwise.
    @Published private(set) var videoURL: URL?

    /// Whether the wallpaper is a photo or a video.
    @Published private(set) var mediaType: LCWallpaperMediaType = .image

    /// Whether the wallpaper is media the person chose.
    @Published private(set) var isCustom = false

    /// Whether a new wallpaper is being made from media.
    @Published private(set) var isPreparing = false

    /// How far a video wallpaper's transcode has got, 0
    /// to 1. Nil while a photo is being made (that's
    /// quick) and when nothing is being made.
    @Published private(set) var prepareProgress: Double?

    /// Whether the wallpaper is dimmed a little while
    /// Dark Mode is on, so text over its bright parts
    /// stays readable, as on iOS. On until it's turned
    /// off.
    @Published var dimsInDarkMode: Bool {
        didSet {
            UserDefaults.standard.set(dimsInDarkMode, forKey: Self.dimmedKey)
        }
    }

    /// The defaults key `dimsInDarkMode` is saved under.
    private static let dimmedKey = "LCWallpaperDimmed"

    /// The defaults key the media type is saved under. A
    /// wallpaper saved before videos existed has no value
    /// here, and is a photo.
    private static let mediaTypeKey = LCWallpaperFile.mediaTypeKey

    /// How much Dark Mode dims the wallpaper: a black
    /// layer at this opacity over it (zContainer's
    /// HomeDesign.wallpaperDimming).
    static let dimming = 0.22

    /// How wallpaper changes settle: zContainer's
    /// HomeDesign.modeChange, a 0.3 second spring with no
    /// bounce, spelled with the pre-iOS 17 spring
    /// initializer LC's deployment target needs.
    static let modeChange = Animation.spring(response: 0.3, dampingFraction: 1.0)

    /// Counts the wallpapers set, and the times the
    /// default is chosen again, so one that finishes
    /// loading or being made late can't replace a newer
    /// one. Only touched on the main thread.
    private var generation = 0

    private init() {
        dimsInDarkMode = UserDefaults.standard.object(forKey: Self.dimmedKey) as? Bool ?? true
        load()
    }

    /// Makes a photo's data the wallpaper. Throws when it
    /// isn't a picture iOS can read, leaving the wallpaper
    /// as it was. Media or the default chosen while it's
    /// being made wins, and this one is dropped. The
    /// store's state is only ever touched on the main
    /// thread: each step below hops there, as zContainer's
    /// @MainActor store has the compiler arrange.
    func set(_ data: Data) async throws {
        let setting = await MainActor.run { () -> Int in
            self.generation += 1
            self.isPreparing = true
            self.prepareProgress = nil
            return self.generation
        }
        do {
            let (image, jpeg) = try await Task.detached(priority: .userInitiated) {
                try LCWallpaperFile.make(data)
            }.value
            // Use Default, or media chosen after this one,
            // came later and wins. Saving here on the main
            // thread, with no wait after the check, keeps
            // the files in the order useDefault removes
            // them in.
            try await MainActor.run {
                guard setting == self.generation else {
                    return
                }
                try LCWallpaperFile.save(jpeg)
                LCWallpaperFile.removeVideo()
                UserDefaults.standard.set(LCWallpaperMediaType.image.rawValue, forKey: Self.mediaTypeKey)
                self.image = image
                self.videoURL = nil
                self.mediaType = .image
                self.isCustom = true
            }
        } catch {
            await MainActor.run {
                // Media chosen after this one is still
                // being made, and owns the spinner.
                if setting == self.generation {
                    self.isPreparing = false
                    self.prepareProgress = nil
                }
            }
            throw error
        }
        await MainActor.run {
            if setting == self.generation {
                self.isPreparing = false
                self.prepareProgress = nil
            }
        }
    }

    /// Makes a video file the wallpaper: transcoded to a
    /// bounded H.264 MP4 with a poster frame beside it.
    /// `stillData` is a Live Photo's still picture, used
    /// as the poster when there is one; without it the
    /// poster is a frame of the video. The source file is
    /// the picker's temporary copy and is deleted here,
    /// whatever happens. Throws when the video can't be
    /// read or stays too big, leaving the wallpaper as it
    /// was. Media or the default chosen while it's being
    /// made wins, and this one is dropped.
    func setVideo(from source: URL, stillData: Data?) async throws {
        let setting = await MainActor.run { () -> Int in
            self.generation += 1
            self.isPreparing = true
            self.prepareProgress = 0
            return self.generation
        }
        do {
            let prepared = try await LCWallpaperVideo.prepare(source: source, stillData: stillData) { progress in
                Task { @MainActor in
                    // A newer wallpaper owns the progress.
                    if setting == self.generation {
                        self.prepareProgress = progress
                    }
                }
            }
            // Use Default, or media chosen after this one,
            // came later and wins. Saving here on the main
            // thread, with no wait after the check, keeps
            // the files in the order useDefault removes
            // them in.
            let committed = try await MainActor.run { () -> Bool in
                guard setting == self.generation else {
                    return false
                }
                let url = try LCWallpaperFile.saveVideo(prepared.video, poster: prepared.posterJPEG)
                UserDefaults.standard.set(LCWallpaperMediaType.video.rawValue, forKey: Self.mediaTypeKey)
                self.image = prepared.posterImage
                self.videoURL = url
                self.mediaType = .video
                self.isCustom = true
                return true
            }
            if !committed {
                // Superseded, not a failure: the newer
                // wallpaper is on its way, so drop this
                // one's files without reporting an error.
                try? FileManager.default.removeItem(at: prepared.video)
                try? FileManager.default.removeItem(at: source)
                return
            }
        } catch {
            await MainActor.run {
                // Media chosen after this one is still
                // being made, and owns the spinner.
                if setting == self.generation {
                    self.isPreparing = false
                    self.prepareProgress = nil
                }
            }
            try? FileManager.default.removeItem(at: source)
            throw error
        }
        try? FileManager.default.removeItem(at: source)
        await MainActor.run {
            if setting == self.generation {
                self.isPreparing = false
                self.prepareProgress = nil
            }
        }
    }

    /// Goes back to the default look: no wallpaper.
    func useDefault() {
        DispatchQueue.main.async { [self] in
            generation += 1
            isPreparing = false
            prepareProgress = nil
            LCWallpaperFile.remove()
            UserDefaults.standard.removeObject(forKey: Self.mediaTypeKey)
            image = nil
            videoURL = nil
            mediaType = .image
            isCustom = false
        }
    }

    /// Loads the saved wallpaper off the main thread. The
    /// wallpaper shows as soon as it's decoded. A video
    /// whose file has gone missing falls back to its
    /// poster as a photo wallpaper, so something of the
    /// chosen wallpaper survives.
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
            self.image = loaded.image
            self.videoURL = loaded.videoURL
            self.mediaType = loaded.videoURL == nil ? .image : .video
            self.isCustom = true
        }
    }
}

/// A saved wallpaper, loaded: its picture (the photo, or
/// a video's poster), and its video file when it has one.
struct LCWallpaperLoaded {
    let image: UIImage
    let videoURL: URL?
}

/// The wallpaper's files: in Application Support a JPEG
/// made from the chosen photo (or a video's poster frame),
/// turned upright and made no bigger than the largest
/// screens need, so it loads quickly and doesn't hold a
/// 48 megapixel photo in memory; and, for a video
/// wallpaper, its transcoded MP4 beside the poster.
enum LCWallpaperFile {
    /// The defaults key the saved wallpaper's media type
    /// is under.
    static let mediaTypeKey = "LCWallpaperMediaType"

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

    /// The extensions a saved wallpaper video can have:
    /// MP4 from transcoding, or the original's when a
    /// video too small to bother transcoding couldn't be
    /// transcoded and was kept as-is.
    private static let videoExtensions = ["mp4", "mov", "m4v"]

    private static var directory: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("LCWallpaper", isDirectory: true)
    }

    private static var url: URL? {
        directory?.appendingPathComponent("Wallpaper.jpg")
    }

    private static func videoURL(extension ext: String) -> URL? {
        directory?.appendingPathComponent("Wallpaper.\(ext)")
    }

    /// The saved wallpaper video's file, when there is
    /// one.
    static var savedVideoURL: URL? {
        for ext in videoExtensions {
            if let candidate = videoURL(extension: ext),
               FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    /// The saved wallpaper, decoded for drawing, or nil
    /// when there's none. The saved media type says
    /// whether the JPEG is the wallpaper or a video's
    /// poster; no saved type (a wallpaper from before
    /// videos) means the JPEG is the wallpaper.
    static func load() -> LCWallpaperLoaded? {
        guard let url, let image = UIImage(contentsOfFile: url.path)?.preparingForDisplay() else {
            return nil
        }
        let savedType = UserDefaults.standard.string(forKey: mediaTypeKey)
            .flatMap(LCWallpaperMediaType.init(rawValue:))
        guard savedType == .video, let video = savedVideoURL else {
            return LCWallpaperLoaded(image: image, videoURL: nil)
        }
        return LCWallpaperLoaded(image: image, videoURL: video)
    }

    /// Makes a wallpaper picture from a photo's data: the
    /// picture decoded for drawing, and the JPEG to save
    /// it as.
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

    /// Saves a wallpaper picture `make` made in place of
    /// the last one.
    static func save(_ jpeg: Data) throws {
        guard let directory, let url else {
            throw LCWallpaperError.unreadable
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try jpeg.write(to: url, options: .atomic)
    }

    /// Puts a prepared wallpaper video and its poster in
    /// place of the last wallpaper, and returns the
    /// video's saved file. The prepared video file is
    /// moved, not copied, so it's gone from where it was.
    static func saveVideo(_ prepared: URL, poster jpeg: Data) throws -> URL {
        guard let directory else {
            throw LCWallpaperError.unreadableMedia
        }
        let ext = prepared.pathExtension.lowercased()
        guard videoExtensions.contains(ext), let destination = videoURL(extension: ext) else {
            throw LCWallpaperError.unreadableMedia
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // The poster first: if the video move then fails,
        // what's saved is still a picture wallpaper, not
        // a video pointing at a stale poster.
        try save(jpeg)
        removeVideo()
        try FileManager.default.moveItem(at: prepared, to: destination)
        return destination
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

    /// Deletes the saved wallpaper video, whichever
    /// extension it has.
    static func removeVideo() {
        for ext in videoExtensions {
            if let candidate = videoURL(extension: ext) {
                try? FileManager.default.removeItem(at: candidate)
            }
        }
    }

    /// Deletes the saved wallpaper, picture and video.
    static func remove() {
        if let url {
            try? FileManager.default.removeItem(at: url)
        }
        removeVideo()
    }
}

/// Making a video into a wallpaper: a bounded H.264 MP4
/// and a poster frame. The whole video is kept; the bound
/// is its size on screen (at most 1080p, and 720p for
/// anything bigger, which a wallpaper behind app banners
/// doesn't need more than) and its bytes on disk.
enum LCWallpaperVideo {
    /// A prepared wallpaper video: its file (in a
    /// temporary place, for the store to put away), and
    /// its poster picture and JPEG.
    struct Prepared {
        let video: URL
        let posterImage: UIImage
        let posterJPEG: Data
    }

    /// The biggest an untranscodable original may be to
    /// be kept as-is: 50 MB.
    private static let maximumOriginalBytes = 50 * 1024 * 1024

    /// The biggest a transcoded wallpaper may be: 200 MB.
    /// Past that it's a film, not a wallpaper, however
    /// short its sides are.
    private static let maximumTranscodedBytes = 200 * 1024 * 1024

    /// Prepares a video file as a wallpaper. `stillData`,
    /// a Live Photo's still picture, becomes the poster
    /// when it can be read; otherwise the poster is a
    /// frame near the video's start. `progress` is called
    /// with the transcode's progress, 0 to 1, from
    /// whatever thread the export reports on.
    static func prepare(source: URL, stillData: Data?, progress: @escaping (Double) -> Void) async throws -> Prepared {
        let asset = AVURLAsset(url: source)
        guard asset.tracks(withMediaType: .video).first != nil,
              asset.duration.isNumeric, asset.duration.seconds > 0 else {
            throw LCWallpaperError.unreadableMedia
        }

        let video = try await transcode(asset: asset, source: source, progress: progress)
        do {
            let poster = try makePoster(asset: asset, stillData: stillData)
            return Prepared(video: video, posterImage: poster.image, posterJPEG: poster.jpeg)
        } catch {
            try? FileManager.default.removeItem(at: video)
            throw error
        }
    }

    /// Transcodes the video to a temporary H.264 MP4 at
    /// most 1080p (720p when the source is bigger than
    /// that, so a 4K clip's wallpaper stays light), and
    /// returns its file. When transcoding isn't possible,
    /// a small enough original is copied as-is instead; a
    /// big one is refused.
    private static func transcode(asset: AVURLAsset, source: URL, progress: @escaping (Double) -> Void) async throws -> URL {
        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("LCWallpaper-\(UUID().uuidString).mp4")
        let preset = preset(for: asset)
        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
            progress(1)
            return try keepOriginal(source)
        }
        session.outputURL = output
        session.outputFileType = .mp4
        session.shouldOptimizeForNetworkUse = false

        // The export reports no progress of its own, so
        // poll it while it runs.
        let polling = Task {
            while !Task.isCancelled {
                progress(Double(session.progress))
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
        await session.runExport()
        polling.cancel()
        progress(1)

        guard session.status == .completed else {
            try? FileManager.default.removeItem(at: output)
            return try keepOriginal(source)
        }
        guard let size = fileSize(output), size <= maximumTranscodedBytes else {
            try? FileManager.default.removeItem(at: output)
            throw LCWallpaperError.tooLarge
        }
        return output
    }

    /// The export preset for a video's displayed size: at
    /// most 1080p, and 720p for sources bigger than 1080p
    /// or no bigger than 720p. The presets never grow a
    /// video, so a small one keeps its size.
    private static func preset(for asset: AVAsset) -> String {
        guard let track = asset.tracks(withMediaType: .video).first else {
            return AVAssetExportPreset1280x720
        }
        let displayed = track.naturalSize.applying(track.preferredTransform)
        let longSide = max(abs(displayed.width), abs(displayed.height))
        if longSide > 1280, longSide <= 1920 {
            return AVAssetExportPreset1920x1080
        }
        return AVAssetExportPreset1280x720
    }

    /// Keeps a video that couldn't be transcoded, by
    /// copying it to a temporary file, when it's small
    /// enough; refuses a big one.
    private static func keepOriginal(_ source: URL) throws -> URL {
        let ext = source.pathExtension.lowercased()
        guard ["mp4", "mov", "m4v"].contains(ext),
              let size = fileSize(source), size <= maximumOriginalBytes else {
            throw LCWallpaperError.tooLarge
        }
        let copy = FileManager.default.temporaryDirectory
            .appendingPathComponent("LCWallpaper-\(UUID().uuidString).\(ext)")
        do {
            try FileManager.default.copyItem(at: source, to: copy)
        } catch {
            throw LCWallpaperError.unreadableMedia
        }
        return copy
    }

    /// The poster's picture and JPEG: the Live Photo's
    /// still when there is a readable one, else a frame
    /// near the video's start, made the same way a photo
    /// wallpaper is.
    private static func makePoster(asset: AVAsset, stillData: Data?) throws -> (image: UIImage, jpeg: Data) {
        if let stillData, let poster = try? LCWallpaperFile.make(stillData) {
            return poster
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 3000, height: 3000)
        let at = CMTime(seconds: min(0.1, asset.duration.seconds / 2), preferredTimescale: 600)
        guard let frame = try? generator.copyCGImage(at: at, actualTime: nil),
              let jpeg = UIImage(cgImage: frame).jpegData(compressionQuality: 0.9),
              let poster = try? LCWallpaperFile.make(jpeg) else {
            throw LCWallpaperError.unreadableMedia
        }
        return poster
    }

    private static func fileSize(_ url: URL) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int
    }
}

private extension AVAssetExportSession {
    /// Runs the export and waits for it to finish.
    func runExport() async {
        await withCheckedContinuation { continuation in
            exportAsynchronously {
                continuation.resume()
            }
        }
    }
}
