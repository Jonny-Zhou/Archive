//
//  LCWallpaperBackgroundView.swift
//  LiveContainerSwiftUI
//
//  What the app list shows behind its banners: the chosen
//  wallpaper filling the screen, dimmed a little in Dark
//  Mode while that's turned on, or nothing, which leaves
//  the default background. A photo wallpaper is a still
//  image, decoded once by LCWallpaperStore. A video (or
//  Live Photo) wallpaper plays muted on a loop over its
//  poster frame, and only while it can actually be seen:
//  this tab on screen, the app active, no guest window or
//  LCDesktop desktop covering it. Hidden, it is paused
//  and costs nothing. Appearing, the scene becoming
//  active again, and this window becoming key again
//  also ask the store to pick up a wallpaper written
//  outside it (LCDesktop writes the files directly).
//  The picture crossfades by revision when the store
//  commits a change, while the video player keeps a
//  stable identity across commits: an unchanged video
//  is never rebuilt (returning from the desktop just
//  resumes it, frame intact), and a changed one is
//  pre-rolled beside the playing one and swapped in
//  on its first frame, so neither path flashes.
//

import AVFoundation
import SwiftUI

struct LCWallpaperBackgroundView: View {
    @ObservedObject private var wallpaper = LCWallpaperStore.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase

    /// Whether this view is on screen. SwiftUI's TabView
    /// sends disappear when another tab is chosen, so
    /// this is false exactly while the app list isn't
    /// showing.
    @State private var isVisible = false

    /// Whether the video's first frame is on screen, so
    /// the poster under it can leave the hierarchy
    /// instead of being composited under an opaque video
    /// for as long as it plays. Reset only when the
    /// video itself changes (its URL or revision), never
    /// on a plain picture commit: the player survives
    /// those, and resetting would flash the poster over
    /// a video that never stopped.
    @State private var isPosterHidden = false

    var body: some View {
        let isDimmed = wallpaper.isCustom && wallpaper.dimsInDarkMode && colorScheme == .dark
        let isPlaying = isVisible && scenePhase == .active

        Color.clear
            .overlay {
                if let image = wallpaper.image {
                    ZStack {
                        if wallpaper.videoURL == nil || !isPosterHidden {
                            // The picture alone carries the
                            // revision identity: a commit
                            // crossfades old picture into new
                            // (a reload landing while the
                            // desktop covers this tab still
                            // repaints the moment it goes
                            // away, no tab switch needed),
                            // while the video view below
                            // keeps its identity and player.
                            // An unkeyed copy of the same
                            // picture sits under the keyed
                            // one: it takes the new picture
                            // the moment a commit lands, so
                            // the keyed crossfade runs old
                            // over new and can never dip to
                            // the window's black background
                            // mid-fade.
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFill()
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFill()
                                .id(wallpaper.wallpaperRevision)
                                .transition(.opacity)
                        }

                        if let videoURL = wallpaper.videoURL {
                            LCWallpaperVideoView(
                                url: videoURL,
                                isPlaying: isPlaying,
                                revision: wallpaper.videoRevision
                            ) {
                                isPosterHidden = true
                            }
                        }

                        Color.black
                            .opacity(isDimmed ? LCWallpaperStore.dimming : 0)
                    }
                }
            }
            .clipped()
            .animation(LCWallpaperStore.modeChange, value: wallpaper.wallpaperRevision)
            .animation(LCWallpaperStore.modeChange, value: wallpaper.image)
            .animation(LCWallpaperStore.modeChange, value: wallpaper.videoURL)
            .animation(LCWallpaperStore.modeChange, value: isDimmed)
            .ignoresSafeArea()
            .accessibilityHidden(true)
            .onAppear {
                isVisible = true
                wallpaper.reloadIfChanged()
            }
            .onDisappear { isVisible = false }
            .onChange(of: scenePhase) { phase in
                if phase == .active {
                    wallpaper.reloadIfChanged()
                }
            }
            .onChange(of: wallpaper.videoURL) { _ in
                isPosterHidden = false
            }
            .onChange(of: wallpaper.videoRevision) { _ in
                isPosterHidden = false
            }
            .onReceive(NotificationCenter.default.publisher(for: UIWindow.didBecomeHiddenNotification)) { note in
                // A window just above the normal level
                // went away: the LCDesktop desktop (its
                // window sits one level up), whose
                // wallpaper writes the store must now
                // follow. This trigger needs no module
                // cooperation — the window hiding is
                // itself the signal — and the forced
                // reload re-reads the files even when
                // the stamp already matches. LC's own
                // windows are excluded by level: the
                // main window is normal, the floating
                // button's is far above.
                guard let window = note.object as? UIWindow,
                      window.windowLevel.rawValue > UIWindow.Level.normal.rawValue,
                      window.windowLevel.rawValue < 100 else {
                    return
                }
                wallpaper.reloadIfChanged(force: true)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIWindow.didBecomeKeyNotification)) { _ in
                // This window is frontmost again (the
                // desktop went away, a guest closed):
                // re-check the files in case a change
                // landed while it was covered. The stamp
                // check makes this free when nothing moved,
                // and the store's own desktop-hidden
                // listener covers the desktop path, so no
                // rebuild is forced here: an unchanged
                // wallpaper must come back exactly as it
                // was, player and frame intact.
                wallpaper.reloadIfChanged()
            }
    }
}

