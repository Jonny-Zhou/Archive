//
//  HomeFolderZoom.swift
//  LiveContainerSwiftUI
//

import SwiftUI

/// The icons of an open folder's page showing, while the folder zooms out of
/// its icon or back into it, as on iOS: each grows from its small place on
/// the folder's icon to its place on the panel, or shrinks back, and its name
/// fades in or out. It draws icons only, without their buttons and gestures;
/// the panel's own icons take over in the same places once the folder is
/// out, and hand back to these as it closes.
struct HomeFolderZoom: View {
    /// The icons of the folder's page showing, at most nine.
    let items: [HomeItem]
    /// The folder's icon on screen, where the icons come from and go back to.
    let iconFrame: CGRect
    /// How many places the folder takes, which says where its icons sit
    /// while it's closed: small, three by three on its icon, or at full
    /// size in its tile.
    var folderSize: HomeFolderSize = .oneByOne
    /// How many icons the closed tile shows, so the zoom's small icons
    /// stand where the tile's block puts them.
    var tileIconCount = 0
    /// The metrics of the page the folder sits on, whose spacing its tile's
    /// icons keep. The screen's own where a page has no others.
    var tileMetrics: HomeMetrics?
    /// Whether the icons are out on the panel, rather than small on the icon.
    let isOut: Bool
    /// Where things go on this screen.
    let metrics: HomeMetrics
    /// Where things go in the open folder.
    let folderMetrics: HomeFolderMetrics

    @Environment(HomeScreenModel.self) private var model
    @Environment(\.prefersDarkAppIcons) private var darkModeIcon

    var body: some View {
        let mini = HomeDesign.folderMini(iconSize: iconFrame.width).size
        let miniScale = mini / metrics.iconSize

        ZStack(alignment: .topLeading) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                let center = isOut ? folderMetrics.iconCenter(at: index) : miniCenter(at: index, mini: mini)
                VStack(spacing: HomeDesign.labelSpacing) {
                    HomeIconContent(item: item, app: app(for: item), metrics: metrics, showsLabel: false, darkModeIcon: darkModeIcon)
                    HomeIconLabel(title: model.title(of: item))
                        .opacity(isOut ? 1 : 0)
                }
                .frame(width: metrics.cellWidth, height: metrics.cellHeight, alignment: .top)
                .scaleEffect(isOut ? 1 : closedScale(at: index, miniScale: miniScale), anchor: iconAnchor)
                // The icon being dragged keeps its place, empty: its copy is
                // under the finger.
                .opacity(item == model.drag?.item ? 0 : 1)
                // Laid out like an icon with its name, so its center sits below
                // the icon's, as the panel's icons do.
                .position(x: center.x, y: center.y - metrics.iconSize / 2 + metrics.cellHeight / 2)
            }
        }
        .frame(width: metrics.size.width, height: metrics.size.height, alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The icon's center in its view, which it grows and shrinks around.
    private var iconAnchor: UnitPoint {
        UnitPoint(x: 0.5, y: metrics.iconSize / 2 / metrics.cellHeight)
    }

    /// The center of a small icon on the folder's icon, on screen: three by
    /// three, centered on the icon, as HomeFolderIcon draws them. A big
    /// folder's icons sit in its tile one to a slot, as HomeFolderTile
    /// draws them; one past the tile's slots comes out of the last slot's
    /// fanned stack, at its place in the fan, where the closed tile
    /// gathers it.
    private func miniCenter(at index: Int, mini: Double) -> CGPoint {
        if folderSize != .oneByOne {
            let span = folderSize.span
            let layout = HomeFolderTile.iconLayout(tileSize: iconFrame.size, span: span, count: tileIconCount, metrics: tileMetrics ?? metrics)
            let center: CGPoint
            if index < layout.centers.count {
                center = layout.centers[index]
            } else if let overflowCenter = layout.overflowCenter {
                let fan = HomeFolderTile.fanPlacement(
                    index: index - layout.centers.count,
                    count: min(tileIconCount - layout.centers.count, 3),
                    side: layout.side
                )
                center = CGPoint(x: overflowCenter.x + fan.offset.width, y: overflowCenter.y + fan.offset.height)
            } else {
                return CGPoint(x: iconFrame.midX, y: iconFrame.midY)
            }
            return CGPoint(x: iconFrame.minX + center.x, y: iconFrame.minY + center.y)
        }
        let gap = HomeDesign.folderMini(iconSize: iconFrame.width).gap
        let columns = HomeFolderMetrics.columns
        let grid = Double(columns) * mini + Double(columns - 1) * gap
        let inset = (iconFrame.width - grid) / 2
        let column = Double(index % columns)
        let row = Double(index / columns)
        return CGPoint(
            x: iconFrame.minX + inset + mini / 2 + column * (mini + gap),
            y: iconFrame.minY + inset + mini / 2 + row * (mini + gap)
        )
    }

    /// How big an icon shows while the folder is closed: small on a folder
    /// of one place, and in a big folder's tile at the tile's icon size,
    /// or at its fanned-stack size for one the tile has no slot of its
    /// own for.
    private func closedScale(at index: Int, miniScale: Double) -> Double {
        guard folderSize != .oneByOne else {
            return miniScale
        }
        let tileMetrics = tileMetrics ?? metrics
        let layout = HomeFolderTile.iconLayout(tileSize: iconFrame.size, span: folderSize.span, count: tileIconCount, metrics: tileMetrics)
        guard index < layout.centers.count else {
            let fan = HomeFolderTile.fanPlacement(
                index: index - layout.centers.count,
                count: min(tileIconCount - layout.centers.count, 3),
                side: layout.side
            )
            return layout.side * 0.72 * fan.scale / metrics.iconSize
        }
        return layout.side / metrics.iconSize
    }

    private func app(for item: HomeItem) -> LCAppModel? {
        guard case .app(let key) = item else {
            return nil
        }
        return model.apps[key]
    }
}
