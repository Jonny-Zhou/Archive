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

    /// Whether the current video wallpaper came from a
    /// Live Photo (kept as its paired video). A Live Photo
    /// has no resolution or frame rate choices — those
    /// belong to plain videos — so the settings hide them
    /// while this is true.
    @Published private(set) var sourceIsLivePhoto = false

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

    /// The longest side, in pixels, a video wallpaper is
    /// transcoded to at most, as the resolution choice
    /// spells it: 480, 720, or 1080. 720 until it's
    /// changed, which is all a wallpaper behind app
    /// banners needs.
    @Published private(set) var videoResolution: Int {
        didSet {
            UserDefaults.standard.set(videoResolution, forKey: LCWallpaperFile.videoResolutionKey)
        }
    }

    /// The most frames per second a video wallpaper is
    /// transcoded to: 25, 60, or 120. 60 until it's
    /// changed.
    @Published private(set) var videoFPS: Int {
        didSet {
            UserDefaults.standard.set(videoFPS, forKey: LCWallpaperFile.videoFPSKey)
        }
    }

    /// The current video wallpaper's source frame rate,
    /// rounded, when it's known. Nil for a photo
    /// wallpaper, and for a video set before source
    /// rates were kept until its file is read again.
    @Published private(set) var videoSourceFPS: Int?

    /// The frame rate the current video wallpaper
    /// actually plays at: the slower of its source rate
    /// and the chosen cap, since transcoding never
    /// duplicates frames to reach a higher cap. Nil
    /// when the source rate isn't known.
    var effectiveVideoFPS: Int? {
        videoSourceFPS.map { min($0, videoFPS) }
    }

    /// The highest frame-rate cap worth offering for
    /// the current source: transcoding never duplicates
    /// frames, so a cap above the source rate changes
    /// nothing. Source ≤30 → 30 only; ≤60 → 30/60;
    /// above 60 → all. Unknown source allows all.
    var maxSelectableVideoFPS: Int {
        guard let source = videoSourceFPS else {
            return 120
        }
        return source <= 30 ? 30 : source <= 60 ? 60 : 120
    }

    /// Applies the default selection for a newly
    /// picked video: 720P and 60Hz — 30Hz when the
    /// source itself runs slower than 60, so the
    /// default never sits above the source's tier.
    /// A choice the user made explicitly in settings
    /// is preserved (the commit's clamp still keeps
    /// it inside what the source can use). The
    /// explicit flags are materialized either way,
    /// so later picks read them directly.
    private func applyNewVideoDefaults(sourceFPS: Int?) {
        let resolutionExplicit = LCWallpaperFile.videoResolutionIsExplicit
        let fpsExplicit = LCWallpaperFile.videoFPSIsExplicit
        if !resolutionExplicit {
            videoResolution = 720
        }
        if !fpsExplicit {
            videoFPS = (sourceFPS ?? 60) < 60 ? 30 : 60
        }
        UserDefaults.standard.set(resolutionExplicit, forKey: LCWallpaperFile.videoResolutionExplicitKey)
        UserDefaults.standard.set(fpsExplicit, forKey: LCWallpaperFile.videoFPSExplicitKey)
    }

    /// Keeps the chosen cap inside what the current
    /// source can use, clamping to the highest allowed
    /// (and re-transcoding) when a slower source made
    /// the old choice meaningless.
    private func clampVideoFPSSelection() {
        if videoFPS > maxSelectableVideoFPS {
            setVideoFPS(maxSelectableVideoFPS)
        }
    }

    /// The stored video's pixel size (its track's
    /// natural size with rotation applied), read off
    /// the main thread during loads. Nil for a photo
    /// wallpaper, whose picture carries its own size.
    /// The settings preview badges it top-left.
    @Published private(set) var videoPixelSize: CGSize?

    /// The stored wallpaper's pixel size for the
    /// settings preview badge: the video's track size,
    /// or the picture's own pixels.
    var wallpaperPixelSize: CGSize? {
        if mediaType == .video {
            return videoPixelSize
        }
        guard let cgImage = image?.cgImage else {
            return nil
        }
        return CGSize(width: cgImage.width, height: cgImage.height)
    }

    /// Counts the times a wallpaper video has been put in
    /// place, so the background view's player reloads
    /// when the video file is replaced at the same path
    /// (a re-transcode, or the LCDesktop module writing a
    /// new wallpaper over the old one's files).
    @Published private(set) var videoRevision = 0

    /// Counts every commit that changes what picture or
    /// video the wallpaper is: a photo or video set here,
    /// the default chosen, the saved one loading, and a
    /// reload picking up files written outside the store.
    /// The background view keys its picture's identity on
    /// this, so a commit crossfades the picture outright
    /// instead of relying on the image instance diffing —
    /// a reload that lands while the LCDesktop desktop
    /// covers the app list otherwise leaves the old
    /// picture on screen until the tab is switched. The
    /// video player is deliberately not keyed on it:
    /// `videoRevision` alone says when the video itself
    /// moved, so a picture-only commit never restarts a
    /// playing video.
    @Published private(set) var wallpaperRevision = 0

    /// Whether the current video wallpaper's original
    /// file is kept beside the transcoded one, so the
    /// resolution and frame rate choices can re-transcode
    /// it. False for a video set before originals were
    /// kept, and for one whose original was too big to
    /// keep.
    @Published private(set) var hasVideoOriginal = false

    /// Whether the last attempt to re-transcode the
    /// current video at new resolution or frame rate
    /// settings failed, leaving the video as it was. The
    /// settings say so until a re-transcode succeeds or a
    /// new wallpaper is chosen.
    @Published private(set) var videoRetranscodeFailed = false

    /// The defaults key `dimsInDarkMode` is saved under.
    private static let dimmedKey = LCWallpaperFile.dimmedKey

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

    /// What the wallpaper's files and defaults looked
    /// like when the state above was last brought in line
    /// with them, so `reloadIfChanged` can tell a change
    /// made outside the store (the LCDesktop module
    /// writes the wallpaper's files and defaults
    /// directly) from nothing having changed. Nil until
    /// the first load lands. Only touched on the main
    /// thread.
    private var lastStamp: LCWallpaperStamp?

    /// Whether a reload is decoding right now, so a
    /// second request waits its turn instead of decoding
    /// over it.
    private var isReloading = false

    /// Whether a reload was asked for while a wallpaper
    /// was being made or reloaded, to run once that
    /// finishes.
    private var pendingReload = false

    /// Whether the pending reload was a forced one
    /// (the desktop went away), kept so the deferred
    /// pass keeps the forced semantics.
    private var pendingReloadForce = false

    /// How many times the running reload has started
    /// over because the files moved again while it was
    /// decoding (a writer still writing), bounded so a
    /// file that never settles can't spin it forever.
    private var reloadRetries = 0

    private init() {
        sourceIsLivePhoto = LCWallpaperFile.savedSourceIsLivePhoto
        dimsInDarkMode = UserDefaults.standard.object(forKey: Self.dimmedKey) as? Bool ?? true
        videoResolution = LCWallpaperFile.savedVideoResolution
        videoFPS = LCWallpaperFile.savedVideoFPS
        videoSourceFPS = LCWallpaperFile.savedVideoSourceFPS
        // The store is created on every launch (the app
        // list observes it), so this is where diagnostic
        // logs an older build left in Documents are
        // cleaned up while logging is off.
        LCDebugLog.cleanupIfDisabled()
        LCDebugLog.appendAlways("LCWallpaperReload.log", "store init: registering desktop notifications")
        load()
        registerDesktopNotifications()
    }

    /// A re-check scheduled just after the desktop goes
    /// away, so a reload that raced the exit animation
    /// (or a signal that arrived before the module's
    /// last write settled) still lands once the desktop
    /// is fully gone. The stamp check makes it free
    /// when the first reload already synced.
    private var desktopHiddenRecheck: DispatchWorkItem?

    /// When the last desktop-hidden signal was acted
    /// on. One exit posts several — Darwin and local,
    /// at the exit and again when the exit animation
    /// lands — and they all mean the same thing, so
    /// signals inside half a second of the last one
    /// only push the re-check out instead of starting
    /// another reload pass. The stamp check already
    /// kept repeats from committing twice; this keeps
    /// them from even re-reading.
    private var lastDesktopHiddenSignalAt: Date?

    /// The desktop went away: re-read the wallpaper
    /// files now, and once more after the exit
    /// animation, when the app list is fully uncovered.
    private func desktopHiddenSignal(source: String) {
        let now = Date()
        let coalesced = lastDesktopHiddenSignalAt.map { now.timeIntervalSince($0) < 0.5 } ?? false
        lastDesktopHiddenSignalAt = now
        LCDebugLog.appendAlways("LCWallpaperReload.log", "desktop hidden signal source=\(source) coalesced=\(coalesced)")
        if !coalesced {
            reloadIfChanged(force: true)
        }
        desktopHiddenRecheck?.cancel()
        let recheck = DispatchWorkItem { [weak self] in
            LCDebugLog.appendAlways("LCWallpaperReload.log", "desktop hidden recheck source=\(source)")
            self?.reloadIfChanged(force: true)
        }
        desktopHiddenRecheck = recheck
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: recheck)
    }

    /// Listens for the LCDesktop module's desktop going
    /// away, and re-reads the wallpaper files then. The
    /// desktop covers the app list in its own window, so
    /// the app list neither disappears nor changes scene
    /// phase while it's up: without this, a wallpaper
    /// the module set on the desktop would only show
    /// here at the next relaunch. Registered once on
    /// the shared store, which lives for the process, so
    /// the observer is never removed. Image wallpapers
    /// need this as much as videos, which is why it
    /// lives here and not in the video view.
    private func registerDesktopNotifications() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = Unmanaged.passUnretained(self).toOpaque()
        let callback: CFNotificationCallback = { _, observer, name, _, _ in
            guard let observer, let name,
                  (name.rawValue as String) == "com.kdt.livecontainer.lcdDesktopHidden" else {
                return
            }
            let store = Unmanaged<LCWallpaperStore>.fromOpaque(observer).takeUnretainedValue()
            DispatchQueue.main.async {
                store.desktopHiddenSignal(source: "darwin")
            }
        }
        CFNotificationCenterAddObserver(center, observer, callback, "com.kdt.livecontainer.lcdDesktopHidden" as CFString, nil, .deliverImmediately)
        // The module runs in this process, so it also
        // posts a plain notification, delivered
        // synchronously on the posting thread: a second
        // path to the same signal that no run-loop mode
        // can starve. The Darwin listener stays for
        // module builds that only post that.
        NotificationCenter.default.addObserver(
            forName: Notification.Name("LCDDesktopDidHide"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.desktopHiddenSignal(source: "local")
        }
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
                LCWallpaperFile.removeOriginal()
                UserDefaults.standard.set(LCWallpaperMediaType.image.rawValue, forKey: Self.mediaTypeKey)
                UserDefaults.standard.set(false, forKey: LCWallpaperFile.sourceIsLivePhotoKey)
                self.image = image
                self.videoURL = nil
                self.mediaType = .image
                self.sourceIsLivePhoto = false
                self.isCustom = true
                self.hasVideoOriginal = false
                self.videoRetranscodeFailed = false
                self.videoSourceFPS = nil
                self.videoPixelSize = nil
                UserDefaults.standard.removeObject(forKey: LCWallpaperFile.videoSourceFPSKey)
                self.wallpaperRevision += 1
                self.lastStamp = LCWallpaperFile.currentStamp()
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
                self.runPendingReload()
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
    func setVideo(from source: URL, stillData: Data?, isLivePhoto: Bool = false) async throws {
        let setting = await MainActor.run { () -> Int in
            self.generation += 1
            self.isPreparing = true
            self.prepareProgress = 0
            return self.generation
        }
        var stagedOriginal: URL?
        do {
            // The default selection for a new video is
            // applied before transcoding, so the first
            // pass already runs at 720P / 60Hz (30Hz
            // under a slower source) wherever the user
            // never chose explicitly.
            let sourceFPS = await Task.detached(priority: .userInitiated) {
                LCWallpaperVideo.sourceFrameRate(of: source)
            }.value
            await MainActor.run {
                guard setting == self.generation else {
                    return
                }
                self.applyNewVideoDefaults(sourceFPS: sourceFPS)
            }
            let prepared = try await LCWallpaperVideo.prepare(source: source, stillData: stillData) { progress in
                Task { @MainActor in
                    // A newer wallpaper owns the progress.
                    if setting == self.generation {
                        self.prepareProgress = progress
                    }
                }
            }
            // The original, staged beside the prepared
            // video while the picker's copy is still here
            // to copy from, so a later resolution or frame
            // rate change can re-transcode from it instead
            // of from the already-bounded copy. Nil when
            // the original is too big to keep.
            stagedOriginal = await Task.detached(priority: .userInitiated) {
                LCWallpaperFile.stageOriginal(source)
            }.value
            // Use Default, or media chosen after this one,
            // came later and wins. Saving here on the main
            // thread, with no wait after the check, keeps
            // the files in the order useDefault removes
            // them in.
            let preparedPixelSize = await Task.detached(priority: .userInitiated) {
                LCWallpaperVideo.pixelSize(of: prepared.video)
            }.value
            let committed = try await MainActor.run { () -> Bool in
                guard setting == self.generation else {
                    return false
                }
                let url = try LCWallpaperFile.saveVideo(prepared.video, poster: prepared.posterJPEG)
                if let sourceFPS {
                    UserDefaults.standard.set(sourceFPS, forKey: LCWallpaperFile.videoSourceFPSKey)
                } else {
                    UserDefaults.standard.removeObject(forKey: LCWallpaperFile.videoSourceFPSKey)
                }
                self.videoSourceFPS = sourceFPS
                self.clampVideoFPSSelection()
                self.videoPixelSize = preparedPixelSize
                LCWallpaperFile.saveOriginal(stagedOriginal)
                UserDefaults.standard.set(LCWallpaperMediaType.video.rawValue, forKey: Self.mediaTypeKey)
                UserDefaults.standard.set(isLivePhoto, forKey: LCWallpaperFile.sourceIsLivePhotoKey)
                self.image = prepared.posterImage
                self.videoURL = url
                self.videoRevision += 1
                self.mediaType = .video
                self.sourceIsLivePhoto = isLivePhoto
                self.isCustom = true
                self.hasVideoOriginal = LCWallpaperFile.savedOriginalURL != nil
                self.videoRetranscodeFailed = false
                self.wallpaperRevision += 1
                self.lastStamp = LCWallpaperFile.currentStamp()
                return true
            }
            if !committed {
                // Superseded, not a failure: the newer
                // wallpaper is on its way, so drop this
                // one's files without reporting an error.
                try? FileManager.default.removeItem(at: prepared.video)
                if let stagedOriginal {
                    try? FileManager.default.removeItem(at: stagedOriginal)
                }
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
            if let stagedOriginal {
                try? FileManager.default.removeItem(at: stagedOriginal)
            }
            try? FileManager.default.removeItem(at: source)
            throw error
        }
        try? FileManager.default.removeItem(at: source)
        await MainActor.run {
            if setting == self.generation {
                self.isPreparing = false
                self.prepareProgress = nil
                self.runPendingReload()
            }
        }
    }

    /// Goes back to the default look: no wallpaper.
    func useDefault() {
        DispatchQueue.main.async { [self] in
            generation += 1
            isPreparing = false
            prepareProgress = nil
            pendingReload = false
            LCWallpaperFile.remove()
            UserDefaults.standard.removeObject(forKey: Self.mediaTypeKey)
            UserDefaults.standard.removeObject(forKey: LCWallpaperFile.sourceIsLivePhotoKey)
            image = nil
            videoURL = nil
            mediaType = .image
            sourceIsLivePhoto = false
            isCustom = false
            hasVideoOriginal = false
            videoRetranscodeFailed = false
            videoSourceFPS = nil
            videoPixelSize = nil
            UserDefaults.standard.removeObject(forKey: LCWallpaperFile.videoSourceFPSKey)
            wallpaperRevision += 1
            lastStamp = LCWallpaperFile.currentStamp()
        }
    }

    /// Chooses the resolution video wallpapers are
    /// transcoded to, and re-transcodes the current video
    /// from its kept original at the new choice. Without
    /// a kept original the choice is only saved, and
    /// applies to the next video chosen.
    func setVideoResolution(_ resolution: Int, userInitiated: Bool = false) {
        guard [480, 720, 1080].contains(resolution) else {
            return
        }
        if userInitiated {
            UserDefaults.standard.set(true, forKey: LCWallpaperFile.videoResolutionExplicitKey)
        }
        guard resolution != videoResolution else {
            return
        }
        videoResolution = resolution
        retranscodeVideoIfPossible()
    }

    /// Chooses the frame rate video wallpapers are
    /// transcoded to, re-transcoding the current video
    /// from its kept original as `setVideoResolution`
    /// does.
    func setVideoFPS(_ fps: Int, userInitiated: Bool = false) {
        guard [30, 60, 120].contains(fps), fps <= maxSelectableVideoFPS else {
            return
        }
        if userInitiated {
            UserDefaults.standard.set(true, forKey: LCWallpaperFile.videoFPSExplicitKey)
        }
        guard fps != videoFPS else {
            return
        }
        let oldEffective = effectiveVideoFPS
        videoFPS = fps
        // The source is slower than both caps: the
        // effective rate didn't move, so re-transcoding
        // would only rewrite the same frames.
        if let oldEffective, oldEffective == effectiveVideoFPS {
            return
        }
        retranscodeVideoIfPossible()
    }

    /// Re-transcodes the current video wallpaper from its
    /// kept original at the saved resolution and frame
    /// rate, swapping the video file in place and keeping
    /// the poster. Does nothing when the wallpaper isn't
    /// a video, when something is already being made (the
    /// change is picked up when that finishes), or when
    /// no original is kept. A failure leaves the current
    /// video playing and says so in
    /// `videoRetranscodeFailed`; the settings themselves
    /// stay saved for the next video chosen.
    private func retranscodeVideoIfPossible() {
        guard mediaType == .video, isCustom, !isPreparing,
              let original = LCWallpaperFile.savedOriginalURL else {
            return
        }
        generation += 1
        let setting = generation
        let usedResolution = videoResolution
        let usedFPS = videoFPS
        isPreparing = true
        prepareProgress = 0
        Task { @MainActor in
            do {
                let video = try await LCWallpaperVideo.transcodeOnly(source: original) { progress in
                    Task { @MainActor in
                        if setting == self.generation {
                            self.prepareProgress = progress
                        }
                    }
                }
                guard setting == self.generation else {
                    // A newer wallpaper owns the files now.
                    try? FileManager.default.removeItem(at: video)
                    return
                }
                let newPixelSize = await Task.detached(priority: .userInitiated) {
                    LCWallpaperVideo.pixelSize(of: video)
                }.value
                guard setting == self.generation else {
                    try? FileManager.default.removeItem(at: video)
                    return
                }
                let url = try LCWallpaperFile.replaceVideo(video)
                self.videoURL = url
                self.videoPixelSize = newPixelSize
                self.videoRevision += 1
                self.wallpaperRevision += 1
                self.videoRetranscodeFailed = false
                self.lastStamp = LCWallpaperFile.currentStamp()
            } catch {
                if setting == self.generation {
                    self.videoRetranscodeFailed = true
                    // The swap may have failed halfway, with
                    // the old video already gone: bring the
                    // poster back in front of the player
                    // until the reload below settles what
                    // the files now say.
                    self.videoRevision += 1
                }
            }
            guard setting == self.generation else {
                return
            }
            self.isPreparing = false
            self.prepareProgress = nil
            // The choices moved again while this ran; run
            // once more at the ones now saved.
            if self.videoResolution != usedResolution || self.videoFPS != usedFPS {
                self.retranscodeVideoIfPossible()
            }
            // Settles a reload asked for meanwhile, and
            // re-syncs after a failed swap; after a clean
            // one the stamp already matches and this does
            // nothing.
            self.pendingReload = false
            self.reloadIfChangedOnMain()
        }
    }

    /// Brings the wallpaper in line with its files and
    /// defaults when they changed outside the store: the
    /// LCDesktop module writes a new wallpaper's files,
    /// media type, and dimming choice directly, and the
    /// app list picks them up here. Called when the app
    /// list appears and when the scene becomes active.
    /// Nothing happens when the files' stamps (size and
    /// modification time, with the media type and dimming
    /// defaults) match what the state was last synced
    /// to. A changed wallpaper is decoded off the main
    /// thread and swapped in on it, so the old one shows
    /// until the new one is ready.
    /// `force` is for the desktop going away: the
    /// files are re-read and committed even when the
    /// stamp matches, so a stamp that was synced
    /// without the picture following (or a signal
    /// whose first pass raced the module's last
    /// write) still lands. An unchanged video is
    /// not restarted by a forced commit: the video
    /// revision only moves when the video file
    /// itself moved.
    func reloadIfChanged(force: Bool = false) {
        if Thread.isMainThread {
            reloadRetries = 0
            reloadIfChangedOnMain(force: force)
        } else {
            DispatchQueue.main.async { [self] in
                reloadRetries = 0
                reloadIfChangedOnMain(force: force)
            }
        }
    }

    private func reloadIfChangedOnMain(force: Bool = false) {
        // No stamp yet means the first load hasn't
        // landed (or its commit was superseded): the
        // files as they are now are by definition
        // unsynced, so treat them as changed instead
        // of skipping reloads until a wallpaper is
        // set here.
        let stamp = LCWallpaperFile.currentStamp()
        LCDebugLog.appendAlways("LCWallpaperReload.log", "reload check force=\(force) lastStampNil=\(lastStamp == nil) preparing=\(isPreparing) reloading=\(isReloading) img=\(stamp.imageSize ?? -1)@\(stamp.imageModified?.timeIntervalSince1970 ?? 0) vid=\(stamp.videoName ?? "-"):\(stamp.videoSize ?? -1)@\(stamp.videoModified?.timeIntervalSince1970 ?? 0) type=\(stamp.mediaType ?? "-")")
        guard !isPreparing, !isReloading else {
            pendingReload = true
            pendingReloadForce = pendingReloadForce || force
            LCDebugLog.appendAlways("LCWallpaperReload.log", "reload deferred: busy, pending force=\(pendingReloadForce)")
            return
        }
        if !force, let lastStamp, stamp == lastStamp {
            LCDebugLog.appendAlways("LCWallpaperReload.log", "reload skipped: stamp unchanged")
            return
        }
        LCDebugLog.appendAlways("LCWallpaperReload.log", "reload: proceeding force=\(force) stampEqual=\(stamp == lastStamp)")
        // Only the dimming choice or the kept original
        // moved: no picture to decode again. An equal
        // file signature means the files are byte-for-
        // byte the picture already on screen (the module
        // touches the modification time on every write,
        // so a real change always moves the signature),
        // and that holds for a forced pass too: force
        // re-reads the stamp, it does not re-commit an
        // identical picture. Re-committing swapped in a
        // fresh image instance and bumped the revision,
        // crossfading the poster over the window's black
        // background — the double black flash on desktop
        // exit, once from the exit signal's reload and
        // once from its re-check. The one exception is a
        // store claiming a custom wallpaper with no
        // picture loaded, which decodes below to heal.
        if let lastStamp, stamp.fileSignature == lastStamp.fileSignature {
            if dimsInDarkMode != stamp.dimmed {
                dimsInDarkMode = stamp.dimmed
            }
            hasVideoOriginal = stamp.hasOriginal
            sourceIsLivePhoto = mediaType == .video && stamp.sourceIsLivePhoto
            self.lastStamp = stamp
            if image != nil || !isCustom {
                LCDebugLog.appendAlways("LCWallpaperReload.log", "reload skipped: signature unchanged (force=\(force))")
                return
            }
        }
        isReloading = true
        let loading = generation
        Task { @MainActor in
            let loaded = await Task.detached(priority: .userInitiated) {
                LCWallpaperFile.load()
            }.value
            self.isReloading = false
            // A wallpaper set meanwhile is newer than this
            // reload; its commit already synced the stamp,
            // and re-checking settles anything after it.
            guard loading == self.generation else {
                LCDebugLog.appendAlways("LCWallpaperReload.log", "reload superseded by a wallpaper set meanwhile, rechecking")
                self.reloadIfChangedOnMain(force: force)
                return
            }
            let now = LCWallpaperFile.currentStamp()
            // The files moved again while decoding, or the
            // picture is there but wouldn't decode yet: a
            // writer is likely still writing. Start over,
            // a bounded number of times.
            let movedAgain = now.fileSignature != stamp.fileSignature
            let unreadableYet = loaded == nil && stamp.imageSize != nil
            if (movedAgain || unreadableYet), self.reloadRetries < 3 {
                self.reloadRetries += 1
                if unreadableYet {
                    try? await Task.sleep(nanoseconds: 300_000_000)
                }
                LCDebugLog.appendAlways("LCWallpaperReload.log", "reload retry movedAgain=\(movedAgain) unreadableYet=\(unreadableYet) retries=\(self.reloadRetries)")
                self.reloadIfChangedOnMain(force: force)
                return
            }
            // Whether the picture itself moved. A decode
            // that raced a writer can land back on the
            // signature already on screen; committing it
            // anyway would swap the image instance and
            // bump the revision for nothing, crossfading
            // the poster over black. Only a moved
            // signature assigns and bumps below.
            let signatureChanged = self.lastStamp?.fileSignature != now.fileSignature
            let wasCustom = self.isCustom
            if let loaded {
                // Reload the player only when the video
                // file itself moved. A reload whose change
                // was only the picture (or a rewrite of
                // the same video at the same stamp) must
                // leave the playing video alone: bumping
                // the revision here would restart it and
                // flash the poster over a video that never
                // changed.
                let previous = self.lastStamp
                let videoMoved = previous == nil
                    || previous?.videoName != now.videoName
                    || previous?.videoSize != now.videoSize
                    || previous?.videoModified != now.videoModified
                    || previous?.mediaType != now.mediaType
                if signatureChanged || self.image == nil {
                    self.image = loaded.image
                    self.videoURL = loaded.videoURL
                    if loaded.videoURL != nil, videoMoved {
                        self.videoRevision += 1
                    }
                    self.mediaType = loaded.videoURL == nil ? .image : .video
                    self.sourceIsLivePhoto = loaded.videoURL != nil && now.sourceIsLivePhoto
                    self.isCustom = true
                }
            } else {
                // The wallpaper's files are gone: the
                // default look, as if Use Default had been
                // chosen here.
                self.image = nil
                self.videoURL = nil
                self.mediaType = .image
                self.sourceIsLivePhoto = false
                self.isCustom = false
            }
            // The picture or video changed under a view
            // that may be covered right now (the desktop
            // just went away): bump the revision so the
            // background view rebuilds its content with
            // the new wallpaper instead of waiting for a
            // tab switch to repaint it. An unchanged
            // signature bumps nothing: the revision is
            // the poster's identity, and rebuilding an
            // identical poster is what flashed black on
            // desktop exit.
            if signatureChanged || (loaded == nil && wasCustom) {
                self.wallpaperRevision += 1
            }
            LCDebugLog.appendAlways("LCWallpaperReload.log", "reload committed revision=\(self.wallpaperRevision) videoRevision=\(self.videoRevision) custom=\(self.isCustom) video=\(loaded?.videoURL != nil) movedAgain=\(movedAgain)")
            if self.dimsInDarkMode != now.dimmed {
                self.dimsInDarkMode = now.dimmed
            }
            // The frame rate was read during the detached
            // load: reading an asset's tracks here would
            // block the main thread mid-exit.
            // The fresh read wins over the saved value:
            // older builds saved a nominal-only rate
            // that under-reported interpolated sources.
            self.videoSourceFPS = loaded?.videoURL == nil ? nil : (loaded?.sourceFPS ?? LCWallpaperFile.savedVideoSourceFPS)
            if let fresh = self.videoSourceFPS {
                UserDefaults.standard.set(fresh, forKey: LCWallpaperFile.videoSourceFPSKey)
            }
            self.clampVideoFPSSelection()
            self.videoPixelSize = loaded?.videoPixelSize
            self.hasVideoOriginal = now.hasOriginal
            self.videoRetranscodeFailed = false
            // When the files never settled, keep the stamp
            // this decode read, so the next appearance
            // tries again instead of trusting a mixed read.
            self.lastStamp = movedAgain ? stamp : now
            self.runPendingReload()
        }
    }

    /// Runs a reload that was asked for while a wallpaper
    /// was being made or reloaded. Main thread only, as
    /// its callers are.
    private func runPendingReload() {
        guard pendingReload else {
            return
        }
        pendingReload = false
        let force = pendingReloadForce
        pendingReloadForce = false
        reloadIfChangedOnMain(force: force)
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
            guard loading == self.generation else {
                return
            }
            self.lastStamp = LCWallpaperFile.currentStamp()
            self.hasVideoOriginal = self.lastStamp?.hasOriginal ?? false
            guard let loaded else {
                return
            }
            self.image = loaded.image
            self.videoURL = loaded.videoURL
            if loaded.videoURL != nil {
                self.videoRevision += 1
            }
            self.mediaType = loaded.videoURL == nil ? .image : .video
            self.sourceIsLivePhoto = loaded.videoURL != nil && LCWallpaperFile.savedSourceIsLivePhoto
            self.isCustom = true
            self.wallpaperRevision += 1
            if loaded.videoURL != nil {
                if let fresh = loaded.sourceFPS {
                    self.videoSourceFPS = fresh
                    UserDefaults.standard.set(fresh, forKey: LCWallpaperFile.videoSourceFPSKey)
                }
                self.clampVideoFPSSelection()
            }
            self.videoPixelSize = loaded.videoPixelSize
        }
    }
}

