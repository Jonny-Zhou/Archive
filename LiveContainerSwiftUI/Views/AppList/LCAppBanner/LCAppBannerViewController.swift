//
//  LCAppBannerViewController.swift
//  LiveContainerSwiftUI
//

import Foundation
import SwiftUI
import UIKit

struct LCAppBannerConfiguration {
    let model: LCAppModel
    let dynamicColors: Bool
    let darkModeIcon: Bool
    var layout: LCAppBannerLayout = .grid
    /// 软件更新提醒 badge on the icon's top-right
    /// corner (already gated by the settings toggle
    /// at the SwiftUI side).
    var hasUpdate: Bool = false
}


final class LCAppBannerViewController: UIViewController, UIContextMenuInteractionDelegate, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate, UIGestureRecognizerDelegate {
        
    private let delegate: LCAppBannerDelegate
    private let bannerView = LCAppBannerRootView()
    private var configuration: LCAppBannerConfiguration
    private var exportTemporaryDirectory: URL?
    
    init(delegate: LCAppBannerDelegate, config: LCAppBannerConfiguration) {
        self.delegate = delegate
        self.configuration = config
        super.init(nibName: nil, bundle: nil)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        view = bannerView
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        preferredContentSize = CGSize(width: 0, height: configuration.layout.height)
        bannerView.addInteraction(UIContextMenuInteraction(delegate: self))
        bannerView.onActivate = { [weak self] in
            self?.runButtonTapped()
        }

        // A tap anywhere on the cell launches the app
        // (every 显示模式 layout); the long-press
        // context menu carries settings and the rest.
        // A zero-duration long press stands in for a
        // tap recognizer so the press length is known:
        // only a short press launches, a long one is
        // the context menu's. A zero-duration press
        // recognizes on touch-down, which by default
        // wins gesture arbitration and fails the
        // scroll view's pan recognizer — scrolling
        // then cannot start from a cell at all (it
        // only worked from empty areas). The delegate
        // below lets this recognizer run simultaneously
        // with the pan, so the pan takes the scroll
        // while this one merely watches: travel past
        // the slop in window coordinates (the cell
        // rides with the finger while scrolling, so
        // cell coordinates would not move) cancels
        // the launch in bannerPressed, and a scroll
        // never launches.
        let tapGesture = UILongPressGestureRecognizer(target: self, action: #selector(bannerPressed(_:)))
        tapGesture.minimumPressDuration = 0
        tapGesture.allowableMovement = 10
        tapGesture.cancelsTouchesInView = false
        tapGesture.delegate = self
        bannerView.addGestureRecognizer(tapGesture)

        // Icons generate in the background now; when
        // this cell's icon lands, swap the interim
        // image for the real one.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(iconDidGenerate(_:)),
            name: .LCAppIconDidGenerate,
            object: nil
        )
    }

    @objc private func iconDidGenerate(_ notification: Notification) {
        guard let bundlePath = notification.userInfo?["bundlePath"] as? String,
              bundlePath == configuration.model.appInfo.bundlePath(),
              let dark = notification.userInfo?["dark"] as? Bool,
              dark == configuration.darkModeIcon else {
            return
        }
        // The fingerprint would call this cell
        // unchanged; the icon is the one thing that
        // moved, so force the re-render.
        lastRenderFingerprint = nil
        refreshView()
    }

