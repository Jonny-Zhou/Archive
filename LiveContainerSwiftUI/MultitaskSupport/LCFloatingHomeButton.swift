//
//  LCFloatingHomeButton.swift
//  LiveContainerSwiftUI
//
//  The floating Home button, for the 「屏幕悬浮按钮」
//  appearance setting. Ported from zContainer's
//  FloatingHomeButton.swift and the floating-button parts
//  of its MultitaskDockManager: a small round glass button
//  in its own window above LC's main window and the
//  multitask guest windows hosted in it. A tap goes home
//  (every guest window into the dock, back to the app
//  list), a long press closes every running guest. It
//  drags to either side of the screen and stays where it
//  was left. Its opacity is set in Settings > Appearance,
//  and five untouched seconds hide it until the next touch
//  anywhere on the screen.
//
//  zContainer's double tap opens its card switcher; LC has
//  no switcher, so a tap acts at once instead of waiting
//  to see whether a second tap follows. A single-task
//  guest replaces the LC process outright
//  (launchToGuestApp), so this window goes with it and
//  comes back when LC relaunches; zContainer covers that
//  case with a TweakLoader-drawn button inside the guest,
//  which LC's TweakLoader does not have. A native-window
//  multitask guest lives in its own scene, which this
//  window can't cover either, as in zContainer — the
//  button covers LC's own UI and virtual-window guests.
//

import SwiftUI
import UIKit

/// The floating button itself: AssistiveTouch's rings on
/// round glass, at the size zContainer's Home button has.
/// Only the circle takes touches; the hosting view is the
/// circle's frame, so everything around it reaches the app
/// under it.
struct LCFloatingHomeButtonView: View {
    @ObservedObject private var manager = LCFloatingHomeButtonManager.shared

    /// Whether a finger is on the button now.
    @State private var isPressed = false
    /// Whether the press turned into a drag of the button.
    @State private var isDragging = false
    /// Whether the long press already closed the apps, so
    /// lifting the finger isn't taken for a tap.
    @State private var didLongPress = false
    /// The pending long press.
    @State private var longPressWorkItem: DispatchWorkItem?
    /// How long a press takes to count as a long one.
    private let longPressDuration: TimeInterval = 0.5
    /// How far a press may wander and still count as a tap
    /// (zContainer's Constants.tapSlop).
    private let tapSlop: CGFloat = 10.0

    /// How solid the button is set to be (Settings >
    /// Appearance).
    @AppStorage(LCFloatingHomeButtonManager.opacityKey, store: LCUtils.appGroupUserDefault) private var homeButtonOpacity: Double = 1.0

    var body: some View {
        LCHomeButtonGlyph()
            .frame(width: LCFloatingHomeButtonManager.buttonSize, height: LCFloatingHomeButtonManager.buttonSize)
            .lcHomeButtonGlass()
            .contentShape(Circle())
            .scaleEffect(isPressed ? 0.92 : 1.0)
            .animation(.easeInOut(duration: 0.1), value: isPressed)
            // The set opacity while the screen is in use;
            // gone after five untouched seconds, back on
            // the next touch anywhere (the manager watches
            // the app's touches and owns the count).
            .opacity(manager.autoHidden ? 0 : homeButtonOpacity)
            .animation(.easeInOut(duration: 0.3), value: manager.autoHidden)
            .animation(.easeInOut(duration: 0.15), value: homeButtonOpacity)
            .frame(width: LCFloatingHomeButtonManager.frameSize,
                   height: LCFloatingHomeButtonManager.frameSize)
            .simultaneousGesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .onChanged { value in
                        pressChanged(translation: value.translation)
                    }
                    .onEnded { value in
                        pressEnded(translation: value.translation)
                    }
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("lc.settings.floatingButton".loc)
            .accessibilityHint("lc.settings.floatingButton.hint".loc)
            .accessibilityAddTraits(AccessibilityTraits.isButton)
            .accessibilityAction {
                manager.goHome()
            }
            .accessibilityAction(named: Text(verbatim: "lc.settings.floatingButton.closeAll".loc)) {
                manager.closeAllApps()
            }
            .onAppear {
                manager.noteActivity()
            }
            .onDisappear {
                longPressWorkItem?.cancel()
                longPressWorkItem = nil
                isPressed = false
                isDragging = false
            }
    }

