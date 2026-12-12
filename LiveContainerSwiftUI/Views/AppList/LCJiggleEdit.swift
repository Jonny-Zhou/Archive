//
//  LCJiggleEdit.swift
//  LiveContainerSwiftUI
//
//  iOS-home-screen-style edit mode for the app list: long-press
//  and drag enters a jiggling edit mode where the whole card
//  follows the finger and neighbours slide out of the way with
//  a spring. Replaces the system drag/drop reorder (whose
//  translucent preview and jumpy reordering felt abrupt) while
//  keeping the long-press menus: hold still for the menu,
//  long-press and move to edit/drag — the same split the
//  system drag used, so muscle memory carries over.
//

import SwiftUI
import UIKit

/// Shared state for one app-list edit session. Owned by
/// LCAppListView; the folder page reuses the same instance so
/// edit mode behaves identically there.
final class LCEditState: ObservableObject {
    static let spaceName = "lcEditSpace"

    @Published var isEditing = false
    /// Payload of the item being dragged: an app unique id, or
    /// "folder:<uuid>" for folders.
    @Published var draggingID: String? = nil
    /// Finger location in `spaceName` coordinates.
    @Published var dragLocation: CGPoint = .zero
    /// Folder currently highlighted as a drop target.
    @Published var hoverFolderID: UUID? = nil

    /// Item frames in `spaceName` coordinates, fed by
    /// LCEditFrameKey preferences. Kept per page (main list /
    /// folder page) so the covered page's frames never
    /// overwrite the visible page's. Not published:
    /// preference updates already drive view updates.
    var mainFrames: [String: CGRect] = [:]
    var folderFrames: [String: CGRect] = [:]
    var folderPageActive = false

    var frames: [String: CGRect] {
        folderPageActive ? folderFrames : mainFrames
    }

    // Wired by LCAppListView (they capture the sort manager /
    // folder store singletons, so they stay valid).
    var appReorder: ((String, String, Bool) -> Void)?      // draggedID, targetID, after
    var folderReorder: ((UUID, UUID, Bool) -> Void)?       // draggedID, targetID, after
    var dropAppOnFolder: ((String, UUID) -> Void)?         // appID, folderID

    /// Hysteresis bookkeeping for live reordering: the last
    /// swap's target and direction, so an immediate reverse
    /// swap (the finger jittering around a slot boundary)
    /// needs a bigger centre crossing plus a short cooldown
    /// instead of ping-ponging (Jonny 2026-12-13: cards
    /// overlapped and jumped around mid-drag).
    private var lastSwapTargetID: String? = nil
    private var lastSwapAfter = false
    private var lastSwapTime: TimeInterval = 0

