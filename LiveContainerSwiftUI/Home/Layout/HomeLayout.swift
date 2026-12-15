//
//  HomeLayout.swift
//  LiveContainerSwiftUI
//

import Foundation

/// Where everything sits: the pages, each holding up to 24 icons in order on
/// an iPhone and 30 on an iPad, or fewer around its widgets, the dock, holding
/// up to 4 on an iPhone and on an iPad as many as iPadOS's holds, the
/// folders, whose icons sit on the pages or in the dock as an app's do, and
/// the widgets, which sit on the pages only. A page's icons sit in cells of
/// their own where they have them (see `cells`), gaps and all, as iOS 27
/// lets a person leave them; one without a cell fills in from the top left
/// around the widgets, as HomePageGrid places it. HomeLayoutStorage saves
/// it as JSON.
struct HomeLayout: Codable, Equatable, Sendable {
    /// How many icons fit in the dock: 4 on an iPhone, as on iOS, and on an
    /// iPad as many as iPadOS's dock holds there, 20 on most, whose icons
    /// shrink to fit across the screen. It is the device's, not the
    /// window's, so turning or resizing never pushes an icon out of the dock.
    static var dockCapacity: Int {
        SharedModel.isPhone ? 4 : HomePadDock.capacity(showsRecents: HomeDockRecents.isEnabled)
    }

    /// The pages, left to right. There is always at least one, even if empty.
    var pages: [[HomeItem]]
    /// The dock's icons, left to right.
    var dock: [HomeItem]
    /// The folders, by the id their icon carries.
    var folders: [String: HomeFolder]
    /// The widgets, by the id their item carries.
    var widgets: [String: HomeWidget]
    /// The cell each page item sits in, by its id: where a person put
    /// it, gaps and all. An item without one fills in order, as pages
    /// did before cells came; `materializeCells()` gives every page
    /// item the cell its filling order already puts it in, so a layout
    /// saved before cells came opens exactly as it looked.
    var cells: [String: HomeCell] = [:]

    /// A layout with one empty page and Settings in the dock, which is where a
    /// first launch starts before the apps are added.
    init(pages: [[HomeItem]] = [[]], dock: [HomeItem] = [.settings], folders: [String: HomeFolder] = [:], widgets: [String: HomeWidget] = [:], cells: [String: HomeCell] = [:]) {
        self.pages = pages.isEmpty ? [[]] : pages
        self.dock = dock
        self.folders = folders
        self.widgets = widgets
        self.cells = cells
    }

    private enum CodingKeys: String, CodingKey {
        case pages
        case dock
        case folders
        case widgets
        case cells
    }

