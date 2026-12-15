//
//  HomeFolderTile.swift
//  LiveContainerSwiftUI
//

import SwiftUI

/// The one layout of a folder tile's icons, computed purely from
/// the tile's size, its span and how many icons the folder holds
/// (2.0.0.45 rebuild). The tile draws from it and the cell lays
/// its tap targets over the same value, so drawing and hit
/// testing cannot drift apart. A resize animates the tile's
/// size and this layout is recomputed at each size the tile
/// passes through — one layout per size, never a blend of two,
/// so icons only ever move as the size moves and none fade,
/// vanish or jump mid-resize.
///
/// The settled design (kept from the rounds before): icons are
/// sized by the tile's columns alone, rows read from the top
/// with even air, and icons past the slots gather in the last
/// slot as a two-by-two grid of small icons. A folder of one
/// place lays its first nine icons small, three by three, as
/// iOS draws a folder's icon. Sizes are 1×1, 2×2 and 4×2
/// (4×4 was retired in 2.0.0.45).
struct HomeFolderTileLayout {
    /// One icon's place: its center in the tile, its uniform
    /// scale over the slot side, and its opacity (0 for icons
    /// tucked behind the overflow grid).
    struct Placement {
        let center: CGPoint
        let scale: CGFloat
        let opacity: Double
    }

    /// The side a slot's icon is drawn at before its scale.
    let side: CGFloat
    /// Every icon's placement, in folder order.
    let placements: [Placement]
    /// Where the overflow grid stands — the last slot's
    /// center — or nil while every icon has a slot of its own.
    let overflowCenter: CGPoint?
    /// The last slot's center, where hidden icons wait.
    let lastSlotCenter: CGPoint
    /// The slots' centers at full size (the folder zoom reads
    /// these for its closed state).
    let slotCenters: [CGPoint]
    /// The scale slot icons take: 1 in a big tile, and in a
    /// tile of one place the small icons' share of the whole.
    let slotScale: CGFloat

    init(count: Int, tileSize: CGSize, span: (columns: Int, rows: Int), metrics: HomeMetrics) {
        // A tile far too narrow for its span (a transient frame
        // mismatch) falls back to the one-place layout rather
        // than negative margins and clustered icons.
        let narrow = tileSize.width < CGFloat(max(span.columns, 1)) * 8
        let columns = narrow ? 1 : max(span.columns, 1)
        let rows = narrow ? 1 : max(span.rows, 1)
        if columns == 1 && rows == 1 {
            // One place: the first nine icons small, three by
            // three from the top left, centered on the glass.
            // The side is the whole icon and the slot scale
            // shrinks each icon to its small size, so a resize
            // into a big tile carries these same icons out to
            // their slots.
            let (mini, gap) = HomeDesign.folderMini(iconSize: tileSize.width)
            let grid = HomeFolderMetrics.columns
            let total = mini * CGFloat(grid) + gap * CGFloat(grid - 1)
            let start = (tileSize.width - total) / 2 + mini / 2
            let shown = min(max(count, 0), grid * grid)
            let centers = (0..<shown).map { slot in
                CGPoint(x: start + CGFloat(slot % grid) * (mini + gap),
                        y: start + CGFloat(slot / grid) * (mini + gap))
            }
            let last = centers.last ?? CGPoint(x: tileSize.width / 2, y: tileSize.height / 2)
            let scale = mini / max(tileSize.width, 1)
            side = tileSize.width
            slotCenters = centers
            overflowCenter = nil
            lastSlotCenter = last
            slotScale = scale
            placements = (0..<count).map { index in
                index < centers.count
                    ? Placement(center: centers[index], scale: scale, opacity: 1)
                    : Placement(center: last, scale: scale, opacity: 0)
            }
            return
        }
        // The side comes from the columns alone — the margins
        // around the icons a fixed share of an icon — so
        // folders of the same width show their icons at the
        // same size whatever their height. Rows are the
        // block's own, as many as fit at that size; they read
        // from the top, the vertical air matching the
        // horizontal where the tile allows.
        let side = max(tileSize.width / (CGFloat(columns) + 0.3 * CGFloat(columns + 1)), 1)
        let marginX = (tileSize.width - side * CGFloat(columns)) / CGFloat(columns + 1)
        let minMarginY = side * 0.08
        let rowsFit = max(1, min(rows, Int((tileSize.height - minMarginY) / (side + minMarginY))))
        let slots = columns * rowsFit
        let evenMarginY = (tileSize.height - side * CGFloat(rowsFit)) / CGFloat(rowsFit + 1)
        let marginY = min(marginX, evenMarginY)
        func center(ofSlot slot: Int) -> CGPoint {
            CGPoint(x: marginX + side / 2 + CGFloat(slot % columns) * (side + marginX),
                    y: marginY + side / 2 + CGFloat(slot / columns) * (side + marginY))
        }
        let hasOverflow = count > slots
        let shown = hasOverflow ? slots - 1 : min(max(count, 0), slots)
        let centers = (0..<shown).map(center(ofSlot:))
        let lastSlotCenter = center(ofSlot: slots - 1)
        self.side = side
        slotCenters = centers
        overflowCenter = hasOverflow ? lastSlotCenter : nil
        self.lastSlotCenter = lastSlotCenter
        slotScale = 1
        placements = (0..<count).map { index in
            if index < centers.count {
                return Placement(center: centers[index], scale: 1, opacity: 1)
            }
            guard hasOverflow else {
                return Placement(center: lastSlotCenter, scale: 1, opacity: 0)
            }
            // Past the slots: small in the overflow grid in
            // the last slot — the first four of them in the
            // grid's two by two, the rest hidden behind the
            // grid until a resize or a removal gives them a
            // place.
            let over = index - centers.count
            guard over < 4 else {
                return Placement(center: lastSlotCenter, scale: 0.45, opacity: 0)
            }
            let cell = Self.overflowPlacement(index: over, side: side)
            return Placement(center: CGPoint(x: lastSlotCenter.x + cell.offset.width,
                                             y: lastSlotCenter.y + cell.offset.height),
                             scale: 0.45, opacity: 1)
        }
    }