    func beginEditing() {
        guard !isEditing else { return }
        isEditing = true
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    func endEditing() {
        draggingID = nil
        hoverFolderID = nil
        isEditing = false
        lastSwapTargetID = nil
    }

    func beginDrag(payloadID: String, location: CGPoint) {
        beginEditing()
        draggingID = payloadID
        dragLocation = location
        hoverFolderID = nil
        lastSwapTargetID = nil
    }

    func endDrag() {
        if let draggingID, !draggingID.hasPrefix("folder:"), let hoverFolderID {
            dropAppOnFolder?(draggingID, hoverFolderID)
        }
        draggingID = nil
        hoverFolderID = nil
        lastSwapTargetID = nil
    }

    /// One-dimensional reading-order coordinate: rows dominate,
    /// x breaks ties within a row. Lets the swap test be a
    /// simple centre-crossing comparison in both the 2-column
    /// list grid and the multi-column icon grid.
    private func orderKey(for point: CGPoint, rowHeight: CGFloat, originY: CGFloat) -> CGFloat {
        let row = ((point.y - originY) / max(rowHeight, 1)).rounded()
        return row * 100_000 + point.x
    }

    /// Live reorder + folder-hover tracking for the active drag.
    ///
    /// Swap rule (Jonny 2026-12-13): a neighbour yields only
    /// once the dragged card's centre — which tracks the
    /// finger — has crossed the neighbour's centre in reading
    /// order, by a small hysteresis margin. The old rule
    /// (finger inside an inflated frame) swapped the moment
    /// the finger touched a slot edge; the layout then moved
    /// under the finger and the same test fired backwards,
    /// so cards ping-ponged and overlapped. Reversing the
    /// most recent swap additionally needs a larger crossing
    /// and a short cooldown.
    func handleDrag(location: CGPoint) {
        guard let draggingID else { return }
        dragLocation = location
        let draggingFolder = draggingID.hasPrefix("folder:")

        // Folder drop target (apps only): finger inside a
        // folder's frame highlights it and pauses reordering.
        // Exit uses an inflated frame so the highlight doesn't
        // flicker on the folder's edge.
        if !draggingFolder {
            // Keep the current hover while the finger stays
            // within its inflated frame (checked first, so a
            // neighbouring folder's frame overlapping the
            // inflation band can't steal the hover).
            if let current = hoverFolderID,
               let frame = frames["folder:\(current.uuidString)"],
               frame.insetBy(dx: -10, dy: -10).contains(location) {
                return
            }
            var hover: UUID? = nil
            for (id, frame) in frames where id.hasPrefix("folder:") {
                guard let uuid = UUID(uuidString: String(id.dropFirst(7))) else { continue }
                if frame.contains(location) {
                    hover = uuid
                    break
                }
            }
            if hover != hoverFolderID { hoverFolderID = hover }
            if hover != nil { return }
        }

        guard let draggedFrame = frames[draggingID] else { return }

        // Row geometry from the dragged card: spacing between
        // rows is unknown here, so the row pitch is the card
        // height plus a margin; rounding to the nearest row
        // keeps the key stable across the gap. The key only
        // decides reading order (which side the target is
        // on); the crossing distance itself is geometric.
        let rowHeight = draggedFrame.height * 1.15
        let originY = draggedFrame.midY
        let draggedCenter = CGPoint(x: draggedFrame.midX, y: draggedFrame.midY)
        let draggedKey = orderKey(for: draggedCenter, rowHeight: rowHeight, originY: originY)

        // Farthest same-kind neighbour whose centre the finger
        // has crossed: a fast drag can pass several slots in
        // one event, and moveApp/moveFolder insert relative
        // to the target, so one swap to the farthest crossed
        // slot is both correct and calmer than a burst of
        // single-step swaps.
        var bestID: String? = nil
        var bestAfter = false
        var bestCrossing: CGFloat = 0
        for (id, frame) in frames {
            guard id != draggingID, id.hasPrefix("folder:") == draggingFolder else { continue }
            let targetCenter = CGPoint(x: frame.midX, y: frame.midY)
            let targetKey = orderKey(for: targetCenter, rowHeight: rowHeight, originY: originY)
            guard targetKey != draggedKey else { continue }
            let after = targetKey > draggedKey
            // How far past the target's centre the finger is,
            // projected onto the dragged->target direction:
            // same-row swaps measure x, cross-row swaps
            // measure y, diagonal drags blend both. Positive
            // means the centre has been crossed.
            var dx = targetCenter.x - draggedCenter.x
            var dy = targetCenter.y - draggedCenter.y
            if !after { dx = -dx; dy = -dy }
            let length = hypot(dx, dy)
            guard length > 0 else { continue }
            let crossing = ((location.x - targetCenter.x) * dx
                            + (location.y - targetCenter.y) * dy) / length
            // Hysteresis: crossing the centre line is not
            // enough; the finger must be clearly past it.
            var required: CGFloat = 8
            if id == lastSwapTargetID, after != lastSwapAfter {
                // Reversing the previous swap: demand a bigger
                // crossing and a brief cooldown.
                required = 20
                if CACurrentMediaTime() - lastSwapTime < 0.12 { continue }
            }
            guard crossing > required else { continue }
            if crossing > bestCrossing {
                bestCrossing = crossing
                bestID = id
                bestAfter = after
            }
        }
        guard let targetID = bestID else { return }

        lastSwapTargetID = targetID
        lastSwapAfter = bestAfter
        lastSwapTime = CACurrentMediaTime()

        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
            if draggingFolder {
                if let draggedUUID = UUID(uuidString: String(draggingID.dropFirst(7))),
                   let targetUUID = UUID(uuidString: String(targetID.dropFirst(7))) {
                    folderReorder?(draggedUUID, targetUUID, bestAfter)
                }
            } else {
                appReorder?(draggingID, targetID, bestAfter)
            }
        }
    }
}

