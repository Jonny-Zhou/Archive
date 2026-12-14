//
//  HomeScreenModel+Folders.swift
//  LiveContainerSwiftUI
//

import SwiftUI

/// Folders, as on iOS: one opens over the Home Screen out of its icon, shows
/// its icons in pages of nine and its name above them, which edit mode lets
/// the person change, and goes back into its icon when the person taps
/// beside it or presses Home. Dragging makes and fills folders; that lives
/// with the rest of dragging, in the Editing extension.
extension HomeScreenModel {
    /// Opens a folder from its icon, in edit mode too, on its first page. One
    /// opened again while it's still going back into its icon comes out again
    /// from there.
    func openFolder(_ id: String) {
        guard !isSearching, displayedLayout.folders[id] != nil else {
            return
        }
        isFolderLetOut = false
        if openFolderID == id && !isFolderShown {
            withAnimation(HomeDesign.folderZoom) {
                isFolderShown = true
            } completion: { [weak self] in
                self?.folderDidSettle()
            }
            return
        }
        folderPage = 0
        isFolderSettled = false
        openFolderID = id
        isFolderShown = true
    }

    /// Notes that the open folder has finished zooming out of its icon.
    func folderDidSettle() {
        if isFolderShown {
            isFolderSettled = true
        }
    }

    /// Sends the open folder back into its icon. Its name, if being typed,
    /// is kept, or the folder's default name when it was cleared.
    func closeFolder() {
        guard let id = openFolderID, isFolderShown else {
            return
        }
        finishRenaming(id)
        isFolderSettled = false
        withAnimation(HomeDesign.folderZoom) {
            isFolderShown = false
        } completion: { [weak self] in
            // A drag that left the folder keeps its view until the drop.
            guard let self, !isFolderShown, drag?.origin.folder != id else {
                return
            }
            openFolderID = nil
        }
    }

    /// Renames a folder as its name is typed.
    func renameFolder(_ id: String, to name: String) {
        guard layout.folders[id] != nil, layout.folders[id]?.name != name else {
            return
        }
        layout.folders[id]?.name = name
        HomeLayoutStorage.save(layout)
    }

    /// Ends typing a folder's name, giving it the default name if it was left
    /// empty, as iOS does.
    func finishRenaming(_ id: String) {
        isEditingFolderName = false
        let name = layout.folders[id]?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if name.isEmpty, layout.folders[id] != nil {
            renameFolder(id, to: HomeFolder.defaultName)
        }
    }

    /// Opens a folder in edit mode with its name ready to type, as Rename in
    /// the folder icon's long-press menu does, once the menu has closed.
    func renameFolderFromMenu(_ id: String) {
        Task { [weak self] in
            try? await Task.sleep(for: HomeDesign.menuCloseDuration)
            guard let self else {
                return
            }
            beginEditing()
            openFolder(id)
            isEditingFolderName = true
        }
    }

    /// Gives a folder the size picked in its menu, the icons around it
    /// making room or closing up as it grows or shrinks, and saves it.
    func setFolderSize(_ id: String, _ size: HomeFolderSize) {
        guard layout.folders[id] != nil, layout.folders[id]?.size != size else {
            return
        }
        withAnimation(HomeDesign.reflow) {
            layout.setFolderSize(id, size)
        }
        HomeLayoutStorage.save(layout)
    }

    /// The size a folder shows at now, or one place while it's going away.
    func folderSize(_ id: String) -> HomeFolderSize {
        displayedLayout.folders[id]?.size ?? .oneByOne
    }

    /// The folders in the order their icons stand on the Home Screen:
    /// the dock's first, then each page's, for an app's Add to Folder
    /// menu to offer.
    var foldersInHomeScreenOrder: [(id: String, folder: HomeFolder)] {
        var seen = Set<String>()
        var ordered: [(id: String, folder: HomeFolder)] = []
        func add(_ item: HomeItem) {
            guard case .folder(let id) = item, seen.insert(id).inserted,
                  let folder = layout.folders[id] else {
                return
            }
            ordered.append((id, folder))
        }
        layout.dock.forEach(add)
        layout.pages.forEach { $0.forEach(add) }
        return ordered
    }

