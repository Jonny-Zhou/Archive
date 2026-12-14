//
//  HomeFolderTile.swift
//  LiveContainerSwiftUI
//

import SwiftUI

/// A big folder's tile: the folder's glass over the block of places it
/// takes, holding its icons in a grid of its own inside the glass. The
/// icons are sized by the tile's columns alone — a 4×4's icons are a
/// 4×2's size, never shrunk to squeeze more rows in — and rows read
/// from the top, the air around them even, whatever space is left
/// staying at the bottom. Icons past the slots gather in the last
/// slot as a little fanned stack, three of them peeking over each
/// other. The tile only draws; its cell puts the buttons over it.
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
                overflowStack(items: Array(allItems.dropFirst(items.count).prefix(3)), side: layout.side)
                    .position(overflowCenter)
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .homeFolderGlass(cornerRadius: metrics.folderTileCornerRadius(tileSize: size))
        .accessibilityHidden(true)
    }

    /// How an icon comes and goes when the tile's slots change under
    /// it — the folder resized, an app added or taken out: it flies
    /// from or to the last slot, where the overflow stack sits,
    /// shrinking and fading as it goes, so a resize reads as the
    /// same icons rearranging and gathering into the stack, never
    /// two sets of icons overlapping mid-change.
    private static func iconTransition(center: CGPoint, anchor: CGPoint) -> AnyTransition {
        let flight = AnyTransition.offset(x: anchor.x - center.x, y: anchor.y - center.y)
            .combined(with: .scale(scale: 0.35))
            .combined(with: .opacity)
        return .asymmetric(insertion: flight, removal: flight)
    }

    /// The icons past the tile's slots, up to three of them fanned
    /// like a little stack of cards in the last slot: the first in
    /// front, the next ones peeking out behind it, tilted a touch.
    private func overflowStack(items: [HomeItem], side: CGFloat) -> some View {
        ZStack {
            ForEach(Array(items.enumerated().reversed()), id: \.element.id) { index, item in
                let fan = Self.fanPlacement(index: index, count: items.count, side: side)
                HomeFolderMiniIcon(item: item, size: side * 0.72 * fan.scale, darkModeIcon: darkModeIcon)
                    .rotationEffect(.degrees(fan.angle))
                    .offset(x: fan.offset.width, y: fan.offset.height)
                    .shadow(color: .black.opacity(0.18), radius: side * 0.03, y: side * 0.015)
            }
        }
        .frame(width: side, height: side)
    }

    /// Where the `index`-th icon of an overflow stack of `count`
    /// sits in its slot of `side`: the first in front, the rest
    /// behind it, fanned out and tilted.
    static func fanPlacement(index: Int, count: Int, side: CGFloat)
        -> (offset: CGSize, angle: Double, scale: CGFloat) {
        switch (count, index) {
        case (3, 1):
            return (CGSize(width: -side * 0.13, height: side * 0.04), -10, 0.94)
        case (3, 2):
            return (CGSize(width: side * 0.13, height: side * 0.04), 10, 0.94)
        case (2, 1):
            return (CGSize(width: side * 0.11, height: side * 0.03), 9, 0.95)
        case (2, 0):
            return (CGSize(width: -side * 0.05, height: 0), -3, 1)
        default:
            return (.zero, 0, 1)
        }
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
    /// where it doesn't, leftover space staying at the bottom.
    /// When the folder holds more icons than slots, the last slot
    /// is left for their stack and its center comes back apart.
    static func iconLayout(tileSize: CGSize, span: (columns: Int, rows: Int), count: Int, metrics: HomeMetrics)
        -> (side: CGFloat, centers: [CGPoint], overflowCenter: CGPoint?, lastSlotCenter: CGPoint) {
        let columns = max(span.columns, 1)
        let rows = max(span.rows, 1)
        let side = max(tileSize.width / (CGFloat(columns) + 0.3 * CGFloat(columns + 1)), 1)
        let marginX = (tileSize.width - side * CGFloat(columns)) / CGFloat(columns + 1)
        let minMarginY = side * 0.08
        let rowsFit = max(1, min(rows, Int((tileSize.height - minMarginY) / (side + minMarginY))))
        let slots = columns * rowsFit
        let marginY = min(marginX, (tileSize.height - side * CGFloat(rowsFit)) / CGFloat(rowsFit + 1))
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
