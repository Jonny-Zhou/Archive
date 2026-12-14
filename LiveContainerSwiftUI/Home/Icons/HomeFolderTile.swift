//
//  HomeFolderTile.swift
//  LiveContainerSwiftUI
//

import SwiftUI

/// A big folder's tile: the folder's glass over the block of places it
/// takes, holding its icons in a grid of its own inside the glass. The
/// grid divides the tile evenly — as many slots as the block has places,
/// the icons and the margins around them sharing the tile's width and
/// height alike, rows starting at the top — so the preview reads as one
/// tidy block whatever the folder's size or how many icons it holds.
/// Icons past the slots gather into a small grid of their own in the
/// last slot, as a one-place folder's ninth slot does. The tile only
/// draws; its cell puts the buttons over it.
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
        let allItems = folder?.items ?? []
        let layout = Self.iconLayout(tileSize: size, span: span, count: allItems.count, metrics: metrics)
        let items = Array(allItems.prefix(layout.centers.count))

        ZStack(alignment: .topLeading) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                HomeFolderMiniIcon(item: item, size: layout.side, darkModeIcon: darkModeIcon)
                    .position(layout.centers[index])
            }
            if let overflowCenter = layout.overflowCenter {
                overflowThumbnail(items: Array(allItems.dropFirst(items.count).prefix(9)), side: layout.side)
                    .position(overflowCenter)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .homeFolderGlass(cornerRadius: metrics.folderTileCornerRadius(tileSize: size))
        .accessibilityHidden(true)
    }

    /// The icons past the tile's slots, small in a three-by-three grid
    /// the size of one slot, as a one-place folder's icon holds its
    /// first nine.
    private func overflowThumbnail(items: [HomeItem], side: CGFloat) -> some View {
        let gap = side * 0.07
        let mini = (side - gap * 4) / 3
        return VStack(spacing: gap) {
            ForEach(0..<3, id: \.self) { row in
                HStack(spacing: gap) {
                    ForEach(0..<3, id: \.self) { column in
                        let index = row * 3 + column
                        HomeFolderMiniIcon(item: index < items.count ? items[index] : nil,
                                           size: mini, darkModeIcon: darkModeIcon)
                    }
                }
            }
        }
        .frame(width: side, height: side)
    }

    /// The icons' side and centers inside a tile of `tileSize` spanning
    /// `span` places, for a folder holding `count` icons: one slot per
    /// place, the tile divided evenly along each axis — the icons take
    /// what's left once equal margins stand around and between them,
    /// and the margins then share out whatever the squarer axis leaves,
    /// so the block fills the tile with the same air on every side.
    /// Rows start at the top, never centered down the tile: a partly
    /// filled 4×4 reads from its top row, as iOS's folder tiles do.
    /// When the folder holds more icons than slots, the last slot is
    /// left for their thumbnail and its center comes back apart.
    static func iconLayout(tileSize: CGSize, span: (columns: Int, rows: Int), count: Int, metrics: HomeMetrics)
        -> (side: CGFloat, centers: [CGPoint], overflowCenter: CGPoint?) {
        let columns = max(span.columns, 1)
        let rows = max(span.rows, 1)
        let slots = columns * rows
        let marginSeed = min(tileSize.width, tileSize.height) * 0.08
        let sideAcross = (tileSize.width - marginSeed * CGFloat(columns + 1)) / CGFloat(columns)
        let sideDown = (tileSize.height - marginSeed * CGFloat(rows + 1)) / CGFloat(rows)
        let side = max(min(sideAcross, sideDown), 1)
        let marginX = (tileSize.width - side * CGFloat(columns)) / CGFloat(columns + 1)
        let marginY = (tileSize.height - side * CGFloat(rows)) / CGFloat(rows + 1)
        func center(ofSlot slot: Int) -> CGPoint {
            CGPoint(
                x: marginX + side / 2 + CGFloat(slot % columns) * (side + marginX),
                y: marginY + side / 2 + CGFloat(slot / columns) * (side + marginY)
            )
        }
        let hasOverflow = count > slots
        let shown = hasOverflow ? slots - 1 : min(max(count, 0), slots)
        let centers = (0..<shown).map(center(ofSlot:))
        return (side, centers, hasOverflow ? center(ofSlot: slots - 1) : nil)
    }
}
