//
//  HomeBigFolderCell.swift
//  LiveContainerSwiftUI
//

import SwiftUI

/// A big folder on a page, and everything it does: a tap on its glass
/// opens the folder, a tap on an icon in it opens that app, and a long
/// press lifts it with its menu, whose size item picks how many places it
/// takes. In edit mode it jiggles while on screen, its icons open nothing,
/// a tap opens the folder, and it is moved by dragging it out of its menu,
/// as a folder of one place is. Its name sits under it, as an icon's does.
///
/// Its size is animatable: while the folder changes size, the tile and
/// its icons are laid out from the size the tile has reached, so the
/// icons grow, shrink and move exactly with the glass, never ahead
/// of it.
struct HomeBigFolderCell: View, Animatable {
    /// The folder's item on the page.
    let item: HomeItem
    /// The tile's size on screen, at its size.
    var size: CGSize

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(size.width, size.height) }
        set { size = CGSize(width: newValue.first, height: newValue.second) }
    }
    /// Where things go on this page.
    let metrics: HomeMetrics
    /// Whether this folder is being dragged. Its view stays put and hidden
    /// while a copy follows the finger, so the drag gesture on it keeps going.
    let isLifted: Bool
    /// Whether the folder is on the page showing. Only those jiggle in edit mode.
    let isOnScreen: Bool
    /// Whether the apps' icons show in their dark versions.
    let darkModeIcon: Bool

    @Environment(HomeScreenModel.self) private var model
    @Environment(SystemAppearance.self) private var system
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// While the folder changes size, the span and tile size it
    /// is coming from and the size it is heading to, so the tile
    /// can interpolate its icons between the two layouts instead
    /// of jumping them between slots and the overflow grid.
    @State private var resizeFrom: (span: (columns: Int, rows: Int), size: CGSize, target: CGSize)?
    @State private var resizeSettle: Task<Void, Never>?

    var body: some View {
        let isMergeTarget = model.drag?.mergeTarget == item
        let shape = RoundedRectangle(cornerRadius: metrics.folderTileCornerRadius(tileSize: size), style: .continuous)
        let span = folder?.size.span ?? (columns: 1, rows: 1)

        ZStack(alignment: .topLeading) {
            Button(action: open) {
                HomeFolderTile(
                    folder: folder,
                    size: size,
                    metrics: metrics,
                    darkModeIcon: darkModeIcon,
                    resizeFrom: resizeFrom
                )
                .contentShape(shape)
                // The tile itself stays drawn for the dark Home Screen, as
                // the rest of it is; only its menu below follows the system.
                .environment(\.colorScheme, .dark)
            }
            .buttonStyle(HomeIconButtonStyle())

            // The icons in the tile, opening their apps with a tap. In
            // edit mode they open nothing: the whole tile is the folder's
            // icon then, and a tap opens the folder. A folder of one
            // place has no tappable icons either — its small icons are
            // part of its face, and a tap anywhere opens it.
            if !model.isEditing, folder?.isBig == true {
                let span = folder?.size.span ?? (columns: 1, rows: 1)
                let layout = HomeFolderTile.iconLayout(tileSize: size, span: span, count: folder?.items.count ?? 0, metrics: metrics)
                let items = Array((folder?.items ?? []).prefix(layout.centers.count))
                ForEach(Array(items.enumerated()), id: \.element.id) { index, inner in
                    Button {
                        model.open(inner)
                    } label: {
                        Color.clear
                            .frame(width: layout.side, height: layout.side)
                            .contentShape(.rect)
                    }
                    .buttonStyle(HomeIconButtonStyle())
                    .accessibilityLabel(model.title(of: inner))
                    .position(layout.centers[index])
                }
                // The grid of the icons past the tile's slots opens
                // the folder, as the glass around the icons does.
                if let overflowCenter = layout.overflowCenter {
                    Button(action: open) {
                        Color.clear
                            .frame(width: layout.side, height: layout.side)
                            .contentShape(.rect)
                    }
                    .buttonStyle(HomeIconButtonStyle())
                    .accessibilityLabel(title)
                    .position(overflowCenter)
                }
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .scaleEffect(isMergeTarget ? HomeDesign.mergeFolderScale : 1)
        .animation(HomeDesign.mergeHighlight, value: isMergeTarget)
        .accessibilityLabel(title)
        .homeIconMoveActions(for: item, isEnabled: true)
        .contentShape(.contextMenuPreview, shape)
        // The long-press menu looks as iOS's does: light or dark glass as
        // the system is set, with monochrome icons, not the Home Screen's
        // forced dark and zContainer's pink.
        .environment(\.colorScheme, system.isDark ? .dark : .light)
        .tint(.primary)
        .contextMenu {
            HomeIconMenu(item: item, app: nil)
        }
        // Lets the folder be dragged out of its menu, which starts edit
        // mode, and moves it in edit mode, where its long press opens the
        // menu. UIKit draws nothing under the finger: the Home Screen's own
        // lifted copy follows it, through HomeIconDropDelegate.
        .modifier(HomeIconMenuDrag(isEnabled: true, provider: menuDragItem))
        .highPriorityGesture(TapGesture().onEnded(tappedWhileEditing), including: model.isEditing ? .all : .subviews)
        .overlay(alignment: .top) {
            // Under the tile, as far below it as an icon's name is.
            HomeIconLabel(title: title)
                .frame(width: size.width, height: HomeDesign.labelLineHeight)
                .offset(y: size.height + HomeDesign.labelSpacing)
                .accessibilityHidden(true)
        }
        .homeJiggle(isActive: model.isEditing && isOnScreen && !reduceMotion && !isLifted, seed: jiggleSeed, strength: jiggleStrength)
        .opacity(isLifted || isOpenFolder ? 0 : 1)
        // HomeLiftedIcon's copy takes the folder's place in the same spot
        // and look, and an open folder's view zooms out of its tile and
        // back into it, so the tile hides and comes back at once, with no
        // fade.
        .animation(nil, value: isLifted)
        .animation(nil, value: isOpenFolder)
        .accessibilityHidden(isLifted)
        .onChange(of: span.columns * 10 + span.rows) { old, _ in
            let oldSpan = (columns: old / 10, rows: old % 10)
            // The size the tile is coming from is the old span's
            // own frame, not `size`, which already reads as the
            // new span's by the time this runs — capturing that
            // made the blend's progress 1 from the first frame
            // and jumped the icons to the new layout while the
            // tile was still growing.
            resizeFrom = (
                span: oldSpan,
                size: metrics.folderFrame(origin: 0, span: oldSpan).size,
                target: metrics.folderFrame(origin: 0, span: span).size
            )
            resizeSettle?.cancel()
            resizeSettle = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(700))
                guard !Task.isCancelled else { return }
                resizeFrom = nil
            }
        }
    }

    /// The folder, as it shows now.
    private var folder: HomeFolder? {
        guard case .folder(let id) = item else {
            return nil
        }
        return model.displayedLayout.folders[id]
    }

    /// The folder's name, which VoiceOver reads.
    private var title: String {
        model.title(of: item)
    }

    /// Whether this is the folder open over the Home Screen, or zooming
    /// back into its tile.
    private var isOpenFolder: Bool {
        guard case .folder(let id) = item, id == model.openFolderID else {
            return false
        }
        return model.isFolderShown || model.drag == nil
    }

    /// A number that stays the same for this folder, so it always jiggles
    /// its own way.
    private var jiggleSeed: Int {
        item.id.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
    }

    /// How much the tile tilts as it jiggles: less the bigger it is, as a
    /// widget's does, so its corners don't travel far.
    private var jiggleStrength: Double {
        let span = folder?.size.span ?? (columns: 1, rows: 1)
        return 1 / Double(max(span.columns, span.rows)).squareRoot()
    }

    /// Opens the folder tapped in edit mode. Tapped while another finger
    /// holds an icon, the folder joins it, to be moved together, as an
    /// icon does.
    private func tappedWhileEditing() {
        if let drag = model.drag, drag.item != item {
            model.joinDrag(item)
            return
        }
        guard model.drag == nil, model.openFolderID == nil else {
            return
        }
        open()
    }

    private func menuDragItem() -> NSItemProvider {
        model.offerMenuDrag(of: item)
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: HomeIconDropDelegate.iconType.identifier, visibility: .ownProcess) { completion in
            completion(Data(), nil)
            return nil
        }
        return provider
    }

    private func open() {
        model.open(item)
    }
}
