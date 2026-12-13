//
//  HomeEditMenu.swift
//  LiveContainerSwiftUI
//

import SwiftUI
import UIKit

/// Edit, the glass capsule edit mode shows at the top left, as iOS's does,
/// and its menu: Add Widget, which opens the widget gallery, Customize, which
/// picks the app theme, and Edit Wallpaper, which chooses a photo, as on iOS;
/// then installing an app from an IPA in Files or from a link, through the
/// same install as everything else.
struct HomeEditMenu: View {
    /// The capsule's size, which HomeMetrics picks for the screen.
    let size: CGSize

    @Environment(HomeScreenModel.self) private var model
    @Environment(AppLaunchCoordinator.self) private var coordinator
    @State private var isChoosingWallpaper = false
    @State private var isShowingMenu = false
    // Set when the long press fires, so the tap that ends the same touch
    // doesn't also open the menu on its way up.
    @State private var longPressFiredAt: Date?

    var body: some View {
        // A plain button, not a Menu: a Menu runs its own presentation
        // gestures and swallows an attached long press, so the long press
        // below never fired while this was a Menu. The button opens the
        // same items as a dialog on tap, and the simultaneous long press
        // goes straight to installing from Files.
        Button {
            if let longPressFiredAt, Date.now.timeIntervalSince(longPressFiredAt) < 0.6 {
                return
            }
            isShowingMenu = true
        } label: {
            HomeEditCapsule(title: "zc.home.edit".loc, size: size)
        }
        .buttonStyle(.plain)
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.45)
                .onEnded { _ in
                    guard !coordinator.isInstalling else {
                        return
                    }
                    longPressFiredAt = .now
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    model.chooseIPA()
                }
        )
        .confirmationDialog("zc.home.edit".loc, isPresented: $isShowingMenu, titleVisibility: .hidden) {
            Button("zc.home.addWidget".loc, action: addWidget)
            Button("zc.home.customize".loc, action: customize)
            Button("zc.home.editWallpaper".loc, action: chooseWallpaper)
            Button("lc.appList.installFromIpa".loc, action: model.chooseIPA)
                .disabled(coordinator.isInstalling)
            Button("lc.appList.installFromUrl".loc, action: model.askForInstallURL)
                .disabled(coordinator.isInstalling)
            Button("lc.common.cancel".loc, role: .cancel) {}
        }
        .wallpaperPicker(isPresented: $isChoosingWallpaper)
    }

    private func addWidget() {
        model.isAddingWidget = true
    }

    private func customize() {
        model.isCustomizing = true
    }

    private func chooseWallpaper() {
        isChoosingWallpaper = true
    }
}

/// One of edit mode's glass capsules, Edit or Done, with its word in white,
/// as iOS draws them, at least `size` across, wider for a longer word. It
/// lights up under a trackpad or mouse pointer, and takes touches across the
/// least touch size.
struct HomeEditCapsule: View {
    let title: String
    let size: CGSize

    var body: some View {
        Text(title)
            .font(.system(size: HomeDesign.editCapsuleFontSize, weight: .semibold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .padding(.horizontal, HomeDesign.editCapsulePadding)
            .frame(minWidth: size.width, minHeight: size.height, maxHeight: size.height)
            .homeGlass(.capsule, isInteractive: true)
            .contentShape(.hoverEffect, .capsule)
            .hoverEffect(.highlight)
            .frame(minHeight: HomeDesign.minimumTouchSize)
            .contentShape(.rect)
    }
}