/// A saved wallpaper, loaded: its picture (the photo, or
/// a video's poster), and its video file when it has one.
/// The video's frame rate is read here, off the main
/// thread, so commits never touch an asset on it.
struct LCWallpaperLoaded {
    let image: UIImage
    let videoURL: URL?
    var sourceFPS: Int?
    var videoPixelSize: CGSize?
}

/// A fingerprint of the wallpaper's files and defaults
/// at a moment: the picture's and video's sizes and
/// modification times, the saved media type, the dimming
/// choice, and whether a video original is kept. The
/// store keeps the stamp its state was synced to and
/// compares it against a fresh one to notice changes
/// made outside it.
struct LCWallpaperStamp: Equatable {
    var imageSize: Int?
    var imageModified: Date?
    var videoName: String?
    var videoSize: Int?
    var videoModified: Date?
    var mediaType: String?
    var dimmed: Bool
    var hasOriginal: Bool
    var sourceIsLivePhoto: Bool

    /// The parts that say what picture and video to
    /// show, as opposed to the dimming choice and the
    /// kept original, which need no decoding to follow.
    var fileSignature: FileSignature {
        FileSignature(
            imageSize: imageSize,
            imageModified: imageModified,
            videoName: videoName,
            videoSize: videoSize,
            videoModified: videoModified,
            mediaType: mediaType
        )
    }

