//
//  HomeScreenModel+Editing.swift
//  LiveContainerSwiftUI
//

import SwiftUI

/// Edit mode: jiggling icons that can be dragged to a new place, into or out
/// of the dock, onto another page by holding them at the side of the screen,
/// into another icon to make or fill a folder, and around in an open folder
/// or out of it, and removed with their minus badge.
extension HomeScreenModel {
    /// Starts edit mode, as Edit Home Screen or a long press on the wallpaper do.
    func beginEditing() {
        guard !isEditing else {
            return
        }
        if isSearching {
            closeSearch()
        }
        withAnimation(HomeDesign.modeChange) {
            isEditing = true
        }
    }

    /// Starts edit mode from Edit Home Screen in an icon's long-press menu,
    /// once the menu has closed, as on iOS. Started at once, the icons would
    /// start to jiggle and get their badges under the menu's shrinking
    /// preview, which would then land on an icon already tilted.
    func beginEditingAfterMenu() {
        Task { [weak self] in
            try? await Task.sleep(for: HomeDesign.menuCloseDuration)
            self?.beginEditing()
        }
    }

    /// Ends edit mode, as Done or a tap on the wallpaper do. An icon still
    /// being dragged drops where it is, and a folder's name being typed is
    /// kept.
    func endEditing() {
        guard isEditing else {
            return
        }
        if drag != nil {
            commitDrop()
        }
        if widgetResize != nil {
            forceFinishWidgetResize()
        }
        if let openFolderID {
            finishRenaming(openFolderID)
        }
        withAnimation(HomeDesign.modeChange) {
            isEditing = false
        }
    }

    /// Ends edit mode when the wallpaper is tapped.
    func wallpaperTapped() {
        endEditing()
    }

    // MARK: Dragging

    /// Follows the finger moving an icon in edit mode. The first call picks the
    /// icon up; `start` is where the finger first touched it, which keeps the
    /// icon in the same spot under the finger. Over an open folder, its icons
    /// make room for it; elsewhere, see `followOnHomeScreen`.
    func dragChanged(_ item: HomeItem, finger: CGPoint, start: CGPoint) {
        guard isEditing, let metrics else {
            return
        }
        // A drag whose release was lost (a cancelled gesture,
        // a hierarchy change) must not wedge every later
        // drag: a new finger on another icon starts clean.
        if let drag, drag.item != item {
            cancelDrag()
        }
        if drag == nil, isDropping {
            isDropping = false
            isDroppingIntoFolder = false
        }
        if drag == nil {
            guard let origin = layout.slot(of: item) else {
                return
            }
            let center = iconCenter(of: origin, in: layout, metrics: metrics)
            let grabOffset = CGSize(width: center.x - start.x, height: center.y - start.y)
            liftedIconCenter = center
            withAnimation(HomeDesign.reflow) {
                drag = HomeDrag(item: item, origin: origin, grabOffset: grabOffset, target: origin, preview: layout)
            }
        }
        guard let drag, drag.item == item, !isDropping else {
            return
        }
        if !drag.hasMoved, hypot(finger.x - start.x, finger.y - start.y) > HomeDesign.tapSlop {
            self.drag?.hasMoved = true
        }
        let center = CGPoint(x: finger.x + drag.grabOffset.width, y: finger.y + drag.grabOffset.height)
        liftedIconCenter = center
        // Slot-following is throttled: touch events arrive
        // at up to 120Hz and each one rebuilt page grids.
        // The copy still follows every event; the slots
        // recompute on 4 points of travel or 33ms, and at
        // once near the page-turn edges.
        let now = Date().timeIntervalSinceReferenceDate
        let edge = HomeDesign.pageTurnEdge
        let nearEdge = finger.x < edge || finger.x > metrics.size.width - edge
        let moved = lastFollowCenter.map { hypot(center.x - $0.x, center.y - $0.y) } ?? .infinity
        guard nearEdge || moved >= 4 || now - lastFollowTime >= 0.033 else {
            return
        }
        lastFollowCenter = center
        lastFollowTime = now
        if let openFolderID, isFolderShown {
            followInFolder(openFolderID, center: center, metrics: metrics)
        } else {
            followOnHomeScreen(center: center, finger: finger, metrics: metrics)
        }
    }

