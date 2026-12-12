//
//  LCFolderStore.swift
//  LiveContainerSwiftUI
//
//  Native app folders for the App tab: user-created folders shown
//  alongside ungrouped apps, single-folder membership per app
//  (iOS home-screen style — moving an app removes it from its
//  previous folder). Definitions and membership persist as JSON
//  in the app-group UserDefaults, next to the other LC settings;
//  guest app bundles and data are never touched.
//

import SwiftUI
import UIKit

struct LCFolder: Identifiable, Codable, Hashable {
    var id: UUID
    var name: String
}

/// On-disk shape: folder list plus app key -> folder id.
/// The app key is the bundle folder name (relativeBundlePath),
/// prefixed for shared apps so a shared and a local app with the
/// same bundle folder name cannot collide.
private struct LCFolderData: Codable {
    var folders: [LCFolder] = []
    var membership: [String: UUID] = [:]
}

final class LCFolderStore: ObservableObject {
    static let shared = LCFolderStore()

    @Published private(set) var folders: [LCFolder] = []
    @Published private(set) var membership: [String: UUID] = [:]

    private static let defaultsKey = "LCAppFoldersV1"

    private init() {
        load()
    }

    static func appKey(for app: LCAppModel) -> String? {
        guard let path = app.appInfo.relativeBundlePath, !path.isEmpty else {
            return nil
        }
        return app.uiIsShared ? "shared:\(path)" : path
    }

    // MARK: - Queries

    func folderID(for app: LCAppModel) -> UUID? {
        guard let key = Self.appKey(for: app) else { return nil }
        return membership[key]
    }

    func folder(for app: LCAppModel) -> LCFolder? {
        guard let id = folderID(for: app) else { return nil }
        return folders.first { $0.id == id }
    }

    func isFoldered(_ app: LCAppModel) -> Bool {
        folderID(for: app) != nil
    }

    func apps(inFolder folder: LCFolder, from apps: [LCAppModel]) -> [LCAppModel] {
        apps.filter { folderID(for: $0) == folder.id }
    }

    // MARK: - Mutations

    @discardableResult
    func createFolder(name: String) -> LCFolder? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let folder = LCFolder(id: UUID(), name: trimmed)
        folders.append(folder)
        save()
        return folder
    }

    /// Drag reorder commit: the preview order the
    /// drag showed becomes the folder order, the
    /// dragged folder landing at `index`.
    func moveFolder(id: UUID, toIndex index: Int) {
        guard let from = folders.firstIndex(where: { $0.id == id }) else { return }
        let target = min(max(index, 0), folders.count - 1)
        guard target != from else { return }
        // Animations disabled (#58): the dragged
        // folder already sits on its target slot
        // by offset; the re-layout lands invisibly
        // instead of springing a second time.
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            let folder = folders.remove(at: from)
            folders.insert(folder, at: target)
        }
        save()
    }


    func renameFolder(_ folder: LCFolder, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let index = folders.firstIndex(where: { $0.id == folder.id }) else {
            return
        }
        folders[index].name = trimmed
        save()
    }

    /// Deletes the folder only; its apps become ungrouped.
    func deleteFolder(_ folder: LCFolder) {
        folders.removeAll { $0.id == folder.id }
        membership = membership.filter { $0.value != folder.id }
        save()
    }

    /// Assigns the app to a folder, or ungroups it when nil.
    /// Single membership: any previous folder is replaced.
    func assign(_ app: LCAppModel, to folder: LCFolder?) {
        guard let key = Self.appKey(for: app) else { return }
        if let folder {
            membership[key] = folder.id
        } else {
            membership.removeValue(forKey: key)
        }
        save()
    }

    /// Drops membership entries for apps that no longer exist
    /// (uninstalled or renamed bundles). Callers must pass the
    /// keys of ALL known apps (visible + hidden) and only when
    /// the app list has actually loaded.
    func prune(validAppKeys: Set<String>) {
        guard !validAppKeys.isEmpty else { return }
        let cleaned = membership.filter { validAppKeys.contains($0.key) }
        if cleaned.count != membership.count {
            membership = cleaned
            save()
        }
    }

    // MARK: - Persistence

    private func load() {
        guard let data = LCUtils.appGroupUserDefault.data(forKey: Self.defaultsKey),
              let decoded = try? JSONDecoder().decode(LCFolderData.self, from: data) else {
            return
        }
        folders = decoded.folders
        // Membership pointing at a deleted folder is dropped here
        // so a hand-edited or partially-written store self-heals.
        let validIDs = Set(folders.map(\.id))
        membership = decoded.membership.filter { validIDs.contains($0.value) }
    }

    private func save() {
        let data = LCFolderData(folders: folders, membership: membership)
        if let encoded = try? JSONEncoder().encode(data) {
            LCUtils.appGroupUserDefault.set(encoded, forKey: Self.defaultsKey)
        }
    }
}