    struct FileSignature: Equatable {
        var imageSize: Int?
        var imageModified: Date?
        var videoName: String?
        var videoSize: Int?
        var videoModified: Date?
        var mediaType: String?
    }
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

    /// The defaults key the Dark Mode dimming choice is
    /// under.
    static let dimmedKey = "LCWallpaperDimmed"

    /// The defaults key the video resolution choice (480,
    /// 720, or 1080) is under.
    static let videoResolutionKey = "LCWallpaperVideoResolution"

    /// The defaults key the video frame rate choice (25,
    /// 60, or 120) is under.
    static let videoFPSKey = "LCWallpaperVideoFPS"

    /// The defaults key saying whether the current video
    /// wallpaper came from a Live Photo is under.
    static let sourceIsLivePhotoKey = "LCWallpaperSourceIsLivePhoto"

    /// Whether the saved video wallpaper came from a Live
    /// Photo. False when none is saved (a wallpaper from
    /// before the marker existed counts as a plain video).
    static var savedSourceIsLivePhoto: Bool {
        UserDefaults.standard.bool(forKey: sourceIsLivePhotoKey)
    }

    /// The saved video resolution choice, 720 when none
    /// is saved or the saved value isn't a choice.
    static var savedVideoResolution: Int {
        let saved = UserDefaults.standard.integer(forKey: videoResolutionKey)
        return [480, 720, 1080].contains(saved) ? saved : 720
    }