/// A muted, looping video filling its frame. The player
/// layer stays invisible until its first frame is ready,
/// so the poster under it shows instead of a black flash;
/// once that frame is ready the poster is told it can go.
/// A replacement video is pre-rolled on a second layer
/// beside the playing one and swapped in on its first
/// frame, so changing the video never drops back to the
/// poster (or black) in between. Playback pauses the
/// moment the video can't be seen: `isPlaying` turning
/// false, a guest window or the LCDesktop desktop
/// covering it, or its window stopping being the key
/// one. Pausing keeps the last frame on the layer, so
/// resuming — returning from the desktop above all —
/// continues seamlessly with no rebuild and no flash.
struct LCWallpaperVideoView: UIViewRepresentable {
    let url: URL
    let isPlaying: Bool
    /// Bumped by the store when the video file is replaced
    /// at the same path, so the player reloads it.
    let revision: Int
    /// Called on the main thread when the first frame is
    /// ready to show.
    let onFirstFrame: () -> Void

    func makeUIView(context: Context) -> LCWallpaperPlayerView {
        let view = LCWallpaperPlayerView()
        context.coordinator.attach(to: view, url: url, isPlaying: isPlaying, revision: revision, onFirstFrame: onFirstFrame)
        return view
    }

    func updateUIView(_ view: LCWallpaperPlayerView, context: Context) {
        context.coordinator.update(url: url, isPlaying: isPlaying, revision: revision, onFirstFrame: onFirstFrame)
    }

