//
//  LCDragReorder.swift
//  LiveContainerSwiftUI
//
//  Body-follows-finger drag-to-reorder (Jonny
//  2026-12-13), replacing the system drag/drop of
//  build #56: the system drag rendered the glass
//  card's snapshot as a black block while the
//  original card stayed put, which read as broken
//  twice over. Here the card itself moves:
//
//  - A LongPressGesture (0.4s) sequenced before a
//    DragGesture arms the drag. Before the long
//    press recognises, the gesture claims nothing,
//    so scrolling is never stolen (the #51 lesson:
//    no always-on small-distance drag gesture).
//    Hold still and the long-press menu still
//    opens as before; move, and the drag takes
//    over with the menu suppressed.
//  - While dragging, the card's own view is offset
//    so the grab point stays under the finger (no
//    jump on pickup), scaled 1.04 with a shadow,
//    z-lifted, its offset animation disabled so it
//    tracks the finger exactly.
//  - Yielding is translation only (Jonny
//    2026-12-13, #58): the layout order never
//    changes mid-drag. A preview order tracks
//    where each card belongs, and every yielding
//    card is offset from its own slot to its
//    preview slot along a straight line with a
//    critically damped spring — no re-layout
//    interpolation, no overshoot, no rotation or
//    scaling. (The #57/#58 build reordered the
//    ForEach itself; cards wrapping around row
//    ends travelled diagonally across their
//    neighbours with spring overshoot and read
//    as spinning in circles.) The dragged card's
//    centre must pass a target slot's centre by
//    8pt (projected along the move direction) to
//    swap; reversing a swap needs 20pt and a
//    0.12s cooldown (#53's hysteresis, kept), and
//    a long throw jumps straight to the farthest
//    slot passed. Slot geometry is captured at
//    drag start — the layout is frozen during the
//    drag, so slot rects by index stay true, and
//    the swap math never chases its own
//    animation. On drop the real order is
//    committed with animations disabled: the
//    cards already sit on their target slots, so
//    the re-layout is invisible.
//  - Folders: hovering a folder card highlights
//    it (exit needs leaving a 14pt-expanded
//    frame, so the highlight doesn't flicker on
//    the border); dropping assigns the app.
//    Folders themselves drag within their own
//    collection.
//  - Drop commits through the existing order
//    stores (custom sort / folder order), silently
//    — no "custom" page, no menu entry, as #56
//    settled. Scrolling is locked while a drag is
//    armed and restored on drop, cancel, or page
//    exit.
//

import SwiftUI
import UIKit

/// The named coordinate space every drag frame and
/// finger location is measured in. Each page that
/// hosts draggable cards (the App page, a folder
/// page) declares it on its scroll view; the
/// nearest ancestor wins, so the shared name is
/// unambiguous per page.
enum LCDragSpace {
    static let name = "lcDragSpace"
}

/// Card frames by "scope|collectionKey|itemID",
/// reported from each card's layout position
/// (measured inside the drag offset, so a card's
/// frame is always its slot, never its dragged
/// position). The scope prefix keeps the covered
/// App page's frames and a folder page's frames
/// from colliding if both report upward.
struct LCDragFrameKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]

    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// What a collection hands the controller when a
/// drag starts in it: its identity, its current
/// item order, and how to commit. Captured fresh
/// at drag start, so the closures always see the
/// data the drag began from.
struct LCDragCollectionInfo {
    /// Page scope ("main", "folder:<uuid>"): frames
    /// and preview state are kept per scope so the
    /// covered App page and the folder page above
    /// it never share slots.
    let scope: String
    /// Collection within the page ("apps",
    /// "folders", "hidden").
    let key: String
    /// Item ids in display order at drag start.
    let ids: [String]
    /// Commit a finished reorder: dragged id, the
    /// preview order to land, the dragged item's
    /// index in it.
    let commit: (_ draggedID: String, _ previewOrder: [String], _ previewIndex: Int) -> Void
    /// Drop the dragged app into a folder (App-page
    /// apps only; nil elsewhere).
    let dropOnFolder: ((_ draggedID: String, _ folderID: UUID) -> Void)?
}

