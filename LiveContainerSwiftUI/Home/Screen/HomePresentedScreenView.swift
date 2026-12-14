//
//  HomePresentedScreenView.swift
//  LiveContainerSwiftUI
//

import SwiftUI
import UIKit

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
            // The navigation containers inside paint their own
            // opaque system background over this wallpaper, so
            // the pages sit on black instead of the desktop;
            // this clears those containers' backgrounds (and
            // keeps clearing them as pages push) so the
            // wallpaper shows through wherever a page's own
            // scroll background is hidden.
            PresentedNavigationTransparency()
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
/// same store the desktop does. It lives only here, behind the
/// whole screen: the pages inside wear no wallpaper of their
/// own, so a push or pop slides the pages over a still picture
/// instead of splicing two copies of it at different offsets
/// (ZC 2.0.0.42). PresentedNavigationTransparency clears the
/// navigation containers' own backgrounds so this one shows
/// through wherever a page lets it.
struct PresentedWallpaperBackground: View {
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

/// A presented page's own opaque backing: the screen's
/// wallpaper again, drawn at the window's size and offset
/// back to the window's origin, so it stands still on the
/// screen while the page slides over the one beneath it.
/// At rest it coincides with the single wallpaper behind
/// the whole screen; during a push or pop it covers the
/// page below completely, so no text or title of that page
/// ghosts through this one's clear places (2.0.0.43; the
/// single-layer wallpaper of 2.0.0.42 left every page
/// transparent in transit).
struct PresentedPageOpaqueBacking: ViewModifier {
    func body(content: Content) -> some View {
        content.background {
            GeometryReader { geo in
                let frame = geo.frame(in: .global)
                let screen = UIScreen.main.bounds
                PresentedWallpaperBackground()
                    .frame(width: screen.width, height: screen.height)
                    .offset(x: -frame.minX, y: -frame.minY)
            }
            .ignoresSafeArea()
        }
    }
}

extension View {
    /// Gives a page pushed inside a presented screen its
    /// opaque, screen-aligned wallpaper backing.
    func presentedPageBacking() -> some View {
        modifier(PresentedPageOpaqueBacking())
    }
}

/// Clears the opaque system background SwiftUI's navigation
/// containers paint behind their pages, so a presented
/// screen's pages sit on the wallpaper behind them instead
/// of on black (2.0.0.39 put the wallpaper behind the whole
/// screen, and the containers covered it). It walks the
/// window's view controllers for navigation controllers —
/// stacks, the split view's columns, the sources page's
/// navigation view — and clears their views' backgrounds
/// and their pages' views' backgrounds. Pages push after it
/// first runs, so it keeps watch on a fast timer while the
/// screen is up, clearing only what isn't clear yet: a page
/// sliding in is clear from its first frames instead of
/// arriving opaque and clearing a beat later (ZC 2.0.0.42).
/// The pages' own scroll backgrounds are hidden separately
/// (the screen's `scrollContentBackground`, the glass
/// forms), and sheets keep their own presentation
/// background behind the cleared views, so they look as
/// they did.
private struct PresentedNavigationTransparency: UIViewRepresentable {
    func makeUIView(context: Context) -> PresentedNavigationTransparencyView {
        PresentedNavigationTransparencyView()
    }

    func updateUIView(_ uiView: PresentedNavigationTransparencyView, context: Context) {
        uiView.scheduleClear()
    }
}

private final class PresentedNavigationTransparencyView: UIView {
    private var timer: Timer?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        timer?.invalidate()
        timer = nil
        guard window != nil else {
            return
        }
        scheduleClear()
        // Twenty times a second, so a page pushed mid-transition
        // is cleared within a frame or two of appearing. The walk
        // is small — the window's controllers and their pages —
        // and clear() skips what's already clear, so the steady
        // cost is a short walk that changes nothing.
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            self?.clearBackgrounds()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func scheduleClear() {
        for delay in [0.0, 0.15, 0.4] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.clearBackgrounds()
            }
        }
    }

    private func clearBackgrounds() {
        guard let window else {
            return
        }
        var controllers: [UIViewController] = []
        collect(from: window.rootViewController, into: &controllers)
        for controller in controllers {
            if controller is UINavigationController {
                clear(controller.view)
                for page in controller.children {
                    clear(page.view)
                }
            }
        }
    }

    private func clear(_ view: UIView?) {
        guard let view, view.backgroundColor != .clear else {
            return
        }
        view.backgroundColor = .clear
    }

    private func collect(from controller: UIViewController?, into controllers: inout [UIViewController]) {
        guard let controller else {
            return
        }
        controllers.append(controller)
        for child in controller.children {
            collect(from: child, into: &controllers)
        }
        collect(from: controller.presentedViewController, into: &controllers)
    }
}
