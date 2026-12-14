//
//  HomeScreenView.swift
//  LiveContainerSwiftUI
//

import SwiftUI

/// zContainer's main screen: a Home Screen like the iPhone's, on the halo
/// wallpaper it comes with or a photo chosen for it, under the real status
/// bar. It shows the apps inside zContainer on
/// pages of icons with a dock, opens them with a tap, and opens Settings, an
/// app's settings and search over itself. It is the main window's root, so it
/// also runs HomeRouter's launch checks and links.
struct HomeScreenView: View {
    @Environment(HomeScreenModel.self) private var model
    @Environment(HomeRouter.self) private var router
    @Environment(AppLaunchCoordinator.self) private var coordinator
    @Environment(OnboardingModel.self) private var onboarding
    @Environment(WallpaperStore.self) private var wallpaper
    @Environment(SystemAppearance.self) private var system
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var zoomNamespace

    var body: some View {
        let presence = model.searchPresence

        ZStack {
            // The desktop itself — wallpaper, particles and icons in
            // one group, so a screen zooming open over it recedes the
            // whole of it a little, as iOS's does, by the zoom's
            // progress. The dimming over it stays full screen.
            ZStack {
                // The wallpaper a touch larger than the screen, so
                // receding to 0.95 still covers it edge to edge and
                // no seam of the window's own wallpaper shows around
                // it.
                HomeWallpaperImage()
                    .scaleEffect(1.053)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                // The particle animation, over the wallpaper and
                // under the icons.
                HomeAnimationOverlay()

                // The Home Screen is laid out from the screen's top left corner,
                // as on iOS. A reader that covers the whole screen reads its safe
                // area as empty, so the outer reader stays in the safe area and
                // the insets are where the whole screen sits around it.
                GeometryReader { safeArea in
                    GeometryReader { screen in
                        HomeSpringboard(
                            metrics: HomeMetrics(
                                size: screen.size,
                                safeArea: Self.insets(of: safeArea.size, within: screen.frame(in: .named(Self.safeAreaSpace))),
                                isPhone: SharedModel.isPhone
                            ),
                            zoomNamespace: zoomNamespace
                        )
                    }
                    .ignoresSafeArea()
                }
                .coordinateSpace(.named(Self.safeAreaSpace))
                // Search's keyboard leaves the Home Screen where it is.
                .ignoresSafeArea(.keyboard)
                // Search covers the Home Screen for touches and for VoiceOver alike.
                .allowsHitTesting(!model.isSearching)
                .accessibilityHidden(model.isSearching)
            }
            .scaleEffect(desktopScale)

            // A screen zooming open over the Home Screen dims it a
            // little, by the zoom's progress, over the whole screen
            // while the desktop recedes under it.
            Color.black
                .opacity(0.22 * Double(model.presentedZoomProgress))
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .accessibilityHidden(true)

            // Search's dimming covers the whole screen and only fades, so
            // it has no edge as search slides in. iPad has none.
            Color.black
                .opacity(HomeDesign.searchDimming * model.searchBackdropPresence)
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .accessibilityHidden(true)

            if model.isSearching || model.searchPull > 0 {
                // Search slides down and fades in with the pull, and only
                // takes touches and the keyboard once it is open.
                HomeSearchView()
                    .opacity(presence)
                    .offset(y: -HomeDesign.searchPullOffset * (1 - presence))
                    .allowsHitTesting(model.isSearching)
                    .transition(.opacity)
            }

            // On iPhone, while the split screen waits for its second app, the
            // apps to open there, in its second half, over black.
            if model.isPickingSplitApp {
                GeometryReader { safeArea in
                    GeometryReader { screen in
                        HomeSplitScreenPicker(
                            size: screen.size,
                            safeArea: Self.insets(of: safeArea.size, within: screen.frame(in: .named(Self.pickerSafeAreaSpace))),
                            metrics: model.metrics ?? .reference
                        )
                    }
                    .ignoresSafeArea()
                }
                .coordinateSpace(.named(Self.pickerSafeAreaSpace))
                .ignoresSafeArea(.keyboard)
                .transition(.opacity)
            }
        }
        .animation(HomeDesign.modeChange, value: model.isPickingSplitApp)
        // The Home Screen is drawn for a dark wallpaper, whatever the
        // appearance setting. Screens opened over it keep the setting.
        .environment(\.colorScheme, .dark)
        // Edit mode's buttons take the status bar's place, and an open folder
        // blurs it away with the rest of the Home Screen, as on iOS.
        .homeStatusBarHidden(model.isEditing || model.isFolderShown)
        // A screen over the Home Screen, onboarding, or a sheet from edit
        // mode's Edit menu, keeps the setting, as iOS's widget gallery is
        // light or dark as iOS is.
        .background {
            HomeWindowAppearance(isDark: !(model.isCoveredByScreen || model.isAddingWidget || model.isCustomizing || onboarding.coversHomeScreen))
        }
        // The wallpaper behind the window's root view too, so a sheet
        // shrinking the Home Screen settles it into its own picture
        // rather than into the window's white or black background.
        .background {
            HomeWindowBackground(
                image: wallpaper.image,
                isDimmed: wallpaper.isCustom && wallpaper.dimsInDarkMode && system.isDark
            )
        }
        .homePresentations(zoomNamespace: zoomNamespace)
        .homeRouting(router, onRoute: model.handle)
        .onReceive(model.appsPublisher, perform: model.syncApps)
        .onReceive(NotificationCenter.default.publisher(for: .LCPhoneSplitDidChange)) { _ in
            model.phoneSplitDidChange()
        }
        .onReceive(NotificationCenter.default.publisher(for: .multitaskDockAddApp)) { _ in
            model.beginAddingMultitaskApp()
        }
        .onReceive(NotificationCenter.default.publisher(for: .multitaskDockSplitApp)) { _ in
            model.beginSplitScreenFromDock()
        }
        .onChange(of: coordinator.appSettingsCloseRequests) {
            model.closeAppSettings()
        }
        .onAppear {
            // The floating Home button stands on the Home Screen too
            // while its setting is on: wire its actions to this
            // model and bring it up to date. With the setting off
            // the dock manager is left unmade, as it was.
            if UserDefaults.standard.bool(forKey: "LCShowHomeButtonInApps") {
                let homeModel = model
                MultitaskDockManager.shared.wireFloatingHomeButton(
                    home: { [weak homeModel] in homeModel?.goHome() },
                    switcher: { [weak homeModel] in homeModel?.openTaskSwitcher() ?? false }
                )
                MultitaskDockManager.shared.refreshFloatingHomeButton()
            }
        }
    }

    /// How far the desktop has receded under a screen zooming open
    /// over it: full size at rest, a twentieth smaller once the
    /// screen covers it, by the zoom's progress. With Reduce Motion
    /// the desktop stays put and only the dimming plays.
    private var desktopScale: CGFloat {
        reduceMotion ? 1 : 1 - 0.05 * model.presentedZoomProgress
    }

    /// The coordinate space of the safe area, which the whole screen is
    /// measured in to find the insets.
    private static let safeAreaSpace = "HomeSafeArea"
    /// The same, for the split screen's apps on offer.
    private static let pickerSafeAreaSpace = "HomeSplitPickerSafeArea"

    /// The safe area's insets, from its size and the whole screen's frame in
    /// its coordinates, which starts above and before it by the top and
    /// leading insets.
    private static func insets(of safeArea: CGSize, within screen: CGRect) -> EdgeInsets {
        EdgeInsets(
            top: max(-screen.minY, 0),
            leading: max(-screen.minX, 0),
            bottom: max(screen.maxY - safeArea.height, 0),
            trailing: max(screen.maxX - safeArea.width, 0)
        )
    }
}