    /// Follows a dragged icon over the Home Screen. Held over another icon, it
    /// makes ready to go into it after a moment; elsewhere the icons make room
    /// for it once it has hovered over a place for a moment, and holding it
    /// at the side of the screen turns the page. A folder that has just let
    /// it out only makes room, until the icon has moved off it.
    private func followOnHomeScreen(center: CGPoint, finger: CGPoint, metrics: HomeMetrics) {
        bounceDockIfRefusing(at: center, metrics: metrics)
        // A block — a widget or a big folder — reflows at
        // once, with no hover delay and no merge to wait for
        // (2.0.0.44): the target is the legal origin its frame
        // overlaps most, recomputed on every follow tick, so
        // the page makes room under the finger as iOS does
        // instead of leaving the block sitting over its
        // neighbours until a delay expires.
        if let drag, isBlock(drag.item) {
            cancelMerge()
            let target = dropSlot(at: center, metrics: metrics)
            pendingTarget = target
            reflowTask?.cancel()
            reflowTask = nil
            if target != drag.target {
                move(to: target)
            }
            updatePageTurn(at: finger, metrics: metrics)
            return
        }
        let candidate = mergeCandidate(at: center, metrics: metrics)
        if candidate != blockedMerge {
            blockedMerge = nil
        }
        if let candidate, candidate != blockedMerge {
            reflowTask?.cancel()
            reflowTask = nil
            pendingTarget = nil
            scheduleMerge(into: candidate)
        } else {
            cancelMerge()
            scheduleReflow(to: dropSlot(at: center, metrics: metrics))
        }
        updatePageTurn(at: finger, metrics: metrics)
    }

    /// Follows a dragged icon over the open folder: the folder's icons make
    /// room for it. Held outside the folder for a moment once it's out, the
    /// folder goes back into its icon and lets the icon out onto the Home
    /// Screen. Until then, the icon stays in it wherever it's let go.
    private func followInFolder(_ id: String, center: CGPoint, metrics: HomeMetrics) {
        let folderMetrics = HomeFolderMetrics(metrics)
        if folderMetrics.holds(center) {
            folderLeaveTask?.cancel()
            folderLeaveTask = nil
            scheduleReflow(to: folderSlot(id, at: center, folderMetrics: folderMetrics))
        } else if folderLeaveTask == nil, isFolderSettled {
            reflowTask?.cancel()
            reflowTask = nil
            pendingTarget = nil
            folderLeaveTask = Task { [weak self] in
                try? await Task.sleep(for: HomeDesign.folderLeaveDelay)
                guard !Task.isCancelled else {
                    return
                }
                self?.letOutOfFolder()
            }
        }
    }

    /// Sends the open folder back into its icon while the icon dragged out of
    /// it carries on over the Home Screen. The folder's view stays, hidden,
    /// until the drop, as it holds the drag.
    private func letOutOfFolder() {
        folderLeaveTask = nil
        guard let openFolderID, let metrics else {
            return
        }
        finishRenaming(openFolderID)
        isFolderSettled = false
        withAnimation(HomeDesign.folderZoom) {
            isFolderShown = false
        } completion: { [weak self] in
            guard let self, !isFolderShown, self.openFolderID == openFolderID else {
                return
            }
            isFolderLetOut = true
        }
        blockedMerge = .folder(openFolderID)
        followOnHomeScreen(center: liftedIconCenter, finger: liftedIconCenter, metrics: metrics)
    }

    /// Notes the finger letting go of an icon it held in edit mode. A folder
    /// held and let go without moving opens, as a tap on it does, however long
    /// it was held; anything else that was picked up drops.
    func iconReleased(_ item: HomeItem) {
        // Another finger letting go of another icon leaves the drag alone.
        guard drag == nil || drag?.item == item else {
            return
        }
        if case .folder(let id) = item, drag == nil || (drag?.item == item && drag?.hasMoved == false), !isDropping {
            cancelDrag()
            openFolder(id)
            return
        }
        dragEnded()
    }

    /// Drops the dragged icon where it is: it flies to its new place, settling
    /// back to size on the way, and once there the layout is saved without
    /// the folders and pages left empty. Let go over another icon it was
    /// ready to go into, it shrinks into that icon, which becomes a folder
    /// holding both, or takes it in when it is one.
    func dragEnded() {
        stopPageTurn()
        reflowTask?.cancel()
        reflowTask = nil
        pendingTarget = nil
        folderLeaveTask?.cancel()
        folderLeaveTask = nil
        mergeTask?.cancel()
        mergeTask = nil
        pendingMerge = nil
        blockedMerge = nil
        lastFollowCenter = nil
        guard var drag, !isDropping, let metrics else {
            return
        }
        startDropWatchdog(for: drag.item)
        if let mergeTarget = drag.mergeTarget, let slot = drag.preview.slot(of: mergeTarget) {
            let destination = iconCenter(of: slot, in: drag.preview, metrics: metrics)
            // The icons that joined go into the folder with it.
            for extra in drag.extras {
                drag.landing[extra] = destination
            }
            self.drag = drag
            withAnimation(HomeDesign.drop) {
                liftedIconCenter = destination
                isDropping = true
                isDroppingIntoFolder = true
            } completion: { [weak self] in
                self?.commitMerge()
            }
            return
        }
        let target = dropTarget(at: liftedIconCenter, metrics: metrics)
        if target != drag.target {
            drag.target = target
            drag.preview = layout.moving(drag.item, with: drag.extras, to: target)
            withAnimation(HomeDesign.reflow) {
                self.drag = drag
            }
        }
        // Each icon that joined lands in its own place, after the first.
        for extra in drag.extras {
            if let slot = drag.preview.slot(of: extra) {
                drag.landing[extra] = iconCenter(of: slot, in: drag.preview, metrics: metrics)
            }
        }
        self.drag = drag
        let destination = iconCenter(of: drag.target, in: drag.preview, metrics: metrics)
        withAnimation(HomeDesign.drop) {
            liftedIconCenter = destination
            isDropping = true
        } completion: { [weak self] in
            self?.commitDrop()
        }
    }

