//
//  FloatingHomeButton.swift
//  LiveContainer
//
//  The floating Home button, for the 「屏幕悬浮按钮」 appearance
//  setting. TweakLoader draws its own button inside
//  single-task guests; a multitask guest lives in the
//  LiveProcess extension, whose windows can't cover
//  zContainer's, so the button for multitask lives here in the
//  host layer instead: a small round glass button in its own
//  hosting view on the window, above the windows, the built-in
//  screens and the Home Screen alike, doing what pressing Home
//  does wherever it stands — a tap goes home (the windows into
//  the dock over a guest, the built-in closed over Settings or
//  Sources, folder/search/edit closed and then the first page
//  on the Home Screen), a double tap opens the card switcher,
//  a long press closes every app. It drags to either side of
//  the screen and stays where it was left. Its opacity is set
//  in Settings > Appearance, and five untouched seconds hide
//  it until the next touch anywhere on the screen (2.0.0.40;
//  the Home Screen and the built-ins gained it in 2.0.0.42).
//

import SwiftUI
import UIKit

/// The floating button itself: zContainer's Home button glyph
/// on its round glass, at the size the Home Screen's button
/// has. Only the circle takes touches; the hosting view is
/// the circle's frame, so everything around it reaches the
/// app under it.
struct FloatingHomeButtonView: View {
    @EnvironmentObject private var dockManager: MultitaskDockManager

    /// Whether a finger is on the button now.
    @State private var isPressed = false
    /// Whether the press turned into a drag of the button.
    @State private var isDragging = false
    /// Whether the long press already closed the apps, so
    /// lifting the finger isn't taken for a tap.
    @State private var didLongPress = false
    /// The pending long press.
    @State private var longPressWorkItem: DispatchWorkItem?
    /// A tap waiting to see whether a second one follows it,
    /// as a phone's home button waits before it acts on a
    /// single press.
    @State private var pendingTapWorkItem: DispatchWorkItem?
    /// How long a press takes to count as a long one.
    private let longPressDuration: TimeInterval = 0.5
    /// How long a tap waits for a second tap to make it a
    /// double one.
    private let doubleTapWindow: TimeInterval = 0.3

    /// How solid the button is set to be, as the quick
    /// bar's opacity sets the bar's (Settings > Appearance).
    @AppStorage("ZCHomeButtonOpacity", store: LCUtils.appGroupUserDefault) private var homeButtonOpacity: Double = 1.0

    var body: some View {
        HomeButtonGlyph()
            .frame(width: HomeDesign.homeButtonSize, height: HomeDesign.homeButtonSize)
            .homeButtonGlass()
            .contentShape(.circle)
            .scaleEffect(isPressed ? 0.92 : 1.0)
            .animation(.easeInOut(duration: 0.1), value: isPressed)
            // The set opacity while the screen is in use;
            // gone after five untouched seconds, back on
            // the next touch anywhere (the dock manager
            // watches the app's touches and owns the
            // count).
            .opacity(dockManager.floatingHomeButtonAutoHidden ? 0 : homeButtonOpacity)
            .animation(.easeInOut(duration: 0.3), value: dockManager.floatingHomeButtonAutoHidden)
            .animation(.easeInOut(duration: 0.15), value: homeButtonOpacity)
            .frame(width: MultitaskDockManager.floatingHomeButtonFrameSize,
                   height: MultitaskDockManager.floatingHomeButtonFrameSize)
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
            .accessibilityLabel("zc.home.homeButton".loc)
            .accessibilityHint("zc.home.homeButtonHint".loc)
            .accessibilityAddTraits(AccessibilityTraits.isButton)
            .accessibilityAction {
                dockManager.floatingButtonGoHome()
            }
            .accessibilityAction(named: Text(verbatim: "zc.multitask.appSwitcher".loc)) {
                dockManager.floatingButtonOpenSwitcher()
            }
            .accessibilityAction(named: Text(verbatim: "zc.multitask.closeAllApps".loc)) {
                dockManager.closeAllApps()
            }
            .onAppear {
                dockManager.noteFloatingHomeButtonActivity()
            }
            .onDisappear {
                longPressWorkItem?.cancel()
                longPressWorkItem = nil
                pendingTapWorkItem?.cancel()
                pendingTapWorkItem = nil
                isPressed = false
                isDragging = false
            }
    }

    private func pressChanged(translation: CGSize) {
        dockManager.noteFloatingHomeButtonActivity()
        if !isPressed && !isDragging {
            beginPress()
        }
        if hypot(translation.width, translation.height) > MultitaskDockManager.Constants.tapSlop {
            if !isDragging {
                isDragging = true
                isPressed = false
                longPressWorkItem?.cancel()
                longPressWorkItem = nil
                dockManager.beginFloatingHomeButtonDrag()
            }
            dockManager.moveFloatingHomeButton(by: translation)
        }
    }