    private func pressChanged(translation: CGSize) {
        manager.noteActivity()
        if !isPressed && !isDragging {
            beginPress()
        }
        if hypot(translation.width, translation.height) > tapSlop {
            if !isDragging {
                isDragging = true
                isPressed = false
                longPressWorkItem?.cancel()
                longPressWorkItem = nil
                manager.beginDrag()
            }
            manager.moveDrag(by: translation)
        }
    }

    private func pressEnded(translation: CGSize) {
        longPressWorkItem?.cancel()
        longPressWorkItem = nil
        isPressed = false
        if isDragging {
            isDragging = false
            manager.endDrag()
            manager.noteActivity()
            return
        }
        guard !didLongPress else {
            didLongPress = false
            manager.noteActivity()
            return
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        manager.goHome()
        manager.noteActivity()
    }

    private func beginPress() {
        isPressed = true
        didLongPress = false
        let workItem = DispatchWorkItem { [self] in
            didLongPress = true
            manager.closeAllApps()
        }
        longPressWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + longPressDuration, execute: workItem)
    }
}

/// The rings on the Home button, drawn like
/// AssistiveTouch's: white circles stacked from a faint
/// halo to a bright dot in the middle (zContainer's
/// HomeDesign.homeButtonRings).
struct LCHomeButtonGlyph: View {
    var body: some View {
        ZStack {
            ForEach(Self.rings.indices, id: \.self) { index in
                let ring = Self.rings[index]
                Circle()
                    .fill(Color.white.opacity(ring.opacity))
                    .frame(width: ring.size, height: ring.size)
            }
        }
        .accessibilityHidden(true)
    }

    private static let rings: [(size: Double, opacity: Double)] = [(40, 0.12), (32, 0.22), (24, 0.92)]
}

/// The Home button's glass: dark tinted Liquid Glass on
/// iOS 26 and later, and before that a dark material with
/// a light rim and a soft shadow. It stays dark whatever
/// the appearance, like AssistiveTouch, so the white rings
/// read over any screen.
struct LCHomeButtonGlass: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), SharedModel.isLiquidGlassEnabled {
            content
                .glassEffect(.regular.tint(Self.tint).interactive(), in: .circle)
        } else {
            content
                .background {
                    Circle()
                        .fill(.ultraThinMaterial)
                        .overlay {
                            Circle()
                                .fill(Self.tint)
                        }
                        .overlay {
                            Circle()
                                .strokeBorder(Self.rim, lineWidth: 1)
                        }
                        .shadow(color: .black.opacity(0.2), radius: 8, y: 2)
                        .environment(\.colorScheme, .dark)
                }
        }
    }

    /// zContainer's HomeDesign.homeButtonTint / homeButtonRim.
    private static let tint = Color.black.opacity(0.32)
    private static let rim = Color.white.opacity(0.22)
}

extension View {
    /// Puts the Home button's round glass behind this view.
    func lcHomeButtonGlass() -> some View {
        modifier(LCHomeButtonGlass())
    }
}

/// Watches touches beginning anywhere in the app without
/// taking them, so the floating Home button knows the
/// screen is in use and comes back from its five-second
/// hide on any touch at all. The watch sits on
/// UIWindow.sendEvent, which every touch on this
/// process's own views passes through on its way in. A
/// touch on a multitask guest's content never reaches
/// it — the touch goes straight to the guest's own
/// process, past this process's sendEvent and hit
/// testing — so guest touches arrive over the fixed-name
/// Darwin notification the guest posts instead
/// (DecoratedAppSceneViewController's
/// registerGuestTouchWakeListener, zContainer's bridge).
/// The manager installs both watches the first time the
/// button shows and decides, per touch, whether it
/// counts.
enum LCFloatingHomeButtonTouchMonitor {
    private static var installed = false