// MARK: - UIKit context-menu integration
//
// Both the grid cell and the banner build their long-press menu
// as a UIMenu, so the folder submenu is built once here and
// inserted by both.

extension LCFolderStore {
    /// "添加到文件夹" submenu: every folder (checkmark on the
    /// current one, tapping it again ungroups), a remove item
    /// when the app is in a folder, and "新建文件夹…" which
    /// prompts for a name and moves the app into the new folder.
    func addToFolderMenu(for app: LCAppModel) -> UIMenu {
        var children: [UIMenuElement] = folders.map { folder in
            UIAction(title: folder.name,
                     image: UIImage(systemName: "folder"),
                     state: folderID(for: app) == folder.id ? .on : .off) { [weak self] _ in
                guard let self else { return }
                if self.folderID(for: app) == folder.id {
                    self.assign(app, to: nil)
                } else {
                    self.assign(app, to: folder)
                }
            }
        }
        if folderID(for: app) != nil {
            children.append(UIAction(title: "lc.folder.removeFrom".loc,
                                     image: UIImage(systemName: "folder.badge.minus")) { [weak self] _ in
                self?.assign(app, to: nil)
            })
        }
        children.append(UIAction(title: "lc.folder.new".loc,
                                 image: UIImage(systemName: "folder.badge.plus")) { [weak self] _ in
            self?.promptCreateFolder { folder in
                self?.assign(app, to: folder)
            }
        })
        return UIMenu(title: "lc.folder.addTo".loc,
                      image: UIImage(systemName: "folder"),
                      children: children)
    }

    /// Name prompt for a new folder, presented from the topmost
    /// view controller (the context menu has no SwiftUI host).
    func promptCreateFolder(completion: @escaping (LCFolder) -> Void) {
        let alert = UIAlertController(title: "lc.folder.new".loc,
                                      message: nil,
                                      preferredStyle: .alert)
        alert.addTextField { textField in
            textField.placeholder = "lc.folder.namePlaceholder".loc
            textField.autocapitalizationType = .none
        }
        alert.addAction(UIAlertAction(title: "lc.common.cancel".loc, style: .cancel))
        alert.addAction(UIAlertAction(title: "lc.common.done".loc, style: .default) { [weak self, weak alert] _ in
            guard let self,
                  let name = alert?.textFields?.first?.text,
                  let folder = self.createFolder(name: name) else {
                return
            }
            completion(folder)
        })
        // Let the context menu finish dismissing first.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            Self.topViewController()?.present(alert, animated: true)
        }
    }

    private static func topViewController() -> UIViewController? {
        let keyWindow = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }
        var controller = keyWindow?.rootViewController
        while let presented = controller?.presentedViewController {
            controller = presented
        }
        return controller
    }
}

// MARK: - Folder cells

/// Liquid Glass folder backdrop, falling back to the old flat
/// secondary background where glass is unavailable.
///
/// Same recipe as the app cards (Jonny 2026-12-13): regular
/// glass tinted with an icon's main colour at 0.18 — for a
/// folder, its first preview app's colour, extracted with
/// the banner's own extractor so the two can't drift apart.
/// An empty folder (no preview app) stays untinted, and the
/// non-glass fallback mirrors the banner's tinted fill.
@ViewBuilder
func folderGlassBackground(cornerRadius: CGFloat, tint: Color? = nil) -> some View {
    if #available(iOS 26.0, *), SharedModel.isLiquidGlassEnabled {
        if let tint {
            Color.clear
                .glassEffect(.regular.tint(tint.opacity(0.18)), in: RoundedRectangle(cornerRadius: cornerRadius))
                .overlay { LCFrostOverlay(shape: RoundedRectangle(cornerRadius: cornerRadius)) }
        } else {
            Color.clear
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius))
                .overlay { LCFrostOverlay(shape: RoundedRectangle(cornerRadius: cornerRadius)) }
        }
    } else if let tint {
        RoundedRectangle(cornerRadius: cornerRadius)
            .fill(tint.opacity(0.5))
    } else {
        RoundedRectangle(cornerRadius: cornerRadius)
            .fill(Color(.secondarySystemBackground))
    }
}

/// Tint colour for a folder card: the first preview app's
/// main icon colour, via the banner's extractor.
func folderTintColor(previewApps: [LCAppModel], darkModeIcon: Bool) -> Color? {
    guard let first = previewApps.first else { return nil }
    let icon = first.displayIcon(darkModeIcon: darkModeIcon)
    return Color(LCAppBannerRootView.extractMainHueColor(appInfo: first.appInfo, icon: icon, darkModeIcon: darkModeIcon))
}

