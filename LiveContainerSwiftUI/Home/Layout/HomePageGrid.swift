//
//  HomePageGrid.swift
//  LiveContainerSwiftUI
//

import Foundation

/// Where a page's icons sit in its grid, as iOS fills a page: each in turn
/// from the top left, one place each. The page's order is the only
/// placement truth — no item owns a coordinate — so two items can never
/// cover the same place, and an icon's place is simply its position in the
/// order while the page has room for it. (Widgets and big folders, whose
/// blocks this grid once packed around, were removed in 2.0.0.47; every
/// item is one place now.)
struct HomePageGrid: Equatable, Sendable {
    /// The grid's columns and rows.
    let columns: Int
    let rows: Int
    /// The place each item sits in, by its position on the page: its own
    /// position, while the page has room. Nil for one past the page's last
    /// place.
    let origins: [Int?]

    init(items: [HomeItem], columns: Int, rows: Int) {
        self.columns = columns
        self.rows = rows
        let capacity = columns * rows
        origins = items.indices.map { $0 < capacity ? $0 : nil }
    }

    /// Whether every item fits.
    var fitsAll: Bool {
        origins.allSatisfy { $0 != nil }
    }

    /// The position on the page of the item covering a place, or nil when
    /// it's free: the place itself, while an item stands there.
    func item(covering place: Int) -> Int? {
        guard place >= 0, place < origins.count, origins[place] != nil else {
            return nil
        }
        return place
    }

    /// Where an app put into the page goes, by its position among the page's
    /// items, so it shows in the first free place: after the last item, as
    /// iOS adds one.
    var nextPosition: Int {
        origins.count
    }
}
