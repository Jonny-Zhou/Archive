//
//  FloatingHomeButton.swift
//  LiveContainer
//
//  The floating Home button over multitask apps, for the
//  「App 内主屏幕按钮」 appearance setting. TweakLoader draws
//  its own button inside single-task guests; a multitask guest
//  lives in the LiveProcess extension, whose windows can't
//  cover zContainer's, so the button for multitask lives here
//  in the host layer instead: a small round glass button in
//  its own hosting view above the windows, doing what the
//  dock's Home button does — a tap goes home, a double tap
//  opens the card switcher, a long press closes every app.
//  It drags to either side of the screen and stays where it
//  was left, fading while untouched, as TweakLoader's does.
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
    /// The button's fade while untouched.
    @State private var idleOpacity = 1.0
    /// The pending fade to idle.
    @State private var idleWorkItem: DispatchWorkItem?

    /// How long a press takes to count as a long one.
    private let longPressDuration: TimeInterval = 0.5
    /// How long a tap waits for a second tap to make it a
    /// double one.
    private let doubleTapWindow: TimeInterval = 0.3
    /// How long the button stays bright after a touch.
    private let idleDelay: TimeInterval = 3.0

    var body: some View {
        HomeButtonGlyph()
            .frame(width: HomeDesign.homeButtonSize, height: HomeDesign.homeButtonSize)
            .homeButtonGlass()
            .contentShape(.circle)
            .scaleEffect(isPressed ? 0.92 : 1.0)
            .animation(.easeInOut(duration: 0.1), value: isPressed)
            .opacity(idleOpacity)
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
                dockManager.goHome()
            }
            .accessibilityAction(named: Text(verbatim: "zc.multitask.appSwitcher".loc)) {
                dockManager.openTaskSwitcher()
            }
            .accessibilityAction(named: Text(verbatim: "zc.multitask.closeAllApps".loc)) {
                dockManager.closeAllApps()
            }
            .onAppear {
                scheduleIdleFade()
            }
            .onDisappear {
                longPressWorkItem?.cancel()
                longPressWorkItem = nil
                pendingTapWorkItem?.cancel()
                pendingTapWorkItem = nil
                idleWorkItem?.cancel()
                idleWorkItem = nil
                isPressed = false
                isDragging = false
            }
    }

    private func pressChanged(translation: CGSize) {
        wake()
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
            scheduleIdleFade()
            return
        }
        guard !didLongPress else {
            didLongPress = false
            scheduleIdleFade()
            return
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        // The second tap of a pair opens the switcher; the
        // first waits a moment to see whether it is one of a
        // pair, and goes home when no second tap comes. With
        // the switcher up, a tap goes home.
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
        scheduleIdleFade()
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

    /// Brings the button back to full strength while a finger
    /// is on it.
    private func wake() {
        idleWorkItem?.cancel()
        idleWorkItem = nil
        if idleOpacity != 1 {
            withAnimation(.easeInOut(duration: 0.15)) {
                idleOpacity = 1
            }
        }
    }

    /// Fades the button to a whisper after a few untouched
    /// seconds, as TweakLoader's does.
    private func scheduleIdleFade() {
        idleWorkItem?.cancel()
        let workItem = DispatchWorkItem { [self] in
            withAnimation(.easeInOut(duration: 0.4)) {
                idleOpacity = 0.4
            }
        }
        idleWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + idleDelay, execute: workItem)
    }
}