    static func install() {
        guard !installed else {
            return
        }
        guard let original = class_getInstanceMethod(UIWindow.self, #selector(UIWindow.sendEvent(_:))),
              let watch = class_getInstanceMethod(UIWindow.self, #selector(UIWindow.lc_sendEventWatchingForFloatingButton(_:))) else {
            // Not marked installed: a later show retries
            // instead of leaving the watch dead for good.
            return
        }
        method_exchangeImplementations(original, watch)
        installed = true
    }
}

extension UIWindow {
    /// sendEvent with the floating button's watch on it: a
    /// touch beginning anywhere is reported, then the event
    /// goes on its way untouched.
    @objc func lc_sendEventWatchingForFloatingButton(_ event: UIEvent) {
        if event.type == .touches,
           let touches = event.allTouches,
           touches.contains(where: { $0.phase == .began }) {
            LCFloatingHomeButtonManager.shared.noteScreenTouch(source: .sendEvent)
        }
        lc_sendEventWatchingForFloatingButton(event)
    }
}

/// The floating button's own window, above the app's
/// window and every cover in it. It never becomes key —
/// a floating window taking key status is what broke
/// guests in the LCDesktop era — and it takes touches only
/// where the button stands: everywhere else the touch
/// falls through to the app beneath, exactly as if the
/// window weren't there.
final class LCFloatingHomeButtonWindow: UIWindow {
    /// The button's hosting view, whose frame is the only
    /// place this window takes touches.
    weak var buttonView: UIView?

    override init(windowScene: UIWindowScene) {
        super.init(windowScene: windowScene)
        frame = windowScene.coordinateSpace.bounds
        // Above the app's and guests' windows (normal
        // level), below system alerts: zContainer's level.
        windowLevel = UIWindow.Level(rawValue: 1000)
        backgroundColor = .clear
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        // Wake observation: this window is the topmost in
        // the scene, so a touch on this process's own
        // views is hit-tested here first. A touch
        // beginning counts as screen activity and brings
        // the button back from its five-second hide —
        // observed only, the touch still falls through
        // untouched (nil below). Touches on a guest's
        // content are never hit-tested here (they go
        // straight to the guest's process); those wake
        // the button over the guest-touch bridge instead.
        let wasAutoHidden = LCFloatingHomeButtonManager.shared.autoHidden
        if let event, event.type == .touches,
           let touches = event.allTouches,
           touches.contains(where: { $0.phase == .began }) {
            LCFloatingHomeButtonManager.shared.noteScreenTouch(source: .hitTest)
        }
        // The touch that wakes the button only wakes it:
        // waking re-enables the button's interaction, and
        // without this the same touch would land on the
        // button and act as a tap.
        guard !wasAutoHidden,
              let buttonView, !buttonView.isHidden, buttonView.isUserInteractionEnabled,
              buttonView.frame.contains(point) else {
            return nil
        }
        return super.hitTest(point, with: event)
    }
}

/// The button window's root: a clear view the button's
/// hosting view stands in. It takes no touches of its own.
final class LCFloatingHomeButtonRootViewController: UIViewController {
    override func loadView() {
        let view = UIView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = true
        self.view = view
    }
}

/// Owns the floating button: its window, its place on the
/// screen, its five-second hide, and what its tap and
/// long press do. Ported from the floating-button parts
/// of zContainer's MultitaskDockManager, against LC's own
/// multitask paths: going home is the dock's
/// minimizeAllWindows, closing an app is the decorated
/// window's own closeWindow.
final class LCFloatingHomeButtonManager: ObservableObject {
    static let shared = LCFloatingHomeButtonManager()

    /// The button's hosting view frame: the circle's frame
    /// with a little room around it for its shadow. Only
    /// the circle takes touches — the view is no bigger
    /// than the button, so the app under it keeps
    /// everything else.
    static let frameSize: CGFloat = 68

    /// The button circle's size (zContainer's
    /// HomeDesign.homeButtonSize).
    static let buttonSize: CGFloat = 52

    /// The appearance setting's defaults keys. The toggle
    /// lives in the standard defaults, where its settings
    /// toggle writes it; the opacity and the button's
    /// resting place in the app group defaults, as in
    /// zContainer.
    static let enabledKey = "LCShowFloatingHomeButton"
    static let opacityKey = "LCFloatingHomeButtonOpacity"
    private static let onRightKey = "LCFloatingHomeButtonOnRight"
    private static let yFractionKey = "LCFloatingHomeButtonY"