    /// The saved video frame rate choice, 60 when none
    /// is saved or the saved value isn't a choice.
    static var savedVideoFPS: Int {
        let saved = UserDefaults.standard.integer(forKey: videoFPSKey)
        // 25 was a choice before 30 replaced it; a saved
        // 25 reads as 30.
        if saved == 25 {
            return 30
        }
        return [30, 60, 120].contains(saved) ? saved : 60
    }

    /// The defaults keys saying whether the resolution
    /// / frame rate choices were made explicitly in
    /// settings. A new video pick applies the default
    /// selection (720P; 60Hz, or 30Hz under a slower
    /// source) only where no explicit choice exists.
    static let videoResolutionExplicitKey = "LCWallpaperVideoResolutionExplicit"
    static let videoFPSExplicitKey = "LCWallpaperVideoFPSExplicit"

    /// Whether the resolution choice is the user's
    /// own. Before the flag existed, a saved
    /// non-default value can only be one.
    static var videoResolutionIsExplicit: Bool {
        if let flag = UserDefaults.standard.object(forKey: videoResolutionExplicitKey) as? Bool {
            return flag
        }
        return UserDefaults.standard.object(forKey: videoResolutionKey) != nil
            && savedVideoResolution != 720
    }

    /// Whether the frame rate choice is the user's
    /// own, with the same pre-flag reading.
    static var videoFPSIsExplicit: Bool {
        if let flag = UserDefaults.standard.object(forKey: videoFPSExplicitKey) as? Bool {
            return flag
        }
        return UserDefaults.standard.object(forKey: videoFPSKey) != nil
            && savedVideoFPS != 60
    }

