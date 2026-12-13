//
//  MultitaskDockView.swift
//  LiveContainer
//
//  Created by boa-z on 2025/6/28.
//

import Foundation
import SwiftUI
import UIKit
import Combine
import CoreMotion

// MARK: - App Info Provider
class AppInfoProvider {
    
    static let shared = AppInfoProvider()
    
    private var infoCacheByName = [String: LCAppInfo]()
    private let cacheQueue = DispatchQueue(label: "com.livecontainer.appinfoprovider.cachequeue", attributes: .concurrent)
    
    private init() {}
    
    public func findAppInfo(appName: String, dataUUID: String) -> LCAppInfo? {
        return findAppInfoFromSharedModel(appName: appName, dataUUID: dataUUID) ?? findAppInfo(byName: appName)
    }

    public func findAppInfo(byName appName: String) -> LCAppInfo? {
        if let cachedInfo = cacheQueue.sync(execute: { infoCacheByName[appName] }) {
            return cachedInfo
        }

        var searchPaths: [String] = []
        if let appGroupPath = LCSharedUtils.appGroupPath()?.path {
            searchPaths.append("\(appGroupPath)/LiveContainer/Applications")
        }
        if let docPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?.path {
            searchPaths.append("\(docPath)/Applications")
        }

        for appsPath in searchPaths {
            guard let appDirs = try? FileManager.default.contentsOfDirectory(atPath: appsPath) else { continue }
            
            for appDir in appDirs where appDir.hasSuffix(".app") {
                if let appInfo = LCAppInfo(bundlePath: "\(appsPath)/\(appDir)"), appInfo.displayName() == appName {
                    cacheQueue.async(flags: .barrier) { self.infoCacheByName[appName] = appInfo }
                    return appInfo
                }
            }
        }
        return nil
    }

    private func findAppInfoFromSharedModel(appName: String, dataUUID: String) -> LCAppInfo? {
        let allApps = DataManager.shared.model.apps + DataManager.shared.model.hiddenApps
        
        for appModel in allApps {
            if appModel.uiContainers.contains(where: { $0.folderName == dataUUID }) {
                return appModel.appInfo
            }
        }
        
        for appModel in allApps {
            if appModel.appInfo.displayName() == appName {
                return appModel.appInfo
            }
        }
        return nil
    }
}

// MARK: - App Model for Dock
@objc class DockAppModel: NSObject, ObservableObject, Identifiable {
    let id = UUID()
    @objc let appName: String
    @objc let appUUID: String
    let appInfo: LCAppInfo?
    let view: UIView?
    
    @objc init(appName: String, appUUID: String, appInfo: LCAppInfo? = nil, view: UIView?) {
        self.appName = appName
        self.appUUID = appUUID
        self.appInfo = appInfo
        self.view = view
        super.init()
    }
}

// MARK: - MultitaskDockView Manager
@available(iOS 16.0, *)
@objc public class MultitaskDockManager: NSObject, ObservableObject {
    @objc public static let shared = MultitaskDockManager()
    
    @Published var apps: [DockAppModel] = []
    @Published var isVisible: Bool = false
    @Published var isDockHidden: Bool = false
    /// The apps whose windows are out of sight, minimized or in Picture in
    /// Picture, by their container. The dock fades them and drops their dot.
    @Published var hiddenAppUUIDs: Set<String> = []
    @Published var settingsChanged: Bool = false
    /// Whether the dock is hidden by a shake, ear and all, until the next
    /// shake brings it back. Only while shake-to-hide is on in Settings.
    @Published private(set) var isShakeHidden: Bool = false

    /// The pending auto-tuck: five seconds after the dock is shown, brought
    /// out, or used, it tucks itself back into its side, as 1.8 does.
    private var autoTuck: DispatchWorkItem?
    /// Whether a finger is on the dock — dragging it, or holding an icon —
    /// which holds the auto-tuck off until the finger lifts.
    var isDockInUse: Bool = false

    /// Watches for shakes while shake-to-hide is on.
    private let motionManager = CMMotionManager()
    private var lastShakeTime: Date = .distantPast

    /// The app switcher over the screen, while it's up.
    private var switcherViewController: ZCSwitcherViewController?
    /// The switcher's own window, while it's up. The switcher is its
    /// root view controller: parenting it to the main window's root
    /// view controller while putting its view straight on the main
    /// window breaks UIKit's containment rules — the view hierarchy
    /// and the view controller hierarchy disagree — and throws.
    private var switcherWindow: UIWindow?
    /// The window that was key before the switcher took over, given
    /// key back when the switcher goes down.
    private var switcherPreviousKeyWindow: UIWindow?

    /// The view the virtual windows live in, on the main window. Reading it
    /// first puts it there when it isn't yet, since the main window may not
    /// have been known when the manager was made, and brings it back above
    /// the Home Screen.
    @objc public var windowHostingView: VirtualWindowsHostView {
        attachWindowHostingView()
        return hostView
    }

    /// Puts the apps' windows back above the Home Screen, after a screen that
    /// covered it, like Settings, has closed and given the Home Screen back
    /// to the window.
    @objc public func keepWindowsAboveHomeScreen() {
        attachWindowHostingView()
    }

    /// Whether the manager was made, which reading `shared` does.
    private static var isCreated = false

    /// Whether any app's window is on screen, those of apps that ended
    /// included, without making the manager when it hasn't been.
    @objc public static var hasWindows: Bool {
        isCreated && !shared.hostView.subviews.isEmpty
    }
    private let hostView = VirtualWindowsHostView()
    internal var hostingController: UIHostingController<AnyView>?

    public struct Constants {
        // MARK: - Layout & Sizing
        static let defaultDockWidth: CGFloat = 72.0
        static let minAdaptiveDockWidth: CGFloat = 50.0
        static let minAdaptiveIconSize: CGFloat = 10.0
        static let maxIconSize: CGFloat = 100.0
        static let initialDockShowHeight: CGFloat = 120.0
        /// How much of the dock's glass stays on screen while it's tucked into
        /// its side: a tab with a chevron that brings it back.
        static let tuckedTabWidth: CGFloat = 26.0
        /// How tall that tab is: a short handle, not the whole dock.
        static let tuckedTabHeight: CGFloat = 96.0
        /// Room under the last app for its open-window dot.
        static let indicatorSpace: CGFloat = 6.0
        /// How far a finger can move on an icon and still tap it. Further,
        /// it's dragging the dock.
        static let tapSlop: CGFloat = 10.0
        /// How an app's icon comes into the dock and goes out of it, and how
        /// long that takes, after which the dock's frame catches up.
        static let appsAnimation = Animation.spring(response: 0.35, dampingFraction: 0.85)
        static let appsAnimationDuration: TimeInterval = 0.35
        /// How far a drag, or a throw, toward the dock's edge has to go to
        /// tuck it.
        static let tuckDragDistance: CGFloat = 30.0
        static let tuckThrowDistance: CGFloat = 120.0
        /// How long the open dock stays out before it tucks itself back
        /// into its side: five seconds, as 1.8 has it.
        static let autoTuckDelay: TimeInterval = 5.0
        /// How hard a shake has to be, in g, to count, and how soon another
        /// may follow it.
        static let shakeAccelerationThreshold: Double = 2.3
        static let shakeDebounce: TimeInterval = 0.8

        // MARK: - Margins & Padding
        static let adaptiveWidthVerticalMargin: CGFloat = 20.0
        static let dockVerticalMargin: CGFloat = 30.0
        static let dockContentSpacing: CGFloat = 8.0
        /// The space inside the dock's glass around its buttons and icons, and
        /// how much it grows for each point the dock is wider than the default.
        static let panelBasePadding: CGFloat = 4.0
        static let panelPaddingPerExtraWidth: CGFloat = 0.2
        
        // MARK: - Ratios & Factors
        static let iconToWidthRatio: CGFloat = 0.75
        static let maxHeightRatioOfAvailableArea: CGFloat = 0.85
        
        // MARK: - Animation & Interaction
        static var hideGestureThreshold: CGFloat {
            get {
                let ans = LCUtils.appGroupUserDefault.double(forKey: "LCDockWidth")
                if ans != 0 {
                    return ans / 5
                } else {
                    return 16
                }
            }
        }
        static let edgeSwipeThreshold: CGFloat = 30.0
        
        static let standardAnimationDuration: TimeInterval = 0.3
        static let longAnimationDuration: TimeInterval = 0.4
        static let shortAnimationDuration1: TimeInterval = 0.15
        static let shortAnimationDuration2: TimeInterval = 0.1
        
        static let standardSpringDamping: CGFloat = 0.8
        static let showHideSpringDamping: CGFloat = 0.7
        static let standardSpringVelocity: CGFloat = 0.3
        static let showHideSpringVelocity: CGFloat = 0.5
        
        static let initialScale: CGFloat = 0.8
        static let bringToFrontScale: CGFloat = 1.02
    }
    
    // Original dock width from user settings (without auto-adjustment)
    private var originalDockWidth: CGFloat {
        let storedValue = LCUtils.appGroupUserDefault.double(forKey: "LCDockWidth")
        return storedValue > 0 ? CGFloat(storedValue) : Constants.defaultDockWidth
    }
    
    // Calculate adaptive dock width (auto-adjust when exceeding safe area)
    public var dockWidth: CGFloat {
        guard !apps.isEmpty else { return originalDockWidth }
        
        let totalVerticalMargin = Constants.adaptiveWidthVerticalMargin * 2
        let availableHeight = self.safeAreaHeight - totalVerticalMargin
        
        let maxSafeHeight = availableHeight * Constants.maxHeightRatioOfAvailableArea
        
        let userWidth = originalDockWidth
        let iconSize = calculateIconSize(for: userWidth)
        let requiredHeight = expandedDockHeight(for: userWidth, iconSize: iconSize)
        
        if requiredHeight > maxSafeHeight && !apps.isEmpty {
            let baseHeight = expandedDockBaseHeight(for: userWidth)
            let availableForIcons = maxSafeHeight - baseHeight
            let maxAllowedIconSize = availableForIcons / CGFloat(apps.count)
            
            let targetIconSize = max(Constants.minAdaptiveIconSize, maxAllowedIconSize)
            
            let targetWidth = targetIconSize / Constants.iconToWidthRatio
            
            return max(Constants.minAdaptiveDockWidth, targetWidth)
        }
        
        return userWidth
    }
    
    // Calculate icon size based on dock width
    private func calculateIconSize(for width: CGFloat) -> CGFloat {
        let iconSize = width * Constants.iconToWidthRatio
        return max(Constants.minAdaptiveIconSize, min(Constants.maxIconSize, iconSize))
    }

    /// Where on its side the dock sits. Like Picture in Picture, it keeps to
    /// the corners and the middle of the sides.
    enum DockAnchor {
        case top, middle, bottom
    }

    /// Where the dock sits on its side. It stays there as it grows or shrinks
    /// with the apps open, and as the screen turns, and the panel grows and
    /// shrinks from that edge.
    @Published private(set) var dockAnchor: DockAnchor = .middle

    /// How far the dock goes past its side when it's tucked away: all of it
    /// but a tab of its glass.
    var dockHiddenOffset: CGFloat {
        let width = dockWidth
        let panelWidth = calculateIconSize(for: width) + panelPadding(for: width) * 2
        let panelInset = max(0, (width - panelWidth) / 2)
        return max(0, width - panelInset - Constants.tuckedTabWidth)
    }

    /// The space inside the dock's glass around its buttons and icons, for a
    /// dock this wide.
    func panelPadding(for width: CGFloat) -> CGFloat {
        max(Constants.panelBasePadding, Constants.panelBasePadding + (width - Constants.defaultDockWidth) * Constants.panelPaddingPerExtraWidth)
    }

    /// How many things the open dock stacks, each an icon tall: its apps,
    /// the plus button under them that adds one, and the home button under
    /// that.
    private var dockItemCount: Int {
        self.apps.count + 2
    }

    /// How tall the dock is without its icons, as it's drawn: the spacing
    /// between them, and room for an app's dot, inside its padding.
    private func expandedDockBaseHeight(for width: CGFloat) -> CGFloat {
        let totalSpacingHeight = CGFloat(max(dockItemCount - 1, 0)) * Constants.dockContentSpacing
        return panelPadding(for: width) * 2 + totalSpacingHeight + Constants.indicatorSpace
    }

    private func expandedDockHeight(for width: CGFloat, iconSize: CGFloat) -> CGFloat {
        expandedDockBaseHeight(for: width) + CGFloat(dockItemCount) * iconSize
    }

    

    // Calculate adaptive icon size
    public var adaptiveIconSize: CGFloat {
        return calculateIconSize(for: dockWidth)
    }

    /// The main window, the one showing the Home Screen, which the virtual
    /// windows and the dock go on. On iPad other scenes can be connected too,
    /// so it isn't simply the first one. An iPhone has the one scene, whose
    /// first window it has always used.
    public var keyWindow: UIWindow? {
        if SharedModel.isPhone {
            return (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.windows.first
        }
        return MainWindow.window
    }

    public var safeAreaInsets: UIEdgeInsets {
        if #available(iOS 11.0, *) {
            return keyWindow?.safeAreaInsets ?? .zero
        }
        return .zero
    }

    private var safeAreaHeight: CGFloat {
        (keyWindow?.bounds.height ?? 0) - safeAreaInsets.top - safeAreaInsets.bottom
    }
    