    /// The folder an app is in, by its id, or nil when it stands on
    /// a page or in the dock.
    func folderID(containing app: LCAppModel) -> String? {
        guard let key = app.homeKey,
              case .folder(let id, _)? = layout.slot(of: .app(key)) else {
            return nil
        }
        return id
    }

    /// Puts an app into a folder, at its end, as Add to Folder in
    /// its long-press menu does. The folder it leaves, when it was
    /// in one, goes away if the app was its last.
    func moveApp(_ app: LCAppModel, toFolder id: String) {
        guard let key = app.homeKey, layout.folders[id] != nil,
              folderID(containing: app) != id else {
            return
        }
        let item = HomeItem.app(key)
        var updated = layout.moving(item, to: .folder(id, index: layout.folders[id]?.items.count ?? 0))
        updated.removeEmptyFolders()
        updated.removeEmptyPages()
        applyFolderMove(updated)
    }

    /// Takes an app out of its folder onto the first free place, as
    /// Remove from Folder in its long-press menu does.
    func removeAppFromFolder(_ app: LCAppModel) {
        guard let key = app.homeKey, folderID(containing: app) != nil else {
            return
        }
        var updated = layout
        updated.remove(.app(key))
        updated.append(.app(key))
        updated.removeEmptyFolders()
        updated.removeEmptyPages()
        applyFolderMove(updated)
    }

    /// Asks for a new folder's name, as New Folder in an app's Add
    /// to Folder menu does, once the menu has closed, so the
    /// question can open over the Home Screen.
    func createFolderFromMenu(for app: LCAppModel) {
        Task { [weak self] in
            try? await Task.sleep(for: HomeDesign.menuCloseDuration)
            guard let self else {
                return
            }
            newFolderName = ""
            newFolderApp = app
        }
    }

    /// Makes the folder asked for, holding the app it was asked
    /// from, where the app stands now; an app in a folder leaves it
    /// for the new one, which takes the first free place. A name
    /// left empty gives the folder the default name, as iOS does.
    func confirmCreateFolder() {
        guard let app = newFolderApp, let key = app.homeKey else {
            return
        }
        newFolderApp = nil
        let item = HomeItem.app(key)
        let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = UUID().uuidString
        var updated = layout
        updated.materializeCells()
        let cell = updated.cells[item.id]
        let slot = updated.slot(of: item)
        updated.remove(item)
        updated.folders[id] = HomeFolder(name: name.isEmpty ? HomeFolder.defaultName : name, items: [item])
        switch slot {
        case .dock(let index)?:
            updated.insert(.folder(id), at: .dock(index))
        case .page(let page, _)?:
            if let cell {
                updated.insert(.folder(id), at: .pageCell(page, column: cell.column, row: cell.row))
            } else {
                updated.append(.folder(id))
            }
        case .folder?, .pageCell?, nil:
            updated.append(.folder(id))
        }
        updated.removeEmptyFolders()
        updated.removeEmptyPages()
        applyFolderMove(updated)
    }

    /// Lays the Home Screen out after an app moved into, out of or
    /// with a folder from its menu, and saves it. A folder open
    /// over the Home Screen that went away closes with it; one
    /// that lost its last page shows the page now last.
    private func applyFolderMove(_ updated: HomeLayout) {
        withAnimation(HomeDesign.reflow) {
            layout = updated
        }
        HomeLayoutStorage.save(updated)
        if let openFolderID, updated.folders[openFolderID] == nil {
            self.openFolderID = nil
            isFolderShown = false
            isFolderSettled = false
        } else if let openFolderID, let folder = updated.folders[openFolderID],
                  let folderPage, folderPage >= folder.pageCount {
            self.folderPage = folder.pageCount - 1
        }
    }

    /// Where the open folder's panel and icons go on this screen.
    var folderMetrics: HomeFolderMetrics? {
        metrics.map(HomeFolderMetrics.init)
    }

    /// The center of the icon at a position in the open folder, on screen.
    /// Positions on the folder's other pages sit beside the page showing.
    func folderIconCenter(at index: Int, metrics: HomeMetrics) -> CGPoint {
        let folderMetrics = HomeFolderMetrics(metrics)
        let page = index / HomeFolder.iconsPerPage - (folderPage ?? 0)
        let center = folderMetrics.iconCenter(at: index % HomeFolder.iconsPerPage)
        return CGPoint(x: center.x + Double(page) * folderMetrics.panel.width, y: center.y)
    }
}
