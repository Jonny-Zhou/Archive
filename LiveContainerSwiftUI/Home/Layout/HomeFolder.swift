//
//  HomeFolder.swift
//  LiveContainerSwiftUI
//

import Foundation

/// A folder on the Home Screen: its name and the icons in it, in order. Like
/// iOS, folders hold apps, Settings and Sources, never other folders, and
/// fill their pages of nine from the top left with no gaps. A folder takes
/// one place on a page, as iOS's does; the bigger folder tiles (2×2, 4×2)
/// were removed in 2.0.0.47, and a folder saved at one of those sizes reads
/// back as this one, keeping every icon in it.
struct HomeFolder: Equatable, Sendable {
    /// How many icons fit on one of a folder's pages: three rows of three.
    static let iconsPerPage = 9

    /// The name under the folder's icon and above it when it opens.
    var name: String
    /// The icons in the folder.
    var items: [HomeItem]

    /// The name a new folder gets, and one whose name was cleared.
    static var defaultName: String {
        "zc.home.folderName".loc
    }

    /// How many pages the folder's icons take, at least one.
    var pageCount: Int {
        max((items.count + Self.iconsPerPage - 1) / Self.iconsPerPage, 1)
    }
}

extension HomeFolder: Codable {
    private enum CodingKeys: String, CodingKey {
        case name
        case items
        /// The folder sizes removed in 2.0.0.47 (`2x2`, `4x2`, …). Read
        /// and set aside: every folder is one place now, whatever it says.
        case size
    }

    /// Reads a saved folder. Its icons read lossily — an id naming no icon
    /// (a removed widget's, a folder's) is dropped, never fatal — and a
    /// saved `size` is ignored, so a folder saved big comes back one place
    /// with all its icons.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        let rawItems = try container.decode([String].self, forKey: .items)
        items = rawItems.compactMap(HomeItem.init(id:)).filter { !$0.isFolder }
        _ = try container.decodeIfPresent(String.self, forKey: .size)
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(items, forKey: .items)
    }
}