    override init() {
        super.init()
        Self.isCreated = true
        attachWindowHostingView()
        setupDockView()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(userDefaultsDidChange),
            name: UserDefaults.didChangeNotification,
            object: LCUtils.appGroupUserDefault
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(deviceOrientationDidChange),
            name: UIDevice.orientationDidChangeNotification,
            object: nil
        )
        updateShakeMonitoring()
    }
    
    deinit {
        NotificationCenter.default.removeObserver(self)
        NotificationCenter.default.removeObserver(self, name: UIDevice.orientationDidChangeNotification, object: nil)
        autoTuck?.cancel()
        motionManager.stopAccelerometerUpdates()
    }

    /// Puts the virtual windows' host view on the main window, and waits
    /// while no main window is known.
    ///
    /// It goes just above the root view, sized to it, in the view the root
    /// view is in, and comes back there when something covered it. Not in
    /// the root view: that's SwiftUI's hosting view, whose gestures take every
    /// touch on its subviews, so a long press on a window would open the menu
    /// of the Home Screen icon or widget under it. The host view passes
    /// touches through wherever there's no window, so being on top costs the
    /// Home Screen nothing. Until the root view is on a window it goes in the
    /// root view itself.
    private func attachWindowHostingView() {
        guard let window = keyWindow, let rootView = window.rootViewController?.view else { return }
        guard let container = rootView.superview else {
            if hostView.superview == nil {
                hostView.frame = rootView.bounds
                rootView.addSubview(hostView)
            }
            return
        }
        let siblings = container.subviews
        if hostView.superview !== container {
            hostView.frame = rootView.frame
            container.insertSubview(hostView, aboveSubview: rootView)
        } else if let rootIndex = siblings.firstIndex(of: rootView), siblings.firstIndex(of: hostView) != rootIndex + 1 {
            container.insertSubview(hostView, aboveSubview: rootView)
        }
    }

    @objc private func deviceOrientationDidChange() {
        DispatchQueue.main.async {
            if self.isVisible {
                self.updateDockFrame()
            }
        }
    }
    
    @objc private func userDefaultsDidChange() {
        DispatchQueue.main.async {
            self.settingsChanged.toggle()
            self.updateShakeMonitoring()
            if self.isVisible {
                self.updateDockFrame()
            }
        }
    }

    // MARK: - Auto Tuck

    /// Starts the five seconds after which the open dock tucks itself back
    /// into its side, as 1.8 does: called whenever the dock comes out or is
    /// used, so the count restarts. While a finger is on the dock, or the
    /// dock is shake-hidden, the tuck waits.
    func scheduleAutoTuck() {
        autoTuck?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self,
                  self.isVisible, !self.isDockHidden, !self.apps.isEmpty,
                  !self.isDockInUse, !self.isShakeHidden else {
                return
            }
            self.hideDockToSide()
        }
        autoTuck = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + Constants.autoTuckDelay, execute: workItem)
    }

    /// Holds the auto-tuck off, while a finger is on the dock or the dock
    /// is going away.
    func cancelAutoTuck() {
        autoTuck?.cancel()
        autoTuck = nil
    }

    // MARK: - Shake to Hide

    /// Starts or stops watching for shakes, as the setting says. Off, the
    /// motion hardware is left alone and a shake-hidden dock comes back.
    private func updateShakeMonitoring() {
        let enabled = LCUtils.appGroupUserDefault.bool(forKey: "LCShakeToHideDock")
        if enabled {
            guard motionManager.isAccelerometerAvailable, !motionManager.isAccelerometerActive else {
                return
            }
            motionManager.accelerometerUpdateInterval = 0.1
            motionManager.startAccelerometerUpdates(to: .main) { [weak self] data, _ in
                guard let self, let acceleration = data?.acceleration else {
                    return
                }
                let magnitude = (acceleration.x * acceleration.x
                    + acceleration.y * acceleration.y
                    + acceleration.z * acceleration.z).squareRoot()
                let now = Date()
                guard magnitude > Constants.shakeAccelerationThreshold,
                      now.timeIntervalSince(self.lastShakeTime) > Constants.shakeDebounce else {
                    return
                }
                self.lastShakeTime = now
                self.toggleShakeHidden()
            }
        } else {
            motionManager.stopAccelerometerUpdates()
            if isShakeHidden {
                isShakeHidden = false
                scheduleAutoTuck()
            }
        }
    }

    /// A shake hides the dock whole, ear and all; the next shake brings it
    /// back as it was.
    private func toggleShakeHidden() {
        guard isVisible, !apps.isEmpty else {
            return
        }
        isShakeHidden.toggle()
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if isShakeHidden {
            cancelAutoTuck()
        } else {
            scheduleAutoTuck()
        }
    }

    // MARK: - Home Button Actions

    /// The home button's tap: every window goes into the dock and the Home
    /// Screen shows, the apps still running, as pressing Home does.
    func goHome() {
        minimizeAllWindows()
        scheduleAutoTuck()
    }

    /// The home button's long press: every running app closes.
    func closeAllApps() {
        let closing = apps
        guard !closing.isEmpty else {
            return
        }
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        for app in closing {
            (app.view?._viewDelegate() as? DecoratedAppSceneViewController)?.closeWindow()
        }
    }

    // MARK: - App Switcher

    /// The home button's double tap: the running apps as iOS's app
    /// switcher shows them, staircase cards over the blurred wallpaper.
    /// A card tap switches to that app; swiping a card up closes it.
    func presentAppSwitcher() {
        guard !apps.isEmpty, switcherViewController == nil, let keyWindow = keyWindow else {
            return
        }
        cancelAutoTuck()
        let switcher = ZCSwitcherViewController(
            apps: switcherOrderedApps,
            snapshotImages: captureWindowSnapshotImages(),
            wallpaper: switcherWallpaper(),
            frontmostUUID: frontmostAppUUID
        )
        switcher.onSelect = { [weak self] uuid in
            self?.dismissAppSwitcher(switchingTo: uuid)
        }
        switcher.onDismiss = { [weak self] in
            self?.dismissAppSwitcher()
        }
        switcherViewController = switcher
        // A fresh switcher has no parent and no window; tear down any
        // stale switcher window first so it can never be parented twice.
        if let staleWindow = switcherWindow {
            staleWindow.isHidden = true
            staleWindow.rootViewController = nil
            switcherWindow = nil
        }
        guard let windowScene = keyWindow.windowScene else {
            switcherViewController = nil
            return
        }
        let window = UIWindow(windowScene: windowScene)
        window.windowLevel = .normal + 1
        window.rootViewController = switcher
        switcherWindow = window
        switcherPreviousKeyWindow = keyWindow
        window.makeKeyAndVisible()
        switcher.beginEntryAnimation()
    }

    /// The running apps in the order the switcher shows them: the window
    /// in front first, then the ones behind it, as iOS orders its cards
    /// by recency. A window out of sight (minimized, in Picture in
    /// Picture) keeps its place behind the ones showing.
    var switcherOrderedApps: [DockAppModel] {
        let zOrder = hostView.subviews
        return apps.sorted { lhs, rhs in
            let lhsIndex = lhs.view.flatMap { zOrder.firstIndex(of: $0) } ?? -1
            let rhsIndex = rhs.view.flatMap { zOrder.firstIndex(of: $0) } ?? -1
            return lhsIndex > rhsIndex
        }
    }

    /// Pictures of windows taken as they leave the screen, kept for the
    /// switcher: a hidden window has no picture to take. They are real
    /// bitmaps, checked not to be blank before they're kept: the app
    /// renders in another process behind a hosted scene view, and a
    /// picture of it can come back black.
    private var windowSnapshotCache: [String: UIImage] = [:]

    /// Keeps a picture of a window on its way out of sight, for its
    /// switcher card.
    @objc(cacheWindowSnapshotForAppUUID:view:)
    func cacheWindowSnapshot(appUUID: String, view: UIView) {
        guard !view.isHidden, view.alpha >= 0.1,
              let image = captureSnapshotImage(of: view) else {
            return
        }
        windowSnapshotCache[appUUID] = image
    }

    /// A picture of each app's window for the switcher: fresh ones for the
    /// windows showing, the kept ones for the rest.
    private func captureWindowSnapshotImages() -> [String: UIImage] {
        var captured = windowSnapshotCache
        for app in apps {
            if let view = app.view, !view.isHidden, view.alpha >= 0.1,
               let image = captureSnapshotImage(of: view) {
                captured[app.appUUID] = image
                windowSnapshotCache[app.appUUID] = image
            }
        }
        return captured
    }

    /// The kept picture of an app's window.
    func cachedWindowSnapshot(appUUID: String) -> UIImage? {
        windowSnapshotCache[appUUID]
    }

    /// A bitmap of a window's app content, or nil when the capture comes
    /// back blank. The capture forces a screen update, and the result is
    /// checked before it's kept, so a black picture is never cached.
    private func captureSnapshotImage(of view: UIView) -> UIImage? {
        let contentView = (view._viewDelegate() as? DecoratedAppSceneViewController)?.appSceneVC.view ?? view
        guard contentView.bounds.width > 1, contentView.bounds.height > 1 else {
            return nil
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = min(UIScreen.main.scale, 2)
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: contentView.bounds.size, format: format)
        let drawn = renderer.image { _ in
            contentView.drawHierarchy(in: contentView.bounds, afterScreenUpdates: true)
        }
        if Self.imageHasContent(drawn) {
            return drawn
        }
        if let snapshot = contentView.snapshotView(afterScreenUpdates: true) {
            snapshot.frame = contentView.bounds
            let rendered = renderer.image { context in
                snapshot.layer.render(in: context.cgContext)
            }
            if Self.imageHasContent(rendered) {
                return rendered
            }
        }
        return nil
    }

    /// Whether a captured picture holds anything but black: the brightest
    /// of a grid of sampled pixels has to clear a low bar.
    private static func imageHasContent(_ image: UIImage) -> Bool {
        guard let cgImage = image.cgImage else {
            return false
        }
        let side = 16
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let context = CGContext(
            data: &pixels, width: side, height: side, bitsPerComponent: 8,
            bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return false
        }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
        var brightest: CGFloat = 0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let luminance = (CGFloat(pixels[index]) * 0.299 + CGFloat(pixels[index + 1]) * 0.587 + CGFloat(pixels[index + 2]) * 0.114) / 255
            brightest = max(brightest, luminance)
        }
        return brightest > 0.05
    }

    /// The Home Screen's wallpaper, blurred, for behind the switcher's
    /// cards, as iOS blurs its wallpaper there.
    private func switcherWallpaper() -> UIImage? {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        guard let wallpaper = WallpaperFile.load() ?? WallpaperFile.loadDefault(isPad: isPad) else {
            return nil
        }
        return WallpaperFile.blurred(wallpaper) ?? wallpaper
    }

    /// Takes the app switcher down, switching to `uuid`'s app when one is
    /// given. The switcher has already played its way out; this puts the
    /// borrowed window views back and takes it off the screen.
    func dismissAppSwitcher(switchingTo uuid: String? = nil) {
        guard let switcher = switcherViewController else {
            return
        }
        switcherViewController = nil
        switcher.prepareForDismissal()
        if let window = switcherWindow {
            window.isHidden = true
            window.rootViewController = nil
            switcherWindow = nil
        }
        switcherPreviousKeyWindow?.makeKey()
        switcherPreviousKeyWindow = nil
        if let uuid {
            _ = bringMultitaskViewToFront(uuid: uuid)
        }
        scheduleAutoTuck()
    }

    /// Whether the app switcher is up.
    var isAppSwitcherPresented: Bool {
        switcherViewController != nil
    }

    /// The app whose window is in front of the others, for the switcher to
    /// mark. Nil when every window is out of sight.
    var frontmostAppUUID: String? {
        guard let front = hostView.subviews.last(where: { !$0.isHidden && $0.alpha >= 0.1 }) else {
            return nil
        }
        return apps.first(where: { $0.view === front })?.appUUID
    }
    
    private func setupDockView() {
        DispatchQueue.main.async {
            let dockView = AnyView(MultitaskDockSwiftView()
                .environmentObject(self))
            
            self.hostingController = UIHostingController(rootView: dockView)
            self.hostingController?.view.autoresizingMask = [.flexibleTopMargin, .flexibleLeftMargin, .flexibleRightMargin, .flexibleBottomMargin]
            self.hostingController?.view.backgroundColor = .clear
        }
    }

    private func updateDockFrame(animated: Bool = true) {
        guard let hostingController = hostingController, let screenBounds = keyWindow?.bounds else { return }

        let currentDockWidth = self.dockWidth
        
        let dockHeight = calculateTargetDockHeight(forWidth: currentDockWidth)

        let currentFrame = hostingController.view.frame
        let isOnRightSide = (currentFrame.midX > screenBounds.width / 2) || (currentFrame.isEmpty)
        let targetX = calculateTargetX(isDockHidden: self.isDockHidden, 
                                    isOnRightSide: isOnRightSide, 
                                    dockWidth: currentDockWidth, 
                                    screenWidth: screenBounds.width)

        let targetY = targetY(for: dockAnchor, dockHeight: dockHeight, screenHeight: screenBounds.height)
        
        let newFrame = CGRect(x: targetX, y: targetY, width: currentDockWidth, height: dockHeight)
        
        applyNewFrame(newFrame, for: hostingController, animated: animated)
    }

    // MARK: - Frame Calculation Helpers

    private func calculateTargetDockHeight(forWidth width: CGFloat) -> CGFloat {
        if isDockHidden {
            return Constants.tuckedTabHeight
        }
        return expandedDockHeight(for: width, iconSize: calculateIconSize(for: width))
    }

    func calculateTargetX(isDockHidden: Bool, isOnRightSide: Bool, dockWidth: CGFloat, screenWidth: CGFloat) -> CGFloat {

        let safeInsets = self.safeAreaInsets
        var ans : CGFloat
        if isOnRightSide {
            ans = screenWidth - dockWidth
            if self.hostingController?.view.window?.windowScene?.interfaceOrientation == UIInterfaceOrientation.landscapeLeft {
                ans -= safeInsets.right
            }
            
            if isDockHidden {
                ans += self.dockHiddenOffset
            }
        } else {
            ans = 0
            if self.hostingController?.view.window?.windowScene?.interfaceOrientation == UIInterfaceOrientation.landscapeRight {
                ans += safeInsets.left
            }
            if isDockHidden {
                ans -= self.dockHiddenOffset
            }
        }
        
        return ans;

    }

    /// The dock's top for its place on its side: at the top, in the middle or
    /// at the bottom of the safe area, a margin in.
    private func targetY(for anchor: DockAnchor, dockHeight: CGFloat, screenHeight: CGFloat) -> CGFloat {
        let minY = self.safeAreaInsets.top + Constants.dockVerticalMargin
        let maxY = max(minY, screenHeight - self.safeAreaInsets.bottom - dockHeight - Constants.dockVerticalMargin)
        switch anchor {
        case .top:
            return minY
        case .middle:
            return (minY + maxY) / 2
        case .bottom:
            return maxY
        }
    }

    /// Where the dock goes when it's let go, as Picture in Picture goes: to
    /// the side, and the corner or middle of it, nearest where the throw was
    /// headed. Returns its new origin, and keeps to that place from then on.
    func snapOrigin(forProjected projected: CGRect) -> CGPoint {
        guard let screen = keyWindow?.bounds else { return projected.origin }
        let width = dockWidth
        let height = calculateTargetDockHeight(forWidth: width)
        let top = self.safeAreaInsets.top
        let third = (screen.height - self.safeAreaInsets.bottom - top) / 3
        if projected.midY < top + third {
            dockAnchor = .top
        } else if projected.midY > top + third * 2 {
            dockAnchor = .bottom
        } else {
            dockAnchor = .middle
        }
        let x = calculateTargetX(isDockHidden: false, isOnRightSide: projected.midX > screen.width / 2, dockWidth: width, screenWidth: screen.width)
        return CGPoint(x: x, y: targetY(for: dockAnchor, dockHeight: height, screenHeight: screen.height))
    }

    /// Whether a drag tucks the dock into its side, on the left as on the
    /// right: one that's mostly sideways, toward the edge the dock is on,
    /// a little way or flung.
    func dragTucksDock(from frame: CGRect, translation: CGSize, predicted: CGSize) -> Bool {
        guard let screen = keyWindow?.bounds else { return false }
        let isOnRightSide = frame.midX > screen.width / 2
        let isSideways = abs(translation.width) > abs(translation.height) * 1.2
            || abs(predicted.width) > abs(predicted.height) * 1.2
        let toward = isOnRightSide ? translation.width : -translation.width
        let predictedToward = isOnRightSide ? predicted.width : -predicted.width
        return isSideways && (toward > Constants.tuckDragDistance || predictedToward > Constants.tuckThrowDistance)
    }

    /// Whether a drag on the tucked dock pulls it back onto the screen.
    func pullBringsDockOut(from frame: CGRect, translation: CGSize) -> Bool {
        guard let screen = keyWindow?.bounds else { return false }
        let inward = frame.midX > screen.width / 2 ? -translation.width : translation.width
        return inward > Constants.hideGestureThreshold
    }

    private func applyNewFrame(_ newFrame: CGRect, for hostingController: UIHostingController<AnyView>, animated: Bool) {
        if animated {
            UIView.animate(
                withDuration: Constants.standardAnimationDuration,
                delay: 0,
                usingSpringWithDamping: Constants.standardSpringDamping,
                initialSpringVelocity: Constants.standardSpringVelocity,
                options: .curveEaseOut
            ) {
                hostingController.view.frame = newFrame
            }
        } else {
            hostingController.view.frame = newFrame
        }
    }
    
    @objc public func addRunningApp(_ appName: String, appUUID: String, view: UIView?) {
        let appInfo = AppInfoProvider.shared.findAppInfo(appName: appName, dataUUID: appUUID)
        addRunningAppWithInfo(appInfo, appUUID: appUUID, view: view)
    }
    
    @objc public func removeRunningApp(_ appUUID: String) {
        guard isDockEnabled() else { return }

        windowSnapshotCache[appUUID] = nil
        DispatchQueue.main.async {
            withAnimation(Constants.appsAnimation) {
                self.apps.removeAll { $0.appUUID == appUUID }
            }
            
            if self.apps.isEmpty {
                self.hideDock()
                self.dismissAppSwitcher()
            } else {
                self.switcherViewController?.syncApps(self.switcherOrderedApps)
            }
            if !self.apps.isEmpty && self.isVisible {
                // The panel shrinks toward the edge the dock keeps to as the
                // icon goes, inside the frame it has, which then catches up,
                // so nothing jumps.
                DispatchQueue.main.asyncAfter(deadline: .now() + Constants.appsAnimationDuration) {
                    self.updateDockFrame(animated: false)
                }
                self.scheduleAutoTuck()
            }
        }
    }
    
    @objc public func showDock() {
        guard isDockEnabled() else { return }
        guard !isVisible, let hostingController = hostingController else { return }
        
        guard let keyWindow = self.keyWindow else { return }
        
        DispatchQueue.main.async {
            self.isVisible = true
            
            let screenBounds = keyWindow.bounds
            let currentDockWidth = self.dockWidth
            let initialHeight = Constants.initialDockShowHeight
            
            // If not already in view hierarchy, add it
            if hostingController.view.superview == nil {
                keyWindow.addSubview(hostingController.view)
                hostingController.view.frame = CGRect(
                    x: screenBounds.width - currentDockWidth,
                    y: (screenBounds.height - initialHeight) / 2,
                    width: currentDockWidth,
                    height: initialHeight
                )
            }
            
            self.updateDockFrame(animated: false) 
            
            self.setupEdgeGestureRecognizers()
            
            hostingController.view.alpha = 0
            let initialScale = Constants.initialScale
            hostingController.view.transform = CGAffineTransform(scaleX: initialScale, y: initialScale)
            
            UIView.animate(
                withDuration: Constants.standardAnimationDuration,
                delay: 0,
                usingSpringWithDamping: Constants.showHideSpringDamping,
                initialSpringVelocity: Constants.showHideSpringVelocity,
                options: .curveEaseOut
            ) {
                hostingController.view.alpha = 1
                hostingController.view.transform = .identity
            }
            self.scheduleAutoTuck()
        }
    }
    
    @objc public func hideDock() {
        guard isVisible, let hostingController = hostingController else { return }
        
        DispatchQueue.main.async {
            self.cancelAutoTuck()
            self.isDockInUse = false
            // The dock going away ends a shake-hidden stretch too, so the
            // next app to open finds the dock showing.
            self.isShakeHidden = false
            UIView.animate(
                withDuration: Constants.standardAnimationDuration,
                delay: 0,
                usingSpringWithDamping: Constants.showHideSpringDamping,
                initialSpringVelocity: Constants.showHideSpringVelocity,
                options: .curveEaseOut
            ) {
                hostingController.view.alpha = 0
                let finalScale = Constants.initialScale
                hostingController.view.transform = CGAffineTransform(scaleX: finalScale, y: finalScale)
                // Move off-screen to hide, but keep in view hierarchy
                guard let screenBounds = self.keyWindow?.bounds else { return }
                let currentDockWidth = self.dockWidth
                let targetX = self.calculateTargetX(isDockHidden: true, isOnRightSide: hostingController.view.frame.midX > screenBounds.width / 2, dockWidth: currentDockWidth, screenWidth: screenBounds.width)
                let targetY = hostingController.view.frame.origin.y // Keep current Y
                hostingController.view.frame.origin = CGPoint(x: targetX, y: targetY)
            } completion: { _ in
                self.isVisible = false
                hostingController.view.transform = .identity
            }
        }
    }

    @objc public func updateFrameAfterAnimation(finalOffset: CGSize) {
        guard let hostingController = self.hostingController else { return }
        
        let newFrame = hostingController.view.frame.offsetBy(dx: finalOffset.width, dy: finalOffset.height)
        
        hostingController.view.frame = newFrame
    }

    
    
    // Find and bring corresponding multitask view to front
    func bringMultitaskViewToFront(uuid: String, from center: CGPoint? = nil) -> Bool {
        guard let windowScene = keyWindow?.windowScene else {
            return false
        }
        attachWindowHostingView()

        guard let targetView = apps.first(where: { $0.appUUID == uuid })?.view,
              let window = windowScene.windows.first else {
            return false
        }
        passURLSchemeToView(targetView)
        scheduleAutoTuck()
        // On iPhone it may be coming forward into a half of the split screen.
        if let decoratedVC = targetView._viewDelegate() as? DecoratedAppSceneViewController,
           LCWindowSnapManager.shared.claimPhoneSplitRequest(forWindow: decoratedVC) {
            return true
        }
        animateViewAppearance(targetView, from: center, in: window)
        return true
    }

    private func passURLSchemeToView(_ view: UIView) {
        if let launchUrl = UserDefaults.standard.string(forKey: "launchAppUrlScheme") {
            UserDefaults.standard.removeObject(forKey: "launchAppUrlScheme")
            if let decoratedVC = view._viewDelegate() as? DecoratedAppSceneViewController {
                decoratedVC.appSceneVC.openURLScheme(launchUrl)
            }
        }
    }

    private func animateViewAppearance(_ view: UIView, from center: CGPoint?, in window: UIWindow) {
        let isHidden = view.isHidden || view.alpha < 0.1
        let decoratedVC = view._viewDelegate() as? DecoratedAppSceneViewController
        let isMaximized = decoratedVC?.isMaximized ?? false
        
        // when a fullscreen multitask app is brought to front, optionally hide other windows
        if UserDefaults.lcShared().bool(forKey: "LCMaxOneAppOnStage") && isMaximized {
            MultitaskDockManager.shared.minimizeAllWindows(except: decoratedVC)
        }
        
        if isHidden {
            view.layer.removeAllAnimations()
            view.isHidden = true
            view.transform = .identity
            let origFrame = view.frame
            let pipManager = PiPManager.shared!
            if let decoratedVC = view._viewDelegate(), pipManager.isPiP(withDecoratedVC: decoratedVC) {
                pipManager.stopPiP()
            } else if let decoratedVC {
                // Back out of its icon in the dock, the way it went in. Its
                // frame stays as it is, so the app isn't resized on the way.
                self.bringViewToFront(view, in: window)
                decoratedVC.restoreFromDock()
                decoratedVC.revealWindowControls()
                return
            } else {
                view.transform = CGAffineTransform(scaleX: 0.1, y: 0.1)
                view.isHidden = false
                let smaller = min(view.frame.size.width, view.frame.size.height)
                view.frame.size = CGSize(width: smaller, height: smaller)
                if let center { view.center = center }
            }
            
            self.bringViewToFront(view, in: window)
            // A full-screen window has no title bar; coming forward from the
            // dock shows its window controls for a moment.
            decoratedVC?.revealWindowControls()
            UIView.animate(
                withDuration: Constants.standardAnimationDuration,
                delay: 0,
                usingSpringWithDamping: 1.0,
                initialSpringVelocity: 0,
                options: .curveEaseInOut,
                animations: {
                    view.alpha = 1.0
                    view.transform = .identity
                    view.frame = origFrame
                }
            )
        } else {
            bringViewToFront(view, in: window)
            decoratedVC?.revealWindowControls()
            
            UIView.animate(withDuration: Constants.shortAnimationDuration1, animations: {
                let scale = Constants.bringToFrontScale
                view.transform = CGAffineTransform(scaleX: scale, y: scale)
            }) { _ in
                UIView.animate(withDuration: Constants.shortAnimationDuration2) {
                    view.transform = .identity
                }
            }
        }
    }

    private func bringViewToFront(_ view: UIView, in window: UIWindow) {
        if let superview = view.superview {
            superview.bringSubviewToFront(view)
        }
        if let windowSuperview = window.superview {
            windowSuperview.bringSubviewToFront(window)
        }
    }

    @objc public func addRunningAppWithInfo(_ appInfo: LCAppInfo?, appUUID: String, view: UIView?) {
        guard isDockEnabled() else { return }
        
        if apps.contains(where: { $0.appUUID == appUUID }) {
            return
        }
        
        let appName = appInfo?.displayName() ?? "Unknown App"
        let appModel = DockAppModel(appName: appName, appUUID: appUUID, appInfo: appInfo, view: view)
        
        DispatchQueue.main.async {
            withAnimation(Constants.appsAnimation) {
                self.apps.append(appModel)
            }
            
            self.switcherViewController?.syncApps(self.switcherOrderedApps)
            if self.apps.count == 1 {
                self.showDock()
            } else if self.isVisible {
                // The frame grows at once, away from the edge the dock keeps
                // to, and the icon comes into the room it makes.
                self.updateDockFrame(animated: false)
                self.scheduleAutoTuck()
            }
        }
    }
    
    @objc public func minimizeAllWindows(except: DecoratedAppSceneViewController? = nil) {
        DispatchQueue.main.async {
            self.apps.forEach { app in
                if let vc = app.view?._viewDelegate() as? DecoratedAppSceneViewController,
                   vc != except {
                    app.view?.layer.removeAllAnimations()
                    vc.minimizeWindow()
                }
            }
        }
    }
    
    
    
    /// Where an app's icon sits in the dock, in `view`'s coordinates, for a
    /// window going into it or coming back out of it, as a Mac window goes
    /// into the Dock. While the dock is tucked away, the tab it's tucked
    /// into. Null when the dock isn't showing.
    @objc public func iconFrame(forAppUUID appUUID: String, in view: UIView) -> CGRect {
        guard isVisible,
              let hostingView = hostingController?.view,
              let container = hostingView.superview,
              let index = apps.firstIndex(where: { $0.appUUID == appUUID }) else {
            return .null
        }
        let frame = hostingView.frame
        let rect: CGRect
        if isDockHidden {
            let visible = frame.intersection(container.bounds)
            guard !visible.isNull, !visible.isEmpty else { return .null }
            rect = CGRect(x: visible.midX - 12, y: visible.midY - 12, width: 24, height: 24)
        } else {
            // The panel fills the frame's height, with its icons centered
            // across it, one under another.
            let iconSize = adaptiveIconSize
            let y = frame.minY + panelPadding(for: dockWidth) + CGFloat(index) * (iconSize + Constants.dockContentSpacing)
            rect = CGRect(x: frame.midX - iconSize / 2, y: y, width: iconSize, height: iconSize)
        }
        return container.convert(rect, to: view)
    }

    /// Reads again which apps' windows are out of sight, as one is minimized
    /// or comes back.
    @objc public func refreshWindowVisibility() {
        DispatchQueue.main.async {
            let hidden = Set(self.apps.compactMap { app -> String? in
                guard let view = app.view else { return nil }
                return view.isHidden || view.alpha < 0.1 ? app.appUUID : nil
            })
            if hidden != self.hiddenAppUUIDs {
                self.hiddenAppUUIDs = hidden
            }
        }
    }

    @objc public func showDockFromHidden() {
        DispatchQueue.main.async {
            self.isDockInUse = false
            self.isDockHidden = false
            self.updateDockFrame()
            self.setupEdgeGestureRecognizers()
            self.scheduleAutoTuck()
        }
    }
    
    @objc public func hideDockToSide() {
        DispatchQueue.main.async {
            self.cancelAutoTuck()
            self.isDockInUse = false
            self.isDockHidden = true
            self.updateDockFrame()
            self.setupEdgeGestureRecognizers()
        }
    }
    
    // Add edge gesture recognition areas when dock is hidden
    private func setupEdgeGestureRecognizers() {
        guard let keyWindow = self.keyWindow else { return }
        
        keyWindow.gestureRecognizers?.removeAll { gesture in
            return gesture is UITapGestureRecognizer || gesture is UIScreenEdgePanGestureRecognizer
        }
        
        if isDockHidden {
            let leftEdgeGesture = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handleEdgeSwipe(_:)))
            leftEdgeGesture.edges = .left
            keyWindow.addGestureRecognizer(leftEdgeGesture)
            
            let rightEdgeGesture = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handleEdgeSwipe(_:)))
            rightEdgeGesture.edges = .right
            keyWindow.addGestureRecognizer(rightEdgeGesture)
        }
    }
    
    @objc private func handleEdgeSwipe(_ gesture: UIScreenEdgePanGestureRecognizer) {
        // Shake-hidden, the dock stays gone until the next shake.
        guard isDockHidden, !isShakeHidden, gesture.state == .began || gesture.state == .changed else {
            return
        }
        
        let translation = gesture.translation(in: gesture.view)
        let swipeDistance = abs(translation.x)
        
        if swipeDistance > Constants.edgeSwipeThreshold {
            showDockFromHidden()
        }
    }
    
    // MARK: - Multitask Mode Check
    private func isDockEnabled() -> Bool {
        let multitaskMode = MultitaskMode(rawValue: LCUtils.appGroupUserDefault.integer(forKey: "LCMultitaskMode")) ?? .virtualWindow
        return multitaskMode == .virtualWindow
    }
}

