//
//  LCWallpaperBackgroundView.swift
//  LiveContainerSwiftUI
//
//  What the app list shows behind its banners: the chosen
//  wallpaper filling the screen, dimmed a little in Dark
//  Mode while that's turned on, or nothing, which leaves
//  the default background. The photo is decoded once by
//  LCWallpaperStore, so this layer is a still image: tab
//  switches and scrolling never pay for it.
//

import SwiftUI

struct LCWallpaperBackgroundView: View {
    @ObservedObject private var wallpaper = LCWallpaperStore.shared
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDimmed = wallpaper.isCustom && wallpaper.dimsInDarkMode && colorScheme == .dark

        Color.clear
            .overlay {
                if let image = wallpaper.image {
                    ZStack {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()

                        Color.black
                            .opacity(isDimmed ? LCWallpaperStore.dimming : 0)
                    }
                    .transition(.opacity)
                }
            }
            .clipped()
            .animation(LCWallpaperStore.modeChange, value: wallpaper.image)
            .animation(LCWallpaperStore.modeChange, value: isDimmed)
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }
}