    static func dismantleUIView(_ view: LCWallpaperPlayerView, coordinator: Coordinator) {
        coordinator.detach()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    final class Coordinator {
        /// One playing (or pre-rolling) video: its player,
        /// looper, and layer, with the readiness of its
        /// first frame. The coordinator holds at most two:
        /// the one on screen and the one pre-rolling to
        /// replace it.
        private final class PlayerSlot {
            let player: AVQueuePlayer
            let looper: AVPlayerLooper
            let layer: AVPlayerLayer
            var itemObservation: NSKeyValueObservation?
            var layerObservation: NSKeyValueObservation?
            var isItemReady = false
            var isLayerReady = false
            var didReportFirstFrame = false

            init(player: AVQueuePlayer, looper: AVPlayerLooper, layer: AVPlayerLayer) {
                self.player = player
                self.looper = looper
                self.layer = layer
            }

            func tearDown() {
                itemObservation?.invalidate()
                layerObservation?.invalidate()
                itemObservation = nil
                layerObservation = nil
                player.pause()
                player.removeAllItems()
                layer.player = nil
                layer.removeFromSuperlayer()
            }
        }

        private weak var view: LCWallpaperPlayerView?
        /// The slot on screen. Nil until the first load.
        private var current: PlayerSlot?
        /// A replacement pre-rolling beside `current`,
        /// swapped in on its first frame. Nil when no
        /// replacement is pending.
        private var incoming: PlayerSlot?
        private var url: URL?
        private var revision = -1
        private var onFirstFrame: (() -> Void)?

        /// Whether SwiftUI wants playback (tab showing,
        /// scene active).
        private var wantsPlayback = false
        /// Whether the LCDesktop desktop covers the app
        /// list, by its Darwin notifications. False until
        /// it says otherwise: no signal, no pause.
        private var isDesktopCovering = false
        /// Whether a multitask guest window covers most
        /// of this view.
        private var isGuestCovering = false
        /// Whether this view sits in the key window.
        private var isInKeyWindow = true

        private var coverageTimer: Timer?
        private var windowObservers: [NSObjectProtocol] = []

        /// Whether playback is actually running right
        /// now (the applied state, after coverage),
        /// so pause/play transitions can persist and
        /// restore the shared playback position.
        private var isCurrentlyPlaying = false
        /// When the position was last persisted, for
        /// the periodic save while playing.
        private var lastPositionSave = Date.distantPast

        func attach(to view: LCWallpaperPlayerView, url: URL, isPlaying: Bool, revision: Int, onFirstFrame: @escaping () -> Void) {
            self.view = view
            // Clear, so the poster under this view shows
            // until the first frame lands; the player
            // layers themselves are opaque.
            view.isOpaque = false
            view.backgroundColor = .clear
            registerDesktopNotifications()
            registerWindowNotifications()
            startCoveragePolling()
            update(url: url, isPlaying: isPlaying, revision: revision, onFirstFrame: onFirstFrame)
        }

        func update(url: URL, isPlaying: Bool, revision: Int, onFirstFrame: @escaping () -> Void) {
            self.onFirstFrame = onFirstFrame
            wantsPlayback = isPlaying
            // Only a new video (another file, or the file
            // replaced at the same path) loads anything.
            // Every other update — a desktop exit above
            // all — just re-applies playback to the
            // player already on screen, whose layer kept
            // its last frame while paused.
            if url != self.url || revision != self.revision {
                self.url = url
                self.revision = revision
                load(url)
            }
            refreshCoverage()
            applyPlayback()
        }

        func detach() {
            saveSharedPosition()
            coverageTimer?.invalidate()
            coverageTimer = nil
            for observer in windowObservers {
                NotificationCenter.default.removeObserver(observer)
            }
            windowObservers = []
            CFNotificationCenterRemoveEveryObserver(
                CFNotificationCenterGetDarwinNotifyCenter(),
                Unmanaged.passUnretained(self).toOpaque()
            )
            current?.tearDown()
            incoming?.tearDown()
            current = nil
            incoming = nil
            url = nil
            onFirstFrame = nil
        }

        /// Pre-rolls `url` on a fresh layer above the one
        /// on screen. The playing video is untouched
        /// until the new one's first frame is ready; then
        /// the new layer fades in over it and the old
        /// slot is torn down — one transition, no poster
        /// or black in between. With nothing on screen
        /// yet, the new layer fades in over the poster.
        private func load(_ url: URL) {
            guard let view else {
                return
            }
            // A replacement already pre-rolling is stale
            // the moment a newer one is asked for.
            incoming?.tearDown()
            incoming = nil

            let item = AVPlayerItem(url: url)
            // Never decode more picture than the screen
            // can show.
            item.preferredMaximumResolution = UIScreen.main.nativeBounds.size
            let player = AVQueuePlayer()
            player.isMuted = true
            player.actionAtItemEnd = .none
            // A wallpaper never waits for a stall to
            // recover on its own schedule; the looper
            // keeps the next pass queued.
            player.automaticallyWaitsToMinimizeStalling = false
            let looper = AVPlayerLooper(player: player, templateItem: item)

            let layer = AVPlayerLayer(player: player)
            layer.frame = view.bounds
            layer.videoGravity = .resizeAspectFill
            layer.isOpaque = true
            layer.opacity = 0
            view.layer.addSublayer(layer)

            let slot = PlayerSlot(player: player, looper: looper, layer: layer)
            incoming = slot

            // Continue the shared loop: seek to where
            // the position (saved by whichever side
            // played last) has advanced to by now,
            // before the first frame can show.
            if let target = LCWallpaperPlaybackState.resumePosition(for: url), target > 0.05 {
                player.seek(
                    to: CMTime(seconds: target, preferredTimescale: 600),
                    toleranceBefore: .zero,
                    toleranceAfter: .zero
                )
            }

            // The looper plays copies of the template, so
            // readiness is read from the item it put in
            // front; the layer reporting a frame ready
            // for display is the other half of "first
            // frame".
            if let currentItem = player.currentItem {
                slot.itemObservation = currentItem.observe(\.status, options: [.initial, .new]) { [weak self, weak slot] observedItem, _ in
                    guard observedItem.status == .readyToPlay else {
                        return
                    }
                    DispatchQueue.main.async {
                        slot?.isItemReady = true
                        if let slot {
                            self?.slotBecameReady(slot)
                        }
                    }
                }
            } else {
                // No item to watch: the layer's word is
                // enough, since a frame ready for display
                // means its item was ready to play.
                slot.isItemReady = true
            }
            slot.layerObservation = layer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self, weak slot] observedLayer, _ in
                guard observedLayer.isReadyForDisplay else {
                    return
                }
                DispatchQueue.main.async {
                    slot?.isLayerReady = true
                    if let slot {
                        self?.slotBecameReady(slot)
                    }
                }
            }
            applyPlayback()
        }