// MARK: - SwiftUI Dock View
@available(iOS 16.0, *)
public struct MultitaskDockSwiftView: View {
    @EnvironmentObject var dockManager: MultitaskDockManager
    @State private var dragOffset = CGSize.zero
    @State private var isMoving: Bool = false
    /// How solid the dock's glass is, from Settings: 1 is the glass as it
    /// comes, 0 leaves the icons floating on nothing.
    @AppStorage("LCDockOpacity", store: LCUtils.appGroupUserDefault) private var dockOpacity: Double = 1.0

    /// The space inside the glass, the same the manager sizes the dock with.
    private var dynamicPadding: CGFloat {
        dockManager.panelPadding(for: dockManager.dockWidth)
    }

    /// The panel's corner radius: half a round icon plus the padding around
    /// it, so the panel is a pill whose ends run around the icons.
    private var panelCornerRadius: CGFloat {
        dockManager.adaptiveIconSize / 2 + dynamicPadding
    }

    /// The panel's width: one icon and the padding at its sides.
    private var panelWidth: CGFloat {
        dockManager.adaptiveIconSize + dynamicPadding * 2
    }

    /// Where the panel sits in the dock's frame: against the edge the dock
    /// keeps to, so it grows and shrinks from there as apps come and go.
    private var panelAlignment: Alignment {
        switch dockManager.dockAnchor {
        case .top:
            return .top
        case .middle:
            return .center
        case .bottom:
            return .bottom
        }
    }

