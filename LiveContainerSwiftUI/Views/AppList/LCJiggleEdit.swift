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

    func beginEditing() {
        guard !isEditing else { return }
        isEditing = true
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    func endEditing() {
        draggingID = nil
        hoverFolderID = nil
        isEditing = false
    }

    func beginDrag(payloadID: String, location: CGPoint) {
        beginEditing()
        draggingID = payloadID
        dragLocation = location
        hoverFolderID = nil
    }

    func endDrag() {
        if let draggingID, !draggingID.hasPrefix("folder:"), let hoverFolderID {
            dropAppOnFolder?(draggingID, hoverFolderID)
        }
        draggingID = nil
        hoverFolderID = nil
    }

    /// Live reorder + folder-hover tracking for the active drag.
    func handleDrag(location: CGPoint) {
        guard let draggingID else { return }
        dragLocation = location
        let draggingFolder = draggingID.hasPrefix("folder:")

        // Folder drop target (apps only): finger inside a
        // folder's frame highlights it and pauses reordering.
        if !draggingFolder {
            var hover: UUID? = nil
            for (id, frame) in frames where id.hasPrefix("folder:") {
                if frame.contains(location),
                   let uuid = UUID(uuidString: String(id.dropFirst(7))) {
                    hover = uuid
                    break
                }
            }
            if hover != hoverFolderID { hoverFolderID = hover }
            if hover != nil { return }
        }

        guard let draggedFrame = frames[draggingID] else { return }

        // Nearest same-kind neighbour whose frame the finger is
        // inside (inflated a little so the swap triggers as the
        // finger crosses into the slot, not only at its centre).
        var bestID: String? = nil
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for (id, frame) in frames {
            guard id != draggingID, id.hasPrefix("folder:") == draggingFolder else { continue }
            guard frame.insetBy(dx: -6, dy: -6).contains(location) else { continue }
            let d = hypot(frame.midX - location.x, frame.midY - location.y)
            if d < bestDistance {
                bestDistance = d
                bestID = id
            }
        }
        guard let targetID = bestID, let targetFrame = frames[targetID] else { return }

        // Reading order (row-major): is the target after the
        // dragged item? Rows are decided by vertical distance
        // beyond half a row height, otherwise by x.
        let dy = targetFrame.midY - draggedFrame.midY
        let after: Bool
        if abs(dy) > draggedFrame.height / 2 {
            after = dy > 0
        } else {
            after = targetFrame.midX > draggedFrame.midX
        }

        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            if draggingFolder {
                if let draggedUUID = UUID(uuidString: String(draggingID.dropFirst(7))),
                   let targetUUID = UUID(uuidString: String(targetID.dropFirst(7))) {
                    folderReorder?(draggedUUID, targetUUID, after)
                }
            } else {
                appReorder?(draggingID, targetID, after)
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
    /// threshold enters edit mode and starts the drag, and
    /// the menu lift is cancelled by the movement — the same
    /// arbitration the system drag relied on.
    private var entryGesture: some Gesture {
        LongPressGesture(minimumDuration: 0.45)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named(LCEditState.spaceName)))
            .onChanged { value in
                guard case .second(true, let drag) = value, let drag else { return }
                if state.draggingID == nil {
                    guard hypot(drag.translation.width, drag.translation.height) > 10 else { return }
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
    private var editDragGesture: some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named(LCEditState.spaceName))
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
struct LCEditBackgroundExitModifier: ViewModifier {
    @ObservedObject var state: LCEditState

    func body(content: Content) -> some View {
        content.background(
            Color.clear
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .named(LCEditState.spaceName))
                        .onEnded { value in
                            guard state.isEditing else { return }
                            guard hypot(value.translation.width, value.translation.height) < 8 else { return }
                            let location = value.location
                            let onCard = state.frames.values.contains { $0.contains(location) }
                            if !onCard { state.endEditing() }
                        }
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
