//
//  LCAppBanner.swift
//  LiveContainerSwiftUI
//
//  Created by s s on 2024/8/21.
//

import Foundation
import SwiftUI
import UIKit

protocol LCAppBannerDelegate {
    func removeApp(app: LCAppModel)
    func installMdm(data: Data)
    func openNavigationView(view: AnyView)
    func promptForGeneratedIconStyle() async -> GeneratedIconStyle?
}

/// How an app cell is laid out on the Apps tab
/// (the tab's 显示模式 menu). Both layouts launch on
/// tap and keep the long-press context menu; they
/// differ only in presentation.
enum LCAppBannerLayout: Equatable {
    /// 列表模式: a half-width card, icon left with
    /// name/version/size beside it.
    case card
    /// 网格模式: icon over name, four across, like
    /// the home screen.
    case grid

    /// The icon's side in points. The grid icon sits
    /// at the home screen's size for four across.
    var iconSize: CGFloat {
        switch self {
        case .card: return 46
        case .grid: return 60
        }
    }

    /// The cell's height in points.
    var height: CGFloat {
        switch self {
        case .card: return 72
        case .grid: return iconSize + 48
        }
    }
}

struct LCAppBanner: UIViewControllerRepresentable {
    var delegate: LCAppBannerDelegate
    var layout: LCAppBannerLayout = .grid

    @ObservedObject var model: LCAppModel

    @AppStorage("dynamicColors", store: LCUtils.appGroupUserDefault) private var dynamicColors = true
    @AppStorage("iconFollowSystem", store: LCUtils.appGroupUserDefault) private var iconFollowSystem = true
    @AppStorage("darkModeIcon", store: LCUtils.appGroupUserDefault) private var darkModeIcon = false
    @AppStorage(SharedModel.updateBadgesEnabledKey) private var updateBadgesEnabled = true
    @Environment(\.colorScheme) private var colorScheme
    /// Observed (not just held) so a fresh update判定
    /// re-runs updateUIViewController and the icon
    /// badge appears/disappears live; the view
    /// controller's render fingerprint still skips
    /// cells whose badge state did not move.
    @ObservedObject private var sharedModel = DataManager.shared.model

    /// 软件更新提醒： this guest has an available
    /// update per the sources view's deduplicated
    ///判定. The toggle gates this badge (and the
    /// desktop one); the 更新 segment count badge
    /// is not gated.
    private var hasUpdate: Bool {
        updateBadgesEnabled
            && sharedModel.updatableBundleIDs.contains(model.bundleIdentifier.lowercased())
    }

    /// Which icon variant to show. Follow-system
    /// on: the variant matching the current
    /// appearance. Off: the manual dark toggle
    /// (on = always dark, off = always light).
    /// Appearance and toggle changes re-run
    /// update, and the cell fingerprint carries
    /// the effective variant, so icons switch
    /// immediately.
    private var effectiveDarkModeIcon: Bool {
        iconFollowSystem ? colorScheme == .dark : darkModeIcon
    }

    init(appModel: LCAppModel, delegate: LCAppBannerDelegate, layout: LCAppBannerLayout = .grid) {
        _model = ObservedObject(wrappedValue: appModel)
        self.delegate = delegate
        self.layout = layout
    }

    func makeUIViewController(context: Context) -> UIViewController {
        let viewController = LCAppBannerViewController(delegate: delegate, config: LCAppBannerConfiguration(model: model, dynamicColors: dynamicColors, darkModeIcon: effectiveDarkModeIcon, layout: layout, hasUpdate: hasUpdate))
        return viewController
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {
        guard let viewController = uiViewController as? LCAppBannerViewController else {
            return
        }
        viewController.update(
            model: model,
            dynamicColors: dynamicColors,
            darkModeIcon: effectiveDarkModeIcon,
            layout: layout,
            hasUpdate: hasUpdate
        )
    }

    @available(iOS 16.0, *)
    func sizeThatFits(_ proposal: ProposedViewSize, uiViewController: UIViewController, context: Context) -> CGSize? {
        guard let width = proposal.width else {
            return nil
        }
        return CGSize(width: width, height: layout.height)
    }
}
