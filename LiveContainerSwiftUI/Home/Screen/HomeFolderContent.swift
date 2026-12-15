//
//  HomeFolderContent.swift
//  LiveContainerSwiftUI
//

import SwiftUI

/// An open folder, as iOS has it: the Home Screen blurred and darkened
/// behind it, the folder's name in large type, and its icons on a frosted
/// panel in the middle of the screen. It zooms out of the folder's icon and
/// back into it on the shared zoom (HomeZoomAnimation) every app and
/// screen uses: one progress, the open and close springs, the frame-leading
/// curve carrying the glass from the icon's frame and corners to the
/// panel's while the icons travel with it (HomeFolderZoom), the name and
/// the backdrop fading over the content-fade stretch, and a settle snap
/// pinning it out. A tap beside the panel closes it.
///
/// HomeFolderZoom draws the icons while the folder zooms; the panel's own
/// icons, with their buttons and gestures, show once it settles. While an
/// icon dragged out of the folder is still moving, the panel stays, hidden,
/// since that icon's drag lives in it.
struct HomeFolderContent: View {
    /// The folder's id.
    let id: String
    /// The folder, as it shows now.
    let folder: HomeFolder
    /// Where things go on this screen.
    let metrics: HomeMetrics
    /// The namespace Settings and app settings zoom out of icons in.
    let zoomNamespace: Namespace.ID

    @Environment(HomeScreenModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// How far the folder's zoom has come, from 0 in its icon to 1 out.
    @State private var progress: CGFloat = 0
    @State private var settleWork: DispatchWorkItem?
    @State private var settleBackstopWork: DispatchWorkItem?

    var body: some View {
        let folderMetrics = HomeFolderMetrics(metrics)
        let panel = folderMetrics.panel
        let showsPanel = model.isFolderSettled && model.isFolderShown
        // Back in its icon for an icon dragged out of it, the folder draws
        // nothing while it holds that drag.
        let isLetOut = model.isFolderLetOut && !model.isFolderShown
        // The folder's icon on screen, where it zooms out of and back into.
        let icon = model.iconFrame(of: .folder(id)) ?? metrics.iconFrame(around: CGPoint(x: panel.midX, y: panel.midY))
        let page = model.folderPage ?? 0
        let pageItems = Array(folder.items.dropFirst(page * HomeFolder.iconsPerPage).prefix(HomeFolder.iconsPerPage))
        let p = min(max(progress, 0), 1)
        let q = reduceMotion ? 1 : HomeZoomAnimation.frameProgress(p)
        let contentFade = reduceMotion ? Double(p) : HomeZoomAnimation.fade(
            p, from: HomeZoomAnimation.contentFadeStart, to: HomeZoomAnimation.contentFadeEnd)
        let glass = HomeZoomAnimation.lerpRect(icon, panel, q)
        let radius = HomeZoomAnimation.lerp(metrics.iconCornerRadius, folderMetrics.cornerRadius, q)

        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(.ultraThinMaterial)
                .overlay(Color.black.opacity(HomeDesign.folderDim))
                .opacity(Double(p))
                .contentShape(.rect)
                .onTapGesture(perform: model.closeFolder)
                .accessibilityLabel("zc.home.closeFolder".loc)
                .accessibilityAddTraits(.isButton)

            HomeFolderTitle(id: id, name: folder.name, folderMetrics: folderMetrics, screenWidth: metrics.size.width)
                .opacity(contentFade)

            // The glass, from the icon's frame and corners to the panel's,
            // the same frosted glass as the folder's icon, so it grows out
            // of it along the shared curve.
            Color.clear
                .frame(width: glass.width, height: glass.height)
                .homeFolderGlass(cornerRadius: radius)
                .position(x: glass.midX, y: glass.midY)
                .opacity(isLetOut ? 0 : 1)
                .allowsHitTesting(false)

            HomeFolderPanel(id: id, folder: folder, metrics: metrics, folderMetrics: folderMetrics, zoomNamespace: zoomNamespace)
                .position(x: panel.midX, y: panel.midY)
                .opacity(showsPanel ? 1 : 0)
                .animation(nil, value: showsPanel)
                // Not while it zooms, but always while an icon from it is dragged.
                .allowsHitTesting(showsPanel || model.drag != nil)

            HomeFolderZoom(items: pageItems, pageOffset: page * HomeFolder.iconsPerPage, tileIconCount: folder.items.count, iconFrame: icon, progress: p, metrics: metrics, folderMetrics: folderMetrics)
                .opacity(showsPanel || isLetOut ? 0 : 1)
                .animation(nil, value: showsPanel)
        }
        .frame(width: metrics.size.width, height: metrics.size.height, alignment: .topLeading)
        // While it shows, VoiceOver stays in the folder, as it stays in search.
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(model.isFolderShown ? .isModal : [])
        .onAppear(perform: zoomOut)
        .onChange(of: model.isFolderShown) { _, shown in
            if shown {
                zoomOut()
            } else {
                zoomIn()
            }
        }
        .onDisappear {
            settleWork?.cancel()
            settleBackstopWork?.cancel()
        }
    }

    /// Zooms out of the icon on the shared open spring, with the settle
    /// snap pinning the folder out and handing its icons to the panel.
    private func zoomOut() {
        if reduceMotion {
            withAnimation(.easeInOut(duration: 0.2)) {
                progress = 1
            } completion: {
                model.folderDidSettle()
            }
            return
        }
        withAnimation(HomeZoomAnimation.openSpring) {
            progress = 1
        }
        scheduleSettleSnap()
    }

    /// Zooms back into the icon on the shared close spring, the same
    /// numbers backward. The model takes the folder away when the close
    /// completes.
    private func zoomIn() {
        settleWork?.cancel()
        settleBackstopWork?.cancel()
        if reduceMotion {
            withAnimation(.easeInOut(duration: 0.18)) {
                progress = 0
            }
        } else {
            withAnimation(HomeZoomAnimation.closeSpring) {
                progress = 0
            }
        }
    }

    /// Pins the folder exactly out once the spring has nearly arrived, as
    /// the presented screens' zoom does, so the panel's icons take over
    /// from the zoom's in the same places; a backstop follows in case the
    /// first was overtaken by an interruption.
    private func scheduleSettleSnap() {
        settleWork?.cancel()
        settleBackstopWork?.cancel()
        let snap = DispatchWorkItem {
            guard model.isFolderShown else { return }
            withTransaction(.noAnimation) {
                progress = 1
            }
            model.folderDidSettle()
        }
        settleWork = snap
        DispatchQueue.main.asyncAfter(deadline: .now() + HomeZoomAnimation.settleDelay, execute: snap)
        let backstop = DispatchWorkItem {
            guard model.isFolderShown, progress > 0.9 else { return }
            withTransaction(.noAnimation) {
                progress = 1
            }
            model.folderDidSettle()
        }
        settleBackstopWork = backstop
        DispatchQueue.main.asyncAfter(
            deadline: .now() + HomeZoomAnimation.settleDelay + HomeZoomAnimation.settleBackstopDelay,
            execute: backstop
        )
    }
}
