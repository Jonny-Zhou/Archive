//
//  HomeStatusBarVisibility.swift
//  LiveContainerSwiftUI
//

import SwiftUI

/// Hides the status bar while edit mode's buttons take its place.
/// `statusBarHidden` is used on every version: the iOS 27
/// `toolbarVisibility(_:for: .statusBar)` placement does nothing outside a
/// toolbar-owning hierarchy, and the Home Screen has none, so on iOS 27
/// the status bar stayed over edit mode's buttons.
struct HomeStatusBarVisibility: ViewModifier {
    /// Whether the status bar is hidden.
    let isHidden: Bool

    func body(content: Content) -> some View {
        content.statusBarHidden(isHidden)
    }
}

extension View {
    /// Hides the status bar while `isHidden` is true.
    func homeStatusBarHidden(_ isHidden: Bool) -> some View {
        modifier(HomeStatusBarVisibility(isHidden: isHidden))
    }
}