    /// Whether the dock is on the screen's right edge, worked out as the
    /// manager does when it places the dock.
    private var isOnRightEdge: Bool {
        guard let frame = dockManager.hostingController?.view.frame, !frame.isEmpty,
              let screenWidth = dockManager.keyWindow?.bounds.width else {
            return true
        }
        return frame.midX > screenWidth / 2
    }

    /// The dock's glass, behind the panel and the tucked tab alike: Liquid
    /// Glass where the system has it, the frosted material it had before
    /// where it doesn't. The opacity setting fades this layer alone, so
    /// the icons and the chevron stay solid.
    @ViewBuilder
    private var dockGlass: some View {
        if #available(iOS 26.0, *), SharedModel.isLiquidGlassEnabled {
            Color.clear
                .glassEffect(.regular, in: .rect(cornerRadius: panelCornerRadius))
        } else {
            RoundedRectangle(cornerRadius: panelCornerRadius)
                .fill(.ultraThinMaterial)
                .strokeBorder(.white.opacity(0.18), lineWidth: 0.5)
                .shadow(color: .black.opacity(0.25), radius: 18, y: 8)
        }
    }

    /// How much of the panel stays on screen while the dock is tucked into
    /// the edge. The chevron is centered in it.
    private var tuckedVisibleWidth: CGFloat {
        guard let frame = dockManager.hostingController?.view.frame,
              let screen = dockManager.keyWindow?.bounds else {
            return 0
        }
        let visibleFrameWidth = isOnRightEdge ? screen.maxX - frame.minX : frame.maxX - screen.minX
        let panelInset = (frame.width - panelWidth) / 2
        return min(max(visibleFrameWidth - panelInset, 0), panelWidth)
    }

    /// The open dock: the apps, each with the dot the Mac's dock puts under
    /// an app whose window shows, a plus under them that adds an app, and a
    /// home button under that. A long press on an app's icon closes it.
    private var panel: some View {
        VStack(spacing: MultitaskDockManager.Constants.dockContentSpacing) {
            ForEach(dockManager.apps) { app in
                AppIconView(app: app)
                    .transition(.scale(scale: 0.5).combined(with: .opacity))
            }
            DockAddAppButton()
            DockHomeButton()
        }
        .padding(dynamicPadding)
        // Room under the last app for its dot.
        .padding(.bottom, MultitaskDockManager.Constants.indicatorSpace)
        // The whole panel takes drags.
        .contentShape(.rect(cornerRadius: panelCornerRadius))
        .transition(.opacity)
    }

    /// The dock tucked into its side, like a Picture in Picture window
    /// tucked away: a short tab of its glass with a chevron pointing back
    /// onto the screen. A tap or a pull brings the dock back.
    private var tuckedTab: some View {
        Image(systemName: isOnRightEdge ? "chevron.compact.left" : "chevron.compact.right")
            .font(.system(size: 16, weight: .bold))
            .foregroundStyle(.white.opacity(0.9))
            .frame(width: tuckedVisibleWidth)
            .frame(width: panelWidth, height: MultitaskDockManager.Constants.tuckedTabHeight, alignment: isOnRightEdge ? .leading : .trailing)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Show Dock")
            .accessibilityAddTraits(AccessibilityTraits.isButton)
            .accessibilityAction {
                dockManager.showDockFromHidden()
            }
            .transition(.opacity)
    }

    public var body: some View {
        GeometryReader { g in
            Group {
                if dockManager.isDockHidden {
                    tuckedTab
                } else {
                    panel
                }
            }
            .background {
                dockGlass
                    .opacity(dockOpacity)
            }
            // The dock stays dark over any wallpaper or app. It sits on a
            // physical edge of the screen, so it lays out left to right in
            // every language, which keeps the chevron on the visible side.
            .environment(\.colorScheme, .dark)
            .environment(\.layoutDirection, .leftToRight)
            .scaleEffect(dockManager.isVisible ? 1.0 : 0.8)
            // Shake-hidden, the dock is gone whole until the next shake.
            .opacity(dockManager.isShakeHidden ? 0 : 1)
            .allowsHitTesting(!dockManager.isShakeHidden)
            .offset(dragOffset)
            .frame(width: g.size.width, height: g.size.height, alignment: panelAlignment)
        }
        // Tucked away, a tap anywhere on what shows of the dock brings it back.
        .overlay {
            if dockManager.isDockHidden {
                Color.clear
                    .contentShape(.rect)
                    .onTapGesture {
                        dockManager.showDockFromHidden()
                    }
                    .accessibilityHidden(true)
            }
        }



        .ignoresSafeArea()
        .simultaneousGesture(
            DragGesture(minimumDistance: 8)
            .onChanged { value in
                self.isMoving = true
                // A finger on the dock holds the auto-tuck off.
                dockManager.isDockInUse = true
                dockManager.cancelAutoTuck()
                self.dragOffset = value.translation
            }
            .onEnded { value in
                self.isMoving = true
                dockManager.isDockInUse = false
                let frame = dockManager.hostingController?.view.frame ?? .zero
                let settle = Animation.spring(response: MultitaskDockManager.Constants.longAnimationDuration, dampingFraction: MultitaskDockManager.Constants.standardSpringDamping)
                let duration = MultitaskDockManager.Constants.longAnimationDuration

                // Tucked away, a pull back onto the screen brings it out.
                // Anything else leaves it where it is.
                if dockManager.isDockHidden {
                    if dockManager.pullBringsDockOut(from: frame, translation: value.translation) {
                        dockManager.showDockFromHidden()
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    }
                    withAnimation(settle) {
                        self.dragOffset = .zero
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
                        self.isMoving = false
                    }
                    return
                }

                // Pushed toward the edge it's on, it tucks into it, as Picture
                // in Picture does.
                if dockManager.dragTucksDock(from: frame, translation: value.translation, predicted: value.predictedEndTranslation) {
                    dockManager.hideDockToSide()
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    withAnimation(settle) {
                        self.dragOffset = .zero
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
                        self.isMoving = false
                    }
                    return
                }

                // Otherwise it goes to the corner, or the middle of a side,
                // nearest where the throw was headed.
                let projected = frame.offsetBy(dx: value.predictedEndTranslation.width, dy: value.predictedEndTranslation.height)
                let origin = dockManager.snapOrigin(forProjected: projected)
                let newOffset = CGSize(width: origin.x - frame.origin.x, height: origin.y - frame.origin.y)
                withAnimation(settle) {
                    self.dragOffset = newOffset
                }
                UISelectionFeedbackGenerator().selectionChanged()
                DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
                    dockManager.updateFrameAfterAnimation(finalOffset: newOffset)
                    self.dragOffset = .zero
                    self.isMoving = false
                }
                // Settled in its new place, the auto-tuck count starts again.
                dockManager.scheduleAutoTuck()
            }
        )
        .animation(.spring(response: MultitaskDockManager.Constants.standardAnimationDuration, dampingFraction: MultitaskDockManager.Constants.standardSpringDamping), value: dockManager.isDockHidden)
        .animation(.spring(response: MultitaskDockManager.Constants.longAnimationDuration, dampingFraction: MultitaskDockManager.Constants.standardSpringDamping), value: dockManager.dockWidth)
        .animation(.spring(response: MultitaskDockManager.Constants.longAnimationDuration, dampingFraction: MultitaskDockManager.Constants.standardSpringDamping), value: dockManager.settingsChanged)
        .animation(.easeInOut(duration: MultitaskDockManager.Constants.standardAnimationDuration), value: dockManager.isShakeHidden)
    }

    public init() {}
}

extension Notification.Name {
    /// Posted as the multitask dock's plus button is tapped, for the Home
    /// Screen to offer the apps to open with multitasking.
    static let multitaskDockAddApp = Notification.Name("LCMultitaskDockAddApp")
    /// Posted as the plus button is long pressed, for the Home Screen to
    /// make room beside the app that shows and offer the apps for the
    /// split screen's other half.
    static let multitaskDockSplitApp = Notification.Name("LCMultitaskDockSplitApp")
}

// MARK: - Add App Button
/// The plus under the dock's apps. A tap has the Home Screen offer the
/// apps to open with multitasking on their own; a long press offers them
/// for the split screen's other half instead. A circle the size of the
/// apps' icons, as their placeholder is. A finger that moves is dragging
/// the dock, so the press lets go instead.
@available(iOS 16.0, *)
struct DockAddAppButton: View {
    @EnvironmentObject var dockManager: MultitaskDockManager
    @State private var isPressed = false
    @State private var isPressing = false
    @State private var didLongPress = false
    @State private var longPressWorkItem: DispatchWorkItem?

    /// How long a press takes to count as a long one.
    private let longPressDuration: TimeInterval = 0.5

