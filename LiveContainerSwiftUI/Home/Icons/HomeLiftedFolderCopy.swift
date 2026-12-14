//
//  HomeLiftedFolderCopy.swift
//  LiveContainerSwiftUI
//

import SwiftUI

/// The dragged big folder as it follows the finger: its tile as it showed
/// where it was picked up, risen a little with its shadow under it, as a
/// widget lifts, and back down once dropped.
struct HomeLiftedFolderCopy: View {
    let folder: HomeFolder
    /// The tile's size on screen.
    let size: CGSize
    /// Where things go on this screen.
    let metrics: HomeMetrics
    /// Whether the apps' icons show in their dark versions.
    let darkModeIcon: Bool

    @Environment(HomeScreenModel.self) private var model
    @State private var isRaised = false

    var body: some View {
        let isUp = isRaised && !model.isDropping

        HomeFolderTile(folder: folder, size: size, metrics: metrics, darkModeIcon: darkModeIcon)
            .scaleEffect(isUp ? HomeDesign.liftedWidgetScale : 1)
            // Composited first, so the shadow follows the tile's
            // rounded shape rather than its square bounds.
            .compositingGroup()
            .shadow(
                color: .black.opacity(isUp ? HomeDesign.liftedShadowOpacity : 0),
                radius: HomeDesign.liftedShadowRadius,
                y: HomeDesign.liftedShadowOffset
            )
            .onAppear {
                withAnimation(HomeDesign.reflow) {
                    isRaised = true
                }
            }
    }
}