    /// Adds an icon tapped while another is held to what's being moved, as
    /// iOS does with a second finger: it leaves its place, the icons after it
    /// closing up, and flies into the stack under the finger, which counts the
    /// icons it holds. Widgets don't join, nor does a folder while the stack
    /// is in a folder.
    func joinDrag(_ item: HomeItem) {
        guard var drag, !isDropping, let metrics, item != drag.item, !drag.extras.contains(item),
              !item.isWidget, !drag.item.isWidget, let slot = drag.preview.slot(of: item) else {
            return
        }
        if item.isFolder, drag.target.folder != nil {
            return
        }
        drag.joinedFrom[item] = iconCenter(of: slot, in: drag.preview, metrics: metrics)
        drag.extras.append(item)
        if drag.mergeTarget == item || (item.isFolder && drag.mergeTarget != nil) {
            drag.mergeTarget = nil
        }
        drag.preview = layout.moving(drag.item, with: drag.extras, to: drag.target)
        withAnimation(HomeDesign.reflow) {
            self.drag = drag
        }
    }

    // MARK: Dragging out of the menu

    /// Offers an icon for dragging out of its menu. UIKit asks as the menu
    /// opens, whether or not the icon is then dragged.
    func offerMenuDrag(of item: HomeItem) {
        menuDragItem = item
    }

    /// Follows the finger dragging an icon out of its menu, as on iOS: the
    /// first move starts edit mode and picks the icon up, and from then on it
    /// moves like any icon dragged in edit mode.
    func menuDragMoved(to finger: CGPoint) {
        guard let item = menuDragItem, !isSearching else {
            return
        }
        if !isMenuDragging {
            isMenuDragging = true
            beginEditing()
        }
        guard drag == nil, let metrics, let origin = layout.slot(of: item) else {
            dragChanged(item, finger: finger, start: finger)
            return
        }
        // The finger may be well away from the icon by the time the drag
        // reaches the Home Screen, so the icon comes to the finger.
        dragChanged(item, finger: finger, start: iconCenter(of: origin, in: layout, metrics: metrics))
    }

    /// Drops an icon dragged out of its menu where it is.
    func menuDragEnded() {
        menuDragItem = nil
        guard isMenuDragging else {
            return
        }
        isMenuDragging = false
        dragEnded()
    }