    var body: some View {
        let iconSize = dockManager.adaptiveIconSize
        Image(systemName: "plus")
            .font(.system(size: iconSize * 0.4, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: iconSize, height: iconSize)
            .background(.white.opacity(isPressed ? 0.24 : 0.14), in: .circle)
            .scaleEffect(isPressed ? 0.92 : 1.0)
            .animation(.easeInOut(duration: 0.1), value: isPressed)
            .contentShape(.circle)
            .simultaneousGesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .onChanged { value in
                        if !isPressing {
                            beginPress()
                        }
                        if hypot(value.translation.width, value.translation.height) > MultitaskDockManager.Constants.tapSlop {
                            cancelPress()
                        }
                    }
                    .onEnded { value in
                        endPress(moved: hypot(value.translation.width, value.translation.height) > MultitaskDockManager.Constants.tapSlop)
                    }
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("zc.multitask.addApp".loc)
            .accessibilityAddTraits(AccessibilityTraits.isButton)
            .accessibilityAction {
                offerApps()
            }
            .accessibilityAction(named: Text(verbatim: "zc.multitask.addAppSplit".loc)) {
                offerSplitApps()
            }
            .onDisappear {
                longPressWorkItem?.cancel()
                longPressWorkItem = nil
                isPressing = false
                isPressed = false
                dockManager.isDockInUse = false
            }
    }

    private func beginPress() {
        isPressing = true
        isPressed = true
        didLongPress = false
        dockManager.isDockInUse = true
        dockManager.cancelAutoTuck()
        let workItem = DispatchWorkItem { [self] in
            didLongPress = true
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            offerSplitApps()
        }
        longPressWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + longPressDuration, execute: workItem)
    }

    /// The finger moved: it's dragging the dock, not pressing the plus.
    private func cancelPress() {
        longPressWorkItem?.cancel()
        longPressWorkItem = nil
        isPressing = false
        isPressed = false
        dockManager.isDockInUse = false
    }

    private func endPress(moved: Bool) {
        longPressWorkItem?.cancel()
        longPressWorkItem = nil
        isPressing = false
        isPressed = false
        dockManager.isDockInUse = false
        guard !moved, !didLongPress else {
            didLongPress = false
            return
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        offerApps()
    }

    private func offerApps() {
        dockManager.scheduleAutoTuck()
        NotificationCenter.default.post(name: .multitaskDockAddApp, object: nil)
    }

    private func offerSplitApps() {
        dockManager.scheduleAutoTuck()
        NotificationCenter.default.post(name: .multitaskDockSplitApp, object: nil)
    }
}

// MARK: - Home Button
/// The home button under the plus, as a phone's home button behaves: a tap
/// goes back to the Home Screen with the apps still running, a double tap
/// brings up the app switcher, and a long press closes every app. A finger
/// that moves is dragging the dock, so the press lets go instead.
@available(iOS 16.0, *)
struct DockHomeButton: View {
    @EnvironmentObject var dockManager: MultitaskDockManager
    @State private var isPressed = false
    @State private var isPressing = false
    @State private var didLongPress = false
    @State private var longPressWorkItem: DispatchWorkItem?
    @State private var pendingTapWorkItem: DispatchWorkItem?

    /// How long the button waits for a second tap before the first counts
    /// as a tap home, and how long a press takes to count as a long one.
    private let doubleTapWindow: TimeInterval = 0.35
    private let longPressDuration: TimeInterval = 0.5

    var body: some View {
        let iconSize = dockManager.adaptiveIconSize
        Image(systemName: "house")
            .font(.system(size: iconSize * 0.42, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: iconSize, height: iconSize)
            .background(.white.opacity(isPressed ? 0.24 : 0.14), in: .circle)
            .scaleEffect(isPressed ? 0.92 : 1.0)
            .animation(.easeInOut(duration: 0.1), value: isPressed)
            .contentShape(.circle)
            .simultaneousGesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .onChanged { value in
                        if !isPressing {
                            beginPress()
                        }
                        if hypot(value.translation.width, value.translation.height) > MultitaskDockManager.Constants.tapSlop {
                            cancelPress()
                        }
                    }
                    .onEnded { value in
                        endPress(moved: hypot(value.translation.width, value.translation.height) > MultitaskDockManager.Constants.tapSlop)
                    }
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("zc.multitask.home".loc)
            .accessibilityAddTraits(AccessibilityTraits.isButton)
            .accessibilityAction {
                dockManager.goHome()
            }
            .accessibilityAction(named: Text(verbatim: "zc.multitask.appSwitcher".loc)) {
                dockManager.presentAppSwitcher()
            }
            .accessibilityAction(named: Text(verbatim: "zc.multitask.closeAllApps".loc)) {
                dockManager.closeAllApps()
            }
            .onDisappear {
                longPressWorkItem?.cancel()
                pendingTapWorkItem?.cancel()
                longPressWorkItem = nil
                pendingTapWorkItem = nil
                isPressing = false
                isPressed = false
                dockManager.isDockInUse = false
            }
    }

    private func beginPress() {
        isPressing = true
        isPressed = true
        didLongPress = false
        dockManager.isDockInUse = true
        dockManager.cancelAutoTuck()
        let workItem = DispatchWorkItem { [self] in
            didLongPress = true
            dockManager.closeAllApps()
        }
        longPressWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + longPressDuration, execute: workItem)
    }

    /// The finger moved: it's dragging the dock, not pressing home.
    private func cancelPress() {
        longPressWorkItem?.cancel()
        longPressWorkItem = nil
        isPressing = false
        isPressed = false
        dockManager.isDockInUse = false
    }

    private func endPress(moved: Bool) {
        longPressWorkItem?.cancel()
        longPressWorkItem = nil
        isPressing = false
        isPressed = false
        dockManager.isDockInUse = false
        guard !moved, !didLongPress else {
            didLongPress = false
            return
        }
        // A tap: if another tap is already waiting out its double-tap
        // window, this is the second one and the switcher comes up;
        // otherwise this tap waits, and goes home when the window passes.
        if let pendingTapWorkItem {
            pendingTapWorkItem.cancel()
            self.pendingTapWorkItem = nil
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            dockManager.presentAppSwitcher()
            return
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let workItem = DispatchWorkItem { [self] in
            pendingTapWorkItem = nil
            dockManager.goHome()
        }
        pendingTapWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + doubleTapWindow, execute: workItem)
    }
}

// MARK: - App Switcher

/// Tunable parameters for the app switcher: geometry, springs and
/// gesture thresholds in one place, so the feel can be adjusted on
/// device by changing numbers here and nowhere else. The values follow
/// the measured iOS staircase: cards 0.72 of the screen wide, corners
/// 28 continuous, the cards behind the front compressing toward the
/// edge, titles that follow each card's visible edge.
struct ZCSwitcherParameters {
    // Geometry
    var cardWidthRatio: CGFloat = 0.72            // of screen width, portrait
    var cardWidthLandscapeFactor: CGFloat = 0.78  // of card height, landscape
    var cardHeightRatio: CGFloat = 0.7            // of screen height
    var areaHeightInset: CGFloat = 50             // card height stays this far inside the card area
    var strideRatio: CGFloat = 0.77               // of card width
    var centerXOffsetRatio: CGFloat = 0.125       // of card width, when more than one card
    var centerYRatio: CGFloat = 0.52              // of card area height
    var centerYCapFactor: CGFloat = 1.018
    var bottomMargin: CGFloat = 12
    var titleBarHeight: CGFloat = 34
    var previewCornerRadius: CGFloat = 28
    var shadowOpacity: Float = 0.3
    var shadowRadius: CGFloat = 16
    var shadowOffsetY: CGFloat = 8
    var staircaseCompression: CGFloat = 2.25      // hyperbolic compression behind the front
    var scaleSlope: CGFloat = 0.018
    var scaleRelMin: CGFloat = -3
    var scaleRelMax: CGFloat = 1
    // Title
    var titleIconSize: CGFloat = 25
    var titleIconCornerRadius: CGFloat = 6
    var titleIconNameGap: CGFloat = 7             // name starts 32 from the icon's left edge
    var titleNameFontSize: CGFloat = 14
    var titleSideInset: CGFloat = 12
    var titleNextCardGap: CGFloat = 5
    // Placeholder, when a card has no live view and no usable picture
    var placeholderIconRatio: CGFloat = 0.3
    var placeholderIconMin: CGFloat = 44
    var placeholderIconMax: CGFloat = 92
    var iconCornerRadiusRatio: CGFloat = 0.224
    // Springs (duration, damping)
    var entryDuration: TimeInterval = 0.38
    var entryDamping: CGFloat = 0.91
    var entryStaggerPerPage: TimeInterval = 0.045
    var entryStaggerCap: TimeInterval = 0.2
    var expandDuration: TimeInterval = 0.34
    var expandDamping: CGFloat = 0.92
    var dismissDuration: TimeInterval = 0.28
    var dismissDamping: CGFloat = 1.0
    var dismissScale: CGFloat = 0.86
    var closeDuration: TimeInterval = 0.30
    var closeDamping: CGFloat = 1.0
    var closeExitMargin: CGFloat = 60
    var reflowDuration: TimeInterval = 0.28
    var reflowDamping: CGFloat = 0.88
    var reboundDuration: TimeInterval = 0.32
    var reboundDamping: CGFloat = 0.84
    // Gestures
    var snapVelocityThreshold: CGFloat = 0.25
    var panDirectionRatio: CGFloat = 1.2
    var closeMinTranslation: CGFloat = -8
    var closeAxisRatio: CGFloat = 1.12
    var closeProjectionFactor: CGFloat = 0.12
    var closeVelocityMin: CGFloat = -850
    var closeVelocityMax: CGFloat = 1350
    var closeThresholdRatio: CGFloat = 0.23       // of preview height
    var rubberBandFactor: CGFloat = 0.25
    static let standard = ZCSwitcherParameters()
}

/// The switcher's layout engine: pure functions from screen size, card
/// aspects and fractional page to card frames. No view state lives here,
/// so the geometry can be reasoned about (and adjusted) on its own.
enum ZCSwitcherLayout {
    struct Metrics {
        var cardWidth: CGFloat
        var cardHeight: CGFloat
        var stride: CGFloat
        var centerX: CGFloat
        var centerY: CGFloat
    }

    struct CardLayout {
        var previewRect: CGRect   // screen coordinates
        var cardRect: CGRect      // preview plus its title bar, screen coordinates
        var scale: CGFloat
        var titleIconX: CGFloat   // within the card
        var titleIconAlpha: CGFloat
        var titleNameAlpha: CGFloat
        var titleNameWidth: CGFloat
    }

    static func metrics(screenSize: CGSize, safeArea: UIEdgeInsets, count: Int, parameters p: ZCSwitcherParameters) -> Metrics {
        let topInset = safeArea.top
        let dockTop = screenSize.height - safeArea.bottom - p.bottomMargin
        let areaH = max(dockTop - topInset, 1)
        let cardH = min(p.cardHeightRatio * screenSize.height, max(areaH - p.areaHeightInset, 1))
        let cardW = screenSize.width <= screenSize.height ? p.cardWidthRatio * screenSize.width : p.cardWidthLandscapeFactor * cardH
        let stride = p.strideRatio * cardW
        let centerX = screenSize.width / 2 + (count > 1 ? p.centerXOffsetRatio * cardW : 0)
        let centerY = min(topInset + p.centerYRatio * areaH, dockTop - p.centerYCapFactor * (cardH / 2 + 17))
        return Metrics(cardWidth: cardW, cardHeight: cardH, stride: stride, centerX: centerX, centerY: centerY)
    }

    static func cardLayouts(count: Int, pageFloat: CGFloat, aspects: [CGFloat], screenWidth: CGFloat, metrics m: Metrics, parameters p: ZCSwitcherParameters) -> [CardLayout] {
        var previews: [CGRect] = []
        var scales: [CGFloat] = []
        for index in 0..<count {
            let rel = CGFloat(index) - pageFloat
            // Behind the front, cards compress toward the edge: each one
            // shows less of itself than the one before. Ahead of the
            // front they keep their natural stride.
            let offsetX = rel < 0 ? m.stride * rel / (1 - p.staircaseCompression * rel) : m.stride * rel
            let scale = 1 + p.scaleSlope * min(max(rel, p.scaleRelMin), p.scaleRelMax)
            let aspect = aspects.indices.contains(index) && aspects[index] > 0 ? aspects[index] : 0.5
            let fitW = min(m.cardWidth, m.cardHeight * aspect)
            let fitH = min(m.cardHeight, m.cardWidth / aspect)
            let size = CGSize(width: fitW * scale, height: fitH * scale)
            let rect = CGRect(x: m.centerX + offsetX - size.width / 2, y: m.centerY - size.height / 2, width: size.width, height: size.height)
            previews.append(rect)
            scales.append(scale)
        }
        return (0..<count).map { index in
            let preview = previews[index]
            let cardRect = CGRect(x: preview.minX, y: preview.minY - p.titleBarHeight, width: preview.width, height: preview.height + p.titleBarHeight)
            // The title rides the card's visible left edge: a card mostly
            // covered by its neighbour shows its icon only once enough of
            // it is out, and its name fades in as room allows.
            let nextLeft = index + 1 < count ? previews[index + 1].minX : CGFloat.greatestFiniteMagnitude
            let visibleLeft = max(preview.minX, p.titleSideInset)
            let visibleRight = min(preview.maxX, screenWidth - p.titleSideInset, nextLeft - p.titleNextCardGap)
            let visibleWidth = max(visibleRight - visibleLeft, 0)
            let iconAlpha = min(max((visibleWidth - 16) / 9, 0), 1)
            let nameWidth = visibleWidth / scales[index] - (p.titleIconSize + p.titleIconNameGap)
            let nameAlpha = min(max((nameWidth - 24) / 20, 0), 1) * iconAlpha
            return CardLayout(
                previewRect: preview,
                cardRect: cardRect,
                scale: scales[index],
                titleIconX: visibleLeft - cardRect.minX,
                titleIconAlpha: iconAlpha,
                titleNameAlpha: nameAlpha,
                titleNameWidth: max(nameWidth, 0)
            )
        }
    }
}

/// A window's live view, borrowed into a switcher card. The view keeps
/// its size and is scaled by transform into the preview, so the app
/// behind it is never resized; everything the borrow changes — parent,
/// constraints, frame, transform, visibility — is put back on restore.
@available(iOS 16.0, *)
final class ZCSwitcherLiveViewBorrow {
    let view: UIView
    private weak var originalSuperview: UIView?
    private var originalIndex: Int = 0
    private var originalFrame: CGRect = .zero
    private var originalBounds: CGRect = .zero
    private var originalTransform: CGAffineTransform = .identity
    private var originalAlpha: CGFloat = 1
    private var originalIsHidden: Bool = false
    private var originalClipsToBounds: Bool = false
    private var originalUserInteractionEnabled: Bool = true
    private var originalTranslatesAutoresizingMask: Bool = true
    private var savedConstraints: [NSLayoutConstraint] = []
    private(set) var isBorrowed = false

