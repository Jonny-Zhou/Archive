//
//  HomeIconMenu.swift
//  LiveContainerSwiftUI
//

import SwiftUI

/// The menu a long press on an icon opens, as on the iOS Home Screen. An app's
/// menu has its own actions first, then Face ID, Edit Home Screen and Remove
/// App; a folder's has Rename and Edit Home Screen; Settings' has Edit Home
/// Screen and shortcuts into Settings: Edit Wallpaper, Tweak Management,
/// the particle animation's switch and effects, and Add App, which asks
/// how once the menu has closed, so the menu stays narrow. In edit mode the menu is empty, so a long press picks the
/// icon up instead. A drag out of the menu starts edit mode while the menu is
/// still closing, and changing a closing menu crashes UIKit, so the menus keep
/// their actions until that drag ends.
struct HomeIconMenu: View {
    /// The icon the menu belongs to.
    let item: HomeItem
    /// The app behind the icon, or nil for Settings.
    let app: LCAppModel?
    /// Whether the icon is a recent app in the iPad's dock.
    var isRecent = false

    @Environment(HomeScreenModel.self) private var model
    @Environment(AppLaunchCoordinator.self) private var coordinator
    @Environment(HomeAnimationStore.self) private var animation

    var body: some View {
        if !model.isEditing || model.isMenuDragging {
            switch item {
            case .app:
                if let app {
                    HomeAppMenu(app: app, showsEditHomeScreen: true, isRecent: isRecent)
                }
            case .folder(let id):
                Button("zc.home.renameFolder".loc, systemImage: "pencil") {
                    model.renameFolderFromMenu(id)
                }
                Button("zc.home.editHomeScreen".loc, systemImage: .homeScreenSymbol, action: model.beginEditingAfterMenu)
            case .settings:
                Button("zc.home.editHomeScreen".loc, systemImage: .homeScreenSymbol, action: model.beginEditingAfterMenu)
                Button("zc.home.editWallpaper".loc, systemImage: "camera.macro") {
                    model.openSettings(at: .wallpaper)
                }
                Button("zc.home.tweakManagement".loc, systemImage: "puzzlepiece.extension.fill") {
                    model.openSettings(at: .advanced, opensTweaks: true)
                }
                animationMenu
                Button("zc.home.addApp".loc, systemImage: "plus", action: model.chooseAdditionFromMenu)
                    .disabled(coordinator.isInstalling)
            case .widget:
                Button("zc.home.editHomeScreen".loc, systemImage: .homeScreenSymbol, action: model.beginEditingAfterMenu)
                Button("zc.widget.remove".loc, systemImage: "minus.circle", role: .destructive) {
                    model.requestRemoval(of: item)
                }
            }
        }
    }

    /// Settings' animation item: while the animation is off it turns it on
    /// with the effect picked from its submenu; while it's on, its submenu
    /// turns it off or switches the effect. It writes the same store
    /// Settings > Animation does, so the two stay in step.
    @ViewBuilder
    private var animationMenu: some View {
        if animation.isEnabled {
            Menu {
                Button("zc.home.animationOff".loc, systemImage: "xmark.circle") {
                    animation.isEnabled = false
                }
                ForEach(HomeAnimationEffect.allCases) { effect in
                    Button(effect.title, systemImage: effect.symbol) {
                        animation.effect = effect
                    }
                }
            } label: {
                Label("zc.home.animationOff".loc, systemImage: "xmark.circle")
            }
        } else {
            Menu {
                ForEach(HomeAnimationEffect.allCases) { effect in
                    Button(effect.title, systemImage: effect.symbol) {
                        animation.effect = effect
                        animation.isEnabled = true
                    }
                }
            } label: {
                Label("zc.home.animationOn".loc, systemImage: "sparkles")
            }
        }
    }
}
