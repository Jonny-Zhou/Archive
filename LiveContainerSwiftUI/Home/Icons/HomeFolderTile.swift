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
        let layout = Self.iconLayout(tileSize: size, span: span, count: items.count, metrics: metrics)

        ZStack(alignment: .topLeading) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                HomeFolderMiniIcon(item: item, size: layout.side, darkModeIcon: darkModeIcon)
                    .position(layout.centers[index])
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .homeFolderGlass(cornerRadius: metrics.folderTileCornerRadius(tileSize: size))
        .accessibilityHidden(true)
    }

    /// The icons' side and centers inside a tile of `tileSize` spanning
    /// `span` places, for `count` icons shown: a grid with even padding
    /// at the glass's edges and a fixed gap between icons, the block of
    /// icons centered in the tile as one piece. The side is the page's
    /// icon size where the full span has room for it, and shrinks to fit
    /// where it doesn't, so icons never change size as the folder fills.
    /// Centering the block, rather than spreading it over the whole
    /// tile, keeps two icons in a 1×2 or 2×1 tile side by side in the
    /// middle instead of pinned to the ends, and a partly filled 4×4
    /// sits in the middle instead of against the top.
    static func iconLayout(tileSize: CGSize, span: (columns: Int, rows: Int), count: Int, metrics: HomeMetrics)
        -> (side: CGFloat, centers: [CGPoint]) {
        let columns = max(span.columns, 1)
        let rows = max(span.rows, 1)
        let pad = metrics.iconSize * 0.18
        let gap = metrics.iconSize * 0.16
        let sideAcross = (tileSize.width - pad * 2 - gap * CGFloat(columns - 1)) / CGFloat(columns)
        let sideDown = (tileSize.height - pad * 2 - gap * CGFloat(rows - 1)) / CGFloat(rows)
        let side = max(min(sideAcross, sideDown, metrics.iconSize), 1)
        let shown = min(max(count, 0), columns * rows)
        let blockColumns = min(columns, max(shown, 1))
        let blockRows = shown > 0 ? (shown + columns - 1) / columns : 1
        let blockWidth = side * CGFloat(blockColumns) + gap * CGFloat(blockColumns - 1)
        let blockHeight = side * CGFloat(blockRows) + gap * CGFloat(blockRows - 1)
        let firstX = (tileSize.width - blockWidth) / 2 + side / 2
        let firstY = (tileSize.height - blockHeight) / 2 + side / 2
        var centers: [CGPoint] = []
        for index in 0..<shown {
            centers.append(CGPoint(
                x: firstX + CGFloat(index % columns) * (side + gap),
                y: firstY + CGFloat(index / columns) * (side + gap)
            ))
        }
        return (side, centers)
    }
}