    private func pressEnded(translation: CGSize) {
        longPressWorkItem?.cancel()
        longPressWorkItem = nil
        isPressed = false
        if isDragging {
            isDragging = false
            dockManager.endFloatingHomeButtonDrag()
            dockManager.noteFloatingHomeButtonActivity()
            return
        }
        guard !didLongPress else {
            didLongPress = false
            dockManager.noteFloatingHomeButtonActivity()
            return
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        // The second tap of a pair opens the switcher; the
        // first waits a moment to see whether it is one of a
        // pair, and goes home when no second tap comes. With
        // the switcher up, a tap goes home. Going home is
        // whatever Home means where the button stands — over a
        // guest, over a built-in screen, or on the Home Screen
        // (the dock manager knows).
        if dockManager.isTaskSwitcherOpen {
            pendingTapWorkItem?.cancel()
            pendingTapWorkItem = nil
            dockManager.floatingButtonGoHome()
        } else if pendingTapWorkItem != nil {
            pendingTapWorkItem?.cancel()
            pendingTapWorkItem = nil
            if !dockManager.floatingButtonOpenSwitcher() {
                dockManager.floatingButtonGoHome()
            }
        } else {
            let workItem = DispatchWorkItem { [self] in
                pendingTapWorkItem = nil
                dockManager.floatingButtonGoHome()
            }
            pendingTapWorkItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + doubleTapWindow, execute: workItem)
        }
        dockManager.noteFloatingHomeButtonActivity()
    }

    private func beginPress() {
        isPressed = true
        didLongPress = false
        let workItem = DispatchWorkItem { [self] in
            didLongPress = true
            pendingTapWorkItem?.cancel()
            pendingTapWorkItem = nil
            dockManager.closeAllApps()
        }
        longPressWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + longPressDuration, execute: workItem)
    }
}

/// Watches touches beginning anywhere in the app without
/// taking them, so the floating Home button knows the screen
/// is in use and comes back from its five-second hide on any
/// touch at all. The watch sits on UIWindow.sendEvent, which
/// every touch passes through on its way into the app — a
/// gesture recognizer on the window, as this was before,
/// never saw touches on a multitask guest's content: those
/// are delivered to the guest's scene and don't reach
/// recognizers in this process, so only touches on this
/// process's own views brought the button back. The dock
/// manager installs the watch the first time the button shows
/// and decides, per touch, whether it counts.
enum FloatingHomeButtonTouchMonitor {
    private static var installed = false

    static func install() {
        guard !installed else {
            return
        }
        installed = true
        guard let original = class_getInstanceMethod(UIWindow.self, #selector(UIWindow.sendEvent(_:))),
              let watch = class_getInstanceMethod(UIWindow.self, #selector(UIWindow.zc_sendEventWatchingForFloatingButton(_:))) else {
            return
        }
        method_exchangeImplementations(original, watch)
    }
}

extension UIWindow {
    /// sendEvent with the floating button's watch on it: a touch
    /// beginning anywhere is reported, then the event goes on
    /// its way untouched.
    @objc func zc_sendEventWatchingForFloatingButton(_ event: UIEvent) {
        if event.type == .touches,
           let touches = event.allTouches,
           touches.contains(where: { $0.phase == .began }) {
            MultitaskDockManager.noteFloatingButtonScreenTouch()
        }
        zc_sendEventWatchingForFloatingButton(event)
    }
}

/// The floating button's own window, above the app's window
/// and every cover in it (2.0.0.44). It never becomes key, and
/// it takes touches only where the button stands: everywhere
/// else the touch falls through to the app beneath, exactly as
/// if the window weren't there.
final class FloatingHomeButtonWindow: UIWindow {
    /// The button's hosting view, whose frame is the only
    /// place this window takes touches.
    weak var buttonView: UIView?

    override init(windowScene: UIWindowScene) {
        super.init(windowScene: windowScene)
        frame = windowScene.coordinateSpace.bounds
        windowLevel = UIWindow.Level(rawValue: 1000)
        backgroundColor = .clear
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let buttonView, !buttonView.isHidden, buttonView.isUserInteractionEnabled,
              buttonView.frame.contains(point) else {
            return nil
        }
        return super.hitTest(point, with: event)
    }
}

/// The button window's root: a clear view the button's hosting
/// view stands in. It takes no touches of its own.
final class FloatingHomeButtonRootViewController: UIViewController {
    override func loadView() {
        let view = UIView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = true
        self.view = view
    }
}