    init(view: UIView) {
        self.view = view
    }

    /// Moves the view into `container`. Returns false when the view has
    /// no parent to borrow it from.
    @discardableResult
    func borrow(into container: UIView) -> Bool {
        guard !isBorrowed, let superview = view.superview else {
            return false
        }
        originalSuperview = superview
        originalIndex = superview.subviews.firstIndex(of: view) ?? superview.subviews.count
        originalFrame = view.frame
        originalBounds = view.bounds
        originalTransform = view.transform
        originalAlpha = view.alpha
        originalIsHidden = view.isHidden
        originalClipsToBounds = view.clipsToBounds
        originalUserInteractionEnabled = view.isUserInteractionEnabled
        originalTranslatesAutoresizingMask = view.translatesAutoresizingMaskIntoConstraints
        savedConstraints = (superview.constraints + view.constraints).filter {
            $0.isActive && ($0.firstItem === view || $0.secondItem === view)
        }
        NSLayoutConstraint.deactivate(savedConstraints)
        view.removeFromSuperview()
        container.addSubview(view)
        view.translatesAutoresizingMaskIntoConstraints = true
        view.isUserInteractionEnabled = false
        view.isHidden = false
        view.alpha = 1
        view.clipsToBounds = true
        isBorrowed = true
        return true
    }

    /// Stands the borrowed view in `rect` (its container's coordinates),
    /// scaled by transform from its own size, which never changes.
    func layout(in rect: CGRect) {
        guard isBorrowed else {
            return
        }
        view.bounds = originalBounds
        view.center = CGPoint(x: rect.midX, y: rect.midY)
        let scale = rect.width / max(originalBounds.width, 1)
        view.transform = CGAffineTransform(scaleX: scale, y: scale)
    }

    /// Puts the view back where it was borrowed from, as it was.
    func restore() {
        guard isBorrowed else {
            return
        }
        isBorrowed = false
        view.removeFromSuperview()
        view.transform = originalTransform
        view.bounds = originalBounds
        view.alpha = originalAlpha
        view.isHidden = originalIsHidden
        view.clipsToBounds = originalClipsToBounds
        view.isUserInteractionEnabled = originalUserInteractionEnabled
        view.translatesAutoresizingMaskIntoConstraints = originalTranslatesAutoresizingMask
        guard let superview = originalSuperview else {
            return
        }
        superview.insertSubview(view, at: min(originalIndex, superview.subviews.count))
        view.frame = originalFrame
        NSLayoutConstraint.activate(savedConstraints)
        superview.setNeedsLayout()
    }
}

/// One app's card in the switcher: a title bar over a preview of the
/// app's window. The preview holds the window's live view while the
/// switcher is up, a snapshot picture under it, or the app's icon large
/// on a grey ground when neither is available — never an empty black
/// rectangle.
@available(iOS 16.0, *)
final class ZCSwitcherCardView: UIView {
    let app: DockAppModel
    let parameters: ZCSwitcherParameters
    var onTap: (() -> Void)?
    var onClose: (() -> Void)?

    /// The window's shape, width over height, for the layout engine.
    var aspect: CGFloat = 0.5
    /// Where the window's content stands on screen, for zooming the card
    /// into it and out of it. Nil when the window has no content view.
    var windowContentRect: CGRect?
    /// Whether the window is on screen (not minimized or in Picture in
    /// Picture) while the switcher opens.
    var isWindowVisible = false

    private(set) var panGesture: UIPanGestureRecognizer?
    private(set) var tapGesture: UITapGestureRecognizer?
    var panGrabOffset: CGFloat = 0
    var reboundAnimator: UIViewPropertyAnimator?
    var isClosing = false

    /// Fades the title as a whole, over the layout's own title alphas,
    /// while the card zooms into its window.
    var titleFade: CGFloat = 1 {
        didSet { applyTitleAlphas() }
    }

    let previewContainer = UIView()
    private let shadowView = UIView()
    private let snapshotImageView = UIImageView()
    private let placeholderIconView = UIImageView()
    private let titleIconView = UIImageView()
    private let titleLabel = UILabel()
    private var titleIconAlpha: CGFloat = 1
    private var titleNameAlpha: CGFloat = 1
    private var hasSnapshot = false
    var liveBorrow: ZCSwitcherLiveViewBorrow? {
        didSet { updatePlaceholderVisibility() }
    }

    init(app: DockAppModel, parameters: ZCSwitcherParameters, snapshotImage: UIImage?) {
        self.app = app
        self.parameters = parameters
        super.init(frame: .zero)
        backgroundColor = .clear

        shadowView.backgroundColor = .clear
        shadowView.isUserInteractionEnabled = false
        shadowView.layer.shadowColor = UIColor.black.cgColor
        shadowView.layer.shadowOpacity = parameters.shadowOpacity
        shadowView.layer.shadowRadius = parameters.shadowRadius
        shadowView.layer.shadowOffset = CGSize(width: 0, height: parameters.shadowOffsetY)
        addSubview(shadowView)

        previewContainer.backgroundColor = UIColor(white: 0.16, alpha: 1)
        previewContainer.clipsToBounds = true
        previewContainer.layer.cornerRadius = parameters.previewCornerRadius
        previewContainer.layer.cornerCurve = .continuous
        previewContainer.layer.borderWidth = 0.5
        previewContainer.layer.borderColor = UIColor.white.withAlphaComponent(0.2).cgColor
        previewContainer.isUserInteractionEnabled = false
        addSubview(previewContainer)

        snapshotImageView.contentMode = .scaleAspectFill
        snapshotImageView.clipsToBounds = true
        if let snapshotImage {
            snapshotImageView.image = snapshotImage
            hasSnapshot = true
        }
        previewContainer.addSubview(snapshotImageView)

        placeholderIconView.contentMode = .scaleAspectFill
        placeholderIconView.clipsToBounds = true
        placeholderIconView.layer.cornerCurve = .continuous
        previewContainer.addSubview(placeholderIconView)

        titleIconView.contentMode = .scaleAspectFill
        titleIconView.clipsToBounds = true
        titleIconView.layer.cornerRadius = parameters.titleIconCornerRadius
        titleIconView.layer.cornerCurve = .continuous
        titleIconView.backgroundColor = UIColor.white.withAlphaComponent(0.14)
        titleIconView.isUserInteractionEnabled = false
        addSubview(titleIconView)

        titleLabel.text = app.appName
        titleLabel.font = .systemFont(ofSize: parameters.titleNameFontSize, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.isUserInteractionEnabled = false
        titleLabel.layer.shadowColor = UIColor.black.cgColor
        titleLabel.layer.shadowOpacity = 0.35
        titleLabel.layer.shadowRadius = 6
        titleLabel.layer.shadowOffset = CGSize(width: 0, height: 1)
        addSubview(titleLabel)

        isAccessibilityElement = true
        accessibilityLabel = app.appName
        accessibilityTraits = .button
        accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: "zc.multitask.closeApp".localizeWithFormat(app.appName)) { [weak self] _ in
                self?.onClose?()
                return true
            }
        ]
        updatePlaceholderVisibility()
        loadAppIcon()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func accessibilityActivate() -> Bool {
        onTap?()
        return true
    }

    func attachGestures(pan: UIPanGestureRecognizer, tap: UITapGestureRecognizer) {
        panGesture = pan
        tapGesture = tap
        addGestureRecognizer(pan)
        addGestureRecognizer(tap)
    }

    /// Places the card from its layout: center and size (both safe while
    /// a transform is applied), then the preview, shadow and title
    /// inside it.
    func applyLayout(_ layout: ZCSwitcherLayout.CardLayout, contentOffsetX: CGFloat) {
        center = CGPoint(x: layout.cardRect.midX + contentOffsetX, y: layout.cardRect.midY)
        bounds = CGRect(origin: .zero, size: layout.cardRect.size)
        let previewFrame = CGRect(x: 0, y: parameters.titleBarHeight, width: layout.previewRect.width, height: layout.previewRect.height)
        previewContainer.frame = previewFrame
        shadowView.frame = previewFrame
        shadowView.layer.shadowPath = UIBezierPath(roundedRect: shadowView.bounds, cornerRadius: parameters.previewCornerRadius).cgPath
        snapshotImageView.frame = previewContainer.bounds
        let placeholderSide = min(max(min(previewFrame.width, previewFrame.height) * parameters.placeholderIconRatio, parameters.placeholderIconMin), parameters.placeholderIconMax)
        placeholderIconView.frame = CGRect(x: (previewFrame.width - placeholderSide) / 2, y: (previewFrame.height - placeholderSide) / 2, width: placeholderSide, height: placeholderSide)
        placeholderIconView.layer.cornerRadius = placeholderSide * parameters.iconCornerRadiusRatio
        liveBorrow?.layout(in: previewContainer.bounds)
        titleIconView.frame = CGRect(x: layout.titleIconX, y: (parameters.titleBarHeight - parameters.titleIconSize) / 2, width: parameters.titleIconSize, height: parameters.titleIconSize)
        titleLabel.frame = CGRect(x: layout.titleIconX + parameters.titleIconSize + parameters.titleIconNameGap, y: 5, width: layout.titleNameWidth, height: 24)
        titleIconAlpha = layout.titleIconAlpha
        titleNameAlpha = layout.titleNameAlpha
        applyTitleAlphas()
    }

    private func applyTitleAlphas() {
        titleIconView.alpha = titleIconAlpha * titleFade
        titleLabel.alpha = titleNameAlpha * titleFade
    }

    private func updatePlaceholderVisibility() {
        placeholderIconView.isHidden = hasSnapshot || liveBorrow != nil
    }

    private func loadAppIcon() {
        if let appInfo = app.appInfo {
            showIcon(of: appInfo)
            return
        }
        let appName = app.appName
        let appUUID = app.appUUID
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let found = AppInfoProvider.shared.findAppInfo(appName: appName, dataUUID: appUUID)
            DispatchQueue.main.async {
                if let found {
                    self?.showIcon(of: found)
                }
            }
        }
    }

    private func showIcon(of appInfo: LCAppInfo) {
        let isDark = LCUtils.appGroupUserDefault.bool(forKey: "darkModeIcon")
        if let icon = appInfo.cachedHomeScreenIconIsDarkIcon(isDark) {
            titleIconView.image = icon
            placeholderIconView.image = icon
            return
        }
        appInfo.drawHomeScreenIconIsDarkIcon(isDark) { [weak self] in
            let icon = appInfo.cachedHomeScreenIconIsDarkIcon(isDark)
            self?.titleIconView.image = icon
            self?.placeholderIconView.image = icon
        }
    }
}