    /// Where the `index`-th icon of an overflow grid sits in
    /// its slot of `side`: two by two, reading from the top
    /// left, the small icons sized so the grid fills the slot
    /// as a normal icon does, centered, with a hair of air
    /// around it.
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
}

/// A folder's tile: the folder's glass over the block of places
/// it takes, holding its icons at the places its one layout
/// gives them. The tile only draws; its cell puts the buttons
/// over it, from the same layout.
struct HomeFolderTile: View {
    /// The folder, or nil while it's going away.
    let folder: HomeFolder?
    /// The tile's size on screen, its block's frame size.
    let size: CGSize
    /// Where things go on this screen, for the icons' size and spacing.
    let metrics: HomeMetrics
    /// Whether the apps' icons show in their dark versions.
    let darkModeIcon: Bool
    /// The layout to draw, when the cell computed one for its
    /// tap targets; nil computes it here.
    var layout: HomeFolderTileLayout?

    var body: some View {
        let span = folder?.size.span ?? (columns: 1, rows: 1)
        let allItems = folder?.items ?? []
        let layout = layout ?? HomeFolderTileLayout(count: allItems.count, tileSize: size, span: span, metrics: metrics)
        // One radius formula for every size: continuous in the
        // tile's size, so a resize never pops the corners at
        // the span change (2.0.0.45; the 2.0.0.44 clamp is
        // gone — at one place's size the formula lands on the
        // icon's radius).
        let radius = metrics.folderTileCornerRadius(tileSize: size)

        // Every icon stays in the tree for as long as it's in
        // the folder, at a slot, in the overflow grid, or
        // tucked away invisible behind the grid. Each icon is
        // drawn once at a fixed base size and only ever moved
        // and uniformly scaled by transform.
        ZStack(alignment: .topLeading) {
            ForEach(Array(allItems.enumerated()), id: \.element.id) { index, item in
                let placement = layout.placements[index]
                HomeFolderMiniIcon(item: item, size: metrics.iconSize, darkModeIcon: darkModeIcon)
                    .scaleEffect(layout.side * placement.scale / metrics.iconSize)
                    .opacity(placement.opacity)
                    .position(placement.center)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .homeFolderGlass(cornerRadius: radius)
        .accessibilityHidden(true)
    }

    // MARK: - Layout access for the folder zoom

    /// One layout of the tile's icons, in the shape the folder
    /// zoom's closed state reads.
    typealias Layout = (side: CGFloat, centers: [CGPoint], overflowCenter: CGPoint?, lastSlotCenter: CGPoint, slotScale: CGFloat)

    static func iconLayout(tileSize: CGSize, span: (columns: Int, rows: Int), count: Int, metrics: HomeMetrics)
        -> Layout {
        let layout = HomeFolderTileLayout(count: count, tileSize: tileSize, span: span, metrics: metrics)
        return (layout.side, layout.slotCenters, layout.overflowCenter, layout.lastSlotCenter, layout.slotScale)
    }

    static func overflowPlacement(index: Int, side: CGFloat)
        -> (offset: CGSize, mini: CGFloat) {
        HomeFolderTileLayout.overflowPlacement(index: index, side: side)
    }
}