    /// The defaults key the current video wallpaper's
    /// source frame rate is under, so the settings can
    /// say what rate the video actually plays at: the
    /// slower of the source's rate and the chosen cap,
    /// since transcoding never invents frames.
    static let videoSourceFPSKey = "LCWallpaperVideoSourceFPS"

    /// The current video wallpaper's source frame rate,
    /// rounded, when it's known.
    static var savedVideoSourceFPS: Int? {
        let saved = UserDefaults.standard.integer(forKey: videoSourceFPSKey)
        return saved > 0 ? saved : nil
    }

    /// The biggest an original video may be to be kept
    /// beside its transcoded wallpaper for later
    /// re-transcoding: 200 MB, the same bound a
    /// transcoded wallpaper may not pass.
    private static let maximumRetainedOriginalBytes = 200 * 1024 * 1024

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

    private static func originalURL(extension ext: String) -> URL? {
        directory?.appendingPathComponent("Wallpaper-original.\(ext)")
    }

    /// The kept original of the saved wallpaper video,
    /// when there is one.
    static var savedOriginalURL: URL? {
        for ext in videoExtensions {
            if let candidate = originalURL(extension: ext),
               FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    /// What the wallpaper's files and defaults look like
    /// right now: each file's size and modification time,
    /// the saved media type and dimming choice, and
    /// whether an original is kept. Comparing stamps is
    /// how the store notices a wallpaper written outside
    /// it. Cheap enough to take on the main thread: two
    /// file lookups and three defaults reads.
    static func currentStamp() -> LCWallpaperStamp {
        let image = fileStamp(of: url)
        let video = savedVideoURL
        let videoStamp = fileStamp(of: video)
        return LCWallpaperStamp(
            imageSize: image.size,
            imageModified: image.modified,
            videoName: video?.lastPathComponent,
            videoSize: videoStamp.size,
            videoModified: videoStamp.modified,
            mediaType: UserDefaults.standard.string(forKey: mediaTypeKey),
            dimmed: UserDefaults.standard.object(forKey: dimmedKey) as? Bool ?? true,
            hasOriginal: savedOriginalURL != nil,
            sourceIsLivePhoto: savedSourceIsLivePhoto
        )
    }

    private static func fileStamp(of url: URL?) -> (size: Int?, modified: Date?) {
        guard let url,
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return (nil, nil)
        }
        return (attributes[.size] as? Int, attributes[.modificationDate] as? Date)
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
        // Badge specs describe the SOURCE video, not
        // the transcoded file: read the kept original
        // when there is one (its track size and
        // nominal frame rate), falling back to the
        // stored video.
        let specsURL = savedOriginalURL ?? video
        return LCWallpaperLoaded(image: image, videoURL: video, sourceFPS: LCWallpaperVideo.sourceFrameRate(of: specsURL), videoPixelSize: LCWallpaperVideo.pixelSize(of: specsURL))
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

    /// Puts a re-transcoded video in place of the saved
    /// one, leaving the poster as it is, and returns its
    /// saved file. The prepared file is moved, not
    /// copied.
    static func replaceVideo(_ prepared: URL) throws -> URL {
        guard let directory else {
            throw LCWallpaperError.unreadableMedia
        }
        let ext = prepared.pathExtension.lowercased()
        guard videoExtensions.contains(ext), let destination = videoURL(extension: ext) else {
            throw LCWallpaperError.unreadableMedia
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        removeVideo()
        try FileManager.default.moveItem(at: prepared, to: destination)
        return destination
    }

    /// Copies a video's original file to a temporary
    /// place, for the store to put away as the kept
    /// original once the wallpaper commits, and returns
    /// the copy. Nil when the original is too big to
    /// keep, or can't be copied: the wallpaper still
    /// sets, it just can't be re-transcoded later.
    static func stageOriginal(_ source: URL) -> URL? {
        let ext = source.pathExtension.lowercased()
        guard videoExtensions.contains(ext),
              let size = fileSize(source), size <= maximumRetainedOriginalBytes else {
            return nil
        }
        let staged = FileManager.default.temporaryDirectory
            .appendingPathComponent("LCWallpaperOriginal-\(UUID().uuidString).\(ext)")
        do {
            try FileManager.default.copyItem(at: source, to: staged)
            return staged
        } catch {
            return nil
        }
    }

    /// Puts a staged original in place of the last
    /// wallpaper's, or clears the kept original when
    /// there is none to keep. Best effort: a failure
    /// leaves no original kept, which only costs later
    /// re-transcoding.
    static func saveOriginal(_ staged: URL?) {
        removeOriginal()
        guard let staged, let directory,
              let destination = originalURL(extension: staged.pathExtension.lowercased()) else {
            if let staged {
                try? FileManager.default.removeItem(at: staged)
            }
            return
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: staged, to: destination)
        } catch {
            try? FileManager.default.removeItem(at: staged)
        }
    }

    private static func fileSize(_ url: URL) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int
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
    /// extension it has. The kept original stays: a
    /// re-transcode replaces the video from it.
    static func removeVideo() {
        for ext in videoExtensions {
            if let candidate = videoURL(extension: ext) {
                try? FileManager.default.removeItem(at: candidate)
            }
        }
    }

    /// Deletes the kept original, whichever extension it
    /// has.
    static func removeOriginal() {
        for ext in videoExtensions {
            if let candidate = originalURL(extension: ext) {
                try? FileManager.default.removeItem(at: candidate)
            }
        }
    }

    /// Deletes the saved wallpaper, picture, video, and
    /// kept original.
    static func remove() {
        if let url {
            try? FileManager.default.removeItem(at: url)
        }
        removeVideo()
        removeOriginal()
    }
}

/// Making a video into a wallpaper: a bounded H.264 MP4
/// and a poster frame. The whole video is kept; the bound
/// is its size on screen and frame rate (the saved
/// choices, 720p and 60 fps until they're changed, which
/// is all a wallpaper behind app banners needs) and its
/// bytes on disk.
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

    /// A video file's frame rate. `nominalFrameRate`
    /// alone under-reports interpolated and
    /// variable-rate tracks (a 120fps file can claim
    /// 30), so the rate is the highest of the nominal
    /// rate, the minimum frame duration's rate, and a
    /// counted rate over the first seconds of samples,
    /// snapped to a standard rate when close.
    static func sourceFrameRate(of url: URL) -> Int? {
        let asset = AVURLAsset(url: url)
        guard let track = asset.tracks(withMediaType: .video).first else {
            return nil
        }
        return frameRate(of: track, in: asset)
    }

    static func frameRate(of track: AVAssetTrack, in asset: AVAsset) -> Int? {
        var candidates: [Double] = []
        if track.nominalFrameRate > 0 {
            candidates.append(Double(track.nominalFrameRate))
        }
        let minDuration = track.minFrameDuration
        if minDuration.isValid, minDuration.seconds > 0 {
            candidates.append(1 / minDuration.seconds)
        }
        if let counted = countedFrameRate(of: track, in: asset) {
            candidates.append(counted)
        }
        guard let best = candidates.max(), best > 0 else {
            return nil
        }
        return snappedFrameRate(best)
    }

    /// Counts sample buffers over the first two seconds
    /// (or the whole track when shorter) for a rate no
    /// header field can misreport.
    private static func countedFrameRate(of track: AVAssetTrack, in asset: AVAsset) -> Double? {
        let duration = asset.duration.seconds
        guard duration > 0 else {
            return nil
        }
        let span = min(2.0, duration)
        guard let reader = try? AVAssetReader(asset: asset) else {
            return nil
        }
        reader.timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: span, preferredTimescale: 600))
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            return nil
        }
        reader.add(output)
        guard reader.startReading() else {
            return nil
        }
        var count = 0
        var lastPTS = 0.0
        while count < 600, let sample = output.copyNextSampleBuffer() {
            count += 1
            lastPTS = CMSampleBufferGetPresentationTimeStamp(sample).seconds
        }
        reader.cancelReading()
        guard count > 1, lastPTS > 0 else {
            return nil
        }
        return Double(count - 1) / lastPTS
    }

    /// Snaps a measured rate to the nearest standard
    /// rate when within 15% (119.88 → 120, 29.97 → 30,
    /// and counted-rate noise like 33 → 30), else
    /// rounds it. The badge, the option gating and
    /// the transcode cap all use this snapped value,
    /// so a noisy measurement never shows a
    /// non-standard rate.
    private static func snappedFrameRate(_ rate: Double) -> Int {
        let standards = [12.0, 15, 24, 25, 30, 48, 50, 60, 90, 120, 240]
        if let nearest = standards.min(by: { abs($0 - rate) < abs($1 - rate) }),
           abs(nearest - rate) / nearest <= 0.15 {
            return Int(nearest)
        }
        return max(1, Int(rate.rounded()))
    }

    /// The video track's pixel size with its rotation
    /// applied, as displayed. Read off the main thread
    /// (asset tracks load synchronously).
    static func pixelSize(of url: URL) -> CGSize? {
        let asset = AVURLAsset(url: url)
        guard let track = asset.tracks(withMediaType: .video).first else {
            return nil
        }
        let size = track.naturalSize.applying(track.preferredTransform)
        let pixelSize = CGSize(width: abs(size.width), height: abs(size.height))
        return pixelSize.width > 0 && pixelSize.height > 0 ? pixelSize : nil
    }

    /// Transcodes a video file again at the saved
    /// resolution and frame rate choices, without making
    /// a poster: the current wallpaper's poster already
    /// shows this video. Used when the choices change
    /// and the original is kept.
    static func transcodeOnly(source: URL, progress: @escaping (Double) -> Void) async throws -> URL {
        let asset = AVURLAsset(url: source)
        guard asset.tracks(withMediaType: .video).first != nil,
              asset.duration.isNumeric, asset.duration.seconds > 0 else {
            throw LCWallpaperError.unreadableMedia
        }
        return try await transcode(asset: asset, source: source, progress: progress)
    }

    /// How a video wallpaper is transcoded at the saved
    /// choices: the longest side it may keep, the most
    /// frames per second, and the export preset whose
    /// bitrate suits that size.
    private struct Settings {
        let longEdgeCap: Int
        let fpsCap: Int
        let preset: String
    }

    private static func currentSettings() -> Settings {
        let fpsCap = LCWallpaperFile.savedVideoFPS
        switch LCWallpaperFile.savedVideoResolution {
        case 480:
            return Settings(longEdgeCap: 854, fpsCap: fpsCap, preset: AVAssetExportPreset960x540)
        case 1080:
            return Settings(longEdgeCap: 1920, fpsCap: fpsCap, preset: AVAssetExportPreset1920x1080)
        default:
            return Settings(longEdgeCap: 1280, fpsCap: fpsCap, preset: AVAssetExportPreset1280x720)
        }
    }

    /// Transcodes the video to a temporary H.264 MP4 at
    /// the saved resolution and frame rate choices (720p
    /// and 60 fps until they're changed, which is all a
    /// wallpaper behind app banners needs), and returns
    /// its file. The caps are honored with a video
    /// composition that scales the picture to the chosen
    /// longest side and sets its frame duration; when
    /// that export fails, a plain preset export is tried
    /// before giving up. When transcoding isn't possible
    /// at all, a small enough original is copied as-is
    /// instead; a big one is refused.
    private static func transcode(asset: AVURLAsset, source: URL, progress: @escaping (Double) -> Void) async throws -> URL {
        let settings = currentSettings()
        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("LCWallpaper-\(UUID().uuidString).mp4")

        if let composition = makeVideoComposition(asset: asset, settings: settings),
           let session = AVAssetExportSession(asset: asset, presetName: settings.preset) {
            session.videoComposition = composition
            if await runExport(session, to: output, progress: progress) {
                return try checkedSize(output)
            }
            try? FileManager.default.removeItem(at: output)
        }

        guard let session = AVAssetExportSession(asset: asset, presetName: settings.preset) else {
            progress(1)
            return try keepOriginal(source)
        }
        guard await runExport(session, to: output, progress: progress) else {
            try? FileManager.default.removeItem(at: output)
            return try keepOriginal(source)
        }
        return try checkedSize(output)
    }

    /// Runs an export to `output`, reporting its progress
    /// while it runs, and says whether it completed.
    private static func runExport(_ session: AVAssetExportSession, to output: URL, progress: @escaping (Double) -> Void) async -> Bool {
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
        return session.status == .completed
    }

    /// A finished transcode's file, when it isn't too
    /// big to keep as wallpaper.
    private static func checkedSize(_ output: URL) throws -> URL {
        guard let size = fileSize(output), size <= maximumTranscodedBytes else {
            try? FileManager.default.removeItem(at: output)
            throw LCWallpaperError.tooLarge
        }
        return output
    }

    /// A video composition that shows the asset's video
    /// at the settings' caps: scaled so its longest side
    /// is at most the cap (never grown), at the slower of
    /// its own frame rate and the cap. Nil when the
    /// video's size can't be read, which leaves the
    /// plain preset export to bound it.
    private static func makeVideoComposition(asset: AVAsset, settings: Settings) -> AVMutableVideoComposition? {
        guard let track = asset.tracks(withMediaType: .video).first else {
            return nil
        }
        let natural = track.naturalSize
        guard natural.width > 0, natural.height > 0 else {
            return nil
        }
        let displayed = CGRect(origin: .zero, size: natural).applying(track.preferredTransform)
        let displayedSize = CGSize(width: abs(displayed.width), height: abs(displayed.height))
        let longSide = max(displayedSize.width, displayedSize.height)
        guard longSide > 0 else {
            return nil
        }
        let scale = min(1, CGFloat(settings.longEdgeCap) / longSide)
        // H.264 wants even sides; round down to them.
        func even(_ side: CGFloat) -> CGFloat {
            max(2, (side / 2).rounded(.down) * 2)
        }
        let renderSize = CGSize(
            width: even(displayedSize.width * scale),
            height: even(displayedSize.height * scale)
        )
        let layerInstruction = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
        layerInstruction.setTransform(
            track.preferredTransform.concatenating(CGAffineTransform(
                scaleX: renderSize.width / displayedSize.width,
                y: renderSize.height / displayedSize.height
            )),
            at: .zero
        )
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: asset.duration)
        instruction.layerInstructions = [layerInstruction]

        let composition = AVMutableVideoComposition()
        composition.instructions = [instruction]
        composition.renderSize = renderSize
        composition.renderScale = 1
        let sourceFPS = frameRate(of: track, in: asset).map(Double.init) ?? Double(settings.fpsCap)
        let fps = max(1, Int(min(sourceFPS, Double(settings.fpsCap)).rounded()))
        composition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(fps))
        return composition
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