    /// The cell's press recognizer runs alongside the
    /// scroll view's pan instead of beating it: the
    /// pan owns any drag (the list scrolls from any
    /// starting point, icons included), and the press
    /// only decides tap-vs-scroll by finger travel.
    /// Other recognizers (the context menu's above
    /// all) keep the default exclusive arbitration.
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        otherGestureRecognizer is UIPanGestureRecognizer
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection == nil || traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            refreshView()
        }
    }

    deinit {
        cleanupExportTemporaryDirectory()
    }

    /// What the cell last rendered, so SwiftUI's
    /// frequent update passes (any list-level change
    /// re-runs every visible cell's update) skip the
    /// re-render when nothing this cell shows moved.
    /// Re-rendering anyway — icon lookup, color work,
    /// label and constraint churn per cell — is main
    /// thread time taken from scrolling.
    private var lastRenderFingerprint: String?

    func update(
        model: LCAppModel,
        dynamicColors: Bool,
        darkModeIcon: Bool,
        layout: LCAppBannerLayout = .grid,
        hasUpdate: Bool = false
    ) {
        loadViewIfNeeded()
        configuration = LCAppBannerConfiguration(
            model: model,
            dynamicColors: dynamicColors,
            darkModeIcon: darkModeIcon,
            layout: layout,
            hasUpdate: hasUpdate
        )
        let fingerprint = [
            "\(ObjectIdentifier(model))",
            "\(dynamicColors)", "\(darkModeIcon)", "\(layout)", "\(layout.iconSize)",
            "\(traitCollection.userInterfaceStyle.rawValue)",
            model.displayName, model.version, model.uiRemark,
            model.uiSelectedContainer?.name ?? "",
            "\(model.uiIsShared)", "\(model.uiIsJITNeeded)", "\(model.uiIs32bit)",
            "\(model.uiIsLocked)", "\(model.uiIsHidden)",
            "\(model.isSigningInProgress)",
            model.isSigningInProgress ? "\(model.signProgress)" : "",
            "\(hasUpdate)"
        ].joined(separator: "|")
        guard fingerprint != lastRenderFingerprint else {
            return
        }
        lastRenderFingerprint = fingerprint
        refreshView()
    }

    private func refreshView() {
        bannerView.setLayout(configuration.layout)
        preferredContentSize = CGSize(width: 0, height: configuration.layout.height)
        bannerView.update(
            model: configuration.model,
            appInfo: configuration.model.appInfo,
            dynamicColors: configuration.dynamicColors,
            darkModeIcon: configuration.darkModeIcon,
            traitCollection: traitCollection,
            hasUpdate: configuration.hasUpdate
        )
    }

    /// When the current press began, for the tap
    /// length check in bannerPressed.
    private var pressBeganAt: TimeInterval = 0
    /// Where the current press began, in window
    /// coordinates, for the scroll check in
    /// bannerPressed. Window coordinates are
    /// required: while the list scrolls, the cell
    /// moves with the finger, so a location in
    /// cell coordinates stays put.
    private var pressBeganLocation: CGPoint = .zero
    /// Whether the current press has travelled
    /// past the tap slop: a scroll, not a tap.
    private var pressMovedBeyondSlop = false
    /// Finger travel, in points, that still
    /// counts as a tap. Matches the recognizer's
    /// allowableMovement above.
    private static let tapSlop: CGFloat = 10
    /// When the context menu last asked for its
    /// configuration: a press that raised the menu
    /// must not also launch on release.
    private var menuConfiguredAt: TimeInterval = 0

    @objc private func bannerPressed(_ gestureRecognizer: UILongPressGestureRecognizer) {
        switch gestureRecognizer.state {
        case .began:
            pressBeganAt = Date().timeIntervalSince1970
            pressBeganLocation = gestureRecognizer.location(in: nil)
            pressMovedBeyondSlop = false
        case .changed:
            if distance(from: pressBeganLocation, to: gestureRecognizer.location(in: nil)) > Self.tapSlop {
                pressMovedBeyondSlop = true
            }
        case .ended:
            let now = Date().timeIntervalSince1970
            // A scroll that started on the cell ends
            // here too; its travel gives it away.
            guard !pressMovedBeyondSlop,
                  distance(from: pressBeganLocation, to: gestureRecognizer.location(in: nil)) <= Self.tapSlop else {
                return
            }
            // A long press belongs to the context menu.
            guard now - pressBeganAt < 0.4, now - menuConfiguredAt > 0.5 else {
                return
            }
            runButtonTapped()
        case .cancelled, .failed:
            pressMovedBeyondSlop = false
        default:
            break
        }
    }

    private func distance(from start: CGPoint, to end: CGPoint) -> CGFloat {
        hypot(end.x - start.x, end.y - start.y)
    }

    @objc private func runButtonTapped() {
        if #available(iOS 16.0, *),
           let currentDataFolder = configuration.model.uiSelectedContainer?.folderName,
           MultitaskManager.isUsing(container: currentDataFolder) {
            var found = false
            if #available(iOS 16.1, *) {
                found = MultitaskWindowManager.openExistingAppWindow(dataUUID: currentDataFolder)
            }
            if !found {
                found = MultitaskDockManager.shared.bringMultitaskViewToFront(uuid: currentDataFolder)
            }
            if found {
                return
            }
        }

        Task { [weak self] in
            await self?.runApp()
        }
    }

    private func runApp(multitask: Bool? = nil) async {
        if configuration.model.appInfo.isLocked && !DataManager.shared.model.isHiddenAppUnlocked {
            do {
                if !(try await LCUtils.authenticateUser()) {
                    return
                }
            } catch {
                showError(error.localizedDescription)
                return
            }
        }

        do {
            try await configuration.model.runApp(multitask: multitask)
        } catch {
            showError(error.localizedDescription)
        }
    }

    private func makeContextMenu() -> UIMenu {
        let model = configuration.model
        let appInfo = model.appInfo
        var menuChildren: [UIMenuElement] = []

        // 1. Containers Picker (Equivalent to a Menu with single selection)
        if model.uiContainers.count > 1 {
            let containerActions = model.uiContainers.map { [weak self] container in
                UIAction(
                    title: container.name,
                    state: container == model.uiSelectedContainer ? .on : .off
                ) { _ in
                    model.uiSelectedContainer = container
                    self?.refreshView()
                }
            }
            menuChildren.append(UIMenu(title: "Containers", options: .displayInline, children: containerActions))
        }

        // 2. Main Section
        var sectionChildren: [UIMenuElement] = []

        // 更新软件： shown while the sources判定 has
        // an update for this guest; starts the same
        // download→install flow as the 更新 page and
        // lands on 软件源 → 下载.
        if let updateInfo = DataManager.shared.model.updatableInstalls[model.bundleIdentifier.lowercased()],
           !updateInfo.chain.isEmpty {
            sectionChildren.append(UIAction(
                title: "lc.appBanner.updateApp".loc,
                image: UIImage(systemName: "arrow.down.circle")
            ) { [weak self] _ in
                self?.updateApp(updateInfo)
            })
        }
        if !model.uiIsShared, model.uiSelectedContainer != nil {
            sectionChildren.append(UIAction(
                title: "lc.appBanner.openDataFolder".loc,
                image: UIImage(systemName: "folder")
            ) { [weak self] _ in
                self?.openDataFolder()
            })
        }

        // Multitask Toggle
        if #available(iOS 16.0, *) {
            let shouldLaunchInMultitaskMode = model.shouldLaunchInMultitaskMode
            sectionChildren.append(UIAction(
                title: shouldLaunchInMultitaskMode ? "lc.appBanner.run".loc : "lc.appBanner.multitask".loc,
                image: UIImage(systemName: shouldLaunchInMultitaskMode ? "play.fill" : "macwindow.badge.plus")
            ) { [weak self] _ in
                Task { [weak self] in
                    await self?.runApp(multitask: !shouldLaunchInMultitaskMode)
                }
            })
        }

        let addToHomeScreenMenu = UIMenu(
            title: "lc.appBanner.addToHomeScreen".loc,
            image: UIImage(systemName: "plus.app"),
            children: [
                UIAction(title: "lc.appBanner.copyLaunchUrl".loc, image: UIImage(systemName: "link")) { [weak self] _ in
                    self?.copyLaunchUrl()
                },
                UIAction(title: "lc.appBanner.saveAppIcon".loc, image: UIImage(systemName: "square.and.arrow.down")) { [weak self] _ in
                    Task { [weak self] in
                        await self?.saveIcon()
                    }
                },
                UIAction(title: "lc.appBanner.createAppClip".loc, image: UIImage(systemName: "appclip")) { [weak self] _ in
                    Task { [weak self] in
                        await self?.createAppClip()
                    }
                }
            ]
        )
        sectionChildren.append(addToHomeScreenMenu)

        sectionChildren.append(UIAction(
            title: "lc.tabView.settings".loc,
            image: UIImage(systemName: "gear")
        ) { [weak self] _ in
            self?.openSettings()
        })

        if !model.uiIsShared {
            sectionChildren.append(UIAction(
                title: "lc.appBanner.uninstall".loc,
                image: UIImage(systemName: "trash"),
                attributes: .destructive
            ) { [weak self] _ in
                Task { [weak self] in
                    await self?.uninstall()
                }
            })
        }

        menuChildren.append(UIMenu(
            title: appInfo.relativeBundlePath ?? "",
            options: .displayInline,
            children: sectionChildren
        ))
        return UIMenu(title: "", children: menuChildren)
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        menuConfiguredAt = Date().timeIntervalSince1970
        return UIContextMenuConfiguration(identifier: nil, previewProvider: { [weak self] in
            self?.makeBadgeSafePreview()
        }) { [weak self] _ in
            self?.makeContextMenu()
        }
    }

    /// The lift/dismiss previews use the banner's
    /// shaped visible path (icon, badge, label)
    /// with a clear background, so the wallpaper
    /// shows through around the lifted icon like
    /// the system home screen. An expanded
    /// rectangle path made the system fill the
    /// content-free area with black.
    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        previewForHighlightingMenuWithConfiguration configuration: UIContextMenuConfiguration
    ) -> UITargetedPreview? {
        badgeSafeTargetedPreview()
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        previewForDismissingMenuWithConfiguration configuration: UIContextMenuConfiguration
    ) -> UITargetedPreview? {
        badgeSafeTargetedPreview()
    }

    private func badgeSafeTargetedPreview() -> UITargetedPreview? {
        guard let container = bannerView.superview else { return nil }
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = .clear
        parameters.visiblePath = bannerView.previewVisiblePath
        let center = bannerView.convert(CGPoint(x: bannerView.bounds.midX, y: bannerView.bounds.midY), to: container)
        let target = UIPreviewTarget(container: container, center: center)
        return UITargetedPreview(view: bannerView, parameters: parameters, target: target)
    }

    /// Menu preview content: the cell rendered into
    /// a padded canvas, so the badge (which
    /// overhangs the icon) is fully inside the
    /// preview image instead of being cut at the
    /// cell's bounds.
    private func makeBadgeSafePreview() -> UIViewController {
        // Padding covers the badge's overhang past
        // the icon (the grid keeps the badge inside
        // the cell, but the card layout's badge can
        // sit closer to the edge); the canvas stays
        // transparent so no black rectangle frames
        // the lifted icon.
        let iconSize = bannerView.layout.iconSize
        let padding = ceil(max(
            LCAppIconSizeSetting.badgeOverhangRight(forIconSize: iconSize),
            LCAppIconSizeSetting.badgeOverhangTop(forIconSize: iconSize)
        )) + 4
        let size = CGSize(
            width: bannerView.bounds.width + padding * 2,
            height: bannerView.bounds.height + padding * 2
        )
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        format.scale = bannerView.traitCollection.displayScale > 0 ? bannerView.traitCollection.displayScale : UIScreen.main.scale
        let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            ctx.cgContext.translateBy(x: padding, y: padding)
            bannerView.layer.render(in: ctx.cgContext)
        }
        let imageView = UIImageView(image: image)
        imageView.frame = CGRect(origin: .zero, size: size)
        imageView.backgroundColor = .clear
        imageView.isOpaque = false
        let viewController = UIViewController()
        viewController.view = imageView
        viewController.preferredContentSize = size
        return viewController
    }

    private func updateApp(_ info: SharedModel.SourceUpdateInfo) {
        guard let first = info.chain.first else { return }
        var pending = PendingInstall(
            name: info.name,
            iconURL: info.iconURL,
            bundleId: info.bundleId,
            phase: .downloading,
            downloadURL: first.url
        )
        pending.downloadChain = info.chain
        pending.fromSource = true
        pending.silentInstall = UserDefaults.standard.bool(forKey: "lcSourcesSilentInstall")
        DataManager.shared.model.enqueueInstall(pending)
        DataManager.shared.model.showSourceDownloads()
    }

    private func openSettings() {
        delegate.openNavigationView(view: AnyView(LCAppSettingsView(model: configuration.model)))
    }

    private func openDataFolder() {
        guard let folderName = configuration.model.uiSelectedContainer?.folderName,
              let url = URL(string: "shareddocuments://\(LCPath.dataPath.path)/\(folderName)") else {
            return
        }
        UIApplication.shared.open(url)
    }

    private func uninstall() async {
        let appInfo = configuration.model.appInfo
        let displayName = appInfo.displayName() ?? configuration.model.displayName
        let shouldUninstall = await presentConfirmation(
            title: "lc.appBanner.confirmUninstallTitle".loc,
            message: "lc.appBanner.confirmUninstallMsg %@".localizeWithFormat(displayName),
            confirmTitle: "lc.appBanner.uninstall".loc,
            cancelTitle: "lc.common.cancel".loc
        )
        guard shouldUninstall == true else {
            return
        }

        var shouldRemoveAppFolders = false
        let containers = appInfo.containers
        if !containers.isEmpty {
            shouldRemoveAppFolders = await presentConfirmation(
                title: "lc.appBanner.deleteDataTitle".loc,
                message: "lc.appBanner.deleteDataMsg %@".localizeWithFormat(displayName),
                confirmTitle: "lc.common.delete".loc,
                cancelTitle: "lc.common.no".loc
            ) == true
        }

        do {
            guard let bundlePath = appInfo.bundlePath() else {
                throw CocoaError(.fileNoSuchFile)
            }

            let fileManager = FileManager.default
            try fileManager.removeItem(atPath: bundlePath)
            delegate.removeApp(app: configuration.model)

            if shouldRemoveAppFolders {
                for container in containers {
                    let dataUUID = container.folderName
                    try fileManager.removeItem(at: LCPath.dataPath.appendingPathComponent(dataUUID))
                    LCUtils.removeAppKeychain(dataUUID: dataUUID)
                    DataManager.shared.model.appDataFolderNames.removeAll { $0 == dataUUID }
                }
            }
        } catch {
            showError(error.localizedDescription)
        }
    }



    private func copyLaunchUrl() {
        guard let relativeBundlePath = configuration.model.appInfo.relativeBundlePath else {
            return
        }

        if let folderName = configuration.model.uiSelectedContainer?.folderName {
            UIPasteboard.general.string = "livecontainer://livecontainer-launch?bundle-name=\(relativeBundlePath)&container-folder-name=\(folderName)"
        } else {
            UIPasteboard.general.string = "livecontainer://livecontainer-launch?bundle-name=\(relativeBundlePath)"
        }
    }

    private func createAppClip() async {
        guard let style = await delegate.promptForGeneratedIconStyle() else {
            return
        }

        do {
            guard let profile = configuration.model.appInfo.generateWebClipConfig(
                withContainerId: configuration.model.uiSelectedContainer?.folderName,
                iconStyle: style
            ) else {
                throw CocoaError(.propertyListWriteInvalid)
            }
            let data = try PropertyListSerialization.data(fromPropertyList: profile, format: .xml, options: 0)
            delegate.installMdm(data: data)
        } catch {
            showError(error.localizedDescription)
        }
    }

    private func saveIcon() async {
        guard let style = await delegate.promptForGeneratedIconStyle() else {
            return
        }

        do {
            guard let image = configuration.model.appInfo.generateLiveContainerWrappedIcon(with: style),
                  let imageData = image.pngData() else {
                throw CocoaError(.fileWriteUnknown)
            }

            cleanupExportTemporaryDirectory()
            let temporaryDirectory = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)

            let rawDisplayName = configuration.model.appInfo.displayName() ?? configuration.model.displayName
            let displayName = rawDisplayName.replacingOccurrences(of: "/", with: "_")
            let fileURL = temporaryDirectory.appendingPathComponent("\(displayName) Icon.png")
            try imageData.write(to: fileURL, options: .atomic)
            exportTemporaryDirectory = temporaryDirectory

            guard viewIfLoaded?.window != nil, presentedViewController == nil else {
                cleanupExportTemporaryDirectory()
                return
            }

            let documentPicker = UIDocumentPickerViewController(forExporting: [fileURL], asCopy: true)
            documentPicker.delegate = self
            documentPicker.presentationController?.delegate = self
            present(documentPicker, animated: true)
        } catch {
            cleanupExportTemporaryDirectory()
            showError(error.localizedDescription)
        }
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        cleanupExportTemporaryDirectory()
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        cleanupExportTemporaryDirectory()
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        cleanupExportTemporaryDirectory()
    }

    private func cleanupExportTemporaryDirectory() {
        guard let exportTemporaryDirectory else {
            return
        }
        try? FileManager.default.removeItem(at: exportTemporaryDirectory)
        self.exportTemporaryDirectory = nil
    }
}
