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
                if let appInfo = LCAppInfo(bundlePath: "\(appsPath)/\(appDir)"),
                   appInfo.displayName() == appName || HomeAppCustomizationStore.shared.customName(for: appInfo) == appName {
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
            // By the name the Home Screen shows, which is the
            // person's own when they renamed the app, or its
            // bundle's.
            if appModel.displayName == appName || appModel.appInfo.displayName() == appName {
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
        // The floating home button's setting lives in the
        // standard defaults, where its toggle writes it.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(userDefaultsDidChange),
            name: UserDefaults.didChangeNotification,
            object: UserDefaults.standard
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
            self.positionFloatingHomeButton(animated: false)
        }
    }

    @objc private func userDefaultsDidChange() {
        DispatchQueue.main.async {
            self.settingsChanged.toggle()
            self.updateShakeMonitoring()
            if self.isVisible {
                self.updateDockFrame()
            }
            self.refreshFloatingHomeButton()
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

    /// The card switcher a double tap on the home button opens.
    private(set) lazy var taskSwitcher: ZCTaskSwitcherController = {
        let switcher = ZCTaskSwitcherController()
        switcher.dockManager = self
        return switcher
    }()

    /// Whether the card switcher is up.
    var isTaskSwitcherOpen: Bool {
        taskSwitcher.isOpen
    }

    /// When each app's window last came forward, so the switcher can
    /// order its cards most recent first.
    private var lastUsedAt: [String: TimeInterval] = [:]

    /// Opens the card switcher. Returns false when there are no windows
    /// to switch between, or the windows are native scenes the switcher
    /// doesn't borrow, so the home button can go home instead.
    @discardableResult
    func openTaskSwitcher() -> Bool {
        guard isDockEnabled() else { return false }
        // Native-window mode gives each app its own scene; the switcher
        // borrows virtual windows, so it stays out of that mode.
        guard UserDefaults.lcShared().integer(forKey: "LCMultitaskMode") != 1 else { return false }
        return taskSwitcher.present()
    }

    /// The switcher's cards: the running windows it can borrow, most
    /// recent first. A window in Picture in Picture keeps its picture and
    /// stays out of the deck.
    func switcherTasks() -> [(app: DockAppModel, decoratedVC: DecoratedAppSceneViewController, view: UIView)] {
        let hostView = windowHostingView
        let candidates: [(app: DockAppModel, decoratedVC: DecoratedAppSceneViewController, view: UIView)] =
            apps.compactMap { app in
                guard let view = app.view, view.superview === hostView,
                      let decoratedVC = view._viewDelegate() as? DecoratedAppSceneViewController,
                      PiPManager.shared?.isPiP(withDecoratedVC: decoratedVC) != true else {
                    return nil
                }
                return (app, decoratedVC, view)
            }
        return candidates.sorted { a, b in
            let aTime = lastUsedAt[a.app.appUUID] ?? 0
            let bTime = lastUsedAt[b.app.appUUID] ?? 0
            if aTime != bTime {
                return aTime > bTime
            }
            let aIndex = hostView.subviews.firstIndex(of: a.view) ?? 0
            let bIndex = hostView.subviews.firstIndex(of: b.view) ?? 0
            return aIndex > bIndex
        }
    }

    /// When Home last acted, so a stray extra tap in the same moment
    /// doesn't minimize the windows twice.
    private var lastGoHomeTime: TimeInterval = 0

    /// The home button's tap: every window goes into the dock and the Home
    /// Screen shows, the apps still running, as pressing Home does.
    func goHome() {
        let now = Date().timeIntervalSince1970
        guard now - lastGoHomeTime > 0.35 else {
            return
        }
        lastGoHomeTime = now
        // Home from the switcher gives the windows back first, then puts
        // them in the dock as usual.
        if taskSwitcher.isOpen {
            taskSwitcher.dismiss(goHome: true)
            return
        }
        minimizeAllWindows()
        scheduleAutoTuck()
    }

    /// The home button's long press: every running app closes.
    func closeAllApps() {
        if taskSwitcher.isOpen {
            taskSwitcher.dismissImmediately(reason: "close all apps")
        }
        let closing = apps
        guard !closing.isEmpty else {
            return
        }
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        for app in closing {
            (app.view?._viewDelegate() as? DecoratedAppSceneViewController)?.closeWindow()
        }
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

    // MARK: - Floating Home Button

    /// The floating button's hosting view, the circle's frame
    /// with a little room around it for its shadow. Only the
    /// circle takes touches — the view is no bigger than the
    /// button, so the app under it keeps everything else.
    static let floatingHomeButtonFrameSize: CGFloat = 68

    /// The floating button, while 「屏幕悬浮按钮」 is on: over the
    /// multitask windows, over the built-in screens (Settings,
    /// Sources, an app's settings), and on the Home Screen itself.
    /// TweakLoader's button covers single-task guests from inside
    /// their process; a multitask guest's windows are hosted here,
    /// so its button is hosted here too, and the built-ins and the
    /// Home Screen live in this window as well.
    private var floatingHomeButtonController: UIHostingController<AnyView>?
    /// The button's own window, above the app's (2.0.0.44).
    private var floatingHomeButtonWindow: FloatingHomeButtonWindow?
    /// Whether the guest-touch wake listener has been
    /// registered (it registers once; this only gates the log).
    private var guestTouchWakeListenerRegistered = false
    /// The last refresh state written to ZCFloatWake.log, so
    /// the log holds changes, not every refresh.
    private var floatingHomeButtonLoggedState: String?
    /// Where the button's frame stood when its drag began.
    private var floatingHomeButtonDragStart: CGPoint?

    /// Whether a built-in screen (Settings, Sources, an app's
    /// settings) is presented over the Home Screen, which the Home
    /// Screen's zoom view reports as it comes and goes.
    private(set) var builtInScreenPresented = false

    /// What the button's tap does on the Home Screen and over a
    /// built-in screen, wired by the Home Screen to its model:
    /// pressing Home one step at a time — close the built-in, close
    /// a folder, search or edit mode, or back to the first page.
    private var floatingButtonHomeAction: (() -> Void)?
    /// Opens the card switcher from the Home Screen, wired the same
    /// way; false when there is nothing to switch between.
    private var floatingButtonSwitcherAction: (() -> Bool)?

    /// Where the floating button is acting: over a multitask
    /// guest's window, over a built-in screen, or on the Home
    /// Screen itself.
    enum FloatingHomeButtonContext {
        case guest, builtIn, desktop
    }

    var floatingHomeButtonContext: FloatingHomeButtonContext {
        if builtInScreenPresented {
            return .builtIn
        }
        if frontmostVisibleApp != nil {
            return .guest
        }
        return .desktop
    }

    /// Wires the floating button's Home Screen actions, which the
    /// Home Screen and its zoom view hand over as they appear.
    func wireFloatingHomeButton(home: @escaping () -> Void, switcher: @escaping () -> Bool) {
        floatingButtonHomeAction = home
        floatingButtonSwitcherAction = switcher
    }

    /// Notes a built-in screen coming or going, and brings the
    /// button up to date for it: above the screen while it is up,
    /// back on the Home Screen once it closes.
    func setBuiltInScreenPresented(_ presented: Bool) {
        builtInScreenPresented = presented
        refreshFloatingHomeButton()
        if presented {
            // The cover's container settles above the window
            // while it animates in; bring the button back to
            // the front once it has, so it isn't left under
            // the screen it floats over.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                self?.refreshFloatingHomeButton()
            }
        }
    }

    /// The same, without making the manager when it hasn't been:
    /// a built-in closing has nothing to tell a button that was
    /// never wired.
    static func setBuiltInScreenPresentedIfCreated(_ presented: Bool) {
        guard isCreated else {
            return
        }
        shared.setBuiltInScreenPresented(presented)
    }

    /// The floating button's tap, wherever it stands: over a guest
    /// it puts the windows in the dock, as pressing Home does;
    /// over a built-in it closes the built-in; on the Home Screen
    /// it presses Home there — folder, search and edit mode close
    /// a step at a time, then the first page comes back.
    func floatingButtonGoHome() {
        switch floatingHomeButtonContext {
        case .guest:
            goHome()
        case .builtIn, .desktop:
            if let floatingButtonHomeAction {
                floatingButtonHomeAction()
            } else {
                goHome()
            }
        }
    }

    /// The floating button's double tap: the card switcher. Over a
    /// built-in the switcher can't deck — its cards live in the
    /// windows' host view, under the built-in's cover — so the
    /// built-in closes first and the switcher decks once it's
    /// gone; with nothing to switch between, the close stands and
    /// the double tap lands home either way. Says whether the
    /// double tap was taken, so the button can fall back to going
    /// home when it wasn't.
    @discardableResult
    func floatingButtonOpenSwitcher() -> Bool {
        switch floatingHomeButtonContext {
        case .builtIn:
            floatingButtonHomeAction?()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self else {
                    return
                }
                _ = self.floatingButtonSwitcherAction?() ?? self.openTaskSwitcher()
            }
            return true
        case .guest, .desktop:
            return floatingButtonSwitcherAction?() ?? openTaskSwitcher()
        }
    }

    /// Whether the floating button has hidden itself for
    /// want of a touch (Jonny 2026-12-15: five untouched
    /// seconds hide it, a touch anywhere brings it back).
    /// The button's view fades on this; while it is set the
    /// hosting view takes no touches, so the app under the
    /// button's place keeps them.
    @Published private(set) var floatingHomeButtonAutoHidden = false
    /// The pending auto-hide.
    private var floatingHomeButtonIdleWorkItem: DispatchWorkItem?
    /// Whether touches anywhere on the screen count as the screen
    /// being in use: they do while the button shows. The watch
    /// itself sits on UIWindow.sendEvent (FloatingHomeButton.swift),
    /// which every touch passes through on its way in — a gesture
    /// recognizer on the window missed touches on a multitask
    /// guest's content, which go to the guest's scene and never
    /// reach recognizers in this process, so only touches on this
    /// process's own views (the quick bar among them) brought the
    /// button back.
    private var floatingHomeButtonTouchMonitorActive = false

    /// How long the screen may go untouched before the
    /// button hides.
    private static let floatingHomeButtonIdleDelay: TimeInterval = 5.0

    /// A touch began somewhere in the app, as the touch monitor
    /// reports it: the button shows again and its five seconds
    /// start over, while it is on stage at all.
    @objc public static func noteFloatingButtonScreenTouch() {
        guard isCreated else {
            return
        }
        shared.noteFloatingButtonScreenTouch()
    }

    private func noteFloatingButtonScreenTouch() {
        guard floatingHomeButtonTouchMonitorActive else {
            return
        }
        noteFloatingHomeButtonActivity()
    }

    /// A touch began in a multitask guest, as its fixed-name
    /// Darwin notification reports it (the per-container name
    /// only raises the window). Logged, so the chain guest →
    /// host → button can be checked end to end from
    /// Documents/ZCFloatWake.log (2.0.0.44).
    @objc public static func noteGuestTouchForFloatingButton() {
        guard isCreated else {
            return
        }
        shared.logFloatWake("guest touch received autoHidden=\(shared.floatingHomeButtonAutoHidden) monitorActive=\(shared.floatingHomeButtonTouchMonitorActive) context=\(shared.floatingHomeButtonContext)")
        shared.noteFloatingButtonScreenTouch()
    }

    /// Appends a line to Documents/ZCFloatWake.log: the
    /// floating button's wake chain, for telling a silent
    /// break from the last line written. Best-effort only.
    func logFloatWake(_ message: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = "\(stamp) \(message)\n"
        guard let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("ZCFloatWake.log"),
              let data = line.data(using: .utf8) else {
            return
        }
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url)
        }
    }

    /// Whether the floating button shows: the appearance setting
    /// is on, and where it stands allows it. Over a built-in
    /// screen and on the Home Screen it always shows. Over a
    /// multitask guest it shows while a window is on stage and
    /// the app in front hasn't turned its home button off;
    /// native-window mode keeps each guest in its own scene,
    /// which a button in this window can't cover, so over guests
    /// it stays out there — the Home Screen and the built-ins
    /// still get it, being in this window either way.
    var floatingHomeButtonShouldShow: Bool {
        let globalOn = UserDefaults.standard.bool(forKey: "LCShowHomeButtonInApps")
        switch floatingHomeButtonContext {
        case .builtIn:
            // A built-in screen always carries the button: with
            // the setting on it is the global button; with it
            // off it is the built-in's own — tap closes it,
            // double tap opens the switcher, long press closes
            // every app, the same actions either way
            // (2.0.0.43).
            return true
        case .desktop:
            return globalOn
        case .guest:
            guard globalOn, isDockEnabled() else {
                return false
            }
            guard let front = frontmostVisibleApp else {
                return false
            }
            return !(front.appInfo?.hideHomeButton ?? false)
        }
    }

    /// The app whose window is in front on stage, or nil when
    /// every window is minimized or away.
    private var frontmostVisibleApp: DockAppModel? {
        for view in hostView.subviews.reversed() {
            guard !view.isHidden, view.alpha >= 0.1 else {
                continue
            }
            if let app = apps.first(where: { $0.view === view }) {
                return app
            }
        }
        return nil
    }

    /// Brings the floating button up to date. The button lives
    /// in its own window above the app's (2.0.0.44): brought to
    /// the front of the app window it could still end up under
    /// a built-in screen's cover, which SwiftUI inserts after
    /// it — over Settings and Sources the button then simply
    /// wasn't there, whatever the setting said. Its own window
    /// is above every cover by construction, and takes touches
    /// only on the button's circle.
    func refreshFloatingHomeButton() {
        DispatchQueue.main.async {
            guard let keyWindow = self.keyWindow else {
                return
            }
            if self.floatingHomeButtonController == nil {
                let controller = UIHostingController(rootView: AnyView(FloatingHomeButtonView().environmentObject(self)))
                controller.view.backgroundColor = .clear
                self.floatingHomeButtonController = controller
            }
            guard let controller = self.floatingHomeButtonController else {
                return
            }
            if self.floatingHomeButtonWindow == nil {
                guard let scene = keyWindow.windowScene else {
                    return
                }
                let window = FloatingHomeButtonWindow(windowScene: scene)
                window.rootViewController = FloatingHomeButtonRootViewController()
                window.rootViewController?.view.backgroundColor = .clear
                self.floatingHomeButtonWindow = window
            }
            guard let window = self.floatingHomeButtonWindow,
                  let rootView = window.rootViewController?.view else {
                return
            }
            if controller.view.superview !== rootView {
                controller.view.removeFromSuperview()
                rootView.addSubview(controller.view)
                self.positionFloatingHomeButton(animated: false)
            }
            window.buttonView = controller.view
            let shows = self.floatingHomeButtonShouldShow
            window.isHidden = !shows
            controller.view.isHidden = !shows
            self.floatingHomeButtonTouchMonitorActive = shows
            let state = "shows=\(shows) context=\(self.floatingHomeButtonContext) globalOn=\(UserDefaults.standard.bool(forKey: "LCShowHomeButtonInApps"))"
            if state != self.floatingHomeButtonLoggedState {
                self.floatingHomeButtonLoggedState = state
                self.logFloatWake("refresh \(state)")
            }
            if shows {
                FloatingHomeButtonTouchMonitor.install()
                if !self.guestTouchWakeListenerRegistered {
                    self.guestTouchWakeListenerRegistered = true
                    let status = DecoratedAppSceneViewController.registerGuestTouchWakeListener()
                    self.logFloatWake("guest wake listener registered status=\(status)")
                }
                // Coming on stage counts as a touch: the
                // button shows, and hides five untouched
                // seconds later.
                self.noteFloatingHomeButtonActivity()
            } else {
                self.floatingHomeButtonIdleWorkItem?.cancel()
                self.floatingHomeButtonIdleWorkItem = nil
                self.floatingHomeButtonAutoHidden = false
            }
        }
    }

    /// A touch landed somewhere on the screen (or the
    /// button came on stage): the button shows at its set
    /// opacity, and the five-second count starts again.
    func noteFloatingHomeButtonActivity() {
        floatingHomeButtonAutoHidden = false
        floatingHomeButtonController?.view.isUserInteractionEnabled = true
        floatingHomeButtonIdleWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, self.floatingHomeButtonShouldShow else {
                return
            }
            self.floatingHomeButtonAutoHidden = true
            self.floatingHomeButtonController?.view.isUserInteractionEnabled = false
            self.logFloatWake("auto-hide context=\(self.floatingHomeButtonContext)")
        }
        floatingHomeButtonIdleWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.floatingHomeButtonIdleDelay, execute: workItem)
    }

    /// The button's resting frame: against the side it was
    /// left on, at the height it was left at, inside the safe
    /// area. It starts on the right, two thirds down.
    private func floatingHomeButtonRestingFrame(in bounds: CGRect) -> CGRect {
        let defaults = LCUtils.appGroupUserDefault
        let onRight = defaults.object(forKey: "ZCFloatingHomeButtonOnRight") as? Bool ?? true
        let yFraction = defaults.object(forKey: "ZCFloatingHomeButtonY") as? Double ?? 0.66
        let size = Self.floatingHomeButtonFrameSize
        let insets = safeAreaInsets
        let x = onRight ? bounds.width - insets.right - size : insets.left
        let minY = insets.top
        let maxY = max(minY, bounds.height - insets.bottom - size)
        let y = min(max(bounds.height * CGFloat(yFraction) - size / 2, minY), maxY)
        return CGRect(x: x, y: y, width: size, height: size)
    }

    private func positionFloatingHomeButton(animated: Bool) {
        guard let view = floatingHomeButtonController?.view, let bounds = keyWindow?.bounds else {
            return
        }
        let frame = floatingHomeButtonRestingFrame(in: bounds)
        if animated {
            UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0.3) {
                view.frame = frame
            }
        } else {
            view.frame = frame
        }
    }

    /// The button's drag begins: remember where it stood.
    func beginFloatingHomeButtonDrag() {
        floatingHomeButtonDragStart = floatingHomeButtonController?.view.frame.origin
    }

    /// The button follows the finger, kept on screen.
    func moveFloatingHomeButton(by translation: CGSize) {
        guard let view = floatingHomeButtonController?.view,
              let start = floatingHomeButtonDragStart,
              let bounds = keyWindow?.bounds else {
            return
        }
        let size = Self.floatingHomeButtonFrameSize
        let x = min(max(start.x + translation.width, 0), bounds.width - size)
        let y = min(max(start.y + translation.height, 0), bounds.height - size)
        view.frame.origin = CGPoint(x: x, y: y)
    }

    /// The drag ends: the button settles against the nearer
    /// side at the height it was dropped, and remembers both.
    func endFloatingHomeButtonDrag() {
        guard let view = floatingHomeButtonController?.view, let bounds = keyWindow?.bounds else {
            return
        }
        floatingHomeButtonDragStart = nil
        let defaults = LCUtils.appGroupUserDefault
        defaults.set(view.frame.midX > bounds.width / 2, forKey: "ZCFloatingHomeButtonOnRight")
        defaults.set(Double(view.frame.midY / max(bounds.height, 1)), forKey: "ZCFloatingHomeButtonY")
        positionFloatingHomeButton(animated: true)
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
        lastUsedAt[appUUID] = nil
        taskSwitcher.taskDidLeave()

        DispatchQueue.main.async {
            withAnimation(Constants.appsAnimation) {
                self.apps.removeAll { $0.appUUID == appUUID }
            }
            self.refreshFloatingHomeButton()

            if self.apps.isEmpty {
                self.hideDock()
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

            self.refreshFloatingHomeButton()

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
        // The switcher gives its windows back before one comes forward,
        // so it comes forward from the state it was in, not from a card.
        if taskSwitcher.isOpen {
            taskSwitcher.dismissImmediately(reason: "bring window to front")
        }
        guard let windowScene = keyWindow?.windowScene else {
            return false
        }
        attachWindowHostingView()

        guard let targetView = apps.first(where: { $0.appUUID == uuid })?.view,
              let window = windowScene.windows.first else {
            return false
        }
        passURLSchemeToView(targetView)
        lastUsedAt[uuid] = Date().timeIntervalSince1970
        scheduleAutoTuck()
        refreshFloatingHomeButton()
        // On iPhone it may be coming forward into a half of the split screen.
        if let decoratedVC = targetView._viewDelegate() as? DecoratedAppSceneViewController,
           LCWindowSnapManager.shared.claimPhoneSplitRequest(forWindow: decoratedVC) {
            return true
        }
        showViewAppearance(targetView, from: center, in: window)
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

    private func showViewAppearance(_ view: UIView, from center: CGPoint?, in window: UIWindow) {
        let isHidden = view.isHidden || view.alpha < 0.1
        let decoratedVC = view._viewDelegate() as? DecoratedAppSceneViewController
        let isMaximized = decoratedVC?.isMaximized ?? false
        
        // when a fullscreen multitask app is brought to front, optionally hide other windows
        if UserDefaults.lcShared().bool(forKey: "LCMaxOneAppOnStage") && isMaximized {
            MultitaskDockManager.shared.minimizeAllWindows(except: decoratedVC)
        }
        
        // The window comes forward as it stands: no scaling, no growing
        // out of the dock, no pulse — it is simply there, at the frame
        // it already has, so the app is never resized on the way in.
        if isHidden {
            view.layer.removeAllAnimations()
            view.transform = .identity
            let pipManager = PiPManager.shared!
            if let decoratedVC = view._viewDelegate(), pipManager.isPiP(withDecoratedVC: decoratedVC) {
                pipManager.stopPiP()
            } else if let decoratedVC {
                self.bringViewToFront(view, in: window)
                decoratedVC.restoreFromDock()
                decoratedVC.revealWindowControls()
                return
            }
            view.alpha = 1.0
            view.isHidden = false
            self.bringViewToFront(view, in: window)
            // A full-screen window has no title bar; coming forward from the
            // dock shows its window controls for a moment.
            decoratedVC?.revealWindowControls()
        } else {
            bringViewToFront(view, in: window)
            decoratedVC?.revealWindowControls()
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
        
        // The name the Home Screen shows: the person's own when
        // they renamed the app, else its bundle's.
        let appName = appInfo.flatMap { HomeAppCustomizationStore.shared.customName(for: $0) }
            ?? appInfo?.displayName() ?? "Unknown App"
        let appModel = DockAppModel(appName: appName, appUUID: appUUID, appInfo: appInfo, view: view)
        lastUsedAt[appUUID] = Date().timeIntervalSince1970
        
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
            // The windows off stage, the floating button stands on
            // the Home Screen now.
            self.refreshFloatingHomeButton()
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
            self.refreshFloatingHomeButton()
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
/// opens the card switcher, and a long press closes every app. A finger
/// that moves is dragging the dock, so the press lets go instead.
@available(iOS 16.0, *)
struct DockHomeButton: View {
    @EnvironmentObject var dockManager: MultitaskDockManager
    @State private var isPressed = false
    @State private var isPressing = false
    @State private var didLongPress = false
    @State private var longPressWorkItem: DispatchWorkItem?
    /// A tap waiting to see whether a second one follows it, as a phone's
    /// home button waits before it acts on a single press.
    @State private var pendingTapWorkItem: DispatchWorkItem?

    /// How long a press takes to count as a long one.
    private let longPressDuration: TimeInterval = 0.5
    /// How long a tap waits for a second tap to make it a double one.
    private let doubleTapWindow: TimeInterval = 0.3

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
                dockManager.openTaskSwitcher()
            }
            .accessibilityAction(named: Text(verbatim: "zc.multitask.closeAllApps".loc)) {
                dockManager.closeAllApps()
            }
            .onDisappear {
                longPressWorkItem?.cancel()
                longPressWorkItem = nil
                pendingTapWorkItem?.cancel()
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
            pendingTapWorkItem?.cancel()
            pendingTapWorkItem = nil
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
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        // The second tap of a pair opens the switcher; the first waits a
        // moment to see whether it is one of a pair, and goes home when
        // no second tap comes. With the switcher up, a tap goes home.
        if dockManager.isTaskSwitcherOpen {
            pendingTapWorkItem?.cancel()
            pendingTapWorkItem = nil
            dockManager.goHome()
        } else if pendingTapWorkItem != nil {
            pendingTapWorkItem?.cancel()
            pendingTapWorkItem = nil
            if !dockManager.openTaskSwitcher() {
                dockManager.goHome()
            }
        } else {
            let workItem = DispatchWorkItem { [self] in
                pendingTapWorkItem = nil
                dockManager.goHome()
            }
            pendingTapWorkItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + doubleTapWindow, execute: workItem)
        }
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
        if let icon = HomeAppCustomizationStore.shared.customIcon(for: appInfo) {
            appIcon = icon
            isLoading = false
            return
        }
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
