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
    /// While the folder changes size, where it is coming from:
    /// its old span and the size the tile had when the change
    /// began, the size it is heading to, and the resize's own
    /// progress between them (2.0.0.40: the progress is handed
    /// in explicitly — deriving it from the tile's changing
    /// size let the icons' blend drift out of step with the
    /// glass whenever width and height moved at different
    /// rates; 2.0.0.42: the cell samples it from its resize
    /// clock). The icons' places are interpolated between the
    /// old layout and the new by that progress, so no icon
    /// ever jumps between a slot and the overflow grid
    /// mid-animation.
    var resize: (fromSpan: (columns: Int, rows: Int), fromSize: CGSize, toSize: CGSize, progress: CGFloat)? = nil

    var body: some View {
        let span = folder?.size.span ?? (columns: 1, rows: 1)
        let allItems = folder?.items ?? []
        let placements = Self.placements(count: allItems.count, tileSize: size, span: span, metrics: metrics, resize: resize)
        let radius = cornerRadius(span: span)

        // Every icon stays in the tree for as long as it's in the
        // folder, at a slot, in the overflow grid, or tucked away
        // invisible behind the grid. Each icon is drawn once at a
        // fixed base size and only ever moved and uniformly scaled
        // by transform — its frame never takes part in the tile's
        // size interpolation, so a resize can't stretch it — and
        // its transform interpolates between the old and new
        // layouts by the resize's progress, so no icon is ever
        // inserted, removed or teleported mid-resize and no
        // half-gone copy is left lingering where its slot used
        // to be. A folder of one place goes through this same
        // tile (its layout is the three-by-three of small icons),
        // so growing from one place never swaps views or
        // crossfades two copies of its icons.
        ZStack(alignment: .topLeading) {
            ForEach(Array(allItems.enumerated()), id: \.element.id) { index, item in
                let placement = placements[index]
                HomeFolderMiniIcon(item: item, size: metrics.iconSize, darkModeIcon: darkModeIcon)
                    .scaleEffect(placement.side * placement.scale / metrics.iconSize)
                    .opacity(placement.opacity)
                    .position(placement.center)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .homeFolderGlass(cornerRadius: radius)
        .accessibilityHidden(true)
    }

    /// The tile's corner radius: an icon's while the folder takes
    /// one place, a big tile's otherwise, interpolated between
    /// the two while a resize between them runs.
    private func cornerRadius(span: (columns: Int, rows: Int)) -> CGFloat {
        func settled(_ span: (columns: Int, rows: Int), _ tileSize: CGSize) -> CGFloat {
            span.columns == 1 && span.rows == 1
                ? metrics.iconCornerRadius
                : metrics.folderTileCornerRadius(tileSize: tileSize)
        }
        guard let resize else {
            return settled(span, size)
        }
        let from = settled(resize.fromSpan, resize.fromSize)
        let to = settled(span, resize.toSize)
        return from + (to - from) * min(max(resize.progress, 0), 1)
    }

    /// One layout of the tile's icons: the side a slot's icon is
    /// drawn at before its scale, the slots' centers, where the
    /// overflow grid sits, the last slot's center, and the scale
    /// slot icons take — 1 in a big tile, and in a tile of one
    /// place the small icons' share of the whole icon.
    typealias Layout = (side: CGFloat, centers: [CGPoint], overflowCenter: CGPoint?, lastSlotCenter: CGPoint, slotScale: CGFloat)

    /// Every icon's place in the tile: its center, its uniform
    /// scale, its opacity, and the side its layout draws it at
    /// before scaling. Settled, each icon stands in the tile's
    /// layout; while a resize runs, each interpolates between
    /// its old layout and its new one by the resize's progress
    /// — translation and uniform scale only, so an icon can
    /// neither stretch nor jump. The tile draws from this and
    /// the cell lays its tap targets over it, so the two never
    /// disagree mid-resize.
    static func placements(count: Int, tileSize: CGSize, span: (columns: Int, rows: Int),
                           metrics: HomeMetrics,
                           resize: (fromSpan: (columns: Int, rows: Int), fromSize: CGSize, toSize: CGSize, progress: CGFloat)?)
        -> [(center: CGPoint, scale: CGFloat, opacity: Double, side: CGFloat)] {
        guard let resize else {
            let layout = iconLayout(tileSize: tileSize, span: span, count: count, metrics: metrics)
            return (0..<count).map { index in
                let p = placement(index: index, layout: layout)
                return (p.center, p.scale, p.opacity, layout.side)
            }
        }
        let from = iconLayout(tileSize: resize.fromSize, span: resize.fromSpan, count: count, metrics: metrics)
        let to = iconLayout(tileSize: resize.toSize, span: span, count: count, metrics: metrics)
        let t = min(max(resize.progress, 0), 1)
        // Icons shrink a little mid-blend: when the column
        // count changes, index-linear paths cross, and at
        // full size the passing icons overlap; the dip
        // keeps them clear of each other (2.0.0.43).
        let dip = CGFloat(1 - 0.45 * sin(.pi * Double(t)))
        return (0..<count).map { index in
            let a = placement(index: index, layout: from)
            let b = placement(index: index, layout: to)
            return (
                CGPoint(x: a.center.x + (b.center.x - a.center.x) * t,
                        y: a.center.y + (b.center.y - a.center.y) * t),
                (a.scale + (b.scale - a.scale) * t) * dip,
                a.opacity + (b.opacity - a.opacity) * Double(t),
                from.side + (to.side - from.side) * t
            )
        }
    }

    /// Where the overflow grid stands — the last slot's
    /// center — interpolated like the icons while a resize
    /// runs, or nil while every icon has a slot of its own.
    /// The cell puts the grid's tap target here.
    static func overflowCenter(count: Int, tileSize: CGSize, span: (columns: Int, rows: Int),
                               metrics: HomeMetrics,
                               resize: (fromSpan: (columns: Int, rows: Int), fromSize: CGSize, toSize: CGSize, progress: CGFloat)?)
        -> CGPoint? {
        guard let resize else {
            return iconLayout(tileSize: tileSize, span: span, count: count, metrics: metrics).overflowCenter
        }
        let from = iconLayout(tileSize: resize.fromSize, span: resize.fromSpan, count: count, metrics: metrics)
        let to = iconLayout(tileSize: resize.toSize, span: span, count: count, metrics: metrics)
        let t = min(max(resize.progress, 0), 1)
        switch (from.overflowCenter, to.overflowCenter) {
        case let (a?, b?):
            return CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        case (nil, let b?):
            return b
        case (let a?, nil):
            return a
        case (nil, nil):
            return nil
        }
    }

    /// Where the `index`-th icon stands in `layout`: at its slot
    /// at full size, or past the slots, small in the overflow
    /// grid in the last slot — the first four of them in the
    /// grid's two by two, the rest hidden behind the grid until
    /// a resize or a removal gives them a place.
    private static func placement(index: Int, layout: Layout)
        -> (center: CGPoint, scale: CGFloat, opacity: Double) {
        if index < layout.centers.count {
            return (layout.centers[index], layout.slotScale, 1)
        }
        guard let overflow = layout.overflowCenter else {
            return (layout.lastSlotCenter, layout.slotScale, 0)
        }
        let over = index - layout.centers.count
        guard over < 4 else {
            return (overflow, 0.45, 0)
        }
        let cell = overflowPlacement(index: over, side: layout.side)
        return (CGPoint(x: overflow.x + cell.offset.width, y: overflow.y + cell.offset.height), 0.45, 1)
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
        -> Layout {
        let columns = max(span.columns, 1)
        let rows = max(span.rows, 1)
        // A folder of one place: its first nine icons small, three
        // by three from the top left, centered on the glass, as
        // iOS draws a folder's icon. The side is the whole icon
        // and the slot scale shrinks each icon to its small size,
        // so a resize into a big tile interpolates these same
        // icons out to their slots.
        if columns == 1 && rows == 1 {
            let (mini, gap) = HomeDesign.folderMini(iconSize: tileSize.width)
            let grid = HomeFolderMetrics.columns
            let total = mini * CGFloat(grid) + gap * CGFloat(grid - 1)
            let start = (tileSize.width - total) / 2 + mini / 2
            let shown = min(max(count, 0), grid * grid)
            let centers = (0..<shown).map { slot in
                CGPoint(
                    x: start + CGFloat(slot % grid) * (mini + gap),
                    y: start + CGFloat(slot / grid) * (mini + gap)
                )
            }
            let last = centers.last ?? CGPoint(x: tileSize.width / 2, y: tileSize.height / 2)
            return (tileSize.width, centers, nil, last, mini / max(tileSize.width, 1))
        }
        // A tile far too narrow for its span (a transient
        // frame mismatch) falls back to the one-place mini
        // layout rather than negative margins and clustered
        // icons.
        if tileSize.width < CGFloat(columns) * 8 {
            return iconLayout(tileSize: tileSize, span: (columns: 1, rows: 1), count: count, metrics: metrics)
        }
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
        return (side, centers, hasOverflow ? lastSlotCenter : nil, lastSlotCenter, 1)
    }
}