    /// Whether the button has hidden itself for want of a
    /// touch: five untouched seconds hide it, a touch
    /// anywhere brings it back. The button's view fades on
    /// this; while it is set the hosting view takes no
    /// touches, so the app under the button's place keeps
    /// them.
    @Published private(set) var autoHidden = false

    private var hostingController: UIHostingController<AnyView>?
    private var buttonWindow: LCFloatingHomeButtonWindow?
    /// The scene the button stands in: LC's main scene,
    /// handed over by LCTabView as it appears.
    private weak var mainScene: UIWindowScene?
    /// Where the button's frame stood when its drag began.
    private var dragStart: CGPoint?
    /// The pending auto-hide.
    private var idleWorkItem: DispatchWorkItem?
    /// Whether touches anywhere on the screen count as
    /// the screen being in use: they do while the button
    /// shows.
    private var touchMonitorActive = false
    /// Whether the guest-touch wake listener has been
    /// registered (once; the registration itself is
    /// dispatch_once'd on the ObjC side too).
    private var guestTouchWakeListenerRegistered = false
    /// The last refresh state written to the wake log, so
    /// the log holds changes, not every refresh.
    private var loggedRefreshState: String?

    /// Where a waking touch was heard: this process's
    /// sendEvent watch, the button window's hit test, or
    /// the guest-touch bridge. Logged on wake, so a
    /// failed wake names the silent net.
    enum WakeSource: String {
        case sendEvent
        case hitTest
        case guest
    }
    /// When the button last went home, so a doubled tap
    /// can't send the windows home twice (zContainer's
    /// goHome guard).
    private var lastGoHomeTime: TimeInterval = 0

    /// How long the screen may go untouched before the
    /// button hides.
    private static let idleDelay: TimeInterval = 5.0

    private init() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(settingsChanged),
            name: UserDefaults.didChangeNotification,
            object: UserDefaults.standard
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(settingsChanged),
            name: UserDefaults.didChangeNotification,
            object: LCUtils.appGroupUserDefault
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(deviceOrientationDidChange),
            name: UIDevice.orientationDidChangeNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(sceneDidActivate(_:)),
            name: UIScene.didActivateNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(sceneDidDisconnect(_:)),
            name: UIScene.didDisconnectNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(guestTouchReceived),
            name: Notification.Name("LCFloatingHomeButtonGuestTouch"),
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    /// Whether the floating button shows: the appearance
    /// setting is on. As in zContainer it then stands
    /// everywhere in this process — over LC's own UI and
    /// over multitask guests alike — so turning it on in
    /// Settings shows it over Settings itself at once.
    var shouldShow: Bool {
        UserDefaults.standard.bool(forKey: Self.enabledKey)
    }

    /// Notes LC's main scene and brings the button up to
    /// date in it. Called by LCTabView as it appears, so
    /// the window is only ever made once a scene exists.
    func attach(to scene: UIWindowScene?) {
        if let scene {
            mainScene = scene
        }
        refresh()
    }

