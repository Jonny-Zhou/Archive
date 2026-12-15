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
/// The tile is one self-contained layout (2.0.0.44): the cell owns a
/// single displayed frame, animated by SwiftUI toward the target frame
/// with the page's reflow spring, and every frame of that animation
/// lays the tile out once — glass, icons, tap targets and name — at
/// the size it has reached, in the span it is heading to. Icons are
/// placed by the tile's one layout function at the current size, so
/// they move only as the size moves: nothing interpolates between
/// two layouts, nothing extrapolates a frame, and the name is laid
/// out in the same container as the tile, under it by construction,
/// so it cannot detach and fly. (The rounds before interpolated
/// icon placements between old and new layouts on a hand-sampled
/// clock and extrapolated from-frames on retargets; the name ended
/// up at the screen's corner, icons faded mid-blend, and tiles
/// clipped at the page edge.)
struct HomeBigFolderCell: View {
    /// The folder's item on the page.
    let item: HomeItem
    /// The tile's frame in the page layer's coordinates, at
    /// the size the folder has now: where a resize is heading.
    var targetFrame: CGRect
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

    /// The frame the tile stands at now, animated toward
    /// `targetFrame`. Nil until the cell first appears, when
    /// it takes the target as it stands.
    @State private var displayedFrame: CGRect?
    /// The span as of the tile's last frame change, so a
    /// resize can be told from a reflow for the log.
    @State private var lastSpan: (columns: Int, rows: Int) = (1, 1)

    /// The frame on screen: the animated one, or the target
    /// before the first appearance settles it.
    private var frame: CGRect {
        displayedFrame ?? targetFrame
    }

    var body: some View {
        content
            .onChange(of: targetFrame) { oldFrame, newFrame in
                frameChanged(from: oldFrame, to: newFrame)
            }
            .onAppear {
                lastSpan = folder?.size.span ?? (columns: 1, rows: 1)
                if displayedFrame == nil {
                    displayedFrame = targetFrame
                }
            }
    }

    /// The tile's target moved — a resize, or the page
    /// reflowed under it. The displayed frame animates to
    /// the new target on the reflow spring, from wherever
    /// it stands; SwiftUI retargets mid-flight from the
    /// current value, so no frame is ever extrapolated.
    private func frameChanged(from oldFrame: CGRect, to newFrame: CGRect) {
        let newSpan = folder?.size.span ?? (columns: 1, rows: 1)
        let isResize = newSpan != lastSpan
        if isResize {
            model.logFolderMerge("resize folder=\(item.id) \(lastSpan.columns)x\(lastSpan.rows)->\(newSpan.columns)x\(newSpan.rows) count=\(folder?.items.count ?? 0) from=\(oldFrame) to=\(newFrame)")
        }
        lastSpan = newSpan
        if reduceMotion {
            displayedFrame = newFrame
            return
        }
        withAnimation(HomeDesign.reflow) {
            displayedFrame = newFrame
        } completion: {
            if isResize {
                model.logFolderMerge("resize settled folder=\(item.id) frame=\(newFrame)")
            }
        }
    }

    /// The tile at the size it has reached: glass, icons,
    /// tap targets and name in one layout.
    private var content: some View {
        let isMergeTarget = model.drag?.mergeTarget == item
        let frame = self.frame
        let size = frame.size
        let span = folder?.size.span ?? (columns: 1, rows: 1)
        let shape = RoundedRectangle(cornerRadius: metrics.folderTileCornerRadius(tileSize: size), style: .continuous)

        // A frame with no area draws nothing at all — the
        // name included. A zero-size tile with a visible
        // name at the page's corner was one of the ways
        // the name used to fly (2.0.0.44).
        return Group {
            if size.width > 0, size.height > 0 {
                ZStack(alignment: .topLeading) {
                    Button(action: open) {
                        HomeFolderTile(
                            folder: folder,
                            size: size,
                            metrics: metrics,
                            darkModeIcon: darkModeIcon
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
                    // targets are placed by the same layout the tile draws,
                    // at the size it has reached, so they track their icons.
                    if !model.isEditing, folder?.isBig == true {
                        let items = folder?.items ?? []
                        let placements = HomeFolderTile.placements(count: items.count, tileSize: size, span: span, metrics: metrics)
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
                        if let overflowCenter = HomeFolderTile.overflowCenter(count: items.count, tileSize: size, span: span, metrics: metrics) {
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

                    // The name, under the tile in the same
                    // layout: centered on the tile's width,
                    // below its bottom edge by the icon
                    // label's spacing. It is placed from the
                    // same size the tile is drawn at, in the
                    // same container, so it stands under the
                    // tile at every moment of a resize.
                    HomeIconLabel(title: title)
                        .frame(width: size.width, height: HomeDesign.labelLineHeight)
                        .position(x: size.width / 2,
                                  y: size.height + HomeDesign.labelSpacing + HomeDesign.labelLineHeight / 2)
                        .accessibilityHidden(true)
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
                .homeJiggle(isActive: model.isEditing && isOnScreen && !reduceMotion && !isLifted && model.drag == nil && model.widgetResize == nil, seed: jiggleSeed, strength: jiggleStrength)
                .opacity(isLifted || isOpenFolder ? 0 : 1)
                // HomeLiftedIcon's copy takes the folder's place in the same spot
                // and look, and an open folder's view zooms out of its tile and
                // back into it, so the tile hides and comes back at once, with no
                // fade.
                .animation(nil, value: isLifted)
                .animation(nil, value: isOpenFolder)
                .accessibilityHidden(isLifted)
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
