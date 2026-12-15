//
//  HomeFolderZoom.swift
//  LiveContainerSwiftUI
//

import SwiftUI

/// The icons of an open folder's page showing, while the folder zooms out of
/// its icon or back into it, on the shared zoom (HomeZoomAnimation) every
/// app and screen uses: each icon travels from its small place on the
/// folder's thumbnail to its place on the panel along the frame-leading
/// curve, growing as it goes, its name fading in over the content-fade
/// stretch. Closing plays the same numbers backward, back into the tile.
/// It draws icons only, without their buttons and gestures; the panel's
/// own icons take over in the same places once the folder settles, and
/// hand back to these as it closes.
struct HomeFolderZoom: View {
    /// The icons of the folder's page showing, at most nine.
    let items: [HomeItem]
    /// How many icons the folder's earlier pages hold, so an icon's place
    /// in the folder — and on the thumbnail — is its page's place plus this.
    let pageOffset: Int
    /// How many icons the folder holds, which the thumbnail layout reads.
    let tileIconCount: Int
    /// The folder's icon on screen, where the icons come from and go back to.
    let iconFrame: CGRect
    /// How far the folder's zoom has come, from 0 in its icon to 1 out.
    let progress: CGFloat
    /// Where things go on this screen.
    let metrics: HomeMetrics
    /// Where things go in the open folder.
    let folderMetrics: HomeFolderMetrics

    @Environment(HomeScreenModel.self) private var model
    @Environment(\.prefersDarkAppIcons) private var darkModeIcon
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let p = min(max(progress, 0), 1)
        let q = reduceMotion ? 1 : HomeZoomAnimation.frameProgress(p)
        let contentFade = reduceMotion ? Double(p) : HomeZoomAnimation.fade(
            p, from: HomeZoomAnimation.contentFadeStart, to: HomeZoomAnimation.contentFadeEnd)
        let layout = HomeFolderThumbnailLayout(count: tileIconCount, tileSize: iconFrame.size)

        ZStack(alignment: .topLeading) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                let placement = placement(at: pageOffset + index, in: layout)
                let center = CGPoint(
                    x: HomeZoomAnimation.lerp(placement.center.x, folderMetrics.iconCenter(at: index).x, q),
                    y: HomeZoomAnimation.lerp(placement.center.y, folderMetrics.iconCenter(at: index).y, q)
                )
                VStack(spacing: HomeDesign.labelSpacing) {
                    HomeIconContent(item: item, app: app(for: item), metrics: metrics, showsLabel: false, darkModeIcon: darkModeIcon)
                    HomeIconLabel(title: model.title(of: item))
                        .opacity(contentFade)
                }
                .frame(width: metrics.cellWidth, height: metrics.cellHeight, alignment: .top)
                .scaleEffect(HomeZoomAnimation.lerp(placement.scale, 1, q), anchor: iconAnchor)
                // The icon being dragged keeps its place, empty: its copy is
                // under the finger. One past the thumbnail's overflow grid
                // fades in as the folder opens, and back out as it closes.
                .opacity(item == model.drag?.item ? 0 : placement.opacity + (1 - placement.opacity) * contentFade)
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

    /// Where an icon stands while the folder is closed, on screen: its
    /// place in the thumbnail layout, its scale there, and its opacity —
    /// 0 past the overflow grid, where it waits at the grid's center.
    private func placement(at index: Int, in layout: HomeFolderThumbnailLayout)
        -> (center: CGPoint, scale: CGFloat, opacity: Double) {
        guard index < layout.placements.count else {
            let center = CGPoint(x: iconFrame.minX + layout.overflowCenter.x,
                                 y: iconFrame.minY + layout.overflowCenter.y)
            return (center, iconFrame.width * 0.36 * 0.45 / metrics.iconSize, 0)
        }
        let placement = layout.placements[index]
        return (
            CGPoint(x: iconFrame.minX + placement.center.x, y: iconFrame.minY + placement.center.y),
            placement.size / metrics.iconSize,
            placement.opacity
        )
    }

    private func app(for item: HomeItem) -> LCAppModel? {
        guard case .app(let key) = item else {
            return nil
        }
        return model.apps[key]
    }
}
