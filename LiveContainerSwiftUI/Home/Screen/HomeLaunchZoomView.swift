//
//  HomeLaunchZoomView.swift
//  LiveContainerSwiftUI
//

import SwiftUI

/// A tapped app opening, on the shared zoom (HomeZoomAnimation,
/// 2.0.0.45): the card's frame grows from the tapped icon's
/// frame to fill the screen, its corner radius interpolating
/// from the icon's to the display's, the icon morphing toward
/// the middle of the screen — the same numbers the built-in
/// screens open with, so every app opens the same way. The
/// card settles into the app's launch cover (2.0.0.48): the
/// color sampled from its icon's border with the icon standing
/// at the middle, held there until the guest's window takes
/// over with the same cover, so no black frame ever stands
/// between the tap and the app's picture. It tells the model
/// once the screen is covered, which lets the launch go ahead.
/// The Home Screen dims behind it by the same progress. With
/// Reduce Motion on, the cover fades in instead. The growing
/// icon doesn't lift under a trackpad or mouse pointer the way
/// the icon it grows from does.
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
    /// The settle snap has pinned the card to the screen, as the
    /// built-in screens' zoom pins theirs.
    @State private var settled = false
    /// The launch has been let go ahead, once.
    @State private var finished = false
    @State private var settleWork: DispatchWorkItem?
    @State private var settleBackstopWork: DispatchWorkItem?

    var body: some View {
        let target = CGRect(origin: .zero, size: metrics.size)
        let source = zoom.iconFrame
        let p = min(max(progress, 0), 1)
        let q = reduceMotion ? 1 : HomeZoomAnimation.frameProgress(p)
        let frame = settled || reduceMotion ? target : HomeZoomAnimation.lerpRect(source, target, q)
        // Settled, the card paints a little past the screen's edges, as
        // the built-in screens' does, so no residual of the dimmed Home
        // Screen ever shows beside the launch screen.
        let paintFrame = settled
            ? frame.insetBy(dx: -HomeZoomAnimation.settlePaintExpansion,
                            dy: -HomeZoomAnimation.settlePaintExpansion)
            : frame
        // On iPad the artwork is drawn at the pages' icon size, which a
        // shrunken dock icon starts smaller than. The iPhone keeps measuring
        // from the tapped icon, as it always has.
        let startRadius = SharedModel.isPhone ? metrics.iconCornerRadius : source.width * HomeDesign.iconCornerFraction
        let radius = HomeZoomAnimation.lerp(startRadius, metrics.displayCornerRadius, q)
        // The icon morphs toward the middle of the screen,
        // growing a little, and stands there on the launch
        // cover as the card arrives: it stays until the guest's
        // own picture replaces the cover, as iOS holds a launch
        // screen (2.0.0.48 — it used to fade into black).
        let iconEndCenter = CGPoint(x: target.midX, y: target.midY + HomeZoomAnimation.iconCenterYOffset)
        let iconCenter = CGPoint(x: HomeZoomAnimation.lerp(source.midX, iconEndCenter.x, q),
                                 y: HomeZoomAnimation.lerp(source.midY, iconEndCenter.y, q))
        let iconStartSize = SharedModel.isPhone ? source.width : metrics.iconSize
        let iconSize = HomeZoomAnimation.lerp(iconStartSize, HomeZoomAnimation.windowIconSize, q)

        // The cover picture (2.0.0.49): the guest's last
        // screen, or its launch picture, fills the card as it
        // grows, so the interface itself seems to grow the
        // way the built-in screens' does. The icon morphs
        // into it and is gone by the time the card arrives;
        // without a picture the icon stands on the cover as
        // before.
        let cover = ZCSnapshotStore.cover(
            bundleId: zoom.app.appInfo.relativeBundlePath ?? "",
            container: zoom.app.uiSelectedContainer?.folderName ?? "",
            isDark: darkModeIcon)
        let pictureOpacity = cover.image == nil ? 0 : Self.ramp(q, from: 0.2, to: 0.5)
        let iconOpacity = cover.image == nil ? 1 : 1 - Self.ramp(q, from: 0.3, to: 0.6)

        ZStack {
            Color(uiColor: cover.backgroundColor)
                .frame(width: paintFrame.width, height: paintFrame.height)
                .clipShape(RoundedRectangle(cornerRadius: settled ? metrics.displayCornerRadius : radius, style: .continuous))
                .position(x: paintFrame.midX, y: paintFrame.midY)
            if let picture = cover.image {
                Image(uiImage: picture)
                    .resizable()
                    .scaledToFill()
                    .frame(width: paintFrame.width, height: paintFrame.height)
                    .clipShape(RoundedRectangle(cornerRadius: settled ? metrics.displayCornerRadius : radius, style: .continuous))
                    .opacity(pictureOpacity)
                    .position(x: paintFrame.midX, y: paintFrame.midY)
            }
            // The icon content draws at the pages' icon size;
            // the morph scales it to the travelling size.
            HomeIconContent(item: zoom.item, app: zoom.app, metrics: metrics, showsLabel: false, darkModeIcon: darkModeIcon)
                .scaleEffect(metrics.iconSize > 0 ? iconSize / metrics.iconSize : 1)
                .opacity(iconOpacity)
                .position(x: iconCenter.x, y: iconCenter.y)
        }
        .frame(width: target.width, height: target.height)
        .opacity(reduceMotion ? Double(p) : 1)
        .hoverEffectDisabled()
        .accessibilityHidden(true)
        .onAppear(perform: open)
        .onDisappear {
            settleWork?.cancel()
            settleBackstopWork?.cancel()
        }
    }

    /// A smooth 0→1 ramp of `q` between two progress marks,
    /// for the cover picture arriving and the icon leaving.
    private static func ramp(_ q: CGFloat, from: CGFloat, to: CGFloat) -> Double {
        let t = min(max((q - from) / (to - from), 0), 1)
        return Double(t * t * (3 - 2 * t))
    }

    private func open() {
        let bundle = zoom.app.appInfo.relativeBundlePath ?? ""
        let cover = ZCSnapshotStore.cover(
            bundleId: bundle,
            container: zoom.app.uiSelectedContainer?.folderName ?? "",
            isDark: darkModeIcon)
        let age = cover.age.map { " age=\(Int($0))s" } ?? ""
        ZCLaunchLog.record("zoom start bundle=\(bundle) cover=\(cover.source)\(age)")
        if reduceMotion {
            withAnimation(.easeInOut(duration: 0.2), completionCriteria: .logicallyComplete) {
                progress = 1
                model.presentedZoomProgress = 1
            } completion: {
                finish()
            }
            return
        }
        withAnimation(HomeZoomAnimation.openSpring, completionCriteria: .logicallyComplete) {
            progress = 1
            model.presentedZoomProgress = 1
        } completion: {
            finish()
        }
        scheduleSettleSnap()
    }

    /// Pins the card exactly to the screen once the spring has nearly
    /// arrived, as the built-in screens' zoom does, and lets the launch go
    /// ahead then: the screen is covered, which is all the launch waits
    /// for. A backstop follows in case the first was overtaken.
    private func scheduleSettleSnap() {
        let snap = DispatchWorkItem {
            withTransaction(.noAnimation) {
                progress = 1
                model.presentedZoomProgress = 1
                settled = true
            }
            finish()
        }
        settleWork = snap
        DispatchQueue.main.asyncAfter(deadline: .now() + HomeZoomAnimation.settleDelay, execute: snap)
        let backstop = DispatchWorkItem {
            guard progress > 0.9 else { return }
            withTransaction(.noAnimation) {
                progress = 1
                model.presentedZoomProgress = 1
                settled = true
            }
            finish()
        }
        settleBackstopWork = backstop
        DispatchQueue.main.asyncAfter(
            deadline: .now() + HomeZoomAnimation.settleDelay + HomeZoomAnimation.settleBackstopDelay,
            execute: backstop
        )
    }

    /// Lets the launch go ahead, once: from the settle snap or from the
    /// spring's own completion, whichever comes first.
    private func finish() {
        guard !finished else {
            return
        }
        finished = true
        settleWork?.cancel()
        settleBackstopWork?.cancel()
        ZCLaunchLog.record("card settled bundle=\(zoom.app.appInfo.relativeBundlePath ?? "?")")
        model.launchZoomDidFinish()
    }
}