/// The app switcher: the running apps as staircase cards over the
/// blurred wallpaper. Sideways swipes page through the cards (the
/// scroll view owns that pan), an upward swipe on a card closes its app
/// (the card's own pan, which the scroll pan waits on), and a tap on a
/// card zooms into its app. Cards show their windows live, borrowed
/// into the previews; a snapshot picture or the app's icon stands in
/// where a window can't be borrowed.
@available(iOS 16.0, *)
final class ZCSwitcherViewController: UIViewController, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    var onSelect: ((String) -> Void)?
    var onDismiss: (() -> Void)?

    private let parameters = ZCSwitcherParameters.standard
    private let snapshotImages: [String: UIImage]
    private let wallpaper: UIImage?
    private let frontmostUUID: String?

    private let wallpaperView = UIImageView()
    private let blurView = UIVisualEffectView(effect: nil)
    private let dimView = UIView()
    private let scrollView = UIScrollView()
    private var backdropTapGesture: UITapGestureRecognizer?

    private var cards: [ZCSwitcherCardView] = []
    private var settledPage: Int = 0
    private var dragStartPage: Int = 0
    private var lastLayouts: [ZCSwitcherLayout.CardLayout] = []
    private var didInitialLayout = false
    private var didBeginEntry = false
    private var isDismissing = false

    init(apps: [DockAppModel], snapshotImages: [String: UIImage], wallpaper: UIImage?, frontmostUUID: String?) {
        self.snapshotImages = snapshotImages
        self.wallpaper = wallpaper
        self.frontmostUUID = frontmostUUID
        super.init(nibName: nil, bundle: nil)
        settledPage = apps.firstIndex(where: { $0.appUUID == frontmostUUID }) ?? 0
        // Cards are built in viewDidLoad, once the scroll view exists to
        // hold them; the app list is kept until then.
        pendingApps = apps
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private var pendingApps: [DockAppModel] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        wallpaperView.image = wallpaper
        wallpaperView.contentMode = .scaleAspectFill
        wallpaperView.clipsToBounds = true
        wallpaperView.frame = view.bounds
        wallpaperView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(wallpaperView)

        blurView.frame = view.bounds
        blurView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(blurView)

        dimView.backgroundColor = .black
        dimView.alpha = 0
        dimView.frame = view.bounds
        dimView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(dimView)

        scrollView.frame = view.bounds
        scrollView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scrollView.backgroundColor = .clear
        scrollView.decelerationRate = .fast
        scrollView.bounces = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.isDirectionalLockEnabled = true
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.delegate = self
        view.addSubview(scrollView)

        let backdropTap = UITapGestureRecognizer(target: self, action: #selector(handleBackdropTap))
        backdropTap.delegate = self
        scrollView.addGestureRecognizer(backdropTap)
        backdropTapGesture = backdropTap

        for app in pendingApps {
            let card = buildCard(for: app)
            cards.append(card)
            scrollView.addSubview(card)
        }
        pendingApps = []
        updateContentSize()
        applyLayout()
        borrowLiveViews()
        applyLayout()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if !didInitialLayout, view.bounds.width > 0 {
            didInitialLayout = true
            scrollView.contentOffset.x = CGFloat(settledPage) * currentStride
        }
        updateContentSize()
        applyLayout()
    }

    override var prefersStatusBarHidden: Bool {
        true
    }

    // MARK: Entry

    /// Brings the switcher in: the front app's card starts aligned with
    /// its window and springs back into the staircase, the other cards
    /// fade in staggered by their distance from it, and the wallpaper
    /// blurs in behind them.
    func beginEntryAnimation() {
        guard !didBeginEntry else {
            return
        }
        didBeginEntry = true
        loadViewIfNeeded()
        if !didInitialLayout, view.bounds.width > 0 {
            didInitialLayout = true
            scrollView.contentOffset.x = CGFloat(settledPage) * currentStride
        }
        applyLayout()
        let frontIndex = min(max(settledPage, 0), max(cards.count - 1, 0))
        for (index, card) in cards.enumerated() {
            if index == frontIndex, card.isWindowVisible, let windowRect = card.windowContentRect, lastLayouts.indices.contains(index) {
                card.transform = transformFromPreviewToWindow(card: card, layout: lastLayouts[index], windowRect: windowRect)
                card.titleFade = 0
                card.alpha = 1
            } else {
                card.alpha = 0
                card.transform = CGAffineTransform(scaleX: 0.96, y: 0.96)
            }
        }
        if UIAccessibility.isReduceMotionEnabled {
            blurView.effect = UIBlurEffect(style: .systemMaterialDark)
            dimView.alpha = 0.3
            for card in cards {
                card.transform = .identity
                card.alpha = 1
                card.titleFade = 1
            }
            return
        }
        springAnimator(duration: parameters.entryDuration, damping: parameters.entryDamping) {
            self.blurView.effect = UIBlurEffect(style: .systemMaterialDark)
            self.dimView.alpha = 0.3
        }
        for (index, card) in cards.enumerated() {
            let delay = min(abs(Double(index - frontIndex)) * parameters.entryStaggerPerPage, parameters.entryStaggerCap)
            springAnimator(duration: parameters.entryDuration, damping: parameters.entryDamping, delay: delay) {
                card.transform = .identity
                card.alpha = 1
                card.titleFade = 1
            }
        }
    }

    // MARK: Layout

    private var currentStride: CGFloat {
        ZCSwitcherLayout.metrics(screenSize: view.bounds.size, safeArea: view.safeAreaInsets, count: cards.count, parameters: parameters).stride
    }

    private func updateContentSize() {
        let stride = currentStride
        scrollView.contentSize = CGSize(width: view.bounds.width + stride * CGFloat(max(cards.count - 1, 0)), height: view.bounds.height)
    }

    private func applyLayout() {
        guard view.bounds.width > 0, !cards.isEmpty else {
            return
        }
        let metrics = ZCSwitcherLayout.metrics(screenSize: view.bounds.size, safeArea: view.safeAreaInsets, count: cards.count, parameters: parameters)
        let pageFloat = metrics.stride > 0 ? scrollView.contentOffset.x / metrics.stride : 0
        let layouts = ZCSwitcherLayout.cardLayouts(
            count: cards.count,
            pageFloat: pageFloat,
            aspects: cards.map { $0.aspect },
            screenWidth: view.bounds.width,
            metrics: metrics,
            parameters: parameters
        )
        lastLayouts = layouts
        for (index, card) in cards.enumerated() {
            card.applyLayout(layouts[index], contentOffsetX: scrollView.contentOffset.x)
            if !card.isClosing {
                card.layer.zPosition = CGFloat(index + 2)
            }
        }
    }

    /// The transform that stands a card's preview exactly over its
    /// window's content on screen, for zooming in and out of the window.
    private func transformFromPreviewToWindow(card: ZCSwitcherCardView, layout: ZCSwitcherLayout.CardLayout, windowRect: CGRect) -> CGAffineTransform {
        let scale = windowRect.width / max(layout.previewRect.width, 1)
        let previewCenter = CGPoint(x: layout.previewRect.midX, y: layout.previewRect.midY)
        let cardCenter = CGPoint(x: layout.cardRect.midX, y: layout.cardRect.midY)
        let previewOffset = CGPoint(x: previewCenter.x - cardCenter.x, y: previewCenter.y - cardCenter.y)
        let tx = windowRect.midX - cardCenter.x - scale * previewOffset.x
        let ty = windowRect.midY - cardCenter.y - scale * previewOffset.y
        return CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: tx, ty: ty)
    }

    // MARK: Live views

    private func borrowLiveViews() {
        for card in cards where card.liveBorrow == nil {
            guard let borrow = makeBorrow(for: card) else {
                continue
            }
            if borrow.borrow(into: card.previewContainer) {
                card.liveBorrow = borrow
            }
        }
    }

    private func makeBorrow(for card: ZCSwitcherCardView) -> ZCSwitcherLiveViewBorrow? {
        guard let decoratedVC = card.app.view?._viewDelegate() as? DecoratedAppSceneViewController else {
            return nil
        }
        // A window in Picture in Picture has its content in the PiP
        // window; borrowing it would empty the PiP. Its card shows the
        // snapshot picture instead.
        if let pipManager = PiPManager.shared, pipManager.isPiP(withDecoratedVC: decoratedVC) {
            return nil
        }
        guard let contentView = decoratedVC.appSceneVC.view,
              contentView.superview != nil, contentView.bounds.width > 1, contentView.bounds.height > 1 else {
            return nil
        }
        return ZCSwitcherLiveViewBorrow(view: contentView)
    }

    private func restoreAllBorrows() {
        for card in cards {
            card.liveBorrow?.restore()
            card.liveBorrow = nil
        }
    }

    /// Puts every borrowed view back and stops card animations. Called
    /// by the dock manager as the switcher comes down.
    func prepareForDismissal() {
        isDismissing = true
        for card in cards {
            interruptAnimator(card.reboundAnimator)
            card.reboundAnimator = nil
        }
        restoreAllBorrows()
    }

    // MARK: Cards

    private func buildCard(for app: DockAppModel) -> ZCSwitcherCardView {
        let card = ZCSwitcherCardView(app: app, parameters: parameters, snapshotImage: snapshotImages[app.appUUID])
        let decoratedVC = app.view?._viewDelegate() as? DecoratedAppSceneViewController
        if let contentView = decoratedVC?.appSceneVC.view, contentView.bounds.width > 1, contentView.bounds.height > 1 {
            card.aspect = contentView.bounds.width / contentView.bounds.height
            card.windowContentRect = contentView.convert(contentView.bounds, to: nil)
        } else if let image = snapshotImages[app.appUUID], image.size.height > 0 {
            card.aspect = image.size.width / image.size.height
        } else if let view = app.view, view.bounds.height > 1 {
            card.aspect = view.bounds.width / view.bounds.height
        }
        card.isWindowVisible = !(app.view?.isHidden ?? true) && (app.view?.alpha ?? 0) >= 0.1

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleCardPan(_:)))
        pan.delegate = self
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleCardTap(_:)))
        tap.require(toFail: pan)
        card.attachGestures(pan: pan, tap: tap)
        // Sideways paging waits for the card's upward pan to fail: a
        // vertical swipe belongs to the card, a horizontal one to the
        // scroll view, and the card pan's direction lock decides which.
        scrollView.panGestureRecognizer.require(toFail: pan)

        card.onTap = { [weak self, weak card] in
            guard let card else { return }
            self?.select(card)
        }
        card.onClose = { [weak self, weak card] in
            guard let card else { return }
            self?.close(card, velocityY: -1200)
        }
        return card
    }

    /// Keeps the cards in step with the running apps as one opens or
    /// ends while the switcher is up.
    func syncApps(_ apps: [DockAppModel]) {
        guard !isDismissing else {
            return
        }
        let wanted = Set(apps.map { $0.appUUID })
        var removedAny = false
        for card in cards where !wanted.contains(card.app.appUUID) && !card.isClosing {
            card.liveBorrow?.restore()
            card.liveBorrow = nil
            card.removeFromSuperview()
            removedAny = true
        }
        cards.removeAll { !wanted.contains($0.app.appUUID) && !$0.isClosing }
        for app in apps where !cards.contains(where: { $0.app.appUUID == app.appUUID }) {
            let card = buildCard(for: app)
            cards.append(card)
            scrollView.addSubview(card)
            removedAny = true
        }
        let order = Dictionary(uniqueKeysWithValues: apps.enumerated().map { ($0.element.appUUID, $0.offset) })
        cards.sort { (order[$0.app.appUUID] ?? 0) < (order[$1.app.appUUID] ?? 0) }
        if cards.isEmpty {
            dismissAnimated()
            return
        }
        borrowLiveViews()
        settledPage = min(settledPage, cards.count - 1)
        updateContentSize()
        if removedAny {
            springAnimator(duration: parameters.reflowDuration, damping: parameters.reflowDamping) {
                self.scrollView.contentOffset.x = CGFloat(self.settledPage) * self.currentStride
                self.applyLayout()
            }
        } else {
            applyLayout()
        }
    }

    // MARK: Selection and dismissal

    private func select(_ card: ZCSwitcherCardView) {
        guard !isDismissing, !card.isClosing, let index = cards.firstIndex(where: { $0 === card }) else {
            return
        }
        isDismissing = true
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        scrollView.isScrollEnabled = false
        interruptAnimator(card.reboundAnimator)
        card.reboundAnimator = nil
        card.layer.zPosition = 1000
        let uuid = card.app.appUUID
        if card.isWindowVisible, let windowRect = card.windowContentRect, lastLayouts.indices.contains(index) {
            // The card zooms into its window as the rest fade, and the
            // window is already standing where the card lands.
            let target = transformFromPreviewToWindow(card: card, layout: lastLayouts[index], windowRect: windowRect)
            springAnimator(duration: parameters.expandDuration, damping: parameters.expandDamping, animations: {
                card.transform = target
                card.titleFade = 0
                for other in self.cards where other !== card {
                    other.alpha = 0
                }
                self.blurView.effect = nil
                self.dimView.alpha = 0
            }, completion: { _ in
                self.restoreAllBorrows()
                self.onSelect?(uuid)
            })
        } else {
            // The window is in the dock; the switcher fades and the
            // window comes back out of its dock icon, as a dock tap
            // brings it.
            springAnimator(duration: parameters.dismissDuration, damping: parameters.dismissDamping, animations: {
                for other in self.cards {
                    other.alpha = 0
                }
                self.blurView.effect = nil
                self.dimView.alpha = 0
            }, completion: { _ in
                self.restoreAllBorrows()
                self.onSelect?(uuid)
            })
        }
    }

    private func dismissAnimated() {
        guard !isDismissing else {
            return
        }
        isDismissing = true
        scrollView.isScrollEnabled = false
        springAnimator(duration: parameters.dismissDuration, damping: parameters.dismissDamping, animations: {
            for card in self.cards {
                card.transform = CGAffineTransform(scaleX: self.parameters.dismissScale, y: self.parameters.dismissScale)
                card.alpha = 0
            }
            self.blurView.effect = nil
            self.dimView.alpha = 0
        }, completion: { _ in
            self.restoreAllBorrows()
            self.onDismiss?()
        })
    }

    @objc private func handleBackdropTap() {
        dismissAnimated()
    }

    @objc private func handleCardTap(_ recognizer: UITapGestureRecognizer) {
        guard let card = recognizer.view as? ZCSwitcherCardView else {
            return
        }
        select(card)
    }

    // MARK: Card pan (swipe up to close)

    @objc private func handleCardPan(_ recognizer: UIPanGestureRecognizer) {
        guard let card = recognizer.view as? ZCSwitcherCardView, let index = cards.firstIndex(where: { $0 === card }) else {
            return
        }
        let previewHeight = lastLayouts.indices.contains(index) ? lastLayouts[index].previewRect.height : card.bounds.height
        switch recognizer.state {
        case .began:
            let presentationTy = card.layer.presentation()?.transform.m42 ?? card.transform.ty
            interruptAnimator(card.reboundAnimator)
            card.reboundAnimator = nil
            card.panGrabOffset = presentationTy
            card.transform = CGAffineTransform(translationX: 0, y: presentationTy)
        case .changed:
            let rawTy = card.panGrabOffset + recognizer.translation(in: view).y
            // Up follows the finger; down rubber-bands.
            let displayTy = rawTy < 0 ? rawTy : parameters.rubberBandFactor * rawTy / (1 + rawTy / max(previewHeight, 1))
            card.transform = CGAffineTransform(translationX: 0, y: displayTy)
        case .ended, .cancelled, .failed:
            let translation = recognizer.translation(in: view)
            let velocityY = recognizer.velocity(in: view).y
            let totalTy = card.panGrabOffset + translation.y
            let projection = totalTy + min(max(velocityY, parameters.closeVelocityMin), parameters.closeVelocityMax) * parameters.closeProjectionFactor
            let shouldClose = recognizer.state == .ended
                && translation.y < parameters.closeMinTranslation
                && abs(totalTy) > parameters.closeAxisRatio * abs(translation.x)
                && projection < -parameters.closeThresholdRatio * previewHeight
            if shouldClose {
                close(card, velocityY: velocityY)
            } else {
                rebound(card, totalTy: totalTy, velocityY: velocityY)
            }
        default:
            break
        }
    }

    private func rebound(_ card: ZCSwitcherCardView, totalTy: CGFloat, velocityY: CGFloat) {
        let remaining = max(-totalTy, 1)
        let velocity = min(max(velocityY / remaining, -4), 4)
        card.reboundAnimator = springAnimator(
            duration: parameters.reboundDuration,
            damping: parameters.reboundDamping,
            velocity: CGVector(dx: 0, dy: velocity),
            animations: {
                card.transform = .identity
            },
            completion: { _ in
                card.reboundAnimator = nil
            }
        )
    }

    private func close(_ card: ZCSwitcherCardView, velocityY: CGFloat) {
        guard !card.isClosing, !isDismissing, let index = cards.firstIndex(where: { $0 === card }) else {
            return
        }
        card.isClosing = true
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        scrollView.isScrollEnabled = false
        card.layer.zPosition = 1000
        let previewBottom = lastLayouts.indices.contains(index) ? lastLayouts[index].previewRect.maxY : view.bounds.height
        let exitDistance = previewBottom + parameters.closeExitMargin
        let velocity = min(max(-velocityY / max(exitDistance, 30), 0), 5)
        springAnimator(
            duration: parameters.closeDuration,
            damping: parameters.closeDamping,
            velocity: CGVector(dx: 0, dy: velocity),
            animations: {
                card.transform = CGAffineTransform(translationX: 0, y: -exitDistance)
                card.alpha = 0
            },
            completion: { _ in
                self.finishClose(card)
            }
        )
    }

    private func finishClose(_ card: ZCSwitcherCardView) {
        // The borrowed view goes back before the window closes, so the
        // window tears down with its content in place.
        card.liveBorrow?.restore()
        card.liveBorrow = nil
        (card.app.view?._viewDelegate() as? DecoratedAppSceneViewController)?.closeWindow()
        card.removeFromSuperview()
        cards.removeAll { $0 === card }
        if cards.isEmpty {
            dismissAnimated()
            return
        }
        settledPage = min(settledPage, cards.count - 1)
        updateContentSize()
        springAnimator(duration: parameters.reflowDuration, damping: parameters.reflowDamping, animations: {
            self.scrollView.contentOffset.x = CGFloat(self.settledPage) * self.currentStride
            self.applyLayout()
        }, completion: { _ in
            self.scrollView.isScrollEnabled = true
        })
    }

    // MARK: Scroll paging

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        let stride = currentStride
        dragStartPage = stride > 0 ? min(max(Int((scrollView.contentOffset.x / stride).rounded()), 0), max(cards.count - 1, 0)) : 0
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        applyLayout()
    }

    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        let stride = currentStride
        guard stride > 0, !cards.isEmpty else {
            return
        }
        let pageFloat = scrollView.contentOffset.x / stride
        var target = Int(pageFloat.rounded())
        if abs(velocity.x) > parameters.snapVelocityThreshold {
            target = velocity.x > 0 ? Int(floor(pageFloat + 0.05)) + 1 : Int(ceil(pageFloat - 0.05)) - 1
        }
        // One fling moves at most one card.
        target = min(max(target, dragStartPage - 1), dragStartPage + 1)
        target = min(max(target, 0), cards.count - 1)
        targetContentOffset.pointee.x = CGFloat(target) * stride
        settledPage = target
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        updateSettledPage()
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        updateSettledPage()
    }

    private func updateSettledPage() {
        let stride = currentStride
        guard stride > 0 else {
            return
        }
        settledPage = min(max(Int((scrollView.contentOffset.x / stride).rounded()), 0), max(cards.count - 1, 0))
    }

    // MARK: Gesture arbitration

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer, pan.view is ZCSwitcherCardView else {
            return true
        }
        guard !isDismissing, let card = pan.view as? ZCSwitcherCardView, !card.isClosing else {
            return false
        }
        // The card's pan begins only for a clearly vertical swipe; a
        // horizontal one fails here and the scroll view pages instead.
        let velocity = pan.velocity(in: view)
        if velocity != .zero {
            return abs(velocity.y) > parameters.panDirectionRatio * abs(velocity.x)
        }
        let translation = pan.translation(in: view)
        return abs(translation.y) > parameters.panDirectionRatio * abs(translation.x)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === backdropTapGesture {
            // Only taps that land on empty switcher space dismiss it;
            // taps on cards belong to the cards.
            return touch.view === scrollView
        }
        return true
    }

    // MARK: Rotation

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        // Borrowed views go back before the windows resize for the new
        // orientation, and are borrowed again once it settles.
        restoreAllBorrows()
        coordinator.animate(alongsideTransition: { _ in
            self.updateContentSize()
            self.scrollView.contentOffset.x = CGFloat(self.settledPage) * self.currentStride
            self.applyLayout()
        }, completion: { _ in
            guard !self.isDismissing else {
                return
            }
            for card in self.cards {
                if let contentView = (card.app.view?._viewDelegate() as? DecoratedAppSceneViewController)?.appSceneVC.view,
                   contentView.bounds.width > 1, contentView.bounds.height > 1 {
                    card.aspect = contentView.bounds.width / contentView.bounds.height
                    card.windowContentRect = contentView.convert(contentView.bounds, to: nil)
                }
                card.isWindowVisible = !(card.app.view?.isHidden ?? true) && (card.app.view?.alpha ?? 0) >= 0.1
            }
            self.borrowLiveViews()
            self.updateContentSize()
            self.scrollView.contentOffset.x = CGFloat(self.settledPage) * self.currentStride
            self.applyLayout()
        })
    }

    // MARK: Animation helpers

    @discardableResult
    private func springAnimator(duration: TimeInterval, damping: CGFloat, velocity: CGVector = .zero, delay: TimeInterval = 0, animations: @escaping () -> Void, completion: ((UIViewAnimatingPosition) -> Void)? = nil) -> UIViewPropertyAnimator {
        if UIAccessibility.isReduceMotionEnabled {
            animations()
            completion?(.end)
            return UIViewPropertyAnimator(duration: 0, curve: .linear)
        }
        let timing = UISpringTimingParameters(dampingRatio: damping, initialVelocity: velocity)
        let animator = UIViewPropertyAnimator(duration: duration, timingParameters: timing)
        animator.addAnimations(animations)
        if let completion {
            animator.addCompletion(completion)
        }
        if delay > 0 {
            animator.startAnimation(afterDelay: delay)
        } else {
            animator.startAnimation()
        }
        return animator
    }

    private func interruptAnimator(_ animator: UIViewPropertyAnimator?) {
        guard let animator, animator.state == .active else {
            return
        }
        animator.pauseAnimation()
        animator.stopAnimation(true)
        animator.finishAnimation(at: .current)
    }
}