    /// Reads a saved layout. One saved before folders, widgets or cells
    /// came has none of them; its icons take the cells their filling
    /// order puts them in, and a folder saved at a size no longer
    /// offered (1×2, 2×1) comes back 2×2.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        pages = try container.decode([[HomeItem]].self, forKey: .pages)
        dock = try container.decode([HomeItem].self, forKey: .dock)
        folders = try container.decodeIfPresent([String: HomeFolder].self, forKey: .folders) ?? [:]
        widgets = try container.decodeIfPresent([String: HomeWidget].self, forKey: .widgets) ?? [:]
        cells = try container.decodeIfPresent([String: HomeCell].self, forKey: .cells) ?? [:]
        for id in Array(folders.keys) where folders[id]?.size == .oneByTwo || folders[id]?.size == .twoByOne {
            folders[id]?.size = .twoByTwo
        }
        // 4×4 was retired in 2.0.0.45 (too little used): a folder
        // saved at that size comes back 4×2, keeping every app in
        // it and its place — shrinking only frees cells.
        for id in Array(folders.keys) where folders[id]?.size == .fourByFour {
            folders[id]?.size = .fourByTwo
        }
        materializeCells()
    }

    /// The apps in Home Screen order: page by page, then the dock, each
    /// folder's apps where the folder is.
    var appKeysInOrder: [String] {
        (pages.flatMap { $0 } + dock).flatMap(contents).compactMap { item in
            if case .app(let key) = item {
                key
            } else {
                nil
            }
        }
    }

    /// An icon, or the icons in it when it is a folder.
    private func contents(of item: HomeItem) -> [HomeItem] {
        if case .folder(let id) = item {
            folders[id]?.items ?? []
        } else {
            [item]
        }
    }

    /// Whether an icon is in the dock, or in a folder there.
    func isInDock(_ item: HomeItem) -> Bool {
        dock.contains { $0 == item || contents(of: $0).contains(item) }
    }

    /// Where an item is, or nil when it isn't in the layout: on a page, in
    /// the dock, or in a folder.
    func slot(of item: HomeItem) -> HomeSlot? {
        if let index = dock.firstIndex(of: item) {
            return .dock(index)
        }
        for (page, items) in pages.enumerated() {
            if let index = items.firstIndex(of: item) {
                return .page(page, index: index)
            }
        }
        for (id, folder) in folders {
            if let index = folder.items.firstIndex(of: item) {
                return .folder(id, index: index)
            }
        }
        return nil
    }

    /// The slot a new app takes: the first free cell on the first page
    /// that has one, or the first cell of a new page when every page is
    /// full. The slot names a position among the page's items — where
    /// the new app goes in reading order — for the icon that holds its
    /// place while it installs.
    var nextFreeSlot: HomeSlot {
        for page in pages.indices {
            let shape = Self.primaryShape(withWidgets: pages[page].contains(where: \.isWidget))
            let grid = HomePageGrid(items: pages[page], widgets: widgets, folders: folders,
                                    columns: shape.columns, rows: shape.rows, cells: cells)
            if let free = grid.firstFreePlace(span: (1, 1)) {
                let index = grid.origins.count(where: { ($0 ?? .max) < free })
                return .page(page, index: index)
            }
        }
        return .page(pages.count, index: 0)
    }

    /// The grid a page's cells are counted in: the first of the shapes
    /// it lays out in, portrait's, so a cell means the same place
    /// whichever way the device turns — one that falls outside a
    /// turned grid fills in order there instead.
    static func primaryShape(withWidgets: Bool) -> (columns: Int, rows: Int) {
        gridShapes(withWidgets: withWidgets)[0]
    }

    /// The grids a page has to fit, which iOS lays its icons and widgets out
    /// in: an iPhone's 4 by 6; an iPad's 5 by 6 in portrait and 6 by 5 in
    /// landscape, or 4 by 6 and 6 by 4 for a page with widgets, as iPadOS
    /// lays those out.
    static func gridShapes(withWidgets: Bool) -> [(columns: Int, rows: Int)] {
        if SharedModel.isPhone {
            [(4, 6)]
        } else if withWidgets {
            [(4, 6), (6, 4)]
        } else {
            [(5, 6), (6, 5)]
        }
    }

    /// Whether a page's items all fit on it, either way up.
    func fits(_ items: [HomeItem]) -> Bool {
        let withWidgets = items.contains(where: \.isWidget)
        return Self.gridShapes(withWidgets: withWidgets).allSatisfy { shape in
            HomePageGrid(items: items, widgets: widgets, folders: folders, columns: shape.columns, rows: shape.rows, cells: cells).fitsAll
        }
    }

    /// The folder sizes a page can hold, smallest first: the ones that fit
    /// every grid a page lays out in, with widgets or without, either way
    /// up, so a folder keeps its size when a widget joins its page or the
    /// device turns. On an iPhone's 4 by 6 page that leaves out 4x8, which
    /// is taller than the page. 1×2 and 2×1 are no longer offered: their
    /// tiles read as capsules beside the square ones.
    static var offeredFolderSizes: [HomeFolderSize] {
        let shapes = gridShapes(withWidgets: true) + gridShapes(withWidgets: false)
        return HomeFolderSize.allCases.filter { size in
            // 4×4 retired in 2.0.0.45: too little used to keep.
            size != .oneByTwo && size != .twoByOne && size != .fourByFour
                && shapes.allSatisfy { size.fits(columns: $0.columns, rows: $0.rows) }
        }
    }

    /// Gives a folder a new size. On a page, the icons that no longer fit
    /// beside it move on to the next pages, as after a widget grew, the
    /// folder itself staying where it is. A size no page can hold is
    /// refused, leaving the layout as it was.
    mutating func setFolderSize(_ id: String, _ size: HomeFolderSize) {
        guard folders[id] != nil, Self.offeredFolderSizes.contains(size) else {
            return
        }
        folders[id]?.size = size
        respill(keeping: .folder(id))
    }

    /// Adds an item in the first free cell, as a new app takes its
    /// place: the first page with room, its first gap.
    mutating func append(_ item: HomeItem) {
        remove(item)
        let span = HomePageGrid.span(of: item, widgets: widgets, folders: folders)
        for page in pages.indices {
            let shape = Self.primaryShape(withWidgets: pages[page].contains(where: \.isWidget) || item.isWidget)
            let grid = HomePageGrid(items: pages[page], widgets: widgets, folders: folders,
                                    columns: shape.columns, rows: shape.rows, cells: cells)
            if let free = grid.firstFreePlace(span: span) {
                place(item, onPage: page, atPlace: free)
                return
            }
        }
        pages.append([])
        place(item, onPage: pages.count - 1, atPlace: 0)
    }

    /// Takes an item out, wherever it is, a folder included. The page or
    /// folder it leaves can end up empty; `removeEmptyPages()` and
    /// `removeEmptyFolders()` tidy that up. A widget's settings stay, for
    /// it to go back in elsewhere; `removeWidget(_:)` takes it away for good.
    mutating func remove(_ item: HomeItem) {
        cells[item.id] = nil
        dock.removeAll { $0 == item }
        for page in pages.indices {
            pages[page].removeAll { $0 == item }
        }
        for id in Array(folders.keys) {
            folders[id]?.items.removeAll { $0 == item }
        }
    }

    /// Puts an item at a slot. On a page, the item takes the place the
    /// slot names — a cell, or the place of the icon at the slot's
    /// position — and the icons in its way move on to the next places
    /// that fit them, as icons made room before cells came; one that
    /// fits nowhere on the page goes to the next page's first free
    /// cell. Returns false, leaving the layout as it was, when the dock
    /// is full or a folder would go into a folder. An item for a folder
    /// that's gone takes the first free cell instead.
    @discardableResult
    mutating func insert(_ item: HomeItem, at slot: HomeSlot) -> Bool {
        switch slot {
        case .dock(let index):
            guard dock.count < Self.dockCapacity, !item.isWidget else {
                return false
            }
            remove(item)
            dock.insert(item, at: min(max(index, 0), dock.count))
        case .page(let page, let index):
            let page = max(page, 0)
            while pages.count <= page {
                pages.append([])
            }
            remove(item)
            let shape = Self.primaryShape(withWidgets: pages[page].contains(where: \.isWidget) || item.isWidget)
            let grid = HomePageGrid(items: pages[page], widgets: widgets, folders: folders,
                                    columns: shape.columns, rows: shape.rows, cells: cells)
            let span = HomePageGrid.span(of: item, widgets: widgets, folders: folders)
            let place: Int
            if index >= 0, index < grid.origins.count, let origin = grid.origins[index] {
                place = origin
            } else {
                let lastOrigin = grid.origins.compactMap { $0 }.max() ?? -1
                place = grid.firstFreePlace(span: span, from: lastOrigin + 1)
                    ?? grid.firstFreePlace(span: span)
                    ?? shape.columns * shape.rows
            }
            self.place(item, onPage: page, atPlace: place)
        case .pageCell(let page, let column, let row):
            let page = max(page, 0)
            while pages.count <= page {
                pages.append([])
            }
            remove(item)
            let shape = Self.primaryShape(withWidgets: pages[page].contains(where: \.isWidget) || item.isWidget)
            // Cells are counted in the primary shape; a drop measured in
            // a turned grid keeps its row and clamps its column in.
            self.place(item, onPage: page, atPlace: row * shape.columns + min(column, shape.columns - 1))
        case .folder(let id, let index):
            guard !item.isFolder, !item.isWidget else {
                return false
            }
            guard folders[id] != nil else {
                append(item)
                return true
            }
            remove(item)
            // The count is taken after the removal: an item
            // already in this folder leaves it one shorter,
            // and inserting at the old count would be past
            // its end.
            let count = folders[id]?.items.count ?? 0
            folders[id]?.items.insert(item, at: min(max(index, 0), count))
        }
        return true
    }

    /// Puts an item on a page at a place, moving the icons in its way
    /// on: each takes the first place at or after its own that fits it
    /// once the item and the icons before it stand, and one that fits
    /// nowhere on the page goes to the next page's first free cell, on
    /// from there while pages overflow in turn. The item must not be
    /// in the layout already.
    private mutating func place(_ item: HomeItem, onPage page: Int, atPlace desired: Int) {
        materializeCells()
        let shape = Self.primaryShape(withWidgets: pages[page].contains(where: \.isWidget) || item.isWidget)
        let span = HomePageGrid.span(of: item, widgets: widgets, folders: folders)
        // The item takes the place it was dropped at — the first place
        // at or after it that its span can start at — occupied or not:
        // the icons there make room below. Only a span no place on the
        // page can start sends it on to the next page.
        func validPlace(from start: Int) -> Int? {
            for candidate in max(start, 0)..<(shape.columns * shape.rows) {
                let column = candidate % shape.columns
                let row = candidate / shape.columns
                if column + span.columns <= shape.columns, row + span.rows <= shape.rows,
                   span.columns == 1 || column % 2 == 0 {
                    return candidate
                }
            }
            return nil
        }
        guard let origin = validPlace(from: desired) ?? validPlace(from: 0) else {
            // No room on this page: the next page's first free cell.
            if page + 1 == pages.count {
                pages.append([])
            }
            place(item, onPage: page + 1, atPlace: 0)
            return
        }
        // The icons standing at or after the item's place, in reading
        // order, make room: each re-takes the first place at or after
        // its own that still fits it. Those before it stand untouched,
        // gaps and all.
        var assigned: [String: Int] = [item.id: origin]
        var occupants = [String?](repeating: nil, count: shape.columns * shape.rows)
        func mark(_ placed: HomeItem, at place: Int) {
            let span = HomePageGrid.span(of: placed, widgets: widgets, folders: folders)
            for down in 0..<span.rows {
                for across in 0..<span.columns {
                    occupants[(place / shape.columns + down) * shape.columns + place % shape.columns + across] = placed.id
                }
            }
        }
        func fitsAt(_ placed: HomeItem, _ place: Int) -> Bool {
            let span = HomePageGrid.span(of: placed, widgets: widgets, folders: folders)
            let column = place % shape.columns
            let row = place / shape.columns
            guard place >= 0, column + span.columns <= shape.columns, row + span.rows <= shape.rows else {
                return false
            }
            if span.columns > 1, column % 2 != 0 {
                return false
            }
            return (0..<span.rows).allSatisfy { down in
                (0..<span.columns).allSatisfy { across in
                    occupants[(row + down) * shape.columns + column + across] == nil
                }
            }
        }
        mark(item, at: origin)
        var spilled: [HomeItem] = []
        let grid = HomePageGrid(items: pages[page], widgets: widgets, folders: folders,
                                columns: shape.columns, rows: shape.rows, cells: cells)
        let standing = pages[page].enumerated().compactMap { index, standing -> (item: HomeItem, origin: Int)? in
            grid.origins[index].map { (standing, $0) }
        }
        // An icon standing before the item's place still makes room when
        // its block reaches into the item's: only the icons clear of it
        // stand untouched.
        func overlapsItem(_ entry: (item: HomeItem, origin: Int)) -> Bool {
            let other = HomePageGrid.span(of: entry.item, widgets: widgets, folders: folders)
            let column = entry.origin % shape.columns
            let row = entry.origin / shape.columns
            let itemColumn = origin % shape.columns
            let itemRow = origin / shape.columns
            return column < itemColumn + span.columns && itemColumn < column + other.columns
                && row < itemRow + span.rows && itemRow < row + other.rows
        }
        for entry in standing where entry.origin < origin && !overlapsItem(entry) {
            assigned[entry.item.id] = entry.origin
            mark(entry.item, at: entry.origin)
        }
        for entry in standing where entry.origin >= origin || overlapsItem(entry) {
            var placed: Int?
            for candidate in entry.origin..<(shape.columns * shape.rows) where fitsAt(entry.item, candidate) {
                placed = candidate
                break
            }
            if let placed {
                assigned[entry.item.id] = placed
                mark(entry.item, at: placed)
            } else {
                spilled.append(entry.item)
            }
        }
        for (id, place) in assigned {
            cells[id] = HomeCell(column: place % shape.columns, row: place / shape.columns)
        }
        pages[page] = (pages[page] + [item])
            .filter { !spilled.contains($0) }
            .sorted { (assigned[$0.id] ?? .max) < (assigned[$1.id] ?? .max) }
        for overflow in spilled {
            cells[overflow.id] = nil
            if page + 1 == pages.count {
                pages.append([])
            }
            let nextShape = Self.primaryShape(withWidgets: pages[page + 1].contains(where: \.isWidget) || overflow.isWidget)
            let nextGrid = HomePageGrid(items: pages[page + 1], widgets: widgets, folders: folders,
                                        columns: nextShape.columns, rows: nextShape.rows, cells: cells)
            let overflowSpan = HomePageGrid.span(of: overflow, widgets: widgets, folders: folders)
            place(overflow, onPage: page + 1, atPlace: nextGrid.firstFreePlace(span: overflowSpan) ?? 0)
        }
    }

    /// Gives every page item the cell its place already is, for the
    /// ones without one, and forgets the cells of items no longer on a
    /// page. A layout saved before cells came opens exactly as it
    /// looked, and from then on its icons can be left with gaps.
    mutating func materializeCells() {
        var onPages = Set<String>()
        for page in pages.indices {
            let shape = Self.primaryShape(withWidgets: pages[page].contains(where: \.isWidget))
            let grid = HomePageGrid(items: pages[page], widgets: widgets, folders: folders,
                                    columns: shape.columns, rows: shape.rows, cells: cells)
            for (index, item) in pages[page].enumerated() {
                onPages.insert(item.id)
                if cells[item.id] == nil, let origin = grid.origins[index] {
                    cells[item.id] = HomeCell(column: origin % shape.columns, row: origin / shape.columns)
                }
            }
        }
        cells = cells.filter { onPages.contains($0.key) }
    }

    /// Makes a folder where `target` is, on a page or in the dock, holding
    /// `target` and then `item`, which leaves wherever it was. Returns the
    /// folder's icon, or nil, leaving the layout as it was, when `target` isn't
    /// on a page or in the dock, or either is a folder.
    mutating func makeFolder(of target: HomeItem, adding item: HomeItem, named name: String) -> HomeItem? {
        guard target != item, !target.isFolder, !item.isFolder, !target.isWidget, !item.isWidget else {
            return nil
        }
        var updated = self
        let targetCell = updated.cells[target.id]
        updated.remove(item)
        let id = UUID().uuidString
        let folder = HomeItem.folder(id)
        switch updated.slot(of: target) {
        case .dock(let index)?:
            updated.dock[index] = folder
        case .page(let page, let index)?:
            updated.pages[page][index] = folder
            // The folder stands where its first icon stood.
            updated.cells[folder.id] = targetCell
            updated.cells[target.id] = nil
        case .folder?, .pageCell?, nil:
            return nil
        }
        updated.folders[id] = HomeFolder(name: name, items: [target, item])
        self = updated
        return folder
    }

    /// Removes the folders with no icons left, and their icons.
    mutating func removeEmptyFolders() {
        let empty = Set(folders.filter { $0.value.items.isEmpty }.keys)
        guard !empty.isEmpty else {
            return
        }
        folders = folders.filter { !empty.contains($0.key) }
        let isEmptyFolder = { (item: HomeItem) -> Bool in
            if case .folder(let id) = item {
                empty.contains(id)
            } else {
                false
            }
        }
        dock.removeAll(where: isEmptyFolder)
        for page in pages.indices {
            pages[page].removeAll(where: isEmptyFolder)
        }
        for id in empty {
            cells[HomeItem.folder(id).id] = nil
        }
    }

    /// The layout with an item moved to a slot, as it would look if dropped
    /// there. Empty pages stay, so the pages don't shift under the finger while
    /// the item is being dragged.
    func moving(_ item: HomeItem, to slot: HomeSlot) -> HomeLayout {
        var moved = self
        moved.remove(item)
        if !moved.insert(item, at: slot), let origin = self.slot(of: item) {
            // The dock was full: leave the item where it was.
            moved.insert(item, at: origin)
        }
        return moved
    }

    /// The layout with an item moved to a slot and the items that joined it
    /// right after it, in order, as iOS puts down a stack of icons: on a
    /// page, each takes the next free cell after the one before it. One
    /// that doesn't fit there, past a full dock or a folder in a folder,
    /// goes to the first free cell instead.
    func moving(_ item: HomeItem, with extras: [HomeItem], to slot: HomeSlot) -> HomeLayout {
        guard !extras.isEmpty else {
            return moving(item, to: slot)
        }
        var moved = self
        for extra in extras {
            moved.remove(extra)
        }
        moved = moved.moving(item, to: slot)
        guard var last = moved.slot(of: item) else {
            return moved
        }
        var previous = item
        for extra in extras {
            if case .page(let page, _)? = moved.slot(of: previous) {
                // The next free cell after the icon before it on the page.
                let shape = Self.primaryShape(withWidgets: moved.pages[page].contains(where: \.isWidget) || extra.isWidget)
                let grid = HomePageGrid(items: moved.pages[page], widgets: moved.widgets, folders: moved.folders,
                                        columns: shape.columns, rows: shape.rows, cells: moved.cells)
                let span = HomePageGrid.span(of: extra, widgets: moved.widgets, folders: moved.folders)
                let after = moved.slot(of: previous).flatMap { slot -> Int? in
                    guard case .page(_, let index) = slot, index < grid.origins.count else {
                        return nil
                    }
                    return grid.origins[index]
                } ?? 0
                if let free = grid.firstFreePlace(span: span, from: after + 1) ?? grid.firstFreePlace(span: span) {
                    moved.insert(extra, at: .pageCell(page, column: free % shape.columns, row: free / shape.columns))
                } else {
                    moved.append(extra)
                }
                previous = extra
                last = moved.slot(of: extra) ?? last.following
            } else if moved.insert(extra, at: last.following) {
                last = moved.slot(of: extra) ?? last.following
            } else {
                moved.append(extra)
                last = moved.slot(of: extra) ?? last
            }
        }
        return moved
    }

    /// Moves each page's overflow on to the next pages, as after a widget
    /// grew.
    mutating func respill() {
        var page = 0
        while page < pages.count {
            spill(from: page)
            page += 1
        }
    }

    /// Moves each page's overflow on to the next pages, as after a widget
    /// grew, except that `kept`, the widget that grew, stays in its cell,
    /// as iOS keeps a widget being resized where it is: the icons its
    /// new block covers move to the next places that fit them, and the
    /// ones that fit nowhere go to the next page.
    mutating func respill(keeping kept: HomeItem) {
        if case .page(let page, _)? = slot(of: kept) {
            normalizePage(page, keeping: kept)
        }
        respill()
    }

    /// Puts a page's icons back in order after something on it changed
    /// size: the kept item first, in its cell, then the rest in reading
    /// order, each keeping its cell where it still fits and taking the
    /// first place at or after it that does where it doesn't. One that
    /// fits nowhere goes to the next page's first free cell.
    private mutating func normalizePage(_ page: Int, keeping kept: HomeItem? = nil) {
        materializeCells()
        let shape = Self.primaryShape(withWidgets: pages[page].contains(where: \.isWidget))
        let grid = HomePageGrid(items: pages[page], widgets: widgets, folders: folders,
                                columns: shape.columns, rows: shape.rows, cells: cells)
        var occupants = [String?](repeating: nil, count: shape.columns * shape.rows)
        func fitsAt(_ placed: HomeItem, _ place: Int) -> Bool {
            let span = HomePageGrid.span(of: placed, widgets: widgets, folders: folders)
            let column = place % shape.columns
            let row = place / shape.columns
            guard place >= 0, column + span.columns <= shape.columns, row + span.rows <= shape.rows else {
                return false
            }
            if span.columns > 1, column % 2 != 0 {
                return false
            }
            return (0..<span.rows).allSatisfy { down in
                (0..<span.columns).allSatisfy { across in
                    occupants[(row + down) * shape.columns + column + across] == nil
                }
            }
        }
        func mark(_ placed: HomeItem, at place: Int) {
            let span = HomePageGrid.span(of: placed, widgets: widgets, folders: folders)
            for down in 0..<span.rows {
                for across in 0..<span.columns {
                    occupants[(place / shape.columns + down) * shape.columns + place % shape.columns + across] = placed.id
                }
            }
        }
        var assigned: [String: Int] = [:]
        var spilled: [HomeItem] = []
        let standing = pages[page].enumerated().compactMap { index, item -> (item: HomeItem, origin: Int)? in
            grid.origins[index].map { (item, $0) }
        }
        // The kept item stands first, in its cell where its new span
        // still starts there, else at the first place that fits it.
        var order = standing
        if let kept, let keptIndex = order.firstIndex(where: { $0.item == kept }) {
            order.insert(order.remove(at: keptIndex), at: 0)
        }
        for entry in order {
            let span = HomePageGrid.span(of: entry.item, widgets: widgets, folders: folders)
            var placed: Int?
            if fitsAt(entry.item, entry.origin) {
                placed = entry.origin
            } else {
                for candidate in entry.origin..<(shape.columns * shape.rows) where fitsAt(entry.item, candidate) {
                    placed = candidate
                    break
                }
                if placed == nil {
                    for candidate in 0..<(shape.columns * shape.rows) where fitsAt(entry.item, candidate) {
                        placed = candidate
                        break
                    }
                }
            }
            _ = span
            if let placed {
                assigned[entry.item.id] = placed
                mark(entry.item, at: placed)
            } else {
                spilled.append(entry.item)
            }
        }
        for (id, place) in assigned {
            cells[id] = HomeCell(column: place % shape.columns, row: place / shape.columns)
        }
        pages[page] = pages[page]
            .filter { !spilled.contains($0) }
            .sorted { (assigned[$0.id] ?? .max) < (assigned[$1.id] ?? .max) }
        for overflow in spilled {
            cells[overflow.id] = nil
            if page + 1 == pages.count {
                pages.append([])
            }
            let nextShape = Self.primaryShape(withWidgets: pages[page + 1].contains(where: \.isWidget) || overflow.isWidget)
            let nextGrid = HomePageGrid(items: pages[page + 1], widgets: widgets, folders: folders,
                                        columns: nextShape.columns, rows: nextShape.rows, cells: cells)
            let overflowSpan = HomePageGrid.span(of: overflow, widgets: widgets, folders: folders)
            place(overflow, onPage: page + 1, atPlace: nextGrid.firstFreePlace(span: overflowSpan) ?? 0)
        }
    }

    /// Takes a widget off the Home Screen for good, its settings too.
    mutating func removeWidget(_ id: String) {
        remove(.widget(id))
        widgets[id] = nil
    }

    /// Puts a widget at the top of a page, as iOS adds one, moving the page's
    /// other items along, and returns its item.
    @discardableResult
    mutating func addWidget(_ widget: HomeWidget, toPage page: Int) -> HomeItem {
        let id = UUID().uuidString
        widgets[id] = widget
        let item = HomeItem.widget(id)
        insert(item, at: .page(max(page, 0), index: 0))
        return item
    }

    /// Removes the pages that have no icons left, keeping at least one page.
    mutating func removeEmptyPages() {
        pages.removeAll { $0.isEmpty }
        if pages.isEmpty {
            pages = [[]]
        }
    }

    /// Brings the layout in line with the apps the Home Screen shows. Apps that
    /// were removed or hidden leave their slot or their folder, apps not yet
    /// placed take the next free slot in the order given, and Settings and
    /// Sources come back if they went missing. Icons listed twice keep their
    /// first place.
    /// Folders left with nothing in them go, as do any no icon stands for, and
    /// widgets no item stands for. Widgets stay on the pages.
    mutating func reconcile(withAppKeys keys: [String]) {
        let shown = Set(keys)
        var placed = Set<HomeItem>()
        let savedFolders = folders
        var keptFolders: [String: HomeFolder] = [:]
        func keepsInFolder(_ item: HomeItem) -> Bool {
            switch item {
            case .app(let key):
                shown.contains(key) && placed.insert(item).inserted
            case .settings, .sources:
                placed.insert(item).inserted
            case .folder, .widget:
                false
            }
        }
        func keeps(_ item: HomeItem) -> Bool {
            switch item {
            case .app(let key):
                return shown.contains(key) && placed.insert(item).inserted
            case .settings, .sources:
                return placed.insert(item).inserted
            case .folder(let id):
                guard keptFolders[id] == nil, var folder = savedFolders[id] else {
                    return false
                }
                folder.items = folder.items.filter(keepsInFolder)
                guard !folder.items.isEmpty else {
                    return false
                }
                keptFolders[id] = folder
                return true
            case .widget(let id):
                return widgets[id] != nil && placed.insert(item).inserted
            }
        }
        dock = dock.filter { !$0.isWidget && keeps($0) }
        for page in pages.indices {
            pages[page] = pages[page].filter(keeps)
        }
        folders = keptFolders
        widgets = widgets.filter { placed.contains(.widget($0.key)) }
        // Folders saved at a size no longer offered come back 2×2
        // (4×4, retired in 2.0.0.45, comes back 4×2), and every
        // icon takes the cell its place already is.
        for id in Array(folders.keys) where folders[id]?.size == .oneByTwo || folders[id]?.size == .twoByOne {
            folders[id]?.size = .twoByTwo
        }
        for id in Array(folders.keys) where folders[id]?.size == .fourByFour {
            folders[id]?.size = .fourByTwo
        }
        materializeCells()

        // A layout saved by a different build could hold more than fits.
        while dock.count > Self.dockCapacity {
            let extra = dock.removeLast()
            append(extra)
        }
        var page = 0
        while page < pages.count {
            spill(from: page)
            page += 1
        }

        removeEmptyPages()
        if !placed.contains(.settings) {
            if dock.count < Self.dockCapacity {
                dock.append(.settings)
            } else {
                append(.settings)
            }
        }
        if !placed.contains(.sources) {
            if dock.count < Self.dockCapacity {
                dock.append(.sources)
            } else {
                append(.sources)
            }
        }
        for key in keys where placed.insert(.app(key)).inserted {
            append(.app(key))
        }
    }

    /// Moves a page's overflow onto the following pages: the icons that
    /// no longer fit take the next pages' first free cells, and on from
    /// there while the next page overflows in turn.
    private mutating func spill(from page: Int) {
        var page = page
        while page < pages.count, !fits(pages[page]) {
            let countBefore = pages[page].count
            normalizePage(page)
            if pages[page].count == countBefore, !fits(pages[page]), pages[page].count > 1 {
                // The page fits its own grid but not a turned one, and
                // normalizing changed nothing: its last icon goes on.
                let overflow = pages[page].removeLast()
                cells[overflow.id] = nil
                if page + 1 == pages.count {
                    pages.append([])
                }
                let nextShape = Self.primaryShape(withWidgets: pages[page + 1].contains(where: \.isWidget) || overflow.isWidget)
                let nextGrid = HomePageGrid(items: pages[page + 1], widgets: widgets, folders: folders,
                                            columns: nextShape.columns, rows: nextShape.rows, cells: cells)
                let span = HomePageGrid.span(of: overflow, widgets: widgets, folders: folders)
                place(overflow, onPage: page + 1, atPlace: nextGrid.firstFreePlace(span: span) ?? 0)
            }
            page += 1
        }
    }
}
