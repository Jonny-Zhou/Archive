//
//  HomeIconMenu.swift
//  LiveContainerSwiftUI
//

import SwiftUI

/// The menu a long press on an icon opens, as on the iOS Home Screen. An app's
/// menu has its own actions first, then Face ID, Edit Home Screen and Remove
/// App; a folder's has Rename and Edit Home Screen; Settings' has Edit Home
/// Screen and shortcuts: Edit Wallpaper, which opens the photo picker at
/// once, Tweak Management, Animation, whose submenu turns the particle
/// animation on or off and picks its effect, and Add App, whose submenu
/// asks how. In edit mode the menu is empty, so a long press picks the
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
                Button("zc.home.editWallpaper".loc, systemImage: "camera.macro", action: model.pickWallpaperFromMenu)
                Button("zc.home.tweakManagement".loc, systemImage: "puzzlepiece.extension.fill") {
                    model.openSettings(at: .advanced, opensTweaks: true)
                }
                animationMenu
                addAppMenu
            case .widget:
                Button("zc.home.editHomeScreen".loc, systemImage: .homeScreenSymbol, action: model.beginEditingAfterMenu)
                Button("zc.widget.remove".loc, systemImage: "minus.circle", role: .destructive) {
                    model.requestRemoval(of: item)
                }
            }
        }
    }

    /// Settings' Animation item: its submenu turns the animation on or off
    /// and picks its effect, the effect showing checkmarked while it plays.
    /// Picking an effect turns the animation on with it. It writes the same
    /// store Settings > Animation does, so the two stay in step.
    private var animationMenu: some View {
        Menu {
            Button(
                animation.isEnabled ? "zc.home.animationTurnOff".loc : "zc.home.animationTurnOn".loc,
                systemImage: animation.isEnabled ? "xmark.circle" : "checkmark.circle"
            ) {
                animation.isEnabled.toggle()
            }

            Divider()

            ForEach(HomeAnimationEffect.allCases) { effect in
                Button {
                    animation.effect = effect
                    animation.isEnabled = true
                } label: {
                    Label(effect.title, systemImage: effect.symbol)
                    if animation.isEnabled && animation.effect == effect {
                        Image(systemName: "checkmark")
                    }
                }
            }
        } label: {
            Label("zc.home.animationManagement".loc, systemImage: "sparkles")
        }
    }

    /// Settings' Add App item: its submenu asks how, from Files or from a
    /// link, as Settings' Add App row does.
    private var addAppMenu: some View {
        Menu {
            Button("lc.appList.installFromIpa".loc, systemImage: "doc.badge.plus") {
                model.addAppFromMenu(.ipaFile)
            }
            Button("lc.appList.installFromUrl".loc, systemImage: "link") {
                model.addAppFromMenu(.link)
            }
        } label: {
            Label("zc.home.addApp".loc, systemImage: "plus")
        }
        .disabled(coordinator.isInstalling)
    }
}
