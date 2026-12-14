//
//  HomeButton.swift
//  LiveContainerSwiftUI
//

import SwiftUI

/// zContainer's stand-in for the iPhone's Home button: a round glass button
/// with AssistiveTouch's rings that does what pressing Home does. It looks the
/// same over the wallpaper, over Settings in light or dark mode, and
/// over apps, where TweakLoader draws the same button in UIKit.
struct HomeButton: View {
    /// What pressing it does, which is HomeScreenModel's `goHome()`.
    let action: () -> Void
    /// What a double press does — opens the card switcher — when there are
    /// windows to switch between. It says whether it opened, so a double
    /// press with nothing to switch falls back to a single one. Without
    /// it, a press acts at once.
    var doubleTapAction: (() -> Bool)?

    /// Counts the presses, so each one plays a light tap.
    @State private var presses = 0
    /// A press waiting to see whether a second one follows it.
    @State private var pendingPress: DispatchWorkItem?

    var body: some View {
        Button(action: press) {
            Label {
                Text("zc.home.homeButton".loc)
            } icon: {
                HomeButtonGlyph()
            }
            .labelStyle(.iconOnly)
            .frame(width: HomeDesign.homeButtonSize, height: HomeDesign.homeButtonSize)
            .homeButtonGlass()
            .contentShape(.circle)
        }
        .buttonStyle(HomeButtonPressStyle())
        .sensoryFeedback(.impact(weight: .light), trigger: presses)
        .accessibilityHint("zc.home.homeButtonHint".loc)
        .onDisappear {
            pendingPress?.cancel()
            pendingPress = nil
        }
    }

    private func press() {
        presses += 1
        guard let doubleTapAction else {
            action()
            return
        }
        if pendingPress != nil {
            pendingPress?.cancel()
            pendingPress = nil
            if !doubleTapAction() {
                action()
            }
        } else {
            let workItem = DispatchWorkItem { [self] in
                pendingPress = nil
                action()
            }
            pendingPress = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: workItem)
        }
    }
}
