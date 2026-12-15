//
//  HomeScreenModel+Opening.swift
//  LiveContainerSwiftUI
//

import Photos
import SwiftUI

/// Opening things from the Home Screen: apps, which zoom open from their icon
/// before zContainer turns into them, Settings, Sources and an app's
/// settings, which open over the Home Screen, and the actions in an app's
/// long-press menu.
extension HomeScreenModel {
    /// Opens what an icon stands for, unless edit mode is on or search covers
    /// the icons: Settings, Sources, or the app, after Face ID when the app
    /// is locked. A folder opens in edit mode too, as on iOS.
    func open(_ item: HomeItem) {
        guard !isSearching, drag == nil else {
            return
        }
        if case .folder(let id) = item {
            openFolder(id)
            return
        }
        guard !isEditing else {
            return
        }
        switch item {
        case .settings:
            present(.settings(nil))
            noteOpenedBehindScreen(item)
        case .sources:
            present(.sources)
            noteOpenedBehindScreen(item)
        case .app(let key):
            guard let app = apps[key] else {
                return
            }
            launch(app, from: item)
        case .folder:
            break
        }
    }

    /// Launches an app through the coordinator. Just before zContainer turns
    /// into the app, the app zooms open from `startFrame`, or else from its
    /// icon, or from the middle of the screen when its icon isn't showing.
    /// The page showing is saved then, as zContainer quits on the way into
    /// the app and comes back to it. The iPad dock's recent apps note it
    /// once the zoom covers them, as iPadOS's change behind the app, or once
    /// it has opened without the zoom, with JIT or in a window.
    func launch(_ app: LCAppModel, from item: HomeItem? = nil, startingAt startFrame: CGRect? = nil, multitask: Bool? = nil) {
        let zoomItem = item ?? .app(app.homeKey ?? "")
        let frame = startFrame ?? item.flatMap(iconFrame(of:)) ?? centeredIconFrame()
        let returnPage = page ?? 0
        let opened = app.homeKey.map(HomeItem.app)
        // An app that needs JIT goes to it without the zoom, so its page is
        // saved now. Any other app saves it as zContainer quits into it.
        if app.appInfo.isJITNeeded || app.appInfo.is32bit {
            HomeLayoutStorage.saveReturnPage(returnPage)
        }
        // A native multitask window stands in its own scene and
        // covers the screen with its launch cover once it
        // connects; the zoom card hands off then, not before.
        // Listen from now: the window can appear while the
        // launch is still finishing (2.0.0.48).
        let nativeWindow = Self.usesNativeMultitaskWindow(for: app, multitask: multitask)
        if nativeWindow {
            if let launchCoverObserver {
                NotificationCenter.default.removeObserver(launchCoverObserver)
            }
            launchCoverObserver = NotificationCenter.default.addObserver(
                forName: .zcLaunchCoverReady, object: nil, queue: .main
            ) { [weak self] note in
                // The observer's queue is the main one, so this
                // runs on the main actor.
                MainActor.assumeIsolated {
                    guard let self,
                          note.userInfo?["dataUUID"] as? String == app.uiSelectedContainer?.folderName,
                          self.launchZoom?.app === app else {
                        return
                    }
                    ZCLaunchLog.record("card handoff native bundle=\(app.appInfo.relativeBundlePath ?? "?")")
                    self.dismissLaunchZoom()
                }
            }
        }
        Task {
            let didOpen = await coordinator.open(app, multitask: multitask) {
                HomeLayoutStorage.saveReturnPage(returnPage)
                await self.playLaunchZoom(HomeLaunchZoom(item: zoomItem, app: app, iconFrame: frame))
                if let opened {
                    self.noteOpened(opened)
                }
            }
            if !didOpen {
                // The launch didn't happen; the Home Screen comes
                // back from under the card.
                dismissLaunchZoom()
            } else if Self.launchesInMultitaskWindow(app, multitask: multitask), !nativeWindow {
                // The virtual window stands with its launch cover
                // up, in the same colors the card settled into;
                // the card hands off to it.
                ZCLaunchLog.record("card handoff virtual bundle=\(app.appInfo.relativeBundlePath ?? "?")")
                dismissLaunchZoom()
            }
            // A native window's card waits for its cover above; a
            // single-task launch quits zContainer into the app,
            // so its card is never taken away here — the backstop
            // in playLaunchZoom covers a launch that somehow
            // leaves zContainer standing.
            if didOpen, let opened {
                noteOpened(opened)
            }
        }
    }

