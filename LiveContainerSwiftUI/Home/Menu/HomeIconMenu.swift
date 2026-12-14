//
//  HomeIconMenu.swift
//  LiveContainerSwiftUI
//

import SwiftUI

/// The menu a long press on an icon opens, as on the iOS Home Screen. An app's
/// menu has its own actions first, then Face ID, Edit Home Screen and Remove
/// App; a folder's has Rename and Edit Home Screen; Settings' has Edit Home
/// Screen and shortcuts into Settings: Edit Wallpaper, Add App, and Tweak
/// Management. In edit mode the menu is empty, so a long press picks the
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
                Menu {
                    Button("lc.appList.installFromIpa".loc, systemImage: "doc.badge.plus") {
                        model.addAppFromMenu(.ipaFile)
                    }
                    Button("lc.appList.installFromUrl".loc, systemImage: "link.badge.plus") {
                        model.addAppFromMenu(.link)
                    }
                } label: {
                    Label("zc.home.addApp".loc, systemImage: "plus")
                }
                .disabled(coordinator.isInstalling)
                Button("zc.home.tweakManagement".loc, systemImage: "puzzlepiece.extension.fill") {
                    model.openSettings(at: .advanced, opensTweaks: true)
                }
            case .widget:
                Button("zc.home.editHomeScreen".loc, systemImage: .homeScreenSymbol, action: model.beginEditingAfterMenu)
                Button("zc.widget.remove".loc, systemImage: "minus.circle", role: .destructive) {
                    model.requestRemoval(of: item)
                }
            }
        }
    }
}
