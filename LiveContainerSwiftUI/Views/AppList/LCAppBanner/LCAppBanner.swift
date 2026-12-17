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

/// App-tab grid icon size （设置 → 界面 → 图标大小）.
/// 中 is the iOS home-screen icon size for the
/// running device's width class — the same table
/// LCDesktop's desktop uses, so the App tab and
/// the desktop match exactly. 大 is 中 × 1.15,
/// 小 is 中 × 0.87; badges and labels scale with
/// the icon. Default 中.
enum LCAppIconSizeSetting: String, CaseIterable {
    case large
    case medium
    case small

    static let storageKey = "LCAppIconSize"

    static var current: LCAppIconSizeSetting {
        LCAppIconSizeSetting(rawValue: LCUtils.appGroupUserDefault.string(forKey: storageKey) ?? "") ?? .medium
    }

    /// The iOS home-screen icon size （中） for the
    /// current window size: LCDesktop's phone
    /// table (nearest width class, scaled by the
    /// tighter of the across/down ratios), with
    /// its iPad fallback. Portrait-normalized, so
    /// landscape keeps the portrait size.
    static var mediumIconSize: CGFloat {
        mediumIconSize(for: currentWindowSize)
    }

    static var currentWindowSize: CGSize {
        let keyWindow = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }
        return keyWindow?.bounds.size ?? UIScreen.main.bounds.size
    }

    static func mediumIconSize(for size: CGSize) -> CGFloat {
        if size.width > 700 {
            return min(68, (size.width - 40) / 6 * 0.8)
        }
        // (width, height, iconSize) — LCDesktop's
        // HomePhoneLayout table.
        let table: [(CGFloat, CGFloat, CGFloat)] = [
            (375, 667, 60), (375, 812, 64), (390, 844, 64),
            (393, 852, 64), (402, 874, 64), (414, 896, 64),
            (420, 912, 68), (428, 926, 68), (430, 932, 68),
            (440, 956, 68)
        ]
        let w = min(size.width, size.height)
        let h = max(size.width, size.height)
        var best = table[0]
        var bestDiff = CGFloat.greatestFiniteMagnitude
        for entry in table {
            if abs(entry.0 - w) < 0.5 && abs(entry.1 - h) < 0.5 {
                return entry.2
            }
            let diff = abs(entry.0 - w)
            if diff < bestDiff {
                bestDiff = diff
                best = entry
            }
        }
        return best.2 * min(w / best.0, h / best.1)
    }

    var gridIconSize: CGFloat {
        switch self {
        case .large: return Self.mediumIconSize * 1.15
        case .medium: return Self.mediumIconSize
        case .small: return Self.mediumIconSize * 0.87
        }
    }

    /// Proportional scale of an icon against 中：
    /// badge and label metrics multiply by it.
    static func scale(forIconSize iconSize: CGFloat) -> CGFloat {
        iconSize / mediumIconSize
    }

    // MARK: Update badge (pixel-measured 1:1
    // against the iOS home screen at 中， shared
    // with LCDesktop 1.0.41): 26.4pt tall,
    // 16.3pt regular digits, overhang 11.3pt
    // right / 11.6pt top past the icon corner,
    // red #FF383D. All values scale with the
    // icon tier.
    static let badgeHeightAtMedium: CGFloat = 26.4
    static let badgeFontSizeAtMedium: CGFloat = 16.3
    static let badgeOverhangRightAtMedium: CGFloat = 11.3
    static let badgeOverhangTopAtMedium: CGFloat = 11.6
    static let badgeHPaddingAtMedium: CGFloat = 6.8
    static let badgeColor = UIColor(red: 1, green: 56 / 255, blue: 61 / 255, alpha: 1)

    static func badgeHeight(forIconSize iconSize: CGFloat) -> CGFloat {
        badgeHeightAtMedium * scale(forIconSize: iconSize)
    }

    static func badgeFontSize(forIconSize iconSize: CGFloat) -> CGFloat {
        badgeFontSizeAtMedium * scale(forIconSize: iconSize)
    }

    static func badgeOverhangRight(forIconSize iconSize: CGFloat) -> CGFloat {
        badgeOverhangRightAtMedium * scale(forIconSize: iconSize)
    }

    static func badgeOverhangTop(forIconSize iconSize: CGFloat) -> CGFloat {
        badgeOverhangTopAtMedium * scale(forIconSize: iconSize)
    }

    /// Grid column spacing (points).
    static let gridSpacing: CGFloat = 8

    /// Columns for the grid at the current icon
    /// size: as many as fit while every cell stays
    /// wide enough for the icon plus the badge's
    /// right overhang on both sides, so the badge
    /// never crosses the cell edge (it would clip
    /// in the long-press preview snapshot). Clamped
    /// to 3...6 like the home screen's range.
    static func gridColumnCount(availableWidth: CGFloat) -> Int {
        let iconSize = current.gridIconSize
        let minCellWidth = iconSize + 2 * badgeOverhangRight(forIconSize: iconSize)
        let count = Int((availableWidth + gridSpacing) / (minCellWidth + gridSpacing))
        return min(6, max(3, count))
    }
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

    /// The icon's side in points. The grid icon
    /// follows the 图标大小 setting; the card icon
    /// is fixed.
    var iconSize: CGFloat {
        switch self {
        case .card: return 46
        case .grid: return LCAppIconSizeSetting.current.gridIconSize
        }
    }

    /// Headroom above the grid icon: the update
    /// badge's top overhang, so the badge is never
    /// clipped by the cell (or the row above).
    var gridHeadroom: CGFloat {
        ceil(LCAppIconSizeSetting.badgeOverhangTop(forIconSize: iconSize))
    }

    /// The cell's height in points: headroom,
    /// icon, scaled label gap and two label lines,
    /// and the mini-badge row.
    var height: CGFloat {
        switch self {
        case .card: return 72
        case .grid:
            let scale = LCAppIconSizeSetting.scale(forIconSize: iconSize)
            // name (two lines) + version line + the
            // mini-badge row
            return gridHeadroom + iconSize + 5 * scale + ceil(28.6 * scale) + 1 + ceil(12 * scale) + 19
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
    @AppStorage(LCAppIconSizeSetting.storageKey, store: LCUtils.appGroupUserDefault) private var iconSizeRawValue = LCAppIconSizeSetting.medium.rawValue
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