/// Shared video-wallpaper playback position, so
/// switching between LC and the LCDesktop desktop
/// continues the loop instead of restarting it.
/// Both sides (this app and the LCDesktop module,
/// same process and container) read and write the
/// same state: a dictionary under
/// `LCWallpaperPlaybackState` in standard defaults,
/// mirrored to `Documents/LCWallpaperPlaybackState.json`
/// as a fallback. The state is the position at a
/// wall-clock moment; a reader showing the video
/// seeks to position + elapsed (mod duration), so
/// the loop reads as if it never stopped. The
/// wallpaper identity is the video file's name,
/// size, and modification time — a replaced file
/// never inherits the old one's position.
enum LCWallpaperPlaybackState {
    static let defaultsKey = "LCWallpaperPlaybackState"

    struct State {
        var position: Double
        var timestamp: Double
        var duration: Double
        var wallpaperID: String
    }

    private static var fileURL: URL {
        LCPath.docPath.appendingPathComponent("LCWallpaperPlaybackState.json")
    }

    static func wallpaperID(for url: URL) -> String {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        let modified = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\(url.lastPathComponent)|\(size)|\(Int(modified))"
    }

    static func save(position: Double, duration: Double, wallpaperID: String) {
        guard position.isFinite, duration.isFinite, duration > 0 else {
            return
        }
        let state: [String: Any] = [
            "position": position,
            "timestamp": Date().timeIntervalSince1970,
            "duration": duration,
            "wallpaperID": wallpaperID
        ]
        UserDefaults.standard.set(state, forKey: defaultsKey)
        if let data = try? JSONSerialization.data(withJSONObject: state) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    static func load() -> State? {
        if let dict = UserDefaults.standard.dictionary(forKey: defaultsKey),
           let state = parse(dict) {
            return state
        }
        guard let data = try? Data(contentsOf: fileURL),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return parse(object)
    }

    private static func parse(_ dict: [String: Any]) -> State? {
        guard let position = (dict["position"] as? NSNumber)?.doubleValue,
              let timestamp = (dict["timestamp"] as? NSNumber)?.doubleValue,
              let duration = (dict["duration"] as? NSNumber)?.doubleValue,
              let wallpaperID = dict["wallpaperID"] as? String,
              position.isFinite, timestamp.isFinite, duration.isFinite, duration > 0 else {
            return nil
        }
        return State(position: position, timestamp: timestamp, duration: duration, wallpaperID: wallpaperID)
    }

    /// Where the loop should be now for `url`: the
    /// saved position advanced by the wall-clock
    /// time since it was saved, wrapped into the
    /// duration. Nil when no state matches this
    /// video file.
    static func resumePosition(for url: URL) -> Double? {
        guard let state = load(), state.wallpaperID == wallpaperID(for: url) else {
            return nil
        }
        let elapsed = Date().timeIntervalSince1970 - state.timestamp
        var target = (state.position + elapsed).truncatingRemainder(dividingBy: state.duration)
        if target < 0 {
            target += state.duration
        }
        return target
    }
}