    /// Finishes a drop a second from now if its animation
    /// completion never arrived — a lost completion used
    /// to wedge the drag until edit mode cycled (2.0.0.43).
    private func startDropWatchdog(for item: HomeItem) {
        dropWatchdog?.cancel()
        dropWatchdog = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self, isDropping, drag?.item == item else {
                return
            }
            if isDroppingIntoFolder {
                commitMerge()
            } else {
                commitDrop()
            }
        }
    }

    /// Puts the dragged icon down at once, where it was picked up.
    func cancelDrag() {
        stopPageTurn()
        reflowTask?.cancel()
        reflowTask = nil
        pendingTarget = nil
        folderLeaveTask?.cancel()
        folderLeaveTask = nil
        mergeTask?.cancel()
        mergeTask = nil
        pendingMerge = nil
        blockedMerge = nil
        drag = nil
        isDropping = false
        isDroppingIntoFolder = false
        if !isFolderShown {
            openFolderID = nil
        }
    }

    /// Saves the dragged icon's new place.
    func commitDrop() {
        guard let drag else {
            return
        }
        finishDrop(with: drag.preview)
    }

    /// Puts the dropped icon into the icon it was let go over: at the end of
    /// the folder, or into a new folder made there, holding both, which then
    /// opens, as on iOS. The icons that joined it go in after it. A target
    /// that is no longer there — its folder gone, or a folder or widget
    /// somehow let through — drops the icon where it was going instead of
    /// merging into nothing.
    private func commitMerge() {
        guard let drag, let target = drag.mergeTarget else {
            commitDrop()
            return
        }
        logFolderMerge("commitMerge item=\(drag.item.id) target=\(target.id) extras=\(drag.extras.map(\.id))")
        guard !drag.item.isFolder, !drag.item.isWidget, !target.isWidget else {
            logFolderMerge("commitMerge refused: item or target cannot merge")
            commitDrop()
            return
        }
        var merged = layout
        var newFolder: String?
        let folder: String
        if case .folder(let id) = target {
            guard merged.folders[id] != nil else {
                logFolderMerge("commitMerge refused: folder \(id) is gone")
                commitDrop()
                return
            }
            merged.remove(drag.item)
            merged.insert(drag.item, at: .folder(id, index: .max))
            folder = id
        } else if case .folder(let id)? = merged.makeFolder(of: target, adding: drag.item, named: HomeFolder.defaultName) {
            newFolder = id
            folder = id
        } else {
            logFolderMerge("commitMerge refused: makeFolder declined")
            commitDrop()
            return
        }
        for extra in drag.extras where !extra.isFolder && !extra.isWidget {
            merged.remove(extra)
            merged.insert(extra, at: .folder(folder, index: .max))
        }
        finishDrop(with: merged)
        logFolderMerge("commitMerge done folder=\(folder) new=\(newFolder != nil) count=\(merged.folders[folder]?.items.count ?? -1)")
        if let newFolder {
            openFolder(newFolder)
        }
    }

    /// Leaves a breadcrumb for a folder merge in Documents/ZCFolderMerge.log,
    /// so a crash on this path can be told from the last line written.
    /// Best-effort only: a failed write is dropped, never thrown.
    func logFolderMerge(_ message: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = "\(stamp) \(message)\n"
        guard let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("ZCFolderMerge.log"),
              let data = line.data(using: .utf8) else {
            return
        }
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url)
        }
    }

    /// Saves the layout a drop leaves, without the folders and pages it left
    /// empty, staying on the page that shows, and puts the dragged icon down.
    /// A folder the icon was dragged out of, hidden since, closes for good.
    private func finishDrop(with dropped: HomeLayout) {
        dropWatchdog?.cancel()
        dropWatchdog = nil
        var final = dropped
        final.removeEmptyFolders()
        let currentPage = page ?? 0
        let emptyPagesBefore = final.pages.prefix(currentPage).count(where: \.isEmpty)
        final.removeEmptyPages()
        layout = final
        drag = nil
        isDropping = false
        isDroppingIntoFolder = false
        if !isFolderShown {
            openFolderID = nil
        }
        page = min(max(currentPage - emptyPagesBefore, 0), final.pages.count - 1)
        narrowBuiltPages()
        HomeLayoutStorage.save(final)
    }

    /// Where the dragged icon goes if dropped at `center` now: a place in the
    /// open folder while it's over it, back where it was going when it was
    /// let go beside the folder before the folder let it out, or a place on
    /// the Home Screen.
    private func dropTarget(at center: CGPoint, metrics: HomeMetrics) -> HomeSlot {
        guard let openFolderID, isFolderShown else {
            return dropSlot(at: center, metrics: metrics)
        }
        let folderMetrics = HomeFolderMetrics(metrics)
        guard folderMetrics.holds(center) else {
            return drag?.target ?? dropSlot(at: center, metrics: metrics)
        }
        return folderSlot(openFolderID, at: center, folderMetrics: folderMetrics)
    }

    /// The place in an open folder nearest to `center`, on the folder's page
    /// showing. A folder has no gaps, so a place past its last icon means its end.
    private func folderSlot(_ id: String, at center: CGPoint, folderMetrics: HomeFolderMetrics) -> HomeSlot {
        var others = layout
        if let drag {
            others.remove(drag.item)
        }
        let count = others.folders[id]?.items.count ?? 0
        let index = (folderPage ?? 0) * HomeFolder.iconsPerPage + folderMetrics.index(nearest: center)
        return .folder(id, index: min(index, count))
    }

    /// Where an icon held at `center` drops: in the dock when it's over it and
    /// the dock has room, or else in the cell of the page showing that
    /// it's over — an empty cell takes it as it is, gaps and all, and a
    /// full one takes it beside its icon, before it over its left half
    /// and after it over its right, the icons there making room.
    private func dropSlot(at center: CGPoint, metrics: HomeMetrics) -> HomeSlot {
        guard let drag else {
            return .page(page ?? 0, index: 0)
        }
        var others = layout
        others.remove(drag.item)
        // An iPad's dock glass fits what it holds, so a dragged icon reaches
        // the dock where the glass would be with it inside, one place wider.
        // A widget stays on the pages, and so does an icon when the dock is
        // full.
        if !drag.item.isWidget, metrics.dockContains(center, dockContentsHolding(oneMoreThan: others)) {
            guard others.dock.count < HomeLayout.dockCapacity else {
                return drag.target
            }
            guard let spot = dockIcon(near: center, in: drag.preview, metrics: metrics) else {
                return .dock(0)
            }
            let isBefore = metrics.isDockVertical ? center.y < spot.center.y : center.x < spot.center.x
            return slot(beside: spot, isBefore: isBefore, among: others.dock, at: center, metrics: metrics) { .dock($0) }
        }
        let page = page ?? 0
        let pageMetrics = others.metrics(forPage: page, on: metrics)
        // A block lands at the legal origin its frame overlaps
        // most: in bounds, on an even column when wider than
        // one place, and never a cell its span can't start
        // at — so the preview (which displaces whatever
        // stands there) can never overlap (2.0.0.44).
        if isBlock(drag.item) {
            return blockTarget(for: drag.item, at: center, page: page, metrics: pageMetrics)
        }
        let place = pageMetrics.gridIndex(nearest: gridPoint(for: center, metrics: pageMetrics))
        let grid = others.grid(forPage: page, on: metrics)
        guard let occupantIndex = grid.item(covering: place),
              let occupantOrigin = grid.origins[occupantIndex],
              page < others.pages.count else {
            return .pageCell(page, column: place % pageMetrics.columns, row: place / pageMetrics.columns)
        }
        let occupant = others.pages[page][occupantIndex]
        let occupantSpan = HomePageGrid.span(of: occupant, widgets: others.widgets, folders: others.folders)
        let occupantCenter = others.center(ofPage: page, index: occupantIndex, on: metrics)
        let beforePlace = occupantOrigin
        let afterPlace = occupantOrigin + occupantSpan.columns
        // Over the middle of the icon it's already beside, the dragged
        // icon stays where it is rather than swap sides as the finger
        // wavers.
        if let spot = pageIcon(near: center, in: drag.preview, metrics: metrics),
           isOverIcon(spot, center, metrics: metrics),
           case .pageCell(let targetPage, let column, let row) = drag.target, targetPage == page {
            let targetPlace = row * pageMetrics.columns + column
            if targetPlace == beforePlace || targetPlace == afterPlace {
                return drag.target
            }
        }
        let targetPlace = center.x < occupantCenter.x ? beforePlace : afterPlace
        return .pageCell(page, column: targetPlace % pageMetrics.columns, row: targetPlace / pageMetrics.columns)
    }

    /// Where the dragged icon goes when held near another, which `others`
    /// lists with the icons around it, the dragged one left out, and `place`
    /// turns a position among them into a slot: before it
    /// when held over its left half, after it over its right half. So the
    /// icon the finger moves toward stays put, and the dragged icon can reach
    /// it to go in. Over the middle of an icon it's already beside, the
    /// dragged icon stays where it is rather than swap sides as the finger
    /// wavers, and over its own place, it stays there.
    private func slot(
        beside spot: HomeIconSpot,
        isBefore: Bool,
        among others: [HomeItem],
        at center: CGPoint,
        metrics: HomeMetrics,
        place: (Int) -> HomeSlot
    ) -> HomeSlot {
        guard let drag, spot.item != drag.item, let index = others.firstIndex(of: spot.item) else {
            return place(min(spot.index, others.count))
        }
        let before = place(index)
        let after = place(index + 1)
        // Held over a widget or a big folder, or holding one over
        // something, the two trade places, as on iOS: the dragged one goes
        // where the other was, after it when it came before it, and before
        // it otherwise.
        if isBlock(drag.item) || isBlock(spot.item) {
            let page = page ?? 0
            let order = page < layout.pages.count ? layout.pages[page] : []
            if let dragged = order.firstIndex(of: drag.item), let held = order.firstIndex(of: spot.item) {
                return dragged < held ? after : before
            }
            return isBefore ? before : after
        }
        if isOverIcon(spot, center, metrics: metrics), drag.target == before || drag.target == after {
            return drag.target
        }
        return isBefore ? before : after
    }

    /// Where a dragged block goes if dropped at `center`: the
    /// legal origin — its span in bounds, on an even column
    /// when wider than one place — whose frame the block's
    /// own frame overlaps most, ties going to the origin
    /// nearest the current target so the choice doesn't
    /// flicker between equals (2.0.0.44).
    private func blockTarget(for item: HomeItem, at center: CGPoint, page: Int, metrics: HomeMetrics) -> HomeSlot {
        let span = HomePageGrid.span(of: item, widgets: layout.widgets, folders: layout.folders)
        let draggedSize = metrics.widgetFrame(origin: 0, span: span).size
        let dragged = CGRect(x: center.x - draggedSize.width / 2, y: center.y - draggedSize.height / 2,
                             width: draggedSize.width, height: draggedSize.height)
        var best: (place: Int, overlap: CGFloat, distance: CGFloat)?
        for place in 0..<(metrics.columns * metrics.rows) {
            let column = place % metrics.columns
            let row = place / metrics.columns
            guard column + span.columns <= metrics.columns, row + span.rows <= metrics.rows,
                  span.columns == 1 || column % 2 == 0 else {
                continue
            }
            let frame = metrics.widgetFrame(origin: place, span: span)
            let overlap = dragged.intersection(frame)
            let area = overlap.isNull ? 0 : overlap.width * overlap.height
            let distance = hypot(frame.midX - center.x, frame.midY - center.y)
            if let current = best {
                if area > current.overlap + 0.5 || (abs(area - current.overlap) <= 0.5 && distance < current.distance) {
                    best = (place, area, distance)
                }
            } else {
                best = (place, area, distance)
            }
        }
        let place = best?.place ?? 0
        return .pageCell(page, column: place % metrics.columns, row: place / metrics.columns)
    }

    /// Whether an item takes a block of the page's places: a widget, or a
    /// big folder.
    private func isBlock(_ item: HomeItem) -> Bool {
        switch item {
        case .widget:
            true
        case .folder(let id):
            layout.folders[id]?.isBig == true
        case .app, .settings, .sources:
            false
        }
    }

    /// The icon or widget on the page showing at the place nearest to
    /// `center`, as `shown` has them, or nil when that place is free. A
    /// dragged widget or big folder is placed by its top left place, as
    /// iOS moves widgets.
    private func pageIcon(near center: CGPoint, in shown: HomeLayout, metrics: HomeMetrics) -> HomeIconSpot? {
        let current = page ?? 0
        guard current < shown.pages.count else {
            return nil
        }
        let pageMetrics = shown.metrics(forPage: current, on: metrics)
        let place = pageMetrics.gridIndex(nearest: gridPoint(for: center, metrics: pageMetrics))
        // One grid build answers the item, its center and
        // its frame; asking the layout for each rebuilt it
        // every time (2.0.0.43).
        let grid = shown.grid(forPage: current, on: metrics)
        guard let index = grid.item(covering: place), index < grid.origins.count, let origin = grid.origins[index] else {
            return nil
        }
        let item = shown.pages[current][index]
        let frame: CGRect?
        let itemCenter: CGPoint
        switch item {
        case .widget(let id):
            // The frame stays nil for a widget, as it was:
            // only a big folder's tile counts as covered
            // whole (isOverIcon).
            frame = nil
            itemCenter = shown.widgets[id].map {
                let widgetFrame = pageMetrics.widgetFrame(origin: origin, span: $0.size.span)
                return CGPoint(x: widgetFrame.midX, y: widgetFrame.midY)
            } ?? pageMetrics.iconCenter(at: origin)
        case .folder(let id):
            frame = shown.folders[id].flatMap { $0.isBig ? pageMetrics.folderFrame(origin: origin, span: $0.size.span) : nil }
            itemCenter = frame.map { CGPoint(x: $0.midX, y: $0.midY) } ?? pageMetrics.iconCenter(at: origin)
        case .app, .settings, .sources:
            frame = nil
            itemCenter = pageMetrics.iconCenter(at: origin)
        }
        return HomeIconSpot(
            item: item,
            index: index,
            center: itemCenter,
            frame: frame
        )
    }

    /// The point a dragged item is placed by: its center for an icon, and
    /// for a widget or a big folder the center of its top left place.
    private func gridPoint(for center: CGPoint, metrics: HomeMetrics) -> CGPoint {
        guard let drag else {
            return center
        }
        let span: (columns: Int, rows: Int)
        switch drag.item {
        case .widget(let id):
            guard let widget = layout.widgets[id] else {
                return center
            }
            span = widget.size.span
        case .folder(let id):
            guard let folder = layout.folders[id], folder.isBig else {
                return center
            }
            span = folder.size.span
        case .app, .settings, .sources:
            return center
        }
        return CGPoint(
            x: center.x - Double(span.columns - 1) * metrics.pitch.width / 2,
            y: center.y - Double(span.rows - 1) * metrics.pitch.height / 2
        )
    }

    /// The dock icon nearest to `center`, as `shown` has the icons, or nil
    /// when the dock is empty.
    private func dockIcon(near center: CGPoint, in shown: HomeLayout, metrics: HomeMetrics) -> HomeIconSpot? {
        let contents = dockContents(of: shown)
        let spots = shown.dock.indices.map { index in
            HomeIconSpot(item: shown.dock[index], index: index, center: metrics.dockIconCenter(at: index, in: contents), size: metrics.dockIconSize(contents))
        }
        return spots.min { first, second in
            hypot(first.center.x - center.x, first.center.y - center.y) < hypot(second.center.x - center.x, second.center.y - center.y)
        }
    }

    /// Whether an icon held at `point` is over the icon at `spot` itself,
    /// rather than beside it, which is closer in for a smaller icon, as in
    /// an iPad dock whose icons have shrunk to fit. A big folder is over
    /// its whole tile, so an icon held over any of it goes into it.
    private func isOverIcon(_ spot: HomeIconSpot, _ point: CGPoint, metrics: HomeMetrics) -> Bool {
        if let frame = spot.frame {
            return frame.contains(point)
        }
        let reach = (spot.size ?? metrics.iconSize) * HomeDesign.mergeZone
        return abs(point.x - spot.center.x) <= reach && abs(point.y - spot.center.y) <= reach
    }

    /// What the dock holds with room for one more icon than `others` has in
    /// it, as far as it can hold, for telling whether the icon being dragged
    /// is over it.
    private func dockContentsHolding(oneMoreThan others: HomeLayout) -> HomeDockContents {
        HomeDockContents(icons: min(others.dock.count + 1, HomeLayout.dockCapacity), recents: dockRecents.count)
    }

    /// Bounces the iPad's dock when what's being dragged comes over it and
    /// it can't take it, as iPadOS's does on the Home Screen, once a drag:
    /// a widget, or any icon once the dock is full. Going into an icon there
    /// to make a folder still works.
    private func bounceDockIfRefusing(at center: CGPoint, metrics: HomeMetrics) {
        guard let drag, !drag.hasBouncedDock, !SharedModel.isPhone else {
            return
        }
        var others = layout
        others.remove(drag.item)
        guard drag.item.isWidget || others.dock.count >= HomeLayout.dockCapacity,
              metrics.dockContains(center, dockContentsHolding(oneMoreThan: others)) else {
            return
        }
        bounceDock()
    }

    /// The center of the icon at a slot, on screen. A slot on a page is taken
    /// to be on the page showing, and one in a folder in the open folder.
    private func iconCenter(of slot: HomeSlot, in layout: HomeLayout, metrics: HomeMetrics) -> CGPoint {
        switch slot {
        case .page(_, let index):
            layout.center(ofPage: page ?? 0, index: index, on: metrics)
        case .pageCell(let slotPage, let column, let row):
            // The center of the icon standing in the cell, or of the
            // cell itself when the preview leaves it empty.
            if let index = layout.grid(forPage: slotPage, on: metrics)
                .item(covering: row * layout.metrics(forPage: slotPage, on: metrics).columns + column) {
                layout.center(ofPage: slotPage, index: index, on: metrics)
            } else {
                layout.metrics(forPage: slotPage, on: metrics).iconCenter(at: row * layout.metrics(forPage: slotPage, on: metrics).columns + column)
            }
        case .dock(let index):
            metrics.dockIconCenter(at: index, in: dockContents(of: layout))
        case .folder(_, let index):
            folderIconCenter(at: index, metrics: metrics)
        }
    }

    /// Makes room for the dragged icon at `target` once it has stayed there a
    /// moment.
    private func scheduleReflow(to target: HomeSlot) {
        guard target != pendingTarget else {
            return
        }
        pendingTarget = target
        reflowTask?.cancel()
        guard target != drag?.target else {
            return
        }
        reflowTask = Task { [weak self] in
            try? await Task.sleep(for: HomeDesign.reflowDelay)
            guard !Task.isCancelled else {
                return
            }
            self?.move(to: target)
        }
    }

    private func move(to target: HomeSlot) {
        guard var drag else {
            return
        }
        drag.target = target
        drag.preview = layout.moving(drag.item, with: drag.extras, to: target)
        withAnimation(HomeDesign.reflow) {
            self.drag = drag
        }
    }

    // MARK: Making and filling folders

    /// The icon a dragged one is held over closely enough to go into: an app,
    /// Settings or a folder, on the page showing or in the dock, with the
    /// dragged icon over most of it. A folder being dragged goes into
    /// nothing, as folders don't hold folders.
    private func mergeCandidate(at center: CGPoint, metrics: HomeMetrics) -> HomeItem? {
        guard let drag, !drag.holdsFolder, !drag.item.isWidget else {
            return nil
        }
        let shown = drag.preview
        let spot = if metrics.dockContains(center, dockContents(of: shown)) {
            dockIcon(near: center, in: shown, metrics: metrics)
        } else {
            pageIcon(near: center, in: shown, metrics: metrics)
        }
        guard let spot, spot.item != drag.item, !spot.item.isWidget, isOverIcon(spot, center, metrics: metrics) else {
            return nil
        }
        return spot.item
    }

    /// Makes ready to put the dragged icon into `candidate` once it has
    /// hovered there a moment, and opens a folder hovered over a little
    /// longer, so the icon can go in at a place of its choosing.
    private func scheduleMerge(into candidate: HomeItem) {
        guard candidate != pendingMerge else {
            return
        }
        cancelMerge()
        pendingMerge = candidate
        mergeTask = Task { [weak self] in
            try? await Task.sleep(for: HomeDesign.mergeDelay)
            guard !Task.isCancelled, let self, var drag = self.drag else {
                return
            }
            drag.mergeTarget = candidate
            withAnimation(HomeDesign.mergeHighlight) {
                self.drag = drag
            }
            guard case .folder(let id) = candidate else {
                return
            }
            try? await Task.sleep(for: HomeDesign.folderHoverOpenDelay)
            guard !Task.isCancelled else {
                return
            }
            openFolderWithDrag(id)
        }
    }

    /// Stops making ready to put the dragged icon into another.
    private func cancelMerge() {
        pendingMerge = nil
        mergeTask?.cancel()
        mergeTask = nil
        guard var drag, drag.mergeTarget != nil else {
            return
        }
        drag.mergeTarget = nil
        withAnimation(HomeDesign.mergeHighlight) {
            self.drag = drag
        }
    }

    /// Opens the folder a dragged icon has hovered over, so it can be dropped
    /// in at a place of its choosing. The icon goes in at the folder's end
    /// to begin with, so it stays in wherever it's let go while the folder is
    /// open; held outside the folder, the folder lets it out again.
    private func openFolderWithDrag(_ id: String) {
        // An icon dragged out of a folder has its drag in that folder's view,
        // which another folder opening would take away, freezing the drag.
        // It goes into the end of the folder it's held over instead, when let
        // go there.
        guard openFolderID == nil || openFolderID == id else {
            return
        }
        guard var drag, let items = layout.folders[id]?.items else {
            return
        }
        logFolderMerge("openFolderWithDrag folder=\(id) item=\(drag.item.id)")
        pendingMerge = nil
        mergeTask = nil
        reflowTask?.cancel()
        reflowTask = nil
        stopPageTurn()
        let target = HomeSlot.folder(id, index: items.count(where: { $0 != drag.item }))
        drag.mergeTarget = nil
        drag.target = target
        drag.preview = layout.moving(drag.item, with: drag.extras, to: target)
        pendingTarget = target
        self.drag = drag
        openFolder(id)
    }

    // MARK: Turning pages while dragging

    /// Starts turning pages while the finger holds the icon at the left or
    /// right side of the screen, and stops when it moves away.
    private func updatePageTurn(at finger: CGPoint, metrics: HomeMetrics) {
        let edge = HomeDesign.pageTurnEdge
        let direction = if metrics.dockContains(finger, dockContents) {
            0
        } else if finger.x < edge {
            -1
        } else if finger.x > metrics.size.width - edge {
            1
        } else {
            0
        }
        guard direction != pageTurnDirection else {
            return
        }
        stopPageTurn()
        pageTurnDirection = direction
        guard direction != 0 else {
            return
        }
        pageTurnTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: HomeDesign.pageTurnDelay)
                guard !Task.isCancelled else {
                    return
                }
                self?.turnPage(by: direction)
            }
        }
    }

    /// Turns a page while an icon is dragged, as a second finger's
    /// swipe across the pages asks: the same turn holding the icon at
    /// the screen's edge makes, at once instead of after the edge's
    /// wait. The icon stays grabbed throughout.
    func swipePageWhileDragging(by direction: Int) {
        guard drag != nil, !isDropping, direction != 0 else {
            return
        }
        stopPageTurn()
        turnPage(by: direction)
    }

    private func stopPageTurn() {
        pageTurnTask?.cancel()
        pageTurnTask = nil
        pageTurnDirection = 0
    }

    /// Turns to the next or previous page with the dragged icon. Past the last
    /// page a new one opens, unless the last page holds only the dragged icon.
    private func turnPage(by direction: Int) {
        guard let drag, let metrics, !isFolderShown else {
            return
        }
        let next = (page ?? 0) + direction
        let pages = drag.preview.pages
        guard next >= 0 else {
            return
        }
        if next >= pages.count {
            let lastPageHasOtherIcons = pages.last?.contains { $0 != drag.item } ?? false
            guard next == pages.count, lastPageHasOtherIcons else {
                return
            }
        }

        var others = layout
        others.remove(drag.item)
        let nextMetrics = others.metrics(forPage: next, on: metrics)
        let place = nextMetrics.gridIndex(nearest: gridPoint(for: liftedIconCenter, metrics: nextMetrics))
        let target = HomeSlot.pageCell(next, column: place % nextMetrics.columns, row: place / nextMetrics.columns)
        reflowTask?.cancel()
        pendingTarget = target
        cancelMerge()
        var turned = drag
        turned.target = target
        turned.preview = layout.moving(drag.item, with: drag.extras, to: target)
        turned.mergeTarget = nil
        // The page it turns to is built before the turn, and
        // the page itself animates on its own clock rather
        // than inside the reflow spring (2.0.0.43).
        includeInBuiltPages(page ?? 0, next)
        withAnimation(HomeDesign.reflow) {
            self.drag = turned
        }
        withAnimation(.easeInOut(duration: 0.3)) {
            page = next
        }
    }

    // MARK: Removing

    /// Asks whether to delete the app behind an icon, or to remove a widget,
    /// as its minus badge does.
    func requestRemoval(of item: HomeItem) {
        if item.isWidget {
            pendingWidgetRemoval = item
            return
        }
        guard case .app(let key) = item, let app = apps[key] else {
            return
        }
        pendingRemoval = app
    }

    /// Asks whether to delete an app, as Remove App does.
    func requestRemoval(of app: LCAppModel) {
        pendingRemoval = app
    }

    /// The question asked before an app is deleted.
    var removalTitle: String {
        "zc.home.deleteTitle %@".localizeWithFormat(pendingRemoval?.displayName ?? "")
    }

    /// Deletes an app, and its data unless the person chose to keep it.
    func removeApp(_ app: LCAppModel, deletingData: Bool) {
        Task {
            await coordinator.uninstall(app, deletingData: deletingData)
        }
    }

    /// Whether an icon shows a minus badge in edit mode. Settings, Sources
    /// and folders can't be removed, and a shared app has to be made private
    /// again in its settings first, as in LiveContainer.
    func isRemovable(_ item: HomeItem) -> Bool {
        guard case .app(let key) = item, let app = apps[key] else {
            return false
        }
        return !app.uiIsShared
    }
}
