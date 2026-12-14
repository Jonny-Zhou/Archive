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
/// A resize is one explicit interpolation (2.0.0.40): a single
/// animatable progress carries the tile's frame from where it
/// stands to its new frame — origin anchored at its grid
/// cell's corner, never its center — and the icons ride the
/// same progress between their old and new layouts. The cell
/// is placed by offset inside the page layer, so nothing here
/// is ever scaled by a frame animation: the glass is laid out
/// at the interpolated size each frame, and the icons only
/// translate and uniformly scale. (Before, the page animated
/// the cell's center position and size separately, and the
/// layer scaled anisotropically between the two — icons
/// stretched into bars and the tile floated off its cell.)
struct HomeBigFolderCell: View, Animatable {
    /// The folder's item on the page.
    let item: HomeItem
    /// The tile's frame in the page layer's coordinates, at
    /// the size the folder has now: where a resize is heading.
    var targetFrame: CGRect

    /// The resize's progress, the one value the animation
    /// interpolates: 0 at the frame the resize left, 1 at
    /// `targetFrame`. State, bridged through
    /// `animatableData` so the body re-runs at every
    /// interpolated step and lays the tile out at the
    /// size it has reached — never scaled into place.
    @State var progress: CGFloat = 1

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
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

    /// The frame and span the resize in flight is coming
    /// from, or nil while the tile stands settled. The tile
    /// interpolates its icons between this span's layout and
    /// the current span's by `progress`.
    @State private var resizeFrom: (span: (columns: Int, rows: Int), frame: CGRect)?
    @State private var resizeSettle: Task<Void, Never>?

    /// The tile's frame as it shows now: the resize's
    /// interpolation, or the target frame settled.
    private var displayedFrame: CGRect {
        guard let resizeFrom else {
            return targetFrame
        }
        let t = min(max(progress, 0), 1)
        let from = resizeFrom.frame
        return CGRect(
            x: from.minX + (targetFrame.minX - from.minX) * t,
            y: from.minY + (targetFrame.minY - from.minY) * t,
            width: from.width + (targetFrame.width - from.width) * t,
            height: from.height + (targetFrame.height - from.height) * t
        )
    }

    /// The resize handed to the tile: where it is coming
    /// from, and the progress between there and the target.
    private var tileResize: (fromSpan: (columns: Int, rows: Int), fromSize: CGSize, toSize: CGSize, progress: CGFloat)? {
        guard let resizeFrom else {
            return nil
        }
        return (resizeFrom.span, resizeFrom.frame.size, targetFrame.size, progress)
    }

    var body: some View {
        let isMergeTarget = model.drag?.mergeTarget == item
        let frame = displayedFrame
        let size = frame.size
        let shape = RoundedRectangle(cornerRadius: metrics.folderTileCornerRadius(tileSize: size), style: .continuous)
        let span = folder?.size.span ?? (columns: 1, rows: 1)

        ZStack(alignment: .topLeading) {
            Button(action: open) {
                HomeFolderTile(
                    folder: folder,
                    size: size,
                    metrics: metrics,
                    darkModeIcon: darkModeIcon,
                    resize: tileResize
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
            // part of its face, and a tap anywhere opens it. The tap
            // targets ride the same interpolated placements the tile
            // draws, so they track their icons through a resize.
            if !model.isEditing, folder?.isBig == true {
                let items = folder?.items ?? []
                let placements = HomeFolderTile.placements(count: items.count, tileSize: size, span: span, metrics: metrics, resize: tileResize)
                ForEach(Array(items.enumerated()), id: \.element.id) { index, inner in
                    let placement = placements[index]
                    if placement.opacity > 0.5, placement.scale > 0.8 {
                        Button {
                            model.open(inner)
                        } label: {
                            Color.clear
                                .frame(width: placement.side, height: placement.side)
                                .contentShape(.rect)
                        }
                        .buttonStyle(HomeIconButtonStyle())
                        .accessibilityLabel(model.title(of: inner))
                        .position(placement.center)
                    }
                }
                // The grid of the icons past the tile's slots opens
                // the folder, as the glass around the icons does.
                if let overflowCenter = HomeFolderTile.overflowCenter(count: items.count, tileSize: size, span: span, metrics: metrics, resize: tileResize) {
                    let side = placements.first?.side ?? CGFloat(metrics.iconSize)
                    Button(action: open) {
                        Color.clear
                            .frame(width: side, height: side)
                            .contentShape(.rect)
                    }
                    .buttonStyle(HomeIconButtonStyle())
                    .accessibilityLabel(title)
                    .position(overflowCenter)
                }
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        // Placed by offset from the page layer's top-leading
        // corner at the frame's origin: a pure translation,
        // so the tile is never scaled into place.
        .offset(x: frame.minX, y: frame.minY)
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
        .onChange(of: targetFrame) { oldFrame, newFrame in
            // Where the tile stands as this change lands: its
            // interpolation toward the old target, or the old
            // target settled.
            let standing: CGRect
            if let from = resizeFrom {
                let t = min(max(progress, 0), 1)
                standing = CGRect(
                    x: from.frame.minX + (oldFrame.minX - from.frame.minX) * t,
                    y: from.frame.minY + (oldFrame.minY - from.frame.minY) * t,
                    width: from.frame.width + (oldFrame.width - from.frame.width) * t,
                    height: from.frame.height + (oldFrame.height - from.frame.height) * t
                )
            } else {
                standing = oldFrame
            }
            let newSpan = folder?.size.span ?? (columns: 1, rows: 1)
            if newSpan != lastSpan {
                // The span changed: a resize begins (or
                // retargets) from where the tile stands.
                beginResize(from: standing, oldSpan: resizeFrom?.span ?? lastSpan)
            } else if resizeFrom != nil {
                // The page reflowed under a resize in flight:
                // retarget from where the tile stands, same
                // span blend.
                beginResize(from: standing, oldSpan: resizeFrom!.span)
            }
            lastSpan = newSpan
        }
        .onAppear {
            lastSpan = folder?.size.span ?? (columns: 1, rows: 1)
        }
    }

    /// The span as of the tile's last frame change, so the
    /// next one can tell a resize from a reflow.
    @State private var lastSpan: (columns: Int, rows: Int) = (1, 1)

    /// Starts the resize interpolation from the frame the
    /// tile stands at: progress restarts at 0 there and
    /// springs to 1 on the reflow's own curve, so the tile
    /// and the icons making room for it move together.
    private func beginResize(from frame: CGRect, oldSpan: (columns: Int, rows: Int)) {
        resizeFrom = (span: oldSpan, frame: frame)
        var transaction = Transaction()
        transaction.animation = nil
        withTransaction(transaction) {
            progress = 0
        }
        if reduceMotion {
            withAnimation(.easeInOut(duration: 0.2)) {
                progress = 1
            }
        } else {
            withAnimation(HomeDesign.reflow) {
                progress = 1
            }
        }
        resizeSettle?.cancel()
        resizeSettle = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            resizeFrom = nil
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
