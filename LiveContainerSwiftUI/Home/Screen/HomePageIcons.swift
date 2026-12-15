//
//  HomePageIcons.swift
//  LiveContainerSwiftUI
//

import SwiftUI

/// The icons of the pages, side by side, each at its place in its page's
/// grid, plus the icon holding a new app's place while it installs. Only the
/// pages near the one showing are built (HomeScreenModel's `builtPages`), so
/// icons far away don't load, and only the page showing jiggles in edit mode.
/// Every item — app, Settings, Sources, folder — is one place and one
/// HomeIconCell, positioned by its order alone.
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
        let cell = metrics.cellCenter(at: place(ofPage: page, index: index, in: shown, grids: grids))
        return CGPoint(x: Double(page) * metrics.size.width + cell.x, y: cell.y)
    }
}
