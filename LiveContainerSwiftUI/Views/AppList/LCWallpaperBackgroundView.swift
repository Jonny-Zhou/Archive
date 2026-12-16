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
//  poster frame, and only while this tab is on screen
//  and the app is active: hidden, it is paused and costs
//  nothing.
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

    var body: some View {
        let isDimmed = wallpaper.isCustom && wallpaper.dimsInDarkMode && colorScheme == .dark
        let isPlaying = isVisible && scenePhase == .active

        Color.clear
            .overlay {
                if let image = wallpaper.image {
                    ZStack {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()

                        if let videoURL = wallpaper.videoURL {
                            LCWallpaperVideoView(url: videoURL, isPlaying: isPlaying)
                        }

                        Color.black
                            .opacity(isDimmed ? LCWallpaperStore.dimming : 0)
                    }
                    .transition(.opacity)
                }
            }
            .clipped()
            .animation(LCWallpaperStore.modeChange, value: wallpaper.image)
            .animation(LCWallpaperStore.modeChange, value: wallpaper.videoURL)
            .animation(LCWallpaperStore.modeChange, value: isDimmed)
            .ignoresSafeArea()
            .accessibilityHidden(true)
            .onAppear { isVisible = true }
            .onDisappear { isVisible = false }
    }
}

/// A muted, looping video filling its frame. The player
/// layer stays invisible until its first frame is ready,
/// so the poster under it shows instead of a black flash,
/// and it pauses the moment `isPlaying` turns false.
struct LCWallpaperVideoView: UIViewRepresentable {
    let url: URL
    let isPlaying: Bool

    func makeUIView(context: Context) -> LCWallpaperPlayerView {
        let view = LCWallpaperPlayerView()
        context.coordinator.attach(to: view, url: url)
        return view
    }

    func updateUIView(_ view: LCWallpaperPlayerView, context: Context) {
        context.coordinator.update(url: url, isPlaying: isPlaying)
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
        private var isPlaying = false
        private var readyObservation: NSKeyValueObservation?

        func attach(to view: LCWallpaperPlayerView, url: URL) {
            self.view = view
            update(url: url, isPlaying: isPlaying)
        }

        func update(url: URL, isPlaying: Bool) {
            self.isPlaying = isPlaying
            if url != self.url {
                self.url = url
                load(url)
            }
            if isPlaying {
                player?.play()
            } else {
                player?.pause()
            }
        }

        func detach() {
            readyObservation?.invalidate()
            readyObservation = nil
            looper = nil
            player?.pause()
            player?.removeAllItems()
            view?.playerLayer.player = nil
            player = nil
            url = nil
        }

        private func load(_ url: URL) {
            guard let view else {
                return
            }
            readyObservation?.invalidate()
            let item = AVPlayerItem(url: url)
            let player = AVQueuePlayer()
            player.isMuted = true
            player.actionAtItemEnd = .none
            // A wallpaper never waits for a stall to
            // recover on its own schedule; the looper
            // keeps the next pass queued.
            player.automaticallyWaitsToMinimizeStalling = false
            looper = AVPlayerLooper(player: player, templateItem: item)
            self.player = player

            let layer = view.playerLayer
            layer.player = player
            layer.videoGravity = .resizeAspectFill
            layer.opacity = 0
            readyObservation = layer.observe(\.isReadyForDisplay, options: [.initial, .new]) { observedLayer, _ in
                guard observedLayer.isReadyForDisplay else {
                    return
                }
                DispatchQueue.main.async {
                    CATransaction.begin()
                    CATransaction.setAnimationDuration(0.3)
                    observedLayer.opacity = 1
                    CATransaction.commit()
                }
            }
            if isPlaying {
                player.play()
            }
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
