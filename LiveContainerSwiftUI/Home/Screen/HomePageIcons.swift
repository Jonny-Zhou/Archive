//
//  HomePageIcons.swift
//  LiveContainerSwiftUI
//

import SwiftUI

/// The icons and widgets of the pages, side by side, each at its place in
/// its page's grid, plus the icon holding a new app's place while it installs. Only the
/// pages near the one showing are built (HomeScreenModel's `builtPages`), so
/// icons far away don't load, and only the page showing jiggles in edit mode.
struct HomePageIcons: View {
    /// Where things go on this screen.
    let metrics: HomeMetrics
    /// How many pages wide the layer is.
    let pageCount: Int
    /// The namespace Settings and app settings zoom out of icons in.
    let zoomNamespace: Namespace.ID

    @Environment(HomeScreenModel.self) private var model
    @Environment(AppLaunchCoordinator.self) private var coordinator
    @Environment(\.prefersDarkAppIcons) private var darkModeIcon

    var body: some View {
        let currentPage = model.page ?? 0
        let shown = model.displayedLayout
        // Each built page's grid once per render: every
        // placement used to build its page's grid afresh,
        // a hundred builds a reflow (2.0.0.43).
        let grids = Dictionary(uniqueKeysWithValues: model.builtPages.compactMap { page in
            shown.pages.indices.contains(page) ? (page, shown.grid(forPage: page, on: metrics)) : nil
        })

        ZStack(alignment: .topLeading) {
            ForEach(model.visibleGridPlacements) { placement in
                if let widget = model.widget(for: placement.item), let frame = widgetFrame(of: placement.slot, in: shown, grids: grids) {
                    // A widget being resized shows in the frame following the
                    // finger, and settles from it into its place, over
                    // everything else on the page, as SpringBoard lifts it
                    // above the icons that make room for it.
                    let live = liveFrame(of: placement.item)
                    let showing = live ?? frame
                    HomeWidgetCell(
                        item: placement.item,
                        widget: widget,
                        size: frame.size,
                        liveSize: live?.size,
                        metrics: metrics,
                        isLifted: placement.isLifted,
                        isOnScreen: placement.slot.page == currentPage
                    )
                    .position(x: Double(placement.slot.page ?? 0) * metrics.size.width + showing.midX, y: showing.midY)
                    .zIndex(live == nil ? 0 : 1)
                } else if let frame = folderTileFrame(of: placement.slot, in: shown, grids: grids) {
                    // The cell places itself by offset at its
                    // frame's origin and animates resizes with
                    // its own progress (2.0.0.40); positioning
                    // it by center here let the layer scale it
                    // anisotropically between the old and new
                    // frames.
                    HomeBigFolderCell(
                        item: placement.item,
                        targetFrame: CGRect(
                            x: Double(placement.slot.page ?? 0) * metrics.size.width + frame.minX,
                            y: frame.minY,
                            width: frame.width,
                            height: frame.height
                        ),
                        metrics: shown.metrics(forPage: placement.slot.page ?? 0, on: metrics),
                        isLifted: placement.isLifted,
                        isOnScreen: placement.slot.page == currentPage,
                        darkModeIcon: darkModeIcon
                    )
                } else {
                    HomeIconCell(
                        item: placement.item,
                        app: app(for: placement.item),
                        metrics: metrics,
                        showsLabel: true,
                        isLifted: placement.isLifted,
                        isOnScreen: placement.slot.page == currentPage,
                        darkModeIcon: darkModeIcon,
                        zoomNamespace: zoomNamespace
                    )
                    .position(position(of: placement.slot, in: shown, grids: grids))
                }
            }

            if coordinator.isInstalling {
                HomeInstallingIcon(
                    metrics: metrics,
                    download: coordinator.downloadHelper
                )
                .position(position(of: shown.nextFreeSlot, in: shown, grids: grids))
                .transition(.opacity)
            }
        }
        .frame(width: metrics.size.width * Double(pageCount), height: metrics.size.height, alignment: .topLeading)
    }

    private func app(for item: HomeItem) -> LCAppModel? {
        guard case .app(let key) = item else {
            return nil
        }
        return model.apps[key]
    }