final class LCDragController: ObservableObject {
    @Published private(set) var draggingID: String?
    @Published private(set) var activeScope: String?
    @Published private(set) var activeKey: String?
    @Published private(set) var previewOrder: [String] = []
    @Published private(set) var draggedCenter: CGPoint = .zero
    @Published private(set) var hasMoved = false
    @Published private(set) var highlightedFolderID: UUID?

    /// The one animation yielding cards ever run:
    /// a critically damped spring — pure
    /// translation, settles without overshoot.
    static let yieldAnimation = Animation.spring(response: 0.32, dampingFraction: 1.0)

    private var framesByScope: [String: [String: CGRect]] = [:]
    private var collection: LCDragCollectionInfo?
    private var originalOrder: [String] = []
    private var originalIndexByID: [String: Int] = [:]
    private var slotRects: [CGRect?] = []
    private var folderSlots: [(id: UUID, rect: CGRect)] = []
    private var grabDelta: CGPoint?
    private var lastDelta = 0
    private var lastSwapTime = Date.distantPast

    var isDragActive: Bool { draggingID != nil }

    /// Scroll locks only once the drag is truly
    /// moving (Jonny 2026-12-13, #57): locking at
    /// arm time (long press recognised, finger
    /// still) let the scroll-disabled toggle land
    /// mid-touch, and a gesture cancelled that way
    /// never delivered its end — the controller
    /// stayed armed, scroll stayed locked, and
    /// every later drag ran on stale state and
    /// snapped back.
    var isScrollLocked: Bool { draggingID != nil && hasMoved }

    // MARK: Frames

    func setFrames(_ frames: [String: CGRect], scope: String) {
        framesByScope[scope] = frames
    }

    // MARK: Queries for rendering

    func isDragging(_ id: String) -> Bool {
        draggingID == id
    }

    /// The long-press menu steps aside once the
    /// drag is actually moving; a hold that never
    /// moved keeps its menu.
    func shouldSuppressMenu(for id: String) -> Bool {
        draggingID == id && hasMoved
    }

    /// A card's slot in the preview order, nil
    /// when no drag is live in its collection.
    /// Drives the yielding animation: the offset
    /// below animates exactly when this changes.
    func previewIndex(for id: String) -> Int? {
        guard draggingID != nil else { return nil }
        return previewOrder.firstIndex(of: id)
    }

    /// Pure-translation offsets (Jonny 2026-12-13,
    /// #58): the layout order is frozen during a
    /// drag, so every card moves by offset alone.
    /// The dragged card rides the finger from its
    /// home slot; a yielding card slides in a
    /// straight line from its home slot to its
    /// preview slot. Any missing geometry (a slot
    /// the lazy grid never realised) leaves the
    /// card where it is instead of guessing.
    func offset(for id: String) -> CGSize {
        guard draggingID != nil,
              let home = originalIndexByID[id],
              home < slotRects.count,
              let homeRect = slotRects[home] else {
            return .zero
        }
        if draggingID == id {
            return CGSize(width: draggedCenter.x - homeRect.midX,
                          height: draggedCenter.y - homeRect.midY)
        }
        guard let target = previewOrder.firstIndex(of: id),
              target < slotRects.count,
              let targetRect = slotRects[target] else {
            return .zero
        }
        return CGSize(width: targetRect.midX - homeRect.midX,
                      height: targetRect.midY - homeRect.midY)
    }

    // MARK: Drag lifecycle

