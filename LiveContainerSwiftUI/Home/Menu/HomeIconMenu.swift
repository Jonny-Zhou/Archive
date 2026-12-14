//
//  HomeIconMenu.swift
//  LiveContainerSwiftUI
//

import SwiftUI

/// The menu a long press on an icon opens, as on the iOS Home Screen. An app's
/// menu has its own actions first, then Face ID, Edit Home Screen and Remove
/// App; a folder's has Rename, its size, and Edit Home Screen; Settings' has
/// Edit Home Screen and shortcuts: Edit Wallpaper, which opens the photo
/// picker at once, Tweak Management, Animation, whose submenu turns the
/// particle animation on or off and picks its effect, and Add App, whose
/// submenu asks how; Sources' has Edit Home Screen alone. In edit mode the
/// menu is empty, so a long press picks
/// the icon up instead, except a folder's: its long press opens this menu,
/// so its size can be picked there, and it is moved by dragging it out of
/// the menu. A drag out of the menu starts edit mode while the menu is
/// still closing, and changing a closing menu crashes UIKit, so the menus
/// keep their actions until that drag ends.
struct HomeIconMenu: View {
    /// The icon the menu belongs to.
    let item: HomeItem
    /// The app behind the icon, or nil for Settings and Sources.
    let app: LCAppModel?
    /// Whether the icon is a recent app in the iPad's dock.
    var isRecent = false

    @Environment(HomeScreenModel.self) private var model
    @Environment(AppLaunchCoordinator.self) private var coordinator
    @Environment(HomeAnimationStore.self) private var animation

    var body: some View {
        // The tint rides inside the menu's own content: a context menu
        // takes its items' symbol color from the content's environment,
        // and the tint on the icon outside it (HomeIconCell) never
        // reached the items, which kept zContainer's pink. Primary makes
        // the symbols monochrome, black on light glass and white on dark,
        // as iOS's menus draw them.
        Group {
            menuItems
        }
        .tint(.primary)
    }

    @ViewBuilder
    private var menuItems: some View {
        if model.isEditing && !model.isMenuDragging {
            // In edit mode only a folder on a page has a menu, for its size;
            // every other icon's long press picks it up.
            if case .folder(let id) = item, isOnPage {
                folderSizeMenu(id)
                Button("zc.home.renameFolder".loc, systemImage: "pencil") {
                    model.renameFolderFromMenu(id)
                }
            }
        } else {
            switch item {
            case .app:
                if let app {
                    HomeAppMenu(app: app, showsEditHomeScreen: true, isRecent: isRecent)
                }
            case .folder(let id):
                Button("zc.home.renameFolder".loc, systemImage: "pencil") {
                    model.renameFolderFromMenu(id)
                }
                if isOnPage {
                    folderSizeMenu(id)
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
            case .sources:
                Button("zc.home.editHomeScreen".loc, systemImage: .homeScreenSymbol, action: model.beginEditingAfterMenu)
            case .widget:
                if model.widget(for: item)?.kinds.contains(.weather) == true {
                    Button("zc.widget.editWidget".loc, systemImage: "pencil") {
                        model.weatherEditItem = item
                    }
                }
                Button("zc.home.editHomeScreen".loc, systemImage: .homeScreenSymbol, action: model.beginEditingAfterMenu)
                Button("zc.widget.remove".loc, systemImage: "minus.circle", role: .destructive) {
                    model.requestRemoval(of: item)
                }
            }
        }
    }

    /// Whether the icon sits on a page, where a folder can be big. One in
    /// the dock or among the dock's recent apps shows at one place, so it
    /// has no size to pick.
    private var isOnPage: Bool {
        !isRecent && model.layout.slot(of: item)?.page != nil
    }

    /// A folder's size item: its submenu picks how many of the page's
    /// places the folder takes, the size it has now checkmarked. The sizes
    /// are a picker, so the checkmark and the tap are the system's own, as
    /// the animation submenu's are.
    private func folderSizeMenu(_ id: String) -> some View {
        Menu {
            Picker("zc.home.folderSize".loc, selection: folderSizeSelection(id)) {
                ForEach(HomeLayout.offeredFolderSizes, id: \.self) { size in
                    Text(size.title).tag(size)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Label("zc.home.folderSize".loc, systemImage: "rectangle.grid.2x2")
        }
        .tint(.primary)
    }

    /// The size the picker shows checkmarked: the folder's, and picking
    /// another gives the folder that size.
    private func folderSizeSelection(_ id: String) -> Binding<HomeFolderSize> {
        Binding {
            model.folderSize(id)
        } set: { size in
            model.setFolderSize(id, size)
        }
    }

    /// Settings' Animation item: its submenu turns the animation on or off
    /// and picks its effect, the effect showing checkmarked while it plays.
    /// Picking an effect turns the animation on with it. It writes the same
    /// store Settings > Animation does, so the two stay in step. The
    /// effects are a picker, so the checkmark and the tap are the system's
    /// own: a button whose label carried the checkmark as a second view
    /// rendered in the menu but never took the tap.
    private var animationMenu: some View {
        Menu {
            Button(
                animation.isEnabled ? "zc.home.animationTurnOff".loc : "zc.home.animationTurnOn".loc,
                systemImage: animation.isEnabled ? "xmark.circle" : "checkmark.circle"
            ) {
                animation.isEnabled.toggle()
            }

            Divider()

            Picker("zc.home.animationManagement".loc, selection: effectSelection) {
                ForEach(HomeAnimationEffect.allCases) { effect in
                    Label(effect.title, systemImage: effect.symbol)
                        .tag(Optional(effect))
                }
            }
            .pickerStyle(.inline)
        } label: {
            Label("zc.home.animationManagement".loc, systemImage: "sparkles")
        }
        .tint(.primary)
    }

    /// The effect the picker shows checkmarked: the one playing, and none
    /// while the animation is off. Picking one turns the animation on
    /// with it.
    private var effectSelection: Binding<HomeAnimationEffect?> {
        Binding {
            animation.isEnabled ? animation.effect : nil
        } set: { effect in
            if let effect {
                animation.effect = effect
                animation.isEnabled = true
            }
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
        .tint(.primary)
        .disabled(coordinator.isInstalling)
    }
}
