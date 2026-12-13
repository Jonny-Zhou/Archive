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
    private var switcherHostingController: UIHostingController<AnyView>?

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
    /// switcher shows them, cards overlapping over the blurred wallpaper,
    /// the front app first. A card tap switches to that app; swiping a
    /// card up closes it.
    func presentAppSwitcher() {
        guard !apps.isEmpty, switcherHostingController == nil, let keyWindow = keyWindow else {
            return
        }
        cancelAutoTuck()
        let switcherView = AnyView(MultitaskSwitcherView(
            orderedApps: switcherOrderedApps,
            snapshots: captureWindowSnapshots(),
            wallpaper: switcherWallpaper()
        )
            .environmentObject(self))
        let controller = UIHostingController(rootView: switcherView)
        controller.view.backgroundColor = .clear
        controller.view.frame = keyWindow.bounds
        controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        controller.view.alpha = 0
        keyWindow.addSubview(controller.view)
        switcherHostingController = controller
        UIView.animate(withDuration: 0.25) {
            controller.view.alpha = 1
        }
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
    /// switcher: a hidden window has no picture to take.
    private var windowSnapshotCache: [String: UIView] = [:]

    /// Keeps a picture of a window on its way out of sight, for its
    /// switcher card.
    @objc(cacheWindowSnapshotForAppUUID:view:)
    func cacheWindowSnapshot(appUUID: String, view: UIView) {
        guard !view.isHidden, view.alpha >= 0.1,
              let snapshot = view.snapshotView(afterScreenUpdates: false) else {
            return
        }
        windowSnapshotCache[appUUID] = snapshot
    }

    /// A picture of each app's window for the switcher: fresh ones for the
    /// windows showing, the kept ones for the rest.
    private func captureWindowSnapshots() -> [String: UIView] {
        var captured = windowSnapshotCache
        for app in apps {
            if let view = app.view, !view.isHidden, view.alpha >= 0.1,
               let snapshot = view.snapshotView(afterScreenUpdates: false) {
                captured[app.appUUID] = snapshot
                windowSnapshotCache[app.appUUID] = snapshot
            }
        }
        return captured
    }

    /// The kept picture of an app's window, for zooming it in from its
    /// icon.
    func cachedWindowSnapshot(appUUID: String) -> UIView? {
        windowSnapshotCache[appUUID]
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
    /// given.
    func dismissAppSwitcher(switchingTo uuid: String? = nil) {
        guard let controller = switcherHostingController else {
            return
        }
        switcherHostingController = nil
        UIView.animate(withDuration: Constants.shortAnimationDuration1) {
            controller.view.alpha = 0
        } completion: { _ in
            controller.view.removeFromSuperview()
        }
        if let uuid {
            _ = bringMultitaskViewToFront(uuid: uuid)
        }
        scheduleAutoTuck()
    }

    /// Whether the app switcher is up.
    var isAppSwitcherPresented: Bool {
        switcherHostingController != nil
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
            } else if self.isVisible {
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
    func bringMultitaskViewToFront(uuid: String, from center: CGPoint? = nil, sourceRect: CGRect = .null) -> Bool {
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
        // Opened from its Home Screen icon: the window zooms in from the
        // icon, as iOS brings an app forward.
        if !sourceRect.isNull, !sourceRect.isEmpty,
           let decoratedVC = targetView._viewDelegate() as? DecoratedAppSceneViewController {
            bringViewToFront(targetView, in: window)
            decoratedVC.playOpenZoom(from: sourceRect, snapshot: cachedWindowSnapshot(appUUID: uuid))
            decoratedVC.revealWindowControls()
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
/// The running apps as a deck of cards over the blurred, darkened
/// wallpaper, the front app's card at the right and the older ones
/// fanning out behind it to the left, each smaller and closer to the
/// edge than the one before, as iOS's switcher stacks them. Swiping
/// sideways moves through the deck; a card tap zooms into that app,
/// swiping a card up closes it, and a tap on the backdrop goes back.
@available(iOS 16.0, *)
struct MultitaskSwitcherView: View {
    let orderedApps: [DockAppModel]
    let snapshots: [String: UIView]
    let wallpaper: UIImage?

    @EnvironmentObject var dockManager: MultitaskDockManager
    /// Which card is at the front, fractional while the deck moves.
    @State private var frontIndex: CGFloat = 0
    @State private var dragStartIndex: CGFloat = 0
    @State private var dragAxisLocked: Bool?
    @State private var entryProgress: CGFloat = 0
    @State private var selectedUUID: String?
    /// How far the picked card has zoomed toward its window's frame.
    @State private var zoomProgress: CGFloat = 0

    var body: some View {
        GeometryReader { geometry in
            let screen = geometry.size
            // The front card is the app's picture at 0.682 of the screen,
            // standing at the right with its right edge at 0.902 of the
            // width, centred down the screen.
            let cardWidth = screen.width * 0.682
            let cardHeight = screen.height * 0.682
            let frontCenter = CGPoint(x: screen.width * 0.902 - cardWidth / 2, y: screen.height / 2)
            ZStack {
                backdrop
                    .onTapGesture {
                        dockManager.dismissAppSwitcher()
                    }

                ZStack {
                    ForEach(Array(orderedApps.enumerated()), id: \.element.appUUID) { index, app in
                        SwitcherCardView(
                            app: app,
                            snapshot: snapshots[app.appUUID],
                            cardWidth: cardWidth,
                            cardHeight: cardHeight,
                            frontCenter: frontCenter,
                            screenSize: screen,
                            depth: CGFloat(index) - frontIndex,
                            isSettled: dragAxisLocked == nil && selectedUUID == nil,
                            isSelected: selectedUUID == app.appUUID,
                            zoomProgress: selectedUUID == app.appUUID ? zoomProgress : 0,
                            isDimmedBySelection: selectedUUID != nil && selectedUUID != app.appUUID,
                            onSelect: { select(app, at: index) },
                            onClose: { close(app, at: index) }
                        )
                    }
                }
                .scaleEffect(1 + 0.334 * (1 - entryProgress), anchor: UnitPoint(x: frontCenter.x / screen.width, y: 0.5))
                .offset(x: -screen.width * 0.076 * (1 - entryProgress))
                .opacity(entryProgress)
                .contentShape(Rectangle())
                .onTapGesture {
                    dockManager.dismissAppSwitcher()
                }
                .gesture(deckDrag)
            }
        }
        .environment(\.colorScheme, .dark)
        .onAppear {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                entryProgress = 1
            }
        }
        .onChange(of: dockManager.apps.isEmpty) { _, isEmpty in
            if isEmpty {
                dockManager.dismissAppSwitcher()
            }
        }
    }

    /// Sideways swipes move through the deck, snapping to the nearest
    /// card on release; a vertical swipe belongs to the card under the
    /// finger, which closes on an upward fling.
    private var deckDrag: some Gesture {
        DragGesture(minimumDistance: 10)
            .onChanged { value in
                guard selectedUUID == nil else {
                    return
                }
                if dragAxisLocked == nil {
                    dragAxisLocked = abs(value.translation.width) >= abs(value.translation.height)
                    dragStartIndex = frontIndex
                }
                guard dragAxisLocked == true else {
                    return
                }
                let last = CGFloat(max(orderedApps.count - 1, 0))
                let moved = dragStartIndex - value.translation.width / 220
                frontIndex = min(max(moved, -0.35), last + 0.35)
            }
            .onEnded { value in
                let wasHorizontal = dragAxisLocked == true
                dragAxisLocked = nil
                guard selectedUUID == nil, wasHorizontal else {
                    return
                }
                let last = CGFloat(max(orderedApps.count - 1, 0))
                let target = (dragStartIndex - value.predictedEndTranslation.width / 220).rounded()
                withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) {
                    frontIndex = min(max(target, 0), last)
                }
            }
    }

    /// The wallpaper blurred and darkened well down, as iOS puts it
    /// behind its switcher; a material stands in until a wallpaper loads.
    private var backdrop: some View {
        ZStack {
            if let wallpaper {
                Image(uiImage: wallpaper)
                    .resizable()
                    .scaledToFill()
                    .ignoresSafeArea()
            } else {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .ignoresSafeArea()
            }
            Color.black.opacity(0.83)
                .ignoresSafeArea()
        }
        .accessibilityHidden(true)
    }

    /// The tapped card comes to the front, then zooms into its window as
    /// the rest fade, as iOS zooms into the card it picks.
    private func select(_ app: DockAppModel, at index: Int) {
        guard selectedUUID == nil else {
            return
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        selectedUUID = app.appUUID
        withAnimation(.spring(response: 0.28, dampingFraction: 0.9)) {
            frontIndex = CGFloat(index)
        }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.86).delay(0.12)) {
            zoomProgress = 1
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.38) {
            dockManager.dismissAppSwitcher(switchingTo: app.appUUID)
        }
    }

    /// The card has flown up; its app closes and the deck settles on the
    /// next card.
    private func close(_ app: DockAppModel, at index: Int) {
        (app.view?._viewDelegate() as? DecoratedAppSceneViewController)?.closeWindow()
        let last = CGFloat(max(orderedApps.count - 2, 0))
        withAnimation(.spring(response: 0.3, dampingFraction: 0.9).delay(0.08)) {
            frontIndex = min(frontIndex, last)
        }
    }
}

/// One app's card in the deck: a picture of its window at 0.682 of the
/// screen, its icon and name above its top-left corner, the name only on
/// the front card. Behind the front, cards fan out to the left, each
/// closer to the edge and a little smaller; swiping one up closes it.
@available(iOS 16.0, *)
struct SwitcherCardView: View {
    let app: DockAppModel
    let snapshot: UIView?
    let cardWidth: CGFloat
    let cardHeight: CGFloat
    let frontCenter: CGPoint
    let screenSize: CGSize
    /// 0 at the front, positive behind it, negative on its way out right.
    let depth: CGFloat
    let isSettled: Bool
    let isSelected: Bool
    /// How far this card has zoomed toward its window's frame.
    let zoomProgress: CGFloat
    let isDimmedBySelection: Bool
    let onSelect: () -> Void
    let onClose: () -> Void

    @EnvironmentObject var dockManager: MultitaskDockManager
    @State private var appIcon: UIImage?
    @State private var dragOffset: CGFloat = 0
    @State private var dragDrift: CGFloat = 0
    @State private var dragAxisLocked: Bool?
    @State private var isClosing = false
    @State private var closeOpacity: CGFloat = 1
    @AppStorage("darkModeIcon", store: LCUtils.appGroupUserDefault) var darkModeIcon = false

    /// Where the card stands in the deck: behind the front, the cards
    /// compress toward the left edge; ahead of it, they leave quickly.
    private var deckOffsetX: CGFloat {
        if depth >= 0 {
            return -96 * (1 - pow(0.29, depth))
        }
        return -depth * screenSize.width * 0.62
    }

    private var deckScale: CGFloat {
        depth >= 0 ? max(1 - 0.044 * depth, 0.8) : 1
    }

    /// The frame the picked card zooms to: its window's, or the screen's.
    private var zoomTarget: CGRect {
        app.view?.frame ?? CGRect(origin: .zero, size: screenSize)
    }

    var body: some View {
        let deckCenter = CGPoint(x: frontCenter.x + deckOffsetX, y: frontCenter.y)
        let target = zoomTarget
        let center = CGPoint(
            x: deckCenter.x + (target.midX - deckCenter.x) * zoomProgress + dragDrift,
            y: deckCenter.y + (target.midY - deckCenter.y) * zoomProgress + dragOffset
        )
        let zoomScale = target.width / cardWidth
        let scale = deckScale + (zoomScale - deckScale) * zoomProgress
        ZStack(alignment: .topLeading) {
            card
            label
                .offset(x: 31, y: -38)
        }
        .frame(width: cardWidth, height: cardHeight)
        .scaleEffect(scale)
        .position(center)
        .zIndex(100 - Double(depth) * 10)
        .opacity(closeOpacity * (isDimmedBySelection ? 1 - zoomProgress : 1))
        .onTapGesture {
            guard !isClosing, dragOffset == 0 else {
                return
            }
            onSelect()
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 14)
                .onChanged { value in
                    guard !isClosing, !isSelected else {
                        return
                    }
                    // The first clear direction decides: up closes,
                    // sideways moves the deck.
                    if dragAxisLocked == nil {
                        dragAxisLocked = abs(value.translation.height) > abs(value.translation.width)
                    }
                    guard dragAxisLocked == true else {
                        return
                    }
                    dragOffset = value.translation.height < 0
                        ? value.translation.height
                        : value.translation.height * 0.22
                }
                .onEnded { value in
                    let wasVertical = dragAxisLocked == true
                    dragAxisLocked = nil
                    guard !isClosing, wasVertical else {
                        return
                    }
                    if value.translation.height < -80 || value.predictedEndTranslation.height < -260 {
                        close()
                    } else {
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                            dragOffset = 0
                        }
                    }
                }
        )
        .onAppear {
            loadAppIcon()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: app.appName))
        .accessibilityAddTraits(AccessibilityTraits.isButton)
        .accessibilityAction {
            onSelect()
        }
        .accessibilityAction(named: Text("zc.multitask.closeApp".localizeWithFormat(app.appName))) {
            close()
        }
    }

    /// The app's icon above the card's top-left corner, and its name
    /// beside the icon on the front card once the deck has settled.
    private var label: some View {
        HStack(spacing: 10) {
            Group {
                if let appIcon {
                    Image(uiImage: appIcon)
                        .resizable()
                        .scaledToFill()
                } else {
                    Color.white.opacity(0.14)
                }
            }
            .frame(width: 32, height: 32)
            .clipShape(.rect(cornerRadius: 7))

            Text(app.appName)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .opacity(abs(depth) < 0.02 && isSettled ? 1 : 0)
                .animation(.easeOut(duration: 0.13), value: isSettled)
        }
        .shadow(color: .black.opacity(0.35), radius: 6, y: 1)
        .opacity(1 - zoomProgress)
    }

    /// The picture of the app's window, filling the card; a window with
    /// no picture kept shows the app's icon large on a dark ground.
    private var card: some View {
        let radius = 40 + (zoomTargetRadius - 40) * zoomProgress
        return ZStack {
            Color(red: 0.09, green: 0.09, blue: 0.11)
            if let snapshot {
                WindowSnapshotView(snapshot: snapshot)
            } else if let appIcon {
                Image(uiImage: appIcon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: cardWidth * 0.34, height: cardWidth * 0.34)
                    .clipShape(.rect(cornerRadius: cardWidth * 0.08))
            }
        }
        .frame(width: cardWidth, height: cardHeight)
        .clipShape(.rect(cornerRadius: radius, style: .continuous))
        .shadow(color: .black.opacity(0.22 * (1 - zoomProgress)), radius: 20, y: 4)
    }

    private var zoomTargetRadius: CGFloat {
        app.view?.layer.cornerRadius ?? 0
    }

    /// The card flies up and out, and the app closes, as in iOS's switcher.
    private func close() {
        guard !isClosing else {
            return
        }
        isClosing = true
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        withAnimation(.easeOut(duration: 0.22)) {
            dragOffset = -screenSize.height * 0.9
            dragDrift = 30
        }
        withAnimation(.easeOut(duration: 0.13).delay(0.09)) {
            closeOpacity = 0
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
            onClose()
        }
    }

    private func loadAppIcon() {
        if let appInfo = app.appInfo {
            showIcon(of: appInfo)
            return
        }
        let appName = app.appName
        let appUUID = app.appUUID
        DispatchQueue.global(qos: .userInitiated).async {
            let found = AppInfoProvider.shared.findAppInfo(appName: appName, dataUUID: appUUID)
            DispatchQueue.main.async {
                if let found {
                    showIcon(of: found)
                }
            }
        }
    }

    private func showIcon(of appInfo: LCAppInfo) {
        let isDark = darkModeIcon
        if let icon = appInfo.cachedHomeScreenIconIsDarkIcon(isDark) {
            appIcon = icon
            return
        }
        appInfo.drawHomeScreenIconIsDarkIcon(isDark) {
            appIcon = appInfo.cachedHomeScreenIconIsDarkIcon(isDark)
        }
    }
}

/// A snapshot view taken of an app's window, shown in its switcher card,
/// scaled to fill the card the way iOS fills its cards with the app's
/// picture, cropping what doesn't fit rather than stretching it.
struct WindowSnapshotView: UIViewRepresentable {
    let snapshot: UIView

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = .clear
        container.clipsToBounds = true
        container.addSubview(snapshot)
        return container
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        let bounds = uiView.bounds
        let size = snapshot.bounds.size
        guard size.width > 0, size.height > 0, bounds.width > 0, bounds.height > 0 else {
            snapshot.frame = bounds
            return
        }
        let scale = max(bounds.width / size.width, bounds.height / size.height)
        let scaled = CGSize(width: size.width * scale, height: size.height * scale)
        snapshot.frame = CGRect(
            x: (bounds.width - scaled.width) / 2,
            y: (bounds.height - scaled.height) / 2,
            width: scaled.width,
            height: scaled.height
        )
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
