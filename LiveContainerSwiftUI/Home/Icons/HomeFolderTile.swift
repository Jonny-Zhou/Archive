//
//  HomeFolderTile.swift
//  LiveContainerSwiftUI
//

import SwiftUI

/// A big folder's tile: the folder's glass over the block of places it
/// takes, holding its first icons at the page's icon size, one to a place,
/// where the page's own icons would sit. Icons past the block's places
/// show when the folder opens. The tile only draws; its cell puts the
/// buttons over it.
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
        let icon = metrics.iconSize * Self.iconScale

        ZStack(alignment: .topLeading) {
            ForEach(0..<span.rows, id: \.self) { row in
                ForEach(0..<span.columns, id: \.self) { column in
                    let index = row * span.columns + column
                    if index < items.count {
                        HomeFolderMiniIcon(item: items[index], size: icon, darkModeIcon: darkModeIcon)
                            .position(Self.iconCenter(column: column, row: row, metrics: metrics))
                    }
                }
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .homeFolderGlass(cornerRadius: metrics.folderTileCornerRadius)
        .accessibilityHidden(true)
    }

    /// How big the icons in the tile are, next to the page's: a little
    /// smaller, so the glass shows around the ones at its edges.
    static let iconScale = 0.9

    /// The center of the icon at a place in the tile, from its top left
    /// corner: where the page's icon at that place sits.
    static func iconCenter(column: Int, row: Int, metrics: HomeMetrics) -> CGPoint {
        CGPoint(
            x: metrics.iconSize / 2 + Double(column) * metrics.pitch.width,
            y: metrics.iconSize / 2 + Double(row) * metrics.pitch.height
        )
    }
}