/// Mini 2x2 preview of the folder's first apps inside a rounded
/// square the size of an app icon, like the iOS home screen.
struct LCFolderIconView: View {
    let previewApps: [LCAppModel]
    let size: CGFloat
    let darkModeIcon: Bool

    var body: some View {
        let padding = size * 0.12
        let spacing = size * 0.06
        let mini = (size - padding * 2 - spacing) / 2
        ZStack {
            folderGlassBackground(cornerRadius: size * 0.2667,
                                  tint: folderTintColor(previewApps: previewApps, darkModeIcon: darkModeIcon))
            if previewApps.isEmpty {
                Image(systemName: "folder.fill")
                    .font(.system(size: size * 0.42))
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: spacing) {
                    ForEach(0..<2, id: \.self) { row in
                        HStack(spacing: spacing) {
                            ForEach(0..<2, id: \.self) { column in
                                let index = row * 2 + column
                                if index < previewApps.count {
                                    Image(uiImage: previewApps[index].displayIcon(darkModeIcon: darkModeIcon))
                                        .resizable()
                                        .aspectRatio(contentMode: .fit)
                                        .frame(width: mini, height: mini)
                                        .clipShape(RoundedRectangle(cornerRadius: mini * 0.2667))
                                } else {
                                    Color.clear
                                        .frame(width: mini, height: mini)
                                }
                            }
                        }
                    }
                }
                .padding(padding)
            }
        }
        .frame(width: size, height: size)
    }
}

/// Grid-mode folder cell, sized and labelled like LCAppGridCell.
struct LCFolderGridCell: View {
    let folder: LCFolder
    let previewApps: [LCAppModel]
    let appCount: Int
    let iconSize: CGFloat
    let darkModeIcon: Bool

    var body: some View {
        VStack(spacing: 6) {
            LCFolderIconView(previewApps: previewApps, size: iconSize, darkModeIcon: darkModeIcon)
            VStack(spacing: 0) {
                Text(folder.name)
                    .font(.footnote)
                    .lineLimit(1)
                Text("lc.folder.appCount %lld".localizeWithFormat(appCount))
                    .font(.caption2)
                    .foregroundStyle(Color.primary.opacity(0.8))
                    .lineLimit(1)
            }
            // Type straight on the wallpaper takes
            // the halo (Jonny 2026-12-13, #57).
            .lcWallpaperTextShadow()
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, minHeight: 34, alignment: .top)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }
}

/// List-mode folder row, height-matched to the app banner.
struct LCFolderBannerRow: View {
    let folder: LCFolder
    let previewApps: [LCAppModel]
    let appCount: Int
    let darkModeIcon: Bool
    var compact: Bool = false

    var body: some View {
        HStack(spacing: compact ? 8 : 14) {
            LCFolderIconView(previewApps: previewApps, size: compact ? 40 : 52, darkModeIcon: darkModeIcon)
            VStack(alignment: .leading, spacing: 4) {
                Text(folder.name)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text("lc.folder.appCount %lld".localizeWithFormat(appCount))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, compact ? 10 : 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 88)
        .background {
            folderGlassBackground(cornerRadius: 22,
                                  tint: folderTintColor(previewApps: previewApps, darkModeIcon: darkModeIcon))
        }
        .contentShape(Rectangle())
    }
}

// MARK: - Folder page

/// Pushed page listing one folder's apps. The app collection
/// itself is supplied by LCAppListView so launch, context menus
/// and grid/list mode behave exactly like the main list.
struct LCFolderPageView<Content: View>: View {
    let folder: LCFolder
    let apps: () -> [LCAppModel]
    /// The App page's drag controller and this
    /// page's drag scope, so folder-page cards drag
    /// with the same body-follows-finger reorder
    /// (own frames, own scroll lock, cancelled on
    /// the way out so no lock outlives the page).
    @ObservedObject var dragController: LCDragController
    var dragScope: String = ""
    @ViewBuilder let content: ([LCAppModel]) -> Content

    @ObservedObject private var store = LCFolderStore.shared

    private var currentFolder: LCFolder? {
        store.folders.first { $0.id == folder.id }
    }

    var body: some View {
        ScrollView {
            let folderApps = apps()
            if folderApps.isEmpty {
                Text("lc.folder.empty".loc)
                    .foregroundStyle(Color.primary.opacity(0.75))
                    .lcWallpaperTextShadow()
                    .padding(.top, 48)
            } else {
                content(folderApps)
                    .padding()
            }
        }
        .coordinateSpace(name: LCDragSpace.name)
        .onPreferenceChange(LCDragFrameKey.self) { frames in
            dragController.setFrames(frames, scope: dragScope)
        }
        .lcScrollDisabled(dragController.isScrollLocked)
        .onDisappear {
            dragController.cancel()
        }
        .navigationTitle(currentFolder?.name ?? folder.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}
