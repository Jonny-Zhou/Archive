//
//  HomeLayout.swift
//  LiveContainerSwiftUI
//

import Foundation

/// Where everything sits: the pages, each holding up to 24 icons in order on
/// an iPhone and 30 on an iPad, the dock, holding up to 4 on an iPhone and
/// on an iPad as many as iPadOS's holds, and the folders, whose icons sit on
/// the pages or in the dock as an app's do. Like iOS, a page has no gaps:
/// its order alone places its icons, packed from the top left, as
/// HomePageGrid derives. HomeLayoutStorage saves it as JSON.
///
/// Reading a layout saved before 2.0.0.47 sheds what that release removed:
/// desktop widgets drop out of the pages (the icons and folders around them
/// keep their order), and folders saved big (2×2, 4×2) come back one place
/// with every icon in them. A layout from the free-placement builds also
/// re-orders by its saved coordinates first, as 2.0.0.46 did. The shedding
/// is logged to Documents/ZCLayoutMigrate.log, and the layout is saved again
/// at once (HomeLayoutStorage), so it happens once.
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
    /// Whether reading this layout shed something a removed feature left
    /// behind (a widget, a big folder's size, free-placement coordinates),
    /// so it is saved again at once in its new shape. Never saved itself,
    /// and no part of equality: two layouts with the same icons are the
    /// same layout.
    var migratedFromLegacyLayout = false

    /// A layout with one empty page and Settings in the dock, which is where a
    /// first launch starts before the apps are added.
    init(pages: [[HomeItem]] = [[]], dock: [HomeItem] = [.settings], folders: [String: HomeFolder] = [:]) {
        self.pages = pages.isEmpty ? [[]] : pages
        self.dock = dock
        self.folders = folders
    }

    static func == (lhs: HomeLayout, rhs: HomeLayout) -> Bool {
        lhs.pages == rhs.pages && lhs.dock == rhs.dock && lhs.folders == rhs.folders
    }

    private enum CodingKeys: String, CodingKey {
        case pages
        case dock
        case folders
        /// The desktop widgets removed in 2.0.0.47. Read once, to count
        /// what the pages shed, and never written again.
        case widgets
        /// The pre-2.0.0.46 free-placement coordinates. Read once, to
        /// order a saved page the way it looked, and never written again.
        case cells
    }

    /// A pre-2.0.0.46 saved coordinate, decoded only to migrate.
    private struct LegacyCell: Decodable {
        var column: Int
        var row: Int
    }

    /// A removed widget's saved settings, decoded only to count them and
    /// to size them while a free-placement page is re-ordered. Only the
    /// size is read; anything else a widget saved is set aside unread, so
    /// no old shape of it can fail the reading.
    private struct LegacyWidget: Decodable {
        var size: String?
    }

    /// A saved folder as it was written, size and all, decoded only to
    /// migrate: the size says whether the folder was big, and sizes it
    /// while a free-placement page is re-ordered.
    private struct LegacyFolder: Decodable {
        var name: String
        var items: [String]
        var size: String?
    }

    /// Reads a saved layout, shedding what 2.0.0.47 removed. Items read as
    /// raw ids and survive by `HomeItem(id:)`: a `widget:` id (or any id
    /// naming nothing) drops out where it stands, so the icons and folders
    /// around it keep their order and close up. A folder saved at a removed
    /// size keeps every icon and takes one place. One saved by the
    /// free-placement builds carries `cells`: each page is re-ordered once
    /// by the origins those coordinates produced — widgets and big folders
    /// sized as they were, so the reading order is the one the page showed —
    /// before anything is shed. Overflow then spills forward under the
    /// sequential model, and the shedding is logged.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawPages = try container.decode([[String]].self, forKey: .pages)
        let rawDock = try container.decode([String].self, forKey: .dock)
        let rawFolders = try container.decodeIfPresent([String: LegacyFolder].self, forKey: .folders) ?? [:]
        let rawWidgets = try container.decodeIfPresent([String: LegacyWidget].self, forKey: .widgets) ?? [:]
        let legacyCells = try container.decodeIfPresent([String: LegacyCell].self, forKey: .cells)

        /// How many places a saved item took, for re-ordering a
        /// free-placement page: a widget's or a big folder's block, one
        /// for anything else.
        func span(ofRawID id: String) -> (columns: Int, rows: Int) {
            if id.hasPrefix("widget:") {
                switch rawWidgets[String(id.dropFirst(7))]?.size {
                case "small":
                    return SharedModel.isPhone ? (2, 2) : (1, 1)
                case "medium":
                    return SharedModel.isPhone ? (4, 2) : (2, 1)
                case "large":
                    return SharedModel.isPhone ? (4, 4) : (2, 2)
                default:
                    return (1, 1)
                }
            }
            if id.hasPrefix("folder:") {
                return Self.legacySpan(rawFolders[String(id.dropFirst(7))]?.size)
            }
            return (1, 1)
        }

        let countsBefore = rawPages.map(\.count)
        let totalBefore = countsBefore.reduce(0, +)
        var orderedRawPages = rawPages
        if let legacyCells {
            for page in orderedRawPages.indices {
                let origins = Self.legacyOrigins(rawItems: orderedRawPages[page], cells: legacyCells, span: span)
                orderedRawPages[page] = orderedRawPages[page].enumerated()
                    .sorted { first, second in
                        let firstOrigin = origins[first.offset] ?? .max
                        let secondOrigin = origins[second.offset] ?? .max
                        return firstOrigin != secondOrigin ? firstOrigin < secondOrigin : first.offset < second.offset
                    }
                    .map(\.element)
            }
        }

        var droppedWidgetItems = 0
        var droppedWidgetIDs = Set<String>()
        var unknownDropped = 0
        pages = orderedRawPages.map { raw in
            raw.compactMap { id in
                if let item = HomeItem(id: id) {
                    return item
                }
                if id.hasPrefix("widget:") {
                    droppedWidgetItems += 1
                    droppedWidgetIDs.insert(String(id.dropFirst(7)))
                } else {
                    unknownDropped += 1
                }
                return nil
            }
        }
        if pages.isEmpty {
            pages = [[]]
        }

        var dockDropped = 0
        dock = rawDock.compactMap { id in
            if let item = HomeItem(id: id) {
                return item
            }
            dockDropped += 1
            if id.hasPrefix("widget:") {
                droppedWidgetIDs.insert(String(id.dropFirst(7)))
            }
            return nil
        }

        var folderItemsDropped = 0
        var resizedFolders = 0
        var builtFolders: [String: HomeFolder] = [:]
        for (id, raw) in rawFolders {
            if let size = raw.size, size != "1x1" {
                resizedFolders += 1
            }
            let items = raw.items.compactMap { rawID -> HomeItem? in
                guard let item = HomeItem(id: rawID), !item.isFolder else {
                    folderItemsDropped += 1
                    return nil
                }
                return item
            }
            builtFolders[id] = HomeFolder(name: raw.name, items: items)
        }
        folders = builtFolders

        respill()

        let orphanWidgetDefs = max(rawWidgets.count - droppedWidgetIDs.count, 0)
        migratedFromLegacyLayout = legacyCells != nil || droppedWidgetItems > 0 || unknownDropped > 0
            || dockDropped > 0 || folderItemsDropped > 0 || resizedFolders > 0 || !rawWidgets.isEmpty
        if migratedFromLegacyLayout {
            Self.logMigration(countsBefore: countsBefore, countsAfter: pages.map(\.count),
                              totalBefore: totalBefore, dockCount: dock.count, folderCount: folders.count,
                              droppedWidgetItems: droppedWidgetItems, widgetDefs: rawWidgets.count,
                              orphanWidgetDefs: orphanWidgetDefs, dockDropped: dockDropped,
                              folderItemsDropped: folderItemsDropped, resizedFolders: resizedFolders,
                              unknownDropped: unknownDropped, legacyCells: legacyCells != nil)
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(pages, forKey: .pages)
        try container.encode(dock, forKey: .dock)
        try container.encode(folders, forKey: .folders)
    }

    /// A saved folder size's places, from its name (`2x2`), for re-ordering
    /// a free-placement page. One place for anything unreadable.
    private static func legacySpan(_ size: String?) -> (columns: Int, rows: Int) {
        let parts = (size ?? "").split(separator: "x").compactMap { Int($0) }
        guard parts.count == 2, parts[0] > 0, parts[1] > 0 else {
            return (1, 1)
        }
        return (parts[0], parts[1])
    }

    /// The origins the pre-2.0.0.46 grid derived from saved coordinates,
    /// reproduced for migration only: items with a valid saved coordinate
    /// took it first, in page order; the rest filled in order around them.
    /// Items are raw ids, widgets and big folders sized by `span`, so the
    /// origins are the ones the page showed before anything is shed.
    private static func legacyOrigins(rawItems: [String], cells: [String: LegacyCell], span: (String) -> (columns: Int, rows: Int)) -> [Int?] {
        let hasWidget = rawItems.contains { $0.hasPrefix("widget:") }
        let shape: (columns: Int, rows: Int) = SharedModel.isPhone ? (4, 6) : (hasWidget ? (4, 6) : (5, 6))
        let columns = shape.columns
        let rows = shape.rows
        var occupants = [Int?](repeating: nil, count: columns * rows)
        var origins: [Int?] = [Int?](repeating: nil, count: rawItems.count)

        func canPlace(span: (columns: Int, rows: Int), at place: Int) -> Bool {
            let column = place % columns
            let row = place / columns
            guard place >= 0, column + span.columns <= columns, row + span.rows <= rows else {
                return false
            }
            if span.columns > 1, column % 2 != 0 {
                return false
            }
            return (0..<span.rows).allSatisfy { down in
                (0..<span.columns).allSatisfy { across in
                    occupants[(row + down) * columns + column + across] == nil
                }
            }
        }

        func occupy(index: Int, span: (columns: Int, rows: Int), at place: Int) {
            origins[index] = place
            for down in 0..<span.rows {
                for across in 0..<span.columns {
                    occupants[(place / columns + down) * columns + place % columns + across] = index
                }
            }
        }

        for (index, id) in rawItems.enumerated() {
            guard let cell = cells[id], cell.column >= 0, cell.column < columns,
                  cell.row >= 0, cell.row < rows else {
                continue
            }
            let span = span(id)
            let place = cell.row * columns + cell.column
            if canPlace(span: span, at: place) {
                occupy(index: index, span: span, at: place)
            }
        }
        var cursor = 0
        for (index, id) in rawItems.enumerated() where origins[index] == nil {
            let span = span(id)
            let start = span.columns == 1 && span.rows == 1 ? cursor : 0
            var origin: Int?
            for place in start..<(columns * rows) where canPlace(span: span, at: place) {
                origin = place
                break
            }
            guard let origin else {
                continue
            }
            occupy(index: index, span: span, at: origin)
            if span.columns == 1 && span.rows == 1 {
                cursor = origin + 1
            }
        }
        return origins
    }

    /// Leaves the migration's before/after counts in
    /// Documents/ZCLayoutMigrate.log: the pages' counts, the widgets shed
    /// and their saved settings (orphans among them), what the dock and the
    /// folders shed, and the folders that came back one place.
    /// Best-effort only.
    private static func logMigration(countsBefore: [Int], countsAfter: [Int], totalBefore: Int, dockCount: Int,
                                     folderCount: Int, droppedWidgetItems: Int, widgetDefs: Int, orphanWidgetDefs: Int,
                                     dockDropped: Int, folderItemsDropped: Int, resizedFolders: Int,
                                     unknownDropped: Int, legacyCells: Bool) {
        let totalAfter = countsAfter.reduce(0, +)
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = "\(stamp) migrate legacyCells=\(legacyCells) pagesBefore=\(countsBefore) pagesAfter=\(countsAfter) totalBefore=\(totalBefore) totalAfter=\(totalAfter) dock=\(dockCount) dockDropped=\(dockDropped) folders=\(folderCount) resizedFolders=\(resizedFolders) folderItemsDropped=\(folderItemsDropped) droppedWidgetItems=\(droppedWidgetItems) widgetDefs=\(widgetDefs) orphanWidgetDefs=\(orphanWidgetDefs) unknownDropped=\(unknownDropped)\n"
        guard let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("ZCLayoutMigrate.log"),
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

    /// The slot a new app takes: the first free one on the last page, or the
    /// first on a new page when the last page is full.
    var nextFreeSlot: HomeSlot {
        let lastPage = max(pages.count - 1, 0)
        let items = pages.last ?? []
        if fits(items + [.app("")]) {
            return .page(lastPage, index: items.count)
        }
        return .page(lastPage + 1, index: 0)
    }

    /// The grids a page has to fit, which iOS lays its icons out in: an
    /// iPhone's 4 by 6; an iPad's 5 by 6 in portrait and 6 by 5 in
    /// landscape.
    static func gridShapes() -> [(columns: Int, rows: Int)] {
        SharedModel.isPhone ? [(4, 6)] : [(5, 6), (6, 5)]
    }

    /// Whether a page's items all fit on it, either way up: every item is
    /// one place, so the count is the whole question.
    func fits(_ items: [HomeItem]) -> Bool {
        Self.gridShapes().allSatisfy { items.count <= $0.columns * $0.rows }
    }

    /// Adds an item where iOS puts a new app: `nextFreeSlot`.
    mutating func append(_ item: HomeItem) {
        remove(item)
        insert(item, at: nextFreeSlot)
    }

    /// Takes an item out, wherever it is, a folder included. The page or
    /// folder it leaves can end up empty; `removeEmptyPages()` and
    /// `removeEmptyFolders()` tidy that up.
    mutating func remove(_ item: HomeItem) {
        dock.removeAll { $0 == item }
        for page in pages.indices {
            pages[page].removeAll { $0 == item }
        }
        for id in Array(folders.keys) {
            folders[id]?.items.removeAll { $0 == item }
        }
    }

    /// Puts an item at a slot, moving the icons after it along. A page that
    /// overflows pushes its last icon onto the start of the next page, adding
    /// one when needed. A position past the end of a page, the dock or a
    /// folder means its end. Returns false, leaving the layout as it was, when
    /// the dock is full or a folder would go into a folder. An item for a
    /// folder that's gone takes the next free slot instead.
    @discardableResult
    mutating func insert(_ item: HomeItem, at slot: HomeSlot) -> Bool {
        switch slot {
        case .dock(let index):
            guard dock.count < Self.dockCapacity || dock.contains(item) else {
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
            pages[page].insert(item, at: min(max(index, 0), pages[page].count))
            spill(from: page)
        case .folder(let id, let index):
            guard !item.isFolder else {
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

    /// Makes a folder where `target` is, on a page or in the dock, holding
    /// `target` and then `item`, which leaves wherever it was. Returns the
    /// folder's icon, or nil, leaving the layout as it was, when `target` isn't
    /// on a page or in the dock, or either is a folder.
    mutating func makeFolder(of target: HomeItem, adding item: HomeItem, named name: String) -> HomeItem? {
        guard target != item, !target.isFolder, !item.isFolder else {
            return nil
        }
        var updated = self
        updated.remove(item)
        let id = UUID().uuidString
        let folder = HomeItem.folder(id)
        switch updated.slot(of: target) {
        case .dock(let index)?:
            updated.dock[index] = folder
        case .page(let page, let index)?:
            // The folder stands where its first icon stood.
            updated.pages[page][index] = folder
        case .folder?, nil:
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
    /// right after it, in order, as iOS puts down a stack of icons. One
    /// that doesn't fit there, past a full dock or a folder in a folder,
    /// goes to the next free place instead.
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
        for extra in extras {
            if moved.insert(extra, at: last.following) {
                last = moved.slot(of: extra) ?? last.following
            } else {
                moved.append(extra)
                last = moved.slot(of: extra) ?? last
            }
        }
        return moved
    }

    /// Moves each page's overflow on to the next pages, so each page
    /// holds only what fits on it.
    mutating func respill() {
        var page = 0
        while page < pages.count {
            spill(from: page)
            page += 1
        }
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
    /// Folders left with nothing in them go, as do any no icon stands for.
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
            case .folder:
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
            }
        }
        dock = dock.filter { keeps($0) }
        for page in pages.indices {
            pages[page] = pages[page].filter(keeps)
        }
        folders = keptFolders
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

    /// Moves a page's overflow onto the following pages: as many of its last
    /// items as it takes for it to fit, and on from there while the next
    /// page overflows in turn.
    private mutating func spill(from page: Int) {
        var page = page
        while page < pages.count, !fits(pages[page]) {
            // A page keeps its first item, which always fits on its own.
            while !fits(pages[page]), pages[page].count > 1 {
                let overflow = pages[page].removeLast()
                if page + 1 == pages.count {
                    pages.append([])
                }
                pages[page + 1].insert(overflow, at: 0)
            }
            page += 1
        }
    }
}