        /// A slot's first frame is ready. If it's the
        /// pre-rolling replacement, fade it in over
        /// whatever is on screen (the old video, or the
        /// poster on first load) and make it current;
        /// the poster is told it can go once the fade
        /// lands.
        private func slotBecameReady(_ slot: PlayerSlot) {
            guard slot.isItemReady, slot.isLayerReady, slot === incoming else {
                return
            }
            incoming = nil
            let replaced = current
            current = slot
            restoreSharedPosition()
            slot.layerObservation?.invalidate()
            slot.layerObservation = nil
            slot.itemObservation?.invalidate()
            slot.itemObservation = nil
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.25)
            CATransaction.setCompletionBlock { [weak self, weak slot] in
                replaced?.tearDown()
                guard let self, let slot, slot === self.current, !slot.didReportFirstFrame else {
                    return
                }
                slot.didReportFirstFrame = true
                self.onFirstFrame?()
            }
            slot.layer.opacity = 1
            CATransaction.commit()
            applyPlayback()
        }

        private func applyPlayback() {
            let shouldPlay = wantsPlayback && !isDesktopCovering && !isGuestCovering && isInKeyWindow
            if shouldPlay {
                if !isCurrentlyPlaying {
                    // Resuming: the desktop may have
                    // advanced the loop meanwhile —
                    // seek to the shared position
                    // before playing.
                    restoreSharedPosition()
                }
                current?.player.play()
                incoming?.player.play()
            } else {
                if isCurrentlyPlaying {
                    saveSharedPosition()
                }
                current?.player.pause()
                incoming?.player.pause()
            }
            isCurrentlyPlaying = shouldPlay
        }

        // MARK: - Shared playback position

        /// Persists the current slot's position for
        /// the desktop (and the next resume here).
        private func saveSharedPosition() {
            guard let url, let slot = current ?? incoming else {
                return
            }
            let position = slot.player.currentTime().seconds
            let duration = slot.player.currentItem?.duration.seconds ?? .nan
            guard position.isFinite, duration.isFinite, duration > 0 else {
                return
            }
            LCWallpaperPlaybackState.save(
                position: position,
                duration: duration,
                wallpaperID: LCWallpaperPlaybackState.wallpaperID(for: url)
            )
            lastPositionSave = Date()
        }

        /// Seeks the current slot to the shared
        /// position (advanced by wall-clock elapsed,
        /// wrapped into the loop) when it has drifted
        /// from it — the desktop played meanwhile, or
        /// this side sat paused.
        private func restoreSharedPosition() {
            guard let url, let slot = current ?? incoming,
                  let target = LCWallpaperPlaybackState.resumePosition(for: url) else {
                return
            }
            let duration = slot.player.currentItem?.duration.seconds ?? .nan
            let position = slot.player.currentTime().seconds
            guard position.isFinite else {
                return
            }
            if duration.isFinite, duration > 0 {
                var drift = abs(position - target)
                drift = min(drift, duration - drift)
                guard drift > 0.35 else {
                    return
                }
            }
            slot.player.seek(
                to: CMTime(seconds: target, preferredTimescale: 600),
                toleranceBefore: .zero,
                toleranceAfter: .zero
            )
        }

        // MARK: - Coverage

        /// Re-reads whether a guest window covers this
        /// view and whether its window is key, pausing or
        /// resuming to match. Runs on window changes and
        /// twice a second while attached, since a guest
        /// window can come and go without anything in
        /// SwiftUI changing.
        private func refreshCoverage() {
            isGuestCovering = guestCoversView()
            if let window = view?.window {
                isInKeyWindow = !window.isHidden && window.isKeyWindow
            } else {
                isInKeyWindow = false
            }
            applyPlayback()
        }

        /// Whether the frontmost multitask guest window
        /// covers most of this view. Frontmost is read the
        /// way DecoratedAppSceneViewController's
        /// frontmostVisibleWindow reads it — the window
        /// host's subviews back to front, the first
        /// visible guest window wins — spelled out here
        /// because that method isn't in the header Swift
        /// sees. A small floating window leaves wallpaper
        /// showing around it, so only a window covering
        /// most of the view pauses the video.
        private func guestCoversView() -> Bool {
            guard #available(iOS 16.0, *), let view, view.window != nil else {
                return false
            }
            let host = MultitaskDockManager.shared.windowHostingView
            for guestView in host.subviews.reversed() {
                guard !guestView.isHidden,
                      guestView._viewDelegate() is DecoratedAppSceneViewController else {
                    continue
                }
                let ownFrame = view.convert(view.bounds, to: nil)
                let guestFrame = guestView.convert(guestView.bounds, to: nil)
                let covered = ownFrame.intersection(guestFrame)
                guard !covered.isNull, ownFrame.width > 0, ownFrame.height > 0 else {
                    return false
                }
                let coveredShare = (covered.width * covered.height) / (ownFrame.width * ownFrame.height)
                return coveredShare >= 0.8
            }
            return false
        }

        private func startCoveragePolling() {
            let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
                // Paused by SwiftUI anyway (another tab, an
                // inactive scene): nothing to re-read until
                // playback is wanted again, which refreshes
                // coverage on its way in.
                guard let self, self.wantsPlayback else {
                    return
                }
                self.refreshCoverage()
                if self.isCurrentlyPlaying, Date().timeIntervalSince(self.lastPositionSave) >= 2 {
                    self.saveSharedPosition()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            coverageTimer = timer
        }

        private func registerWindowNotifications() {
            let center = NotificationCenter.default
            for name in [UIWindow.didBecomeKeyNotification, UIWindow.didResignKeyNotification, UIWindow.didBecomeVisibleNotification, UIWindow.didBecomeHiddenNotification] {
                let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    self?.refreshCoverage()
                }
                windowObservers.append(observer)
            }
        }

        // MARK: - LCDesktop desktop

        /// Listens for the LCDesktop module saying its
        /// desktop came up or went away, so the video
        /// pauses under it and the store re-reads the
        /// wallpaper files the desktop may have rewritten
        /// when it goes away. The module may never post
        /// these; until it does, nothing here changes.
        private func registerDesktopNotifications() {
            let center = CFNotificationCenterGetDarwinNotifyCenter()
            let observer = Unmanaged.passUnretained(self).toOpaque()
            let callback: CFNotificationCallback = { _, observer, name, _, _ in
                guard let observer, let name else {
                    return
                }
                let coordinator = Unmanaged<Coordinator>.fromOpaque(observer).takeUnretainedValue()
                let shown = (name.rawValue as String) == "com.kdt.livecontainer.lcdDesktopShown"
                DispatchQueue.main.async {
                    coordinator.isDesktopCovering = shown
                    coordinator.applyPlayback()
                    if !shown {
                        LCWallpaperStore.shared.reloadIfChanged()
                    }
                }
            }
            CFNotificationCenterAddObserver(center, observer, callback, "com.kdt.livecontainer.lcdDesktopShown" as CFString, nil, .deliverImmediately)
            CFNotificationCenterAddObserver(center, observer, callback, "com.kdt.livecontainer.lcdDesktopHidden" as CFString, nil, .deliverImmediately)
        }
    }
}

/// A view hosting the player layers, so the video
/// fills it with no layout of its own beyond keeping
/// its sublayers at its bounds. A plain container
/// layer, not a player layer: a replacement video
/// pre-rolls on its own layer above the playing one.
/// The settings preview plays on `playerLayer`
/// directly; the background's coordinator adds its
/// own layers above it and leaves it empty.
final class LCWallpaperPlayerView: UIView {
    let playerLayer = AVPlayerLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        layer.addSublayer(playerLayer)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        for sublayer in layer.sublayers ?? [] {
            sublayer.frame = bounds
        }
    }
}
