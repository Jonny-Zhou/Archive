//
//  HomeScreenPresentation.swift
//  LiveContainerSwiftUI
//

import SwiftUI

/// Opens Settings, Sources or an app's settings over the Home Screen. The
/// screen zooms out of its icon and covers the Home Screen, the way an app
/// opens, and a swipe in from the left edge closes it again. The zoom is
/// the Home Screen's own (HomeZoomPresentedView) rather than the system's:
/// the system's zoom shrinks the Home Screen into a frame of the window's
/// background — white in Light Mode, black in Dark — around the whole
/// screen. The cover's own background is clear, so the Home Screen shows
/// around the screen as it grows out of its icon and shrinks back into
/// it, and recedes a little as it does. iOS 17 opens it as a sheet on
/// iPhone. On an iPad, iOS 17's sheet would be a narrow card too small
/// for Settings' sidebar, so there it covers the Home Screen too, with
/// the same zoom.
struct HomeScreenPresentation: ViewModifier {
    @Bindable var model: HomeScreenModel
    /// The namespace the icons are marked in as zoom sources.
    let zoomNamespace: Namespace.ID

    func body(content: Content) -> some View {
        if Self.coversHomeScreen {
            content.fullScreenCover(item: $model.presentedScreen, onDismiss: model.presentedScreenDidClose) { screen in
                HomeZoomPresentedView(screen: screen)
                    // No bottom lining of the system's own — white in
                    // Light Mode, black in Dark — behind the zoom: the
                    // Home Screen itself shows around the growing screen.
                    .presentationBackground(.clear)
            }
        } else {
            content.sheet(item: $model.presentedScreen, onDismiss: model.presentedScreenDidClose) { screen in
                HomePresentedScreenView(screen: screen)
                    // The floating button floats over the sheet
                    // too, wired as the zoom path wires it.
                    .onAppear {
                        let homeModel = model
                        MultitaskDockManager.shared.wireFloatingHomeButton(
                            home: { [weak homeModel] in homeModel?.goHome() },
                            switcher: { [weak homeModel] in homeModel?.openTaskSwitcher() ?? false }
                        )
                        MultitaskDockManager.shared.setBuiltInScreenPresented(true)
                    }
                    .onDisappear {
                        MultitaskDockManager.setBuiltInScreenPresentedIfCreated(false)
                    }
            }
        }
    }

    /// Whether a screen opened over the Home Screen covers it completely,
    /// which it does from iOS 18, and on iPad on iOS 17. The status bar then
    /// follows the screen while it's open.
    static var coversHomeScreen: Bool {
        if #available(iOS 18.0, *) {
            true
        } else {
            !SharedModel.isPhone
        }
    }
}