/// Collects item frames in the edit coordinate space.
struct LCEditFrameKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// iOS-style jiggle: small alternating rotation, phase-offset
/// per item so the grid doesn't move in lockstep.
struct LCJiggleModifier: ViewModifier {
    let active: Bool
    let seed: Int
    @State private var angle: Double = 0

    func body(content: Content) -> some View {
        content
            .rotationEffect(.degrees(angle))
            .onAppear { update(active) }
            .onChange(of: active) { update($0) }
    }

    private func update(_ on: Bool) {
        if on {
            angle = (seed % 2 == 0) ? 1.2 : -1.2
            withAnimation(
                .easeInOut(duration: 0.14)
                    .repeatForever(autoreverses: true)
                    .delay(Double(abs(seed) % 5) * 0.03)
            ) {
                angle = -angle
            }
        } else {
            withAnimation(.easeInOut(duration: 0.12)) {
                angle = 0
            }
        }
    }
}

/// Makes one app/folder card participate in edit mode:
/// jiggle, whole-card drag following the finger, live reorder
/// (via LCEditState), and edit-mode touch catching so taps
/// don't launch apps while editing.
struct LCEditItemModifier: ViewModifier {
    @ObservedObject var state: LCEditState
    let payloadID: String
    let isFolder: Bool

    private var isDraggingThis: Bool { state.draggingID == payloadID }
    private var seed: Int { payloadID.hashValue }

    /// Offset that keeps the dragged card centred on the
    /// finger even as live reordering moves its layout slot.
    private var dragOffset: CGSize {
        guard isDraggingThis, let frame = state.frames[payloadID] else { return .zero }
        return CGSize(width: state.dragLocation.x - frame.midX,
                      height: state.dragLocation.y - frame.midY)
    }

    /// Entry gesture (normal mode): long-press, then move.
    /// Holding still never starts a drag, so the existing
    /// long-press menus keep working; moving past the
    /// threshold enters edit mode and starts the drag.
    ///
    /// Scroll safety (Jonny 2026-12-13: the app page would
    /// not scroll): this gesture is simultaneous, so a
    /// touch that starts moving immediately fails the
    /// long-press (10pt maximum distance) and the scroll
    /// view pans normally — the drag only exists after a
    /// 0.4s hold. The drag's own minimum distance matches
    /// the begin-drag threshold so it never activates (and
    /// never competes with the scroll pan) before the drag
    /// truly starts. Once the drag starts, edit mode
    /// suppresses the card's context-menu interaction at
    /// the UIKit level (see LCAppBannerViewController /
    /// LCGridIconHostView), so a menu whose long-press
    /// began before the movement is cancelled instead of
    /// popping up mid-drag.
    private var entryGesture: some Gesture {
        LongPressGesture(minimumDuration: 0.4)
            .sequenced(before: DragGesture(minimumDistance: 6, coordinateSpace: .named(LCEditState.spaceName)))
            .onChanged { value in
                guard case .second(true, let drag) = value, let drag else { return }
                if state.draggingID == nil {
                    state.beginDrag(payloadID: payloadID, location: drag.location)
                }
                state.handleDrag(location: drag.location)
            }
            .onEnded { _ in
                if state.draggingID == payloadID { state.endDrag() }
            }
    }