// MARK: - App Icon View
/// One app in the dock: a tap brings its window forward, a long press
/// closes it outright.
@available(iOS 16.0, *)
struct AppIconView: View {
    let app: DockAppModel
    @State private var isPressed = false
    @State private var appIcon: UIImage?
    @State private var isLoading = true
    /// Whether the finger whose long press closed the app is still down,
    /// so lifting it isn't taken for a tap.
    @State private var isHoldingAfterLongPress = false
    @EnvironmentObject var dockManager: MultitaskDockManager
    @AppStorage("darkModeIcon", store: LCUtils.appGroupUserDefault) var darkModeIcon = false

    private var iconSize: CGFloat {
        return dockManager.adaptiveIconSize
    }

    /// Whether the app's window is out of sight, minimized or in Picture in
    /// Picture.
    private var isWindowHidden: Bool {
        dockManager.hiddenAppUUIDs.contains(app.appUUID)
    }

    var body: some View {
        Group {
            if isLoading && appIcon == nil {
                LoadingIconView()
            } else if let icon = appIcon {
                Image(uiImage: icon)
                    .resizable()
                    .scaledToFill()
            } else {
                Color.white.opacity(0.12)
            }
        }
        .frame(width: iconSize, height: iconSize)
        .clipShape(.circle)
        // Faded while the window is out of sight; the dot below marks one
        // that shows, as on the Mac's dock.
        .opacity(isWindowHidden ? 0.5 : 1)
        .overlay(alignment: .bottom) {
            Circle()
                .fill(.white.opacity(0.9))
                .frame(width: 4, height: 4)
                .offset(y: 7)
                .opacity(isWindowHidden ? 0 : 1)
                .accessibilityHidden(true)
        }
        .animation(.easeInOut(duration: 0.2), value: isWindowHidden)
        .brightness(isPressed ? -0.08 : 0)
        .shadow(color: .black.opacity(0.25), radius: 6, y: 3)
        .scaleEffect(isPressed ? 0.92 : 1.0)
        .animation(.easeInOut(duration: 0.1), value: isPressed)
        .animation(.easeInOut(duration: MultitaskDockManager.Constants.standardAnimationDuration), value: dockManager.settingsChanged)
        .onAppear {
            loadAppIcon()
        }
        .onChange(of: darkModeIcon) {
            loadAppIcon()
        }
        .onPressGesture(
            onPress: {
                isPressed = true
            },
            onCancel: {
                // The finger moved: it's dragging the dock.
                isPressed = false
                isHoldingAfterLongPress = false
            },
            onRelease: { location in
                release(at: location)
            }
        )
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.5, maximumDistance: 5)
                .onEnded { _ in
                    closeFromLongPress()
                }
        )
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(app.appName)
        .accessibilityValue(isWindowHidden ? "Minimized" : "Open")
        .accessibilityAddTraits(AccessibilityTraits.isButton)
        .accessibilityAction(named: Text(verbatim: "zc.multitask.closeApp".localizeWithFormat(app.appName))) {
            closeAppWindow()
        }
    }

    /// Lifting the finger off the icon brings the app's window forward.
    private func release(at location: CGPoint) {
        isPressed = false
        if isHoldingAfterLongPress {
            isHoldingAfterLongPress = false
            return
        }
        let impactFeedback = UIImpactFeedbackGenerator(style: .medium)
        impactFeedback.impactOccurred()
        let _ = dockManager.bringMultitaskViewToFront(uuid: app.appUUID, from: location)
    }

    /// A long press closes the app at once, while the finger is still
    /// down: no minus badge to hunt for.
    private func closeFromLongPress() {
        isPressed = false
        isHoldingAfterLongPress = true
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        closeAppWindow()
    }

    /// Closes the app's window, as its red dot does, which also takes the
    /// app out of the dock.
    private func closeAppWindow() {
        (app.view?._viewDelegate() as? DecoratedAppSceneViewController)?.closeWindow()
    }

    /// Shows the app's Home Screen icon: the app's own image, unmasked, so
    /// the dock rounds it as the Home Screen does, rather than the icon with
    /// IconServices' mask and rim. One not drawn yet is drawn off the main
    /// thread.
    private func loadAppIcon() {
        if let appInfo = app.appInfo {
            showIcon(of: appInfo)
            return
        }
        let appName = app.appName
        let appUUID = app.appUUID
        // Finding the app can read the disk, so it's done off the main thread.
        DispatchQueue.global(qos: .userInitiated).async {
            let found = AppInfoProvider.shared.findAppInfo(appName: appName, dataUUID: appUUID)
            DispatchQueue.main.async {
                if let found {
                    showIcon(of: found)
                } else {
                    isLoading = false
                }
            }
        }
    }

    private func showIcon(of appInfo: LCAppInfo) {
        let isDark = darkModeIcon
        if let icon = appInfo.cachedHomeScreenIconIsDarkIcon(isDark) {
            appIcon = icon
            isLoading = false
            return
        }
        appInfo.drawHomeScreenIconIsDarkIcon(isDark) {
            appIcon = appInfo.cachedHomeScreenIconIsDarkIcon(isDark)
            isLoading = false
        }
    }
}

// MARK: - Press Gesture Helper
extension View {
    /// A press that lights up as the finger lands and acts as it lifts, but
    /// only for a tap. A finger that moves is dragging the dock, so the press
    /// lets go instead.
    func onPressGesture(onPress: @escaping () -> Void, onCancel: @escaping () -> Void, onRelease: @escaping (_ location: CGPoint) -> Void) -> some View {
        self.simultaneousGesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { value in
                    if value.translation == CGSize.zero {
                        onPress()
                    } else if hypot(value.translation.width, value.translation.height) > MultitaskDockManager.Constants.tapSlop {
                        onCancel()
                    }
                }
                .onEnded { value in
                    if hypot(value.translation.width, value.translation.height) > MultitaskDockManager.Constants.tapSlop {
                        onCancel()
                    } else {
                        onRelease(value.startLocation)
                    }
                }
        )
    }
}

// MARK: - Loading Icon View
struct LoadingIconView: View {
    var body: some View {
        Circle()
            .fill(.white.opacity(0.12))
            .overlay {
                ProgressView()
                    .controlSize(.small)
                    .tint(.white)
            }
    }
}
