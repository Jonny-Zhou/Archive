//
//  SettingsView.swift
//  LiveContainerSwiftUI
//

import SwiftUI

/// zContainer's Settings, opened from the Settings icon on the Home Screen
/// and laid out like the Settings app: a large "Settings" title over a
/// grouped list, with Zeus at the top where the Apple Account sits. On iPad
/// the list is a sidebar with the page picked in it beside it, as in the
/// iPad's Settings app (SettingsSplitView).
///
/// Settings' own pages link by value, resolved here, so Settings can open
/// already pushed to a page: the Settings icon's long-press menu jumps to
/// Wallpaper, and to Advanced's Tweaks, that way. The LiveContainer pages
/// Settings reuses (About, Storage, the app settings and the rest) push
/// theirs with NavigationLink's destination form, which sits under the
/// value-pushed pages without joining the path.
struct SettingsView: View {
    /// The page Settings opens on, past its list, when the Settings icon's
    /// long-press menu sent it there.
    var deepLink: SettingsDeepLink?

    /// The certificate and setup state the pages share.
    @State private var connection = ZeusConnection()
    /// The pages pushed over the list on iPhone, starting at the deep
    /// link's.
    @State private var path: [SettingsPage]

    init(deepLink: SettingsDeepLink? = nil) {
        self.deepLink = deepLink
        _path = State(initialValue: deepLink?.path ?? [])
    }

    var body: some View {
        Group {
            // SharedModel.isPhone never changes while zContainer runs, so
            // Settings never switches between the two layouts.
            if SharedModel.isPhone {
                NavigationStack(path: $path) {
                    SettingsRootList()
                        .navigationTitle("lc.tabView.settings".loc)
                        .navigationDestination(for: SettingsPage.self) { page in
                            SettingsPageView(page: page)
                        }
                }
            } else {
                SettingsSplitView(deepLink: deepLink)
            }
        }
        .environment(connection)
    }
}

/// Where Settings opens past its list, as the Settings icon's long-press
/// menu asks: a page of its own, or Advanced's Tweaks page under it.
struct SettingsDeepLink: Equatable {
    /// The page to open on.
    var page: SettingsPage?
    /// Whether to go on into Advanced's Tweaks page.
    var opensTweaks = false

    /// The pages pushed over the list to get there.
    var path: [SettingsPage] {
        if opensTweaks {
            [.advanced, .tweaks]
        } else if let page {
            [page]
        } else {
            []
        }
    }
}
