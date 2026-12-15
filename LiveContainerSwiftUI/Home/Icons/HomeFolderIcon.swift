//
//  HomeFolderIcon.swift
//  LiveContainerSwiftUI
//

import SwiftUI

/// Where a folder's small icons stand on its one-place tile, computed
/// purely from the tile's size and how many icons the folder holds: the
/// first four in a two-by-two grid, and past four the fourth place gathers
/// the next icons in its own two-by-two grid, so a full tile says there is
/// more inside. One layout, drawn by the folder's icon and read by the
/// folder zoom for its closed state, so the two cannot drift apart. It
/// depends on nothing that changes frame to frame — the tile is one place
/// and one size — so the small icons never jitter, vanish or jump.
struct HomeFolderThumbnailLayout {
    /// One small icon's place: its center in the tile, its size, and its
    /// opacity (0 for icons past the overflow grid, which the folder zoom
    /// fades in as it opens).
    struct Placement {
        let center: CGPoint
        let size: CGFloat
        let opacity: Double
    }

    /// Every icon's placement, in folder order.
    let placements: [Placement]
    /// The overflow grid's center — the fourth place — where icons past
    /// the grid wait.
    let overflowCenter: CGPoint

    init(count: Int, tileSize: CGSize) {
        let side = max(min(tileSize.width, tileSize.height), 1)
        let mini = side * 0.36
        let gap = side * 0.06
        let start = (side - (mini * 2 + gap)) / 2 + mini / 2
        func cellCenter(_ cell: Int) -> CGPoint {
            CGPoint(x: start + CGFloat(cell % 2) * (mini + gap),
                    y: start + CGFloat(cell / 2) * (mini + gap))
        }
        let overflow = cellCenter(3)
        overflowCenter = overflow
        let overflowMini = mini * 0.45
        let step = (overflowMini + mini * 0.06) / 2
        placements = (0..<max(count, 0)).map { index in
            if count <= 4 {
                return Placement(center: cellCenter(index), size: mini, opacity: 1)
            }
            if index < 3 {
                return Placement(center: cellCenter(index), size: mini, opacity: 1)
            }
            guard index < 7 else {
                return Placement(center: overflow, size: overflowMini, opacity: 0)
            }
            let over = index - 3
            return Placement(
                center: CGPoint(x: overflow.x + (over % 2 == 0 ? -step : step),
                                y: overflow.y + (over / 2 == 0 ? -step : step)),
                size: overflowMini,
                opacity: 1
            )
        }
    }
}

/// A folder's icon: glass the size of an app icon, holding its first icons
/// small in the two-by-two thumbnail above, with its name under it unless
/// it is in the dock.
struct HomeFolderIcon: View {
    /// The folder, or nil while it's going away.
    let folder: HomeFolder?
    /// Where things go on this screen, for the icon's size.
    let metrics: HomeMetrics
    /// Whether the name shows under the icon.
    let showsLabel: Bool
    /// Whether the apps' icons show in their dark versions.
    let darkModeIcon: Bool

    var body: some View {
        VStack(spacing: HomeDesign.labelSpacing) {
            tile
            if showsLabel {
                HomeIconLabel(title: folder?.name ?? "")
            }
        }
    }

    /// The glass with the small icons on it, at the places the one
    /// thumbnail layout gives them.
    private var tile: some View {
        let items = folder?.items ?? []
        let layout = HomeFolderThumbnailLayout(count: items.count,
                                               tileSize: CGSize(width: metrics.iconSize, height: metrics.iconSize))
        return ZStack(alignment: .topLeading) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                let placement = layout.placements[index]
                if placement.opacity > 0 {
                    HomeFolderMiniIcon(item: item, size: placement.size, darkModeIcon: darkModeIcon)
                        .position(placement.center)
                }
            }
        }
        .frame(width: metrics.iconSize, height: metrics.iconSize, alignment: .topLeading)
        .homeFolderGlass(cornerRadius: metrics.iconCornerRadius)
        .accessibilityHidden(true)
    }
}
