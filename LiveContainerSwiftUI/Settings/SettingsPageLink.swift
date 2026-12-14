//
//  SettingsPageLink.swift
//  LiveContainerSwiftUI
//

import SwiftUI

/// A row of Settings that opens one of its pages. It links by value: on
/// iPhone the value joins the stack's path, which SettingsView resolves to
/// the page, so Settings can also open already pushed to a page (the
/// Settings icon's long-press menu jumps that way). On iPad, where the list
/// is the sidebar of a split view, the value picks the page instead, and
/// the split view shows it in the detail column.
struct SettingsPageLink<Label: View>: View {
    /// The page the row opens.
    let page: SettingsPage
    @ViewBuilder let label: Label

    var body: some View {
        NavigationLink(value: page) {
            label
        }
    }
}