    func begin(id: String, collection: LCDragCollectionInfo) {
        // Self-heal: a drag left armed by a
        // cancelled gesture must not poison the
        // next one (the #57 stuck state).
        if draggingID != nil { reset() }
        // Defensive dedupe (Jonny 2026-12-13, #58
        // crash hardening): a duplicated id would
        // corrupt every index below, so the drag
        // only ever works on a clean permutation.
        var seen = Set<String>()
        let ids = collection.ids.filter { seen.insert($0).inserted }
        guard ids.contains(id) else { return }
        let frames = framesByScope[collection.scope] ?? [:]
        self.collection = collection
        originalOrder = ids
        originalIndexByID = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($0.element, $0.offset) })
        previewOrder = ids
        slotRects = ids.map { frames["\(collection.scope)|\(collection.key)|\($0)"] }
        let folderPrefix = "\(collection.scope)|folders|folder:"
        folderSlots = frames.compactMap { key, rect -> (id: UUID, rect: CGRect)? in
            guard key.hasPrefix(folderPrefix),
                  let folderID = UUID(uuidString: String(key.dropFirst(folderPrefix.count))) else {
                return nil
            }
            return (id: folderID, rect: rect)
        }
        grabDelta = nil
        lastDelta = 0
        lastSwapTime = .distantPast
        hasMoved = false
        highlightedFolderID = nil
        if let index = originalIndexByID[id],
           index < slotRects.count, let rect = slotRects[index] {
            draggedCenter = CGPoint(x: rect.midX, y: rect.midY)
        }
        activeScope = collection.scope
        activeKey = collection.key
        draggingID = id
    }

    func update(finger: CGPoint, start: CGPoint) {
        guard let draggingID, let collection else { return }
        // Slot frames can lag a drag that starts the
        // moment a page appears (#58 hardening): if
        // the snapshot came up empty, re-capture it
        // from the latest reported frames before
        // any geometry is derived from it.
        if slotRects.allSatisfy({ $0 == nil }) {
            let frames = framesByScope[collection.scope] ?? [:]
            slotRects = originalOrder.map { frames["\(collection.scope)|\(collection.key)|\($0)"] }
            if grabDelta == nil,
               let index = originalIndexByID[draggingID],
               index < slotRects.count, let rect = slotRects[index] {
                draggedCenter = CGPoint(x: rect.midX, y: rect.midY)
            }
        }
        if grabDelta == nil {
            // The grab point relative to the card's
            // centre, so the card picks up without
            // jumping to centre-on-finger.
            grabDelta = CGPoint(x: start.x - draggedCenter.x,
                                y: start.y - draggedCenter.y)
        }
        guard let grabDelta else { return }
        let center = CGPoint(x: finger.x - grabDelta.x,
                             y: finger.y - grabDelta.y)
        draggedCenter = center
        if !hasMoved, hypot(finger.x - start.x, finger.y - start.y) > 6 {
            hasMoved = true
        }
        guard hasMoved else { return }

        updateFolderHighlight(center: center, collection: collection)
        // Over a folder the drop means "into the
        // folder", so the order holds still.
        guard highlightedFolderID == nil else { return }
        updatePreviewOrder(center: center, draggingID: draggingID)
    }

    func end() {
        guard let draggingID, let collection else {
            reset()
            return
        }
        let order = previewOrder
        let folderID = highlightedFolderID
        let moved = hasMoved
        let changed = order != originalOrder
        // Crash hardening (#58): commit only a
        // clean permutation of the order the drag
        // started from, at a real index. Anything
        // else (stale state, a vanished item)
        // drops the commit instead of writing a
        // corrupt order or indexing blindly.
        let index = order.firstIndex(of: draggingID)
        let isPermutation = order.count == originalOrder.count
            && Set(order) == Set(originalOrder)
        guard moved else {
            reset()
            return
        }
        // Land in one unanimated frame (#58): the
        // cards already sit on their target slots
        // by offset, so clearing the offsets and
        // committing the real order must happen
        // together with animations disabled —
        // otherwise the offsets would animate back
        // to zero on top of the new layout and
        // every card would overshoot its slot.
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            reset()
            if let folderID, let dropOnFolder = collection.dropOnFolder {
                dropOnFolder(draggingID, folderID)
            } else if changed, isPermutation, let index {
                collection.commit(draggingID, order, index)
            }
        }
    }

    func cancel() {
        reset()
    }

    private func reset() {
        draggingID = nil
        activeScope = nil
        activeKey = nil
        previewOrder = []
        hasMoved = false
        highlightedFolderID = nil
        collection = nil
        originalOrder = []
        originalIndexByID = [:]
        slotRects = []
        folderSlots = []
        grabDelta = nil
        lastDelta = 0
    }

    // MARK: Folder hover

    private func updateFolderHighlight(center: CGPoint, collection: LCDragCollectionInfo) {
        guard collection.dropOnFolder != nil else { return }
        if let hit = folderSlots.first(where: { $0.rect.contains(center) }) {
            highlightedFolderID = hit.id
            return
        }
        // Exit hysteresis: the highlight holds until
        // the centre leaves the frame grown by 14pt.
        if let highlightedFolderID,
           let slot = folderSlots.first(where: { $0.id == highlightedFolderID }),
           slot.rect.insetBy(dx: -14, dy: -14).contains(center) {
            return
        }
        highlightedFolderID = nil
    }

    // MARK: Yielding

    private func updatePreviewOrder(center: CGPoint, draggingID: String) {
        // The preview order and the slot table are
        // built together at drag start; if they
        // ever disagree, stop swapping rather than
        // index into the wrong table (#58 crash
        // hardening).
        guard previewOrder.count == slotRects.count,
              let current = previewOrder.firstIndex(of: draggingID),
              current < slotRects.count,
              let currentRect = slotRects[current] else {
            return
        }
        let currentCenter = CGPoint(x: currentRect.midX, y: currentRect.midY)
        var best: Int?
        var bestDistance: CGFloat = -1
        for index in slotRects.indices where index != current {
            guard let rect = slotRects[index] else { continue }
            let slotCenter = CGPoint(x: rect.midX, y: rect.midY)
            let vector = CGPoint(x: slotCenter.x - currentCenter.x,
                                 y: slotCenter.y - currentCenter.y)
            let length = hypot(vector.x, vector.y)
            guard length > 0.5 else { continue }
            // How far the dragged centre has passed
            // this slot's centre, projected onto the
            // direction of travel toward it.
            let overshoot = ((center.x - slotCenter.x) * vector.x
                             + (center.y - slotCenter.y) * vector.y) / length
            let delta = index - current
            let reversing = lastDelta != 0 && delta * lastDelta < 0
            if reversing, Date().timeIntervalSince(lastSwapTime) < 0.12 {
                continue
            }
            let threshold: CGFloat = reversing ? 20 : 8
            // Farthest passed slot wins: a long throw
            // lands directly instead of stepping.
            if overshoot >= threshold, length > bestDistance {
                bestDistance = length
                best = index
            }
        }
        guard let best, previewOrder.indices.contains(best) else { return }
        var order = previewOrder
        let item = order.remove(at: current)
        order.insert(item, at: min(best, order.count))
        lastDelta = best - current
        lastSwapTime = Date()
        // No withAnimation here: each card animates
        // its own offset when its preview index
        // changes (LCDragModifier), with the one
        // critically damped yield spring. Wrapping
        // the order change in an animation is what
        // let re-layout interpolation swing cards
        // around their neighbours (#58).
        previewOrder = order
    }
}

