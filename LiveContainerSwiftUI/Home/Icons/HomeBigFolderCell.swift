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
/// progress carries the tile's frame from where it stands to its
/// new frame — origin anchored at its grid cell's corner, never
/// its center — and the icons ride the same progress between
/// their old and new layouts. The cell is placed by offset
/// inside the page layer, so nothing here is ever scaled by a
/// frame animation: the glass is laid out at the interpolated
/// size each frame, and the icons only translate and uniformly
/// scale. (Before, the page animated the cell's center position
/// and size separately, and the layer scaled anisotropically
/// between the two — icons stretched into bars and the tile
/// floated off its cell.)
///
/// The progress is sampled from a clock this cell owns
/// (2.0.0.42): a timeline that runs only while a resize is in
/// flight computes the progress from the time since the resize
/// began, on the reflow spring's own curve. It used to be the
/// cell's animatable data, a state value SwiftUI interpolated;
/// in edit mode the jiggle's per-frame updates kept that
/// interpolation from ever finishing, so the tile and its icons
/// oscillated mid-blend for as long as edit mode lasted, and
/// the timer that was to clear the resize kept being reset by
/// retargets. A sampled clock cannot be restarted by unrelated
/// updates: it reaches exactly 1, the tile renders at its exact
/// final layout, and the resize state is dropped. Edit mode
/// ending and a drag ending drop it at once, too.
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

    /// A resize in flight: the span and frame it is coming
    /// from, the span it is heading to, when it began, and how
    /// long its spring takes to settle. The tile interpolates
    /// its frame and its icons between the two spans' layouts
    /// by the progress the clock samples. Nil while the tile
    /// stands settled, which is also how it renders: at
    /// `targetFrame`, with no interpolation left over.
    private struct Resize {
        var fromSpan: (columns: Int, rows: Int)
        var toSpan: (columns: Int, rows: Int)
        var fromFrame: CGRect
        var start: Date
        var duration: TimeInterval
        /// The folder's icon count when the resize began. A
        /// count change mid-blend (an app dragged in) would
        /// re-map every icon's blend endpoints and cross
        /// their paths, so the blend snaps settled instead.
        var count: Int
    }

    @State private var resize: Resize?
    /// The unconditional settle: clears the resize 700ms
    /// after it began whether or not the clock's ticks
    /// arrived, so a stalled timeline can never leave the
    /// tile frozen mid-blend with its icons small and
    /// clustered (2.0.0.43).
    @State private var resizeSettle: Task<Void, Never>?
    /// The span as of the tile's last frame change, so the
    /// next one can tell a resize from a reflow.
    @State private var lastSpan: (columns: Int, rows: Int) = (1, 1)

    /// The reflow spring the resize rides, sampled by hand:
    /// the same spring the icons making room animate with, so
    /// the tile and its neighbors move together.
    private static let spring = Spring(duration: 0.35, bounce: 0.12)

    /// The resize's progress at `date`: 0 where it began, 1
    /// settled. The spring may overshoot past 1 on its way;
    /// the frame and the icons clamp it, as they did when
    /// SwiftUI interpolated it.
    private func progress(at date: Date) -> CGFloat {
        guard let resize else {
            return 1
        }
        let elapsed = date.timeIntervalSince(resize.start)
        guard elapsed > 0 else {
            return 0
        }
        if reduceMotion {
            let t = min(elapsed / resize.duration, 1)
            return CGFloat(t * t * (3 - 2 * t))
        }
        let value: Double = Self.spring.value(target: 1, initialVelocity: 0, time: elapsed)
        return CGFloat(value)
    }

    /// The tile's frame as it shows at `date`: the resize's
    /// interpolation toward `target`, or the target settled.
    /// The target is a parameter so a frame change can ask
    /// where the tile stands toward the frame it is leaving.
    private func displayedFrame(at date: Date, toward target: CGRect) -> CGRect {
        guard let resize else {
            return target
        }
        let t = min(max(progress(at: date), 0), 1)
        let from = resize.fromFrame
        return CGRect(
            x: from.minX + (target.minX - from.minX) * t,
            y: from.minY + (target.minY - from.minY) * t,
            width: from.width + (target.width - from.width) * t,
            height: from.height + (target.height - from.height) * t
        )
    }

    private func displayedFrame(at date: Date) -> CGRect {
        displayedFrame(at: date, toward: targetFrame)
    }

    /// The resize handed to the tile at `date`: where it is
    /// coming from, and the progress between there and the
    /// target. At progress 1 the tile's placements are the
    /// settled layout exactly, so the last frame of a resize
    /// and the settled tile after it are the same picture.
    private func tileResize(at date: Date) -> (fromSpan: (columns: Int, rows: Int), fromSize: CGSize, toSize: CGSize, progress: CGFloat)? {
        guard let resize else {
            return nil
        }
        return (resize.fromSpan, resize.fromFrame.size, targetFrame.size, progress(at: date))
    }

    var body: some View {
        // The clock runs only while a resize is in flight.
        // Paused, the content still renders whenever the cell
        // updates, settled at the target frame.
        TimelineView(.animation(minimumInterval: nil, paused: resize == nil)) { timeline in
            content(at: timeline.date)
                .onChange(of: timeline.date) { _, date in
                    // The spring has settled: the tile already
                    // renders at its exact final layout, so
                    // dropping the resize changes nothing on
                    // screen and stops the clock.
                    if let resize, date.timeIntervalSince(resize.start) >= resize.duration {
                        self.resize = nil
                    }
                }
        }
        .onChange(of: targetFrame) { oldFrame, _ in
            frameChanged(leaving: oldFrame)
        }
        .onChange(of: model.isEditing) { _, editing in
            if !editing {
                resize = nil
            }
        }
        .onChange(of: model.drag == nil) { _, noDrag in
            if noDrag {
                resize = nil
            }
        }
        .onAppear {
            lastSpan = folder?.size.span ?? (columns: 1, rows: 1)
            resize = nil
        }
    }

    /// The tile at a moment of its resize clock.
    private func content(at date: Date) -> some View {
        let isMergeTarget = model.drag?.mergeTarget == item
        // An icon arriving or leaving mid-blend snaps the
        // tile settled: the blend's endpoints are computed
        // from the count it began with.
        let countChanged = resize.map { $0.count != (folder?.items.count ?? 0) } ?? false
        let frame = countChanged ? targetFrame : displayedFrame(at: date)
        let size = frame.size
        let shape = RoundedRectangle(cornerRadius: metrics.folderTileCornerRadius(tileSize: size), style: .continuous)
        let span = folder?.size.span ?? (columns: 1, rows: 1)
        let resize = countChanged ? nil : tileResize(at: date)

        return ZStack(alignment: .topLeading) {
            Button(action: open) {
                HomeFolderTile(
                    folder: folder,
                    size: size,
                    metrics: metrics,
                    darkModeIcon: darkModeIcon,
                    resize: resize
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
                let placements = HomeFolderTile.placements(count: items.count, tileSize: size, span: span, metrics: metrics, resize: resize)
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
                if let overflowCenter = HomeFolderTile.overflowCenter(count: items.count, tileSize: size, span: span, metrics: metrics, resize: resize) {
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

    /// The tile's target frame moved: a resize begins when
    /// the span changed, and a resize in flight retargets
    /// without restarting its clock when only the frame
    /// moved — the page reflowed under it, and the tile
    /// keeps the progress it has reached, its from-frame
    /// shifted so it stands exactly where it stood.
    private func frameChanged(leaving oldFrame: CGRect) {
        let now = Date()
        let newSpan = folder?.size.span ?? (columns: 1, rows: 1)
        if newSpan != lastSpan {
            beginResize(to: newSpan, leaving: oldFrame, at: now)
        } else if var resize {
            let t = min(max(progress(at: now), 0), 1)
            if t >= 0.95 {
                // Nearly there: settle now rather than
                // stretch the last sliver over the new frame.
                self.resize = nil
            } else {
                let standing = displayedFrame(at: now, toward: oldFrame)
                resize.fromFrame = retargetedFromFrame(standing: standing, at: t)
                self.resize = resize
            }
        }
        lastSpan = newSpan
    }

    /// Starts the resize interpolation toward `newSpan` from
    /// where the tile stands now. Mid-flight, the icons keep
    /// the blend they are in: early on, the old blend's
    /// from-span and clock carry over and only the heading
    /// changes; late, the span it was heading to becomes the
    /// from-span and the clock restarts — either way the
    /// icons move the smaller of the two jumps, and the
    /// tile's frame never jumps at all.
    /// The from-frame that keeps the tile standing where it
    /// stands at progress `t` toward the target, with the
    /// extrapolated size held sane: late in a blend the
    /// division by `1 - t` otherwise fabricates a negative
    /// or enormous frame and the icons cluster in a corner.
    private func retargetedFromFrame(standing: CGRect, at t: CGFloat) -> CGRect {
        let keep = max(1 - t, 0.05)
        func clamped(_ value: CGFloat, toward target: CGFloat) -> CGFloat {
            min(max(value, target * 0.5), target * 2)
        }
        return CGRect(
            x: (standing.minX - targetFrame.minX * t) / keep,
            y: (standing.minY - targetFrame.minY * t) / keep,
            width: clamped((standing.width - targetFrame.width * t) / keep, toward: targetFrame.width),
            height: clamped((standing.height - targetFrame.height * t) / keep, toward: targetFrame.height)
        )
    }

    private func beginResize(to newSpan: (columns: Int, rows: Int), leaving oldFrame: CGRect, at now: Date) {
        let standing = displayedFrame(at: now, toward: oldFrame)
        let duration = reduceMotion ? 0.2 : min(Self.spring.settlingDuration(target: 1, initialVelocity: 0, epsilon: 0.001), 0.45)
        let count = folder?.items.count ?? 0
        if let resize, progress(at: now) < 0.5 {
            // Keep the clock and the blend, shifting the
            // from-frame so the tile stands where it stands
            // at the progress it has reached.
            let t = min(max(progress(at: now), 0), 1)
            self.resize = Resize(
                fromSpan: resize.fromSpan,
                toSpan: newSpan,
                fromFrame: retargetedFromFrame(standing: standing, at: t),
                start: resize.start,
                duration: resize.duration,
                count: count
            )
        } else {
            self.resize = Resize(
                fromSpan: resize?.toSpan ?? lastSpan,
                toSpan: newSpan,
                fromFrame: standing,
                start: now,
                duration: duration,
                count: count
            )
        }
        model.logFolderMerge("resize folder=\(item.id) \(lastSpan.columns)x\(lastSpan.rows)->\(newSpan.columns)x\(newSpan.rows) count=\(count) duration=\(duration)")
        resizeSettle?.cancel()
        resizeSettle = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else {
                return
            }
            if resize != nil {
                model.logFolderMerge("resize settle-watchdog cleared folder=\(item.id)")
            }
            resize = nil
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
