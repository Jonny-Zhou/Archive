//
//  HomeSourcesIcon.swift
//  LiveContainerSwiftUI
//

import SwiftUI

/// The Sources icon with its name under it, and the update
/// badge (unignored updatable apps) on its top right corner,
/// as iOS badges its own store.
struct HomeSourcesIcon: View {
    /// Where things go on this screen, for the icon's size.
    let metrics: HomeMetrics
    /// Whether the name shows under the icon. Icons in the dock have none.
    let showsLabel: Bool
    /// Marks the icon as the place Sources zooms out of.
    let zoomSource: HomeZoomSource

    @ObservedObject private var badge = SourcesBadgeModel.shared

    var body: some View {
        VStack(spacing: HomeDesign.labelSpacing) {
            HomeSourcesArtwork(size: metrics.iconSize, cornerRadius: metrics.iconCornerRadius)
                .modifier(HomeIconPointerLift(cornerRadius: metrics.iconCornerRadius))
                .modifier(zoomSource)
                .overlay(alignment: .topTrailing) {
                    if badge.updateCount > 0 {
                        Text(badge.updateCount > 99 ? "99+" : "\(badge.updateCount)")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .frame(minWidth: 20, minHeight: 20)
                            .background(Capsule().fill(.red))
                            .offset(x: 7, y: -7)
                            .accessibilityHidden(true)
                    }
                }
            if showsLabel {
                HomeIconLabel(title: "zc.sources.title".loc)
            }
        }
    }
}
