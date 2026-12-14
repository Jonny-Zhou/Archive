//
//  HomePageGrid.swift
//  LiveContainerSwiftUI
//

import Foundation

/// A place in a page's grid, by its column and row from the top left.
/// An item with a cell of its own sits there wherever the page's other
/// icons are, so a page can hold gaps, as iOS 27's Home Screen does;
/// an item without one takes the first place the page's filling order
/// gives it, as pages always did.
struct HomeCell: Codable, Equatable, Hashable, Sendable {
    var column: Int
    var row: Int
}

/// Where a page's icons and widgets sit in its grid. An item with a cell
/// of its own (see `HomeLayout.cells`) sits in it, provided the cell is
/// in the grid, a block starting there keeps the even-column rule, and
/// nothing placed before it covers it. Every other item fills in order
/// as iOS fills a page: each in turn at the first place it fits, from
/// the top left, an app in one place and a widget or a big folder in a
/// block of them that starts on an even column. A page of items without
/// cells therefore lays out exactly as it always did, its nth icon in
/// the nth place around its widgets and big folders.
struct HomePageGrid: Equatable, Sendable {
    /// The grid's columns and rows.
    let columns: Int
    let rows: Int
    /// The place each item's top left corner is in, by its position on the
    /// page: row by row, left to right, from 0. Nil for one that doesn't fit.
    let origins: [Int?]
    /// The item covering each place, by its position on the page.
    private let occupants: [Int?]

    init(items: [HomeItem], widgets: [String: HomeWidget], folders: [String: HomeFolder] = [:], columns: Int, rows: Int, cells: [String: HomeCell] = [:]) {
        self.columns = columns
        self.rows = rows
        var occupants = [Int?](repeating: nil, count: columns * rows)
        var origins: [Int?] = [Int?](repeating: nil, count: items.count)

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

        // Items with a cell of their own take it first, in page order, so
        // the gaps a person left stay where they left them.
        for (index, item) in items.enumerated() {
            guard let cell = cells[item.id], cell.column >= 0, cell.column < columns,
                  cell.row >= 0, cell.row < rows else {
                continue
            }
            let span = Self.span(of: item, widgets: widgets, folders: folders)
            let place = cell.row * columns + cell.column
            if canPlace(span: span, at: place) {
                occupy(index: index, span: span, at: place)
            }
        }

        // The rest fill in order, as they always have: an app takes the
        // place after the last one taken, so a page's apps stay in order
        // around its widgets and big folders; a widget or a big folder
        // takes the first block that's free.
        var cursor = 0
        for (index, item) in items.enumerated() where origins[index] == nil {
            let span = Self.span(of: item, widgets: widgets, folders: folders)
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
        self.origins = origins
        self.occupants = occupants
    }

    /// The places an item takes, across and down: one for an app, Settings,
    /// Sources or a folder of one place, and a widget's or a big folder's
    /// block.
    static func span(of item: HomeItem, widgets: [String: HomeWidget], folders: [String: HomeFolder] = [:]) -> (columns: Int, rows: Int) {
        switch item {
        case .widget(let id):
            if let widget = widgets[id] {
                return widget.size.span
            }
        case .folder(let id):
            if let folder = folders[id] {
                return folder.size.span
            }
        case .app, .settings, .sources:
            break
        }
        return (1, 1)
    }

    /// Whether every item fits.
    var fitsAll: Bool {
        origins.allSatisfy { $0 != nil }
    }

    /// The position on the page of the item covering a place, or nil when it's
    /// free.
    func item(covering place: Int) -> Int? {
        guard place >= 0, place < occupants.count else {
            return nil
        }
        return occupants[place]
    }

    /// Whether a block of `span` places can start at `place`: in the
    /// grid, on an even column when it's wider than one place, and over
    /// nothing already placed.
    func canPlace(span: (columns: Int, rows: Int), at place: Int) -> Bool {
        guard place >= 0, place < columns * rows else {
            return false
        }
        let column = place % columns
        let row = place / columns
        guard column + span.columns <= columns, row + span.rows <= rows else {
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

    /// The first place at or after `start` a block of `span` places can
    /// start, or nil when the page has no room for it there.
    func firstFreePlace(span: (columns: Int, rows: Int), from start: Int = 0) -> Int? {
        for place in max(start, 0)..<(columns * rows) where canPlace(span: span, at: place) {
            return place
        }
        return nil
    }

    /// Where an app put into the page goes, by its position among the page's
    /// items, so it shows in the first free place: after the last item, as
    /// iOS adds one.
    var nextPosition: Int {
        origins.count
    }
}
