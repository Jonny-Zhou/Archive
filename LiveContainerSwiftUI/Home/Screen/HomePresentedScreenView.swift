//
//  HomePresentedScreenView.swift
//  LiveContainerSwiftUI
//

import SwiftUI

/// The screen open over the Home Screen: zContainer's Settings or Sources,
/// or an app's settings. Dragging it down closes it back to the Home
/// Screen, so it carries no Home button bar of its own. Behind its
/// content it shows the Home Screen's wallpaper, as LC's pages do
/// over theirs, so the built-in apps sit on the desktop rather
/// than on black.
struct HomePresentedScreenView: View {
    /// Which screen to show.
    let screen: HomePresentedScreen

    /// This screen's whole size, measured on iPad only and handed down as
    /// `presentedScreenSize`. It stays nil on iPhone.
    @State private var size: CGSize?

    var body: some View {
        Group {
            switch screen {
            case .settings(let deepLink):
                SettingsView(deepLink: deepLink)
            case .sources:
                ZCSourcesScreen()
            case .appSettings(let app):
                HomeAppSettingsScreen(app: app)
            }
        }
        // The screens' own scroll views let the wallpaper show
        // through where their cards and glass don't cover it.
        .scrollContentBackground(.hidden)
        .background {
            PresentedWallpaperBackground()
            if !SharedModel.isPhone {
                Color.clear
                    .ignoresSafeArea()
                    .onGeometryChange(for: CGSize.self, of: { $0.size }, action: sizeChanged)
            }
        }
        .environment(\.presentedScreenSize, size)
        // A screen presented over the Home Screen doesn't keep the tint given
        // the window's root, so it's given again: Zeus's pink, switches too.
        .tint(AppAccent.color)
    }

    private func sizeChanged(_ newSize: CGSize) {
        size = newSize
    }
}

/// The Home Screen's wallpaper behind a presented screen: the
/// same picture the desktop shows, filling the screen, dimmed
/// in Dark Mode as the desktop dims it, with a light scrim over
/// it so text and glass cards stay readable over bright parts.
/// It follows the wallpaper as it changes, since it reads the
/// same store the desktop does.
private struct PresentedWallpaperBackground: View {
    @Environment(WallpaperStore.self) private var wallpaper
    @Environment(SystemAppearance.self) private var system

    var body: some View {
        let isDimmed = wallpaper.isCustom && wallpaper.dimsInDarkMode && system.isDark

        Color.black
            .overlay {
                if let image = wallpaper.image {
                    ZStack {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()

                        Color.black
                            .opacity(isDimmed ? HomeDesign.wallpaperDimming : 0)

                        // The scrim that keeps the screen's text
                        // readable over the picture's bright parts.
                        Color.black
                            .opacity(system.isDark ? 0.30 : 0.10)
                    }
                    .transition(.opacity)
                }
            }
            .clipped()
            .animation(HomeDesign.modeChange, value: wallpaper.image)
            .animation(HomeDesign.modeChange, value: isDimmed)
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }
}
