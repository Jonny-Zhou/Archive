//
//  HomeFolder.swift
//  LiveContainerSwiftUI
//

import Foundation

/// A folder on the Home Screen: its name and the icons in it, in order. Like
/// iOS, folders hold apps, Settings and Sources, never other folders, and
/// fill their pages of nine from the top left with no gaps. A folder can
/// also be big:
/// it then takes a block of the page's places, as a widget does, and shows
/// its first icons in the block, one to a place, each opening its app with
/// a tap. Opening the folder still shows every icon, in pages of nine.
struct HomeFolder: Codable, Equatable, Sendable {
    /// How many icons fit on one of a folder's pages: three rows of three.
    static let iconsPerPage = 9

    /// The name under the folder's icon and above it when it opens.
    var name: String
    /// The icons in the folder.
    var items: [HomeItem]
    /// How many of the page's places the folder takes. One place is the
    /// folder iOS has; a bigger one shows its icons in the block. A folder
    /// in the dock always shows as one place, whatever this says, and takes
    /// its size up again back on a page.
    var size: HomeFolderSize = .oneByOne

    /// The name a new folder gets, and one whose name was cleared.
    static var defaultName: String {
        "zc.home.folderName".loc
    }

    /// How many pages the folder's icons take, at least one.
    var pageCount: Int {
        max((items.count + Self.iconsPerPage - 1) / Self.iconsPerPage, 1)
    }

    /// Whether the folder takes more than one place on a page.
    var isBig: Bool {
        size != .oneByOne
    }

    /// How many of its icons a big folder shows in its block: one to a
    /// place. The rest show when the folder opens.
    var shownIconCount: Int {
        min(items.count, size.capacity)
    }
}

extension HomeFolder {
    private enum CodingKeys: String, CodingKey {
        case name
        case items
        case size
    }

    /// Reads a saved folder. One saved before big folders came has no size
    /// and takes one place.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        items = try container.decode([HomeItem].self, forKey: .items)
        size = try container.decodeIfPresent(HomeFolderSize.self, forKey: .size) ?? .oneByOne
    }
}

/// The sizes a folder can take on a page, as width by height in the page's
/// places. The layout saves the size as its name, like `2x2`.
enum HomeFolderSize: String, Codable, CaseIterable, Sendable {
    case oneByOne = "1x1"
    case oneByTwo = "1x2"
    case twoByOne = "2x1"
    case twoByTwo = "2x2"
    case fourByTwo = "4x2"
    case fourByFour = "4x4"
    case fourByEight = "4x8"

    /// How many of the page's places it takes, across and down.
    var span: (columns: Int, rows: Int) {
        switch self {
        case .oneByOne:
            (1, 1)
        case .oneByTwo:
            (1, 2)
        case .twoByOne:
            (2, 1)
        case .twoByTwo:
            (2, 2)
        case .fourByTwo:
            (4, 2)
        case .fourByFour:
            (4, 4)
        case .fourByEight:
            (4, 8)
        }
    }

    /// How many places it takes, and so how many icons it shows in its
    /// block.
    var capacity: Int {
        span.columns * span.rows
    }

    /// Its name as the size menu shows it, width by height.
    var title: String {
        "\(span.columns)×\(span.rows)"
    }

    /// Whether it fits a page of `columns` by `rows` places.
    func fits(columns: Int, rows: Int) -> Bool {
        span.columns <= columns && span.rows <= rows
    }
}