// MARK: - Card modifier

/// Attaches the drag to one card: frame reporting,
/// the follow-the-finger transform, the folder
/// highlight, and the sequenced long-press drag.
/// Menu suppression itself is wired by the card's
/// owner (UIKit interactions on the banner/grid
/// hosts, a conditional contextMenu on folders),
/// driven by controller.shouldSuppressMenu.
struct LCDragModifier: ViewModifier {
    let id: String
    let scope: String
    let collectionKey: String
    var enabled: Bool = true
    var highlighted: Bool = false
    var highlightCornerRadius: CGFloat = 22
    @ObservedObject var controller: LCDragController
    let collectionProvider: () -> LCDragCollectionInfo

    private var isDragged: Bool { controller.isDragging(id) }

    /// True while this card's gesture sequence is
    /// live. GestureState resets on cancellation
    /// too — the one signal a cancelled gesture
    /// still sends — so the onChange below ends
    /// the drag even when onEnded never fires
    /// (scroll view takeover, scroll-lock toggle).
    @GestureState private var gestureLive = false

    func body(content: Content) -> some View {
        let card = content
            // Measured inside the offset: this frame
            // is the card's slot, stable while the
            // card itself rides the finger.
            .background(GeometryReader { proxy in
                Color.clear.preference(
                    key: LCDragFrameKey.self,
                    value: ["\(scope)|\(collectionKey)|\(id)": proxy.frame(in: .named(LCDragSpace.name))]
                )
            })
            .overlay {
                if highlighted {
                    RoundedRectangle(cornerRadius: highlightCornerRadius, style: .continuous)
                        .stroke(Color.accentColor, lineWidth: 2.5)
                }
            }
            .offset(controller.offset(for: id))
            .scaleEffect(isDragged ? 1.04 : 1)
            .shadow(color: .black.opacity(isDragged ? 0.25 : 0),
                    radius: isDragged ? 12 : 0,
                    x: 0, y: isDragged ? 6 : 0)
            .zIndex(isDragged ? 10 : 0)
            // Yielding animates the offset — and only
            // the offset — when the preview index
            // changes, with the critically damped
            // yield spring: straight-line translation,
            // no overshoot, no rotation, no scaling
            // (Jonny 2026-12-13, #58).
            .animation(LCDragController.yieldAnimation, value: controller.previewIndex(for: id))
            // The dragged card never animates its
            // movement — the offset compensates
            // instantly, so it stays glued to the
            // finger while the others slide aside.
            .transaction { transaction in
                if isDragged { transaction.animation = nil }
            }
            .animation(.spring(response: 0.25, dampingFraction: 1.0), value: isDragged)

        if enabled {
            // Simultaneous, never exclusive (Jonny
            // 2026-12-13, #57): the scroll pan must
            // keep its claim until the long press
            // has actually recognised — an exclusive
            // gesture on every card starved the
            // scroll view, and the App page stopped
            // scrolling over cards again.
            card.simultaneousGesture(dragGesture)
                .onChange(of: gestureLive) { live in
                    if !live { controller.end() }
                }
        } else {
            card
        }
    }

    private var dragGesture: some Gesture {
        LongPressGesture(minimumDuration: 0.4, maximumDistance: 10)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named(LCDragSpace.name)))
            .updating($gestureLive) { _, state, _ in
                state = true
            }
            .onChanged { value in
                switch value {
                case .first(true):
                    controller.begin(id: id, collection: collectionProvider())
                case .second(_, let dragValue):
                    if controller.draggingID == nil {
                        controller.begin(id: id, collection: collectionProvider())
                    }
                    if let dragValue {
                        controller.update(finger: dragValue.location, start: dragValue.startLocation)
                    }
                default:
                    break
                }
            }
            .onEnded { _ in
                controller.end()
            }
    }
}

/// A context menu that steps aside while its card
/// is being dragged (the folder cards' SwiftUI
/// menu). The drag gesture lives outside this
/// modifier, so flipping the menu off mid-drag
/// never disturbs the gesture in flight.
struct LCDragAwareContextMenu<MenuItems: View>: ViewModifier {
    let suppressed: Bool
    @ViewBuilder let menuItems: () -> MenuItems

    func body(content: Content) -> some View {
        if suppressed {
            content
        } else {
            content.contextMenu { menuItems() }
        }
    }
}
