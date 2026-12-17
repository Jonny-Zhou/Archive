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
/// (Settings of the tab's 显示模式 menu). Every layout
/// launches on tap and keeps the long-press context
/// menu; they differ only in density.
enum LCAppBannerLayout: Equatable {
    /// 列表×1: the full-width banner card.
    case banner
    /// 列表×2: a half-width card.
    case card
    /// 网格×N: icon over name, N across.
    case grid(columns: Int)

    /// The icon's side in points. Grid icons sit at
    /// the home screen's medium size for their column
    /// count.
    var iconSize: CGFloat {
        switch self {
        case .banner: return 60
        case .card: return 46
        case .grid(let columns):
            switch columns {
            case 3: return 68
            case 5: return 52
            default: return 60
            }
        }
    }

    /// The cell's height in points.
    var height: CGFloat {
        switch self {
        case .banner: return LCAppBannerRootView.bannerHeight
        case .card: return 72
        case .grid: return iconSize + 48
        }
    }
}

struct LCAppBanner: UIViewControllerRepresentable {
    var delegate: LCAppBannerDelegate
    var layout: LCAppBannerLayout = .banner

    @ObservedObject var model: LCAppModel

    @AppStorage("dynamicColors", store: LCUtils.appGroupUserDefault) private var dynamicColors = true
    @AppStorage("darkModeIcon", store: LCUtils.appGroupUserDefault) private var darkModeIcon = false
    private let sharedModel = DataManager.shared.model

    init(appModel: LCAppModel, delegate: LCAppBannerDelegate, layout: LCAppBannerLayout = .banner) {
        _model = ObservedObject(wrappedValue: appModel)
        self.delegate = delegate
        self.layout = layout
    }

    func makeUIViewController(context: Context) -> UIViewController {
        let viewController = LCAppBannerViewController(delegate: delegate, config: LCAppBannerConfiguration(model: model, dynamicColors: dynamicColors, darkModeIcon: darkModeIcon, layout: layout))
        return viewController
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {
        guard let viewController = uiViewController as? LCAppBannerViewController else {
            return
        }
        viewController.update(
            model: model,
            dynamicColors: dynamicColors,
            darkModeIcon: darkModeIcon,
            layout: layout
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