    /// An item's place from the render's cached grids, or
    /// computed the long way for a slot outside them (the
    /// installing icon's next free place).
    private func place(ofPage page: Int, index: Int, in shown: HomeLayout, grids: [Int: HomePageGrid]) -> Int {
        if let grid = grids[page], index >= 0, index < grid.origins.count, let origin = grid.origins[index] {
            return origin
        }
        return shown.place(ofPage: page, index: index, on: metrics)
    }

    /// The center of an icon with its name, at a slot on a page, in this
    /// layer's coordinates: at its place in the page's grid.
    private func position(of slot: HomeSlot, in shown: HomeLayout, grids: [Int: HomePageGrid]) -> CGPoint {
        guard case .page(let page, let index) = slot else {
            return .zero
        }
        let pageMetrics = shown.metrics(forPage: page, on: metrics)
        let cell = pageMetrics.cellCenter(at: place(ofPage: page, index: index, in: shown, grids: grids))
        return CGPoint(x: Double(page) * metrics.size.width + cell.x, y: cell.y)
    }

    /// The frame on its page of a widget being resized, following its
    /// handle or settling, or nil for any other.
    private func liveFrame(of item: HomeItem) -> CGRect? {
        guard let resize = model.widgetResize, resize.item == item else {
            return nil
        }
        return resize.frame
    }

    /// The frame on its page of the widget at a slot, or nil for an icon.
    private func widgetFrame(of slot: HomeSlot, in shown: HomeLayout, grids: [Int: HomePageGrid]) -> CGRect? {
        guard case .page(let page, let index) = slot,
              shown.pages.indices.contains(page), shown.pages[page].indices.contains(index),
              case .widget(let id) = shown.pages[page][index], let widget = shown.widgets[id],
              let grid = grids[page], index < grid.origins.count, let origin = grid.origins[index] else {
            return nil
        }
        return shown.metrics(forPage: page, on: metrics).widgetFrame(origin: origin, span: widget.size.span)
    }

    /// The frame on its page of the big folder at a slot, or nil for
    /// anything else.
    private func folderFrame(of slot: HomeSlot, in shown: HomeLayout, grids: [Int: HomePageGrid]) -> CGRect? {
        guard case .page(let page, let index) = slot,
              shown.pages.indices.contains(page), shown.pages[page].indices.contains(index),
              case .folder(let id) = shown.pages[page][index], let folder = shown.folders[id], folder.isBig,
              let grid = grids[page], index < grid.origins.count, let origin = grid.origins[index] else {
            return nil
        }
        return shown.metrics(forPage: page, on: metrics).folderFrame(origin: origin, span: folder.size.span)
    }

    /// The frame of the folder at a slot at any size: a big
    /// folder's block frame, or for a folder of one place the
    /// icon's own frame at its slot. Every folder renders
    /// through HomeBigFolderCell, so changing size never swaps
    /// the folder's view for another kind and crossfades two
    /// copies of its icons.
    private func folderTileFrame(of slot: HomeSlot, in shown: HomeLayout, grids: [Int: HomePageGrid]) -> CGRect? {
        if let frame = folderFrame(of: slot, in: shown, grids: grids) {
            return frame
        }
        // The dragged icon's placement keeps its origin slot
        // while the preview has it elsewhere — in the dock or
        // in a folder it hovered open — so the page it came
        // from can be one shorter than its origin index.
        guard case .page(let page, let index) = slot,
              shown.pages.indices.contains(page),
              shown.pages[page].indices.contains(index),
              case .folder(let folderID) = shown.pages[page][index] else {
            return nil
        }
        let pageMetrics = shown.metrics(forPage: page, on: metrics)
        // A big folder that momentarily doesn't fit its page
        // keeps its block frame at its place: squeezed into
        // an icon's frame, its icons render tiny and arm a
        // spurious resize when the fit returns (2.0.0.43).
        if let folder = shown.folders[folderID], folder.isBig {
            return pageMetrics.folderFrame(
                origin: place(ofPage: page, index: index, in: shown, grids: grids),
                span: folder.size.span
            )
        }
        let center = pageMetrics.iconCenter(at: place(ofPage: page, index: index, in: shown, grids: grids))
        let side = pageMetrics.iconSize
        return CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side)
    }
}
