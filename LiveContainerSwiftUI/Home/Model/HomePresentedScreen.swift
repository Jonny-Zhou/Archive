//
//  HomePresentedScreen.swift
//  LiveContainerSwiftUI
//

import Foundation
import SwiftUI

extension Transaction {
    /// A transaction that changes state without animating: the cover
    /// presenting a screen over the Home Screen comes and goes with
    /// it, while the screen's own zoom does the moving.
    static var noAnimation: Transaction {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        return transaction
    }
}

/// A screen that opens over the Home Screen the way an app opens: zooming out
/// of the icon it belongs to.
enum HomePresentedScreen: Identifiable {
    /// zContainer's Settings, on its list or pushed to the deep link's page.
    case settings(SettingsDeepLink?)
    /// zContainer's Sources.
    case sources
    /// One app's settings.
    case appSettings(LCAppModel)

    var id: String {
        sourceItem?.id ?? "appSettings"
    }

    /// The icon the screen zooms out of: Settings, Sources, or the app's icon.
    var sourceItem: HomeItem? {
        switch self {
        case .settings:
            .settings
        case .sources:
            .sources
        case .appSettings(let app):
            app.homeKey.map(HomeItem.app)
        }
    }
}
