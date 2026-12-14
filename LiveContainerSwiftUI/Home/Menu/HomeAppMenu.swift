//
//  HomeAppMenu.swift
//  LiveContainerSwiftUI
//

import SwiftUI

/// An app's long-press menu: the container to run it in when it has
/// several; then launching it single-task, in a small window, in the
/// split screen (on iPhone), with multitasking, and in a new
/// container; then its data folder, Add to Folder, and Add to Home
/// Screen, which puts it on the iPhone's own Home Screen; then
/// renaming it, changing its icon, and its settings; then locking it
/// behind Face ID, Edit Home Screen, and Remove App.
struct HomeAppMenu: View {
    @ObservedObject var app: LCAppModel
    /// Whether Edit Home Screen shows, which it doesn't for apps found in search.
    let showsEditHomeScreen: Bool
    /// Whether it's the menu of a recent app in the iPad's dock, whose
    /// settings zoom out of its place there.
    var isRecent = false

    @Environment(HomeScreenModel.self) private var model
    @Environment(\.prefersDarkAppIcons) private var darkModeIcon

    var body: some View {
        // Monochrome symbols, as iOS's menus draw them: the tint rides
        // inside the menu's content, since the window's pink tint is what
        // a context menu otherwise takes its symbol color from. The
        // destructive Remove App keeps its red by role.
        Group {
            menuItems
        }
        .tint(.primary)
    }

    @ViewBuilder
    private var menuItems: some View {
        if app.uiContainers.count > 1 {
            Picker(selection: $app.uiSelectedContainer) {
                ForEach(app.uiContainers, id: \.self) { container in
                    Text(verbatim: container.name)
                        .tag(Optional(container))
                }
            } label: {
                Label("lc.common.container".loc, systemImage: "shippingbox")
            }
            .pickerStyle(.menu)
        }

        Button("zc.home.runSingleTask".loc, systemImage: "play.fill", action: openSingleTask)
        Button("zc.home.runSmallWindow".loc, systemImage: "macwindow", action: openInSmallWindow)
            .disabled(!model.canRunWithMultitasking(app))
        if SharedModel.isPhone {
            // An iPhone has no windows: an app with multitasking fills the
            // screen, or a half of the split screen.
            Button("zc.home.openInSplitScreen".loc, systemImage: "rectangle.split.1x2", action: openInSplitScreen)
                .disabled(!model.canOpenInSplitScreen(app))
            Toggle("zc.home.openWithMultitasking".loc, systemImage: "square.on.square", isOn: $app.opensInWindow)
        } else {
            Toggle("zc.home.openInWindow".loc, systemImage: "macwindow", isOn: $app.opensInWindow)
        }
        Button("zc.home.openInNewContainer".loc, systemImage: "plus.square.on.square", action: openInNewContainer)

        if !app.uiIsShared, app.uiSelectedContainer != nil {
            Button("lc.appBanner.openDataFolder".loc, systemImage: "folder", action: openDataFolder)
        }
        if isOnHomeScreen {
            addToFolderMenu
        }
        addToHomeScreenMenu

        Button("zc.home.renameApp".loc, systemImage: "pencil", action: renameApp)
        Button("zc.home.changeIcon".loc, systemImage: "photo", action: changeIcon)
        if HomeAppCustomizationStore.shared.hasCustomization(for: app) {
            Button("zc.home.resetNameAndIcon".loc, systemImage: "arrow.uturn.backward", action: resetCustomization)
        }
        Button("zc.home.appSettings".loc, systemImage: "gearshape", action: showSettings)

        HomeLockMenu(app: app)
        if showsEditHomeScreen {
            Button("zc.home.editHomeScreen".loc, systemImage: .homeScreenSymbol, action: model.beginEditingAfterMenu)
        }
        if !app.uiIsShared {
            Button("zc.home.removeApp".loc, systemImage: "minus.circle", role: .destructive, action: requestRemoval)
        }
    }

    /// Whether the app stands on the Home Screen, where a folder can
    /// take it. A hidden app found in search doesn't, until it shows
    /// again.
    private var isOnHomeScreen: Bool {
        app.homeKey.map { model.layout.slot(of: .app($0)) != nil } ?? false
    }

    /// Add to Folder: its submenu picks the folder the app goes
    /// into, the one it is in now checkmarked, offers to take it out
    /// of that folder, and makes a new folder for it. The folders
    /// are a picker, so the checkmark and the tap are the system's
    /// own, as a folder's size submenu's are.
    private var addToFolderMenu: some View {
        Menu {
            Picker("zc.home.addToFolder".loc, selection: folderSelection) {
                ForEach(Array(model.foldersInHomeScreenOrder.enumerated()), id: \.element.id) { _, entry in
                    Label(entry.folder.name, systemImage: "folder")
                        .tag(Optional(entry.id))
                }
            }
            .pickerStyle(.inline)
            if model.folderID(containing: app) != nil {
                Button("zc.home.removeFromFolder".loc, systemImage: "folder.badge.minus", action: removeFromFolder)
            }
            Button("zc.home.newFolder".loc, systemImage: "folder.badge.plus", action: createFolder)
        } label: {
            Label("zc.home.addToFolder".loc, systemImage: "folder")
        }
        .tint(.primary)
    }

    /// Add to Home Screen: its submenu copies the launch link the
    /// Shortcuts Launch App action takes, saves the app's icon to
    /// Photos for a shortcut's own icon, and creates the App Clip,
    /// as LiveContainer's menu does.
    private var addToHomeScreenMenu: some View {
        Menu {
            Button("lc.appBanner.copyLaunchUrl".loc, systemImage: "link", action: copyLaunchLink)
            Button("lc.appBanner.saveAppIcon".loc, systemImage: "square.and.arrow.down", action: saveAppIcon)
            Button("lc.appBanner.createAppClip".loc, systemImage: "appclip", action: addToHomeScreen)
        } label: {
            Label("lc.appBanner.addToHomeScreen".loc, systemImage: "plus.app")
        }
        .tint(.primary)
    }

    /// The folder the picker shows checkmarked: the one the app is
    /// in, and picking another puts the app into it.
    private var folderSelection: Binding<String?> {
        Binding {
            model.folderID(containing: app)
        } set: { id in
            if let id {
                model.moveApp(app, toFolder: id)
            }
        }
    }

    private func openSingleTask() {
        model.openSingleTask(app)
    }

    private func openInSmallWindow() {
        model.openInSmallWindow(app)
    }

    private func openDataFolder() {
        model.openDataFolder(app)
    }

    private func removeFromFolder() {
        model.removeAppFromFolder(app)
    }

    private func createFolder() {
        model.createFolderFromMenu(for: app)
    }

    private func renameApp() {
        model.renameAppFromMenu(app)
    }

    private func changeIcon() {
        model.changeIconFromMenu(app)
    }

    private func resetCustomization() {
        model.resetAppCustomization(app)
    }

    private func copyLaunchLink() {
        model.copyLaunchLink(app)
    }

    private func saveAppIcon() {
        model.saveAppIcon(app, style: darkModeIcon ? .Dark : .Light)
    }

    private func addToHomeScreen() {
        model.addToHomeScreen(app, style: darkModeIcon ? .Dark : .Light)
    }

    private func openInSplitScreen() {
        model.openInSplitScreen(app)
    }

    private func openInNewContainer() {
        model.openInNewContainer(app)
    }

    private func showSettings() {
        model.showSettings(for: app, fromRecent: isRecent)
    }

    private func requestRemoval() {
        model.requestRemoval(of: app)
    }
}
