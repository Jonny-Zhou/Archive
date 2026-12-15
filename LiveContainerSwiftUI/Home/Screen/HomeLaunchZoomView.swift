//
//  HomeLaunchZoomView.swift
//  LiveContainerSwiftUI
//

import SwiftUI

/// A tapped app opening, on the shared zoom (HomeZoomAnimation,
/// 2.0.0.45): the card's frame grows from the tapped icon's
/// frame to fill the screen, its corner radius interpolating
/// from the icon's to the display's, the icon morphing toward
/// the middle of the screen and fading into the black launch
/// screen as it arrives — the same numbers the built-in
/// screens open with, so every app opens the same way. It tells
/// the model once the screen is covered, which lets the launch
/// go ahead. The Home Screen dims behind it by the same
/// progress. With Reduce Motion on, the screen fades to black
/// instead. The growing icon doesn't lift under a trackpad or
/// mouse pointer the way the icon it grows from does.
struct HomeLaunchZoomView: View {
    /// The app opening, the icon it opens from, and where it is.
    let zoom: HomeLaunchZoom
    /// Where things go on this screen.
    let metrics: HomeMetrics

    @Environment(HomeScreenModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.prefersDarkAppIcons) private var darkModeIcon
    /// How far the zoom has come, from 0 at the icon to 1 full screen.
    @State private var progress: CGFloat = 0

    var body: some View {
        let target = CGRect(origin: .zero, size: metrics.size)
        let source = zoom.iconFrame
        let p = min(max(progress, 0), 1)
        let q = reduceMotion ? 1 : HomeZoomAnimation.frameProgress(p)
        let frame = reduceMotion ? target : HomeZoomAnimation.lerpRect(source, target, q)
        // On iPad the artwork is drawn at the pages' icon size, which a
        // shrunken dock icon starts smaller than. The iPhone keeps measuring
        // from the tapped icon, as it always has.
        let startRadius = SharedModel.isPhone ? metrics.iconCornerRadius : source.width * HomeDesign.iconCornerFraction
        let radius = HomeZoomAnimation.lerp(startRadius, metrics.displayCornerRadius, q)
        // The icon morphs toward the middle of the screen,
        // growing a little, and fades into the launch screen
        // as the card arrives.
        let iconEndCenter = CGPoint(x: target.midX, y: target.midY + HomeZoomAnimation.iconCenterYOffset)
        let iconCenter = CGPoint(x: HomeZoomAnimation.lerp(source.midX, iconEndCenter.x, q),
                                 y: HomeZoomAnimation.lerp(source.midY, iconEndCenter.y, q))
        let iconStartSize = SharedModel.isPhone ? source.width : metrics.iconSize
        let iconSize = HomeZoomAnimation.lerp(iconStartSize, HomeZoomAnimation.windowIconSize, q)
        let iconOpacity = reduceMotion ? 0 : 1 - HomeZoomAnimation.fade(
            p, from: HomeZoomAnimation.iconFadeStart, to: HomeZoomAnimation.iconFadeEnd)

        ZStack {
            Color.black
                .frame(width: frame.width, height: frame.height)
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .position(x: frame.midX, y: frame.midY)
            if iconOpacity > 0 {
                // The icon content draws at the pages' icon size;
                // the morph scales it to the travelling size.
                HomeIconContent(item: zoom.item, app: zoom.app, metrics: metrics, showsLabel: false, darkModeIcon: darkModeIcon)
                    .scaleEffect(metrics.iconSize > 0 ? iconSize / metrics.iconSize : 1)
                    .position(x: iconCenter.x, y: iconCenter.y)
                    .opacity(iconOpacity)
            }
        }
        .frame(width: target.width, height: target.height)
        .opacity(reduceMotion ? Double(p) : 1)
        .hoverEffectDisabled()
        .accessibilityHidden(true)
        .onAppear(perform: open)
    }

    private func open() {
        if reduceMotion {
            withAnimation(.easeInOut(duration: 0.2), completionCriteria: .logicallyComplete) {
                progress = 1
                model.presentedZoomProgress = 1
            } completion: {
                model.launchZoomDidFinish()
            }
        } else {
            withAnimation(HomeZoomAnimation.openSpring, completionCriteria: .logicallyComplete) {
                progress = 1
                model.presentedZoomProgress = 1
            } completion: {
                model.launchZoomDidFinish()
            }
        }
    }
}