    /// Brings the floating button up to date. The button
    /// lives in its own window above the app's: brought to
    /// the front of the app window it could still end up
    /// under a cover SwiftUI inserts after it. Its own
    /// window is above every cover by construction, takes
    /// touches only on the button's circle, and is shown
    /// and hidden with isHidden alone — it never becomes
    /// key.
    func refresh() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let scene = self.scene else {
                return
            }
            if self.hostingController == nil {
                let controller = UIHostingController(rootView: AnyView(LCFloatingHomeButtonView()))
                controller.view.backgroundColor = .clear
                self.hostingController = controller
            }
            guard let controller = self.hostingController else {
                return
            }
            if self.buttonWindow == nil || self.buttonWindow?.windowScene !== scene {
                let window = LCFloatingHomeButtonWindow(windowScene: scene)
                window.rootViewController = LCFloatingHomeButtonRootViewController()
                window.rootViewController?.view.backgroundColor = .clear
                self.buttonWindow = window
            }
            guard let window = self.buttonWindow,
                  let rootView = window.rootViewController?.view else {
                return
            }
            if controller.view.superview !== rootView {
                controller.view.removeFromSuperview()
                rootView.addSubview(controller.view)
                self.positionButton(animated: false)
            }
            window.buttonView = controller.view
            let shows = self.shouldShow
            window.isHidden = !shows
            controller.view.isHidden = !shows
            self.touchMonitorActive = shows
            let state = "shows=\(shows)"
            if state != self.loggedRefreshState {
                self.loggedRefreshState = state
                self.logFloatWake("refresh \(state)")
            }
            if shows {
                LCFloatingHomeButtonTouchMonitor.install()
                if !self.guestTouchWakeListenerRegistered, #available(iOS 16.0, *) {
                    self.guestTouchWakeListenerRegistered = true
                    let status = DecoratedAppSceneViewController.registerGuestTouchWakeListener()
                    self.logFloatWake("guest wake listener registered status=\(status)")
                }
                // Coming on stage counts as a touch: the
                // button shows, and hides five untouched
                // seconds later.
                self.noteActivity()
            } else {
                self.idleWorkItem?.cancel()
                self.idleWorkItem = nil
                self.autoHidden = false
            }
        }
    }

    /// A touch began somewhere in the app, as a touch
    /// watch reports it: the button shows again and its
    /// five seconds start over, while it is on stage at
    /// all. A wake from the five-second hide is logged
    /// with its source, so the wake chain guest → host →
    /// button can be checked end to end from
    /// Documents/LCFloatWake.log.
    func noteScreenTouch(source: WakeSource) {
        guard touchMonitorActive else {
            return
        }
        if autoHidden {
            logFloatWake("wake source=\(source.rawValue)")
        }
        noteActivity()
    }

    /// A touch began in a multitask guest, as its
    /// fixed-name Darwin notification reports it (the
    /// listener reposts it under this name). Logged by
    /// noteScreenTouch when it wakes the button.
    @objc private func guestTouchReceived() {
        noteScreenTouch(source: .guest)
    }

    /// Appends a line to Documents/LCFloatWake.log: the
    /// floating button's wake chain, for telling a silent
    /// break from the last line written. Best-effort only.
    private func logFloatWake(_ message: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = "\(stamp) \(message)\n"
        guard let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("LCFloatWake.log"),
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

    /// A touch landed somewhere on the screen (or the
    /// button came on stage): the button shows at its set
    /// opacity, and the five-second count starts again.
    func noteActivity() {
        autoHidden = false
        hostingController?.view.isUserInteractionEnabled = true
        idleWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self, self.shouldShow else {
                return
            }
            self.autoHidden = true
            self.hostingController?.view.isUserInteractionEnabled = false
            self.logFloatWake("auto-hide")
        }
        idleWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.idleDelay, execute: workItem)
    }

    /// The button's tap: go home. Every multitask guest
    /// window goes into the dock, as the dock's own
    /// minimize-all button does; a native-window guest
    /// gives the screen back to LC's main scene; and LC
    /// itself returns to the app list. With no guest
    /// running this just returns to the app list.
    func goHome() {
        let now = Date().timeIntervalSince1970
        guard now - lastGoHomeTime > 0.35 else {
            return
        }
        lastGoHomeTime = now
        if #available(iOS 16.0, *) {
            MultitaskDockManager.shared.minimizeAllWindows()
        }
        if #available(iOS 16.1, *), !MultitaskWindowManager.appDict.isEmpty,
           let session = mainScene?.session {
            UIApplication.shared.requestSceneSessionActivation(session, userActivity: nil, options: nil, errorHandler: nil)
        }
        DataManager.shared.model.selectedTab = .apps
    }

    /// The button's long press: every running guest
    /// closes. A virtual-window guest closes through its
    /// decorated window's own closeWindow — the close
    /// button's action, which marks the termination
    /// manual, terminates the guest and takes it out of
    /// the dock. LC's header doesn't expose closeWindow
    /// to Swift, so it is performed by selector, as
    /// zContainer's dock manager calls it directly. A
    /// native-window guest closes by destroying its
    /// scene session, which its window view answers by
    /// terminating the guest.
    func closeAllApps() {
        var closing = 0
        if #available(iOS 16.0, *) {
            let closeWindow = NSSelectorFromString("closeWindow")
            for app in MultitaskDockManager.shared.apps {
                guard let vc = app.view?._viewDelegate() as? DecoratedAppSceneViewController,
                      vc.responds(to: closeWindow) else {
                    continue
                }
                closing += 1
                _ = vc.perform(closeWindow)
            }
        }
        if #available(iOS 16.1, *), !MultitaskWindowManager.appDict.isEmpty, let mainScene {
            for connectedScene in UIApplication.shared.connectedScenes {
                guard connectedScene !== mainScene,
                      connectedScene.session.role == .windowApplication else {
                    continue
                }
                closing += 1
                UIApplication.shared.requestSceneSessionDestruction(connectedScene.session, options: nil) { _ in }
            }
        }
        if closing > 0 {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        }
    }

    /// The button's resting frame: against the side it was
    /// left on, at the height it was left at, inside the
    /// safe area. It starts on the right, two thirds down.
    private func restingFrame(in bounds: CGRect) -> CGRect {
        let defaults = LCUtils.appGroupUserDefault
        let onRight = defaults.object(forKey: Self.onRightKey) as? Bool ?? true
        let yFraction = defaults.object(forKey: Self.yFractionKey) as? Double ?? 0.66
        let size = Self.frameSize
        let insets = mainWindow?.safeAreaInsets ?? .zero
        let x = onRight ? bounds.width - insets.right - size : insets.left
        let minY = insets.top
        let maxY = max(minY, bounds.height - insets.bottom - size)
        let y = min(max(bounds.height * CGFloat(yFraction) - size / 2, minY), maxY)
        return CGRect(x: x, y: y, width: size, height: size)
    }

    private func positionButton(animated: Bool) {
        guard let view = hostingController?.view, let bounds = scene?.coordinateSpace.bounds else {
            return
        }
        // Keep the window itself on the scene's bounds, so
        // the button's frame is always in the same
        // coordinates the resting frame is computed in,
        // rotation included.
        buttonWindow?.frame = bounds
        let frame = restingFrame(in: bounds)
        if animated {
            UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0.3) {
                view.frame = frame
            }
        } else {
            view.frame = frame
        }
    }

    /// The button's drag begins: remember where it stood.
    func beginDrag() {
        dragStart = hostingController?.view.frame.origin
    }

    /// The button follows the finger, kept on screen.
    func moveDrag(by translation: CGSize) {
        guard let view = hostingController?.view,
              let start = dragStart,
              let bounds = scene?.coordinateSpace.bounds else {
            return
        }
        let size = Self.frameSize
        let x = min(max(start.x + translation.width, 0), bounds.width - size)
        let y = min(max(start.y + translation.height, 0), bounds.height - size)
        view.frame.origin = CGPoint(x: x, y: y)
    }

    /// The drag ends: the button settles against the
    /// nearer side at the height it was dropped, and
    /// remembers both.
    func endDrag() {
        guard let view = hostingController?.view, let bounds = scene?.coordinateSpace.bounds else {
            return
        }
        dragStart = nil
        let defaults = LCUtils.appGroupUserDefault
        defaults.set(view.frame.midX > bounds.width / 2, forKey: Self.onRightKey)
        defaults.set(Double(view.frame.midY / max(bounds.height, 1)), forKey: Self.yFractionKey)
        positionButton(animated: true)
    }

    /// The scene the button stands in: LC's main scene as
    /// LCTabView handed it over, or the first window scene
    /// the app has.
    private var scene: UIWindowScene? {
        mainScene ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    }

    /// LC's main window in that scene: the first window
    /// that isn't the button's own.
    private var mainWindow: UIWindow? {
        scene?.windows.first { $0 !== buttonWindow }
    }

    @objc private func settingsChanged() {
        refresh()
    }

    @objc private func deviceOrientationDidChange() {
        DispatchQueue.main.async { [weak self] in
            self?.positionButton(animated: false)
        }
    }

    @objc private func sceneDidActivate(_ notification: Notification) {
        guard let activated = notification.object as? UIWindowScene,
              activated === mainScene else {
            return
        }
        refresh()
        positionButton(animated: false)
    }

    @objc private func sceneDidDisconnect(_ notification: Notification) {
        guard let disconnected = notification.object as? UIWindowScene,
              disconnected === buttonWindow?.windowScene else {
            return
        }
        // The scene is gone and the window with it; the
        // next attach or activation builds a fresh one.
        buttonWindow = nil
        hostingController?.view.removeFromSuperview()
        if disconnected === mainScene {
            mainScene = nil
        }
    }
}
