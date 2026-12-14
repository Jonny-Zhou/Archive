//
//  HomeFolderTile.swift
//  LiveContainerSwiftUI
//

import SwiftUI

/// A big folder's tile: the folder's glass over the block of places it
/// takes, holding its first icons in a grid of its own inside the glass.
/// The grid is centered in the tile with even padding and gaps, at the
/// page's icon size or a little under it where the block is tight, so
/// the icons read as one tidy block whatever the folder's size or how
/// many icons it holds. Icons past the block's places show when the
/// folder opens. The tile only draws; its cell puts the buttons over it.
struct HomeFolderTile: View {
    /// The folder, or nil while it's going away.
    let folder: HomeFolder?
    /// The tile's size on screen, its block's frame size.
    let size: CGSize
    /// Where things go on this screen, for the icons' size and spacing.
    let metrics: HomeMetrics
    /// Whether the apps' icons show in their dark versions.
    let darkModeIcon: Bool

    var body: some View {
        let span = folder?.size.span ?? (columns: 1, rows: 1)
        let items = Array((folder?.items ?? []).prefix(span.columns * span.rows))
        let layout = Self.iconLayout(tileSize: size, span: span, metrics: metrics)

        ZStack(alignment: .topLeading) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                HomeFolderMiniIcon(item: item, size: layout.side, darkModeIcon: darkModeIcon)
                    .position(layout.centers[index])
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .homeFolderGlass(cornerRadius: metrics.folderTileCornerRadius)
        .accessibilityHidden(true)
    }

    /// The icons' side and centers inside a tile of `tileSize` spanning
    /// `span` places: a grid with even padding at the glass's edges and
    /// even gaps between icons, centered as a block. The side is the
    /// page's icon size where the block has room for it, and shrinks to
    /// fit where it doesn't, so a 4×4 tile is a tidy 4×4 of near-full
    /// icons and a 2×2 never leaves its icons stranded in the corners.
    static func iconLayout(tileSize: CGSize, span: (columns: Int, rows: Int), metrics: HomeMetrics)
        -> (side: CGFloat, centers: [CGPoint]) {
        let columns = max(span.columns, 1)
        let rows = max(span.rows, 1)
        let pad = metrics.iconSize * 0.18
        let gap = metrics.iconSize * 0.16
        let sideAcross = (tileSize.width - pad * 2 - gap * CGFloat(columns - 1)) / CGFloat(columns)
        let sideDown = (tileSize.height - pad * 2 - gap * CGFloat(rows - 1)) / CGFloat(rows)
        let side = max(min(sideAcross, sideDown, metrics.iconSize), 1)
        // Spread whatever room is left evenly, so the block stays
        // centered with the same padding on every side.
        let gapAcross = columns > 1
            ? (tileSize.width - pad * 2 - side * CGFloat(columns)) / CGFloat(columns - 1)
            : 0
        let gapDown = rows > 1
            ? (tileSize.height - pad * 2 - side * CGFloat(rows)) / CGFloat(rows - 1)
            : 0
        let firstX = pad + side / 2
        let firstY = pad + side / 2
        var centers: [CGPoint] = []
        for row in 0..<rows {
            for column in 0..<columns {
                centers.append(CGPoint(
                    x: firstX + CGFloat(column) * (side + gapAcross),
                    y: firstY + CGFloat(row) * (side + gapDown)
                ))
            }
        }
        return (side, centers)
    }
}
