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
//  outside it (LCDesktop writes the files directly),
//  and every store commit rebuilds the picture stack
//  by revision, so a change made there shows here the
//  moment the desktop goes away — no relaunch, no tab
//  switch.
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
    /// for as long as it plays.
    @State private var isPosterHidden = false

    /// Bumped just after the LCDesktop desktop goes
    /// away. A wallpaper commit landing while the
    /// desktop covers this tab can leave the rebuilt
    /// stack unpainted until the next tab switch;
    /// folding this into the stack's identity forces
    /// one more rebuild once the tab is uncovered.
    @State private var repaintTick = 0

    var body: some View {
        let isDimmed = wallpaper.isCustom && wallpaper.dimsInDarkMode && colorScheme == .dark
        let isPlaying = isVisible && scenePhase == .active

        Color.clear
            .overlay {
                if let image = wallpaper.image {
                    ZStack {
                        if wallpaper.videoURL == nil || !isPosterHidden {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFill()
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
                    // A new wallpaper rebuilds this stack
                    // outright: the store bumps the revision
                    // on every commit, so a reload landing
                    // while the desktop covers this tab
                    // still repaints the moment the desktop
                    // goes away, with no tab switch needed.
                    // The transition crossfades old into new.
                    .id("\(wallpaper.wallpaperRevision)-\(repaintTick)")
                    .transition(.opacity)
                }
            }
            .clipped()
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
            .onChange(of: wallpaper.wallpaperRevision) { _ in
                // The rebuilt stack's player starts over,
                // so its poster shows until the first
                // frame lands again.
                isPosterHidden = false
            }
            .onReceive(NotificationCenter.default.publisher(for: UIWindow.didBecomeKeyNotification)) { _ in
                // This window is frontmost again (the
                // desktop went away, a guest closed):
                // re-check the files in case a change
                // landed while it was covered. The stamp
                // check makes this free when nothing moved.
                wallpaper.reloadIfChanged()
            }
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("LCDDesktopDidHide"))) { _ in
                // The desktop went away (the module posts
                // this in-process). Rebuild the picture
                // stack once the exit animation has
                // uncovered this tab, so a wallpaper
                // committed under the desktop paints
                // without waiting for a tab switch.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    repaintTick += 1
                    LCDebugLog.append("LCWallpaperReload.log", "background repaint tick=\(repaintTick) revision=\(wallpaper.wallpaperRevision)")
                }
            }
    }
}

/// A muted, looping video filling its frame. The player
/// layer stays invisible until its first frame is ready,
/// so the poster under it shows instead of a black flash;
/// once that frame is ready the poster is told it can go.
/// Playback pauses the moment the video can't be seen:
/// `isPlaying` turning false, a guest window or the
/// LCDesktop desktop covering it, or its window stopping
/// being the key one.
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
        private weak var view: LCWallpaperPlayerView?
        private var player: AVQueuePlayer?
        private var looper: AVPlayerLooper?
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

        private var layerReadyObservation: NSKeyValueObservation?
        private var itemReadyObservation: NSKeyValueObservation?
        private var isItemReady = false
        private var isLayerReady = false
        private var didReportFirstFrame = false

        private var coverageTimer: Timer?
        private var windowObservers: [NSObjectProtocol] = []

        func attach(to view: LCWallpaperPlayerView, url: URL, isPlaying: Bool, revision: Int, onFirstFrame: @escaping () -> Void) {
            self.view = view
            view.isOpaque = true
            view.backgroundColor = .black
            registerDesktopNotifications()
            registerWindowNotifications()
            startCoveragePolling()
            update(url: url, isPlaying: isPlaying, revision: revision, onFirstFrame: onFirstFrame)
        }

        func update(url: URL, isPlaying: Bool, revision: Int, onFirstFrame: @escaping () -> Void) {
            self.onFirstFrame = onFirstFrame
            wantsPlayback = isPlaying
            if url != self.url || revision != self.revision {
                self.url = url
                self.revision = revision
                load(url)
            }
            refreshCoverage()
            applyPlayback()
        }

        func detach() {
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
            layerReadyObservation?.invalidate()
            layerReadyObservation = nil
            itemReadyObservation?.invalidate()
            itemReadyObservation = nil
            looper = nil
            player?.pause()
            player?.removeAllItems()
            view?.playerLayer.player = nil
            player = nil
            url = nil
            onFirstFrame = nil
        }

        private func load(_ url: URL) {
            guard let view else {
                return
            }
            layerReadyObservation?.invalidate()
            itemReadyObservation?.invalidate()
            isItemReady = false
            isLayerReady = false
            didReportFirstFrame = false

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
            looper = AVPlayerLooper(player: player, templateItem: item)
            self.player = player

            // The looper plays copies of the template, so
            // readiness is read from the item it put in
            // front; the layer reporting a frame ready
            // for display is the other half of "first
            // frame".
            if let currentItem = player.currentItem {
                itemReadyObservation = currentItem.observe(\.status, options: [.initial, .new]) { [weak self] observedItem, _ in
                    guard observedItem.status == .readyToPlay else {
                        return
                    }
                    DispatchQueue.main.async {
                        self?.isItemReady = true
                        self?.reportFirstFrameIfReady()
                    }
                }
            } else {
                // No item to watch: the layer's word is
                // enough, since a frame ready for display
                // means its item was ready to play.
                isItemReady = true
            }

            let layer = view.playerLayer
            layer.player = player
            layer.videoGravity = .resizeAspectFill
            layer.isOpaque = true
            layer.opacity = 0
            layerReadyObservation = layer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] observedLayer, _ in
                guard observedLayer.isReadyForDisplay else {
                    return
                }
                DispatchQueue.main.async {
                    CATransaction.begin()
                    CATransaction.setAnimationDuration(0.3)
                    observedLayer.opacity = 1
                    CATransaction.commit()
                    self?.isLayerReady = true
                    self?.reportFirstFrameIfReady()
                }
            }
            applyPlayback()
        }

        private func reportFirstFrameIfReady() {
            guard isItemReady, isLayerReady, !didReportFirstFrame else {
                return
            }
            didReportFirstFrame = true
            onFirstFrame?()
        }

        private func applyPlayback() {
            if wantsPlayback, !isDesktopCovering, !isGuestCovering, isInKeyWindow {
                player?.play()
            } else {
                player?.pause()
            }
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

/// A view whose layer is the player layer, so the video
/// fills it with no layout of its own.
final class LCWallpaperPlayerView: UIView {
    override class var layerClass: AnyClass {
        AVPlayerLayer.self
    }

    var playerLayer: AVPlayerLayer {
        // The layer class above makes this certain.
        layer as! AVPlayerLayer
    }
}