    /// Whether this launch opens in a multitasking window, as
    /// runApp resolves it: classic-mode apps never do.
    private static func launchesInMultitaskWindow(_ app: LCAppModel, multitask: Bool?) -> Bool {
        app.appInfo.defaultClassicMode == 0 && (multitask ?? app.shouldLaunchInMultitaskMode)
    }

    /// Whether that window is a native iOS window in its own
    /// scene, as LCUtils decides, rather than a virtual window
    /// over the Home Screen.
    private static func usesNativeMultitaskWindow(for app: LCAppModel, multitask: Bool?) -> Bool {
        guard launchesInMultitaskWindow(app, multitask: multitask) else {
            return false
        }
        if #available(iOS 16.1, *) {
            return UIApplication.shared.supportsMultipleScenes
                && LCUtils.appGroupUserDefault.integer(forKey: "LCMultitaskMode") == MultitaskMode.nativeWindow.rawValue
        }
        return false
    }

    /// Takes the launch zoom card away, fading it into whatever
    /// covers the screen now — a multitask window's launch
    /// cover, or the Home Screen after a launch that didn't
    /// happen — and lifts the dimming it put on the Home
    /// Screen.
    func dismissLaunchZoom() {
        if let launchCoverObserver {
            NotificationCenter.default.removeObserver(launchCoverObserver)
            self.launchCoverObserver = nil
        }
        guard launchZoom != nil else {
            return
        }
        ZCLaunchLog.record("card dismissed")
        withAnimation(.easeOut(duration: 0.25)) {
            launchZoom = nil
            presentedZoomProgress = 0
        }
    }

    /// Plays the launch zoom and returns when it has filled the screen. The
    /// zoom view calls `launchZoomDidFinish()` at the end of its animation.
    private func playLaunchZoom(_ zoom: HomeLaunchZoom) async {
        await withCheckedContinuation { continuation in
            launchZoomContinuation?.resume()
            launchZoomContinuation = continuation
            launchZoom = zoom
        }
        // zContainer quits as the app opens, or its window takes
        // over. If the card is still here after a few seconds,
        // the launch didn't happen — or a native window's cover
        // never reported — so the Home Screen comes back.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            if self?.launchZoom?.id == zoom.id {
                ZCLaunchLog.record("card backstop bundle=\(zoom.app.appInfo.relativeBundlePath ?? "?")")
                self?.dismissLaunchZoom()
            }
        }
    }

    /// Lets the launch go ahead once the zoom has filled the screen.
    func launchZoomDidFinish() {
        launchZoomContinuation?.resume()
        launchZoomContinuation = nil
    }

    /// An icon's frame on screen, when it shows on the page in view, in the
    /// dock, or on the open folder's page showing.
    func iconFrame(of item: HomeItem) -> CGRect? {
        guard let metrics else {
            return nil
        }
        switch layout.slot(of: item) {
        case .page(let page, let index)?:
            guard page == (self.page ?? 0) else {
                return nil
            }
            return metrics.iconFrame(around: layout.center(ofPage: page, index: index, on: metrics))
        case .dock(let index)?:
            // At the size the dock draws it, which an iPad dock holding more
            // than fit across it shrinks. Elsewhere it is the pages' icon size.
            let contents = dockContents(of: layout)
            let size = metrics.dockIconSize(contents)
            let center = metrics.dockIconCenter(at: index, in: contents)
            return CGRect(x: center.x - size / 2, y: center.y - size / 2, width: size, height: size)
        case .folder(let id, let index)?:
            guard id == openFolderID, isFolderShown, index / HomeFolder.iconsPerPage == (folderPage ?? 0) else {
                return nil
            }
            return metrics.iconFrame(around: folderIconCenter(at: index, metrics: metrics))
        case nil:
            return nil
        }
    }

    private func centeredIconFrame() -> CGRect {
        guard let metrics else {
            return .zero
        }
        return metrics.iconFrame(around: CGPoint(x: metrics.size.width / 2, y: metrics.size.height / 2))
    }

    // MARK: Screens over the Home Screen

    /// Opens a screen over the Home Screen. It zooms out of its icon
    /// and covers the screen, as an app opens, and so it does on iPad
    /// on iOS 17, so the status bar follows it from then on. The zoom
    /// is the Home Screen's own (HomeZoomPresentedView): the system's
    /// zoom shrinks the Home Screen into a frame of the window's
    /// background, white in Light Mode and black in Dark, which no
    /// wallpaper behind the window could cover.
    func present(_ screen: HomePresentedScreen) {
        if HomeScreenPresentation.coversHomeScreen {
            isCoveredByScreen = true
        }
        // Opened from the iPad dock's recent apps, the screen zooms
        // out of its place there, where the finger was, not out of
        // its icon on a page.
        if let item = screen.sourceItem, zoomsFromRecent == item, let recent = recentFrame(of: item) {
            presentedSourceFrame = recent
        } else {
            presentedSourceFrame = screen.sourceItem.flatMap(iconFrame(of:)) ?? centeredIconFrame()
        }
        presentedZoomProgress = 0
        isDismissingPresentedScreen = false
        if HomeScreenPresentation.coversHomeScreen {
            // The cover itself doesn't animate; the zoom inside it does.
            withTransaction(.noAnimation) {
                presentedScreen = screen
            }
        } else {
            presentedScreen = screen
        }
    }

    /// Closes the screen over the Home Screen: it zooms back into its
    /// icon first, and the screen's view lets the model finish the
    /// close once the zoom has played. Where the screen is a sheet
    /// (iPhone on iOS 17), it closes as sheets do.
    func dismissPresentedScreen() {
        guard presentedScreen != nil else {
            return
        }
        if HomeScreenPresentation.coversHomeScreen {
            isDismissingPresentedScreen = true
        } else {
            presentedScreen = nil
        }
    }

    /// Finishes closing the presented screen once its zoom out has
    /// played: the cover goes away without animating, as it came.
    func finishDismissingPresentedScreen() {
        isDismissingPresentedScreen = false
        presentedZoomProgress = 0
        withTransaction(.noAnimation) {
            presentedScreen = nil
        }
        // The built-in screen is gone: the floating Home button
        // stands on the Home Screen again.
        MultitaskDockManager.setBuiltInScreenPresentedIfCreated(false)
    }

    /// Hands the status bar back to the Home Screen once the screen over it
    /// has closed, and opens Files or the link question if the screen asked
    /// to add an app.
    func presentedScreenDidClose() {
        isCoveredByScreen = false
        zoomsFromRecent = nil
        MultitaskDockManager.setBuiltInScreenPresentedIfCreated(false)
        // Settings and app settings cover the Home Screen full screen, which
        // takes it off the window until now.
        if #available(iOS 16.0, *), MultitaskDockManager.hasWindows {
            MultitaskDockManager.shared.keepWindowsAboveHomeScreen()
        }
        guard let addition = pendingAddition else {
            return
        }
        pendingAddition = nil
        switch addition {
        case .ipaFile:
            chooseIPA()
        case .link:
            askForInstallURL()
        }
    }

    /// Opens an app's settings, zooming out of its icon, or out of its place
    /// among the iPad dock's recent apps when they were opened from there.
    func showSettings(for app: LCAppModel, fromRecent: Bool = false) {
        if fromRecent, let key = app.homeKey {
            zoomsFromRecent = .app(key)
        }
        present(.appSettings(app))
    }

    /// Opens Settings pushed to one of its pages, as the Settings icon's
    /// long-press menu does: Wallpaper, or Advanced's Tweaks with
    /// `opensTweaks`.
    func openSettings(at page: SettingsPage?, opensTweaks: Bool = false) {
        present(.settings(SettingsDeepLink(page: page, opensTweaks: opensTweaks)))
    }

    /// Closes an app's settings, as the app asks before it hides itself.
    func closeAppSettings() {
        if case .appSettings = presentedScreen {
            dismissPresentedScreen()
        }
    }

    // MARK: Long-press actions

    /// Opens Add to Home Screen's sheet for an app, as its long-press menu
    /// does, once the menu has closed, so the sheet can open over the Home
    /// Screen. `style` is its icon's.
    func addToHomeScreen(_ app: LCAppModel, style: GeneratedIconStyle) {
        Task { [weak self] in
            try? await Task.sleep(for: HomeDesign.menuCloseDuration)
            self?.shortcutRequest = AppShortcutRequest(app: app, style: style)
        }
    }

    /// Copies the link that opens an app in zContainer, as Copy
    /// Launch Link in its long-press menu does, for the Shortcuts
    /// Launch App action to take. The link opens the app in the
    /// container its menu has selected, as the App Clip's does.
    func copyLaunchLink(_ app: LCAppModel) {
        do {
            let link = try AppShortcuts.launchLink(for: app, options: AppShortcutOptions(app: app))
            UIPasteboard.general.string = link.absoluteString
        } catch {
            coordinator.errorMessage = error.localizedDescription
        }
    }

    /// Saves an app's icon to Photos, as Save App Icon in its
    /// long-press menu does, so a shortcut can wear it. `style` is
    /// its icon's, as the Home Screen shows it.
    func saveAppIcon(_ app: LCAppModel, style: GeneratedIconStyle) {
        guard let image = app.appInfo.generateLiveContainerWrappedIcon(with: style) else {
            coordinator.errorMessage = CocoaError(.fileWriteUnknown).localizedDescription
            return
        }
        Task {
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else {
                coordinator.errorMessage = CocoaError(.fileWriteNoPermission).localizedDescription
                return
            }
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetChangeRequest.creationRequestForAsset(from: image)
                }
            } catch {
                coordinator.errorMessage = error.localizedDescription
            }
        }
    }

    /// Opens an app with JIT, as Open with JIT in its long-press menu does:
    /// zContainer asks the JIT tool set in Settings, Zeus unless another was
    /// chosen, to give it JIT, then turns into the app.
    func openWithJIT(_ app: LCAppModel) {
        HomeLayoutStorage.saveReturnPage(page ?? 0)
        Task {
            if await coordinator.open(app, forceJIT: true), let key = app.homeKey {
                noteOpened(.app(key))
            }
        }
    }

    /// Launches an app the classic way, as Launch Single-Task in its
    /// long-press menu does: zContainer turns into it, whatever its
    /// multitasking setting says, zooming out of its icon as a tap
    /// does. An app that can only run with multitasking already
    /// running is asked about first, as a tap asks.
    func openSingleTask(_ app: LCAppModel) {
        if isSearching {
            closeSearch()
        }
        launch(app, from: app.homeKey.map(HomeItem.app), multitask: false)
    }

    /// Launches an app in a small multitasking window, as Launch in
    /// Small Window in its long-press menu does, whatever its
    /// multitasking and window-size settings say. The small size is
    /// asked for the next window only, through the one-shot override
    /// the window reads as it is made; one left behind by a launch
    /// that only brought a running window forward expires there.
    func openInSmallWindow(_ app: LCAppModel) {
        UserDefaults.standard.set(false, forKey: "LCNextLaunchMaximizedOverride")
        UserDefaults.standard.set(Date().timeIntervalSinceReferenceDate, forKey: "LCNextLaunchMaximizedOverrideStamp")
        Task {
            if await coordinator.open(app, multitask: true), let key = app.homeKey {
                noteOpened(.app(key))
            }
        }
    }

    /// Opens the app's data folder in Files, as Open Data Folder in
    /// its long-press menu does: the selected container's folder,
    /// through the shareddocuments scheme Files answers.
    func openDataFolder(_ app: LCAppModel) {
        guard let folderName = app.uiSelectedContainer?.folderName,
              let url = URL(string: "shareddocuments://\(LCPath.dataPath.path)/\(folderName)") else {
            return
        }
        UIApplication.shared.open(url)
    }

    /// Asks for the app's new name, as Rename in its long-press menu
    /// does, once the menu has closed, so the question can open over
    /// the Home Screen. The field starts with the name it shows now.
    func renameAppFromMenu(_ app: LCAppModel) {
        Task { [weak self] in
            try? await Task.sleep(for: HomeDesign.menuCloseDuration)
            guard let self else {
                return
            }
            renameAppText = app.displayName
            renamingApp = app
        }
    }

    /// Gives the app being renamed the name typed for it. An empty
    /// name takes its custom name away, so it goes by its bundle's
    /// name again.
    func confirmRenameApp() {
        guard let app = renamingApp else {
            return
        }
        renamingApp = nil
        HomeAppCustomizationStore.shared.setName(renameAppText, for: app)
    }

    /// Opens the photo picker to change the app's icon, as Change
    /// Icon in its long-press menu does, once the menu has closed,
    /// so the picker opens over the Home Screen.
    func changeIconFromMenu(_ app: LCAppModel) {
        Task { [weak self] in
            try? await Task.sleep(for: HomeDesign.menuCloseDuration)
            self?.iconChangeApp = app
        }
    }

    /// Takes away the name and icon the person gave the app, as
    /// Restore Default Name and Icon in its long-press menu does.
    func resetAppCustomization(_ app: LCAppModel) {
        HomeAppCustomizationStore.shared.reset(for: app)
    }

    /// Makes a new container for an app and opens the app in it. A locked app
    /// asks for Face ID before the container is made, so cancelling leaves the
    /// app as it was. Search closes first when the app was found there, so its
    /// zoom shows.
    func openInNewContainer(_ app: LCAppModel) {
        guard app.appInfo.isLocked && !sharedModel.isHiddenAppUnlocked else {
            makeContainerAndLaunch(app)
            return
        }
        Task {
            do {
                guard try await LCUtils.authenticateUser() else {
                    return
                }
            } catch {
                coordinator.errorMessage = error.localizedDescription
                return
            }
            makeContainerAndLaunch(app)
        }
    }

    /// Makes the new container and opens the app in it, once a locked app has
    /// passed Face ID.
    private func makeContainerAndLaunch(_ app: LCAppModel) {
        do {
            try app.makeNewContainer(sharedModel: sharedModel)
        } catch {
            coordinator.errorMessage = error.localizedDescription
            return
        }
        if isSearching {
            closeSearch()
        }
        launch(app, from: app.homeKey.map(HomeItem.app))
    }

    /// Locks an app behind Face ID, Touch ID or the passcode, after asking for
    /// it once, as iOS does. `hiding` also takes the app off the Home Screen;
    /// it then shows only in search's Hidden section.
    func requireAuthentication(for app: LCAppModel, hiding: Bool) {
        Task {
            do {
                guard try await LCUtils.authenticateUser() else {
                    return
                }
            } catch {
                coordinator.errorMessage = error.localizedDescription
                return
            }
            app.uiIsLocked = true
            await app.setLocked(newLockState: true)
            if hiding && !app.appInfo.isHidden {
                await app.toggleHidden()
            }
        }
    }

    /// Unlocks an app, after Face ID. A hidden app comes back to the Home Screen.
    func stopRequiringAuthentication(for app: LCAppModel) {
        Task {
            app.uiIsLocked = false
            await app.setLocked(newLockState: false)
        }
    }

    // MARK: Adding apps

    /// Adds an app from the screen open over the Home Screen, as Settings'
    /// Add App row does: the screen closes, then Files or the link question
    /// open over the Home Screen, where the new app shows as it installs.
    func addApp(_ addition: HomeAddition) {
        pendingAddition = addition
        dismissPresentedScreen()
    }

    /// Opens the photo picker to choose a wallpaper, from the Settings
    /// icon's long-press menu, once the menu has closed, so the picker
    /// opens over the Home Screen.
    func pickWallpaperFromMenu() {
        Task { [weak self] in
            try? await Task.sleep(for: HomeDesign.menuCloseDuration)
            self?.isPickingWallpaper = true
        }
    }

    /// Adds an app from the Settings icon's long-press menu, once the menu
    /// has closed, so Files or the link question open over the Home Screen.
    func addAppFromMenu(_ addition: HomeAddition) {
        Task { [weak self] in
            try? await Task.sleep(for: HomeDesign.menuCloseDuration)
            switch addition {
            case .ipaFile:
                self?.chooseIPA()
            case .link:
                self?.askForInstallURL()
            }
        }
    }

    /// Opens Files to pick an IPA, from the add button in edit mode.
    func chooseIPA() {
        isChoosingIPA = true
    }

    /// Notes that Files closed.
    func filePickerDidClose() {
        isChoosingIPA = false
    }

    /// Installs the IPA picked in Files.
    func installPickedFiles(_ urls: [URL]) {
        guard let url = urls.first else {
            return
        }
        Task {
            await coordinator.startInstallApp(url)
        }
    }

    /// Asks for a link to install an app from.
    func askForInstallURL() {
        installURL = ""
        isEnteringInstallURL = true
    }

    /// Installs from the link typed in.
    func installFromEnteredURL() {
        let address = installURL.trimmingCharacters(in: .whitespacesAndNewlines)
        installURL = ""
        guard !address.isEmpty else {
            return
        }
        Task {
            await coordinator.install(fromAddress: address)
        }
    }
}