    /// Edit-mode drag: starts on touch-move, no long-press
    /// needed (like the iOS home screen while jiggling).
    /// Only attached (via the catcher overlay) while editing,
    /// and scrolling is locked only while a drag is active,
    /// so normal-mode scrolling never meets this gesture.
    private var editDragGesture: some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(LCEditState.spaceName))
            .onChanged { value in
                if state.draggingID == nil {
                    state.beginDrag(payloadID: payloadID, location: value.location)
                }
                state.handleDrag(location: value.location)
            }
            .onEnded { _ in
                if state.draggingID == payloadID { state.endDrag() }
            }
    }

    func body(content: Content) -> some View {
        content
            .background(
                GeometryReader { geo in
                    Color.clear.preference(
                        key: LCEditFrameKey.self,
                        value: [payloadID: geo.frame(in: .named(LCEditState.spaceName))]
                    )
                }
            )
            .modifier(LCJiggleModifier(active: state.isEditing && !isDraggingThis, seed: seed))
            .scaleEffect(isDraggingThis ? 1.06 : 1)
            .shadow(color: .black.opacity(isDraggingThis ? 0.25 : 0), radius: isDraggingThis ? 12 : 0, y: isDraggingThis ? 6 : 0)
            .offset(dragOffset)
            // The dragged card must not ride the neighbours'
            // yield spring: its layout slot jumps to the new
            // position instantly and dragOffset compensates
            // by exactly that jump, so the card's centre
            // stays glued to the finger. Riding the spring
            // made layout position and offset disagree for
            // the whole animation — the card lagged, jumped
            // and overlapped its neighbours (Jonny
            // 2026-12-13). Neighbours keep the spring.
            .transaction { transaction in
                if isDraggingThis { transaction.animation = nil }
            }
            .zIndex(isDraggingThis ? 10 : 0)
            .simultaneousGesture(entryGesture)
            .overlay {
                // While editing, a clear catcher owns touches on
                // the card: drags move the card, taps do nothing
                // (launching is suppressed; exit via Done or a
                // tap on empty space).
                if state.isEditing {
                    Color.clear
                        .contentShape(Rectangle())
                        .highPriorityGesture(editDragGesture)
                        .onTapGesture { }
                }
            }
    }
}

/// Edit-mode item when a state is supplied, otherwise the
/// legacy system drag/drop (hidden-apps section keeps it).
struct LCEditOrLegacyModifier: ViewModifier {
    let state: LCEditState?
    let payloadID: String
    let isFolder: Bool
    let onLegacyDrop: (String) -> Void

    func body(content: Content) -> some View {
        if let state {
            content.modifier(LCEditItemModifier(state: state, payloadID: payloadID, isFolder: isFolder))
        } else {
            content.modifier(ReorderDragModifier(payload: payloadID, onDrop: onLegacyDrop))
        }
    }
}

/// Applies a context menu only when enabled (folders lose
/// their menu while editing, where the drag catcher owns
/// touches).
struct LCConditionalContextMenu<MenuContent: View>: ViewModifier {
    let enabled: Bool
    @ViewBuilder let menu: () -> MenuContent

    func body(content: Content) -> some View {
        if enabled {
            content.contextMenu { menu() }
        } else {
            content
        }
    }
}

/// Tap on empty space (outside every card frame) exits edit
/// mode. Applied as a background so card touches land first.
///
/// This used to be a full-page DragGesture(minimumDistance:
/// 0) that stayed attached in normal mode too: a drag
/// gesture with no minimum distance activates on touch-down
/// and wins arbitration against the scroll view's pan, so
/// the whole app page stopped scrolling (Jonny 2026-12-13).
/// A tap gesture never competes with scrolling (movement
/// fails it), and it is only attached while editing.
struct LCEditBackgroundExitModifier: ViewModifier {
    @ObservedObject var state: LCEditState

    func body(content: Content) -> some View {
        content.background(
            Color.clear
                .contentShape(Rectangle())
                .gesture(
                    TapGesture()
                        .onEnded {
                            guard state.isEditing else { return }
                            state.endEditing()
                        },
                    including: state.isEditing ? .all : .none
                )
        )
    }
}

/// Locks scrolling while a card is being dragged (iOS 16+;
/// on iOS 15 the drag still works, the page may also scroll).
struct LCScrollLockModifier: ViewModifier {
    let locked: Bool

    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content.scrollDisabled(locked)
        } else {
            content
        }
    }
}

/// Floating "Done" button shown while editing (bottom centre,
/// like the reference video).
struct LCEditDoneButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("lc.common.done".loc)
                .font(.body.weight(.semibold))
                .padding(.horizontal, 28)
                .padding(.vertical, 12)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12)))
                .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
        }
        .buttonStyle(.plain)
        .padding(.bottom, 18)
    }
}
