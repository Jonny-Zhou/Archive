//
//  HomeFolderTile.swift
//  LiveContainerSwiftUI
//

import SwiftUI

/// A big folder's tile: the folder's glass over the block of places it
/// takes, holding its icons in a grid of its own inside the glass. The
/// icons are sized by the tile's columns alone — a 4×4's icons are a
/// 4×2's size, never shrunk to squeeze more rows in — and rows read
/// from the top, the air around them even. A 4×4's rows spread to
/// fill its height, so no dead space is left at its bottom; the
/// smaller tiles keep the proportions they have. Icons past the
/// slots gather in the last slot as a two-by-two grid of small
/// icons, as a folder of one
/// place shows its first icons. The tile only draws; its cell puts
/// the buttons over it.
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
                    .transition(Self.iconTransition(center: layout.centers[index], anchor: layout.lastSlotCenter))
            }
            if let overflowCenter = layout.overflowCenter {
                overflowGrid(items: Array(allItems.dropFirst(items.count).prefix(4)), side: layout.side)
                    .position(overflowCenter)
                    .transition(.scale(scale: 0.45).combined(with: .opacity))
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .homeFolderGlass(cornerRadius: metrics.folderTileCornerRadius(tileSize: size))
        .accessibilityHidden(true)
    }

    /// How an icon comes and goes when the tile's slots change under
    /// it — the folder resized, an app added or taken out: it flies
    /// from or to the last slot, where the overflow grid sits,
    /// shrinking and fading as it goes, so a resize reads as the
    /// same icons rearranging and gathering into the grid, never
    /// two sets of icons overlapping mid-change.
    private static func iconTransition(center: CGPoint, anchor: CGPoint) -> AnyTransition {
        // It shrinks to the overflow grid's small-icon size, so it
        // lands in the grid at the size it shows there.
        let flight = AnyTransition.offset(x: anchor.x - center.x, y: anchor.y - center.y)
            .combined(with: .scale(scale: 0.45))
            .combined(with: .opacity)
        return .asymmetric(insertion: flight, removal: flight)
    }

    /// The icons past the tile's slots, up to four of them small in
    /// a two-by-two grid in the last slot, as a folder of one place
    /// shows its first icons three by three.
    private func overflowGrid(items: [HomeItem], side: CGFloat) -> some View {
        ZStack {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                let cell = Self.overflowPlacement(index: index, side: side)
                HomeFolderMiniIcon(item: item, size: cell.mini, darkModeIcon: darkModeIcon)
                    .offset(x: cell.offset.width, y: cell.offset.height)
            }
        }
        .frame(width: side, height: side)
    }

    /// Where the `index`-th icon of an overflow grid sits in its
    /// slot of `side`: two by two, reading from the top left, the
    /// small icons sized so the grid fills the slot as a normal
    /// icon does, centered, with a hair of air around it.
    static func overflowPlacement(index: Int, side: CGFloat)
        -> (offset: CGSize, mini: CGFloat) {
        let mini = side * 0.45
        let gap = side * 0.06
        let step = (mini + gap) / 2
        let column = index % 2
        let row = index / 2
        return (
            CGSize(width: column == 0 ? -step : step, height: row == 0 ? -step : step),
            mini
        )
    }

    /// The icons' side and centers inside a tile of `tileSize`
    /// spanning `span` places, for a folder holding `count` icons.
    /// The side comes from the columns alone — the margins around
    /// the icons a fixed share of an icon — so folders with the
    /// same width show their icons at the same size whatever their
    /// height: a 4×4's icons are a 4×2's, not shrunk to fit more
    /// rows. Rows are the block's own, as many as fit at that size;
    /// they read from the top, the vertical air matching the
    /// horizontal where the tile allows and giving up a little
    /// where it doesn't. A 4×4 instead divides its height evenly
    /// between its rows, so the air above the first row, between
    /// the rows and below the last is the same and the tile is
    /// filled top to bottom; the smaller tiles are laid out as
    /// they always were. When the folder holds more icons than
    /// slots, the last slot is left for their grid and its center
    /// comes back apart.
    static func iconLayout(tileSize: CGSize, span: (columns: Int, rows: Int), count: Int, metrics: HomeMetrics)
        -> (side: CGFloat, centers: [CGPoint], overflowCenter: CGPoint?, lastSlotCenter: CGPoint) {
        let columns = max(span.columns, 1)
        let rows = max(span.rows, 1)
        let side = max(tileSize.width / (CGFloat(columns) + 0.3 * CGFloat(columns + 1)), 1)
        let marginX = (tileSize.width - side * CGFloat(columns)) / CGFloat(columns + 1)
        let minMarginY = side * 0.08
        let rowsFit = max(1, min(rows, Int((tileSize.height - minMarginY) / (side + minMarginY))))
        let slots = columns * rowsFit
        let evenMarginY = (tileSize.height - side * CGFloat(rowsFit)) / CGFloat(rowsFit + 1)
        let marginY = columns == 4 && rows == 4 ? evenMarginY : min(marginX, evenMarginY)
        func center(ofSlot slot: Int) -> CGPoint {
            CGPoint(
                x: marginX + side / 2 + CGFloat(slot % columns) * (side + marginX),
                y: marginY + side / 2 + CGFloat(slot / columns) * (side + marginY)
            )
        }
        let hasOverflow = count > slots
        let shown = hasOverflow ? slots - 1 : min(max(count, 0), slots)
        let centers = (0..<shown).map(center(ofSlot:))
        let lastSlotCenter = center(ofSlot: slots - 1)
        return (side, centers, hasOverflow ? lastSlotCenter : nil, lastSlotCenter)
    }
}
